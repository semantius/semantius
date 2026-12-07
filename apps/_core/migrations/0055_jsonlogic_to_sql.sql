-- =====================================================
-- JSONLOGIC TO SQL: THE CONDITION COMPILER
-- =====================================================
-- Repeatable. Compiles a JsonLogic condition into the text of a SQL boolean
-- expression over one record of a relation, for the two places a rule has to
-- run as SQL instead of through evaluate_json_logic:
--   * a rollup filter (0440_rollup.sql), spliced into the WHERE of a generated
--     aggregate over the child table, alias c;
--   * a filter field (0180_managed_enable.sql), the body of a generated SQL
--     function over the entity's row, its unnamed parameter ($1), which PostgreSQL inlines
--     into the query that calls it.
--
-- It compiles a condition only, from a fixed subset:
--   * a column is {"var": "<name>"}: a plain name, present in pg_attribute of
--     the relation, of a type in the allow-list below, emitted through %I;
--   * a literal is a string, number, boolean or null, emitted through %L with
--     a cast to the catalog type of the column it is compared with (or its own
--     natural type when both sides are literals);
--   * operators are and, or, !, !!, ==, ===, !=, !==, <, <=, >, >= (the last
--     two forms also take three operands), in with a list of literals, and a
--     bare boolean column;
--   * a value may also be one of the date operators, compiled to a call of the
--     interpreter's own function for it (see jsonlogic_to_sql_condition_date_op);
--   * a filter field may read the request variables $now and $today, and the
--     caller's $user_id and $role_ids in a closed set of "mine" comparisons
--     with an integer column (jsonlogic_to_sql_condition_caller). A rollup may
--     read none of them: its value is stored, and a stored total cannot depend
--     on the day a child was written or on who wrote it. A filter field stores
--     nothing: its function is SECURITY INVOKER and computed per request, so
--     row-level security still decides what a reader sees, and a rollup filter
--     cannot read a filter field (it has no column);
--   * a filter field's condition is two-valued, false where the rule's answer
--     would be NULL, without a COALESCE around it
--     (jsonlogic_to_sql_condition_filter).
-- Anything else is refused with 90927 naming what was refused, never
-- approximated. The semantics are SQL's, not the interpreter's coercion: ==
-- and != are IS [NOT] DISTINCT FROM, so null compares as JsonLogic expects,
-- while an ordering comparison with a NULL column is NULL where
-- evaluate_json_logic would have read NULL as 0, and a string meets a number
-- only through an explicit cast. docs/jsonlogic-optimization-candidates.md
-- records why no larger translation is attempted.
--
-- 90927 carries only the problem: the compiler does not know what it compiles
-- for. Each caller catches it and raises its own code with its own message:
-- rollup_definition 90265 (a rollup's filter), the filter generator 90925 (a
-- filter field's rule).
--
-- The compiled text depends on the session for nothing: date literals are
-- written in UTC with an explicit offset, $today is the UTC date, and a date
-- compared with a date-time is read as midnight UTC. A filter function is
-- inlined, so it cannot SET timezone; a rollup's trigger functions run in the
-- zone of whichever session writes the child.
--
-- There is no depth limit: an absurd rule is the same trusted-administrator
-- cost SECURITY.md accepts for an absurd rule.
--
-- Every function, collation and type the compiled text names is written with
-- its schema (jsonlogic_to_sql_condition_type for the types), because a filter
-- function has no SET search_path: its body is resolved with the search_path
-- of whoever calls it. Operators cannot all be written so (IS DISTINCT FROM,
-- IN); PostgreSQL looks them up in pg_catalog first unless that search_path
-- names pg_catalog later.
--
-- Generated filter functions call jsonlogic_to_sql_date_value,
-- jsonlogic_to_sql_interval_iso, rbac.caller_id() and rbac.caller_role_ids()
-- (0080_rbac_functions.sql) by name: a change of any of their signatures has
-- to rebuild every filter function (rebuild_entity_filter_functions).

-- No file defines these signatures; dropping them leaves a database that has
-- them with one compiler.
DROP FUNCTION IF EXISTS rollup_filter_sql(JSONB, TEXT, TEXT, JSONB);
DROP FUNCTION IF EXISTS rollup_filter_cond(JSONB, TEXT, TEXT, JSONB);
DROP FUNCTION IF EXISTS rollup_filter_operands(JSONB, TEXT, TEXT, BOOLEAN, JSONB);
DROP FUNCTION IF EXISTS rollup_filter_operand(JSONB, TEXT, TEXT, JSONB);
DROP FUNCTION IF EXISTS rollup_filter_date_op(TEXT, JSONB, TEXT, TEXT, JSONB);
DROP FUNCTION IF EXISTS rollup_filter_date_arg(JSONB, TEXT, TEXT, JSONB);
DROP FUNCTION IF EXISTS rollup_date_value(JSONB, TEXT, JSONB, JSONB, JSONB);
DROP FUNCTION IF EXISTS rollup_interval_iso(INTERVAL);
DROP FUNCTION IF EXISTS rollup_filter_literal(JSONB, TEXT, TEXT);
DROP FUNCTION IF EXISTS rollup_filter_column(TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS rollup_filter_problem(TEXT);

-- The message keeps its ${placeholders}: a client fills them from the JSON
-- hint, as docs/error-contract.md describes for every code.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_problem(p_problem TEXT)
RETURNS VOID AS $fn$
BEGIN
    RAISE EXCEPTION USING ERRCODE = '90927',
        MESSAGE = 'The JsonLogic condition cannot be compiled to SQL: ${problem}',
        HINT = jsonb_build_object('problem', p_problem)::text;
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_problem(TEXT) IS
'Raises 90927 for a condition the compiler refuses, with the problem in the hint; the caller raises its own code for what it compiled.';

-- The compiler functions below take a context as their last argument:
-- {table, field_name} of what is compiled, and kind 'filter' for a filter
-- field (absent for a rollup). jsonlogic_to_sql_condition_date_op writes it
-- into the SQL it emits so that an error at run time can name the field, and
-- jsonlogic_to_sql_condition_operand, jsonlogic_to_sql_condition_caller and
-- jsonlogic_to_sql_condition read the kind to admit the request variables and
-- to compile the condition two-valued.

-- A column reference, checked without raising: {name, type, kind}, or
-- {problem} naming what is wrong. The compilers below raise the problem;
-- build_select_rule_policy (0210_computed_validation.sql), which only asks
-- whether a term of a select_rule can be checked as SQL, keeps the term
-- interpreted instead, so a column the compilers would refuse is never read
-- as SQL there either. The lookup is pinned to the relation, to attnum > 0
-- and to columns that are not dropped, so no other table's column and no
-- system column can be named. A column that exists physically but has no
-- fields row is reachable, which is no leak (the aggregate, the filter and
-- the policy read the relation's own columns anyway) and keeps the compiler
-- independent of the data dictionary. The relation may be a view: the view of
-- an is_a or has_a entity shows every column of its record.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_column_check(p_name TEXT, p_rel TEXT)
RETURNS JSONB AS $fn$
DECLARE
    v_oid  OID;
    v_type TEXT;
BEGIN
    IF p_name LIKE '$%' THEN
        RETURN jsonb_build_object('problem', format('%s is a request variable; a rollup filter can only use columns of the child record', p_name));
    END IF;
    IF p_name !~ '^[a-z_][a-z0-9_]*$' THEN
        RETURN jsonb_build_object('problem', format('var %s is not a plain column name', p_name));
    END IF;
    SELECT a.atttypid, pg_catalog.format_type(a.atttypid, a.atttypmod)
      INTO v_oid, v_type
      FROM pg_catalog.pg_attribute a
     WHERE a.attrelid = pg_catalog.to_regclass(format('public.%I', p_rel))
       AND a.attname = p_name
       AND a.attnum > 0
       AND NOT a.attisdropped;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('problem', format('column %s does not exist on %s', p_name, p_rel));
    END IF;
    -- The catalog type, not the field's format: format_to_data_type falls back
    -- to TEXT for what it does not know, and a wrong type here would surface as
    -- a planner error inside a fields trigger.
    IF v_oid <> ALL (ARRAY['text', 'bool', 'int2', 'int4', 'int8', 'numeric', 'float4', 'float8',
                           'date', 'timestamptz', 'time', 'uuid', 'interval']::regtype[])
       AND v_oid <> ALL (ARRAY['common.typeid', 'common.typenumber']::regtype[]) THEN
        RETURN jsonb_build_object('problem', format('column %s has type %s, which a filter cannot compare', p_name, v_type));
    END IF;
    RETURN jsonb_build_object(
        'name',   p_name,
        'type',   v_type,
        'kind',   CASE WHEN v_oid = 'bool'::regtype THEN 'bool'
                       WHEN v_oid = 'common.typeid'::regtype THEN 'typeid'
                       WHEN v_oid = 'common.typenumber'::regtype THEN 'typenumber'
                       WHEN v_oid = 'interval'::regtype THEN 'interval'
                       ELSE 'other' END);
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_column_check(TEXT, TEXT) IS
'Checks a var of a condition against pg_attribute of the relation without raising: its name, catalog type and kind, or the problem that keeps it from being read as SQL (a request variable, not a plain name, no such column, a type outside the allow-list).';

-- A column reference of a compiled condition, or 90927 naming what is wrong
-- with it (jsonlogic_to_sql_condition_column_check). p_alias names the row:
-- an alias such as c in a rollup filter, quoted with %I, or the fixed ($1) of
-- a filter function, whose row parameter has no name so that PostgREST serves
-- it as a computed column and not as an RPC. Only ($1) is written as it is;
-- only the migrations pass p_alias, never metadata.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_column(p_name TEXT, p_rel TEXT, p_alias TEXT)
RETURNS JSONB AS $fn$
DECLARE
    v_col JSONB := common.jsonlogic_to_sql_condition_column_check(p_name, p_rel);
BEGIN
    IF v_col ? 'problem' THEN
        PERFORM common.jsonlogic_to_sql_condition_problem(v_col ->> 'problem');
    END IF;
    RETURN jsonb_build_object(
        'sql',    CASE p_alias WHEN '($1)' THEN format('($1).%I', p_name)
                                    ELSE format('%I.%I', p_alias, p_name) END,
        'type',   v_col ->> 'type',
        'kind',   v_col ->> 'kind',
        'is_var', TRUE);
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_column(TEXT, TEXT, TEXT) IS
'Resolves a var of a condition against pg_attribute of the relation and returns its SQL reference and catalog type, or raises 90927.';

-- A type name from format_type, as the compiled text writes it. format_type
-- leaves the schema off a built-in type. Those spelled as SQL keywords
-- (boolean, integer, numeric(10,2), timestamp with time zone, ...) always mean
-- pg_catalog's; text, date, uuid and jsonb are plain names, which a caller's
-- search_path could resolve to another type, so they get their schema.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_type(p_type TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $$ SELECT CASE WHEN p_type IN ('text', 'date', 'uuid', 'jsonb') THEN 'pg_catalog.' || p_type ELSE p_type END $$;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_type(TEXT) IS
'The type name p_type as compiled SQL writes it: text, date, uuid and jsonb with their schema pg_catalog, every other name (an SQL keyword or already qualified) as it is.';

-- A literal, cast to the type of the column it is compared with. The type name
-- comes from format_type, so it is safe to splice; the value goes through %L.
-- A Typed Id or Typed Number literal is checked here because the domain's CHECK
-- is not folded at plan time and would slip past a compile-time probe.
--
-- A date literal is resolved to UTC here and written out with an explicit
-- offset. Left as the admin wrote it, a value with no offset would be read in the
-- zone of whichever session runs the SQL, so the same rule could match
-- different records, and 'today' would change meaning with the day.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_literal(p_node JSONB, p_type TEXT, p_kind TEXT)
RETURNS TEXT AS $fn$
DECLARE
    v_text   TEXT := p_node #>> '{}';
    v_moment TIMESTAMP;
    -- A literal is cast to the type of its column, with one exception: the
    -- cast to numeric(p, s) rounds to the scale, and 1.501 would then equal a
    -- stored 1.50, which the interpreter never says. Against a numeric column
    -- the literal is a plain numeric and is compared as it is written.
    v_cast   TEXT := CASE WHEN p_type LIKE 'numeric%' THEN 'numeric' ELSE p_type END;
BEGIN
    CASE jsonb_typeof(p_node)
        WHEN 'string' THEN
            IF p_kind = 'bool' THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('string %s compared with a boolean column', v_text));
            END IF;
            IF p_kind = 'typeid' AND NOT common.typeid_check_text(v_text) THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('%s is not a well-formed Typed Id', v_text));
            END IF;
            IF p_kind = 'typenumber' AND NOT common.typenumber_check_text(v_text) THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('%s is not a well-formed Typed Number', v_text));
            END IF;
            IF p_type IN ('date', 'timestamp with time zone') THEN
                BEGIN
                    v_moment := common.jl_date_utc('filter', p_node);
                EXCEPTION WHEN SQLSTATE '90915' OR data_exception THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem(format('%s is not an ISO 8601 date or date-time', v_text));
                END;
                RETURN format('%L::%s',
                              to_char(v_moment, CASE p_type WHEN 'date' THEN 'YYYY-MM-DD' ELSE 'YYYY-MM-DD"T"HH24:MI:SS"+00:00"' END),
                              common.jsonlogic_to_sql_condition_type(p_type));
            END IF;
            RETURN format('%L::%s', v_text, common.jsonlogic_to_sql_condition_type(COALESCE(v_cast, 'text')));
        WHEN 'number' THEN
            IF p_kind IN ('bool', 'typeid', 'typenumber') THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('number %s compared with a column of type %s', v_text, p_type));
            END IF;
            -- Cast to text, a number would equal only the value written that
            -- way and would order as text, while the interpreter reads both
            -- sides as numbers: '10.0' equals 10 there, '' equals 0, and '10'
            -- is above 5. The same rule would match other rows here than in a
            -- validation rule. Written as a string, the literal compares as
            -- text on both sides. The value of date_format is text as well.
            IF p_type = 'text' THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('number %s compared with text; write it as a string', v_text));
            END IF;
            RETURN format('%L::%s', v_text, common.jsonlogic_to_sql_condition_type(COALESCE(v_cast, 'numeric')));
        WHEN 'boolean' THEN
            IF p_type IS NOT NULL AND p_kind <> 'bool' THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('boolean %s compared with a column of type %s', v_text, p_type));
            END IF;
            RETURN CASE WHEN v_text = 'true' THEN 'TRUE' ELSE 'FALSE' END;
        WHEN 'null' THEN
            RETURN 'NULL';
        ELSE
            PERFORM common.jsonlogic_to_sql_condition_problem('a literal must be a string, a number, a boolean or null');
    END CASE;
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_literal(JSONB, TEXT, TEXT) IS
'Emits a scalar JSON literal of a condition as a quoted SQL literal cast to the given catalog type (its natural type when none), or raises 90927.';

-- A duration column in ISO 8601 whatever the session's interval style, because
-- that is the only spelling jl_date_add accepts. Compiled SQL runs in the
-- interval style of whichever session runs it.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_interval_iso(p_value INTERVAL)
RETURNS JSONB AS $fn$
BEGIN
    RETURN to_jsonb(p_value);
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp SET intervalstyle = 'iso_8601';

COMMENT ON FUNCTION common.jsonlogic_to_sql_interval_iso(INTERVAL) IS
'An interval as a JSON string in ISO 8601, whatever the session''s interval style. Called by compiled rollup filters and filter fields.';

-- A date operator of a compiled condition, evaluated for one record.
--
-- The operator's unit, part, pattern and literals are checked when the
-- definition is saved, but a column is checked with a sample value, and a
-- column can hold what no sample stands for: a date of infinity, a year
-- beyond 9999 or before 1, an int64 amount beyond the integer range, an amount
-- that carries the date past the last timestamp. The operator has no answer
-- for such a record, and counting it in or out would both be a guess, so the
-- statement is refused: the write of a rollup's child (90272), the read of a
-- filter field (90926). What the caller gets is this one error, which names
-- the field, in place of whichever error the date function or a cast
-- underneath it raised (90915, 22003, 22008); that error's code travels along
-- as cause_code.
--
-- The EXCEPTION block is a subtransaction per record, paid only by a rule that
-- uses a date operator.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_date_value(p_ctx JSONB, p_op TEXT, p_a JSONB, p_b JSONB, p_c JSONB)
RETURNS JSONB AS $fn$
BEGIN
    RETURN CASE p_op
        WHEN 'date_add'    THEN common.jl_date_add(p_a, p_b, p_c)
        WHEN 'date_diff'   THEN common.jl_date_diff(p_a, p_b, p_c)
        WHEN 'date_part'   THEN common.jl_date_part(p_a, p_b)
        WHEN 'date_trunc'  THEN common.jl_date_trunc(p_a, p_b)
        WHEN 'to_date'     THEN common.jl_to_date(p_a)
        WHEN 'date_format' THEN common.jl_date_format(p_a, p_b)
    END;
EXCEPTION
    WHEN SQLSTATE '90915' OR SQLSTATE '90916' OR SQLSTATE '90917' OR SQLSTATE '90918' OR data_exception THEN
        IF p_ctx ->> 'kind' = 'filter' THEN
            RAISE EXCEPTION 'Filter ${field_name} on ${table}: the rule cannot evaluate ${operator} for this record'
                USING ERRCODE = '90926',
                      HINT = jsonb_build_object('table', p_ctx ->> 'table', 'field_name', p_ctx ->> 'field_name',
                                                'operator', p_op, 'cause_code', SQLSTATE)::text;
        END IF;
        RAISE EXCEPTION 'Rollup ${field_name} on ${table}: the filter cannot evaluate ${operator} for this record'
            USING ERRCODE = '90272',
                  HINT = jsonb_build_object('table', p_ctx ->> 'table', 'field_name', p_ctx ->> 'field_name',
                                            'operator', p_op, 'cause_code', SQLSTATE)::text;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_date_value(JSONB, TEXT, JSONB, JSONB, JSONB) IS
'A date operator of a compiled condition, evaluated for one record through the interpreter''s jl_date_* function. Raises 90272 for a rollup and 90926 for a filter field, naming the field, when the record holds a value the operator cannot read.';

-- The date argument of a date operator: a date or date-time column, a request
-- variable, a literal, or another date operator. Returns its SQL as jsonb and a
-- value of the same kind for jsonlogic_to_sql_condition_date_op to check the
-- operator with.
--
-- An argument that is the same for every record of a statement - a literal,
-- $now, $today, or a date operator over those - also carries its value as
-- jl_date_utc reads it: native, a UTC timestamp to the second, or a date when
-- native_date_only. A literal is read here, once; one jl_date_utc refuses is
-- left without a native form, and the operator's own check refuses it.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_date_arg(p_node JSONB, p_rel TEXT, p_alias TEXT, p_ctx JSONB DEFAULT NULL)
RETURNS JSONB AS $fn$
DECLARE
    v_arg    JSONB;
    v_moment TIMESTAMP;
BEGIN
    IF jsonb_typeof(p_node) = 'string' THEN
        IF common.jl_date_is_date_only(p_node) THEN
            RETURN jsonb_build_object('json_sql', format('%L::pg_catalog.jsonb', p_node::text), 'sample', p_node,
                                      'native', format('%L::pg_catalog.date', p_node #>> '{}'), 'native_date_only', TRUE);
        END IF;
        BEGIN
            v_moment := common.jl_date_utc('filter', p_node);
        EXCEPTION WHEN SQLSTATE '90915' OR data_exception THEN
            RETURN jsonb_build_object('json_sql', format('%L::pg_catalog.jsonb', p_node::text), 'sample', p_node);
        END;
        RETURN jsonb_build_object('json_sql', format('%L::pg_catalog.jsonb', p_node::text), 'sample', p_node,
                                  'native', format('%L::timestamp', to_char(v_moment, 'YYYY-MM-DD HH24:MI:SS')),
                                  'native_date_only', FALSE);
    END IF;
    IF jsonb_typeof(p_node) <> 'object' THEN
        PERFORM common.jsonlogic_to_sql_condition_problem('a date operator takes a date column, a date literal or another date operator');
    END IF;
    v_arg := common.jsonlogic_to_sql_condition_operand(p_node, p_rel, p_alias, p_ctx);
    IF v_arg ->> 'type' NOT IN ('date', 'timestamp with time zone') THEN
        PERFORM common.jsonlogic_to_sql_condition_problem(format('%s is not a date', p_node));
    END IF;
    IF v_arg ? 'json_sql' THEN
        RETURN v_arg;
    END IF;
    RETURN jsonb_build_object(
        'json_sql', format('pg_catalog.to_jsonb(%s)', v_arg ->> 'sql'),
        'sample',   CASE v_arg ->> 'type' WHEN 'date' THEN '"2000-01-31"'::jsonb
                                          ELSE '"2000-01-31T00:00:00+00:00"'::jsonb END)
        || CASE WHEN v_arg ? 'native'
                THEN jsonb_build_object('native', v_arg -> 'native', 'native_date_only', v_arg -> 'native_date_only')
                ELSE '{}'::jsonb END;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_date_arg(JSONB, TEXT, TEXT, JSONB) IS
'Compiles the date argument of a date operator in a condition to SQL yielding jsonb, or raises 90927.';

-- A date operator used as a value.
--
-- Over a column it compiles to a call of the interpreter's own jl_date_*
-- function, through jsonlogic_to_sql_date_value: a compiled rule and a
-- validation rule cannot disagree about it, because there is no second
-- implementation to keep equivalent. The price is a function call per record,
-- with a subtransaction, about 12 µs.
--
-- date_add, date_trunc and to_date over arguments that are the same for every
-- record of a statement - literals, $now, $today, and such operators nested -
-- compile to native SQL instead, which costs no call per record: a filter of
-- date_add($now, -90, "day") over 20,000 records took about 4 ms instead of
-- 250. The native SQL is the arithmetic of jl_date_add,
-- jl_date_trunc and jl_to_date themselves: the UTC timestamp to the second
-- that jl_date_utc reads, plus make_interval or an ISO 8601 duration, or
-- date_trunc, or the date, and the result to the second as jl_date_render
-- writes it. 0556_test_filter_fields.sql compares the two over every unit,
-- month ends, leap days, durations, $now and $today. date_part, date_diff and
-- date_format keep the call: they are rare over constants, and native SQL for
-- them would need equivalence of its own.
--
-- The operator name reaches the SQL only after jsonlogic_to_sql_condition_operand
-- has matched it against a fixed list, and every literal goes through %L as jsonb.
--
-- The arguments are checked by running the interpreter once, with a value of the
-- right kind in place of each column. That applies its own lists of units, parts
-- and tokens and its refusal of a time of day on a date-only value, so a rule
-- that could never work is refused when it is saved and not when it first runs.
-- A column can still hold a value its sample does not stand for, a date of
-- infinity among them; jsonlogic_to_sql_date_value refuses such a record.
--
-- A duration column against a date column is refused here for that reason. It may
-- hold a time of day in some rows and not others, so it would fail on a record
-- that has nothing wrong with it.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_date_op(p_op TEXT, p_args JSONB, p_rel TEXT, p_alias TEXT, p_ctx JSONB DEFAULT NULL)
RETURNS JSONB AS $fn$
DECLARE
    v_args    JSONB := CASE WHEN jsonb_typeof(p_args) = 'array' THEN p_args ELSE jsonb_build_array(p_args) END;
    v_n       INTEGER := jsonb_array_length(CASE WHEN jsonb_typeof(p_args) = 'array' THEN p_args ELSE jsonb_build_array(p_args) END);
    v_sql     TEXT[] := ARRAY[]::TEXT[];
    v_samples JSONB := '[]'::jsonb;
    v_arg     JSONB;
    v_col     JSONB;
    v_result  JSONB;
    v_type    TEXT;
    v_json    TEXT;
    v_date    JSONB;
    v_const   BOOLEAN := TRUE;
    v_native  TEXT;
    v_span    TEXT;
    v_count   INTEGER;
BEGIN
    IF NOT ((p_op = 'date_add' AND v_n IN (2, 3))
         OR (p_op = 'date_diff' AND v_n = 3)
         OR (p_op IN ('date_part', 'date_trunc', 'date_format') AND v_n = 2)
         OR (p_op = 'to_date' AND v_n = 1)) THEN
        PERFORM common.jsonlogic_to_sql_condition_problem(format('%s has the wrong number of arguments', p_op));
    END IF;

    FOR v_i IN 0 .. v_n - 1 LOOP
        v_arg := v_args -> v_i;
        IF v_i = 0 OR (p_op = 'date_diff' AND v_i = 1) THEN
            v_col := common.jsonlogic_to_sql_condition_date_arg(v_arg, p_rel, p_alias, p_ctx);
            v_sql := v_sql || (v_col ->> 'json_sql');
            v_samples := v_samples || jsonb_build_array(v_col -> 'sample');
            v_date := COALESCE(v_date, v_col);
            v_const := v_const AND v_col ? 'native';
        ELSIF p_op = 'date_add' AND v_i = 1 AND jsonb_typeof(v_arg) = 'object' THEN
            v_const := FALSE;
            v_col := common.jsonlogic_to_sql_condition_operand(v_arg, p_rel, p_alias, p_ctx);
            IF v_n = 2 THEN
                IF v_col ->> 'kind' IS DISTINCT FROM 'interval' THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem(format('%s is not a duration', v_arg));
                END IF;
                IF common.jl_date_is_date_only(v_samples -> 0) THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem('a duration column may hold a time of day, which a date cannot take');
                END IF;
                v_sql := v_sql || format('common.jsonlogic_to_sql_interval_iso(%s)', v_col ->> 'sql');
                v_samples := v_samples || '["PT0S"]'::jsonb;
            ELSE
                IF v_col ->> 'type' NOT IN ('smallint', 'integer', 'bigint') THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem(format('%s is not a whole number', v_arg));
                END IF;
                v_sql := v_sql || COALESCE(v_col ->> 'json_sql', format('pg_catalog.to_jsonb(%s)', v_col ->> 'sql'));
                v_samples := v_samples || jsonb_build_array(COALESCE(v_col -> 'sample', '1'::jsonb));
            END IF;
        ELSIF jsonb_typeof(v_arg) = 'string' OR (p_op = 'date_add' AND v_i = 1 AND jsonb_typeof(v_arg) = 'number') THEN
            v_sql := v_sql || format('%L::pg_catalog.jsonb', v_arg::text);
            v_samples := v_samples || jsonb_build_array(v_arg);
        ELSE
            PERFORM common.jsonlogic_to_sql_condition_problem(format('%s takes its unit, part, pattern or amount as a literal', p_op));
        END IF;
    END LOOP;

    BEGIN
        v_result := evaluate_json_logic(jsonb_build_object(p_op, v_samples), '{}'::jsonb);
    EXCEPTION
        WHEN SQLSTATE '90915' OR SQLSTATE '90916' OR SQLSTATE '90917' OR SQLSTATE '90918' OR data_exception THEN
            PERFORM common.jsonlogic_to_sql_condition_problem(format('%s cannot take the arguments %s', p_op, v_args));
    END;
    -- Columns are checked with values that are never null, so a null here means a
    -- blank literal: the interpreter answers null for one before it looks at the
    -- other arguments, which would leave them unchecked, in a rule whose value
    -- could never be anything but null.
    IF v_result IS NULL OR jsonb_typeof(v_result) = 'null' THEN
        PERFORM common.jsonlogic_to_sql_condition_problem(format('%s cannot take a blank date or amount: %s', p_op, v_args));
    END IF;

    -- jsonlogic_to_sql_date_value takes three arguments whatever the operator.
    WHILE cardinality(v_sql) < 3 LOOP
        v_sql := v_sql || 'NULL::pg_catalog.jsonb'::text;
    END LOOP;
    v_type := CASE p_op
        WHEN 'date_diff'   THEN 'bigint'
        WHEN 'date_part'   THEN 'bigint'
        WHEN 'date_format' THEN 'text'
        WHEN 'to_date'     THEN 'date'
        ELSE CASE WHEN common.jl_date_is_date_only(v_result) THEN 'date' ELSE 'timestamp with time zone' END
    END;
    v_json := format('common.jsonlogic_to_sql_date_value(%L::pg_catalog.jsonb, %L, %s)',
                     COALESCE(p_ctx, '{}'::jsonb)::text, p_op, array_to_string(v_sql, ', '));

    -- The arguments passed the interpreter above, so the unit is on its list,
    -- the amount is a whole number and a date-only value takes no time of day.
    -- The unit and the duration reach the SQL through %L, the whole number as
    -- an integer.
    IF v_const AND p_op IN ('date_add', 'date_trunc', 'to_date') THEN
        IF p_op = 'date_add' AND v_n = 3 THEN
            v_count := (v_args ->> 1)::numeric::int;
            v_span := CASE v_args ->> 2
                WHEN 'year'    THEN format('pg_catalog.make_interval(years => %s)', v_count)
                WHEN 'quarter' THEN format('pg_catalog.make_interval(months => %s)', v_count * 3)
                WHEN 'month'   THEN format('pg_catalog.make_interval(months => %s)', v_count)
                WHEN 'week'    THEN format('pg_catalog.make_interval(weeks => %s)', v_count)
                WHEN 'day'     THEN format('pg_catalog.make_interval(days => %s)', v_count)
                WHEN 'hour'    THEN format('pg_catalog.make_interval(hours => %s)', v_count)
                WHEN 'minute'  THEN format('pg_catalog.make_interval(mins => %s)', v_count)
                ELSE                format('pg_catalog.make_interval(secs => %s)', v_count)
            END;
        ELSIF p_op = 'date_add' THEN
            v_span := format('%L::interval', v_args ->> 1);
        END IF;
        v_native := CASE
            WHEN p_op = 'to_date' AND (v_date -> 'native_date_only')::boolean
                THEN v_date ->> 'native'
            WHEN p_op = 'to_date'
                THEN format('(%s)::pg_catalog.date', v_date ->> 'native')
            WHEN p_op = 'date_trunc' AND (v_date -> 'native_date_only')::boolean
                THEN format('pg_catalog.date_trunc(%L, (%s)::timestamp)::pg_catalog.date', v_args ->> 1, v_date ->> 'native')
            WHEN p_op = 'date_trunc'
                THEN format('pg_catalog.date_trunc(%L, %s)', v_args ->> 1, v_date ->> 'native')
            WHEN (v_date -> 'native_date_only')::boolean
                THEN format('((%s)::timestamp + %s)::pg_catalog.date', v_date ->> 'native', v_span)
            ELSE format('pg_catalog.date_trunc(''second'', (%s) + %s)', v_date ->> 'native', v_span)
        END;
        RETURN jsonb_build_object(
            'json_sql',         v_json,
            'sql',              CASE WHEN v_type = 'date' THEN format('(%s)', v_native)
                                     ELSE format('((%s) AT TIME ZONE ''UTC'')', v_native) END,
            'type',             v_type,
            'kind',             'other',
            'is_var',           TRUE,
            'sample',           v_result,
            'native',           v_native,
            'native_date_only', v_type = 'date');
    END IF;

    RETURN jsonb_build_object(
        'json_sql', v_json,
        'sql',      format('(%s #>> ''{}'')::%s', v_json, common.jsonlogic_to_sql_condition_type(v_type)),
        'type',     v_type,
        'kind',     'other',
        'is_var',   TRUE,
        'sample',   v_result);
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_date_op(TEXT, JSONB, TEXT, TEXT, JSONB) IS
'Compiles a date operator used as a value in a condition: over constant arguments date_add, date_trunc and to_date to native SQL with the arithmetic of their jl_date_* function, anything else to a typed call of jsonlogic_to_sql_date_value, which runs the interpreter''s jl_date_* function for each record. Raises 90927 for what it refuses.';

-- An operand of a comparison: a var, a literal or a date operator. Any other
-- operator object is refused here, which is what keeps arithmetic and the other
-- custom operators out.
--
-- In a filter field, {"var": "$now"} and {"var": "$today"} are the moment and
-- the UTC date of the statement, the values jl_request_context gives a rule.
-- They are statement-constant, so the planner evaluates them once. $user_id and
-- $role_ids are admitted only in the comparisons jsonlogic_to_sql_condition_caller
-- compiles, which take them before they get here: one reaching an operand
-- stands anywhere else, and is refused naming it. No other request variable is
-- admitted.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_operand(p_node JSONB, p_rel TEXT, p_alias TEXT, p_ctx JSONB DEFAULT NULL)
RETURNS JSONB AS $fn$
DECLARE
    v_op TEXT;
BEGIN
    IF jsonb_typeof(p_node) = 'object' THEN
        IF (SELECT count(*) FROM jsonb_object_keys(p_node)) <> 1 THEN
            PERFORM common.jsonlogic_to_sql_condition_problem('an operator object has exactly one key');
        END IF;
        SELECT k INTO v_op FROM jsonb_object_keys(p_node) k;
        IF v_op = ANY (ARRAY['date_add', 'date_diff', 'date_part', 'date_trunc', 'to_date', 'date_format']) THEN
            RETURN common.jsonlogic_to_sql_condition_date_op(v_op, p_node -> v_op, p_rel, p_alias, p_ctx);
        END IF;
        IF v_op <> 'var' THEN
            PERFORM common.jsonlogic_to_sql_condition_problem(format('operator %s cannot be used as a value in a filter', v_op));
        END IF;
        IF jsonb_typeof(p_node -> 'var') <> 'string' THEN
            PERFORM common.jsonlogic_to_sql_condition_problem('var takes a plain column name, without a path or a default');
        END IF;
        IF p_ctx ->> 'kind' = 'filter' AND (p_node ->> 'var') LIKE '$%' THEN
            CASE p_node ->> 'var'
                WHEN '$now' THEN
                    RETURN jsonb_build_object('sql', 'CURRENT_TIMESTAMP', 'type', 'timestamp with time zone',
                                              'kind', 'other', 'is_var', TRUE,
                                              'native', 'pg_catalog.date_trunc(''second'', CURRENT_TIMESTAMP AT TIME ZONE ''UTC'')',
                                              'native_date_only', FALSE);
                WHEN '$today' THEN
                    RETURN jsonb_build_object('sql', '(CURRENT_TIMESTAMP AT TIME ZONE ''UTC'')::pg_catalog.date', 'type', 'date',
                                              'kind', 'other', 'is_var', TRUE,
                                              'native', '(CURRENT_TIMESTAMP AT TIME ZONE ''UTC'')::pg_catalog.date',
                                              'native_date_only', TRUE);
                WHEN '$user_id' THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem(
                        '$user_id can only be compared with == or != with an integer column');
                WHEN '$role_ids' THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem(
                        '$role_ids can only be the list of in, after an integer column');
                ELSE
                    PERFORM common.jsonlogic_to_sql_condition_problem(format(
                        '%s is a request variable; a filter field can use only $now, $today, $user_id and $role_ids', p_node ->> 'var'));
            END CASE;
        END IF;
        RETURN common.jsonlogic_to_sql_condition_column(p_node ->> 'var', p_rel, p_alias);
    ELSIF jsonb_typeof(p_node) IN ('string', 'number', 'boolean', 'null') THEN
        RETURN jsonb_build_object('literal', p_node, 'is_var', FALSE);
    END IF;
    PERFORM common.jsonlogic_to_sql_condition_problem('an operand must be a column (var), a literal or null');
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_operand(JSONB, TEXT, TEXT, JSONB) IS
'Classifies an operand of a comparison in a condition as a column, a request variable of a filter field ($now, $today), a date operator or a literal, or raises 90927; $user_id and $role_ids are refused here, outside the comparisons jsonlogic_to_sql_condition_caller compiles.';

-- The operands of one comparison, as SQL. The first column among them anchors
-- the type every literal is cast to, so '5' meets a numeric column as a number
-- and a date column as a date; with no column the literals keep their own type.
--
-- A date compared with a date-time is read as midnight UTC. Left to PostgreSQL,
-- the implicit cast from date to timestamptz takes midnight in the session's
-- TimeZone, and the same rule would match other records for a client in
-- another zone.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_operands(p_args JSONB, p_rel TEXT, p_alias TEXT, p_allow_null BOOLEAN, p_ctx JSONB DEFAULT NULL)
RETURNS TEXT[] AS $fn$
DECLARE
    v_node   JSONB;
    v_op     JSONB;
    v_ops    JSONB[] := ARRAY[]::JSONB[];
    v_anchor JSONB;
    v_out    TEXT[] := ARRAY[]::TEXT[];
    v_mixed  BOOLEAN;
BEGIN
    FOR v_node IN SELECT a FROM jsonb_array_elements(p_args) a LOOP
        v_op := common.jsonlogic_to_sql_condition_operand(v_node, p_rel, p_alias, p_ctx);
        -- A duration column exists here only to be an argument of date_add.
        IF v_op ->> 'kind' = 'interval' THEN
            PERFORM common.jsonlogic_to_sql_condition_problem(format('column %s has type interval, which a filter cannot compare', v_node ->> 'var'));
        END IF;
        v_ops := v_ops || v_op;
    END LOOP;
    SELECT bool_or(o ->> 'type' = 'date') AND bool_or(o ->> 'type' = 'timestamp with time zone')
      INTO v_mixed
      FROM unnest(v_ops) o
     WHERE (o ->> 'is_var')::boolean;
    IF v_mixed THEN
        SELECT array_agg(CASE WHEN (o ->> 'is_var')::boolean AND o ->> 'type' = 'date'
                              THEN o || jsonb_build_object(
                                       'sql',  format('((%s)::timestamp AT TIME ZONE ''UTC'')', o ->> 'sql'),
                                       'type', 'timestamp with time zone')
                              ELSE o END ORDER BY n)
          INTO v_ops
          FROM unnest(v_ops) WITH ORDINALITY AS t(o, n);
    END IF;
    FOREACH v_op IN ARRAY v_ops LOOP
        IF v_anchor IS NULL AND (v_op ->> 'is_var')::boolean THEN
            v_anchor := v_op;
        END IF;
    END LOOP;
    FOREACH v_op IN ARRAY v_ops LOOP
        IF (v_op ->> 'is_var')::boolean THEN
            v_out := v_out || (v_op ->> 'sql');
        ELSE
            IF jsonb_typeof(v_op -> 'literal') = 'null' AND NOT p_allow_null THEN
                PERFORM common.jsonlogic_to_sql_condition_problem('null can only be compared with == or !=');
            END IF;
            v_out := v_out || common.jsonlogic_to_sql_condition_literal(v_op -> 'literal', v_anchor ->> 'type', v_anchor ->> 'kind');
        END IF;
    END LOOP;
    RETURN v_out;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_operands(JSONB, TEXT, TEXT, BOOLEAN, JSONB) IS
'Compiles the operands of one comparison in a condition to SQL, casting every literal to the type of the first column among them and a date compared with a date-time to midnight UTC.';

-- The comparisons that read the caller, recognized without raising, for the
-- two consumers that write them as SQL: the filter compiler
-- (jsonlogic_to_sql_condition_caller below) and the select_rule policies
-- (build_select_rule_policy, 0210_computed_validation.sql), which check the
-- same comparisons once per statement, with sub-selects in place of the
-- inlined readers. One check, so the two can never disagree about which
-- comparison is one of these shapes:
--   {"==": [{"var": c}, {"var": "$user_id"}]}, either order
--   {"!=": [...]}, the same operands
--   {"in": [{"var": c}, {"var": "$role_ids"}]}
-- c is a smallint, integer or bigint column by its catalog type
-- (jsonlogic_to_sql_condition_column_check); the keys of users and roles are
-- bigint. Exactly two operands, because the interpreter evaluates every
-- operand, so a third that raises would hide the row, and the var a single
-- key holding a plain column name.
--
-- NULL when the comparison has not exactly two operands or reads neither
-- variable; {variable, problem} when it reads one in any other shape, the
-- problem being the text the filter compiler raises: another operator, a
-- literal, a column that is not an integer, both variables at once;
-- {variable, column} for one of the shapes above.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_caller_check(p_op TEXT, p_args JSONB, p_rel TEXT)
RETURNS JSONB AS $fn$
DECLARE
    v_var     TEXT;
    v_problem TEXT;
    v_node    JSONB;
    v_col     JSONB;
BEGIN
    IF jsonb_typeof(p_args) IS DISTINCT FROM 'array' THEN
        RETURN NULL;
    END IF;
    IF jsonb_array_length(p_args) <> 2 THEN
        RETURN NULL;
    END IF;
    SELECT a ->> 'var' INTO v_var
      FROM jsonb_array_elements(p_args) WITH ORDINALITY AS t(a, n)
     WHERE a IN ('{"var": "$user_id"}'::jsonb, '{"var": "$role_ids"}'::jsonb)
     ORDER BY t.n
     LIMIT 1;
    IF v_var IS NULL THEN
        RETURN NULL;
    END IF;
    v_problem := CASE v_var
        WHEN '$user_id' THEN '$user_id can only be compared with == or != with an integer column'
        ELSE '$role_ids can only be the list of in, after an integer column' END;

    IF p_op IN ('==', '!=') AND v_var = '$user_id' THEN
        v_node := CASE WHEN p_args -> 0 = '{"var": "$user_id"}'::jsonb THEN p_args -> 1 ELSE p_args -> 0 END;
    ELSIF p_op = 'in' AND p_args -> 1 = '{"var": "$role_ids"}'::jsonb THEN
        v_node := p_args -> 0;
    ELSE
        RETURN jsonb_build_object('variable', v_var, 'problem', v_problem);
    END IF;
    IF jsonb_typeof(v_node) <> 'object'
       OR (SELECT count(*) FROM jsonb_object_keys(v_node)) <> 1
       OR jsonb_typeof(v_node -> 'var') IS DISTINCT FROM 'string'
       OR (v_node ->> 'var') LIKE '$%' THEN
        RETURN jsonb_build_object('variable', v_var, 'problem', v_problem);
    END IF;
    v_col := common.jsonlogic_to_sql_condition_column_check(v_node ->> 'var', p_rel);
    IF v_col ? 'problem' THEN
        RETURN jsonb_build_object('variable', v_var, 'problem', v_col ->> 'problem');
    END IF;
    IF v_col ->> 'type' NOT IN ('smallint', 'integer', 'bigint') THEN
        RETURN jsonb_build_object('variable', v_var, 'problem', format(
            '%s compares only with an integer column; column %s has type %s', v_var, v_node ->> 'var', v_col ->> 'type'));
    END IF;
    RETURN jsonb_build_object('variable', v_var, 'column', v_node ->> 'var');
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_caller_check(TEXT, JSONB, TEXT) IS
'Recognizes, without raising, a comparison of two operands that reads the caller: $user_id with == or != against an integer column in either order, or an integer column in $role_ids. Returns {variable, column} for one of those shapes, {variable, problem} for another use of the two variables, NULL for a comparison that reads neither. Shared by the filter compiler (jsonlogic_to_sql_condition_caller) and the select_rule policies (build_select_rule_policy).';

-- The comparisons of a filter field that read the caller, the closed set that
-- "mine" is built from (jsonlogic_to_sql_condition_caller_check), as the
-- filter writes them:
--   == $user_id
--       (($1).c = rbac.caller_id() AND ($1).c IS NOT NULL AND rbac.caller_id() IS NOT NULL)
--   != $user_id
--       NOT (the form above)
--   in $role_ids
--       (($1).c = ANY (rbac.caller_role_ids()) AND ($1).c IS NOT NULL)
-- Each form is two-valued by construction: false, never NULL, for a NULL
-- column and without a user (rbac.caller_id() is NULL then, and
-- rbac.caller_role_ids() empty), so != and ! mean "not mine" and include the
-- records with no owner, as the interpreter answers. The column stands bare on
-- one side of = against a reader the planner inlines, with no COALESCE around
-- it, which is what lets an index answer "mine", under row-level security too
-- (rbac.caller_id, 0080_rbac_functions.sql).
--
-- NULL when the comparison reads neither variable, for the caller to compile
-- it as any other. A comparison that reads one in any other shape is refused,
-- naming it. Only a filter field reads them; for a rollup this answers NULL,
-- and the column lookup refuses the variable.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_caller(p_op TEXT, p_args JSONB, p_rel TEXT, p_alias TEXT, p_ctx JSONB DEFAULT NULL)
RETURNS TEXT AS $fn$
DECLARE
    v_term JSONB;
    v_col  TEXT;
    v_form TEXT;
BEGIN
    IF p_ctx ->> 'kind' IS DISTINCT FROM 'filter' THEN
        RETURN NULL;
    END IF;
    v_term := common.jsonlogic_to_sql_condition_caller_check(p_op, p_args, p_rel);
    IF v_term IS NULL THEN
        RETURN NULL;
    END IF;
    IF v_term ? 'problem' THEN
        PERFORM common.jsonlogic_to_sql_condition_problem(v_term ->> 'problem');
    END IF;
    v_col := CASE p_alias WHEN '($1)' THEN format('($1).%I', v_term ->> 'column')
                          ELSE format('%I.%I', p_alias, v_term ->> 'column') END;

    IF p_op = 'in' THEN
        RETURN format('(%1$s = ANY (rbac.caller_role_ids()) AND %1$s IS NOT NULL)', v_col);
    END IF;
    v_form := format('(%1$s = rbac.caller_id() AND %1$s IS NOT NULL AND rbac.caller_id() IS NOT NULL)', v_col);
    RETURN CASE WHEN p_op = '!=' THEN format('NOT (%s)', v_form) ELSE v_form END;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_caller(TEXT, JSONB, TEXT, TEXT, JSONB) IS
'Compiles a comparison of a filter field that reads the caller ($user_id with == or != against an integer column, an integer column in $role_ids) to its two-valued SQL over rbac.caller_id() or rbac.caller_role_ids(); NULL for a comparison that reads neither, or outside a filter field. Raises 90927 for any other use of the two variables.';

-- A condition. Recursive for and, or, ! and !!.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_cond(p_node JSONB, p_rel TEXT, p_alias TEXT, p_ctx JSONB DEFAULT NULL)
RETURNS TEXT AS $fn$
DECLARE
    v_op    TEXT;
    v_args  JSONB;
    v_n     INTEGER;
    v_parts TEXT[];
    v_item  JSONB;
    v_col   JSONB;
    v_var   JSONB;
    v_lit   JSONB;
    v_json  TEXT;
    v_coll  TEXT := '';
    v_mine  TEXT;
BEGIN
    IF jsonb_typeof(p_node) = 'boolean' THEN
        RETURN CASE WHEN (p_node #>> '{}') = 'true' THEN 'TRUE' ELSE 'FALSE' END;
    END IF;
    IF jsonb_typeof(p_node) <> 'object' THEN
        PERFORM common.jsonlogic_to_sql_condition_problem('a condition must be a comparison, and, or, !, a boolean column or a boolean');
    END IF;
    IF p_node = '{}'::jsonb THEN
        RETURN 'TRUE';
    END IF;
    -- One key, always: a second key would be silently dropped by a compiler
    -- that read the first, and silently is the one way this must not fail.
    IF (SELECT count(*) FROM jsonb_object_keys(p_node)) <> 1 THEN
        PERFORM common.jsonlogic_to_sql_condition_problem('an operator object has exactly one key');
    END IF;
    SELECT k INTO v_op FROM jsonb_object_keys(p_node) k;
    v_args := p_node -> v_op;
    -- JsonLogic lets a single argument stand alone: {"!": x} is {"!": [x]}.
    IF jsonb_typeof(v_args) <> 'array' THEN
        v_args := jsonb_build_array(v_args);
    END IF;
    v_n := jsonb_array_length(v_args);

    CASE v_op
        WHEN 'and', 'or' THEN
            IF v_n < 1 THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('%s needs at least one condition', v_op));
            END IF;
            SELECT array_agg(common.jsonlogic_to_sql_condition_cond(a, p_rel, p_alias, p_ctx) ORDER BY i) INTO v_parts
              FROM jsonb_array_elements(v_args) WITH ORDINALITY AS t(a, i);
            RETURN '(' || array_to_string(v_parts, CASE v_op WHEN 'and' THEN ' AND ' ELSE ' OR ' END) || ')';
        WHEN '!', '!!' THEN
            IF v_n <> 1 THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('%s takes exactly one condition', v_op));
            END IF;
            RETURN CASE v_op WHEN '!' THEN 'NOT (' ELSE '(' END || common.jsonlogic_to_sql_condition_cond(v_args -> 0, p_rel, p_alias, p_ctx) || ')';
        WHEN '==', '===', '!=', '!==' THEN
            IF v_n <> 2 THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('%s takes exactly two operands', v_op));
            END IF;
            v_mine := common.jsonlogic_to_sql_condition_caller(v_op, v_args, p_rel, p_alias, p_ctx);
            IF v_mine IS NOT NULL THEN
                RETURN v_mine;
            END IF;
            -- === and !== compare the types first, and a column has one type:
            -- against a literal of another JSON type the answer is the same
            -- for every row, which is never what the author meant. The
            -- compiled comparison casts the literal, so it would answer
            -- otherwise than the interpreter. null is of every type here.
            IF v_op IN ('===', '!==') THEN
                FOR v_item IN SELECT common.jsonlogic_to_sql_condition_operand(a, p_rel, p_alias, p_ctx)
                                FROM jsonb_array_elements(v_args) a LOOP
                    IF (v_item ->> 'is_var')::boolean THEN
                        v_var := COALESCE(v_var, v_item);
                    ELSIF v_item ? 'literal' THEN
                        v_lit := v_item -> 'literal';
                    END IF;
                END LOOP;
                IF v_var IS NOT NULL AND v_lit IS NOT NULL AND jsonb_typeof(v_lit) <> 'null' THEN
                    v_json := CASE
                        WHEN v_var ->> 'kind' = 'bool' THEN 'boolean'
                        WHEN v_var ->> 'type' LIKE 'numeric%'
                          OR v_var ->> 'type' IN ('smallint', 'integer', 'bigint', 'real', 'double precision') THEN 'number'
                        ELSE 'string' END;
                    IF jsonb_typeof(v_lit) <> v_json THEN
                        PERFORM common.jsonlogic_to_sql_condition_problem(format(
                            '%s compares the types first: the column holds a %s and %s is a %s',
                            v_op, v_json, v_lit::text, jsonb_typeof(v_lit)));
                    END IF;
                END IF;
            END IF;
            v_parts := common.jsonlogic_to_sql_condition_operands(v_args, p_rel, p_alias, TRUE, p_ctx);
            RETURN format('(%s IS %sDISTINCT FROM %s)',
                          v_parts[1], CASE WHEN v_op IN ('==', '===') THEN 'NOT ' ELSE '' END, v_parts[2]);
        WHEN '<', '<=', '>', '>=' THEN
            IF v_n NOT IN (2, 3) OR (v_n = 3 AND v_op NOT IN ('<', '<=')) THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('%s takes two operands (three for < and <=)', v_op));
            END IF;
            -- Text is ordered by code point, as the interpreter orders it,
            -- whatever the collation of the column or of the database: under a
            -- linguistic collation the same rule would match other rows here
            -- than in a validation rule. The collation of one operand decides
            -- for the comparison.
            IF EXISTS (SELECT 1
                         FROM jsonb_array_elements(v_args) a
                        CROSS JOIN LATERAL common.jsonlogic_to_sql_condition_operand(a, p_rel, p_alias, p_ctx) o
                        WHERE (o ->> 'is_var')::boolean AND o ->> 'type' = 'text') THEN
                v_coll := ' COLLATE pg_catalog."C"';
            END IF;
            v_parts := common.jsonlogic_to_sql_condition_operands(v_args, p_rel, p_alias, FALSE, p_ctx);
            IF v_n = 3 THEN
                RETURN format('(%s %s %s%s AND %s %s %s%s)',
                              v_parts[1], v_op, v_parts[2], v_coll, v_parts[2], v_op, v_parts[3], v_coll);
            END IF;
            RETURN format('(%s %s %s%s)', v_parts[1], v_op, v_parts[2], v_coll);
        WHEN 'in' THEN
            v_mine := common.jsonlogic_to_sql_condition_caller(v_op, v_args, p_rel, p_alias, p_ctx);
            IF v_mine IS NOT NULL THEN
                RETURN v_mine;
            END IF;
            IF v_n <> 2 OR jsonb_typeof(v_args -> 1) <> 'array' THEN
                PERFORM common.jsonlogic_to_sql_condition_problem('in takes a value and a list of literals');
            END IF;
            IF jsonb_array_length(v_args -> 1) = 0 THEN
                PERFORM common.jsonlogic_to_sql_condition_problem('the list of in is empty');
            END IF;
            FOR v_item IN SELECT a FROM jsonb_array_elements(v_args -> 1) a LOOP
                IF p_ctx ->> 'kind' = 'filter' AND v_item = '{"var": "$user_id"}'::jsonb THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem('$user_id cannot be an entry of the list of in; compare it with ==');
                END IF;
                IF jsonb_typeof(v_item) NOT IN ('string', 'number', 'boolean') THEN
                    PERFORM common.jsonlogic_to_sql_condition_problem('the list of in holds literals only');
                END IF;
            END LOOP;
            -- The value comes first, so it anchors the cast of every list entry.
            -- The interpreter looks for the value itself in the list, where a
            -- number equals no string, so against a number a string entry would
            -- match through its cast here and never in a validation rule. It is
            -- refused, as === refuses a literal of another type. A number entry
            -- against text is refused by jsonlogic_to_sql_condition_literal.
            -- Against == the interpreter reads a string as a number too, so ==
            -- takes one.
            v_col := common.jsonlogic_to_sql_condition_operand(v_args -> 0, p_rel, p_alias, p_ctx);
            IF (v_col ->> 'is_var')::boolean
               AND (v_col ->> 'type' LIKE 'numeric%'
                    OR v_col ->> 'type' IN ('smallint', 'integer', 'bigint', 'real', 'double precision')) THEN
                FOR v_item IN SELECT a FROM jsonb_array_elements(v_args -> 1) a LOOP
                    IF jsonb_typeof(v_item) = 'string' THEN
                        PERFORM common.jsonlogic_to_sql_condition_problem(format(
                            'in compares the types first: the value is a number and %s is a string', v_item::text));
                    END IF;
                END LOOP;
            END IF;
            v_parts := common.jsonlogic_to_sql_condition_operands(jsonb_build_array(v_args -> 0) || (v_args -> 1), p_rel, p_alias, FALSE, p_ctx);
            RETURN format('(%s IN (%s))', v_parts[1], array_to_string(v_parts[2:], ', '));
        WHEN 'var' THEN
            v_col := common.jsonlogic_to_sql_condition_operand(p_node, p_rel, p_alias, p_ctx);
            IF v_col ->> 'kind' <> 'bool' THEN
                PERFORM common.jsonlogic_to_sql_condition_problem(format('column %s is not boolean; compare it with == or similar', p_node ->> 'var'));
            END IF;
            RETURN v_col ->> 'sql';
        ELSE
            PERFORM common.jsonlogic_to_sql_condition_problem(format('operator %s is not supported in a filter', v_op));
    END CASE;
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_cond(JSONB, TEXT, TEXT, JSONB) IS
'Compiles one JsonLogic condition of the subset to a parenthesized SQL boolean expression over the record alias, or raises 90927.';

-- Whether a condition, compiled by jsonlogic_to_sql_condition_cond, can be
-- NULL for some record. Called only for a condition that has compiled, so its
-- shape is known to be valid. IS [NOT] DISTINCT FROM, TRUE, FALSE and the
-- caller's forms never are. An ordering comparison, an in with literals and a
-- bare boolean column are NULL exactly when one of their values is: a column
-- that is not NOT NULL in pg_attribute (a column of a view never is), or a
-- date operator, whose value can be NULL; a literal, $now and $today never
-- are. and, or, ! and !! can be NULL when one of their conditions can.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_nullable(p_node JSONB, p_rel TEXT)
RETURNS BOOLEAN AS $fn$
DECLARE
    v_op   TEXT;
    v_args JSONB;
BEGIN
    IF jsonb_typeof(p_node) <> 'object' OR p_node = '{}'::jsonb THEN
        RETURN FALSE;
    END IF;
    SELECT k INTO v_op FROM jsonb_object_keys(p_node) k;
    v_args := CASE WHEN jsonb_typeof(p_node -> v_op) = 'array' THEN p_node -> v_op
                   ELSE jsonb_build_array(p_node -> v_op) END;
    CASE
        WHEN v_op IN ('and', 'or', '!', '!!') THEN
            RETURN EXISTS (SELECT 1 FROM jsonb_array_elements(v_args) a
                            WHERE common.jsonlogic_to_sql_condition_nullable(a, p_rel));
        WHEN v_op IN ('==', '===', '!=', '!==') THEN
            RETURN FALSE;
        WHEN v_op = 'in' THEN
            IF v_args -> 1 = '{"var": "$role_ids"}'::jsonb THEN
                RETURN FALSE;
            END IF;
            -- The list holds literals only.
            v_args := jsonb_build_array(v_args -> 0);
        WHEN v_op = 'var' THEN
            v_args := jsonb_build_array(p_node);
        ELSE
            NULL;
    END CASE;
    RETURN EXISTS (
        SELECT 1
          FROM jsonb_array_elements(v_args) a
         WHERE jsonb_typeof(a) = 'object'
           AND (NOT a ? 'var'
                OR ((a ->> 'var') NOT LIKE '$%'
                    AND NOT EXISTS (SELECT 1
                                      FROM pg_catalog.pg_attribute c
                                     WHERE c.attrelid = pg_catalog.to_regclass(format('public.%I', p_rel))
                                       AND c.attname = a ->> 'var'
                                       AND c.attnum > 0 AND NOT c.attisdropped
                                       AND c.attnotnull))));
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_nullable(JSONB, TEXT) IS
'Whether a compiled condition can be NULL for some record of the relation: true when it holds a comparison, an in with literals or a bare boolean column over a column that is not NOT NULL or over a date operator. Used to place IS TRUE in a filter field''s condition.';

-- The condition of a filter field: two-valued, false where
-- jsonlogic_to_sql_condition_cond would answer NULL, without a COALESCE.
-- PostgreSQL counts a COALESCE as possibly leaky, so a filter written
-- COALESCE(<rule>, FALSE) hides every condition in it from an index and, under
-- row-level security, runs after the policy, row by row.
--
-- Outside any !, a condition that can be NULL (jsonlogic_to_sql_condition_nullable)
-- is written (...) IS TRUE where it stands, which answers what COALESCE(...,
-- FALSE) answers: (A AND B) IS TRUE is A IS TRUE AND B IS TRUE, and the same
-- holds for or, so and, or and !! pass the rule down and every filter answers
-- what COALESCE around the whole rule answers. A condition that cannot be
-- NULL stays as it is, so "mine and status in [...]" keeps its "mine"
-- conjuncts free for an index. The identity does not hold through !: a ! whose
-- condition can be NULL is (NOT (<condition, three-valued>)) IS TRUE, so ! over
-- a NULL comparison is false.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_filter(p_node JSONB, p_rel TEXT, p_alias TEXT, p_ctx JSONB)
RETURNS TEXT AS $fn$
DECLARE
    v_op    TEXT;
    v_args  JSONB;
    v_parts TEXT[];
    v_sql   TEXT;
BEGIN
    IF jsonb_typeof(p_node) = 'object' AND (SELECT count(*) FROM jsonb_object_keys(p_node)) = 1 THEN
        SELECT k INTO v_op FROM jsonb_object_keys(p_node) k;
        v_args := CASE WHEN jsonb_typeof(p_node -> v_op) = 'array' THEN p_node -> v_op
                       ELSE jsonb_build_array(p_node -> v_op) END;
        IF v_op IN ('and', 'or') AND jsonb_array_length(v_args) >= 1 THEN
            SELECT array_agg(common.jsonlogic_to_sql_condition_filter(a, p_rel, p_alias, p_ctx) ORDER BY i) INTO v_parts
              FROM jsonb_array_elements(v_args) WITH ORDINALITY AS t(a, i);
            RETURN '(' || array_to_string(v_parts, CASE v_op WHEN 'and' THEN ' AND ' ELSE ' OR ' END) || ')';
        END IF;
        IF v_op = '!!' AND jsonb_array_length(v_args) = 1 THEN
            RETURN '(' || common.jsonlogic_to_sql_condition_filter(v_args -> 0, p_rel, p_alias, p_ctx) || ')';
        END IF;
    END IF;
    -- Any other condition, ! among them, compiled as it is, and checked.
    v_sql := common.jsonlogic_to_sql_condition_cond(p_node, p_rel, p_alias, p_ctx);
    IF common.jsonlogic_to_sql_condition_nullable(p_node, p_rel) THEN
        RETURN format('(%s) IS TRUE', v_sql);
    END IF;
    RETURN v_sql;
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_filter(JSONB, TEXT, TEXT, JSONB) IS
'Compiles the condition of a filter field to a two-valued SQL boolean without COALESCE: a condition that can be NULL is wrapped in IS TRUE where it stands, below and, or and !!, and a ! over one that can be NULL as a whole. Raises 90927 as jsonlogic_to_sql_condition_cond does.';

CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition(p_rule JSONB, p_rel TEXT, p_alias TEXT, p_ctx JSONB DEFAULT NULL)
RETURNS TEXT AS $fn$
BEGIN
    IF p_rule IS NULL OR p_rule = '{}'::jsonb THEN
        RETURN 'TRUE';
    END IF;
    IF p_ctx ->> 'kind' = 'filter' THEN
        RETURN common.jsonlogic_to_sql_condition_filter(p_rule, p_rel, p_alias, p_ctx);
    END IF;
    RETURN common.jsonlogic_to_sql_condition_cond(p_rule, p_rel, p_alias, p_ctx);
END;
$fn$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition(JSONB, TEXT, TEXT, JSONB) IS
'Compiles a JsonLogic condition (the subset and, or, !, !!, comparisons, in, var and, as values, the date operators date_add, date_diff, date_part, date_trunc, to_date and date_format) to a SQL boolean over the given relation and alias. In a filter field (kind filter) it also takes $now and $today, and $user_id and $role_ids in the comparisons jsonlogic_to_sql_condition_caller compiles, and the result is two-valued without COALESCE (jsonlogic_to_sql_condition_filter); a rollup filter is compiled three-valued, as its WHERE reads it. Identifiers through %I after a catalog lookup, literals through %L cast to the column''s catalog type, every other operator refused with 90927. An empty rule is TRUE.';

-- A field rename rewrites the rules that name the field. jsonb prints a var as
-- "var": "<name>", which is the one form a column reference has in the subset
-- above, so the rewrite is a text replacement, the way rename_dd_jsonlogic_refs
-- rewrites set_record names.
CREATE OR REPLACE FUNCTION common.jsonlogic_to_sql_condition_rename_var(p_rule JSONB, p_old TEXT, p_new TEXT)
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $fn$
    SELECT replace(p_rule::text,
                   format('"var": %s', to_jsonb(p_old)::text),
                   format('"var": %s', to_jsonb(p_new)::text))::jsonb
$fn$;

COMMENT ON FUNCTION common.jsonlogic_to_sql_condition_rename_var(JSONB, TEXT, TEXT) IS
'Rewrites every {"var": "<old>"} of a compiled condition to {"var": "<new>"}. Used when a field is renamed, for rollup filters and filter fields alike.';

REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_problem(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_column_check(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_column(TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_type(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_literal(JSONB, TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_interval_iso(INTERVAL) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_date_value(JSONB, TEXT, JSONB, JSONB, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_date_arg(JSONB, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_date_op(TEXT, JSONB, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_operand(JSONB, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_operands(JSONB, TEXT, TEXT, BOOLEAN, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_caller_check(TEXT, JSONB, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_caller(TEXT, JSONB, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_cond(JSONB, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_nullable(JSONB, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_filter(JSONB, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition(JSONB, TEXT, TEXT, JSONB) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.jsonlogic_to_sql_condition_rename_var(JSONB, TEXT, TEXT) FROM PUBLIC;

-- A filter function is SECURITY INVOKER and inlined into the caller's query,
-- so a reader runs these two itself. Both compute only from their arguments.
GRANT EXECUTE ON FUNCTION common.jsonlogic_to_sql_date_value(JSONB, TEXT, JSONB, JSONB, JSONB) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.jsonlogic_to_sql_interval_iso(INTERVAL) TO semantius_user;

-- On an upgrade the data dictionary's definer code already runs as semantius_owner,
-- while a function that is new in this file, or has a new parameter list,
-- stays owned by the installer until 9900_owner_hardening.sql runs last. A
-- module applied in between writes fields through that code, which compiles
-- rollup filters and filter fields with the functions below, and a write to a
-- rollup's child under a filter with a date operator calls
-- jsonlogic_to_sql_date_value from the generated maintenance function.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'semantius_owner') THEN
        GRANT EXECUTE ON FUNCTION
            common.jsonlogic_to_sql_condition_problem(TEXT),
            common.jsonlogic_to_sql_condition_column_check(TEXT, TEXT),
            common.jsonlogic_to_sql_condition_column(TEXT, TEXT, TEXT),
            common.jsonlogic_to_sql_condition_type(TEXT),
            common.jsonlogic_to_sql_condition_literal(JSONB, TEXT, TEXT),
            common.jsonlogic_to_sql_date_value(JSONB, TEXT, JSONB, JSONB, JSONB),
            common.jsonlogic_to_sql_interval_iso(INTERVAL),
            common.jsonlogic_to_sql_condition_date_arg(JSONB, TEXT, TEXT, JSONB),
            common.jsonlogic_to_sql_condition_date_op(TEXT, JSONB, TEXT, TEXT, JSONB),
            common.jsonlogic_to_sql_condition_operand(JSONB, TEXT, TEXT, JSONB),
            common.jsonlogic_to_sql_condition_operands(JSONB, TEXT, TEXT, BOOLEAN, JSONB),
            common.jsonlogic_to_sql_condition_caller_check(TEXT, JSONB, TEXT),
            common.jsonlogic_to_sql_condition_caller(TEXT, JSONB, TEXT, TEXT, JSONB),
            common.jsonlogic_to_sql_condition_cond(JSONB, TEXT, TEXT, JSONB),
            common.jsonlogic_to_sql_condition_nullable(JSONB, TEXT),
            common.jsonlogic_to_sql_condition_filter(JSONB, TEXT, TEXT, JSONB),
            common.jsonlogic_to_sql_condition(JSONB, TEXT, TEXT, JSONB),
            common.jsonlogic_to_sql_condition_rename_var(JSONB, TEXT, TEXT)
        TO semantius_owner;
    END IF;
END $$;
