SET search_path TO arabica, public;

CREATE FUNCTION guard_document_line() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
DECLARE parent_id bigint; parent_posted timestamptz;
BEGIN
    IF TG_TABLE_NAME = 'stock_document_items' THEN
        IF TG_OP = 'UPDATE' AND OLD.document_id <> NEW.document_id THEN
            RAISE EXCEPTION 'Перенос строки между документами запрещён' USING ERRCODE = '55000';
        END IF;
        parent_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.document_id ELSE NEW.document_id END;
        SELECT posted_at INTO parent_posted FROM stock_documents WHERE id = parent_id FOR UPDATE;
    ELSE
        IF TG_OP = 'UPDATE' AND OLD.supply_id <> NEW.supply_id THEN
            RAISE EXCEPTION 'Перенос строки между поставками запрещён' USING ERRCODE = '55000';
        END IF;
        parent_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.supply_id ELSE NEW.supply_id END;
        SELECT posted_at INTO parent_posted FROM supplies WHERE id = parent_id FOR UPDATE;
    END IF;
    IF parent_posted IS NOT NULL THEN
        RAISE EXCEPTION 'Проведённый документ закрыт для изменений' USING ERRCODE = '55000';
    END IF;
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

CREATE FUNCTION guard_document() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
BEGIN
    IF TG_OP <> 'INSERT' AND OLD.posted_at IS NOT NULL THEN
        RAISE EXCEPTION 'Проведённый документ закрыт для изменений' USING ERRCODE = '55000';
    END IF;
    IF TG_OP = 'INSERT' AND NEW.posted_at IS NOT NULL THEN
        RAISE EXCEPTION 'Сначала создайте черновик документа' USING ERRCODE = '55000';
    END IF;
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

CREATE FUNCTION register_movements() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
DECLARE owner_id integer; supplier_id_locked integer; operator_id integer;
        expected_buyer integer; request_date date; contract_date date; contract_kind varchar;
BEGIN
    -- Конкурирующие проводки одного склада обновляют одну строку. При REPEATABLE
    -- READ конфликт обновления даёт 40001 вместо расчёта по старому снимку.
    UPDATE warehouses SET posting_revision = posting_revision + 1 WHERE id = NEW.warehouse_id
    RETURNING organization_id INTO owner_id;
    IF TG_TABLE_NAME = 'supplies' THEN
        operator_id := NEW.accepted_by;
    ELSE
        operator_id := NEW.employee_id;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM employees WHERE id = operator_id AND organization_id = owner_id) THEN
        RAISE EXCEPTION 'Ответственный сотрудник не принадлежит организации склада' USING ERRCODE = '23514';
    END IF;

    IF TG_TABLE_NAME = 'supplies' THEN
        SELECT c.buyer_id,c.supplier_id,r.requested_on,c.signed_on,c.kind
        INTO expected_buyer,supplier_id_locked,request_date,contract_date,contract_kind
        FROM purchase_requests r JOIN contracts c ON c.id = r.contract_id WHERE r.id = NEW.request_id
        FOR SHARE OF r, c;
        IF owner_id <> expected_buyer OR request_date < contract_date OR NEW.received_on < request_date
           OR contract_kind <> 'supply' THEN
            RAISE EXCEPTION 'Договор, заявка и поставка не согласованы' USING ERRCODE = '23514';
        END IF;
        -- Номер первичного документа уникален в пределах вида, даты и поставщика.
        UPDATE organizations SET address = address WHERE id = supplier_id_locked;
        IF NOT EXISTS (SELECT 1 FROM supply_documents WHERE supply_id = NEW.id AND kind = 'goods_note') OR
           NOT EXISTS (SELECT 1 FROM supply_items WHERE supply_id = NEW.id) THEN
            RAISE EXCEPTION 'Для проведения нужны товарная накладная и позиции поставки' USING ERRCODE = '23514';
        END IF;
        IF EXISTS (
            SELECT 1 FROM supply_documents d
            JOIN supply_documents other ON (other.kind,other.number,other.issued_on) = (d.kind,d.number,d.issued_on)
            JOIN supplies s ON s.id = other.supply_id
            JOIN purchase_requests r ON r.id = s.request_id JOIN contracts c ON c.id = r.contract_id
            WHERE d.supply_id = NEW.id AND other.supply_id <> NEW.id AND s.posted_at IS NOT NULL
              AND c.supplier_id = supplier_id_locked
        ) THEN
            RAISE EXCEPTION 'Первичный документ поставщика уже проведён' USING ERRCODE = '23505';
        END IF;
        INSERT INTO stock_movements (supply_item_id)
        SELECT id FROM supply_items WHERE supply_id = NEW.id ORDER BY id;
    ELSE
        IF NOT EXISTS (SELECT 1 FROM stock_document_items WHERE document_id = NEW.id) THEN
            RAISE EXCEPTION 'Складской документ не содержит позиций' USING ERRCODE = '23514';
        END IF;
        INSERT INTO stock_movements (stock_item_id)
        SELECT id FROM stock_document_items WHERE document_id = NEW.id ORDER BY id;
    END IF;
    RETURN NEW;
END $$;

CREATE FUNCTION guard_movement() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
DECLARE product integer; warehouse integer; operation_day date; operation_kind varchar;
BEGIN
    IF TG_OP <> 'INSERT' OR pg_trigger_depth() <> 2 THEN
        RAISE EXCEPTION 'Журнал доступен для записи только при проведении' USING ERRCODE = '55000';
    END IF;
    IF NEW.supply_item_id IS NOT NULL THEN
        SELECT i.product_id, s.warehouse_id, s.received_on, 'receipt'
        INTO product, warehouse, operation_day, operation_kind
        FROM supply_items i JOIN supplies s ON s.id = i.supply_id
        WHERE i.id = NEW.supply_item_id AND s.posted_at IS NOT NULL;
    ELSE
        SELECT i.product_id, d.warehouse_id, d.effective_on, d.kind
        INTO product, warehouse, operation_day, operation_kind
        FROM stock_document_items i JOIN stock_documents d ON d.id = i.document_id
        WHERE i.id = NEW.stock_item_id AND d.posted_at IS NOT NULL;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM products WHERE id = product AND is_stocked FOR SHARE) THEN
        RAISE EXCEPTION 'Движение допустимо только для складского товара проведённого документа' USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
        SELECT 1 FROM stock_movement_history h WHERE h.warehouse_id = warehouse AND h.product_id = product AND
        ((operation_kind = 'opening' AND (h.kind = 'opening' OR h.effective_on < operation_day))
         OR (h.kind = 'opening' AND h.effective_on > operation_day))
    ) THEN
        RAISE EXCEPTION 'Начальный остаток вводится один раз и не позже прочих движений' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END $$;

CREATE FUNCTION check_balance() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
DECLARE product integer; warehouse integer;
BEGIN
    SELECT product_id, warehouse_id INTO product, warehouse FROM stock_movement_history WHERE id = NEW.id;
    IF EXISTS (
        SELECT 1 FROM (
            SELECT sum(delta) OVER (ORDER BY effective_on, (kind <> 'opening'), id) AS running
            FROM stock_movement_history WHERE warehouse_id = warehouse AND product_id = product
        ) balances WHERE running < 0
    ) THEN
        RAISE EXCEPTION 'Отрицательный остаток товара % на складе %', product, warehouse USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END $$;

-- После приёмки нельзя менять основание проведённой поставки.
CREATE FUNCTION guard_supply_basis() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
BEGIN
    IF TG_TABLE_NAME = 'contracts' THEN
        IF EXISTS (
            SELECT 1 FROM purchase_requests r JOIN supplies s ON s.request_id = r.id
            WHERE r.contract_id = OLD.id AND s.posted_at IS NOT NULL
        ) THEN
            RAISE EXCEPTION 'По договору уже проведена поставка' USING ERRCODE = '55000';
        END IF;
    ELSIF EXISTS (
        SELECT 1 FROM supplies WHERE request_id = OLD.id AND posted_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'По заявке уже проведена поставка' USING ERRCODE = '55000';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER contracts_guard BEFORE UPDATE ON contracts
FOR EACH ROW WHEN (
    (OLD.supplier_id, OLD.buyer_id, OLD.number, OLD.signed_on, OLD.kind)
    IS DISTINCT FROM (NEW.supplier_id, NEW.buyer_id, NEW.number, NEW.signed_on, NEW.kind)
) EXECUTE FUNCTION guard_supply_basis();

CREATE TRIGGER requests_guard BEFORE UPDATE ON purchase_requests
FOR EACH ROW WHEN (
    (OLD.contract_id, OLD.number, OLD.requested_on)
    IS DISTINCT FROM (NEW.contract_id, NEW.number, NEW.requested_on)
) EXECUTE FUNCTION guard_supply_basis();

-- Переименование самой единицы тоже изменило бы старые ведомости.
CREATE FUNCTION guard_used_unit() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM products p JOIN stock_movement_history h ON h.product_id = p.id
        WHERE p.unit_id = OLD.id
    ) THEN
        RAISE EXCEPTION 'Единица уже используется в журнале' USING ERRCODE = '55000';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER units_guard BEFORE UPDATE ON units
FOR EACH ROW WHEN (OLD.symbol <> NEW.symbol OR OLD.okei_code <> NEW.okei_code)
EXECUTE FUNCTION guard_used_unit();

CREATE FUNCTION guard_product_stock_flag() RETURNS trigger
LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM stock_movement_history WHERE product_id = OLD.id
    ) THEN
        IF OLD.unit_id <> NEW.unit_id THEN
            RAISE EXCEPTION 'Нельзя менять единицу товара с движениями' USING ERRCODE = '55000';
        END IF;
        IF OLD.is_stocked AND NOT NEW.is_stocked THEN
            RAISE EXCEPTION 'Нельзя исключить товар с движениями из складского учёта' USING ERRCODE = '55000';
        END IF;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER supplies_guard BEFORE INSERT OR UPDATE OR DELETE ON supplies
FOR EACH ROW EXECUTE FUNCTION guard_document();
CREATE TRIGGER stock_documents_guard BEFORE INSERT OR UPDATE OR DELETE ON stock_documents
FOR EACH ROW EXECUTE FUNCTION guard_document();
CREATE TRIGGER supply_items_guard BEFORE INSERT OR UPDATE OR DELETE ON supply_items
FOR EACH ROW EXECUTE FUNCTION guard_document_line();
CREATE TRIGGER supply_documents_guard BEFORE INSERT OR UPDATE OR DELETE ON supply_documents
FOR EACH ROW EXECUTE FUNCTION guard_document_line();
CREATE TRIGGER stock_document_items_guard BEFORE INSERT OR UPDATE OR DELETE ON stock_document_items
FOR EACH ROW EXECUTE FUNCTION guard_document_line();
CREATE TRIGGER supplies_post AFTER UPDATE ON supplies FOR EACH ROW
WHEN (OLD.posted_at IS NULL AND NEW.posted_at IS NOT NULL) EXECUTE FUNCTION register_movements();
CREATE TRIGGER stock_documents_post AFTER UPDATE ON stock_documents FOR EACH ROW
WHEN (OLD.posted_at IS NULL AND NEW.posted_at IS NOT NULL) EXECUTE FUNCTION register_movements();
CREATE TRIGGER movements_guard BEFORE INSERT OR UPDATE OR DELETE ON stock_movements
FOR EACH ROW EXECUTE FUNCTION guard_movement();
CREATE TRIGGER movement_balance AFTER INSERT ON stock_movements
FOR EACH ROW EXECUTE FUNCTION check_balance();
CREATE TRIGGER product_stock_flag BEFORE UPDATE OF is_stocked, unit_id ON products
FOR EACH ROW EXECUTE FUNCTION guard_product_stock_flag();
