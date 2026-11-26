SET search_path TO arabica, public;

-- 01. Поставщики с договорами.
SELECT s.code,s.name,count(c.id) AS contracts_count
FROM suppliers s JOIN contracts c ON c.supplier_id=s.id
GROUP BY s.code,s.name ORDER BY s.code;

-- 02. Складской каталог с классификацией.
SELECT p.sku,p.name,c.name AS category,u.symbol,p.accounting_price
FROM products p JOIN categories c ON c.id=p.category_id JOIN units u ON u.id=p.unit_id
WHERE p.is_stocked ORDER BY c.name,p.sku;

-- 03. Договоры, заявки и количество поставок, включая ещё не исполненные заявки.
SELECT c.number AS contract_number,r.number AS request_number,count(s.id) AS supplies_count
FROM contracts c LEFT JOIN purchase_requests r ON r.contract_id=c.id
LEFT JOIN supplies s ON s.request_id=r.id
GROUP BY c.number,r.number ORDER BY c.number,r.number;

-- 04. История поставок за август.
SELECT * FROM supply_history WHERE received_on >= DATE '2026-08-01'
AND received_on < DATE '2026-09-01' ORDER BY received_on,id;

-- 05. Стоимость принятой поставки по ставкам НДС, включая округление по позициям.
SELECT vat_rate,sum(l.net) AS net,sum(l.vat) AS vat,sum(l.net+l.vat) AS gross
FROM supply_amount_lines l JOIN supply_history h ON h.id=l.supply_id
WHERE h.goods_note='143' AND h.posted_at IS NOT NULL GROUP BY vat_rate ORDER BY vat_rate;

-- 06. Данные транспортной накладной и расхождение объявленной стоимости с поставкой.
SELECT t.number,t.package_count,t.net_kg,t.gross_kg,o.name AS carrier,
       t.declared_value,h.gross,t.declared_value-h.gross AS difference
FROM supply_documents t JOIN supply_history h ON h.id=t.supply_id
LEFT JOIN organizations o ON o.id=t.carrier_id WHERE t.kind='transport_note' ORDER BY t.issued_on,t.id;

-- 07. Остатки по складам на текущую дату.
SELECT w.name AS warehouse,b.sku,b.name,b.unit,b.quantity FROM current_stock b
JOIN warehouses w ON w.id=b.warehouse_id ORDER BY w.name,b.sku;

-- 08. Позиции к пополнению, только если установлен порог.
SELECT sku,name,quantity,min_quantity,min_quantity-quantity AS shortage FROM low_stock ORDER BY shortage DESC,sku;

-- 09. Складской отчёт за 30–31 августа.
SELECT w.name AS warehouse,r.* FROM warehouses w
CROSS JOIN LATERAL stock_report(w.id,DATE '2026-08-30',DATE '2026-08-31') r ORDER BY w.id,r.sku;

-- 10. Стоимость запасов на начало и конец контрольного интервала по учётным ценам.
SELECT w.name,inventory_value(w.id,DATE '2026-08-30') AS value_open,
       inventory_value(w.id,DATE '2026-08-31') AS value_close FROM warehouses w ORDER BY w.id;

-- 11. Товары, которые отсутствовали во всех поставках.
SELECT p.sku,p.name FROM products p WHERE p.is_stocked AND NOT EXISTS
(SELECT 1 FROM supply_items i WHERE i.product_id=p.id) ORDER BY p.sku;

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

-- 15. Нарастающий остаток после каждой записи для CF001.
SELECT m.effective_on,m.kind,m.delta,
       sum(m.delta) OVER (PARTITION BY m.warehouse_id,m.product_id
                          ORDER BY m.effective_on,(m.kind<>'opening'),m.id) AS balance
FROM stock_movement_history m JOIN products p ON p.id=m.product_id
WHERE p.sku='CF001' ORDER BY m.warehouse_id,m.effective_on,(m.kind<>'opening'),m.id;

-- 16. Дневная выручка без смешивания со складским расходом.
WITH check_totals AS (
    SELECT s.id,(s.sold_at AT TIME ZONE 'Europe/Moscow')::date AS sale_day,
           sum(round(i.quantity*i.unit_price,2)) AS revenue
    FROM sales s JOIN sale_items i ON i.sale_id=s.id GROUP BY s.id
)
SELECT sale_day,count(*) AS receipts,sum(revenue) AS revenue
FROM check_totals GROUP BY sale_day HAVING sum(revenue)>0 ORDER BY sale_day;

-- 17. Категории запасов с ненулевой оценкой.
SELECT v.warehouse_id,c.name AS category,sum(v.value) AS value
FROM stock_value v JOIN products p ON p.id=v.product_id JOIN categories c ON c.id=p.category_id
GROUP BY v.warehouse_id,c.name HAVING sum(v.value)>0 ORDER BY v.warehouse_id,value DESC;
