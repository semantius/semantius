-- =====================================================
-- DYNAMIC TABLE MANAGEMENT FUNCTIONS
-- =====================================================
-- Automatically creates tables and fields when metadata is inserted
-- Integrates with RBAC for automatic RLS policy creation
-- =====================================================

-- =====================================================
-- FORMAT TO DATA TYPE MAPPING FUNCTION
-- =====================================================
-- Maps JSON Schema format values to PostgreSQL data types
-- This function converts the format column value to an actual PostgreSQL type
CREATE OR REPLACE FUNCTION common.format_to_data_type(p_format TEXT, p_precision SMALLINT DEFAULT NULL)
RETURNS TEXT AS $$
DECLARE
    v_scale SMALLINT := COALESCE(p_precision, 2::SMALLINT);
BEGIN
    RETURN CASE p_format
        -- Integer formats
        WHEN 'int32' THEN 'INTEGER'
        WHEN 'int64' THEN 'BIGINT'
        WHEN 'integer' THEN 'INTEGER'
        WHEN 'rating' THEN 'INTEGER'
        -- The fallback for a reference whose target key cannot be read (see
        -- field_data_type): BIGINT, the type of an auto_increment key, which is
        -- what an entity gets unless it declares otherwise.
        WHEN 'reference' THEN 'BIGINT'
        WHEN 'parent' THEN 'BIGINT'
        -- A multi-reference has no column (dd_format_has_column): this is the
        -- type of its values, which its function returns and its write column
        -- holds, for a junction that does not resolve.
        WHEN 'multi-reference' THEN 'BIGINT[]'

        -- Number formats
        WHEN 'float' THEN 'REAL'
        WHEN 'double' THEN 'DOUBLE PRECISION'
        WHEN 'number' THEN 'NUMERIC(18, ' || v_scale || ')'
        
        -- Special types (not TEXT)
        WHEN 'uuid' THEN 'UUID'
        WHEN 'binary' THEN 'BYTEA'
        
        -- Date/Time formats
        WHEN 'date' THEN 'DATE'
        WHEN 'time' THEN 'TIME'
        WHEN 'date-time' THEN 'TIMESTAMPTZ'
        WHEN 'duration' THEN 'INTERVAL'
        
        -- Boolean formats. A filter field has no column (dd_format_has_column):
        -- its value is the boolean its generated function returns, and this is
        -- the type that function returns and get_schema reports.
        WHEN 'boolean' THEN 'BOOLEAN'
        WHEN 'filter' THEN 'BOOLEAN'
        
        -- JSON formats. jsonlogic is stored as JSONB, unlike jsonata: a JSONata
        -- expression is source text, a JsonLogic rule is itself a JSON value that
        -- evaluate_json_logic() walks as jsonb. Its kinds say what the value is
        -- for and are JSON values all the same: a rule (jsonlogic-select,
        -- jsonlogic-input-type), an array of rule entries (jsonlogic-validation,
        -- jsonlogic-computed) or a definition object with its rule under
        -- filter (jsonlogic-filter, jsonlogic-rollup). Each needs its own
        -- branch, because a format not listed here falls through to TEXT.
        WHEN 'json' THEN 'JSONB'
        -- A file field holds the file's metadata; its bytes are in <t>_blobs
        -- (dd_ensure_file_blobs).
        WHEN 'file' THEN 'JSONB'
        WHEN 'jsonlogic' THEN 'JSONB'
        WHEN 'jsonlogic-select' THEN 'JSONB'
        WHEN 'jsonlogic-filter' THEN 'JSONB'
        WHEN 'jsonlogic-validation' THEN 'JSONB'
        WHEN 'jsonlogic-computed' THEN 'JSONB'
        WHEN 'jsonlogic-input-type' THEN 'JSONB'
        WHEN 'jsonlogic-rollup' THEN 'JSONB'
        WHEN 'object' THEN 'JSONB'
        WHEN 'array' THEN 'JSONB'
        
        -- Default case (handles all string-like formats: text, email, url, hostname, etc.)
        ELSE 'TEXT'
    END;
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.format_to_data_type IS
'Maps JSON Schema format values to PostgreSQL data types for CREATE/ALTER TABLE statements. For "number" format, the optional p_precision argument controls the NUMERIC scale (default 2).';

-- =====================================================
-- Dollar-quoting a generated function body
-- =====================================================
-- A generated body is handed to EXECUTE as the owner, and text an
-- administrator wrote (a rule, a validation message, a computed field's name,
-- a column default, a filter literal) lands inside it through quote_literal.
-- quote_literal protects the single-quote context only: a dollar-quoted body
-- ends at the first occurrence of its tag wherever that is, a quoted literal
-- included, so a fixed tag such as $RULES$ written into a message would end
-- the body early and hand the rest of the text to EXECUTE as SQL run by the
-- owner. The tag is therefore derived from the body itself: no literal inside
-- the body can hold a hash of the whole body, and the check makes sure of it.
-- Deterministic, so a regenerated body is byte-identical to the one before.
CREATE OR REPLACE FUNCTION common.dd_dollar_quote(p_body TEXT)
RETURNS TEXT AS $$
DECLARE
    v_tag TEXT := '$dd_' || md5(p_body) || '$';
BEGIN
    IF position(v_tag IN p_body) > 0 THEN
        RAISE EXCEPTION 'generated function body contains its own delimiter'
            USING ERRCODE = '22023';
    END IF;
    RETURN v_tag || p_body || v_tag;
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_dollar_quote(TEXT) IS
'Wraps a generated function body in a dollar tag derived from the body, so no quoted literal inside it can end the body early when the CREATE FUNCTION is executed. Used by every data dictionary generator.';

-- Every function a generator builds names that generator in a comment line at
-- the top of its body, "-- Generated by <generator>", which PostgreSQL keeps in
-- pg_proc.prosrc. Three readers tell the generated copies apart by it: TEST 2.6
-- of 0900_test_security.sql, which leaves a copy to its generator's audit; the
-- coverage report (packages/cli/commands/coverage.ts), which reports the copies
-- per template; and rebuild_entity_function_columns (0180_managed_enable.sql),
-- which drops the label and url functions it built before and no longer
-- builds. The marker is not put in the function's COMMENT: that is its
-- description, which PostgREST serves in its OpenAPI.
CREATE OR REPLACE FUNCTION common.dd_generated_body(p_generator TEXT, p_body TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $$ SELECT common.dd_dollar_quote(E'\n-- Generated by ' || p_generator || E'\n' || p_body) $$;

COMMENT ON FUNCTION common.dd_generated_body(TEXT, TEXT) IS
'A generated function body with the line "-- Generated by <generator>" at its top, wrapped by dd_dollar_quote. The marker the security test, the coverage report and the label generator''s stale drop read from pg_proc.prosrc.';

-- The DDL a generator runs follows from the field or entity write that caused
-- it, and that write is what the DDL audit records. While audit.generated_ddl
-- holds a row for the transaction, the audit's event triggers skip the events
-- (0200_audit_log.sql): a rebuild would otherwise log a dozen rows for every
-- field edit, GRANT and REVOKE included, which carry no object to filter on.
-- The outermost generator owns the row: dd_generated_ddl_begin answers TRUE
-- when this call inserted it, and dd_generated_ddl_end removes it only then.
-- An error rolls the row back with everything else. PL/pgSQL, so the bodies
-- bind audit.generated_ddl (0190_audit_log.once.sql) when they run.
CREATE OR REPLACE FUNCTION common.dd_generated_ddl_begin()
RETURNS BOOLEAN AS $$
DECLARE
    v_marked BOOLEAN;
BEGIN
    INSERT INTO audit.generated_ddl DEFAULT VALUES ON CONFLICT DO NOTHING RETURNING TRUE INTO v_marked;
    RETURN coalesce(v_marked, FALSE);
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_generated_ddl_begin() IS
'Marks the transaction in audit.generated_ddl so the DDL audit skips a generator''s DDL; TRUE when this call set the mark, which it then removes with dd_generated_ddl_end.';

CREATE OR REPLACE FUNCTION common.dd_generated_ddl_end(p_marked BOOLEAN)
RETURNS VOID AS $$
BEGIN
    IF p_marked THEN
        DELETE FROM audit.generated_ddl WHERE transaction_id = pg_current_xact_id();
    END IF;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_generated_ddl_end(BOOLEAN) IS
'Removes the mark dd_generated_ddl_begin set, when that call set it.';

-- =====================================================
-- ENTITY FAMILIES (id_type is_a and has_a)
-- =====================================================
-- An is_a entity is a subtype, a has_a entity an optional extension, of the
-- entity named in its id_refentity (its base); both share the base's key, a
-- Typed Id or a Typed Number. A family is a typeid or typenumber root and every
-- entity based on it, directly or through other is_a entities. Every entity
-- of a family is managed (derived_entity_managed, and 90240/90252 for the
-- bases).
--
-- Storage: the root is an ordinary table. A derived entity t keeps its own
-- fields in the physical table t_ext, whose key references the physical
-- relation of its base, and is read and written through the view t, which
-- joins t_ext with the relations of all its bases. The helpers below are what
-- every piece of the data dictionary asks when it has to know which relation holds
-- an entity's columns, which entities a record spans, and which fields make up
-- a record.

-- The physical relation of an entity: t_ext for is_a and has_a, the entity's
-- own table for every other key type. The two-argument form is for callers
-- that already hold the entity row; the one-argument form looks the key type
-- up and answers the name itself for an unknown entity.
CREATE OR REPLACE FUNCTION common.dd_relation(p_table_name TEXT, p_id_type TEXT)
RETURNS TEXT AS $$
    SELECT CASE WHEN p_id_type IN ('is_a', 'has_a') THEN p_table_name || '_ext' ELSE p_table_name END;
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_relation(TEXT, TEXT) IS
'Name of the physical table that holds an entity''s own columns: <entity>_ext for id_type is_a and has_a, the entity name for every other key type.';

CREATE OR REPLACE FUNCTION common.dd_relation(p_table_name TEXT)
RETURNS TEXT AS $$
    SELECT common.dd_relation(p_table_name, (SELECT e.id_type FROM entities e WHERE e.table_name = p_table_name));
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_relation(TEXT) IS
'Name of the physical table that holds an entity''s own columns, looked up by the entity''s key type. The entity name itself for an unknown entity.';

-- Every entity based on this one, directly or further down, with its distance
-- (1 = based on it directly).
CREATE OR REPLACE FUNCTION common.dd_descendants(p_table_name TEXT)
RETURNS TABLE (table_name TEXT, depth INTEGER) AS $$
    WITH RECURSIVE down(table_name, depth) AS (
        SELECT e.table_name, 1
          FROM entities e
         WHERE e.id_refentity = p_table_name
        UNION ALL
        SELECT e.table_name, down.depth + 1
          FROM down
          JOIN entities e ON e.id_refentity = down.table_name
         WHERE down.depth < 64
    )
    SELECT down.table_name, down.depth
      FROM down
     ORDER BY down.depth, down.table_name;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_descendants(TEXT) IS
'Every is_a and has_a entity based on the given entity, directly or through other is_a entities, with its distance (1 = direct).';

-- The family line of an entity: its chain up to the root (dd_ancestors, the
-- entity itself included) and every entity based on it below (dd_descendants).
CREATE OR REPLACE FUNCTION common.dd_family(p_table_name TEXT)
RETURNS TABLE (table_name TEXT) AS $$
    SELECT a.table_name FROM common.dd_ancestors(p_table_name) a
    UNION
    SELECT d.table_name FROM common.dd_descendants(p_table_name) d;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_family(TEXT) IS
'The entity, its bases up to the root and every entity based on it: dd_ancestors and dd_descendants together. Empty for an unknown entity.';

-- The fields that make up a record of the entity: the root's fields first,
-- then each level's, then the entity's own. The bases' key and audit fields are
-- left out, because the entity's own stand in for them: a record has one key,
-- and its created_at and updated_at are its own level's. For a derived entity
-- the key comes first and the audit fields last, the order its view has; a
-- plain entity keeps its field_order unchanged.
--
-- This is the one column source for everything that describes or writes a
-- whole record: the view, the write routines, the labels, get_schema, the
-- searchable flag. The fields rows keep their table_name, which names the
-- entity that owns each field. Rows come in order; a caller that joins them
-- takes the order from WITH ORDINALITY.
CREATE OR REPLACE FUNCTION common.dd_family_fields(p_table_name TEXT)
RETURNS SETOF fields AS $$
    WITH chain AS (
        SELECT a.table_name, a.depth FROM common.dd_ancestors(p_table_name) a
    ), top AS (
        SELECT max(chain.depth) AS n FROM chain
    )
    SELECT f.*
      FROM chain
      JOIN fields f ON f.table_name = chain.table_name
     CROSS JOIN top
     WHERE chain.table_name = p_table_name
        OR coalesce(f.ctype, '') NOT IN ('id', 'audit')
     ORDER BY CASE WHEN top.n > 0 AND f.ctype = 'id' THEN -1
                   WHEN top.n > 0 AND f.ctype = 'audit' THEN top.n + 1
                   ELSE chain.depth
              END,
              f.field_order, f.field_name;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_family_fields(TEXT) IS
'The fields rows that make up a record of the entity, in order: for an is_a/has_a entity its key, the fields of its root and of each level (without their key and audit fields), its own fields, then its audit fields; for a plain entity its own fields in field_order. table_name names the entity that owns each field.';

-- entities.searchable: some field of the record is searchable. One predicate
-- for every place that computes the flag, so a derived entity is searchable
-- when one of its inherited fields is, the way its view's search_vector is.
CREATE OR REPLACE FUNCTION common.dd_entity_searchable(p_table_name TEXT)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (SELECT 1 FROM common.dd_family_fields(p_table_name) f WHERE f.searchable);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_entity_searchable(TEXT) IS
'The value of entities.searchable: TRUE when any field of the entity''s record (dd_family_fields) is searchable.';

-- entities.is_child: some field of the record is a parent field. A record of
-- a derived entity is a record of every level above it, so it belongs to the
-- parent its root or a middle level names, and the application hides the
-- derived entity from the navigation together with its root.
CREATE OR REPLACE FUNCTION common.dd_entity_is_child(p_table_name TEXT)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (SELECT 1 FROM common.dd_family_fields(p_table_name) f WHERE f.format = 'parent');
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_entity_is_child(TEXT) IS
'The value of entities.is_child: TRUE when any field of the entity''s record (dd_family_fields) has format parent.';

-- =====================================================
-- ENTITY KEY TYPES (entities.id_type)
-- =====================================================
-- Every entity declares the type of its key. The helpers below are the one
-- place that turns an id_type into DDL, a field row and the key's triggers, so
-- the create path (create_dd_table) and the adoption path (enable_dd_table,
-- 0180_managed_enable.sql) cannot drift apart.
--
--   id_type         column                                       id field format
--   auto_increment  BIGINT GENERATED BY DEFAULT AS IDENTITY       int64
--   bigint          BIGINT, supplied by the caller                int64
--   text            TEXT, supplied by the caller                  text
--   uuid            UUID DEFAULT common.uuid_v7()                 uuid
--   typeid          common.typeid, filled by common.typeid_assign string
--   typenumber      common.typenumber, filled by                 string
--                   common.typenumber_assign from the counter
--                   <table>_<key>_seq
--   is_a, has_a     the base's key type in <entity>_ext,          string
--                   referencing the base's relation (ENTITY
--                   FAMILIES above)
--   computed        system tables only: a generated column        text
--
-- BY DEFAULT rather than ALWAYS: seeds, imports and ensure_entities write
-- explicit ids, and afterwards move the sequence past them (fix_id_sequence).
-- A caller may bring its own uuid, typeid or typenumber too; only the prefix
-- of the last two, and the digits of a typenumber, are checked.
--
-- The counter of a typenumber key is a sequence named like an identity
-- sequence and owned by the key column, so everything that handles identity
-- sequences handles it too: the rename (rename_dd_table, 0170_dd_rename.sql),
-- the request-role grant (pg_get_serial_sequence finds it), the ownership
-- transfer (9900_owner_hardening.sql) and the DROP TABLE that takes it along.
-- Whatever numbers with it or moves it finds it by that ownership, never by
-- its name (dd_id_sequence). An is_a subtype of a typenumber root numbers
-- with a counter of its own on its <entity>_ext table (INC-00001, CHG-00001),
-- in the root's digits; a has_a extension takes its new keys from its base's
-- counter.

-- The column type an id_type gives a key, upper-cased like field_data_type's
-- answers. Also what a reference to a registered entity without a table gets.
CREATE OR REPLACE FUNCTION common.dd_id_type_data_type(p_id_type TEXT)
RETURNS TEXT AS $$
    SELECT CASE p_id_type
        WHEN 'auto_increment' THEN 'BIGINT'
        WHEN 'bigint'         THEN 'BIGINT'
        WHEN 'uuid'           THEN 'UUID'
        WHEN 'typeid'         THEN 'COMMON.TYPEID'
        WHEN 'typenumber'     THEN 'COMMON.TYPENUMBER'
        -- Reached only for an is_a or has_a entity whose view is not built yet.
        WHEN 'is_a'           THEN 'COMMON.TYPEID'
        WHEN 'has_a'          THEN 'COMMON.TYPEID'
        ELSE 'TEXT'  -- text, and computed, whose system keys are generated TEXT
    END;
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_id_type_data_type(TEXT) IS
'Column type of an entity key for a given id_type (BIGINT, TEXT, UUID, COMMON.TYPEID or COMMON.TYPENUMBER), upper-cased like field_data_type.';

-- The key column's DDL and the values of its fields row, for one entity.
--   column_ddl       the column definition inside CREATE TABLE, PRIMARY KEY included
--   id_format        the fields.format of the key
--   input_type       the key's static input_type: readonly for generated keys;
--                    required for bigint and text, which the caller supplies
--   input_type_rule  for bigint and text, required while the key is empty and
--                    readonly once it is set, because a key never changes; the
--                    rule reads the entity's real id_column, not a fixed "id".
--                    has_a likewise, but optional: an id names the base record
--                    to attach to, none creates a new one
-- Raises 90234 for computed: those keys are generated columns over other
-- columns of a system table, which the data dictionary cannot define.
--
-- For is_a and has_a the column is the key of <entity>_ext: the base record's
-- key, of the base's key type, a RESTRICT foreign key to the base's physical
-- relation, so a part can never outlive the record it belongs to and a record
-- is deleted bottom-up, part by part, by the write routines. The entity row
-- must already exist, which it does in create_dd_table (AFTER INSERT).
CREATE OR REPLACE FUNCTION common.dd_id_column_ddl(
    p_table_name TEXT,
    p_id_column TEXT,
    p_id_type TEXT,
    OUT column_ddl TEXT,
    OUT id_format TEXT,
    OUT input_type TEXT,
    OUT input_type_rule JSONB
) AS $$
DECLARE
    v_base TEXT;
BEGIN
    input_type := 'readonly';
    input_type_rule := '{}'::jsonb;
    CASE p_id_type
        WHEN 'auto_increment' THEN
            column_ddl := format('%I BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY', p_id_column);
            id_format := 'int64';
        WHEN 'bigint' THEN
            column_ddl := format('%I BIGINT PRIMARY KEY', p_id_column);
            id_format := 'int64';
        WHEN 'text' THEN
            -- No default: an empty string could be saved as a key, and only once.
            column_ddl := format('%I TEXT PRIMARY KEY', p_id_column);
            id_format := 'text';
        WHEN 'uuid' THEN
            column_ddl := format('%I UUID PRIMARY KEY DEFAULT common.uuid_v7()', p_id_column);
            id_format := 'uuid';
        WHEN 'typeid', 'typenumber' THEN
            -- No default: common.typeid_assign or common.typenumber_assign
            -- fills the key before the NOT NULL of the primary key is checked,
            -- and it knows the prefix.
            column_ddl := format('%I common.%s PRIMARY KEY', p_id_column, p_id_type);
            id_format := 'string';
        WHEN 'is_a', 'has_a' THEN
            SELECT e.id_refentity INTO v_base FROM entities e WHERE e.table_name = p_table_name;
            column_ddl := format('%I %s PRIMARY KEY REFERENCES public.%I(%I) ON DELETE RESTRICT',
                p_id_column, common.dd_key_type(v_base), common.dd_relation(v_base), p_id_column);
            id_format := 'string';
            IF p_id_type = 'has_a' THEN
                input_type := 'default';
                input_type_rule := jsonb_build_object('if',
                    jsonb_build_array(jsonb_build_object('var', p_id_column), 'readonly', 'default'));
            END IF;
        ELSE
            RAISE EXCEPTION 'id_type ${id_type} is reserved for system tables and cannot be used for entity ${table}'
                USING ERRCODE = '90234',
                      HINT = jsonb_build_object('id_type', p_id_type, 'table', p_table_name)::text;
    END CASE;
    IF p_id_type IN ('bigint', 'text') THEN
        input_type := 'required';
        input_type_rule := jsonb_build_object('if',
            jsonb_build_array(jsonb_build_object('var', p_id_column), 'readonly', 'required'));
    END IF;
END;
-- STABLE, not IMMUTABLE: format() is STABLE.
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_id_column_ddl(TEXT, TEXT, TEXT) IS
'Key column DDL and id field row values (format, input_type, input_type_rule) for an entity''s id_type. Used by create_dd_table and enable_dd_table so both paths build the same key. For is_a/has_a the key of <entity>_ext, referencing the base''s relation. Raises 90234 for computed.';

-- Refuses to adopt an existing table whose key column does not match the
-- entity's id_type (90235). Registering an entity onto a table that already
-- exists - an INSERT whose CREATE TABLE IF NOT EXISTS finds one, or a flip of
-- managed to true - must not leave the data dictionary describing a key the table
-- does not have: every reference to the entity is typed from id_type while the
-- table does not exist, and from the real column once it does, so the two
-- would disagree. A table with no key column at all is refused the same way;
-- the administrator adds the column first.
--
-- auto_increment accepts a BIGINT filled by an identity or by a sequence
-- default (bigserial): both assign ids the same way and fix_id_sequence can
-- move either. An int4 serial is refused, it is the 2.1 billion ceiling the
-- 64-bit keys exist to remove.
CREATE OR REPLACE FUNCTION common.dd_check_id_column(p_table_name TEXT, p_id_column TEXT, p_id_type TEXT)
RETURNS VOID AS $$
DECLARE
    v_type_oid   OID;
    v_actual     TEXT;
    v_identity   "char";
    v_default    TEXT;
    v_matches    BOOLEAN;
    v_expected   TEXT;
BEGIN
    SELECT a.atttypid, pg_catalog.format_type(a.atttypid, a.atttypmod), a.attidentity,
           pg_catalog.pg_get_expr(d.adbin, d.adrelid)
      INTO v_type_oid, v_actual, v_identity, v_default
      FROM pg_catalog.pg_attribute a
      LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
     WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', p_table_name))::oid
       AND a.attname = p_id_column
       AND a.attnum > 0
       AND NOT a.attisdropped;

    v_expected := CASE p_id_type
        WHEN 'auto_increment' THEN 'bigint with an identity or sequence default'
        WHEN 'bigint'         THEN 'bigint'
        WHEN 'text'           THEN 'text'
        WHEN 'uuid'           THEN 'uuid'
        WHEN 'typeid'         THEN 'common.typeid'
        WHEN 'typenumber'     THEN 'common.typenumber'
        ELSE p_id_type
    END;

    v_matches := CASE p_id_type
        WHEN 'auto_increment' THEN v_type_oid = 'pg_catalog.int8'::regtype
                                   AND (v_identity <> '' OR v_default LIKE 'nextval(%')
        WHEN 'bigint'         THEN v_type_oid = 'pg_catalog.int8'::regtype
        WHEN 'text'           THEN v_type_oid = 'pg_catalog.text'::regtype
        WHEN 'uuid'           THEN v_type_oid = 'pg_catalog.uuid'::regtype
        WHEN 'typeid'         THEN v_type_oid = 'common.typeid'::regtype
        WHEN 'typenumber'     THEN v_type_oid = 'common.typenumber'::regtype
        ELSE FALSE
    END;

    IF NOT COALESCE(v_matches, FALSE) THEN
        RAISE EXCEPTION 'Table ${table} cannot be adopted: its key column ${id_column} is ${actual_type}, but id_type ${id_type} needs ${expected_type}'
            USING ERRCODE = '90235',
                  HINT = jsonb_build_object(
                      'table', p_table_name,
                      'id_column', p_id_column,
                      'actual_type', COALESCE(v_actual, 'missing'),
                      'id_type', p_id_type,
                      'expected_type', v_expected,
                      'hint', 'Change the table''s key column to ${expected_type}, or declare the entity with the id_type that matches it.')::text;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_check_id_column(TEXT, TEXT, TEXT) IS
'Raises 90235 when an existing table''s key column does not match the entity''s id_type (or is missing). auto_increment accepts a BIGINT identity or bigserial.';

-- The key's triggers on an entity's physical relation:
--   pk_immutable        BEFORE UPDATE OF <key>: common.reject_pk_change, for
--                       every key type - keys are set once
--   a_typeid_assign     BEFORE INSERT: common.typeid_assign with the current
--                       prefix and the prefixes of the entity's is_a subtypes,
--                       for typeid keys only (an is_a or has_a entity takes its
--                       ids from the root)
--   a_typenumber_assign the same for typenumber keys, common.typenumber_assign
--                       with the digits as well
-- and, before them, the counter of a typenumber root or of an is_a subtype in
-- a typenumber family, <relation>_<key>_seq, created when the key column owns
-- no sequence yet and moved past the numbers its prefix already has
-- (dd_id_sequence_sync), which is what an adopted table brings. The counter
-- is found by ownership (dd_id_sequence), so a sequence of another table that
-- carries the name - table a with key b_id and table a_b with key id spell
-- the same one - is never taken for it: CREATE SEQUENCE fails on the name
-- (42P07) instead. It is created before the callers grant the key's sequence
-- to the request role, so that grant reaches it.
-- A typeid or typenumber key has no column default, so until its trigger has
-- run the row has no id; the names sort before the entity's rules, so they see
-- the id it generates (the firing order is listed in
-- build_record_logic_trigger, 0210_computed_validation.sql).
-- No trigger name embeds the table name, so rename_dd_table has nothing to
-- rename, and they are dropped with the table. The prefixes and digits are
-- trigger arguments, quoted with %L. This is the one installer of both assign
-- triggers, and it computes the subtype list itself (dd_typeid_trigger_args),
-- so every path that installs one - create_dd_table, enable_dd_table,
-- dd_sync_typeid_prefix on a prefix or digits change and the family refresh
-- when a subtype comes or goes - installs the same one. A trigger with the
-- root's prefix alone would refuse every subtype insert.
--
-- Only tables the data dictionary builds the key of get these triggers; the
-- bootstrap tables are declared in the migrations, some on purpose with none
-- (0070_rbac_schema.sql).
CREATE OR REPLACE FUNCTION common.dd_install_id_triggers(p_table_name TEXT, p_id_column TEXT, p_id_type TEXT, p_type_prefix TEXT)
RETURNS VOID AS $$
DECLARE
    v_rel TEXT := common.dd_relation(p_table_name, p_id_type);
BEGIN
    -- At most 18 digits, as common.typenumber allows.
    IF p_id_type IN ('typenumber', 'is_a')
       AND (SELECT e.id_type FROM common.dd_ancestors(p_table_name) a JOIN entities e ON e.table_name = a.table_name
             WHERE a.depth = 0) = 'typenumber'
       AND common.dd_id_sequence(p_table_name) IS NULL THEN
        EXECUTE format('CREATE SEQUENCE public.%I AS bigint MAXVALUE 999999999999999999 OWNED BY public.%I.%I',
                       v_rel || '_' || p_id_column || '_seq', v_rel, p_id_column);
        PERFORM common.dd_id_sequence_sync(p_table_name, FALSE);
    END IF;

    EXECUTE format(
        'CREATE OR REPLACE TRIGGER pk_immutable BEFORE UPDATE OF %I ON public.%I
            FOR EACH ROW EXECUTE FUNCTION common.reject_pk_change(%L)',
        p_id_column, v_rel, p_id_column);

    IF p_id_type IN ('typeid', 'typenumber') THEN
        EXECUTE format(
            'CREATE OR REPLACE TRIGGER %I BEFORE INSERT ON public.%I
                FOR EACH ROW EXECUTE FUNCTION common.%I(%s)',
            'a_' || p_id_type || '_assign', v_rel, p_id_type || '_assign',
            common.dd_typeid_trigger_args(p_table_name, p_id_column, p_type_prefix));
    END IF;

    PERFORM common.dd_install_key_rule_checks(p_table_name, p_id_column, p_id_type, p_type_prefix);
END;
-- SECURITY INVOKER: its callers (create_dd_table, enable_dd_table,
-- dd_sync_typeid_prefix, dd_refresh_family) are SECURITY DEFINER and already
-- run as the owner.
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_install_id_triggers(TEXT, TEXT, TEXT, TEXT) IS
'Creates the counter <relation>_<key>_seq of a typenumber root or of an is_a subtype in a typenumber family when its key column owns no sequence (dd_id_sequence), moved past the numbers the table already has; then the pk_immutable trigger (every key type) on an entity''s physical relation and, for typeid and typenumber keys, the a_typeid_assign or a_typenumber_assign insert trigger carrying the current prefix (and digits) and the prefixes of the entity''s is_a subtypes; then brings the late key checks up to date (dd_install_key_rule_checks). The assign triggers sort before compute_validate_trigger, so computed fields and validation rules see the generated id. For tables whose key the data dictionary builds only.';

-- The arguments of a typeid or typenumber table's assign trigger, ready to go
-- between the parentheses of EXECUTE FUNCTION: the key column, the current
-- prefix, the digits of a typenumber entity, then the prefixes of the
-- entity's is_a subtypes, each quoted with %L. The digits are read from the
-- entity's row, so a change of them reaches the trigger as a prefix does.
CREATE OR REPLACE FUNCTION common.dd_typeid_trigger_args(p_table_name TEXT, p_id_column TEXT, p_type_prefix TEXT)
RETURNS TEXT AS $$
    SELECT format('%L, %L', p_id_column, p_type_prefix)
           || coalesce((SELECT format(', %L', e.type_digits) FROM entities e
                         WHERE e.table_name = p_table_name AND e.id_type = 'typenumber'), '')
           || coalesce((SELECT string_agg(format(', %L', e.type_prefix), '' ORDER BY e.type_prefix)
                          FROM common.dd_descendants(p_table_name) d
                          JOIN entities e ON e.table_name = d.table_name
                         WHERE e.id_type = 'is_a'), '');
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_typeid_trigger_args(TEXT, TEXT, TEXT) IS
'The quoted argument list of a typeid or typenumber table''s assign trigger: key column, current prefix, the digits of a typenumber entity, then the prefixes of the entity''s is_a subtypes.';

-- A computed field may name the key column and write the key itself. Neither
-- key trigger sees what it wrote: the assign trigger runs before the rules, and
-- pk_immutable, though it sorts after them, is an UPDATE OF trigger, which
-- PostgreSQL fires only for a column the statement's SET list names, never
-- for one a trigger changes. So a rule could store a typeid without the
-- entity's prefix (or with a subtype's, a root row without its parts) and
-- move the key of a stored record. Such a table gets the checks it has again
-- behind the rules, with the same functions and arguments:
--   zz_key_check_insert BEFORE INSERT: common.typeid_assign or
--                       common.typenumber_assign, where the table has
--                       a_typeid_assign or a_typenumber_assign
--   zz_key_check_update BEFORE UPDATE: common.reject_pk_change, where the
--                       table has pk_immutable
-- Repeating only the triggers the table has keeps the tables with no key
-- trigger (0070_rbac_schema.sql) as they are. Only a table with such a
-- rule: on every table zz_key_check_update would turn two rows into jsonb on
-- every update, for a rule hardly any model has. A rule may still compute the
-- key of a new record. Called by dd_install_id_triggers and, whenever the
-- rules change, by build_record_logic_trigger. An is_a or has_a entity's
-- rules run in its write routine, which checks the key after them itself.
-- Neither name embeds the table name, so rename_dd_table has nothing to
-- rename.
CREATE OR REPLACE FUNCTION common.dd_install_key_rule_checks(p_table_name TEXT, p_id_column TEXT, p_id_type TEXT, p_type_prefix TEXT)
RETURNS VOID AS $$
DECLARE
    v_rel     TEXT := common.dd_relation(p_table_name, p_id_type);
    v_relid   REGCLASS;
    v_rule    BOOLEAN;
    v_insert  BOOLEAN;
    v_update  BOOLEAN;
    v_trigger NAME;
BEGIN
    v_relid := pg_catalog.to_regclass(format('public.%I', v_rel));
    IF v_relid IS NULL OR p_id_type IN ('is_a', 'has_a') THEN
        RETURN;
    END IF;

    v_rule := EXISTS (
        SELECT 1
          FROM entities e
         CROSS JOIN LATERAL jsonb_array_elements(
                CASE WHEN jsonb_typeof(e.computed_fields) = 'array' THEN e.computed_fields ELSE '[]'::jsonb END) c
         WHERE e.table_name = p_table_name
           AND c ->> 'name' = p_id_column);
    v_insert := v_rule AND EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t
                                    WHERE t.tgrelid = v_relid AND t.tgname IN ('a_typeid_assign', 'a_typenumber_assign'));
    v_update := v_rule AND EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t
                                    WHERE t.tgrelid = v_relid AND t.tgname = 'pk_immutable');

    IF v_insert THEN
        EXECUTE format(
            'CREATE OR REPLACE TRIGGER zz_key_check_insert BEFORE INSERT ON public.%I
                FOR EACH ROW EXECUTE FUNCTION common.%I(%s)',
            v_rel, p_id_type || '_assign', common.dd_typeid_trigger_args(p_table_name, p_id_column, p_type_prefix));
    END IF;
    IF v_update THEN
        EXECUTE format(
            'CREATE OR REPLACE TRIGGER zz_key_check_update BEFORE UPDATE ON public.%I
                FOR EACH ROW EXECUTE FUNCTION common.reject_pk_change(%L)',
            v_rel, p_id_column);
    END IF;

    -- Dropped by name only when present, so the common case raises no NOTICE.
    FOR v_trigger IN
        SELECT t.tgname
          FROM pg_catalog.pg_trigger t
         WHERE t.tgrelid = v_relid
           AND ((t.tgname = 'zz_key_check_insert' AND NOT v_insert)
             OR (t.tgname = 'zz_key_check_update' AND NOT v_update))
    LOOP
        EXECUTE format('DROP TRIGGER %I ON public.%I', v_trigger, v_rel);
    END LOOP;
END;
-- SECURITY INVOKER: its callers (dd_install_id_triggers and
-- build_record_logic_trigger) already run as the owner.
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_install_key_rule_checks(TEXT, TEXT, TEXT, TEXT) IS
'When a computed field of a plain or root entity names the key column, creates zz_key_check_insert (where the table has a_typeid_assign or a_typenumber_assign) and zz_key_check_update (where it has pk_immutable), which repeat those key checks after the rules; otherwise drops them.';

-- The sequence an entity's new keys are numbered from: the identity or serial
-- sequence of a numeric key, or the counter of a typenumber root or of an
-- is_a subtype in a typenumber family. It is the sequence the key column of
-- the entity's relation owns (pg_get_serial_sequence), not one found by
-- name: <relation>_<key>_seq may be the identity of another table, and the
-- ownership survives a rename. Schema-qualified and quoted, as
-- pg_get_serial_sequence answers. NULL for a key without one (text, uuid,
-- typeid, a bigint the caller supplies, a has_a extension, which takes its
-- new keys from its base) and for an entity without a table;
-- pg_get_serial_sequence raises on a missing table or column, so it is asked
-- only once the column is known to exist. The one lookup of the counter for
-- the installer, the write routines that mint (dd_key_mint_sql) and the
-- counter sync below; common.typenumber_assign asks pg_get_serial_sequence
-- itself for its own table.
CREATE OR REPLACE FUNCTION common.dd_id_sequence(p_table_name TEXT)
RETURNS TEXT AS $$
    SELECT pg_catalog.pg_get_serial_sequence(format('public.%I', r.rel), e.id_column)
      FROM entities e
     CROSS JOIN LATERAL (SELECT common.dd_relation(e.table_name, e.id_type) AS rel) r
     WHERE e.table_name = p_table_name
       AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                    WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', r.rel))
                      AND a.attname = e.id_column
                      AND a.attnum > 0
                      AND NOT a.attisdropped);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_id_sequence(TEXT) IS
'The sequence an entity''s new keys are numbered from, found by ownership: the identity or serial sequence of a numeric key, the counter of a typenumber root or is_a subtype. Schema-qualified, as pg_get_serial_sequence returns it; NULL for a key without one, a has_a extension and an entity without a table.';

-- Moves the sequence of an entity's keys (dd_id_sequence) past the keys its
-- table already has, never lower: lowering it would hand out the ids of
-- deleted records again. Explicit ids - an import, a seed, a table adopted
-- with rows - leave it behind, and the next insert that reaches one of them
-- fails with 23505. The highest key is max(id) for a numeric key; for a
-- typenumber key it is the highest number among the root's keys with the
-- entity's current prefix, since keys of another prefix count with other
-- counters, or were given under a prefix the entity no longer has. The keys
-- of a family live in its root table, which is locked against inserts
-- between max() and setval; a left-anchored LIKE on the key's "C" collation
-- lets the planner read only that prefix from the primary key index.
--
-- How the sequence is set differs by caller, as p_is_called says:
--   FALSE  setval(next, false), always, so the value returned is the next
--          one the sequence hands out (fix_id_sequence, and
--          dd_install_id_triggers when it creates a counter)
--   TRUE   setval(highest, true), only when the sequence is behind: the
--          state an identity is in once it handed out that id, which
--          pg_sequence_last_value reports (ensure_entities after it wrote
--          records)
-- Returns the next value, NULL for an entity without a sequence.
CREATE OR REPLACE FUNCTION common.dd_id_sequence_sync(p_table_name TEXT, p_is_called BOOLEAN)
RETURNS BIGINT AS $$
DECLARE
    v_sequence TEXT := common.dd_id_sequence(p_table_name);
    v_entity   entities%ROWTYPE;
    v_root     entities%ROWTYPE;
    v_max      BIGINT;
    v_last     BIGINT;
    v_called   BOOLEAN;
    v_due      BIGINT;
    v_next     BIGINT;
BEGIN
    IF v_sequence IS NULL THEN
        RETURN NULL;
    END IF;
    SELECT * INTO v_entity FROM entities WHERE table_name = p_table_name;
    SELECT e.* INTO v_root
      FROM common.dd_ancestors(p_table_name) a JOIN entities e ON e.table_name = a.table_name
     WHERE a.depth = 0;

    EXECUTE format('LOCK TABLE public.%I IN SHARE ROW EXCLUSIVE MODE', v_root.table_name);
    IF v_root.id_type = 'typenumber' THEN
        EXECUTE format('SELECT max(substr(t.%1$I, %2$s)::bigint) FROM public.%3$I t WHERE t.%1$I LIKE %4$L',
                       v_root.id_column, length(v_entity.type_prefix) + 2, v_root.table_name,
                       v_entity.type_prefix || '-%')
           INTO v_max;
    ELSE
        EXECUTE format('SELECT max(%I)::bigint FROM public.%I', v_root.id_column, v_root.table_name) INTO v_max;
    END IF;
    EXECUTE format('SELECT last_value, is_called FROM %s', v_sequence) INTO v_last, v_called;
    -- The value the sequence would hand out next as it stands.
    v_due := CASE WHEN v_called THEN v_last + 1 ELSE v_last END;
    v_next := greatest(coalesce(v_max, 0) + 1, v_due);
    IF NOT p_is_called THEN
        PERFORM setval(v_sequence, v_next, false);
    ELSIF v_next > v_due THEN
        PERFORM setval(v_sequence, v_next - 1, true);
    END IF;
    RETURN v_next;
END;
-- SECURITY INVOKER: its callers are SECURITY DEFINER, or a migration.
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_id_sequence_sync(TEXT, BOOLEAN) IS
'Moves the sequence of an entity''s keys (dd_id_sequence) past the highest key its table has, never lower, with the root table locked: past max(id) for a numeric key, past the highest number of the entity''s current prefix among the root''s keys for a typenumber key. p_is_called FALSE sets the next value, TRUE only catches a sequence that is behind up to the highest key, as handed out. Returns the next value, or NULL for an entity without a sequence.';

-- =====================================================
-- HELPER FUNCTION: WHAT A REFERENCE POINTS AT
-- =====================================================
-- The one answer to "which entity does this field point at, and what is its
-- key", from a field's format and reference_table:
--   reference_table_name  the table a lookup of the field reads, with its
--                         optional filter. For a reference or a parent that is
--                         the value itself (users:is_active_user). The value of
--                         a multi-reference names its junction
--                         (entity_attachables:attachable), so there it is the
--                         reference_table of the junction's named field
--                         (entities:is_attachable), the pick list of its values.
--   target                the entity of reference_table_name, whose keys the
--                         field holds.
--   key_type              the type of the target's key column.
--   junction, named_field, back_field
--                         for a multi-reference, how its value resolves; the
--                         back field only with p_owner given.
-- NULLs for any other format, for an empty reference_table, and for a
-- multi-reference that does not resolve.
--
-- The resolution rules of a multi-reference are dd_multi_reference_resolve's
-- (0140_dd_schema.sql), which the validation of the field needs before this
-- file runs; this reads on from what the resolver returns. p_owner,
-- p_field_name and p_raise go to the resolver: the rebuild of the generated
-- objects passes all three and so resolves each field once, refused with 91103,
-- while the type functions have the stored value alone and get NULLs for a
-- value that does not resolve, such as one a format change passes before the
-- field's own validator refuses it.
--
-- The key type has two sources, in order:
--   1. the declared type of the target's key column in the catalog, when the
--      target has a physical table (for an is_a or has_a entity, its view);
--   2. the target's id_type, when it is registered but its table does not
--      exist yet (an unmanaged entity, or one whose table is created later in
--      the same definition) - the type its key will get.
-- It is upper-cased as field_data_type answers (see there).
CREATE OR REPLACE FUNCTION common.dd_reference_lookup(
    p_format TEXT,
    p_reference_table TEXT,
    p_owner TEXT DEFAULT NULL,
    p_field_name TEXT DEFAULT NULL,
    p_raise BOOLEAN DEFAULT FALSE,
    OUT reference_table_name TEXT,
    OUT target TEXT,
    OUT key_type TEXT,
    OUT junction TEXT,
    OUT named_field TEXT,
    OUT back_field TEXT)
AS $$
DECLARE
    v_mr RECORD;
BEGIN
    IF coalesce(p_reference_table, '') = '' THEN
        RETURN;
    ELSIF common.dd_is_fk_format(p_format) THEN
        reference_table_name := p_reference_table;
    ELSIF p_format = 'multi-reference' THEN
        v_mr := common.dd_multi_reference_resolve(p_owner, p_reference_table, p_field_name, p_raise);
        IF v_mr.junction IS NULL THEN
            RETURN;
        END IF;
        junction := v_mr.junction;
        named_field := v_mr.named_field;
        back_field := v_mr.back_field;
        SELECT f.reference_table INTO reference_table_name
          FROM fields f
         WHERE f.table_name = v_mr.junction AND f.field_name = v_mr.named_field;
    ELSE
        RETURN;
    END IF;

    target := common.dd_reference_target(reference_table_name);
    SELECT COALESCE(
               (SELECT upper(pg_catalog.format_type(a.atttypid, a.atttypmod))
                  FROM pg_catalog.pg_attribute a
                 WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', e.table_name))::oid
                   AND a.attname = e.id_column
                   AND a.attnum > 0
                   AND NOT a.attisdropped),
               common.dd_id_type_data_type(e.id_type))
      INTO key_type
      FROM entities e
     WHERE e.table_name = dd_reference_lookup.target;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_reference_lookup(TEXT, TEXT, TEXT, TEXT, BOOLEAN) IS
'What a reference, parent or multi-reference field points at: the table its lookup reads with its filter (reference_table_name; for a multi-reference the reference_table of the junction''s named field), the entity whose keys it holds (target) and the type of that key (key_type, upper-cased), and for a multi-reference its junction, named field and, with p_owner, back field (dd_multi_reference_resolve). NULLs for other formats and for a value that does not resolve; p_raise TRUE raises 91103 for a multi-reference instead.';

-- =====================================================
-- HELPER FUNCTION: FIELD TO COLUMN DATA TYPE
-- =====================================================
-- The type a field's column actually gets. For everything except a reference
-- that is format_to_data_type(); for a reference or a parent it is the type of
-- the key the field points at, read from the catalog.
--
-- A reference cannot be typed from its format alone. `permissions` is keyed by
-- TEXT, `users` by BIGINT, a typeid entity by the common.typeid domain, and
-- format_to_data_type() sees only the word "reference", so it can only guess -
-- and a column typed differently from the key it is about to be constrained to
-- makes the ADD CONSTRAINT fail. Reading the key is the only answer that is
-- right for every entity.
--
-- The key type is dd_reference_lookup's: the catalog type of the referenced
-- key column, else the type the referenced entity's id_type gives it. When the
-- referenced entity is unknown, the format gives BIGINT for reference and
-- parent; with no table to point at, the ADD CONSTRAINT then fails on the
-- missing relation.
--
-- The result is upper-cased so quote_default_value's INTEGER/BOOLEAN tests and
-- the DDL builders' NOT NULL default table keep matching on it. A key declared
-- with the common.typeid domain comes back as COMMON.TYPEID: format_type()
-- schema-qualifies it because the lookup's search_path does not include
-- `common`, and the DDL builders emit the type unquoted, so PostgreSQL folds
-- it back to common.typeid. Quoting it would break that, which is why the
-- builders interpolate it with %s rather than %I.
--
-- A multi-reference has no column, but its values have a type: the array of
-- its target's key type, which its function returns and its write column
-- holds. A value that does not resolve falls back to the format's BIGINT[].
CREATE OR REPLACE FUNCTION common.field_data_type(
    p_format TEXT,
    p_precision SMALLINT DEFAULT NULL,
    p_reference_table TEXT DEFAULT NULL
)
RETURNS TEXT AS $$
    SELECT COALESCE(
        (SELECT l.key_type || CASE WHEN p_format = 'multi-reference' THEN '[]' ELSE '' END
           FROM common.dd_reference_lookup(p_format, p_reference_table) l),
        common.format_to_data_type(p_format, p_precision)
    );
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.field_data_type IS
'PostgreSQL type for a field''s column. Same as format_to_data_type except for reference and parent (dd_is_fk_format), which take the type of the referenced entity''s key column so the foreign key can be created: the catalog type when the table exists, else the type the entity''s id_type gives its key, and multi-reference, which takes the array of the type of its target''s key (dd_reference_lookup). Falls back to the format (BIGINT, BIGINT[]) when the referenced entity is unknown.';

-- =====================================================
-- HELPER FUNCTION: FORMAT TO JSON SCHEMA TYPE
-- =====================================================
-- Maps format values to JSON Schema primitive types
-- Used to avoid duplication in type and default value handling
-- This function is closely related to format_to_data_type above

CREATE OR REPLACE FUNCTION common.format_to_json_type(p_format TEXT)
RETURNS JSONB AS $$
BEGIN
    RETURN common.dd_formats()::jsonb -> p_format -> 'type';
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.format_to_json_type IS 
'Maps format values to JSON Schema types (returns JSONB - either a string for single type or array for json format).';

-- =====================================================
-- HELPER FUNCTION: FIELD TO JSON SCHEMA TYPE
-- =====================================================
-- The JSON Schema type a field's property gets. The sibling of field_data_type
-- above and it has to agree with it: the schema RPCs describe the very column
-- that function creates, so a reference is typed after the key it points at
-- here too. `entities` is keyed by TEXT and `users` by INTEGER, and a schema
-- that called both "integer" would make the UI cast 'orders' to a number and
-- PostgREST reject the write.
--
-- The referenced key's own format is what decides, not its catalog type. Both
-- routes agree on the JSON type for every key in the data dictionary today; reading
-- the format is what keeps them agreeing when a key is declared as something
-- narrower than its column type, because format_to_json_type is the one
-- mapping either side consults. The format stands when the referenced entity is
-- unknown or has no field row for its key column. The referenced entity is
-- dd_reference_lookup's target. A multi-reference is an array, as its format
-- says; get_schema types its items as a reference to its target.
CREATE OR REPLACE FUNCTION common.field_json_type(p_format TEXT, p_reference_table TEXT DEFAULT NULL)
RETURNS JSONB AS $$
    SELECT COALESCE(
        CASE
            WHEN common.dd_is_fk_format(p_format) THEN (
                SELECT common.format_to_json_type(rf.format)
                FROM common.dd_reference_lookup(p_format, p_reference_table) l
                JOIN entities e ON e.table_name = l.target
                JOIN fields rf ON rf.table_name = e.table_name AND rf.field_name = e.id_column
            )
        END,
        common.format_to_json_type(p_format)
    );
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.field_json_type IS
'JSON Schema type for a field''s property. Same as format_to_json_type except for reference and parent (dd_is_fk_format), which take the type of the referenced entity''s key field (dd_reference_lookup). Falls back to the format when the referenced entity is unknown. A multi-reference is an array, as its format says; get_schema types its items after the target''s key.';

-- =====================================================
-- IS_NULLABLE FUNCTION
-- =====================================================
-- Determines whether a column should allow NULL values based on its format.
-- Nullable formats: reference (optional FK), date (unknown date), time (no time
-- given), date-time (not-yet timestamps), uuid (no UUID given), and
-- multi-reference, which has no column of its own and whose write column is
-- NULL in storage, so get_schema never marks it required. None of the
-- three temporal formats has a zero value: a default of midnight or of today
-- would be indistinguishable from a value somebody entered. A UUID has none
-- either: every value of the type names something.
-- All other formats use NOT NULL with appropriate defaults.

CREATE OR REPLACE FUNCTION common.is_nullable(p_format TEXT)
RETURNS BOOLEAN AS $$
BEGIN
    RETURN p_format IN ('reference', 'multi-reference', 'date', 'time', 'date-time', 'uuid');
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.is_nullable IS
'Determines whether a column should allow NULL values based on its format. Returns TRUE for the reference, multi-reference, date, time, date-time and uuid formats.';

-- =====================================================
-- FORMATS WITHOUT A COLUMN
-- =====================================================
-- A field of format filter has no column: its value is computed by the
-- function <field>(<entity>) that rebuild_entity_filter_functions
-- (0180_managed_enable.sql) generates from its filter definition. Neither has
-- a field of format multi-reference: its values are the rows of a junction,
-- read through the function <field>_get(<entity>) and written through the column
-- <field>_set, which rebuild_entity_multi_references generates and which has
-- no fields row. Every path that would add, alter or rename a field's column
-- asks this one predicate, so none of them creates a column that no other
-- path would keep in step.
CREATE OR REPLACE FUNCTION common.dd_format_has_column(p_format TEXT)
RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $$ SELECT p_format IS DISTINCT FROM 'filter' AND p_format IS DISTINCT FROM 'multi-reference' $$;

COMMENT ON FUNCTION common.dd_format_has_column(TEXT) IS
'FALSE for the formats whose field has no column (filter, multi-reference); the field DDL skips them.';

-- A filter function (rebuild_entity_filter_functions, 0180_managed_enable.sql):
-- a boolean function in public of one unnamed argument, named after a field
-- of format filter. The family dependents check and the reserved-name check of
-- a filter field tell one apart from somebody else's function by the filter
-- field it is named after, not by the "-- Generated by" line at the top of its
-- body, which any function can carry.
CREATE OR REPLACE FUNCTION common.dd_is_filter_function(p_oid OID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SET search_path = public, pg_temp
AS $$
    SELECT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
         WHERE p.oid = p_oid
           AND p.pronamespace = 'public'::regnamespace
           AND p.pronargs = 1
           AND coalesce(p.proargnames[1], '') = ''
           AND p.prorettype = 'boolean'::regtype
           AND EXISTS (SELECT 1 FROM fields f WHERE f.format = 'filter' AND f.field_name = p.proname))
$$;

COMMENT ON FUNCTION common.dd_is_filter_function(OID) IS
'TRUE for a generated filter function: a boolean function in public of one unnamed argument, named after a field of format filter.';

-- The read function of a multi-reference (rebuild_entity_multi_references,
-- 0180_managed_enable.sql): a function in public of one unnamed argument
-- that returns an array, named <field>_get after a field of format
-- multi-reference (dd_computed_column_name). Told apart from somebody else's
-- function the same way as a filter function.
CREATE OR REPLACE FUNCTION common.dd_is_multi_reference_function(p_oid OID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SET search_path = public, pg_temp
AS $$
    SELECT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_type t ON t.oid = p.prorettype
         WHERE p.oid = p_oid
           AND p.pronamespace = 'public'::regnamespace
           AND p.pronargs = 1
           AND coalesce(p.proargnames[1], '') = ''
           AND t.typcategory = 'A'
           AND EXISTS (SELECT 1 FROM fields f
                        WHERE f.format = 'multi-reference'
                          AND common.dd_computed_column_name(f.format, f.field_name) = p.proname))
$$;

COMMENT ON FUNCTION common.dd_is_multi_reference_function(OID) IS
'TRUE for a generated multi-reference read function: a function in public of one unnamed argument that returns an array, named <field>_get after a field of format multi-reference.';

-- =====================================================
-- UNIQUE VALUE PREDICATE
-- =====================================================
-- The WHERE clause of the partial unique index a unique_value field gets.
-- NULL never counts as a value. On a TEXT column the empty string does not
-- either: it is what a text field that was left out holds, so any number of
-- rows may carry it. The test is the column's type, not the JSON type of the
-- format: a date, a timestamp, a uuid and the other formats that travel as a
-- JSON string have no empty value, and comparing such a column with '' fails
-- when the index is built, because '' cannot be cast to its type.
CREATE OR REPLACE FUNCTION common.dd_unique_predicate(p_field fields)
RETURNS TEXT AS $$
    SELECT CASE WHEN common.field_data_type(p_field.format, p_field."precision", p_field.reference_table) = 'TEXT'
                THEN format('%I IS NOT NULL AND %I != ''''', p_field.field_name, p_field.field_name)
                ELSE format('%I IS NOT NULL', p_field.field_name)
           END;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_unique_predicate(fields) IS
'The WHERE clause of a unique_value field''s partial unique index: NULL is left out for every column type, and the empty string as well for a TEXT column.';

-- =====================================================
-- GENERATED INDEX NAMES
-- =====================================================
-- A field's indexes are named after its table and itself: idx_<table>_<field>
-- for a reference, <table>_<field>_unique for unique_value. An index name is
-- unique in the schema, not in its table, and the underscore that joins the
-- two parts is also a letter of both: table a_b with field c spells the same
-- name as table a with field b_c. A name longer than 63 bytes is cut, which
-- makes more names the same.
--
-- CREATE INDEX IF NOT EXISTS answers a taken name by doing nothing, so the
-- second field got no index at all: a unique_value that is not enforced, a
-- reference that is not indexed, and nothing to say so. And DROP INDEX IF
-- EXISTS removes whatever carries the name, so turning the second field's
-- unique_value off, or deleting it, dropped the first field's index.
--
-- dd_index_name_free is asked before an index is created. The name is free
-- when nothing in the schema carries it, or when what carries it is already
-- this field's index, which keeps a second run harmless. Anything else
-- refuses the field with 90274. dd_drop_own_index drops an index only when it
-- is on the field's own table, so a name that belongs to another table is
-- left alone.
CREATE OR REPLACE FUNCTION common.dd_index_name_free(p_table TEXT, p_rel TEXT, p_field TEXT, p_index TEXT)
RETURNS VOID AS $$
DECLARE
    v_used_by TEXT;
    v_own     BOOLEAN;
BEGIN
    SELECT COALESCE(t.relname::text, c.relname::text),
           COALESCE(i.indrelid = pg_catalog.to_regclass(format('public.%I', p_rel))
                    AND a.attname = p_field::name, FALSE)
      INTO v_used_by, v_own
      FROM pg_catalog.pg_class c
      LEFT JOIN pg_catalog.pg_index i ON i.indexrelid = c.oid
      LEFT JOIN pg_catalog.pg_class t ON t.oid = i.indrelid
      LEFT JOIN pg_catalog.pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = i.indkey[0]
     WHERE c.relname = p_index::name
       AND c.relnamespace = 'public'::regnamespace;

    IF FOUND AND NOT v_own THEN
        RAISE EXCEPTION 'Field ${field_name} on ${table} cannot get its index: the name ${name} is already used by ${used_by}'
            USING ERRCODE = '90274',
                  HINT = jsonb_build_object('table', p_table, 'field_name', p_field,
                                            'name', p_index::name::text, 'used_by', v_used_by)::text;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_index_name_free(TEXT, TEXT, TEXT, TEXT) IS
'Raises 90274 when the generated index name of a field is carried by anything other than that field''s own index. The cast applies the truncation PostgreSQL gives a name longer than 63 bytes.';

CREATE OR REPLACE FUNCTION common.dd_drop_own_index(p_rel TEXT, p_index TEXT)
RETURNS BOOLEAN AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_index i
          JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
         WHERE c.relname = p_index::name
           AND c.relnamespace = 'public'::regnamespace
           AND i.indrelid = pg_catalog.to_regclass(format('public.%I', p_rel))) THEN
        RETURN FALSE;
    END IF;
    EXECUTE format('DROP INDEX public.%I', p_index);
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_drop_own_index(TEXT, TEXT) IS
'Drops a generated index when it is an index of the given table, and leaves a relation of that name on any other table alone. Returns whether it dropped one.';

-- =====================================================
-- ENUM HELPER FUNCTIONS
-- =====================================================
-- An entry of enum_values is a plain value ("active") or a value with its
-- display label ({"value": "on_hold", "label": "On hold"}), and optionally a
-- description, color and icon for the UI. Only the values reach the CHECK
-- constraint and the column default.
-- Centralized handling of enum default behavior:
--   • enum_value_list        -- the values of an enum_values array, without labels.
--   • effective_enum_values  -- expands enum_values with '' for non-required enums,
--                               so empty defaults are accepted by the CHECK constraint.
--   • effective_enum_default -- resolves the actual column default for an enum field
--                               from its explicit default_value.

CREATE OR REPLACE FUNCTION common.enum_value_list(p_enum_values JSONB)
RETURNS JSONB AS $$
    SELECT jsonb_agg(CASE WHEN jsonb_typeof(e) = 'object' THEN e -> 'value' ELSE e END ORDER BY n)
      FROM jsonb_array_elements(p_enum_values) WITH ORDINALITY AS t(e, n);
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.enum_value_list IS
'Returns the values of an enum_values array in order, taking the "value" of an entry that is a {value, label, ...} object. NULL for an empty array.';

CREATE OR REPLACE FUNCTION common.effective_enum_values(p_input_type TEXT, p_enum_values JSONB)
RETURNS JSONB AS $$
BEGIN
    IF p_enum_values IS NULL OR jsonb_typeof(p_enum_values) != 'array' OR jsonb_array_length(p_enum_values) = 0 THEN
        RETURN p_enum_values;
    END IF;
    -- For non-required enums, ensure '' is in the allowed list so the implicit
    -- empty-string default does not violate the CHECK constraint.
    IF p_input_type IS DISTINCT FROM 'required' AND NOT (common.enum_value_list(p_enum_values) @> '[""]'::jsonb) THEN
        RETURN p_enum_values || '[""]'::jsonb;
    END IF;
    RETURN p_enum_values;
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.effective_enum_values IS
'Returns the effective list of allowed enum entries, values and {value, label} objects as stored: appends '''' for non-required enums so that the implicit empty-string default is accepted by the CHECK constraint.';

-- A required enum without an explicit default gets '' like any other, which its
-- required check refuses: a write that leaves it out fails rather than saving a
-- value nobody chose.
--
-- p_input_type and p_enum_values decide nothing, and the signature keeps them
-- on purpose. Each migration file commits on its own, and
-- 0250_public_functions.sql calls this function, so dropping the signature here
-- would make get_schema() fail on a live database until that later file commits.
CREATE OR REPLACE FUNCTION common.effective_enum_default(p_default_value TEXT, p_input_type TEXT, p_enum_values JSONB)
RETURNS TEXT AS $$
BEGIN
    IF p_default_value IS NOT NULL AND trim(p_default_value) != '' THEN
        RETURN p_default_value;
    END IF;
    RETURN '';
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.effective_enum_default IS
'Computes the effective default for an enum field: explicit default_value if set, else empty string, which the required check of a required enum refuses.';

-- Nullability is derived on demand from a field's format via the is_nullable()
-- function above; callers invoke is_nullable(format) directly rather than reading
-- a stored column (no is_nullable column is materialized on the fields table).

-- =====================================================
-- HELPER FUNCTION: QUOTE DEFAULT VALUE
-- =====================================================
-- Properly quotes default values based on data type
-- Properly quotes default values based on data type for DDL statements

-- SECURITY: the result of this function is interpolated verbatim (%s) into
-- ALTER TABLE ... DEFAULT statements that run inside SECURITY DEFINER triggers,
-- i.e. as the table owner. fields.default_value is writable by every holder of
-- the admin permission, so this function must NEVER return caller-supplied text
-- unquoted. A default is a VALUE, not an expression: a quoted string literal is
-- cast by PostgreSQL to the column type, so quote_literal() is the safe general
-- case. Only a fixed allow-list of well-known, argument-less SQL expressions and
-- plain numeric/boolean/NULL literals are emitted bare.
CREATE OR REPLACE FUNCTION common.quote_default_value(p_default_value TEXT, p_data_type TEXT)
RETURNS TEXT AS $$
DECLARE
    v_value TEXT := trim(p_default_value);
    v_upper TEXT;
BEGIN
    -- If default value is NULL or empty, return as-is
    IF p_default_value IS NULL OR v_value = '' THEN
        RETURN p_default_value;
    END IF;

    v_upper := upper(v_value);

    -- The NULL keyword
    IF v_upper = 'NULL' THEN
        RETURN 'NULL';
    END IF;

    -- Boolean constants for boolean columns (t/f are normalized to keywords)
    IF p_data_type = 'BOOLEAN' AND v_upper IN ('TRUE', 'FALSE', 'T', 'F') THEN
        RETURN CASE WHEN v_upper IN ('TRUE', 'T') THEN 'TRUE' ELSE 'FALSE' END;
    END IF;

    -- Plain numeric constants for numeric columns (NUMERIC(18, n) included)
    IF p_data_type ~ '^(INTEGER|BIGINT|SMALLINT|NUMERIC|DECIMAL|REAL|DOUBLE PRECISION)'
       AND v_value ~ '^-?[0-9]+([.][0-9]+)?$' THEN
        RETURN v_value;
    END IF;

    -- Allow-listed argument-less SQL expressions (exact, case-insensitive match)
    IF v_upper IN (
        'CURRENT_TIMESTAMP', 'CURRENT_DATE', 'CURRENT_TIME',
        'LOCALTIMESTAMP', 'LOCALTIME',
        'NOW()', 'CLOCK_TIMESTAMP()', 'STATEMENT_TIMESTAMP()', 'TRANSACTION_TIMESTAMP()',
        'GEN_RANDOM_UUID()',
        'CURRENT_USER', 'SESSION_USER'
    ) THEN
        RETURN v_upper;
    END IF;

    -- Everything else is a literal value; PostgreSQL casts it to the column type
    -- (so '[]' works for JSONB, '2026-01-01' for DATE, '1e3' for NUMERIC, ...).
    RETURN quote_literal(p_default_value);
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.quote_default_value IS
'Quotes a fields.default_value for use in DDL. Returns bare text only for NULL, boolean and numeric literals and a fixed allow-list of argument-less SQL expressions (CURRENT_TIMESTAMP, now(), gen_random_uuid(), ...); every other value becomes a quoted string literal that PostgreSQL casts to the column type. Never returns caller-supplied text unquoted.';

-- CURRENT_USER or $user_id as the default of a reference or parent field to
-- users means the id of the signed-in user, the way CURRENT_DATE on a date field
-- means today. PostgreSQL's own CURRENT_USER is the session's role name, the same
-- for every signed-in user, and a BIGINT key column cannot hold it. This test is
-- the one place that decides it, for the column default, for get_schema and for
-- the guard on fields.
CREATE OR REPLACE FUNCTION common.dd_is_current_user_default(p_format TEXT, p_reference_table TEXT, p_default_value TEXT)
RETURNS BOOLEAN AS $$
    SELECT coalesce(common.dd_is_fk_format(p_format)
                    AND common.dd_reference_target(p_reference_table) = 'users'
                    AND upper(trim(p_default_value)) IN ('CURRENT_USER', '$USER_ID'), FALSE);
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_is_current_user_default(TEXT, TEXT, TEXT) IS
'Whether a field''s default means the signed-in user''s id: CURRENT_USER or $user_id, in any case, on a reference or parent field to users, filtered or not.';

-- What a date or time default means, decided in one place for the column default
-- and the guard on fields. Two problems meet here:
--
-- today, tomorrow, yesterday and now, and $today and $now (the names a rule reads),
-- are PostgreSQL input strings, not expressions. As a quoted literal PostgreSQL
-- converts them once, when the default is set, and every record would get the day
-- the field was saved.
--
-- The SQL keywords run on every insert, but CURRENT_DATE, LOCALTIME and a moment
-- cast to a date or a time read the calendar and the clock in the inserting
-- session's time zone, which a client can change. Two rows written at the same
-- moment could get different days. A rule's $today and $now run in UTC
-- (build_record_logic_trigger pins timezone UTC for the same reason), so a default
-- read in the session's zone could also disagree with the rule that checks it.
--
-- So each of them becomes a fixed expression that reads the day or the clock in
-- UTC. A moment on a date-time column needs nothing: it does not depend on a time
-- zone, so the keywords stay as written there. CURRENT_DATE on a date-time column
-- means midnight and becomes UTC midnight, as today does. tomorrow and yesterday
-- count the day on the date before it becomes a timestamp, because adding an
-- interval of one day to a timestamptz follows the session's daylight saving time.
--
-- The result is built from the constants below only; no text of the caller reaches
-- it. NULL means the value is none of these, or names what the column cannot hold
-- (a day on a time column, a clock time on a date column). The value then goes to
-- quote_default_value like any other.
CREATE OR REPLACE FUNCTION common.dd_date_token_default(p_default_value TEXT, p_data_type TEXT)
RETURNS TEXT AS $$
DECLARE
    v_value CONSTANT TEXT := upper(trim(coalesce(p_default_value, '')));
    v_day   CONSTANT BOOLEAN := v_value IN ('TODAY', '$TODAY', 'TOMORROW', 'YESTERDAY');
    v_now   CONSTANT BOOLEAN := v_value IN ('NOW', '$NOW');
    v_shift CONSTANT TEXT := CASE v_value WHEN 'TOMORROW' THEN ' + 1' WHEN 'YESTERDAY' THEN ' - 1' ELSE '' END;
    -- The moment each value reads: statement_timestamp() and clock_timestamp()
    -- keep their own, everything else the start of the transaction, as now() does.
    v_base  CONSTANT TEXT := CASE
        WHEN v_day OR v_now OR v_value IN ('CURRENT_DATE', 'CURRENT_TIME', 'CURRENT_TIMESTAMP', 'LOCALTIME',
                                           'LOCALTIMESTAMP', 'NOW()', 'TRANSACTION_TIMESTAMP()')
            THEN 'CURRENT_TIMESTAMP'
        WHEN v_value = 'STATEMENT_TIMESTAMP()' THEN 'statement_timestamp()'
        WHEN v_value = 'CLOCK_TIMESTAMP()' THEN 'clock_timestamp()'
    END;
BEGIN
    IF v_base IS NULL THEN
        RETURN NULL;
    END IF;
    RETURN CASE p_data_type
        WHEN 'DATE' THEN
            CASE WHEN v_value NOT IN ('CURRENT_TIME', 'LOCALTIME')
                 THEN '((' || v_base || ' AT TIME ZONE ''UTC'')::date' || v_shift || ')' END
        WHEN 'TIMESTAMPTZ' THEN
            CASE WHEN v_day OR v_value = 'CURRENT_DATE'
                 THEN '(((' || v_base || ' AT TIME ZONE ''UTC'')::date' || v_shift || ')::timestamp AT TIME ZONE ''UTC'')'
                 WHEN v_now THEN v_base END
        WHEN 'TIME' THEN
            CASE WHEN NOT v_day AND v_value <> 'CURRENT_DATE'
                 THEN '((' || v_base || ' AT TIME ZONE ''UTC'')::time)' END
    END;
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_date_token_default(TEXT, TEXT) IS
'The column default of a date, date-time or time field whose default is a relative day or moment: today, tomorrow, yesterday, now, $today or $now in any case, or a date or time keyword (CURRENT_DATE, now(), LOCALTIME, ...) on a column where the session''s time zone would change what it stores. Returns a fixed expression that reads the day or the clock in UTC, or NULL for any other value.';

-- The column default a field resolves to, shared by the ADD COLUMN and the
-- SET DEFAULT paths. A blank default_value is not "no default": every NOT NULL
-- column carries one, so a blank falls back to the zero value of the column
-- type. Without that fallback, clearing a default would DROP it and leave an
-- insert that omits the column failing on NOT NULL.
--
-- The current-user default is the fixed text rbac.user_id_or_null(). PostgreSQL
-- evaluates it for every inserted row that leaves the column out, in the
-- inserting session, so the row gets the id of whoever writes it, and NULL in a
-- session without claims. rbac.user_id_or_null() is the one place that resolves
-- the signed-in user; nothing here reads the client-writable app.* settings.
--
-- A relative day or moment on a date, date-time or time column is the fixed text
-- dd_date_token_default returns, which reads the day or the clock in UTC on
-- every insert.
CREATE OR REPLACE FUNCTION common.dd_column_default(p_format TEXT, p_default_value TEXT, p_input_type TEXT, p_enum_values JSONB, p_data_type TEXT, p_reference_table TEXT DEFAULT '')
RETURNS TEXT AS $$
DECLARE
    v_resolved TEXT := CASE WHEN p_format = 'enum'
                            THEN common.effective_enum_default(p_default_value, p_input_type, p_enum_values)
                            ELSE p_default_value END;
    v_relative TEXT := common.dd_date_token_default(v_resolved, p_data_type);
BEGIN
    IF common.dd_is_current_user_default(p_format, p_reference_table, p_default_value) THEN
        RETURN 'rbac.user_id_or_null()';
    END IF;

    IF v_relative IS NOT NULL THEN
        RETURN v_relative;
    END IF;

    IF v_resolved IS NOT NULL AND trim(v_resolved) <> '' THEN
        RETURN common.quote_default_value(v_resolved, p_data_type);
    END IF;

    IF common.is_nullable(p_format) THEN
        RETURN NULL;
    END IF;

    RETURN CASE
        WHEN p_data_type IN ('JSONB', 'JSON') AND p_format = 'array' THEN '''[]''::jsonb'
        WHEN p_data_type IN ('JSONB', 'JSON') THEN '''{}''::jsonb'
        WHEN p_data_type = 'TEXT' THEN ''''''
        WHEN p_data_type IN ('INTEGER', 'BIGINT', 'SMALLINT') THEN '0'
        WHEN p_data_type IN ('REAL', 'DOUBLE PRECISION') OR p_data_type LIKE 'NUMERIC%' OR p_data_type LIKE 'DECIMAL%' THEN '0.0'
        WHEN p_data_type = 'BOOLEAN' THEN 'FALSE'
        WHEN p_data_type IN ('TIMESTAMP', 'TIMESTAMPTZ') THEN 'CURRENT_TIMESTAMP'
        WHEN p_data_type = 'DATE' THEN 'CURRENT_DATE'
        -- No time at all and no bytes are the zero values of a duration and
        -- of a binary field. An empty binary value is also what a required
        -- binary field refuses (dd_required_test).
        WHEN p_data_type = 'INTERVAL' THEN '''0''::interval'
        WHEN p_data_type = 'BYTEA' THEN '''''::bytea'
    END;
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_column_default(TEXT, TEXT, TEXT, JSONB, TEXT, TEXT) IS
'The DDL default expression for a field: rbac.user_id_or_null() for the current-user default of a reference or parent field to users (dd_is_current_user_default), else the UTC expression of a relative day or moment on a date, date-time or time column (dd_date_token_default), else its default_value (resolved through effective_enum_default for an enum, quoted by quote_default_value), else the zero value of a NOT NULL column type, else NULL for a nullable format.';

-- =====================================================
-- REQUIRED FIELDS
-- =====================================================
-- A field with input_type 'required' refuses a missing value at the table, so
-- every writer is covered, not only forms. The rule belongs to the field's
-- metadata and nothing else: no field, the label included, gets special
-- treatment here.
--
-- A field can become required while rows are missing its value: added with a
-- default that is itself a missing value, or changed to required. Those rows are
-- left as they are and stay readable, and each UPDATE of one fails until the value
-- is filled in, whatever columns it changes, because a CHECK judges the whole row.
-- That includes the updates the platform makes on someone else's behalf: the
-- sign-in refresh of a users row, a rollup total written to its parent, an is_a
-- write routine, a delete mode clear on another field, the ON UPDATE CASCADE of an
-- entity or permission rename, the module version bump, and the computed and
-- rollup backfills. Filling in the value, or making the field optional again, lets
-- them through. Refusing the change instead would make a field impossible to
-- require on a table whose rows cannot all be filled first, a file field among
-- them, since no default counts as a file.
--
-- Where the platform inserts the rows itself, a missing value would refuse the
-- platform rather than a writer who can supply it, so there the field needs a
-- default that meets the rule (validate_required_platform_insert).
--
-- Everything below has to be safe on a live database with no maintenance window,
-- which decides the shape of it:
--   * Adding a CHECK takes ACCESS EXCLUSIVE, and validating it scans the table
--     while holding that lock. So the check always goes on NOT VALID, which takes
--     the lock only for a moment, and any search for missing values runs first as
--     a plain read that blocks nobody.
--   * The name sorts before <rel>_<field>_check on purpose. PostgreSQL runs CHECK
--     constraints in name order, so an empty required enum raises 90258 before its
--     own check returns 23514.

-- The condition a value of this field must meet, or NULL when the field gets no
-- check:
--   * a key is already constrained by being the key;
--   * an input_type_rule can turn 'required' off per record, so a static check
--     would refuse writes the rule allows;
--   * a parent is NOT NULL and its fallback fails the foreign key;
--   * numbers and booleans have no missing value: 0 and false are real ones, and
--     a rating is the exception because its own format defines 0 as not rated.
-- The enum and rating branches come before the type: an enum is stored as TEXT, and
-- field_data_type would also send a text-keyed parent down the TEXT branch.
-- The text test is a character class rather than \S because this text is run as DDL in
-- the session of whoever edits the field: with standard_conforming_strings off, a
-- backslash would silently turn the pattern into a different one.
CREATE OR REPLACE FUNCTION common.dd_required_test(p_field fields)
RETURNS TEXT AS $$
DECLARE
    v_col TEXT := quote_ident(p_field.field_name);
BEGIN
    IF p_field.input_type IS DISTINCT FROM 'required'
       OR p_field.is_pk
       OR p_field.input_type_rule IS DISTINCT FROM '{}'::jsonb
       OR p_field.format = 'parent' THEN
        RETURN NULL;
    END IF;
    IF common.is_nullable(p_field.format) THEN
        RETURN v_col || ' IS NOT NULL';
    END IF;
    IF p_field.format = 'enum' THEN
        RETURN v_col || ' <> ''''';
    END IF;
    IF p_field.format = 'rating' THEN
        RETURN v_col || ' <> 0';
    END IF;
    RETURN CASE common.field_data_type(p_field.format, p_field."precision", p_field.reference_table)
        WHEN 'TEXT'  THEN v_col || ' ~ ''[^[:space:]]'''
        WHEN 'JSONB' THEN v_col || ' NOT IN (''{}''::jsonb, ''[]''::jsonb, ''null''::jsonb, ''""''::jsonb)'
        WHEN 'BYTEA' THEN 'octet_length(' || v_col || ') > 0'
    END;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_required_test(fields) IS
'The SQL condition a value of a required field must meet, or NULL when the field gets no required check.';

-- Raised from inside the check, because a plain CHECK can only return 23514.
-- VOLATILE on purpose: the planner may evaluate a function with constant arguments
-- early, and this one must only run when the value really is missing. It is granted
-- to the request role because a CHECK runs its functions as the writer.
--
-- The table comes from tableoid so that renaming the entity needs no rebuild. It is
-- stripped of _ext because the hint names the entity, and an entity name cannot end
-- in _ext (valid_table_name).
CREATE OR REPLACE FUNCTION common.dd_raise_required(p_table OID, p_field TEXT)
RETURNS BOOLEAN AS $$
DECLARE
    v_table TEXT;
BEGIN
    SELECT regexp_replace(c.relname::text, '_ext$', '') INTO v_table
      FROM pg_catalog.pg_class c WHERE c.oid = p_table;
    RAISE EXCEPTION 'Field ${field_name} on ${table} is required'
        USING ERRCODE = '90258',
              HINT = jsonb_build_object('table', v_table, 'field_name', p_field)::text;
END;
$$ LANGUAGE plpgsql VOLATILE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_raise_required(OID, TEXT) IS
'Raises 90258 for a missing value on a required field. Called from the required check of the field, only when the value is missing.';

-- CASE, not OR: PostgreSQL does not promise to evaluate OR from left to right, and
-- this function raises when it runs.
CREATE OR REPLACE FUNCTION common.dd_required_check_expr(p_field fields)
RETURNS TEXT AS $$
    SELECT format('CASE WHEN %s THEN TRUE ELSE common.dd_raise_required(tableoid, %L) END',
                  common.dd_required_test(p_field), p_field.field_name)
     WHERE common.dd_required_test(p_field) IS NOT NULL;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_required_check_expr(fields) IS
'The expression of a required field''s check, or NULL when the field gets none.';

CREATE OR REPLACE FUNCTION common.dd_constraint_exists(p_rel TEXT, p_name TEXT)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint c
         WHERE c.conrelid = pg_catalog.to_regclass(format('public.%I', p_rel))
           AND c.conname = p_name::name);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_constraint_exists(TEXT, TEXT) IS
'Whether a table has a constraint of this name. The cast applies the truncation PostgreSQL gives a name longer than 63 bytes.';

CREATE OR REPLACE FUNCTION common.dd_relation_has_rows(p_rel TEXT)
RETURNS BOOLEAN AS $$
DECLARE
    v_found BOOLEAN;
BEGIN
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I)', p_rel) INTO v_found;
    RETURN v_found;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_relation_has_rows(TEXT) IS
'Whether a table has any row. Reads at most one row, so it is safe under a lock.';

-- A plain read, so writers carry on while it runs. Call it before anything in the
-- transaction has locked the table: it scans until it finds a missing value, and
-- under a lock that scan would block every other session.
CREATE OR REPLACE FUNCTION common.dd_field_has_missing(p_field fields, p_rel TEXT)
RETURNS BOOLEAN AS $$
DECLARE
    v_test  TEXT := common.dd_required_test(p_field);
    v_found BOOLEAN;
BEGIN
    IF v_test IS NULL THEN
        RETURN FALSE;
    END IF;
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I WHERE (%s) IS NOT TRUE)', p_rel, v_test) INTO v_found;
    RETURN v_found;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_field_has_missing(fields, TEXT) IS
'Whether any row is missing a value for a required field. A plain read: call it before the transaction locks the table.';

-- Whether the column's default meets the field's condition. A row that leaves the
-- field out takes that default, so this answers for every such row without reading
-- one: the rows of a table whose column was just added (apply_field_ddl), and the
-- rows the platform inserts without the field (dd_platform_insert_breaks).
--
-- The current-user default is the exception: a default never changes records that
-- already exist, and this one would stamp every existing row with whoever saves the
-- field. The column is added without it and the default is set afterwards, so the
-- existing rows get no value at all, and a row the platform inserts may have no
-- signed-in user to take, as at a first sign-in. That fails a required field's
-- condition, and a parent field, whose column is NOT NULL, cannot take the rows in
-- any case.
CREATE OR REPLACE FUNCTION common.dd_required_default_ok(p_field fields)
RETURNS BOOLEAN AS $$
DECLARE
    v_test TEXT := common.dd_required_test(p_field);
    v_type TEXT := common.field_data_type(p_field.format, p_field."precision", p_field.reference_table);
    v_ok   BOOLEAN;
BEGIN
    IF common.dd_is_current_user_default(p_field.format, p_field.reference_table, p_field.default_value) THEN
        RETURN v_test IS NULL AND p_field.format <> 'parent';
    END IF;
    IF v_test IS NULL THEN
        RETURN TRUE;
    END IF;
    EXECUTE format('SELECT (%s) IS TRUE FROM (SELECT %s::%s AS %I) s',
        v_test,
        coalesce(common.dd_column_default(p_field.format, p_field.default_value, p_field.input_type, p_field.enum_values, v_type, p_field.reference_table), 'NULL'),
        v_type,
        p_field.field_name) INTO v_ok;
    RETURN v_ok;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_required_default_ok(fields) IS
'Whether a row that leaves the field out takes a value from the column''s default that meets the field''s condition. False for the current-user default on a required or parent field: existing rows never take that default, and a platform insert may have no signed-in user.';

-- The lock_timeout makes a busy table give up instead of queueing live traffic behind
-- this ALTER: a waiting ACCESS EXCLUSIVE request blocks every session that arrives
-- after it. The caller sees 55P03 with nothing changed, and can retry.
CREATE OR REPLACE FUNCTION common.dd_add_required_check(p_field fields, p_rel TEXT)
RETURNS VOID AS $$
DECLARE
    v_expr TEXT := common.dd_required_check_expr(p_field);
    v_name TEXT := format('%s_%s_assert', p_rel, p_field.field_name);
BEGIN
    IF v_expr IS NULL OR common.dd_constraint_exists(p_rel, v_name) THEN
        RETURN;
    END IF;
    EXECUTE format('ALTER TABLE %I ADD CONSTRAINT %I CHECK (%s) NOT VALID', p_rel, v_name, v_expr);
END;
$$ LANGUAGE plpgsql SET lock_timeout = '2s' SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_add_required_check(fields, TEXT) IS
'Adds the required check of a field NOT VALID, unless it has one or gets none. Takes its lock for a moment and gives up after 2 s.';

-- Looks before it drops: DROP CONSTRAINT IF EXISTS takes the table lock even when
-- there is nothing to drop. Returns whether there was one.
CREATE OR REPLACE FUNCTION common.dd_drop_required_check(p_rel TEXT, p_field_name TEXT)
RETURNS BOOLEAN AS $$
DECLARE
    v_name TEXT := format('%s_%s_assert', p_rel, p_field_name);
BEGIN
    IF NOT common.dd_constraint_exists(p_rel, v_name) THEN
        RETURN FALSE;
    END IF;
    EXECUTE format('ALTER TABLE %I DROP CONSTRAINT %I', p_rel, v_name);
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SET lock_timeout = '2s' SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_drop_required_check(TEXT, TEXT) IS
'Drops the required check of a field if it has one, and returns whether it did.';

-- Why a required field that has no check yet must not get one now, or NULL when it
-- may. Missing values in existing rows show that live writers may not send this
-- field, and enforcing it would start refusing them: a later pass adds the check once
-- the rows are clean. A cleared reference would make every delete of its parent fail.
-- A plain read: call it before the transaction locks the table.
CREATE OR REPLACE FUNCTION common.dd_required_skip_reason(p_field fields, p_rel TEXT)
RETURNS TEXT AS $$
BEGIN
    IF common.dd_required_test(p_field) IS NULL THEN
        RETURN NULL;
    END IF;
    IF p_field.format = 'reference' AND p_field.reference_delete_mode = 'clear' THEN
        RETURN 'its delete mode is clear';
    END IF;
    IF common.dd_field_has_missing(p_field, p_rel) THEN
        RETURN 'rows have no value for it';
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_required_skip_reason(fields, TEXT) IS
'Why an existing required field must not get its check yet, or NULL when it may. Reads the table, so call it before locking it.';

-- The refusal comes from the plain read before the ALTER, in the sentence PostgreSQL
-- itself uses and carrying the constraint's name, because that name is the token
-- docs/error-contract.md promises a client for a 23514.
--
-- A required enum leaves '' out of its list, yet a row holding '' is not holding a
-- value outside it: it is missing its value, and a field may become required while
-- rows are (REQUIRED FIELDS above). Such a row keeps its '' and refuses an update
-- until a value is chosen.
CREATE OR REPLACE FUNCTION common.dd_check_enum_values_cover_rows(p_field fields, p_rel TEXT)
RETURNS VOID AS $$
DECLARE
    v_list  TEXT;
    v_found BOOLEAN;
    v_name  TEXT := format('%s_%s_check', p_rel, p_field.field_name);
BEGIN
    SELECT string_agg(quote_literal(value), ', ') INTO v_list
      FROM jsonb_array_elements_text(common.enum_value_list(common.effective_enum_values(p_field.input_type, p_field.enum_values))) AS value;
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I WHERE %I NOT IN (%s)%s)', p_rel, p_field.field_name, v_list,
                   CASE WHEN p_field.input_type = 'required' THEN format(' AND %I <> %L', p_field.field_name, '') ELSE '' END)
      INTO v_found;
    IF v_found THEN
        RAISE EXCEPTION 'check constraint "%" of relation "%" is violated by some row', v_name, p_rel
            USING ERRCODE = '23514', CONSTRAINT = v_name, TABLE = p_rel;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_check_enum_values_cover_rows(fields, TEXT) IS
'Raises 23514 when a row holds a value outside the enum values of a field. A plain read: call it before locking the table.';

-- The list and the name are the only copy of an enum's check. An empty table is
-- validated, which costs nothing and leaves a fresh install's constraint VALID,
-- the same as pg_dump prints it. A table with rows goes on NOT VALID, because
-- validating would scan under the lock; its caller has already looked at the rows.
CREATE OR REPLACE FUNCTION common.dd_replace_enum_check(p_field fields, p_rel TEXT)
RETURNS VOID AS $$
DECLARE
    v_list TEXT;
    v_name TEXT := format('%s_%s_check', p_rel, p_field.field_name);
BEGIN
    EXECUTE format('ALTER TABLE %I DROP CONSTRAINT IF EXISTS %I', p_rel, v_name);
    IF p_field.format IS DISTINCT FROM 'enum'
       OR p_field.enum_values IS NULL
       OR jsonb_typeof(p_field.enum_values) <> 'array'
       OR jsonb_array_length(p_field.enum_values) = 0 THEN
        RETURN;
    END IF;
    SELECT string_agg(quote_literal(value), ', ') INTO v_list
      FROM jsonb_array_elements_text(common.enum_value_list(common.effective_enum_values(p_field.input_type, p_field.enum_values))) AS value;
    EXECUTE format('ALTER TABLE %I ADD CONSTRAINT %I CHECK (%I IN (%s))%s',
        p_rel, v_name, p_field.field_name, v_list,
        CASE WHEN common.dd_relation_has_rows(p_rel) THEN ' NOT VALID' ELSE '' END);
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_replace_enum_check(fields, TEXT) IS
'Replaces the CHECK listing the allowed values of an enum field, or drops it when the field is no longer an enum with values.';

-- ON DELETE SET NULL on a column that may not be NULL makes every delete of a
-- referenced record fail (23502). A parent field's column is always NOT NULL,
-- so clear is refused on it outright (90282); a reference is refused only while
-- it is required (90257). Refused only when the row is new or one of these
-- columns changes: a field that already has this combination from before this
-- rule must stay editable, and a cascade that renames the referenced entity
-- must go through.
CREATE OR REPLACE FUNCTION common.validate_required_delete_mode()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.format = 'parent'
       AND (TG_OP = 'INSERT'
            OR OLD.reference_delete_mode IS DISTINCT FROM NEW.reference_delete_mode
            OR OLD.format IS DISTINCT FROM NEW.format) THEN
        RAISE EXCEPTION 'Field ${field_name} on ${table} is a parent field and cannot use delete mode clear'
            USING ERRCODE = '90282',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'hint', 'Use restrict or cascade, or make it a reference with clear.')::text;
    END IF;
    IF NEW.format = 'reference'
       AND common.dd_required_test(NEW) IS NOT NULL
       AND (TG_OP = 'INSERT'
            OR OLD.input_type IS DISTINCT FROM NEW.input_type
            OR OLD.input_type_rule IS DISTINCT FROM NEW.input_type_rule
            OR OLD.reference_delete_mode IS DISTINCT FROM NEW.reference_delete_mode
            OR OLD.format IS DISTINCT FROM NEW.format) THEN
        RAISE EXCEPTION 'Field ${field_name} on ${table} cannot be required while its delete mode is clear'
            USING ERRCODE = '90257',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name)::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.validate_required_delete_mode() IS
'BEFORE INSERT/UPDATE guard on fields: refuses a parent field whose delete mode is clear (90282) and a required reference whose delete mode is clear (90257), because ON DELETE SET NULL on a column that may not be NULL would make every delete of a referenced record fail.';

CREATE OR REPLACE TRIGGER validate_required_delete_mode_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    WHEN (common.dd_is_fk_format(NEW.format) AND NEW.reference_delete_mode = 'clear')
    EXECUTE FUNCTION common.validate_required_delete_mode();

-- Whether a required field would refuse rows the platform inserts itself. A writer
-- refused for a missing value can send it; the platform cannot, so there a missing
-- value breaks the platform: a new user could not sign in, a permission or a role
-- could not be created, a migrate would stop. The entities and the inserts that
-- write them without fields of an admin's choosing:
--   * users: the first sign-in (rbac.get_userinfo in 0080_rbac_functions.sql),
--     which has only the identity provider's claims;
--   * user_roles: the default role every new user gets, and the administrator role
--     of the first one (0100_rbac_rls.sql);
--   * role_permissions: every new permission granted to the administrator role
--     (0080_rbac_functions.sql), and the grants of a .jsonc file;
--   * raci_events: the events a gated state change emits (0370_raci.sql);
--   * modules, roles, permissions, permission_hierarchy, entities, fields and
--     entity_attachables: the rows of a .jsonc file (ensure_entities), and the
--     field and entity rows the data dictionary writes for its own columns.
-- Those inserts supply the platform's own fields, which carry a ctype (id, core,
-- label, audit, and the rule-filled computed, computed_label and rollup), and on
-- raci_events, whose fields come from a .jsonc file and carry none, the columns its
-- insert names. Any other field is the admin's, and must take a value from its
-- default when it is left out. A new insert of a field without a default belongs in
-- this list and in the exemptions beside it.
CREATE OR REPLACE FUNCTION common.dd_platform_insert_breaks(p_field fields)
RETURNS BOOLEAN AS $$
BEGIN
    IF common.dd_required_test(p_field) IS NULL
       OR p_field.table_name NOT IN ('users', 'user_roles', 'role_permissions', 'raci_events',
                                     'modules', 'roles', 'permissions', 'permission_hierarchy',
                                     'entities', 'fields', 'entity_attachables')
       OR coalesce(p_field.ctype, '') <> ''
       OR (p_field.table_name = 'raci_events'
           AND p_field.field_name IN ('process_id', 'entity', 'record_id', 'raci', 'target_role_id', 'status', 'acted_at')) THEN
        RETURN FALSE;
    END IF;
    RETURN NOT common.dd_required_default_ok(p_field);
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_platform_insert_breaks(fields) IS
'Whether a required field would refuse rows the platform inserts itself: an admin''s field, on an entity the platform writes rows of, whose default does not meet the requirement.';

-- Refused only when the field is new or comes to break the rule, so that a field
-- already in that state stays editable, as the delete mode guard above does.
CREATE OR REPLACE FUNCTION common.validate_required_platform_insert()
RETURNS TRIGGER AS $$
BEGIN
    IF common.dd_platform_insert_breaks(NEW)
       AND (TG_OP = 'INSERT' OR NOT common.dd_platform_insert_breaks(OLD)) THEN
        RAISE EXCEPTION 'Field ${field_name} on ${table} cannot be required without a default that fills it: the platform creates ${table} records that leave it out'
            USING ERRCODE = '90216',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'hint', 'Give the field a default that meets the requirement, or require it in the form with an input_type_rule.')::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.validate_required_platform_insert() IS
'BEFORE INSERT/UPDATE guard on fields: refuses a required field on an entity the platform inserts rows into when its default would leave those rows without a value (90216).';

CREATE OR REPLACE TRIGGER validate_required_platform_insert_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    WHEN (NEW.input_type = 'required')
    EXECUTE FUNCTION common.validate_required_platform_insert();

-- Whether a field carries CURRENT_USER or $user_id as its default where the token
-- cannot work. Only a reference or parent field to users holds the signed-in
-- user's id (dd_is_current_user_default). Anywhere else $user_id would be stored
-- as its own text, and CURRENT_USER is PostgreSQL's role name, which a column of
-- any type but TEXT refuses with 42804 when the default is set. A TEXT column
-- keeps the role name, as it always has.
CREATE OR REPLACE FUNCTION common.dd_default_token_misplaced(p_field fields)
RETURNS BOOLEAN AS $$
    SELECT upper(trim(coalesce(p_field.default_value, ''))) IN ('CURRENT_USER', '$USER_ID')
       AND NOT common.dd_is_current_user_default(p_field.format, p_field.reference_table, p_field.default_value)
       AND NOT (upper(trim(p_field.default_value)) = 'CURRENT_USER'
                AND NOT common.dd_is_fk_format(p_field.format)
                AND common.field_data_type(p_field.format, p_field."precision", p_field.reference_table) = 'TEXT');
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_default_token_misplaced(fields) IS
'Whether a field has CURRENT_USER or $user_id as its default where it cannot work: $user_id anywhere but a reference or parent field to users, CURRENT_USER on such a field to another entity or on a column that is not TEXT.';

-- Refuses a field from coming to carry the current-user token where it cannot
-- work. A field that already carried it before this guard existed is not refused
-- for staying that way, so every other edit of it, and a rename of the entity its
-- reference points at, still goes through.
CREATE OR REPLACE FUNCTION common.validate_current_user_default()
RETURNS TRIGGER AS $$
BEGIN
    IF common.dd_default_token_misplaced(NEW)
       AND (TG_OP = 'INSERT' OR NOT common.dd_default_token_misplaced(OLD)) THEN
        RAISE EXCEPTION 'Default ${default_value} of field ${field_name} on ${table} only applies to a reference or parent field to users'
            USING ERRCODE = '90283',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'default_value', NEW.default_value)::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.validate_current_user_default() IS
'BEFORE INSERT/UPDATE guard on fields: refuses CURRENT_USER or $user_id as a default where it cannot mean the signed-in user (90283), see dd_default_token_misplaced. A field that already carried it stays editable.';

CREATE OR REPLACE TRIGGER validate_current_user_default_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    WHEN (upper(trim(NEW.default_value)) IN ('CURRENT_USER', '$USER_ID'))
    EXECUTE FUNCTION common.validate_current_user_default();

-- Whether a date, date-time or time field carries today, tomorrow, yesterday or now
-- in a default that dd_date_token_default does not turn into an expression:
-- 'tomorrow 09:00', '$today + 1', today on a time field. quote_default_value would
-- quote it, and PostgreSQL either refuses the literal or converts it once, when the
-- default is set, so every record would get the day the field was saved, with no
-- error anywhere. An allow-listed expression such as now() is emitted bare and is
-- not one of these. coalesce keeps a NULL default from making the guard's test
-- NULL, which would wave the change through.
CREATE OR REPLACE FUNCTION common.dd_date_word_misplaced(p_field fields)
RETURNS BOOLEAN AS $$
    SELECT coalesce(t.data_type IN ('DATE', 'TIMESTAMPTZ', 'TIME')
                    AND coalesce(p_field.default_value, '') ~* '\m(now|today|tomorrow|yesterday)\M'
                    AND common.dd_date_token_default(p_field.default_value, t.data_type) IS NULL
                    AND left(common.quote_default_value(p_field.default_value, t.data_type), 1) = '''', FALSE)
      FROM (SELECT common.field_data_type(p_field.format, p_field."precision", p_field.reference_table) AS data_type) t;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_date_word_misplaced(fields) IS
'Whether a date, date-time or time field has a default naming today, tomorrow, yesterday or now that is no relative day or moment of dd_date_token_default and no allow-listed expression: as a literal it would store one fixed day, or be refused.';

-- Refuses a field from coming to carry such a default. A field that already
-- carried one before this guard existed is not refused for staying that way, so
-- every other edit of it still goes through.
CREATE OR REPLACE FUNCTION common.validate_date_word_default()
RETURNS TRIGGER AS $$
BEGIN
    IF common.dd_date_word_misplaced(NEW)
       AND (TG_OP = 'INSERT' OR NOT common.dd_date_word_misplaced(OLD)) THEN
        RAISE EXCEPTION 'Default ${default_value} of field ${field_name} on ${table} is not a relative day or time a default can hold'
            USING ERRCODE = '90284',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'default_value', NEW.default_value,
                                            'hint', 'Write today, tomorrow, yesterday, now, $today or $now on its own; a time field takes only now or $now.')::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.validate_date_word_default() IS
'BEFORE INSERT/UPDATE guard on fields: refuses a date, date-time or time default that names today, tomorrow, yesterday or now in any form other than the word on its own (90284), see dd_date_word_misplaced. A field that already carried one stays editable.';

CREATE OR REPLACE TRIGGER validate_date_word_default_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    WHEN (NEW.default_value ~* '(now|today|tomorrow|yesterday)')
    EXECUTE FUNCTION common.validate_date_word_default();

-- =====================================================
-- HELPER FUNCTIONS: BUILD OBJECT COMMENTS
-- =====================================================
-- Centralized construction of the COMMENT ON TABLE / COMMENT ON COLUMN bodies
-- applied by the DDL triggers, so the create and update paths stay identical.
--   • dd_table_comment  -- "<plural_label>" then a blank line + description (when set)
--   • dd_field_comment  -- "<title> (<format>)" then description, plus enum value list

CREATE OR REPLACE FUNCTION common.dd_table_comment(p_plural_label TEXT, p_description TEXT)
RETURNS TEXT AS $$
DECLARE
    v_body TEXT;
BEGIN
    -- Summary line: the plural label
    v_body := COALESCE(trim(p_plural_label), '');
    -- Description paragraph (blank line before it)
    IF p_description IS NOT NULL AND trim(p_description) != '' THEN
        v_body := CASE WHEN v_body = '' THEN '' ELSE v_body || E'\n\n' END || p_description;
    END IF;
    RETURN NULLIF(v_body, '');
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_table_comment IS
'Builds the COMMENT ON TABLE body for an entity: the plural label as a summary line, followed by a blank line and the description when one is set. Returns NULL when both are empty. Used by the entity create and update DDL triggers so both paths stay in sync.';

CREATE OR REPLACE FUNCTION common.dd_field_comment(p_title TEXT, p_format TEXT, p_description TEXT, p_enum_values JSONB)
RETURNS TEXT AS $$
DECLARE
    v_body   TEXT;
    v_values TEXT;
BEGIN
    -- Summary line: "<title> (<format>)"
    v_body := trim(trim(COALESCE(p_title, '')) || ' (' || COALESCE(p_format, '') || ')');
    -- Description paragraph (blank line before it)
    IF p_description IS NOT NULL AND trim(p_description) != '' THEN
        v_body := v_body || E'\n\n' || p_description;
    END IF;
    -- Enum value list: comma-separated allowed values on their own line
    IF p_format = 'enum'
       AND p_enum_values IS NOT NULL
       AND jsonb_typeof(p_enum_values) = 'array'
       AND jsonb_array_length(p_enum_values) > 0 THEN
        SELECT string_agg(value, ', ') INTO v_values
        FROM jsonb_array_elements_text(common.enum_value_list(p_enum_values)) AS value;
        v_body := v_body || E'\n\n' || v_values;
    END IF;
    RETURN NULLIF(v_body, '');
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_field_comment IS
'Builds the COMMENT ON COLUMN body for a field: a "<title> (<format>)" summary line, then the description (when set), then for enum fields a blank line and the comma-separated list of allowed values. Used by the field create and update DDL triggers so both paths stay in sync.';

-- =====================================================
-- RLS POLICIES OF AN ENTITY
-- =====================================================
-- The data dictionary's four policies for a managed entity, from its row in
-- entities. This function creates the INSERT policy, on edit_permission alone,
-- and hands SELECT, UPDATE and DELETE to build_select_rule_policy
-- (0210_computed_validation.sql). When a select_rule is set, SELECT is the rule
-- and UPDATE and DELETE are edit_permission AND the rule; otherwise SELECT is
-- view_permission and UPDATE and DELETE are edit_permission AND
-- view_permission. Every later change of view_permission, edit_permission or
-- select_rule rebuilds those three through the same function, so there is one
-- generator of their text, and an entity is created with exactly the policies a
-- rebuild would give it. create_dd_table calls this for every new entity;
-- 0240_dd_bootstrap_complete.once.sql calls it for the core tables that were
-- registered before the data dictionary existed. Neither runs before
-- 0210_computed_validation.sql has defined build_select_rule_policy.
--
-- The policies go on the entity's physical relation and are named after it
-- (<entity>_ext_select_policy for an is_a or has_a entity): each table of a
-- family carries its own entity's policies only, and the security_invoker view
-- and the invoker write routines apply all of them to a record.
CREATE OR REPLACE FUNCTION common.create_entity_policies(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_edit_permission TEXT;
    v_id_type         TEXT;
    v_rel             TEXT;
BEGIN
    SELECT edit_permission, id_type
      INTO v_edit_permission, v_id_type
      FROM entities
     WHERE table_name = p_table_name;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Table ${table} is not an entity'
            USING ERRCODE = '90231',
                  HINT = jsonb_build_object('table', p_table_name)::text;
    END IF;
    v_rel := common.dd_relation(p_table_name, v_id_type);

    -- The check is wrapped in a scalar sub-select: PostgreSQL then evaluates it once per
    -- statement (InitPlan) instead of once per row (1.7 s vs 10 ms on 100k rows).
    -- 0940_test_policy_subselect_form.sql fails on the bare per-row form.
    EXECUTE format(
        'CREATE POLICY %I ON %I
            FOR INSERT
            TO semantius_user
            WITH CHECK ((SELECT rbac.has_permission(%L)))',
        v_rel || '_insert_policy',
        v_rel,
        v_edit_permission
    );

    -- Takes the entity's name, not its relation: it finds the relation itself.
    PERFORM common.build_select_rule_policy(p_table_name);
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.create_entity_policies(TEXT) IS
'Creates the four RLS policies of a managed entity on its physical relation from its entities row: INSERT on edit_permission here, and SELECT, UPDATE and DELETE through build_select_rule_policy, which every later permission or select_rule change calls as well (UPDATE and DELETE on edit_permission and view_permission, or on edit_permission and the select_rule). Called by create_dd_table for every new entity and once for the core tables registered before the data dictionary existed.';

-- =====================================================
-- TRIGGER FUNCTION: CREATE TABLE ON INSERT
-- =====================================================

CREATE OR REPLACE FUNCTION common.create_dd_table()
RETURNS TRIGGER AS $$
DECLARE
    v_create_sql TEXT;
    v_comment    TEXT;
    v_sequence_name TEXT;
    v_key        RECORD;
    v_existed    BOOLEAN;
    v_derived    BOOLEAN := NEW.id_type IN ('is_a', 'has_a');
    v_rel        TEXT := common.dd_relation(NEW.table_name, NEW.id_type);
    v_name       TEXT;
    v_actor_type TEXT;
BEGIN
    -- Skip DDL execution if table is not managed
    IF NOT NEW.managed THEN
        RAISE NOTICE 'Skipping table creation for "%" (managed=false)', NEW.table_name;
        RETURN NEW;
    END IF;

    -- Suppress IF NOT EXISTS/IF EXISTS notices. build_select_rule_policy drops
    -- the rule functions, policies and row move triggers before it builds them,
    -- and on a new entity each of those DROPs would print a "does not exist,
    -- skipping" NOTICE. Below the managed test, so the NOTICE above still
    -- reaches the caller. SET LOCAL holds to the end of the transaction, as it
    -- does in add_dd_field, which the field rows inserted at the end of this
    -- function fire anyway; the .jsonc loader puts the caller's level back
    -- before each NOTICE of its own, from semantius.notice_level.
    SET LOCAL client_min_messages = WARNING;

    -- Raises 90234 for id_type computed, before anything is created.
    v_key := common.dd_id_column_ddl(NEW.table_name, NEW.id_column, NEW.id_type);

    -- The four audit columns follow the key and the label, in their field
    -- order: updated_at, updated_by, created_at, created_by. created_by and
    -- updated_by are created here rather than by their field rows below so
    -- that they sit in that order; the rows then add their foreign keys,
    -- indexes and comments (add_dd_field skips only the ADD COLUMN for a column
    -- that exists). They take the type of the users key, as any reference does.
    v_actor_type := common.field_data_type('reference', NULL, 'users');

    IF v_derived THEN
        -- An is_a or has_a entity is the view <entity> over the table
        -- <entity>_ext and its bases. Neither name may be taken: unlike a
        -- plain entity, which adopts a table that is already there, this one
        -- has nothing to adopt, and CREATE TABLE IF NOT EXISTS would silently
        -- keep a stranger's table as its storage.
        FOREACH v_name IN ARRAY ARRAY[NEW.table_name, v_rel] LOOP
            IF to_regclass(format('public.%I', v_name)) IS NOT NULL THEN
                RAISE EXCEPTION 'Table name ${relation} is already in use'
                    USING ERRCODE = '90250',
                          HINT = jsonb_build_object('relation', v_name)::text;
            END IF;
        END LOOP;
        v_existed := FALSE;
        -- No label column: the record's label is its root's.
        v_create_sql := format(
            'CREATE TABLE public.%I (
                %s,
                updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
                updated_by %s NULL,
                created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
                created_by %s NULL
            )',
            v_rel,
            v_key.column_ddl,
            v_actor_type,
            v_actor_type
        );
    ELSE
        v_existed := to_regclass(format('public.%I', NEW.table_name)) IS NOT NULL;
        v_create_sql := format(
            'CREATE TABLE IF NOT EXISTS public.%I (
                %s,
                %I TEXT NOT NULL DEFAULT '''',
                updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
                updated_by %s NULL,
                created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
                created_by %s NULL
            )',
            NEW.table_name,
            v_key.column_ddl,
            NEW.label_column,
            v_actor_type,
            v_actor_type
        );
    END IF;

    -- Create the table
    EXECUTE v_create_sql;

    -- An entity registered onto a table that was already there adopts it, and
    -- its key has to be the key id_type describes.
    IF v_existed THEN
        PERFORM common.dd_check_id_column(NEW.table_name, NEW.id_column, NEW.id_type);
    END IF;
    PERFORM common.dd_install_id_triggers(NEW.table_name, NEW.id_column, NEW.id_type, NEW.type_prefix);

    -- Set table comment: plural label summary + optional description
    v_comment := common.dd_table_comment(NEW.plural_label, NEW.description);
    IF v_comment IS NOT NULL THEN
        EXECUTE format('COMMENT ON TABLE %I IS %L', v_rel, v_comment);
    END IF;

    -- Add updated_at trigger using common schema function
    EXECUTE format(
        'CREATE TRIGGER %I
            BEFORE UPDATE ON %I
            FOR EACH ROW
            EXECUTE FUNCTION common.update_updated_at_column()',
        'update_' || v_rel || '_updated_at',
        v_rel
    );

    -- Only the entity's write routines write <entity>_ext (90244). The name
    -- sorts before every other BEFORE trigger, so a refused write runs nothing.
    IF v_derived THEN
        EXECUTE format(
            'CREATE TRIGGER a_ext_write_guard
                BEFORE INSERT OR UPDATE OR DELETE ON public.%I
                FOR EACH ROW
                EXECUTE FUNCTION common.ext_write_guard()',
            v_rel
        );
    END IF;

    -- Enable RLS on the new table
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', v_rel);

    -- The four RLS policies: INSERT on edit_permission, SELECT on the rule or
    -- view_permission, UPDATE and DELETE on edit_permission and that same rule
    -- or view_permission.
    PERFORM common.create_entity_policies(NEW.table_name);

    -- The request role has no default privileges in public, so a data dictionary
    -- table is unreachable through the Data API until it is granted here. The
    -- grant comes last, after row-level security is on and the four policies
    -- above exist, so the table is never reachable in a state where its
    -- permission model is not yet in place. Ordering it first would not actually
    -- expose anything - RLS with no policy denies every non-owner - but the
    -- table would then be published by a statement that has not yet decided who
    -- may read it. <entity>_ext is granted like any entity table: the write
    -- routines run as the caller, and its view is security_invoker.
    EXECUTE format(
        'GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO semantius_user',
        v_rel
    );
    -- An identity column's sequence is owned by it, so pg_get_serial_sequence
    -- finds it as it finds a serial's. The column exists: a table that was
    -- already there passed dd_check_id_column above, and pg_get_serial_sequence
    -- raises on a missing column rather than returning NULL, so the test stays
    -- as the guard it was. A key that is not a sequence has no grant to give.
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name   = v_rel
          AND column_name  = NEW.id_column
    ) THEN
        v_sequence_name := pg_get_serial_sequence(
            format('public.%I', v_rel), NEW.id_column);
        IF v_sequence_name IS NOT NULL THEN
            EXECUTE format(
                'GRANT USAGE, SELECT ON SEQUENCE %s TO semantius_user',
                v_sequence_name
            );
        END IF;
    END IF;

    -- Insert field records for the id, the label and the four audit columns.
    -- All six are core fields (ctype id, label or audit) that cannot be deleted, and cannot
    -- be renamed except the label column, which validate_field_rename_and_format
    -- lets through; ctype is set
    -- here by privileged DD code (the fields_ctype_lock trigger forbids users from setting it).
    -- The label column is marked as searchable=TRUE for full-text search.
    -- An is_a or has_a entity gets no label row: its label field is its
    -- root's. This INSERT is also what builds its view: the statement-level
    -- field triggers end in the family refresh (dd_refresh_family), so the
    -- view exists before the label triggers on entities fire.
    --
    -- The audit fields come last in the field order, the most recent change
    -- first. created_by and updated_by are references to users whose delete
    -- mode is restrict: a user who wrote a record that still exists is
    -- disabled, not deleted, so the record keeps naming them.
    -- dd_sync_audit_fks drops their foreign keys on an entity whose records go
    -- with their user, for the reason given there.
    INSERT INTO fields (table_name, field_name, title, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, input_type_rule)
    SELECT *
      FROM (VALUES
        (NEW.table_name, NEW.id_column, 'Id', v_key.id_format, TRUE, 10, v_key.input_type, 'default', 'id', FALSE, '', '', v_key.input_type_rule),
        (NEW.table_name, NEW.label_column, NEW.label_column_label, 'text', FALSE, 20, 'required', 'default', 'label', TRUE, '', '', '{}'::jsonb),
        (NEW.table_name, 'updated_at', 'Updated At', 'date-time', FALSE, 999990, 'disabled', 'default', 'audit', FALSE, '', '', '{}'::jsonb),
        (NEW.table_name, 'created_at', 'Created At', 'date-time', FALSE, 999996, 'disabled', 'default', 'audit', FALSE, '', '', '{}'::jsonb)
      ) AS v(table_name, field_name, title, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, input_type_rule)
     WHERE NOT (v_derived AND v.ctype = 'label');

    -- The two references in a statement of their own, which names the
    -- columns only they set: the rows above keep the column defaults.
    INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
    VALUES
        (NEW.table_name, 'updated_by', 'Updated By', 'The user who last changed the record (set by the database)', 'reference', FALSE, 999994, 'disabled', 'default', 'audit', FALSE, 'users', 'restrict', 'last updated'),
        (NEW.table_name, 'created_by', 'Created By', 'The user who created the record (set by the database)', 'reference', FALSE, 999998, 'disabled', 'default', 'audit', FALSE, 'users', 'restrict', 'created');

    -- After the field rows, which complete the columns it writes.
    EXECUTE format(
        'CREATE TRIGGER a_stamp_audit
            BEFORE INSERT OR UPDATE ON public.%I
            FOR EACH ROW
            EXECUTE FUNCTION common.stamp_audit_columns()',
        v_rel
    );

    -- entities.searchable needs no write here. The INSERT above is a statement
    -- of its own even inside this trigger, so handle_field_searchable_insert_trigger
    -- fires on it and update_table_searchable_flag has already set the flag from
    -- the label field. Writing it again would fire the whole entities UPDATE
    -- trigger stack a second time for every table created.

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.create_dd_table IS
'Trigger function that creates a table with RLS policies when a row is inserted into entities table. For an is_a or has_a entity it creates <entity>_ext with its write guard; its view comes from the family refresh the field rows trigger.';

-- Apply trigger AFTER INSERT on entities
CREATE OR REPLACE TRIGGER create_table_trigger
    AFTER INSERT ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.create_dd_table();

-- =====================================================
-- TRIGGER FUNCTION: SYNC TABLE COMMENT ON UPDATE
-- =====================================================
-- Keeps COMMENT ON TABLE in sync when an entity's plural_label or description
-- changes (or the table is renamed). Fires AFTER UPDATE so the physical rename
-- performed by the BEFORE UPDATE rename trigger has already applied and
-- NEW.table_name refers to the current table.

CREATE OR REPLACE FUNCTION common.update_dd_table_comment()
RETURNS TRIGGER AS $$
DECLARE
    v_comment TEXT;
    v_rel     TEXT := common.dd_relation(NEW.table_name, NEW.id_type);
BEGIN
    -- Only managed tables that physically exist have a table to comment on
    IF NOT NEW.managed OR to_regclass(format('public.%I', v_rel)) IS NULL THEN
        RETURN NEW;
    END IF;

    -- Nothing to do unless a comment input or the table identity changed
    IF OLD.plural_label IS DISTINCT FROM NEW.plural_label
       OR OLD.description IS DISTINCT FROM NEW.description
       OR OLD.table_name IS DISTINCT FROM NEW.table_name THEN
        v_comment := common.dd_table_comment(NEW.plural_label, NEW.description);
        EXECUTE format('COMMENT ON TABLE %I IS %L', v_rel, v_comment);
        -- An is_a or has_a entity is read through its view, which is what
        -- PostgREST describes, so the view carries the same comment.
        IF v_rel <> NEW.table_name AND to_regclass(format('public.%I', NEW.table_name)) IS NOT NULL THEN
            EXECUTE format('COMMENT ON VIEW %I IS %L', NEW.table_name, v_comment);
        END IF;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.update_dd_table_comment IS
'Trigger function that re-applies COMMENT ON TABLE (plural label + description) when an entity''s plural_label, description or table_name changes, keeping the table comment in sync with the entity metadata. An is_a or has_a entity''s view gets the same comment as its <entity>_ext table.';

CREATE OR REPLACE TRIGGER update_table_comment_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.update_dd_table_comment();

-- =====================================================
-- ctype PREDICATE: which ctype values make a core column
-- =====================================================
-- A non-empty ctype marks a column the data dictionary manages, and the structural
-- protection (no delete, no format or default change, no rename but the label
-- column's: update_dd_field, delete_dd_field, validate_field_rename_and_format,
-- and is_core in get_schema) keys on this predicate rather than on ctype <> ''.
-- 'rollup' (0440_rollup.sql) and 'computed' (0210_computed_validation.sql) are
-- the two managed markers that are not core: the data dictionary derives them from
-- a rollup definition or from the entity's computed_fields and maintains the
-- column's values, but the field itself stays the administrator's to rename,
-- retype within its column type and delete, so they answer FALSE here.
-- 'computed_label' is the label column that a computed_fields rule names: it is
-- the label column first, so it keeps the label's protection and answers TRUE.
-- 'attached_to' is the parent of an attachable record, which the data dictionary
-- creates and the attach step keeps: core as well.
-- 'assignee' (0450_attachables.sql) marks a reference to users or roles that names
-- who an attachable record is assigned to. The administrator sets and clears it on
-- an ordinary field, which stays theirs to rename, change and delete: not core.
-- 'filter' (0180_managed_enable.sql) marks a field of format filter, whose value
-- a generated function computes; the administrator renames and deletes it like
-- any field: not core.
-- One predicate rather than a condition repeated at every site, so the two
-- directions cannot drift apart: a site that forgot a derived marker would lock
-- that field, a site that forgot the core markers would unlock a key column.
CREATE OR REPLACE FUNCTION common.dd_ctype_is_core(p_ctype TEXT)
RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$ SELECT coalesce(p_ctype, '') NOT IN ('', 'rollup', 'computed', 'assignee', 'filter') $$;

COMMENT ON FUNCTION common.dd_ctype_is_core(TEXT) IS
'TRUE when a ctype marks a core column (id, label, computed_label, attached_to, audit, core) that the data dictionary protects from deletion, rename, and changes of format, default, reference table and delete mode. Empty, rollup, computed, assignee and filter are not core.';

REVOKE EXECUTE ON FUNCTION common.dd_ctype_is_core(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_ctype_is_core(TEXT) TO semantius_user;

-- The label column carries one of two markers: 'label', or 'computed_label'
-- when one of its entity's computed_fields names it (zz_derive_computed_ctype,
-- 0210_computed_validation.sql). Every site that treats the label column
-- specially (the rename and default exemptions, search weight A, the _label
-- ordering in get_schema, the ensure_entities comparison) asks this predicate,
-- so a computed label is never mistaken for an ordinary core column.
CREATE OR REPLACE FUNCTION common.dd_ctype_is_label(p_ctype TEXT)
RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$ SELECT coalesce(p_ctype, '') IN ('label', 'computed_label') $$;

COMMENT ON FUNCTION common.dd_ctype_is_label(TEXT) IS
'TRUE when a ctype marks the label column: label, or computed_label when one of the entity''s computed_fields names it.';

REVOKE EXECUTE ON FUNCTION common.dd_ctype_is_label(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_ctype_is_label(TEXT) TO semantius_user;

-- =====================================================
-- ctype LOCK: ctype is the single, un-tamperable core marker
-- =====================================================
-- ctype marks a DD-managed core column (id/label/computed_label/audit/core); all structural
-- protection (no delete, no format or default change, and no rename but the label column's)
-- keys on dd_ctype_is_core(ctype), under which the derived markers rollup and computed are
-- not core. For that to be sound the
-- marker must be settable ONLY by DD/migration code and immutable thereafter — otherwise a
-- tenant admin (who holds the fields edit permission) could mint a ctype, or clear the ctype
-- of the id column to "free" it for deletion. Privilege is decided by BYPASSRLS: the migration
-- owner and every SECURITY DEFINER DD function (create_dd_table, enable_dd_table, …) run as the
-- BYPASSRLS owner; the request path runs as semantius_user (NOBYPASSRLS). Non-privileged
-- callers get ctype forced to '' on INSERT and a hard rejection on any UPDATE that changes it.
-- The one exception is 'assignee' (0450_attachables.sql), which marks a reference to users or
-- roles as an assignee field of an attachable entity: without it only a migration could mark
-- one, and a model built through the API could not. It is no core marker (dd_ctype_is_core),
-- so it unlocks nothing: a request may set it on a field that has no marker and clear it again,
-- and may neither turn it into nor take it from any other marker. Where it may stand is
-- check_field_assignee's (91029).
CREATE OR REPLACE FUNCTION common.lock_field_ctype()
RETURNS TRIGGER AS $$
DECLARE
    v_privileged BOOLEAN;
BEGIN
    -- Normalize enum_values: coerce non-array JSONB (e.g. '{}') to NULL so
    -- jsonb_array_length() calls in get_schema / triggers never receive a non-array.
    IF NEW.enum_values IS NOT NULL AND jsonb_typeof(NEW.enum_values) != 'array' THEN
        NEW.enum_values := NULL;
    END IF;

    SELECT rolbypassrls INTO v_privileged FROM pg_roles WHERE rolname = current_user;
    IF COALESCE(v_privileged, FALSE) THEN
        RETURN NEW;  -- DD / migration code: trusted to set ctype
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.ctype IS DISTINCT FROM 'assignee' THEN
            NEW.ctype := '';  -- users cannot mint a core marker on a new field
        END IF;
    ELSIF NEW.ctype IS DISTINCT FROM OLD.ctype
          AND NOT (coalesce(OLD.ctype, '') IN ('', 'assignee') AND coalesce(NEW.ctype, '') IN ('', 'assignee')) THEN
        RAISE EXCEPTION 'ctype is system-managed and cannot be changed on field ${field_name}'
            USING ERRCODE = '90214',
                  HINT = jsonb_build_object('field_name', NEW.field_name)::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.lock_field_ctype IS
'BEFORE INSERT/UPDATE guard on fields: only a BYPASSRLS (DD/migration) caller may set or change ctype. Non-privileged users get ctype forced to '''' on INSERT and a rejection (90214) on any UPDATE that changes ctype, except for the marker assignee, which they may set on a field without a marker and clear. Keeps ctype (the marker dd_ctype_is_core reads to decide which columns are core) un-tamperable.';

REVOKE EXECUTE ON FUNCTION common.lock_field_ctype() FROM PUBLIC;

CREATE OR REPLACE TRIGGER fields_ctype_lock
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.lock_field_ctype();

-- =====================================================
-- FILE FIELDS: <t>_blobs
-- =====================================================
-- A field of format file is a JSONB column <f> that holds the metadata of one
-- file: every key the client sent but content, plus size and sha256, and
-- entity, id and field, the arguments get_file_url takes. The bytes
-- are kept out of the record's row, so no read or write of the record touches
-- them: not a client's select=*, not a row policy, not the audit log. They are
-- in the table <t>_blobs of the entity <t> that owns the field (its
-- table_name, so an is_a subtype's own file fields have a table of their
-- own), one row per record and field. {}, [], null and "" mean no file.
--
-- A client writes <f> as an object with the bytes in content, as base64. The
-- trigger e_file_blobs on the entity's relation stores them in <t>_blobs and
-- persists <f> as sent without content, with the stored row's size and
-- sha256. Any other non-empty value is refused (90294): stored metadata
-- always belongs to stored bytes, so changing only a file name sends content
-- again. A replaced file changes sha256, so the record changes with it, even
-- when name and size stay.
--
-- entity, id and field let a client ask get_file_url for a download link with
-- the value alone, without the record it was read from. They name the entity
-- that owns the field (a subtype record's file of a root field names the
-- root), the record's key as text, and the field. Because every stored value
-- carries the two names, an entity or a file field is not renamed while files
-- are stored in it (90299, rename_dd_table and
-- validate_field_rename_and_format).
--
-- <t>_blobs is generated (dd_sync_file_blobs), never created any other way:
--   id          generated record_id || '.' || field_name, the key, as the
--               junction tables have it
--   record_id   the type of <t>'s key; <t>_blobs_record_id_fkey to the record,
--               ON DELETE and ON UPDATE CASCADE, DEFERRABLE INITIALLY DEFERRED,
--               because the insert trigger stores the bytes before its record
--               row exists
--   field_name  the file field
--   content     the bytes
--   size        generated octet_length(content)
--   sha256      generated, hex
-- The generated columns are STORED: a key cannot be a virtual column, and a
-- virtual sha256 would hash the bytes again on every read. A stored one is
-- computed once, when the bytes are written, and cannot disagree with them,
-- whoever writes the table. Unique on (record_id, field_name). Row security
-- with one SELECT policy: the record exists in every level of <t>, each read
-- through its own row security, which is the visibility of the record through
-- its view without depending on the view, which a family refresh rebuilds.
-- Only the SECURITY DEFINER code here writes it, so the request role holds
-- SELECT alone.

-- {}, [], null and "": the values a file field holds when it has no file, the
-- ones dd_required_test counts as missing for every JSONB field.
CREATE OR REPLACE FUNCTION common.dd_file_is_empty(p_value JSONB)
RETURNS BOOLEAN AS $$
    SELECT p_value IS NULL OR p_value IN ('{}'::jsonb, '[]'::jsonb, 'null'::jsonb, '""'::jsonb);
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_file_is_empty(JSONB) IS
'TRUE when a file field''s value holds no file: SQL NULL, {}, [], null or "".';

-- PostgreSQL refuses to drop a table that has trigger events pending (55006),
-- and the foreign key and zz_blob_check of <t>_blobs are deferred: without
-- this, a field or entity change in the transaction that wrote a file would
-- be refused until it commits. SET CONSTRAINTS ... IMMEDIATE runs the pending
-- checks of those constraints now, as the commit would; DEFERRED then defers
-- later writes again. zz_blob_check has the same name on every blob table, so
-- the pair applies to all of them, which only checks them early.
CREATE OR REPLACE FUNCTION common.dd_file_blobs_check_now(p_blobs TEXT)
RETURNS VOID AS $$
BEGIN
    IF to_regclass(format('public.%I', p_blobs)) IS NULL THEN
        RETURN;
    END IF;
    EXECUTE format('SET CONSTRAINTS public.%I, public.zz_blob_check IMMEDIATE', p_blobs || '_record_id_fkey');
    EXECUTE format('SET CONSTRAINTS public.%I, public.zz_blob_check DEFERRED', p_blobs || '_record_id_fkey');
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_file_blobs_check_now(TEXT) IS
'Runs the pending deferred checks of a <t>_blobs table (its foreign key and zz_blob_check) now, so the table can be dropped or renamed in the transaction that wrote files to it.';

-- The trigger e_file_blobs: BEFORE INSERT OR UPDATE on the relation of an
-- entity with file fields; TG_ARGV[0] is the key column, the rest are the file
-- fields. Its name sorts after the rules (compute_validate_trigger) and
-- d_attach_check, so the key is final, a rule may have written it, and the
-- bytes are stored under the key the rules leave; and before pk_immutable,
-- update_<table>_updated_at and the zz_key_check_* triggers, so the stored
-- row is what updated_at compares (0657_test_computed_trigger_order.sql). The
-- rules see <f> as the client sent it, with content and without size and
-- sha256. <t>_blobs is found from the table's own name, so an entity rename
-- leaves no stale argument.
--
-- entity, id and field are always this trigger's, never the client's, like
-- size and sha256. A write that sends the stored file back keeps its bytes
-- whether it carries the three, lacks them or carries others: a client that
-- rebuilds the value from the keys it knows is not refused for missing
-- content (90294). The three are written again with every write of the
-- record, also one that leaves the field out, so a record stored before they
-- existed gets them with its next write. The key is final here, and cannot
-- change later (pk_immutable).
--
-- An insert that conflicts with a stored row in a unique constraint of the
-- relation (an upsert, or a plain insert that will fail) leaves every <f>
-- untouched: the BEFORE INSERT trigger fires before PostgreSQL detects the
-- conflict, and bytes stored here would belong to a row that is never
-- inserted. ON CONFLICT DO UPDATE then finds content in EXCLUDED and its
-- update stores it, under the update's rights; DO NOTHING stores nothing. A
-- concurrent insert the test cannot see is caught at commit by zz_blob_check.
CREATE OR REPLACE FUNCTION common.file_blobs()
RETURNS TRIGGER AS $$
DECLARE
    v_key      TEXT := TG_ARGV[0];
    v_entity   TEXT := TG_TABLE_NAME;
    v_blobs    TEXT;
    v_new      JSONB := to_jsonb(NEW);
    v_old      JSONB;
    v_patch    JSONB := '{}'::jsonb;
    v_field    TEXT;
    v_value    JSONB;
    v_stored   JSONB;
    v_ref      JSONB;
    v_bare     JSONB;
    v_size     BIGINT;
    v_sha      TEXT;
    v_conflict BOOLEAN := FALSE;
    r          RECORD;
    i          INTEGER;
BEGIN
    IF right(TG_TABLE_NAME, 4) = '_ext'
       AND EXISTS (SELECT 1 FROM public.entities e
                    WHERE e.table_name = left(TG_TABLE_NAME, -4) AND e.id_type IN ('is_a', 'has_a')) THEN
        v_entity := left(TG_TABLE_NAME, -4);
    END IF;
    v_blobs := v_entity || '_blobs';

    IF TG_OP = 'UPDATE' THEN
        v_old := to_jsonb(OLD);
    ELSIF EXISTS (SELECT 1 FROM unnest(TG_ARGV[1:]) AS a(f) WHERE NOT common.dd_file_is_empty(v_new -> a.f)) THEN
        -- Each unique index of the relation, with its predicate: a stored row
        -- with NEW's values in its columns, where both rows meet the predicate.
        FOR r IN
            SELECT (SELECT string_agg(format('t.%I = ($1).%I', a.attname, a.attname), ' AND ' ORDER BY k.ord)
                      FROM unnest(i.indkey) WITH ORDINALITY AS k(attnum, ord)
                      JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.attnum) AS match,
                   pg_get_expr(i.indpred, i.indrelid) AS pred
              FROM pg_index i
             WHERE i.indrelid = TG_RELID
               AND i.indisunique
               AND i.indexprs IS NULL
        LOOP
            EXECUTE format('SELECT %s EXISTS (SELECT 1 FROM %s t WHERE %s%s)',
                           CASE WHEN r.pred IS NULL THEN ''
                                ELSE format('coalesce((SELECT %s FROM (SELECT ($1).*) s), FALSE) AND', r.pred) END,
                           TG_RELID::regclass, r.match,
                           CASE WHEN r.pred IS NULL THEN '' ELSE format(' AND (%s)', r.pred) END)
               INTO v_conflict USING NEW;
            IF v_conflict THEN
                RETURN NEW;
            END IF;
        END LOOP;
    END IF;

    FOR i IN 1 .. TG_NARGS - 1 LOOP
        v_field := TG_ARGV[i];
        v_value := v_new -> v_field;
        v_ref := jsonb_build_object('entity', v_entity, 'id', v_new ->> v_key, 'field', v_field);

        IF TG_OP = 'UPDATE' THEN
            v_stored := v_old -> v_field;
            -- The stored file sent back, compared without the three keys this
            -- trigger writes; jsonb_typeof first, because - raises on a scalar.
            IF NOT common.dd_file_is_empty(v_stored)
               AND jsonb_typeof(v_stored) = 'object' AND jsonb_typeof(v_value) = 'object'
               AND (v_value - ARRAY['entity', 'id', 'field']) = (v_stored - ARRAY['entity', 'id', 'field']) THEN
                v_bare := v_value - ARRAY['entity', 'id', 'field'];
                IF v_value <> (v_bare || v_ref) THEN
                    v_patch := v_patch || jsonb_build_object(v_field, v_bare || v_ref);
                END IF;
                CONTINUE;
            END IF;
            CONTINUE WHEN v_value IS NOT DISTINCT FROM v_stored;
        END IF;

        IF common.dd_file_is_empty(v_value) THEN
            IF TG_OP = 'UPDATE' THEN
                EXECUTE format('DELETE FROM public.%I WHERE record_id = ($1).%I AND field_name = $2', v_blobs, v_key)
                    USING OLD, v_field;
            END IF;
            CONTINUE;
        END IF;

        IF jsonb_typeof(v_value) IS DISTINCT FROM 'object'
           OR jsonb_typeof(v_value -> 'content') IS DISTINCT FROM 'string' THEN
            RAISE EXCEPTION 'File field ${field_name} of ${table} is written without its content'
                USING ERRCODE = '90294',
                      HINT = jsonb_build_object(
                          'table', v_entity, 'field_name', v_field,
                          'hint', 'Send the file as an object with the bytes in content, as base64, or {} to remove it.')::text;
        END IF;

        -- decode raises 22023 for content that is not base64.
        EXECUTE format(
            'INSERT INTO public.%I AS b (record_id, field_name, content)
             SELECT ($1).%I, $2, decode($3, ''base64'')
             ON CONFLICT (record_id, field_name) DO UPDATE SET content = EXCLUDED.content
             RETURNING b.size, b.sha256', v_blobs, v_key)
            INTO v_size, v_sha
            USING NEW, v_field, v_value ->> 'content';
        v_patch := v_patch || jsonb_build_object(v_field,
            (v_value - ARRAY['content', 'size', 'sha256', 'entity', 'id', 'field'])
            || jsonb_build_object('size', v_size, 'sha256', v_sha) || v_ref);
    END LOOP;

    -- Through EXECUTE, not as a PL/pgSQL expression: jsonb_populate_record
    -- keeps the row type's column names in its call state and looks them up
    -- again only when the type's oid changes, which a column rename does not,
    -- and PL/pgSQL keeps an expression's state for the whole transaction. After
    -- a file field is renamed in a transaction that wrote the table before, the
    -- field's new name would match no column it knows, and the client's value,
    -- content and all, would stay in the row. A dynamic statement starts from
    -- the current names.
    IF v_patch <> '{}'::jsonb THEN
        EXECUTE 'SELECT * FROM jsonb_populate_record($1, $2)' INTO NEW USING NEW, v_patch;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.file_blobs() IS
'BEFORE INSERT OR UPDATE trigger e_file_blobs of an entity with file fields (arguments: the key column, then the file fields): stores the base64 content of each file field that was set in <entity>_blobs and persists the field without content, with size, sha256, and the entity, id and field get_file_url takes; deletes the stored file of a field set to {}, [], null or ""; refuses any other value (90294). The stored file sent back, with or without entity, id and field, keeps its bytes, and every write of the record writes the three again. An insert that conflicts with a stored row in a unique constraint leaves the fields untouched for the update half of an upsert.';

REVOKE EXECUTE ON FUNCTION common.file_blobs() FROM PUBLIC;

-- The deferred constraint trigger zz_blob_check of <t>_blobs: at commit, a
-- stored file whose sha256 differs from its record's <f>.sha256 is refused
-- (90291). That catches what the insert trigger's conflict test cannot see:
-- two transactions that insert the same supplied key, where the second
-- stores its bytes over the first one's and then skips its own record row
-- (ON CONFLICT DO NOTHING). A deferred trigger receives the row as it was at
-- the event, so the current row is read again by record and field; one that
-- is gone since (a field renamed or deleted, a record deleted) passes, and the
-- foreign key, whose check sorts first, answers for a missing record.
CREATE OR REPLACE FUNCTION common.file_blob_check()
RETURNS TRIGGER AS $$
DECLARE
    v_entity TEXT := left(TG_TABLE_NAME, -6);
    v_rel    TEXT;
    v_key    TEXT;
    v_stored TEXT;
    v_record TEXT;
BEGIN
    EXECUTE format('SELECT b.sha256 FROM public.%I b WHERE b.record_id = $1 AND b.field_name = $2', TG_TABLE_NAME)
        INTO v_stored USING NEW.record_id, NEW.field_name;
    IF v_stored IS NULL THEN
        RETURN NULL;
    END IF;
    SELECT common.dd_relation(e.table_name, e.id_type), e.id_column INTO v_rel, v_key
      FROM public.entities e WHERE e.table_name = v_entity;
    EXECUTE format('SELECT r.%I ->> ''sha256'' FROM public.%I r WHERE r.%I = $1', NEW.field_name, v_rel, v_key)
        INTO v_record USING NEW.record_id;
    IF v_record IS DISTINCT FROM v_stored THEN
        RAISE EXCEPTION 'The file stored for ${field_name} of ${table} record ${id} is not the file its record names'
            USING ERRCODE = '90291',
                  HINT = jsonb_build_object('table', v_entity, 'field_name', NEW.field_name,
                                            'id', NEW.record_id::text)::text;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.file_blob_check() IS
'Deferred constraint trigger zz_blob_check of a <entity>_blobs table: at commit, refuses a stored file whose sha256 differs from the sha256 its record''s file field holds (90291).';

REVOKE EXECUTE ON FUNCTION common.file_blob_check() FROM PUBLIC;

-- Brings <t>_blobs and the trigger e_file_blobs in line with the entity's
-- file fields: creates the table with its first file field, rebuilds the
-- trigger with the current field list, and drops both with the last one or
-- when the entity has no managed relation. Called after a file field is
-- created, deleted or renamed, and by the managed flip.
CREATE OR REPLACE FUNCTION common.dd_sync_file_blobs(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_entity   entities%ROWTYPE;
    v_rel      TEXT;
    v_blobs    TEXT := p_table_name || '_blobs';
    v_fields   TEXT;
    v_key_type TEXT;
    v_levels   TEXT := '';
    v_root_id  TEXT;
    r          RECORD;
BEGIN
    SELECT * INTO v_entity FROM entities WHERE table_name = p_table_name;
    v_rel := common.dd_relation(p_table_name, v_entity.id_type);

    IF v_entity.managed AND to_regclass(format('public.%I', v_rel)) IS NOT NULL THEN
        SELECT string_agg(format('%L', f.field_name), ', ' ORDER BY f.field_name) INTO v_fields
          FROM fields f
         WHERE f.table_name = p_table_name
           AND f.format = 'file'
           AND EXISTS (SELECT 1 FROM pg_attribute a
                        WHERE a.attrelid = format('public.%I', v_rel)::regclass
                          AND a.attname = f.field_name AND a.attnum > 0 AND NOT a.attisdropped);
    END IF;

    IF v_fields IS NULL THEN
        IF to_regclass(format('public.%I', v_blobs)) IS NOT NULL THEN
            PERFORM common.dd_file_blobs_check_now(v_blobs);
            EXECUTE format('DROP TABLE public.%I', v_blobs);
        END IF;
        IF to_regclass(format('public.%I', v_rel)) IS NOT NULL THEN
            EXECUTE format('DROP TRIGGER IF EXISTS e_file_blobs ON public.%I', v_rel);
        END IF;
        RETURN;
    END IF;

    IF to_regclass(format('public.%I', v_blobs)) IS NULL THEN
        SELECT format_type(a.atttypid, a.atttypmod) INTO v_key_type
          FROM pg_attribute a
         WHERE a.attrelid = format('public.%I', v_rel)::regclass
           AND a.attname = v_entity.id_column AND NOT a.attisdropped;

        EXECUTE format(
            'CREATE TABLE public.%1$I (
                id         TEXT GENERATED ALWAYS AS (record_id::text || ''.'' || field_name) STORED,
                record_id  %2$s NOT NULL,
                field_name TEXT NOT NULL DEFAULT '''',
                content    BYTEA NOT NULL DEFAULT ''''::bytea,
                size       BIGINT GENERATED ALWAYS AS (octet_length(content)) STORED,
                sha256     TEXT GENERATED ALWAYS AS (encode(sha256(content), ''hex'')) STORED,
                CONSTRAINT %3$I PRIMARY KEY (id),
                CONSTRAINT %4$I UNIQUE (record_id, field_name),
                CONSTRAINT %5$I FOREIGN KEY (record_id) REFERENCES public.%6$I (%7$I)
                    ON DELETE CASCADE ON UPDATE CASCADE DEFERRABLE INITIALLY DEFERRED
            )',
            v_blobs, v_key_type, v_blobs || '_pkey', v_blobs || '_key',
            v_blobs || '_record_id_fkey', v_rel, v_entity.id_column);
        EXECUTE format('COMMENT ON TABLE public.%I IS %L', v_blobs,
            format('Files of %s: the bytes of each file field, one row per record and field.', p_table_name));

        -- The record exists in every level of the entity, root first, each
        -- read through its own row security.
        FOR r IN
            SELECT a.depth, common.dd_relation(e.table_name, e.id_type) AS rel, e.id_column
              FROM common.dd_ancestors(p_table_name) a
              JOIN entities e ON e.table_name = a.table_name
             ORDER BY a.depth
        LOOP
            IF r.depth = 0 THEN
                v_root_id := r.id_column;
                v_levels := format('public.%I l0', r.rel);
            ELSE
                v_levels := v_levels || format(' JOIN public.%I l%s ON l%s.%I = l0.%I',
                                               r.rel, r.depth, r.depth, r.id_column, v_root_id);
            END IF;
        END LOOP;

        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', v_blobs);
        EXECUTE format(
            'CREATE POLICY %I ON public.%I FOR SELECT TO semantius_user
                USING (EXISTS (SELECT 1 FROM %s WHERE l0.%I = %I.record_id))',
            v_blobs || '_select_policy', v_blobs, v_levels, v_root_id, v_blobs);
        EXECUTE format('GRANT SELECT ON public.%I TO semantius_user', v_blobs);

        EXECUTE format(
            'CREATE CONSTRAINT TRIGGER zz_blob_check AFTER INSERT OR UPDATE ON public.%I
                DEFERRABLE INITIALLY DEFERRED
                FOR EACH ROW EXECUTE FUNCTION common.file_blob_check()',
            v_blobs);
    END IF;

    EXECUTE format(
        'CREATE OR REPLACE TRIGGER e_file_blobs BEFORE INSERT OR UPDATE ON public.%I
            FOR EACH ROW EXECUTE FUNCTION common.file_blobs(%L, %s)',
        v_rel, v_entity.id_column, v_fields);
END;
-- SECURITY INVOKER: its callers (add_dd_field, update_dd_field,
-- delete_dd_field, enable_dd_table) are SECURITY DEFINER and already run as
-- the owner.
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_sync_file_blobs(TEXT) IS
'Creates <entity>_blobs (with <entity>_blobs_pkey, <entity>_blobs_key, <entity>_blobs_record_id_fkey, <entity>_blobs_select_policy and the constraint trigger zz_blob_check) with a managed entity''s first file field, rebuilds the trigger e_file_blobs on its relation with the current file fields, and drops both when it has none left.';

-- Refuses a default on a file field: it would be metadata without content.
CREATE OR REPLACE FUNCTION common.validate_file_field_default()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.format = 'file'
       AND trim(coalesce(NEW.default_value, '')) <> ''
       AND NOT (pg_input_is_valid(NEW.default_value, 'jsonb')
                AND common.dd_file_is_empty(NEW.default_value::jsonb)) THEN
        RAISE EXCEPTION 'File field ${field_name} on ${table} cannot have a default'
            USING ERRCODE = '90294',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'default_value', NEW.default_value)::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.validate_file_field_default() IS
'BEFORE INSERT/UPDATE guard on fields: refuses a non-empty default_value on a file field (90294); a default would be file metadata without the file.';

REVOKE EXECUTE ON FUNCTION common.validate_file_field_default() FROM PUBLIC;

CREATE OR REPLACE TRIGGER validate_file_field_default_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    WHEN (NEW.format = 'file')
    EXECUTE FUNCTION common.validate_file_field_default();

-- =====================================================
-- TRIGGER FUNCTION: ADD FIELD ON INSERT
-- =====================================================

CREATE OR REPLACE FUNCTION common.add_dd_field()
RETURNS TRIGGER AS $$
DECLARE
    v_alter_sql TEXT;
    v_nullable_clause TEXT;
    v_default_clause TEXT;
    v_default_expr TEXT;
    v_default_later BOOLEAN;
    v_data_type TEXT;
    v_is_managed BOOLEAN;
    v_ref_id_column TEXT;
    v_fk_name TEXT;
    v_idx_name TEXT;
    v_on_delete TEXT;
    v_comment TEXT;
    v_rel TEXT;
BEGIN
    -- Suppress IF NOT EXISTS/IF EXISTS notices
    SET LOCAL client_min_messages = WARNING;
    
    -- Check if the parent table is managed
    -- The column goes into the entity's physical relation: <entity>_ext for
    -- an is_a or has_a entity, whose view the family refresh rebuilds after
    -- this statement.
    SELECT managed, common.dd_relation(table_name, id_type) INTO v_is_managed, v_rel
      FROM entities WHERE table_name = NEW.table_name;
    
    IF NOT v_is_managed THEN
        -- No DDL, but a column that already exists still gets its comment, as the
        -- update path does for unmanaged tables: the comment is what PostgREST shows.
        IF EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name   = v_rel
              AND column_name  = NEW.field_name
        ) THEN
            v_comment := common.dd_field_comment(NEW.title, NEW.format, NEW.description, NEW.enum_values);
            IF v_comment IS NOT NULL THEN
                EXECUTE format('COMMENT ON COLUMN %I.%I IS %L', v_rel, NEW.field_name, v_comment);
            END IF;
        END IF;
        RAISE NOTICE 'Skipping field addition for "%.%" (table managed=false)', NEW.table_name, NEW.field_name;
        RETURN NEW;
    END IF;

    IF NOT common.dd_format_has_column(NEW.format) THEN
        RETURN NEW;
    END IF;
    
    -- Skip if this is the id or label column (already created by create_dd_table)
    IF NEW.field_name IN (
        SELECT id_column FROM entities WHERE table_name = NEW.table_name
        UNION
        SELECT label_column FROM entities WHERE table_name = NEW.table_name
    ) THEN
        -- Still set the column comment (title/format summary + description [+ enum values])
        v_comment := common.dd_field_comment(NEW.title, NEW.format, NEW.description, NEW.enum_values);
        IF v_comment IS NOT NULL THEN
            EXECUTE format('COMMENT ON COLUMN %I.%I IS %L', v_rel, NEW.field_name, v_comment);
        END IF;
        -- A table with rows is being adopted: enable_dd_table read them before it
        -- locked the table, and decides there.
        IF NOT common.dd_relation_has_rows(v_rel) THEN
            PERFORM common.dd_add_required_check(NEW, v_rel);
        END IF;
        RETURN NEW;
    END IF;

    -- Decided before the ALTER below locks the table. Every existing row takes the
    -- column's default, so the default answers for all of them. A required field
    -- whose default is a missing value is added all the same: those rows keep it,
    -- and each refuses an update until it is filled in (REQUIRED FIELDS above). A
    -- parent column cannot do that: it is NOT NULL, and the current-user default,
    -- which existing rows never take, leaves them no value the column can hold.
    IF common.dd_relation_has_rows(v_rel) THEN
        IF NEW.format = 'parent'
           AND common.dd_is_current_user_default(NEW.format, NEW.reference_table, NEW.default_value) THEN
            RAISE EXCEPTION 'Field ${field_name} on ${table} cannot be required while rows have no value for it'
                USING ERRCODE = '90259',
                      HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name)::text;
        END IF;
        -- The '' a required enum without a default gives the rows is their missing
        -- value, not a value outside the list (dd_check_enum_values_cover_rows).
        IF NEW.format = 'enum'
           AND jsonb_typeof(NEW.enum_values) = 'array'
           AND jsonb_array_length(NEW.enum_values) > 0
           AND NOT common.enum_value_list(common.effective_enum_values(NEW.input_type, NEW.enum_values))
                   @> to_jsonb(common.effective_enum_default(NEW.default_value, NEW.input_type, NEW.enum_values))
           AND NOT (NEW.input_type = 'required'
                    AND common.effective_enum_default(NEW.default_value, NEW.input_type, NEW.enum_values) = '') THEN
            RAISE EXCEPTION 'check constraint "%" of relation "%" is violated by some row',
                    format('%s_%s_check', v_rel, NEW.field_name), v_rel
                USING ERRCODE = '23514',
                      CONSTRAINT = format('%s_%s_check', v_rel, NEW.field_name),
                      TABLE = v_rel;
        END IF;
    END IF;

    -- Convert format to PostgreSQL data type
    v_data_type := common.field_data_type(NEW.format, NEW."precision", NEW.reference_table);

    -- Build nullable clause based on format
    IF common.is_nullable(NEW.format) THEN
        v_nullable_clause := 'NULL';
    ELSE
        v_nullable_clause := 'NOT NULL';
    END IF;
    
    -- A default never changes records that already exist. The current-user default
    -- would stamp every existing row with whoever saves the field, so it is set only
    -- once the column exists, and the existing rows stay empty.
    v_default_expr := common.dd_column_default(NEW.format, NEW.default_value, NEW.input_type, NEW.enum_values, v_data_type, NEW.reference_table);
    v_default_later := common.dd_is_current_user_default(NEW.format, NEW.reference_table, NEW.default_value);
    v_default_clause := CASE WHEN v_default_later THEN '' ELSE coalesce('DEFAULT ' || v_default_expr, '') END;

    -- Build ALTER TABLE statement
    v_alter_sql := format(
        'ALTER TABLE %I ADD COLUMN IF NOT EXISTS %I %s %s %s',
        v_rel,
        NEW.field_name,
        v_data_type,
        v_nullable_clause,
        v_default_clause
    );

    -- Add the column
    EXECUTE v_alter_sql;
    IF v_default_later THEN
        EXECUTE format('ALTER TABLE %I ALTER COLUMN %I SET DEFAULT %s', v_rel, NEW.field_name, v_default_expr);
    END IF;

    -- Set column comment: title/format summary + description [+ enum values]
    v_comment := common.dd_field_comment(NEW.title, NEW.format, NEW.description, NEW.enum_values);
    IF v_comment IS NOT NULL THEN
        EXECUTE format('COMMENT ON COLUMN %I.%I IS %L', v_rel, NEW.field_name, v_comment);
    END IF;

    -- If this is a primary key field, set it as primary key
    IF NEW.is_pk THEN
        -- Check if table already has a primary key
        IF EXISTS (
            SELECT 1 FROM fields 
            WHERE table_name = NEW.table_name
            AND is_pk = TRUE 
            AND field_name <> NEW.field_name
        ) THEN
            RAISE EXCEPTION 'Table ${table} already has a primary key'
                USING ERRCODE = '90215',
                      HINT = jsonb_build_object('table', NEW.table_name)::text;
        END IF;
        
        -- Add primary key constraint
        EXECUTE format(
            'ALTER TABLE %I DROP CONSTRAINT IF EXISTS %I',
            v_rel,
            v_rel || '_pkey'
        );
        
        EXECUTE format(
            'ALTER TABLE %I ADD PRIMARY KEY (%I)',
            v_rel,
            NEW.field_name
        );
    END IF;
    
    -- If this is a reference or parent field, add foreign key constraint
    IF common.dd_is_fk_format(NEW.format) AND NEW.reference_table IS NOT NULL AND NEW.reference_table != '' THEN
        -- Get the id_column of the referenced table
        SELECT id_column INTO v_ref_id_column
        FROM entities
        WHERE table_name = common.dd_reference_target(NEW.reference_table);
        
        IF v_ref_id_column IS NULL THEN
            RAISE EXCEPTION 'Referenced table ${table} not found in entities'
                USING ERRCODE = '90212',
                      HINT = jsonb_build_object('table', common.dd_reference_target(NEW.reference_table))::text;
        END IF;
        
        -- Determine ON DELETE behavior based on reference_delete_mode
        IF NEW.reference_delete_mode = 'clear' THEN
            v_on_delete := 'SET NULL';
        ELSIF NEW.reference_delete_mode = 'cascade' THEN
            v_on_delete := 'CASCADE';
        ELSE
            v_on_delete := 'RESTRICT';
        END IF;
        
        -- Generate foreign key constraint name
        v_fk_name := format('%s_%s_fkey', v_rel, NEW.field_name);
        
        -- Add foreign key constraint (skip if constraint already exists - e.g. pre-existing schema FKs)
        -- ON UPDATE CASCADE carries a rewritten key value down to the referencing
        -- rows, which is what makes a referenced TEXT PK renameable (e.g.
        -- entities.table_name). A surrogate INTEGER key is never rewritten, so
        -- the clause sits there unused rather than doing something different.
        -- A reference to an is_a or has_a entity points at its <entity>_ext
        -- table: a view cannot be the target of a foreign key, and the record
        -- exists exactly when that part of it does.
        v_alter_sql := format(
            'ALTER TABLE %I ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES %I(%I) ON DELETE %s ON UPDATE CASCADE',
            v_rel,
            v_fk_name,
            NEW.field_name,
            common.dd_relation(common.dd_reference_target(NEW.reference_table)),
            v_ref_id_column,
            v_on_delete
        );
        BEGIN
            EXECUTE v_alter_sql;
        EXCEPTION WHEN duplicate_object THEN
            RAISE NOTICE 'Foreign key constraint "%" already exists on "%.%", skipping creation. Verify ON DELETE behavior matches expected: %',
                v_fk_name, NEW.table_name, NEW.field_name, v_on_delete;
        END;
        
        -- Create index for foreign key
        v_idx_name := format('idx_%s_%s', v_rel, NEW.field_name);
        PERFORM common.dd_index_name_free(NEW.table_name, v_rel, NEW.field_name, v_idx_name);
        v_alter_sql := format(
            'CREATE INDEX IF NOT EXISTS %I ON %I(%I)',
            v_idx_name,
            v_rel,
            NEW.field_name
        );
        EXECUTE v_alter_sql;
    END IF;
    
    IF NEW.format = 'enum' THEN
        PERFORM common.dd_replace_enum_check(NEW, v_rel);
    END IF;

    PERFORM common.dd_add_required_check(NEW, v_rel);


    -- If unique_value is TRUE, create a partial unique index
    IF NEW.unique_value THEN
        DECLARE
            v_unique_idx_name TEXT;
            v_where_clause TEXT;
        BEGIN
            v_unique_idx_name := format('%s_%s_unique', v_rel, NEW.field_name);
            PERFORM common.dd_index_name_free(NEW.table_name, v_rel, NEW.field_name, v_unique_idx_name);
            v_where_clause := common.dd_unique_predicate(NEW);
            EXECUTE format(
                'CREATE UNIQUE INDEX IF NOT EXISTS %I ON %I(%I) WHERE %s',
                v_unique_idx_name,
                v_rel,
                NEW.field_name,
                v_where_clause
            );
            RAISE NOTICE 'Created unique index "%" for field "%.%"', v_unique_idx_name, NEW.table_name, NEW.field_name;
        END;
    END IF;
    
    -- A field that holds record references (ctype attached_to,
    -- 0450_attachables.sql) is looked up by the prefix of one table's
    -- references - on a rename, a delete, a truncate and when a target is
    -- switched off - which a btree serves with text_pattern_ops only.
    -- A link table has no index of its own for it: its unique index of record
    -- and target leads with attached_to under text_pattern_ops
    -- (0450_attachables.sql).
    IF NEW.ctype = 'attached_to'
       AND NOT EXISTS (SELECT 1 FROM entities e WHERE e.table_name = NEW.table_name AND e.link_of IS NOT NULL) THEN
        v_idx_name := format('idx_%s_%s', v_rel, NEW.field_name);
        PERFORM common.dd_index_name_free(NEW.table_name, v_rel, NEW.field_name, v_idx_name);
        EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON %I (%I text_pattern_ops)', v_idx_name, v_rel, NEW.field_name);
    END IF;

    -- The bytes of a file field live in <t>_blobs, which comes with the
    -- entity's first file field; a further one rebuilds e_file_blobs.
    IF NEW.format = 'file' THEN
        PERFORM common.dd_sync_file_blobs(NEW.table_name);
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.add_dd_field IS 
'Trigger function that adds a column to a table when a row is inserted into fields table.';

-- Apply trigger AFTER INSERT on fields
CREATE OR REPLACE TRIGGER add_field_trigger
    AFTER INSERT ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.add_dd_field();

-- =====================================================
-- TRIGGER FUNCTION: UPDATE FIELD ON UPDATE
-- =====================================================

-- apply_field_ddl() (0180_managed_enable.sql) and the BEFORE trigger
-- validate_field_rename_and_format (0170_dd_rename.sql) are defined later; no
-- fields row is updated during install before both exist.
CREATE OR REPLACE FUNCTION common.update_dd_field()
RETURNS TRIGGER AS $$
DECLARE
    v_alter_sql      TEXT;
    v_old_data_type  TEXT;
    v_new_data_type  TEXT;
    v_is_managed     BOOLEAN;
    v_ref_id_column  TEXT;
    v_fk_name        TEXT;
    v_idx_name       TEXT;
    v_on_delete      TEXT;
    v_comment        TEXT;
    v_rel            TEXT;
    v_default_clause TEXT;
    v_old_as_renamed fields;
    v_required_changed BOOLEAN;
    v_enum_changed   BOOLEAN;
    v_view           TEXT;
BEGIN
    -- Check if the parent table is managed. The DDL below goes to the entity's
    -- physical relation, <entity>_ext for an is_a or has_a entity.
    SELECT managed, common.dd_relation(table_name, id_type) INTO v_is_managed, v_rel
      FROM entities WHERE table_name = NEW.table_name;

    -- Prevent changing critical attributes
    IF OLD.table_name <> NEW.table_name THEN
        -- Allow only when this is a cascade triggered by rename_dd_table(),
        -- which sets the marker to 'old:new' immediately before updating the
        -- fields rows.
        --
        -- IS DISTINCT FROM, not <>. current_setting(..., TRUE) returns SQL NULL
        -- in a session that never set the variable, `NULL <> anything` is NULL,
        -- and an IF on NULL is not taken - so a plain `UPDATE fields SET
        -- table_name = ...` would walk straight through this guard and hand the
        -- field's metadata to another entity while the physical column stayed
        -- where it was, leaving the catalog and the tables disagreeing.
        IF current_setting('dd.table_rename', TRUE) IS DISTINCT FROM OLD.table_name || ':' || NEW.table_name THEN
            RAISE EXCEPTION 'Cannot change table_name of a field' USING ERRCODE = '90221';
        END IF;
        -- Cascade rename: metadata has been updated; no DDL needed here
        RETURN NEW;
    END IF;

    -- field_name was renamed by validate_field_rename_and_format() BEFORE trigger;
    -- no exception here — just continue with the rest of the DDL using NEW.field_name.

    IF OLD.is_pk <> NEW.is_pk THEN
        RAISE EXCEPTION 'Cannot change primary key status of existing field' USING ERRCODE = '90222';
    END IF;

    -- Prevent changing structural attributes of core fields (dd_ctype_is_core marks a
    -- DD-managed core column); ctype itself is immutable + privilege-locked (fields_ctype_lock).
    IF common.dd_ctype_is_core(OLD.ctype) THEN
        IF OLD.format <> NEW.format THEN
            RAISE EXCEPTION 'Cannot change format of core system field ${field_name}'
                USING ERRCODE = '90219',
                      HINT = jsonb_build_object('field_name', OLD.field_name)::text;
        END IF;

        -- The label column is exempt: it is a plain text column that nothing in
        -- the data dictionary derives a default for, so a default on it is the
        -- entity's own business, and one set by mistake must stay clearable.
        -- id and audit columns get their defaults from the data dictionary (key
        -- generation, CURRENT_TIMESTAMP), and the core columns of the system
        -- tables carry defaults the platform reads ('public:read', 'domain');
        -- changing any of those breaks the table.
        IF OLD.default_value IS DISTINCT FROM NEW.default_value AND NOT common.dd_ctype_is_label(OLD.ctype) THEN
            RAISE EXCEPTION 'Cannot change default value of core system field ${field_name}'
                USING ERRCODE = '90220',
                      HINT = jsonb_build_object('field_name', OLD.field_name)::text;
        END IF;

        -- The foreign key of a core column is declared in the
        -- migrations, some in a form the data dictionary does not generate: the one
        -- of modules.view_permission, created at the end of
        -- 0090_rbac_seed.once.sql, is deferred, which RESTRICT never is. A
        -- change of either attribute would drop that constraint below and
        -- build the generated form in its place.
        IF OLD.reference_delete_mode IS DISTINCT FROM NEW.reference_delete_mode THEN
            RAISE EXCEPTION 'Cannot change reference_delete_mode of core system field ${field_name}'
                USING ERRCODE = '90285',
                      HINT = jsonb_build_object('field_name', OLD.field_name)::text;
        END IF;

        IF common.dd_reference_target(OLD.reference_table) IS DISTINCT FROM common.dd_reference_target(NEW.reference_table) THEN
            RAISE EXCEPTION 'Cannot change reference_table of core system field ${field_name}'
                USING ERRCODE = '90286',
                      HINT = jsonb_build_object('field_name', OLD.field_name)::text;
        END IF;
    END IF;

    -- The values of a reference or parent column are keys of the entity the
    -- field names. Pointed at another entity, the column would keep every value
    -- and each record would reference whichever row of the new entity carries
    -- the same key, a different record or none; the foreign key rebuilt below
    -- accepts that as soon as the keys exist there, as auto_increment keys of
    -- two entities usually do. Converting a field into or out of a reference
    -- sets or clears reference_table, so that is refused as well: out and back
    -- in would be the same re-pointing in two writes. Unmanaged entities are
    -- held to it too: they have no foreign key, but get_schema and the UI still
    -- resolve the stored keys through reference_table. The one change let through is the
    -- cascade of an entity rename, which keeps every key on the same rows:
    -- rename_dd_reference_tables names it in dd.reference_table_rename for the
    -- one statement that writes it. Only the table part of <table>:<field> is
    -- held: the filter narrows what a lookup offers and keeps every stored key
    -- valid, so it may be added, changed or removed. A core field's filter may
    -- change for the same reason (90286 above compares table parts too).
    --
    -- A multi-reference holds the whole value: its field part names the
    -- junction's field that holds the values, and another field is another
    -- target with another key type, so the junction rows would read as keys
    -- of the wrong entity. Two cascades are let through, each in a branch of
    -- its own, and each changes one part and keeps the other: an entity
    -- rename, which replaces the table part, and a rename of a multi-reference's
    -- named field, which rename_dd_reference_filters (0170_dd_rename.sql)
    -- names in dd.reference_field_rename as <junction>:<old>:<new> for the one
    -- statement that writes it. Each marker names only the part its cascade
    -- changes, so each branch also asks that the other part stay as it was.
    IF (CASE WHEN OLD.format = 'multi-reference' OR NEW.format = 'multi-reference'
             THEN OLD.reference_table IS DISTINCT FROM NEW.reference_table
             ELSE common.dd_reference_target(OLD.reference_table) IS DISTINCT FROM common.dd_reference_target(NEW.reference_table)
        END) THEN
        IF current_setting('dd.reference_table_rename', TRUE)
               IS NOT DISTINCT FROM common.dd_reference_target(OLD.reference_table) || ':' || common.dd_reference_target(NEW.reference_table)
           AND common.dd_reference_filter(OLD.reference_table) = common.dd_reference_filter(NEW.reference_table) THEN
            NULL;
        ELSIF current_setting('dd.reference_field_rename', TRUE)
                  IS NOT DISTINCT FROM OLD.reference_table || ':' || common.dd_reference_filter(NEW.reference_table)
              AND common.dd_reference_target(OLD.reference_table) = common.dd_reference_target(NEW.reference_table) THEN
            NULL;
        ELSE
            RAISE EXCEPTION 'reference_table of field ${field_name} on ${table} is set when the field is created and cannot be changed'
                USING ERRCODE = '90289',
                      HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                                'hint', 'Create a new field that references the other entity instead.')::text;
        END IF;
    END IF;

    -- Skip DDL operations if table is not managed (but allow metadata updates like description)
    IF NOT v_is_managed THEN
        -- Keep the column comment in sync even if not managed, but only when the
        -- physical column actually exists (an unmanaged entity may be metadata-only
        -- with no physical table/column to comment on).
        IF (OLD.title IS DISTINCT FROM NEW.title
            OR OLD.format IS DISTINCT FROM NEW.format
            OR OLD.description IS DISTINCT FROM NEW.description
            OR OLD.enum_values IS DISTINCT FROM NEW.enum_values)
           AND EXISTS (
               SELECT 1 FROM information_schema.columns
               WHERE table_schema = 'public'
                 AND table_name   = v_rel
                 AND column_name  = NEW.field_name
           ) THEN
            v_comment := common.dd_field_comment(NEW.title, NEW.format, NEW.description, NEW.enum_values);
            IF v_comment IS NOT NULL THEN
                EXECUTE format('COMMENT ON COLUMN %I.%I IS %L', v_rel, NEW.field_name, v_comment);
            ELSE
                EXECUTE format('COMMENT ON COLUMN %I.%I IS NULL', v_rel, NEW.field_name);
            END IF;
        END IF;

        RAISE NOTICE 'Skipping DDL operations for "%.%" (table managed=false)', NEW.table_name, NEW.field_name;
        RETURN NEW;
    END IF;

    -- A filter field has no column to change; its function is generated
    -- again at the end of the statement (rebuild_entity_filter_functions,
    -- 0180_managed_enable.sql).
    IF NOT common.dd_format_has_column(NEW.format) THEN
        RETURN NEW;
    END IF;

    -- If the physical column is missing from a managed table (e.g. it was defined
    -- while managed=false), create it now with the new field values and return.
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name   = v_rel
          AND column_name  = NEW.field_name
    ) THEN
        PERFORM common.apply_field_ddl(NEW);
        RAISE NOTICE 'Created missing column "%.%" in managed table', NEW.table_name, NEW.field_name;
        RETURN NEW;
    END IF;

    -- Becoming required does not depend on what the rows hold: a row already missing
    -- the value keeps it and refuses an update until it is filled in (REQUIRED FIELDS
    -- above), so nothing is searched for. The old condition is built under the new
    -- name so that a rename alone does not look like a change and does not give a
    -- field the check that adoption or migrate left off.
    v_old_as_renamed := OLD;
    v_old_as_renamed.field_name := NEW.field_name;
    v_required_changed := common.dd_required_test(v_old_as_renamed) IS DISTINCT FROM common.dd_required_test(NEW);

    -- The check lists the values alone, so an edit of a label, description, color
    -- or icon leaves it as it is: replacing it would lock the table and, once the
    -- table has rows, leave a validated check NOT VALID.
    -- The search comes first, as a plain read, before anything below locks the table.
    v_enum_changed := (OLD.format = 'enum' OR NEW.format = 'enum')
        AND (OLD.format <> NEW.format
             OR common.enum_value_list(common.effective_enum_values(OLD.input_type, OLD.enum_values))
                IS DISTINCT FROM common.enum_value_list(common.effective_enum_values(NEW.input_type, NEW.enum_values)));
    IF v_enum_changed
       AND NEW.format = 'enum'
       AND jsonb_typeof(NEW.enum_values) = 'array'
       AND jsonb_array_length(NEW.enum_values) > 0 THEN
        PERFORM common.dd_check_enum_values_cover_rows(NEW, v_rel);
    END IF;

    -- Keep column comment in sync when title/format/description/enum values change
    IF OLD.title IS DISTINCT FROM NEW.title
       OR OLD.format IS DISTINCT FROM NEW.format
       OR OLD.description IS DISTINCT FROM NEW.description
       OR OLD.enum_values IS DISTINCT FROM NEW.enum_values THEN
        v_comment := common.dd_field_comment(NEW.title, NEW.format, NEW.description, NEW.enum_values);
        IF v_comment IS NOT NULL THEN
            EXECUTE format('COMMENT ON COLUMN %I.%I IS %L', v_rel, NEW.field_name, v_comment);
        ELSE
            EXECUTE format('COMMENT ON COLUMN %I.%I IS NULL', v_rel, NEW.field_name);
        END IF;
    END IF;

    -- Handle format change
    IF OLD.format <> NEW.format THEN
        -- A file field's bytes are in <t>_blobs: into file, the column would
        -- hold metadata without bytes, out of it the bytes would stay behind.
        -- json, object, jsonlogic and array are JSONB too, so 90223 below
        -- would let either through. The BEFORE trigger
        -- validate_field_rename_and_format (0170_dd_rename.sql) refuses it first.
        IF (OLD.format = 'file') <> (NEW.format = 'file') THEN
            RAISE EXCEPTION 'Cannot change format of field ${field_name} from ${old_format} to ${new_format}: a file field''s bytes are stored apart from the record. Drop and recreate the field instead.'
                USING ERRCODE = '90290',
                      HINT = jsonb_build_object(
                          'field_name', NEW.field_name,
                          'old_format', OLD.format,
                          'new_format', NEW.format)::text;
        END IF;

        v_old_data_type := common.field_data_type(OLD.format, OLD."precision", OLD.reference_table);
        v_new_data_type := common.field_data_type(NEW.format, NEW."precision", NEW.reference_table);

        IF v_old_data_type <> v_new_data_type THEN
            RAISE EXCEPTION
                'Cannot change format of field ${field_name} from ${old_format} to ${new_format} '
                'because it would require changing the column type from ${old_type} to ${new_type}. '
                'Drop and recreate the field instead.'
                USING ERRCODE = '90223',
                      HINT = jsonb_build_object(
                          'field_name', NEW.field_name,
                          'old_format', OLD.format,
                          'new_format', NEW.format,
                          'old_type',   v_old_data_type,
                          'new_type',   v_new_data_type)::text;
        END IF;

        RAISE NOTICE 'Changed format of column "%" from "%" to "%" in table "%" (data type unchanged: %)',
            NEW.field_name, OLD.format, NEW.format, NEW.table_name, v_new_data_type;
    END IF;

    -- A changed precision of a number field. The scale is part of the column's
    -- type, so the column follows the field: raised, the stored values keep
    -- their value; lowered, PostgreSQL rounds them, which whoever lowers it
    -- accepts. Any change of scale rewrites the table under an exclusive lock.
    --
    -- PostgreSQL does not alter a column a view shows. The view of an is_a or
    -- has_a entity shows the columns of its own table and of every base, so
    -- the views of this entity and of the entities below it go first, the
    -- lowest first; the family refresh at the end of the statement builds
    -- them again. Objects somebody else built on them would go with them,
    -- which is refused as for every change that drops a family view (90256).
    IF OLD.format = 'number' AND NEW.format = 'number' AND OLD."precision" IS DISTINCT FROM NEW."precision" THEN
        PERFORM common.dd_check_family_dependents(ARRAY[NEW.table_name]);
        FOR v_view IN
            SELECT e.table_name
              FROM (SELECT NEW.table_name::text AS table_name, 0 AS depth
                    UNION ALL
                    SELECT d.table_name, d.depth FROM common.dd_descendants(NEW.table_name) d) t
              JOIN entities e ON e.table_name = t.table_name
             WHERE e.id_type IN ('is_a', 'has_a')
             ORDER BY t.depth DESC
        LOOP
            EXECUTE format('DROP VIEW IF EXISTS public.%I CASCADE', v_view);
        END LOOP;
        EXECUTE format('ALTER TABLE %I ALTER COLUMN %I TYPE %s',
                       v_rel, NEW.field_name, common.field_data_type(NEW.format, NEW."precision", NEW.reference_table));
    END IF;

    -- Allow updating nullable constraint (derived from format)
    IF common.is_nullable(OLD.format) <> common.is_nullable(NEW.format) THEN
        IF common.is_nullable(NEW.format) THEN
            v_alter_sql := format(
                'ALTER TABLE %I ALTER COLUMN %I DROP NOT NULL',
                v_rel, NEW.field_name
            );
        ELSE
            v_alter_sql := format(
                'ALTER TABLE %I ALTER COLUMN %I SET NOT NULL',
                v_rel, NEW.field_name
            );
        END IF;
        EXECUTE v_alter_sql;
        RAISE NOTICE 'Changed column "%" nullable to % in table "%"',
            NEW.field_name, common.is_nullable(NEW.format), NEW.table_name;
    END IF;

    -- Allow updating default value; clearing it restores the type's zero value.
    -- Only the default of the column changes: rows already stored keep their values.
    -- The current-user token turns into the user's id or back into a plain value when
    -- the field starts or stops being a reference or parent to users, with the
    -- default_value itself unchanged, so that change resets the default as well.
    IF OLD.default_value IS DISTINCT FROM NEW.default_value
       OR common.dd_is_current_user_default(OLD.format, OLD.reference_table, OLD.default_value)
          <> common.dd_is_current_user_default(NEW.format, NEW.reference_table, NEW.default_value) THEN
        v_default_clause := common.dd_column_default(NEW.format, NEW.default_value, NEW.input_type, NEW.enum_values,
                                              common.field_data_type(NEW.format, NEW."precision", NEW.reference_table),
                                              NEW.reference_table);
        IF v_default_clause IS NULL THEN
            v_alter_sql := format(
                'ALTER TABLE %I ALTER COLUMN %I DROP DEFAULT',
                v_rel, NEW.field_name
            );
        ELSE
            v_alter_sql := format(
                'ALTER TABLE %I ALTER COLUMN %I SET DEFAULT %s',
                v_rel, NEW.field_name, v_default_clause
            );
        END IF;
        EXECUTE v_alter_sql;
        RAISE NOTICE 'Changed column "%" default value in table "%"',
            NEW.field_name, NEW.table_name;
    END IF;

    -- Handle foreign key reference changes. A change of the filter of
    -- <table>:<field> alone keeps the foreign key as it is.
    IF common.dd_is_fk_format(OLD.format) OR common.dd_is_fk_format(NEW.format) THEN
        v_fk_name  := format('%s_%s_fkey', v_rel, NEW.field_name);
        v_idx_name := format('idx_%s_%s',  v_rel, NEW.field_name);

        IF (common.dd_reference_target(OLD.reference_table) IS DISTINCT FROM common.dd_reference_target(NEW.reference_table)) OR
           (OLD.reference_delete_mode IS DISTINCT FROM NEW.reference_delete_mode) OR
           (OLD.format <> NEW.format)
        THEN
            -- Drop existing FK constraint if it exists
            IF common.dd_is_fk_format(OLD.format) THEN
                EXECUTE format(
                    'ALTER TABLE %I DROP CONSTRAINT IF EXISTS %I',
                    v_rel, v_fk_name
                );
                RAISE NOTICE 'Dropped foreign key constraint "%"', v_fk_name;
            END IF;

            -- Add new FK constraint
            IF common.dd_is_fk_format(NEW.format)
               AND NEW.reference_table IS NOT NULL
               AND NEW.reference_table != ''
            THEN
                SELECT id_column INTO v_ref_id_column
                FROM entities WHERE table_name = common.dd_reference_target(NEW.reference_table);

                IF v_ref_id_column IS NULL THEN
                    RAISE EXCEPTION 'Referenced table ${table} not found in entities'
                        USING ERRCODE = '90212',
                              HINT = jsonb_build_object('table', common.dd_reference_target(NEW.reference_table))::text;
                END IF;

                IF NEW.reference_delete_mode = 'clear' THEN
                    v_on_delete := 'SET NULL';
                ELSIF NEW.reference_delete_mode = 'cascade' THEN
                    v_on_delete := 'CASCADE';
                ELSE
                    v_on_delete := 'RESTRICT';
                END IF;

                v_alter_sql := format(
                    'ALTER TABLE %I ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES %I(%I) ON DELETE %s ON UPDATE CASCADE',
                    v_rel, v_fk_name, NEW.field_name,
                    common.dd_relation(common.dd_reference_target(NEW.reference_table)), v_ref_id_column, v_on_delete
                );
                EXECUTE v_alter_sql;

                PERFORM common.dd_index_name_free(NEW.table_name, v_rel, NEW.field_name, v_idx_name);
                v_alter_sql := format(
                    'CREATE INDEX IF NOT EXISTS %I ON %I(%I)',
                    v_idx_name, v_rel, NEW.field_name
                );
                EXECUTE v_alter_sql;

                RAISE NOTICE 'Updated foreign key "%" from %.% to %.% with ON DELETE %',
                    v_fk_name, NEW.table_name, NEW.field_name,
                    common.dd_reference_target(NEW.reference_table), v_ref_id_column, v_on_delete;
            ELSIF NOT common.dd_is_fk_format(NEW.format) AND common.dd_is_fk_format(OLD.format) THEN
                PERFORM common.dd_drop_own_index(v_rel, v_idx_name);
                RAISE NOTICE 'Dropped index "%" for field "%.%"', v_idx_name, NEW.table_name, NEW.field_name;
            END IF;
        END IF;
    END IF;

    IF v_enum_changed THEN
        PERFORM common.dd_replace_enum_check(NEW, v_rel);
    END IF;

    -- A rename alone rebuilds the check only if the field has one: a field left without
    -- one because its rows have missing values must not get it by being renamed. The
    -- rebuild is needed because the check carries the field's name as a literal for the
    -- error message, and PostgreSQL only rewrites column references.
    IF v_required_changed THEN
        PERFORM common.dd_drop_required_check(v_rel, OLD.field_name);
        PERFORM common.dd_add_required_check(NEW, v_rel);
    ELSIF OLD.field_name <> NEW.field_name AND common.dd_drop_required_check(v_rel, OLD.field_name) THEN
        PERFORM common.dd_add_required_check(NEW, v_rel);
    END IF;

    -- Handle unique_value changes
    IF OLD.unique_value IS DISTINCT FROM NEW.unique_value THEN
        DECLARE
            v_unique_idx_name TEXT;
            v_where_clause    TEXT;
        BEGIN
            v_unique_idx_name := format('%s_%s_unique', v_rel, NEW.field_name);
            IF NEW.unique_value THEN
                PERFORM common.dd_index_name_free(NEW.table_name, v_rel, NEW.field_name, v_unique_idx_name);
                v_where_clause := common.dd_unique_predicate(NEW);
                EXECUTE format(
                    'CREATE UNIQUE INDEX IF NOT EXISTS %I ON %I(%I) WHERE %s',
                    v_unique_idx_name, v_rel, NEW.field_name, v_where_clause
                );
                RAISE NOTICE 'Created unique index "%" for field "%.%"',
                    v_unique_idx_name, NEW.table_name, NEW.field_name;
            ELSE
                PERFORM common.dd_drop_own_index(v_rel, v_unique_idx_name);
                RAISE NOTICE 'Dropped unique index "%" for field "%.%"',
                    v_unique_idx_name, NEW.table_name, NEW.field_name;
            END IF;
        END;
    END IF;

    -- A renamed file field holds no file (validate_field_rename_and_format
    -- refuses the rename of one that does, 90299), and e_file_blobs is rebuilt
    -- with its new name.
    IF NEW.format = 'file' AND OLD.field_name IS DISTINCT FROM NEW.field_name THEN
        PERFORM common.dd_sync_file_blobs(NEW.table_name);
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.update_dd_field IS
'Trigger function that updates column properties when a field is updated.
table_name changes are allowed only as part of a cascade from rename_dd_table().
The entity in reference_table is set when the field is created; only the cascade of an
entity rename from rename_dd_reference_tables() changes it (90289). Its :<field> filter
may change, and keeps the foreign key as it is. The whole value of a multi-reference is
set when the field is created; the cascades of an entity rename and of a rename of the
junction''s named field (rename_dd_reference_filters()) change it.
field_name renames are handled by the validate_field_rename_and_format BEFORE trigger.
format changes that alter the underlying data type are rejected by the BEFORE trigger.
When the physical column is missing from a managed table (e.g. defined while managed=false),
the column is created via apply_field_ddl() and the function returns early.';

-- Apply trigger AFTER UPDATE on fields
CREATE OR REPLACE TRIGGER update_field_trigger
    AFTER UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.update_dd_field();

-- =====================================================
-- TRIGGER FUNCTION: DELETE FIELD ON DELETE
-- =====================================================

CREATE OR REPLACE FUNCTION common.delete_dd_field()
RETURNS TRIGGER AS $$
DECLARE
    v_is_managed BOOLEAN;
    v_table_exists BOOLEAN;
    v_fk_name TEXT;
    v_idx_name TEXT;
    v_rel TEXT;
BEGIN
    -- Check if the parent table still exists in entities table
    -- If it doesn't exist, this deletion is part of a CASCADE from table deletion, so allow it
    v_table_exists := EXISTS (SELECT 1 FROM entities WHERE table_name = OLD.table_name);
    
    IF NOT v_table_exists THEN
        -- Table is being deleted, allow cascade deletion of all fields including core fields
        RETURN OLD;
    END IF;
    
    -- Prevent deletion of core fields (dd_ctype_is_core marks a DD-managed core column)
    -- for standalone field deletions.
    IF common.dd_ctype_is_core(OLD.ctype) THEN
        RAISE EXCEPTION 'Cannot delete core system field ${field_name}. Core fields (ctype id/label/audit/core) cannot be deleted.'
            USING ERRCODE = '90217',
                  HINT = jsonb_build_object('field_name', OLD.field_name)::text;
    END IF;
    
    -- Check if the parent table is managed
    SELECT managed, common.dd_relation(table_name, id_type) INTO v_is_managed, v_rel
      FROM entities WHERE table_name = OLD.table_name;
    
    IF NOT v_is_managed THEN
        RAISE NOTICE 'Skipping field deletion for "%.%" (table managed=false)', OLD.table_name, OLD.field_name;
        RETURN OLD;
    END IF;

    -- A filter field has no column to drop, and its function goes by name in
    -- dd_function_columns_sync_field (0180_managed_enable.sql). The dependents
    -- check below would no longer find the deleted field that explains the
    -- function on a family view, and refuse it as somebody else's object.
    IF NOT common.dd_format_has_column(OLD.format) THEN
        RETURN OLD;
    END IF;
    
    -- Drop foreign key constraint if this is a reference or parent field
    IF common.dd_is_fk_format(OLD.format) THEN
        v_fk_name := format('%s_%s_fkey', v_rel, OLD.field_name);
        EXECUTE format(
            'ALTER TABLE %I DROP CONSTRAINT IF EXISTS %I',
            v_rel,
            v_fk_name
        );
        RAISE NOTICE 'Dropped foreign key constraint "%"', v_fk_name;
        
        -- Drop index for foreign key
        v_idx_name := format('idx_%s_%s', v_rel, OLD.field_name);
        PERFORM common.dd_drop_own_index(v_rel, v_idx_name);
        RAISE NOTICE 'Dropped index "%"', v_idx_name;
    END IF;
    
    -- Drop unique index if unique_value was set
    IF OLD.unique_value THEN
        PERFORM common.dd_drop_own_index(v_rel, format('%s_%s_unique', v_rel, OLD.field_name));
        RAISE NOTICE 'Dropped unique index "%"', format('%s_%s_unique', v_rel, OLD.field_name);
    END IF;
    
    -- Drop the column (CASCADE to drop any dependent objects like generated
    -- columns, and the views of the entity and its descendants that show it,
    -- which the family refresh at the end of the statement rebuilds). The
    -- views would take the objects built on them along before the refresh
    -- could see them, so those are checked here (90256).
    PERFORM common.dd_check_family_dependents(ARRAY[OLD.table_name]);
    EXECUTE format(
        'ALTER TABLE %I DROP COLUMN IF EXISTS %I CASCADE',
        v_rel,
        OLD.field_name
    );
    
    RAISE NOTICE 'Dropped column "%" from table "%"',
        OLD.field_name, OLD.table_name;

    -- The field's bytes go with it; with the entity's last file field,
    -- <t>_blobs and e_file_blobs go too (dd_sync_file_blobs no longer counts
    -- the dropped column).
    IF OLD.format = 'file' THEN
        IF to_regclass(format('public.%I', OLD.table_name || '_blobs')) IS NOT NULL THEN
            EXECUTE format('DELETE FROM public.%I WHERE field_name = $1', OLD.table_name || '_blobs')
                USING OLD.field_name;
        END IF;
        PERFORM common.dd_sync_file_blobs(OLD.table_name);
    END IF;
    
    RETURN OLD;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.delete_dd_field IS 
'Trigger function that drops a column when a field is deleted.';

-- Apply trigger BEFORE DELETE on fields
CREATE OR REPLACE TRIGGER delete_field_trigger
    BEFORE DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.delete_dd_field();

-- =====================================================
-- AUDIT FOREIGN KEYS OF AN ENTITY WHOSE RECORDS GO WITH THEIR USER
-- =====================================================
-- created_by and updated_by refuse the deletion of a user who wrote a record
-- that still exists (ON DELETE RESTRICT). An entity with a reference or parent
-- field to users that cascades - user_bookmarks.user_id - has records that go
-- with their user, and a user who wrote such a record themselves is named in
-- its created_by too. Deleting that user both cascades to the record and
-- checks the record's created_by, and PostgreSQL runs the foreign keys of the
-- delete in the order of their internal trigger names, which follow object
-- ids: whether the cascade removed the record before the check found it would
-- depend on the order the constraints happened to be created in. Such an
-- entity keeps created_by and updated_by without foreign keys, so the delete
-- always goes through. What that gives up: a record of such an entity written
-- by someone else keeps that user's id after the user is deleted.
--
-- Checking at commit instead (DEFERRABLE INITIALLY DEFERRED) is no way out: a
-- deferred key leaves a pending trigger event behind every write, and
-- PostgreSQL refuses ALTER TABLE on a table with pending events, which the
-- data dictionary runs inside transactions that have written records.
--
-- Run after every change of a fields row that references users, so the keys
-- follow when such a cascading field is added, removed or changes its delete
-- mode, and by enable_dd_table (0180_managed_enable.sql) after the managed flip.
CREATE OR REPLACE FUNCTION common.dd_sync_audit_fks(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_entity  entities%ROWTYPE;
    v_rel     TEXT;
    v_owned   BOOLEAN;
    v_fk      TEXT;
    v_users_k TEXT;
    f         RECORD;
BEGIN
    SELECT * INTO v_entity FROM entities WHERE table_name = p_table_name;
    IF NOT FOUND OR NOT v_entity.managed THEN
        RETURN;
    END IF;
    v_rel := common.dd_relation(p_table_name, v_entity.id_type);
    IF pg_catalog.to_regclass(format('public.%I', v_rel)) IS NULL THEN
        RETURN;
    END IF;
    SELECT id_column INTO v_users_k FROM entities WHERE table_name = 'users';

    v_owned := EXISTS (
        SELECT 1 FROM fields x
         WHERE x.table_name = p_table_name
           AND common.dd_is_fk_format(x.format)
           AND common.dd_reference_target(x.reference_table) = 'users'
           AND x.reference_delete_mode = 'cascade');

    FOR f IN
        SELECT x.field_name FROM fields x
         WHERE x.table_name = p_table_name
           AND x.ctype = 'audit'
           AND x.format = 'reference'
           AND common.dd_reference_target(x.reference_table) = 'users'
           AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute att
                        WHERE att.attrelid = pg_catalog.to_regclass(format('public.%I', v_rel))
                          AND att.attname = x.field_name
                          AND att.attnum > 0
                          AND NOT att.attisdropped)
         ORDER BY x.field_name
    LOOP
        v_fk := format('%s_%s_fkey', v_rel, f.field_name);
        IF v_owned THEN
            EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I', v_rel, v_fk);
        ELSIF NOT common.dd_constraint_exists(v_rel, v_fk) THEN
            EXECUTE format(
                'ALTER TABLE public.%I ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES public.users(%I) ON DELETE RESTRICT ON UPDATE CASCADE',
                v_rel, v_fk, f.field_name, v_users_k);
        END IF;
    END LOOP;
END;
-- SECURITY INVOKER: both callers, dd_sync_audit_fks_trigger and
-- enable_dd_table, are definers already and own the tables it alters.
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_sync_audit_fks(TEXT) IS
'Drops the foreign keys of created_by and updated_by on an entity with a cascading reference or parent field to users (its records go with their user), and adds them back, ON DELETE RESTRICT, on an entity without one.';

CREATE OR REPLACE FUNCTION common.dd_sync_audit_fks_trigger()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF common.dd_reference_target(OLD.reference_table) = 'users' THEN
            PERFORM common.dd_sync_audit_fks(OLD.table_name);
        END IF;
        RETURN OLD;
    END IF;
    IF common.dd_reference_target(NEW.reference_table) = 'users' THEN
        PERFORM common.dd_sync_audit_fks(NEW.table_name);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_sync_audit_fks_trigger() IS
'AFTER row trigger on fields: runs dd_sync_audit_fks for the entity of a field that references users.';

-- After add_field_trigger and update_field_trigger, which create the field's
-- own foreign key.
CREATE OR REPLACE TRIGGER zz_sync_audit_fks_trigger
    AFTER INSERT OR UPDATE OF format, reference_table, reference_delete_mode OR DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_sync_audit_fks_trigger();

-- =====================================================
-- TRIGGER FUNCTION: DELETE TABLE ON DELETE
-- =====================================================

CREATE OR REPLACE FUNCTION common.delete_dd_table()
RETURNS TRIGGER AS $$
DECLARE
    v_derived    BOOLEAN := OLD.id_type IN ('is_a', 'has_a');
    v_rel        TEXT := common.dd_relation(OLD.table_name, OLD.id_type);
    v_dependents TEXT;
    v_references TEXT;
    v_has_rows   BOOLEAN := FALSE;
BEGIN
    -- The family refusals come first, before anything is dropped.
    --
    -- A base may not go while entities are based on it: their records are
    -- partly stored in its table. A dependent whose module row is already gone
    -- does not count - it is being deleted by the same module-delete cascade,
    -- in whatever order the cascade reaches the rows. The RESTRICT foreign key
    -- entities_id_refentity_fkey is the backstop for anything this misses.
    SELECT string_agg(d.table_name, ', ' ORDER BY d.table_name)
      INTO v_dependents
      FROM entities d
      JOIN modules m ON m.id = d.module_id
     WHERE d.id_refentity = OLD.table_name;
    IF v_dependents IS NOT NULL THEN
        RAISE EXCEPTION 'Entity ${table} cannot be deleted while ${dependents} are based on it'
            USING ERRCODE = '90248',
                  HINT = jsonb_build_object('table', OLD.table_name, 'dependents', v_dependents)::text;
    END IF;

    -- A field of another entity would be left pointing at nothing: DROP TABLE
    -- ... CASCADE takes its foreign key but leaves its column, its values and
    -- its row. A field of this entity goes with it. A field whose entity or
    -- module is already gone does not count, for the reason above; the delete of
    -- its own row follows at the end of this statement. reference_delete_mode
    -- plays no part: it governs deleting records, not the entity. No foreign key
    -- backs this up, because reference_table uses '' for "no reference", so a
    -- field being written concurrently is held off by the row lock
    -- validate_reference_table takes.
    -- The link entity of an attachable entity goes with it, through the
    -- cascade of entities.link_of.
    SELECT string_agg(f.table_name || '.' || f.field_name, ', ' ORDER BY f.table_name, f.field_name)
      INTO v_references
      FROM fields f
      JOIN entities d ON d.table_name = f.table_name
      JOIN modules m ON m.id = d.module_id
     WHERE common.dd_reference_target(f.reference_table) = OLD.table_name
       AND f.table_name <> OLD.table_name
       AND d.link_of IS DISTINCT FROM OLD.table_name;
    IF v_references IS NOT NULL THEN
        RAISE EXCEPTION 'Entity ${table} cannot be deleted while ${fields} reference it'
            USING ERRCODE = '90260',
                  HINT = jsonb_build_object(
                      'table', OLD.table_name,
                      'fields', v_references,
                      'hint', 'Delete those fields first.')::text;
    END IF;

    -- A plain entity is dropped with its data. A family entity is not: its
    -- records span several tables, and dropping one of them would leave the
    -- rest of every record behind (or, for a base, drop the foreign keys that
    -- hold its dependents' parts to it). The records go first, through the
    -- entity, where every part's rules and permissions apply. This holds
    -- inside a module-delete cascade too, which is therefore refused while a
    -- family entity of the module still has records. As the definer, which
    -- owns the table, the count sees every row, not only the caller's.
    IF OLD.managed
       AND (v_derived OR EXISTS (SELECT 1 FROM entities d WHERE d.id_refentity = OLD.table_name))
       AND to_regclass(format('public.%I', v_rel)) IS NOT NULL THEN
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I)', v_rel) INTO v_has_rows;
    END IF;
    IF v_has_rows THEN
        RAISE EXCEPTION 'Entity ${table} still has records; delete them first'
            USING ERRCODE = '90247',
                  HINT = jsonb_build_object('table', OLD.table_name)::text;
    END IF;

    -- Skip DDL execution if table is not managed
    IF NOT OLD.managed THEN
        RAISE NOTICE 'Skipping table deletion for "%" (managed=false)', OLD.table_name;
        RETURN OLD;
    END IF;

    -- Dropping a family entity drops its view, and a root's DROP TABLE (only
    -- in a module-delete cascade) every view of its family; the rest of the
    -- family is rebuilt afterwards. Objects of another author built on those
    -- views would go with them, so the delete is refused while one exists
    -- (90256). A plain entity's delete still drops what is built on its table.
    PERFORM common.dd_check_family_dependents(ARRAY[OLD.table_name]);

    -- The files go first: DROP TABLE ... CASCADE of the entity's relation
    -- would drop only the foreign key of <t>_blobs and leave the bytes.
    IF to_regclass(format('public.%I', OLD.table_name || '_blobs')) IS NOT NULL THEN
        PERFORM common.dd_file_blobs_check_now(OLD.table_name || '_blobs');
        EXECUTE format('DROP TABLE public.%I', OLD.table_name || '_blobs');
    END IF;

    IF v_derived THEN
        -- The view takes its INSTEAD OF trigger, the write routine and the
        -- label functions (all typed by its row type) with it; the trigger
        -- function and the rules are dropped by name. IF EXISTS throughout: in
        -- a module-delete cascade the base may have gone first, and its DROP
        -- TABLE ... CASCADE took this view already. The rest of the family is
        -- rebuilt without this entity by zz_family_refresh_delete_trigger.
        EXECUTE format('DROP VIEW IF EXISTS public.%I CASCADE', OLD.table_name);
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', 'view_write_' || OLD.table_name);
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I(text, jsonb, jsonb)', 'record_rules_' || OLD.table_name);
        EXECUTE format('DROP TABLE IF EXISTS public.%I CASCADE', v_rel);
    ELSE
        -- Drop the table (CASCADE will drop all dependent objects)
        EXECUTE format('DROP TABLE IF EXISTS %I CASCADE', OLD.table_name);
        -- A family root reaches here only in a module-delete cascade, where its
        -- dispatch trigger went with the table and the function stays behind.
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', 'is_a_dispatch_' || OLD.table_name);
        -- The write triggers of a multi-reference went with the table too, and
        -- their function, which is not typed by the table, stays behind
        -- (rebuild_entity_multi_references, 0180_managed_enable.sql).
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I()', common.dd_multi_reference_write_name(OLD.table_name));
    END IF;

    RAISE NOTICE 'Dropped table "%"', OLD.table_name;

    RETURN OLD;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.delete_dd_table IS
'Trigger function that drops a table when a row is deleted from entities table. Refuses first when entities are still based on it (90248), when fields of other entities reference it (90260) or when an is_a/has_a family entity still has records (90247); for an is_a or has_a entity it drops the view, its generated routines and <entity>_ext.';

-- Apply trigger BEFORE DELETE on entities
-- Note: Fields will be deleted via CASCADE on the foreign key
CREATE OR REPLACE TRIGGER delete_table_trigger
    BEFORE DELETE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.delete_dd_table();

-- =====================================================
-- TRIGGER FUNCTION: update RLS policies on permission change
-- =====================================================
-- When entities.edit_permission is changed, the INSERT policy is dropped and
-- recreated with the new permission value, and SELECT, UPDATE and DELETE are
-- rebuilt through build_select_rule_policy, which builds all three together.
--
-- A change of view_permission, which SELECT, UPDATE and DELETE check, is
-- handled by manage_select_rule_policy (0210_computed_validation.sql), which
-- rebuilds those three through the same build_select_rule_policy.

CREATE OR REPLACE FUNCTION common.update_entity_policies()
RETURNS TRIGGER AS $$
DECLARE
    v_rel TEXT := common.dd_relation(NEW.table_name, NEW.id_type);
BEGIN
    -- Only act on managed tables that have physical RLS policies
    IF NOT NEW.managed THEN
        RETURN NEW;
    END IF;

    -- Sub-select form, so the check runs once per statement (InitPlan) rather than once per
    -- row; 0940_test_policy_subselect_form.sql fails on the bare form.
    -- INSERT policy is edit_permission-only (there is no per-row rule on inserts).
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I',
        v_rel || '_insert_policy', v_rel);
    EXECUTE format(
        'CREATE POLICY %I ON %I FOR INSERT TO semantius_user WITH CHECK ((SELECT rbac.has_permission(%L)))',
        v_rel || '_insert_policy', v_rel, NEW.edit_permission);

    -- SELECT/UPDATE/DELETE are rule-aware: build_select_rule_policy() rebuilds them on the
    -- canonical predicate (the select_rule when set, else view_permission, and for UPDATE and
    -- DELETE the edit permission next to either). Delegating here
    -- keeps the read policy, the read helpers, and the write USING clauses on ONE predicate,
    -- so an edit_permission change does not silently strip the row rule from writes.
    PERFORM common.build_select_rule_policy(NEW.table_name);

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.update_entity_policies IS
'AFTER UPDATE trigger on entities: when edit_permission changes, drops and recreates
the INSERT policy and rebuilds SELECT, UPDATE and DELETE through build_select_rule_policy.
A view_permission change reaches the same three through manage_select_rule_policy
(0210_computed_validation.sql).';

CREATE OR REPLACE TRIGGER update_entity_policies_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.edit_permission IS DISTINCT FROM NEW.edit_permission)
    EXECUTE FUNCTION common.update_entity_policies();

COMMENT ON TRIGGER update_entity_policies_trigger ON entities IS
'Rebuilds the INSERT RLS policy, and the SELECT, UPDATE and DELETE policies through build_select_rule_policy, when entities.edit_permission is updated';

-- =====================================================
-- TRIGGER FUNCTION: typeid prefix change
-- =====================================================
-- A typeid or typenumber entity's prefix, and a typenumber entity's digits,
-- live in two places: entities.type_prefix and type_digits, and the arguments
-- of its table's assign trigger, which is what generates and checks ids.
-- Recreating the trigger takes a brief lock on the table and scans nothing:
-- existing rows keep the ids they were given, because a key never changes,
-- and there is no CHECK over the prefix that would have to be re-validated.
-- From the next insert on, new ids carry the new prefix and digits, and an id
-- with the old ones is refused, so re-importing an export taken before the
-- change fails for the rows it would add. A typenumber entity keeps its
-- counter, so a new prefix numbers on from where the old one stopped.
--
-- A family root's trigger also carries its is_a subtypes' prefixes, which
-- dd_install_id_triggers adds itself; an is_a prefix never changes (90245).
-- The generated write routines of the family write the root's prefix and
-- digits into what they mint and check, so the family is rebuilt as well.
CREATE OR REPLACE FUNCTION common.dd_sync_typeid_prefix()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT NEW.managed OR NEW.id_type NOT IN ('typeid', 'typenumber')
       OR to_regclass(format('public.%I', NEW.table_name)) IS NULL THEN
        RETURN NEW;
    END IF;
    PERFORM common.dd_install_id_triggers(NEW.table_name, NEW.id_column, NEW.id_type, NEW.type_prefix);
    PERFORM common.dd_refresh_family(ARRAY[NEW.table_name]);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_sync_typeid_prefix() IS
'AFTER UPDATE OF type_prefix, type_digits trigger on entities: recreates the assign trigger of a managed typeid or typenumber entity''s table with the new prefix and digits (and its is_a subtypes'' prefixes), and rebuilds its family''s write routines. Takes a brief lock, scans nothing; existing ids keep their prefix and spelling.';

CREATE OR REPLACE TRIGGER sync_typeid_prefix_trigger
    AFTER UPDATE OF type_prefix, type_digits ON entities
    FOR EACH ROW
    WHEN (OLD.type_prefix IS DISTINCT FROM NEW.type_prefix OR OLD.type_digits IS DISTINCT FROM NEW.type_digits)
    EXECUTE FUNCTION common.dd_sync_typeid_prefix();

-- =====================================================
-- FULL-TEXT SEARCH FUNCTIONS AND TRIGGERS
-- =====================================================
-- Manages search_vector column and GIN index based on searchable fields
-- Automatically maintains entities.searchable based on related fields

-- =====================================================
-- HELPER FUNCTION: Update search_vector column and index
-- =====================================================
-- This function generates and executes DDL to create/recreate the search_vector
-- column and GIN index for a table based on its searchable fields

CREATE OR REPLACE FUNCTION common.update_search_vector_column(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_searchable_fields TEXT[];
    v_search_expr TEXT;
    v_table_exists BOOLEAN;
    v_relid REGCLASS;
    v_attnum SMALLINT;
    v_current_fingerprint TEXT;
    v_new_fingerprint TEXT;
    v_index_name TEXT;
    v_index_exists BOOLEAN;
    -- The entity's physical relation. An is_a or has_a entity's table keeps
    -- the search_vector of its own fields only; its view concatenates the
    -- vectors of all the tables the record is stored in.
    v_rel TEXT := common.dd_relation(p_table_name);
BEGIN
    -- Note: no rbac.uid() here — this function is called by triggers
    -- during migrations when there is no JWT context.

    -- Suppress IF NOT EXISTS/IF EXISTS notices
    SET LOCAL client_min_messages = WARNING;

    -- Check if the table actually exists in the database
    v_table_exists := EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = v_rel
    );
    
    IF NOT v_table_exists THEN

        RETURN;
    END IF;

    v_relid := format('public.%I', v_rel)::regclass;
    v_index_name := v_rel || '_search_vector_idx';

    -- What is installed right now: the generated column, if any, and the
    -- fingerprint we stamped into its comment the last time we built it. Both
    -- come back NULL when there is nothing to compare against.
    SELECT a.attnum, col_description(v_relid, a.attnum::int)
    INTO v_attnum, v_current_fingerprint
    FROM pg_attribute a
    WHERE a.attrelid = v_relid
      AND a.attname = 'search_vector'
      AND a.attgenerated = 's'
      AND NOT a.attisdropped;

    -- Get all searchable text-based fields for this table that actually exist as columns.
    -- field_name breaks a tie in field_order: the order is part of the generated
    -- expression and its fingerprint, so it must not depend on the order rows happen
    -- to be read in, or two installs of the same metadata build different columns.
    SELECT ARRAY_AGG(field_name ORDER BY field_order, field_name)
    INTO v_searchable_fields
    FROM fields f
    WHERE f.table_name = p_table_name
      AND f.searchable = TRUE
      AND common.format_to_json_type(f.format)::text = '"string"'  -- Only text-based fields
      AND EXISTS (  -- Only include fields that actually exist as columns in the table
          SELECT 1 FROM information_schema.columns c
          WHERE c.table_schema = 'public'
            AND c.table_name = v_rel
            AND c.column_name = f.field_name
      );
    
    -- If no searchable fields, drop the search_vector column and index if they exist
    IF v_searchable_fields IS NULL OR array_length(v_searchable_fields, 1) IS NULL THEN
        -- Nothing installed and nothing wanted: skip the DDL. ALTER TABLE takes
        -- ACCESS EXCLUSIVE before it evaluates IF EXISTS, so even a drop that
        -- matches nothing blocks the table for the rest of the transaction.
        IF v_attnum IS NULL THEN
            RETURN;
        END IF;

        -- Drop the GIN index first
        EXECUTE format(
            'DROP INDEX IF EXISTS %I',
            v_index_name
        );
        
        -- Drop the search_vector column. CASCADE takes the family views
        -- that show it; the family refresh at the end of the same field
        -- statement rebuilds them (dd_refresh_family, called from
        -- apply_field_searchable_change). Without it, the first searchable
        -- change on a family table would fail on the view depending on the
        -- column. The views would take the objects built on them along
        -- before the refresh could see them, so those are checked here
        -- (90256).
        PERFORM common.dd_check_family_dependents(ARRAY[p_table_name]);
        EXECUTE format(
            'ALTER TABLE %I DROP COLUMN IF EXISTS search_vector CASCADE',
            v_rel
        );
        

        RETURN;
    END IF;
    
    -- Build the tsvector expression by concatenating all searchable fields
    -- Using coalesce to handle NULL values and setweight for ranking
    v_search_expr := (
        SELECT string_agg(
            format('setweight(to_tsvector(''simple'', coalesce(%I, '''')), ''%s'')',
                f.field_name,
                CASE 
                    WHEN common.dd_ctype_is_label(f.ctype) THEN 'A'  -- Label fields get highest weight
                    WHEN f.field_name IN ('title', 'name') THEN 'A'  -- Title/name fields
                    WHEN f.field_name LIKE '%description%' THEN 'B'  -- Description fields
                    ELSE 'C'  -- Other searchable fields
                END
            ),
            ' || '
            -- The same tie-break as v_searchable_fields above, for the same
            -- reason: the order is part of the expression and its fingerprint.
            ORDER BY f.field_order, f.field_name
        )
        FROM fields f
        WHERE f.table_name = p_table_name
          AND f.searchable = TRUE
          AND common.format_to_json_type(f.format)::text = '"string"'
          AND EXISTS (  -- Only include fields that actually exist as columns
              SELECT 1 FROM information_schema.columns c
              WHERE c.table_schema = 'public'
                AND c.table_name = v_rel
                AND c.column_name = f.field_name
          )
    );
    
    -- Everything below is one full table rewrite: ADD COLUMN ... GENERATED ...
    -- STORED has to materialize the tsvector for every existing row, so it holds
    -- ACCESS EXCLUSIVE (blocking readers, not just writers) for the whole
    -- rewrite and rebuilds every index on the table -- about 650 ms per 100k
    -- rows, linear. Skip it when the installed column was generated from exactly
    -- this expression and its index is still in place.
    --
    -- The comparison is against a fingerprint of the text we generate, not
    -- against pg_get_expr(): PostgreSQL deparses the stored expression with
    -- casts of its own ('simple'::regconfig, 'A'::"char"), so the deparsed form
    -- never matches what is built above and the guard would never fire.
    v_new_fingerprint := 'fts:' || md5(v_search_expr);

    v_index_exists := EXISTS (
        SELECT 1
        FROM pg_class i
        JOIN pg_namespace n ON n.oid = i.relnamespace
        WHERE n.nspname = 'public'
          AND i.relname = v_index_name
          AND i.relkind = 'i'
    );

    IF v_index_exists AND v_current_fingerprint IS NOT DISTINCT FROM v_new_fingerprint THEN
        RETURN;
    END IF;

    -- Drop existing search_vector column if it exists (CASCADE: see above)
    PERFORM common.dd_check_family_dependents(ARRAY[p_table_name]);
    EXECUTE format(
        'ALTER TABLE %I DROP COLUMN IF EXISTS search_vector CASCADE',
        v_rel
    );
    
    -- Create the search_vector column as GENERATED ALWAYS
    EXECUTE format(
        'ALTER TABLE %I ADD COLUMN search_vector tsvector GENERATED ALWAYS AS (%s) STORED',
        v_rel,
        v_search_expr
    );
    
    -- Drop existing GIN index if it exists
    EXECUTE format(
        'DROP INDEX IF EXISTS %I',
        v_index_name
    );
    
    -- Create GIN index on the search_vector column
    EXECUTE format(
        'CREATE INDEX %I ON %I USING GIN (search_vector)',
        v_index_name,
        v_rel
    );

    -- Stamp the fingerprint so the next call can tell whether anything changed.
    EXECUTE format(
        'COMMENT ON COLUMN %I.search_vector IS %L',
        v_rel,
        v_new_fingerprint
    );

END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.update_search_vector_column IS 
'Creates or updates the search_vector GENERATED column and GIN index for a table based on searchable fields. Works for both managed and core tables as long as the physical table exists. Rebuilding is a full table rewrite under ACCESS EXCLUSIVE (~650 ms per 100k rows) that also rebuilds every index on the table, so it is skipped when the generated expression is unchanged; the check is a fingerprint stored in the column comment.';

-- =====================================================
-- HELPER FUNCTION: Update entities.searchable flag
-- =====================================================
-- Auto-maintains the searchable flag on tables based on related fields

CREATE OR REPLACE FUNCTION common.update_table_searchable_flag(p_table_name TEXT)
RETURNS VOID AS $$
BEGIN
    -- Note: no rbac.uid() here — this function is called by triggers
    -- during migrations when there is no JWT context.

    -- IS DISTINCT FROM is not a micro-optimization: this runs on every field
    -- write, and a no-op entities UPDATE still fires its whole trigger stack.
    -- The entities based on this one inherit its fields, so their flags move
    -- with its own.
    UPDATE entities e
    SET searchable = common.dd_entity_searchable(e.table_name)
    WHERE (e.table_name = p_table_name
           OR e.table_name IN (SELECT d.table_name FROM common.dd_descendants(p_table_name) d))
      AND e.searchable IS DISTINCT FROM common.dd_entity_searchable(e.table_name);

END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.update_table_searchable_flag IS 
'Auto-maintains the searchable flag of an entity and of the entities based on it (dd_entity_searchable).';

-- =====================================================
-- HELPER FUNCTION: Apply the searchable changes of one statement
-- =====================================================
-- Shared by the three statement-level triggers below.

CREATE OR REPLACE FUNCTION common.apply_field_searchable_change(
    p_rebuild TEXT[],
    p_touched TEXT[]
)
RETURNS VOID AS $$
DECLARE
    v_table_name TEXT;
BEGIN
    -- Note: no rbac.uid() here — this function is called by triggers
    -- during migrations when there is no JWT context.

    -- One rebuild per table per statement, never one per changed field row:
    -- a rebuild is a full table rewrite under ACCESS EXCLUSIVE.
    FOREACH v_table_name IN ARRAY coalesce(p_rebuild, ARRAY[]::TEXT[]) LOOP
        PERFORM common.update_search_vector_column(v_table_name);
    END LOOP;

    FOREACH v_table_name IN ARRAY coalesce(p_touched, ARRAY[]::TEXT[]) LOOP
        PERFORM common.update_table_searchable_flag(v_table_name);
    END LOOP;

    -- The views of a family show the columns this statement added,
    -- renamed or dropped, and its search_vectors, which the rebuild above may
    -- have dropped with CASCADE. Reads and returns when no family is touched.
    PERFORM common.dd_refresh_family(p_touched);

    -- Last: the filter functions, compiled against every column this statement
    -- added, renamed or dropped (rebuild_entity_filter_functions,
    -- 0180_managed_enable.sql). The family refresh above built those of the
    -- entities below an is_a root with their views. Returns at once for an
    -- entity without filter fields.
    FOREACH v_table_name IN ARRAY coalesce(p_touched, ARRAY[]::TEXT[]) LOOP
        CONTINUE WHEN EXISTS (SELECT 1 FROM entities e
                               WHERE e.table_name = v_table_name AND e.id_type IN ('is_a', 'has_a'));
        PERFORM common.rebuild_entity_filter_functions(v_table_name);
    END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.apply_field_searchable_change IS
'Rebuilds search_vector for every table in p_rebuild, recomputes entities.searchable for every table in p_touched, rebuilds the is_a/has_a families among them and generates their filter functions. Called once per statement by the handle_field_searchable_* triggers.';

-- =====================================================
-- TRIGGER FUNCTIONS: Handle field searchable changes
-- =====================================================
-- Statement-level, one function per event, because a trigger that uses
-- transition tables may only be defined for a single event. Statement level
-- rather than row level for two reasons:
--   * a statement that changes N fields of a table rebuilds that table once
--     instead of N times, and every rebuild is a full table rewrite;
--   * AFTER STATEMENT triggers run after all AFTER ROW triggers, so the physical
--     DDL from add_field_trigger and update_field_trigger has always been
--     applied by the time the tsvector expression is built. A row-level
--     trigger would depend on trigger name ordering for that and get it right
--     only for add_field_trigger: update_field_trigger sorts after
--     handle_field_*, so an UPDATE changing both format and searchable would
--     build the expression against the pre-ALTER column.

-- The read policies of the entities whose select_rule reads one of the fields
-- a statement inserted or deleted, rebuilt through build_select_rule_policy
-- (0210_computed_validation.sql). A policy names a column when it checks a
-- term of the rule as SQL, so the set of such terms follows the columns: a
-- field inserted after its rule gets its term checked once per statement from
-- now on, and the DROP COLUMN ... CASCADE of a deleted field (delete_dd_field)
-- has dropped the SELECT, UPDATE and DELETE policies that named it, which
-- would leave the table with row-level security on and no policy to read,
-- change or delete through. Only for a rule that reads the field
-- (dd_rule_reads), since a rebuild locks the table. The assignee fields of an
-- attachable entity are left out: zz_attach_assignee_changed
-- (0450_attachables.sql) rebuilds the policies for those already. A change of
-- a field needs no rebuild: a field the rule reads cannot be renamed (90275),
-- and its type cannot change on a managed entity (90223). Runs only after
-- 0210_computed_validation.sql has defined what it calls: no migration
-- inserts or deletes a field before.
CREATE OR REPLACE FUNCTION common.dd_select_rule_fields_changed(p_fields JSONB)
RETURNS VOID AS $$
DECLARE
    v_table TEXT;
BEGIN
    FOR v_table IN
        SELECT DISTINCT f.table_name
          FROM jsonb_to_recordset(p_fields) AS f(table_name TEXT, field_name TEXT, ctype TEXT)
          JOIN entities e ON e.table_name = f.table_name
         WHERE e.select_rule <> '{}'::jsonb
           AND NOT (f.ctype = 'assignee' AND e.attachable)
           AND common.dd_rule_reads(e.select_rule, f.field_name)
         ORDER BY f.table_name
    LOOP
        PERFORM common.build_select_rule_policy(v_table);
    END LOOP;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_select_rule_fields_changed(JSONB) IS
'Rebuilds the SELECT, UPDATE and DELETE policies (build_select_rule_policy) of every entity whose select_rule reads one of the given inserted or deleted fields (an array of {table_name, field_name, ctype}), leaving out the assignee fields of an attachable entity, whose policies zz_attach_assignee_changed rebuilds. Called once per statement by handle_field_searchable_insert and handle_field_searchable_delete.';

CREATE OR REPLACE FUNCTION common.handle_field_searchable_insert()
RETURNS TRIGGER AS $$
DECLARE
    v_rebuild TEXT[];
    v_touched TEXT[];
BEGIN
    SELECT array_agg(DISTINCT table_name) FILTER (WHERE searchable),
           array_agg(DISTINCT table_name)
    INTO v_rebuild, v_touched
    FROM new_fields;

    PERFORM common.apply_field_searchable_change(v_rebuild, v_touched);
    PERFORM common.dd_rebuild_multi_references(v_touched);
    PERFORM common.dd_select_rule_fields_changed(
        (SELECT jsonb_agg(jsonb_build_object('table_name', n.table_name, 'field_name', n.field_name, 'ctype', n.ctype))
           FROM new_fields n));
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

CREATE OR REPLACE FUNCTION common.handle_field_searchable_update()
RETURNS TRIGGER AS $$
DECLARE
    v_rebuild TEXT[];
    v_touched TEXT[];
BEGIN
    -- Compare the searchable fields per table, each with its field_order,
    -- across the whole statement instead of pairing old rows with new ones:
    -- this catches one field being switched off while another is switched on,
    -- and needs no join key (fields.id is generated from table_name ||
    -- field_name, so it moves when a field is renamed). The order is part of
    -- the comparison because update_search_vector_column concatenates the
    -- fields in field_order: without it a reordered field leaves the column
    -- built in the old order, and a fresh install, whose label field is
    -- created with the entity and moved afterwards, differs from a database
    -- that rebuilt the column later. update_search_vector_column skips the
    -- rewrite when the expression comes out the same.
    SELECT array_agg(coalesce(n.table_name, o.table_name))
    INTO v_rebuild
    FROM (
        SELECT table_name,
               array_agg(field_name || ':' || coalesce(field_order::text, '') ORDER BY field_name)
                   FILTER (WHERE searchable) AS searchable_fields
        FROM new_fields
        GROUP BY table_name
    ) n
    FULL JOIN (
        SELECT table_name,
               array_agg(field_name || ':' || coalesce(field_order::text, '') ORDER BY field_name)
                   FILTER (WHERE searchable) AS searchable_fields
        FROM old_fields
        GROUP BY table_name
    ) o ON o.table_name = n.table_name
    WHERE n.searchable_fields IS DISTINCT FROM o.searchable_fields;

    SELECT array_agg(DISTINCT table_name) INTO v_touched FROM new_fields;

    PERFORM common.apply_field_searchable_change(v_rebuild, v_touched);

    -- The multi-references of the entities this statement changed, and of the
    -- entities that read through one of them as a junction. Not of an entity
    -- whose fields only moved to its new name: that is the cascade of an
    -- entity rename (rename_dd_table, 0170_dd_rename.sql, the only writer
    -- update_dd_field lets change table_name), during which the fields that
    -- point at the entity still name it by its old name, so a junction would
    -- not resolve yet. rename_dd_reference_tables rewrites those right after,
    -- and its own statement rebuilds them.
    SELECT array_agg(DISTINCT n.table_name) INTO v_touched
      FROM new_fields n
     WHERE EXISTS (SELECT 1 FROM old_fields o WHERE o.table_name = n.table_name);
    PERFORM common.dd_rebuild_multi_references(v_touched);
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

CREATE OR REPLACE FUNCTION common.handle_field_searchable_delete()
RETURNS TRIGGER AS $$
DECLARE
    v_rebuild TEXT[];
    v_touched TEXT[];
BEGIN
    SELECT array_agg(DISTINCT table_name) FILTER (WHERE searchable),
           array_agg(DISTINCT table_name)
    INTO v_rebuild, v_touched
    FROM old_fields;

    PERFORM common.apply_field_searchable_change(v_rebuild, v_touched);
    PERFORM common.dd_rebuild_multi_references(v_touched);
    PERFORM common.dd_select_rule_fields_changed(
        (SELECT jsonb_agg(jsonb_build_object('table_name', o.table_name, 'field_name', o.field_name, 'ctype', o.ctype))
           FROM old_fields o));
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.handle_field_searchable_insert IS
'Statement-level trigger function: rebuilds search_vector once per table for the fields inserted by one statement, the multi-reference objects of those tables and of the entities that read through them, and the read policies of the entities whose select_rule reads one of the fields (dd_select_rule_fields_changed).';
COMMENT ON FUNCTION common.handle_field_searchable_update IS
'Statement-level trigger function: rebuilds search_vector once per table whose set of searchable fields changed in one statement, and the multi-reference objects of the tables the statement changed and of the entities that read through them, except of a table whose fields only moved to its new name.';
COMMENT ON FUNCTION common.handle_field_searchable_delete IS
'Statement-level trigger function: rebuilds search_vector once per table for the fields deleted by one statement, the multi-reference objects of those tables and of the entities that read through them, and the read policies of the entities whose select_rule reads one of the fields (dd_select_rule_fields_changed).';

-- One trigger per event: transition tables cannot be shared across events.
CREATE OR REPLACE TRIGGER handle_field_searchable_insert_trigger
    AFTER INSERT ON fields
    REFERENCING NEW TABLE AS new_fields
    FOR EACH STATEMENT
    EXECUTE FUNCTION common.handle_field_searchable_insert();

CREATE OR REPLACE TRIGGER handle_field_searchable_update_trigger
    AFTER UPDATE ON fields
    REFERENCING OLD TABLE AS old_fields NEW TABLE AS new_fields
    FOR EACH STATEMENT
    EXECUTE FUNCTION common.handle_field_searchable_update();

CREATE OR REPLACE TRIGGER handle_field_searchable_delete_trigger
    AFTER DELETE ON fields
    REFERENCING OLD TABLE AS old_fields
    FOR EACH STATEMENT
    EXECUTE FUNCTION common.handle_field_searchable_delete();

COMMENT ON TRIGGER handle_field_searchable_insert_trigger ON fields IS
'Automatically updates search_vector column and index when searchable fields are inserted';
COMMENT ON TRIGGER handle_field_searchable_update_trigger ON fields IS
'Automatically updates search_vector column and index when field searchable status changes';
COMMENT ON TRIGGER handle_field_searchable_delete_trigger ON fields IS
'Automatically updates search_vector column and index when searchable fields are deleted';

-- =====================================================
-- LABEL TITLE: entities.label_column_label <-> fields.title
-- =====================================================
-- The label field's fields.title is the title; entities.label_column_label is
-- a copy, so a caller can give it in the insert that creates the entity.
-- Each direction writes only when the value differs, and checks that before
-- it updates: a no-op UPDATE still fires the other table's whole trigger
-- stack (on fields, the statement-level searchable triggers even when no row
-- matches), and the two triggers would call each other.

CREATE OR REPLACE FUNCTION common.dd_label_title_to_field()
RETURNS TRIGGER AS $$
BEGIN
    -- An is_a or has_a entity's label field is its root's: the root's own
    -- update writes it.
    IF NEW.id_type IN ('is_a', 'has_a') THEN
        RETURN NULL;
    END IF;
    IF EXISTS (SELECT 1 FROM fields
                WHERE table_name = NEW.table_name
                  AND field_name = NEW.label_column
                  AND title IS DISTINCT FROM NEW.label_column_label) THEN
        UPDATE fields
           SET title = NEW.label_column_label
         WHERE table_name = NEW.table_name
           AND field_name = NEW.label_column;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_label_title_to_field() IS
'AFTER UPDATE trigger on entities: writes a changed label_column_label to the title of the entity''s label field.';

CREATE OR REPLACE TRIGGER label_title_to_field_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.label_column_label IS DISTINCT FROM NEW.label_column_label)
    EXECUTE FUNCTION common.dd_label_title_to_field();

CREATE OR REPLACE FUNCTION common.dd_label_title_from_field()
RETURNS TRIGGER AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM entities
                WHERE table_name = NEW.table_name
                  AND label_column = NEW.field_name
                  AND label_column_label IS DISTINCT FROM NEW.title) THEN
        UPDATE entities
           SET label_column_label = NEW.title
         WHERE table_name = NEW.table_name
           AND label_column = NEW.field_name;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_label_title_from_field() IS
'AFTER INSERT OR UPDATE trigger on fields: copies the title of an entity''s label field into entities.label_column_label; family_label_column_trigger carries it to the is_a and has_a entities based on it.';

CREATE OR REPLACE TRIGGER label_title_from_field_trigger
    AFTER INSERT OR UPDATE OF title ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_label_title_from_field();

-- =====================================================
-- LABEL MARKER: the label ctype follows entities.label_column
-- =====================================================
-- The label column's ctype (label, or computed_label) is what gives it the
-- label's protection and search weight A, so it moves with label_column: the
-- field label_column leaves becomes an ordinary field again (computed if a rule
-- still names it) and loses that protection, and the field it names becomes
-- the label (computed_label if a rule names it; zz_derive_computed_ctype
-- derives both from the plain marker written here). Two cases write nothing:
--   * an is_a or has_a entity: its label field is its root's (90242), and the
--     root's own update moves the marker.
--   * no field carries the new name. That is how a rename of the label field
--     arrives here: validate_field_rename_and_format points label_column at
--     the new name from inside the BEFORE trigger of the row being renamed, so
--     the row still has its old name, and writing it again from here would fail
--     ("tuple to be updated was already modified by an operation triggered by
--     the current command"). The renamed row keeps its marker, and
--     zz_derive_computed_ctype re-derives it under the new name.
-- A field that carries another marker (id, audit, core, rollup) cannot become
-- the label: ctype holds one marker, and the protection that marker gives the
-- field would be lost to the label's (90270).
-- update_search_vector_column weights the label A, and runs otherwise only
-- when a searchable flag changes, so a move that involves a searchable field
-- runs it here. It rewrites the table only when the generated expression
-- changes.
CREATE OR REPLACE FUNCTION common.dd_label_marker_follow()
RETURNS TRIGGER AS $$
DECLARE
    v_new fields;
    v_old fields;
BEGIN
    IF NEW.id_type IN ('is_a', 'has_a') THEN
        RETURN NULL;
    END IF;

    SELECT * INTO v_new FROM fields
     WHERE table_name = NEW.table_name AND field_name = NEW.label_column;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    IF coalesce(v_new.ctype, '') NOT IN ('', 'computed', 'label', 'computed_label') THEN
        RAISE EXCEPTION 'label_column of ${table} cannot name ${field_name}, which is already a ${ctype} field'
            USING ERRCODE = '90270',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', v_new.field_name,
                                            'ctype', v_new.ctype)::text;
    END IF;

    SELECT * INTO v_old FROM fields
     WHERE table_name = NEW.table_name AND field_name = OLD.label_column
       AND common.dd_ctype_is_label(ctype);
    IF FOUND THEN
        UPDATE fields SET ctype = ''
         WHERE table_name = NEW.table_name AND field_name = OLD.label_column;
    END IF;
    IF NOT common.dd_ctype_is_label(v_new.ctype) THEN
        UPDATE fields SET ctype = 'label'
         WHERE table_name = NEW.table_name AND field_name = NEW.label_column;
    END IF;

    IF v_new.searchable OR coalesce(v_old.searchable, FALSE) THEN
        PERFORM common.apply_field_searchable_change(ARRAY[NEW.table_name], ARRAY[NEW.table_name]);
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_label_marker_follow() IS
'AFTER UPDATE trigger on entities: moves the label marker (ctype label or computed_label) from the field label_column leaves to the field it now names, refuses a field that carries another marker (90270), and rebuilds search_vector when either field is searchable. Writes nothing for an is_a or has_a entity or when no field carries the new name (a label field rename).';

REVOKE EXECUTE ON FUNCTION common.dd_label_marker_follow() FROM PUBLIC;

CREATE OR REPLACE TRIGGER label_marker_follow_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.label_column IS DISTINCT FROM NEW.label_column)
    EXECUTE FUNCTION common.dd_label_marker_follow();

-- =====================================================
-- TRIGGER FUNCTION: Recompute entities.searchable on direct update
-- =====================================================
-- Ensures entities.searchable always reflects the actual state of fields
-- even if someone tries to update it directly

CREATE OR REPLACE FUNCTION common.enforce_table_searchable_consistency()
RETURNS TRIGGER AS $$
DECLARE
    v_computed_searchable BOOLEAN;
BEGIN
    -- If searchable was changed, recompute it from fields and override the value
    IF OLD.searchable IS DISTINCT FROM NEW.searchable THEN
        -- Compute the correct value from fields
        v_computed_searchable := common.dd_entity_searchable(NEW.table_name);
        
        -- Override any manual change with the computed value
        NEW.searchable := v_computed_searchable;

    END IF;
    
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.enforce_table_searchable_consistency IS 
'Trigger function that ensures entities.searchable always reflects the status of related fields, preventing manual overrides.';

CREATE OR REPLACE TRIGGER enforce_table_searchable_consistency_trigger
    BEFORE UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.searchable IS DISTINCT FROM NEW.searchable)
    EXECUTE FUNCTION common.enforce_table_searchable_consistency();

COMMENT ON TRIGGER enforce_table_searchable_consistency_trigger ON entities IS
'Ensures entities.searchable is always consistent with related fields, preventing manual changes';
-- =====================================================
-- IS_CHILD FUNCTIONS AND TRIGGERS
-- =====================================================
-- Manages entities.is_child based on whether any field of the record has
-- format='parent' (dd_entity_is_child), the way searchable is maintained.

-- =====================================================
-- HELPER FUNCTION: Update entities.is_child flag
-- =====================================================

-- The entities based on this one inherit its fields, so their flag is
-- recomputed with its own.
CREATE OR REPLACE FUNCTION common.update_table_is_child_flag(p_table_name TEXT)
RETURNS VOID AS $$
BEGIN
    -- Note: no rbac.uid() here — this function is called by triggers
    -- during migrations when there is no JWT context.

    -- Gated like update_table_searchable_flag above.
    UPDATE entities e
       SET is_child = common.dd_entity_is_child(e.table_name)
     WHERE (e.table_name = p_table_name
            OR e.table_name IN (SELECT d.table_name FROM common.dd_descendants(p_table_name) d))
       AND e.is_child IS DISTINCT FROM common.dd_entity_is_child(e.table_name);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.update_table_is_child_flag IS
'Auto-maintains the is_child flag of an entity and of the entities based on it: TRUE when any field of the record has format=''parent'' (dd_entity_is_child).';

-- =====================================================
-- TRIGGER FUNCTION: Handle field parent format changes
-- =====================================================

CREATE OR REPLACE FUNCTION common.handle_field_parent_format_change()
RETURNS TRIGGER AS $$
DECLARE
    v_parent_changed BOOLEAN := FALSE;
    v_table_name_to_update TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_table_name_to_update := NEW.table_name;
        v_parent_changed := (NEW.format = 'parent');
    ELSIF TG_OP = 'UPDATE' THEN
        v_table_name_to_update := NEW.table_name;
        v_parent_changed := (OLD.format IS DISTINCT FROM NEW.format AND (OLD.format = 'parent' OR NEW.format = 'parent'));
    ELSIF TG_OP = 'DELETE' THEN
        v_table_name_to_update := OLD.table_name;
        v_parent_changed := (OLD.format = 'parent');
    END IF;

    IF v_parent_changed THEN
        PERFORM common.update_table_is_child_flag(v_table_name_to_update);
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    ELSE
        RETURN NEW;
    END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.handle_field_parent_format_change IS 
'Trigger function that updates entities.is_child when fields with format=''parent'' are created, updated, or deleted.';

CREATE OR REPLACE TRIGGER handle_field_parent_format_change_trigger
    AFTER INSERT OR UPDATE OR DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.handle_field_parent_format_change();

COMMENT ON TRIGGER handle_field_parent_format_change_trigger ON fields IS
'Automatically updates entities.is_child when field parent format status changes';

-- =====================================================
-- TRIGGER FUNCTION: Recompute entities.is_child on direct update
-- =====================================================

CREATE OR REPLACE FUNCTION common.enforce_table_is_child_consistency()
RETURNS TRIGGER AS $$
DECLARE
    v_computed_is_child BOOLEAN;
BEGIN
    IF OLD.is_child IS DISTINCT FROM NEW.is_child THEN
        -- The row's own parent fields, or those of the levels above it.
        v_computed_is_child := EXISTS (
            SELECT 1 FROM fields
            WHERE table_name = NEW.table_name
              AND format = 'parent'
        ) OR (NEW.id_refentity IS NOT NULL AND common.dd_entity_is_child(NEW.id_refentity));

        NEW.is_child := v_computed_is_child;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.enforce_table_is_child_consistency IS 
'Trigger function that ensures entities.is_child always reflects the status of related fields, preventing manual overrides.';

CREATE OR REPLACE TRIGGER enforce_table_is_child_consistency_trigger
    BEFORE UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.is_child IS DISTINCT FROM NEW.is_child)
    EXECUTE FUNCTION common.enforce_table_is_child_consistency();

COMMENT ON TRIGGER enforce_table_is_child_consistency_trigger ON entities IS
'Ensures entities.is_child is always consistent with related fields, preventing manual changes';

-- =====================================================
-- ENTITY FAMILIES: CHECKS
-- =====================================================
-- What an is_a or has_a entity may be based on, and what it inherits from its
-- base, is decided when it is created and held from then on:
--   90240  the base: an is_a entity on a managed typeid, typenumber or is_a
--          entity, a has_a entity on a managed typeid or typenumber entity,
--          neither on itself
--   90241  id_refentity never changes
--   90242  label_column, label_column_label and label_parent come from the base
--   90249  no order_column (the root's order column is no field and not in
--          the views)
--   90252  a base stays managed while entities are based on it
--   90254  a new is_a entity's prefix is carried by no row of its root
--   90288  a new is_a entity's prefix has its root's grammar, Typed Id or
--          Typed Number
-- The key column and the label column with its title are set from the base on
-- insert; the label field is the root's, which every level of a chain shares.
-- So is is_child, which a parent field on any level above sets.
CREATE OR REPLACE FUNCTION common.check_entity_family()
RETURNS TRIGGER AS $$
DECLARE
    v_derived    BOOLEAN := NEW.id_type IN ('is_a', 'has_a');
    v_base       entities%ROWTYPE;
    v_has_base   BOOLEAN := FALSE;
    v_root       TEXT;
    v_root_type  TEXT;
    v_root_label TEXT;
    v_root_title TEXT;
    v_taken      BOOLEAN;
    v_dependents TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF v_derived AND NEW.id_refentity IS NOT NULL THEN
            SELECT * INTO v_base FROM entities WHERE table_name = NEW.id_refentity;
            v_has_base := FOUND;
            -- An unknown base is left to entities_id_refentity_fkey. Itself
            -- is not: the row being inserted satisfies its own foreign key.
            IF NEW.id_refentity = NEW.table_name
               OR (v_has_base AND (NOT v_base.managed
                    OR (NEW.id_type = 'has_a' AND v_base.id_type NOT IN ('typeid', 'typenumber'))
                    OR (NEW.id_type = 'is_a' AND v_base.id_type NOT IN ('typeid', 'typenumber', 'is_a')))) THEN
                RAISE EXCEPTION 'Entity ${table} cannot be based on ${base}'
                    USING ERRCODE = '90240',
                          HINT = jsonb_build_object(
                              'table', NEW.table_name,
                              'base', NEW.id_refentity,
                              'hint', 'An is_a entity is based on a managed typeid, typenumber or is_a entity, a has_a entity on a managed typeid or typenumber entity, and no entity on itself.')::text;
            END IF;
            IF v_has_base THEN
                SELECT e.label_column, e.label_column_label, e.table_name, e.id_type
                  INTO v_root_label, v_root_title, v_root, v_root_type
                  FROM common.dd_ancestors(NEW.id_refentity) a
                  JOIN entities e ON e.table_name = a.table_name
                 WHERE a.depth = 0;
                -- The subtype's keys are minted and dispatched like its
                -- root's, so its prefix is of the root's kind. valid_type_prefix
                -- holds it to one of the two grammars but cannot read the
                -- root, and a lowercase prefix of letters only (inc) is in
                -- both, so it is matched against the root's grammar here. The
                -- two patterns are those of valid_type_prefix. The CASE is
                -- parenthesized because PL/pgSQL ends an IF condition at its
                -- first THEN.
                IF NEW.id_type = 'is_a'
                   AND NOT (CASE v_root_type
                                WHEN 'typenumber' THEN NEW.type_prefix ~ '^[A-Za-z][A-Za-z0-9]{0,9}$'
                                ELSE NEW.type_prefix ~ '^[a-z]([a-z_]{0,61}[a-z])?$'
                            END) THEN
                    RAISE EXCEPTION 'The prefix ${prefix} of ${table} is not of the kind of its root ${base}, a ${id_type} entity'
                        USING ERRCODE = '90288',
                              HINT = jsonb_build_object(
                                  'table', NEW.table_name,
                                  'base', v_root,
                                  'prefix', NEW.type_prefix,
                                  'id_type', v_root_type,
                                  'hint', 'Under a typeid root a prefix is lowercase letters and underscores (inc_req), under a typenumber root up to 10 letters and digits (INC2, inc2).')::text;
                END IF;
                -- The root dispatches a row to the subtype its id's prefix
                -- names. A prefix the root gave up is free again, but its rows
                -- keep it: a subtype taking it would be handed rows that have
                -- no part in it. One scan of the root, as the definer, so rows
                -- the caller cannot read count too.
                IF NEW.id_type = 'is_a'
                   AND pg_catalog.to_regclass(format('public.%I', v_root)) IS NOT NULL THEN
                    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I t WHERE common.type_prefix(t.%I) = $1)',
                                   v_root, v_base.id_column)
                       INTO v_taken
                      USING NEW.type_prefix;
                    IF v_taken THEN
                        RAISE EXCEPTION 'Records of ${base} already carry the prefix ${prefix}'
                            USING ERRCODE = '90254',
                                  HINT = jsonb_build_object(
                                      'table', NEW.table_name,
                                      'base', v_root,
                                      'prefix', NEW.type_prefix,
                                      'hint', 'The prefix names the type of a record. Choose a prefix no record of the family carries.')::text;
                    END IF;
                END IF;
                NEW.id_column := v_base.id_column;
                NEW.label_column := v_root_label;
                NEW.label_column_label := v_root_title;
                NEW.label_parent := '';
                -- It has no fields yet; a parent field above it makes it a
                -- child from the start.
                NEW.is_child := common.dd_entity_is_child(NEW.id_refentity);
            END IF;
        END IF;
    ELSE
        -- A rename of the base reaches this row through ON UPDATE CASCADE:
        -- the old name is gone and the new one exists. That is the one change
        -- id_refentity takes.
        IF OLD.id_refentity IS DISTINCT FROM NEW.id_refentity
           AND NOT (OLD.id_refentity IS NOT NULL AND NEW.id_refentity IS NOT NULL
                    AND NOT EXISTS (SELECT 1 FROM entities e WHERE e.table_name = OLD.id_refentity)
                    AND EXISTS (SELECT 1 FROM entities e WHERE e.table_name = NEW.id_refentity)) THEN
            RAISE EXCEPTION 'id_refentity is set when an entity is created and cannot be changed'
                USING ERRCODE = '90241',
                      HINT = jsonb_build_object('table', NEW.table_name)::text;
        END IF;

        -- Compared with the root's label column: a change of it reaches this
        -- row through family_label_column_trigger, once every level above has
        -- taken it. The chain is walked from the base, which exists under
        -- NEW.id_refentity even while this row is being renamed or follows
        -- its base's rename.
        IF v_derived THEN
            SELECT e.label_column, e.label_column_label INTO v_root_label, v_root_title
              FROM common.dd_ancestors(NEW.id_refentity) a
              JOIN entities e ON e.table_name = a.table_name
             WHERE a.depth = 0;
            IF NEW.label_column IS DISTINCT FROM v_root_label
               OR NEW.label_column_label IS DISTINCT FROM v_root_title
               OR NEW.label_parent <> '' THEN
                RAISE EXCEPTION 'label_column, label_column_label and label_parent of ${table} come from its base ${base}'
                    USING ERRCODE = '90242',
                          HINT = jsonb_build_object('table', NEW.table_name, 'base', NEW.id_refentity)::text;
            END IF;
        END IF;

        IF OLD.managed AND NOT NEW.managed THEN
            SELECT string_agg(d.table_name, ', ' ORDER BY d.table_name)
              INTO v_dependents
              FROM entities d
             WHERE d.id_refentity = NEW.table_name;
            IF v_dependents IS NOT NULL THEN
                RAISE EXCEPTION 'Entity ${table} cannot become unmanaged while ${dependents} are based on it'
                    USING ERRCODE = '90252',
                          HINT = jsonb_build_object('table', NEW.table_name, 'dependents', v_dependents)::text;
            END IF;

            -- An unmanaged entity gets no DDL, so a later change of a file
            -- field would leave <t>_blobs and e_file_blobs behind.
            SELECT string_agg(f.field_name, ', ' ORDER BY f.field_name)
              INTO v_dependents
              FROM fields f
             WHERE f.table_name = OLD.table_name AND f.format = 'file';
            IF v_dependents IS NOT NULL THEN
                RAISE EXCEPTION 'Entity ${table} cannot become unmanaged while it has the file fields ${fields}'
                    USING ERRCODE = '90296',
                          HINT = jsonb_build_object('table', NEW.table_name, 'fields', v_dependents,
                                                    'hint', 'Delete the file fields first.')::text;
            END IF;
        END IF;
    END IF;

    IF v_derived AND coalesce(NEW.order_column, '') <> '' THEN
        RAISE EXCEPTION '${feature} is not available for ${id_type} entity ${table}'
            USING ERRCODE = '90249',
                  HINT = jsonb_build_object('feature', 'order_column', 'id_type', NEW.id_type, 'table', NEW.table_name)::text;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.check_entity_family() IS
'BEFORE INSERT OR UPDATE trigger on entities: checks the base of an is_a/has_a entity (90240), keeps id_refentity write-once (90241) and label_column/label_column_label/label_parent inherited (90242), refuses an order_column on one (90249), refuses unmanaging a base with dependents (90252), refuses a new is_a entity a prefix rows of its root carry (90254) or one not of its root''s kind (90288). Sets id_column, label_column, label_column_label, label_parent and is_child from the base on insert.';

CREATE OR REPLACE TRIGGER check_entity_family_trigger
    BEFORE INSERT OR UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.check_entity_family();

-- Every level of a family carries the root's label column and its title
-- (90242 holds them there), so a change of a base's is carried to the
-- entities based on it directly, and their own update carries it one level
-- further. Without it, a changed root would leave its descendants with a
-- value 90242 refuses, and every later write to their rows - a rename, a
-- searchable change - would fail. The change is written before the rows below
-- are checked against it, because this runs after the base's row is updated.
-- A plain entity has nothing based on it, and the update writes no row.
CREATE OR REPLACE FUNCTION common.dd_family_label_column_changed()
RETURNS TRIGGER AS $$
BEGIN
    UPDATE entities
       SET label_column = NEW.label_column,
           label_column_label = NEW.label_column_label
     WHERE id_refentity = NEW.table_name
       AND (label_column IS DISTINCT FROM NEW.label_column
            OR label_column_label IS DISTINCT FROM NEW.label_column_label);
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_family_label_column_changed() IS
'AFTER UPDATE trigger on entities: carries a changed label_column or label_column_label to the is_a and has_a entities based on this one, whose own update carries it further down the family.';

CREATE OR REPLACE TRIGGER family_label_column_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.label_column IS DISTINCT FROM NEW.label_column
       OR OLD.label_column_label IS DISTINCT FROM NEW.label_column_label)
    EXECUTE FUNCTION common.dd_family_label_column_changed();

-- Two checks on the fields of a family:
--   90243  a field name is unique across the entities that share records - an
--          entity, its bases and its descendants - because every view of the
--          family shows the fields of its whole chain side by side. Siblings
--          may repeat a name; the key and audit names are each entity's own.
--   90249  a reference field of an is_a subtype cannot cascade. An RI action
--          runs inside a trigger, where the _ext write guard lets it through,
--          so a cascade would delete one part of a record and leave the rest.
--          A has_a extension may cascade: that only detaches it.
-- The name sorts before validate_field_rename_and_format_trigger, so a rename
-- that would collide is refused before the column is renamed.
CREATE OR REPLACE FUNCTION common.validate_family_field()
RETURNS TRIGGER AS $$
DECLARE
    v_entity entities%ROWTYPE;
    v_other  TEXT;
BEGIN
    SELECT * INTO v_entity FROM entities WHERE table_name = NEW.table_name;
    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF v_entity.id_type = 'is_a'
       AND common.dd_is_fk_format(NEW.format)
       AND NEW.reference_delete_mode = 'cascade' THEN
        RAISE EXCEPTION '${feature} is not available for ${id_type} entity ${table}'
            USING ERRCODE = '90249',
                  HINT = jsonb_build_object('feature', 'cascade', 'id_type', v_entity.id_type, 'table', NEW.table_name)::text;
    END IF;

    IF (TG_OP = 'INSERT' OR OLD.field_name IS DISTINCT FROM NEW.field_name)
       AND NEW.field_name NOT IN (v_entity.id_column, 'created_at', 'updated_at', 'created_by', 'updated_by')
       AND (v_entity.id_type IN ('is_a', 'has_a')
            OR EXISTS (SELECT 1 FROM entities d WHERE d.id_refentity = NEW.table_name)) THEN
        SELECT f.table_name
          INTO v_other
          FROM fields f
         WHERE f.field_name = NEW.field_name
           AND f.table_name IN (SELECT a.table_name FROM common.dd_ancestors(NEW.table_name) a
                                 WHERE a.table_name <> NEW.table_name
                                UNION ALL
                                SELECT d.table_name FROM common.dd_descendants(NEW.table_name) d)
         ORDER BY f.table_name
         LIMIT 1;
        IF v_other IS NOT NULL THEN
            RAISE EXCEPTION 'Field ${field_name} of ${table} collides with ${other}, which shares its records'
                USING ERRCODE = '90243',
                      HINT = jsonb_build_object('field_name', NEW.field_name, 'table', NEW.table_name, 'other', v_other)::text;
        END IF;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.validate_family_field() IS
'BEFORE INSERT OR UPDATE trigger on fields: refuses a field name that an ancestor or descendant of the entity already uses (90243), and a cascading reference field on an is_a entity (90249).';

CREATE OR REPLACE TRIGGER validate_family_field_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.validate_family_field();

-- =====================================================
-- ENTITY FAMILIES: VIEWS AND WRITE ROUTINES
-- =====================================================
-- Every derived entity t gets, generated from the data dictionary:
--   public.t                        the view: t_ext joined with the relation
--                                   of every base, security_invoker, so each
--                                   table's RLS applies to the reader
--   common.record_write_t           writes a record whose own type is t:
--                                   every part, every level's rules, locks
--                                   first (SECURITY INVOKER: RLS applies)
--   common.view_write_t             INSTEAD OF trigger of the view
-- and an is_a root gets common.is_a_dispatch_<root>, a BEFORE UPDATE OR
-- DELETE trigger that carries a write of a subtype record through the root
-- table down to the record's own type. All of it is static SQL, rebuilt by
-- dd_refresh_family whenever the family's fields or members change. The
-- routines live in common, which PostgREST does not expose, so none of them is
-- an RPC.
--
-- An is_a record's type is read from the prefix of its id, which never
-- changes (90245), so a write through a supertype - the root table or a
-- supertype's view - is carried down to the record's own type, whose rules and
-- permissions then apply to every part.
--
-- The depth invariant. Inside a trigger, only record_write_* and RI actions
-- write an _ext table or insert into a family root with a subtype prefix:
-- common.ext_write_guard and the root's common.typeid_assign or
-- common.typenumber_assign let exactly that through by testing
-- pg_trigger_depth(), and record_write_* checks the prefix of every id
-- it inserts. RI actions are limited to what cannot split a record: an is_a
-- subtype's reference field cannot cascade (90249), a SET NULL on an _ext
-- column runs without the derived rules (_ext has no rule trigger), and a
-- cascade or SET NULL into an is_a root reaches only the root row - a subtype
-- record's delete then fails on <t>_ext_id_fkey. A module's own trigger must
-- not write family tables, for the same reason: write through the entity's
-- view instead.

-- The data columns of an entity's record with the level that stores them, in
-- the order of dd_family_fields: every field but the key and the audit fields,
-- whose physical column exists. The builders below take their columns from it.
CREATE OR REPLACE FUNCTION common.dd_family_columns(p_table_name TEXT)
RETURNS TABLE (ord BIGINT, depth INTEGER, rel TEXT, column_name TEXT) AS $$
    SELECT f.ordinality, a.depth, common.dd_relation(e.table_name, e.id_type), f.field_name
      FROM common.dd_family_fields(p_table_name) WITH ORDINALITY AS f
      JOIN common.dd_ancestors(p_table_name) a ON a.table_name = f.table_name
      JOIN entities e ON e.table_name = f.table_name
     WHERE coalesce(f.ctype, '') NOT IN ('id', 'audit')
       AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute att
                    WHERE att.attrelid = pg_catalog.to_regclass(format('public.%I', common.dd_relation(e.table_name, e.id_type)))
                      AND att.attname = f.field_name
                      AND att.attnum > 0
                      AND NOT att.attisdropped)
     ORDER BY f.ordinality;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_family_columns(TEXT) IS
'The data columns of an entity''s record (dd_family_fields without the key and audit fields) that exist physically, with the depth and physical relation of the level that stores each. Used by the family view and write-routine generators.';

-- The view of a derived entity. Its key is t_ext's, so PostgREST sees the
-- primary key and links references to the view; created_at and created_by are
-- the entity's own level's, updated_at the latest of all levels and updated_by
-- that same level's, so the two always describe one write (on a tie the level
-- nearest the entity's own wins), and search_vector the
-- concatenation of the levels that have one - a full-text search over it
-- spans every level but cannot use the GIN indexes. The column defaults and
-- comments are copied from the physical columns, so an insert through the view
-- gets the defaults a table would, and PostgREST describes the view like one.
-- A view accepts RENAME COLUMN, SET DEFAULT, COMMENT and GRANT as well, so a
-- data dictionary change that went to the view instead of the table would be
-- overwritten here from the table without failing anywhere; the tests assert
-- those changes on t_ext.
CREATE OR REPLACE FUNCTION common.dd_build_family_view(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_entity  entities%ROWTYPE;
    v_n       INTEGER;
    v_from    TEXT := '';
    v_updated TEXT := '';
    v_upd_by  TEXT := '';
    v_search  TEXT := '';
    v_cols    TEXT;
    v_comment TEXT;
    r         RECORD;
BEGIN
    SELECT * INTO v_entity FROM entities WHERE table_name = p_table_name;
    SELECT max(a.depth) INTO v_n FROM common.dd_ancestors(p_table_name) a;

    FOR r IN
        SELECT a.depth, common.dd_relation(e.table_name, e.id_type) AS rel
          FROM common.dd_ancestors(p_table_name) a
          JOIN entities e ON e.table_name = a.table_name
         ORDER BY a.depth DESC
    LOOP
        IF r.depth = v_n THEN
            v_from := format('public.%I l%s', r.rel, r.depth);
        ELSE
            v_from := v_from || format(' JOIN public.%I l%s ON l%s.%I = l%s.%I',
                r.rel, r.depth, r.depth, v_entity.id_column, v_n, v_entity.id_column);
        END IF;
        v_updated := v_updated || CASE WHEN v_updated = '' THEN '' ELSE ', ' END
                     || format('l%s.updated_at', r.depth);
        v_upd_by := v_upd_by || format(' WHEN l%s.updated_at THEN l%s.updated_by', r.depth, r.depth);
        IF EXISTS (SELECT 1 FROM pg_catalog.pg_attribute att
                    WHERE att.attrelid = pg_catalog.to_regclass(format('public.%I', r.rel))
                      AND att.attname = 'search_vector' AND NOT att.attisdropped) THEN
            -- Root first, like the columns.
            v_search := format('l%s.search_vector', r.depth)
                        || CASE WHEN v_search = '' THEN '' ELSE ' || ' || v_search END;
        END IF;
    END LOOP;

    SELECT string_agg(format('l%s.%I, ', c.depth, c.column_name), '' ORDER BY c.ord)
      INTO v_cols
      FROM common.dd_family_columns(p_table_name) c;

    -- The audit columns in their field order: updated_at, updated_by,
    -- created_at, created_by.
    EXECUTE format(
        'CREATE VIEW public.%I WITH (security_invoker = true) AS
            SELECT l%s.%I, %sGREATEST(%s) AS updated_at,
                   CASE GREATEST(%s)%s END AS updated_by,
                   l%s.created_at, l%s.created_by%s
              FROM %s',
        p_table_name,
        v_n, v_entity.id_column,
        coalesce(v_cols, ''),
        v_updated,
        v_updated, v_upd_by,
        v_n, v_n,
        CASE WHEN v_search = '' THEN '' ELSE format(', %s AS search_vector', v_search) END,
        v_from);

    -- Defaults and comments, column by column, from the relation each column
    -- is read from: the entity's own table for the key and the audit columns.
    FOR r IN
        SELECT x.column_name, x.rel,
               pg_catalog.pg_get_expr(d.adbin, d.adrelid) AS default_expr,
               pg_catalog.col_description(att.attrelid, att.attnum) AS comment
          FROM (SELECT c.column_name, c.rel FROM common.dd_family_columns(p_table_name) c
                UNION ALL
                SELECT v_entity.id_column, common.dd_relation(p_table_name, v_entity.id_type)
                UNION ALL
                SELECT a.column_name, common.dd_relation(p_table_name, v_entity.id_type)
                  FROM unnest(ARRAY['updated_at', 'updated_by', 'created_at', 'created_by']) AS a(column_name)) x
          JOIN pg_catalog.pg_attribute att
            ON att.attrelid = pg_catalog.to_regclass(format('public.%I', x.rel))
           AND att.attname = x.column_name
           AND NOT att.attisdropped
          LEFT JOIN pg_catalog.pg_attrdef d
            ON d.adrelid = att.attrelid AND d.adnum = att.attnum AND att.attgenerated = ''
    LOOP
        IF r.default_expr IS NOT NULL THEN
            EXECUTE format('ALTER VIEW public.%I ALTER COLUMN %I SET DEFAULT %s',
                p_table_name, r.column_name, r.default_expr);
        END IF;
        IF r.comment IS NOT NULL THEN
            EXECUTE format('COMMENT ON COLUMN public.%I.%I IS %L', p_table_name, r.column_name, r.comment);
        END IF;
    END LOOP;

    v_comment := common.dd_table_comment(v_entity.plural_label, v_entity.description);
    EXECUTE format('COMMENT ON VIEW public.%I IS %L', p_table_name, v_comment);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO semantius_user', p_table_name);
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_build_family_view(TEXT) IS
'Creates the security_invoker view of an is_a/has_a entity over its <entity>_ext table and the relations of its bases, with the column defaults and comments of the physical columns, its comment and the request-role grant. Called by dd_refresh_family.';

-- The key checks dd_build_record_write emits into a write routine, built here
-- so each code keeps one message however many places check it. Both test
-- v_new, the record being written, and run only when p_when (a condition of
-- the routine, e.g. v_attach) holds:
--   dd_key_kept_sql   90236 when v_new's key differs from p_was's (a record
--                     variable of the routine: p_old, v_base)
--   dd_key_prefix_sql 90237 when v_new's key does not carry p_prefix
-- p_table is the entity the error names. The digits of a typenumber key are
-- checked by the root's a_typenumber_assign, which every root row a routine
-- inserts passes.
CREATE OR REPLACE FUNCTION common.dd_key_kept_sql(p_key TEXT, p_was TEXT, p_table TEXT, p_when TEXT DEFAULT '')
RETURNS TEXT AS $$
    SELECT format(E'\n        IF %4$sv_new.%1$I IS DISTINCT FROM %2$s.%1$I THEN'
                  || E'\n            RAISE EXCEPTION ''The key ${column} of ${table} cannot be changed'''
                  || E'\n                USING ERRCODE = ''90236'','
                  || E'\n                      HINT = jsonb_build_object(''column'', %1$L, ''table'', %3$L)::text;'
                  || E'\n        END IF;',
                  p_key, p_was, p_table, CASE WHEN p_when = '' THEN '' ELSE p_when || ' AND ' END);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_key_kept_sql(TEXT, TEXT, TEXT, TEXT) IS
'PL/pgSQL text for a generated write routine: raises 90236 when the key of v_new differs from that of the named record variable, optionally only under a condition.';

CREATE OR REPLACE FUNCTION common.dd_key_prefix_sql(p_key TEXT, p_prefix TEXT, p_table TEXT, p_when TEXT DEFAULT '')
RETURNS TEXT AS $$
    SELECT format(E'\n        IF %4$scommon.type_prefix(v_new.%1$I) IS DISTINCT FROM %2$L THEN'
                  || E'\n            RAISE EXCEPTION ''Id ${id} does not carry the prefix ${prefix} of ${table}'''
                  || E'\n                USING ERRCODE = ''90237'','
                  || E'\n                      HINT = jsonb_build_object(''id'', v_new.%1$I, ''prefix'', %2$L, ''table'', %3$L)::text;'
                  || E'\n        END IF;',
                  p_key, p_prefix, p_table, CASE WHEN p_when = '' THEN '' ELSE p_when || ' AND ' END);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_key_prefix_sql(TEXT, TEXT, TEXT, TEXT) IS
'PL/pgSQL text for a generated write routine: raises 90237 when the key of v_new does not carry the given prefix, optionally only under a condition.';

-- The expression a generated write routine mints a new key of an entity
-- with, for an is_a insert (the subtype's own key) and a has_a insert without
-- a base record (the base's): a Typed Id with the entity's prefix, or in a
-- typenumber family the next number of the entity's counter under its prefix,
-- in the root's digits. Minting in the routine rather than in the root's
-- assign trigger spares the INSERT a RETURNING, which would need the caller
-- to be able to read the row back. The prefix is quoted with %L, the digits
-- are an integer, and the counter is the sequence the entity's key column
-- owns (dd_id_sequence) when the routine is built, quoted with %L; the family
-- is rebuilt after every rename, which renames the counter too.
CREATE OR REPLACE FUNCTION common.dd_key_mint_sql(p_table_name TEXT)
RETURNS TEXT AS $$
    SELECT CASE WHEN r.id_type = 'typenumber'
                THEN format('common.typenumber_text(%L, %s, nextval(%L))', e.type_prefix, r.type_digits,
                            common.dd_id_sequence(e.table_name))
                ELSE format('common.typeid_generate_text(%L)', e.type_prefix)
           END
      FROM entities e
     CROSS JOIN LATERAL (SELECT x.id_type, x.type_digits
                           FROM common.dd_ancestors(e.table_name) a JOIN entities x ON x.table_name = a.table_name
                          WHERE a.depth = 0) r
     WHERE e.table_name = p_table_name;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_key_mint_sql(TEXT) IS
'The SQL expression that mints a new key of an entity in a generated write routine: a Typed Id with its prefix, or in a typenumber family the next number of its counter under its prefix in the root''s digits.';

-- The write routine of a derived entity t: common.record_write_t(op, old,
-- new, from_root) writes one record whose own type is t, and every entry point
-- - t's view, the view of a supertype, the root table - calls it for such a
-- record. It returns the stored record, read back through the view, or the
-- input record when the caller cannot read it; NULL when the record is
-- skipped.
--
--   insert  is_a: the id is minted with t's prefix (and in a typenumber
--           family t's counter, dd_key_mint_sql), or a supplied one must
--           carry it (90237); the root row, then each _ext level top-down. An
--           id that exists fails with 23505: the type is fixed at creation.
--           has_a: no id, or one no visible base row has, inserts the base row
--           too, with an id minted here with the base's prefix (a supplied one
--           must carry it, 90237 - the root's assign trigger would accept a
--           subtype prefix from here and create a subtype root row without its
--           parts). The rules run after the id is settled, so they
--           see it, and a computed field may write it; the key they leave is
--           checked again, since the root's assign trigger would accept a
--           subtype prefix from a rule just as from a caller: a changed key of
--           an attaching record raises 90236, a key without the base's prefix
--           90237. is_a checks the prefix after the rules only. The id of a
--           visible base row attaches: only t_ext is inserted, and a base
--           value that differs from the stored one raises 90246, unless it is
--           the column default an insert through the view fills in.
--   update  first holds the root's gated state columns while the record has
--           an unacted blocking consultation (common.raci_held_state,
--           0370_raci.sql): the derived rules run here, before the write
--           reaches the root table and its gate triggers, and must see the
--           state that will be stored. Those triggers still run on the root
--           row and hold a state a rule wrote.
--           It writes the levels from the highest one whose columns changed down
--           to t, and always t; the levels above are untouched. The rules of
--           the derived levels at and below the change run, inherited first,
--           and since a computed field may set any column, the changed levels
--           are decided after them; a level that only a computed field changed
--           is written too, and its rules run in a second pass. A changed key
--           raises 90236. Each column is written only when it changed, so a
--           concurrent change to another column is kept.
--           has_a: a change of the base's columns on a record whose id names
--           an is_a subtype of the base is a change of that subtype record,
--           so it goes to the subtype's write routine, which runs the rules
--           and takes the locks of every level of the record; the extension
--           then writes only its own part. A record the caller cannot write
--           whole, or read through the subtype's view, is skipped. Written
--           here instead, the base row would change at trigger depth 2, where
--           the root's dispatch does not act, and every is_a level's rules and
--           edit permissions would be passed by. The extension's part is
--           locked before the subtype's levels, out of top-down order; every
--           writer that changes the base columns locks the base row first,
--           and that orders them.
--   delete  is_a: every derived level's delete rules, bottom-up, then every
--           part bottom-up and the root row. has_a: t's rules, then t_ext only
--           (detach); the base record stays.
--
-- Permissions without half-writes: before anything is written, every level
-- that will be written is locked top-down with SELECT ... FOR UPDATE, which
-- applies the UPDATE policy, whose predicate equals the DELETE policy's. A
-- level that cannot be locked makes the routine return NULL, and the record is
-- skipped like any row RLS filters. Locking top-down rules out deadlocks among
-- writers of one record. A refused INSERT raises 42501 through the tables'
-- INSERT policies.
--
-- from_root is set by the root's dispatch trigger: the root row is then
-- already locked and is written by the outer statement, so the routine leaves
-- it alone and returns the record, whose root columns the trigger copies into
-- NEW. The root's own rules stay the root table's trigger and run after the
-- derived rules, on the final root row.
CREATE OR REPLACE FUNCTION common.dd_build_record_write(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_entity      entities%ROWTYPE;
    v_base        entities%ROWTYPE;
    v_root        entities%ROWTYPE;
    v_k           TEXT;
    v_n           INTEGER;
    v_is_a        BOOLEAN;
    v_type        TEXT := format('public.%I', p_table_name);
    v_fn          TEXT := 'record_write_' || p_table_name;
    v_top_expr    TEXT := '';
    v_rules_ins   TEXT := '';
    v_rules_upd1  TEXT := '';
    v_rules_upd2  TEXT := '';
    v_rules_del   TEXT := '';
    v_any_rules   BOOLEAN := FALSE;
    v_ins         TEXT := '';
    v_lock        TEXT := '';
    v_upd         TEXT := '';
    v_dlock       TEXT := '';
    v_del         TEXT := '';
    v_attach_in   TEXT := '';
    v_attach_out  TEXT := '';
    v_root_cols   TEXT[] := ARRAY[]::TEXT[];
    v_route_decls TEXT := '';
    v_route_whens TEXT := '';
    v_route       TEXT := '';
    v_si          INTEGER := 0;
    v_cols        TEXT[];
    v_cond        TEXT;
    v_stmt        TEXT;
    v_insert      TEXT;
    v_update      TEXT;
    v_body        TEXT;
    r             RECORD;
    c             RECORD;
BEGIN
    SELECT * INTO v_entity FROM entities WHERE table_name = p_table_name;
    SELECT * INTO v_base FROM entities WHERE table_name = v_entity.id_refentity;
    SELECT e.* INTO v_root
      FROM common.dd_ancestors(p_table_name) a JOIN entities e ON e.table_name = a.table_name
     WHERE a.depth = 0;
    v_k := v_entity.id_column;
    v_is_a := v_entity.id_type = 'is_a';
    SELECT max(a.depth) INTO v_n FROM common.dd_ancestors(p_table_name) a;

    FOR r IN
        SELECT a.depth, e.table_name, common.dd_relation(e.table_name, e.id_type) AS rel,
               to_regprocedure(format('common.%I(text, jsonb, jsonb)', 'record_rules_' || e.table_name)) IS NOT NULL
                   AS has_rules
          FROM common.dd_ancestors(p_table_name) a
          JOIN entities e ON e.table_name = a.table_name
         ORDER BY a.depth
    LOOP
        SELECT coalesce(array_agg(fc.column_name ORDER BY fc.ord), ARRAY[]::TEXT[])
          INTO v_cols
          FROM common.dd_family_columns(p_table_name) fc
         WHERE fc.depth = r.depth;
        IF r.depth = 0 THEN
            v_root_cols := v_cols;
        END IF;

        -- The highest level whose columns differ between v_new and p_old.
        IF cardinality(v_cols) > 0 THEN
            v_top_expr := v_top_expr || format(' WHEN ROW(%s) IS DISTINCT FROM ROW(%s) THEN %s',
                (SELECT string_agg(format('v_new.%I', x), ', ') FROM unnest(v_cols) x),
                (SELECT string_agg(format('p_old.%I', x), ', ') FROM unnest(v_cols) x),
                r.depth);
        END IF;

        -- The rules of the derived levels (the root's are its table's trigger).
        IF r.depth > 0 AND r.has_rules THEN
            v_any_rules := TRUE;
            v_rules_ins := v_rules_ins || format(E'\n        v_data := common.%I(''insert'', NULL, v_data);',
                'record_rules_' || r.table_name);
            v_rules_upd1 := v_rules_upd1 || format(
                E'\n            IF v_top <= %s THEN\n                v_data := common.%I(''update'', v_old, v_data);\n            END IF;',
                r.depth, 'record_rules_' || r.table_name);
            v_rules_upd2 := v_rules_upd2 || format(
                E'\n                IF v_top2 <= %s AND %s < v_top THEN\n                    v_data := common.%I(''update'', v_old, v_data);\n                END IF;',
                r.depth, r.depth, 'record_rules_' || r.table_name);
            v_rules_del := format(E'\n        PERFORM common.%I(''delete'', v_old, v_old);', 'record_rules_' || r.table_name)
                           || v_rules_del;
        END IF;

        -- The statements on this level's relation.
        -- Every level gets the audit values of the record; its a_stamp_audit
        -- records the caller in each, so only a BYPASSRLS session's own values
        -- survive, as on a table.
        v_insert := format('INSERT INTO public.%I (%I%s, updated_at, updated_by, created_at, created_by) VALUES (v_new.%I%s, v_new.updated_at, v_new.updated_by, v_new.created_at, v_new.created_by)',
            r.rel, v_k,
            (SELECT coalesce(string_agg(format(', %I', x), ''), '') FROM unnest(v_cols) x),
            v_k,
            (SELECT coalesce(string_agg(format(', v_new.%I', x), ''), '') FROM unnest(v_cols) x));
        v_update := format('UPDATE public.%I AS t SET %s WHERE t.%I = p_old.%I',
            r.rel,
            CASE WHEN cardinality(v_cols) = 0 THEN 'updated_at = t.updated_at'
                 ELSE (SELECT string_agg(format('%1$I = CASE WHEN v_new.%1$I IS DISTINCT FROM p_old.%1$I THEN v_new.%1$I ELSE t.%1$I END', x), ', ')
                         FROM unnest(v_cols) x)
            END,
            v_k, v_k);
        v_stmt := format(E'PERFORM 1 FROM public.%I AS t WHERE t.%I = p_old.%I FOR UPDATE;\n%%sIF NOT FOUND THEN\n%%s    RETURN NULL;\n%%sEND IF;',
            r.rel, v_k, v_k);

        v_cond := CASE WHEN r.depth = 0 THEN 'v_top <= 0 AND NOT p_from_root'
                       WHEN r.depth < v_n THEN format('v_top <= %s', r.depth)
                  END;

        IF r.depth = 0 AND NOT v_is_a THEN
            -- has_a: the base row is inserted when no base record is attached.
            v_ins := v_ins || format(E'\n        IF NOT v_attach THEN\n            %s;\n        END IF;', v_insert);
        ELSE
            v_ins := v_ins || format(E'\n        %s;', v_insert);
        END IF;
        IF v_cond IS NULL THEN
            v_lock := v_lock || E'\n        ' || format(v_stmt, '        ', '        ', '        ');
            v_upd := v_upd || format(E'\n        %s;', v_update);
        ELSE
            v_lock := v_lock || format(E'\n        IF %s THEN\n            %s\n        END IF;',
                v_cond, format(v_stmt, '            ', '            ', '            '));
            -- has_a: a base row the subtype's write routine wrote is not
            -- written again.
            v_upd := v_upd || format(E'\n        IF %s THEN\n            %s;\n        END IF;',
                v_cond || CASE WHEN r.depth = 0 AND NOT v_is_a THEN ' AND NOT v_routed' ELSE '' END,
                v_update);
        END IF;

        IF v_is_a OR r.depth = v_n THEN
            IF r.depth = 0 THEN
                v_dlock := v_dlock || format(E'\n        IF NOT p_from_root THEN\n            %s\n        END IF;',
                    format(v_stmt, '            ', '            ', '            '));
                v_del := format(E'\n        IF NOT p_from_root THEN\n            DELETE FROM public.%I AS t WHERE t.%I = p_old.%I;\n        END IF;',
                    r.rel, v_k, v_k) || v_del;
            ELSE
                v_dlock := v_dlock || E'\n        ' || format(v_stmt, '        ', '        ', '        ');
                v_del := format(E'\n        DELETE FROM public.%I AS t WHERE t.%I = p_old.%I;', r.rel, v_k, v_k) || v_del;
            END IF;
        END IF;

        -- has_a: what an attach may and may not bring for the base's columns.
        IF r.depth = 0 AND NOT v_is_a THEN
            FOR c IN
                SELECT x AS column_name,
                       pg_catalog.pg_get_expr(d.adbin, d.adrelid) AS default_expr,
                       EXISTS (SELECT 1 FROM pg_catalog.pg_depend dep
                                 JOIN pg_catalog.pg_proc p ON p.oid = dep.refobjid
                                WHERE dep.classid = 'pg_catalog.pg_attrdef'::regclass
                                  AND dep.objid = d.oid
                                  AND dep.refclassid = 'pg_catalog.pg_proc'::regclass
                                  AND p.provolatile = 'v') AS volatile_default
                  FROM unnest(v_cols) WITH ORDINALITY AS u(x, n)
                  JOIN pg_catalog.pg_attribute att
                    ON att.attrelid = pg_catalog.to_regclass(format('public.%I', r.rel))
                   AND att.attname = u.x
                  LEFT JOIN pg_catalog.pg_attrdef d
                    ON d.adrelid = att.attrelid AND d.adnum = att.attnum
                 ORDER BY u.n
            LOOP
                -- A column the insert did not name holds the view's default,
                -- copied from this column, and is not a value the caller
                -- brought. A volatile default cannot be recognized that way,
                -- so such a column's value is always taken from the base.
                v_attach_in := v_attach_in || format(
                    E'\n            IF v_new.%1$I IS DISTINCT FROM v_base.%1$I THEN%2$s\n                v_new.%1$I := v_base.%1$I;\n            END IF;',
                    c.column_name,
                    CASE WHEN c.volatile_default THEN ''
                         ELSE format(E'\n                IF v_new.%1$I IS DISTINCT FROM (%2$s) THEN\n                    RAISE EXCEPTION %3$L\n                        USING ERRCODE = ''90246'',\n                              HINT = jsonb_build_object(''table'', %4$L, ''base'', %5$L, ''id'', v_new.%6$I, ''field'', %1$L)::text;\n                END IF;',
                                     c.column_name, coalesce(c.default_expr, 'NULL'),
                                     'Attaching ${table} to ${base} record ${id}: ${field} differs from the stored value; change it through ${base}',
                                     p_table_name, v_base.table_name, v_k)
                    END);
                v_attach_out := v_attach_out || format(
                    E'\n            IF v_new.%1$I IS DISTINCT FROM v_base.%1$I THEN\n                RAISE EXCEPTION %2$L\n                    USING ERRCODE = ''90246'',\n                          HINT = jsonb_build_object(''table'', %3$L, ''base'', %4$L, ''id'', v_new.%5$I, ''field'', %1$L)::text;\n            END IF;',
                    c.column_name,
                    'Attaching ${table} to ${base} record ${id}: ${field} differs from the stored value; change it through ${base}',
                    p_table_name, v_base.table_name, v_k);
            END LOOP;
        END IF;
    END LOOP;

    -- has_a: a base change of a subtype record goes to the subtype's write
    -- routine, chosen by the id's prefix like the root's dispatch does. The
    -- record is read through the subtype's view as the caller; the base
    -- columns stored come back from the routine, whose computed fields may
    -- have set them.
    IF NOT v_is_a AND cardinality(v_root_cols) > 0 THEN
        FOR r IN
            SELECT e.table_name, e.type_prefix
              FROM common.dd_descendants(v_root.table_name) d
              JOIN entities e ON e.table_name = d.table_name
             WHERE e.id_type = 'is_a'
               AND pg_catalog.to_regclass(format('public.%I', e.table_name)) IS NOT NULL
             ORDER BY d.depth, e.table_name
        LOOP
            v_si := v_si + 1;
            v_route_decls := v_route_decls || format(E'\n    v_sub_old_%1$s public.%2$I;\n    v_sub_new_%1$s public.%2$I;',
                v_si, r.table_name);
            v_route_whens := v_route_whens || format($RT$
                WHEN %1$L THEN
                    SELECT * INTO v_sub_old_%2$s FROM public.%3$I AS t WHERE t.%4$I = p_old.%4$I;
                    IF NOT FOUND THEN
                        IF common.is_a_part_missing(%3$L, p_old.%4$I) THEN
                            RAISE EXCEPTION 'Record ${id} of ${table} has no part in ${subtype}, the type its id names'
                                USING ERRCODE = '90255',
                                      HINT = jsonb_build_object('id', p_old.%4$I, 'table', %5$L, 'subtype', %3$L)::text;
                        END IF;
                        RETURN NULL;
                    END IF;
                    v_sub_new_%2$s := v_sub_old_%2$s;%6$s
                    v_sub_new_%2$s := common.%7$I('update', v_sub_old_%2$s, v_sub_new_%2$s, false);
                    IF v_sub_new_%2$s IS NULL THEN
                        RETURN NULL;
                    END IF;%8$s
                    v_routed := true;$RT$,
                r.type_prefix, v_si, r.table_name, v_k, p_table_name,
                (SELECT string_agg(format(E'\n                    v_sub_new_%s.%I := v_new.%I;', v_si, x, x), '')
                   FROM unnest(v_root_cols) x),
                'record_write_' || r.table_name,
                (SELECT string_agg(format(E'\n                    v_new.%I := v_sub_new_%s.%I;', x, v_si, x), '')
                   FROM unnest(v_root_cols) x));
        END LOOP;
        IF v_route_whens <> '' THEN
            v_route := format(E'\n        -- A base change of a subtype record is written by the subtype.'
                              '\n        IF v_top <= 0 THEN'
                              '\n            CASE common.type_prefix(p_old.%1$I)%2$s'
                              '\n                ELSE'
                              '\n                    NULL;'
                              '\n            END CASE;'
                              '\n        END IF;',
                              v_k, v_route_whens);
        END IF;
    END IF;

    v_top_expr := CASE WHEN v_top_expr = '' THEN v_n::text
                       ELSE format('CASE%s ELSE %s END', v_top_expr, v_n) END;

    v_body := format($BODY$
#variable_conflict use_variable
DECLARE
    v_new    %2$s := p_new;
    v_res    %2$s;
    v_old    jsonb := to_jsonb(p_old);
    v_data   jsonb;
    v_top    integer;
    v_top2   integer;
    v_base   public.%3$I;
    v_attach boolean := false;
    v_routed boolean := false;
    v_held   jsonb;
    v_caller bigint;%14$s
BEGIN
    IF p_op = 'insert' THEN
        -- The audit values the database records, before the rules, which read
        -- them as they do on a table (a_stamp_audit, 0010_core.sql).
        v_caller := rbac.user_id_or_null();
        v_new.created_by := common.audit_value(v_new.created_by, v_caller);
        v_new.updated_by := common.audit_value(v_new.updated_by, v_caller);
%4$s
    ELSIF p_op = 'update' THEN%16$s
        v_caller := rbac.user_id_or_null();
        v_new.created_at := common.audit_value(v_new.created_at, p_old.created_at);
        v_new.created_by := common.audit_value(v_new.created_by, p_old.created_by);
        v_new.updated_by := common.audit_value(
            CASE WHEN v_new.updated_by IS DISTINCT FROM p_old.updated_by THEN v_new.updated_by END,
            v_caller);
        -- The root's gates hold its state columns before the rules run, as
        -- its a_raci_gate_on_ trigger does for a write to the root table.
        v_held := common.raci_held_state(%3$L, to_jsonb(v_new), v_old);
        IF v_held <> '{}'::jsonb THEN
            v_new := jsonb_populate_record(v_new, v_held);
        END IF;
        v_top := %7$s;%8$s
        -- Lock every level that will be written, top-down, before writing any.%9$s%15$s
%10$s
    ELSE
        -- Lock every part top-down before the rules run, so the rules of a
        -- record the caller may not delete are never evaluated.%11$s%12$s%13$s
        RETURN p_old;
    END IF;
    IF p_from_root THEN
        RETURN v_new;
    END IF;
    SELECT * INTO v_res FROM %2$s AS t WHERE t.%5$I = v_new.%5$I;
    IF NOT FOUND THEN
        RETURN v_new;
    END IF;
    RETURN v_res;
END;
$BODY$,
        v_fn,
        v_type,
        v_root.table_name,
        -- 4: insert
        CASE WHEN v_is_a THEN
            format(E'        IF v_new.%1$I IS NULL THEN\n            v_new.%1$I := %2$s;\n        END IF;', v_k, common.dd_key_mint_sql(p_table_name))
            || CASE WHEN v_any_rules THEN E'\n        v_data := to_jsonb(v_new);' || v_rules_ins || E'\n        v_new := jsonb_populate_record(v_new, v_data);' ELSE '' END
            || common.dd_key_prefix_sql(v_k, v_entity.type_prefix, p_table_name)
            || v_ins
        ELSE
            format(E'        IF v_new.%1$I IS NOT NULL THEN\n            SELECT * INTO v_base FROM public.%2$I AS t WHERE t.%1$I = v_new.%1$I;\n            v_attach := FOUND;\n        END IF;\n        IF v_attach THEN%3$s\n        ELSIF v_new.%1$I IS NULL THEN\n            v_new.%1$I := %4$s;\n        END IF;',
                   v_k, v_base.table_name, v_attach_in, common.dd_key_mint_sql(v_base.table_name))
            -- A supplied id that names no visible base record, checked before
            -- the rules and again after them: the rules may write the key.
            || common.dd_key_prefix_sql(v_k, v_base.type_prefix, v_base.table_name, 'NOT v_attach')
            || CASE WHEN v_any_rules THEN E'\n        v_data := to_jsonb(v_new);' || v_rules_ins || E'\n        v_new := jsonb_populate_record(v_new, v_data);'
                         || common.dd_key_kept_sql(v_k, 'v_base', p_table_name, 'v_attach')
                         || common.dd_key_prefix_sql(v_k, v_base.type_prefix, v_base.table_name, 'NOT v_attach')
                         || CASE WHEN v_attach_out = '' THEN '' ELSE E'\n        IF v_attach THEN' || v_attach_out || E'\n        END IF;' END
                    ELSE '' END
            || v_ins
        END,
        v_k,
        p_table_name,
        v_top_expr,
        -- 8: the rules of an update
        CASE WHEN v_any_rules THEN
            E'\n        -- The rules of the derived levels at and below the change, inherited first.'
            || E'\n        v_data := to_jsonb(v_new);' || v_rules_upd1
            || E'\n        v_new := jsonb_populate_record(v_new, v_data);'
            || format(E'\n        v_top2 := LEAST(v_top, %s);', v_top_expr)
            || E'\n        -- A computed field wrote into a level above the change: that level is'
            || E'\n        -- written as well, so its rules run too.'
            || E'\n        IF v_top2 < v_top THEN'
            || E'\n            v_data := to_jsonb(v_new);' || v_rules_upd2
            || E'\n            v_new := jsonb_populate_record(v_new, v_data);'
            || format(E'\n            v_top := LEAST(v_top2, %s);', v_top_expr)
            || E'\n        END IF;'
            || common.dd_key_kept_sql(v_k, 'p_old', p_table_name)
        ELSE '' END,
        v_lock,
        v_upd,
        v_dlock,
        v_rules_del,
        v_del,
        v_route_decls,
        v_route,
        -- 16: the key of a stored record never changes
        common.dd_key_kept_sql(v_k, 'p_old', p_table_name));

    -- The body holds the default expressions of the base's columns, which are
    -- text an administrator chose, so its dollar tag is derived from the body
    -- (dd_dollar_quote): a default that spells out a fixed tag would end the
    -- body there.
    EXECUTE format($FUNC$
CREATE OR REPLACE FUNCTION common.%1$I(p_op text, p_old %2$s, p_new %2$s, p_from_root boolean)
RETURNS %2$s
LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_catalog, pg_temp SET timezone = 'UTC' SET intervalstyle = 'iso_8601'
AS %3$s;
$FUNC$, v_fn, v_type, common.dd_generated_body('dd_refresh_family', v_body));
    EXECUTE format('REVOKE EXECUTE ON FUNCTION common.%I(text, %s, %s, boolean) FROM PUBLIC', v_fn, v_type, v_type);
    EXECUTE format('GRANT EXECUTE ON FUNCTION common.%I(text, %s, %s, boolean) TO semantius_user', v_fn, v_type, v_type);
    EXECUTE format('COMMENT ON FUNCTION common.%I(text, %s, %s, boolean) IS %L', v_fn, v_type, v_type,
        format('Writes (insert/update/delete) one record whose own type is "%s": every part of it, the rules of every derived level, locking every written level first. Returns the stored record, or NULL when the caller may not write a part.', p_table_name));
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_build_record_write(TEXT) IS
'Generates common.record_write_<entity>, the one routine that writes a record of an is_a/has_a entity. Called by dd_refresh_family.';

-- The CASE that carries a write through entity p_table_name - a supertype's
-- view, or the root table - down to the record's own type: for each is_a
-- descendant, load the full record through the descendant's view (as the
-- caller, so a part the caller cannot read skips the record), overlay the
-- columns the write names, and call the descendant's write routine. The view
-- trigger and the root's dispatch trigger both use it and differ only in
-- from_root and in what they return, so one builder serves both.
CREATE OR REPLACE FUNCTION common.dd_dispatch_case(
    p_table_name TEXT,
    p_from_root BOOLEAN,
    OUT decls TEXT,
    OUT branches TEXT
) AS $$
DECLARE
    v_k    TEXT := (SELECT e.id_column FROM entities e WHERE e.table_name = p_table_name);
    v_cols TEXT[];
    v_i    INTEGER := 0;
    r      RECORD;
BEGIN
    decls := '';
    branches := '';
    SELECT coalesce(array_agg(c.column_name ORDER BY c.ord), ARRAY[]::TEXT[])
      INTO v_cols
      FROM common.dd_family_columns(p_table_name) c;

    FOR r IN
        SELECT s.table_name, s.type_prefix
          FROM common.dd_is_a_subtypes(p_table_name) s
         WHERE pg_catalog.to_regclass(format('public.%I', s.table_name)) IS NOT NULL
         ORDER BY s.depth, s.table_name
    LOOP
        v_i := v_i + 1;
        decls := decls || format(E'\n    v_old_%1$s public.%2$I;\n    v_new_%1$s public.%2$I;\n    v_res_%1$s public.%2$I;',
            v_i, r.table_name);
        -- Not found is a part the caller may not read, and the record is
        -- skipped like a row RLS hides; or a part that is missing, and the
        -- write is refused rather than reported as done.
        branches := branches || format($BR$
        WHEN %1$L THEN
            SELECT * INTO v_old_%2$s FROM public.%3$I AS t WHERE t.%4$I = OLD.%4$I;
            IF NOT FOUND THEN
                IF common.is_a_part_missing(%3$L, OLD.%4$I) THEN
                    RAISE EXCEPTION 'Record ${id} of ${table} has no part in ${subtype}, the type its id names'
                        USING ERRCODE = '90255',
                              HINT = jsonb_build_object('id', OLD.%4$I, 'table', %9$L, 'subtype', %3$L)::text;
                END IF;
                RETURN NULL;
            END IF;
            IF TG_OP = 'UPDATE' THEN
                v_new_%2$s := v_old_%2$s;
                v_new_%2$s.%4$I := NEW.%4$I;%5$s
                v_res_%2$s := common.%6$I('update', v_old_%2$s, v_new_%2$s, %7$s);
            ELSE
                v_res_%2$s := common.%6$I('delete', v_old_%2$s, v_old_%2$s, %7$s);
            END IF;
            IF v_res_%2$s IS NULL THEN
                RETURN NULL;
            END IF;%8$s$BR$,
            r.type_prefix, v_i, r.table_name, v_k,
            (SELECT coalesce(string_agg(format(E'\n                v_new_%s.%I := NEW.%I;', v_i, x, x), ''), '')
               FROM unnest(v_cols) x),
            'record_write_' || r.table_name,
            CASE WHEN p_from_root THEN 'true' ELSE 'false' END,
            CASE WHEN p_from_root
                 THEN format(E'\n            IF TG_OP = ''UPDATE'' THEN%s\n            END IF;',
                        (SELECT coalesce(string_agg(format(E'\n                NEW.%I := v_res_%s.%I;', x, v_i, x), ''), '')
                           FROM unnest(v_cols) x))
                 ELSE '' END,
            p_table_name);
    END LOOP;
END;
$$ LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_dispatch_case(TEXT, BOOLEAN) IS
'The declarations and CASE branches that carry an UPDATE or DELETE through an entity down to the write routine of each is_a descendant, chosen by the prefix of the record''s id; a record the caller cannot read through the descendant''s view is skipped, one missing a part raises 90255. Shared by the view triggers and the root''s dispatch trigger.';

-- The INSTEAD OF trigger of a derived entity's view. An insert creates a
-- record of this entity. An update or delete of a record whose own type is a
-- descendant goes to the descendant's write routine, so PATCH /emails on a
-- classified email runs the classified_emails rules; the row returned is the
-- record as this view shows it.
CREATE OR REPLACE FUNCTION common.dd_build_view_write(p_table_name TEXT)
RETURNS VOID AS $$
DECLARE
    v_k    TEXT := (SELECT e.id_column FROM entities e WHERE e.table_name = p_table_name);
    v_fn   TEXT := 'view_write_' || p_table_name;
    v_case RECORD;
    v_own  TEXT;
BEGIN
    v_case := common.dd_dispatch_case(p_table_name, FALSE);
    v_own := format($OWN$
    v_res := common.%1$I(lower(TG_OP), OLD, CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END, false);
    IF v_res IS NULL THEN
        RETURN NULL;
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN v_res;$OWN$, 'record_write_' || p_table_name);

    -- The dollar tag is derived from the body (dd_dollar_quote), as for every
    -- generated function, so nothing spliced into the body can end it.
    EXECUTE format($FUNC$
CREATE OR REPLACE FUNCTION common.%I()
RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_catalog, pg_temp
AS %s;
$FUNC$, v_fn, common.dd_generated_body('dd_refresh_family', format($BODY$
#variable_conflict use_variable
DECLARE
    v_res public.%2$I;%3$s
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_res := common.%4$I('insert', NULL, NEW, false);
        RETURN v_res;
    END IF;%5$s
END;
$BODY$,
        v_fn, p_table_name, v_case.decls, 'record_write_' || p_table_name,
        CASE WHEN v_case.branches = '' THEN v_own
             ELSE format($CASE$
    CASE common.type_prefix(OLD.%1$I)%2$s
        ELSE%3$s
    END CASE;
    -- A descendant's record, returned as this view shows it.
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    SELECT * INTO v_res FROM public.%4$I AS t WHERE t.%1$I = NEW.%1$I;
    IF NOT FOUND THEN
        RETURN NEW;
    END IF;
    RETURN v_res;$CASE$,
                    v_k, v_case.branches, replace(v_own, E'\n    ', E'\n            '), p_table_name)
        END)));

    EXECUTE format('REVOKE EXECUTE ON FUNCTION common.%I() FROM PUBLIC', v_fn);
    EXECUTE format('COMMENT ON FUNCTION common.%I() IS %L', v_fn,
        format('INSTEAD OF INSERT OR UPDATE OR DELETE trigger of the view "%s": writes through common.record_write_<type> of the record''s own type.', p_table_name));
    EXECUTE format(
        'CREATE OR REPLACE TRIGGER view_write INSTEAD OF INSERT OR UPDATE OR DELETE ON public.%I
            FOR EACH ROW EXECUTE FUNCTION common.%I()',
        p_table_name, v_fn);
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_build_view_write(TEXT) IS
'Generates the INSTEAD OF trigger common.view_write_<entity> of an is_a/has_a entity''s view and installs it. Called by dd_refresh_family.';

-- The dispatch trigger of an is_a root: a direct UPDATE or DELETE of the root
-- table that reaches a subtype record is carried down to the record's own
-- type, so PATCH /activities on a classified email runs the rules of emails and
-- classified_emails and DELETE /activities deletes every part. It acts only at
-- pg_trigger_depth() = 1, a direct write: at a deeper level the write comes
-- from a write routine, which has done that already, or from an RI action,
-- which reaches only the root row (the depth invariant above). A plain root
-- row costs one CASE. A row whose id names a subtype that has no part for it
-- is refused (90255) rather than skipped, which would report a write that
-- never happened. The name sorts before compute_validate_trigger, so the
-- root's own rules run after the derived ones, on the final root row.
CREATE OR REPLACE FUNCTION common.dd_build_is_a_dispatch(p_root TEXT)
RETURNS VOID AS $$
DECLARE
    v_k    TEXT := (SELECT e.id_column FROM entities e WHERE e.table_name = p_root);
    v_fn   TEXT := 'is_a_dispatch_' || p_root;
    v_case RECORD;
BEGIN
    v_case := common.dd_dispatch_case(p_root, TRUE);
    IF v_case.branches = '' THEN
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', v_fn);
        RETURN;
    END IF;

    -- The dollar tag is derived from the body (dd_dollar_quote), as for every
    -- generated function, so nothing spliced into the body can end it.
    EXECUTE format($FUNC$
CREATE OR REPLACE FUNCTION common.%I()
RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_catalog, pg_temp
AS %s;
$FUNC$, v_fn, common.dd_generated_body('dd_refresh_family', format($BODY$
#variable_conflict use_variable
DECLARE%2$s
BEGIN
    -- Direct writes only: a deeper one comes from a write routine or an RI
    -- action (the depth invariant in 0160_dd_functions.sql).
    IF pg_trigger_depth() = 1 THEN
        CASE common.type_prefix(OLD.%3$I)%4$s
            ELSE
                NULL;
        END CASE;
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$BODY$,
        v_fn, v_case.decls, v_k, replace(v_case.branches, E'\n', E'\n    '))));

    EXECUTE format('REVOKE EXECUTE ON FUNCTION common.%I() FROM PUBLIC', v_fn);
    EXECUTE format('COMMENT ON FUNCTION common.%I() IS %L', v_fn,
        format('BEFORE UPDATE OR DELETE trigger of the is_a root "%s": carries a direct write of a subtype record down to the write routine of its own type.', p_root));
    EXECUTE format(
        'CREATE OR REPLACE TRIGGER a_is_a_dispatch BEFORE UPDATE OR DELETE ON public.%I
            FOR EACH ROW EXECUTE FUNCTION common.%I()',
        p_root, v_fn);
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_build_is_a_dispatch(TEXT) IS
'Generates and installs the dispatch trigger of an is_a root (common.is_a_dispatch_<root>), or drops it when the root has no is_a subtype left. Called by dd_refresh_family.';

-- The delete guard of a has_a base: a base record that still has an
-- extension cannot be deleted (90251). Deletes never cascade into the parts of
-- a record; an extension is removed through its own entity first, where its
-- rules and permissions apply. The RESTRICT key of <extension>_ext is the
-- backstop. TG_ARGV[0] is the key column, the rest the extension entities.
-- SECURITY DEFINER, like a foreign key check, so an extension row the caller
-- cannot read still blocks the delete; the refusal names the extension, never
-- its contents.
CREATE OR REPLACE FUNCTION common.has_a_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = common, pg_catalog, pg_temp
AS $$
DECLARE
    v_found BOOLEAN;
BEGIN
    FOR i IN 1 .. TG_NARGS - 1 LOOP
        -- No cast: the key column's "C" collation wins over the parameter's
        -- default one, so the comparison uses the primary key index for
        -- either key type.
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I t WHERE t.%I = $1)',
                       TG_ARGV[i] || '_ext', TG_ARGV[0])
           INTO v_found
          USING to_jsonb(OLD) ->> TG_ARGV[0];
        IF v_found THEN
            RAISE EXCEPTION 'Record ${id} of ${table} still has a ${extension} record; remove it through ${extension} first'
                USING ERRCODE = '90251',
                      HINT = jsonb_build_object('id', to_jsonb(OLD) ->> TG_ARGV[0], 'table', TG_TABLE_NAME,
                                                'extension', TG_ARGV[i])::text;
        END IF;
    END LOOP;
    RETURN OLD;
END;
$$;

COMMENT ON FUNCTION common.has_a_guard() IS
'BEFORE DELETE trigger of a has_a base (TG_ARGV: key column, then the extension entities): refuses to delete a record that still has an extension record (90251).';

-- TRUE when the root holds a row with the id but some level of the is_a
-- entity p_table has no part for it: a record the dispatch cannot carry to
-- its own type. The dispatch reads the record through the subtype's view as
-- the caller, and finds nothing both for a part the caller may not read and
-- for a part that is not there; only the second is an error (90255), and
-- only the definer can tell them apart. It answers FALSE for a complete
-- record and for an id no row has, so it tells a caller nothing but that a
-- record is broken. A missing part cannot come from the data dictionary's own
-- writes: 90254 keeps a new subtype off the prefixes of existing rows, and
-- the parts are written only by the write routines.
CREATE OR REPLACE FUNCTION common.is_a_part_missing(p_table TEXT, p_id TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_catalog, pg_temp
AS $$
DECLARE
    v_key     TEXT;
    v_missing BOOLEAN;
    r         RECORD;
BEGIN
    SELECT e.id_column INTO v_key FROM entities e WHERE e.table_name = p_table AND e.id_type = 'is_a';
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;
    FOR r IN
        SELECT a.depth, common.dd_relation(e.table_name, e.id_type) AS rel
          FROM common.dd_ancestors(p_table) a
          JOIN entities e ON e.table_name = a.table_name
         ORDER BY a.depth
    LOOP
        -- No cast, as in common.has_a_guard: either key type compares as text.
        EXECUTE format('SELECT NOT EXISTS (SELECT 1 FROM public.%I t WHERE t.%I = $1)', r.rel, v_key)
           INTO v_missing
          USING p_id;
        IF v_missing THEN
            -- No root row: no record at all, which is no broken one.
            RETURN r.depth > 0;
        END IF;
    END LOOP;
    RETURN FALSE;
END;
$$;

COMMENT ON FUNCTION common.is_a_part_missing(TEXT, TEXT) IS
'TRUE when the root of is_a entity p_table holds a row with id p_id but a level of p_table has no part for it. Run as the definer, so a part the caller may not read counts as present. Used by the generated dispatch to refuse a write it cannot carry to the record''s own type (90255).';

-- Objects built on a family view by someone else. A family is rebuilt by
-- dropping its views with CASCADE (dd_refresh_family, and the DROP COLUMN
-- ... CASCADE of a field delete or a search_vector rebuild before it), and
-- PostgreSQL drops whatever depends on a view with it: a report view, a
-- function over the view's row type, a policy that reads it. On a plain entity
-- a field change never touches what is built on its table, so these would
-- vanish without a word on a change that looks harmless, like a field add.
-- A change that drops a family view is therefore refused while such an object
-- exists (90256), and the refusal names it; the admin drops it, makes the
-- change and creates it again.
--
-- What the data dictionary itself builds on a view is not counted, and neither is
-- what depends on that: the view's own rule, column defaults and row type
-- (with its array type), its view_write trigger, the write, view trigger and
-- dispatch routines, the one-argument _label / <fk>_label / <f>_url / <type>_links functions
-- and filter functions of its row type (the generators and
-- dd_function_columns_sync_field drop every one of those themselves), and the
-- select_rule functions.
CREATE OR REPLACE FUNCTION common.dd_generated_view_dependent(p_classid OID, p_objid OID, p_views OID[])
RETURNS BOOLEAN AS $$
    SELECT CASE p_classid
        WHEN 'pg_catalog.pg_rewrite'::regclass THEN
            EXISTS (SELECT 1 FROM pg_catalog.pg_rewrite r
                     WHERE r.oid = p_objid AND r.ev_class = ANY (p_views))
        WHEN 'pg_catalog.pg_attrdef'::regclass THEN
            EXISTS (SELECT 1 FROM pg_catalog.pg_attrdef a
                     WHERE a.oid = p_objid AND a.adrelid = ANY (p_views))
        WHEN 'pg_catalog.pg_trigger'::regclass THEN
            EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t
                     WHERE t.oid = p_objid AND t.tgrelid = ANY (p_views) AND t.tgname = 'view_write')
        WHEN 'pg_catalog.pg_type'::regclass THEN
            EXISTS (SELECT 1 FROM pg_catalog.pg_type t
                      JOIN pg_catalog.pg_class c ON c.reltype IN (t.oid, t.typelem)
                     WHERE t.oid = p_objid AND c.oid = ANY (p_views))
        WHEN 'pg_catalog.pg_proc'::regclass THEN
            EXISTS (SELECT 1 FROM pg_catalog.pg_proc p
                     WHERE p.oid = p_objid
                       AND ((p.pronamespace = 'common'::regnamespace
                             AND (p.proname LIKE 'record\_write\_%'
                                  OR p.proname LIKE 'view\_write\_%'
                                  OR p.proname LIKE 'is\_a\_dispatch\_%'))
                            OR (p.pronamespace = 'public'::regnamespace
                                AND p.pronargs = 1
                                AND (p.proname = '_label' OR p.proname LIKE '%\_label'
                                     OR p.proname LIKE '%\_url'
                                     OR (p.proname LIKE '%\_links'
                                         AND p.prosrc LIKE '%-- Generated by rebuild_entity_function_columns%')
                                     OR common.dd_is_filter_function(p.oid)))))
        ELSE FALSE
    END;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_generated_view_dependent(OID, OID, OID[]) IS
'TRUE when the object (pg_depend classid, objid) that depends on one of the family views p_views is one the data dictionary generates for them: a view''s rule, column default, row or array type, view_write trigger, write/view-trigger/dispatch routine, _label, <fk>_label, <f>_url or filter function.';

-- The objects that depend on the views p_views, directly or through a
-- generated object, and are not generated themselves; each with the view it
-- is built on. The walk follows pg_depend from the views and continues only
-- through generated objects: whatever depends on a foreign object is dropped
-- with it, and naming the first is enough.
CREATE OR REPLACE FUNCTION common.dd_family_view_dependents(p_views OID[])
RETURNS TABLE (view_name TEXT, dependent TEXT) AS $$
    WITH RECURSIVE dep(view_oid, classid, objid, generated, hops) AS (
        SELECT d.refobjid, d.classid, d.objid,
               common.dd_generated_view_dependent(d.classid, d.objid, p_views), 1
          FROM pg_catalog.pg_depend d
         WHERE d.refclassid = 'pg_catalog.pg_class'::regclass
           AND d.refobjid = ANY (p_views)
        UNION
        SELECT dep.view_oid, d.classid, d.objid,
               common.dd_generated_view_dependent(d.classid, d.objid, p_views), dep.hops + 1
          FROM dep
          JOIN pg_catalog.pg_depend d ON d.refclassid = dep.classid AND d.refobjid = dep.objid
         WHERE dep.generated
           AND dep.hops < 6
    )
    SELECT DISTINCT
           dep.view_oid::regclass::text,
           CASE WHEN dep.classid = 'pg_catalog.pg_rewrite'::regclass
                THEN (SELECT CASE c.relkind WHEN 'm' THEN 'materialized view ' ELSE 'view ' END
                             || c.oid::regclass::text
                        FROM pg_catalog.pg_rewrite r
                        JOIN pg_catalog.pg_class c ON c.oid = r.ev_class
                       WHERE r.oid = dep.objid)
                ELSE pg_catalog.pg_describe_object(dep.classid, dep.objid, 0)
           END
      FROM dep
     WHERE NOT dep.generated;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_family_view_dependents(OID[]) IS
'The objects built on the family views p_views, directly or through a generated object, that the data dictionary did not generate (dd_generated_view_dependent), each with the view it depends on.';

-- Refuses (90256) a change that drops the views of the families containing
-- any of p_entities while objects of another author depend on them. Called
-- before the first DROP ... CASCADE that can reach a family view: at the start
-- of dd_refresh_family, and in delete_dd_field, update_search_vector_column and
-- delete_dd_table, whose drops come before the refresh. Reads only, and
-- returns at once for an entity outside every family.
CREATE OR REPLACE FUNCTION common.dd_check_family_dependents(p_entities TEXT[])
RETURNS VOID AS $$
DECLARE
    v_views      OID[];
    v_on         TEXT;
    v_dependents TEXT;
BEGIN
    SELECT array_agg(DISTINCT c.oid)
      INTO v_views
      FROM unnest(coalesce(p_entities, ARRAY[]::TEXT[])) AS t(name)
     CROSS JOIN LATERAL common.dd_ancestors(t.name) a
     CROSS JOIN LATERAL common.dd_descendants(a.table_name) d
      JOIN pg_catalog.pg_class c ON c.oid = pg_catalog.to_regclass(format('public.%I', d.table_name))
     WHERE a.depth = 0
       AND c.relkind = 'v';
    IF v_views IS NULL THEN
        RETURN;
    END IF;

    SELECT string_agg(DISTINCT x.view_name, ', ' ORDER BY x.view_name),
           string_agg(DISTINCT x.dependent, ', ' ORDER BY x.dependent)
      INTO v_on, v_dependents
      FROM common.dd_family_view_dependents(v_views) x;
    IF v_dependents IS NOT NULL THEN
        RAISE EXCEPTION 'This change drops ${views}, and with them ${dependents}, which the data dictionary did not create'
            USING ERRCODE = '90256',
                  HINT = jsonb_build_object(
                      'views', v_on,
                      'dependents', v_dependents,
                      'hint', 'Drop those objects, make the change, then create them again.')::text;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_check_family_dependents(TEXT[]) IS
'Raises 90256 when objects the data dictionary did not generate depend on a view of a family containing any of the given entities, before a change drops those views. Returns at once for entities outside every family.';

-- Rebuilds every family that contains one of the given entities: the views,
-- the write routines and view triggers, the root's assign trigger (with the
-- subtype prefixes) and dispatch trigger, the has_a delete guard, and the
-- label, url and filter functions. It runs at the end of every statement on fields (from
-- apply_field_searchable_change, after all row-level DDL), and after a change
-- to a family's members; for an entity outside every family it only reads and
-- returns, so an ordinary field write costs no more than before. A root that
-- lost its last dependent is visited once more, to take its dispatch trigger
-- and guard away.
CREATE OR REPLACE FUNCTION common.dd_refresh_family(p_touched TEXT[])
RETURNS VOID AS $$
DECLARE
    v_roots  TEXT[];
    v_root   entities%ROWTYPE;
    v_guard  TEXT;
    v_marked BOOLEAN;
    r        RECORD;
BEGIN
    SELECT array_agg(DISTINCT a.table_name)
      INTO v_roots
      FROM unnest(coalesce(p_touched, ARRAY[]::TEXT[])) AS t(name)
     CROSS JOIN LATERAL common.dd_ancestors(t.name) a
     WHERE a.depth = 0
       AND (EXISTS (SELECT 1 FROM entities d WHERE d.id_refentity = a.table_name)
            OR EXISTS (SELECT 1 FROM pg_catalog.pg_trigger tg
                        WHERE tg.tgrelid = pg_catalog.to_regclass(format('public.%I', a.table_name))
                          AND tg.tgname IN ('a_is_a_dispatch', 'a_has_a_guard')));
    IF v_roots IS NULL THEN
        RETURN;
    END IF;

    -- Step 1 drops every view with CASCADE: refused while an object of
    -- another author is built on one (90256).
    PERFORM common.dd_check_family_dependents(v_roots);

    SET LOCAL client_min_messages = WARNING;

    -- Kept out of the DDL audit (dd_generated_ddl_begin).
    v_marked := common.dd_generated_ddl_begin();

    FOR v_root IN SELECT e.* FROM entities e WHERE e.table_name = ANY (v_roots) LOOP
        -- In a module-delete cascade the root may already be gone.
        CONTINUE WHEN pg_catalog.to_regclass(format('public.%I', v_root.table_name)) IS NULL;

        -- 1. The views, all dropped before any is created: CASCADE takes the
        --    write routines and label functions typed by them.
        FOR r IN
            SELECT d.table_name FROM common.dd_descendants(v_root.table_name) d ORDER BY d.depth, d.table_name
        LOOP
            EXECUTE format('DROP VIEW IF EXISTS public.%I CASCADE', r.table_name);
        END LOOP;
        FOR r IN
            SELECT d.table_name FROM common.dd_descendants(v_root.table_name) d
             WHERE pg_catalog.to_regclass(format('public.%I', d.table_name || '_ext')) IS NOT NULL
             ORDER BY d.depth, d.table_name
        LOOP
            PERFORM common.dd_build_family_view(r.table_name);
        END LOOP;

        -- 2. The write routines, then the view triggers that call them.
        FOR r IN
            SELECT d.table_name FROM common.dd_descendants(v_root.table_name) d
             WHERE pg_catalog.to_regclass(format('public.%I', d.table_name)) IS NOT NULL
             ORDER BY d.depth, d.table_name
        LOOP
            PERFORM common.dd_build_record_write(r.table_name);
        END LOOP;
        FOR r IN
            SELECT d.table_name FROM common.dd_descendants(v_root.table_name) d
             WHERE pg_catalog.to_regclass(format('public.%I', d.table_name)) IS NOT NULL
             ORDER BY d.depth, d.table_name
        LOOP
            PERFORM common.dd_build_view_write(r.table_name);
        END LOOP;

        -- 3. The root's key triggers, which carry the subtype prefixes, and
        --    its dispatch trigger.
        PERFORM common.dd_install_id_triggers(v_root.table_name, v_root.id_column, v_root.id_type, v_root.type_prefix);
        PERFORM common.dd_build_is_a_dispatch(v_root.table_name);

        -- 4. The delete guard of a has_a base.
        SELECT string_agg(format(', %L', e.table_name), '' ORDER BY e.table_name)
          INTO v_guard
          FROM entities e
         WHERE e.id_refentity = v_root.table_name
           AND e.id_type = 'has_a';
        IF v_guard IS NULL THEN
            EXECUTE format('DROP TRIGGER IF EXISTS a_has_a_guard ON public.%I', v_root.table_name);
        ELSE
            EXECUTE format(
                'CREATE OR REPLACE TRIGGER a_has_a_guard BEFORE DELETE ON public.%I
                    FOR EACH ROW EXECUTE FUNCTION common.has_a_guard(%L%s)',
                v_root.table_name, v_root.id_column, v_guard);
        END IF;

        -- 5. The label, url and filter functions of the views, and the
        --    multi-reference objects, of which these entities have none: an
        --    owner is a plain entity, which the rebuild refuses otherwise
        --    (91104).
        FOR r IN
            SELECT d.table_name FROM common.dd_descendants(v_root.table_name) d ORDER BY d.depth, d.table_name
        LOOP
            PERFORM common.rebuild_entity_function_columns(r.table_name);
            PERFORM common.rebuild_entity_filter_functions(r.table_name);
            PERFORM common.rebuild_entity_multi_references(r.table_name);
        END LOOP;
    END LOOP;

    PERFORM common.dd_generated_ddl_end(v_marked);
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_refresh_family(TEXT[]) IS
'Rebuilds the families containing any of the given entities: views, write routines, view triggers, the root''s assign trigger and dispatch trigger, the has_a delete guard and the function columns (label, url and filter functions, and the multi-reference objects), keeping that DDL out of the DDL audit (audit.generated_ddl). Returns at once, without writing, when none of them belongs to a family.';

-- A family member renamed or deleted: the rest of its family is rebuilt under
-- the new name, or without it. After the rename triggers of 0170_dd_rename.sql
-- and the rule and policy rebuilds, whose names sort earlier.
CREATE OR REPLACE FUNCTION common.dd_family_member_changed()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM common.dd_refresh_family(ARRAY[OLD.id_refentity]);
        RETURN OLD;
    END IF;
    PERFORM common.dd_refresh_family(ARRAY[NEW.table_name]);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_family_member_changed() IS
'AFTER UPDATE (rename) and AFTER DELETE trigger on entities: rebuilds the family of a renamed entity, or of a deleted is_a/has_a entity''s base.';

CREATE OR REPLACE TRIGGER zz_family_refresh_rename_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.table_name IS DISTINCT FROM NEW.table_name)
    EXECUTE FUNCTION common.dd_family_member_changed();

CREATE OR REPLACE TRIGGER zz_family_refresh_delete_trigger
    AFTER DELETE ON entities
    FOR EACH ROW
    WHEN (OLD.id_refentity IS NOT NULL)
    EXECUTE FUNCTION common.dd_family_member_changed();

-- =====================================================
-- GET RECORD BY ID
-- =====================================================
-- Looks up an entity by table_name, reads its id_column, then queries the
-- physical table for the row matching the supplied id value. Returns the
-- full row as JSONB, or NULL when the entity or record does not exist.
--
-- The id is TEXT so one function serves every key type; it is cast to the
-- key column's own type inside the query, which keeps the primary key index
-- usable (comparing the column as text would not). An id that cannot be cast
-- raises 90238 rather than returning NULL: a malformed id is the caller's
-- mistake, not a record that is missing. The test is pg_input_is_valid, not a
-- caught cast error, because an exception block opens a subtransaction on
-- every call and set_record can reach this once per row; it covers the
-- common.typeid domain's CHECK as well as the base type's syntax and range.

-- A privileged direct session: a connection that logged in as a superuser or
-- BYPASSRLS role, has no SET ROLE in effect and carries no claims. That is a
-- migration seeding records, and such a session can read and write the tables
-- directly anyway, so a check that holds it to a user's rights would protect
-- nothing. get_record_by_id reads for it without the checks, and the attach
-- step (common.attach_check) lets it attach without the attach permission. Each
-- part of the test closes a way around that premise:
--   * session_user is the login role; current_user is useless here, since
--     inside a SECURITY DEFINER function it is always the owner.
--   * role = 'none': a privileged login that switched to the request role
--     (SET ROLE semantius_user, as the test harness and an app server do)
--     is under RLS for its own queries, so it is checked as well.
--   * the claim settings are empty or unset ('' is what a SET LOCAL leaves
--     behind after its transaction). Present but invalid claims fall
--     through to rbac.uid() and fail there.
--   * not a bearer session, whose identity rbac.uid() takes from
--     system_user even when no claim setting is set. system_user is NULL
--     under trust authentication, which is not a bearer session either.
-- A client cannot fake the login role: changing it takes a new login, or
-- SET SESSION AUTHORIZATION, which only a superuser login may run.
CREATE OR REPLACE FUNCTION common.dd_privileged_session()
RETURNS BOOLEAN AS $$
    SELECT current_setting('role') = 'none'
        AND COALESCE(system_user, '') NOT LIKE 'oauth:%'
        AND COALESCE(current_setting('request.jwt.claims', true), '') = ''
        AND COALESCE(current_setting('request.jwt.claim.role', true), '') = ''
        AND COALESCE(current_setting('request.jwt.claim.sub', true), '') = ''
        AND COALESCE(current_setting('request.jwt.claim.roles', true), '') = ''
        AND COALESCE((SELECT r.rolsuper OR r.rolbypassrls
                        FROM pg_catalog.pg_roles r
                       WHERE r.rolname = session_user), FALSE);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_privileged_session() IS
'TRUE in a privileged direct session: a superuser or BYPASSRLS login, no SET ROLE in effect, no claims, not a bearer session. Such a session (a migration) reads records without the access checks of get_record_by_id and attaches without the attach permission.';

-- The declared type of an entity's key, as a regtype, so it can be
-- interpolated as a type name (%s prints it schema-qualified where `common`
-- is not on the search_path) and cannot be anything but a type. Read from the
-- relation named after the entity: its table, or the view of an is_a or has_a
-- entity, whose key column has the key's type. NULL for an entity without a
-- table, such as an unmanaged entity registered without one.
CREATE OR REPLACE FUNCTION common.dd_key_type(p_table_name TEXT)
RETURNS REGTYPE AS $$
    SELECT a.atttypid::regtype
      FROM entities e
      JOIN pg_catalog.pg_attribute a
        ON a.attrelid = pg_catalog.to_regclass(format('public.%I', e.table_name))
       AND a.attname = e.id_column
       AND a.attnum > 0
       AND NOT a.attisdropped
     WHERE e.table_name = p_table_name;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_key_type(TEXT) IS
'The declared type of an entity''s key column, NULL for an entity without a table.';

-- A key spelled as its type spells it: cast to the type and back to text, or
-- NULL when the text is no value of the type. pg_input_is_valid answers that
-- without raising, which a caught cast error would do at the cost of a
-- subtransaction on every call. Through EXECUTE, not as a PL/pgSQL expression:
-- pg_input_is_valid parses its type-name argument once and keeps it for later
-- calls whenever that argument looks constant to the executor, which a
-- PL/pgSQL variable does, and PL/pgSQL keeps the expression's state for the
-- whole transaction, so the second call of a transaction would check the key
-- against the first call's type. The key is read from a sub-select behind
-- OFFSET 0: given as a constant, the planner would fold the cast before the
-- CASE could skip it, and raise for every key that is no value of the type.
-- The type is a regtype, so nothing but a type name reaches the statement.
CREATE OR REPLACE FUNCTION common.dd_key_cast(p_key TEXT, p_key_type REGTYPE)
RETURNS TEXT AS $$
DECLARE
    v_key TEXT;
BEGIN
    EXECUTE format('SELECT CASE WHEN pg_catalog.pg_input_is_valid(s.k, %L) THEN (s.k::%s)::text END
                      FROM (SELECT $1 AS k OFFSET 0) s', p_key_type, p_key_type)
       INTO v_key
      USING p_key;
    RETURN v_key;
END;
$$ LANGUAGE plpgsql STABLE STRICT SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_key_cast(TEXT, REGTYPE) IS
'A key as its key type spells it (cast to the type and back to text), or NULL when the text is no value of the type.';

CREATE OR REPLACE FUNCTION get_record_by_id(p_entity_name TEXT, p_id TEXT)
RETURNS JSONB AS $$
DECLARE
    v_id_column       TEXT;
    v_result          JSONB;
    v_allowed         BOOLEAN;
    v_key_type        REGTYPE;
    v_level           RECORD;
    v_names           TEXT[];
    v_privileged      BOOLEAN;
BEGIN
    -- A privileged direct session reads without the checks (dd_privileged_session):
    -- a migration seeding records, whose computed fields reach this through
    -- set_record, and which can read the table directly anyway.
    v_privileged := common.dd_privileged_session();

    -- Authenticate the caller. This function is SECURITY DEFINER and therefore
    -- bypasses RLS, so it MUST enforce the same access control that RLS would.
    -- rbac.uid() validates the JWT and raises on a session that carries no valid
    -- claims; the permission check further down builds the context cache if this
    -- is the first check of the transaction.
    IF NOT v_privileged THEN
        PERFORM rbac.uid();
    END IF;

    -- Look up the entity to find its id_column.
    SELECT id_column INTO v_id_column
    FROM entities
    WHERE table_name = p_entity_name;

    -- Entity not found
    IF NOT FOUND OR p_id IS NULL THEN
        RETURN NULL;
    END IF;

    -- No key type means no table (dd_key_type).
    v_key_type := common.dd_key_type(p_entity_name);
    IF v_key_type IS NULL THEN
        RETURN NULL;
    END IF;

    -- Only a caller who sees the entity in the catalog learns that the id was
    -- malformed; anybody else gets the NULL that also answers "no such entity",
    -- so the refusal does not reveal that the entity exists or what its key is.
    IF common.dd_key_cast(p_id, v_key_type) IS NULL THEN
        IF v_privileged OR common.dd_entity_viewable(p_entity_name) THEN
            RAISE EXCEPTION 'Invalid record id ${id} for entity ${table}'
                USING ERRCODE = '90238',
                      HINT = jsonb_build_object('id', p_id, 'table', p_entity_name)::text;
        END IF;
        RETURN NULL;
    END IF;

    -- Enforce the CANONICAL PREDICATE (docs/authorization.md, D8), the SAME boundary
    -- the RLS SELECT policy uses — NOT view_permission alone — of every level
    -- the record is stored in: one for a plain entity, the root and each base
    -- for an is_a or has_a entity, whose security_invoker view applies all of
    -- their policies. Return NULL rather than raising when the row is
    -- inaccessible, so callers (incl. the set_record operator) cannot
    -- distinguish "not allowed" from "does not exist", preventing
    -- record-existence leakage. A privileged direct session (above) skips it.
    FOR v_level IN
        SELECT e.table_name, e.id_type, e.view_permission, e.select_rule
          FROM common.dd_ancestors(p_entity_name) a
          JOIN entities e ON e.table_name = a.table_name
         WHERE NOT v_privileged
         ORDER BY a.depth
    LOOP
        IF v_level.table_name IN ('fields', 'entity_attachables')
           AND (v_level.select_rule IS NULL OR v_level.select_rule = '{}'::jsonb) THEN
            -- A row of fields or entity_attachables is readable exactly when the
            -- rows of the entities it names are, in the place of view_permission,
            -- as the SELECT policy has it (build_select_rule_policy); this
            -- function answers that for the entities rows by asking itself.
            SELECT array_agg(n.table_name) INTO v_names
              FROM (SELECT f.table_name FROM fields f WHERE f.id = p_id AND v_level.table_name = 'fields'
                    UNION ALL
                    SELECT unnest(ARRAY[ea.target, ea.attachable])
                      FROM entity_attachables ea
                     WHERE ea.id = p_id AND v_level.table_name = 'entity_attachables') AS n(table_name);
            IF v_names IS NULL
               OR EXISTS (SELECT 1 FROM unnest(v_names) AS n(table_name)
                           WHERE public.get_record_by_id('entities', n.table_name) IS NULL) THEN
                RETURN NULL;
            END IF;
        ELSIF v_level.select_rule IS NULL OR v_level.select_rule = '{}'::jsonb THEN
            -- No row rule: view_permission is the access predicate (the default rule).
            IF NOT rbac.has_permission(v_level.view_permission) THEN
                RETURN NULL;
            END IF;
        ELSE
            -- select_rule REPLACES view_permission, except on an attachable
            -- entity, whose rule function ANDs it in: evaluate the per-row rule
            -- for THIS row. (The select_rule_<table>() helper is created by
            -- build_select_rule_policy.)
            EXECUTE format(
                'SELECT common.%I(t) FROM public.%I t WHERE t.%I = $1::%s LIMIT 1',
                'select_rule_' || v_level.table_name, common.dd_relation(v_level.table_name, v_level.id_type),
                v_id_column, v_key_type
            ) INTO v_allowed USING p_id;
            IF NOT COALESCE(v_allowed, FALSE) THEN
                RETURN NULL;
            END IF;
        END IF;
    END LOOP;

    EXECUTE format(
        'SELECT row_to_json(t)::jsonb FROM public.%I t WHERE t.%I = $1::%s LIMIT 1',
        p_entity_name, v_id_column, v_key_type
    ) INTO v_result USING p_id;

    -- An attachable record with a parent (attachable, declared on the root
    -- of its family) is visible only with its parent, and a link row only
    -- with both its ends, as their policies have it (dd_attach_policy_terms,
    -- 0210_computed_validation.sql). Each end is asked of this function, so
    -- every level of it is checked the same way. An attachment is made to a
    -- record that exists already and never changes, so the chain of parents
    -- cannot loop. A record without a parent has an empty attached_to.
    IF v_result IS NOT NULL AND NOT v_privileged THEN
        SELECT e.attachable, e.link_of INTO v_level
          FROM common.dd_ancestors(p_entity_name) a
          JOIN entities e ON e.table_name = a.table_name
         WHERE a.depth = 0;
        IF v_level.link_of IS NOT NULL
           AND public.get_record_by_id(v_level.link_of, v_result ->> (v_level.link_of || '_id')) IS NULL THEN
            RETURN NULL;
        END IF;
        IF (v_level.attachable OR v_level.link_of IS NOT NULL)
           AND v_result ->> 'attached_to' <> ''
           AND public.get_record_by_id((common.dd_record_ref_split(v_result ->> 'attached_to')).table_name,
                                       (common.dd_record_ref_split(v_result ->> 'attached_to')).key) IS NULL THEN
            RETURN NULL;
        END IF;
    END IF;

    RETURN v_result;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION get_record_by_id(TEXT, TEXT) IS
'Returns a single entity record as JSONB by looking up the entity id_column and querying the physical table (the view of an is_a/has_a entity); the id is cast to the key''s type, so every key type works. SECURITY DEFINER: authenticates via rbac.uid() and enforces the canonical read predicate of every level the record is stored in (the same access boundary as RLS / get_schema), except in a privileged direct session (superuser or BYPASSRLS login, no SET ROLE, no claims, not bearer), which reads the row unchecked, as it could the table. An attachable record with a parent, and a link row, are returned only when their parent or target, and a link row''s attachable record, are as well. Returns NULL when the entity or record does not exist, or when the caller may not read it (indistinguishable, to avoid leaking record existence). Raises 90238 for an id that is not a valid value of the key type, to a caller who sees the entity in the catalog (dd_entity_viewable).';

-- Whether the caller sees the entity in the catalog: its row in entities, and
-- with it its fields rows and its schema. That is the entities row's own read
-- predicate, the select_rule of entities (0150_dd_bootstrap.once.sql). It is
-- asked through get_record_by_id rather than written out a second time, so
-- the schema RPCs, the cubes and the 90238 test of get_record_by_id answer
-- exactly as RLS on entities does, whatever that rule says. Defined after
-- get_record_by_id: a SQL function's body is checked when it is created.
CREATE OR REPLACE FUNCTION common.dd_entity_viewable(p_table_name TEXT)
RETURNS BOOLEAN AS $$
    SELECT public.get_record_by_id('entities', p_table_name) IS NOT NULL;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_entity_viewable(TEXT) IS
'TRUE when the current user sees the entity''s row in entities, as get_record_by_id(''entities'', ...) answers it: a holder of admin, or of the view_permission or edit_permission of the entity and of every base it is stored in. FALSE for an unknown entity.';

-- =====================================================
-- RECORD REFERENCES
-- =====================================================
-- A record reference names one record of any entity, whatever its key type:
-- <table_name>:<key>, such as users:42, products:A-100, tasks:TASK-125 or
-- contracts:cntr_01k3x... A table name cannot contain ':', so a reference is
-- split at its first ':', and the key may contain ':' and '-' itself.
--
-- A record has one canonical spelling: the current table name of the
-- record's most specific entity, ':', and the key as its native type's ::text
-- cast gives it. Code that stores references compares them as text (the delete
-- step of an attachable target builds the canonical string of each deleted
-- row and looks for it), so a reference written users:042 would never be
-- found; everything that accepts a reference rewrites it to the canonical
-- spelling first (dd_record_ref_canonical).
--   * is_a: a record is named by its most specific subtype, read from the
--     prefix of its key, so it has the same reference whichever level it was
--     reached through.
--   * has_a: an extension record has no key of its own; it is named by its
--     base record.
-- A rename of an entity rewrites the stored references that name it
-- (rename_dd_record_refs, 0170_dd_rename.sql).

-- The is_a entities below an entity with their prefixes, nearest first: the
-- one mapping from a key's prefix (common.type_prefix) to the subtype a
-- record belongs to. The dispatch of a write (dd_dispatch_case), the record
-- references and the delete step of an attachable target all read it.
CREATE OR REPLACE FUNCTION common.dd_is_a_subtypes(p_table_name TEXT)
RETURNS TABLE (table_name TEXT, type_prefix TEXT, depth INTEGER) AS $$
    SELECT e.table_name, e.type_prefix, d.depth
      FROM common.dd_descendants(p_table_name) d
      JOIN entities e ON e.table_name = d.table_name
     WHERE e.id_type = 'is_a'
     ORDER BY d.depth, e.table_name;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_is_a_subtypes(TEXT) IS
'The is_a entities based on an entity, directly or further down, with their type prefix and distance, nearest first: the prefix-to-subtype mapping of a family.';

CREATE OR REPLACE FUNCTION common.dd_record_ref(p_table_name TEXT, p_key TEXT)
RETURNS TEXT AS $$
    SELECT coalesce(
               (SELECT s.table_name
                  FROM common.dd_ancestors(p_table_name) a
                 CROSS JOIN LATERAL common.dd_is_a_subtypes(a.table_name) s
                 WHERE a.depth = 0
                   AND s.type_prefix = common.type_prefix(p_key)
                 ORDER BY s.depth
                 LIMIT 1),
               (SELECT a.table_name FROM common.dd_ancestors(p_table_name) a WHERE a.depth = 0),
               p_table_name)
           || ':' || p_key;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_record_ref(TEXT, TEXT) IS
'The reference <table_name>:<key> of the record of an entity with the given key text: for a family member the table name of the record''s most specific entity (the is_a subtype its key prefix names, else the root), so an is_a record has one reference at every level and a has_a record has its base record''s. The key is taken as given; dd_record_ref_canonical spells it as its type does.';

CREATE OR REPLACE FUNCTION common.dd_record_ref_split(p_ref TEXT, OUT table_name TEXT, OUT key TEXT) AS $$
    SELECT CASE WHEN strpos(p_ref, ':') > 0 THEN left(p_ref, strpos(p_ref, ':') - 1) END,
           CASE WHEN strpos(p_ref, ':') > 0 THEN substr(p_ref, strpos(p_ref, ':') + 1) END;
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_record_ref_split(TEXT) IS
'Splits a record reference at its first '':'' into the table name and the key, which may contain '':'' itself. Both NULL for text without a '':''.';

-- The key is checked and spelled as get_record_by_id checks it (dd_key_cast).
CREATE OR REPLACE FUNCTION common.dd_record_ref_canonical(p_ref TEXT)
RETURNS TEXT AS $$
    SELECT common.dd_record_ref(s.table_name, common.dd_key_cast(s.key, common.dd_key_type(s.table_name)))
      FROM common.dd_record_ref_split(p_ref) s;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_record_ref_canonical(TEXT) IS
'The canonical spelling of a record reference: the key cast to the key type and back to text (users:042 becomes users:42), under the table name of the record''s most specific entity (dd_record_ref). NULL when the table is no entity with a table, or the key is no value of its key type. Does not say whether the record exists.';

-- The name clients call. Every function in public is served as an RPC, so the
-- helper the policies and triggers use stays in common, and the API gets a
-- name of its own that the data dictionary is free never to rename.
CREATE OR REPLACE FUNCTION public.record_ref_canonical(p_ref TEXT)
RETURNS TEXT AS $$
    SELECT common.dd_record_ref_canonical(p_ref);
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.record_ref_canonical(TEXT) IS
'RPC: the canonical spelling of a record reference <table_name>:<key> (users:042 becomes users:42), under the table name of the record''s most specific entity. NULL when the table is no entity with a table, or the key is no value of its key type. Does not say whether the record exists.';

-- The LIKE pattern that matches the references into one table: its name,
-- whose underscores LIKE would read as wildcards, escaped, then ':'. A
-- constant pattern with a fixed prefix can use a text_pattern_ops index.
CREATE OR REPLACE FUNCTION common.dd_ref_like(p_table_name TEXT)
RETURNS TEXT AS $$
    SELECT replace(p_table_name, '_', '\_') || ':%';
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_ref_like(TEXT) IS
'The LIKE pattern (default escape) matching every record reference into the given table.';

-- The tables whose records the records of an attachable entity can be
-- attached to (0450_attachables.sql): every target entity listed in
-- entity_attachables and every is_a subtype below one, since a listed base
-- admits its subtypes, each with what a reference into it needs - its key
-- column and key type - and the physical relations of its levels, root first,
-- whose own policies decide whether the caller sees a record, with their edit
-- permissions.
-- By default only the entity's own rows count, which is what may be attached:
-- an is_a type of an attachable entity has rows of its own, and those of its
-- base do not admit it. With p_family the rows of its is_a types count as well,
-- which is what the root's table may hold: the policies sit on that one table
-- and have to let through a record of every type.
-- jit is off because this reads a handful of catalog rows, but the planner
-- expects thousands: a function in FROM counts as 1000 rows, and a new database
-- has no statistics on entity_attachables. The estimate passes jit_above_cost,
-- and compiling the query took 200 ms a call, for under 1 ms of work, on every
-- rebuild of a policy.
-- The one-argument version is dropped, or a call with one argument would be
-- ambiguous.
DROP FUNCTION IF EXISTS common.dd_attach_targets(TEXT);
CREATE OR REPLACE FUNCTION common.dd_attach_targets(p_attachable TEXT, p_family BOOLEAN DEFAULT FALSE)
RETURNS TABLE (table_name TEXT, id_column TEXT, key_type TEXT, rels TEXT[], edit_permissions TEXT[]) AS $$
    WITH listed AS (
        SELECT ea.target
          FROM entity_attachables ea
         WHERE ea.attachable = ANY (ARRAY(SELECT p_attachable
                                          UNION ALL
                                          SELECT s.table_name FROM common.dd_is_a_subtypes(p_attachable) s WHERE p_family))
    ), concrete AS (
        SELECT l.target AS table_name FROM listed l
        UNION
        SELECT s.table_name FROM listed l CROSS JOIN LATERAL common.dd_is_a_subtypes(l.target) s
    )
    SELECT c.table_name, e.id_column, common.dd_key_type(c.table_name)::text,
           (SELECT array_agg(common.dd_relation(x.table_name, x.id_type) ORDER BY an.depth)
              FROM common.dd_ancestors(c.table_name) an JOIN entities x ON x.table_name = an.table_name),
           (SELECT array_agg(DISTINCT x.edit_permission)
              FROM common.dd_ancestors(c.table_name) an JOIN entities x ON x.table_name = an.table_name)
      FROM concrete c
      JOIN entities e ON e.table_name = c.table_name
     WHERE e.managed
       AND e.id_type <> 'has_a'
       AND pg_catalog.to_regclass(format('public.%I', c.table_name)) IS NOT NULL
     ORDER BY c.table_name;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp SET jit = off;

COMMENT ON FUNCTION common.dd_attach_targets(TEXT, BOOLEAN) IS
'The tables an attachable entity''s records can be attached to (its listed targets and their is_a subtypes; with p_family also those of its is_a types), each with its key column, key type, the physical relations of its levels (root first) and their edit permissions.';

-- A SQL expression over the record reference p_ref (an expression of the
-- caller, such as a qualified column) that dispatches on its table name to
-- the target tables of the attachable entity. For each, what p_kind asks:
--   visible  the target record is visible to the caller: an EXISTS on the
--            relation of every level, run as the caller, so each level's own
--            row-level security decides, as the view of a subtype would
--   edit     visible, and the caller holds the edit permission of every level,
--            each in a sub-select the planner runs once per statement
--   label    the composed label of the target record (_label of its root
--            row), for a caller who sees it
-- Every other table name gives false, or no label. The key is cast to the
-- target's key type inside a CASE on the table name: PostgreSQL does not
-- promise to evaluate the conditions of a qual in order, and a cast of
-- another table's key would raise. The CASE compares a column with literals
-- and calls no STABLE function next to a column, so a policy that holds it
-- is safe from plan-time folding (the volatility contract,
-- 0950_test_volatility_contract.sql). Names are quoted with %I and %L, key
-- types come from the catalog.
CREATE OR REPLACE FUNCTION common.dd_attach_case_sql(p_attachable TEXT, p_ref TEXT, p_kind TEXT)
RETURNS TEXT AS $$
DECLARE
    v_case   TEXT := '';
    v_key    TEXT;
    v_levels TEXT;
    v_perms  TEXT;
    v_none   TEXT := CASE WHEN p_kind = 'label' THEN 'NULL::text' ELSE 'false' END;
    r        RECORD;
BEGIN
    FOR r IN SELECT * FROM common.dd_attach_targets(p_attachable, TRUE) LOOP
        -- Cast only inside the branch of its table (the CASE below).
        v_key := format('substr(%s, %s)::%s', p_ref, length(r.table_name) + 2, r.key_type);
        SELECT string_agg(format('EXISTS (SELECT 1 FROM public.%I x WHERE x.%I = %s)', u.rel, r.id_column, v_key),
                          ' AND ' ORDER BY u.n)
          INTO v_levels
          FROM unnest(r.rels) WITH ORDINALITY AS u(rel, n)
         WHERE p_kind <> 'label' OR u.n > 1;
        SELECT string_agg(format('(SELECT rbac.has_permission(%L))', p), ' AND ' ORDER BY p)
          INTO v_perms
          FROM unnest(r.edit_permissions) AS p;
        v_case := v_case || format(' WHEN %L THEN %s', r.table_name,
            CASE p_kind
                WHEN 'label' THEN format('(SELECT public._label(x) FROM public.%I x WHERE x.%I = %s%s)',
                                         r.rels[1], r.id_column, v_key, coalesce(' AND ' || v_levels, ''))
                WHEN 'edit' THEN '(' || v_perms || ' AND ' || v_levels || ')'
                ELSE '(' || v_levels || ')'
            END);
    END LOOP;
    IF v_case = '' THEN
        RETURN v_none;
    END IF;
    RETURN format('(CASE split_part(%s, '':'', 1)%s ELSE %s END)', p_ref, v_case, v_none);
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_case_sql(TEXT, TEXT, TEXT) IS
'A SQL expression over a record reference that dispatches on its table name to the target tables of an attachable entity: whether the caller sees the target record (visible), sees it and holds the edit permission of every level (edit), or its composed label (label). Used by the attachable policies and attached_to_label.';

-- A policy term that reads the caller, over p_column, a column reference
-- already quoted: $user_id, the column is the caller, or $role_ids, the
-- column is one of the caller's roles. The change side of the attachable
-- pattern (dd_attach_change_sql) and the terms of a select_rule that
-- build_select_rule_policy (0210_computed_validation.sql) checks once per
-- statement are written by this one function, so the two read the caller the
-- same way. Each reader is an uncorrelated sub-select, which the planner runs
-- once per statement and never while it plans (the volatility contract,
-- 0950_test_volatility_contract.sql). The caller's id is $user_id of the
-- request context, and the roles are rbac.user_role_ids(), the source of
-- $role_ids (common.jl_role_ids): the values the interpreter reads for the
-- same rule. The cast to bigint[] makes = ANY read the sub-select as one
-- array; without it PostgreSQL reads ANY over a sub-query, compares the
-- column with each row the sub-query returns, which here is the array, and
-- fails with "operator does not exist: bigint = bigint[]". NULL for any other
-- variable.
CREATE OR REPLACE FUNCTION common.dd_policy_caller_term(p_column TEXT, p_variable TEXT)
RETURNS TEXT AS $$
    SELECT CASE p_variable
               WHEN '$user_id' THEN format('%s = ((SELECT common.jl_request_context()) ->> ''$user_id'')::bigint', p_column)
               WHEN '$role_ids' THEN format('%s = ANY ((SELECT rbac.user_role_ids())::bigint[])', p_column)
           END;
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_policy_caller_term(TEXT, TEXT) IS
'A policy term over an already quoted column reference that reads the caller once per statement: the column equals $user_id of the request context, or is one of rbac.user_role_ids() for $role_ids. NULL for any other variable. Used by dd_attach_change_sql and build_select_rule_policy.';

-- The change side of the attachable pattern (0450_attachables.sql), as a SQL
-- expression over a record of the attachable entity, p_row being the
-- qualifier of its columns: the record is "mine" - the caller created it, or
-- one of its assignee fields (ctype assignee) names the caller or one of the
-- caller's roles - or the caller holds <entity>:manage_all, or the record's
-- parent is editable (dd_attach_case_sql edit; false without a parent). The
-- read side and the entity's edit permission come on top: the policies of
-- the entity and of its link entity hold both, and the attach step asks it
-- only of a record the caller sees. Generated from the catalog and not
-- customizable, so the select_rule a module writes for reading does not
-- change who may change a record. The terms that read the caller are
-- dd_policy_caller_term's, which reads $user_id of the request context, the
-- one the select_rule reads, so the two sides of the pattern name the same
-- user. Names are quoted with %I and %L.
CREATE OR REPLACE FUNCTION common.dd_attach_change_sql(p_attachable TEXT, p_row TEXT)
RETURNS TEXT AS $$
    SELECT '(' || string_agg(t.term, ' OR ' ORDER BY t.n, t.term) || ')'
      FROM (SELECT 1 AS n, common.dd_policy_caller_term(p_row || '.created_by', '$user_id') AS term
            UNION ALL
            SELECT 2, common.dd_policy_caller_term(format('%s.%I', p_row, f.field_name),
                                            CASE common.dd_reference_target(f.reference_table)
                                                WHEN 'roles' THEN '$role_ids'
                                                ELSE '$user_id'
                                            END)
              FROM fields f
              -- A field inserted with others in one statement gets its column
              -- with its own row's trigger, after the rows before it.
              JOIN pg_catalog.pg_attribute c
                ON c.attrelid = pg_catalog.to_regclass(format('public.%I', p_attachable))
               AND c.attname = f.field_name AND c.attnum > 0 AND NOT c.attisdropped
             WHERE f.table_name = p_attachable AND f.ctype = 'assignee'
            UNION ALL
            SELECT 3, format('(SELECT rbac.has_permission(%L))', p_attachable || ':manage_all')
            UNION ALL
            SELECT 4, common.dd_attach_case_sql(p_attachable, p_row || '.attached_to', 'edit')) AS t;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_change_sql(TEXT, TEXT) IS
'The change side of an attachable entity''s permission pattern as a SQL expression over one of its records: created by the caller, assigned to the caller or one of the caller''s roles (the assignee fields), <entity>:manage_all, or a parent the caller may edit. Used by the policies of the entity and of its link entity, and by the attach step of a link.';

-- Revoke default PUBLIC execute on all DDL functions defined in this file
REVOKE EXECUTE ON FUNCTION get_record_by_id(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION get_record_by_id(TEXT, TEXT) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.dd_id_type_data_type(TEXT) FROM PUBLIC;
-- The family helpers read nothing the request role cannot read itself, and
-- enforce_table_searchable_consistency, which runs as the writer of the
-- entities row, reaches dd_entity_searchable and through it the others.
REVOKE EXECUTE ON FUNCTION common.dd_relation(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_relation(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_file_is_empty(JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_file_blobs_check_now(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_sync_file_blobs(TEXT) FROM PUBLIC;
-- A pure predicate, which get_file_content runs as the caller.
GRANT EXECUTE ON FUNCTION common.dd_file_is_empty(JSONB) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.dd_descendants(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_family(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_family_fields(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_entity_viewable(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_entity_searchable(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_relation(TEXT, TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_relation(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_descendants(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_family_fields(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_entity_viewable(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_entity_searchable(TEXT) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.dd_entity_is_child(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_entity_is_child(TEXT) TO semantius_user;
-- The record reference helpers read only what the caller can read itself.
REVOKE EXECUTE ON FUNCTION common.dd_is_a_subtypes(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_record_ref(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_record_ref_split(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_record_ref_canonical(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_ref_like(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_is_a_subtypes(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_record_ref(TEXT, TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_record_ref_split(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_record_ref_canonical(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_ref_like(TEXT) TO semantius_user;
REVOKE EXECUTE ON FUNCTION public.record_ref_canonical(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.record_ref_canonical(TEXT) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.dd_attach_targets(TEXT, BOOLEAN) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_attach_case_sql(TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_policy_caller_term(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_attach_change_sql(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_privileged_session() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_key_type(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_key_cast(TEXT, REGTYPE) FROM PUBLIC;
-- dd_record_ref_canonical runs as the caller and reaches both.
GRANT EXECUTE ON FUNCTION common.dd_key_type(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_key_cast(TEXT, REGTYPE) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.dd_family_columns(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_build_family_view(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_build_record_write(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_dispatch_case(TEXT, BOOLEAN) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_build_view_write(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_build_is_a_dispatch(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_refresh_family(TEXT[]) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_generated_view_dependent(OID, OID, OID[]) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_family_view_dependents(OID[]) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_check_family_dependents(TEXT[]) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_family_member_changed() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.check_entity_family() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_family_label_column_changed() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.validate_family_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.has_a_guard() FROM PUBLIC;
-- Called by the generated dispatch, which runs as the caller.
REVOKE EXECUTE ON FUNCTION common.is_a_part_missing(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.is_a_part_missing(TEXT, TEXT) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.dd_id_column_ddl(TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_check_id_column(TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_install_id_triggers(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_typeid_trigger_args(TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_id_sequence(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_id_sequence_sync(TEXT, BOOLEAN) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_key_mint_sql(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_install_key_rule_checks(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_key_kept_sql(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_key_prefix_sql(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_sync_typeid_prefix() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.format_to_data_type(TEXT, SMALLINT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_dollar_quote(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_generated_body(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_format_has_column(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_is_filter_function(OID) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_is_multi_reference_function(OID) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_generated_ddl_begin() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_generated_ddl_end(BOOLEAN) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_reference_lookup(TEXT, TEXT, TEXT, TEXT, BOOLEAN) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.field_data_type(TEXT, SMALLINT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.enum_value_list(JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.effective_enum_values(TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.effective_enum_default(TEXT, TEXT, JSONB) FROM PUBLIC;
-- enum_value_list with them: both effective_* functions call it.
GRANT EXECUTE ON FUNCTION common.enum_value_list(JSONB) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.effective_enum_values(TEXT, JSONB) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.effective_enum_default(TEXT, TEXT, JSONB) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.is_nullable(TEXT) FROM PUBLIC;
-- Grant is_nullable to semantius_user: it is called directly (e.g. in get_schema's required-fields
-- query and the field DDL triggers) in the inserting user's context, so semantius_user needs EXECUTE.
GRANT EXECUTE ON FUNCTION common.is_nullable(TEXT) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.format_to_json_type(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.field_json_type(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.quote_default_value(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_is_current_user_default(TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_date_token_default(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_column_default(TEXT, TEXT, TEXT, JSONB, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_unique_predicate(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_index_name_free(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_drop_own_index(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_required_test(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_required_check_expr(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_constraint_exists(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_relation_has_rows(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_field_has_missing(fields, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_required_default_ok(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_add_required_check(fields, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_drop_required_check(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_required_skip_reason(fields, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_check_enum_values_cover_rows(fields, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_replace_enum_check(fields, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.validate_required_delete_mode() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_platform_insert_breaks(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.validate_required_platform_insert() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_default_token_misplaced(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.validate_current_user_default() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_date_word_misplaced(fields) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.validate_date_word_default() FROM PUBLIC;
-- A required check runs this function as the writer, so the request role needs it.
-- All it can do is raise.
REVOKE EXECUTE ON FUNCTION common.dd_raise_required(OID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_raise_required(OID, TEXT) TO semantius_user;

-- On an upgrade the data dictionary triggers already run as semantius_owner, while a function
-- new in this file stays owned by the installer until 9900_owner_hardening.sql runs last.
-- A .jsonc file in between fires those triggers, which would be refused these helpers.
-- On a fresh install the triggers run as the installer throughout. semantius_owner can
-- exist there all the same: CREATE EXTENSION creates it before migrate() runs, and so
-- does an earlier install into another database of the cluster.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'semantius_owner') THEN
        GRANT EXECUTE ON FUNCTION
            common.dd_unique_predicate(fields),
            common.dd_index_name_free(TEXT, TEXT, TEXT, TEXT),
            common.dd_drop_own_index(TEXT, TEXT),
            common.dd_is_current_user_default(TEXT, TEXT, TEXT),
            common.dd_default_token_misplaced(fields),
            common.dd_date_token_default(TEXT, TEXT),
            common.dd_date_word_misplaced(fields),
            common.dd_column_default(TEXT, TEXT, TEXT, JSONB, TEXT, TEXT),
            common.dd_required_test(fields),
            common.dd_required_check_expr(fields),
            common.dd_constraint_exists(TEXT, TEXT),
            common.dd_relation_has_rows(TEXT),
            common.dd_field_has_missing(fields, TEXT),
            common.dd_required_default_ok(fields),
            common.dd_add_required_check(fields, TEXT),
            common.dd_drop_required_check(TEXT, TEXT),
            common.dd_required_skip_reason(fields, TEXT),
            common.dd_platform_insert_breaks(fields),
            common.dd_check_enum_values_cover_rows(fields, TEXT),
            common.dd_replace_enum_check(fields, TEXT),
            common.dd_raise_required(OID, TEXT),
            common.dd_privileged_session(),
            common.dd_is_a_subtypes(TEXT),
            common.dd_record_ref(TEXT, TEXT),
            common.dd_record_ref_split(TEXT),
            common.dd_record_ref_canonical(TEXT),
            common.dd_ref_like(TEXT),
            common.dd_attach_targets(TEXT, BOOLEAN),
            common.dd_attach_case_sql(TEXT, TEXT, TEXT),
            common.dd_policy_caller_term(TEXT, TEXT),
            common.dd_select_rule_fields_changed(JSONB),
            common.dd_attach_change_sql(TEXT, TEXT),
            common.dd_reference_lookup(TEXT, TEXT, TEXT, TEXT, BOOLEAN),
            common.dd_key_type(TEXT),
            common.dd_key_cast(TEXT, REGTYPE),
            common.dd_family(TEXT),
            common.dd_id_sequence(TEXT),
            common.dd_id_sequence_sync(TEXT, BOOLEAN),
            common.dd_key_mint_sql(TEXT)
        TO semantius_owner;
    END IF;
END $$;
REVOKE EXECUTE ON FUNCTION common.dd_table_comment(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_field_comment(TEXT, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.create_dd_table() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.create_entity_policies(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.update_dd_table_comment() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.add_dd_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.update_dd_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.delete_dd_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_sync_audit_fks(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_sync_audit_fks_trigger() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.delete_dd_table() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.update_search_vector_column(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.update_table_searchable_flag(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_label_title_to_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_label_title_from_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.apply_field_searchable_change(TEXT[], TEXT[]) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_select_rule_fields_changed(JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.handle_field_searchable_insert() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.handle_field_searchable_update() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.handle_field_searchable_delete() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.enforce_table_searchable_consistency() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.update_table_is_child_flag(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.handle_field_parent_format_change() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.enforce_table_is_child_consistency() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.update_entity_policies() FROM PUBLIC;
