#!/bin/bash
# One-time MySQL setup. Run:  bash setup_mysql.sh
#   1. loads database/library_db_mysql.sql as root (database, procedures, triggers, users)
#   2. runs the full test suite against your MySQL to prove everything works
#   3. loads the script again, so you start with clean sample data
cd "$(dirname "$0")" || exit 1

MYSQL=""
for c in mysql /usr/local/mysql/bin/mysql /opt/homebrew/bin/mysql /opt/homebrew/opt/mysql/bin/mysql /opt/homebrew/opt/mysql@8.4/bin/mysql /usr/local/bin/mysql /usr/local/opt/mysql@8.4/bin/mysql; do
  if command -v "$c" >/dev/null 2>&1; then MYSQL="$(command -v "$c")"; break; fi
done
if [ -z "$MYSQL" ]; then
  echo "MySQL was not found on this Mac. Install it first (README, section 'Install MySQL'), then run this again."
  exit 1
fi
echo "Using MySQL client: $MYSQL"

printf "MySQL root password (press Enter if you never set one): "
read -rs ROOTPW; echo
CNF="$(mktemp)"; chmod 600 "$CNF"; trap 'rm -f "$CNF"' EXIT
PW=${ROOTPW//\\/\\\\}; PW=${PW//\"/\\\"}
printf '[client]\nuser=root\npassword="%s"\n' "$PW" > "$CNF"
load() { "$MYSQL" --defaults-extra-file="$CNF" < database/library_db_mysql.sql; }

echo
echo "[1/3] Loading the database..."
if ! load; then
  echo
  echo "Loading failed. If it says 'Access denied', the root password was wrong: run this again."
  echo "Otherwise send a screenshot of the error above."
  exit 1
fi
echo "      OK: library_db with 13 tables, 4 views, 1 function, 2 procedures, 13 triggers, users lms_app + lms_report"

echo "[2/3] Testing every feature against MySQL..."
[ -x venv/bin/python ] || python3 -m venv venv || exit 1
source venv/bin/activate
python -m pip install -q --disable-pip-version-check -r requirements.txt || exit 1
LMS_TEST_DB=mysql python tests/test_app.py
RESULT=$?

echo "[3/3] Reloading clean sample data..."
load || exit 1

echo
if [ $RESULT -eq 0 ]; then
  echo "MySQL is ready. Start the app with:  bash start.sh"
else
  echo "Some checks failed. Send a screenshot of the output above."
fi
