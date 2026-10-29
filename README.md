# Library Management System

Database Systems course project · Flask + MySQL 8

The database enforces its own rules:
- **Loans** go through stored procedures that use row locking.
- **Triggers** maintain copies, fines and an audit trail.
- **Least privilege:** the web app connects as a limited MySQL user, never as root.

**Logins:** `admin / admin123` (Admin) · `ravi / lib123` (Librarian)

---

## Quick start (Mac)

Open Terminal. These commands work from any folder.

**Without MySQL (backup mode):**
```bash
bash ~/Downloads/LibraryManagementSystem_Final/start.sh sqlite
```

**With MySQL:** run the setup once, then start normally.
```bash
bash ~/Downloads/LibraryManagementSystem_Final/setup_mysql.sh
bash ~/Downloads/LibraryManagementSystem_Final/start.sh
```

The first start takes about a minute while it installs the Python packages. Your browser then opens **http://127.0.0.1:5001** by itself. Press **Ctrl + C** in Terminal to stop.

`setup_mysql.sh` asks for your MySQL root password, then:
1. loads the database;
2. runs **99 automated checks** against your MySQL (procedures, triggers, GRANTs);
3. reloads clean sample data.

Run it again any time you want to reset the data.

The sample-data dates are relative to the day you load it, so the demo always looks the same. For example, Arun's book is always exactly 10 days overdue.

---

## Install MySQL (one time, about 10 minutes)

1. Check your chip: Apple menu → **About This Mac** → *Chip*. It will be Apple M1/M2/M3/M4, or Intel.
2. Go to **https://dev.mysql.com/downloads/mysql/** and choose version **8.4 LTS** and **macOS**.
3. Download the **DMG Archive** for your chip: *ARM, 64-bit* for Apple chips, *x86, 64-bit* for Intel. On the next page, click **"No thanks, just start my download."**
4. Open the DMG and run the installer. When asked, choose **Use Strong Password Encryption** and set a **root password**. Write it down.
5. Leave **"Start MySQL Server once the installation is complete"** ticked and finish the installer.
6. Run `bash ~/Downloads/LibraryManagementSystem_Final/setup_mysql.sh` and type that root password when asked. The typing is hidden; that's normal.

When it ends with "MySQL is ready", start the app with `bash ~/Downloads/LibraryManagementSystem_Final/start.sh`. The sidebar footer should read **MySQL · lms_app**.

**Homebrew alternative:** `brew install mysql && brew services start mysql`. Root then has no password, so just press Enter when `setup_mysql.sh` asks for it.

**MySQL Workbench** (optional, for showing SQL in the viva) is a separate download from the same site. Open `database/demo_queries.sql` in it and run one statement at a time with Cmd + Enter.

---

## Features

| Area | What it does | Database feature behind it |
|---|---|---|
| Issue & return | Issues a copy only if every rule passes | `CALL sp_issue_book` / `sp_return_book`, `SELECT … FOR UPDATE`, `SIGNAL SQLSTATE '45000'`, `ROLLBACK` handler |
| Copies | Each physical copy has a barcode and a status; copies can be withdrawn and restored | `Book_Copy` table; availability computed in view `v_book_catalog` |
| Fines | Late returns are fined at the member type's rate; fines can be collected | Trigger `trg_issue_after_update`, rates in `Member_Type` |
| Rules | Book limit, loan days and fine per day for each member type | `Member_Type` table with CHECK constraints |
| Reminders | Loans due in the next 7 days and overdue loans, with ready-written emails | Views `v_due_soon`, `v_overdue_books` |
| Reservations | Pending reservations hold copies for that member | Checked inside `sp_issue_book` |
| Audit log | Who changed which book, member, fine, rule or staff account, with old → new values | 10 AFTER triggers writing JSON to `Audit_Log` |
| Unique IDs | Every member and book is shown with its ID (`M0003`, `B0006`), so two people with the same name or two books with the same title are never confused; the search box opens a record by ID | Primary keys `member_id` / `book_id`; `email` and `isbn` are also UNIQUE |
| Security | The app user can't write loans directly or edit history; the report user can't read password hashes | `GRANT` per table, column-level `GRANT`, PBKDF2 password hashes |
| Reports & SQL console | 7 reports and a live SQL console | Read-only user `lms_report` |
| Dashboard | Loans per month, copies by category, overdue list | Aggregate queries |

**Database objects:** 13 tables · 4 views · 1 stored function · 2 stored procedures · 13 triggers · 2 MySQL users.

---

## Demo script for the review (about 7 minutes)

1. **Dashboard.** Log in as `admin`. Show the chart and the overdue list. Click the **SQL bar** at the bottom to show every query behind the page.
2. **The procedure refuses.** On *Issue & return*, choose **Karthik S** and any book. The database answers *"unpaid fines of Rs. 8.00"*. Then try **Priya** with **Clean Code**: *"No copy of this book is on the shelf"*. These messages come from `SIGNAL` inside `sp_issue_book`; Python only displays them.
3. **The procedure succeeds.** Issue **Malgudi Days** to Priya. The message names the exact copy, `LIB0005-01`, and the SQL bar shows `CALL sp_issue_book(...)` in green.
4. **Copies.** *Books & copies → Malgudi Days* shows that copy as *Issued, with Priya Sharma*.
5. **Late return → trigger → fine.** Return **Arun's** book: a ₹20 fine (10 days × ₹2). Try issuing him a book: blocked. Collect the fine on his page, then try again: allowed.
6. **Reminders.** Show the due-soon and overdue lists and click **Email** once.
7. **Rules and CHECK.** On *Rules & staff*, change the Student fine to ₹3 and save. Then try max books = 99: rejected by a CHECK constraint.
8. **Audit log.** The rule change, the fine payment and any edits are listed with the user and old → new values.
9. **Privileges.** At the bottom of *Rules & staff*, show the `SHOW GRANTS` output. In the *SQL console*, run **Try a write**: *"DELETE command denied to user lms_report"*. Then **Try reading password hashes**: denied by the column-level GRANT.
10. **Roles.** Log in as `ravi`. The Administration menu is gone.

---

## Viva questions

**Why a stored procedure instead of checking rules in Python?**
The rules live with the data, so every client gets the same checks. And `lms_app` has only `SELECT` on `Issue`, so calling the procedure is the *only* way to create a loan.

**What does `SELECT … FOR UPDATE` do here?**
It takes an exclusive row lock until `COMMIT`. `sp_issue_book` locks the member row (two librarians can't both issue that member's last allowed book) and the title's free copies (two librarians can't hand out the same copy). The second transaction waits, then re-reads the latest data.

**What if something fails halfway?**
`DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END`. Nothing is half-done, and the original error message still reaches the app. That's atomicity.

**Why the `Book_Copy` table?**
A counter can't tell you *which* copy a member holds. Each copy is its own entity with a barcode and status, and availability is derived with `COUNT(*)` in a view, so it can never drift out of sync.

**Which normalisation problem did `Member_Type` fix?**
In the first version, `member_id → member_type → max_books` was a transitive dependency, which violates 3NF. Now book limit, loan days and fine rate depend only on `Member_Type`'s key, and the fine rate is stored in one place instead of two.

**How does the audit trigger know which librarian made a change?**
The app runs `SET @app_user = 'admin'` on its connection, and each trigger stores `COALESCE(@app_user, USER())`. A change made directly in Workbench is logged as `root@localhost`.

**If `lms_app` can't INSERT into `Audit_Log`, how do the triggers write it?**
Triggers, procedures and views run with their **DEFINER's** privileges (root), not the caller's. That's also why the app can read history but never change it.

**What is a column-level GRANT?**
`GRANT SELECT (librarian_id, name, username, role) ON Librarian TO lms_report`: the report user can see staff names but not `password_hash`.

**What if two members have the same name?**
Names are never used to identify anyone. Every member has a unique `member_id` (the primary key), shown as `M0003`, and a UNIQUE email; every book has a `book_id`, shown as `B0006`, and a UNIQUE ISBN. Forms send the ID, not the name, and every list shows the ID next to the name.

**Function vs procedure?**
`fn_member_dues(id)` returns one value and can be used inside `SELECT`. A procedure is run with `CALL`, can control transactions, and returns values through OUT parameters.

**What does the SQLite backup mode do?**
It lets the app run without MySQL. SQLite has no procedures or users, so `services.py` runs the same steps inside one `BEGIN IMMEDIATE` transaction (SQLite's write lock), and the SQL console uses a read-only connection. MySQL is the main engine.

---

## Project structure

```
start.sh                   start the app (sqlite = backup mode)
setup_mysql.sh             load MySQL, test everything, reset data
app.py                     web routes (Flask)
services.py                issue/return: CALL the procedures, or the same steps in SQLite
db.py                      connections (lms_app, lms_report), query helpers, SQL log
config.py                  engine switch and database users
database/
  library_db_mysql.sql     tables, views, function, procedures, triggers, users, sample data
  library_db_sqlite.sql    the same for backup mode
  demo_queries.sql         statements to run in Workbench during the viva
templates/, static/        dark theme UI
tests/test_app.py          94 checks (SQLite) / 99 checks (MySQL)
```

### Without the scripts (or on Windows)

```bash
cd LibraryManagementSystem_Final
python3 -m venv venv
source venv/bin/activate          # Windows: venv\Scripts\activate
pip install -r requirements.txt
python app.py                      # MySQL mode
LMS_DB=sqlite python app.py        # backup mode (Windows: set LMS_DB=sqlite, then python app.py)
```

To load MySQL by hand, run `database/library_db_mysql.sql` as root, either in Workbench (⚡ button) or with `mysql -u root -p < database/library_db_mysql.sql`.

Run the tests with `python tests/test_app.py`, or with `LMS_TEST_DB=mysql python tests/test_app.py` against MySQL.

---

## Troubleshooting

| You see | Do this |
|---|---|
| `No such file or directory: …/start.sh` | The folder isn't in Downloads. Unzip `LibraryManagementSystem_Final.zip` there first. |
| `MySQL was not found on this Mac` | Install MySQL (section above), then run `setup_mysql.sh` again. |
| `Access denied for user 'root'` | Wrong root password. Run `setup_mysql.sh` again. |
| Page says *Can't reach the database* | MySQL isn't running (System Settings → MySQL → Start), or `setup_mysql.sh` hasn't been run yet. |
| `Address already in use` | Another copy is running. Stop it with Ctrl + C, or use `PORT=5002 bash …/start.sh`. |
| `Error 1644 … unpaid fines` in Workbench | That's expected: the procedure refusing (demo query 10). |
| `Error 1418 … binary logging` | As root, run `SET GLOBAL log_bin_trust_function_creators = 1;` then run `setup_mysql.sh` again. |
