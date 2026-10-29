"""End-to-end tests.

  python tests/test_app.py                      -> backup mode, on a throw-away SQLite file
  LMS_TEST_DB=mysql python tests/test_app.py    -> your real MySQL (needs freshly imported data;
                                                   bash setup_mysql.sh does this for you)
"""
import os
import re
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
ENGINE = os.environ.get("LMS_TEST_DB", "sqlite")
if ENGINE == "mysql":
    os.environ["LMS_DB"] = "mysql"
else:
    os.environ.update(LMS_DB="sqlite", LMS_SQLITE_PATH=os.path.join(tempfile.mkdtemp(), "test.db"))

from app import app  # noqa: E402
from db import query  # noqa: E402

app.config["TESTING"] = True
print(f"Testing in {ENGINE.upper()} mode")
if ENGINE == "mysql":
    from db import DBError
    try:
        with app.app_context():
            fresh = query("SELECT (SELECT COUNT(*) FROM Issue) AS loans, (SELECT COUNT(*) FROM Audit_Log) AS audit, "
                          "(SELECT COUNT(*) FROM Member) AS members", one=True)
    except DBError as e:
        sys.exit(f"Could not connect to MySQL as lms_app: {e}")
    if (fresh["loans"], fresh["audit"], fresh["members"]) != (29, 0, 8):
        sys.exit("The MySQL data is not fresh. Re-import database/library_db_mysql.sql (or run bash setup_mysql.sh).")
c = app.test_client()
passed = 0


def check(cond, label):
    global passed
    if not cond:
        raise AssertionError(label)
    passed += 1
    print("  ok ", label)


def text(r):
    return r.get_data(as_text=True)


def flash_after(r):
    """Follow a redirect and return the page text."""
    return text(c.get(r.headers["Location"])) if r.status_code in (301, 302) else text(r)


def login(user, pw):
    c.get("/logout")
    return c.post("/login", data={"username": user, "password": pw}, follow_redirects=True)


print("Auth")
check(c.get("/").status_code == 302, "dashboard needs login")
check("incorrect" in text(login("admin", "wrong")), "wrong password rejected")
check("Welcome, Lakshmi" in text(login("admin", "admin123")), "admin logs in")

print("Pages render")
for url in ["/", "/reminders", "/books", "/books/add", "/books/1", "/members", "/members/1", "/members/add", "/members/1/edit",
            "/issue", "/fines", "/fines?status=all", "/reservations", "/catalog", "/reports", "/sql", "/admin",
            "/audit", "/account", "/search?q=data"]:
    r = c.get(url)
    check(r.status_code == 200, f"GET {url}")

print("Dashboard & views")
d = text(c.get("/"))
check("Arun Kumar" in d and "Dr. Meena R" in d, "overdue loans listed")
check(re.search(r"<b>20<em> / 27</em></b>", d) is not None, "20 of 27 copies on shelf (1 withdrawn)")
rem = text(c.get("/reminders"))
check("Ananya Rao" in rem and "Priya Sharma" in rem and "mailto:ananya.r@univ.edu" in rem, "reminders: due soon (v_due_soon) with mail links")
check("Arun Kumar" in rem and "Dr. Meena R" in rem, "reminders: overdue list with emails")
check("LIB0006-02" in text(c.get("/issue")), "copy barcodes shown on loans")
check("Introduction to Algorithms" in text(c.get("/search?q=LIB0003-02", follow_redirects=True)), "barcode jumps to its book")

print("Issue rules (sp_issue_book steps)")
def issue(member, book):
    return flash_after(c.post("/issue", data={"member_id": member, "book_id": book}))
check("unpaid fines of Rs. 8.00" in issue(4, 2), "blocked: Karthik has unpaid fine")
check("No copy of this book is on the shelf" in issue(2, 6), "blocked: Clean Code has no free copy")
check("already has a copy of this book" in issue(1, 1), "blocked: Arun already has DB Concepts")
out = issue(2, 5)
check("Issued copy LIB0005-01" in out, "Priya gets Malgudi Days copy 01")
check("Issued copy LIB0005-02" in issue(7, 5), "Ananya gets copy 02")
check("No copy of this book is on the shelf" in issue(8, 5), "third person blocked: both copies out")
check("Issued copy" in issue(2, 2), "Priya's 3rd book")
check("already holds 3 books, the limit for a Student" in issue(2, 10), "Student limit of 3 enforced")
check("cannot be in the future" in flash_after(c.post("/issue", data={"member_id": 5, "book_id": 2, "issue_date": "2099-01-01"})), "future date blocked")

print("Reservations")
c.post("/reservations", data={"member_id": 8, "book_id": 9})
# Computer Networks: 3 copies free. Pending: Arun(1) and Farhan(8) -> 2 reserved, 3 free: others can take 1
check("Issued copy" in issue(5, 9), "Divya takes 1 of 3 (2 left for 2 reservations)")
check("reserved for other members" in issue(6, 9), "Suresh blocked: remaining copies reserved")
check("Issued copy" in issue(1, 9), "Arun (a reserver) gets his copy")
check("Fulfilled" in text(c.get("/members/1")), "Arun's reservation fulfilled")

print("Return & fine trigger")
late = 10                                                  # sample data: Arun is always 10 days overdue
r = flash_after(c.post("/return/22", data={"next": "/issue"}))
check(f"A fine of ₹{late * 2} was recorded" in r, f"late return -> ₹{late * 2} fine ({late} days x ₹2, Student rate)")
check(f"unpaid fines of Rs. {late * 2}.00" in issue(1, 2), "Arun now blocked by his new fine")
fine_id = re.search(r"/fines/(\d+)/pay", text(c.get("/fines"))).group(1)
flash_after(c.post(f"/fines/{fine_id}/pay"))
check("Issued copy" in issue(1, 2), "after paying, Arun can borrow")
check("already closed" in flash_after(c.post("/return/22")), "double return blocked")
late = 6                                                   # and Dr. Meena (Faculty) 6 days
r = flash_after(c.post("/return/20"))
check(f"A fine of ₹{late * 1} was recorded" in r, f"Faculty fine uses Faculty rate (₹{late} = {late} days x ₹1)")

print("Books & copies")
r = c.post("/books/add", data={"title": "Test Driven Development", "authors": "Kent Beck", "isbn": "9780321146533",
                               "publish_year": 2002, "shelf_location": "cs-d1", "category_id": 1, "copies": 3})
page = flash_after(r)
check("with 3 copies" in page and "LIB0011-03" in page, "book added with 3 barcoded copies")
check("already exists" in flash_after(c.post("/books/add", data={"title": "Dup", "authors": "X", "isbn": "9780321146533", "copies": 1})), "duplicate ISBN rejected")
c.post("/books/11/copies", data={"how_many": 2})
check("LIB0011-05" in text(c.get("/books/11")), "2 more copies added")
check("withdrawn" in flash_after(c.post("/copies/33/withdraw")), "copy withdrawn")
check("already withdrawn" in flash_after(c.post("/copies/33/withdraw")), "withdraw twice blocked")
check("is on loan" in flash_after(c.post("/copies/2/withdraw")), "issued copy can't be withdrawn")
check("back on the shelf" in flash_after(c.post("/copies/33/restore")), "copy restored")
flash_after(c.post("/books/11", data={"title": "Test-Driven Development", "authors": "Kent Beck", "isbn": "9780321146533",
                                      "publish_year": 2003, "shelf_location": "CS-D1", "category_id": 1}))
check("kept for history" in flash_after(c.post("/books/1/delete")), "book with loans can't be deleted")
check("deleted" in flash_after(c.post("/books/11/delete")), "new book deleted with its copies")

print("Members")
page = flash_after(c.post("/members/add", data={"name": "Test User", "member_type": "Student", "email": "t@univ.edu", "phone": "9000000000"}))
check("Registered Test User" in page, "member added")
check("already registered" in flash_after(c.post("/members/add", data={"name": "X", "member_type": "Student", "email": "t@univ.edu", "phone": "9000000001"})), "duplicate email rejected")
check("Phone must be 10 digits" in flash_after(c.post("/members/add", data={"name": "X", "member_type": "Student", "email": "x@u.edu", "phone": "12"})), "phone validated")
flash_after(c.post("/members/9/edit", data={"name": "Test User", "member_type": "Faculty", "email": "t@univ.edu", "phone": "9000000000"}))
check("Faculty" in text(c.get("/members/9")), "member type changed")
check("kept for history" in flash_after(c.post("/members/1/delete")), "member with loans kept")
check("Member removed" in flash_after(c.post("/members/9/delete")), "new member deleted")

print("Admin rules, audit log")
page = flash_after(c.post("/admin", data={"form": "rules", "max_books_Student": 4, "loan_days_Student": 14, "fine_per_day_Student": 2,
                                           "max_books_Faculty": 6, "loan_days_Faculty": 30, "fine_per_day_Faculty": 1}))
check("Member rules saved" in page, "rules updated")
check("Issued copy" in issue(2, 10), "Priya can now take a 4th book (limit raised)")
check("CHECK constraint" in flash_after(c.post("/admin", data={"form": "rules", "max_books_Student": 99, "loan_days_Student": 14, "fine_per_day_Student": 2,
                                                               "max_books_Faculty": 6, "loan_days_Faculty": 30, "fine_per_day_Faculty": 1})), "CHECK rejects 99 books")
page = flash_after(c.post("/admin", data={"form": "staff", "name": "Nisha P", "username": "nisha", "password": "nisha123", "role": "Librarian"}))
check("nisha" in page, "staff account created")
a = text(c.get("/audit"))
for needle in ["Member_Type", "<b>max_books</b>", "Test-Driven Development", "Fine", "<b>paid</b>", "Librarian", "DELETE", "admin</span>"]:
    check(needle in a, f"audit shows {needle}")
check("title</b>" in text(c.get("/audit?table=Book")), "audit filter by table")

print("Roles & passwords")
login("ravi", "lib123")
check("Only an Admin" in text(c.get("/admin", follow_redirects=True)), "Librarian blocked from /admin")
check(c.get("/audit").status_code == 302, "Librarian blocked from /audit")
check("Issued copy" in issue(5, 3), "Librarian can issue")
login("admin", "admin123")
check("two new passwords don" in flash_after(c.post("/account", data={"current_password": "admin123", "new_password": "abcdef", "confirm_password": "abcdeg"})), "password mismatch")
check("Password changed" in flash_after(c.post("/account", data={"current_password": "admin123", "new_password": "admin456", "confirm_password": "admin456"})), "password changed")
check("Welcome" in text(login("admin", "admin456")), "new password works")
check("password_changed" in text(c.get("/audit?table=Librarian")), "password change audited without the hash")

print("Read-only connection")
r = text(c.post("/sql", data={"sql": "DELETE FROM Member WHERE member_id = 1"}))
check("Refused by the database" in r and ("command denied" in r if ENGINE == "mysql" else "readonly" in r.replace(" ", "")),
      "DELETE refused by the read-only user/connection")
if ENGINE == "mysql":
    r = text(c.post("/sql", data={"sql": "SELECT * FROM Librarian"}))
    check("Refused by the database" in r and "password_hash" in r, "column-level GRANT hides password_hash from lms_report")
    r = text(c.post("/sql", data={"sql": "SELECT librarian_id, name, username, role FROM Librarian"}))
    check("Result" in r and "Lakshmi N" in r, "lms_report can read the granted Librarian columns")
    g = text(c.get("/admin"))
    check("GRANT EXECUTE ON PROCEDURE" in g and "lms_report" in g, "SHOW GRANTS shown on the Admin page")
    from mysql.connector import connect
    import config
    con = connect(host=config.MYSQL_HOST, port=config.MYSQL_PORT, user=config.APP_USER,
                  password=config.APP_PASSWORD, database=config.MYSQL_DATABASE)
    for sql, label in [("INSERT INTO Issue (copy_id, member_id, issue_date, due_date) VALUES (1, 1, CURRENT_DATE, CURRENT_DATE)",
                        "lms_app cannot INSERT into Issue directly (only via sp_issue_book)"),
                       ("DELETE FROM Audit_Log", "lms_app cannot delete the audit log")]:
        try:
            con.cursor().execute(sql)
            ok = False
        except Exception as e:
            ok = "denied" in str(e)
        check(ok, label)
    con.close()
r = text(c.post("/sql", data={"sql": "SELECT title, available_copies FROM v_book_catalog"}))
check("Result" in r and "Clean Code" in r, "SELECT works")
check("Arun Kumar" in text(c.get("/members/1")), "data still there")
r = text(c.get("/reports"))
check(r.count('class="card-head"') == 7, "7 reports rendered")

print("Categories")
flash_after(c.post("/catalog", data={"kind": "category", "name": "History"}))
check("History" in text(c.get("/catalog")), "category added")
check("ON DELETE SET NULL" in flash_after(c.post("/catalog/category/5/delete")), "category deleted")
check("Marketing Management" in text(c.get("/books")), "its books remain")

print("Unique IDs (same name, different person)")
page = flash_after(c.post("/members/add", data={"name": "Arun Kumar", "member_type": "Faculty", "email": "arun.k2@univ.edu", "phone": "9000000002"}))
new_id = int(re.search(r"member ID (\d+)", page).group(1))
iss = text(c.get("/issue"))
check(f"M0001 · Arun Kumar · Student" in iss and f"M{new_id:04d} · Arun Kumar · Faculty" in iss, "two Arun Kumars are told apart by member ID in the issue form")
check("B0006 · Clean Code" in iss and "ISBN 9780132350884" in iss, "books listed with book ID and ISBN")
check("Member ID M0001" in text(c.get("/search?q=M0001", follow_redirects=True)), "searching M0001 opens that member")
check("Book ID B0006" in text(c.get("/search?q=b6", follow_redirects=True)), "searching B6 opens that book")
check("M0001" in text(c.get("/members")) and "B0001" in text(c.get("/books")), "IDs shown on the Members and Books lists")

print(f"\nALL {passed} CHECKS PASSED")
