CREATE DATABASE IF NOT EXISTS premier_samgyupsal
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

USE premier_samgyupsal;

CREATE TABLE IF NOT EXISTS inventory_app_state (
  state_id TINYINT UNSIGNED NOT NULL PRIMARY KEY,
  payload LONGTEXT CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL,
  revision BIGINT UNSIGNED NOT NULL DEFAULT 1,
  updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  CONSTRAINT chk_inventory_app_state_json CHECK (JSON_VALID(payload))
);

CREATE TABLE IF NOT EXISTS inventory_state_audit (
  audit_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  revision BIGINT UNSIGNED NOT NULL,
  item_count INT UNSIGNED NOT NULL,
  low_stock_count INT UNSIGNED NOT NULL,
  changed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

DROP TRIGGER IF EXISTS trg_inventory_state_before_insert;
DROP TRIGGER IF EXISTS trg_inventory_state_before_update;
DROP TRIGGER IF EXISTS trg_inventory_state_after_update;
DROP FUNCTION IF EXISTS fn_inventory_item_count;
DROP FUNCTION IF EXISTS fn_inventory_low_stock_count;
DROP PROCEDURE IF EXISTS sp_get_inventory_state;
DROP PROCEDURE IF EXISTS sp_save_inventory_state;

DELIMITER $$

CREATE FUNCTION fn_inventory_item_count(p_payload LONGTEXT)
RETURNS INT UNSIGNED
DETERMINISTIC
NO SQL
BEGIN
  RETURN COALESCE(JSON_LENGTH(JSON_EXTRACT(p_payload, '$.items')), 0);
END$$

CREATE FUNCTION fn_inventory_low_stock_count(p_payload LONGTEXT)
RETURNS INT UNSIGNED
DETERMINISTIC
NO SQL
BEGIN
  DECLARE item_total INT UNSIGNED DEFAULT 0;
  DECLARE item_index INT UNSIGNED DEFAULT 0;
  DECLARE quantity_on_hand DECIMAL(12,3) DEFAULT 0;
  DECLARE minimum_level DECIMAL(12,3) DEFAULT 0;
  DECLARE low_stock_total INT UNSIGNED DEFAULT 0;

  SET item_total = COALESCE(JSON_LENGTH(JSON_EXTRACT(p_payload, '$.items')), 0);

  WHILE item_index < item_total DO
    SET quantity_on_hand = CAST(COALESCE(
      JSON_UNQUOTE(JSON_EXTRACT(p_payload, CONCAT('$.items[', item_index, '].quantity'))),
      '0'
    ) AS DECIMAL(12,3));
    SET minimum_level = CAST(COALESCE(
      JSON_UNQUOTE(JSON_EXTRACT(p_payload, CONCAT('$.items[', item_index, '].minLevel'))),
      '0'
    ) AS DECIMAL(12,3));

    IF quantity_on_hand <= minimum_level THEN
      SET low_stock_total = low_stock_total + 1;
    END IF;

    SET item_index = item_index + 1;
  END WHILE;

  RETURN low_stock_total;
END$$

CREATE TRIGGER trg_inventory_state_before_insert
BEFORE INSERT ON inventory_app_state
FOR EACH ROW
BEGIN
  IF JSON_VALID(NEW.payload) = 0
    OR COALESCE(JSON_TYPE(JSON_EXTRACT(NEW.payload, '$.items')), 'NULL') <> 'ARRAY'
    OR COALESCE(JSON_TYPE(JSON_EXTRACT(NEW.payload, '$.users')), 'NULL') <> 'ARRAY' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Inventory state must contain valid items and users arrays';
  END IF;

  IF NEW.revision = 0 THEN
    SET NEW.revision = 1;
  END IF;
END$$

CREATE TRIGGER trg_inventory_state_before_update
BEFORE UPDATE ON inventory_app_state
FOR EACH ROW
BEGIN
  IF JSON_VALID(NEW.payload) = 0
    OR COALESCE(JSON_TYPE(JSON_EXTRACT(NEW.payload, '$.items')), 'NULL') <> 'ARRAY'
    OR COALESCE(JSON_TYPE(JSON_EXTRACT(NEW.payload, '$.users')), 'NULL') <> 'ARRAY' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Inventory state must contain valid items and users arrays';
  END IF;

  SET NEW.revision = OLD.revision + 1;
END$$

CREATE TRIGGER trg_inventory_state_after_update
AFTER UPDATE ON inventory_app_state
FOR EACH ROW
BEGIN
  INSERT INTO inventory_state_audit (revision, item_count, low_stock_count)
  VALUES (
    NEW.revision,
    fn_inventory_item_count(NEW.payload),
    fn_inventory_low_stock_count(NEW.payload)
  );
END$$

CREATE PROCEDURE sp_get_inventory_state()
BEGIN
  SELECT payload, revision, updated_at
  FROM inventory_app_state
  WHERE state_id = 1
  LIMIT 1;
END$$

CREATE PROCEDURE sp_save_inventory_state(IN p_payload LONGTEXT)
BEGIN
  IF JSON_VALID(p_payload) = 0
    OR COALESCE(JSON_TYPE(JSON_EXTRACT(p_payload, '$.items')), 'NULL') <> 'ARRAY'
    OR COALESCE(JSON_TYPE(JSON_EXTRACT(p_payload, '$.users')), 'NULL') <> 'ARRAY' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Inventory state must contain valid items and users arrays';
  END IF;

  INSERT INTO inventory_app_state (state_id, payload, revision)
  VALUES (1, p_payload, 1)
  ON DUPLICATE KEY UPDATE
    payload = VALUES(payload),
    updated_at = CURRENT_TIMESTAMP;

  SELECT revision
  FROM inventory_app_state
  WHERE state_id = 1;
END$$

DELIMITER ;
