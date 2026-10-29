"""Database layer.

* get_db()        - read/write connection (MySQL user lms_app)
* get_report_db() - read-only connection (MySQL user lms_report / SQLite mode=ro)
* query / execute / call_proc - parameterised helpers that also record each
  statement in QUERY_LOG so the SQL can be shown on screen during the demo.
"""
import os
import pathlib
import sqlite3
from collections import deque
from datetime import date, datetime
from decimal import Decimal

from flask import g

import config

QUERY_LOG = deque(maxlen=25)


class DBError(Exception):
    """A statement was rejected. rule=True means it was one of our own business
    rules (SIGNAL SQLSTATE '45000' in MySQL, RAISE() in SQLite)."""

    def __init__(self, message, rule=False):
        super().__init__(message)
        self.rule = rule


class DBConnectError(DBError):
    """The app could not connect to the database at all."""


def is_mysql():
    return config.DB_ENGINE == "mysql"


# ------------------------------------------------------------------ connections
def _app_user():
    try:
        return g.get("app_user")
    except RuntimeError:          # outside a request (tests, scripts)
        return None


def _connect_mysql(user, password):
    try:
        import mysql.connector
    except ImportError as e:
        raise DBConnectError("mysql-connector-python is not installed. Run: pip install -r requirements.txt") from e
    try:
        return mysql.connector.connect(
            host=config.MYSQL_HOST, port=config.MYSQL_PORT, user=user, password=password,
            database=config.MYSQL_DATABASE, autocommit=False)
    except Exception as e:
        raise DBConnectError(_message(e)) from e


def _connect_sqlite(readonly=False):
    if readonly:
        get_db()  # make sure the file exists and is initialised
        uri = pathlib.Path(config.SQLITE_PATH).resolve().as_uri() + "?mode=ro"
        con = sqlite3.connect(uri, uri=True)
        con.execute("PRAGMA query_only = ON")
    else:
        first_run = not os.path.exists(config.SQLITE_PATH)
        con = sqlite3.connect(config.SQLITE_PATH)
    con.row_factory = sqlite3.Row
    con.execute("PRAGMA foreign_keys = ON")
    try:
        con.execute("PRAGMA trusted_schema = ON")   # lets triggers call app_user()
    except sqlite3.Error:
        pass
    con.create_function("app_user", 0, _app_user)
    if not readonly and first_run:
        with open(config.SQLITE_SCHEMA, encoding="utf-8") as f:
            con.executescript(f.read())
    return con


def get_db():
    if "db" not in g:
        if is_mysql():
            con = _connect_mysql(config.APP_USER, config.APP_PASSWORD)
            cur = con.cursor()
            cur.execute("SET @app_user = %s", (_app_user() or "anonymous",))  # read by the audit triggers
            cur.close()
            g.db = con
        else:
            g.db = _connect_sqlite()
    return g.db


def get_report_db():
    if "report_db" not in g:
        g.report_db = (_connect_mysql(config.REPORT_USER, config.REPORT_PASSWORD)
                       if is_mysql() else _connect_sqlite(readonly=True))
    return g.report_db


def close_db(_exc=None):
    for key in ("db", "report_db"):
        con = g.pop(key, None)
        if con is not None:
            try:
                con.close()
            except Exception:
                pass


# ------------------------------------------------------------------ helpers
def _message(e):
    return getattr(e, "msg", None) or str(e)


def _wrap(e):
    msg = _message(e)
    rule = getattr(e, "sqlstate", None) == "45000" or (
        isinstance(e, sqlite3.IntegrityError) and "constraint failed" not in msg)
    return DBError(msg, rule)


def _literal(v):
    if v is None:
        return "NULL"
    if isinstance(v, (int, float, Decimal)):
        return str(v)
    return "'" + str(v).replace("'", "''") + "'"


def log_sql(text):
    QUERY_LOG.appendleft((datetime.now().strftime("%H:%M:%S"), " ".join(str(text).split())))


def _log(sql, params):
    if not params:
        return log_sql(sql)
    parts = sql.split("%s")
    shown = parts[0]
    for p, rest in zip(params, parts[1:]):
        shown += _literal(p) + rest
    log_sql(shown)


def _run(cur, sql, params):
    if params:
        cur.execute(sql if is_mysql() else sql.replace("%s", "?"), tuple(params))
    else:
        cur.execute(sql)   # sent as-is so a literal % is never treated as a placeholder


def _clean(v):
    return v.decode() if isinstance(v, (bytes, bytearray)) else v


def _close(cur):
    try:
        cur.close()
    except Exception:
        pass


def _cursor(con):
    return con.cursor(dictionary=True) if is_mysql() else con.cursor()


def query(sql, params=(), one=False, readonly=False):
    """SELECT -> list of dicts (or one dict / None with one=True)."""
    _log(sql, params)
    con = get_report_db() if readonly else get_db()
    cur = _cursor(con)
    try:
        _run(cur, sql, params)
        rows = [{k: _clean(v) for k, v in dict(r).items()} for r in cur.fetchall()] if cur.description else []
    except Exception as e:
        raise _wrap(e) from e
    finally:
        _close(cur)
    if one:
        return rows[0] if rows else None
    return rows


def execute(sql, params=(), commit=True):
    """INSERT / UPDATE / DELETE -> lastrowid. Rolls back on error."""
    _log(sql, params)
    con = get_db()
    cur = _cursor(con)
    try:
        _run(cur, sql, params)
        last_id = cur.lastrowid
        if commit:
            con.commit()
        return last_id
    except Exception as e:
        con.rollback()
        raise _wrap(e) from e
    finally:
        _close(cur)


def call_proc(name, args, shown_args):
    """MySQL only: CALL a stored procedure and return its arguments (OUT values filled in)."""
    log_sql(f"CALL {name}({', '.join(shown_args)})")
    con = get_db()
    cur = con.cursor()
    try:
        result = cur.callproc(name, tuple(args))
        con.commit()
        return [_clean(v) for v in result]
    except Exception as e:
        con.rollback()
        raise _wrap(e) from e
    finally:
        _close(cur)


def begin_immediate():
    """SQLite only: take the write lock now (SQLite's equivalent of SELECT ... FOR UPDATE)."""
    con = get_db()
    if con.in_transaction:
        con.commit()
    log_sql("BEGIN IMMEDIATE")
    con.execute("BEGIN IMMEDIATE")


def commit():
    con = g.get("db")
    if con is not None:
        con.commit()


def rollback():
    for key in ("db", "report_db"):
        con = g.get(key)
        if con is not None:
            try:
                con.rollback()
            except Exception:
                pass


def to_date(value):
    """MySQL returns datetime.date, SQLite returns 'YYYY-MM-DD' strings."""
    if value is None or (isinstance(value, date) and not isinstance(value, datetime)):
        return value
    if isinstance(value, datetime):
        return value.date()
    return datetime.strptime(str(value)[:10], "%Y-%m-%d").date()
