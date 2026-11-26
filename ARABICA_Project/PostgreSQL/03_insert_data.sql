SET search_path TO arabica, public;

-- Источники: Documents/ARABICA_Premium/PDF. Внутренние технические ключи
-- не заменяют номера первичных документов. Даты регистрации проставляет СУБД.
INSERT INTO organizations (code,name,inn,kpp,address,director) VALUES
('ORG-001','ООО «Арабика»','7705234567','770501001','г. Москва, ул. Покровка, д. 21','Петрова Елена Викторовна'),
('ORG-002','ООО «КофеТрейд»','7704123456','770401001','г. Москва, ул. Правды, д. 12','Иванов Алексей Сергеевич'),
('CARRIER-01','ООО «ГородЛогистик»',NULL,NULL,NULL,NULL),
('SERVICE-01','ООО «КофеСервис»','7706123456','770601001','г. Москва, ул. Сервисная, д. 5',NULL);
INSERT INTO positions (name) VALUES ('Управляющий'),('Кладовщик');
INSERT INTO employees (organization_id,position_id,full_name)
SELECT o.id,p.id,v.full_name FROM (VALUES
    ('Управляющий','Петрова Елена Викторовна'),('Кладовщик','Соколов Илья Андреевич')
) v(position_name,full_name)
JOIN positions p ON p.name=v.position_name JOIN organizations o ON o.code='ORG-001';
INSERT INTO warehouses (organization_id,name)
SELECT id,'Склад сырья и упаковки' FROM organizations WHERE code='ORG-001';
INSERT INTO categories (name) VALUES ('Кофе'),('Молоко'),('Сиропы'),('Прочее сырьё'),('Упаковка'),('Напитки меню');
INSERT INTO units (okei_code,symbol) VALUES ('166','кг'),('112','л'),('796','шт');
INSERT INTO products (sku,name,category_id,unit_id,accounting_price,is_stocked)
SELECT v.sku,v.name,c.id,u.id,v.price,v.stocked FROM (VALUES
 ('CF001','Arabica Ethiopia','Кофе','кг',1800.00,true),
 ('CF002','Brazil Santos','Кофе','кг',1500.00,true),
 ('ML001','Молоко 3,2%','Молоко','л',95.00,true),
 ('ML002','Молоко овсяное','Молоко','л',190.00,true),
 ('SY001','Сироп ванильный','Сиропы','л',550.00,true),
 ('SY002','Сироп карамельный','Сиропы','л',570.00,true),
 ('FD001','Какао-порошок','Прочее сырьё','кг',780.00,true),
 ('FD002','Сахар','Прочее сырьё','кг',85.00,true),
 ('FD003','Чай чёрный','Прочее сырьё','кг',1200.00,true),
 ('PK001','Стакан 250 мл','Упаковка','шт',7.00,true),
 ('PK002','Стакан 350 мл','Упаковка','шт',9.00,true),
 ('PK003','Крышка 80 мм','Упаковка','шт',4.00,true),
 ('PK004','Алюминиевая капсула','Упаковка','шт',NULL,true),
 ('MENU-CAP250','Капучино 250 мл','Напитки меню','шт',NULL,false),
 ('MENU-AME250','Американо 250 мл','Напитки меню','шт',NULL,false)
) v(sku,name,category,unit,price,stocked)
JOIN categories c ON c.name=v.category JOIN units u ON u.symbol=v.unit;
INSERT INTO contracts (supplier_id,buyer_id,number,signed_on,kind,terms)
SELECT s.id,b.id,v.no,DATE '2026-08-28',v.kind,v.terms
FROM organizations s CROSS JOIN organizations b CROSS JOIN (VALUES
 ('215','supply','100% предоплата. Отгрузка через 2–5 дней после оплаты и согласования заявки.'),
 ('216','production','Обжарка и фасовка кофе по отдельным заказам-спецификациям.')
) v(no,kind,terms) WHERE s.code='ORG-002' AND b.code='ORG-001';
INSERT INTO purchase_requests (contract_id,number,requested_on)
SELECT id,'215-01',DATE '2026-08-28' FROM contracts WHERE number='215';
INSERT INTO supplies (request_id,warehouse_id,accepted_by,received_on)
SELECT r.id,w.id,e.id,DATE '2026-08-31' FROM purchase_requests r CROSS JOIN warehouses w
JOIN employees e ON e.organization_id=w.organization_id
WHERE r.number='215-01' AND e.full_name='Соколов Илья Андреевич';
INSERT INTO supply_items (supply_id,product_id,quantity,unit_price,vat_rate)
SELECT s.id,p.id,v.qty,v.price,v.vat FROM (VALUES
 ('CF001',5,1800.00,22),('CF002',5,1500.00,22),('ML001',20,95.00,10),
 ('SY001',2,550.00,22),('PK001',100,7.00,22),('PK003',100,4.00,22)
) v(sku,qty,price,vat) JOIN products p USING (sku) CROSS JOIN supplies s;
INSERT INTO supply_documents (supply_id,kind,number,issued_on,source_file)
SELECT s.id,v.kind,v.no,DATE '2026-08-31','Documents/ARABICA_Premium/PDF/'||v.file
FROM supplies s CROSS JOIN (VALUES ('goods_note','143','09_Товарная накладная.pdf'),
                                    ('invoice','128','11_Счёт-фактура.pdf')) v(kind,no,file);
INSERT INTO supply_documents
(supply_id,kind,number,issued_on,source_file,carrier_id,package_count,net_kg,gross_kg,declared_value)
SELECT s.id,'transport_note','123',DATE '2026-08-31',
 'Documents/ARABICA_Premium/PDF/10_Транспортная накладная.pdf',o.id,6,38,42,24904
FROM supplies s CROSS JOIN organizations o WHERE o.code='CARRIER-01';

INSERT INTO quality_documents (organization_id,kind,number,valid_from,valid_until,is_demo,scope,source_file)
SELECT o.id,v.kind,v.no,DATE '2026-08-25',v.until,true,v.scope,'Documents/ARABICA_Premium/PDF/'||v.file
FROM organizations o CROSS JOIN (VALUES
 ('declaration','DECL-COF-01',DATE '2029-08-24','Кофе жареный в зёрнах, 1 кг.','05_Декларация кофе.pdf'),
 ('certificate','ISO-DEMO-01',DATE '2029-08-24','Система менеджмента производства кофе.','06_Сертификат ISO.pdf'),
 ('declaration','DECL-CAP-01',DATE '2030-08-24','Алюминиевые контейнеры для кофе.','08_Декларация упаковки.pdf')
) v(kind,no,until,scope,file) WHERE o.code='ORG-002';
INSERT INTO quality_document_products (document_id,product_id)
SELECT d.id,p.id FROM (VALUES ('DECL-COF-01','CF001'),('DECL-COF-01','CF002'),('DECL-CAP-01','PK004')) v(no,sku)
JOIN quality_documents d ON d.number=v.no JOIN products p USING (sku);

INSERT INTO stock_documents (warehouse_id,employee_id,kind,number,effective_on,source_note)
SELECT w.id,e.id,v.kind,v.no,v.day,v.note FROM warehouses w
JOIN employees e ON e.organization_id=w.organization_id CROSS JOIN (VALUES
 ('opening','016-OPEN',DATE '2026-08-30','Ведомость 016, начальное количество. Технический ключ 016-OPEN.'),
 ('write_off','016-OUT',DATE '2026-08-31','Ведомость 016, колонка Расход. Технический ключ 016-OUT; отдельные акты не предоставлены.')
) v(kind,no,day,note) WHERE e.full_name='Соколов Илья Андреевич';
INSERT INTO stock_document_items (document_id,product_id,quantity)
SELECT d.id,p.id,CASE d.kind WHEN 'opening' THEN v.opening ELSE v.write_off END
FROM (VALUES
 ('CF001',8,1),('CF002',7,2),('ML001',24,6),('ML002',8,2),('SY001',3,1),('SY002',4,1),
 ('FD001',2,0.5),('FD002',10,2),('FD003',1,0.2),('PK001',240,60),('PK002',200,50),('PK003',240,60)
) v(sku,opening,write_off) JOIN products p USING (sku) CROSS JOIN stock_documents d;
SELECT post_stock_document(id) FROM stock_documents WHERE kind='opening';
SELECT post_supply(id) FROM supplies;
SELECT post_stock_document(id) FROM stock_documents WHERE kind='write_off';

INSERT INTO sales (cashier_id,receipt_number,sold_at,payment_method,source_file)
SELECT id,'CHK-001',TIMESTAMPTZ '2026-09-01 09:15+03','cashless',
 'Documents/ARABICA_Premium/PDF/13_Кассовый чек.pdf'
FROM employees WHERE full_name='Соколов Илья Андреевич';
INSERT INTO sale_items (sale_id,product_id,quantity,unit_price)
SELECT s.id,p.id,v.qty,v.price FROM (VALUES ('MENU-CAP250',2,240),('MENU-AME250',1,180)) v(sku,qty,price)
JOIN products p USING (sku) CROSS JOIN sales s WHERE s.receipt_number='CHK-001';
