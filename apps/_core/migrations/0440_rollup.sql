-- =====================================================
-- ROLLUP FIELDS
-- =====================================================
-- Repeatable. A rollup field is a field of an ordinary format whose value the
-- database computes over the records of a child entity: sum, min, max, avg or
-- count of a child field, over the child records whose reference or parent
-- field points at the record, or, for an attachable entity and its is_a
-- subtypes, over the records attached to it (attached_to, 0450_attachables.sql),
-- optionally narrowed by a filter. The definition
-- is the fields.rollup object (0130_dd_schema.once.sql, described in its field
-- row in 0150_dd_bootstrap.once.sql); the field's ctype is derived as 'rollup',
-- the one managed marker that does not make a core column (dd_ctype_is_core).
--
-- What this file generates for a rollup, all as the data dictionary owner:
--   * common.rollup_<child>_<link>(), one per (child table, link field), and
--     the statement-level triggers <name>_ins, _upd, _del and _trc on the child
--     table: per statement it locks the parents the statement touched, then one
--     UPDATE recomputes every rollup column using that link for them, and writes
--     a parent only when a value moved.
--   * common.rollup_guard_<parent>() behind the row trigger a_rollup_guard on
--     the parent table: no client can write a rollup column. On INSERT it
--     is the empty aggregate, on UPDATE a changed value is recomputed, so the
--     stored value is the truth whoever wrote the row.
--   * For rollups over attached_to instead of the first item:
--     common.rollup_attached_<parent>(text[]), which recomputes the given
--     parent records, and the triggers rollup_note_ins, _upd, _del and _trc on
--     the tables of the attachable family. They only note which parents a
--     statement touched; the totals move once, at the end of the transaction
--     (0495_rollup_attached.sql has the mechanism and the reason).
--   * The parent's update_<parent>_updated_at and audit_i_u_d triggers carry
--     the rollup columns as ignored columns: a child write that only moves a
--     total is not an edit of the parent record.
--
-- The filter is JsonLogic compiled to SQL by jsonlogic_to_sql_condition
-- (0055_jsonlogic_to_sql.sql), which filter fields share: a fixed subset (and,
-- or, !, !!, ==, ===, !=, !==, <, <=, >, >=, in with a literal list, var
-- naming a column of the child record). Identifiers reach the SQL only after a
-- catalog lookup and through %I, literals only through %L with a cast to the
-- column's catalog type, and everything else is refused when the definition is
-- saved. docs/rollup-fields.md has the rules, docs/jsonlogic-optimization-
-- candidates.md records why this subset exists next to the one interpreter.
--
-- The compiled filter is probed with EXPLAIN when the definition is saved,
-- before anything is generated from it (rollup_sync_field), so a cast that
-- cannot succeed fails there and not at the first child write.
--
-- Everything here binds late (PL/pgSQL), so the generated functions reference
-- the tables of the moment they are built; renames and deletes rebuild or drop
-- them through the triggers at the end of this file.

-- =====================================================
-- Errors
-- =====================================================
-- The messages keep their ${placeholders}: a client fills them from the JSON
-- hint, as docs/error-contract.md describes for every code.
CREATE OR REPLACE FUNCTION common.rollup_refuse(p_code TEXT, p_message TEXT, p_hint JSONB)
RETURNS VOID AS $fn$
BEGIN
    RAISE EXCEPTION USING ERRCODE = p_code, MESSAGE = p_message, HINT = p_hint::text;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_refuse(TEXT, TEXT, JSONB) IS
'Raises a rollup error of the given code with the error contract''s message template and a JSON hint.';

REVOKE EXECUTE ON FUNCTION common.rollup_refuse(TEXT, TEXT, JSONB) FROM PUBLIC;

-- =====================================================
-- Names of the generated objects
-- =====================================================
-- An identifier is cut to 63 bytes silently, and two long names cut to the
-- same 63 bytes would be one function replacing the other without a word. A
-- name that would not fit with its longest suffix (_ins, 4 bytes) is shortened
-- and given 8 characters of the md5 of what it names instead.
CREATE OR REPLACE FUNCTION common.rollup_object_name(p_child TEXT, p_link TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $fn$
    SELECT CASE WHEN length('rollup_' || p_child || '_' || p_link) <= 59
                THEN 'rollup_' || p_child || '_' || p_link
                ELSE 'rollup_' || left(p_child || '_' || p_link, 42) || '_' || left(md5(p_child || '.' || p_link), 8)
           END
$fn$;

COMMENT ON FUNCTION common.rollup_object_name(TEXT, TEXT) IS
'Name of the maintenance function common.rollup_<child>_<link> and the stem of its four triggers; shortened with an md5 tail when the full name would not fit an identifier.';

CREATE OR REPLACE FUNCTION common.rollup_guard_name(p_parent TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $fn$
    SELECT CASE WHEN length('rollup_guard_' || p_parent) <= 59
                THEN 'rollup_guard_' || p_parent
                ELSE 'rollup_guard_' || left(p_parent, 37) || '_' || left(md5(p_parent), 8)
           END
$fn$;

COMMENT ON FUNCTION common.rollup_guard_name(TEXT) IS
'Name of the guard function common.rollup_guard_<parent> behind the a_rollup_guard trigger; shortened with an md5 tail when the full name would not fit an identifier.';

-- It takes a text[], and every other rollup function takes nothing, so a child
-- entity named attached cannot spell the same function.
CREATE OR REPLACE FUNCTION common.rollup_attached_name(p_parent TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $fn$
    SELECT common.rollup_object_name('attached', p_parent)
$fn$;

COMMENT ON FUNCTION common.rollup_attached_name(TEXT) IS
'Name of the function common.rollup_attached_<parent>(text[]) that recomputes the rollups over attached_to of the given parent records; shortened as rollup_object_name does.';

REVOKE EXECUTE ON FUNCTION common.rollup_object_name(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.rollup_guard_name(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.rollup_attached_name(TEXT) FROM PUBLIC;

-- =====================================================
-- Rollups over attached_to
-- =====================================================
-- The one test for "this link is the attached_to of an attachable entity". The
-- name alone does not say it: an entity that is not attachable may have an
-- ordinary field of that name, and a link entity <entity>_links has an
-- attached_to of its own, which names the further records a record is shown on
-- and is not counted.
CREATE OR REPLACE FUNCTION common.rollup_attached_root(p_link_field TEXT)
RETURNS TEXT AS $fn$
    SELECT f.table_name
      FROM common.dd_family_fields(split_part(p_link_field, '.', 1)) f
      JOIN entities e ON e.table_name = f.table_name AND e.attachable
     WHERE f.field_name = split_part(p_link_field, '.', 2)
       AND f.ctype = 'attached_to';
$fn$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_attached_root(TEXT) IS
'The attachable entity whose attached_to the link field <child>.<field> of a rollup is: the child itself, or the root of the family of an is_a child. NULL for every other link field.';

-- The fields a rollup reads from its child, each under the entity that owns
-- it, which for an is_a child can be one it is based on. The rollup itself
-- counts as a field of its entity: while it is being inserted, a rollup that
-- aggregates itself names a field that has no row yet.
CREATE OR REPLACE FUNCTION common.rollup_reads(p_field fields)
RETURNS TABLE (table_name TEXT, field_name TEXT, by_filter BOOLEAN) AS $fn$
    WITH child AS (
        SELECT split_part(p_field.rollup ->> 'link_field', '.', 1) AS name
    ), named AS (
        SELECT p_field.rollup ->> 'value_field' AS name, FALSE AS by_filter
        UNION
        SELECT k, TRUE FROM common.jl_row_keys(p_field.rollup -> 'filter') k
    ), columns AS (
        SELECT f.table_name, f.field_name FROM child CROSS JOIN LATERAL common.dd_family_fields(child.name) f
        UNION
        SELECT p_field.table_name, p_field.field_name
          FROM child CROSS JOIN LATERAL common.dd_ancestors(child.name) a
         WHERE a.table_name = p_field.table_name
    )
    SELECT c.table_name, c.field_name, n.by_filter
      FROM named n
      JOIN columns c ON c.field_name = n.name;
$fn$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_reads(fields) IS
'The fields a rollup reads from its child records: its value field, and with by_filter the columns of its filter, each with the entity that owns the field.';

REVOKE EXECUTE ON FUNCTION common.rollup_attached_root(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.rollup_reads(fields) FROM PUBLIC;

-- Raised from both orders: a rollup over attached_to on an entity that has an
-- is_a subtype, and an is_a subtype of an entity that has such a rollup.
CREATE OR REPLACE FUNCTION common.rollup_refuse_subtype(p_subtype TEXT)
RETURNS VOID AS $fn$
BEGIN
    PERFORM common.rollup_refuse('90249', '${feature} is not available for ${id_type} entity ${table}',
        jsonb_build_object('feature', 'rollup', 'id_type', 'is_a', 'table', p_subtype,
                           'hint', 'An entity with a rollup over attached_to cannot have is_a subtypes.'));
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_refuse_subtype(TEXT) IS
'Raises 90249 for an is_a subtype that meets a rollup over attached_to on the entity it is based on.';

REVOKE EXECUTE ON FUNCTION common.rollup_refuse_subtype(TEXT) FROM PUBLIC;

-- =====================================================
-- The definition, resolved and validated
-- =====================================================
-- The one place that knows the rules of a rollup definition. The BEFORE
-- trigger on fields calls it to refuse a bad definition, and the builders call
-- it to generate from a good one, so the two cannot disagree. Returns NULL for
-- a field without a definition and a JSON record otherwise:
--   table, column            the rollup field
--   child_table, child_rel   the child entity and the relation its records are
--                            read from: its table, or the view of an is_a child
--   attached                 whether the link is attached_to, which holds a
--                            record reference and not a key
--   child_managed, child_exists, parent_rel, parent_key, parent_managed,
--   parent_exists, column_exists
--                            what the builders need to decide whether anything
--                            can be generated yet
--   link_column              the child's reference or parent column, or
--                            attached_to
--   function, value_column   what to aggregate
--   result_ddl_type          the field's type as field_data_type gives it
--   result_cast_type         the parent column's catalog type when the column
--                            exists, else result_ddl_type: the aggregate is
--                            cast to the column, never to fields.precision, or
--                            a scale mismatch would move the value on every
--                            write
--   empty_value              dd_column_default's zero value for the format, or
--                            NULL for a nullable format
--   precision                the precision the field takes (copied from a
--                            number value field)
--   filter_sql               the compiled filter, NULL while the child table
--                            or the field's own column does not exist yet
--   hidden                   whether the child is more restricted than the parent
-- p_old_table and p_old_field are the key the field's row is stored under
-- while an UPDATE validates its new version (zz_validate_rollup_field): the
-- update may rename the field. NULL when p_field is the stored row itself, or
-- a new field.
CREATE OR REPLACE FUNCTION common.rollup_definition(p_field fields, p_old_table TEXT DEFAULT NULL, p_old_field TEXT DEFAULT NULL)
RETURNS JSONB AS $fn$
DECLARE
    c_numeric  CONSTANT TEXT[] := ARRAY['number', 'integer', 'int32', 'int64', 'float', 'double', 'rating'];
    v_def        JSONB := p_field.rollup;
    v_ctx        JSONB := jsonb_build_object('table', p_field.table_name, 'field_name', p_field.field_name);
    v_bad        TEXT;
    v_link       TEXT;
    v_function   TEXT;
    v_value      TEXT;
    v_filter     JSONB;
    v_lf         fields%ROWTYPE;
    v_vf         fields%ROWTYPE;
    v_child      entities%ROWTYPE;
    v_parent     entities%ROWTYPE;
    v_child_rel  TEXT;
    v_parent_rel TEXT;
    v_precision  SMALLINT;
    v_expected   TEXT;
    v_ok         BOOLEAN;
    v_ddl_type   TEXT;
    v_col_type   TEXT;
    v_cast_type  TEXT;
    v_empty      TEXT;
    v_filter_sql TEXT;
    v_hidden     BOOLEAN;
    v_hint       TEXT;
    v_chain      TEXT;
    v_attached   BOOLEAN;
    v_subtype    TEXT;
    v_name       TEXT;
    v_used_by    TEXT;
BEGIN
    -- A definition that is not an object is left to the rollup_is_object CHECK,
    -- which runs after the BEFORE triggers that call this.
    IF v_def IS NULL OR jsonb_typeof(v_def) <> 'object' OR v_def = '{}'::jsonb THEN
        RETURN NULL;
    END IF;

    -- Shape. Every key is known, every value has its type, and the field is
    -- one a rollup can live on.
    SELECT string_agg(k, ', ' ORDER BY k) INTO v_bad
      FROM jsonb_object_keys(v_def) k
     WHERE k NOT IN ('link_field', 'function', 'value_field', 'filter', 'include_hidden_rows');
    IF v_bad IS NOT NULL THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'unknown key ' || v_bad));
    END IF;
    IF jsonb_typeof(v_def -> 'link_field') IS DISTINCT FROM 'string' THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'link_field must be a string <entity>.<field>'));
    END IF;
    IF jsonb_typeof(v_def -> 'function') IS DISTINCT FROM 'string' THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'function must be a string'));
    END IF;
    IF v_def ? 'value_field' AND jsonb_typeof(v_def -> 'value_field') <> 'string' THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'value_field must be a string'));
    END IF;
    IF v_def ? 'filter' AND jsonb_typeof(v_def -> 'filter') NOT IN ('object', 'boolean') THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'filter must be a JsonLogic object or a boolean'));
    END IF;
    IF v_def ? 'include_hidden_rows' AND jsonb_typeof(v_def -> 'include_hidden_rows') <> 'boolean' THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'include_hidden_rows must be a boolean'));
    END IF;
    IF p_field.is_pk THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'the key of an entity cannot be a rollup'));
    END IF;
    IF common.dd_ctype_is_core(p_field.ctype) THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'a core field (ctype ' || p_field.ctype || ') cannot be a rollup'));
    END IF;
    -- One derivation per field: a computed rule would run after the guard and
    -- overwrite the aggregate (the other direction is 90907).
    IF p_field.ctype = 'computed' THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'a computed field cannot be a rollup'));
    END IF;
    IF common.dd_is_fk_format(p_field.format) THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
                              v_ctx || jsonb_build_object('problem', 'a reference or parent field cannot be a rollup'));
    END IF;

    v_link     := v_def ->> 'link_field';
    v_function := v_def ->> 'function';
    v_value    := COALESCE(v_def ->> 'value_field', '');
    v_filter   := v_def -> 'filter';

    -- The link: a reference or parent field of another entity that points here,
    -- or the attached_to of an attachable entity, which can name a record of
    -- any of its targets. The child is the entity the definition names; the
    -- field may belong to one it is based on.
    IF v_link ~ '^[a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*$' THEN
        SELECT * INTO v_child FROM entities WHERE table_name = split_part(v_link, '.', 1);
        SELECT f.* INTO v_lf FROM common.dd_family_fields(v_child.table_name) f
         WHERE f.field_name = split_part(v_link, '.', 2);
    END IF;
    v_attached := common.rollup_attached_root(v_link) IS NOT NULL;
    IF v_lf.field_name IS NULL
       OR NOT (v_attached
               OR (common.dd_is_fk_format(v_lf.format)
                   AND common.dd_reference_target(v_lf.reference_table) = p_field.table_name)) THEN
        PERFORM common.rollup_refuse('90262',
            'Rollup ${field_name} on ${table}: link_field ${link_field} must name a reference or parent field of another entity that points at ${table}, or the attached_to of an attachable entity',
            v_ctx || jsonb_build_object('link_field', v_link));
    END IF;
    SELECT * INTO v_parent FROM entities WHERE table_name = p_field.table_name;
    -- The records of an is_a or has_a entity are spread over several tables.
    -- The triggers of a reference or parent link see the write of one table,
    -- so the child cannot be one. A rollup over attached_to reads the whole
    -- record at the end of the transaction, so an is_a child works; a has_a
    -- child would count a record once for the base and once for each extension.
    -- The parent cannot be one at all: the total is written to one table, past
    -- the rules of the other levels.
    IF v_child.id_type = 'has_a' OR (v_child.id_type = 'is_a' AND NOT v_attached) THEN
        PERFORM common.rollup_refuse('90249', '${feature} is not available for ${id_type} entity ${table}',
            jsonb_build_object('feature', 'rollup', 'id_type', v_child.id_type, 'table', v_child.table_name));
    END IF;
    IF v_parent.id_type IN ('is_a', 'has_a') THEN
        PERFORM common.rollup_refuse('90249', '${feature} is not available for ${id_type} entity ${table}',
            jsonb_build_object('feature', 'rollup', 'id_type', v_parent.id_type, 'table', v_parent.table_name));
    END IF;
    -- For the same reason the parent has no is_a subtypes: the rules of a
    -- subtype would not run when a total of its record moves, and a rule that
    -- refuses the request while approvals are open is what such a total is for.
    -- zz_rollup_subtype_guard refuses the other order.
    IF v_attached THEN
        SELECT min(s.table_name) INTO v_subtype FROM common.dd_is_a_subtypes(v_parent.table_name) s;
        IF v_subtype IS NOT NULL THEN
            PERFORM common.rollup_refuse_subtype(v_subtype);
        END IF;
    END IF;
    -- The entity's own name: the table, or for an is_a child its view.
    v_child_rel  := v_child.table_name;

    -- The maintenance function of a link is common.rollup_<child>_<link> and
    -- the guard of a parent common.rollup_guard_<parent>. A child entity named
    -- guard spells, with its link field, the guard of the entity named like
    -- that field, and the builders replace whatever carries a name. So a
    -- definition whose function would take the name of a guard, or whose
    -- parent's guard would take the name of a function, is refused.
    IF EXISTS (SELECT 1 FROM entities e
                WHERE common.rollup_guard_name(e.table_name) = common.rollup_object_name(v_child.table_name, v_lf.field_name))
       OR EXISTS (SELECT 1 FROM fields f
                   WHERE f.rollup <> '{}'::jsonb
                     AND common.rollup_object_name(split_part(f.rollup ->> 'link_field', '.', 1),
                                            split_part(f.rollup ->> 'link_field', '.', 2))
                         = common.rollup_guard_name(p_field.table_name)) THEN
        PERFORM common.rollup_refuse('90280',
            'Rollup ${field_name} on ${table}: the function of link_field ${link_field} and the guard of a rollup parent would carry one name',
            v_ctx || jsonb_build_object('link_field', v_link));
    END IF;

    -- A function name too long for an identifier keeps 42 characters and 8 hex
    -- digits of md5 (rollup_object_name), 32 bits, so two long links can share
    -- it, and the builder of the second would drop the first one's function and
    -- triggers with CASCADE. A name that is not shortened can equal a shortened
    -- one as well: a 58-character name is the length of a shortened name. So
    -- every function name that a rollup over another link already uses is
    -- refused, as 90274 refuses an index name that is taken. used_by is the
    -- first such rollup field. Rollups over the same link share their function
    -- by design and do not count, and neither does the field's own stored row:
    -- while an update changes the field's link, that row still names the old
    -- one, and it is found by its old key, since the same update may rename the
    -- field.
    v_name := common.rollup_object_name(v_child.table_name, v_lf.field_name);
    SELECT f.table_name || '.' || f.field_name INTO v_used_by
      FROM fields f
     WHERE f.rollup <> '{}'::jsonb
       AND jsonb_typeof(f.rollup -> 'link_field') = 'string'
       AND (f.table_name, f.field_name) IS DISTINCT FROM
           (COALESCE(p_old_table, p_field.table_name), COALESCE(p_old_field, p_field.field_name))
       AND (split_part(f.rollup ->> 'link_field', '.', 1), split_part(f.rollup ->> 'link_field', '.', 2))
           IS DISTINCT FROM (v_child.table_name, v_lf.field_name)
       AND common.rollup_object_name(split_part(f.rollup ->> 'link_field', '.', 1),
                              split_part(f.rollup ->> 'link_field', '.', 2)) = v_name
     ORDER BY f.table_name, f.field_name
     LIMIT 1;
    IF v_used_by IS NOT NULL THEN
        PERFORM common.rollup_refuse('90281',
            'Rollup ${field_name} on ${table}: the function name ${name} is already used by ${used_by}',
            v_ctx || jsonb_build_object('name', v_name, 'used_by', v_used_by,
                                        'hint', 'Rename the child entity or the link field.'));
    END IF;
    v_parent_rel := common.dd_relation(v_parent.table_name, v_parent.id_type);

    IF v_function NOT IN ('sum', 'min', 'max', 'avg', 'count') THEN
        PERFORM common.rollup_refuse('90263', 'Rollup ${field_name} on ${table}: function ${function} is not one of sum, min, max, avg, count',
            v_ctx || jsonb_build_object('function', v_function));
    END IF;

    -- The value: a field of the child that the function can aggregate. sum and
    -- avg need a number; min and max also order text, dates and timestamps.
    -- Keys, booleans, times, durations, UUIDs, binaries and JSON are refused:
    -- nothing a rollup column could hold comes out of them.
    IF v_function = 'count' THEN
        IF v_value <> '' THEN
            PERFORM common.rollup_refuse('90264',
                'Rollup ${field_name} on ${table}: value_field ${value_field} must name a field of ${link_table} that ${function} can aggregate',
                v_ctx || jsonb_build_object('value_field', v_value, 'link_table', v_child.table_name, 'function', v_function,
                                            'problem', 'count takes no value_field'));
        END IF;
    ELSE
        IF v_value <> '' THEN
            SELECT f.* INTO v_vf FROM common.dd_family_fields(v_child.table_name) f WHERE f.field_name = v_value;
            -- A field that sums itself (a tree's subtree total) names a value
            -- field that is not in fields yet while it is being inserted: it is
            -- this field, and the cycle rule below is the one to answer.
            IF NOT FOUND AND v_child.table_name = p_field.table_name AND v_value = p_field.field_name THEN
                v_vf := p_field;
            END IF;
        END IF;
        v_ok := v_vf.field_name IS NOT NULL
                AND (v_vf.format = ANY (c_numeric)
                     OR (v_function IN ('min', 'max')
                         AND (common.format_to_data_type(v_vf.format) = 'TEXT' OR v_vf.format IN ('date', 'date-time'))));
        IF NOT v_ok THEN
            PERFORM common.rollup_refuse('90264',
                'Rollup ${field_name} on ${table}: value_field ${value_field} must name a field of ${link_table} that ${function} can aggregate',
                v_ctx || jsonb_build_object('value_field', v_value, 'link_table', v_child.table_name, 'function', v_function,
                                            'problem', CASE WHEN v_value = '' THEN 'value_field is required'
                                                            WHEN v_vf.field_name IS NULL THEN 'no such field'
                                                            ELSE v_function || ' cannot aggregate a ' || v_vf.format || ' field' END));
        END IF;
    END IF;

    -- Decimal places follow the value field: a sum of amounts with three
    -- decimals has three decimals. An avg over integers keeps the field's own.
    v_precision := CASE WHEN v_function <> 'count' AND v_vf.format = 'number' THEN v_vf."precision"
                        ELSE p_field."precision" END;

    -- The result type is the field's format, which has to fit: count is an
    -- integer whatever the base, sum stays numeric, avg is fractional, and min
    -- or max take the value's own type (compared as column types, so email over
    -- text passes while date over date-time does not).
    CASE v_function
        WHEN 'count' THEN
            v_ok := p_field.format IN ('int32', 'int64', 'integer', 'number');
            v_expected := 'int64';
        WHEN 'sum' THEN
            v_ok := p_field.format = ANY (c_numeric);
            v_expected := 'number';
        WHEN 'avg' THEN
            v_ok := p_field.format IN ('number', 'float', 'double');
            v_expected := 'number';
        ELSE
            v_ok := common.field_data_type(p_field.format, v_precision, '') = common.field_data_type(v_vf.format, v_vf."precision", '');
            v_expected := v_vf.format;
    END CASE;
    IF NOT v_ok THEN
        PERFORM common.rollup_refuse('90268',
            'Rollup ${field_name} on ${table}: format ${format} does not fit ${function}; use ${expected_format}',
            v_ctx || jsonb_build_object('format', p_field.format, 'function', v_function,
                                        'expected_format', v_expected, 'value_field', v_value));
    END IF;

    -- A value that is itself a rollup is fine (a total of totals); a value whose
    -- chain of rollups comes back to this field would recompute forever. A
    -- chain that comes back through a filter column is refused as well once one
    -- of its links is attached_to: rollups over reference and parent fields
    -- recompute inside the statement that wrote the child, so a loop among them
    -- ends at PostgreSQL's stack limit, while a loop that passes the end of the
    -- transaction starts anew each round, and the commit would never return.
    -- KNOWN GAP: the walk follows rollups only. The rules of computed fields are
    -- not read, so a loop in which one total reaches the next through a computed
    -- field is not found, and with an attached_to link it is the loop whose
    -- commit does not return.
    WITH RECURSIVE walk(table_name, field_name, attached, by_filter, path) AS (
        SELECT r.table_name, r.field_name, v_attached, r.by_filter,
               ARRAY[p_field.table_name || '.' || p_field.field_name, r.table_name || '.' || r.field_name]
          FROM common.rollup_reads(p_field) r
        UNION ALL
        SELECT r.table_name, r.field_name,
               w.attached OR common.rollup_attached_root(f.rollup ->> 'link_field') IS NOT NULL,
               w.by_filter OR r.by_filter,
               w.path || (r.table_name || '.' || r.field_name)
          FROM walk w
          JOIN fields f ON f.table_name = w.table_name AND f.field_name = w.field_name AND f.rollup <> '{}'::jsonb
         CROSS JOIN LATERAL common.rollup_reads(f) r
         WHERE w.path[cardinality(w.path)] <> ALL (w.path[:cardinality(w.path) - 1])
           AND cardinality(w.path) <= 34
    )
    SELECT array_to_string(w.path, ' -> ') INTO v_chain
      FROM walk w
     WHERE (w.path[cardinality(w.path)] = w.path[1] OR cardinality(w.path) > 34)
       AND (w.attached OR NOT w.by_filter)
     ORDER BY cardinality(w.path), w.path
     LIMIT 1;
    IF v_chain IS NOT NULL THEN
        PERFORM common.rollup_refuse('90267', 'Rollup ${field_name} on ${table} depends on itself through ${chain}',
            v_ctx || jsonb_build_object('chain', v_chain));
    END IF;

    -- The aggregate is computed as the owner over every child record and shown
    -- to every reader of the parent. When the child is more restricted than the
    -- parent (its own select_rule, or another view permission, which may be
    -- narrower) that shows readers an aggregate over records their row
    -- security hides, a capability the access-checked set_record never had, so
    -- it takes the administrator's explicit yes in the definition. A record
    -- attached to the parent always does: who sees it is decided by the
    -- select_rule of the attachable entity, which for an is_a child is its
    -- root's and does not show on the child.
    v_hidden := v_attached OR v_child.select_rule <> '{}'::jsonb OR v_child.view_permission <> v_parent.view_permission;
    IF v_hidden AND COALESCE((v_def ->> 'include_hidden_rows')::boolean, FALSE) IS NOT TRUE THEN
        PERFORM common.rollup_refuse('90269',
            'Rollup ${field_name} on ${table} aggregates rows of ${link_table} that readers of ${table} may not see; set include_hidden_rows to accept that',
            v_ctx || jsonb_build_object('link_table', v_child.table_name));
    END IF;

    -- The column may not exist yet: this runs from the BEFORE trigger that
    -- validates a new field, and from the AFTER trigger of one row of a
    -- multi-row INSERT while the later rows' columns are still to come. The
    -- builders leave such a rollup out until its own row's trigger fires.
    v_ddl_type := common.field_data_type(p_field.format, v_precision, '');
    SELECT pg_catalog.format_type(a.atttypid, a.atttypmod) INTO v_col_type
      FROM pg_catalog.pg_attribute a
     WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', v_parent_rel))
       AND a.attname = p_field.field_name
       AND a.attnum > 0
       AND NOT a.attisdropped;
    v_cast_type := COALESCE(v_col_type, v_ddl_type);
    v_empty := common.dd_column_default(p_field.format, '', p_field.input_type, p_field.enum_values, v_ddl_type);

    -- The filter is compiled against the child's columns as they stand, so only
    -- once the field's own column exists. In a multi-row INSERT of fields every
    -- row's BEFORE triggers run first; the AFTER triggers then fire row by row,
    -- each row's in name order. The own column therefore exists exactly when
    -- this row's add_field_trigger has run, and then every earlier row's column
    -- exists and no later row's does: a filter may name a field created earlier
    -- in the same statement, as link_field and value_field may, and is refused
    -- for one created later. zz_rollup_field_change compiles it at that point,
    -- through rollup_sync_field, which is why its name must keep sorting after
    -- add_field_trigger. Until then filter_sql is NULL while column_exists is
    -- false, and the builders leave the rollup out, so no aggregate is ever
    -- built without its filter. An unmanaged parent never gets its column from
    -- the data dictionary, so its filter is compiled when the field is saved.
    IF v_child.managed AND pg_catalog.to_regclass(format('public.%I', v_child_rel)) IS NOT NULL
       AND (v_col_type IS NOT NULL OR NOT v_parent.managed) THEN
        BEGIN
            v_filter_sql := common.jsonlogic_to_sql_condition(v_filter, v_child_rel, 'c', v_ctx);
        EXCEPTION
            WHEN SQLSTATE '90927' THEN
                GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT;
                PERFORM common.rollup_refuse('90265',
                    'Rollup ${field_name} on ${table}: the filter cannot be compiled: ${problem}',
                    common.jl_error_hint(v_hint, v_ctx)::jsonb);
        END;
    END IF;

    RETURN jsonb_build_object(
        'table',            p_field.table_name,
        'column',           p_field.field_name,
        'child_table',      v_child.table_name,
        'child_rel',        v_child_rel,
        'child_managed',    v_child.managed,
        'child_exists',     pg_catalog.to_regclass(format('public.%I', v_child_rel)) IS NOT NULL,
        'link_column',      v_lf.field_name,
        'attached',         v_attached,
        'parent_rel',       v_parent_rel,
        'parent_key',       v_parent.id_column,
        'parent_managed',   v_parent.managed,
        'parent_exists',    pg_catalog.to_regclass(format('public.%I', v_parent_rel)) IS NOT NULL,
        'column_exists',    v_col_type IS NOT NULL,
        'function',         v_function,
        'value_column',     NULLIF(v_value, ''),
        'result_ddl_type',  v_ddl_type,
        'result_cast_type', v_cast_type,
        'empty_value',      v_empty,
        'precision',        v_precision,
        'filter_sql',       v_filter_sql,
        'hidden',           v_hidden);
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_definition(fields, TEXT, TEXT) IS
'Validates a field''s rollup definition (90261-90269, 90249, 90280, 90281) and resolves it: child and parent relations, link and value columns, function, result type, empty value, copied precision and the compiled filter. NULL for a field without a definition. The one authority for both the fields trigger and the builders. p_old_table and p_old_field name the stored row an UPDATE replaces, which the 90281 check leaves out.';

REVOKE EXECUTE ON FUNCTION common.rollup_definition(fields, TEXT, TEXT) FROM PUBLIC;

-- The builders run after validation, and during a cascade that is deleting
-- the child or its fields a definition may no longer resolve. That is not an
-- error to raise from a rebuild: the rollup is on its way out or being
-- re-validated elsewhere, so the builders leave it out.
CREATE OR REPLACE FUNCTION common.rollup_definition_or_null(p_field fields)
RETURNS JSONB AS $fn$
BEGIN
    RETURN common.rollup_definition(p_field);
EXCEPTION
    WHEN SQLSTATE '90000' THEN
        RETURN NULL;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_definition_or_null(fields) IS
'rollup_definition for the builders: NULL instead of a rollup error, for a definition that no longer resolves while a cascade removes what it names.';

REVOKE EXECUTE ON FUNCTION common.rollup_definition_or_null(fields) FROM PUBLIC;

-- =====================================================
-- The aggregate expression
-- =====================================================
-- One expression for the three places that compute a value: the maintenance
-- function, the guard and the backfill. p_key_expr is the SQL that yields the
-- parent key (k.key, NEW.id, p2.id).
CREATE OR REPLACE FUNCTION common.rollup_value_sql(p_def JSONB, p_key_expr TEXT)
RETURNS TEXT AS $fn$
DECLARE
    v_value TEXT;
    v_agg   TEXT;
    v_inner TEXT;
    v_link  TEXT := p_key_expr;
BEGIN
    -- attached_to holds the record reference <parent>:<key>. The collation is
    -- named because a Typed Id or Typed Number key is COLLATE "C", which the
    -- reference would inherit, and the index of attached_to could not be used.
    IF (p_def ->> 'attached')::boolean THEN
        v_link := format('(%L || %s) COLLATE "default"', (p_def ->> 'table') || ':', p_key_expr);
    END IF;
    IF p_def ->> 'function' = 'count' THEN
        v_agg := 'count(*)';
    ELSE
        -- sum and avg are computed in numeric whatever the value column is, so
        -- an integer sum cannot overflow and a float sum is exact before it is
        -- cast to the column.
        v_value := format('c.%I', p_def ->> 'value_column');
        IF p_def ->> 'function' IN ('sum', 'avg') THEN
            v_value := v_value || '::numeric';
        END IF;
        v_agg := format('%s(%s)', p_def ->> 'function', v_value);
    END IF;
    v_inner := format('(SELECT %s FROM public.%I c WHERE c.%I = %s AND (%s))',
                      v_agg, p_def ->> 'child_rel', p_def ->> 'link_column', v_link,
                      COALESCE(p_def ->> 'filter_sql', 'TRUE'));
    IF p_def ->> 'empty_value' IS NOT NULL THEN
        v_inner := format('COALESCE(%s, %s)', v_inner, p_def ->> 'empty_value');
    END IF;
    RETURN format('(%s)::%s', v_inner, p_def ->> 'result_cast_type');
END;
$fn$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_value_sql(JSONB, TEXT) IS
'The SQL expression that computes a rollup''s value for the parent key p_key_expr yields: the aggregate over the child records with the compiled filter, the empty value for no records, cast to the parent column''s type.';

REVOKE EXECUTE ON FUNCTION common.rollup_value_sql(JSONB, TEXT) FROM PUBLIC;

-- The body goes through dd_generated_body (0160_dd_functions.sql), like
-- every generated body: a filter literal cannot end it early inside the
-- EXECUTE that creates the function, and it names the generator that built it.
CREATE OR REPLACE FUNCTION common.rollup_create_function(p_name TEXT, p_generator TEXT, p_body TEXT)
RETURNS VOID AS $fn$
BEGIN
    EXECUTE format('CREATE FUNCTION common.%I() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS %s',
                   p_name, common.dd_generated_body(p_generator, p_body));
    EXECUTE format('REVOKE EXECUTE ON FUNCTION common.%I() FROM PUBLIC', p_name);
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_create_function(TEXT, TEXT, TEXT) IS
'Creates a generated SECURITY DEFINER trigger function in common from its PL/pgSQL body, wrapped by dd_generated_body so no literal in it can end the body early and the body names the generator that built it.';

REVOKE EXECUTE ON FUNCTION common.rollup_create_function(TEXT, TEXT, TEXT) FROM PUBLIC;

-- The two statements that bring the rollup columns of some parent records up to
-- date: lock them in key order, then write those whose value moved. p_keys is
-- the query that yields the parent keys. Why the lock is a statement of its own
-- is told at rollup_build_link.
--
-- The statements are assembled by concatenation, not through a second format():
-- the compiled filter may hold a % in a literal.
CREATE OR REPLACE FUNCTION common.rollup_write_sql(p_defs JSONB[], p_keys TEXT)
RETURNS TEXT AS $fn$
DECLARE
    v_parent  TEXT := p_defs[1] ->> 'parent_rel';
    v_key     TEXT := p_defs[1] ->> 'parent_key';
    v_sets    TEXT;
    v_sels    TEXT;
    v_tuple_p TEXT;
    v_tuple_s TEXT;
BEGIN
    SELECT string_agg(format('%I = s.%I', d ->> 'column', d ->> 'column'), ', ' ORDER BY i),
           string_agg(format('%s AS %I', common.rollup_value_sql(d, 'k.key'), d ->> 'column'), ', ' ORDER BY i),
           '(' || string_agg(format('p.%I', d ->> 'column'), ', ' ORDER BY i) || ')',
           '(' || string_agg(format('s.%I', d ->> 'column'), ', ' ORDER BY i) || ')'
      INTO v_sets, v_sels, v_tuple_p, v_tuple_s
      FROM unnest(p_defs) WITH ORDINALITY AS t(d, i);
    RETURN format('PERFORM 1 FROM public.%I p WHERE p.%I IN (', v_parent, v_key) || p_keys
        || format(') ORDER BY p.%I FOR NO KEY UPDATE', v_key)
        || E';\n        '
        || format('UPDATE public.%I p SET %s FROM (SELECT k.key, %s FROM (', v_parent, v_sets, v_sels) || p_keys
        || format(') k(key)) s WHERE p.%I = s.key AND %s IS DISTINCT FROM %s', v_key, v_tuple_p, v_tuple_s);
END;
$fn$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_write_sql(JSONB[], TEXT) IS
'The statements of a generated rollup function that lock the parent records whose keys p_keys selects, in key order, and write the given rollup columns of one parent entity where a value moved.';

REVOKE EXECUTE ON FUNCTION common.rollup_write_sql(JSONB[], TEXT) FROM PUBLIC;

-- =====================================================
-- The maintenance function and its triggers on the child
-- =====================================================
-- One function per (child table, link field), handling every rollup column
-- that aggregates through that link, so a child statement writes each parent
-- once. Statement level with transition tables: a bulk insert of a thousand
-- lines of one order recomputes the order once, and a statement that moved no
-- aggregate writes nothing (IS DISTINCT FROM over the row of rollup columns).
-- One function behind four triggers, each with its own REFERENCING clause,
-- because a trigger with transition tables is defined for one event only
-- (queue_build_record_json, 0340_queue.sql, has the same shape). Only the
-- branch for the firing event is ever planned, so the DELETE branch never
-- names new_rows and the INSERT branch never names old_rows.
--
-- The parents are locked in a statement of their own, before the UPDATE reads the
-- children, because the aggregate has to see the writer ahead. An UPDATE that
-- waits for a row lock keeps the value it computed from its snapshot, which could
-- not see the other writer's children, and rechecks IS DISTINCT FROM against the
-- row that writer committed. Two inserts under a count, or two that add the same
-- amount, compute the same value, so the second skips the row, the guard never
-- runs, and its children are never counted. Locked first, the UPDATE takes its
-- snapshot after every writer ahead of it has committed. Key order makes two
-- statements through this link over the same parents queue rather than deadlock.
-- It orders only this one step, so a second link to the same parent table, or a
-- tree's climb to the next parent, can still deadlock with another writer;
-- PostgreSQL aborts one, which changes nothing, so the totals stay right. The lock
-- cannot be skipped when a total looks unchanged: a writer inserting 3 under a max
-- of 10 sees no change while another deletes the 10 without seeing the 3.
-- pgdocker/pg-rollup-race.sh pins this, since the pgTAP suite runs in one session.
CREATE OR REPLACE FUNCTION common.rollup_build_link(p_child TEXT, p_link TEXT)
RETURNS VOID AS $fn$
DECLARE
    v_fn      TEXT := common.rollup_object_name(p_child, p_link);
    v_f       fields%ROWTYPE;
    v_def     JSONB;
    v_defs    JSONB[] := ARRAY[]::JSONB[];
    v_rel     TEXT;
    v_parent  TEXT;
    v_cols    TEXT;
    v_ins     TEXT;
    v_del     TEXT;
BEGIN
    EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', v_fn);

    -- A rollup over attached_to has no function of its own per link: triggers
    -- of one fixed function note the parents, and the parent's function
    -- (rollup_build_guard) recomputes them. By the name of the field, not by
    -- rollup_attached_root, since the child may already be gone.
    IF p_link = 'attached_to' THEN
        PERFORM common.rollup_sync_attached_triggers();
        IF common.rollup_attached_root(p_child || '.' || p_link) IS NOT NULL THEN
            RETURN;
        END IF;
    END IF;

    FOR v_f IN
        SELECT f.* FROM fields f
         WHERE f.rollup <> '{}'::jsonb
           AND f.rollup ->> 'link_field' = p_child || '.' || p_link
         ORDER BY f.field_order, f.field_name
    LOOP
        v_def := common.rollup_definition_or_null(v_f);
        CONTINUE WHEN v_def IS NULL
                   OR NOT (v_def ->> 'child_managed')::boolean  OR NOT (v_def ->> 'child_exists')::boolean
                   OR NOT (v_def ->> 'parent_managed')::boolean OR NOT (v_def ->> 'parent_exists')::boolean
                   OR NOT (v_def ->> 'column_exists')::boolean;
        v_defs := v_defs || v_def;
    END LOOP;
    IF cardinality(v_defs) = 0 THEN
        RETURN;
    END IF;

    v_rel    := v_defs[1] ->> 'child_rel';
    v_parent := v_defs[1] ->> 'parent_rel';
    SELECT string_agg(d ->> 'column', ', ' ORDER BY i) INTO v_cols
      FROM unnest(v_defs) WITH ORDINALITY AS t(d, i);
    v_ins    := format('SELECT DISTINCT n.%I FROM new_rows n WHERE n.%I IS NOT NULL', p_link, p_link);
    v_del    := format('SELECT DISTINCT o.%I FROM old_rows o WHERE o.%I IS NOT NULL', p_link, p_link);

    -- A statement trigger fires for a statement that touched no rows, and the
    -- parent UPDATE below is itself such a statement when no value moved; on a
    -- self-referencing table (a tree) it fires this very function. An empty
    -- transition table therefore returns at once: that is what ends the climb
    -- at the root, and what keeps a no-op from running forever.
    PERFORM common.rollup_create_function(v_fn, 'rollup_build_link', format($B$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NOT EXISTS (SELECT 1 FROM new_rows) THEN RETURN NULL; END IF;
        %s;
    ELSIF TG_OP = 'UPDATE' THEN
        IF NOT EXISTS (SELECT 1 FROM new_rows) THEN RETURN NULL; END IF;
        %s;
    ELSIF TG_OP = 'DELETE' THEN
        IF NOT EXISTS (SELECT 1 FROM old_rows) THEN RETURN NULL; END IF;
        %s;
    ELSE
        %s;
    END IF;
    RETURN NULL;
END;
$B$, common.rollup_write_sql(v_defs, v_ins),
     common.rollup_write_sql(v_defs, v_ins || ' UNION ' || v_del),
     common.rollup_write_sql(v_defs, v_del),
     common.rollup_write_sql(v_defs, format('SELECT p2.%I FROM public.%I p2', v_defs[1] ->> 'parent_key', v_parent))));

    EXECUTE format('COMMENT ON FUNCTION common.%I() IS %L', v_fn,
        format('Statement-level trigger function on %s: locks the parent records a statement touched (every parent after TRUNCATE) in key order, then recomputes for them the rollup columns %s of %s that aggregate over %s.%s.',
               v_rel, v_cols, v_parent, p_child, p_link));
    EXECUTE format('CREATE TRIGGER %I AFTER INSERT ON public.%I REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION common.%I()',
                   v_fn || '_ins', v_rel, v_fn);
    EXECUTE format('CREATE TRIGGER %I AFTER UPDATE ON public.%I REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION common.%I()',
                   v_fn || '_upd', v_rel, v_fn);
    EXECUTE format('CREATE TRIGGER %I AFTER DELETE ON public.%I REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION common.%I()',
                   v_fn || '_del', v_rel, v_fn);
    EXECUTE format('CREATE TRIGGER %I AFTER TRUNCATE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION common.%I()',
                   v_fn || '_trc', v_rel, v_fn);
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_build_link(TEXT, TEXT) IS
'Drops and, when any rollup still aggregates through the link field p_child.p_link between managed tables, regenerates common.rollup_<child>_<link>() and its four statement-level triggers on the child table. For the attached_to of an attachable entity it installs the triggers of common.rollup_note instead (rollup_sync_attached_triggers).';

REVOKE EXECUTE ON FUNCTION common.rollup_build_link(TEXT, TEXT) FROM PUBLIC;

-- The triggers rollup_note_ins, _upd, _del and _trc of common.rollup_note
-- (0495_rollup_attached.sql) sit on every table a counted record is stored in:
-- for a rollup over approval_tasks the tables of approval_tasks and of the
-- entities it is based on. A subtype below it needs none, since each of its
-- records has a row in all of those. The arguments are the key column, the root
-- table to look attached_to up in ('' on the root itself) and the parent
-- entities to note.
--
-- Computed for all attachable entities at once and compared with what is
-- installed, so a caller need not know which family a change concerns, and a
-- table whose triggers are right already is not locked.
CREATE OR REPLACE FUNCTION common.rollup_sync_attached_triggers()
RETURNS VOID AS $fn$
DECLARE
    v_args TEXT;
    r      RECORD;
BEGIN
    FOR r IN
        WITH wanted AS (
            SELECT common.dd_relation(e.table_name, e.id_type) AS rel,
                   ARRAY[e.id_column, CASE WHEN a.depth = 0 THEN '' ELSE x.root END]
                   || array_agg(DISTINCT f.table_name ORDER BY f.table_name) AS args
              FROM fields f
             CROSS JOIN LATERAL (SELECT common.rollup_attached_root(f.rollup ->> 'link_field') AS root) x
             CROSS JOIN LATERAL common.dd_ancestors(split_part(f.rollup ->> 'link_field', '.', 1)) a
              JOIN entities e ON e.table_name = a.table_name
             WHERE f.rollup <> '{}'::jsonb
               AND x.root IS NOT NULL
               AND pg_catalog.to_regclass(format('public.%I', common.dd_relation(e.table_name, e.id_type))) IS NOT NULL
             GROUP BY e.table_name, e.id_type, e.id_column, a.depth, x.root
        ), installed AS (
            -- tgargs holds the arguments, each ended by a zero byte.
            SELECT c.relname::text AS rel, pg_catalog.encode(t.tgargs, 'escape') AS args
              FROM pg_catalog.pg_trigger t
              JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
             WHERE t.tgfoid = pg_catalog.to_regproc('common.rollup_note')
               AND t.tgname = 'rollup_note_ins'
        )
        SELECT rel, w.args
          FROM wanted w
          FULL JOIN installed i USING (rel)
         WHERE array_to_string(w.args, '\000') || '\000' IS DISTINCT FROM i.args
         ORDER BY rel
    LOOP
        IF r.args IS NULL THEN
            EXECUTE format('DROP TRIGGER IF EXISTS rollup_note_ins ON public.%I', r.rel);
            EXECUTE format('DROP TRIGGER IF EXISTS rollup_note_upd ON public.%I', r.rel);
            EXECUTE format('DROP TRIGGER IF EXISTS rollup_note_del ON public.%I', r.rel);
            EXECUTE format('DROP TRIGGER IF EXISTS rollup_note_trc ON public.%I', r.rel);
            CONTINUE;
        END IF;
        SELECT string_agg(quote_literal(x.arg), ', ' ORDER BY x.n) INTO v_args
          FROM unnest(r.args) WITH ORDINALITY AS x(arg, n);
        EXECUTE format('CREATE OR REPLACE TRIGGER rollup_note_ins AFTER INSERT ON public.%I REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION common.rollup_note(%s)', r.rel, v_args);
        EXECUTE format('CREATE OR REPLACE TRIGGER rollup_note_upd AFTER UPDATE ON public.%I REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION common.rollup_note(%s)', r.rel, v_args);
        EXECUTE format('CREATE OR REPLACE TRIGGER rollup_note_del AFTER DELETE ON public.%I REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION common.rollup_note(%s)', r.rel, v_args);
        EXECUTE format('CREATE OR REPLACE TRIGGER rollup_note_trc AFTER TRUNCATE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION common.rollup_note(%s)', r.rel, v_args);
    END LOOP;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_sync_attached_triggers() IS
'Installs, replaces or drops the triggers rollup_note_ins, _upd, _del and _trc of common.rollup_note, so that they sit on exactly the tables that hold records some rollup over attached_to counts, with the parent entities of those rollups as arguments. Tables whose triggers are right are left alone.';

REVOKE EXECUTE ON FUNCTION common.rollup_sync_attached_triggers() FROM PUBLIC;

-- =====================================================
-- The guard and the side effects on the parent
-- =====================================================
-- The guard makes the stored value trustworthy: whoever writes the parent row,
-- a rollup column holds the aggregate. It is SECURITY DEFINER because it reads
-- the child table; as the writing user it would see only the child rows that
-- user's row security allows and store a partial sum. BEFORE INSERT the
-- column is the empty aggregate (no child can reference a key that does not
-- exist yet, and NEW.<key> is not read, so the key may still be unassigned);
-- BEFORE UPDATE a changed value is recomputed, which costs the maintenance
-- function a second computation when a value moves and costs a value a client
-- writes its effect. a_rollup_guard sorts before compute_validate_trigger, so
-- computed fields see the true value.
--
-- The same function keeps the parent's updated_at and audit triggers in step:
-- both take the rollup columns as ignored columns (dd_audit_ignored_columns),
-- so a child write that only moves a total neither bumps updated_at nor logs
-- an audit row, and when the last rollup goes both return to their plain form.
--
-- A rollup over attached_to is recomputed on every UPDATE, whether its value
-- changed or not: the total of a record attached earlier in the transaction is
-- still to come, and the parent's rules, which run next, would judge the write
-- by the old one. common.rollup_attached_<parent>(text[]), which brings those
-- totals up to date at the end of the transaction, is built here as well, from
-- the same definitions.
--
-- With arguments, update_updated_at_column also stops bumping on a write that
-- changed nothing, which is the behavior its comment describes for tables that
-- opt in.
CREATE OR REPLACE FUNCTION common.rollup_build_guard(p_parent TEXT)
RETURNS VOID AS $fn$
DECLARE
    v_fn    TEXT := common.rollup_guard_name(p_parent);
    v_e     entities%ROWTYPE;
    v_rel   TEXT;
    v_f     fields%ROWTYPE;
    v_def   JSONB;
    v_defs  JSONB[] := ARRAY[]::JSONB[];
    v_ins   TEXT;
    v_upd   TEXT;
    v_cols  TEXT;
    v_args  TEXT;
    v_att   TEXT := common.rollup_attached_name(p_parent);
BEGIN
    EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', v_fn);
    EXECUTE format('DROP FUNCTION IF EXISTS common.%I(text[])', v_att);

    SELECT * INTO v_e FROM entities WHERE table_name = p_parent;
    IF NOT FOUND OR NOT v_e.managed THEN
        RETURN;
    END IF;
    v_rel := common.dd_relation(v_e.table_name, v_e.id_type);
    IF pg_catalog.to_regclass(format('public.%I', v_rel)) IS NULL THEN
        RETURN;
    END IF;

    FOR v_f IN
        SELECT f.* FROM fields f
         WHERE f.table_name = p_parent AND f.rollup <> '{}'::jsonb
         ORDER BY f.field_order, f.field_name
    LOOP
        v_def := common.rollup_definition_or_null(v_f);
        CONTINUE WHEN v_def IS NULL
                   OR NOT (v_def ->> 'child_managed')::boolean OR NOT (v_def ->> 'child_exists')::boolean
                   OR NOT (v_def ->> 'column_exists')::boolean;
        v_defs := v_defs || v_def;
    END LOOP;

    IF cardinality(v_defs) > 0 THEN
        SELECT string_agg(format('        NEW.%I := %s;', d ->> 'column', COALESCE(d ->> 'empty_value', 'NULL')), E'\n' ORDER BY i),
               string_agg(format(CASE WHEN (d ->> 'attached')::boolean THEN '        NEW.%1$I := %2$s;'
                                      ELSE '        IF NEW.%1$I IS DISTINCT FROM OLD.%1$I THEN NEW.%1$I := %2$s; END IF;' END,
                                 d ->> 'column', common.rollup_value_sql(d, format('NEW.%I', v_e.id_column))), E'\n' ORDER BY i),
               string_agg(d ->> 'column', ', ' ORDER BY i)
          INTO v_ins, v_upd, v_cols
          FROM unnest(v_defs) WITH ORDINALITY AS t(d, i);

        PERFORM common.rollup_create_function(v_fn, 'rollup_build_guard', format($B$
BEGIN
    IF TG_OP = 'INSERT' THEN
%s
    ELSE
%s
    END IF;
    RETURN NEW;
END;
$B$, v_ins, v_upd));
        EXECUTE format('COMMENT ON FUNCTION common.%I() IS %L', v_fn,
            format('BEFORE INSERT OR UPDATE row trigger function on %s: keeps the rollup columns %s at their computed value, whoever writes the row.', v_rel, v_cols));
        EXECUTE format('CREATE TRIGGER a_rollup_guard BEFORE INSERT OR UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION common.%I()',
                       v_rel, v_fn);
    END IF;

    v_defs := ARRAY(SELECT d FROM unnest(v_defs) WITH ORDINALITY AS t(d, i) WHERE (d ->> 'attached')::boolean ORDER BY i);
    IF cardinality(v_defs) > 0 THEN
        -- The keys come from attached_to, which the attach step stored in the
        -- spelling of the key type, so the cast cannot fail. $1, not the name:
        -- the parent table could have a column of that name.
        EXECUTE format('CREATE FUNCTION common.%I(p_keys text[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS %s',
                       v_att, common.dd_generated_body('rollup_build_guard', format($B$
BEGIN
    IF $1 IS NULL THEN
        SELECT array_agg(p2.%I::text) INTO p_keys FROM public.%I p2;
    END IF;
        %s;
END;
$B$, v_e.id_column, v_rel,
     common.rollup_write_sql(v_defs, format('SELECT DISTINCT x::%s FROM unnest($1) x', common.dd_key_type(p_parent))))));
        EXECUTE format('REVOKE EXECUTE ON FUNCTION common.%I(text[]) FROM PUBLIC', v_att);
        SELECT string_agg(d ->> 'column', ', ' ORDER BY i) INTO v_cols FROM unnest(v_defs) WITH ORDINALITY AS t(d, i);
        EXECUTE format('COMMENT ON FUNCTION common.%I(text[]) IS %L', v_att,
            format('Recomputes the rollup columns %s of the %s records with the given keys, all of them for NULL: locks the records in key order, then writes those whose value moved. Run by common.rollup_apply_pending at the end of a transaction.', v_cols, v_rel));
    END IF;

    SELECT string_agg(quote_literal(c), ', ') INTO v_args FROM unnest(common.dd_audit_ignored_columns(p_parent)) AS c;
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I', 'update_' || v_rel || '_updated_at', v_rel);
    EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION common.update_updated_at_column(%s)',
                   'update_' || v_rel || '_updated_at', v_rel, COALESCE(v_args, ''));
    IF v_e.audit_log THEN
        -- enable_tracking creates only the triggers that are missing, so
        -- dropping the UPDATE trigger first replaces exactly that one.
        EXECUTE format('DROP TRIGGER IF EXISTS audit_i_u_d ON public.%I', v_rel);
        PERFORM audit.enable_tracking(format('public.%I', v_rel)::regclass, common.dd_audit_ignored_columns(p_parent));
    END IF;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_build_guard(TEXT) IS
'Drops and, when the managed entity has rollup columns over existing child tables, regenerates common.rollup_guard_<parent>() with its a_rollup_guard trigger, and common.rollup_attached_<parent>(text[]) for the rollups over attached_to; in every case re-creates the entity''s updated_at trigger and audit UPDATE trigger with the rollup columns as ignored columns.';

REVOKE EXECUTE ON FUNCTION common.rollup_build_guard(TEXT) FROM PUBLIC;

-- =====================================================
-- Backfill
-- =====================================================
-- One pass over the parent table when a rollup is created or its definition
-- changes. Row locks on the rows whose value changes only, no table rewrite;
-- the guard recomputes each changed row once more. The rollup column itself is
-- an ignored column of the updated_at and audit triggers, but a computed field
-- over it is not, and queue mappings look at no column at all, so the pass is
-- muted (dd_backfill_mute); the EXISTS keeps a pass with nothing to write from
-- taking its lock.
CREATE OR REPLACE FUNCTION common.rollup_backfill(p_table TEXT, p_field TEXT)
RETURNS VOID AS $fn$
DECLARE
    v_f     fields%ROWTYPE;
    v_def   JSONB;
    v_value TEXT;
    v_moved BOOLEAN;
    v_undo  TEXT[];
    v_stmt  TEXT;
BEGIN
    SELECT * INTO v_f FROM fields WHERE table_name = p_table AND field_name = p_field;
    IF NOT FOUND THEN
        RETURN;
    END IF;
    v_def := common.rollup_definition_or_null(v_f);
    IF v_def IS NULL
       OR NOT (v_def ->> 'child_managed')::boolean  OR NOT (v_def ->> 'child_exists')::boolean
       OR NOT (v_def ->> 'parent_managed')::boolean OR NOT (v_def ->> 'parent_exists')::boolean
       OR NOT (v_def ->> 'column_exists')::boolean THEN
        RETURN;
    END IF;
    v_value := common.rollup_value_sql(v_def, format('p2.%I', v_def ->> 'parent_key'));
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%1$I p2 WHERE p2.%2$I IS DISTINCT FROM %3$s)',
                   v_def ->> 'parent_rel', p_field, v_value)
       INTO v_moved;
    IF NOT v_moved THEN
        RETURN;
    END IF;
    v_undo := common.dd_backfill_mute(p_table);
    EXECUTE format('UPDATE public.%1$I p SET %2$I = s.v FROM (SELECT p2.%3$I AS k, %4$s AS v FROM public.%1$I p2) s WHERE p.%3$I = s.k AND p.%2$I IS DISTINCT FROM s.v',
                   v_def ->> 'parent_rel', p_field, v_def ->> 'parent_key', v_value);
    FOREACH v_stmt IN ARRAY v_undo LOOP
        EXECUTE v_stmt;
    END LOOP;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_backfill(TEXT, TEXT) IS
'Recomputes one rollup column for every parent record whose stored value differs from the aggregate. Run when a rollup is created or its definition changes.';

REVOKE EXECUTE ON FUNCTION common.rollup_backfill(TEXT, TEXT) FROM PUBLIC;

-- Everything a rollup field needs after a change of its own row.
--
-- A cast the compiler cannot judge ('abc' against a numeric column) is caught
-- by the planner first, before anything is generated or backfilled, so it is
-- refused as 90265 and not at the first child write, or as the cast's own error
-- from the backfill. The probe sits here, the one path every saved definition
-- takes once its filter is compiled: the fields trigger compiles the filter of
-- a new field only after its own column exists (rollup_definition), and
-- rollup_definition is STABLE, where PL/pgSQL refuses EXPLAIN.
--
-- The filter over an is_a child is compiled against the child's view, which the
-- data dictionary rebuilds at the end of a statement on fields: until then it
-- lacks the columns the statement added, and shows a renamed one under its old
-- name. rollup_refresh_child rebuilds it earlier where that is the case.
CREATE OR REPLACE FUNCTION common.rollup_refresh_child(p_child TEXT)
RETURNS VOID AS $fn$
BEGIN
    IF EXISTS (SELECT 1 FROM entities e WHERE e.table_name = p_child AND e.id_type = 'is_a')
       AND EXISTS (SELECT 1
                     FROM common.dd_family_columns(p_child) c
                    WHERE NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                                       WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', p_child))
                                         AND a.attname = c.column_name
                                         AND NOT a.attisdropped)) THEN
        PERFORM common.dd_refresh_family(ARRAY[p_child]);
    END IF;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_refresh_child(TEXT) IS
'Rebuilds the family of an is_a entity when its view lacks a column its tables have, as inside the statement that adds or renames a field.';

REVOKE EXECUTE ON FUNCTION common.rollup_refresh_child(TEXT) FROM PUBLIC;

CREATE OR REPLACE FUNCTION common.rollup_sync_field(p_field fields, p_backfill BOOLEAN)
RETURNS VOID AS $fn$
DECLARE
    v_def JSONB;
    v_err TEXT;
BEGIN
    PERFORM common.rollup_refresh_child(split_part(p_field.rollup ->> 'link_field', '.', 1));
    v_def := common.rollup_definition(p_field);
    IF v_def IS NULL THEN
        RETURN;
    END IF;
    IF v_def ->> 'filter_sql' IS NOT NULL THEN
        BEGIN
            EXECUTE format('EXPLAIN SELECT 1 FROM public.%I c WHERE %s', v_def ->> 'child_rel', v_def ->> 'filter_sql');
        EXCEPTION
            WHEN OTHERS THEN
                GET STACKED DIAGNOSTICS v_err = MESSAGE_TEXT;
                PERFORM common.rollup_refuse('90265', 'Rollup ${field_name} on ${table}: the filter cannot be compiled: ${problem}',
                    jsonb_build_object('table', p_field.table_name, 'field_name', p_field.field_name, 'problem', v_err));
        END;
    END IF;
    PERFORM common.rollup_build_link(v_def ->> 'child_table', v_def ->> 'link_column');
    PERFORM common.rollup_build_guard(p_field.table_name);
    IF p_backfill THEN
        PERFORM common.rollup_backfill(p_field.table_name, p_field.field_name);
    END IF;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_sync_field(fields, BOOLEAN) IS
'Probes the compiled filter of a rollup field with EXPLAIN (90265), then rebuilds the maintenance function of its link and the guard of its entity, and backfills the column when asked.';

REVOKE EXECUTE ON FUNCTION common.rollup_sync_field(fields, BOOLEAN) FROM PUBLIC;

-- The renamed field p_table.p_old is named by other rollups: as their link
-- field, as their value field, or as a var in their filter. Their child is the
-- field's entity, or for a rollup over attached_to an is_a subtype that inherits
-- the field; no entity of a family repeats a field name of another (90243), so
-- the name is this field. The definitions are rewritten, which rebuilds them
-- through zz_rollup_field_change; the maintenance function named after the old
-- link field is dropped first, as the rebuild creates it under the new name.
-- One rollup can name the field in several places, and each rewrite is checked
-- as a whole, so all of them change in one statement. The filter's vars are
-- rewritten by jsonlogic_to_sql_condition_rename_var, which filter fields share.
CREATE OR REPLACE FUNCTION common.rollup_rename_field_refs(p_table TEXT, p_old TEXT, p_new TEXT)
RETURNS VOID AS $fn$
DECLARE
    v_children TEXT[] := p_table || ARRAY(SELECT d.table_name FROM common.dd_descendants(p_table) d);
BEGIN
    EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', common.rollup_object_name(p_table, p_old));
    PERFORM common.rollup_refresh_child(c.name)
       FROM (SELECT DISTINCT split_part(f.rollup ->> 'link_field', '.', 1) AS name
               FROM fields f
              WHERE f.rollup <> '{}'::jsonb) c
      WHERE c.name = ANY (v_children);
    UPDATE fields f
       SET rollup = f.rollup
                    || CASE WHEN x.link THEN jsonb_build_object('link_field', x.child || '.' || p_new) ELSE '{}'::jsonb END
                    || CASE WHEN x.value THEN jsonb_build_object('value_field', p_new) ELSE '{}'::jsonb END
                    || CASE WHEN x.filter THEN jsonb_build_object('filter', common.jsonlogic_to_sql_condition_rename_var(f.rollup -> 'filter', p_old, p_new)) ELSE '{}'::jsonb END
      FROM (SELECT r.table_name, r.field_name,
                   split_part(r.rollup ->> 'link_field', '.', 1) AS child,
                   split_part(r.rollup ->> 'link_field', '.', 2) = p_old AS link,
                   r.rollup ->> 'value_field' IS NOT DISTINCT FROM p_old AS value,
                   common.jsonlogic_to_sql_condition_rename_var(r.rollup -> 'filter', p_old, p_new)
                       IS DISTINCT FROM r.rollup -> 'filter' AS filter
              FROM fields r
             WHERE r.rollup <> '{}'::jsonb) x
     WHERE f.table_name = x.table_name
       AND f.field_name = x.field_name
       AND x.child = ANY (v_children)
       AND (x.link OR x.value OR x.filter);
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_rename_field_refs(TEXT, TEXT, TEXT) IS
'After a field rename, rewrites every rollup definition that names the field as link_field, value_field or a filter var, over the field''s entity or an is_a subtype that inherits it, which rebuilds those rollups.';

REVOKE EXECUTE ON FUNCTION common.rollup_rename_field_refs(TEXT, TEXT, TEXT) FROM PUBLIC;

-- A change to a builder in this file replaces the builder, not what it
-- generated. The .once. file such a change ships with (RELEASE.md) calls this.
CREATE OR REPLACE FUNCTION common.rollup_rebuild_all()
RETURNS VOID AS $fn$
DECLARE
    r RECORD;
BEGIN
    FOR r IN
        SELECT DISTINCT split_part(rollup ->> 'link_field', '.', 1) AS child,
                        split_part(rollup ->> 'link_field', '.', 2) AS link
          FROM fields WHERE rollup <> '{}'::jsonb
    LOOP
        PERFORM common.rollup_build_link(r.child, r.link);
    END LOOP;
    FOR r IN SELECT DISTINCT table_name FROM fields WHERE rollup <> '{}'::jsonb LOOP
        PERFORM common.rollup_build_guard(r.table_name);
    END LOOP;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_rebuild_all() IS
'Regenerates every rollup maintenance function and guard from the current fields rows. For the .once. file that accompanies a change to the builders in 0440_rollup.sql.';

REVOKE EXECUTE ON FUNCTION common.rollup_rebuild_all() FROM PUBLIC;

-- =====================================================
-- Lifecycle: fields
-- =====================================================
-- BEFORE INSERT OR UPDATE. The zz_ name puts it after every other BEFORE
-- trigger on fields: after fields_ctype_lock, which forces ctype to '' for a
-- caller that is not the data dictionary and refuses any change a caller sends, so
-- the marker derived here never passes back through the lock and a client
-- never sends it; and after validate_field_rename_and_format_trigger, which
-- has renamed the column by then.
CREATE OR REPLACE FUNCTION common.zz_validate_rollup_field()
RETURNS TRIGGER AS $fn$
DECLARE
    v_def JSONB;
BEGIN
    -- A table rename cascades to fields.table_name while the link field's
    -- reference_table still carries the old name; zz_rollup_entity_change
    -- validates and rebuilds once the rename is complete.
    IF TG_OP = 'UPDATE'
       AND current_setting('dd.table_rename', TRUE) IS NOT DISTINCT FROM OLD.table_name || ':' || NEW.table_name THEN
        RETURN NEW;
    END IF;

    -- Not a rollup (any more): the derived marker goes with the definition. A
    -- definition that is not an object is left to the rollup_is_object CHECK.
    IF jsonb_typeof(NEW.rollup) <> 'object' OR NEW.rollup = '{}'::jsonb THEN
        IF NEW.ctype = 'rollup' THEN
            NEW.ctype := '';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE'
       AND OLD.rollup = NEW.rollup AND OLD.format = NEW.format AND OLD."precision" = NEW."precision"
       AND OLD.field_name = NEW.field_name AND OLD.ctype = NEW.ctype AND OLD.input_type = NEW.input_type
       AND OLD.searchable = NEW.searchable AND OLD.unique_value = NEW.unique_value AND OLD.is_pk = NEW.is_pk THEN
        RETURN NEW;
    END IF;

    -- An UPDATE passes the key the row is stored under, which a rename changes.
    IF TG_OP = 'UPDATE' THEN
        v_def := common.rollup_definition(NEW, OLD.table_name, OLD.field_name);
    ELSE
        v_def := common.rollup_definition(NEW);
    END IF;

    IF NEW.input_type = 'required' THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
            jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                               'problem', 'a rollup field cannot be required: its value is computed'));
    END IF;
    -- The generated search vector would move with every total and defeat the
    -- audit exclusion (the audit gate compares the row with search_vector in it).
    IF NEW.searchable THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
            jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                               'problem', 'a rollup field cannot be searchable'));
    END IF;
    -- Two parents reaching the same total would fail the maintenance UPDATE.
    IF NEW.unique_value THEN
        PERFORM common.rollup_refuse('90261', 'Rollup ${field_name} on ${table} has an invalid definition: ${problem}',
            jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                               'problem', 'a rollup field cannot be unique'));
    END IF;

    -- ctype is the signal a client reads to know the guard writes the value, so
    -- it renders a visible rollup field disabled; input_type stays as the
    -- author set it, as on a computed field (zz_derive_computed_ctype).
    NEW.ctype := 'rollup';
    NEW."precision" := (v_def ->> 'precision')::smallint;
    RETURN NEW;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.zz_validate_rollup_field() IS
'BEFORE INSERT OR UPDATE trigger function on fields: validates a rollup definition through rollup_definition, derives ctype rollup, copies the value field''s precision, and refuses required, searchable and unique rollups. The filter of a new field is compiled and probed later, by zz_rollup_field_change.';

CREATE OR REPLACE TRIGGER zz_validate_rollup_field
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.zz_validate_rollup_field();

-- BEFORE DELETE. A field another entity's rollup aggregates through or over
-- cannot go: the rollup would name nothing. Mirrors 90260 in delete_dd_table:
-- the joins on entities and modules leave out a dependent whose entity or
-- module row is already gone, which is the module-delete cascade taking both
-- sides along, in whatever order it reaches them.
CREATE OR REPLACE FUNCTION common.a_rollup_field_delete_guard()
RETURNS TRIGGER AS $fn$
DECLARE
    v_deps TEXT;
BEGIN
    SELECT string_agg(f.table_name || '.' || f.field_name, ', ' ORDER BY f.table_name, f.field_name)
      INTO v_deps
      FROM fields f
      JOIN entities d ON d.table_name = f.table_name
      JOIN modules m ON m.id = d.module_id
     WHERE f.rollup <> '{}'::jsonb
       AND NOT (f.table_name = OLD.table_name AND f.field_name = OLD.field_name)
       -- The child is the field's entity, or an is_a subtype that inherits it.
       AND split_part(f.rollup ->> 'link_field', '.', 1) IN (
               SELECT OLD.table_name UNION ALL SELECT s.table_name FROM common.dd_descendants(OLD.table_name) s)
       AND OLD.field_name IN (split_part(f.rollup ->> 'link_field', '.', 2), f.rollup ->> 'value_field');
    IF v_deps IS NOT NULL THEN
        PERFORM common.rollup_refuse('90266', 'Field ${field_name} on ${table} cannot be deleted while rollups ${rollups} depend on it',
            jsonb_build_object('table', OLD.table_name, 'field_name', OLD.field_name, 'rollups', v_deps));
    END IF;
    RETURN OLD;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.a_rollup_field_delete_guard() IS
'BEFORE DELETE trigger function on fields: refuses (90266) deleting a field that a rollup of another entity names as its link or value field, unless that entity or its module is already being deleted.';

CREATE OR REPLACE TRIGGER a_rollup_field_delete_guard
    BEFORE DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.a_rollup_field_delete_guard();

-- AFTER INSERT OR UPDATE OR DELETE. The zz_ name puts it after add_field_trigger
-- and update_field_trigger, so the column exists under its current name when
-- the generated functions are built, and when the filter of a new field is
-- compiled and probed: in a multi-row INSERT that is the point where every
-- earlier row's column exists and no later row's (rollup_definition).
CREATE OR REPLACE FUNCTION common.zz_rollup_field_change()
RETURNS TRIGGER AS $fn$
DECLARE
    v_old_link TEXT;
    v_new_link TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.rollup <> '{}'::jsonb THEN
            PERFORM common.rollup_sync_field(NEW, TRUE);
        END IF;
        RETURN NULL;
    END IF;

    IF TG_OP = 'DELETE' THEN
        IF OLD.rollup <> '{}'::jsonb THEN
            -- The row is gone: the link is rebuilt without it (dropped when it
            -- was the last), and so is the guard, which also returns the
            -- parent's updated_at and audit triggers to their plain form.
            PERFORM common.rollup_build_link(split_part(OLD.rollup ->> 'link_field', '.', 1),
                                      split_part(OLD.rollup ->> 'link_field', '.', 2));
            PERFORM common.rollup_build_guard(OLD.table_name);
        END IF;
        RETURN NULL;
    END IF;

    -- UPDATE. Inside a table rename cascade zz_rollup_entity_change does the work.
    IF current_setting('dd.table_rename', TRUE) IS NOT DISTINCT FROM OLD.table_name || ':' || NEW.table_name THEN
        RETURN NULL;
    END IF;

    v_old_link := CASE WHEN OLD.rollup <> '{}'::jsonb THEN OLD.rollup ->> 'link_field' END;
    v_new_link := CASE WHEN NEW.rollup <> '{}'::jsonb THEN NEW.rollup ->> 'link_field' END;
    IF (v_old_link IS NOT NULL OR v_new_link IS NOT NULL)
       AND (OLD.rollup IS DISTINCT FROM NEW.rollup OR OLD.format <> NEW.format
            OR OLD."precision" <> NEW."precision" OR OLD.field_name <> NEW.field_name) THEN
        IF v_old_link IS NOT NULL AND v_old_link IS DISTINCT FROM v_new_link THEN
            PERFORM common.rollup_build_link(split_part(v_old_link, '.', 1), split_part(v_old_link, '.', 2));
        END IF;
        IF v_new_link IS NOT NULL THEN
            -- A rename alone needs no backfill; a changed definition or type does.
            PERFORM common.rollup_sync_field(NEW, OLD.rollup IS DISTINCT FROM NEW.rollup OR OLD.format <> NEW.format);
        ELSE
            PERFORM common.rollup_build_guard(NEW.table_name);
        END IF;
    END IF;

    -- A renamed field that other rollups name as their link or value field, or in a filter.
    IF OLD.field_name <> NEW.field_name THEN
        PERFORM common.rollup_rename_field_refs(NEW.table_name, OLD.field_name, NEW.field_name);
    END IF;
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.zz_rollup_field_change() IS
'AFTER INSERT OR UPDATE OR DELETE trigger function on fields: builds, rebuilds, backfills or drops the generated objects of a rollup field, and rewrites the rollups that name a renamed field.';

CREATE OR REPLACE TRIGGER zz_rollup_field_change
    AFTER INSERT OR UPDATE OR DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.zz_rollup_field_change();

-- =====================================================
-- Lifecycle: entities
-- =====================================================
-- BEFORE DELETE, sorting before delete_table_trigger: the refusal comes before
-- any DDL rather than from the fields cascade after DROP TABLE already ran.
CREATE OR REPLACE FUNCTION common.a_rollup_entity_delete_guard()
RETURNS TRIGGER AS $fn$
DECLARE
    v_deps  TEXT;
    v_field TEXT;
BEGIN
    SELECT string_agg(f.table_name || '.' || f.field_name, ', ' ORDER BY f.table_name, f.field_name),
           min(split_part(f.rollup ->> 'link_field', '.', 2))
      INTO v_deps, v_field
      FROM fields f
      JOIN entities d ON d.table_name = f.table_name
      JOIN modules m ON m.id = d.module_id
     WHERE f.rollup <> '{}'::jsonb
       AND f.table_name <> OLD.table_name
       AND split_part(f.rollup ->> 'link_field', '.', 1) = OLD.table_name;
    IF v_deps IS NOT NULL THEN
        PERFORM common.rollup_refuse('90266', 'Field ${field_name} on ${table} cannot be deleted while rollups ${rollups} depend on it',
            jsonb_build_object('table', OLD.table_name, 'field_name', v_field, 'rollups', v_deps));
    END IF;
    RETURN OLD;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.a_rollup_entity_delete_guard() IS
'BEFORE DELETE trigger function on entities: refuses (90266) deleting an entity whose fields another entity''s rollups aggregate through or over, unless that entity or its module is already being deleted.';

CREATE OR REPLACE TRIGGER a_rollup_entity_delete_guard
    BEFORE DELETE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.a_rollup_entity_delete_guard();

-- AFTER UPDATE, after the RI cascade has moved the fields rows to a new
-- table_name and rename_reference_tables_trigger has rewritten reference_table.
CREATE OR REPLACE FUNCTION common.zz_rollup_entity_change()
RETURNS TRIGGER AS $fn$
DECLARE
    r   RECORD;
    v_f fields%ROWTYPE;
BEGIN
    IF OLD.table_name <> NEW.table_name THEN
        -- The objects named after the old name go first; the rebuilds below
        -- create them under the new one.
        FOR r IN
            SELECT DISTINCT split_part(rollup ->> 'link_field', '.', 2) AS link
              FROM fields
             WHERE rollup <> '{}'::jsonb AND split_part(rollup ->> 'link_field', '.', 1) = OLD.table_name
        LOOP
            EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', common.rollup_object_name(OLD.table_name, r.link));
        END LOOP;
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', common.rollup_guard_name(OLD.table_name));
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I(text[])', common.rollup_attached_name(OLD.table_name));
        -- The rollups that aggregate over this entity: the definitions name it,
        -- and the rewrite rebuilds them (zz_rollup_field_change).
        UPDATE fields
           SET rollup = jsonb_set(rollup, '{link_field}',
                                  to_jsonb(NEW.table_name || '.' || split_part(rollup ->> 'link_field', '.', 2)))
         WHERE rollup <> '{}'::jsonb AND split_part(rollup ->> 'link_field', '.', 1) = OLD.table_name;
        -- The rollups of this entity: their generated bodies name the parent.
        FOR v_f IN SELECT * FROM fields WHERE table_name = NEW.table_name AND rollup <> '{}'::jsonb LOOP
            PERFORM common.rollup_sync_field(v_f, FALSE);
        END LOOP;
        -- The renamed entity can also be one that a counted is_a child is based
        -- on: no definition names it, but the triggers do.
        PERFORM common.rollup_sync_attached_triggers();
    END IF;

    IF OLD.managed <> NEW.managed THEN
        -- Managed: the tables exist now (enable_table_trigger ran before this),
        -- so everything involving the entity is built and backfilled. Unmanaged:
        -- the builders find nothing to generate and drop what there was.
        FOR v_f IN
            SELECT * FROM fields
             WHERE rollup <> '{}'::jsonb
               AND (table_name = NEW.table_name OR split_part(rollup ->> 'link_field', '.', 1) = NEW.table_name)
        LOOP
            PERFORM common.rollup_sync_field(v_f, NEW.managed);
        END LOOP;
    END IF;

    -- A child that becomes more restricted than its parent turns an existing
    -- rollup into a leak: re-validated, so the change is refused (90269) until
    -- the rollup opts in or goes.
    IF OLD.select_rule IS DISTINCT FROM NEW.select_rule OR OLD.view_permission <> NEW.view_permission THEN
        FOR v_f IN
            SELECT * FROM fields
             WHERE rollup <> '{}'::jsonb
               AND (table_name = NEW.table_name OR split_part(rollup ->> 'link_field', '.', 1) = NEW.table_name)
        LOOP
            PERFORM common.rollup_definition(v_f);
        END LOOP;
    END IF;
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.zz_rollup_entity_change() IS
'AFTER UPDATE trigger function on entities: on a rename rewrites the rollups that name the entity and regenerates their objects, on a managed change builds or drops them, and on a select_rule or view_permission change re-validates the rollups that involve the entity.';

CREATE OR REPLACE TRIGGER zz_rollup_entity_change
    AFTER UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.zz_rollup_entity_change();

-- AFTER DELETE. DROP TABLE CASCADE took the triggers and the fields cascade
-- rebuilt or dropped the maintenance functions; the guard function of a plain
-- entity survives its table (precedent: is_a_dispatch_<t> in delete_dd_table).
CREATE OR REPLACE FUNCTION common.zz_rollup_entity_delete()
RETURNS TRIGGER AS $fn$
BEGIN
    EXECUTE format('DROP FUNCTION IF EXISTS common.%I() CASCADE', common.rollup_guard_name(OLD.table_name));
    EXECUTE format('DROP FUNCTION IF EXISTS common.%I(text[])', common.rollup_attached_name(OLD.table_name));
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.zz_rollup_entity_delete() IS
'AFTER DELETE trigger function on entities: drops the guard function and the rollup_attached function the deleted entity''s table left behind.';

CREATE OR REPLACE TRIGGER zz_rollup_entity_delete
    AFTER DELETE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.zz_rollup_entity_delete();

-- BEFORE INSERT, the other order of the check in rollup_definition: an is_a
-- subtype of an entity that already has a rollup over attached_to. The zz_ name
-- puts it after the checks of the entity itself. id_refentity never changes
-- (90241), so an insert is the only way there.
CREATE OR REPLACE FUNCTION common.zz_rollup_subtype_guard()
RETURNS TRIGGER AS $fn$
BEGIN
    IF EXISTS (SELECT 1 FROM fields f
                WHERE f.table_name = NEW.id_refentity
                  AND f.rollup <> '{}'::jsonb
                  AND common.rollup_attached_root(f.rollup ->> 'link_field') IS NOT NULL) THEN
        PERFORM common.rollup_refuse_subtype(NEW.table_name);
    END IF;
    RETURN NEW;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.zz_rollup_subtype_guard() IS
'BEFORE INSERT trigger function on entities: refuses (90249) an is_a subtype of an entity that has a rollup over attached_to, whose totals would move past the subtype''s rules.';

CREATE OR REPLACE TRIGGER zz_rollup_subtype_guard
    BEFORE INSERT ON entities
    FOR EACH ROW
    WHEN (NEW.id_type = 'is_a')
    EXECUTE FUNCTION common.zz_rollup_subtype_guard();

REVOKE EXECUTE ON FUNCTION common.zz_rollup_subtype_guard() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.zz_validate_rollup_field() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.a_rollup_field_delete_guard() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.zz_rollup_field_change() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.a_rollup_entity_delete_guard() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.zz_rollup_entity_change() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.zz_rollup_entity_delete() FROM PUBLIC;
