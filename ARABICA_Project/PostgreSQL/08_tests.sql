-- Запуск через psql. Все тестовые записи откатываются.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path TO arabica, public;

DO $$
DECLARE w integer := (SELECT id FROM warehouses LIMIT 1);
        p integer := (SELECT id FROM products WHERE sku='CF001');
        employee integer := (SELECT id FROM employees WHERE full_name='Соколов Илья Андреевич');
        s bigint := (SELECT id FROM supply_history WHERE goods_note='143');
        d bigint; clone_id bigint; r record;
BEGIN
    IF (SELECT count(*) FROM information_schema.tables WHERE table_schema='arabica' AND table_type='BASE TABLE') <> 19
       OR (SELECT count(*) FROM stock_movement_history) <> 30
       OR (SELECT count(*) FROM supply_items) <> 6
       OR (SELECT count(*) FROM suppliers) <> 1 THEN
        RAISE EXCEPTION 'Количество исходных записей не совпало';
    END IF;
    SELECT * INTO r FROM supply_total(s);
    IF (r.net,r.vat,r.gross) IS DISTINCT FROM (20600::numeric,4304::numeric,24904::numeric)
       OR NOT EXISTS (SELECT 1 FROM supply_history WHERE id=s AND goods_note='143'
                         AND transport_note='123' AND invoice='128' AND request_number='215-01'
                         AND received_on=DATE '2026-08-31')
       OR (SELECT declared_value FROM supply_documents WHERE supply_id=s AND kind='transport_note') <> r.gross
       OR inventory_value(w,DATE '2026-08-30') <> 40680 OR inventory_value(w,DATE '2026-08-31') <> 52500
       OR stock_balance(w,p,DATE '2026-08-29') <> 0
       OR (SELECT sum(quantity*unit_price) FROM sale_items) <> 660 THEN
        RAISE EXCEPTION 'Контрольные суммы или реквизиты не совпали';
    END IF;
    IF EXISTS (
        WITH expected(sku,opening,receipts,write_offs,closing) AS (VALUES
        ('CF001',8,5,1,12),('CF002',7,5,2,10),('ML001',24,20,6,38),('ML002',8,0,2,6),
        ('SY001',3,2,1,4),('SY002',4,0,1,3),('FD001',2,0,0.5,1.5),('FD002',10,0,2,8),
        ('FD003',1,0,0.2,0.8),('PK001',240,100,60,280),('PK002',200,0,50,150),('PK003',240,100,60,280)
        )
        SELECT 1 FROM expected e FULL JOIN stock_report(w,DATE '2026-08-30',DATE '2026-08-31') a USING (sku)
        WHERE (e.opening,e.receipts,e.write_offs,e.closing)
              IS DISTINCT FROM (a.opening,a.receipts,a.write_offs,a.closing)
    ) THEN RAISE EXCEPTION 'Строки ОП-16 не совпали'; END IF;
    IF (SELECT count(*) FROM quality_documents WHERE is_demo) <> 3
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
       OR (SELECT count(*) FROM stock_movements) <> 30 THEN
        RAISE EXCEPTION 'Ошибочная проводка не откатилась';
    END IF;
    UPDATE stock_document_items SET quantity=12 WHERE document_id=d;
    PERFORM post_stock_document(d);
    IF stock_balance(w,p,DATE '2026-08-31') <> 0 THEN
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
        PERFORM stock_report(w,DATE '2026-08-31',DATE '2026-08-30');
        RAISE EXCEPTION 'Принят обратный интервал';
    EXCEPTION WHEN invalid_datetime_format THEN NULL;
    END;
    RAISE NOTICE 'Контрольные проверки пройдены';
END $$;

ROLLBACK;
