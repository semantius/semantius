-- =====================================================
-- DATA DICTIONARY BOOTSTRAP - completion for the core tables
-- =====================================================
-- Runs once. The core tables were registered in 0150_dd_bootstrap.once.sql,
-- before the data dictionary triggers existed, so what those triggers do for every
-- other entity is done here for them, in this order: table and column
-- comments, search vectors, label functions, audit tracking, record logic,
-- RLS policies, select_rule policies.

-- The core tables (0060_rbac_schema.once.sql, 0130_dd_schema.once.sql) are registered in
-- 0150_dd_bootstrap.once.sql before the entity and field triggers exist, so
-- neither they nor their columns have a comment yet. Give them the ones the triggers would
-- have written. PostgREST shows these comments as descriptions in its OpenAPI output, so this
-- keeps the DD description the only source there too; later changes reach the comments through
-- the update triggers. 0920_test_catalog_hygiene.sql fails if a migration overwrites one.
DO $$
DECLARE
    r RECORD;
    v_comment TEXT;
BEGIN
    FOR r IN
        SELECT e.table_name, e.plural_label, e.description
        FROM entities e
        JOIN information_schema.tables t
          ON t.table_schema = 'public' AND t.table_name = e.table_name AND t.table_type = 'BASE TABLE'
    LOOP
        v_comment := common.dd_table_comment(r.plural_label, r.description);
        IF v_comment IS NOT NULL THEN
            EXECUTE format('COMMENT ON TABLE %I IS %L', r.table_name, v_comment);
        END IF;
    END LOOP;

    FOR r IN
        SELECT f.table_name, f.field_name, f.title, f.format, f.description, f.enum_values
        FROM fields f
        JOIN information_schema.columns c
          ON c.table_schema = 'public' AND c.table_name = f.table_name AND c.column_name = f.field_name
    LOOP
        v_comment := common.dd_field_comment(r.title, r.format, r.description, r.enum_values);
        IF v_comment IS NOT NULL THEN
            EXECUTE format('COMMENT ON COLUMN %I.%I IS %L', r.table_name, r.field_name, v_comment);
        END IF;
    END LOOP;
END $$;

-- =====================================================
-- SEARCH VECTORS OF THE CORE TABLES
-- =====================================================
-- The fields rows of the core tables (entities, fields, users, modules, roles,
-- permissions) are inserted in 0150_dd_bootstrap.once.sql, before
-- handle_field_searchable_insert_trigger (0160_dd_functions.sql) exists, so
-- nothing has built their search_vector columns. Tables registered later
-- through the data dictionary (e.g. webhook_receivers in
-- 0380_webhook_receiver.jsonc) get them from that trigger.
SELECT common.update_search_vector_column('entities');
SELECT common.update_search_vector_column('fields');
SELECT common.update_search_vector_column('users');
SELECT common.update_search_vector_column('modules');
SELECT common.update_search_vector_column('roles');
SELECT common.update_search_vector_column('permissions');

-- Update searchable flags for all core entities to ensure consistency
UPDATE entities t
SET searchable = EXISTS (
    SELECT 1 FROM fields f 
    WHERE f.table_name = t.table_name 
      AND f.searchable = TRUE
);

-- Update is_child flags for all core entities to ensure consistency
UPDATE entities t
SET is_child = EXISTS (
    SELECT 1 FROM fields f 
    WHERE f.table_name = t.table_name 
      AND f.format = 'parent'
);

-- The core tables' label titles, copied into entities.label_column_label as
-- dd_label_title_from_field (0160_dd_functions.sql) would have when their
-- fields rows were inserted.
UPDATE entities e
   SET label_column_label = f.title
  FROM fields f
 WHERE f.table_name = e.table_name
   AND f.field_name = e.label_column
   AND e.label_column_label IS DISTINCT FROM f.title;

-- =====================================================
-- LABEL AND FILTER FUNCTIONS
-- =====================================================
-- Build the label functions of every entity that already exists (the core tables and any entity
-- registered before the zzz_function_columns_* triggers of 0180_managed_enable.sql were installed).
-- Entities registered later get theirs from those AFTER triggers. Order-independent thanks to
-- check_function_bodies being off per build. The filter functions of the core filter fields
-- (0150_dd_bootstrap.once.sql) follow, once every label function exists; later filter fields get
-- theirs at the end of the statement that writes them. Then the objects of the four core
-- multi-references, entities.attachables, roles.permission_names, users.roles and
-- permissions.included_permissions: the read functions attachables_get(entities),
-- permission_names_get(roles), roles_get(users) and included_permissions_get(permissions), the write
-- columns attachables_set, permission_names_set and included_permissions_set, all TEXT[], and
-- roles_set, a BIGINT[], and the write triggers on entities, roles, users and permissions. Their
-- junctions already carry a unique index on the pair of fields, which the rebuild finds. The
-- entity names are read into an array first: the rebuild adds a column to entities, which
-- PostgreSQL refuses while a loop of this session is still reading that table.
DO $$
DECLARE
    r RECORD;
    v_table TEXT;
BEGIN
    FOR r IN SELECT table_name FROM entities ORDER BY table_name LOOP
        PERFORM common.rebuild_entity_function_columns(r.table_name);
    END LOOP;
    FOR r IN SELECT table_name FROM entities ORDER BY table_name LOOP
        PERFORM common.rebuild_entity_filter_functions(r.table_name);
    END LOOP;
    FOREACH v_table IN ARRAY ARRAY(SELECT table_name FROM entities ORDER BY table_name) LOOP
        PERFORM common.rebuild_entity_multi_references(v_table);
    END LOOP;
END $$;

-- =====================================================
-- AUDIT TRACKING OF THE CORE TABLES
-- =====================================================
-- The _core entities are registered with audit_log = TRUE
-- (0150_dd_bootstrap.once.sql) before manage_audit_log_trigger
-- (0200_audit_log.sql) exists, so their audit triggers are built here.

DO $$
DECLARE
    v_rec RECORD;
BEGIN
    FOR v_rec IN
        SELECT e.table_name FROM entities e
        WHERE e.managed
          AND e.audit_log
    LOOP
        IF EXISTS (
            SELECT 1 FROM information_schema.tables t
            WHERE t.table_schema = 'public'
              AND t.table_name = v_rec.table_name
        ) THEN
            PERFORM audit.enable_tracking(
                v_rec.table_name::REGCLASS,
                CASE WHEN v_rec.table_name = 'users' THEN ARRAY['last_seen'] ELSE '{}'::TEXT[] END
            );
            RAISE NOTICE 'Enabled audit tracking for core table "%"', v_rec.table_name;
        END IF;
    END LOOP;
END $$;

-- =====================================================
-- RECORD LOGIC OF THE CORE TABLES
-- =====================================================
-- Core entities (roles, permission_hierarchy, etc.) are registered in
-- 0150_dd_bootstrap.once.sql with non-empty validation_rules/computed_fields
-- before manage_record_logic_trigger (0210_computed_validation.sql) exists.
-- Build their record-logic triggers now.

DO $$
DECLARE
    v_table_name TEXT;
BEGIN
    FOR v_table_name IN
        SELECT e.table_name FROM entities e
        WHERE jsonb_array_length(COALESCE(e.computed_fields, '[]'::jsonb)) > 0
           OR jsonb_array_length(COALESCE(e.validation_rules, '[]'::jsonb)) > 0
    LOOP
        PERFORM common.build_record_logic_trigger(v_table_name);
    END LOOP;
END;
$$;

-- =====================================================
-- POLICIES OF THE CORE TABLES
-- =====================================================
-- The eleven core tables were registered as entities in 0150_dd_bootstrap.once.sql
-- before create_dd_table existed, so nothing generated their policies. Generate them
-- now, the same way the data dictionary does for every other entity, so that a
-- later change to one of their permissions rebuilds them like any other.
SELECT common.create_entity_policies(t)
  FROM unnest(ARRAY['entities', 'fields', 'users', 'modules', 'roles', 'permissions',
                    'user_roles', 'role_permissions', 'user_permissions',
                    'permission_hierarchy', 'entity_attachables']) AS t;
