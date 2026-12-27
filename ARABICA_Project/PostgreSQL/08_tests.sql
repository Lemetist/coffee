-- Запуск через psql. Все тестовые записи откатываются.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path TO arabica, public;

DO $$
DECLARE w integer := (SELECT wh.id FROM warehouses wh JOIN organizations o ON o.id=wh.organization_id
                      WHERE o.code='ORG-001' AND wh.name='Склад сырья и упаковки');
        p integer := (SELECT id FROM products WHERE sku='CF001');
        employee integer := (SELECT id FROM employees WHERE full_name='Соколов Илья Андреевич');
        s bigint := (SELECT id FROM supply_history WHERE supplier_code='ORG-002'
                     AND goods_note='143' AND goods_note_date=DATE '2026-08-31' AND posted_at IS NOT NULL);
        d bigint; clone_id bigint; r record;
BEGIN
    IF w IS NULL OR p IS NULL OR s IS NULL OR employee IS NULL THEN
        RAISE EXCEPTION 'Не найдены исходные данные контрольного примера';
    END IF;
    IF (SELECT count(*) FROM information_schema.tables WHERE table_schema='arabica' AND table_type='BASE TABLE') IS DISTINCT FROM 19
       OR (SELECT count(*) FROM stock_movement_history) IS DISTINCT FROM 30
       OR (SELECT count(*) FROM supply_items) IS DISTINCT FROM 6
       OR (SELECT count(*) FROM suppliers) IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'Количество исходных записей не совпало';
    END IF;
    SELECT * INTO r FROM supply_total(s);
    IF (r.net,r.vat,r.gross) IS DISTINCT FROM (20600::numeric,4304::numeric,24904::numeric)
       OR NOT EXISTS (SELECT 1 FROM supply_history WHERE id=s AND goods_note='143'
                         AND transport_note='123' AND invoice='128' AND request_number='215-01'
                         AND received_on=DATE '2026-08-31')
       OR (SELECT declared_value FROM supply_documents WHERE supply_id=s AND kind='transport_note') IS DISTINCT FROM r.gross
       OR inventory_value(w,DATE '2026-08-30') IS DISTINCT FROM 40680 OR inventory_value(w,DATE '2026-08-31') IS DISTINCT FROM 52500
       OR stock_balance(w,p,DATE '2026-08-29') IS DISTINCT FROM 0
       OR (SELECT sum(quantity*unit_price) FROM sale_items) IS DISTINCT FROM 660 THEN
        RAISE EXCEPTION 'Контрольные суммы или реквизиты не совпали';
    END IF;
    IF EXISTS (
        -- Значения взяты непосредственно из ведомости № 016.
        WITH expected(sku,unit,price,opening,receipts,write_offs,closing,amount) AS (VALUES
            ('CF001','кг',1800,8,5,1,12,21600),
            ('CF002','кг',1500,7,5,2,10,15000),
            ('ML001','л',95,24,20,6,38,3610),
            ('ML002','л',190,8,0,2,6,1140),
            ('SY001','л',550,3,2,1,4,2200),
            ('SY002','л',570,4,0,1,3,1710),
            ('FD001','кг',780,2,0,0.5,1.5,1170),
            ('FD002','кг',85,10,0,2,8,680),
            ('FD003','кг',1200,1,0,0.2,0.8,960),
            ('PK001','шт',7,240,100,60,280,1960),
            ('PK002','шт',9,200,0,50,150,1350),
            ('PK003','шт',4,240,100,60,280,1120)
        ), actual AS (
            SELECT a.*, pr.accounting_price AS price,
                   round(a.closing * pr.accounting_price, 2) AS amount
            FROM stock_report(w,DATE '2026-08-30',DATE '2026-08-31') a
            JOIN products pr ON pr.sku=a.sku
        )
        SELECT 1 FROM expected e FULL JOIN actual a USING (sku)
        WHERE (e.unit,e.price,e.opening,e.receipts,e.write_offs,e.closing,e.amount)
              IS DISTINCT FROM (a.unit,a.price,a.opening,a.receipts,a.write_offs,a.closing,a.amount)
    ) THEN RAISE EXCEPTION 'Строки ведомости № 016 не совпали'; END IF;
    UPDATE products SET accounting_price=NULL WHERE id=p;
    IF inventory_value(w,DATE '2026-08-31') IS NOT NULL THEN
        RAISE EXCEPTION 'Получена полная стоимость без цены CF001';
    END IF;
    UPDATE products SET accounting_price=1800 WHERE id=p;
    BEGIN
        UPDATE contracts SET supplier_id=(SELECT id FROM organizations WHERE code='SERVICE-01')
        WHERE id=(SELECT contract_id FROM purchase_requests WHERE number='215-01');
        RAISE EXCEPTION 'Допущена смена поставщика';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    BEGIN
        UPDATE purchase_requests SET requested_on=DATE '2026-09-20' WHERE number='215-01';
        RAISE EXCEPTION 'Допущена смена даты заявки';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    BEGIN
        UPDATE products SET unit_id=(SELECT id FROM units WHERE symbol='л') WHERE id=p;
        RAISE EXCEPTION 'Килограммы заменены литрами';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    BEGIN
        UPDATE units SET symbol='г' WHERE symbol='кг';
        RAISE EXCEPTION 'Изменено обозначение единицы с движениями';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    IF (SELECT count(*) FROM quality_documents WHERE is_demo) IS DISTINCT FROM 3
       OR EXISTS (SELECT 1 FROM active_quality_documents)
       OR EXISTS (SELECT 1 FROM low_stock) THEN
        RAISE EXCEPTION 'Учебные карточки или неопределённые пороги ошибочно показаны';
    END IF;
    UPDATE products SET min_quantity=current_stock.quantity+1
    FROM current_stock WHERE products.id=p AND current_stock.product_id=p AND warehouse_id=w;
    IF NOT EXISTS (SELECT 1 FROM low_stock WHERE product_id=p AND warehouse_id=w) THEN
        RAISE EXCEPTION 'Недостаточный остаток не найден';
    END IF;
    BEGIN
        INSERT INTO employees (organization_id,position_id,full_name) VALUES (-1,1,'Проверка FK');
        RAISE EXCEPTION 'Внешний ключ не сработал';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO products(sku,name,category_id,unit_id)
        SELECT sku,name,category_id,unit_id FROM products WHERE id=p;
        RAISE EXCEPTION 'Принят повтор артикула';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        PERFORM post_supply(s);
        RAISE EXCEPTION 'Допущено повторное проведение';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    BEGIN
        UPDATE supply_items SET quantity=quantity+1 WHERE supply_id=s;
        RAISE EXCEPTION 'Допущено изменение проведённого документа';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    BEGIN
        DELETE FROM stock_movements WHERE id=(SELECT min(id) FROM stock_movements);
        RAISE EXCEPTION 'Допущено ручное изменение журнала';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
    INSERT INTO stock_documents (warehouse_id,employee_id,kind,number,effective_on,source_note)
    VALUES (w,employee,'write_off','TEST-OVER',DATE '2026-08-31','Проверка атомарности')
    RETURNING id INTO d;
    BEGIN
        INSERT INTO stock_document_items (document_id,product_id,quantity) VALUES (d,p,0);
        RAISE EXCEPTION 'Принято нулевое количество';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    INSERT INTO stock_document_items (document_id,product_id,quantity) VALUES (d,p,13);
    BEGIN
        PERFORM post_stock_document(d);
        RAISE EXCEPTION 'Принят отрицательный остаток';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    IF (SELECT posted_at FROM stock_documents WHERE id=d) IS NOT NULL
       OR (SELECT count(*) FROM stock_movements) IS DISTINCT FROM 30 THEN
        RAISE EXCEPTION 'Ошибочная проводка не откатилась';
    END IF;
    UPDATE stock_document_items SET quantity=12 WHERE document_id=d;
    PERFORM post_stock_document(d);
    IF stock_balance(w,p,DATE '2026-08-31') IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'Допустимое списание не применилось';
    END IF;
    INSERT INTO supplies(request_id,warehouse_id,accepted_by,received_on)
    SELECT request_id,warehouse_id,accepted_by,received_on FROM supplies WHERE id=s RETURNING id INTO clone_id;
    INSERT INTO supply_items(supply_id,product_id,quantity,unit_price,vat_rate)
    VALUES (clone_id,p,1,1800,22);
    INSERT INTO supply_documents(supply_id,kind,number,issued_on,source_file)
    VALUES (clone_id,'goods_note','143',DATE '2026-08-31','test-copy.pdf');
    BEGIN
        PERFORM post_supply(clone_id);
        RAISE EXCEPTION 'Проведён дубль первичного документа';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO supply_documents(supply_id,kind,number,issued_on,source_file,gross_kg)
        VALUES (clone_id,'transport_note','TEST',DATE '2026-08-31','mass.pdf',-1);
        RAISE EXCEPTION 'Принята отрицательная масса брутто без нетто';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        PERFORM stock_report(w,DATE '2026-08-31',DATE '2026-08-30');
        RAISE EXCEPTION 'Принят обратный интервал';
    EXCEPTION WHEN invalid_datetime_format THEN NULL;
    END;
    RAISE NOTICE 'Контрольные проверки пройдены';
END $$;

ROLLBACK;
