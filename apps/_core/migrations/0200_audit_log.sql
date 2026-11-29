-- =====================================================
-- AUDIT LOG SYSTEM - functions, triggers, policies
-- =====================================================
-- Repeatable. The schema and tables are in 0190_audit_log.once.sql.

-- =====================================================
-- STEP 4: Helper function to compute record_id from primary key
-- =====================================================

CREATE OR REPLACE FUNCTION audit.primary_key_columns(entity_oid OID)
    RETURNS TEXT[]
    STABLE
    SECURITY DEFINER
    SET search_path = ''
    LANGUAGE sql
AS $$
    SELECT
        COALESCE(
            array_agg(pa.attname::TEXT ORDER BY pa.attnum),
            ARRAY[]::TEXT[]
        )
    FROM
        pg_index pi
        JOIN pg_attribute pa
            ON pi.indrelid = pa.attrelid
            AND pa.attnum = ANY(pi.indkey)
    WHERE
        indrelid = $1
        AND indisprimary
$$;

COMMENT ON FUNCTION audit.primary_key_columns IS
'Returns the column names that form the primary key of a table, identified by OID.';

-- VOLATILE: a table without a primary key gets a random id per row. SET search_path
-- keeps this function from being inlined, so the label costs no plan quality.
CREATE OR REPLACE FUNCTION audit.to_record_id(entity_oid OID, pkey_cols TEXT[], rec JSONB)
    RETURNS UUID
    VOLATILE
    LANGUAGE sql
    SET search_path = public, pg_temp
AS $$
    SELECT
        CASE
            WHEN rec IS NULL THEN NULL
            WHEN pkey_cols = ARRAY[]::TEXT[] THEN gen_random_uuid()
            ELSE (
                SELECT
                    md5(
                        (jsonb_build_array(to_jsonb($1)) || jsonb_agg($3 ->> key_))::TEXT
                    )::UUID
                FROM
                    unnest($2) x(key_)
            )
        END
$$;

COMMENT ON FUNCTION audit.to_record_id IS
'Computes a deterministic UUID from a table OID and primary key values, enabling
indexed lookup of a record''s full version history.';

-- Helper: extract primary key value as text from a jsonb record
CREATE OR REPLACE FUNCTION audit.extract_record_pk(pkey_cols TEXT[], rec JSONB)
    RETURNS TEXT
    STABLE
    LANGUAGE sql
    SET search_path = public, pg_temp
AS $$
    SELECT
        CASE
            WHEN rec IS NULL THEN ''
            WHEN pkey_cols = ARRAY[]::TEXT[] THEN ''
            WHEN array_length(pkey_cols, 1) = 1 THEN COALESCE(rec ->> pkey_cols[1], '')
            ELSE COALESCE(
                (SELECT string_agg(COALESCE(rec ->> key_, ''), ':' ORDER BY ord)
                 FROM unnest(pkey_cols) WITH ORDINALITY AS x(key_, ord)),
                ''
            )
        END
$$;

COMMENT ON FUNCTION audit.extract_record_pk IS
'Extracts the primary key value(s) from a JSONB record as a text string.
For single-column PKs, returns the value directly. For composite PKs, returns colon-separated values.';

-- Helper: safely get current user_id from JWT context, returning 0 when unavailable
--
-- CREATE OR REPLACE cannot change a return type, so a copy that still returns
-- the INTEGER of the int4 user keys is dropped first; the catalog test keeps a
-- re-run from dropping the current version.
DO $$
BEGIN
    IF (SELECT prorettype FROM pg_catalog.pg_proc
         WHERE oid = pg_catalog.to_regprocedure('audit.current_user_id()')) = 'pg_catalog.int4'::regtype THEN
        DROP FUNCTION audit.current_user_id();
    END IF;
END $$;

CREATE OR REPLACE FUNCTION audit.current_user_id()
    RETURNS BIGINT
    STABLE
    LANGUAGE plpgsql
    SET search_path = public, pg_temp
AS $$
BEGIN
    -- Derived through rbac (lazy context initialization), never read raw from
    -- the client-writable app.current_user_id setting. NULL (no authenticated
    -- user, e.g. during migrations) becomes 0.
    RETURN COALESCE(rbac.user_id_or_null(), 0);
EXCEPTION
    WHEN OTHERS THEN
        RETURN 0;
END;
$$;

COMMENT ON FUNCTION audit.current_user_id IS
'Safely returns the current JWT user_id from app context, or 0 when no JWT context is available (e.g. during migrations).';

-- =====================================================
-- STEP 5: DML audit trigger functions
-- =====================================================

CREATE OR REPLACE FUNCTION audit.insert_update_delete_trigger()
    RETURNS TRIGGER
    SECURITY DEFINER
    SET search_path = ''
    LANGUAGE plpgsql
AS $$
DECLARE
    -- TG_ARGV is NULL, not empty, when the trigger has no arguments. The audit
    -- columns the database records itself are not a change of the record:
    -- updated_at and updated_by move with every write that changed something,
    -- and created_by never moves. Who wrote a change is user_id of the log row.
    v_ignored        TEXT[] := ARRAY['updated_at', 'updated_by', 'created_by'] || COALESCE(TG_ARGV, '{}'::TEXT[]);
    record_jsonb     JSONB  := to_jsonb(NEW);
    old_record_jsonb JSONB  := to_jsonb(OLD);
    pkey_cols        TEXT[];
    record_id        UUID;
    old_record_id    UUID;
    v_record_pk      TEXT;
    v_user_id        BIGINT;
BEGIN
    -- This trigger is AFTER UPDATE only, so NEW and OLD always both exist and
    -- carry final generated values - a last_seen-only write leaves
    -- search_vector recomputed to the same value, so it drops out here too. A
    -- row that agrees with itself outside the audit columns and the ignored columns
    -- changed nothing auditable, so it is not logged: audit.enable_tracking's
    -- comment states what that means for the tables that opt a column in.
    IF (record_jsonb - v_ignored) = (old_record_jsonb - v_ignored) THEN
        RETURN NEW;
    END IF;

    pkey_cols     := audit.primary_key_columns(TG_RELID);
    record_id     := audit.to_record_id(TG_RELID, pkey_cols, record_jsonb);
    old_record_id := audit.to_record_id(TG_RELID, pkey_cols, old_record_jsonb);
    -- The CHECK constraints on audit_record_logs require both record_jsonb and
    -- old_record_jsonb for an UPDATE row, which is why this event is not
    -- folded into the statement-level triggers. COALESCE keeps the expression
    -- total rather than relying on that.
    v_record_pk := audit.extract_record_pk(pkey_cols, COALESCE(record_jsonb, old_record_jsonb));
    v_user_id := audit.current_user_id();

    INSERT INTO public.audit_record_logs(
        record_id,
        old_record_id,
        record_pk,
        op,
        user_id,
        db_role,
        is_superuser,
        client_addr,
        table_oid,
        table_schema,
        table_name,
        record,
        old_record
    )
    SELECT
        record_id,
        old_record_id,
        v_record_pk,
        TG_OP::audit.operation,
        v_user_id,
        session_user,
        current_setting('is_superuser')::BOOLEAN,
        inet_client_addr(),
        TG_RELID,
        TG_TABLE_SCHEMA,
        TG_TABLE_NAME,
        record_jsonb,
        old_record_jsonb;

    RETURN COALESCE(NEW, OLD);
END;
$$;

COMMENT ON FUNCTION audit.insert_update_delete_trigger IS
'Row-level AFTER UPDATE trigger function that logs updates to audit_record_logs.
Skips rows that change nothing outside updated_at, updated_by, created_by and its
own trigger arguments
(see audit.enable_tracking), writing no row for them. Captures the JWT user_id,
the writing connection (db_role, is_superuser, client_addr) and the primary key
value for the rows it does log. INSERT and DELETE are logged by
the statement-level functions in this schema.';

-- INSERT and DELETE are logged one statement at a time. The work the row-level
-- function repeats per row - the catalog lookup for the primary key columns and
-- the resolution of the acting user - is constant for the whole statement, and
-- the rows themselves arrive as a set that can be inserted with a single
-- INSERT ... SELECT.
--
-- UPDATE is row-level. An update log entry carries the before
-- and after image of the same row, and the CHECK constraints on
-- audit_record_logs require both. A transition table is an unordered set whose
-- only join key is the primary key - which is exactly what old_record_id exists
-- to track changing. entities.table_name is a primary key that rename_dd_table
-- rewrites, and entities is audited, so pairing the two images by key would
-- silently attach the wrong before-image to a renamed row in a table whose whole
-- purpose is evidence.
--
-- new_rows and old_rows below are transition tables: ephemeral named relations
-- resolved from the query environment, not through search_path. They are the one
-- kind of name that cannot be schema-qualified, which is why they appear bare in
-- functions that otherwise qualify every identifier.

CREATE OR REPLACE FUNCTION audit.insert_trigger()
    RETURNS TRIGGER
    SECURITY DEFINER
    SET search_path = ''
    LANGUAGE plpgsql
AS $$
DECLARE
    pkey_cols TEXT[] = audit.primary_key_columns(TG_RELID);
    v_user_id BIGINT = audit.current_user_id();
BEGIN
    INSERT INTO public.audit_record_logs(
        record_id,
        old_record_id,
        record_pk,
        op,
        user_id,
        db_role,
        is_superuser,
        client_addr,
        table_oid,
        table_schema,
        table_name,
        record,
        old_record
    )
    SELECT
        audit.to_record_id(TG_RELID, pkey_cols, to_jsonb(r)),
        NULL,
        audit.extract_record_pk(pkey_cols, to_jsonb(r)),
        'INSERT'::audit.operation,
        v_user_id,
        session_user,
        current_setting('is_superuser')::BOOLEAN,
        inet_client_addr(),
        TG_RELID,
        TG_TABLE_SCHEMA,
        TG_TABLE_NAME,
        to_jsonb(r),
        NULL
    FROM new_rows r;

    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION audit.insert_trigger IS
'Statement-level AFTER INSERT trigger function that logs every inserted row to
audit_record_logs in one statement. Captures the JWT user_id, the writing
connection (db_role, is_superuser, client_addr) and the primary key value.';

CREATE OR REPLACE FUNCTION audit.delete_trigger()
    RETURNS TRIGGER
    SECURITY DEFINER
    SET search_path = ''
    LANGUAGE plpgsql
AS $$
DECLARE
    pkey_cols TEXT[] = audit.primary_key_columns(TG_RELID);
    v_user_id BIGINT = audit.current_user_id();
BEGIN
    INSERT INTO public.audit_record_logs(
        record_id,
        old_record_id,
        record_pk,
        op,
        user_id,
        db_role,
        is_superuser,
        client_addr,
        table_oid,
        table_schema,
        table_name,
        record,
        old_record
    )
    SELECT
        NULL,
        audit.to_record_id(TG_RELID, pkey_cols, to_jsonb(r)),
        audit.extract_record_pk(pkey_cols, to_jsonb(r)),
        'DELETE'::audit.operation,
        v_user_id,
        session_user,
        current_setting('is_superuser')::BOOLEAN,
        inet_client_addr(),
        TG_RELID,
        TG_TABLE_SCHEMA,
        TG_TABLE_NAME,
        NULL,
        to_jsonb(r)
    FROM old_rows r;

    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION audit.delete_trigger IS
'Statement-level AFTER DELETE trigger function that logs every deleted row to
audit_record_logs in one statement. Captures the JWT user_id, the writing
connection (db_role, is_superuser, client_addr) and the primary key value.';

CREATE OR REPLACE FUNCTION audit.truncate_trigger()
    RETURNS TRIGGER
    SECURITY DEFINER
    SET search_path = ''
    LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO public.audit_record_logs(
        op,
        user_id,
        db_role,
        is_superuser,
        client_addr,
        table_oid,
        table_schema,
        table_name
    )
    SELECT
        TG_OP::audit.operation,
        audit.current_user_id(),
        session_user,
        current_setting('is_superuser')::BOOLEAN,
        inet_client_addr(),
        TG_RELID,
        TG_TABLE_SCHEMA,
        TG_TABLE_NAME;

    RETURN COALESCE(OLD, NEW);
END;
$$;

COMMENT ON FUNCTION audit.truncate_trigger IS
'Statement-level AFTER trigger function that logs TRUNCATE operations to
audit_record_logs, with the JWT user_id and the writing connection.';

-- =====================================================
-- STEP 6: Enable/disable audit tracking functions
-- =====================================================

CREATE OR REPLACE FUNCTION audit.enable_tracking(target_table REGCLASS, p_ignored_columns TEXT[] DEFAULT '{}')
    RETURNS VOID
    VOLATILE
    SECURITY DEFINER
    SET search_path = ''
    LANGUAGE plpgsql
AS $$
DECLARE
    -- The four trigger names are fixed literals rather than derived from the
    -- table name. That is what makes renaming an audited table free: the
    -- triggers follow the table and nothing has to be rebuilt.
    --
    -- audit_i and audit_d carry a REFERENCING clause, so they must be dropped
    -- and recreated rather than replaced when their shape changes; CREATE
    -- TRIGGER without OR REPLACE fails loudly on a name that already exists,
    -- which is what the existence checks below are for.
    statement_ins TEXT = format('
        CREATE TRIGGER audit_i
            AFTER INSERT
            ON %s
            REFERENCING NEW TABLE AS new_rows
            FOR EACH STATEMENT
            EXECUTE FUNCTION audit.insert_trigger();',
        $1
    );
    -- Each ignored column becomes its own quoted trigger argument (TG_ARGV
    -- inside audit.insert_update_delete_trigger), via %L so a name needing
    -- escaping cannot break the statement. Empty when p_ignored_columns is
    -- empty, which leaves the call as audit.insert_update_delete_trigger()
    -- with no arguments.
    v_ignored_args TEXT = COALESCE(
        (SELECT string_agg(quote_literal(c), ', ') FROM unnest(p_ignored_columns) AS c),
        ''
    );
    statement_upd TEXT = format('
        CREATE TRIGGER audit_i_u_d
            AFTER UPDATE
            ON %s
            FOR EACH ROW
            EXECUTE FUNCTION audit.insert_update_delete_trigger(%s);',
        $1, v_ignored_args
    );
    statement_del TEXT = format('
        CREATE TRIGGER audit_d
            AFTER DELETE
            ON %s
            REFERENCING OLD TABLE AS old_rows
            FOR EACH STATEMENT
            EXECUTE FUNCTION audit.delete_trigger();',
        $1
    );
    statement_stmt TEXT = format('
        CREATE TRIGGER audit_t
            AFTER TRUNCATE
            ON %s
            FOR EACH STATEMENT
            EXECUTE FUNCTION audit.truncate_trigger();',
        $1
    );
    pkey_cols TEXT[] = audit.primary_key_columns($1);
    v_has_row_trigger BOOLEAN;
BEGIN
    IF pkey_cols = ARRAY[]::TEXT[] THEN
        RAISE EXCEPTION 'Table ${table} cannot be audited because it has no primary key'
            USING ERRCODE = '90601',
                  HINT = jsonb_build_object('table', $1)::text;
    END IF;

    -- audit_i_u_d is the UPDATE trigger. A trigger of that name that also fires
    -- on INSERT or DELETE would log those events a second time once audit_i and
    -- audit_d are present, so it is dropped and rebuilt narrow rather than
    -- accepted as already there. Bits 0x04 INSERT and 0x08 DELETE, tested
    -- together: either one is enough to double-log.
    v_has_row_trigger := EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid = $1 AND tgname = 'audit_i_u_d');

    IF v_has_row_trigger AND EXISTS(
        SELECT 1 FROM pg_trigger
        WHERE tgrelid = $1 AND tgname = 'audit_i_u_d'
          AND (tgtype & 12) <> 0
    ) THEN
        EXECUTE format('DROP TRIGGER audit_i_u_d ON %s', $1);
        v_has_row_trigger := FALSE;
    END IF;

    -- The checks below are name-only: a trigger already present is left exactly
    -- as it is. Changing the shape of audit_i, audit_d or audit_t therefore
    -- reaches only tables that do not yet carry it; an existing table needs
    -- disable_tracking() first.
    IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid = $1 AND tgname = 'audit_i') THEN
        EXECUTE statement_ins;
    END IF;

    IF NOT v_has_row_trigger THEN
        EXECUTE statement_upd;
    END IF;

    IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid = $1 AND tgname = 'audit_d') THEN
        EXECUTE statement_del;
    END IF;

    IF NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid = $1 AND tgname = 'audit_t') THEN
        EXECUTE statement_stmt;
    END IF;
END;
$$;

COMMENT ON FUNCTION audit.enable_tracking IS
'Creates audit triggers on the given table: audit_i and audit_d statement-level for
INSERT and DELETE, audit_i_u_d row-level for UPDATE, audit_t for truncate.
Raises an exception if the table has no primary key. p_ignored_columns names
columns whose change alone (alongside updated_at, updated_by and created_by,
always ignored) does not make
an UPDATE auditable: a row that changes only those columns writes no audit row
at all, on this or any other table - a genuine no-op UPDATE always writes none,
listed columns or not.';

CREATE OR REPLACE FUNCTION audit.disable_tracking(target_table REGCLASS)
    RETURNS VOID
    VOLATILE
    SECURITY DEFINER
    SET search_path = ''
    LANGUAGE plpgsql
AS $$
DECLARE
    v_name TEXT;
BEGIN
    FOREACH v_name IN ARRAY ARRAY['audit_i', 'audit_i_u_d', 'audit_d', 'audit_t']
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS %I ON %s', v_name, $1);
    END LOOP;
END;
$$;

COMMENT ON FUNCTION audit.disable_tracking IS
'Removes all audit triggers (audit_i, audit_i_u_d, audit_d, audit_t) from the given table.';

-- =====================================================
-- STEP 7: DDL event trigger function and event trigger
-- =====================================================

-- Scoped DDL audit. SECURITY DEFINER because the function calls
-- audit.current_user_id(), which is revoked from PUBLIC: without it the
-- request role cannot run any DDL at all, not even CREATE TEMP TABLE. The five
-- other trigger functions in this file that write an audit row
-- (insert_update_delete_trigger, insert_trigger, delete_trigger,
-- truncate_trigger and log_drop_event) are definers as well, and so is
-- manage_audit_log; audit.assert_audit_entity_stays_unmanaged, which writes
-- nothing and only refuses a change, is not.
--
-- The scope is the schema, not the command. track_ddl_changes below carries no
-- WHEN TAG clause: a command is audited when it touches one of the five
-- schemas, whatever it is called. A tag allowlist could only ever be a guess at
-- which commands matter, and a command type nobody thought to enumerate would
-- pass through an evidence table leaving nothing behind.
--
-- Four filters, in the order they are applied:
--   1. a family rebuild - every event while audit.generated_ddl holds a row
--      for this transaction, i.e. while dd_refresh_family (0160_dd_functions.sql)
--      regenerates an is_a/has_a family's views, routines and triggers. That
--      DDL follows from the change that caused it, which is logged; the GRANT
--      and REVOKE events among it carry no identity, so a shape filter like
--      filter 4 could not reach them. The table is the owner's alone
--      (0190_audit_log.once.sql says why that matters). This filter is checked
--      once per event, before the loop over pg_event_trigger_ddl_commands(),
--      and returns early; the other three filters act per object, inside the
--      loop.
--   2. in_extension - objects an extension script created belong to that
--      extension, not to this database's schema history.
--   3. schema scope - only the schemas Semantius owns are evidence. DDL in a
--      foreign schema, and temp objects (reported as schema 'pg_temp' here,
--      'pg_temp_N' in the catalog), are not ours to record. A NULL
--      schema_name is deliberately NOT filtered: GRANT, REVOKE and ALTER
--      DEFAULT PRIVILEGES report no schema, no classid, no objid and no object
--      identity - there is nothing to scope them by - and dropping them would
--      throw away the privilege history this table exists to keep. CREATE
--      SCHEMA also reports no schema (its identity is the new schema's name),
--      so creating a schema is always logged, foreign ones included.
--   4. generated label companions - rebuild_entity_label_functions (0180_managed_enable.sql)
--      drops and recreates the whole set of <name>_label(rowtype) functions on
--      any field edit, so these events are churn, not history. This reaches
--      only the CREATE/ALTER FUNCTION and COMMENT events: the matching GRANT
--      and REVOKE events carry a NULL object_identity, so roughly half the
--      churn is unfilterable by any predicate this function can see.
--      A generated companion is recognized by its argument - one parameter,
--      typed as the row type of a registered entity - not by its name alone,
--      so a hand-written function whose name ends in _label is audited like
--      any other. public.snake_to_label(text) is one and would otherwise be
--      lost. An entity whose name needs quoting is audited too, because the
--      quotes travel into the identity and match no table_name; no such entity
--      exists today.
--
-- Two limitations, both accepted:
--   - GRANT and REVOKE, kept for the reason filter 3 gives, cannot be
--     recognized as label churn either, and on the extension install path their
--     query_text is only the migrate() call that issued them. Recovering the
--     target from the DDL text was considered and declined: that is a parser
--     for an open-ended grammar, feeding an evidence table.
--   - Dropping a schema is logged too, by the sibling below, for the reason
--     filter 3 gives for creating one and with the same consequence.
--
-- Drops never reach this function: pg_event_trigger_ddl_commands() returns no
-- rows for them whatever the tag, which is why audit.log_drop_event exists.
-- query_text is bounded: current_query() is the entire migration script for
-- script-driven DDL, stored once per event.
CREATE OR REPLACE FUNCTION audit.log_ddl_event()
RETURNS event_trigger
SECURITY DEFINER
SET search_path = ''
LANGUAGE plpgsql AS $$
DECLARE
    obj RECORD;
    v_user_id BIGINT;
BEGIN
    IF to_regclass('audit.generated_ddl') IS NOT NULL
       AND EXISTS (SELECT 1 FROM audit.generated_ddl g
                    WHERE g.transaction_id = pg_catalog.pg_current_xact_id_if_assigned()) THEN
        RETURN;
    END IF;
    v_user_id := audit.current_user_id();
    FOR obj IN SELECT * FROM pg_event_trigger_ddl_commands() LOOP
        CONTINUE WHEN obj.in_extension;
        CONTINUE WHEN obj.schema_name IS NOT NULL
                  AND (starts_with(obj.schema_name, 'pg_temp')
                       OR obj.schema_name NOT IN ('public', 'common', 'rbac', 'audit', 'pgmq'));
        -- The name alone is not enough. A generated companion is
        -- <field>_label(<entity rowtype>) - or plain _label for the composed
        -- record label, or <field>_url for a file field's signed download URL
        -- - so what identifies it is its argument: one parameter,
        -- typed as the row type of a registered entity. A suffix match on the
        -- name catches public.snake_to_label(text) as well, and that one is
        -- history, not churn. Bracket expressions, not backslash escapes: the
        -- body is re-parsed at first execution, so a session with
        -- standard_conforming_strings = off would otherwise turn this pattern
        -- into an invalid regexp.
        CONTINUE WHEN obj.object_type = 'function'
                  AND obj.object_identity ~ '(^|[.])[^.(]*_(label|url)[(]'
                  AND COALESCE(
                          substring(obj.object_identity from '[(](?:[^.)]+[.])?([^.)]+)[)]$')
                              IN (SELECT e.table_name FROM public.entities e),
                          FALSE);
        INSERT INTO public.audit_ddl_logs (user_id, command_tag, object_type, object_identity, query_text)
        VALUES (v_user_id, obj.command_tag, COALESCE(obj.object_type, ''), COALESCE(obj.object_identity, ''),
                left(current_query(), 8192));
    END LOOP;
END;
$$;

COMMENT ON FUNCTION audit.log_ddl_event IS
'Event trigger function that captures DDL commands and logs them to audit_ddl_logs with JWT user_id. Skips generated label companions and the DDL of an is_a/has_a family rebuild (audit.generated_ddl).';

DROP EVENT TRIGGER IF EXISTS track_ddl_changes;
CREATE EVENT TRIGGER track_ddl_changes
    ON ddl_command_end
    EXECUTE FUNCTION audit.log_ddl_event();

COMMENT ON EVENT TRIGGER track_ddl_changes IS
'Event trigger that fires after any DDL command completes, logging the change to audit_ddl_logs.';

-- The drop half of the audit. ddl_command_end reports nothing for a drop -
-- pg_event_trigger_ddl_commands() returns zero rows even when the tag is
-- DROP TABLE - so without this trigger a table can be destroyed and leave no
-- evidence at all. SECURITY DEFINER for the same reason as its sibling: the
-- request role may not write audit_ddl_logs at all - that is what makes the log
-- evidence - so the trigger has to insert as the owner or not at all. Temp
-- objects never reach the insert, because the is_temporary filter below drops
-- them first.
--
-- The first statement is a teardown guard, and it is load-bearing. A full
-- teardown drops the tables in public one at a time, in whatever order it walks
-- them, and audit_ddl_logs is one of those tables; every drop issued after it
-- is gone would otherwise fail on the insert here and leave the database half
-- torn down. The cost is that drops issued after the log table is destroyed go
-- unaudited - which is exactly the case where the audit itself is being
-- destroyed, and where a row would have nowhere to go regardless.
--
-- Five conditions decide what is recorded, each removing a specific kind of
-- churn, tested in this order. The first depends on the transaction, not on a
-- dropped object, so it is tested once, before the loop; the other four are
-- tested for each dropped object:
--   - not a family rebuild, the sibling's filter 1: dd_refresh_family drops and
--     recreates the views of a family on every field edit.
--   - original only. A DROP TABLE reports the whole dependency closure of the
--     table: measured on PostgreSQL 18, a table as plain as
--     (id serial PRIMARY KEY) reports eight objects - the table, its sequence,
--     its rowtype, its array type, the id default, the not-null constraint, the
--     primary key and its index - and a table with a text column and one more
--     index reports fourteen, the TOAST table and TOAST index included. Exactly
--     one of them, the table, is the object the operator named.
--   - not temporary. The dropped-objects record carries is_temporary directly,
--     so no pg_temp prefix test is needed here.
--   - the five schemas, or a dropped schema. DROP SCHEMA reports the schema
--     itself with a NULL schema_name, the mirror of CREATE SCHEMA, and is
--     logged for the same reason. The NULL rule must stay this narrow: DROP
--     EXTENSION also reports an original object with a NULL schema, and
--     dropping the extension has to leave every core table untouched,
--     audit_ddl_logs included, because that inertness is what makes DROP
--     EXTENSION safe to run on a database whose data is being kept.
--   - not a generated label companion. rebuild_entity_label_functions (0180_managed_enable.sql)
--     issues DROP FUNCTION IF EXISTS on every label companion on every field
--     edit; without this filter the churn the scoped audit keeps out on the
--     create side comes straight back in through this door. Same pattern and
--     same caveats as the sibling above.
CREATE OR REPLACE FUNCTION audit.log_drop_event()
RETURNS event_trigger
SECURITY DEFINER
SET search_path = ''
LANGUAGE plpgsql AS $$
DECLARE
    obj RECORD;
    v_user_id BIGINT;
BEGIN
    IF to_regclass('public.audit_ddl_logs') IS NULL THEN
        RETURN;
    END IF;
    IF to_regclass('audit.generated_ddl') IS NOT NULL
       AND EXISTS (SELECT 1 FROM audit.generated_ddl g
                    WHERE g.transaction_id = pg_catalog.pg_current_xact_id_if_assigned()) THEN
        RETURN;
    END IF;
    v_user_id := audit.current_user_id();
    FOR obj IN SELECT * FROM pg_event_trigger_dropped_objects() LOOP
        CONTINUE WHEN NOT obj.original;
        CONTINUE WHEN obj.is_temporary;
        -- COALESCE, not a bare IN: a NULL schema_name would make the whole
        -- predicate NULL, and CONTINUE WHEN NULL does not continue - the
        -- DROP EXTENSION row this filter exists to exclude would be logged.
        CONTINUE WHEN NOT (
            COALESCE(obj.schema_name, '') IN ('public', 'common', 'rbac', 'audit', 'pgmq')
            OR (obj.schema_name IS NULL AND obj.object_type = 'schema')
        );
        -- The name alone is not enough. A generated companion is
        -- <field>_label(<entity rowtype>) - or plain _label for the composed
        -- record label, or <field>_url for a file field's signed download URL
        -- - so what identifies it is its argument: one parameter,
        -- typed as the row type of a registered entity. A suffix match on the
        -- name catches public.snake_to_label(text) as well, and that one is
        -- history, not churn. Bracket expressions, not backslash escapes: the
        -- body is re-parsed at first execution, so a session with
        -- standard_conforming_strings = off would otherwise turn this pattern
        -- into an invalid regexp.
        CONTINUE WHEN obj.object_type = 'function'
                  AND obj.object_identity ~ '(^|[.])[^.(]*_(label|url)[(]'
                  AND COALESCE(
                          substring(obj.object_identity from '[(](?:[^.)]+[.])?([^.)]+)[)]$')
                              IN (SELECT e.table_name FROM public.entities e),
                          FALSE);
        INSERT INTO public.audit_ddl_logs (user_id, command_tag, object_type, object_identity, query_text)
        VALUES (v_user_id, tg_tag, COALESCE(obj.object_type, ''), COALESCE(obj.object_identity, ''),
                left(current_query(), 8192));
    END LOOP;
END;
$$;

COMMENT ON FUNCTION audit.log_drop_event IS
'Event trigger function (sql_drop) that logs dropped objects in the Semantius schemas to audit_ddl_logs with JWT user_id. Returns early once audit_ddl_logs itself is gone, so a teardown can drop the remaining tables in any order, and during an is_a/has_a family rebuild (audit.generated_ddl).';

DROP EVENT TRIGGER IF EXISTS track_ddl_drops;
CREATE EVENT TRIGGER track_ddl_drops
    ON sql_drop
    EXECUTE FUNCTION audit.log_drop_event();

COMMENT ON EVENT TRIGGER track_ddl_drops IS
'Event trigger that fires after any DROP command completes, logging the dropped objects to audit_ddl_logs.';

-- =====================================================
-- STEP 8b: The audit entities can never become managed
-- =====================================================
-- The request role may read and delete audit rows but never insert or update
-- them; that is what makes the log evidence. Setting managed = TRUE would make
-- enable_dd_table (0180_managed_enable.sql) add the standard INSERT/UPDATE policies and grant, so
-- anyone holding edit_permission could forge or rewrite entries. The flip is
-- refused here, so enable_dd_table needs no exception for these two tables.
-- 0920_test_catalog_hygiene.sql pins them as the only unmanaged entities.
CREATE OR REPLACE FUNCTION audit.assert_audit_entity_stays_unmanaged()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.managed AND NOT OLD.managed
       AND OLD.table_name IN ('audit_record_logs', 'audit_ddl_logs') THEN
        RAISE EXCEPTION 'Audit log entity ${table} cannot be managed'
            USING ERRCODE = '90602',
                  HINT = jsonb_build_object(
                      'table', OLD.table_name,
                      'hint', 'The audit logs are append-only evidence. Managing them would grant the request role INSERT and UPDATE on the log.')::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = audit, public, pg_temp;

COMMENT ON FUNCTION audit.assert_audit_entity_stays_unmanaged IS
'BEFORE UPDATE trigger on entities: refuses managed FALSE -> TRUE for audit_record_logs and audit_ddl_logs, whose append-only protection adoption would remove.';

REVOKE EXECUTE ON FUNCTION audit.assert_audit_entity_stays_unmanaged() FROM PUBLIC;

-- Scoped to the one column that can trigger adoption, so an ordinary entity
-- edit does not run it.
CREATE OR REPLACE TRIGGER assert_audit_entity_stays_unmanaged_trigger
    BEFORE UPDATE OF managed ON entities
    FOR EACH ROW
    EXECUTE FUNCTION audit.assert_audit_entity_stays_unmanaged();

COMMENT ON TRIGGER assert_audit_entity_stays_unmanaged_trigger ON entities IS
'Refuses any UPDATE that would make an audit log entity managed.';

-- =====================================================
-- STEP 9: Trigger to manage audit tracking on entity changes
-- =====================================================
-- Handles three scenarios:
--   A) INSERT: enable audit on newly created managed tables
--   B) UPDATE: toggle audit when audit_log changes, or when managed changes
--   C) Rename: audit triggers follow automatically (trigger names are stable:
--      audit_i, audit_i_u_d, audit_d, audit_t)

-- The columns the audit UPDATE trigger leaves out of its comparison, decided
-- table by table: users.last_seen is a heartbeat, and a rollup column
-- (0440_rollup.sql) is maintained by the database from the entity's child
-- records, so a child write that only moves a total is not an edit of the
-- parent record. One function for every installer of audit_i_u_d
-- (manage_audit_log here, rollup_build_guard in 0440), or a re-toggle of
-- audit_log would rebuild the trigger with a different list. The same list
-- is what rollup_build_guard hands the parent's updated_at trigger, for the
-- same reason.
CREATE OR REPLACE FUNCTION dd_audit_ignored_columns(p_table_name TEXT)
RETURNS TEXT[] AS $$
    SELECT CASE WHEN p_table_name = 'users' THEN ARRAY['last_seen'] ELSE ARRAY[]::TEXT[] END
           || COALESCE((SELECT array_agg(f.field_name ORDER BY f.field_name)
                          FROM fields f
                         WHERE f.table_name = p_table_name
                           AND f.rollup <> '{}'::jsonb),
                       ARRAY[]::TEXT[]);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION dd_audit_ignored_columns(TEXT) IS
'The columns audit_i_u_d ignores on an entity''s table: users.last_seen, and every rollup column of the entity. Shared by manage_audit_log and the rollup builder so the two never install different lists.';

REVOKE EXECUTE ON FUNCTION dd_audit_ignored_columns(TEXT) FROM PUBLIC;

-- The triggers go on the entity's physical relation. An is_a or has_a
-- entity's own part lives in <entity>_ext, so that is the table its audit_log
-- flag audits; the parts in its bases' tables are logged by their own
-- entities' flags, and a log row names the table it was written to.
CREATE OR REPLACE FUNCTION manage_audit_log()
RETURNS TRIGGER AS $$
DECLARE
    v_ignored_columns TEXT[] := dd_audit_ignored_columns(NEW.table_name);
    v_rel TEXT := dd_relation(NEW.table_name, NEW.id_type);
BEGIN
    IF TG_OP = 'INSERT' THEN
        -- Enable audit on newly created managed tables with audit_log=TRUE
        IF NEW.managed AND NEW.audit_log THEN
            -- The physical table must exist (created by create_dd_table trigger)
            IF EXISTS (
                SELECT 1 FROM information_schema.tables t
                WHERE t.table_schema = 'public'
                  AND t.table_name = v_rel
            ) THEN
                PERFORM audit.enable_tracking(format('public.%I', v_rel)::REGCLASS, v_ignored_columns);
                RAISE NOTICE 'Enabled audit tracking for new table "%"', v_rel;
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        -- Case 1: audit_log toggled
        IF OLD.audit_log IS DISTINCT FROM NEW.audit_log THEN
            IF NEW.managed THEN
                IF NEW.audit_log THEN
                    PERFORM audit.enable_tracking(format('public.%I', v_rel)::REGCLASS, v_ignored_columns);
                    RAISE NOTICE 'Enabled audit tracking for table "%"', v_rel;
                ELSE
                    PERFORM audit.disable_tracking(format('public.%I', v_rel)::REGCLASS);
                    RAISE NOTICE 'Disabled audit tracking for table "%"', v_rel;
                END IF;
            END IF;
        END IF;

        -- Case 2: managed toggled to TRUE (enable_dd_table creates the physical table)
        -- The enable_table_trigger fires first; by the time this runs the table exists.
        IF OLD.managed = FALSE AND NEW.managed = TRUE AND NEW.audit_log THEN
            IF EXISTS (
                SELECT 1 FROM information_schema.tables t
                WHERE t.table_schema = 'public'
                  AND t.table_name = v_rel
            ) THEN
                PERFORM audit.enable_tracking(format('public.%I', v_rel)::REGCLASS, v_ignored_columns);
                RAISE NOTICE 'Enabled audit tracking for newly managed table "%"', v_rel;
            END IF;
        END IF;

        RETURN NEW;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION manage_audit_log IS
'AFTER INSERT/UPDATE trigger on entities: manages audit trigger lifecycle.
On INSERT, enables audit for new managed tables. On UPDATE, toggles audit
when audit_log or managed flags change.';

CREATE OR REPLACE TRIGGER manage_audit_log_trigger
    AFTER INSERT OR UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION manage_audit_log();

COMMENT ON TRIGGER manage_audit_log_trigger ON entities IS
'Manages audit trigger lifecycle when entities are created or modified.';

-- An audit row may only be written by the SECURITY DEFINER trigger functions
-- above, never by the request role: a log the logged party can append to proves
-- nothing. There is deliberately no INSERT policy, and INSERT is revoked below,
-- so a forged row with a foreign user_id or an invented command_tag has no path
-- in. UPDATE is revoked for the same reason - it has no policy today, and
-- without the revoke a future policy would silently reopen the hole.
--
-- Reading and deleting stay with the administrator: 0800_test_audit_log.sql
-- exercises the deletes, which is how an operator prunes the log.
DROP POLICY IF EXISTS audit_record_logs_select ON public.audit_record_logs;
CREATE POLICY audit_record_logs_select ON public.audit_record_logs
    FOR SELECT
    TO semantius_user
    USING ((SELECT rbac.has_permission('admin')));

DROP POLICY IF EXISTS audit_record_logs_delete ON public.audit_record_logs;
CREATE POLICY audit_record_logs_delete ON public.audit_record_logs
    FOR DELETE
    TO semantius_user
    USING ((SELECT rbac.has_permission('admin')));

DROP POLICY IF EXISTS audit_ddl_logs_select ON public.audit_ddl_logs;
CREATE POLICY audit_ddl_logs_select ON public.audit_ddl_logs
    FOR SELECT
    TO semantius_user
    USING ((SELECT rbac.has_permission('admin')));

DROP POLICY IF EXISTS audit_ddl_logs_delete ON public.audit_ddl_logs;
CREATE POLICY audit_ddl_logs_delete ON public.audit_ddl_logs
    FOR DELETE
    TO semantius_user
    USING ((SELECT rbac.has_permission('admin')));

-- Grant necessary table permissions to semantius_user
GRANT SELECT, DELETE ON public.audit_record_logs TO semantius_user;
GRANT SELECT, DELETE ON public.audit_ddl_logs TO semantius_user;
GRANT USAGE, SELECT ON SEQUENCE public.audit_record_logs_id_seq TO semantius_user;
GRANT USAGE, SELECT ON SEQUENCE public.audit_ddl_logs_id_seq TO semantius_user;

-- Belt and braces on the two evidence tables: the grants above are the only
-- ones they receive, since there is no default privilege on tables in public
-- and the one-time GRANT ... ON ALL TABLES in 0110_rbac_grants.once.sql ran
-- before these were created.
-- These revokes therefore take nothing away today. They stay because a
-- blanket grant added anywhere later in the migration order would silently
-- hand the request role the ability to forge and rewrite audit rows, and this
-- is the one place where that must be impossible rather than merely unlikely.
-- Pinned by 0900_test_security.sql and 0800_test_audit_log.sql.
REVOKE INSERT, UPDATE ON public.audit_record_logs FROM semantius_user;
REVOKE INSERT, UPDATE ON public.audit_ddl_logs FROM semantius_user;

-- Revoke default PUBLIC execute on audit functions
REVOKE EXECUTE ON FUNCTION audit.primary_key_columns(OID) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.to_record_id(OID, TEXT[], JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.extract_record_pk(TEXT[], JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.current_user_id() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.insert_update_delete_trigger() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.insert_trigger() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.delete_trigger() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.truncate_trigger() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.log_ddl_event() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.log_drop_event() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.enable_tracking(REGCLASS, TEXT[]) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.disable_tracking(REGCLASS) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION manage_audit_log() FROM PUBLIC;
