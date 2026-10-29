-- =====================================================================
--  LIBRARY MANAGEMENT SYSTEM v2 - SQLite version (backup mode only)
--  Same tables, views and triggers as the MySQL script. SQLite has no
--  stored procedures or user accounts: the app runs the procedure steps
--  in one BEGIN IMMEDIATE transaction and uses a read-only connection.
-- =====================================================================
PRAGMA foreign_keys = ON;

CREATE TABLE Member_Type (
  member_type VARCHAR(20) PRIMARY KEY,
  max_books INT NOT NULL CHECK (max_books BETWEEN 1 AND 20),
  loan_days INT NOT NULL CHECK (loan_days BETWEEN 1 AND 90),
  fine_per_day DECIMAL(6,2) NOT NULL CHECK (fine_per_day >= 0));
CREATE TABLE Category (category_id INTEGER PRIMARY KEY AUTOINCREMENT, category_name VARCHAR(50) NOT NULL UNIQUE);
CREATE TABLE Publisher (publisher_id INTEGER PRIMARY KEY AUTOINCREMENT, publisher_name VARCHAR(100) NOT NULL UNIQUE, city VARCHAR(50));
CREATE TABLE Author (author_id INTEGER PRIMARY KEY AUTOINCREMENT, author_name VARCHAR(100) NOT NULL UNIQUE);
CREATE TABLE Book (
  book_id INTEGER PRIMARY KEY AUTOINCREMENT, isbn VARCHAR(13) NOT NULL UNIQUE, title VARCHAR(200) NOT NULL,
  category_id INT REFERENCES Category(category_id) ON DELETE SET NULL,
  publisher_id INT REFERENCES Publisher(publisher_id) ON DELETE SET NULL,
  publish_year INT, shelf_location VARCHAR(20));
CREATE INDEX idx_book_title ON Book(title);
CREATE TABLE Book_Author (
  book_id INT REFERENCES Book(book_id) ON DELETE CASCADE,
  author_id INT REFERENCES Author(author_id) ON DELETE CASCADE,
  PRIMARY KEY (book_id, author_id));
CREATE TABLE Book_Copy (
  copy_id INTEGER PRIMARY KEY AUTOINCREMENT,
  book_id INT NOT NULL REFERENCES Book(book_id) ON DELETE CASCADE,
  barcode VARCHAR(20) NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'Available' CHECK (status IN ('Available','Issued','Withdrawn')),
  added_on DATE NOT NULL DEFAULT (date('now','localtime')));
CREATE INDEX idx_copy_book_status ON Book_Copy(book_id, status);
CREATE TABLE Member (
  member_id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR(100) NOT NULL,
  member_type VARCHAR(20) NOT NULL DEFAULT 'Student' REFERENCES Member_Type(member_type),
  email VARCHAR(100) NOT NULL UNIQUE, phone VARCHAR(15),
  join_date DATE NOT NULL DEFAULT (date('now','localtime')));
CREATE TABLE Librarian (
  librarian_id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR(100) NOT NULL,
  username VARCHAR(50) NOT NULL UNIQUE, password_hash VARCHAR(255) NOT NULL,
  role TEXT NOT NULL DEFAULT 'Librarian' CHECK (role IN ('Admin','Librarian')));
CREATE TABLE Issue (
  issue_id INTEGER PRIMARY KEY AUTOINCREMENT,
  copy_id INT NOT NULL REFERENCES Book_Copy(copy_id),
  member_id INT NOT NULL REFERENCES Member(member_id),
  librarian_id INT REFERENCES Librarian(librarian_id) ON DELETE SET NULL,
  issue_date DATE NOT NULL, due_date DATE NOT NULL, return_date DATE NULL,
  CHECK (due_date >= issue_date),
  CHECK (return_date IS NULL OR return_date >= issue_date));
CREATE INDEX idx_issue_member_open ON Issue(member_id, return_date);
CREATE TABLE Fine (
  fine_id INTEGER PRIMARY KEY AUTOINCREMENT,
  issue_id INT NOT NULL UNIQUE REFERENCES Issue(issue_id) ON DELETE CASCADE,
  amount DECIMAL(8,2) NOT NULL CHECK (amount >= 0),
  paid BOOLEAN NOT NULL DEFAULT 0, paid_date DATE NULL);
CREATE TABLE Reservation (
  reservation_id INTEGER PRIMARY KEY AUTOINCREMENT,
  book_id INT NOT NULL REFERENCES Book(book_id) ON DELETE CASCADE,
  member_id INT NOT NULL REFERENCES Member(member_id) ON DELETE CASCADE,
  reservation_date DATE NOT NULL DEFAULT (date('now','localtime')),
  status TEXT NOT NULL DEFAULT 'Pending' CHECK (status IN ('Pending','Fulfilled','Cancelled')));
CREATE TABLE Audit_Log (
  audit_id INTEGER PRIMARY KEY AUTOINCREMENT,
  table_name VARCHAR(30) NOT NULL, record_id VARCHAR(30) NOT NULL,
  action TEXT NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE')),
  old_data JSON NULL, new_data JSON NULL, changed_by VARCHAR(100) NOT NULL,
  changed_at DATETIME NOT NULL DEFAULT (datetime('now','localtime')));
CREATE INDEX idx_audit_table_time ON Audit_Log(table_name, changed_at);

CREATE VIEW v_book_catalog AS
SELECT b.book_id, b.isbn, b.title, b.category_id, c.category_name,
       b.publisher_id, p.publisher_name, b.publish_year, b.shelf_location,
       (SELECT COUNT(*) FROM Book_Copy bc WHERE bc.book_id = b.book_id AND bc.status <> 'Withdrawn') AS total_copies,
       (SELECT COUNT(*) FROM Book_Copy bc WHERE bc.book_id = b.book_id AND bc.status = 'Available') AS available_copies,
       (SELECT GROUP_CONCAT(a.author_name, ', ') FROM Book_Author ba JOIN Author a ON a.author_id = ba.author_id
         WHERE ba.book_id = b.book_id) AS authors
FROM Book b LEFT JOIN Category c ON c.category_id = b.category_id
LEFT JOIN Publisher p ON p.publisher_id = b.publisher_id;

CREATE VIEW v_loans AS
SELECT i.issue_id, i.copy_id, bc.barcode, bc.book_id, b.title,
       i.member_id, m.name AS member_name, m.member_type,
       i.librarian_id, i.issue_date, i.due_date, i.return_date
FROM Issue i JOIN Book_Copy bc ON bc.copy_id = i.copy_id
JOIN Book b ON b.book_id = bc.book_id JOIN Member m ON m.member_id = i.member_id;

CREATE VIEW v_overdue_books AS
SELECT l.issue_id, l.member_id, l.member_name, l.book_id, l.title, l.barcode, l.issue_date, l.due_date,
       CAST(julianday(date('now','localtime')) - julianday(l.due_date) AS INT) AS days_late,
       CAST(julianday(date('now','localtime')) - julianday(l.due_date) AS INT) * t.fine_per_day AS fine_so_far
FROM v_loans l JOIN Member_Type t ON t.member_type = l.member_type
WHERE l.return_date IS NULL AND l.due_date < date('now','localtime');

CREATE VIEW v_due_soon AS
SELECT l.issue_id, l.member_id, l.member_name, m.email, l.title, l.barcode, l.due_date,
       CAST(julianday(l.due_date) - julianday(date('now','localtime')) AS INT) AS days_left
FROM v_loans l JOIN Member m ON m.member_id = l.member_id
WHERE l.return_date IS NULL
  AND l.due_date BETWEEN date('now','localtime') AND date('now','localtime','+7 days');

-- circulation triggers
CREATE TRIGGER trg_issue_before_insert BEFORE INSERT ON Issue
WHEN COALESCE((SELECT status FROM Book_Copy WHERE copy_id = NEW.copy_id), '') <> 'Available'
BEGIN SELECT RAISE(ABORT, 'This copy is not on the shelf.'); END;

CREATE TRIGGER trg_issue_after_insert AFTER INSERT ON Issue
BEGIN UPDATE Book_Copy SET status = 'Issued' WHERE copy_id = NEW.copy_id; END;

CREATE TRIGGER trg_issue_after_update AFTER UPDATE OF return_date ON Issue
WHEN OLD.return_date IS NULL AND NEW.return_date IS NOT NULL
BEGIN
  UPDATE Book_Copy SET status = 'Available' WHERE copy_id = NEW.copy_id;
  INSERT INTO Fine (issue_id, amount)
  SELECT NEW.issue_id, CAST(julianday(NEW.return_date) - julianday(NEW.due_date) AS INT) * t.fine_per_day
  FROM Member m JOIN Member_Type t ON t.member_type = m.member_type
  WHERE m.member_id = NEW.member_id AND NEW.return_date > NEW.due_date AND t.fine_per_day > 0;
END;

-- audit triggers (app_user() is a function the app registers on each connection)
CREATE TRIGGER trg_book_audit_insert AFTER INSERT ON Book BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, new_data, changed_by)
  VALUES ('Book', NEW.book_id, 'INSERT',
    json_object('isbn', NEW.isbn, 'title', NEW.title, 'category_id', NEW.category_id, 'publisher_id', NEW.publisher_id,
                'publish_year', NEW.publish_year, 'shelf_location', NEW.shelf_location),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_book_audit_update AFTER UPDATE ON Book
WHEN OLD.isbn IS NOT NEW.isbn OR OLD.title IS NOT NEW.title OR OLD.category_id IS NOT NEW.category_id
  OR OLD.publisher_id IS NOT NEW.publisher_id OR OLD.publish_year IS NOT NEW.publish_year
  OR OLD.shelf_location IS NOT NEW.shelf_location
BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES ('Book', NEW.book_id, 'UPDATE',
    json_object('isbn', OLD.isbn, 'title', OLD.title, 'category_id', OLD.category_id, 'publisher_id', OLD.publisher_id,
                'publish_year', OLD.publish_year, 'shelf_location', OLD.shelf_location),
    json_object('isbn', NEW.isbn, 'title', NEW.title, 'category_id', NEW.category_id, 'publisher_id', NEW.publisher_id,
                'publish_year', NEW.publish_year, 'shelf_location', NEW.shelf_location),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_book_audit_delete AFTER DELETE ON Book BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, old_data, changed_by)
  VALUES ('Book', OLD.book_id, 'DELETE',
    json_object('isbn', OLD.isbn, 'title', OLD.title, 'category_id', OLD.category_id, 'publisher_id', OLD.publisher_id,
                'publish_year', OLD.publish_year, 'shelf_location', OLD.shelf_location),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_member_audit_insert AFTER INSERT ON Member BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, new_data, changed_by)
  VALUES ('Member', NEW.member_id, 'INSERT',
    json_object('name', NEW.name, 'member_type', NEW.member_type, 'email', NEW.email, 'phone', NEW.phone),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_member_audit_update AFTER UPDATE ON Member
WHEN OLD.name IS NOT NEW.name OR OLD.member_type IS NOT NEW.member_type OR OLD.email IS NOT NEW.email OR OLD.phone IS NOT NEW.phone
BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES ('Member', NEW.member_id, 'UPDATE',
    json_object('name', OLD.name, 'member_type', OLD.member_type, 'email', OLD.email, 'phone', OLD.phone),
    json_object('name', NEW.name, 'member_type', NEW.member_type, 'email', NEW.email, 'phone', NEW.phone),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_member_audit_delete AFTER DELETE ON Member BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, old_data, changed_by)
  VALUES ('Member', OLD.member_id, 'DELETE',
    json_object('name', OLD.name, 'member_type', OLD.member_type, 'email', OLD.email, 'phone', OLD.phone),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_fine_audit_update AFTER UPDATE ON Fine
WHEN OLD.paid IS NOT NEW.paid OR OLD.amount IS NOT NEW.amount
BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES ('Fine', NEW.fine_id, 'UPDATE',
    json_object('amount', OLD.amount, 'paid', OLD.paid, 'paid_date', OLD.paid_date),
    json_object('amount', NEW.amount, 'paid', NEW.paid, 'paid_date', NEW.paid_date),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_member_type_audit_update AFTER UPDATE ON Member_Type
WHEN OLD.max_books IS NOT NEW.max_books OR OLD.loan_days IS NOT NEW.loan_days OR OLD.fine_per_day IS NOT NEW.fine_per_day
BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES ('Member_Type', NEW.member_type, 'UPDATE',
    json_object('max_books', OLD.max_books, 'loan_days', OLD.loan_days, 'fine_per_day', OLD.fine_per_day),
    json_object('max_books', NEW.max_books, 'loan_days', NEW.loan_days, 'fine_per_day', NEW.fine_per_day),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_librarian_audit_insert AFTER INSERT ON Librarian BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, new_data, changed_by)
  VALUES ('Librarian', NEW.librarian_id, 'INSERT',
    json_object('name', NEW.name, 'username', NEW.username, 'role', NEW.role),
    COALESCE(app_user(), 'system'));
END;
CREATE TRIGGER trg_librarian_audit_update AFTER UPDATE ON Librarian
WHEN OLD.name IS NOT NEW.name OR OLD.role IS NOT NEW.role OR OLD.password_hash IS NOT NEW.password_hash
BEGIN
  INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES ('Librarian', NEW.librarian_id, 'UPDATE',
    json_object('name', OLD.name, 'role', OLD.role),
    json_object('name', NEW.name, 'role', NEW.role,
                'password_changed', CASE WHEN OLD.password_hash IS NEW.password_hash THEN 'no' ELSE 'yes' END),
    COALESCE(app_user(), 'system'));
END;

INSERT INTO Member_Type (member_type, max_books, loan_days, fine_per_day) VALUES
 ('Student', 3, 14, 2.00),
 ('Faculty', 6, 30, 1.00);
INSERT INTO Category (category_name) VALUES ('Computer Science'), ('Mathematics'), ('Electronics'), ('Fiction'), ('Management');
INSERT INTO Publisher (publisher_name, city) VALUES
 ('Pearson', 'New Delhi'),
 ('McGraw Hill', 'Chennai'),
 ('MIT Press', 'Cambridge'),
 ('Penguin', 'Gurugram'),
 ('Khanna Publishers', 'New Delhi');
INSERT INTO Author (author_name) VALUES
 ('Abraham Silberschatz'),
 ('Henry F. Korth'),
 ('S. Sudarshan'),
 ('Ramez Elmasri'),
 ('Shamkant Navathe'),
 ('Thomas H. Cormen'),
 ('B. S. Grewal'),
 ('R. K. Narayan'),
 ('Robert C. Martin'),
 ('Morris Mano'),
 ('Philip Kotler'),
 ('Andrew S. Tanenbaum'),
 ('Peter B. Galvin');
INSERT INTO Book (isbn, title, category_id, publisher_id, publish_year, shelf_location) VALUES
 ('9789332901384', 'Database System Concepts', 1, 2, 2019, 'CS-A1'),
 ('9789332582705', 'Fundamentals of Database Systems', 1, 1, 2017, 'CS-A2'),
 ('9780262046305', 'Introduction to Algorithms', 1, 3, 2022, 'CS-B1'),
 ('9788174091955', 'Higher Engineering Mathematics', 2, 5, 2015, 'MA-A1'),
 ('9780143039648', 'Malgudi Days', 4, 4, 2006, 'FI-C3'),
 ('9780132350884', 'Clean Code', 1, 1, 2008, 'CS-B4'),
 ('9789332542877', 'Digital Design', 3, 1, 2016, 'EC-A2'),
 ('9789332587403', 'Marketing Management', 5, 1, 2017, 'MG-A1'),
 ('9789332518742', 'Computer Networks', 1, 1, 2013, 'CS-C1'),
 ('9781119800361', 'Operating System Concepts', 1, 1, 2021, 'CS-C2');
INSERT INTO Book_Author (book_id, author_id) VALUES (1, 1), (1, 2), (1, 3), (2, 4), (2, 5), (3, 6), (4, 7), (5, 8), (6, 9), (7, 10), (8, 11), (9, 12), (10, 1), (10, 13);
-- one row per physical copy; barcode = LIB<book id>-<copy no>
INSERT INTO Book_Copy (book_id, barcode, added_on) VALUES
 (1, 'LIB0001-01', date('now','localtime','-177 days')),
 (1, 'LIB0001-02', date('now','localtime','-177 days')),
 (1, 'LIB0001-03', date('now','localtime','-177 days')),
 (1, 'LIB0001-04', date('now','localtime','-177 days')),
 (1, 'LIB0001-05', date('now','localtime','-177 days')),
 (2, 'LIB0002-01', date('now','localtime','-177 days')),
 (2, 'LIB0002-02', date('now','localtime','-177 days')),
 (2, 'LIB0002-03', date('now','localtime','-177 days')),
 (3, 'LIB0003-01', date('now','localtime','-177 days')),
 (3, 'LIB0003-02', date('now','localtime','-177 days')),
 (3, 'LIB0003-03', date('now','localtime','-177 days')),
 (4, 'LIB0004-01', date('now','localtime','-177 days')),
 (4, 'LIB0004-02', date('now','localtime','-177 days')),
 (4, 'LIB0004-03', date('now','localtime','-177 days')),
 (4, 'LIB0004-04', date('now','localtime','-177 days')),
 (5, 'LIB0005-01', date('now','localtime','-177 days')),
 (5, 'LIB0005-02', date('now','localtime','-177 days')),
 (6, 'LIB0006-01', date('now','localtime','-177 days')),
 (6, 'LIB0006-02', date('now','localtime','-177 days')),
 (7, 'LIB0007-01', date('now','localtime','-177 days')),
 (7, 'LIB0007-02', date('now','localtime','-177 days')),
 (8, 'LIB0008-01', date('now','localtime','-177 days')),
 (8, 'LIB0008-02', date('now','localtime','-177 days')),
 (9, 'LIB0009-01', date('now','localtime','-177 days')),
 (9, 'LIB0009-02', date('now','localtime','-177 days')),
 (9, 'LIB0009-03', date('now','localtime','-177 days')),
 (10, 'LIB0010-01', date('now','localtime','-177 days')),
 (10, 'LIB0010-02', date('now','localtime','-177 days'));
UPDATE Book_Copy SET status = 'Withdrawn' WHERE barcode = 'LIB0004-04';
INSERT INTO Member (name, member_type, email, phone, join_date) VALUES
 ('Arun Kumar', 'Student', 'arun.k@univ.edu', '9876543210', date('now','localtime','-163 days')),
 ('Priya Sharma', 'Student', 'priya.s@univ.edu', '9876501234', date('now','localtime','-163 days')),
 ('Dr. Meena R', 'Faculty', 'meena.r@univ.edu', '9840012345', date('now','localtime','-177 days')),
 ('Karthik S', 'Student', 'karthik.s@univ.edu', '9003412345', date('now','localtime','-158 days')),
 ('Divya Nair', 'Student', 'divya.n@univ.edu', '9884455667', date('now','localtime','-146 days')),
 ('Prof. Suresh Iyer', 'Faculty', 'suresh.i@univ.edu', '9841122334', date('now','localtime','-177 days')),
 ('Ananya Rao', 'Student', 'ananya.r@univ.edu', '9790011223', date('now','localtime','-138 days')),
 ('Mohammed Farhan', 'Student', 'farhan.m@univ.edu', '9962233445', date('now','localtime','-136 days'));
-- Staff logins:  admin / admin123 (Admin)   ravi / lib123 (Librarian)
INSERT INTO Librarian (name, username, password_hash, role) VALUES
 ('Lakshmi N', 'admin', 'pbkdf2:sha256:1000000$IzaHoGGVWHq38DNS$ebb5c10564970e4dbb744ea90ab8323f5a6e10567887533ff9c3bae19fde4505', 'Admin'),
 ('Ravi Kumar', 'ravi', 'pbkdf2:sha256:1000000$njzKa61FQsp1iTAA$6b7e59874f29c5481f304c653d4933c04dc206b0e815d89e17c913cd37f76992', 'Librarian');
-- Loan history, replayed in date order so the triggers keep copies and fines correct.
-- Dates are relative to the day you import, so the demo always looks the same
-- (e.g. Arun's loan is always exactly 10 days overdue).
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 2, 1, date('now','localtime','-144 days'), date('now','localtime','-130 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 1, 2, date('now','localtime','-142 days'), date('now','localtime','-128 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (12, 3, 1, date('now','localtime','-138 days'), date('now','localtime','-108 days'));
UPDATE Issue SET return_date = date('now','localtime','-133 days') WHERE issue_id = 1;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (18, 4, 2, date('now','localtime','-130 days'), date('now','localtime','-116 days'));
UPDATE Issue SET return_date = date('now','localtime','-126 days') WHERE issue_id = 2;
UPDATE Fine SET paid = 1, paid_date = date('now','localtime','-126 days') WHERE issue_id = 2;
UPDATE Issue SET return_date = date('now','localtime','-118 days') WHERE issue_id = 4;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 5, 1, date('now','localtime','-116 days'), date('now','localtime','-102 days'));
UPDATE Issue SET return_date = date('now','localtime','-115 days') WHERE issue_id = 3;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (24, 7, 2, date('now','localtime','-114 days'), date('now','localtime','-100 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (6, 6, 1, date('now','localtime','-109 days'), date('now','localtime','-79 days'));
UPDATE Issue SET return_date = date('now','localtime','-105 days') WHERE issue_id = 5;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 8, 2, date('now','localtime','-102 days'), date('now','localtime','-88 days'));
UPDATE Issue SET return_date = date('now','localtime','-97 days') WHERE issue_id = 6;
UPDATE Fine SET paid = 1, paid_date = date('now','localtime','-97 days') WHERE issue_id = 6;
UPDATE Issue SET return_date = date('now','localtime','-89 days') WHERE issue_id = 8;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (20, 2, 1, date('now','localtime','-86 days'), date('now','localtime','-72 days'));
UPDATE Issue SET return_date = date('now','localtime','-86 days') WHERE issue_id = 7;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 1, 2, date('now','localtime','-84 days'), date('now','localtime','-70 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (27, 4, 1, date('now','localtime','-81 days'), date('now','localtime','-67 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (16, 5, 2, date('now','localtime','-77 days'), date('now','localtime','-63 days'));
UPDATE Issue SET return_date = date('now','localtime','-75 days') WHERE issue_id = 9;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (22, 3, 1, date('now','localtime','-73 days'), date('now','localtime','-43 days'));
UPDATE Issue SET return_date = date('now','localtime','-71 days') WHERE issue_id = 10;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 7, 2, date('now','localtime','-67 days'), date('now','localtime','-53 days'));
UPDATE Issue SET return_date = date('now','localtime','-67 days') WHERE issue_id = 12;
UPDATE Issue SET return_date = date('now','localtime','-62 days') WHERE issue_id = 11;
UPDATE Fine SET paid = 1, paid_date = date('now','localtime','-62 days') WHERE issue_id = 11;
UPDATE Issue SET return_date = date('now','localtime','-55 days') WHERE issue_id = 14;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (18, 8, 1, date('now','localtime','-54 days'), date('now','localtime','-40 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 1, 2, date('now','localtime','-53 days'), date('now','localtime','-39 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (24, 6, 1, date('now','localtime','-51 days'), date('now','localtime','-21 days'));
UPDATE Issue SET return_date = date('now','localtime','-51 days') WHERE issue_id = 13;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 2, 2, date('now','localtime','-46 days'), date('now','localtime','-32 days'));
UPDATE Issue SET return_date = date('now','localtime','-42 days') WHERE issue_id = 15;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (20, 4, 1, date('now','localtime','-36 days'), date('now','localtime','-22 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (12, 3, 1, date('now','localtime','-36 days'), date('now','localtime','-6 days'));
UPDATE Issue SET return_date = date('now','localtime','-36 days') WHERE issue_id = 16;
UPDATE Fine SET paid = 1, paid_date = date('now','localtime','-36 days') WHERE issue_id = 16;
UPDATE Issue SET return_date = date('now','localtime','-34 days') WHERE issue_id = 18;
UPDATE Issue SET return_date = date('now','localtime','-26 days') WHERE issue_id = 17;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (27, 5, 2, date('now','localtime','-24 days'), date('now','localtime','-10 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 1, 1, date('now','localtime','-24 days'), date('now','localtime','-10 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (13, 7, 1, date('now','localtime','-23 days'), date('now','localtime','-9 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (6, 8, 2, date('now','localtime','-20 days'), date('now','localtime','-6 days'));
UPDATE Issue SET return_date = date('now','localtime','-18 days') WHERE issue_id = 19;
UPDATE Issue SET return_date = date('now','localtime','-15 days') WHERE issue_id = 21;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (2, 6, 2, date('now','localtime','-13 days'), date('now','localtime','+17 days'));
UPDATE Issue SET return_date = date('now','localtime','-11 days') WHERE issue_id = 23;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (18, 7, 1, date('now','localtime','-9 days'), date('now','localtime','+5 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 2, 2, date('now','localtime','-7 days'), date('now','localtime','+7 days'));
UPDATE Issue SET return_date = date('now','localtime','-7 days') WHERE issue_id = 24;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (19, 8, 2, date('now','localtime','-5 days'), date('now','localtime','+9 days'));
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (22, 5, 1, date('now','localtime','-3 days'), date('now','localtime','+11 days'));
INSERT INTO Reservation (book_id, member_id, reservation_date, status) VALUES
 (6, 5, date('now','localtime','-4 days'), 'Pending'),
 (9, 1, date('now','localtime','-2 days'), 'Pending'),
 (5, 4, date('now','localtime','-17 days'), 'Cancelled');
-- start the audit log empty: only changes made through the app are recorded
DELETE FROM Audit_Log;

