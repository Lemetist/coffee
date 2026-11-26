SET search_path TO arabica, public;

CREATE INDEX employees_organization_idx ON employees (organization_id);
CREATE INDEX employees_position_idx ON employees (position_id);
CREATE INDEX products_category_idx ON products (category_id);
CREATE INDEX products_unit_idx ON products (unit_id);
CREATE INDEX contracts_buyer_idx ON contracts (buyer_id);
CREATE INDEX supplies_request_idx ON supplies (request_id);
CREATE INDEX supplies_receiver_idx ON supplies (accepted_by);
CREATE INDEX supplies_warehouse_date_idx ON supplies (warehouse_id, received_on);
CREATE INDEX supply_items_product_idx ON supply_items (product_id);
CREATE INDEX supply_documents_carrier_idx ON supply_documents (carrier_id);
CREATE INDEX quality_products_product_idx ON quality_document_products (product_id);
CREATE INDEX stock_documents_employee_idx ON stock_documents (employee_id);
CREATE INDEX stock_documents_warehouse_date_idx ON stock_documents (warehouse_id, effective_on);
CREATE INDEX stock_items_product_idx ON stock_document_items (product_id);
CREATE INDEX sales_cashier_idx ON sales (cashier_id);
CREATE INDEX sales_date_idx ON sales (sold_at);
CREATE INDEX sale_items_product_idx ON sale_items (product_id);
