"""Project settings.

The app never connects as root. The SQL script creates two MySQL users:
  lms_app     - used for normal work (limited GRANTs, see library_db_mysql.sql)
  lms_report  - read-only, used by Reports and the SQL console
Loan days, book limits and fine rates are stored in the Member_Type table
(edit them on the Admin page), not here.
"""
import os

# "mysql" (default) or "sqlite" (backup mode, needs no MySQL install)
DB_ENGINE = os.environ.get("LMS_DB", "mysql")

MYSQL_HOST = "localhost"
MYSQL_PORT = 3306
MYSQL_DATABASE = "library_db"
APP_USER, APP_PASSWORD = "lms_app", "Lms#App2026"
REPORT_USER, REPORT_PASSWORD = "lms_report", "Lms#Report2026"

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
SQLITE_PATH = os.environ.get("LMS_SQLITE_PATH", os.path.join(BASE_DIR, "database", "library.db"))
SQLITE_SCHEMA = os.path.join(BASE_DIR, "database", "library_db_sqlite.sql")

SECRET_KEY = os.environ.get("LMS_SECRET_KEY", "change-this-secret-key")
