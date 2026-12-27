SET search_path TO arabica, public;

CREATE VIEW suppliers AS
SELECT o.*
FROM organizations o
WHERE EXISTS (SELECT 1 FROM contracts c WHERE c.supplier_id = o.id);

CREATE VIEW stock_movement_history AS
SELECT m.id, s.warehouse_id, i.product_id, s.received_on AS effective_on,
       'receipt'::varchar(16) AS kind, i.quantity AS delta, s.id AS document_id, m.recorded_at
FROM stock_movements m
JOIN supply_items i ON i.id = m.supply_item_id
JOIN supplies s ON s.id = i.supply_id
UNION ALL
SELECT m.id, d.warehouse_id, i.product_id, d.effective_on, d.kind,
       CASE WHEN d.kind = 'opening' THEN i.quantity ELSE -i.quantity END,
       d.id, m.recorded_at
FROM stock_movements m
JOIN stock_document_items i ON i.id = m.stock_item_id
JOIN stock_documents d ON d.id = i.document_id;

CREATE VIEW current_stock AS
WITH balances AS (
    SELECT warehouse_id, product_id, sum(delta) AS quantity
    FROM stock_movement_history
    WHERE effective_on <= (CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Moscow')::date
    GROUP BY warehouse_id, product_id
)
SELECT w.id AS warehouse_id, p.id AS product_id, p.sku, p.name, u.symbol AS unit,
       coalesce(b.quantity, 0)::numeric(12,3) AS quantity,
       p.min_quantity, p.accounting_price
FROM warehouses w CROSS JOIN products p
JOIN units u ON u.id = p.unit_id
LEFT JOIN balances b ON b.warehouse_id = w.id AND b.product_id = p.id
WHERE p.is_stocked;

CREATE VIEW low_stock AS
SELECT * FROM current_stock
WHERE min_quantity IS NOT NULL AND quantity < min_quantity;

CREATE VIEW stock_value AS
SELECT warehouse_id, product_id, sku, name, quantity, accounting_price,
       CASE WHEN quantity = 0 THEN 0::numeric ELSE round(quantity * accounting_price, 2) END AS value
FROM current_stock;

CREATE VIEW supply_amount_lines AS
SELECT i.*,
       round(quantity * unit_price, 2) AS net,
       round(round(quantity * unit_price, 2) * vat_rate / 100, 2) AS vat
FROM supply_items i;

CREATE VIEW supply_history AS
WITH totals AS (
    SELECT supply_id, sum(net) AS net, sum(vat) AS vat
    FROM supply_amount_lines GROUP BY supply_id
)
SELECT s.id, s.warehouse_id, s.received_on, s.posted_at, r.number AS request_number,
       o.name AS supplier, g.number AS goods_note, t.number AS transport_note, f.number AS invoice,
       coalesce(totals.net,0) AS net, coalesce(totals.vat,0) AS vat,
       coalesce(totals.net + totals.vat,0) AS gross,
       o.code AS supplier_code, g.issued_on AS goods_note_date
FROM supplies s JOIN purchase_requests r ON r.id = s.request_id
JOIN contracts c ON c.id = r.contract_id JOIN organizations o ON o.id = c.supplier_id
LEFT JOIN supply_documents g ON g.supply_id = s.id AND g.kind = 'goods_note'
LEFT JOIN supply_documents t ON t.supply_id = s.id AND t.kind = 'transport_note'
LEFT JOIN supply_documents f ON f.supply_id = s.id AND f.kind = 'invoice'
LEFT JOIN totals ON totals.supply_id = s.id;

CREATE VIEW active_quality_documents AS
SELECT * FROM quality_documents
WHERE NOT is_demo
  AND (CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Moscow')::date BETWEEN valid_from AND valid_until;
