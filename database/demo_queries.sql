-- =====================================================================
--  Viva / demo queries for MySQL Workbench.
--  Run ONE statement at a time: put the cursor on it and press Ctrl+Enter
--  (Cmd+Enter on Mac). These change data; re-run library_db_mysql.sql to reset.
-- =====================================================================
USE library_db;

-- 1. Stored procedure: issue Malgudi Days (book 5) to Priya (member 2)
CALL sp_issue_book(2, 5, 1, CURRENT_DATE, @issue_id, @barcode, @due);
SELECT @issue_id, @barcode, @due;

-- 2. The AFTER INSERT trigger marked that copy as Issued
SELECT * FROM Book_Copy WHERE book_id = 5;

-- 3. Return it through the other procedure
CALL sp_return_book(@issue_id, CURRENT_DATE, @fine);
SELECT @fine;

-- 4. Stored function
SELECT name, member_type, fn_member_dues(member_id) AS unpaid FROM Member;

-- 5. Audit trail written by a trigger
UPDATE Book SET shelf_location = 'CS-B5' WHERE book_id = 6;
SELECT audit_id, table_name, record_id, action, old_data, new_data, changed_by, changed_at
FROM Audit_Log ORDER BY audit_id DESC LIMIT 5;

-- 6. Least-privilege users
SHOW GRANTS FOR 'lms_app'@'localhost';
SHOW GRANTS FOR 'lms_report'@'localhost';

-- 7. The composite index is used to find free copies
EXPLAIN SELECT copy_id FROM Book_Copy WHERE book_id = 1 AND status = 'Available';

-- 8. Every routine and trigger in the database
SHOW PROCEDURE STATUS WHERE Db = 'library_db';
SHOW FUNCTION STATUS WHERE Db = 'library_db';
SHOW TRIGGERS FROM library_db;

-- 9. Reminders view: loans due in the next 7 days, with member emails
SELECT member_name, email, title, due_date, days_left FROM v_due_soon;

-- 10. (run this last) A business rule refusing inside the procedure (this one is EXPECTED to fail):
--    Error 1644: Karthik S has unpaid fines of Rs. 8.00. Collect them first.
CALL sp_issue_book(4, 2, 1, CURRENT_DATE, @issue_id, @barcode, @due);
