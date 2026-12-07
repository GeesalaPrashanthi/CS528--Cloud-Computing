CREATE TABLE IF NOT EXISTS requests (
            request_id BIGINT AUTO_INCREMENT PRIMARY KEY,
            request_time DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
            country VARCHAR(100),
            client_ip VARCHAR(45),
            gender VARCHAR(30),
            age VARCHAR(20),
            income VARCHAR(100),
            is_banned BOOLEAN NOT NULL DEFAULT FALSE,
            time_of_day VARCHAR(50),
            requested_file VARCHAR(1024),
            http_status SMALLINT,
            INDEX idx_requests_country (country),
            INDEX idx_requests_status (http_status)
        ) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS request_errors (
            error_id BIGINT AUTO_INCREMENT PRIMARY KEY,
            request_time DATETIME(6) NOT NULL,
            requested_file VARCHAR(1024),
            error_code SMALLINT NOT NULL
        ) ENGINE=InnoDB;
