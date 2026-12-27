--
-- PostgreSQL database dump
--

\restrict srgUwfqcXsRZWTZJ5Z9icAUxbT7VFusPXGRnLUmXxozBh3g1kJmUGnzmnwwdUdM

-- Dumped from database version 18.7 (Debian 18.7-1.pgdg13+5)
-- Dumped by pg_dump version 18.7 (Debian 18.7-1.pgdg13+5)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: arabica; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA arabica;


--
-- Name: check_balance(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.check_balance() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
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


--
-- Name: guard_document(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.guard_document() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
BEGIN
    IF TG_OP <> 'INSERT' AND OLD.posted_at IS NOT NULL THEN
        RAISE EXCEPTION 'Проведённый документ закрыт для изменений' USING ERRCODE = '55000';
    END IF;
    IF TG_OP = 'INSERT' AND NEW.posted_at IS NOT NULL THEN
        RAISE EXCEPTION 'Сначала создайте черновик документа' USING ERRCODE = '55000';
    END IF;
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;


--
-- Name: guard_document_line(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.guard_document_line() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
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


--
-- Name: guard_movement(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.guard_movement() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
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


--
-- Name: guard_product_stock_flag(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.guard_product_stock_flag() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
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


--
-- Name: guard_supply_basis(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.guard_supply_basis() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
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


--
-- Name: guard_used_unit(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.guard_used_unit() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM products p JOIN stock_movement_history h ON h.product_id = p.id
        WHERE p.unit_id = OLD.id
    ) THEN
        RAISE EXCEPTION 'Единица уже используется в журнале' USING ERRCODE = '55000';
    END IF;
    RETURN NEW;
END $$;


--
-- Name: inventory_value(integer, date); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.inventory_value(p_warehouse integer, p_day date) RETURNS numeric
    LANGUAGE plpgsql STABLE STRICT
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
DECLARE result numeric;
BEGIN
    WITH balances AS (
        SELECT product_id, sum(delta) AS quantity
        FROM stock_movement_history
        WHERE warehouse_id = p_warehouse AND effective_on <= p_day GROUP BY product_id
    )
    SELECT CASE WHEN count(*) FILTER (WHERE p.accounting_price IS NULL AND b.quantity <> 0) > 0
                THEN NULL
                ELSE coalesce(sum(round(b.quantity * p.accounting_price,2)),0)
           END
    INTO result FROM balances b JOIN products p ON p.id = b.product_id;
    RETURN result;
END $$;


--
-- Name: post_stock_document(bigint); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.post_stock_document(p_id bigint) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
BEGIN
    UPDATE stock_documents SET posted_at = clock_timestamp() WHERE id = p_id AND posted_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Складской документ % отсутствует или уже проведён', p_id USING ERRCODE = '55000';
    END IF;
END $$;


--
-- Name: post_supply(bigint); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.post_supply(p_id bigint) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
BEGIN
    UPDATE supplies SET posted_at = clock_timestamp() WHERE id = p_id AND posted_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Поставка % отсутствует или уже проведена', p_id USING ERRCODE = '55000';
    END IF;
END $$;


--
-- Name: register_movements(); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.register_movements() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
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


--
-- Name: stock_balance(integer, integer, date); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.stock_balance(p_warehouse integer, p_product integer, p_day date) RETURNS numeric
    LANGUAGE plpgsql STABLE STRICT
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
DECLARE result numeric;
BEGIN
    SELECT coalesce(sum(delta), 0) INTO result
    FROM stock_movement_history
    WHERE warehouse_id = p_warehouse AND product_id = p_product AND effective_on <= p_day;
    RETURN result;
END $$;


--
-- Name: stock_report(integer, date, date); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.stock_report(p_warehouse integer, p_from date, p_to date) RETURNS TABLE(sku character varying, unit character varying, opening numeric, receipts numeric, write_offs numeric, closing numeric)
    LANGUAGE plpgsql STABLE STRICT
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
BEGIN
    IF p_from > p_to THEN
        RAISE EXCEPTION 'Начало периода позже окончания' USING ERRCODE = '22007';
    END IF;
    RETURN QUERY
    WITH totals AS (
        SELECT product_id,
               sum(delta) FILTER (WHERE effective_on < p_from OR (kind = 'opening' AND effective_on = p_from)) AS opening,
               sum(delta) FILTER (WHERE effective_on BETWEEN p_from AND p_to
                     AND (kind = 'receipt' OR (kind = 'opening' AND effective_on > p_from))) AS receipts,
               -sum(delta) FILTER (WHERE effective_on BETWEEN p_from AND p_to AND kind = 'write_off') AS write_offs,
               sum(delta) AS closing
        FROM stock_movement_history
        WHERE warehouse_id = p_warehouse AND effective_on <= p_to GROUP BY product_id
    )
    SELECT p.sku, u.symbol, coalesce(t.opening,0), coalesce(t.receipts,0),
           coalesce(t.write_offs,0), t.closing
    FROM totals t JOIN products p ON p.id = t.product_id JOIN units u ON u.id = p.unit_id
    ORDER BY p.sku;
END $$;


--
-- Name: supply_total(bigint); Type: FUNCTION; Schema: arabica; Owner: -
--

CREATE FUNCTION arabica.supply_total(p_supply bigint) RETURNS TABLE(net numeric, vat numeric, gross numeric)
    LANGUAGE plpgsql STABLE STRICT
    SET search_path TO 'arabica', 'pg_temp'
    AS $$
BEGIN
    RETURN QUERY SELECT h.net, h.vat, h.gross FROM supply_history h WHERE h.id = p_supply;
END $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: quality_documents; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.quality_documents (
    id bigint NOT NULL,
    organization_id integer NOT NULL,
    kind character varying(16) NOT NULL,
    number character varying(40) NOT NULL,
    valid_from date NOT NULL,
    valid_until date NOT NULL,
    is_demo boolean DEFAULT false NOT NULL,
    scope text NOT NULL,
    source_file text NOT NULL,
    CONSTRAINT quality_documents_check CHECK ((valid_until >= valid_from)),
    CONSTRAINT quality_documents_kind_check CHECK (((kind)::text = ANY ((ARRAY['declaration'::character varying, 'certificate'::character varying])::text[])))
);


--
-- Name: active_quality_documents; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.active_quality_documents AS
 SELECT id,
    organization_id,
    kind,
    number,
    valid_from,
    valid_until,
    is_demo,
    scope,
    source_file
   FROM arabica.quality_documents
  WHERE ((NOT is_demo) AND ((((CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Moscow'::text))::date >= valid_from) AND (((CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Moscow'::text))::date <= valid_until)));


--
-- Name: categories; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.categories (
    id integer NOT NULL,
    name character varying(80) NOT NULL
);


--
-- Name: categories_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.categories ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.categories_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: contracts; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.contracts (
    id bigint NOT NULL,
    supplier_id integer NOT NULL,
    buyer_id integer NOT NULL,
    number character varying(32) NOT NULL,
    signed_on date NOT NULL,
    kind character varying(20) NOT NULL,
    terms text,
    CONSTRAINT contracts_check CHECK ((supplier_id <> buyer_id)),
    CONSTRAINT contracts_kind_check CHECK (((kind)::text = ANY ((ARRAY['supply'::character varying, 'production'::character varying])::text[])))
);


--
-- Name: contracts_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.contracts ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.contracts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: products; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.products (
    id integer NOT NULL,
    sku character varying(24) NOT NULL,
    name character varying(150) NOT NULL,
    category_id integer NOT NULL,
    unit_id integer NOT NULL,
    accounting_price numeric(12,2),
    min_quantity numeric(12,3),
    is_stocked boolean DEFAULT true NOT NULL,
    CONSTRAINT products_accounting_price_check CHECK ((accounting_price >= (0)::numeric)),
    CONSTRAINT products_min_quantity_check CHECK ((min_quantity >= (0)::numeric))
);


--
-- Name: stock_document_items; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.stock_document_items (
    id bigint NOT NULL,
    document_id bigint NOT NULL,
    product_id integer NOT NULL,
    quantity numeric(12,3) NOT NULL,
    CONSTRAINT stock_document_items_quantity_check CHECK ((quantity > (0)::numeric))
);


--
-- Name: stock_documents; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.stock_documents (
    id bigint NOT NULL,
    warehouse_id integer NOT NULL,
    employee_id integer NOT NULL,
    kind character varying(16) NOT NULL,
    number character varying(40) NOT NULL,
    effective_on date NOT NULL,
    source_note text NOT NULL,
    posted_at timestamp with time zone,
    CONSTRAINT stock_documents_kind_check CHECK (((kind)::text = ANY ((ARRAY['opening'::character varying, 'write_off'::character varying])::text[])))
);


--
-- Name: stock_movements; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.stock_movements (
    id bigint NOT NULL,
    supply_item_id bigint,
    stock_item_id bigint,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT stock_movements_check CHECK ((num_nonnulls(supply_item_id, stock_item_id) = 1))
);


--
-- Name: supplies; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.supplies (
    id bigint NOT NULL,
    request_id bigint NOT NULL,
    warehouse_id integer NOT NULL,
    accepted_by integer NOT NULL,
    received_on date NOT NULL,
    posted_at timestamp with time zone
);


--
-- Name: supply_items; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.supply_items (
    id bigint NOT NULL,
    supply_id bigint NOT NULL,
    product_id integer NOT NULL,
    quantity numeric(12,3) NOT NULL,
    unit_price numeric(12,2) NOT NULL,
    vat_rate numeric(5,2) NOT NULL,
    CONSTRAINT supply_items_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT supply_items_unit_price_check CHECK ((unit_price >= (0)::numeric)),
    CONSTRAINT supply_items_vat_rate_check CHECK (((vat_rate >= (0)::numeric) AND (vat_rate <= (100)::numeric)))
);


--
-- Name: stock_movement_history; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.stock_movement_history AS
 SELECT m.id,
    s.warehouse_id,
    i.product_id,
    s.received_on AS effective_on,
    'receipt'::character varying(16) AS kind,
    i.quantity AS delta,
    s.id AS document_id,
    m.recorded_at
   FROM ((arabica.stock_movements m
     JOIN arabica.supply_items i ON ((i.id = m.supply_item_id)))
     JOIN arabica.supplies s ON ((s.id = i.supply_id)))
UNION ALL
 SELECT m.id,
    d.warehouse_id,
    i.product_id,
    d.effective_on,
    d.kind,
        CASE
            WHEN ((d.kind)::text = 'opening'::text) THEN i.quantity
            ELSE (- i.quantity)
        END AS delta,
    d.id AS document_id,
    m.recorded_at
   FROM ((arabica.stock_movements m
     JOIN arabica.stock_document_items i ON ((i.id = m.stock_item_id)))
     JOIN arabica.stock_documents d ON ((d.id = i.document_id)));


--
-- Name: units; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.units (
    id integer NOT NULL,
    okei_code character varying(3) NOT NULL,
    symbol character varying(12) NOT NULL,
    CONSTRAINT units_okei_code_check CHECK (((okei_code)::text ~ '^[0-9]{3}$'::text))
);


--
-- Name: warehouses; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.warehouses (
    id integer NOT NULL,
    organization_id integer NOT NULL,
    name character varying(100) NOT NULL,
    posting_revision bigint DEFAULT 0 NOT NULL
);


--
-- Name: current_stock; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.current_stock AS
 WITH balances AS (
         SELECT stock_movement_history.warehouse_id,
            stock_movement_history.product_id,
            sum(stock_movement_history.delta) AS quantity
           FROM arabica.stock_movement_history
          WHERE (stock_movement_history.effective_on <= ((CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Moscow'::text))::date)
          GROUP BY stock_movement_history.warehouse_id, stock_movement_history.product_id
        )
 SELECT w.id AS warehouse_id,
    p.id AS product_id,
    p.sku,
    p.name,
    u.symbol AS unit,
    (COALESCE(b.quantity, (0)::numeric))::numeric(12,3) AS quantity,
    p.min_quantity,
    p.accounting_price
   FROM (((arabica.warehouses w
     CROSS JOIN arabica.products p)
     JOIN arabica.units u ON ((u.id = p.unit_id)))
     LEFT JOIN balances b ON (((b.warehouse_id = w.id) AND (b.product_id = p.id))))
  WHERE p.is_stocked;


--
-- Name: employees; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.employees (
    id integer NOT NULL,
    organization_id integer NOT NULL,
    position_id integer NOT NULL,
    full_name character varying(150) NOT NULL
);


--
-- Name: employees_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.employees ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.employees_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: low_stock; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.low_stock AS
 SELECT warehouse_id,
    product_id,
    sku,
    name,
    unit,
    quantity,
    min_quantity,
    accounting_price
   FROM arabica.current_stock
  WHERE ((min_quantity IS NOT NULL) AND (quantity < min_quantity));


--
-- Name: organizations; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.organizations (
    id integer NOT NULL,
    code character varying(20) NOT NULL,
    name character varying(150) NOT NULL,
    inn character varying(12),
    kpp character varying(9),
    address text,
    director character varying(150),
    CONSTRAINT organizations_inn_check CHECK (((inn)::text ~ '^[0-9]{10}([0-9]{2})?$'::text)),
    CONSTRAINT organizations_kpp_check CHECK (((kpp)::text ~ '^[0-9]{9}$'::text))
);


--
-- Name: organizations_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.organizations ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.organizations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: positions; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.positions (
    id integer NOT NULL,
    name character varying(80) NOT NULL
);


--
-- Name: positions_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.positions ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.positions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: products_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.products ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.products_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: purchase_requests; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.purchase_requests (
    id bigint NOT NULL,
    contract_id bigint NOT NULL,
    number character varying(32) NOT NULL,
    requested_on date NOT NULL
);


--
-- Name: purchase_requests_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.purchase_requests ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.purchase_requests_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: quality_document_products; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.quality_document_products (
    document_id bigint NOT NULL,
    product_id integer NOT NULL
);


--
-- Name: quality_documents_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.quality_documents ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.quality_documents_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: sale_items; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.sale_items (
    id bigint NOT NULL,
    sale_id bigint NOT NULL,
    product_id integer NOT NULL,
    quantity numeric(12,3) NOT NULL,
    unit_price numeric(12,2) NOT NULL,
    CONSTRAINT sale_items_check CHECK (((quantity > (0)::numeric) AND (unit_price >= (0)::numeric)))
);


--
-- Name: sale_items_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.sale_items ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.sale_items_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: sales; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.sales (
    id bigint NOT NULL,
    cashier_id integer NOT NULL,
    receipt_number character varying(40) NOT NULL,
    sold_at timestamp with time zone NOT NULL,
    payment_method character varying(16) NOT NULL,
    source_file text NOT NULL,
    CONSTRAINT sales_payment_method_check CHECK (((payment_method)::text = ANY ((ARRAY['cash'::character varying, 'cashless'::character varying])::text[])))
);


--
-- Name: sales_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.sales ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.sales_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: stock_document_items_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.stock_document_items ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.stock_document_items_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: stock_documents_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.stock_documents ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.stock_documents_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: stock_movements_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.stock_movements ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.stock_movements_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: stock_value; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.stock_value AS
 SELECT warehouse_id,
    product_id,
    sku,
    name,
    quantity,
    accounting_price,
        CASE
            WHEN (quantity = (0)::numeric) THEN (0)::numeric
            ELSE round((quantity * accounting_price), 2)
        END AS value
   FROM arabica.current_stock;


--
-- Name: suppliers; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.suppliers AS
 SELECT id,
    code,
    name,
    inn,
    kpp,
    address,
    director
   FROM arabica.organizations o
  WHERE (EXISTS ( SELECT 1
           FROM arabica.contracts c
          WHERE (c.supplier_id = o.id)));


--
-- Name: supplies_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.supplies ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.supplies_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: supply_amount_lines; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.supply_amount_lines AS
 SELECT id,
    supply_id,
    product_id,
    quantity,
    unit_price,
    vat_rate,
    round((quantity * unit_price), 2) AS net,
    round(((round((quantity * unit_price), 2) * vat_rate) / (100)::numeric), 2) AS vat
   FROM arabica.supply_items i;


--
-- Name: supply_documents; Type: TABLE; Schema: arabica; Owner: -
--

CREATE TABLE arabica.supply_documents (
    id bigint NOT NULL,
    supply_id bigint NOT NULL,
    kind character varying(24) NOT NULL,
    number character varying(32) NOT NULL,
    issued_on date NOT NULL,
    source_file text NOT NULL,
    carrier_id integer,
    package_count integer,
    net_kg numeric(12,3),
    gross_kg numeric(12,3),
    declared_value numeric(12,2),
    CONSTRAINT supply_documents_check CHECK ((((kind)::text = 'transport_note'::text) OR (num_nonnulls(carrier_id, package_count, net_kg, gross_kg, declared_value) = 0))),
    CONSTRAINT supply_documents_check1 CHECK (((package_count > 0) AND (net_kg > (0)::numeric) AND (gross_kg > (0)::numeric) AND (gross_kg >= net_kg) AND (declared_value >= (0)::numeric))),
    CONSTRAINT supply_documents_kind_check CHECK (((kind)::text = ANY ((ARRAY['goods_note'::character varying, 'transport_note'::character varying, 'invoice'::character varying])::text[])))
);


--
-- Name: supply_documents_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.supply_documents ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.supply_documents_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: supply_history; Type: VIEW; Schema: arabica; Owner: -
--

CREATE VIEW arabica.supply_history AS
 WITH totals AS (
         SELECT supply_amount_lines.supply_id,
            sum(supply_amount_lines.net) AS net,
            sum(supply_amount_lines.vat) AS vat
           FROM arabica.supply_amount_lines
          GROUP BY supply_amount_lines.supply_id
        )
 SELECT s.id,
    s.warehouse_id,
    s.received_on,
    s.posted_at,
    r.number AS request_number,
    o.name AS supplier,
    g.number AS goods_note,
    t.number AS transport_note,
    f.number AS invoice,
    COALESCE(totals.net, (0)::numeric) AS net,
    COALESCE(totals.vat, (0)::numeric) AS vat,
    COALESCE((totals.net + totals.vat), (0)::numeric) AS gross,
    o.code AS supplier_code,
    g.issued_on AS goods_note_date
   FROM (((((((arabica.supplies s
     JOIN arabica.purchase_requests r ON ((r.id = s.request_id)))
     JOIN arabica.contracts c ON ((c.id = r.contract_id)))
     JOIN arabica.organizations o ON ((o.id = c.supplier_id)))
     LEFT JOIN arabica.supply_documents g ON (((g.supply_id = s.id) AND ((g.kind)::text = 'goods_note'::text))))
     LEFT JOIN arabica.supply_documents t ON (((t.supply_id = s.id) AND ((t.kind)::text = 'transport_note'::text))))
     LEFT JOIN arabica.supply_documents f ON (((f.supply_id = s.id) AND ((f.kind)::text = 'invoice'::text))))
     LEFT JOIN totals ON ((totals.supply_id = s.id)));


--
-- Name: supply_items_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.supply_items ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.supply_items_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: units_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.units ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.units_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: warehouses_id_seq; Type: SEQUENCE; Schema: arabica; Owner: -
--

ALTER TABLE arabica.warehouses ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME arabica.warehouses_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Data for Name: categories; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.categories (id, name) FROM stdin;
1	Кофе
2	Молоко
3	Сиропы
4	Прочее сырьё
5	Упаковка
6	Напитки меню
\.


--
-- Data for Name: contracts; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.contracts (id, supplier_id, buyer_id, number, signed_on, kind, terms) FROM stdin;
1	2	1	215	2026-08-28	supply	100% предоплата. Отгрузка через 2–5 дней после оплаты и согласования заявки.
2	2	1	216	2026-08-28	production	Обжарка и фасовка кофе по отдельным заказам-спецификациям.
\.


--
-- Data for Name: employees; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.employees (id, organization_id, position_id, full_name) FROM stdin;
1	1	1	Петрова Елена Викторовна
2	1	2	Соколов Илья Андреевич
\.


--
-- Data for Name: organizations; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.organizations (id, code, name, inn, kpp, address, director) FROM stdin;
1	ORG-001	ООО «Арабика»	7705234567	770501001	г. Москва, ул. Покровка, д. 21	Петрова Елена Викторовна
3	CARRIER-01	ООО «ГородЛогистик»	\N	\N	\N	\N
4	SERVICE-01	ООО «КофеСервис»	7706123456	770601001	г. Москва, ул. Сервисная, д. 5	\N
2	ORG-002	ООО «КофеТрейд»	7704123456	770401001	г. Москва, ул. Правды, д. 12	Иванов Алексей Сергеевич
\.


--
-- Data for Name: positions; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.positions (id, name) FROM stdin;
1	Управляющий
2	Кладовщик
\.


--
-- Data for Name: products; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.products (id, sku, name, category_id, unit_id, accounting_price, min_quantity, is_stocked) FROM stdin;
1	FD001	Какао-порошок	4	1	780.00	\N	t
2	FD002	Сахар	4	1	85.00	\N	t
3	FD003	Чай чёрный	4	1	1200.00	\N	t
4	CF001	Arabica Ethiopia	1	1	1800.00	\N	t
5	CF002	Brazil Santos	1	1	1500.00	\N	t
6	SY001	Сироп ванильный	3	2	550.00	\N	t
7	SY002	Сироп карамельный	3	2	570.00	\N	t
8	ML001	Молоко 3,2%	2	2	95.00	\N	t
9	ML002	Молоко овсяное	2	2	190.00	\N	t
10	MENU-CAP250	Капучино 250 мл	6	3	\N	\N	f
11	MENU-AME250	Американо 250 мл	6	3	\N	\N	f
12	PK001	Стакан 250 мл	5	3	7.00	\N	t
13	PK002	Стакан 350 мл	5	3	9.00	\N	t
14	PK003	Крышка 80 мм	5	3	4.00	\N	t
15	PK004	Алюминиевая капсула	5	3	\N	\N	t
\.


--
-- Data for Name: purchase_requests; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.purchase_requests (id, contract_id, number, requested_on) FROM stdin;
1	1	215-01	2026-08-28
\.


--
-- Data for Name: quality_document_products; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.quality_document_products (document_id, product_id) FROM stdin;
1	5
1	4
3	15
\.


--
-- Data for Name: quality_documents; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.quality_documents (id, organization_id, kind, number, valid_from, valid_until, is_demo, scope, source_file) FROM stdin;
1	2	declaration	DECL-COF-01	2026-08-25	2029-08-24	t	Кофе жареный в зёрнах, 1 кг.	Documents/ARABICA_Premium/PDF/05_Декларация кофе.pdf
2	2	certificate	ISO-DEMO-01	2026-08-25	2029-08-24	t	Система менеджмента производства кофе.	Documents/ARABICA_Premium/PDF/06_Сертификат ISO.pdf
3	2	declaration	DECL-CAP-01	2026-08-25	2030-08-24	t	Алюминиевые контейнеры для кофе.	Documents/ARABICA_Premium/PDF/08_Декларация упаковки.pdf
\.


--
-- Data for Name: sale_items; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.sale_items (id, sale_id, product_id, quantity, unit_price) FROM stdin;
1	1	10	2.000	240.00
2	1	11	1.000	180.00
\.


--
-- Data for Name: sales; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.sales (id, cashier_id, receipt_number, sold_at, payment_method, source_file) FROM stdin;
1	2	CHK-001	2026-09-01 06:15:00+00	cashless	Documents/ARABICA_Premium/PDF/13_Кассовый чек.pdf
\.


--
-- Data for Name: stock_document_items; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.stock_document_items (id, document_id, product_id, quantity) FROM stdin;
1	1	1	2.000
2	1	2	10.000
3	1	3	1.000
4	1	4	8.000
5	1	5	7.000
6	1	6	3.000
7	1	7	4.000
8	1	8	24.000
9	1	9	8.000
10	1	12	240.000
11	1	13	200.000
12	1	14	240.000
13	2	1	0.500
14	2	2	2.000
15	2	3	0.200
16	2	4	1.000
17	2	5	2.000
18	2	6	1.000
19	2	7	1.000
20	2	8	6.000
21	2	9	2.000
22	2	12	60.000
23	2	13	50.000
24	2	14	60.000
\.


--
-- Data for Name: stock_documents; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.stock_documents (id, warehouse_id, employee_id, kind, number, effective_on, source_note, posted_at) FROM stdin;
1	1	2	opening	016-OPEN	2026-08-30	Ведомость 016, начальное количество. Технический ключ 016-OPEN.	2026-12-27 14:03:25.575256+00
2	1	2	write_off	016-OUT	2026-08-31	Ведомость 016, колонка Расход. Технический ключ 016-OUT; отдельные акты не предоставлены.	2026-12-27 14:03:25.580072+00
\.


--
-- Data for Name: stock_movements; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.stock_movements (id, supply_item_id, stock_item_id, recorded_at) FROM stdin;
1	\N	1	2026-12-27 14:03:25.575569+00
2	\N	2	2026-12-27 14:03:25.576173+00
3	\N	3	2026-12-27 14:03:25.576404+00
4	\N	4	2026-12-27 14:03:25.576576+00
5	\N	5	2026-12-27 14:03:25.576744+00
6	\N	6	2026-12-27 14:03:25.576916+00
7	\N	7	2026-12-27 14:03:25.577105+00
8	\N	8	2026-12-27 14:03:25.577126+00
9	\N	9	2026-12-27 14:03:25.577144+00
10	\N	10	2026-12-27 14:03:25.57716+00
11	\N	11	2026-12-27 14:03:25.577177+00
12	\N	12	2026-12-27 14:03:25.577191+00
13	1	\N	2026-12-27 14:03:25.579544+00
14	2	\N	2026-12-27 14:03:25.579616+00
15	3	\N	2026-12-27 14:03:25.579654+00
16	4	\N	2026-12-27 14:03:25.579687+00
17	5	\N	2026-12-27 14:03:25.57972+00
18	6	\N	2026-12-27 14:03:25.579753+00
19	\N	13	2026-12-27 14:03:25.580173+00
20	\N	14	2026-12-27 14:03:25.580204+00
21	\N	15	2026-12-27 14:03:25.580221+00
22	\N	16	2026-12-27 14:03:25.580236+00
23	\N	17	2026-12-27 14:03:25.580249+00
24	\N	18	2026-12-27 14:03:25.580263+00
25	\N	19	2026-12-27 14:03:25.580276+00
26	\N	20	2026-12-27 14:03:25.580293+00
27	\N	21	2026-12-27 14:03:25.580306+00
28	\N	22	2026-12-27 14:03:25.580319+00
29	\N	23	2026-12-27 14:03:25.580332+00
30	\N	24	2026-12-27 14:03:25.580348+00
\.


--
-- Data for Name: supplies; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.supplies (id, request_id, warehouse_id, accepted_by, received_on, posted_at) FROM stdin;
1	1	1	2	2026-08-31	2026-12-27 14:03:25.57902+00
\.


--
-- Data for Name: supply_documents; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.supply_documents (id, supply_id, kind, number, issued_on, source_file, carrier_id, package_count, net_kg, gross_kg, declared_value) FROM stdin;
1	1	goods_note	143	2026-08-31	Documents/ARABICA_Premium/PDF/09_Товарная накладная.pdf	\N	\N	\N	\N	\N
2	1	invoice	128	2026-08-31	Documents/ARABICA_Premium/PDF/11_Счёт-фактура.pdf	\N	\N	\N	\N	\N
3	1	transport_note	123	2026-08-31	Documents/ARABICA_Premium/PDF/10_Транспортная накладная.pdf	3	6	38.000	42.000	24904.00
\.


--
-- Data for Name: supply_items; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.supply_items (id, supply_id, product_id, quantity, unit_price, vat_rate) FROM stdin;
1	1	4	5.000	1800.00	22.00
2	1	5	5.000	1500.00	22.00
3	1	6	2.000	550.00	22.00
4	1	8	20.000	95.00	10.00
5	1	12	100.000	7.00	22.00
6	1	14	100.000	4.00	22.00
\.


--
-- Data for Name: units; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.units (id, okei_code, symbol) FROM stdin;
1	166	кг
2	112	л
3	796	шт
\.


--
-- Data for Name: warehouses; Type: TABLE DATA; Schema: arabica; Owner: -
--

COPY arabica.warehouses (id, organization_id, name, posting_revision) FROM stdin;
1	1	Склад сырья и упаковки	3
\.


--
-- Name: categories_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.categories_id_seq', 6, true);


--
-- Name: contracts_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.contracts_id_seq', 2, true);


--
-- Name: employees_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.employees_id_seq', 2, true);


--
-- Name: organizations_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.organizations_id_seq', 4, true);


--
-- Name: positions_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.positions_id_seq', 2, true);


--
-- Name: products_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.products_id_seq', 15, true);


--
-- Name: purchase_requests_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.purchase_requests_id_seq', 1, true);


--
-- Name: quality_documents_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.quality_documents_id_seq', 3, true);


--
-- Name: sale_items_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.sale_items_id_seq', 2, true);


--
-- Name: sales_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.sales_id_seq', 1, true);


--
-- Name: stock_document_items_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.stock_document_items_id_seq', 24, true);


--
-- Name: stock_documents_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.stock_documents_id_seq', 2, true);


--
-- Name: stock_movements_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.stock_movements_id_seq', 30, true);


--
-- Name: supplies_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.supplies_id_seq', 1, true);


--
-- Name: supply_documents_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.supply_documents_id_seq', 3, true);


--
-- Name: supply_items_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.supply_items_id_seq', 6, true);


--
-- Name: units_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.units_id_seq', 3, true);


--
-- Name: warehouses_id_seq; Type: SEQUENCE SET; Schema: arabica; Owner: -
--

SELECT pg_catalog.setval('arabica.warehouses_id_seq', 1, true);


--
-- Name: categories categories_name_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.categories
    ADD CONSTRAINT categories_name_key UNIQUE (name);


--
-- Name: categories categories_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);


--
-- Name: contracts contracts_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.contracts
    ADD CONSTRAINT contracts_pkey PRIMARY KEY (id);


--
-- Name: contracts contracts_supplier_id_buyer_id_number_signed_on_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.contracts
    ADD CONSTRAINT contracts_supplier_id_buyer_id_number_signed_on_key UNIQUE (supplier_id, buyer_id, number, signed_on);


--
-- Name: employees employees_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.employees
    ADD CONSTRAINT employees_pkey PRIMARY KEY (id);


--
-- Name: organizations organizations_code_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.organizations
    ADD CONSTRAINT organizations_code_key UNIQUE (code);


--
-- Name: organizations organizations_inn_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.organizations
    ADD CONSTRAINT organizations_inn_key UNIQUE (inn);


--
-- Name: organizations organizations_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.organizations
    ADD CONSTRAINT organizations_pkey PRIMARY KEY (id);


--
-- Name: positions positions_name_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.positions
    ADD CONSTRAINT positions_name_key UNIQUE (name);


--
-- Name: positions positions_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.positions
    ADD CONSTRAINT positions_pkey PRIMARY KEY (id);


--
-- Name: products products_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (id);


--
-- Name: products products_sku_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.products
    ADD CONSTRAINT products_sku_key UNIQUE (sku);


--
-- Name: purchase_requests purchase_requests_contract_id_number_requested_on_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.purchase_requests
    ADD CONSTRAINT purchase_requests_contract_id_number_requested_on_key UNIQUE (contract_id, number, requested_on);


--
-- Name: purchase_requests purchase_requests_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.purchase_requests
    ADD CONSTRAINT purchase_requests_pkey PRIMARY KEY (id);


--
-- Name: quality_document_products quality_document_products_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.quality_document_products
    ADD CONSTRAINT quality_document_products_pkey PRIMARY KEY (document_id, product_id);


--
-- Name: quality_documents quality_documents_organization_id_kind_number_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.quality_documents
    ADD CONSTRAINT quality_documents_organization_id_kind_number_key UNIQUE (organization_id, kind, number);


--
-- Name: quality_documents quality_documents_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.quality_documents
    ADD CONSTRAINT quality_documents_pkey PRIMARY KEY (id);


--
-- Name: quality_documents quality_documents_source_file_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.quality_documents
    ADD CONSTRAINT quality_documents_source_file_key UNIQUE (source_file);


--
-- Name: sale_items sale_items_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sale_items
    ADD CONSTRAINT sale_items_pkey PRIMARY KEY (id);


--
-- Name: sale_items sale_items_sale_id_product_id_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sale_items
    ADD CONSTRAINT sale_items_sale_id_product_id_key UNIQUE (sale_id, product_id);


--
-- Name: sales sales_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sales
    ADD CONSTRAINT sales_pkey PRIMARY KEY (id);


--
-- Name: sales sales_receipt_number_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sales
    ADD CONSTRAINT sales_receipt_number_key UNIQUE (receipt_number);


--
-- Name: sales sales_source_file_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sales
    ADD CONSTRAINT sales_source_file_key UNIQUE (source_file);


--
-- Name: stock_document_items stock_document_items_document_id_product_id_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_document_items
    ADD CONSTRAINT stock_document_items_document_id_product_id_key UNIQUE (document_id, product_id);


--
-- Name: stock_document_items stock_document_items_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_document_items
    ADD CONSTRAINT stock_document_items_pkey PRIMARY KEY (id);


--
-- Name: stock_documents stock_documents_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_documents
    ADD CONSTRAINT stock_documents_pkey PRIMARY KEY (id);


--
-- Name: stock_documents stock_documents_warehouse_id_kind_number_effective_on_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_documents
    ADD CONSTRAINT stock_documents_warehouse_id_kind_number_effective_on_key UNIQUE (warehouse_id, kind, number, effective_on);


--
-- Name: stock_movements stock_movements_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_movements
    ADD CONSTRAINT stock_movements_pkey PRIMARY KEY (id);


--
-- Name: stock_movements stock_movements_stock_item_id_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_movements
    ADD CONSTRAINT stock_movements_stock_item_id_key UNIQUE (stock_item_id);


--
-- Name: stock_movements stock_movements_supply_item_id_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_movements
    ADD CONSTRAINT stock_movements_supply_item_id_key UNIQUE (supply_item_id);


--
-- Name: supplies supplies_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supplies
    ADD CONSTRAINT supplies_pkey PRIMARY KEY (id);


--
-- Name: supply_documents supply_documents_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_documents
    ADD CONSTRAINT supply_documents_pkey PRIMARY KEY (id);


--
-- Name: supply_documents supply_documents_source_file_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_documents
    ADD CONSTRAINT supply_documents_source_file_key UNIQUE (source_file);


--
-- Name: supply_documents supply_documents_supply_id_kind_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_documents
    ADD CONSTRAINT supply_documents_supply_id_kind_key UNIQUE (supply_id, kind);


--
-- Name: supply_items supply_items_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_items
    ADD CONSTRAINT supply_items_pkey PRIMARY KEY (id);


--
-- Name: supply_items supply_items_supply_id_product_id_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_items
    ADD CONSTRAINT supply_items_supply_id_product_id_key UNIQUE (supply_id, product_id);


--
-- Name: units units_okei_code_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.units
    ADD CONSTRAINT units_okei_code_key UNIQUE (okei_code);


--
-- Name: units units_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.units
    ADD CONSTRAINT units_pkey PRIMARY KEY (id);


--
-- Name: units units_symbol_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.units
    ADD CONSTRAINT units_symbol_key UNIQUE (symbol);


--
-- Name: warehouses warehouses_organization_id_name_key; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.warehouses
    ADD CONSTRAINT warehouses_organization_id_name_key UNIQUE (organization_id, name);


--
-- Name: warehouses warehouses_pkey; Type: CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.warehouses
    ADD CONSTRAINT warehouses_pkey PRIMARY KEY (id);


--
-- Name: contracts_buyer_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX contracts_buyer_idx ON arabica.contracts USING btree (buyer_id);


--
-- Name: employees_organization_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX employees_organization_idx ON arabica.employees USING btree (organization_id);


--
-- Name: employees_position_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX employees_position_idx ON arabica.employees USING btree (position_id);


--
-- Name: products_category_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX products_category_idx ON arabica.products USING btree (category_id);


--
-- Name: products_unit_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX products_unit_idx ON arabica.products USING btree (unit_id);


--
-- Name: quality_products_product_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX quality_products_product_idx ON arabica.quality_document_products USING btree (product_id);


--
-- Name: sale_items_product_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX sale_items_product_idx ON arabica.sale_items USING btree (product_id);


--
-- Name: sales_cashier_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX sales_cashier_idx ON arabica.sales USING btree (cashier_id);


--
-- Name: sales_date_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX sales_date_idx ON arabica.sales USING btree (sold_at);


--
-- Name: stock_documents_employee_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX stock_documents_employee_idx ON arabica.stock_documents USING btree (employee_id);


--
-- Name: stock_documents_warehouse_date_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX stock_documents_warehouse_date_idx ON arabica.stock_documents USING btree (warehouse_id, effective_on);


--
-- Name: stock_items_product_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX stock_items_product_idx ON arabica.stock_document_items USING btree (product_id);


--
-- Name: supplies_receiver_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX supplies_receiver_idx ON arabica.supplies USING btree (accepted_by);


--
-- Name: supplies_request_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX supplies_request_idx ON arabica.supplies USING btree (request_id);


--
-- Name: supplies_warehouse_date_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX supplies_warehouse_date_idx ON arabica.supplies USING btree (warehouse_id, received_on);


--
-- Name: supply_documents_carrier_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX supply_documents_carrier_idx ON arabica.supply_documents USING btree (carrier_id);


--
-- Name: supply_items_product_idx; Type: INDEX; Schema: arabica; Owner: -
--

CREATE INDEX supply_items_product_idx ON arabica.supply_items USING btree (product_id);


--
-- Name: contracts contracts_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER contracts_guard BEFORE UPDATE ON arabica.contracts FOR EACH ROW WHEN ((((((old.supplier_id IS DISTINCT FROM new.supplier_id) OR (old.buyer_id IS DISTINCT FROM new.buyer_id)) OR ((old.number)::text IS DISTINCT FROM (new.number)::text)) OR (old.signed_on IS DISTINCT FROM new.signed_on)) OR ((old.kind)::text IS DISTINCT FROM (new.kind)::text))) EXECUTE FUNCTION arabica.guard_supply_basis();


--
-- Name: stock_movements movement_balance; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER movement_balance AFTER INSERT ON arabica.stock_movements FOR EACH ROW EXECUTE FUNCTION arabica.check_balance();


--
-- Name: stock_movements movements_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER movements_guard BEFORE INSERT OR DELETE OR UPDATE ON arabica.stock_movements FOR EACH ROW EXECUTE FUNCTION arabica.guard_movement();


--
-- Name: products product_stock_flag; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER product_stock_flag BEFORE UPDATE OF is_stocked, unit_id ON arabica.products FOR EACH ROW EXECUTE FUNCTION arabica.guard_product_stock_flag();


--
-- Name: purchase_requests requests_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER requests_guard BEFORE UPDATE ON arabica.purchase_requests FOR EACH ROW WHEN ((((old.contract_id IS DISTINCT FROM new.contract_id) OR ((old.number)::text IS DISTINCT FROM (new.number)::text)) OR (old.requested_on IS DISTINCT FROM new.requested_on))) EXECUTE FUNCTION arabica.guard_supply_basis();


--
-- Name: stock_document_items stock_document_items_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER stock_document_items_guard BEFORE INSERT OR DELETE OR UPDATE ON arabica.stock_document_items FOR EACH ROW EXECUTE FUNCTION arabica.guard_document_line();


--
-- Name: stock_documents stock_documents_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER stock_documents_guard BEFORE INSERT OR DELETE OR UPDATE ON arabica.stock_documents FOR EACH ROW EXECUTE FUNCTION arabica.guard_document();


--
-- Name: stock_documents stock_documents_post; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER stock_documents_post AFTER UPDATE ON arabica.stock_documents FOR EACH ROW WHEN (((old.posted_at IS NULL) AND (new.posted_at IS NOT NULL))) EXECUTE FUNCTION arabica.register_movements();


--
-- Name: supplies supplies_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER supplies_guard BEFORE INSERT OR DELETE OR UPDATE ON arabica.supplies FOR EACH ROW EXECUTE FUNCTION arabica.guard_document();


--
-- Name: supplies supplies_post; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER supplies_post AFTER UPDATE ON arabica.supplies FOR EACH ROW WHEN (((old.posted_at IS NULL) AND (new.posted_at IS NOT NULL))) EXECUTE FUNCTION arabica.register_movements();


--
-- Name: supply_documents supply_documents_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER supply_documents_guard BEFORE INSERT OR DELETE OR UPDATE ON arabica.supply_documents FOR EACH ROW EXECUTE FUNCTION arabica.guard_document_line();


--
-- Name: supply_items supply_items_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER supply_items_guard BEFORE INSERT OR DELETE OR UPDATE ON arabica.supply_items FOR EACH ROW EXECUTE FUNCTION arabica.guard_document_line();


--
-- Name: units units_guard; Type: TRIGGER; Schema: arabica; Owner: -
--

CREATE TRIGGER units_guard BEFORE UPDATE ON arabica.units FOR EACH ROW WHEN ((((old.symbol)::text <> (new.symbol)::text) OR ((old.okei_code)::text <> (new.okei_code)::text))) EXECUTE FUNCTION arabica.guard_used_unit();


--
-- Name: contracts contracts_buyer_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.contracts
    ADD CONSTRAINT contracts_buyer_id_fkey FOREIGN KEY (buyer_id) REFERENCES arabica.organizations(id);


--
-- Name: contracts contracts_supplier_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.contracts
    ADD CONSTRAINT contracts_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES arabica.organizations(id);


--
-- Name: employees employees_organization_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.employees
    ADD CONSTRAINT employees_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES arabica.organizations(id);


--
-- Name: employees employees_position_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.employees
    ADD CONSTRAINT employees_position_id_fkey FOREIGN KEY (position_id) REFERENCES arabica.positions(id);


--
-- Name: products products_category_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.products
    ADD CONSTRAINT products_category_id_fkey FOREIGN KEY (category_id) REFERENCES arabica.categories(id);


--
-- Name: products products_unit_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.products
    ADD CONSTRAINT products_unit_id_fkey FOREIGN KEY (unit_id) REFERENCES arabica.units(id);


--
-- Name: purchase_requests purchase_requests_contract_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.purchase_requests
    ADD CONSTRAINT purchase_requests_contract_id_fkey FOREIGN KEY (contract_id) REFERENCES arabica.contracts(id);


--
-- Name: quality_document_products quality_document_products_document_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.quality_document_products
    ADD CONSTRAINT quality_document_products_document_id_fkey FOREIGN KEY (document_id) REFERENCES arabica.quality_documents(id);


--
-- Name: quality_document_products quality_document_products_product_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.quality_document_products
    ADD CONSTRAINT quality_document_products_product_id_fkey FOREIGN KEY (product_id) REFERENCES arabica.products(id);


--
-- Name: quality_documents quality_documents_organization_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.quality_documents
    ADD CONSTRAINT quality_documents_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES arabica.organizations(id);


--
-- Name: sale_items sale_items_product_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sale_items
    ADD CONSTRAINT sale_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES arabica.products(id);


--
-- Name: sale_items sale_items_sale_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sale_items
    ADD CONSTRAINT sale_items_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES arabica.sales(id);


--
-- Name: sales sales_cashier_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.sales
    ADD CONSTRAINT sales_cashier_id_fkey FOREIGN KEY (cashier_id) REFERENCES arabica.employees(id);


--
-- Name: stock_document_items stock_document_items_document_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_document_items
    ADD CONSTRAINT stock_document_items_document_id_fkey FOREIGN KEY (document_id) REFERENCES arabica.stock_documents(id);


--
-- Name: stock_document_items stock_document_items_product_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_document_items
    ADD CONSTRAINT stock_document_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES arabica.products(id);


--
-- Name: stock_documents stock_documents_employee_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_documents
    ADD CONSTRAINT stock_documents_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES arabica.employees(id);


--
-- Name: stock_documents stock_documents_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_documents
    ADD CONSTRAINT stock_documents_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES arabica.warehouses(id);


--
-- Name: stock_movements stock_movements_stock_item_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_movements
    ADD CONSTRAINT stock_movements_stock_item_id_fkey FOREIGN KEY (stock_item_id) REFERENCES arabica.stock_document_items(id);


--
-- Name: stock_movements stock_movements_supply_item_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.stock_movements
    ADD CONSTRAINT stock_movements_supply_item_id_fkey FOREIGN KEY (supply_item_id) REFERENCES arabica.supply_items(id);


--
-- Name: supplies supplies_accepted_by_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supplies
    ADD CONSTRAINT supplies_accepted_by_fkey FOREIGN KEY (accepted_by) REFERENCES arabica.employees(id);


--
-- Name: supplies supplies_request_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supplies
    ADD CONSTRAINT supplies_request_id_fkey FOREIGN KEY (request_id) REFERENCES arabica.purchase_requests(id);


--
-- Name: supplies supplies_warehouse_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supplies
    ADD CONSTRAINT supplies_warehouse_id_fkey FOREIGN KEY (warehouse_id) REFERENCES arabica.warehouses(id);


--
-- Name: supply_documents supply_documents_carrier_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_documents
    ADD CONSTRAINT supply_documents_carrier_id_fkey FOREIGN KEY (carrier_id) REFERENCES arabica.organizations(id);


--
-- Name: supply_documents supply_documents_supply_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_documents
    ADD CONSTRAINT supply_documents_supply_id_fkey FOREIGN KEY (supply_id) REFERENCES arabica.supplies(id);


--
-- Name: supply_items supply_items_product_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_items
    ADD CONSTRAINT supply_items_product_id_fkey FOREIGN KEY (product_id) REFERENCES arabica.products(id);


--
-- Name: supply_items supply_items_supply_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.supply_items
    ADD CONSTRAINT supply_items_supply_id_fkey FOREIGN KEY (supply_id) REFERENCES arabica.supplies(id);


--
-- Name: warehouses warehouses_organization_id_fkey; Type: FK CONSTRAINT; Schema: arabica; Owner: -
--

ALTER TABLE ONLY arabica.warehouses
    ADD CONSTRAINT warehouses_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES arabica.organizations(id);


--
-- PostgreSQL database dump complete
--

\unrestrict srgUwfqcXsRZWTZJ5Z9icAUxbT7VFusPXGRnLUmXxozBh3g1kJmUGnzmnwwdUdM

