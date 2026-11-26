SET search_path TO arabica, public;

CREATE FUNCTION stock_balance(p_warehouse integer, p_product integer, p_day date)
RETURNS numeric LANGUAGE plpgsql STABLE STRICT SET search_path = arabica, pg_temp AS $$
DECLARE result numeric;
BEGIN
    SELECT coalesce(sum(delta), 0) INTO result
    FROM stock_movement_history
    WHERE warehouse_id = p_warehouse AND product_id = p_product AND effective_on <= p_day;
    RETURN result;
END $$;

CREATE FUNCTION supply_total(p_supply bigint)
RETURNS TABLE(net numeric, vat numeric, gross numeric)
LANGUAGE plpgsql STABLE STRICT SET search_path = arabica, pg_temp AS $$
BEGIN
    RETURN QUERY SELECT h.net, h.vat, h.gross FROM supply_history h WHERE h.id = p_supply;
END $$;

CREATE FUNCTION stock_report(p_warehouse integer, p_from date, p_to date)
RETURNS TABLE(sku varchar, unit varchar, opening numeric, receipts numeric, write_offs numeric, closing numeric)
LANGUAGE plpgsql STABLE STRICT SET search_path = arabica, pg_temp AS $$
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

CREATE FUNCTION inventory_value(p_warehouse integer, p_day date)
RETURNS numeric LANGUAGE plpgsql STABLE STRICT SET search_path = arabica, pg_temp AS $$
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

CREATE FUNCTION post_supply(p_id bigint)
RETURNS void LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
BEGIN
    UPDATE supplies SET posted_at = clock_timestamp() WHERE id = p_id AND posted_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Поставка % отсутствует или уже проведена', p_id USING ERRCODE = '55000';
    END IF;
END $$;

CREATE FUNCTION post_stock_document(p_id bigint)
RETURNS void LANGUAGE plpgsql SET search_path = arabica, pg_temp AS $$
BEGIN
    UPDATE stock_documents SET posted_at = clock_timestamp() WHERE id = p_id AND posted_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Складской документ % отсутствует или уже проведён', p_id USING ERRCODE = '55000';
    END IF;
END $$;
