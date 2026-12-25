# Library Management System

A library app built with Flask and MySQL 8, where the database enforces the lending rules itself. Built as a Database Systems course project.

## Highlights

- **Safe concurrent loans:** issuing and returning go through stored procedures with row locking, so two librarians can't hand out the same copy.
- **Automatic fines and audit trail:** triggers calculate late fines and record who changed what, with old and new values.
- **Least privilege:** the app connects as a limited MySQL user that can't write loans directly. A separate read-only user runs reports.
- **Tested:** 99 automated checks on MySQL and 94 on SQLite.

## Features

- Issue, return and reserve books, with each physical copy tracked by barcode
- Book limits, loan periods and fine rates for each member type
- Due-soon and overdue lists with ready-written reminder emails
- Dashboard, 7 reports and a read-only SQL console
- Separate Admin and Librarian roles

**Database:** 13 tables, 4 views, 13 triggers, 2 stored procedures and 1 stored function.

## Run it

Quickest way, using SQLite (macOS or Linux):

```bash
git clone https://github.com/utkarsh9508/LibraryManagementSystem.git
cd LibraryManagementSystem
bash start.sh sqlite
```

With MySQL 8 installed, use the full version:

```bash
bash setup_mysql.sh   # once: loads the database and runs the checks
bash start.sh
```

Then open http://127.0.0.1:5001. Demo logins: `admin` / `admin123` (Admin) and `ravi` / `lib123` (Librarian).

SQLite mode runs the same lending steps in Python, because SQLite has no stored procedures.

## Project structure

| Path | Purpose |
|---|---|
| `app.py` | Web routes |
| `services.py` | Issue and return logic |
| `db.py`, `config.py` | Connections and settings |
| `database/` | Schema, procedures, triggers and sample data |
| `tests/` | Automated checks |

Windows setup, troubleshooting and design notes are in [docs/project-notes.md](docs/project-notes.md).
