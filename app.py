"""
Library Management System - Flask + MySQL
Run:  bash start.sh  (or: bash start.sh sqlite)     then open http://127.0.0.1:5001
Logins: admin / admin123 (Admin)   ravi / lib123 (Librarian)
"""
import json
import re
from collections import OrderedDict
from datetime import date, timedelta
from functools import wraps

from flask import Flask, flash, g, redirect, render_template, request, session, url_for
from werkzeug.security import check_password_hash, generate_password_hash

import config
import services
from db import (QUERY_LOG, DBConnectError, DBError, close_db, commit, execute, is_mysql,
                query, rollback, to_date)

app = Flask(__name__)
app.secret_key = config.SECRET_KEY
app.teardown_appcontext(close_db)


# ================================================================== helpers
def today():
    return date.today()


@app.before_request
def load_user():
    g.app_user = session.get("username")


def login_required(view):
    @wraps(view)
    def wrapped(*args, **kwargs):
        if "lib_id" not in session:
            return redirect(url_for("login", next=request.path))
        return view(*args, **kwargs)
    return wrapped


def admin_required(view):
    @wraps(view)
    @login_required
    def wrapped(*args, **kwargs):
        if session.get("role") != "Admin":
            flash("Only an Admin can open that page.", "error")
            return redirect(url_for("dashboard"))
        return view(*args, **kwargs)
    return wrapped


def friendly(err):
    """Turn a database error into a sentence a librarian understands."""
    if getattr(err, "rule", False):
        return str(err)
    m = str(err).lower()
    dup = "duplicate" in m or "unique" in m
    if dup and "isbn" in m:
        return "A book with this ISBN already exists (UNIQUE constraint on Book.isbn)."
    if dup and "email" in m:
        return "This email is already registered (UNIQUE constraint on Member.email)."
    if dup and "username" in m:
        return "That username is taken (UNIQUE constraint on Librarian.username)."
    if dup and "barcode" in m:
        return "That barcode already exists."
    if dup:
        return "That name already exists (UNIQUE constraint)."
    if "foreign key" in m:
        return "This record is linked to other records (FOREIGN KEY constraint), so it cannot be removed."
    if "check constraint" in m:
        return "A value is outside the allowed range (CHECK constraint): " + str(err)
    if "command denied" in m or "readonly" in m or "read-only" in m or "query_only" in m:
        return "Permission denied by the database: " + str(err)
    return "The database rejected this change: " + str(err)


def safe_next(default):
    nxt = request.form.get("next") or request.args.get("next") or ""
    return nxt if nxt.startswith("/") and not nxt.startswith("//") else default


@app.template_filter("dmy")
def dmy(value):
    d = to_date(value)
    return d.strftime("%d %b %Y") if d else "—"


@app.template_filter("inr")
def inr(value):
    amt = float(value or 0)
    return f"₹{amt:,.0f}" if amt.is_integer() else f"₹{amt:,.2f}"


@app.template_filter("days_late")
def days_late(due):
    return max(0, (today() - to_date(due)).days)


@app.template_filter("mid")
def member_code(member_id):
    """Unique member ID shown on screen, e.g. M0003 (from the primary key member_id)."""
    return f"M{int(member_id):04d}"


@app.template_filter("bid")
def book_code(book_id):
    """Unique book ID shown on screen, e.g. B0006 (from the primary key book_id)."""
    return f"B{int(book_id):04d}"


@app.template_filter("initials")
def initials(name):
    parts = [p for p in (name or "?").replace(".", " ").split() if p[:1].isalpha()]
    return "".join(p[0] for p in parts[-2:]).upper() or "?"


@app.context_processor
def inject_globals():
    return {"sql_log": list(QUERY_LOG), "engine": config.DB_ENGINE, "today": today(),
            "me": {"name": session.get("lib_name"), "username": session.get("username"), "role": session.get("role")}}


@app.errorhandler(DBError)
def db_error(e):
    rollback()
    if isinstance(e, DBConnectError):
        return render_template("setup_error.html", message=str(e)), 500
    if request.method == "POST":
        flash(friendly(e), "error")
        return redirect(request.referrer or url_for("dashboard"))
    return render_template("setup_error.html", message=str(e)), 500


def member_types():
    return query("SELECT * FROM Member_Type ORDER BY member_type")


# ================================================================== auth
@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        username = request.form.get("username", "").strip()
        password = request.form.get("password", "")
        row = query("SELECT librarian_id, name, username, role, password_hash FROM Librarian WHERE username = %s",
                    (username,), one=True)
        if row and check_password_hash(row["password_hash"], password):
            session.clear()
            session.update(lib_id=row["librarian_id"], lib_name=row["name"],
                           username=row["username"], role=row["role"])
            return redirect(safe_next(url_for("dashboard")))
        flash("Username or password is incorrect.", "error")
    return render_template("login.html")


@app.route("/logout")
def logout():
    session.clear()
    flash("Signed out.", "ok")
    return redirect(url_for("login"))


@app.route("/account", methods=["GET", "POST"])
@login_required
def account():
    if request.method == "POST":
        row = query("SELECT password_hash FROM Librarian WHERE librarian_id = %s", (session["lib_id"],), one=True)
        new = request.form.get("new_password", "")
        if not row or not check_password_hash(row["password_hash"], request.form.get("current_password", "")):
            flash("Your current password is incorrect.", "error")
        elif len(new) < 6:
            flash("The new password must be at least 6 characters.", "error")
        elif new != request.form.get("confirm_password"):
            flash("The two new passwords don't match.", "error")
        else:
            execute("UPDATE Librarian SET password_hash = %s WHERE librarian_id = %s",
                    (generate_password_hash(new, method="pbkdf2:sha256"), session["lib_id"]))
            flash("Password changed. The change is recorded in the audit log.", "ok")
            return redirect(url_for("account"))
    return render_template("account.html")


# ================================================================== dashboard & search
@app.route("/")
@login_required
def dashboard():
    stats = query("""
        SELECT (SELECT COUNT(*) FROM Book)                                         AS titles,
               (SELECT COUNT(*) FROM Book_Copy WHERE status <> 'Withdrawn')        AS copies,
               (SELECT COUNT(*) FROM Book_Copy WHERE status = 'Available')         AS on_shelf,
               (SELECT COUNT(*) FROM Issue WHERE return_date IS NULL)              AS on_loan,
               (SELECT COUNT(*) FROM Member)                                       AS members,
               (SELECT COUNT(*) FROM v_overdue_books)                              AS overdue,
               (SELECT COALESCE(SUM(amount), 0) FROM Fine WHERE paid = 0)          AS unpaid,
               (SELECT COUNT(*) FROM Reservation WHERE status = 'Pending')         AS pending""", one=True)
    overdue = query("SELECT * FROM v_overdue_books ORDER BY days_late DESC")
    recent = query("SELECT * FROM v_loans ORDER BY issue_id DESC LIMIT 6")

    # loans per month, last 6 months (bucketed in Python so the SQL works on both engines)
    first = today().replace(day=1)
    months = []
    for _ in range(6):
        months.insert(0, first)
        first = (first - timedelta(days=1)).replace(day=1)
    counts = OrderedDict((m.strftime("%Y-%m"), 0) for m in months)
    for r in query("SELECT issue_date FROM Issue WHERE issue_date >= %s", (months[0].isoformat(),)):
        key = to_date(r["issue_date"]).strftime("%Y-%m")
        if key in counts:
            counts[key] += 1
    peak = max(counts.values()) or 1
    chart = [{"label": date.fromisoformat(k + "-01").strftime("%b"), "value": v, "pct": round(v * 100 / peak)}
             for k, v in counts.items()]

    by_cat = query("""SELECT c.category_name AS name, COUNT(bc.copy_id) AS copies
                      FROM Category c
                      LEFT JOIN Book b ON b.category_id = c.category_id
                      LEFT JOIN Book_Copy bc ON bc.book_id = b.book_id AND bc.status <> 'Withdrawn'
                      GROUP BY c.category_id, c.category_name ORDER BY copies DESC""")
    cat_peak = max([r["copies"] for r in by_cat] or [1]) or 1
    return render_template("dashboard.html", stats=stats, overdue=overdue, recent=recent,
                           chart=chart, by_cat=by_cat, cat_peak=cat_peak)


@app.route("/search")
@login_required
def search():
    q = request.args.get("q", "").strip()
    books, members = [], []
    code = re.fullmatch(r"([MB])-?0*(\d+)", q.upper())
    if code:                                   # an ID such as M0003 or B0006 opens that record
        kind, num = code.group(1), int(code.group(2))
        if kind == "M" and query("SELECT 1 AS x FROM Member WHERE member_id = %s", (num,), one=True):
            return redirect(url_for("member_detail", member_id=num))
        if kind == "B" and query("SELECT 1 AS x FROM Book WHERE book_id = %s", (num,), one=True):
            return redirect(url_for("book_edit", book_id=num))
    if q:
        like = f"%{q}%"
        books = query("""SELECT * FROM v_book_catalog WHERE title LIKE %s OR authors LIKE %s OR isbn LIKE %s
                         ORDER BY title LIMIT 20""", (like, like, like))
        members = query("""SELECT member_id, name, member_type, email FROM Member
                           WHERE name LIKE %s OR email LIKE %s OR phone LIKE %s ORDER BY name LIMIT 20""",
                        (like, like, like))
        copy = query("SELECT book_id FROM Book_Copy WHERE barcode = %s", (q.upper(),), one=True)
        if copy and len(books) + len(members) == 0:
            return redirect(url_for("book_edit", book_id=copy["book_id"]))
    return render_template("search.html", q=q, books=books, members=members)


# ================================================================== books & copies
def lookups():
    return {"categories": query("SELECT * FROM Category ORDER BY category_name"),
            "publishers": query("SELECT * FROM Publisher ORDER BY publisher_name")}


@app.route("/books")
@login_required
def books():
    q = request.args.get("q", "").strip()
    cat = request.args.get("category", type=int)
    avail = request.args.get("available") == "1"
    sql, params = "SELECT * FROM v_book_catalog WHERE 1 = 1", []
    if q:
        like = f"%{q}%"
        sql += " AND (title LIKE %s OR authors LIKE %s OR isbn LIKE %s)"
        params += [like, like, like]
    if cat:
        sql += " AND category_id = %s"
        params.append(cat)
    if avail:
        sql += " AND available_copies > 0"
    rows = query(sql + " ORDER BY title", params)
    return render_template("books.html", books=rows, q=q, cat=cat, avail=avail, **lookups())


def read_book_form(adding):
    f = request.form
    names = []
    for a in f.get("authors", "").split(","):
        a = " ".join(a.split())
        if a and a.lower() not in [n.lower() for n in names]:
            names.append(a)
    data = {
        "isbn": f.get("isbn", "").strip().replace("-", ""),
        "title": " ".join(f.get("title", "").split()),
        "authors": ", ".join(names), "author_list": names,
        "category_id": f.get("category_id", type=int) or None,
        "publisher_id": f.get("publisher_id", type=int) or None,
        "publish_year": f.get("publish_year", type=int),
        "shelf_location": f.get("shelf_location", "").strip().upper(),
        "copies": f.get("copies", type=int) or 0,
    }
    errors = []
    if not (data["isbn"].isdigit() and len(data["isbn"]) in (10, 13)):
        errors.append("ISBN must be 10 or 13 digits.")
    if not data["title"]:
        errors.append("Title is required.")
    if not names:
        errors.append("Enter at least one author.")
    if adding and not (1 <= data["copies"] <= 50):
        errors.append("Number of copies must be between 1 and 50.")
    if data["publish_year"] and not (1800 <= data["publish_year"] <= today().year):
        errors.append("Publish year looks wrong.")
    return data, errors


def save_authors(book_id, names):
    execute("DELETE FROM Book_Author WHERE book_id = %s", (book_id,), commit=False)
    for name in names:
        row = query("SELECT author_id FROM Author WHERE author_name = %s", (name,), one=True)
        author_id = row["author_id"] if row else execute(
            "INSERT INTO Author (author_name) VALUES (%s)", (name,), commit=False)
        execute("INSERT INTO Book_Author (book_id, author_id) VALUES (%s, %s)", (book_id, author_id), commit=False)


def add_copies(book_id, how_many):
    n = query("SELECT COUNT(*) AS n FROM Book_Copy WHERE book_id = %s", (book_id,), one=True)["n"]
    for i in range(1, how_many + 1):
        execute("INSERT INTO Book_Copy (book_id, barcode, added_on) VALUES (%s, %s, %s)",
                (book_id, f"LIB{book_id:04d}-{n + i:02d}", today().isoformat()), commit=False)


@app.route("/books/add", methods=["GET", "POST"])
@login_required
def book_add():
    book = {"copies": 1}
    if request.method == "POST":
        book, errors = read_book_form(adding=True)
        if errors:
            for e in errors:
                flash(e, "error")
        else:
            try:
                book_id = execute("""INSERT INTO Book (isbn, title, category_id, publisher_id, publish_year, shelf_location)
                                     VALUES (%s, %s, %s, %s, %s, %s)""",
                                  (book["isbn"], book["title"], book["category_id"], book["publisher_id"],
                                   book["publish_year"], book["shelf_location"]), commit=False)
                save_authors(book_id, book["author_list"])
                add_copies(book_id, book["copies"])
                commit()
                flash(f"Added “{book['title']}” with {book['copies']} "
                      f"cop{'y' if book['copies'] == 1 else 'ies'}.", "ok")
                return redirect(url_for("book_edit", book_id=book_id))
            except DBError as e:
                rollback()
                flash(friendly(e), "error")
    return render_template("book_form.html", book=book, editing=False, **lookups())


@app.route("/books/<int:book_id>", methods=["GET", "POST"])
@login_required
def book_edit(book_id):
    current = query("SELECT * FROM v_book_catalog WHERE book_id = %s", (book_id,), one=True)
    if not current:
        flash("That book no longer exists.", "error")
        return redirect(url_for("books"))
    book = current
    if request.method == "POST":
        book, errors = read_book_form(adding=False)
        book.update(book_id=book_id, total_copies=current["total_copies"], available_copies=current["available_copies"])
        if errors:
            for e in errors:
                flash(e, "error")
        else:
            try:
                execute("""UPDATE Book SET isbn = %s, title = %s, category_id = %s, publisher_id = %s,
                                  publish_year = %s, shelf_location = %s WHERE book_id = %s""",
                        (book["isbn"], book["title"], book["category_id"], book["publisher_id"],
                         book["publish_year"], book["shelf_location"], book_id), commit=False)
                save_authors(book_id, book["author_list"])
                commit()
                flash("Changes saved.", "ok")
                return redirect(url_for("book_edit", book_id=book_id))
            except DBError as e:
                rollback()
                flash(friendly(e), "error")
    copies = query("""
        SELECT bc.copy_id, bc.barcode, bc.status, bc.added_on,
               (SELECT COUNT(*) FROM Issue i WHERE i.copy_id = bc.copy_id) AS times_issued,
               (SELECT l.member_name FROM v_loans l WHERE l.copy_id = bc.copy_id AND l.return_date IS NULL) AS borrower
        FROM Book_Copy bc WHERE bc.book_id = %s ORDER BY bc.copy_id""", (book_id,))
    history = query("SELECT * FROM v_loans WHERE book_id = %s ORDER BY issue_id DESC LIMIT 15", (book_id,))
    return render_template("book_form.html", book=book, editing=True, copies=copies, history=history, **lookups())


@app.route("/books/<int:book_id>/copies", methods=["POST"])
@login_required
def book_add_copies(book_id):
    n = request.form.get("how_many", type=int) or 0
    if not 1 <= n <= 50:
        flash("Add between 1 and 50 copies.", "error")
    else:
        try:
            add_copies(book_id, n)
            commit()
            flash(f"Added {n} cop{'y' if n == 1 else 'ies'}.", "ok")
        except DBError as e:
            rollback()
            flash(friendly(e), "error")
    return redirect(url_for("book_edit", book_id=book_id))


@app.route("/copies/<int:copy_id>/<action>", methods=["POST"])
@login_required
def copy_status(copy_id, action):
    copy = query("SELECT book_id, status, barcode FROM Book_Copy WHERE copy_id = %s", (copy_id,), one=True)
    if not copy:
        flash("That copy no longer exists.", "error")
        return redirect(url_for("books"))
    if action == "withdraw" and copy["status"] == "Available":
        execute("UPDATE Book_Copy SET status = 'Withdrawn' WHERE copy_id = %s AND status = 'Available'", (copy_id,))
        flash(f"Copy {copy['barcode']} withdrawn from circulation.", "ok")
    elif action == "restore" and copy["status"] == "Withdrawn":
        execute("UPDATE Book_Copy SET status = 'Available' WHERE copy_id = %s AND status = 'Withdrawn'", (copy_id,))
        flash(f"Copy {copy['barcode']} is back on the shelf.", "ok")
    elif copy["status"] == "Issued":
        flash(f"Copy {copy['barcode']} is on loan. Return it before withdrawing it.", "error")
    else:
        flash(f"Copy {copy['barcode']} is already {copy['status'].lower()}.", "error")
    return redirect(url_for("book_edit", book_id=copy["book_id"]))


@app.route("/books/<int:book_id>/delete", methods=["POST"])
@login_required
def book_delete(book_id):
    loans = query("""SELECT COUNT(*) AS n FROM Issue i JOIN Book_Copy bc ON bc.copy_id = i.copy_id
                     WHERE bc.book_id = %s""", (book_id,), one=True)["n"]
    if loans:
        flash("This book has loan records, so it is kept for history (FOREIGN KEY Issue.copy_id). "
              "Withdraw its copies instead.", "error")
        return redirect(url_for("book_edit", book_id=book_id))
    execute("DELETE FROM Book WHERE book_id = %s", (book_id,))
    flash("Book and its copies deleted (ON DELETE CASCADE).", "ok")
    return redirect(url_for("books"))


# ================================================================== members
@app.route("/members")
@login_required
def members():
    q = request.args.get("q", "").strip()
    sql = f"""
        SELECT m.*, t.max_books,
               (SELECT COUNT(*) FROM Issue i WHERE i.member_id = m.member_id AND i.return_date IS NULL) AS held,
               {services.member_dues_expr('m')} AS dues
        FROM Member m JOIN Member_Type t ON t.member_type = m.member_type"""
    params = []
    if q:
        sql += " WHERE m.name LIKE %s OR m.email LIKE %s OR m.phone LIKE %s"
        params = [f"%{q}%"] * 3
    rows = query(sql + " ORDER BY m.name", params)
    return render_template("members.html", members=rows, q=q)


def read_member_form():
    f = request.form
    data = {"name": " ".join(f.get("name", "").split()), "member_type": f.get("member_type", ""),
            "email": f.get("email", "").strip().lower(), "phone": f.get("phone", "").strip()}
    errors = []
    if not data["name"]:
        errors.append("Name is required.")
    if data["member_type"] not in [t["member_type"] for t in member_types()]:
        errors.append("Choose a member type.")
    if "@" not in data["email"] or "." not in data["email"].split("@")[-1]:
        errors.append("Enter a valid email address.")
    if not (data["phone"].isdigit() and len(data["phone"]) == 10):
        errors.append("Phone must be 10 digits.")
    return data, errors


@app.route("/members/add", methods=["GET", "POST"])
@login_required
def member_add():
    member = {"member_type": "Student"}
    if request.method == "POST":
        member, errors = read_member_form()
        if errors:
            for e in errors:
                flash(e, "error")
        else:
            try:
                new_id = execute("""INSERT INTO Member (name, member_type, email, phone, join_date)
                                    VALUES (%s, %s, %s, %s, %s)""",
                                 (member["name"], member["member_type"], member["email"], member["phone"],
                                  today().isoformat()))
                flash(f"Registered {member['name']} (member ID {new_id}).", "ok")
                return redirect(url_for("member_detail", member_id=new_id))
            except DBError as e:
                flash(friendly(e), "error")
    return render_template("member_form.html", member=member, editing=False, types=member_types())


@app.route("/members/<int:member_id>/edit", methods=["GET", "POST"])
@login_required
def member_edit(member_id):
    member = query("SELECT * FROM Member WHERE member_id = %s", (member_id,), one=True)
    if not member:
        flash("That member no longer exists.", "error")
        return redirect(url_for("members"))
    if request.method == "POST":
        data, errors = read_member_form()
        if not errors:
            held = query("SELECT COUNT(*) AS n FROM Issue WHERE member_id = %s AND return_date IS NULL",
                         (member_id,), one=True)["n"]
            limit = query("SELECT max_books FROM Member_Type WHERE member_type = %s", (data["member_type"],), one=True)
            if held > limit["max_books"]:
                errors.append(f"This member holds {held} books, more than a {data['member_type']} may hold.")
        member.update(data)
        if errors:
            for e in errors:
                flash(e, "error")
        else:
            try:
                execute("UPDATE Member SET name = %s, member_type = %s, email = %s, phone = %s WHERE member_id = %s",
                        (data["name"], data["member_type"], data["email"], data["phone"], member_id))
                flash("Changes saved.", "ok")
                return redirect(url_for("member_detail", member_id=member_id))
            except DBError as e:
                flash(friendly(e), "error")
    return render_template("member_form.html", member=member, editing=True, types=member_types())


@app.route("/members/<int:member_id>")
@login_required
def member_detail(member_id):
    member = query(f"""SELECT m.*, t.max_books, t.loan_days, t.fine_per_day, {services.member_dues_expr('m')} AS dues
                       FROM Member m JOIN Member_Type t ON t.member_type = m.member_type
                       WHERE m.member_id = %s""", (member_id,), one=True)
    if not member:
        flash("That member no longer exists.", "error")
        return redirect(url_for("members"))
    loans = query("""SELECT l.*, f.fine_id, f.amount, f.paid FROM v_loans l
                     LEFT JOIN Fine f ON f.issue_id = l.issue_id
                     WHERE l.member_id = %s
                     ORDER BY (l.return_date IS NULL) DESC, l.issue_id DESC""", (member_id,))
    reservations = query("""SELECT r.*, b.title FROM Reservation r JOIN Book b ON b.book_id = r.book_id
                            WHERE r.member_id = %s ORDER BY r.reservation_id DESC""", (member_id,))
    held = sum(1 for l in loans if not l["return_date"])
    return render_template("member_detail.html", member=member, loans=loans, reservations=reservations, held=held)


@app.route("/members/<int:member_id>/delete", methods=["POST"])
@login_required
def member_delete(member_id):
    loans = query("SELECT COUNT(*) AS n FROM Issue WHERE member_id = %s", (member_id,), one=True)["n"]
    if loans:
        flash("This member has loan records, so they are kept for history (FOREIGN KEY Issue.member_id).", "error")
        return redirect(url_for("member_detail", member_id=member_id))
    execute("DELETE FROM Member WHERE member_id = %s", (member_id,))
    flash("Member removed.", "ok")
    return redirect(url_for("members"))


# ================================================================== issue & return
@app.route("/issue", methods=["GET", "POST"])
@login_required
def issue():
    if request.method == "POST":
        member_id = request.form.get("member_id", type=int)
        book_id = request.form.get("book_id", type=int)
        try:
            issue_date = date.fromisoformat(request.form.get("issue_date") or today().isoformat())
        except ValueError:
            issue_date = today()
        if not member_id or not book_id:
            flash("Choose a member and a book.", "error")
            return redirect(url_for("issue"))
        try:
            res = services.issue_book(member_id, book_id, session["lib_id"], issue_date)
            flash(f"Issued copy {res['barcode']}. Due back on {res['due_date']:%d %b %Y}.", "ok")
        except DBError as e:
            flash(friendly(e), "error")
            return redirect(url_for("issue", member_id=member_id, book_id=book_id))
        return redirect(url_for("issue"))

    members_ = query("""SELECT m.member_id, m.name, m.member_type, t.max_books,
                               (SELECT COUNT(*) FROM Issue i WHERE i.member_id = m.member_id AND i.return_date IS NULL) AS held
                        FROM Member m JOIN Member_Type t ON t.member_type = m.member_type ORDER BY m.name, m.member_id""")
    books_ = query("SELECT book_id, title, isbn, authors, available_copies FROM v_book_catalog ORDER BY title, book_id")
    loans = query("SELECT * FROM v_loans WHERE return_date IS NULL ORDER BY due_date")
    return render_template("issue.html", members=members_, books=books_, loans=loans,
                           sel_member=request.args.get("member_id", type=int),
                           sel_book=request.args.get("book_id", type=int))


@app.route("/return/<int:issue_id>", methods=["POST"])
@login_required
def return_book(issue_id):
    try:
        fine = services.return_book(issue_id, today())
        if fine > 0:
            flash(f"Returned late. A fine of {inr(fine)} was recorded by trigger trg_issue_after_update.", "warn")
        else:
            flash("Book returned on time. The copy is back on the shelf.", "ok")
    except DBError as e:
        flash(friendly(e), "error")
    return redirect(safe_next(url_for("issue")))


# ================================================================== fines
@app.route("/fines")
@login_required
def fines():
    status = request.args.get("status", "unpaid")
    sql = """SELECT f.*, l.due_date, l.return_date, l.member_id, l.member_name, l.book_id, l.title, l.barcode
             FROM Fine f JOIN v_loans l ON l.issue_id = f.issue_id"""
    if status == "unpaid":
        sql += " WHERE f.paid = 0"
    elif status == "paid":
        sql += " WHERE f.paid = 1"
    rows = query(sql + " ORDER BY f.paid, f.fine_id DESC")
    totals = query("""SELECT COALESCE(SUM(CASE WHEN paid = 1 THEN amount ELSE 0 END), 0) AS collected,
                             COALESCE(SUM(CASE WHEN paid = 0 THEN amount ELSE 0 END), 0) AS outstanding,
                             COUNT(*) AS fines FROM Fine""", one=True)
    return render_template("fines.html", fines=rows, status=status, totals=totals)


@app.route("/fines/<int:fine_id>/pay", methods=["POST"])
@login_required
def fine_pay(fine_id):
    execute("UPDATE Fine SET paid = 1, paid_date = %s WHERE fine_id = %s AND paid = 0", (today().isoformat(), fine_id))
    flash("Fine marked as paid.", "ok")
    return redirect(safe_next(url_for("fines")))


# ================================================================== reminders
@app.route("/reminders")
@login_required
def reminders():
    due_soon = query("SELECT * FROM v_due_soon ORDER BY due_date, member_name")
    overdue = query("""SELECT o.*, m.email FROM v_overdue_books o
                       JOIN Member m ON m.member_id = o.member_id ORDER BY o.days_late DESC""")
    return render_template("reminders.html", due_soon=due_soon, overdue=overdue)


# ================================================================== reservations
@app.route("/reservations", methods=["GET", "POST"])
@login_required
def reservations():
    if request.method == "POST":
        member_id = request.form.get("member_id", type=int)
        book_id = request.form.get("book_id", type=int)
        if query("SELECT 1 AS x FROM Reservation WHERE member_id = %s AND book_id = %s AND status = 'Pending'",
                 (member_id, book_id), one=True):
            flash("This member already has a pending reservation for this book.", "error")
        elif query("SELECT 1 AS x FROM v_loans WHERE member_id = %s AND book_id = %s AND return_date IS NULL",
                   (member_id, book_id), one=True):
            flash("This member already has this book.", "error")
        else:
            execute("INSERT INTO Reservation (book_id, member_id, reservation_date, status) VALUES (%s, %s, %s, 'Pending')",
                    (book_id, member_id, today().isoformat()))
            flash("Reservation placed.", "ok")
        return redirect(url_for("reservations"))
    rows = query("""SELECT r.*, m.name AS member_name, cat.title, cat.isbn, cat.available_copies
                    FROM Reservation r
                    JOIN Member m ON m.member_id = r.member_id
                    JOIN v_book_catalog cat ON cat.book_id = r.book_id
                    ORDER BY CASE r.status WHEN 'Pending' THEN 0 ELSE 1 END, r.reservation_date DESC""")
    return render_template("reservations.html", reservations=rows,
                           members=query("SELECT member_id, name, member_type FROM Member ORDER BY name, member_id"),
                           books=query("SELECT book_id, title, isbn, available_copies FROM v_book_catalog ORDER BY title, book_id"))


@app.route("/reservations/<int:res_id>/cancel", methods=["POST"])
@login_required
def reservation_cancel(res_id):
    execute("UPDATE Reservation SET status = 'Cancelled' WHERE reservation_id = %s AND status = 'Pending'", (res_id,))
    flash("Reservation cancelled.", "ok")
    return redirect(url_for("reservations"))


# ================================================================== categories & publishers
@app.route("/catalog", methods=["GET", "POST"])
@login_required
def catalog():
    if request.method == "POST":
        kind = request.form.get("kind")
        name = " ".join(request.form.get("name", "").split())
        if not name:
            flash("Enter a name.", "error")
        elif kind == "category":
            execute("INSERT INTO Category (category_name) VALUES (%s)", (name,))
            flash(f"Category “{name}” added.", "ok")
        elif kind == "publisher":
            execute("INSERT INTO Publisher (publisher_name, city) VALUES (%s, %s)",
                    (name, request.form.get("city", "").strip() or None))
            flash(f"Publisher “{name}” added.", "ok")
        return redirect(url_for("catalog"))
    cats = query("""SELECT c.category_id, c.category_name, COUNT(b.book_id) AS titles
                    FROM Category c LEFT JOIN Book b ON b.category_id = c.category_id
                    GROUP BY c.category_id, c.category_name ORDER BY c.category_name""")
    pubs = query("""SELECT p.publisher_id, p.publisher_name, p.city, COUNT(b.book_id) AS titles
                    FROM Publisher p LEFT JOIN Book b ON b.publisher_id = p.publisher_id
                    GROUP BY p.publisher_id, p.publisher_name, p.city ORDER BY p.publisher_name""")
    return render_template("catalog.html", categories=cats, publishers=pubs)


@app.route("/catalog/<kind>/<int:item_id>/delete", methods=["POST"])
@login_required
def catalog_delete(kind, item_id):
    if kind == "category":
        execute("DELETE FROM Category WHERE category_id = %s", (item_id,))
    elif kind == "publisher":
        execute("DELETE FROM Publisher WHERE publisher_id = %s", (item_id,))
    flash("Deleted. Books that used it now show “—” (ON DELETE SET NULL).", "ok")
    return redirect(url_for("catalog"))


# ================================================================== reports & SQL console (read-only user)
def reports_list():
    dues = services.member_dues_expr("m")
    return [
        ("Overdue books", "View",
         "SELECT member_name, title, barcode, due_date, days_late, fine_so_far\nFROM v_overdue_books\nORDER BY days_late DESC"),
        ("Most borrowed titles", "JOIN · GROUP BY",
         """SELECT b.title, COUNT(i.issue_id) AS times_issued
FROM Book b
JOIN Book_Copy bc ON bc.book_id = b.book_id
JOIN Issue i      ON i.copy_id  = bc.copy_id
GROUP BY b.book_id, b.title
ORDER BY times_issued DESC, b.title LIMIT 5"""),
        ("Members with unpaid fines", "Stored function" if is_mysql() else "Subquery",
         f"""SELECT m.name, m.member_type, {dues} AS unpaid
FROM Member m
WHERE {dues} > 0
ORDER BY unpaid DESC"""),
        ("Copy utilisation", "LEFT JOIN · CASE",
         """SELECT b.title,
       COUNT(bc.copy_id) AS copies,
       SUM(CASE WHEN bc.status = 'Issued' THEN 1 ELSE 0 END) AS issued_now,
       SUM(CASE WHEN bc.status = 'Withdrawn' THEN 1 ELSE 0 END) AS withdrawn
FROM Book b LEFT JOIN Book_Copy bc ON bc.book_id = b.book_id
GROUP BY b.book_id, b.title
ORDER BY issued_now DESC, b.title"""),
        ("Fines by member type", "JOIN · GROUP BY · HAVING",
         """SELECT m.member_type, COUNT(f.fine_id) AS fines,
       SUM(f.amount) AS total, SUM(CASE WHEN f.paid = 1 THEN f.amount ELSE 0 END) AS collected
FROM Fine f
JOIN Issue  i ON i.issue_id  = f.issue_id
JOIN Member m ON m.member_id = i.member_id
GROUP BY m.member_type
HAVING COUNT(f.fine_id) > 0"""),
        ("Titles never borrowed", "NOT EXISTS",
         """SELECT b.title, b.isbn
FROM Book b
WHERE NOT EXISTS (SELECT 1 FROM Issue i JOIN Book_Copy bc ON bc.copy_id = i.copy_id
                  WHERE bc.book_id = b.book_id)
ORDER BY b.title"""),
        ("Members who borrow more than average", "Nested subquery",
         """SELECT m.name, COUNT(i.issue_id) AS books_borrowed
FROM Member m JOIN Issue i ON i.member_id = m.member_id
GROUP BY m.member_id, m.name
HAVING COUNT(i.issue_id) > (SELECT COUNT(*) * 1.0 / (SELECT COUNT(*) FROM Member) FROM Issue)
ORDER BY books_borrowed DESC"""),
    ]


@app.route("/reports")
@login_required
def reports():
    results = [{"title": t, "tag": tag, "sql": s, "rows": query(s, readonly=True)} for t, tag, s in reports_list()]
    return render_template("reports.html", reports=results)


SQL_EXAMPLES = [
    ("Available titles", "SELECT title, authors, available_copies FROM v_book_catalog WHERE available_copies > 0"),
    ("Who holds what", "SELECT member_name, title, barcode, due_date FROM v_loans WHERE return_date IS NULL ORDER BY due_date"),
    ("Try a write", "DELETE FROM Member WHERE member_id = 1"),
    ("Try reading password hashes", "SELECT * FROM Librarian"),
]


@app.route("/sql", methods=["GET", "POST"])
@login_required
def sql_console():
    sql = request.form.get("sql", SQL_EXAMPLES[0][1]).strip()
    rows, error = None, None
    if request.method == "POST" and sql:
        try:
            rows = query(sql.rstrip(";"), readonly=True)
        except DBError as e:
            error = str(e)
        finally:
            rollback()
    user = "lms_report (read-only MySQL user)" if is_mysql() else "read-only SQLite connection"
    return render_template("sql.html", sql=sql, rows=rows, error=error, examples=SQL_EXAMPLES, user=user)


# ================================================================== admin & audit
@app.route("/admin", methods=["GET", "POST"])
@admin_required
def admin():
    if request.method == "POST":
        form = request.form.get("form")
        if form == "rules":
            try:
                for t in member_types():
                    key = t["member_type"]
                    execute("UPDATE Member_Type SET max_books = %s, loan_days = %s, fine_per_day = %s WHERE member_type = %s",
                            (request.form.get(f"max_books_{key}", type=int),
                             request.form.get(f"loan_days_{key}", type=int),
                             request.form.get(f"fine_per_day_{key}", type=float), key), commit=False)
                commit()
                flash("Member rules saved. New loans and fines use them straight away.", "ok")
            except DBError as e:
                rollback()
                flash(friendly(e), "error")
        elif form == "staff":
            name = " ".join(request.form.get("name", "").split())
            username = request.form.get("username", "").strip().lower()
            password = request.form.get("password", "")
            role = request.form.get("role", "Librarian")
            if not name or not username.isalnum() or len(password) < 6 or role not in ("Admin", "Librarian"):
                flash("Enter a name, a letters-and-digits username, and a password of at least 6 characters.", "error")
            else:
                try:
                    execute("INSERT INTO Librarian (name, username, password_hash, role) VALUES (%s, %s, %s, %s)",
                            (name, username, generate_password_hash(password, method="pbkdf2:sha256"), role))
                    flash(f"Staff account “{username}” created.", "ok")
                except DBError as e:
                    flash(friendly(e), "error")
        return redirect(url_for("admin"))

    staff = query("""SELECT l.librarian_id, l.name, l.username, l.role,
                            (SELECT COUNT(*) FROM Issue i WHERE i.librarian_id = l.librarian_id) AS loans_processed
                     FROM Librarian l ORDER BY l.role, l.name""")
    grants = None
    if is_mysql():
        grants = {"app": [list(r.values())[0] for r in query("SHOW GRANTS FOR CURRENT_USER()")],
                  "report": [list(r.values())[0] for r in query("SHOW GRANTS FOR CURRENT_USER()", readonly=True)]}
    return render_template("admin.html", types=member_types(), staff=staff, grants=grants)


def _parse(js):
    if js is None:
        return {}
    if isinstance(js, dict):
        return js
    try:
        return json.loads(js)
    except (TypeError, ValueError):
        return {"value": str(js)}


@app.route("/audit")
@admin_required
def audit():
    table = request.args.get("table", "")
    sql, params = "SELECT * FROM Audit_Log", []
    if table:
        sql += " WHERE table_name = %s"
        params.append(table)
    rows = query(sql + " ORDER BY audit_id DESC LIMIT 200", params)
    for r in rows:
        old, new = _parse(r["old_data"]), _parse(r["new_data"])
        if r["action"] == "UPDATE":
            r["changes"] = [(k, old.get(k), new.get(k)) for k in new if old.get(k) != new.get(k)]
        elif r["action"] == "INSERT":
            r["changes"] = [(k, None, v) for k, v in new.items()]
        else:
            r["changes"] = [(k, v, None) for k, v in old.items()]
    tables = [r["table_name"] for r in query("SELECT DISTINCT table_name FROM Audit_Log ORDER BY table_name")]
    return render_template("audit.html", rows=rows, table=table, tables=tables)


if __name__ == "__main__":
    import os
    port = int(os.environ.get("PORT", 5001))
    print(f"\n  Library Management System ({config.DB_ENGINE.upper()} mode) -> http://127.0.0.1:{port}")
    print("  Press Ctrl+C to stop.\n")
    app.run(port=port, debug=True)
