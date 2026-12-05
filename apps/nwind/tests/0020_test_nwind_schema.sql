-- =====================================================
-- NORTHWIND SCHEMA TESTS (0020)
-- =====================================================
-- The shape of the nwind model as built by the DD triggers: the 11 entities
-- and their physical tables, per-entity field sets, label columns, the two
-- junction/child entities, field metadata added by the nwind extensions
-- (url homepage, clear reports_to, required customer_id, readonly
-- units_on_order),
-- FK delete rules, unique and FK indexes, audit triggers, composed-label
-- functions, the physical categories.sort_order order column, the
-- order-insert queue trigger, full-text search on customers, the entity
-- type of every entity and the metadata of order_details.amount, orders.subtotal,
-- orders.total and suppliers.product_count.
-- Catalog reads run as user3 (Administrator). Nothing is written.
-- Requires: deno task migrate --apps _core,nwind,test
-- =====================================================

BEGIN;

SELECT plan(67);

SELECT authenticate_as('user3');

-- =====================================================
-- ENTITIES AND TABLES
-- =====================================================

-- Test 1: the module owns exactly the 11 Northwind entities
SELECT set_eq(
    $$SELECT table_name FROM entities
      WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind')$$,
    ARRAY['categories', 'customers', 'employees', 'suppliers', 'products', 'regions',
          'shippers', 'orders', 'territories', 'employee_territories', 'order_details'],
    'Northwind module should own exactly the 11 Northwind entities'
);

-- Tests 2-12: physical tables exist
SELECT has_table('public', 'categories', 'categories table should exist');
SELECT has_table('public', 'customers', 'customers table should exist');
SELECT has_table('public', 'employees', 'employees table should exist');
SELECT has_table('public', 'suppliers', 'suppliers table should exist');
SELECT has_table('public', 'products', 'products table should exist');
SELECT has_table('public', 'regions', 'regions table should exist');
SELECT has_table('public', 'shippers', 'shippers table should exist');
SELECT has_table('public', 'orders', 'orders table should exist');
SELECT has_table('public', 'territories', 'territories table should exist');
SELECT has_table('public', 'employee_territories', 'employee_territories table should exist');
SELECT has_table('public', 'order_details', 'order_details table should exist');

-- =====================================================
-- FIELD SETS (auto-created id / label / the four audit fields + declared fields)
-- =====================================================

-- Test 13
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'categories'$$,
    ARRAY['id', 'category_name', 'created_at', 'updated_at', 'created_by', 'updated_by', 'description'],
    'categories should have exactly id, category_name, the audit fields, description'
);

-- Test 14
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'customers'$$,
    ARRAY['id', 'company_name', 'created_at', 'updated_at', 'created_by', 'updated_by', 'customer_id', 'contact_name',
          'contact_title', 'address', 'city', 'region', 'postal_code', 'country', 'phone', 'fax'],
    'customers should have the expected field set'
);

-- Test 15
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'employees'$$,
    ARRAY['id', 'last_name', 'created_at', 'updated_at', 'created_by', 'updated_by', 'first_name', 'title', 'title_of_courtesy',
          'birth_date', 'hire_date', 'address', 'city', 'region', 'postal_code', 'country',
          'home_phone', 'extension', 'notes', 'reports_to', 'user_id'],
    'employees should have the expected field set'
);

-- Test 16
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'suppliers'$$,
    ARRAY['id', 'company_name', 'created_at', 'updated_at', 'created_by', 'updated_by', 'contact_name', 'contact_title',
          'address', 'city', 'region', 'postal_code', 'country', 'phone', 'fax', 'homepage',
          'product_count'],
    'suppliers should have the expected field set'
);

-- Test 17
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'products'$$,
    ARRAY['id', 'product_name', 'created_at', 'updated_at', 'created_by', 'updated_by', 'quantity_per_unit', 'unit_price',
          'units_in_stock', 'units_on_order', 'reorder_level', 'discontinued', 'supplier_id', 'category_id'],
    'products should have the expected field set'
);

-- Test 18
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'regions'$$,
    ARRAY['id', 'region_description', 'created_at', 'updated_at', 'created_by', 'updated_by'],
    'regions should have exactly the auto-created fields'
);

-- Test 19
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'shippers'$$,
    ARRAY['id', 'company_name', 'created_at', 'updated_at', 'created_by', 'updated_by', 'phone'],
    'shippers should have exactly id, company_name, the audit fields, phone'
);

-- Test 20
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'orders'$$,
    ARRAY['id', 'label', 'created_at', 'updated_at', 'created_by', 'updated_by', 'ship_name', 'status', 'ship_address', 'ship_city',
          'ship_region', 'ship_postal_code', 'ship_country', 'freight', 'order_date', 'required_date',
          'shipped_date', 'customer_id', 'employee_id', 'ship_via', 'subtotal', 'total'],
    'orders should have the expected field set'
);

-- Test 21
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'territories'$$,
    ARRAY['id', 'territory_description', 'created_at', 'updated_at', 'created_by', 'updated_by', 'territory_id', 'region_id'],
    'territories should have exactly id, territory_description, the audit fields, territory_id, region_id'
);

-- Test 22
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'employee_territories'$$,
    ARRAY['id', 'label', 'created_at', 'updated_at', 'created_by', 'updated_by', 'employee_id', 'territory_id'],
    'employee_territories should have exactly id, label, the audit fields, employee_id, territory_id'
);

-- Test 23
SELECT set_eq(
    $$SELECT field_name FROM fields WHERE table_name = 'order_details'$$,
    ARRAY['id', 'label', 'created_at', 'updated_at', 'created_by', 'updated_by', 'order_id', 'product_id', 'unit_price', 'quantity', 'discount', 'amount'],
    'order_details should have the expected field set'
);

-- =====================================================
-- LABEL COLUMNS, CHILD / JUNCTION CLASSIFICATION
-- =====================================================

-- Test 24: label_column per entity
SELECT set_eq(
    $$SELECT table_name || ':' || label_column FROM entities
      WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind')$$,
    ARRAY['categories:category_name', 'customers:company_name', 'employees:last_name',
          'suppliers:company_name', 'products:product_name', 'regions:region_description',
          'shippers:company_name', 'orders:label', 'territories:territory_description',
          'employee_territories:label', 'order_details:label'],
    'Every Northwind entity should have the expected label_column'
);

-- Test 25: the two parent-keyed entities are children
SELECT set_eq(
    $$SELECT table_name FROM entities
      WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind') AND is_child$$,
    ARRAY['employee_territories', 'order_details'],
    'employee_territories and order_details should be the only child entities (parent format fields)'
);

-- Test 26: employee_territories is a pure junction
SELECT is(
    (SELECT entity_type FROM entities WHERE table_name = 'employee_territories'),
    'junction',
    'employee_territories should have entity_type = junction'
);

-- Test 27: order_details carries payload, so it is not a junction
SELECT isnt(
    (SELECT entity_type FROM entities WHERE table_name = 'order_details'),
    'junction',
    'order_details (order line with payload) should not have entity_type = junction'
);

-- =====================================================
-- FIELD METADATA (nwind extensions)
-- =====================================================

-- Test 28: homepage is a url
SELECT is(
    (SELECT format FROM fields WHERE table_name = 'suppliers' AND field_name = 'homepage'),
    'url',
    'suppliers.homepage should have format url'
);

-- Test 29: reports_to is a self-reference
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'employees' AND field_name = 'reports_to'),
    'employees',
    'employees.reports_to should reference employees'
);

-- Test 30: with delete mode clear
SELECT is(
    (SELECT reference_delete_mode FROM fields WHERE table_name = 'employees' AND field_name = 'reports_to'),
    'clear',
    'employees.reports_to reference_delete_mode should be clear'
);

-- Test 31: orders.customer_id references customers
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'orders' AND field_name = 'customer_id'),
    'customers',
    'orders.customer_id should reference customers table'
);

-- Test 32: required, restrict
SELECT ok(
    (SELECT input_type = 'required' AND reference_delete_mode = 'restrict'
     FROM fields WHERE table_name = 'orders' AND field_name = 'customer_id'),
    'orders.customer_id should be required with reference_delete_mode restrict'
);

-- Test 33: products.category_id references categories
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'products' AND field_name = 'category_id'),
    'categories',
    'products.category_id should reference categories table'
);

-- Test 34: products.supplier_id references suppliers
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'products' AND field_name = 'supplier_id'),
    'suppliers',
    'products.supplier_id should reference suppliers table'
);

-- Test 35: units_on_order is readonly
SELECT is(
    (SELECT input_type FROM fields WHERE table_name = 'products' AND field_name = 'units_on_order'),
    'readonly',
    'products.units_on_order should have input_type readonly'
);

-- Test 36: parent fields - both legs of the employee_territories junction and
-- the order an order line belongs to (the product is only a reference)
SELECT set_eq(
    $$SELECT table_name || '.' || field_name FROM fields
      WHERE format = 'parent'
        AND table_name IN (SELECT table_name FROM entities
                           WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind'))$$,
    ARRAY['employee_territories.employee_id', 'employee_territories.territory_id',
          'order_details.order_id'],
    'Exactly the junction legs and order_details.order_id should have format parent'
);

-- Test 37: unique_value fields (original text PKs)
SELECT set_eq(
    $$SELECT table_name || '.' || field_name FROM fields
      WHERE unique_value
        AND table_name IN (SELECT table_name FROM entities
                           WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind'))$$,
    ARRAY['customers.customer_id', 'territories.territory_id'],
    'customers.customer_id and territories.territory_id should be the only unique_value fields'
);

-- Test 38: wide searchable description on categories
SELECT ok(
    (SELECT width = 'w' AND searchable
     FROM fields WHERE table_name = 'categories' AND field_name = 'description'),
    'categories.description should be searchable with width w'
);

-- Test 39: CURRENT_DATE defaults
SELECT set_eq(
    $$SELECT table_name || '.' || field_name FROM fields
      WHERE format = 'date' AND default_value = 'CURRENT_DATE'
        AND table_name IN ('employees', 'orders')$$,
    ARRAY['employees.hire_date', 'orders.order_date', 'orders.required_date'],
    'hire_date, order_date and required_date should default to CURRENT_DATE'
);

-- Test 40: units_in_stock is a cube measure
SELECT is(
    (SELECT cube_type FROM fields WHERE table_name = 'products' AND field_name = 'units_in_stock'),
    'measure',
    'products.units_in_stock should have cube_type measure'
);

-- =====================================================
-- FOREIGN KEYS AND INDEXES
-- =====================================================

-- Test 41: reports_to FK is ON DELETE SET NULL
SELECT is(
    (SELECT confdeltype::text FROM pg_constraint WHERE conname = 'employees_reports_to_fkey'),
    'n',
    'employees_reports_to_fkey should be ON DELETE SET NULL (clear)'
);

-- Test 42: all orders FKs are ON DELETE RESTRICT, the two audit references
-- to users among them
SELECT set_eq(
    $$SELECT conname::text FROM pg_constraint
      WHERE contype = 'f' AND conrelid = 'public.orders'::regclass AND confdeltype = 'r'$$,
    ARRAY['orders_customer_id_fkey', 'orders_employee_id_fkey', 'orders_ship_via_fkey',
          'orders_created_by_fkey', 'orders_updated_by_fkey'],
    'orders should have exactly five RESTRICT foreign keys'
);

-- Test 43: unique index for the customer code
SELECT has_index('public', 'customers', 'customers_customer_id_unique',
    'Unique index customers_customer_id_unique should exist for text customer codes');

-- Test 44: unique index for the territory code
SELECT has_index('public', 'territories', 'territories_territory_id_unique',
    'Unique index territories_territory_id_unique should exist for text territory codes');

-- Test 45: one idx_<table>_<fk> index per FK field. The indexes of
-- created_by and updated_by, which every entity has, are pinned by
-- 0572_test_audit_actor_fields.sql.
SELECT set_eq(
    $$SELECT indexname::text FROM pg_indexes
      WHERE schemaname = 'public' AND indexname LIKE 'idx\_%'
        AND indexname !~ '_(created|updated)_by$'
        AND tablename IN (SELECT table_name FROM entities
                          WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind'))$$,
    ARRAY['idx_employees_reports_to', 'idx_employees_user_id', 'idx_products_supplier_id', 'idx_products_category_id',
          'idx_orders_customer_id', 'idx_orders_employee_id', 'idx_orders_ship_via',
          'idx_territories_region_id', 'idx_employee_territories_employee_id',
          'idx_employee_territories_territory_id', 'idx_order_details_order_id',
          'idx_order_details_product_id'],
    'Every reference/parent field should have its idx_<table>_<field> index'
);

-- =====================================================
-- AUDIT LOG
-- =====================================================

-- Test 46: audit_log only on customers and products
SELECT set_eq(
    $$SELECT table_name FROM entities
      WHERE audit_log AND module_id = (SELECT id FROM modules WHERE module_slug = 'nwind')$$,
    ARRAY['customers', 'products'],
    'audit_log should be TRUE only on customers and products'
);

-- Test 47
SELECT is(
    (SELECT array_agg(t.tgname::text ORDER BY t.tgname) FROM pg_trigger t
     JOIN pg_class c ON t.tgrelid = c.oid
     WHERE c.relname = 'customers' AND c.relnamespace = 'public'::regnamespace
       AND starts_with(t.tgname::text, 'audit_')),
    ARRAY['audit_d', 'audit_i', 'audit_i_u_d', 'audit_t'],
    'customers should carry the full set of audit triggers'
);
-- Test 48
SELECT is(
    (SELECT array_agg(t.tgname::text ORDER BY t.tgname) FROM pg_trigger t
     JOIN pg_class c ON t.tgrelid = c.oid
     WHERE c.relname = 'products' AND c.relnamespace = 'public'::regnamespace
       AND starts_with(t.tgname::text, 'audit_')),
    ARRAY['audit_d', 'audit_i', 'audit_i_u_d', 'audit_t'],
    'products should carry the full set of audit triggers'
);
-- Test 49
-- Counted rather than named: an audited table carries four triggers, so naming
-- only the row-level one would stay green while insert and delete logging ran.
SELECT is(
    (SELECT count(*)::int FROM pg_trigger t
     JOIN pg_class c ON t.tgrelid = c.oid
     WHERE c.relname = 'orders'
       AND c.relnamespace = 'public'::regnamespace
       AND starts_with(t.tgname::text, 'audit_')),
    0,
    'orders should have no audit triggers'
);

-- =====================================================
-- COMPOSED LABELS
-- =====================================================

-- Test 50: label_parent spines
SELECT set_eq(
    $$SELECT table_name || ':' || label_parent FROM entities
      WHERE label_parent <> ''
        AND module_id = (SELECT id FROM modules WHERE module_slug = 'nwind')$$,
    ARRAY['territories:region_id', 'orders:customer_id', 'order_details:order_id'],
    'territories, orders and order_details should be the only entities with a label_parent'
);

-- Test 51: a _label(<table>) function exists for every entity
SELECT set_eq(
    $$SELECT proargtypes[0]::regtype::text FROM pg_proc
      WHERE pronamespace = 'public'::regnamespace AND proname = '_label'
        AND proargtypes[0]::regtype::text IN (SELECT table_name FROM entities
              WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind'))$$,
    ARRAY['categories', 'customers', 'employees', 'suppliers', 'products', 'regions',
          'shippers', 'orders', 'territories', 'employee_territories', 'order_details'],
    'Every Northwind entity should have a generated _label() function'
);

-- Test 52: a <fk>_label companion exists for every reference/parent field.
-- created_by_label and updated_by_label, which every entity has, are pinned by
-- 0572_test_audit_actor_fields.sql.
SELECT set_eq(
    $$SELECT proname || '(' || proargtypes[0]::regtype::text || ')' FROM pg_proc
      WHERE pronamespace = 'public'::regnamespace AND proname LIKE '%\_label' AND proname <> '_label'
        AND proname NOT IN ('created_by_label', 'updated_by_label')
        AND proargtypes[0]::regtype::text IN (SELECT table_name FROM entities
              WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind'))$$,
    ARRAY['reports_to_label(employees)', 'user_id_label(employees)', 'supplier_id_label(products)', 'category_id_label(products)',
          'customer_id_label(orders)', 'employee_id_label(orders)', 'ship_via_label(orders)',
          'region_id_label(territories)', 'employee_id_label(employee_territories)',
          'territory_id_label(employee_territories)', 'order_id_label(order_details)',
          'product_id_label(order_details)'],
    'Every reference/parent field should have a generated <fk>_label() companion'
);

-- =====================================================
-- ORDER COLUMN (physical column, no fields row)
-- =====================================================

-- Test 53
SELECT is(
    (SELECT order_column FROM entities WHERE table_name = 'categories'),
    'sort_order',
    'categories.order_column should be sort_order'
);

-- Test 54
SELECT has_column('public', 'categories', 'sort_order', 'categories should have a physical sort_order column');

-- Test 55
SELECT col_type_is('public', 'categories', 'sort_order', 'integer', 'categories.sort_order should be an integer column');

-- Test 56
SELECT has_trigger('public', 'categories', 'a_auto_order_categories',
    'categories should have the a_auto_order_categories auto-assign trigger');

-- Test 57: the order column is not a declared field
SELECT is(
    (SELECT COUNT(*)::integer FROM fields WHERE table_name = 'categories' AND field_name = 'sort_order'),
    0,
    'categories.sort_order should not have a fields row (provisioned by order_column)'
);

-- =====================================================
-- QUEUE TRIGGER AND FULL-TEXT SEARCH
-- =====================================================

-- Test 58
SELECT has_trigger('public', 'orders', 'queue_events_insert_on_orders',
    'orders should have the queue_events_insert_on_orders trigger');

-- Test 59
SELECT has_column('public', 'customers', 'search_vector', 'customers should have a search_vector column');

-- Test 60
SELECT has_index('public', 'customers', 'customers_search_vector_idx',
    'customers should have the GIN index customers_search_vector_idx');

-- Test 61: searchable fields: names, job titles, street addresses, cities,
-- countries and free-text notes; not regions, postal codes or phone numbers
SELECT set_eq(
    $$SELECT table_name || '.' || field_name FROM fields
       WHERE table_name IN ('customers', 'employees', 'suppliers', 'orders') AND searchable$$,
    ARRAY['customers.company_name', 'customers.customer_id', 'customers.contact_name', 'customers.contact_title',
          'customers.address', 'customers.city', 'customers.country',
          'employees.last_name', 'employees.first_name', 'employees.title', 'employees.address',
          'employees.city', 'employees.country', 'employees.notes',
          'suppliers.company_name', 'suppliers.contact_name', 'suppliers.contact_title', 'suppliers.address',
          'suppliers.city', 'suppliers.country',
          'orders.label', 'orders.ship_name', 'orders.ship_address', 'orders.ship_city', 'orders.ship_country'],
    'the searchable fields of customers, employees, suppliers and orders'
);

-- =====================================================
-- ENTITY TYPES AND THE ORDER LINE AMOUNT
-- =====================================================

-- Test 62: orders and their lines are the operational entities; everything an
-- order points at is catalog
SELECT set_eq(
    $$SELECT table_name || ':' || entity_type FROM entities
      WHERE module_id = (SELECT id FROM modules WHERE module_slug = 'nwind')$$,
    ARRAY['categories:catalog', 'customers:catalog', 'employees:catalog',
          'suppliers:catalog', 'products:catalog', 'regions:catalog',
          'shippers:catalog', 'territories:catalog',
          'orders:operational_workflow', 'order_details:operational_record',
          'employee_territories:junction'],
    'Every Northwind entity should have the expected entity_type'
);

-- Test 63: amount is computed, which its ctype says (a client renders it
-- disabled from that), and it sums in a cube
SELECT is(
    (SELECT format || ':' || ctype || ':' || input_type || ':' || cube_type FROM fields
      WHERE table_name = 'order_details' AND field_name = 'amount'),
    'number:computed:default:measure',
    'order_details.amount should be a computed number and a cube measure'
);

-- Test 64: subtotal is the rollup of the line amounts. The definition is compared
-- as a whole, so a filter or include_hidden_rows added to it does not pass
SELECT is(
    (SELECT jsonb_build_array(format, ctype, input_type, cube_type, "precision", rollup) FROM fields
      WHERE table_name = 'orders' AND field_name = 'subtotal'),
    '["number", "rollup", "default", "measure", 2,
      {"link_field": "order_details.order_id", "function": "sum", "value_field": "amount"}]'::jsonb,
    'orders.subtotal should be a rollup of order_details.amount and a cube measure'
);

-- Test 65: total is computed, not a rollup: it has a rule and no definition
SELECT is(
    (SELECT format || ':' || ctype || ':' || input_type || ':' || cube_type || ':' || rollup::text FROM fields
      WHERE table_name = 'orders' AND field_name = 'total'),
    'number:computed:default:measure:{}',
    'orders.total should be a computed number and a cube measure'
);

-- Test 66: both computed labels say so in their ctype and keep the input type
-- the label column is created with
SELECT is(
    (SELECT string_agg(table_name || '.' || field_name || ':' || ctype || ':' || input_type, ', ' ORDER BY table_name)
       FROM fields
      WHERE (table_name, field_name) IN (('orders', 'label'), ('order_details', 'label'))),
    'order_details.label:computed_label:required, orders.label:computed_label:required',
    'the orders and order_details labels should carry ctype computed_label'
);

-- Test 67: product_count counts every product of the supplier. The definition
-- is compared as a whole, so a filter (on discontinued, say) does not pass
SELECT is(
    (SELECT jsonb_build_array(format, ctype, input_type, cube_type, rollup) FROM fields
      WHERE table_name = 'suppliers' AND field_name = 'product_count'),
    '["int64", "rollup", "default", "measure",
      {"link_field": "products.supplier_id", "function": "count"}]'::jsonb,
    'suppliers.product_count should be a count rollup of products and a cube measure'
);

SELECT * FROM finish();
ROLLBACK;
