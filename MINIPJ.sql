-- ============================================================================
-- DỰ ÁN: MINI E-COMMERCE (DATABASE CENTRIC)
-- THIẾT KẾ & TỐI ƯU HÓA TRÊN HỆ QUẢN TRỊ CSDL MYSQL 8.0+
-- TẤT CẢ TRONG MỘT FILE (ALL-IN-ONE SCRIPT)
-- ============================================================================

-- 1. KHỞI TẠO CƠ SỞ DỮ LIỆU
DROP DATABASE IF EXISTS mini_ecommerce;
CREATE DATABASE mini_ecommerce CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE mini_ecommerce;

-- ============================================================================
-- 2. TẠO CẤU TRÚC BẢNG (SCHEMA) VÀ RÀNG BUỘC (CONSTRAINTS)
-- ============================================================================

-- Bảng customers: Quản lý thông tin khách hàng
CREATE TABLE customers (
    customer_id INT AUTO_INCREMENT PRIMARY KEY,
    full_name VARCHAR(100) NOT NULL,
    email VARCHAR(100) NOT NULL UNIQUE,
    password VARCHAR(255) NOT NULL, -- Mật khẩu đã mã hóa hash
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- Bảng products: Danh mục sản phẩm và trạng thái tồn kho
CREATE TABLE products (
    product_id INT AUTO_INCREMENT PRIMARY KEY,
    product_name VARCHAR(150) NOT NULL,
    price DECIMAL(10,2) NOT NULL,
    stock_quantity INT DEFAULT 0,
    CONSTRAINT chk_product_price CHECK (price >= 0)
) ENGINE=InnoDB;

-- Bảng orders: Quản lý thông tin tổng quan của đơn hàng
CREATE TABLE orders (
    order_id INT AUTO_INCREMENT PRIMARY KEY,
    customer_id INT NOT NULL,
    total_amount DECIMAL(10,2) DEFAULT 0,
    order_date DATETIME DEFAULT CURRENT_TIMESTAMP,
    -- KHÔNG DÙNG ON DELETE CASCADE theo yêu cầu nghiêm ngặt của SRS để tự quản lý bằng Transaction
    CONSTRAINT fk_orders_customer FOREIGN KEY (customer_id) REFERENCES customers(customer_id)
) ENGINE=InnoDB;

-- Bảng order_details: Các sản phẩm chi tiết nằm trong từng đơn hàng
CREATE TABLE order_details (
    detail_id INT AUTO_INCREMENT PRIMARY KEY,
    order_id INT NOT NULL,
    product_id INT NOT NULL,
    quantity INT NOT NULL,
    sub_total DECIMAL(10,2) NOT NULL,
    -- KHÔNG DÙNG ON DELETE CASCADE ở cả 2 khóa ngoại bên dưới
    CONSTRAINT fk_details_order FOREIGN KEY (order_id) REFERENCES orders(order_id),
    CONSTRAINT fk_details_product FOREIGN KEY (product_id) REFERENCES products(product_id),
    CONSTRAINT chk_detail_quantity CHECK (quantity > 0)
) ENGINE=InnoDB;


-- ============================================================================
-- 3. INDEX VÀ VIEW (BẢO MẬT & TỐI ƯU TRUY VẤN)
-- ============================================================================

-- F01: VIEW trích xuất dữ liệu khách hàng an toàn (Ẩn hoàn toàn cột password)
CREATE OR REPLACE VIEW view_customer_info AS
SELECT 
    customer_id, 
    full_name, 
    email, 
    created_at 
FROM customers;

-- F02: Full-Text INDEX tối ưu hóa hiệu năng tìm kiếm sản phẩm theo từ khóa dài
CREATE FULLTEXT INDEX idx_product_name ON products(product_name);


-- ============================================================================
-- 4. TRIGGER (TỰ ĐỘNG HÓA VÀ KIỂM TRA LOGIC TỒN KHO)
-- ============================================================================

DELIMITER //

-- F04: Trigger tự động trừ kho và chặn giao dịch bằng SIGNAL SQLSTATE nếu vượt quá số lượng cho phép
CREATE TRIGGER tg_after_order_detail_insert
AFTER INSERT ON order_details
FOR EACH ROW
BEGIN
    DECLARE v_current_stock INT;

    -- Lấy số lượng tồn kho hiện tại của sản phẩm trước khi cập nhật
    SELECT stock_quantity INTO v_current_stock 
    FROM products 
    WHERE product_id = NEW.product_id;

    -- Kiểm tra nếu kho không đủ đáp ứng số lượng mua
    IF v_current_stock < NEW.quantity THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Lỗi hệ thống: Số lượng tồn kho không đủ để hoàn tất chi tiết đơn hàng!';
    ELSE
        -- Nếu đủ điều kiện, tiến hành trừ số lượng tồn kho của sản phẩm
        UPDATE products
        SET stock_quantity = stock_quantity - NEW.quantity
        WHERE product_id = NEW.product_id;
    END IF;
END //

DELIMITER ;


-- ============================================================================
-- 5. STORED PROCEDURES & TRANSACTIONS (LOGIC NGHIỆP VỤ)
-- ============================================================================

DELIMITER //

-- F03: Đăng ký khách hàng mới (Chủ động kiểm tra trùng lặp email và phát lỗi)
CREATE PROCEDURE sp_register_customer(
    IN p_full_name VARCHAR(100),
    IN p_email VARCHAR(100),
    IN p_password VARCHAR(255)
)
BEGIN
    -- Kiểm tra xem email đã tồn tại trong hệ thống chưa
    IF EXISTS (SELECT 1 FROM customers WHERE email = p_email) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Lỗi nghiệp vụ: Email này đã được đăng ký trên hệ thống!';
    ELSE
        INSERT INTO customers (full_name, email, password)
        VALUES (p_full_name, p_email, p_password);
    END IF;
END //

-- F05: Quản lý xóa khách hàng an toàn (Transaction đảm bảo All-or-Nothing)
CREATE PROCEDURE sp_delete_customer(IN p_customer_id INT)
BEGIN
    -- Thiết lập Handler bắt lỗi: Nếu bất cứ lệnh nào bên dưới lỗi, ngay lập tức ROLLBACK dữ liệu về nguyên trạng
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
    END;

    -- Bắt đầu phiên giao dịch
    START TRANSACTION;
        -- Bước 1: Xóa dữ liệu ở bảng tận cùng bên dưới (order_details) 
        -- Cần xóa các dòng chi tiết thuộc các đơn hàng của khách hàng này
        DELETE FROM order_details 
        WHERE order_id IN (SELECT order_id FROM orders WHERE customer_id = p_customer_id);

        -- Bước 2: Xóa dữ liệu ở bảng cha tầm trung (orders) của chính khách hàng đó
        DELETE FROM orders 
        WHERE customer_id = p_customer_id;

        -- Bước 3: Cuối cùng, khi các ràng buộc khóa ngoại đã được dọn sạch, xóa tài khoản khách hàng
        DELETE FROM customers 
        WHERE customer_id = p_customer_id;
    
    -- Nếu mọi thứ suôn sẻ từ bước 1 đến bước 3, ghi nhận thay đổi vĩnh viễn vào CSDL
    COMMIT;
END //

DELIMITER ;


-- ============================================================================
-- 6. CHÈN DỮ LIỆU MẪU (SEED DATA) ĐỂ KIỂM THỬ HỆ THỐNG
-- ============================================================================

-- Thêm khách hàng mẫu bằng Procedure
CALL sp_register_customer('Nguyễn Phát Đạt', 'dat.nguyen@student.vn', 'hashed_password_123');
CALL sp_register_customer('Trần Minh Khôi', 'khoi.tran@gmail.com', 'hashed_password_456');

-- Thêm sản phẩm mẫu vào kho
INSERT INTO products (product_name, price, stock_quantity) VALUES
('Điện thoại iPhone 15 Pro Max 256GB', 29990000.00, 10),
('Laptop ASUS ROG Strix G16 2026', 35500000.00, 5),
('Bàn phím cơ Custom Keychron K2', 21500000.00, 2);

-- Tạo một đơn hàng giả định cho khách hàng Phát Đạt (ID: 1)
INSERT INTO orders (customer_id, total_amount) VALUES (1, 65490000.00);

-- Thêm chi tiết đơn hàng (Mua 1 chiếc iPhone 15 và 1 chiếc Laptop ASUS)
-- Lúc này Trigger tg_after_order_detail_insert sẽ tự kích hoạt để trừ kho sản phẩm tương ứng
INSERT INTO order_details (order_id, product_id, quantity, sub_total) VALUES (1, 1, 1, 29990000.00);
INSERT INTO order_details (order_id, product_id, quantity, sub_total) VALUES (1, 2, 1, 35500000.00);


-- ============================================================================
-- 7. KỊCH BẢN KIỂM THỬ (SANITY CHECKS)
-- ============================================================================

-- Kiểm tra 7.1: Xem danh sách khách hàng thông qua View (Đảm bảo an toàn, không có cột password)
SELECT * FROM view_customer_info;

-- Kiểm tra 7.2: Kiểm tra số lượng tồn kho của sản phẩm sau khi chạy Trigger trừ kho tự động
-- (iPhone còn 9, Laptop còn 4)
SELECT product_id, product_name, stock_quantity FROM products;

-- Kiểm tra 7.3: Thử nghiệm tìm kiếm sản phẩm bằng Full-Text Search (Toán tử MATCH ... AGAINST)
SELECT * FROM products WHERE MATCH(product_name) AGAINST('iPhone Pro' IN NATURAL LANGUAGE MODE);

-- Kiểm tra 7.4: TEST lỗi trùng lặp Email (Hệ thống phải chủ động chặn lại và báo lỗi)
-- CALL sp_register_customer('Người Trùng Lặp', 'dat.nguyen@student.vn', 'anypass');

-- Kiểm tra 7.5: TEST lỗi đặt hàng vượt quá số lượng tồn kho 
-- (Bàn phím chỉ còn tồn 2, nhưng cố tình đặt mua 5 chiếc -> Trigger sẽ chặn đứng đơn hàng)
-- INSERT INTO order_details (order_id, product_id, quantity, sub_total) VALUES (1, 3, 5, 10750000.00);

-- Kiểm tra 7.6: Thử nghiệm xóa tài khoản khách hàng qua TRANSACTION an toàn (Xóa khách hàng ID: 1)
-- Toàn bộ order_details, orders và thông tin khách hàng của Nguyễn Phát Đạt sẽ được dọn sạch không tì vết
CALL sp_delete_customer(1);

-- Kiểm tra lại sau khi chạy lệnh xóa: Tất cả bảng liên quan đến ID 1 đều đã sạch bóng dữ liệu sạch sẽ
SELECT * FROM customers WHERE customer_id = 1;
SELECT * FROM orders WHERE customer_id = 1;
SELECT * FROM order_details;