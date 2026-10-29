"""Circulation: issuing and returning books.

MySQL  -> CALL sp_issue_book / sp_return_book (rules + FOR UPDATE locks live in the database).
SQLite -> SQLite has no stored procedures, so the same steps run here, in the same
          order and with the same messages, inside one BEGIN IMMEDIATE transaction.
"""
from datetime import date, timedelta
from decimal import Decimal

from db import (DBError, begin_immediate, call_proc, execute, get_db, is_mysql,
                log_sql, query, to_date)

# SQL used by both engines to show a member's unpaid total
DUES_SQL = """SELECT COALESCE(SUM(f.amount), 0) AS dues FROM Fine f JOIN Issue i ON i.issue_id = f.issue_id
              WHERE i.member_id = %s AND f.paid = 0"""


def member_dues_expr(alias="m"):
    """Column expression for a member's unpaid fines: the stored function in MySQL."""
    if is_mysql():
        return f"fn_member_dues({alias}.member_id)"
    return (f"(SELECT COALESCE(SUM(f.amount), 0) FROM Fine f JOIN Issue i ON i.issue_id = f.issue_id "
            f"WHERE i.member_id = {alias}.member_id AND f.paid = 0)")


def _money(v):
    return f"{Decimal(str(v or 0)):.2f}"


def issue_book(member_id, book_id, librarian_id, issue_date):
    """Returns dict(issue_id, barcode, due_date). Raises DBError(rule=True) when a rule blocks it."""
    if is_mysql():
        res = call_proc("sp_issue_book",
                        [member_id, book_id, librarian_id, issue_date.isoformat(), 0, "", None],
                        [str(member_id), str(book_id), str(librarian_id), f"'{issue_date}'",
                         "@issue_id", "@barcode", "@due_date"])
        return {"issue_id": res[4], "barcode": res[5], "due_date": to_date(res[6])}
    return _issue_sqlite(member_id, book_id, librarian_id, issue_date)


def return_book(issue_id, return_date):
    """Returns the fine amount recorded by the trigger (0 if on time)."""
    if is_mysql():
        res = call_proc("sp_return_book", [issue_id, return_date.isoformat(), 0],
                        [str(issue_id), f"'{return_date}'", "@fine"])
        return Decimal(str(res[2] or 0))
    return _return_sqlite(issue_id, return_date)


# ------------------------------------------------------------------ SQLite path
def _rule(msg):
    raise DBError(msg, rule=True)


def _issue_sqlite(member_id, book_id, librarian_id, issue_date):
    con = get_db()
    log_sql("-- SQLite backup mode: running the steps of sp_issue_book")
    begin_immediate()
    try:
        m = query("SELECT name, member_type FROM Member WHERE member_id = %s", (member_id,), one=True)
        if not m:
            _rule("Member not found.")
        rules = query("SELECT max_books, loan_days FROM Member_Type WHERE member_type = %s", (m["member_type"],), one=True)
        if issue_date > date.today():
            _rule("Issue date cannot be in the future.")
        held = query("SELECT COUNT(*) AS n FROM Issue WHERE member_id = %s AND return_date IS NULL",
                     (member_id,), one=True)["n"]
        if held >= rules["max_books"]:
            _rule(f"{m['name']} already holds {held} books, the limit for a {m['member_type']}.")
        dues = query(DUES_SQL, (member_id,), one=True)["dues"]
        if float(dues) > 0:
            _rule(f"{m['name']} has unpaid fines of Rs. {_money(dues)}. Collect them first.")
        same = query("""SELECT COUNT(*) AS n FROM Issue i JOIN Book_Copy bc ON bc.copy_id = i.copy_id
                        WHERE i.member_id = %s AND bc.book_id = %s AND i.return_date IS NULL""",
                     (member_id, book_id), one=True)["n"]
        if same:
            _rule(f"{m['name']} already has a copy of this book.")
        free = query("SELECT COUNT(*) AS n FROM Book_Copy WHERE book_id = %s AND status = 'Available'",
                     (book_id,), one=True)["n"]
        if free == 0:
            _rule("No copy of this book is on the shelf.")
        reserved = query("""SELECT COUNT(*) AS n FROM Reservation
                            WHERE book_id = %s AND status = 'Pending' AND member_id <> %s""",
                         (book_id, member_id), one=True)["n"]
        if reserved and free <= reserved:
            _rule("The remaining copies are reserved for other members.")
        copy = query("""SELECT copy_id, barcode FROM Book_Copy WHERE book_id = %s AND status = 'Available'
                        ORDER BY copy_id LIMIT 1""", (book_id,), one=True)
        due = issue_date + timedelta(days=rules["loan_days"])
        issue_id = execute("""INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date)
                              VALUES (%s, %s, %s, %s, %s)""",
                           (copy["copy_id"], member_id, librarian_id, issue_date.isoformat(), due.isoformat()),
                           commit=False)
        execute("""UPDATE Reservation SET status = 'Fulfilled'
                   WHERE book_id = %s AND member_id = %s AND status = 'Pending'""",
                (book_id, member_id), commit=False)
        con.commit()
        log_sql("COMMIT")
        return {"issue_id": issue_id, "barcode": copy["barcode"], "due_date": due}
    except Exception:
        con.rollback()
        log_sql("ROLLBACK")
        raise


def _return_sqlite(issue_id, return_date):
    con = get_db()
    log_sql("-- SQLite backup mode: running the steps of sp_return_book")
    begin_immediate()
    try:
        loan = query("SELECT issue_date FROM Issue WHERE issue_id = %s AND return_date IS NULL", (issue_id,), one=True)
        if not loan:
            _rule("This loan is already closed.")
        if return_date < to_date(loan["issue_date"]):
            _rule("Return date cannot be before the issue date.")
        execute("UPDATE Issue SET return_date = %s WHERE issue_id = %s", (return_date.isoformat(), issue_id), commit=False)
        fine = query("SELECT COALESCE(MAX(amount), 0) AS amount FROM Fine WHERE issue_id = %s", (issue_id,), one=True)
        con.commit()
        log_sql("COMMIT")
        return Decimal(str(fine["amount"] or 0))
    except Exception:
        con.rollback()
        log_sql("ROLLBACK")
        raise
