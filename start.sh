#!/bin/bash
# Start the Library Management System. Works from any folder.
#   bash start.sh            MySQL mode (run "bash setup_mysql.sh" once first)
#   bash start.sh sqlite     backup mode, no MySQL needed
#   PORT=5002 bash start.sh  use another port
cd "$(dirname "$0")" || exit 1

if [ ! -x venv/bin/python ]; then
  echo "First run: setting things up (about a minute)..."
  python3 -m venv venv || { echo "Could not create the virtual environment. Is Python 3 installed?"; exit 1; }
fi
source venv/bin/activate
python -m pip install -q --disable-pip-version-check -r requirements.txt \
  || { echo "Installing packages failed. Check your internet connection and try again."; exit 1; }

if [ "$1" = "sqlite" ]; then export LMS_DB=sqlite; else export LMS_DB=mysql; fi
export PORT="${PORT:-5001}"

# open the browser once the server is up
( sleep 3; open "http://127.0.0.1:$PORT" >/dev/null 2>&1 || xdg-open "http://127.0.0.1:$PORT" >/dev/null 2>&1 ) &
python app.py
