-- =====================================================
-- MANAGED ENABLE SUPPORT
-- =====================================================
-- Adds support for:
--   1. Toggling entities.managed from FALSE to TRUE:
--      Creates the physical table (if missing) with full DDL setup
--      (RLS policies, updated_at trigger), then adds any missing
--      columns for existing field records.
--   2. Updating a field in a managed table when the column does not
--      yet exist in the database: column is created on-the-fly.

-- =====================================================
-- HELPER FUNCTION: apply_field_ddl
-- =====================================================
-- Applies all DDL for a single field record to the physical table.
-- Uses IF NOT EXISTS / exception guards so it is safe to call on
-- columns that already exist (idempotent).
-- Called by:
--   • enable_dd_table() trigger  – for each existing field when
--     managed is first enabled
--   • update_dd_field() trigger  – when the column is found to be
--     missing from an otherwise-managed table
CREATE OR REPLACE FUNCTION common.apply_field_ddl(p_field fields)
RETURNS VOID AS $$
DECLARE
    v_alter_sql      TEXT;
    v_nullable_clause TEXT;
    v_default_clause  TEXT;
    v_default_expr    TEXT;
    v_default_later   BOOLEAN;
    v_data_type       TEXT;
    v_ref_id_column   TEXT;
    v_fk_name         TEXT;
    v_idx_name        TEXT;
    v_on_delete       TEXT;
BEGIN
    -- A filter field has no column: enable_dd_table and update_dd_field reach
    -- here for every field whose column is missing, and that is never one to add.
    IF NOT common.dd_format_has_column(p_field.format) THEN
        RETURN;
    END IF;

    SET LOCAL client_min_messages = WARNING;

    -- Convert format to PostgreSQL data type
    v_data_type := common.field_data_type(p_field.format, p_field."precision", p_field.reference_table);

    -- Build nullable clause
    IF common.is_nullable(p_field.format) THEN
        v_nullable_clause := 'NULL';
    ELSE
        v_nullable_clause := 'NOT NULL';
    END IF;

    -- A default never changes records that already exist, as in add_dd_field
    -- (0160_dd_functions.sql): the current-user default is set only once the column
    -- exists, so the rows of the adopted table stay empty. A parent column is NOT
    -- NULL and cannot take rows that get no value, so it is refused here, before
    -- the ALTER fails with nothing but PostgreSQL's 23502.
    v_default_expr := common.dd_column_default(p_field.format, p_field.default_value, p_field.input_type, p_field.enum_values, v_data_type, p_field.reference_table);
    v_default_later := common.dd_is_current_user_default(p_field.format, p_field.reference_table, p_field.default_value);
    v_default_clause := CASE WHEN v_default_later THEN '' ELSE coalesce('DEFAULT ' || v_default_expr, '') END;
    IF v_default_later AND p_field.format = 'parent' AND common.dd_relation_has_rows(p_field.table_name) THEN
        RAISE EXCEPTION 'Field ${field_name} on ${table} cannot be required while rows have no value for it'
            USING ERRCODE = '90259',
                  HINT = jsonb_build_object('table', p_field.table_name, 'field_name', p_field.field_name)::text;
    END IF;

    -- Add column (IF NOT EXISTS makes this idempotent)
    v_alter_sql := format(
        'ALTER TABLE %I ADD COLUMN IF NOT EXISTS %I %s %s %s',
        p_field.table_name, p_field.field_name,
        v_data_type, v_nullable_clause, v_default_clause
    );
    EXECUTE v_alter_sql;
    IF v_default_later THEN
        EXECUTE format('ALTER TABLE %I ALTER COLUMN %I SET DEFAULT %s',
            p_field.table_name, p_field.field_name, v_default_expr);
    END IF;

    -- Add / refresh column comment: title/format summary + description [+ enum values]
    DECLARE
        v_comment TEXT := common.dd_field_comment(p_field.title, p_field.format, p_field.description, p_field.enum_values);
    BEGIN
        IF v_comment IS NOT NULL THEN
            EXECUTE format('COMMENT ON COLUMN %I.%I IS %L',
                p_field.table_name, p_field.field_name, v_comment);
        END IF;
    END;

    -- Foreign key (reference / parent / multi-reference format)
    IF common.dd_is_fk_format(p_field.format)
       AND p_field.reference_table IS NOT NULL
       AND p_field.reference_table != ''
    THEN
        SELECT id_column INTO v_ref_id_column
        FROM entities WHERE table_name = common.dd_reference_target(p_field.reference_table);

        IF v_ref_id_column IS NOT NULL THEN
            IF p_field.reference_delete_mode = 'clear' THEN
                v_on_delete := 'SET NULL';
            ELSIF p_field.reference_delete_mode = 'cascade' THEN
                v_on_delete := 'CASCADE';
            ELSE
                v_on_delete := 'RESTRICT';
            END IF;

            v_fk_name  := format('%s_%s_fkey', p_field.table_name, p_field.field_name);
            v_idx_name := format('idx_%s_%s',  p_field.table_name, p_field.field_name);

            -- A reference to an is_a or has_a entity points at its
            -- <entity>_ext table, as in add_dd_field (0160_dd_functions.sql).
            BEGIN
                EXECUTE format(
                    'ALTER TABLE %I ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES %I(%I) ON DELETE %s ON UPDATE CASCADE',
                    p_field.table_name, v_fk_name, p_field.field_name,
                    common.dd_relation(common.dd_reference_target(p_field.reference_table)), v_ref_id_column, v_on_delete
                );
            EXCEPTION WHEN duplicate_object THEN
                RAISE NOTICE 'FK "%" already exists on "%.%", skipping',
                    v_fk_name, p_field.table_name, p_field.field_name;
            END;

            PERFORM common.dd_index_name_free(p_field.table_name, p_field.table_name, p_field.field_name, v_idx_name);
            EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON %I(%I)',
                v_idx_name, p_field.table_name, p_field.field_name);
        END IF;
    END IF;

    -- Only added when the name is free: this path never replaces a constraint that
    -- is already on the table.
    IF p_field.format = 'enum'
       AND NOT common.dd_constraint_exists(p_field.table_name, format('%s_%s_check', p_field.table_name, p_field.field_name)) THEN
        PERFORM common.dd_replace_enum_check(p_field, p_field.table_name);
    END IF;

    -- The column was just added, so every row holds its default and nothing needs
    -- reading. This path adopts tables, and existing rows must never abort that.
    IF common.dd_required_default_ok(p_field) OR NOT common.dd_relation_has_rows(p_field.table_name) THEN
        PERFORM common.dd_add_required_check(p_field, p_field.table_name);
    ELSE
        RAISE WARNING 'Field %.% stays unenforced: rows have no value for it',
            p_field.table_name, p_field.field_name;
    END IF;

    -- Partial unique index
    IF p_field.unique_value THEN
        DECLARE
            v_unique_idx_name TEXT;
            v_where_clause    TEXT;
        BEGIN
            v_unique_idx_name := format('%s_%s_unique', p_field.table_name, p_field.field_name);
            PERFORM common.dd_index_name_free(p_field.table_name, p_field.table_name, p_field.field_name, v_unique_idx_name);
            v_where_clause := common.dd_unique_predicate(p_field);
            EXECUTE format(
                'CREATE UNIQUE INDEX IF NOT EXISTS %I ON %I(%I) WHERE %s',
                v_unique_idx_name, p_field.table_name, p_field.field_name, v_where_clause
            );
        END;
    END IF;

    IF p_field.format = 'file' THEN
        PERFORM common.dd_sync_file_blobs(p_field.table_name);
    END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.apply_field_ddl(fields) IS
'Idempotent helper: applies ADD COLUMN + FK + CHECK + unique-index DDL for a
single field record.  Called by enable_dd_table() and update_dd_field() to
create columns that were defined while managed=false.';

-- =====================================================
-- HELPER FUNCTION: dd_check_id_field
-- =====================================================
-- Refuses to switch an entity to managed when it already has an id field row
-- whose format is not the one its id_type gives the key (90239). An unmanaged
-- entity gets no generated id row, so whoever registered it wrote one, and an
-- old export may say int32 where the key is now int64. Switching managed on
-- must not rewrite metadata somebody wrote - switching it on and off again has
-- to leave everything as it was - so the difference is reported instead of
-- fixed. Only the format is compared: it is what describes the key's type,
-- while input_type and input_type_rule are presentation the author may choose.
-- A missing row is not a difference; enable_dd_table creates it.
CREATE OR REPLACE FUNCTION common.dd_check_id_field(p_table_name TEXT, p_id_column TEXT, p_id_type TEXT, p_format TEXT)
RETURNS VOID AS $$
DECLARE
    v_actual TEXT;
BEGIN
    SELECT format INTO v_actual
      FROM fields WHERE table_name = p_table_name AND field_name = p_id_column;
    IF FOUND AND v_actual IS DISTINCT FROM p_format THEN
        RAISE EXCEPTION 'Entity ${table} cannot be managed: its id field ${id_column} has format ${actual_format}, but id_type ${id_type} needs ${expected_format}'
            USING ERRCODE = '90239',
                  HINT = jsonb_build_object(
                      'table', p_table_name,
                      'id_column', p_id_column,
                      'actual_format', v_actual,
                      'id_type', p_id_type,
                      'expected_format', p_format,
                      'hint', 'Change the format of the id field to ${expected_format} while the entity is unmanaged, then switch managed on.')::text;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_check_id_field(TEXT, TEXT, TEXT, TEXT) IS
'Raises 90239 when an entity about to become managed has an id field row whose format differs from the one its id_type gives the key. Called by enable_dd_table before it changes anything.';

-- =====================================================
-- HELPER FUNCTION: dd_check_audit_fields
-- =====================================================
-- Refuses to switch an entity to managed when it has a field row or a column
-- named created_by or updated_by that is not the audit field the database
-- records (90298): a field written while the entity was unmanaged, or a column
-- of the table being adopted. enable_dd_table keeps a field row that exists and
-- a column that exists, so a lookalike would silently stand in for the audit
-- field - a text column of names, or a reference nothing fills - and the
-- stamping trigger would then write user ids into it, or fail on its type.
-- Like dd_check_id_field, the difference is reported rather than fixed.
CREATE OR REPLACE FUNCTION common.dd_check_audit_fields(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_field TEXT;
BEGIN
    SELECT f.field_name INTO v_field
      FROM fields f
     WHERE f.table_name = p_table_name
       AND f.field_name IN ('created_by', 'updated_by')
       AND NOT (f.format = 'reference' AND common.dd_reference_target(f.reference_table) = 'users' AND f.ctype = 'audit')
     ORDER BY f.field_name
     LIMIT 1;
    IF v_field IS NULL THEN
        SELECT a.attname INTO v_field
          FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', p_table_name))
           AND a.attname IN ('created_by', 'updated_by')
           AND a.attnum > 0
           AND NOT a.attisdropped
           AND upper(pg_catalog.format_type(a.atttypid, a.atttypmod)) <> common.field_data_type('reference', NULL, 'users')
         ORDER BY a.attname
         LIMIT 1;
    END IF;
    IF v_field IS NOT NULL THEN
        RAISE EXCEPTION 'Entity ${table} cannot become managed: its ${field_name} is not the reference to users the database records'
            USING ERRCODE = '90298',
                  HINT = jsonb_build_object(
                      'table', p_table_name,
                      'field_name', v_field,
                      'hint', 'Rename the field and its column while the entity is unmanaged, then switch managed on.')::text;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_check_audit_fields(TEXT) IS
'Raises 90298 when an entity about to become managed has a created_by or updated_by field row that is not the audit reference to users, or such a column of another type than the users key. Called by enable_dd_table before it changes anything.';

-- =====================================================
-- TRIGGER FUNCTION: ENABLE TABLE WHEN managed F→T
-- =====================================================

CREATE OR REPLACE FUNCTION common.enable_dd_table()
RETURNS TRIGGER AS $$
DECLARE
    v_create_sql TEXT;
    v_field      fields%ROWTYPE;
    v_sequence_name TEXT;
    v_key        RECORD;
    v_skips      JSONB := '{}'::jsonb;
    v_reason     TEXT;
    v_has_files  BOOLEAN;
BEGIN
    -- Guard: only proceed when managed transitions FALSE → TRUE
    IF NOT (OLD.managed = FALSE AND NEW.managed = TRUE) THEN
        RETURN NEW;
    END IF;

    SET LOCAL client_min_messages = WARNING;

    -- The refusals come first, before anything is changed: 90234 for id_type
    -- computed, 90239 for an id field row that describes another key type.
    v_key := common.dd_id_column_ddl(NEW.table_name, NEW.id_column, NEW.id_type);
    PERFORM common.dd_check_id_field(NEW.table_name, NEW.id_column, NEW.id_type, v_key.id_format);
    PERFORM common.dd_check_audit_fields(NEW.table_name);

    -- A file field's bytes are in <t>_blobs, which an adopted table does not
    -- have: a value its column already holds would be metadata without a
    -- file (90296). Read before anything below locks the table.
    IF pg_catalog.to_regclass(format('public.%I', NEW.table_name)) IS NOT NULL THEN
        FOR v_field IN
            SELECT f.* FROM fields f
              JOIN information_schema.columns c
                ON c.table_schema = 'public' AND c.table_name = f.table_name AND c.column_name = f.field_name
             WHERE f.table_name = NEW.table_name AND f.format = 'file'
        LOOP
            EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE NOT common.dd_file_is_empty(to_jsonb(%I)))',
                           NEW.table_name, v_field.field_name)
               INTO v_has_files;
            IF v_has_files THEN
                RAISE EXCEPTION 'Entity ${table} cannot become managed while its file field ${field_name} holds values: their files are not stored'
                    USING ERRCODE = '90296',
                          HINT = jsonb_build_object('table', NEW.table_name, 'field_name', v_field.field_name,
                                                    'hint', 'Empty the column first, then upload the files again.')::text;
            END IF;
        END LOOP;
    END IF;

    -- Which required fields of an existing table must stay unenforced, read here because
    -- the statements below lock the table and these reads can scan all of it. The label
    -- row may not exist yet; the row it will get is required by default, so it is read
    -- as one.
    IF pg_catalog.to_regclass(format('public.%I', NEW.table_name)) IS NOT NULL THEN
        FOR v_field IN
            SELECT f.* FROM fields f
              JOIN information_schema.columns c
                ON c.table_schema = 'public' AND c.table_name = f.table_name AND c.column_name = f.field_name
             WHERE f.table_name = NEW.table_name
        LOOP
            v_reason := common.dd_required_skip_reason(v_field, NEW.table_name);
            IF v_reason IS NOT NULL THEN
                v_skips := v_skips || jsonb_build_object(v_field.field_name, v_reason);
            END IF;
        END LOOP;

        IF NOT EXISTS (SELECT 1 FROM fields f WHERE f.table_name = NEW.table_name AND f.field_name = NEW.label_column)
           AND EXISTS (SELECT 1 FROM information_schema.columns c
                        WHERE c.table_schema = 'public' AND c.table_name = NEW.table_name AND c.column_name = NEW.label_column) THEN
            v_field := NULL;
            v_field.table_name := NEW.table_name;
            v_field.field_name := NEW.label_column;
            v_field.format := 'text';
            v_field.input_type := 'required';
            v_field.is_pk := FALSE;
            v_field.input_type_rule := '{}'::jsonb;
            v_reason := common.dd_required_skip_reason(v_field, NEW.table_name);
            IF v_reason IS NOT NULL THEN
                v_skips := v_skips || jsonb_build_object(v_field.field_name, v_reason);
            END IF;
        END IF;
    END IF;

    -- ── Create the physical table if it does not yet exist ──────────────
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = NEW.table_name
    ) THEN
        -- The audit columns in their field order, as create_dd_table
        -- (0160_dd_functions.sql) creates them.
        v_create_sql := format(
            'CREATE TABLE IF NOT EXISTS public.%I (
                %s,
                %I TEXT NOT NULL DEFAULT '''',
                updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
                updated_by %s NULL,
                created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
                created_by %s NULL
            )',
            NEW.table_name, v_key.column_ddl, NEW.label_column,
            common.field_data_type('reference', NULL, 'users'),
            common.field_data_type('reference', NULL, 'users')
        );
        EXECUTE v_create_sql;

        -- Table comment: plural label summary + optional description
        DECLARE
            v_comment TEXT := common.dd_table_comment(NEW.plural_label, NEW.description);
        BEGIN
            IF v_comment IS NOT NULL THEN
                EXECUTE format('COMMENT ON TABLE %I IS %L', NEW.table_name, v_comment);
            END IF;
        END;

        RAISE NOTICE 'Created table "%" (managed changed to true)', NEW.table_name;
    ELSE
        -- Adoption: the table's key has to be the one id_type describes, and
        -- it has to be there already. A missing key column is refused rather
        -- than added by the loop further down, because adding a primary key
        -- to a table that has rows is not something to do as a side effect.
        PERFORM common.dd_check_id_column(NEW.table_name, NEW.id_column, NEW.id_type);
    END IF;

    PERFORM common.dd_install_id_triggers(NEW.table_name, NEW.id_column, NEW.id_type, NEW.type_prefix);

    -- ── Secure the table ─────────────────────────────────────────────────
    -- Unconditionally, whatever the table carried before. Becoming managed means
    -- the data dictionary owns the table, so it ends up configured the way a table
    -- created managed would be: row-level security on, the four policies from
    -- view_permission, edit_permission and select_rule, the table grant. There
    -- is no half-adopted state where an entity claims a permission model the
    -- table does not enforce.
    --
    -- What makes that safe is a refusal one step earlier, not caution here. A
    -- table whose protection is that the request role cannot write it - the two
    -- audit logs, registered as entities with managed = false - would be
    -- unlocked rather than adopted, because the INSERT and UPDATE policies and
    -- the grant beside them are exactly what it was protected from.
    -- 0200_audit_log.sql refuses the managed flip on those two entities outright,
    -- so they never arrive here; the reasoning is written out there. A table
    -- whose protection is that it has no permission model at all - an internal
    -- table, named with a leading "_" - is refused by reserve_table_namespace
    -- below, before it can be registered.
    --
    -- Access can widen. A table that carried policies of other names keeps them, and
    -- PostgreSQL ORs permissive policies together, so the permission model the
    -- entity declares is added to whatever was there. That is what adoption
    -- means, and it is why the flip is a decision rather than a setting.
    --
    -- The INSERT policy is dropped and recreated from the current
    -- edit_permission, whatever the table carried under its name. A policy of
    -- that name may be the data dictionary's own, left from an earlier managed
    -- period: while the entity was unmanaged, update_entity_policies did not
    -- run for it, so a change of edit_permission never reached that policy,
    -- and keeping it would keep INSERT on the permission of that time. A
    -- policy of that name made outside the data dictionary is replaced as well. SELECT, UPDATE and
    -- DELETE come from build_select_rule_policy, the one generator of those
    -- three, which drops and recreates them the same way: the select_rule when
    -- one is set, else view_permission, and for UPDATE and DELETE the edit
    -- permission as well. Calling it here rather than leaving it to the
    -- manage_select_rule_policy AFTER trigger is deliberate: two AFTER triggers
    -- on one table fire in name order, and the toggle must not depend on which
    -- runs first. The predicates use the (SELECT rbac.has_permission(...))
    -- InitPlan form, evaluated once per statement rather than once per row;
    -- 0940_test_policy_subselect_form.sql fails on the bare per-row form.
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', NEW.table_name);

    EXECUTE format('DROP POLICY IF EXISTS %I ON %I',
        NEW.table_name || '_insert_policy', NEW.table_name);
    EXECUTE format(
        'CREATE POLICY %I ON %I
            FOR INSERT TO semantius_user
            WITH CHECK ((SELECT rbac.has_permission(%L)))',
        NEW.table_name || '_insert_policy', NEW.table_name, NEW.edit_permission
    );
    PERFORM common.build_select_rule_policy(NEW.table_name);

    EXECUTE format(
        'GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO semantius_user',
        NEW.table_name
    );

    -- ── Insert core field records if they were never created ─────────────
    -- create_dd_table inserts these when managed=true on INSERT, but when
    -- an entity was created with managed=false those records do not exist.
    INSERT INTO fields (table_name, field_name, title, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, input_type_rule)
    SELECT NEW.table_name, NEW.id_column, 'Id', v_key.id_format, TRUE, 10, v_key.input_type, 'default', 'id', FALSE, '', '', v_key.input_type_rule
    WHERE NOT EXISTS (SELECT 1 FROM fields WHERE table_name = NEW.table_name AND field_name = NEW.id_column);

    INSERT INTO fields (table_name, field_name, title, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode)
    SELECT NEW.table_name, NEW.label_column, NEW.label_column_label, 'text', FALSE, 20, 'required', 'default', 'label', TRUE, '', ''
    WHERE NOT EXISTS (SELECT 1 FROM fields WHERE table_name = NEW.table_name AND field_name = NEW.label_column);

    -- The audit fields as create_dd_table (0160_dd_functions.sql) inserts them:
    -- the two dates with the column defaults, the two references with their
    -- description and relationship label.
    INSERT INTO fields (table_name, field_name, title, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode)
    SELECT NEW.table_name, v.field_name, v.title, 'date-time', FALSE, v.field_order, 'disabled', 'default', 'audit', FALSE, '', ''
      FROM (VALUES ('updated_at', 'Updated At', 999990), ('created_at', 'Created At', 999996))
           AS v(field_name, title, field_order)
     WHERE NOT EXISTS (SELECT 1 FROM fields f WHERE f.table_name = NEW.table_name AND f.field_name = v.field_name);

    INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
    SELECT NEW.table_name, v.field_name, v.title, v.description, 'reference', FALSE, v.field_order, 'disabled', 'default', 'audit', FALSE, 'users', 'restrict', v.relationship_label
      FROM (VALUES
        ('updated_by', 'Updated By', 'The user who last changed the record (set by the database)', 999994, 'last updated'),
        ('created_by', 'Created By', 'The user who created the record (set by the database)', 999998, 'created')
      ) AS v(field_name, title, description, field_order, relationship_label)
     WHERE NOT EXISTS (SELECT 1 FROM fields f WHERE f.table_name = NEW.table_name AND f.field_name = v.field_name);

    -- ── Add any missing columns for existing field records ───────────────
    FOR v_field IN
        SELECT * FROM fields WHERE table_name = NEW.table_name
    LOOP
        IF NOT EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name    = NEW.table_name
              AND column_name   = v_field.field_name
        ) THEN
            PERFORM common.apply_field_ddl(v_field);
            RAISE NOTICE 'Added missing column "%" to table "%" (managed changed to true)',
                v_field.field_name, NEW.table_name;
        ELSE
            -- A column the table already had: only what is missing gets added. A
            -- constraint already on the table is never dropped or changed, whoever wrote
            -- it, because PostgreSQL's automatic name for an inline CHECK on a column is
            -- the very name an enum's check uses here.
            IF v_field.format = 'enum'
               AND NOT common.dd_constraint_exists(NEW.table_name, format('%s_%s_check', NEW.table_name, v_field.field_name)) THEN
                PERFORM common.dd_replace_enum_check(v_field, NEW.table_name);
            END IF;
            -- The audit references get their foreign key and index whether the
            -- column was there before or was just created with the table:
            -- without the key, a user who wrote records could be deleted.
            -- dd_check_audit_fields has made sure the column is one.
            IF v_field.ctype = 'audit' AND v_field.format = 'reference' THEN
                PERFORM common.apply_field_ddl(v_field);
            END IF;
            IF v_skips ? v_field.field_name THEN
                RAISE WARNING 'Field %.% stays unenforced: %',
                    NEW.table_name, v_field.field_name, v_skips ->> v_field.field_name;
            ELSE
                PERFORM common.dd_add_required_check(v_field, NEW.table_name);
            END IF;
        END IF;
    END LOOP;

    -- The id column's sequence, granted here rather than beside the table grant
    -- above because on the path that adopts a table created directly in SQL the column may only have been added by
    -- the loop above, and pg_get_serial_sequence raises on a column that does
    -- not exist. A table whose key is not a serial has no sequence and needs no
    -- grant. The table grant is unconditional, so this one is too: the
    -- INSERT it completes has already been granted, and a serial key the request
    -- role cannot advance would refuse every insert it is allowed to make.
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name   = NEW.table_name
          AND column_name  = NEW.id_column
    ) THEN
        v_sequence_name := pg_get_serial_sequence(
            format('public.%I', NEW.table_name), NEW.id_column);
        IF v_sequence_name IS NOT NULL THEN
            EXECUTE format(
                'GRANT USAGE, SELECT ON SEQUENCE %s TO semantius_user',
                v_sequence_name
            );
        END IF;
    END IF;

    -- The audit triggers, on an adopted table as on a created one, once every
    -- audit column exists. An updated_at trigger already there is kept: the
    -- rollup builder may have given it arguments (0440_rollup.sql).
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t
                    WHERE t.tgrelid = pg_catalog.to_regclass(format('public.%I', NEW.table_name))
                      AND t.tgname = 'update_' || NEW.table_name || '_updated_at') THEN
        EXECUTE format(
            'CREATE TRIGGER %I
                BEFORE UPDATE ON %I
                FOR EACH ROW
                EXECUTE FUNCTION common.update_updated_at_column()',
            'update_' || NEW.table_name || '_updated_at', NEW.table_name
        );
    END IF;
    EXECUTE format(
        'CREATE OR REPLACE TRIGGER a_stamp_audit
            BEFORE INSERT OR UPDATE ON public.%I
            FOR EACH ROW
            EXECUTE FUNCTION common.stamp_audit_columns()',
        NEW.table_name
    );
    -- apply_field_ddl above added the audit foreign keys; an entity whose
    -- records go with their user keeps none (dd_sync_audit_fks).
    PERFORM common.dd_sync_audit_fks(NEW.table_name);

    -- The table and trigger that hold the bytes of the entity's file fields.
    PERFORM common.dd_sync_file_blobs(NEW.table_name);

    -- Update searchable flag in case any searchable fields exist
    UPDATE entities
    SET searchable = common.dd_entity_searchable(NEW.table_name)
    WHERE table_name = NEW.table_name;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.enable_dd_table IS
'AFTER UPDATE trigger on entities: when managed changes from FALSE to TRUE,
refuses a created_by or updated_by that is not the audit field (90298), creates
the physical table if it does not already exist, then secures it whatever it carried before - RLS enabled, the INSERT policy
dropped and recreated from edit_permission, the SELECT, UPDATE and DELETE policies built by
build_select_rule_policy() (the select_rule when one is set, else view_permission,
and for UPDATE and DELETE the edit permission as well), the request-role table and
sequence grants issued - then adds any columns that were defined as field records
while the table was unmanaged, the foreign keys of created_by and updated_by, and
the updated_at and a_stamp_audit triggers. An adopted table ends up configured as a table
created managed would be; a table that carried policies of other names keeps them
alongside, so access can widen, which is why 0200_audit_log.sql refuses the managed
flip outright for the two entities whose protection is that the request role cannot
write them. build_select_rule_policy() is called here rather than left to the
manage_select_rule_policy AFTER-trigger deliberately: two AFTER triggers on the same
table fire in name order, and the toggle must not depend on which runs first.';

-- Apply trigger AFTER UPDATE on entities (only when managed changes F→T)
CREATE OR REPLACE TRIGGER enable_table_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.managed = FALSE AND NEW.managed = TRUE)
    EXECUTE FUNCTION common.enable_dd_table();

COMMENT ON TRIGGER enable_table_trigger ON entities IS
'Creates the physical table and adds missing columns when managed changes from false to true.';

-- users.external_id is seeded unique_value in 0150_dd_bootstrap.once.sql, before the data dictionary triggers
-- exist, so the partial index they would build for it is built here.
CREATE UNIQUE INDEX IF NOT EXISTS users_external_id_unique ON users(external_id) WHERE external_id IS NOT NULL AND external_id != '';

-- =====================================================
-- REQUIRED CHECKS OF EXISTING FIELDS
-- =====================================================
-- A required check is created when a field is added or changed, so a field that was
-- already required never gets one that way, and the core tables' fields are seeded
-- before the triggers exist.
--
-- This is not a migration file because a migration file is one transaction in every
-- runner: its locks would pile up across all tables until it commits, and a live
-- database has no maintenance window to absorb that. Each call handles one table in
-- the caller's one transaction, and every runner calls it in a loop after the migration
-- files: runMigrations in packages/core/src/migrate.ts and the migrate() procedure
-- generated by packages/cli/commands/extension.ts.
--
-- It only adds what is missing, so it needs no ledger: a table skipped today because
-- it was busy, or a field skipped because its rows have missing values, is picked up
-- by a later migrate. All reads happen before the first statement that locks the
-- table. p_table is the table this call handled, to pass back as p_after, and NULL
-- when none are left.
CREATE OR REPLACE FUNCTION common.dd_install_missing_checks(p_after TEXT, OUT p_table TEXT, OUT p_skipped JSONB)
AS $$
DECLARE
    v_rel      TEXT;
    v_fields   fields[];
    v_field    fields;
    v_reason   TEXT;
    v_add      fields[] := ARRAY[]::fields[];
    v_defaults TEXT[]   := ARRAY[]::TEXT[];
    v_col      TEXT;
BEGIN
    p_skipped := '[]'::jsonb;

    SELECT e.table_name, common.dd_relation(e.table_name, e.id_type) INTO p_table, v_rel
      FROM entities e
     WHERE e.managed
       AND (p_after IS NULL OR e.table_name COLLATE "C" > p_after COLLATE "C")
     ORDER BY e.table_name COLLATE "C"
     LIMIT 1;

    IF p_table IS NULL OR pg_catalog.to_regclass(format('public.%I', v_rel)) IS NULL THEN
        RETURN;
    END IF;

    -- Read into an array before anything changes: this table may be fields itself, and
    -- PostgreSQL refuses ALTER TABLE while a loop in this session is still reading it.
    v_fields := ARRAY(
        SELECT f FROM fields f
          JOIN information_schema.columns c
            ON c.table_schema = 'public' AND c.table_name = v_rel AND c.column_name = f.field_name
         WHERE f.table_name = p_table AND f.input_type = 'required');

    FOREACH v_field IN ARRAY v_fields LOOP
        IF common.dd_required_test(v_field) IS NOT NULL
           AND NOT common.dd_constraint_exists(v_rel, format('%s_%s_assert', v_rel, v_field.field_name)) THEN
            v_reason := common.dd_required_skip_reason(v_field, v_rel);
            IF v_reason IS NULL THEN
                v_add := v_add || v_field;
            ELSE
                RAISE WARNING 'Field %.% stays unenforced: %', p_table, v_field.field_name, v_reason;
                p_skipped := p_skipped || jsonb_build_object('table', p_table, 'field', v_field.field_name, 'reason', v_reason);
            END IF;
        END IF;

        -- A required enum without an explicit default must refuse a write that leaves it
        -- out, so a column default other than '' is reset to ''. Adoption keeps the
        -- default a column already had, so an adopted table can bring one.
        IF v_field.format = 'enum'
           AND coalesce(trim(v_field.default_value), '') = ''
           AND EXISTS (SELECT 1
                         FROM pg_catalog.pg_attribute a
                         JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
                        WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', v_rel))
                          AND a.attname = v_field.field_name
                          AND pg_catalog.pg_get_expr(d.adbin, d.adrelid) <> '''''::text') THEN
            v_defaults := v_defaults || v_field.field_name;
        END IF;
    END LOOP;

    IF cardinality(v_add) = 0 AND cardinality(v_defaults) = 0 THEN
        RETURN;
    END IF;

    -- The default of an is_a or has_a view and write routine is a copy, so a changed one
    -- rebuilds the family. 90256 means an object someone else built depends on that view.
    BEGIN
        FOREACH v_field IN ARRAY v_add LOOP
            PERFORM common.dd_add_required_check(v_field, v_rel);
        END LOOP;
        FOREACH v_col IN ARRAY v_defaults LOOP
            EXECUTE format('ALTER TABLE %I ALTER COLUMN %I SET DEFAULT ''''', v_rel, v_col);
        END LOOP;
        IF cardinality(v_defaults) > 0 THEN
            PERFORM common.dd_refresh_family(ARRAY[p_table]);
        END IF;
    EXCEPTION
        WHEN lock_not_available OR SQLSTATE '90256' THEN
            RAISE WARNING 'Table % skipped until the next migrate: %', p_table, SQLERRM;
            p_skipped := p_skipped || jsonb_build_object('table', p_table, 'reason', SQLERRM);
    END;
END;
$$ LANGUAGE plpgsql SET lock_timeout = '2s' SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_install_missing_checks(TEXT) IS
'Adds the missing required checks of one table, the next managed entity after p_after, and resets the column default of its required enums without an explicit default. Reads first, locks for a moment, and skips what must wait, reporting it in p_skipped. Called in a loop by the migration runners, one transaction per table.';

REVOKE EXECUTE ON FUNCTION common.dd_install_missing_checks(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.apply_field_ddl(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.enable_dd_table() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_check_id_field(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_check_audit_fields(TEXT) FROM PUBLIC;

-- =====================================================
-- COMPOSED RECORD LABELS  (label_parent + _label / <fk>_label)
-- =====================================================
-- A record's composed label answers "which record is this?" by folding the entity's local label
-- with its parent chain. Labels are DERIVED AT READ TIME (never stored) as PostgREST computed
-- columns: a function whose single argument is the table's row type is exposed as a selectable
-- column of that table (e.g. select=id,_label). The functions are SECURITY INVOKER, so each parent
-- read inside them is gated by that parent's own RLS policy — a parent the caller cannot read
-- degrades to the local label, it never leaks (viewer-relative labels).
--
-- Two derived columns per entity:
--   _label          composed label of the row (root: local; relational: parent._label › local;
--                   junction: legA._label › legB._label … over its parent legs, of which a
--                   polymorph junction has one)
--   <fk>_label      for every reference/parent field: the referenced record's composed label
--
-- The fold uses concat_ws(sep, …) (skips NULL arms, so no dangling separator) over scalar
-- subqueries (NULL when the FK is null / deleted / hidden) and NULLIF(local,'') (empty local
-- contributes nothing) — this is the required degrade-to-local behavior.
--
-- Termination is a VALIDATION guarantee, not a runtime guard: self-referential spines are rejected
-- and the label_parent graph is kept acyclic (validate_label_parent), so the generated functions
-- can recurse plainly and always terminate.

-- Junction recognition: entity_type 'junction' or 'polymorph_junction' is authoritative; until an
-- entity is stamped, the fallback heuristic recognizes a pure pairing table — ≥2 parent legs and
-- every non-leg field is an id/label/audit column (recognized audit names + ctype='audit'). A
-- status/rating/note payload field disqualifies it (so an interview scorecard is NOT a junction).
-- The heuristic recognizes only the parent/parent kind, 'junction': a polymorph junction's second
-- leg is attached_to, not a parent field, and the data dictionary stamps it when it creates one.
CREATE OR REPLACE FUNCTION common.dd_is_junction(p_table_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM entities WHERE table_name = p_table_name) THEN FALSE
    WHEN (SELECT entity_type FROM entities WHERE table_name = p_table_name) IN ('junction', 'polymorph_junction') THEN TRUE
    ELSE COALESCE((
      SELECT count(*) FILTER (WHERE f.format = 'parent') >= 2
         AND count(*) FILTER (WHERE NOT (
                  f.format = 'parent'
               OR f.field_name = e.id_column
               OR f.field_name = e.label_column
               OR COALESCE(f.ctype, '') = 'audit'
               OR f.field_name IN ('created_at','updated_at','created_by','updated_by',
                                   'assigned_at','assigned_by','granted_at','granted_by')
             )) = 0
      FROM fields f
      CROSS JOIN entities e
      WHERE f.table_name = p_table_name AND e.table_name = p_table_name
    ), FALSE)
  END
$$;

COMMENT ON FUNCTION common.dd_is_junction(TEXT) IS
'TRUE when an entity is a pure M:N junction/pairing table: entity_type ''junction'' or ''polymorph_junction'' is authoritative, otherwise a heuristic requiring ≥2 parent legs and no payload fields (only id/label/audit columns besides the legs), which recognizes only the parent/parent kind, ''junction''.';

-- The committed identity-spine parent of an entity (reference_table of its label_parent field),
-- or '' when it has no spine. Used by validate_label_parent() to walk the chain for cycles.
CREATE OR REPLACE FUNCTION common.dd_spine_parent(p_table_name TEXT)
RETURNS TEXT
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE((
    SELECT common.dd_reference_target(f.reference_table)
    FROM entities e
    JOIN fields f ON f.table_name = e.table_name AND f.field_name = NULLIF(e.label_parent, '')
    WHERE e.table_name = p_table_name
  ), '')
$$;

COMMENT ON FUNCTION common.dd_spine_parent(TEXT) IS
'Returns the identity-spine parent of an entity (the entity in the reference_table of its label_parent field), or '''' when it has no spine. Used by validate_label_parent to walk the chain for cycles.';

-- The body of <type>_links (rebuild_entity_function_columns): the rows of the
-- root's link table for one record of an is_a type, which has the key of its
-- root at every level. NULL for every other entity, and while the root has no
-- link table.
CREATE OR REPLACE FUNCTION common.dd_type_links_sql(p_table_name TEXT)
RETURNS TEXT
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
    SELECT format('SELECT l.* FROM public.%I l WHERE l.%I = ($1).%I', l.table_name, a.table_name || '_id', e.id_column)
      FROM entities e
     CROSS JOIN LATERAL common.dd_ancestors(e.table_name) a
      JOIN entities l ON l.link_of = a.table_name
     WHERE e.table_name = p_table_name
       AND e.id_type = 'is_a'
       AND a.depth = 0
       AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute c
                    WHERE c.attrelid = pg_catalog.to_regclass(format('public.%I', l.table_name))
                      AND c.attname = a.table_name || '_id' AND c.attnum > 0 AND NOT c.attisdropped)
$$;

COMMENT ON FUNCTION common.dd_type_links_sql(TEXT) IS
'The SQL body of the relationship function <type>_links of an is_a type of an attachable entity, over the link table of its root. NULL for any other entity, or while that table does not exist.';

REVOKE EXECUTE ON FUNCTION common.dd_type_links_sql(TEXT) FROM PUBLIC;

-- (Re)generate the label and url function columns of one entity - _label, every <fk>_label,
-- attached_to_label and every <f>_url - from current metadata + physical columns. The filter
-- functions are the entity's other function columns; rebuild_entity_filter_functions below
-- generates those.
-- Defensive: only references columns/tables that physically exist, so it produces valid SQL for any
-- entity shape (core meta-tables, composite-PK junctions, dangling references). check_function_bodies
-- is disabled around the CREATEs so order-independent / mutually-referential generation never fails;
-- the bodies are validated at first call instead.
CREATE OR REPLACE FUNCTION common.rebuild_entity_function_columns(p_table_name TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $fn$
DECLARE
    v_label_col   TEXT;
    v_spine       TEXT;
    v_rowtype     TEXT;
    v_local       TEXT;
    v_body        TEXT;
    v_is_junction BOOLEAN;
    v_saved       TEXT;
    v_legs        TEXT[];
    v_parent_id   TEXT;
    v_spine_ref   TEXT;
    v_spine_fmt   TEXT;
    v_sql         TEXT;
    v_base        TEXT;
    v_id_col      TEXT;
    v_attachable  TEXT;
    v_marked      BOOLEAN;
    r             RECORD;
BEGIN
    -- Skip when the entity metadata or the physical table is absent, which is
    -- what a drop or a cascade leaves behind mid-statement. Being unmanaged is
    -- not a reason to skip: an unmanaged entity with a table gets its label
    -- companions like any other.
    IF NOT EXISTS (SELECT 1 FROM entities WHERE table_name = p_table_name) THEN
        RETURN;
    END IF;
    v_rowtype := format('public.%I', p_table_name);
    IF to_regclass(v_rowtype) IS NULL THEN
        RETURN;
    END IF;

    SELECT label_column, NULLIF(label_parent, ''), id_refentity, id_column
      INTO v_label_col, v_spine, v_base, v_id_col
      FROM entities WHERE table_name = p_table_name;

    v_saved := current_setting('check_function_bodies');
    PERFORM set_config('check_function_bodies', 'off', true);

    -- Kept out of the DDL audit (dd_generated_ddl_begin, 0160_dd_functions.sql).
    v_marked := common.dd_generated_ddl_begin();

    -- Drop every label and <f>_url function currently bound to this row type (clears stale
    -- companions after a field rename / drop / format change before recreating the live set).
    -- A name ending in _label, _url or _links is not enough to tell one, since a function written by
    -- hand can carry it too. What this function generated says so at the top of its body
    -- (dd_generated_body). Filter functions carry
    -- the marker of rebuild_entity_filter_functions, and are dropped by name where a filter
    -- field is renamed or deleted (dd_function_columns_sync_field).
    FOR r IN
        SELECT p.oid::regprocedure AS sig
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND (p.proname = '_label' OR p.proname LIKE '%\_label' OR p.proname LIKE '%\_url' OR p.proname LIKE '%\_links')
          AND p.pronargs = 1
          AND p.proargtypes[0] = to_regtype(v_rowtype)::oid
          AND p.prosrc LIKE '%-- Generated by rebuild_entity_function_columns%'
    LOOP
        -- Build the statement first, then EXECUTE the variable: the plpgsql_check
        -- profiler re-evaluates an EXECUTE's string expression after the statement
        -- ran, and re-rendering r.sig after the DROP would yield a bare OID.
        v_sql := 'DROP FUNCTION IF EXISTS ' || r.sig;
        EXECUTE v_sql;
    END LOOP;

    -- Local term: own label value with '' folded to NULL (so it contributes nothing).
    IF v_label_col IS NOT NULL AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = p_table_name AND column_name = v_label_col
    ) THEN
        v_local := format('NULLIF((($1).%I)::text, %L)', v_label_col, '');
    ELSE
        v_local := 'NULL::text';
    END IF;

    v_is_junction := common.dd_is_junction(p_table_name);

    IF v_base IS NOT NULL THEN
        -- An is_a or has_a entity (the row type is its view): a record is the
        -- record of its base, so its composed label is the base's, which in
        -- turn is its root's.
        IF to_regclass(format('public.%I', v_base)) IS NOT NULL THEN
            v_body := format(
                'SELECT (SELECT public._label(p) FROM public.%I p WHERE p.%I = ($1).%I)',
                v_base, v_id_col, v_id_col);
        ELSE
            v_body := format('SELECT %s', v_local);
        END IF;

    ELSIF v_is_junction THEN
        -- Junction: combine the parent legs (field order); no local term.
        v_legs := ARRAY[]::TEXT[];
        FOR r IN
            SELECT f.field_name, common.dd_reference_target(f.reference_table) AS reference_table
            FROM fields f
            WHERE f.table_name = p_table_name
              AND f.format = 'parent'
              AND f.reference_table <> ''
              AND common.dd_reference_target(f.reference_table) <> p_table_name
            ORDER BY f.field_order
        LOOP
            SELECT id_column INTO v_parent_id FROM entities WHERE table_name = r.reference_table;
            CONTINUE WHEN v_parent_id IS NULL;
            CONTINUE WHEN to_regclass(format('public.%I', r.reference_table)) IS NULL;
            CONTINUE WHEN NOT EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema='public' AND table_name=p_table_name AND column_name=r.field_name);
            v_legs := array_append(v_legs, format(
                '(SELECT public._label(p) FROM public.%I p WHERE p.%I = ($1).%I)',
                r.reference_table, v_parent_id, r.field_name));
        END LOOP;

        IF array_length(v_legs, 1) >= 1 THEN
            v_body := format('SELECT NULLIF(concat_ws(%L, %s), %L)',
                             ' › ', array_to_string(v_legs, ', '), '');
        ELSE
            v_body := format('SELECT %s', v_local);
        END IF;

    ELSIF v_spine IS NOT NULL THEN
        -- Relational: parent._label › local, degrading to local when the spine does not resolve.
        SELECT format, common.dd_reference_target(reference_table) INTO v_spine_fmt, v_spine_ref
          FROM fields WHERE table_name = p_table_name AND field_name = v_spine;
        IF common.dd_is_fk_format(v_spine_fmt)
           AND COALESCE(v_spine_ref, '') <> ''
           AND v_spine_ref <> p_table_name
           AND to_regclass(format('public.%I', v_spine_ref)) IS NOT NULL
           AND EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema='public' AND table_name=p_table_name AND column_name=v_spine)
        THEN
            SELECT id_column INTO v_parent_id FROM entities WHERE table_name = v_spine_ref;
            v_body := format(
                'SELECT NULLIF(concat_ws(%L, (SELECT public._label(p) FROM public.%I p WHERE p.%I = ($1).%I), %s), %L)',
                ' › ', v_spine_ref, v_parent_id, v_spine, v_local, '');
        ELSE
            v_body := format('SELECT %s', v_local);
        END IF;

    ELSE
        -- Root / self-identifying: composed label is the local label.
        v_body := format('SELECT %s', v_local);
    END IF;

    -- The dollar tag is derived from the body (dd_dollar_quote), as for every
    -- generated function, so nothing spliced into the body can end it.
    EXECUTE format(
        'CREATE OR REPLACE FUNCTION public._label(%s) RETURNS text '
        'LANGUAGE sql STABLE SET search_path = public, pg_temp AS %s',
        v_rowtype, common.dd_generated_body('rebuild_entity_function_columns', ' ' || v_body || ' '));
    -- Computed-label functions are SECURITY INVOKER (default): keep them off PUBLIC but executable
    -- by the request role so they work as PostgREST computed columns and in nested _label calls.
    EXECUTE format('REVOKE EXECUTE ON FUNCTION public._label(%s) FROM PUBLIC', v_rowtype);
    EXECUTE format('GRANT EXECUTE ON FUNCTION public._label(%s) TO semantius_user', v_rowtype);
    EXECUTE format(
        'COMMENT ON FUNCTION public._label(%s) IS %L',
        v_rowtype,
        format('Composed record label for entity "%s" (PostgREST computed column).', p_table_name));

    -- <fk>_label companion for every reference/parent/multi-reference field (referenced record's composed label).
    -- For an is_a or has_a entity these are the reference fields of the whole
    -- record, inherited ones included, since its view shows them all.
    FOR r IN
        SELECT f.field_name, common.dd_reference_target(f.reference_table) AS reference_table
        FROM common.dd_family_fields(p_table_name) WITH ORDINALITY AS f
        WHERE common.dd_is_fk_format(f.format) AND f.reference_table <> ''
        ORDER BY f.ordinality
    LOOP
        SELECT id_column INTO v_parent_id FROM entities WHERE table_name = r.reference_table;
        CONTINUE WHEN v_parent_id IS NULL;
        CONTINUE WHEN to_regclass(format('public.%I', r.reference_table)) IS NULL;
        CONTINUE WHEN NOT EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema='public' AND table_name=p_table_name AND column_name=r.field_name);
        CONTINUE WHEN NOT EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema='public' AND table_name=r.reference_table AND column_name=v_parent_id);
        -- Collision-aware: if a REAL column already owns the <fk>_label name (e.g. a denormalized
        -- display column), it wins — skip the companion so the column is never shadowed by a function.
        CONTINUE WHEN EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema='public' AND table_name=p_table_name AND column_name = r.field_name || '_label');
        EXECUTE format(
            'CREATE OR REPLACE FUNCTION public.%I(%s) RETURNS text '
            'LANGUAGE sql STABLE SET search_path = public, pg_temp AS %s',
            r.field_name || '_label', v_rowtype,
            common.dd_generated_body('rebuild_entity_function_columns', format(' SELECT public._label(p) FROM public.%I p WHERE p.%I = ($1).%I ',
                                   r.reference_table, v_parent_id, r.field_name)));
        EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%I(%s) FROM PUBLIC', r.field_name || '_label', v_rowtype);
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.%I(%s) TO semantius_user', r.field_name || '_label', v_rowtype);
        EXECUTE format(
            'COMMENT ON FUNCTION public.%I(%s) IS %L',
            r.field_name || '_label', v_rowtype,
            format('Composed label of the "%s" record referenced by %s.%s (PostgREST computed column).', r.reference_table, p_table_name, r.field_name));
    END LOOP;

    -- attached_to_label for the target of an attachable record or a link
    -- row: the composed label of the record its reference names, dispatched
    -- on the table name to the targets the attachable entity lists
    -- (dd_attach_case_sql, 0160_dd_functions.sql). As the caller, so a target
    -- the caller cannot see shows no label. A real column of that name wins,
    -- as for <fk>_label.
    SELECT coalesce(e.link_of, e.table_name) INTO v_attachable FROM entities e WHERE e.table_name = p_table_name;
    IF EXISTS (SELECT 1 FROM fields f
                WHERE f.table_name = p_table_name AND f.field_name = 'attached_to' AND f.ctype = 'attached_to')
       AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = p_table_name AND column_name = 'attached_to')
       AND NOT EXISTS (SELECT 1 FROM information_schema.columns
                        WHERE table_schema = 'public' AND table_name = p_table_name AND column_name = 'attached_to_label') THEN
        EXECUTE format(
            'CREATE OR REPLACE FUNCTION public.attached_to_label(%s) RETURNS text '
            'LANGUAGE sql STABLE SET search_path = public, pg_temp AS %s',
            v_rowtype, common.dd_generated_body('rebuild_entity_function_columns', ' SELECT ' || common.dd_attach_case_sql(v_attachable, '($1).attached_to', 'label') || ' '));
        EXECUTE format('REVOKE EXECUTE ON FUNCTION public.attached_to_label(%s) FROM PUBLIC', v_rowtype);
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.attached_to_label(%s) TO semantius_user', v_rowtype);
        EXECUTE format(
            'COMMENT ON FUNCTION public.attached_to_label(%s) IS %L',
            v_rowtype,
            format('Composed label of the record %s.attached_to names (PostgREST computed column), for a caller who sees it.', p_table_name));
    END IF;

    -- <type>_links for an is_a type of an attachable entity: the link rows of
    -- its record, which PostgREST serves as a relationship, so a client embeds
    -- <entity>_links the same way for a type as for its root. It needs one: the
    -- links of a family are in the root's link table, whose foreign key names
    -- the root, and PostgREST derives no relationship from it to the view of a
    -- type. No table can have the name (links_name_is_link). Whether the type
    -- is switched on does not matter, the links it has stay readable. Looked up
    -- as a table, not as an entities row, because a module delete can rebuild a
    -- type when the link table is gone already.
    -- Without SET, so PostgreSQL merges it into the query: called once per
    -- record it was 60 times slower. Like a filter function it is SECURITY
    -- INVOKER and names everything with its schema, so the caller's search_path
    -- changes nothing but the caller's own query, and the link table's row-level
    -- security applies. 0910_test_no_unsafe_functions.sql allows exactly this
    -- body (dd_type_links_sql).
    v_sql := common.dd_type_links_sql(p_table_name);
    IF v_sql IS NOT NULL THEN
        EXECUTE format('CREATE OR REPLACE FUNCTION public.%I(%s) RETURNS SETOF public.%I LANGUAGE sql STABLE AS %s',
            p_table_name || '_links', v_rowtype,
            (SELECT l.table_name FROM entities l JOIN common.dd_ancestors(p_table_name) a ON a.depth = 0 AND l.link_of = a.table_name),
            common.dd_generated_body('rebuild_entity_function_columns', v_sql));
        EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%I(%s) FROM PUBLIC', p_table_name || '_links', v_rowtype);
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.%I(%s) TO semantius_user', p_table_name || '_links', v_rowtype);
        EXECUTE format('COMMENT ON FUNCTION public.%I(%s) IS %L', p_table_name || '_links', v_rowtype,
            format('The link rows of a %s record, from the link entity of its base (PostgREST relationship), those the caller sees.', p_table_name));
    END IF;

    -- <f>_url for every file field of the record, inherited ones included: a
    -- signed download URL of the file (common.file_sign, 0470). The body names
    -- this entity, not the one that owns the field: file_sign finds the owner
    -- in the family, so the rename of a base does not leave a stale name here,
    -- and this entity's own rename rebuilds the function. Unlike the label functions it is SECURITY DEFINER, because no request
    -- role may execute common.file_sign; file_sign checks that the caller may
    -- read the record now, so a row a caller builds for a record it cannot see
    -- gets NULL. The expiry is the next 10-minute mark plus 5 minutes: every
    -- select within one 10-minute window returns the same URL, so a browser
    -- serves an <img> from its cache, and a leaked URL is valid for at most 15
    -- minutes. A real column of that name wins, as for <fk>_label.
    FOR r IN
        SELECT f.field_name
        FROM common.dd_family_fields(p_table_name) WITH ORDINALITY AS f
        WHERE f.format = 'file'
        ORDER BY f.ordinality
    LOOP
        CONTINUE WHEN NOT EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema='public' AND table_name=p_table_name AND column_name=r.field_name);
        CONTINUE WHEN EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema='public' AND table_name=p_table_name AND column_name = r.field_name || '_url');
        EXECUTE format(
            'CREATE OR REPLACE FUNCTION public.%I(%s) RETURNS text '
            'LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS %s',
            r.field_name || '_url', v_rowtype,
            common.dd_generated_body('rebuild_entity_function_columns', format(
                ' BEGIN PERFORM rbac.uid(); '
                'RETURN common.file_sign(%L, (($1).%I)::text, %L, '
                '(ceil(extract(epoch FROM now()) / 600) * 600 + 300)::bigint); END ',
                p_table_name, v_id_col, r.field_name)));
        EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%I(%s) FROM PUBLIC', r.field_name || '_url', v_rowtype);
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.%I(%s) TO semantius_user', r.field_name || '_url', v_rowtype);
        EXECUTE format(
            'COMMENT ON FUNCTION public.%I(%s) IS %L',
            r.field_name || '_url', v_rowtype,
            format('Signed download URL of the file in %s.%s (PostgREST computed column), for a caller who may read the record.', p_table_name, r.field_name));
    END LOOP;

    PERFORM set_config('check_function_bodies', v_saved, true);
    PERFORM common.dd_generated_ddl_end(v_marked);
END;
$fn$;

COMMENT ON FUNCTION common.rebuild_entity_function_columns(TEXT) IS
'Regenerates the label and url function columns of one entity, functions PostgREST serves as its
computed columns: _label, <fk>_label, attached_to_label and <f>_url, and the relationship <type>_links
of an is_a type of an attachable entity, from current metadata + physical
columns (rebuild_entity_filter_functions generates the filter functions). SECURITY DEFINER (creates
functions) but the generated label functions are SECURITY INVOKER so composed labels respect each
caller''s row-level read permissions. The exception is <f>_url, a signed download URL per file field:
SECURITY DEFINER, because it calls common.file_sign, which checks the caller''s right to read the
record itself. For an is_a or has_a entity they are functions of its view: _label is its base''s
composed label, and every reference and file field of the record gets its <fk>_label or <f>_url.
The family refresh calls it for those.';

-- The body of the filter function of field p_field_name, declared on entity
-- p_field_table, on the row of entity p_table_name (the same entity, or one
-- below it that inherits the field): its rule compiled over p_table_name's
-- relation, the function's unnamed row parameter ($1), and never NULL. rebuild_entity_filter_functions writes
-- it under its marker, and 0910_test_no_unsafe_functions.sql compiles it again
-- to tell a generated filter function from any other function of that shape.
CREATE OR REPLACE FUNCTION common.dd_filter_function_sql(p_table_name TEXT, p_field_table TEXT, p_field_name TEXT, p_rule JSONB)
RETURNS TEXT
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $fn$
    SELECT format('SELECT %s',
                  common.jsonlogic_to_sql_condition(p_rule, p_table_name, '($1)',
                      jsonb_build_object('kind', 'filter', 'table', p_field_table, 'field_name', p_field_name)))
$fn$;

COMMENT ON FUNCTION common.dd_filter_function_sql(TEXT, TEXT, TEXT, JSONB) IS
'The SQL body of a filter function: SELECT <rule compiled over the entity''s relation, the unnamed row parameter ($1)>, two-valued (jsonlogic_to_sql_condition in a filter field). Raises 90927 for a rule the compiler refuses.';

REVOKE EXECUTE ON FUNCTION common.dd_filter_function_sql(TEXT, TEXT, TEXT, JSONB) FROM PUBLIC;

-- The filter functions of one entity: <f> for every filter field of its record,
-- inherited ones included, whether the record matches the field's filter
-- definition, compiled to SQL by jsonlogic_to_sql_condition
-- (0055_jsonlogic_to_sql.sql) over the entity's relation, which for an is_a or
-- has_a entity is its view.
--
-- Called at the end of every statement on fields (apply_field_searchable_change,
-- 0160_dd_functions.sql), for the entities below an is_a root by the family
-- refresh once their views are built again, and after a change of the entity
-- itself (dd_function_columns_sync_entity): a rule reads columns other
-- rows of the same statement may add, and AFTER STATEMENT triggers run after
-- every AFTER ROW trigger, so every one of them exists by then. A row-level
-- trigger would see the filter row of a multi-row INSERT before the row that
-- adds the column it reads had its own triggers run.
--
-- The body is one SELECT, without SET. A function with a SET clause or
-- SECURITY DEFINER is never inlined; this one is, so WHERE <f>(t) becomes the
-- predicate itself instead of a call per row. It is SECURITY INVOKER and reads
-- nothing but its argument and, for $user_id and $role_ids, the caller's own
-- context through rbac.caller_id() and rbac.caller_role_ids(), which are
-- inlined as well. So the caller's search_path, with which its names are
-- resolved, changes only the caller's own query; the compiler writes every
-- function and type it names with its schema all the same.
--
-- The body is a string, not SQL-standard (RETURN): from PostgreSQL 18.7 on
-- (CVE-2026-6460) a function with an SQL-standard body over a table's row type
-- blocks ADD COLUMN with a default, the search_vector rebuild and every ALTER
-- COLUMN TYPE of that table. A string body records no dependency on the
-- columns it reads; the rule is compiled again at the end of every statement
-- on the entity's fields, so a deleted column it reads fails that compile
-- (90925) and a renamed one is rewritten in the rule.
--
-- The value is a boolean, never NULL, as the interpreter's jl_truthy reads a
-- null; the compiler makes the condition two-valued with IS TRUE where it can
-- be NULL, and not with a COALESCE around it, which PostgreSQL counts as
-- possibly leaky: under row-level security it would hide every condition of
-- the rule from an index (jsonlogic_to_sql_condition_filter,
-- 0055_jsonlogic_to_sql.sql). check_function_bodies is on for the CREATE, so a
-- rule the relation cannot answer fails here, as 90925, and not when it is
-- first read.
--
-- A filter function is named after its field, so this cannot tell an old one
-- from a function of somebody else; the one of a renamed or deleted filter
-- field is dropped by name (dd_drop_filter_function).
CREATE OR REPLACE FUNCTION common.rebuild_entity_filter_functions(p_table_name TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET check_function_bodies = on
AS $fn$
DECLARE
    v_rowtype TEXT := format('public.%I', p_table_name);
    v_sql     TEXT;
    v_hint    TEXT;
    v_marked  BOOLEAN;
    r         RECORD;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM entities WHERE table_name = p_table_name)
       OR to_regclass(v_rowtype) IS NULL
       OR NOT EXISTS (SELECT 1 FROM common.dd_family_fields(p_table_name) f WHERE f.format = 'filter') THEN
        RETURN;
    END IF;

    v_marked := common.dd_generated_ddl_begin();

    FOR r IN
        SELECT f.table_name, f.field_name, f.title, f.description, f.filter
        FROM common.dd_family_fields(p_table_name) WITH ORDINALITY AS f
        WHERE f.format = 'filter'
        ORDER BY f.ordinality
    LOOP
        BEGIN
            v_sql := common.dd_filter_function_sql(p_table_name, r.table_name, r.field_name, r.filter -> 'filter');
            EXECUTE format(
                'CREATE OR REPLACE FUNCTION public.%I(%s) RETURNS boolean LANGUAGE sql STABLE AS %s',
                r.field_name, v_rowtype, common.dd_generated_body('rebuild_entity_filter_functions', v_sql));
        -- What a definition can make fail: the compiler's 90927, and the
        -- errors of parsing the body (class 42: a column, a type or an operator
        -- the relation does not have; class 22: a literal). A lock timeout, a
        -- deadlock or a serialization failure keeps its own SQLSTATE, so a
        -- caller can still retry.
        EXCEPTION WHEN SQLSTATE '90927' OR syntax_error_or_access_rule_violation OR data_exception THEN
            GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT;
            RAISE EXCEPTION 'Filter ${field_name} on ${table} has an invalid definition: ${problem}'
                USING ERRCODE = '90925',
                      HINT = jsonb_build_object('table', r.table_name, 'field_name', r.field_name,
                                                'problem', CASE WHEN SQLSTATE = '90927'
                                                                THEN v_hint::jsonb ->> 'problem'
                                                                ELSE SQLERRM END)::text;
        END;
        EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%I(%s) FROM PUBLIC', r.field_name, v_rowtype);
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.%I(%s) TO semantius_user', r.field_name, v_rowtype);
        -- The field's description is what PostgREST and its clients read about
        -- the filter, synonyms and all; its title stands in when it is empty,
        -- as every function carries a comment.
        EXECUTE format('COMMENT ON FUNCTION public.%I(%s) IS %L', r.field_name, v_rowtype,
                       coalesce(nullif(r.description, ''), r.title));
    END LOOP;

    PERFORM common.dd_generated_ddl_end(v_marked);
END;
$fn$;

COMMENT ON FUNCTION common.rebuild_entity_filter_functions(TEXT) IS
'Regenerates the filter functions of one entity, one per filter field of its record: <field>(<entity>) RETURNS boolean, an SQL function compiled from the field''s filter definition, which PostgreSQL inlines into the query that filters by it and PostgREST serves as a computed column. Raises 90925 for a rule it cannot compile. Called at the end of every statement on fields and by the family refresh.';

REVOKE EXECUTE ON FUNCTION common.rebuild_entity_filter_functions(TEXT) FROM PUBLIC;

-- Drops the filter function <p_field>(<entity>) of the entity and of every
-- entity below it, whose views inherit the field, when the field is renamed or
-- deleted (dd_function_columns_sync_field).
CREATE OR REPLACE FUNCTION common.dd_drop_filter_function(p_table_name TEXT, p_field TEXT)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $fn$
DECLARE
    v_marked BOOLEAN := common.dd_generated_ddl_begin();
    v_entity TEXT;
BEGIN
    FOR v_entity IN
        SELECT p_table_name
        UNION ALL
        SELECT d.table_name FROM common.dd_descendants(p_table_name) d
    LOOP
        CONTINUE WHEN pg_catalog.to_regtype(format('public.%I', v_entity)) IS NULL;
        EXECUTE format('DROP FUNCTION IF EXISTS public.%I(public.%I)', p_field, v_entity);
    END LOOP;
    PERFORM common.dd_generated_ddl_end(v_marked);
END;
$fn$;

COMMENT ON FUNCTION common.dd_drop_filter_function(TEXT, TEXT) IS
'Drops the filter function of field p_field on the entity and on every entity below it, kept out of the DDL audit.';

REVOKE EXECUTE ON FUNCTION common.dd_drop_filter_function(TEXT, TEXT) FROM PUBLIC;

-- =====================================================
-- MULTI-REFERENCE FIELDS
-- =====================================================
-- A field <f> of format multi-reference on entity <t> holds several keys of
-- its target entity. The junction it names is the only place they are stored
-- (dd_multi_reference_resolve, 0140_dd_schema.sql): a record delete on either
-- side is handled by the foreign keys of the junction's parent fields, and
-- nothing else is written, so nothing can drift. The data dictionary
-- generates, for <t>:
--   * the read function public.<f>_get(public.<t>) RETURNS <key>[], the
--     junction's values of the record, sorted, read as the caller, so the
--     junction's row-level security applies; PostgREST serves it as a
--     computed column;
--   * the write column <f>_set <key>[], nullable and without a fields row, as
--     search_vector has none. PostgREST cannot write a computed column, and a
--     column of the read function's name would shadow the function, so a write
--     goes to this column instead. It is NULL in storage, and NULL means "not
--     sent": a client that saves a whole row back sends NULL and changes
--     nothing, where {} would empty the junction;
--   * the function common.multi_reference_write_<t> and its four triggers,
--     which turn a value written to <f>_set into a diff of the junction in the
--     same statement, as the caller;
--   * on the junction, a unique index on the pair of fields, which the write
--     needs for its ON CONFLICT, unless one exists.

-- The name of the write function of an entity's multi-references. It always
-- fits an identifier: the prefix has 22 bytes, and reserve_table_namespace
-- keeps the table name of a managed entity, which every owner is, to 41
-- (90273), on insert, on a rename and on the flip to managed.
CREATE OR REPLACE FUNCTION common.dd_multi_reference_write_name(p_table_name TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $fn$ SELECT 'multi_reference_write_' || p_table_name $fn$;

COMMENT ON FUNCTION common.dd_multi_reference_write_name(TEXT) IS
'Name of the write function common.multi_reference_write_<entity> of an entity''s multi-reference fields.';

REVOKE EXECUTE ON FUNCTION common.dd_multi_reference_write_name(TEXT) FROM PUBLIC;

-- The three write triggers of an entity's multi-references: the name, the
-- tgtype pg_trigger records (row or statement, BEFORE or AFTER, on INSERT and
-- UPDATE), and the clause the trigger is created with, the write columns and
-- the table still to fill in. The rebuild creates them from this list, and
-- every place that finds or drops them reads it.
CREATE OR REPLACE FUNCTION common.dd_multi_reference_triggers()
RETURNS TABLE (name TEXT, tgtype SMALLINT, timing TEXT)
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $fn$
    VALUES ('zzzz_multi_reference_guard'::text, 22::smallint, 'BEFORE INSERT OR UPDATE OF %s ON public.%I FOR EACH STATEMENT'::text),
           ('zzzz_multi_reference_set'::text,   23::smallint, 'BEFORE INSERT OR UPDATE OF %s ON public.%I FOR EACH ROW'::text),
           ('zzzz_multi_reference_apply'::text, 21::smallint, 'AFTER INSERT OR UPDATE OF %s ON public.%I FOR EACH ROW'::text),
           ('zzzz_multi_reference_check'::text, 20::smallint, 'AFTER INSERT OR UPDATE OF %s ON public.%I FOR EACH STATEMENT'::text)
$fn$;

COMMENT ON FUNCTION common.dd_multi_reference_triggers() IS
'The write triggers of an entity''s multi-reference fields: name, pg_trigger.tgtype, and the clause they are created with.';

REVOKE EXECUTE ON FUNCTION common.dd_multi_reference_triggers() FROM PUBLIC;

-- The write columns <field>_set of an entity's multi-references. They have no
-- fields row, so a reader of all of a table's columns that must leave them out
-- (build_schema_for_table, ensure_entities) finds them here.
CREATE OR REPLACE FUNCTION common.dd_multi_reference_write_columns(p_table_name TEXT)
RETURNS TEXT[]
LANGUAGE sql STABLE SET search_path = public, pg_temp
AS $fn$
    SELECT coalesce(array_agg(f.field_name || '_set' ORDER BY f.field_name), ARRAY[]::TEXT[])
      FROM fields f
     WHERE f.table_name = p_table_name AND f.format = 'multi-reference'
$fn$;

COMMENT ON FUNCTION common.dd_multi_reference_write_columns(TEXT) IS
'The write columns <field>_set of the multi-reference fields of an entity, which have no fields row.';

REVOKE EXECUTE ON FUNCTION common.dd_multi_reference_write_columns(TEXT) FROM PUBLIC;

-- Why an entity cannot own a multi-reference, NULL when it can. The owner is a
-- plain entity: managed, not an is_a or has_a entity, and with none below it.
-- The write column and the triggers belong to one table and the read function
-- to one row type, which the view of a subtype would inherit without them, and
-- the resolution takes "an entity other than the owner" to mean the owner's own
-- table. The field's validator asks when the field is written, the rebuild
-- whenever the entity changes or one is created below it.
CREATE OR REPLACE FUNCTION common.dd_multi_reference_owner_problem(p_table_name TEXT)
RETURNS TEXT
LANGUAGE sql STABLE SET search_path = public, pg_temp
AS $fn$
    SELECT CASE WHEN EXISTS (SELECT 1 FROM entities e
                              WHERE e.table_name = p_table_name
                                AND e.managed
                                AND e.id_type NOT IN ('is_a', 'has_a'))
                     AND NOT EXISTS (SELECT 1 FROM entities d WHERE d.id_refentity = p_table_name)
                THEN NULL
                ELSE 'its entity is not a plain entity: a managed entity that is not an is_a or has_a entity and has none below it'
           END
$fn$;

COMMENT ON FUNCTION common.dd_multi_reference_owner_problem(TEXT) IS
'Why an entity cannot own a multi-reference field (it is not managed, is an is_a or has_a entity, or has one below it), NULL when it can.';

REVOKE EXECUTE ON FUNCTION common.dd_multi_reference_owner_problem(TEXT) FROM PUBLIC;

-- Drops what is named after a multi-reference field <p_field> of entity
-- <p_table_name> when the field is renamed (p_new_name) or deleted (NULL):
-- the write triggers of the entity, the read function and, for a delete, the
-- write column; a rename renames the column. Called row by row from
-- dd_function_columns_sync_field with the old row, because a rebuild at the end
-- of the statement cannot pair a renamed field with its old name. The
-- triggers go first, since a column cannot be dropped while an UPDATE OF
-- trigger names it, and they read the column by its old name; the rebuild at
-- the end of the statement generates them again for the fields that remain.
CREATE OR REPLACE FUNCTION common.dd_drop_multi_reference(p_table_name TEXT, p_field TEXT, p_new_name TEXT)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $fn$
DECLARE
    v_rel    REGCLASS := pg_catalog.to_regclass(format('public.%I', p_table_name));
    v_marked BOOLEAN;
    v_name   TEXT;
BEGIN
    IF v_rel IS NULL THEN
        RETURN;
    END IF;
    v_marked := common.dd_generated_ddl_begin();
    FOR v_name IN
        SELECT t.tgname::text FROM pg_catalog.pg_trigger t
         WHERE t.tgrelid = v_rel
           AND t.tgname IN (SELECT x.name FROM common.dd_multi_reference_triggers() x)
         ORDER BY t.tgname
    LOOP
        EXECUTE format('DROP TRIGGER %I ON public.%I', v_name, p_table_name);
    END LOOP;
    IF p_new_name IS NULL THEN
        EXECUTE format('ALTER TABLE public.%I DROP COLUMN IF EXISTS %I', p_table_name, p_field || '_set');
    ELSIF EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                   WHERE a.attrelid = v_rel AND a.attname = p_field || '_set'
                     AND a.attnum > 0 AND NOT a.attisdropped) THEN
        EXECUTE format('ALTER TABLE public.%I RENAME COLUMN %I TO %I', p_table_name, p_field || '_set', p_new_name || '_set');
    END IF;
    EXECUTE format('DROP FUNCTION IF EXISTS public.%I(public.%I)',
                   common.dd_computed_column_name('multi-reference', p_field), p_table_name);
    PERFORM common.dd_generated_ddl_end(v_marked);
END;
$fn$;

COMMENT ON FUNCTION common.dd_drop_multi_reference(TEXT, TEXT, TEXT) IS
'Drops the write triggers of an entity and the read function of its multi-reference field p_field, and drops (p_new_name NULL) or renames the field''s write column <field>_set, kept out of the DDL audit. rebuild_entity_multi_references generates what remains again.';

REVOKE EXECUTE ON FUNCTION common.dd_drop_multi_reference(TEXT, TEXT, TEXT) FROM PUBLIC;

-- The generated objects of the multi-reference fields of one entity, as the
-- header of this section lists them. Called where
-- rebuild_entity_filter_functions is: at the end of every statement on fields
-- (dd_rebuild_multi_references, for the entities the statement changed and
-- those that read through one of them), by the family refresh, and after a
-- change of an entities row (dd_function_columns_sync_entity).
--
-- Each field is resolved again (dd_reference_lookup, 91103), and the entity
-- checked to be a plain entity (dd_multi_reference_owner_problem, 91104): any
-- change of the junction, of its fields or of the owner that breaks a
-- multi-reference ends here and is refused, rather than leaving the field
-- reading through a junction that no longer fits.
--
-- It reads the catalog first and creates or replaces only what differs from
-- what it would generate: a statement on fields that changes nothing here
-- takes no lock on the owner's table, which CREATE TRIGGER and ALTER TABLE
-- would, and writes no mark of generated DDL. The column is added when it is
-- missing, which also covers the fields seeded before the field triggers
-- exist (0150_dd_bootstrap.once.sql).
--
-- The read function's body is a string, not SQL-standard, for the reason given
-- at rebuild_entity_filter_functions: from PostgreSQL 18.7 on (CVE-2026-6460) an
-- SQL-standard body over a table's row type blocks ADD COLUMN with a default
-- and every ALTER COLUMN TYPE of that table. It reads a table, so it is never
-- inlined and its SET search_path costs nothing.
--
-- The write function runs with the caller's rights: the junction's edit
-- permission, its row-level security and its rules decide each junction row
-- the write adds or removes, as they do for a write of the junction itself.
-- Its value goes from the BEFORE to the AFTER trigger in a transaction-local
-- setting per relation, field and trigger depth, holding JSON {key: array}:
--   * zzzz_multi_reference_guard, BEFORE INSERT OR UPDATE OF the write columns
--     FOR EACH STATEMENT, raises 91109 when the setting already holds values as
--     the statement starts. A session can write any setting, and the AFTER
--     trigger cannot tell a value the BEFORE trigger stored from one the
--     session stored itself, which the AFTER trigger would write to the
--     junction with the rights of whatever statement writes the record: a
--     SECURITY DEFINER function's, get_userinfo's first-login INSERT into
--     users among them, which would then assign any role the session named.
--     Once the statement runs, no code of the session runs until it ends, so
--     everything the AFTER trigger finds was stored by a row this statement
--     wrote. It refuses rather than clears: a statement that writes the entity
--     from a function the writing statement itself calls runs at the same
--     trigger depth (pg_trigger_depth counts triggers, not statements), and
--     clearing would drop the outer statement's values without an error;
--   * zzzz_multi_reference_set, BEFORE INSERT OR UPDATE OF the write columns,
--     sorts after every other BEFORE ROW trigger, zz_row_move included, so the
--     key is the one the row is stored under (a Typed Id or Typed Number is
--     assigned by a trigger, and a rule may write the key). It moves a value
--     that is not NULL into the setting and leaves NULL in the column; a NULL
--     leaves the setting alone, so the UPDATE half of an upsert on the key
--     still finds what its INSERT half stored. A key that is still NULL here
--     is refused right after, by its own NOT NULL (23502), so the row keeps
--     its values for that refusal rather than filing them under no key;
--   * zzzz_multi_reference_apply, AFTER INSERT OR UPDATE OF the same columns,
--     sorts after every other AFTER ROW trigger, so the record exists as
--     everything else leaves it (on entities, create_table_trigger has created
--     the table the junction check of 0450_attachables.sql needs). It deletes
--     the junction rows of the record the caller sees that are not in the
--     array, inserts the missing pairs, raises 91106 when a row it sees outside
--     the array remains (row-level security skips a delete without an error,
--     and so does a junction trigger that keeps the row), and removes the
--     record's entry. While it deletes, it names the junction in the
--     transaction-local setting app.multi_reference_delete, so a trigger of
--     the junction can tell the write's delete from any other and keep a row
--     only from the write (permission_hierarchy keeps its system pairs,
--     0100_rbac_rls.sql). The setting only ever keeps rows, so a session that
--     sets it itself gains nothing. The previous value is restored after the
--     delete rather than cleared, because the junction's own triggers may write
--     another multi-reference, whose delete would otherwise clear the setting
--     for the rows left in this one;
--   * zzzz_multi_reference_check, AFTER INSERT OR UPDATE OF the same columns FOR
--     EACH STATEMENT, raises 91107 for an entry left over, a value no row
--     applied: an upsert whose conflict target is not the key, or ON CONFLICT DO
--     NOTHING on an existing record. A value is never lost without an error.
-- The setting is named by the trigger depth as well because an AFTER ROW
-- trigger of the entity may write the entity again in a nested statement
-- (the attachable switch of entities creates a link entity), whose own
-- statement triggers must not take the outer statement's pending entries for
-- planted values or leftovers; the triggers of one statement all run at one
-- depth. A key is never part of a setting's name: TKT-12 is no identifier.
--
-- The pair index is created when the first multi-reference names the pair,
-- unless a unique index on that column set exists, in either order, valid,
-- immediate, without a predicate or expressions: ON CONFLICT can use only such
-- an index, and it is always found by its columns, never by its name, so a
-- rename needs nothing. Duplicate pairs refuse it (91108). It stays when the
-- last multi-reference using it goes: dropping a uniqueness guarantee is not
-- something a field delete does on the side.
CREATE OR REPLACE FUNCTION common.rebuild_entity_multi_references(p_table_name TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $fn$
DECLARE
    v_rowtype   TEXT := format('public.%I', p_table_name);
    v_rel       REGCLASS := pg_catalog.to_regclass(format('public.%I', p_table_name));
    v_fn        TEXT := common.dd_multi_reference_write_name(p_table_name);
    v_fn_oid    OID;
    v_entity    entities%ROWTYPE;
    -- NULL until the first DDL statement, which marks the transaction so the
    -- DDL audit skips it (dd_generated_ddl_begin); a rebuild that changes
    -- nothing writes no mark.
    v_marked    BOOLEAN;
    v_problem   TEXT;
    v_mr        RECORD;
    v_type      TEXT;
    v_column    TEXT;
    v_read_name TEXT;
    v_coltype   TEXT;
    v_attnum    INT2;
    v_read      RECORD;
    v_cols      TEXT[] := ARRAY[]::TEXT[];
    v_attnums   INT2[] := ARRAY[]::INT2[];
    v_decl      TEXT := '';
    v_guard     TEXT := '';
    v_stmt      TEXT := '';
    v_before    TEXT := '';
    v_after     TEXT := '';
    v_body      TEXT;
    v_src       TEXT;
    v_comment   TEXT;
    v_index     TEXT;
    v_dups      INT;
    v_first     TEXT;
    v_old_fns   OID[];
    v_old_fn    OID;
    v_n         INT := 0;
    v_name      TEXT;
    v_trigger   RECORD;
    r           RECORD;
BEGIN
    IF v_rel IS NULL
       OR (NOT EXISTS (SELECT 1 FROM fields f WHERE f.table_name = p_table_name AND f.format = 'multi-reference')
           AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t
                            WHERE t.tgrelid = v_rel
                              AND t.tgname IN (SELECT x.name FROM common.dd_multi_reference_triggers() x))
           AND pg_catalog.to_regprocedure(format('common.%I()', v_fn)) IS NULL) THEN
        RETURN;
    END IF;
    SELECT * INTO v_entity FROM entities e WHERE e.table_name = p_table_name;
    IF NOT FOUND THEN
        RETURN;
    END IF;
    v_problem := common.dd_multi_reference_owner_problem(p_table_name);

    FOR r IN
        SELECT f.field_name, f.title, f.description, f.reference_table
          FROM fields f
         WHERE f.table_name = p_table_name AND f.format = 'multi-reference'
         ORDER BY f.field_order, f.field_name
    LOOP
        IF v_problem IS NOT NULL THEN
            RAISE EXCEPTION 'Multi-reference ${field_name} on ${table} has an invalid definition: ${problem}'
                USING ERRCODE = '91104',
                      HINT = jsonb_build_object('field_name', r.field_name, 'table', p_table_name,
                                                'problem', v_problem)::text;
        END IF;
        v_mr := common.dd_reference_lookup('multi-reference', r.reference_table, p_table_name, r.field_name, TRUE);
        v_type := v_mr.key_type || '[]';
        v_column := r.field_name || '_set';
        v_read_name := common.dd_computed_column_name('multi-reference', r.field_name);
        v_n := v_n + 1;

        -- The write column, as the column of a format change would be: an
        -- existing one keeps its place and takes the type, holding NULL anyway.
        SELECT upper(pg_catalog.format_type(a.atttypid, a.atttypmod)) INTO v_coltype
          FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = v_rel AND a.attname = v_column
           AND a.attnum > 0 AND NOT a.attisdropped;
        IF v_coltype IS NULL THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format('ALTER TABLE public.%I ADD COLUMN %I %s', p_table_name, v_column, v_type);
        ELSIF v_coltype <> v_type THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format('ALTER TABLE public.%I ALTER COLUMN %I TYPE %s USING NULL', p_table_name, v_column, v_type);
        END IF;
        SELECT a.attnum INTO v_attnum
          FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = v_rel AND a.attname = v_column
           AND a.attnum > 0 AND NOT a.attisdropped;
        v_comment := format('Write column of the multi-reference %s: an array written here replaces the values of %s, the rows of %s, in the same statement. NULL in storage; NULL means not sent.',
                            r.field_name, r.field_name, v_mr.junction);
        IF col_description(v_rel, v_attnum) IS DISTINCT FROM v_comment THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format('COMMENT ON COLUMN public.%I.%I IS %L', p_table_name, v_column, v_comment);
        END IF;
        v_cols := v_cols || v_column;
        v_attnums := v_attnums || v_attnum;

        -- The read function <f>_get, a computed column of the entity. Its row
        -- parameter has no name, so PostgREST serves it as a column and not as
        -- an RPC. CREATE OR REPLACE cannot change a function's return type, so
        -- one returning another array is dropped first.
        v_body := format(
            ' SELECT coalesce(array_agg(j.%1$I ORDER BY j.%1$I), %4$L) FROM public.%2$I j WHERE j.%3$I = ($1).%5$I ',
            v_mr.named_field, v_mr.junction, v_mr.back_field, '{}', v_entity.id_column);
        v_src := E'\n-- Generated by rebuild_entity_multi_references\n' || v_body;
        SELECT p.prosrc, p.prorettype = pg_catalog.to_regtype(v_type) AS same_type INTO v_read
          FROM pg_catalog.pg_proc p
         WHERE p.oid = pg_catalog.to_regprocedure(format('public.%I(%s)', v_read_name, v_rowtype));
        IF v_read.prosrc IS DISTINCT FROM v_src OR v_read.same_type IS NOT TRUE THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            IF v_read.same_type IS FALSE THEN
                EXECUTE format('DROP FUNCTION public.%I(%s)', v_read_name, v_rowtype);
            END IF;
            EXECUTE format(
                'CREATE OR REPLACE FUNCTION public.%I(%s) RETURNS %s LANGUAGE sql STABLE SET search_path = public, pg_temp AS %s',
                v_read_name, v_rowtype, v_type, common.dd_generated_body('rebuild_entity_multi_references', v_body));
            EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%I(%s) FROM PUBLIC', v_read_name, v_rowtype);
            EXECUTE format('GRANT EXECUTE ON FUNCTION public.%I(%s) TO semantius_user', v_read_name, v_rowtype);
        END IF;
        -- The field's description is what PostgREST and its clients read about
        -- the values; its title stands in when it is empty.
        v_comment := coalesce(nullif(r.description, ''), r.title);
        IF obj_description(pg_catalog.to_regprocedure(format('public.%I(%s)', v_read_name, v_rowtype)), 'pg_proc')
           IS DISTINCT FROM v_comment THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format('COMMENT ON FUNCTION public.%I(%s) IS %L', v_read_name, v_rowtype, v_comment);
        END IF;

        -- The pair index on the junction.
        IF NOT EXISTS (
               SELECT 1
                 FROM pg_catalog.pg_index i
                WHERE i.indrelid = pg_catalog.to_regclass(format('public.%I', v_mr.junction))
                  AND i.indisunique AND i.indisvalid AND i.indimmediate
                  AND i.indpred IS NULL AND i.indexprs IS NULL
                  AND i.indnkeyatts = 2
                  AND ARRAY(SELECT a.attname::text
                              FROM pg_catalog.pg_attribute a
                             WHERE a.attrelid = i.indrelid AND a.attnum IN (i.indkey[0], i.indkey[1])
                             ORDER BY a.attname)
                      = ARRAY(SELECT x FROM unnest(ARRAY[v_mr.back_field, v_mr.named_field]) x ORDER BY x)) THEN
            EXECUTE format(
                'SELECT count(*)::int, min(d.p) FROM (SELECT j.%1$I::text || '', '' || j.%2$I::text AS p FROM public.%3$I j GROUP BY j.%1$I, j.%2$I HAVING count(*) > 1) d',
                v_mr.back_field, v_mr.named_field, v_mr.junction)
               INTO v_dups, v_first;
            IF v_dups > 0 THEN
                RAISE EXCEPTION '${junction} has ${count} duplicate pairs of ${fields}, starting with ${pair}'
                    USING ERRCODE = '91108',
                          HINT = jsonb_build_object('junction', v_mr.junction, 'count', v_dups,
                                                    'fields', v_mr.back_field || ', ' || v_mr.named_field,
                                                    'pair', v_first,
                                                    'hint', 'Delete the duplicate rows of the junction, then write the field again.')::text;
            END IF;
            v_index := v_mr.junction || '_' || v_mr.back_field || '_' || v_mr.named_field || '_key';
            IF octet_length(v_index) > 63 OR pg_catalog.to_regclass(format('public.%I', v_index)) IS NOT NULL THEN
                v_index := left(v_mr.junction || '_' || v_mr.back_field || '_' || v_mr.named_field, 50)
                           || '_' || left(md5(v_mr.junction || '.' || v_mr.back_field || '.' || v_mr.named_field), 8) || '_key';
            END IF;
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format('CREATE UNIQUE INDEX %I ON public.%I (%I, %I)',
                           v_index, v_mr.junction, v_mr.back_field, v_mr.named_field);
        END IF;

        -- This field's part of the write function. The keys and the values are
        -- names and types from the catalog; the setting names the relation by
        -- TG_RELID, so a rename of the entity keeps them apart. The setting
        -- carries no token as app.row_move does: the triggers run with the
        -- caller's rights, which cannot read the secret. The guard stands in
        -- for one: a value the session stored before the statement refuses
        -- the statement instead of reaching the junction.
        v_decl := v_decl || format(E'    v_values_%s %s;\n', v_n, v_type);
        v_guard := v_guard || format($S$
            v_setting := 'app.multi_reference_' || TG_RELID || '_' || %1$L || '_' || v_depth;
            IF coalesce(current_setting(v_setting, true), '') NOT IN ('', '{}') THEN
                RAISE EXCEPTION '${field_name} on ${table} holds values this statement did not write'
                    USING ERRCODE = '91109',
                          HINT = jsonb_build_object('field_name', %1$L, 'table', %2$L)::text;
            END IF;
$S$, r.field_name, p_table_name);
        v_stmt := v_stmt || format($S$
        v_setting := 'app.multi_reference_' || TG_RELID || '_' || %1$L || '_' || v_depth;
        v_entries := nullif(current_setting(v_setting, true), '')::jsonb;
        IF v_entries IS NOT NULL THEN
            PERFORM set_config(v_setting, '', true);
            IF v_entries <> '{}'::jsonb THEN
                RAISE EXCEPTION '${field_name} on ${table} was written but not applied'
                    USING ERRCODE = '91107',
                          HINT = jsonb_build_object('field_name', %1$L, 'table', %2$L,
                                                    'keys', (SELECT jsonb_agg(k ORDER BY k) FROM jsonb_object_keys(v_entries) k),
                                                    'hint', 'Upsert on the key, or write the record before its values.')::text;
            END IF;
        END IF;
$S$, r.field_name, p_table_name);
        v_before := v_before || format($S$
        IF NEW.%1$I IS NOT NULL THEN
            v_setting := 'app.multi_reference_' || TG_RELID || '_' || %2$L || '_' || v_depth;
            PERFORM set_config(v_setting,
                (coalesce(nullif(current_setting(v_setting, true), '')::jsonb, '{}'::jsonb)
                 || jsonb_build_object(v_key, to_jsonb(NEW.%1$I)))::text,
                true);
            NEW.%1$I := NULL;
        END IF;
$S$, v_column, r.field_name);
        v_after := v_after || format($S$
    v_setting := 'app.multi_reference_' || TG_RELID || '_' || %1$L || '_' || v_depth;
    v_entries := nullif(current_setting(v_setting, true), '')::jsonb;
    IF v_entries ? v_key THEN
        v_values_%2$s := ARRAY(SELECT x::%3$s FROM jsonb_array_elements_text(v_entries -> v_key) x);
        v_mark := current_setting('app.multi_reference_delete', true);
        PERFORM set_config('app.multi_reference_delete', %4$L, true);
        DELETE FROM public.%4$I j WHERE j.%5$I = NEW.%7$I AND NOT (j.%6$I = ANY (v_values_%2$s));
        PERFORM set_config('app.multi_reference_delete', coalesce(v_mark, ''), true);
        INSERT INTO public.%4$I (%5$I, %6$I)
        SELECT DISTINCT NEW.%7$I, u.x FROM unnest(v_values_%2$s) AS u(x) WHERE TRUE
            ON CONFLICT (%5$I, %6$I) DO NOTHING;
        SELECT string_agg(j.%6$I::text, ', ' ORDER BY j.%6$I) INTO v_left
          FROM public.%4$I j WHERE j.%5$I = NEW.%7$I AND NOT (j.%6$I = ANY (v_values_%2$s));
        IF v_left IS NOT NULL THEN
            RAISE EXCEPTION '${field_name} on ${table} could not remove ${values}: the junction ${junction} refuses the delete'
                USING ERRCODE = '91106',
                      HINT = jsonb_build_object('field_name', %1$L, 'table', %8$L, 'values', v_left, 'junction', %4$L)::text;
        END IF;
        PERFORM set_config(v_setting, (v_entries - v_key)::text, true);
    END IF;
$S$, r.field_name, v_n, v_mr.key_type, v_mr.junction, v_mr.back_field, v_mr.named_field, v_entity.id_column, p_table_name);
    END LOOP;

    -- The write function and its triggers, or none of them for an entity
    -- without multi-reference fields. A function of another name the triggers
    -- run (the entity was renamed) goes once nothing runs it.
    SELECT array_agg(DISTINCT t.tgfoid) INTO v_old_fns
      FROM pg_catalog.pg_trigger t
     WHERE t.tgrelid = v_rel
       AND t.tgname IN (SELECT x.name FROM common.dd_multi_reference_triggers() x);

    IF v_n = 0 THEN
        FOR v_name IN
            SELECT t.tgname::text FROM pg_catalog.pg_trigger t
             WHERE t.tgrelid = v_rel
               AND t.tgname IN (SELECT x.name FROM common.dd_multi_reference_triggers() x)
             ORDER BY t.tgname
        LOOP
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format('DROP TRIGGER %I ON public.%I', v_name, p_table_name);
        END LOOP;
        IF pg_catalog.to_regprocedure(format('common.%I()', v_fn)) IS NOT NULL THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format('DROP FUNCTION common.%I()', v_fn);
        END IF;
    ELSE
        v_body := format($B$
DECLARE
    v_depth   TEXT := pg_trigger_depth()::text;
    v_setting TEXT;
    v_entries JSONB;
    v_key     TEXT;
    v_left    TEXT;
    v_mark    TEXT;
%1$sBEGIN
    IF TG_LEVEL = 'STATEMENT' THEN
        IF TG_WHEN = 'BEFORE' THEN%6$s
            RETURN NULL;
        END IF;%2$s
        RETURN NULL;
    END IF;
    v_key := NEW.%5$I::text;
    IF TG_WHEN = 'BEFORE' THEN
        IF v_key IS NULL THEN
            RETURN NEW;
        END IF;%3$s
        RETURN NEW;
    END IF;%4$s
    RETURN NULL;
END;
$B$, v_decl, v_stmt, v_before, v_after, v_entity.id_column, v_guard);
        v_src := E'\n-- Generated by rebuild_entity_multi_references\n' || v_body;
        v_fn_oid := pg_catalog.to_regprocedure(format('common.%I()', v_fn));
        IF v_fn_oid IS NULL OR (SELECT p.prosrc FROM pg_catalog.pg_proc p WHERE p.oid = v_fn_oid) IS DISTINCT FROM v_src THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE format(
                'CREATE OR REPLACE FUNCTION common.%I() RETURNS trigger LANGUAGE plpgsql SET search_path = public, pg_temp AS %s',
                v_fn, common.dd_generated_body('rebuild_entity_multi_references', v_body));
            EXECUTE format('REVOKE EXECUTE ON FUNCTION common.%I() FROM PUBLIC', v_fn);
            EXECUTE format('COMMENT ON FUNCTION common.%I() IS %L', v_fn,
                format('Trigger function of the multi-reference fields of entity "%s" (%s): turns an array written to a write column <field>_set into the rows of the junction, in the same statement and with the caller''s rights.',
                       p_table_name, array_to_string(v_cols, ', ')));
            v_fn_oid := pg_catalog.to_regprocedure(format('common.%I()', v_fn));
        END IF;

        FOR v_trigger IN
            SELECT x.name, x.tgtype, x.timing FROM common.dd_multi_reference_triggers() x
        LOOP
            IF NOT EXISTS (
                   SELECT 1 FROM pg_catalog.pg_trigger t
                    WHERE t.tgrelid = v_rel AND t.tgname = v_trigger.name
                      AND t.tgfoid = v_fn_oid AND t.tgtype = v_trigger.tgtype
                      AND ARRAY(SELECT x FROM unnest(t.tgattr::int2[]) x ORDER BY x)
                          = ARRAY(SELECT x FROM unnest(v_attnums) x ORDER BY x)) THEN
                v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
                EXECUTE format('CREATE OR REPLACE TRIGGER %I ' || v_trigger.timing || ' EXECUTE FUNCTION common.%I()',
                               v_trigger.name,
                               (SELECT string_agg(format('%I', c), ', ' ORDER BY c) FROM unnest(v_cols) c),
                               p_table_name, v_fn);
            END IF;
        END LOOP;
    END IF;

    FOREACH v_old_fn IN ARRAY coalesce(v_old_fns, ARRAY[]::OID[]) LOOP
        IF v_old_fn IS DISTINCT FROM v_fn_oid
           AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t WHERE t.tgfoid = v_old_fn) THEN
            v_marked := coalesce(v_marked, common.dd_generated_ddl_begin());
            EXECUTE 'DROP FUNCTION IF EXISTS ' || v_old_fn::regprocedure::text;
        END IF;
    END LOOP;

    PERFORM common.dd_generated_ddl_end(v_marked);
END;
$fn$;

COMMENT ON FUNCTION common.rebuild_entity_multi_references(TEXT) IS
'Generates the objects of the multi-reference fields of one entity: per field the read function <field>_get(<entity>) and the write column <field>_set, the write function common.multi_reference_write_<entity> with its triggers zzzz_multi_reference_guard, _set, _apply and _check, and the unique index on the pair of fields of each junction unless one exists; drops the function and the triggers of an entity without such fields. Resolves every field again (91103), refuses an entity that is not a plain entity (91104) and a junction with duplicate pairs (91108). Creates only what differs from the catalog, and marks its DDL as generated, out of the DDL audit, only when it runs some.';

REVOKE EXECUTE ON FUNCTION common.rebuild_entity_multi_references(TEXT) FROM PUBLIC;

-- The multi-reference objects of the given entities and of every entity that
-- reads through one of them as a junction: a statement on a junction's fields
-- changes what its owners read.
CREATE OR REPLACE FUNCTION common.dd_rebuild_multi_references(p_tables TEXT[])
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $fn$
DECLARE
    v_table TEXT;
BEGIN
    -- Read into an array first: a rebuild alters the tables of the entities it
    -- generates for, which PostgreSQL refuses while a loop of this session is
    -- still reading one of them.
    FOREACH v_table IN ARRAY ARRAY(
        SELECT t.name FROM unnest(coalesce(p_tables, ARRAY[]::TEXT[])) AS t(name)
        UNION
        SELECT f.table_name FROM fields f
         WHERE f.format = 'multi-reference'
           AND common.dd_reference_target(f.reference_table) = ANY (coalesce(p_tables, ARRAY[]::TEXT[]))
        ORDER BY 1)
    LOOP
        PERFORM common.rebuild_entity_multi_references(v_table);
    END LOOP;
END;
$fn$;

COMMENT ON FUNCTION common.dd_rebuild_multi_references(TEXT[]) IS
'Calls rebuild_entity_multi_references for each given entity and for every entity with a multi-reference field that reads through one of them.';

REVOKE EXECUTE ON FUNCTION common.dd_rebuild_multi_references(TEXT[]) FROM PUBLIC;

-- On an upgrade the data dictionary's definer code already runs as
-- semantius_owner, while a function new in this file stays owned by the
-- installer until 9900_owner_hardening.sql runs last, and a .jsonc file in
-- between fires the triggers that call these.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'semantius_owner') THEN
        GRANT EXECUTE ON FUNCTION
            common.dd_multi_reference_write_name(TEXT),
            common.dd_multi_reference_triggers(),
            common.dd_multi_reference_write_columns(TEXT),
            common.dd_multi_reference_owner_problem(TEXT),
            common.dd_drop_multi_reference(TEXT, TEXT, TEXT),
            common.rebuild_entity_multi_references(TEXT),
            common.dd_rebuild_multi_references(TEXT[])
        TO semantius_owner;
    END IF;
END $$;

-- =====================================================
-- RESERVED FIELD-NAME NAMESPACE
-- =====================================================
-- Only the "_" prefix is reserved (protects the generated _label column and the system "_*"
-- namespace). The "_label" SUFFIX is NOT reserved: real columns ending in _label (e.g. a
-- denormalized customer_label, or even a deliberate <fk>_label) are common and allowed. A real
-- column always wins over a generated <fk>_label companion — the generator and get_schema are
-- collision-aware and skip a companion whose name is already a real column (so nothing is shadowed
-- silently). Privileged DD/migration code (BYPASSRLS) is exempt.
CREATE OR REPLACE FUNCTION common.reserve_field_namespace()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE v_priv BOOLEAN;
BEGIN
    SELECT rolbypassrls INTO v_priv FROM pg_roles WHERE rolname = current_user;
    IF COALESCE(v_priv, FALSE) THEN
        RETURN NEW;
    END IF;
    IF NEW.field_name ~ '^_' THEN
        RAISE EXCEPTION 'Field name ${field_name} is reserved: names starting with "_" are reserved for generated/system columns (e.g. _label)'
            USING ERRCODE = '90224',
                  HINT = jsonb_build_object('field_name', NEW.field_name)::text;
    END IF;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.reserve_field_namespace() IS
'Trigger function that rejects user-created field names beginning with "_" (reserved for generated/system columns such as _label). Privileged BYPASSRLS roles are exempt.';

CREATE OR REPLACE TRIGGER fields_reserve_namespace_trigger
    BEFORE INSERT OR UPDATE OF field_name ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.reserve_field_namespace();

-- The names generated from a field carry the name of its relation and its
-- own: idx_<rel>_<field>, <rel>_<field>_fkey, _check, _unique, _assert and,
-- the longest, <rel>_<field>_not_null, which PostgreSQL gives the NOT NULL
-- constraint of the column and which puts 10 bytes around the two. PostgreSQL
-- cuts an identifier at 63 bytes without an error, and a cut name can be the
-- name of another field's constraint: the second field's check is then
-- skipped as already there, and dropping it drops the first field's. So a
-- field whose longest generated name would not fit is refused, when it is
-- created and when it is renamed. A field that is there already is left
-- alone. The relation of an is_a or has_a entity is <entity>_ext.
CREATE OR REPLACE FUNCTION common.reserve_field_name_length()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_max INT := 63 - 10 - octet_length(common.dd_relation(NEW.table_name));
BEGIN
    IF octet_length(NEW.field_name) > v_max
       AND (TG_OP = 'INSERT' OR NEW.field_name <> OLD.field_name) THEN
        RAISE EXCEPTION 'Field name ${field_name} on ${table} is ${length} bytes long: the names generated from it fit only up to ${max} bytes'
            USING ERRCODE = '90276',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'length', octet_length(NEW.field_name), 'max', v_max)::text;
    END IF;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.reserve_field_name_length() IS
'Trigger function that refuses a field whose longest generated name, <relation>_<field>_not_null, would be longer than 63 bytes (90276): on INSERT and on a rename. Nobody is exempt.';

REVOKE EXECUTE ON FUNCTION common.reserve_field_name_length() FROM PUBLIC;

CREATE OR REPLACE TRIGGER a_field_name_length_trigger
    BEFORE INSERT OR UPDATE OF field_name ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.reserve_field_name_length();

COMMENT ON TRIGGER a_field_name_length_trigger ON fields IS
'Refuses creating a field, or renaming one, under a name whose generated names would be cut at 63 bytes.';

-- =====================================================
-- TABLE NAMES AN ENTITY CANNOT TAKE
-- =====================================================
-- A table whose name starts with "_" is an internal table (_settings, _apikeys,
-- _versions). Such a table is protected by having no permission model at all:
-- a deny-all policy, or one policy its migration declares, and SECURITY DEFINER functions
-- as its readers. Registering it as an entity gives it one. A managed entity
-- gets the four permission policies and the table grant, and PostgreSQL ORs
-- permissive policies together, so every holder of the entity's
-- view_permission would read the JWT audience or the API key hashes through
-- the Data API, and deleting the entity would drop the table.
--
-- So the name is refused wherever a row could come to stand for such a table:
-- on INSERT, managed or not, on a rename to such a name, and on the flip to
-- managed, which is what would secure the table as an entity. The prefix is
-- the rule, not a list of the tables that exist today, as it is for field
-- names above. Nobody is exempt, the owner included: the data dictionary itself
-- registers no such entity. A row that is already there is otherwise left
-- alone and can still be edited.
--
-- A name is also refused for its length. The data dictionary generates names from a
-- table name - policies, trigger functions, the write routines of a family -
-- and PostgreSQL cuts an identifier to 63 bytes without an error. Two names
-- that are cut to the same 63 bytes are one object: the four policies of a
-- 62-byte table name collide with each other, and two entities whose names
-- share their first 46 bytes would replace each other's compute_validate_<t>
-- function, and with it the other's rules, without a word. The longest thing
-- put around a table name is update_<t>_ext_updated_at, 22 bytes, on the _ext
-- table of an is_a or has_a entity, so a name of at most 41 bytes is never
-- cut, whatever the entity becomes. The limit applies where the reserved
-- prefix does: on INSERT, on a rename and on the flip to managed.
--
-- The name sorts first among the BEFORE triggers of entities, so this is the
-- refusal a caller gets, whatever else the row would also have been refused
-- for, and a rename is refused before rename_table_trigger has moved the table.
CREATE OR REPLACE FUNCTION common.reserve_table_namespace()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_field TEXT;
    v_queue TEXT;
    v_trigger TEXT;
BEGIN
    IF NEW.table_name ~ '^_'
       AND (TG_OP = 'INSERT'
            OR OLD.table_name !~ '^_'
            OR (NEW.managed AND NOT OLD.managed)) THEN
        RAISE EXCEPTION 'Table name ${table} is reserved: a name starting with "_" marks an internal table, which cannot be registered or managed as an entity'
            USING ERRCODE = '90271',
                  HINT = jsonb_build_object('table', NEW.table_name)::text;
    END IF;

    -- <x>_blobs is the name of the table that holds the files of entity <x>
    -- (dd_sync_file_blobs, 0160_dd_functions.sql): an entity of that name
    -- would take it, and the blob code finds an entity from its blob table by
    -- the suffix alone.
    IF NEW.table_name ~ '_blobs$'
       AND (TG_OP = 'INSERT' OR NEW.table_name <> OLD.table_name) THEN
        RAISE EXCEPTION 'Table name ${table} is reserved: a name ending in "_blobs" is the name of an entity''s file table'
            USING ERRCODE = '90292',
                  HINT = jsonb_build_object('table', NEW.table_name)::text;
    END IF;

    -- A table may not share its name with a function in public: the Neon Data
    -- API routes GET /<table> to a function of that name, whatever its
    -- arguments, instead of to the table. The computed columns the data
    -- dictionary generates are named so that no table can carry their names
    -- (dd_computed_column_name, 0120_dd_formats.sql): <f>_label, <f>_url,
    -- <f>_get, a filter's is_/has_/filter_ name, and _label, whose leading "_"
    -- is refused above. The functions a migration defines, the RPCs, are
    -- checked by name.
    IF (common.dd_is_filter_name(NEW.table_name) OR NEW.table_name ~ '_(label|url|get)$')
       AND (TG_OP = 'INSERT' OR NEW.table_name <> OLD.table_name) THEN
        RAISE EXCEPTION 'Table name ${table} is reserved: a name starting with "is_", "has_" or "filter_", or ending in "_label", "_url" or "_get", is the name of a generated column'
            USING ERRCODE = '90208',
                  HINT = jsonb_build_object('table', NEW.table_name)::text;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
                WHERE p.pronamespace = 'public'::regnamespace
                  AND p.proname = NEW.table_name)
       AND (TG_OP = 'INSERT' OR NEW.table_name <> OLD.table_name) THEN
        RAISE EXCEPTION 'Table name ${table} is reserved: it is the name of a function the API serves'
            USING ERRCODE = '90209',
                  HINT = jsonb_build_object('table', NEW.table_name)::text;
    END IF;

    IF octet_length(NEW.table_name) > 41
       AND (TG_OP = 'INSERT'
            OR NEW.table_name <> OLD.table_name
            OR (NEW.managed AND NOT OLD.managed)) THEN
        RAISE EXCEPTION 'Table name ${table} is ${length} bytes long: the names generated from it fit only up to ${max} bytes'
            USING ERRCODE = '90273',
                  HINT = jsonb_build_object('table', NEW.table_name,
                                            'length', octet_length(NEW.table_name), 'max', 41)::text;
    END IF;

    -- A longer table name leaves less room for the names generated from the
    -- fields the entity has (reserve_field_name_length): a rename under which
    -- one of them would no longer fit is refused, naming the longest.
    IF TG_OP = 'UPDATE' AND octet_length(NEW.table_name) > octet_length(OLD.table_name) THEN
        SELECT f.field_name INTO v_field
          FROM fields f
         WHERE f.table_name = OLD.table_name
           AND octet_length(common.dd_relation(NEW.table_name, NEW.id_type)) + octet_length(f.field_name) + 10 > 63
         ORDER BY octet_length(f.field_name) DESC, f.field_name
         LIMIT 1;
        IF v_field IS NOT NULL THEN
            RAISE EXCEPTION 'Field name ${field_name} on ${table} is ${length} bytes long: the names generated from it fit only up to ${max} bytes'
                USING ERRCODE = '90276',
                      HINT = jsonb_build_object(
                          'table', NEW.table_name, 'field_name', v_field,
                          'length', octet_length(v_field),
                          'max', 63 - 10 - octet_length(common.dd_relation(NEW.table_name, NEW.id_type)))::text;
        END IF;

        -- So is a rename under which a trigger of the table's queue mapping,
        -- queue_<queue>_<event>_on_<table> (0340_queue.sql), would no longer
        -- fit: rename_dd_table gives the triggers the new table name as their
        -- ending. A name over 63 bytes would be cut, and a cut name no longer
        -- ends in _on_<table>: the next rename would leave the trigger under
        -- its old name, where the removal of the mapping no longer finds it.
        -- Every event word has six bytes, so the handler's first event (upsert
        -- and change start with insert) stands for all of them. Only the
        -- current mapping is checked: rename_dd_table also renames a queue_
        -- trigger of no mapping (one that outlived its queue, or one made by
        -- hand), and that name can still be cut.
        SELECT q.queue_name,
               'queue_' || q.queue_name || '_'
                   || CASE WHEN qte.event_handler IN ('upsert', 'change') THEN 'insert' ELSE qte.event_handler END
                   || '_on_' || NEW.table_name
          INTO v_queue, v_trigger
          FROM queue_table_events qte
          JOIN queues q ON q.id = qte.queue_id
         WHERE qte.table_name = OLD.table_name;
        IF octet_length(v_trigger) > 63 THEN
            RAISE EXCEPTION 'Queue ${queue} and table ${table} are too long together: the trigger name ${name} would not fit 63 bytes'
                USING ERRCODE = '90506',
                      HINT = jsonb_build_object('queue', v_queue, 'table', NEW.table_name,
                                                'name', v_trigger)::text;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.reserve_table_namespace() IS
'Trigger function that refuses an entity whose table_name begins with "_" (90271), ends in "_blobs" (90292, on INSERT and rename), starts with "is_", "has_" or "filter_" or ends in "_label", "_url" or "_get" (90208, on INSERT and rename), is the name of a function in public (90209, on INSERT and rename) or is longer than 41 bytes (90273): on INSERT, on a rename to such a name, and on the flip to managed. A rename to a longer name is also refused while a field of the entity would no longer fit under it (90276), or a trigger of its queue mapping (90506). Internal tables such as _settings and _apikeys are protected by having no permission model, which an entity would give them; a longer name would have the names generated from it cut to 63 bytes.';

REVOKE EXECUTE ON FUNCTION common.reserve_table_namespace() FROM PUBLIC;

CREATE OR REPLACE TRIGGER a_reserve_table_namespace_trigger
    BEFORE INSERT OR UPDATE OF table_name, managed ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.reserve_table_namespace();

COMMENT ON TRIGGER a_reserve_table_namespace_trigger ON entities IS
'Refuses registering, renaming to, or adopting a table whose name starts with "_" or is longer than 41 bytes, and a rename under which a field''s generated names or a queue trigger name would be cut.';

-- =====================================================
-- label_parent VALIDATION  (+ acyclic, no self-reference)
-- =====================================================
CREATE OR REPLACE FUNCTION common.validate_label_parent()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_fmt  TEXT;
    v_ref  TEXT;
    v_cur  TEXT;
    v_hops INT := 0;
BEGIN
    IF COALESCE(NEW.label_parent, '') = '' THEN
        RETURN NEW;
    END IF;

    IF common.dd_is_junction(NEW.table_name) THEN
        RAISE EXCEPTION 'label_parent cannot be set on junction entity ${table}'
            USING ERRCODE = '90225',
                  HINT = jsonb_build_object('table', NEW.table_name)::text;
    END IF;

    SELECT format, common.dd_reference_target(reference_table) INTO v_fmt, v_ref
      FROM fields WHERE table_name = NEW.table_name AND field_name = NEW.label_parent;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'label_parent ${label_parent} is not a field of entity ${table}'
            USING ERRCODE = '90226',
                  HINT = jsonb_build_object('label_parent', NEW.label_parent,
                                            'table', NEW.table_name)::text;
    END IF;

    IF NOT common.dd_is_fk_format(v_fmt) OR COALESCE(v_ref, '') = '' THEN
        RAISE EXCEPTION 'label_parent ${label_parent} on ${table} must name a reference/parent field'
            USING ERRCODE = '90227',
                  HINT = jsonb_build_object('label_parent', NEW.label_parent,
                                            'table', NEW.table_name)::text;
    END IF;

    IF v_ref = NEW.table_name THEN
        RAISE EXCEPTION 'label_parent ${label_parent} must not be self-referential (the identity spine must be acyclic)'
            USING ERRCODE = '90228',
                  HINT = jsonb_build_object('label_parent', NEW.label_parent)::text;
    END IF;

    IF common.dd_is_junction(v_ref) THEN
        RAISE EXCEPTION 'label_parent ${label_parent} must not target junction entity ${table}'
            USING ERRCODE = '90229',
                  HINT = jsonb_build_object('label_parent', NEW.label_parent, 'table', v_ref)::text;
    END IF;

    -- Walk the committed spine chain from the target; returning to this entity is a cycle.
    v_cur := v_ref;
    WHILE COALESCE(v_cur, '') <> '' AND v_hops < 64 LOOP
        IF v_cur = NEW.table_name THEN
            RAISE EXCEPTION 'label_parent on ${table} via ${label_parent} would create a cycle in the identity spine'
                USING ERRCODE = '90230',
                      HINT = jsonb_build_object('table', NEW.table_name,
                                                'label_parent', NEW.label_parent)::text;
        END IF;
        v_cur := common.dd_spine_parent(v_cur);
        v_hops := v_hops + 1;
    END LOOP;

    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.validate_label_parent() IS
'Trigger function validating an entity''s label_parent: it must name a reference/parent field of the entity, must not self-reference, and must not introduce a cycle in the identity spine.';

CREATE OR REPLACE TRIGGER validate_label_parent_trigger
    BEFORE INSERT OR UPDATE OF label_parent ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.validate_label_parent();

-- The other side of the same rule. label_parent is checked when the entity is
-- written, and the field it names can change afterward: a spine that is no
-- reference any more composes nothing, and the label would fall back to the
-- record's own without a word. So the field keeps a reference format while
-- its entity names it; label_parent is cleared first.
CREATE OR REPLACE FUNCTION common.keep_label_parent_format()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF common.dd_is_fk_format(OLD.format) AND NOT common.dd_is_fk_format(NEW.format)
       AND EXISTS (SELECT 1 FROM entities e
                    WHERE e.table_name = OLD.table_name AND e.label_parent = OLD.field_name) THEN
        RAISE EXCEPTION 'Field ${field_name} is the label_parent of ${table} and has to stay a reference or parent field'
            USING ERRCODE = '90277',
                  HINT = jsonb_build_object('field_name', OLD.field_name, 'table', OLD.table_name)::text;
    END IF;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.keep_label_parent_format() IS
'Trigger function that refuses changing the format of a field away from reference or parent while its entity names it as label_parent (90277).';

REVOKE EXECUTE ON FUNCTION common.keep_label_parent_format() FROM PUBLIC;

CREATE OR REPLACE TRIGGER a_keep_label_parent_format_trigger
    BEFORE UPDATE OF format ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.keep_label_parent_format();

COMMENT ON TRIGGER a_keep_label_parent_format_trigger ON fields IS
'Refuses a format change that would leave an entity''s label_parent naming a field that is no reference.';

-- =====================================================
-- FILTER FIELDS
-- =====================================================
-- A field of format filter has no column. Its value is computed by the
-- function <field>(<entity>) that rebuild_entity_filter_functions generates
-- from fields.filter, {"filter": <JsonLogic>}, and PostgREST serves it as a
-- computed column: GET /<entity>?<field>=eq.true&select=...,<field>. eq.true
-- and not is.true: PostgREST sends eq.true as "= $1", which PostgreSQL reduces
-- to the rule itself when it plans with the value, so an index can answer it;
-- IS TRUE is never reduced. eq.false would share that statement and its
-- cached plan, so a filter is only checked for true, and its opposite is a
-- second filter with the inverted rule.
--
-- This trigger checks the definition and derives ctype filter. It does not
-- compile the rule: the columns the rule reads may be created by other rows
-- of the same statement. rebuild_entity_filter_functions compiles it at the
-- end of the statement, and refuses what cannot be compiled with 90925 too.
--
-- It checks a field of format multi-reference too, which has no column either
-- (MULTI-REFERENCE FIELDS above), with 91104 where a filter field gets 90925.
-- Both formats are refused the same properties, the ones that describe a
-- column's value: the key, required, searchable, unique, a rollup, and a
-- computed_fields rule writing the field, since a field has one derivation;
-- for a multi-reference also a rule writing its write column <field>_set,
-- which holds NULL in storage. A multi-reference is further refused a default
-- and a delete mode, which the parent fields of its junction decide, an
-- entity that is not a plain entity (dd_multi_reference_owner_problem), and a
-- write column that exists already. relationship_label stays: it names the
-- relationship, not a column. The format of either is set when the field is
-- created: out of filter the field would have no column, out of
-- multi-reference its junction rows no field, and into either a column's
-- values would be left with no place. The assignee marker is refused on a
-- multi-reference by its own guard first (91029). label_parent naming one is
-- refused from the entity's side (90227) and here: deleting a field leaves
-- the label_parent that names it behind, and a multi-reference created under
-- that name would be named by it.
--
-- A filter generates the function <field>(<entity>), a multi-reference
-- <field>_get(<entity>) (dd_computed_column_name, 0120_dd_formats.sql). For
-- that name these are refused:
--   * <x>_label and <x>_url, which the generator gives the label and url
--     functions of reference and file fields added later;
--   * the name of any function in pg_catalog, which an exact-match overload on
--     the entity's row type would take over wherever the search_path reaches
--     public: a filter named has_table_privilege would answer that call for
--     the entity's rows;
--   * the name of any other function in public, unless it is a function of the
--     same kind (dd_is_filter_function, dd_is_multi_reference_function), so
--     fields of the same name and format on several entities are overloads of
--     one another.
-- A filter and a multi-reference cannot share a function: a field name may
-- not end in _get (91105). And a filter's name starts with is_, has_ or
-- filter_ (90928), which no table name may (reserve_table_namespace), so no
-- generated function shares a table's name.
CREATE OR REPLACE FUNCTION common.zz_validate_filter_field()
RETURNS TRIGGER AS $fn$
DECLARE
    v_format  TEXT;
    v_kind    TEXT;
    v_rule    TEXT;
    v_problem TEXT;
    v_column  TEXT;
BEGIN
    -- A table rename cascades to fields.table_name and changes nothing else.
    IF TG_OP = 'UPDATE'
       AND current_setting('dd.table_rename', TRUE) IS NOT DISTINCT FROM OLD.table_name || ':' || NEW.table_name THEN
        RETURN NEW;
    END IF;

    -- The format without a column the row is about: a filter definition goes
    -- with the format filter alone, so a definition on any other field is a
    -- filter's problem too.
    IF NEW.format = 'filter' OR NEW.filter <> '{}'::jsonb
       OR (TG_OP = 'UPDATE' AND OLD.format = 'filter') THEN
        v_format := 'filter';
        v_kind := 'a filter field';
    ELSIF NEW.format = 'multi-reference' OR (TG_OP = 'UPDATE' AND OLD.format = 'multi-reference') THEN
        v_format := 'multi-reference';
        v_kind := 'a multi-reference';
    ELSE
        RETURN NEW;
    END IF;
    v_column := common.dd_computed_column_name(v_format, NEW.field_name);

    IF NEW.format = v_format THEN
        SELECT c ->> 'name' INTO v_rule
          FROM entities e, jsonb_array_elements(e.computed_fields) c
         WHERE e.table_name = NEW.table_name
           AND c ->> 'name' IN (NEW.field_name,
                                CASE WHEN v_format = 'multi-reference' THEN NEW.field_name || '_set' END)
         ORDER BY c ->> 'name'
         LIMIT 1;
    END IF;

    IF TG_OP = 'UPDATE' AND (OLD.format = v_format) <> (NEW.format = v_format) THEN
        v_problem := format('the format %s is set when the field is created and never changed', v_format);
    ELSIF NEW.format <> v_format THEN
        -- Only a filter definition on a field of another format gets here.
        v_problem := 'a filter definition needs the format filter';
    ELSIF v_format = 'filter'
          AND (NOT (NEW.filter ? 'filter') OR NEW.filter - 'filter' <> '{}'::jsonb
               OR jsonb_typeof(NEW.filter -> 'filter') NOT IN ('object', 'boolean')) THEN
        v_problem := 'the definition holds exactly the key filter, a JsonLogic rule';
    ELSIF NEW.is_pk THEN
        v_problem := v_kind || ' cannot be the key';
    ELSIF NEW.input_type = 'required' THEN
        v_problem := v_kind || ' cannot be required: its value is computed';
    ELSIF NEW.searchable THEN
        v_problem := v_kind || ' cannot be searchable: it has no column';
    ELSIF NEW.unique_value THEN
        v_problem := v_kind || ' cannot be unique';
    ELSIF NEW.rollup <> '{}'::jsonb THEN
        v_problem := v_kind || ' cannot be a rollup';
    ELSIF v_rule = NEW.field_name THEN
        v_problem := 'a computed_fields rule of the entity writes it, and a field has one derivation';
    ELSIF v_rule IS NOT NULL THEN
        v_problem := format('a computed_fields rule of the entity writes %s, its write column, which holds NULL in storage', v_rule);
    ELSIF v_column LIKE '%\_label' OR v_column LIKE '%\_url'
          OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
                      WHERE p.proname = v_column
                        AND (p.pronamespace = 'pg_catalog'::regnamespace
                             OR (p.pronamespace = 'public'::regnamespace
                                 AND NOT CASE v_format
                                             WHEN 'filter' THEN common.dd_is_filter_function(p.oid)
                                             ELSE common.dd_is_multi_reference_function(p.oid)
                                         END))) THEN
        v_problem := format('the name %s is taken by a function, or reserved for one the data dictionary generates', v_column);
    ELSIF v_format = 'multi-reference' THEN
        IF trim(coalesce(NEW.default_value, '')) <> '' THEN
            v_problem := 'a multi-reference has no default';
        ELSIF NEW.reference_delete_mode <> '' THEN
            v_problem := 'a multi-reference takes no delete mode: the parent fields of its junction decide what a delete does';
        ELSIF EXISTS (SELECT 1 FROM entities e
                       WHERE e.table_name = NEW.table_name AND e.label_parent = NEW.field_name) THEN
            v_problem := 'the label_parent of the entity names it, and it is no reference';
        ELSIF (TG_OP = 'INSERT' OR OLD.field_name <> NEW.field_name)
              AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                            JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
                           WHERE c.relnamespace = 'public'::regnamespace
                             AND c.relname = NEW.table_name
                             AND a.attname = NEW.field_name || '_set'
                             AND a.attnum > 0 AND NOT a.attisdropped) THEN
            v_problem := format('the column %s_set, which would be its write column, exists already', NEW.field_name);
        ELSE
            v_problem := common.dd_multi_reference_owner_problem(NEW.table_name);
        END IF;
    END IF;

    IF v_problem IS NULL AND v_format = 'filter' AND NEW.format = 'filter'
       AND NOT common.dd_is_filter_name(NEW.field_name)
       AND (TG_OP = 'INSERT' OR NEW.field_name <> OLD.field_name) THEN
        RAISE EXCEPTION 'Filter ${field_name} on ${table} must be named starting with "is_", "has_" or "filter_"'
            USING ERRCODE = '90928',
                  HINT = jsonb_build_object(
                      'hint', 'Name it is_${field_name}, has_${field_name} or filter_${field_name}; its title stays free.',
                      'table', NEW.table_name, 'field_name', NEW.field_name)::text;
    END IF;

    IF v_problem IS NOT NULL AND v_format = 'filter' THEN
        RAISE EXCEPTION 'Filter ${field_name} on ${table} has an invalid definition: ${problem}'
            USING ERRCODE = '90925',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'problem', v_problem)::text;
    ELSIF v_problem IS NOT NULL THEN
        RAISE EXCEPTION 'Multi-reference ${field_name} on ${table} has an invalid definition: ${problem}'
            USING ERRCODE = '91104',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'problem', v_problem)::text;
    END IF;

    -- ctype is what tells a client the database computes the value, so it
    -- renders a visible filter field disabled, as a rollup or computed one.
    IF NEW.format = 'filter' THEN
        NEW.ctype := 'filter';
    END IF;
    RETURN NEW;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.zz_validate_filter_field() IS
'BEFORE INSERT OR UPDATE trigger function on fields, for the formats without a column: validates the filter definition of a field of format filter (90925), refuses a definition on any other field and a format change into or out of filter, and derives ctype filter; refuses the same properties on a field of format multi-reference, and a default, a delete mode, the entity''s label_parent naming it, a format change into or out of it, an entity that is not a plain entity and a write column that exists already (91104). Both refuse a name a function has for the column the field generates (dd_computed_column_name) and a computed rule writing the field. A filter is named starting with is_, has_ or filter_ (90928, on INSERT and on a rename). The rule is compiled by rebuild_entity_filter_functions, the multi-reference objects are generated by rebuild_entity_multi_references, both at the end of the statement.';

CREATE OR REPLACE TRIGGER zz_validate_filter_field
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.zz_validate_filter_field();

-- Names ending in _get and _set are the read and write columns of the
-- multi-references (<field>_get, <field>_set), which have no fields row: a
-- field of such a name would take the column of a multi-reference added later,
-- or have its own column taken for one. Refused when a field is created and when it is renamed, for every
-- role, unlike the "_" prefix of reserve_field_namespace, so ensure_entities
-- cannot create one either. A field that has the name already keeps it.
CREATE OR REPLACE FUNCTION common.reserve_field_set_suffix()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF NEW.field_name ~ '_(get|set)$'
       AND (TG_OP = 'INSERT' OR NEW.field_name <> OLD.field_name) THEN
        RAISE EXCEPTION 'Field name ${field_name} is reserved: a name ending in "_get" or "_set" is the read or write column of a multi-reference'
            USING ERRCODE = '91105',
                  HINT = jsonb_build_object(
                      'hint', 'Name the field ${base}: a multi-reference ${base} is read as ${base}_get and written as ${base}_set.',
                      'field_name', NEW.field_name, 'table', NEW.table_name,
                      'base', regexp_replace(NEW.field_name, '_(get|set)$', ''))::text;
    END IF;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.reserve_field_set_suffix() IS
'Trigger function that refuses a field name ending in "_get" or "_set", the read and write columns of a multi-reference (91105): on INSERT and on a rename. Nobody is exempt.';

REVOKE EXECUTE ON FUNCTION common.reserve_field_set_suffix() FROM PUBLIC;

CREATE OR REPLACE TRIGGER a_field_name_set_suffix_trigger
    BEFORE INSERT OR UPDATE OF field_name ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.reserve_field_set_suffix();

COMMENT ON TRIGGER a_field_name_set_suffix_trigger ON fields IS
'Refuses creating a field, or renaming one, under a name ending in "_get" or "_set", which are reserved for the read and write columns of multi-references.';

-- BEFORE DELETE. A field that a reference_table of <table>:<field> filters by
-- cannot go: stripping the filter would widen what
-- the lookup offers (inactive users offered again) without anyone deciding it,
-- and keeping it would name nothing. The references are those whose entity is
-- the field's own or one below it, which carry the field. Mirrors 90260 in
-- delete_dd_table and a_rollup_field_delete_guard (0440_rollup.sql): the joins
-- on entities and modules leave out a dependent whose entity or module row is
-- already gone, which is an entity or module delete taking both sides along.
-- A format change needs no guard here: boolean is the only format with a
-- BOOLEAN column, so 90223 refuses a change away from it on a managed entity,
-- and 90925 keeps filter write-once. On an unmanaged entity the format may
-- change, so the guard reads every field, not only booleans and filters.
-- A multi-reference is left out: its field part names the junction field that
-- holds its values, not a filter, and the rebuild at the end of the statement
-- refuses the delete of that field with 91103, as it does every change of the
-- junction that breaks the multi-reference.
CREATE OR REPLACE FUNCTION common.a_reference_filter_guard()
RETURNS TRIGGER AS $fn$
DECLARE
    v_deps TEXT;
BEGIN
    SELECT string_agg(f.table_name || '.' || f.field_name, ', ' ORDER BY f.table_name, f.field_name)
      INTO v_deps
      FROM fields f
      JOIN entities d ON d.table_name = f.table_name
      JOIN modules m ON m.id = d.module_id
     WHERE common.dd_reference_filter(f.reference_table) = OLD.field_name
       AND f.format <> 'multi-reference'
       AND common.dd_reference_target(f.reference_table) IN (
               SELECT OLD.table_name
               UNION ALL
               SELECT x.table_name FROM common.dd_descendants(OLD.table_name) x);
    IF v_deps IS NOT NULL THEN
        RAISE EXCEPTION 'Field ${field_name} on ${table} cannot be deleted while ${fields} filter by it'
            USING ERRCODE = '91102',
                  HINT = jsonb_build_object('table', OLD.table_name, 'field_name', OLD.field_name,
                                            'fields', v_deps,
                                            'hint', 'Remove the filter from those fields first.')::text;
    END IF;
    RETURN OLD;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.a_reference_filter_guard() IS
'BEFORE DELETE trigger function on fields: refuses (91102) deleting a field that the reference_table of a reference or parent field filters by (<table>:<field>), unless that field''s entity or module is already being deleted.';

CREATE OR REPLACE TRIGGER a_reference_filter_guard
    BEFORE DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.a_reference_filter_guard();

-- =====================================================
-- LIFECYCLE WIRING  (zzz_ names → fire AFTER the structural DD triggers)
-- =====================================================
-- One generator, driven by the same metadata get_schema reads, kept in sync by lightweight AFTER
-- triggers rather than by editing the structural trigger functions.
-- No file defines these triggers and functions; dropping them leaves a
-- database that has them with one set of function-column triggers.
DROP TRIGGER IF EXISTS zzz_label_fn_entity_insert_trigger ON entities;
DROP TRIGGER IF EXISTS zzz_label_fn_entity_update_trigger ON entities;
DROP TRIGGER IF EXISTS zzz_label_fn_field_insert_trigger ON fields;
DROP TRIGGER IF EXISTS zzz_label_fn_field_delete_trigger ON fields;
DROP TRIGGER IF EXISTS zzz_label_fn_field_update_trigger ON fields;
DROP FUNCTION IF EXISTS dd_label_fn_sync_entity();
DROP FUNCTION IF EXISTS dd_label_fn_sync_field();
DROP FUNCTION IF EXISTS rebuild_entity_label_functions(TEXT);

CREATE OR REPLACE FUNCTION common.dd_function_columns_sync_entity()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND OLD.table_name IS DISTINCT FROM NEW.table_name THEN
        -- Table rename: rebuild self under the new name, and every entity whose generated bodies
        -- hard-code the old name (reference_table already cascaded to the new name by then).
        PERFORM common.rebuild_entity_function_columns(NEW.table_name);
        PERFORM common.rebuild_entity_function_columns(s.t)
          FROM (SELECT DISTINCT table_name AS t FROM fields WHERE common.dd_reference_target(reference_table) = NEW.table_name) s;
    ELSE
        PERFORM common.rebuild_entity_function_columns(NEW.table_name);
    END IF;
    -- An entity made managed gets the columns its filters read only now.
    PERFORM common.rebuild_entity_filter_functions(NEW.table_name);
    -- The multi-references of the entity, and of the entities that read
    -- through it as a junction: a rename regenerates what names it, and a
    -- change of entity_type or managed that breaks a multi-reference is
    -- refused there (91103, 91104). An is_a or has_a entity new below an entity
    -- with multi-references makes that entity no plain entity, which its
    -- rebuild refuses (91104).
    PERFORM common.dd_rebuild_multi_references(ARRAY[NEW.table_name]);
    IF TG_OP = 'INSERT' AND NEW.id_refentity IS NOT NULL THEN
        PERFORM common.rebuild_entity_multi_references(NEW.id_refentity);
    END IF;
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION common.dd_function_columns_sync_field()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_marked BOOLEAN;
BEGIN
    -- Skip the rebuild when the new field cannot change a generated body: it
    -- emits DDL per reference and file field, on every field insert. A file
    -- field gets its <f>_url, and a real column named <f>_url replaces it. Miss a case and
    -- nothing raises - a stale <fk>_label keeps answering with the old body.
    -- With two or more parent fields the table may be a junction by the
    -- fallback test of dd_is_junction(), which shapes its labels, and any new
    -- field can change that. The count reads the parent fields only, where
    -- dd_is_junction() reads every field.
    -- Pinned by 0670_test_composed_labels.sql.
    IF TG_OP = 'INSERT' AND NOT (
            common.dd_is_fk_format(NEW.format)
         OR NEW.format = 'file'
         OR EXISTS (SELECT 1 FROM fields f
                     WHERE f.table_name = NEW.table_name
                       AND f.format = 'file'
                       AND f.field_name || '_url' = NEW.field_name)
         OR EXISTS (SELECT 1 FROM entities e
                     WHERE e.table_name = NEW.table_name
                       AND (e.label_column = NEW.field_name
                         OR NULLIF(e.label_parent, '') = NEW.field_name))
         OR (SELECT count(*) FROM fields f
              WHERE f.table_name = NEW.table_name
                AND f.format = 'parent') >= 2
         OR EXISTS (SELECT 1 FROM fields f
                     WHERE f.table_name = NEW.table_name
                       AND common.dd_is_fk_format(f.format)
                       AND f.reference_table <> ''
                       AND f.field_name || '_label' = NEW.field_name))
    THEN
        RETURN NULL;
    END IF;

    v_marked := common.dd_generated_ddl_begin();

    -- A renamed field may be read by the filters of its entity and of the
    -- entities below it, whose views show it. PostgreSQL carried the rename
    -- into their functions' bodies; the definitions follow here, before the
    -- rebuild compiles them again. The UPDATE runs these triggers for those
    -- rows in turn.
    IF TG_OP = 'UPDATE' AND OLD.field_name <> NEW.field_name THEN
        UPDATE fields f
           SET filter = jsonb_set(f.filter, '{filter}',
                                  common.jsonlogic_to_sql_condition_rename_var(f.filter -> 'filter', OLD.field_name, NEW.field_name))
         WHERE f.format = 'filter'
           AND f.table_name IN (SELECT NEW.table_name
                                UNION ALL
                                SELECT d.table_name FROM common.dd_descendants(NEW.table_name) d)
           AND common.jsonlogic_to_sql_condition_rename_var(f.filter -> 'filter', OLD.field_name, NEW.field_name)
               IS DISTINCT FROM f.filter -> 'filter';
    END IF;

    -- A filter function is named after its field, so the rebuild cannot tell
    -- an old one from a function of somebody else: the one of a renamed or
    -- deleted filter field goes here, by its old name, on the entity and on
    -- every entity below it, whose views inherit it. Before the family refresh
    -- at the end of the statement looks for objects on those views that the
    -- data dictionary did not generate (90256), where it would no longer find
    -- the field that explains it.
    IF OLD.format = 'filter' AND (TG_OP = 'DELETE' OR OLD.field_name <> NEW.field_name) THEN
        PERFORM common.dd_drop_filter_function(OLD.table_name, OLD.field_name);
    END IF;

    -- The same for a multi-reference: its read function goes by its old name,
    -- its write column is dropped or renamed with it, and the write triggers,
    -- which name the column, go first; the rebuild at the end of the statement
    -- generates the function and the triggers of what remains.
    IF OLD.format = 'multi-reference' AND (TG_OP = 'DELETE' OR OLD.field_name <> NEW.field_name) THEN
        PERFORM common.dd_drop_multi_reference(OLD.table_name, OLD.field_name,
                                        CASE WHEN TG_OP = 'UPDATE' THEN NEW.field_name END);
    END IF;

    PERFORM common.rebuild_entity_function_columns(COALESCE(NEW.table_name, OLD.table_name));

    PERFORM common.dd_generated_ddl_end(v_marked);
    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION common.dd_function_columns_sync_entity() IS
'Trigger function that regenerates the entity''s function columns (_label, <fk>_label, attached_to_label, <f>_url, filters) after an entities row changes, by calling rebuild_entity_function_columns and rebuild_entity_filter_functions, and the multi-reference objects of the entity, of the entities that read through it and, for a new is_a or has_a entity, of its base (rebuild_entity_multi_references).';
COMMENT ON FUNCTION common.dd_function_columns_sync_field() IS
'Trigger function that regenerates the owning entity''s label and url function columns after a fields row changes, by calling rebuild_entity_function_columns, after rewriting the filters that read a renamed field, dropping the function of a renamed or deleted filter field, and dropping the objects named after a renamed or deleted multi-reference (dd_drop_multi_reference). An INSERT that cannot change a generated body skips the rebuild. The filter functions are generated at the end of the statement (apply_field_searchable_change), the multi-reference objects there too (dd_rebuild_multi_references).';

CREATE OR REPLACE TRIGGER zzz_function_columns_entity_insert_trigger
    AFTER INSERT ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_function_columns_sync_entity();

CREATE OR REPLACE TRIGGER zzz_function_columns_entity_update_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.table_name   IS DISTINCT FROM NEW.table_name
       OR OLD.label_parent IS DISTINCT FROM NEW.label_parent
       OR OLD.entity_type  IS DISTINCT FROM NEW.entity_type
       OR OLD.label_column IS DISTINCT FROM NEW.label_column
       OR OLD.managed      IS DISTINCT FROM NEW.managed)
    EXECUTE FUNCTION common.dd_function_columns_sync_entity();

CREATE OR REPLACE TRIGGER zzz_function_columns_field_insert_trigger
    AFTER INSERT ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_function_columns_sync_field();

CREATE OR REPLACE TRIGGER zzz_function_columns_field_delete_trigger
    AFTER DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_function_columns_sync_field();

CREATE OR REPLACE TRIGGER zzz_function_columns_field_update_trigger
    AFTER UPDATE ON fields
    FOR EACH ROW
    WHEN (OLD.field_name      IS DISTINCT FROM NEW.field_name
       OR OLD.format          IS DISTINCT FROM NEW.format
       OR common.dd_reference_target(OLD.reference_table) IS DISTINCT FROM common.dd_reference_target(NEW.reference_table))
    EXECUTE FUNCTION common.dd_function_columns_sync_field();

REVOKE EXECUTE ON FUNCTION common.rebuild_entity_function_columns(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.reserve_field_namespace() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.validate_label_parent() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.zz_validate_filter_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.a_reference_filter_guard() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_function_columns_sync_entity() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_function_columns_sync_field() FROM PUBLIC;
-- Pure predicates: off PUBLIC (TEST 2.2) but available to the request role.
REVOKE EXECUTE ON FUNCTION common.dd_is_junction(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_spine_parent(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_is_junction(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_spine_parent(TEXT) TO semantius_user;
