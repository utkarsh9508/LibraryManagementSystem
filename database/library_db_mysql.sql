-- =====================================================================
--  LIBRARY MANAGEMENT SYSTEM  v2  -  MySQL 8.0
--  Run ONCE as root:  MySQL Workbench -> File -> Open SQL Script -> lightning icon
--                 or  mysql -u root -p < database/library_db_mysql.sql
--  Creates: 13 tables, 4 views, 1 function, 2 stored procedures,
--           13 triggers, 2 least-privilege MySQL users, sample data.
-- =====================================================================
DROP DATABASE IF EXISTS library_db;
CREATE DATABASE library_db CHARACTER SET utf8mb4;
USE library_db;

-- ---------------------------------------------------------------------
-- Rules per member type (removes the transitive dependency
-- member_type -> max_books that v1 stored inside Member)
-- ---------------------------------------------------------------------
CREATE TABLE Member_Type (
    member_type  VARCHAR(20) PRIMARY KEY,
    max_books    INT          NOT NULL CHECK (max_books BETWEEN 1 AND 20),
    loan_days    INT          NOT NULL CHECK (loan_days BETWEEN 1 AND 90),
    fine_per_day DECIMAL(6,2) NOT NULL CHECK (fine_per_day >= 0)
);

CREATE TABLE Category (
    category_id   INT AUTO_INCREMENT PRIMARY KEY,
    category_name VARCHAR(50) NOT NULL UNIQUE
);

CREATE TABLE Publisher (
    publisher_id   INT AUTO_INCREMENT PRIMARY KEY,
    publisher_name VARCHAR(100) NOT NULL UNIQUE,
    city           VARCHAR(50)
);

CREATE TABLE Author (
    author_id   INT AUTO_INCREMENT PRIMARY KEY,
    author_name VARCHAR(100) NOT NULL UNIQUE
);

-- A title. Physical copies live in Book_Copy.
CREATE TABLE Book (
    book_id        INT AUTO_INCREMENT PRIMARY KEY,
    isbn           VARCHAR(13)  NOT NULL UNIQUE,
    title          VARCHAR(200) NOT NULL,
    category_id    INT,
    publisher_id   INT,
    publish_year   INT,
    shelf_location VARCHAR(20),
    CONSTRAINT fk_book_category  FOREIGN KEY (category_id)  REFERENCES Category(category_id)   ON DELETE SET NULL,
    CONSTRAINT fk_book_publisher FOREIGN KEY (publisher_id) REFERENCES Publisher(publisher_id) ON DELETE SET NULL
);
CREATE INDEX idx_book_title ON Book(title);

CREATE TABLE Book_Author (
    book_id   INT,
    author_id INT,
    PRIMARY KEY (book_id, author_id),
    FOREIGN KEY (book_id)   REFERENCES Book(book_id)     ON DELETE CASCADE,
    FOREIGN KEY (author_id) REFERENCES Author(author_id) ON DELETE CASCADE
);

-- One row per physical copy on the shelf
CREATE TABLE Book_Copy (
    copy_id  INT AUTO_INCREMENT PRIMARY KEY,
    book_id  INT         NOT NULL,
    barcode  VARCHAR(20) NOT NULL UNIQUE,
    status   ENUM('Available','Issued','Withdrawn') NOT NULL DEFAULT 'Available',
    added_on DATE        NOT NULL DEFAULT (CURRENT_DATE),
    CONSTRAINT fk_copy_book FOREIGN KEY (book_id) REFERENCES Book(book_id) ON DELETE CASCADE
);
CREATE INDEX idx_copy_book_status ON Book_Copy(book_id, status);

CREATE TABLE Member (
    member_id   INT AUTO_INCREMENT PRIMARY KEY,
    name        VARCHAR(100) NOT NULL,
    member_type VARCHAR(20)  NOT NULL DEFAULT 'Student',
    email       VARCHAR(100) NOT NULL UNIQUE,
    phone       VARCHAR(15),
    join_date   DATE NOT NULL DEFAULT (CURRENT_DATE),
    CONSTRAINT fk_member_type FOREIGN KEY (member_type) REFERENCES Member_Type(member_type)
);

CREATE TABLE Librarian (
    librarian_id  INT AUTO_INCREMENT PRIMARY KEY,
    name          VARCHAR(100) NOT NULL,
    username      VARCHAR(50)  NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    role          ENUM('Admin','Librarian') NOT NULL DEFAULT 'Librarian'
);

-- One row per loan of one copy
CREATE TABLE Issue (
    issue_id     INT AUTO_INCREMENT PRIMARY KEY,
    copy_id      INT  NOT NULL,
    member_id    INT  NOT NULL,
    librarian_id INT,
    issue_date   DATE NOT NULL,
    due_date     DATE NOT NULL,
    return_date  DATE NULL,
    CONSTRAINT fk_issue_copy      FOREIGN KEY (copy_id)      REFERENCES Book_Copy(copy_id),
    CONSTRAINT fk_issue_member    FOREIGN KEY (member_id)    REFERENCES Member(member_id),
    CONSTRAINT fk_issue_librarian FOREIGN KEY (librarian_id) REFERENCES Librarian(librarian_id) ON DELETE SET NULL,
    CONSTRAINT chk_due    CHECK (due_date >= issue_date),
    CONSTRAINT chk_return CHECK (return_date IS NULL OR return_date >= issue_date)
);
CREATE INDEX idx_issue_member_open ON Issue(member_id, return_date);

CREATE TABLE Fine (
    fine_id   INT AUTO_INCREMENT PRIMARY KEY,
    issue_id  INT NOT NULL UNIQUE,
    amount    DECIMAL(8,2) NOT NULL CHECK (amount >= 0),
    paid      BOOLEAN NOT NULL DEFAULT FALSE,
    paid_date DATE NULL,
    FOREIGN KEY (issue_id) REFERENCES Issue(issue_id) ON DELETE CASCADE
);

CREATE TABLE Reservation (
    reservation_id   INT AUTO_INCREMENT PRIMARY KEY,
    book_id          INT  NOT NULL,
    member_id        INT  NOT NULL,
    reservation_date DATE NOT NULL DEFAULT (CURRENT_DATE),
    status           ENUM('Pending','Fulfilled','Cancelled') NOT NULL DEFAULT 'Pending',
    FOREIGN KEY (book_id)   REFERENCES Book(book_id)     ON DELETE CASCADE,
    FOREIGN KEY (member_id) REFERENCES Member(member_id) ON DELETE CASCADE
);

-- Written only by triggers. The app user has SELECT on it and nothing else.
CREATE TABLE Audit_Log (
    audit_id   BIGINT AUTO_INCREMENT PRIMARY KEY,
    table_name VARCHAR(30)  NOT NULL,
    record_id  VARCHAR(30)  NOT NULL,
    action     ENUM('INSERT','UPDATE','DELETE') NOT NULL,
    old_data   JSON NULL,
    new_data   JSON NULL,
    changed_by VARCHAR(100) NOT NULL,
    changed_at DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_audit_table_time ON Audit_Log(table_name, changed_at);

-- =====================================================================
--  VIEWS
-- =====================================================================
CREATE VIEW v_book_catalog AS
SELECT b.book_id, b.isbn, b.title, b.category_id, c.category_name,
       b.publisher_id, p.publisher_name, b.publish_year, b.shelf_location,
       (SELECT COUNT(*) FROM Book_Copy bc WHERE bc.book_id = b.book_id AND bc.status <> 'Withdrawn') AS total_copies,
       (SELECT COUNT(*) FROM Book_Copy bc WHERE bc.book_id = b.book_id AND bc.status = 'Available')  AS available_copies,
       (SELECT GROUP_CONCAT(a.author_name ORDER BY a.author_name SEPARATOR ', ')
          FROM Book_Author ba JOIN Author a ON a.author_id = ba.author_id
         WHERE ba.book_id = b.book_id) AS authors
FROM Book b
LEFT JOIN Category  c ON c.category_id  = b.category_id
LEFT JOIN Publisher p ON p.publisher_id = b.publisher_id;

CREATE VIEW v_loans AS
SELECT i.issue_id, i.copy_id, bc.barcode, bc.book_id, b.title,
       i.member_id, m.name AS member_name, m.member_type,
       i.librarian_id, i.issue_date, i.due_date, i.return_date
FROM Issue i
JOIN Book_Copy bc ON bc.copy_id  = i.copy_id
JOIN Book      b  ON b.book_id   = bc.book_id
JOIN Member    m  ON m.member_id = i.member_id;

CREATE VIEW v_overdue_books AS
SELECT l.issue_id, l.member_id, l.member_name, l.book_id, l.title, l.barcode,
       l.issue_date, l.due_date,
       DATEDIFF(CURRENT_DATE, l.due_date)                  AS days_late,
       DATEDIFF(CURRENT_DATE, l.due_date) * t.fine_per_day AS fine_so_far
FROM v_loans l
JOIN Member_Type t ON t.member_type = l.member_type
WHERE l.return_date IS NULL AND l.due_date < CURRENT_DATE;

CREATE VIEW v_due_soon AS
SELECT l.issue_id, l.member_id, l.member_name, m.email, l.title, l.barcode, l.due_date,
       DATEDIFF(l.due_date, CURRENT_DATE) AS days_left
FROM v_loans l
JOIN Member m ON m.member_id = l.member_id
WHERE l.return_date IS NULL
  AND l.due_date BETWEEN CURRENT_DATE AND CURRENT_DATE + INTERVAL 7 DAY;

DELIMITER $$

-- =====================================================================
--  STORED FUNCTION
-- =====================================================================
CREATE FUNCTION fn_member_dues(p_member_id INT)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    DECLARE v_dues DECIMAL(10,2);
    SELECT COALESCE(SUM(f.amount), 0) INTO v_dues
      FROM Fine f
      JOIN Issue i ON i.issue_id = f.issue_id
     WHERE i.member_id = p_member_id AND f.paid = FALSE;
    RETURN v_dues;
END$$

-- =====================================================================
--  STORED PROCEDURES
-- =====================================================================
-- Issues one copy of a title to a member. Every rule is checked here,
-- inside one transaction, with the member row and the title's free
-- copies locked (SELECT ... FOR UPDATE) so two librarians cannot hand
-- out the same copy or push a member past the limit at the same time.
CREATE PROCEDURE sp_issue_book(
    IN  p_member_id    INT,
    IN  p_book_id      INT,
    IN  p_librarian_id INT,
    IN  p_issue_date   DATE,
    OUT p_issue_id     INT,
    OUT p_barcode      VARCHAR(20),
    OUT p_due_date     DATE)
BEGIN
    DECLARE v_name     VARCHAR(100) DEFAULT NULL;
    DECLARE v_type     VARCHAR(20)  DEFAULT NULL;
    DECLARE v_max      INT DEFAULT 0;
    DECLARE v_days     INT DEFAULT 0;
    DECLARE v_held     INT DEFAULT 0;
    DECLARE v_same     INT DEFAULT 0;
    DECLARE v_free     INT DEFAULT 0;
    DECLARE v_reserved INT DEFAULT 0;
    DECLARE v_dues     DECIMAL(10,2) DEFAULT 0;
    DECLARE v_copy     INT DEFAULT NULL;
    DECLARE v_msg      VARCHAR(255);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    -- lock the member row: a second issue for the same member waits here
    SELECT name, member_type INTO v_name, v_type
      FROM Member
     WHERE member_id = p_member_id
       FOR UPDATE;

    IF v_name IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Member not found.';
    END IF;

    SELECT max_books, loan_days INTO v_max, v_days
      FROM Member_Type
     WHERE member_type = v_type;

    IF p_issue_date > CURRENT_DATE THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Issue date cannot be in the future.';
    END IF;

    SELECT COUNT(*) INTO v_held
      FROM Issue WHERE member_id = p_member_id AND return_date IS NULL;
    IF v_held >= v_max THEN
        SET v_msg = CONCAT(v_name, ' already holds ', v_held, ' books, the limit for a ', v_type, '.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    SET v_dues = fn_member_dues(p_member_id);
    IF v_dues > 0 THEN
        SET v_msg = CONCAT(v_name, ' has unpaid fines of Rs. ', v_dues, '. Collect them first.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    SELECT COUNT(*) INTO v_same
      FROM Issue i JOIN Book_Copy bc ON bc.copy_id = i.copy_id
     WHERE i.member_id = p_member_id AND bc.book_id = p_book_id AND i.return_date IS NULL;
    IF v_same > 0 THEN
        SET v_msg = CONCAT(v_name, ' already has a copy of this book.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    -- lock this title's free copies: a second librarian waits here
    SELECT COUNT(*) INTO v_free
      FROM Book_Copy
     WHERE book_id = p_book_id AND status = 'Available'
       FOR UPDATE;
    IF v_free = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No copy of this book is on the shelf.';
    END IF;

    SELECT COUNT(*) INTO v_reserved
      FROM Reservation
     WHERE book_id = p_book_id AND status = 'Pending' AND member_id <> p_member_id;
    IF v_reserved > 0 AND v_free <= v_reserved THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'The remaining copies are reserved for other members.';
    END IF;

    SELECT copy_id, barcode INTO v_copy, p_barcode
      FROM Book_Copy
     WHERE book_id = p_book_id AND status = 'Available'
     ORDER BY copy_id
     LIMIT 1
       FOR UPDATE;
    IF v_copy IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No copy of this book is on the shelf.';
    END IF;

    SET p_due_date = DATE_ADD(p_issue_date, INTERVAL v_days DAY);

    INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date)
    VALUES (v_copy, p_member_id, p_librarian_id, p_issue_date, p_due_date);
    SET p_issue_id = LAST_INSERT_ID();

    UPDATE Reservation SET status = 'Fulfilled'
     WHERE book_id = p_book_id AND member_id = p_member_id AND status = 'Pending';

    COMMIT;
END$$

-- Closes a loan. The trigger trg_issue_after_update puts the copy back
-- on the shelf and records a fine if the return is late.
CREATE PROCEDURE sp_return_book(
    IN  p_issue_id    INT,
    IN  p_return_date DATE,
    OUT p_fine        DECIMAL(10,2))
BEGIN
    DECLARE v_issue_date DATE DEFAULT NULL;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    SELECT issue_date INTO v_issue_date
      FROM Issue
     WHERE issue_id = p_issue_id AND return_date IS NULL
       FOR UPDATE;

    IF v_issue_date IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'This loan is already closed.';
    END IF;
    IF p_return_date < v_issue_date THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Return date cannot be before the issue date.';
    END IF;

    UPDATE Issue SET return_date = p_return_date WHERE issue_id = p_issue_id;

    SELECT COALESCE(MAX(amount), 0) INTO p_fine FROM Fine WHERE issue_id = p_issue_id;

    COMMIT;
END$$

-- =====================================================================
--  TRIGGERS: circulation
-- =====================================================================
CREATE TRIGGER trg_issue_before_insert
BEFORE INSERT ON Issue
FOR EACH ROW
BEGIN
    DECLARE v_status VARCHAR(20) DEFAULT NULL;
    SELECT status INTO v_status FROM Book_Copy WHERE copy_id = NEW.copy_id;
    IF v_status IS NULL OR v_status <> 'Available' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'This copy is not on the shelf.';
    END IF;
END$$

CREATE TRIGGER trg_issue_after_insert
AFTER INSERT ON Issue
FOR EACH ROW
BEGIN
    UPDATE Book_Copy SET status = 'Issued' WHERE copy_id = NEW.copy_id;
END$$

CREATE TRIGGER trg_issue_after_update
AFTER UPDATE ON Issue
FOR EACH ROW
BEGIN
    DECLARE v_rate DECIMAL(6,2) DEFAULT 0;
    IF OLD.return_date IS NULL AND NEW.return_date IS NOT NULL THEN
        UPDATE Book_Copy SET status = 'Available' WHERE copy_id = NEW.copy_id;
        IF NEW.return_date > NEW.due_date THEN
            SELECT t.fine_per_day INTO v_rate
              FROM Member m JOIN Member_Type t ON t.member_type = m.member_type
             WHERE m.member_id = NEW.member_id;
            IF v_rate > 0 THEN
                INSERT INTO Fine (issue_id, amount)
                VALUES (NEW.issue_id, DATEDIFF(NEW.return_date, NEW.due_date) * v_rate);
            END IF;
        END IF;
    END IF;
END$$

-- =====================================================================
--  TRIGGERS: audit log  (@app_user is set by the app on each connection)
-- =====================================================================
CREATE TRIGGER trg_book_audit_insert
AFTER INSERT ON Book
FOR EACH ROW
BEGIN
    INSERT INTO Audit_Log (table_name, record_id, action, new_data, changed_by)
    VALUES ('Book', NEW.book_id, 'INSERT',
            JSON_OBJECT('isbn', NEW.isbn, 'title', NEW.title, 'category_id', NEW.category_id,
                        'publisher_id', NEW.publisher_id, 'publish_year', NEW.publish_year,
                        'shelf_location', NEW.shelf_location),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_book_audit_update
AFTER UPDATE ON Book
FOR EACH ROW
BEGIN
    IF NOT (OLD.isbn <=> NEW.isbn AND OLD.title <=> NEW.title
            AND OLD.category_id <=> NEW.category_id AND OLD.publisher_id <=> NEW.publisher_id
            AND OLD.publish_year <=> NEW.publish_year AND OLD.shelf_location <=> NEW.shelf_location) THEN
        INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
        VALUES ('Book', NEW.book_id, 'UPDATE',
                JSON_OBJECT('isbn', OLD.isbn, 'title', OLD.title, 'category_id', OLD.category_id,
                            'publisher_id', OLD.publisher_id, 'publish_year', OLD.publish_year,
                            'shelf_location', OLD.shelf_location),
                JSON_OBJECT('isbn', NEW.isbn, 'title', NEW.title, 'category_id', NEW.category_id,
                            'publisher_id', NEW.publisher_id, 'publish_year', NEW.publish_year,
                            'shelf_location', NEW.shelf_location),
                COALESCE(@app_user, USER()));
    END IF;
END$$

CREATE TRIGGER trg_book_audit_delete
AFTER DELETE ON Book
FOR EACH ROW
BEGIN
    INSERT INTO Audit_Log (table_name, record_id, action, old_data, changed_by)
    VALUES ('Book', OLD.book_id, 'DELETE',
            JSON_OBJECT('isbn', OLD.isbn, 'title', OLD.title, 'category_id', OLD.category_id,
                        'publisher_id', OLD.publisher_id, 'publish_year', OLD.publish_year,
                        'shelf_location', OLD.shelf_location),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_member_audit_insert
AFTER INSERT ON Member
FOR EACH ROW
BEGIN
    INSERT INTO Audit_Log (table_name, record_id, action, new_data, changed_by)
    VALUES ('Member', NEW.member_id, 'INSERT',
            JSON_OBJECT('name', NEW.name, 'member_type', NEW.member_type, 'email', NEW.email, 'phone', NEW.phone),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_member_audit_update
AFTER UPDATE ON Member
FOR EACH ROW
BEGIN
    IF NOT (OLD.name <=> NEW.name AND OLD.member_type <=> NEW.member_type
            AND OLD.email <=> NEW.email AND OLD.phone <=> NEW.phone) THEN
        INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
        VALUES ('Member', NEW.member_id, 'UPDATE',
                JSON_OBJECT('name', OLD.name, 'member_type', OLD.member_type, 'email', OLD.email, 'phone', OLD.phone),
                JSON_OBJECT('name', NEW.name, 'member_type', NEW.member_type, 'email', NEW.email, 'phone', NEW.phone),
                COALESCE(@app_user, USER()));
    END IF;
END$$

CREATE TRIGGER trg_member_audit_delete
AFTER DELETE ON Member
FOR EACH ROW
BEGIN
    INSERT INTO Audit_Log (table_name, record_id, action, old_data, changed_by)
    VALUES ('Member', OLD.member_id, 'DELETE',
            JSON_OBJECT('name', OLD.name, 'member_type', OLD.member_type, 'email', OLD.email, 'phone', OLD.phone),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_fine_audit_update
AFTER UPDATE ON Fine
FOR EACH ROW
BEGIN
    IF NOT (OLD.paid <=> NEW.paid AND OLD.amount <=> NEW.amount) THEN
        INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
        VALUES ('Fine', NEW.fine_id, 'UPDATE',
                JSON_OBJECT('amount', OLD.amount, 'paid', OLD.paid, 'paid_date', OLD.paid_date),
                JSON_OBJECT('amount', NEW.amount, 'paid', NEW.paid, 'paid_date', NEW.paid_date),
                COALESCE(@app_user, USER()));
    END IF;
END$$

CREATE TRIGGER trg_member_type_audit_update
AFTER UPDATE ON Member_Type
FOR EACH ROW
BEGIN
    IF NOT (OLD.max_books <=> NEW.max_books AND OLD.loan_days <=> NEW.loan_days
            AND OLD.fine_per_day <=> NEW.fine_per_day) THEN
        INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
        VALUES ('Member_Type', NEW.member_type, 'UPDATE',
                JSON_OBJECT('max_books', OLD.max_books, 'loan_days', OLD.loan_days, 'fine_per_day', OLD.fine_per_day),
                JSON_OBJECT('max_books', NEW.max_books, 'loan_days', NEW.loan_days, 'fine_per_day', NEW.fine_per_day),
                COALESCE(@app_user, USER()));
    END IF;
END$$

CREATE TRIGGER trg_librarian_audit_insert
AFTER INSERT ON Librarian
FOR EACH ROW
BEGIN
    INSERT INTO Audit_Log (table_name, record_id, action, new_data, changed_by)
    VALUES ('Librarian', NEW.librarian_id, 'INSERT',
            JSON_OBJECT('name', NEW.name, 'username', NEW.username, 'role', NEW.role),
            COALESCE(@app_user, USER()));
END$$

CREATE TRIGGER trg_librarian_audit_update
AFTER UPDATE ON Librarian
FOR EACH ROW
BEGIN
    IF NOT (OLD.name <=> NEW.name AND OLD.role <=> NEW.role AND OLD.password_hash <=> NEW.password_hash) THEN
        INSERT INTO Audit_Log (table_name, record_id, action, old_data, new_data, changed_by)
        VALUES ('Librarian', NEW.librarian_id, 'UPDATE',
                JSON_OBJECT('name', OLD.name, 'role', OLD.role),
                JSON_OBJECT('name', NEW.name, 'role', NEW.role,
                            'password_changed', IF(OLD.password_hash <=> NEW.password_hash, 'no', 'yes')),
                COALESCE(@app_user, USER()));
    END IF;
END$$

DELIMITER ;

-- =====================================================================
--  SAMPLE DATA
-- =====================================================================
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
 (1, 'LIB0001-01', CURRENT_DATE - INTERVAL 177 DAY),
 (1, 'LIB0001-02', CURRENT_DATE - INTERVAL 177 DAY),
 (1, 'LIB0001-03', CURRENT_DATE - INTERVAL 177 DAY),
 (1, 'LIB0001-04', CURRENT_DATE - INTERVAL 177 DAY),
 (1, 'LIB0001-05', CURRENT_DATE - INTERVAL 177 DAY),
 (2, 'LIB0002-01', CURRENT_DATE - INTERVAL 177 DAY),
 (2, 'LIB0002-02', CURRENT_DATE - INTERVAL 177 DAY),
 (2, 'LIB0002-03', CURRENT_DATE - INTERVAL 177 DAY),
 (3, 'LIB0003-01', CURRENT_DATE - INTERVAL 177 DAY),
 (3, 'LIB0003-02', CURRENT_DATE - INTERVAL 177 DAY),
 (3, 'LIB0003-03', CURRENT_DATE - INTERVAL 177 DAY),
 (4, 'LIB0004-01', CURRENT_DATE - INTERVAL 177 DAY),
 (4, 'LIB0004-02', CURRENT_DATE - INTERVAL 177 DAY),
 (4, 'LIB0004-03', CURRENT_DATE - INTERVAL 177 DAY),
 (4, 'LIB0004-04', CURRENT_DATE - INTERVAL 177 DAY),
 (5, 'LIB0005-01', CURRENT_DATE - INTERVAL 177 DAY),
 (5, 'LIB0005-02', CURRENT_DATE - INTERVAL 177 DAY),
 (6, 'LIB0006-01', CURRENT_DATE - INTERVAL 177 DAY),
 (6, 'LIB0006-02', CURRENT_DATE - INTERVAL 177 DAY),
 (7, 'LIB0007-01', CURRENT_DATE - INTERVAL 177 DAY),
 (7, 'LIB0007-02', CURRENT_DATE - INTERVAL 177 DAY),
 (8, 'LIB0008-01', CURRENT_DATE - INTERVAL 177 DAY),
 (8, 'LIB0008-02', CURRENT_DATE - INTERVAL 177 DAY),
 (9, 'LIB0009-01', CURRENT_DATE - INTERVAL 177 DAY),
 (9, 'LIB0009-02', CURRENT_DATE - INTERVAL 177 DAY),
 (9, 'LIB0009-03', CURRENT_DATE - INTERVAL 177 DAY),
 (10, 'LIB0010-01', CURRENT_DATE - INTERVAL 177 DAY),
 (10, 'LIB0010-02', CURRENT_DATE - INTERVAL 177 DAY);
UPDATE Book_Copy SET status = 'Withdrawn' WHERE barcode = 'LIB0004-04';
INSERT INTO Member (name, member_type, email, phone, join_date) VALUES
 ('Arun Kumar', 'Student', 'arun.k@univ.edu', '9876543210', CURRENT_DATE - INTERVAL 163 DAY),
 ('Priya Sharma', 'Student', 'priya.s@univ.edu', '9876501234', CURRENT_DATE - INTERVAL 163 DAY),
 ('Dr. Meena R', 'Faculty', 'meena.r@univ.edu', '9840012345', CURRENT_DATE - INTERVAL 177 DAY),
 ('Karthik S', 'Student', 'karthik.s@univ.edu', '9003412345', CURRENT_DATE - INTERVAL 158 DAY),
 ('Divya Nair', 'Student', 'divya.n@univ.edu', '9884455667', CURRENT_DATE - INTERVAL 146 DAY),
 ('Prof. Suresh Iyer', 'Faculty', 'suresh.i@univ.edu', '9841122334', CURRENT_DATE - INTERVAL 177 DAY),
 ('Ananya Rao', 'Student', 'ananya.r@univ.edu', '9790011223', CURRENT_DATE - INTERVAL 138 DAY),
 ('Mohammed Farhan', 'Student', 'farhan.m@univ.edu', '9962233445', CURRENT_DATE - INTERVAL 136 DAY);
-- Staff logins:  admin / admin123 (Admin)   ravi / lib123 (Librarian)
INSERT INTO Librarian (name, username, password_hash, role) VALUES
 ('Lakshmi N', 'admin', 'pbkdf2:sha256:1000000$IzaHoGGVWHq38DNS$ebb5c10564970e4dbb744ea90ab8323f5a6e10567887533ff9c3bae19fde4505', 'Admin'),
 ('Ravi Kumar', 'ravi', 'pbkdf2:sha256:1000000$njzKa61FQsp1iTAA$6b7e59874f29c5481f304c653d4933c04dc206b0e815d89e17c913cd37f76992', 'Librarian');
-- Loan history, replayed in date order so the triggers keep copies and fines correct.
-- Dates are relative to the day you import, so the demo always looks the same
-- (e.g. Arun's loan is always exactly 10 days overdue).
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 2, 1, CURRENT_DATE - INTERVAL 144 DAY, CURRENT_DATE - INTERVAL 130 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 1, 2, CURRENT_DATE - INTERVAL 142 DAY, CURRENT_DATE - INTERVAL 128 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (12, 3, 1, CURRENT_DATE - INTERVAL 138 DAY, CURRENT_DATE - INTERVAL 108 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 133 DAY WHERE issue_id = 1;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (18, 4, 2, CURRENT_DATE - INTERVAL 130 DAY, CURRENT_DATE - INTERVAL 116 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 126 DAY WHERE issue_id = 2;
UPDATE Fine SET paid = TRUE, paid_date = CURRENT_DATE - INTERVAL 126 DAY WHERE issue_id = 2;
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 118 DAY WHERE issue_id = 4;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 5, 1, CURRENT_DATE - INTERVAL 116 DAY, CURRENT_DATE - INTERVAL 102 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 115 DAY WHERE issue_id = 3;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (24, 7, 2, CURRENT_DATE - INTERVAL 114 DAY, CURRENT_DATE - INTERVAL 100 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (6, 6, 1, CURRENT_DATE - INTERVAL 109 DAY, CURRENT_DATE - INTERVAL 79 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 105 DAY WHERE issue_id = 5;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 8, 2, CURRENT_DATE - INTERVAL 102 DAY, CURRENT_DATE - INTERVAL 88 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 97 DAY WHERE issue_id = 6;
UPDATE Fine SET paid = TRUE, paid_date = CURRENT_DATE - INTERVAL 97 DAY WHERE issue_id = 6;
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 89 DAY WHERE issue_id = 8;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (20, 2, 1, CURRENT_DATE - INTERVAL 86 DAY, CURRENT_DATE - INTERVAL 72 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 86 DAY WHERE issue_id = 7;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 1, 2, CURRENT_DATE - INTERVAL 84 DAY, CURRENT_DATE - INTERVAL 70 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (27, 4, 1, CURRENT_DATE - INTERVAL 81 DAY, CURRENT_DATE - INTERVAL 67 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (16, 5, 2, CURRENT_DATE - INTERVAL 77 DAY, CURRENT_DATE - INTERVAL 63 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 75 DAY WHERE issue_id = 9;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (22, 3, 1, CURRENT_DATE - INTERVAL 73 DAY, CURRENT_DATE - INTERVAL 43 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 71 DAY WHERE issue_id = 10;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 7, 2, CURRENT_DATE - INTERVAL 67 DAY, CURRENT_DATE - INTERVAL 53 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 67 DAY WHERE issue_id = 12;
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 62 DAY WHERE issue_id = 11;
UPDATE Fine SET paid = TRUE, paid_date = CURRENT_DATE - INTERVAL 62 DAY WHERE issue_id = 11;
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 55 DAY WHERE issue_id = 14;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (18, 8, 1, CURRENT_DATE - INTERVAL 54 DAY, CURRENT_DATE - INTERVAL 40 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 1, 2, CURRENT_DATE - INTERVAL 53 DAY, CURRENT_DATE - INTERVAL 39 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (24, 6, 1, CURRENT_DATE - INTERVAL 51 DAY, CURRENT_DATE - INTERVAL 21 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 51 DAY WHERE issue_id = 13;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 2, 2, CURRENT_DATE - INTERVAL 46 DAY, CURRENT_DATE - INTERVAL 32 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 42 DAY WHERE issue_id = 15;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (20, 4, 1, CURRENT_DATE - INTERVAL 36 DAY, CURRENT_DATE - INTERVAL 22 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (12, 3, 1, CURRENT_DATE - INTERVAL 36 DAY, CURRENT_DATE - INTERVAL 6 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 36 DAY WHERE issue_id = 16;
UPDATE Fine SET paid = TRUE, paid_date = CURRENT_DATE - INTERVAL 36 DAY WHERE issue_id = 16;
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 34 DAY WHERE issue_id = 18;
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 26 DAY WHERE issue_id = 17;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (27, 5, 2, CURRENT_DATE - INTERVAL 24 DAY, CURRENT_DATE - INTERVAL 10 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (1, 1, 1, CURRENT_DATE - INTERVAL 24 DAY, CURRENT_DATE - INTERVAL 10 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (13, 7, 1, CURRENT_DATE - INTERVAL 23 DAY, CURRENT_DATE - INTERVAL 9 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (6, 8, 2, CURRENT_DATE - INTERVAL 20 DAY, CURRENT_DATE - INTERVAL 6 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 18 DAY WHERE issue_id = 19;
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 15 DAY WHERE issue_id = 21;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (2, 6, 2, CURRENT_DATE - INTERVAL 13 DAY, CURRENT_DATE + INTERVAL 17 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 11 DAY WHERE issue_id = 23;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (18, 7, 1, CURRENT_DATE - INTERVAL 9 DAY, CURRENT_DATE + INTERVAL 5 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (9, 2, 2, CURRENT_DATE - INTERVAL 7 DAY, CURRENT_DATE + INTERVAL 7 DAY);
UPDATE Issue SET return_date = CURRENT_DATE - INTERVAL 7 DAY WHERE issue_id = 24;
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (19, 8, 2, CURRENT_DATE - INTERVAL 5 DAY, CURRENT_DATE + INTERVAL 9 DAY);
INSERT INTO Issue (copy_id, member_id, librarian_id, issue_date, due_date) VALUES (22, 5, 1, CURRENT_DATE - INTERVAL 3 DAY, CURRENT_DATE + INTERVAL 11 DAY);
INSERT INTO Reservation (book_id, member_id, reservation_date, status) VALUES
 (6, 5, CURRENT_DATE - INTERVAL 4 DAY, 'Pending'),
 (9, 1, CURRENT_DATE - INTERVAL 2 DAY, 'Pending'),
 (5, 4, CURRENT_DATE - INTERVAL 17 DAY, 'Cancelled');
-- start the audit log empty: only changes made through the app are recorded
TRUNCATE TABLE Audit_Log;


-- =====================================================================
--  LEAST-PRIVILEGE DATABASE USERS
--  lms_app    : what the web app connects as (never root)
--  lms_report : read-only user for Reports and the SQL console
-- =====================================================================
DROP USER IF EXISTS 'lms_app'@'localhost', 'lms_report'@'localhost';
CREATE USER 'lms_app'@'localhost'    IDENTIFIED BY 'Lms#App2026';
CREATE USER 'lms_report'@'localhost' IDENTIFIED BY 'Lms#Report2026';

-- lms_app: normal catalogue work
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Category    TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Publisher   TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Author      TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Book        TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Book_Author TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Book_Copy   TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Member      TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON library_db.Reservation TO 'lms_app'@'localhost';
GRANT SELECT, INSERT, UPDATE         ON library_db.Librarian   TO 'lms_app'@'localhost';
GRANT SELECT, UPDATE                 ON library_db.Member_Type TO 'lms_app'@'localhost';
GRANT SELECT, UPDATE                 ON library_db.Fine        TO 'lms_app'@'localhost';
-- Loans can only be written through the stored procedures
GRANT SELECT                         ON library_db.Issue       TO 'lms_app'@'localhost';
-- The audit log is read-only for the app (triggers write it as their definer)
GRANT SELECT                         ON library_db.Audit_Log   TO 'lms_app'@'localhost';
GRANT SELECT ON library_db.v_book_catalog  TO 'lms_app'@'localhost';
GRANT SELECT ON library_db.v_loans         TO 'lms_app'@'localhost';
GRANT SELECT ON library_db.v_overdue_books TO 'lms_app'@'localhost';
GRANT SELECT ON library_db.v_due_soon      TO 'lms_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_issue_book  TO 'lms_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_return_book TO 'lms_app'@'localhost';
GRANT EXECUTE ON FUNCTION  library_db.fn_member_dues TO 'lms_app'@'localhost';

-- lms_report: read everything except staff password hashes (column-level grant)
GRANT SELECT ON library_db.Member_Type     TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Category        TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Publisher       TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Author          TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Book            TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Book_Author     TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Book_Copy       TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Member          TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Issue           TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Fine            TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Reservation     TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.Audit_Log       TO 'lms_report'@'localhost';
GRANT SELECT (librarian_id, name, username, role) ON library_db.Librarian TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.v_book_catalog  TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.v_loans         TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.v_overdue_books TO 'lms_report'@'localhost';
GRANT SELECT ON library_db.v_due_soon      TO 'lms_report'@'localhost';
GRANT EXECUTE ON FUNCTION library_db.fn_member_dues TO 'lms_report'@'localhost';

-- Done. The app connects as lms_app / Lms#App2026 (see config.py).
