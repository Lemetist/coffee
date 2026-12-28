SET search_path TO arabica, public;

-- 01. Поставщики с договорами.
SELECT s.code,s.name,count(c.id) AS contracts_count
FROM suppliers s JOIN contracts c ON c.supplier_id=s.id
GROUP BY s.code,s.name ORDER BY s.code;

-- 02. Складской каталог с классификацией.
SELECT p.sku,p.name,c.name AS category,u.symbol,p.accounting_price
FROM products p JOIN categories c ON c.id=p.category_id JOIN units u ON u.id=p.unit_id
WHERE p.is_stocked ORDER BY c.name,p.sku;

-- 03. Договоры и заявки. Проведённые поставки и черновики считаем отдельно.
SELECT c.id AS contract_id, c.number AS contract_number, o.name AS supplier,
       r.id AS request_id, r.number AS request_number,
       count(s.posted_at) AS supplies_count,
       count(s.id) - count(s.posted_at) AS drafts_count
FROM contracts c JOIN organizations o ON o.id = c.supplier_id
LEFT JOIN purchase_requests r ON r.contract_id = c.id
LEFT JOIN supplies s ON s.request_id = r.id
GROUP BY c.id, c.number, o.name, r.id, r.number
ORDER BY c.id, r.id;

-- 04. История поставок за август.
SELECT * FROM supply_history WHERE received_on >= DATE '2026-08-01'
AND received_on < DATE '2026-09-01' ORDER BY received_on,id;

-- 05. Стоимость по ставкам НДС для накладной ООО «КофеТрейд» от 31 августа.
SELECT l.vat_rate, sum(l.net) AS net, sum(l.vat) AS vat,
       sum(l.net + l.vat) AS gross
FROM supply_amount_lines l JOIN supply_history h ON h.id = l.supply_id
WHERE h.supplier_code = 'ORG-002' AND h.goods_note = '143'
  AND h.goods_note_date = DATE '2026-08-31' AND h.posted_at IS NOT NULL
GROUP BY l.vat_rate ORDER BY l.vat_rate;

-- 06. Данные транспортной накладной и расхождение объявленной стоимости с поставкой.
SELECT t.number,t.package_count,t.net_kg,t.gross_kg,o.name AS carrier,
       t.declared_value,h.gross,t.declared_value-h.gross AS difference
FROM supply_documents t JOIN supply_history h ON h.id=t.supply_id
LEFT JOIN organizations o ON o.id=t.carrier_id WHERE t.kind='transport_note' ORDER BY t.issued_on,t.id;

-- 07. Остатки по складам на текущую дату.
SELECT w.name AS warehouse,b.sku,b.name,b.unit,b.quantity FROM current_stock b
JOIN warehouses w ON w.id=b.warehouse_id ORDER BY w.name,b.sku;

-- 08. Количество к пополнению по каждому складу с заданным порогом.
SELECT b.warehouse_id, w.name AS warehouse, b.sku, b.name, b.unit,
       b.quantity, b.min_quantity, b.min_quantity - b.quantity AS shortage
FROM low_stock b JOIN warehouses w ON w.id = b.warehouse_id
ORDER BY shortage DESC, b.warehouse_id, b.sku;

-- 09. Складской отчёт за 30–31 августа.
SELECT w.name AS warehouse,r.* FROM warehouses w
CROSS JOIN LATERAL stock_report(w.id,DATE '2026-08-30',DATE '2026-08-31') r ORDER BY w.id,r.sku;

-- 10. Стоимость на начало и конец периода. Приход первого дня не входит в начало.
SELECT w.name,
       CASE WHEN count(*) FILTER (WHERE r.opening <> 0
                 AND p.accounting_price IS NULL) > 0 THEN NULL
            ELSE coalesce(sum(round(r.opening * p.accounting_price, 2)), 0)
       END AS value_open,
       inventory_value(w.id, DATE '2026-08-31') AS value_close
FROM warehouses w
LEFT JOIN LATERAL stock_report(w.id, DATE '2026-08-30',
                              DATE '2026-08-31') r ON true
LEFT JOIN products p ON p.sku = r.sku
GROUP BY w.id, w.name ORDER BY w.id;

-- 11. Складские товары, которых нет ни в одной проведённой поставке.
SELECT p.sku, p.name FROM products p
WHERE p.is_stocked AND NOT EXISTS (
    SELECT 1 FROM stock_movement_history h
    WHERE h.product_id = p.id AND h.kind = 'receipt'
)
ORDER BY p.sku;

-- 12. Карточки качества и их область действия. Общие сертификаты остаются в выдаче.
SELECT d.number,d.kind,d.valid_from,d.valid_until,d.is_demo,
       string_agg(p.sku,', ' ORDER BY p.sku) AS skus
FROM quality_documents d LEFT JOIN quality_document_products b ON b.document_id=d.id
LEFT JOIN products p ON p.id=b.product_id
GROUP BY d.id ORDER BY d.kind,d.number;

-- 13. Действующие подтверждения, доступные на текущую дату.
SELECT d.number,d.kind,o.name,d.valid_until FROM active_quality_documents d
JOIN organizations o ON o.id=d.organization_id ORDER BY d.valid_until,d.number;

-- 14. Списание для каждой позиции с указанием сотрудника и суммы по учётной цене.
SELECT d.number,d.effective_on,e.full_name,p.sku,i.quantity,round(i.quantity*p.accounting_price,2) AS value
FROM stock_document_items i JOIN stock_documents d ON d.id=i.document_id
JOIN employees e ON e.id=d.employee_id JOIN products p ON p.id=i.product_id
WHERE d.kind='write_off' AND d.posted_at IS NOT NULL ORDER BY d.effective_on,p.sku;

-- 15. Нарастающий остаток CF001 после каждой записи на каждом складе.
SELECT m.warehouse_id, w.name AS warehouse, m.effective_on, m.kind, m.delta,
       sum(m.delta) OVER (PARTITION BY m.warehouse_id, m.product_id
                          ORDER BY m.effective_on, (m.kind <> 'opening'), m.id) AS balance
FROM stock_movement_history m JOIN products p ON p.id = m.product_id
JOIN warehouses w ON w.id = m.warehouse_id
WHERE p.sku = 'CF001'
ORDER BY m.warehouse_id, m.effective_on, (m.kind <> 'opening'), m.id;

-- 16. Дневная выручка без смешивания со складским расходом.
WITH check_totals AS (
    SELECT s.id,(s.sold_at AT TIME ZONE 'Europe/Moscow')::date AS sale_day,
           sum(round(i.quantity*i.unit_price,2)) AS revenue
    FROM sales s JOIN sale_items i ON i.sale_id=s.id GROUP BY s.id
)
SELECT sale_day,count(*) AS receipts,sum(revenue) AS revenue
FROM check_totals GROUP BY sale_day HAVING sum(revenue)>0 ORDER BY sale_day;

-- 17. Оценка запасов по категориям. При пропуске цены полный итог неизвестен.
SELECT v.warehouse_id, c.name AS category,
       count(*) - count(v.value) AS missing_prices,
       CASE WHEN count(v.value) = count(*) THEN sum(v.value) END AS value
FROM stock_value v JOIN products p ON p.id = v.product_id
JOIN categories c ON c.id = p.category_id
WHERE v.quantity <> 0
GROUP BY v.warehouse_id, c.name
ORDER BY v.warehouse_id, value DESC NULLS LAST, c.name;

-- 18. Суммы проведённых поставок по поставщикам.
SELECT supplier_code, supplier, count(*) AS deliveries,
       sum(net) AS net, sum(vat) AS vat, sum(gross) AS gross
FROM supply_history WHERE posted_at IS NOT NULL
GROUP BY supplier_code, supplier ORDER BY gross DESC, supplier_code;

-- 19. Последняя проведённая поставка на каждый склад.
SELECT DISTINCT ON (warehouse_id) warehouse_id, received_on, supplier, goods_note, gross
FROM supply_history WHERE posted_at IS NOT NULL
ORDER BY warehouse_id, received_on DESC, posted_at DESC, id DESC;

-- 20. Диапазон и средневзвешенная цена закупки по артикулам.
SELECT p.sku, p.name, u.symbol, min(i.unit_price) AS min_price,
       max(i.unit_price) AS max_price,
       round(sum(i.quantity * i.unit_price) / sum(i.quantity), 2) AS weighted_price
FROM supply_items i JOIN supplies s ON s.id = i.supply_id
JOIN products p ON p.id = i.product_id JOIN units u ON u.id = p.unit_id
WHERE s.posted_at IS NOT NULL GROUP BY p.sku, p.name, u.symbol ORDER BY p.sku;

-- 21. Заявки без проведённых поставок.
SELECT r.number, c.number AS contract_number, o.name AS supplier
FROM purchase_requests r JOIN contracts c ON c.id = r.contract_id
JOIN organizations o ON o.id = c.supplier_id
WHERE NOT EXISTS (SELECT 1 FROM supplies s
                  WHERE s.request_id = r.id AND s.posted_at IS NOT NULL)
ORDER BY r.number;

-- 22. Число складских и прочих позиций в каждой категории.
SELECT c.name, count(p.id) FILTER (WHERE p.is_stocked) AS stocked,
       count(p.id) FILTER (WHERE NOT p.is_stocked) AS non_stocked
FROM categories c LEFT JOIN products p ON p.category_id = c.id
GROUP BY c.id, c.name ORDER BY c.name;

-- 23. Пять самых дорогих складских позиций по учётной цене за единицу.
SELECT p.sku, p.name, u.symbol, p.accounting_price
FROM products p JOIN units u ON u.id = p.unit_id
WHERE p.is_stocked AND p.accounting_price IS NOT NULL
ORDER BY p.accounting_price DESC, p.sku LIMIT 5;

-- 24. Даты первого и последнего поступления товара на склад.
SELECT m.warehouse_id, p.sku, min(m.effective_on) AS first_receipt,
       max(m.effective_on) AS last_receipt, sum(m.delta) AS received
FROM stock_movement_history m JOIN products p ON p.id = m.product_id
WHERE m.kind = 'receipt' GROUP BY m.warehouse_id, p.sku ORDER BY m.warehouse_id, p.sku;

-- 25. Ближайшая дата окончания действующих документов качества по организациям.
SELECT o.name, count(*) AS documents, min(d.valid_until) AS nearest_expiry
FROM active_quality_documents d JOIN organizations o ON o.id = d.organization_id
GROUP BY o.id, o.name ORDER BY nearest_expiry, o.name;

-- 26. Состав и сумма каждого чека.
SELECT s.receipt_number, s.sold_at AT TIME ZONE 'Europe/Moscow' AS sold_msk,
       e.full_name, count(i.id) AS positions,
       coalesce(sum(round(i.quantity * i.unit_price, 2)), 0) AS total
FROM sales s JOIN employees e ON e.id = s.cashier_id
LEFT JOIN sale_items i ON i.sale_id = s.id
GROUP BY s.id, e.full_name ORDER BY s.sold_at, s.id;

-- 27. Выручка и средний чек по способам оплаты.
WITH receipts AS (
    SELECT s.id, s.payment_method, sum(round(i.quantity * i.unit_price, 2)) AS total
    FROM sales s JOIN sale_items i ON i.sale_id = s.id GROUP BY s.id
)
SELECT payment_method, count(*) AS receipts, sum(total) AS revenue,
       round(avg(total), 2) AS average_receipt
FROM receipts GROUP BY payment_method ORDER BY payment_method;

-- 28. Рейтинг товаров по выручке внутри категории.
WITH totals AS (
    SELECT product_id, sum(round(quantity * unit_price, 2)) AS revenue
    FROM sale_items GROUP BY product_id
)
SELECT c.name AS category, p.sku, p.name, t.revenue,
       dense_rank() OVER (PARTITION BY c.id ORDER BY t.revenue DESC) AS sales_rank
FROM totals t JOIN products p ON p.id = t.product_id
JOIN categories c ON c.id = p.category_id ORDER BY c.name, sales_rank, p.sku;

-- 29. Число чеков по часам суток по московскому времени.
SELECT extract(hour FROM sold_at AT TIME ZONE 'Europe/Moscow') AS hour_msk,
       count(*) AS receipts
FROM sales GROUP BY hour_msk ORDER BY hour_msk;

-- 30. Пары товаров, встречающиеся в одном чеке.
SELECT a.sku AS first_sku, b.sku AS second_sku, count(*) AS receipts
FROM sale_items i JOIN sale_items j ON j.sale_id = i.sale_id AND i.product_id < j.product_id
JOIN products a ON a.id = i.product_id JOIN products b ON b.id = j.product_id
GROUP BY a.sku, b.sku ORDER BY receipts DESC, first_sku, second_sku;
