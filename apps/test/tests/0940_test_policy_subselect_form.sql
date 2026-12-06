-- Every RLS policy predicate that calls rbac.has_permission() or rbac.has_any_permission()
-- must do so through a scalar sub-select,
--     USING ((SELECT rbac.has_permission('x')))
-- never the bare form
--     USING (rbac.has_permission('x'))
-- The bare form is a per-row Filter: PostgreSQL re-evaluates the call for every row scanned
-- (1.7 s on a 100k-row table). Wrapping it costs nothing and is the only shape that lets the
-- planner lift the check out of the scan. Same result, same session context, evaluated at
-- execution time either way.
--
-- WHAT THIS TEST CHECKS, AND WHAT IT DOES NOT. It checks the FORM - that the call sits inside
-- a sub-select - and nothing beyond it. How often the sub-select then runs depends on whether
-- it is correlated:
--   uncorrelated - it references no column of the scanned row, so the planner makes it an
--     InitPlan, runs it once per statement and treats the result as a constant (about 10 ms
--     against the 1.7 s above);
--   correlated - it references a column, so it stays a SubPlan and is evaluated per row, which
--     costs what the bare form costs.
-- Both pass here. Telling them apart takes EXPLAIN on a policy-guarded query and a look for
-- SubPlan against InitPlan, which this file does not do.
--
-- Every permission check the generators emit is uncorrelated: they interpolate the permission
-- NAME as a literal through %L, so no column reference can appear inside the sub-select. A
-- rule that depends on the row - modules, whose rows are visible to whoever holds the row's
-- own view_permission - is a select_rule, evaluated by the generated select_rule_<table>
-- predicate per row, not a correlated permission sub-select.
--
-- Part 1 sweeps the installed catalog: no policy in any schema may contain a bare call.
-- Part 2 drives every policy generator on throwaway entities and re-checks, so an edit that
-- reintroduces `USING (rbac.has_permission(%L))` in a generator fails here even though the
-- install-time catalog stays clean:
--   create_dd_table            (0160_dd_functions.sql, entity INSERT, through create_entity_policies)
--   update_entity_policies     (0160_dd_functions.sql, edit_permission UPDATE)
--   build_select_rule_policy   (0210_computed_validation.sql, the permission-only branch and the rule branch)
--   enable_dd_table            (0180_managed_enable.sql, managed FALSE -> TRUE)
-- create_entity_policies, update_entity_policies and enable_dd_table emit only the INSERT policy
-- themselves and hand SELECT, UPDATE and DELETE to build_select_rule_policy, so every policy text
-- the data dictionary can generate is produced by one of the steps below, or, for the semi-join on
-- entities built into the policies of fields, by the policies of fields that Part 1 sweeps: that
-- predicate calls no permission reader, and the policies of entities are swept on entities
-- itself.
--
-- The same rule and the same reasoning cover common.jl_request_context(), the statement-constant
-- JsonLogic context that the select_rule policies pass into the per-row predicate. A bare call
-- there resolves the request once per scanned row, which is the cost the two-argument predicate
-- exists to avoid. They cover rbac.user_role_ids() too, which the terms of a select_rule checked
-- as SQL and the change side of an attachable entity read for $role_ids
-- (dd_policy_caller_term, 0160_dd_functions.sql): a call in any other position, such as
-- IN (SELECT unnest(rbac.user_role_ids())), is left over after the strip and fails here.
--
-- Detection: pg_policies renders the sub-select form as
--     ( SELECT rbac.has_permission('x'::text) AS has_permission)
-- Strip every `SELECT rbac.has_...(`, `SELECT rbac.user_role_ids(` or `SELECT common.jl_request_context(`
-- occurrence from qual and with_check; any such call left over is a bare, per-row call. The strip pattern allows parens
-- between SELECT and the call, because a caller that casts or indexes the result - for example
-- (SELECT (common.jl_request_context() ->> '$user_id')::int) - deparses with one or two of them, and a
-- pattern without that allowance would skip the strip and then report the residue as a failure.
-- The schema of jl_request_context is optional in the pattern: pg_get_expr leaves it out when the
-- reading session has common on its search path, and writes it otherwise.
-- The positive assertions (count of sub-select-form policies) keep the sweep from passing
-- vacuously on a table that lost its permission check altogether.
--
-- Fixtures: user3 = Administrator. No DDL is issued as the request role (it cannot); the
-- one helper is a temporary function, created before authenticate_as.
BEGIN;

SELECT plan(16);

-- Whether a policy calls a permission check or a reader of the caller outside a
-- sub-select: the sub-select form is stripped first, so a call that is left is bare.
CREATE FUNCTION pg_temp.has_bare_reader(p_qual TEXT, p_check TEXT) RETURNS BOOLEAN LANGUAGE sql IMMUTABLE AS $$
    SELECT regexp_replace(coalesce(p_qual, '') || ' ' || coalesce(p_check, ''),
                          'SELECT \(*(rbac\.has_(any_)?permission|rbac\.user_role_ids|(common\.)?jl_request_context)\(', '', 'g')
           ~ '(rbac\.has_(any_)?permission|rbac\.user_role_ids|(common\.)?jl_request_context)\('
$$;

SELECT authenticate_as('user3');

-- ---------------------------------------------------------------------------
-- Part 1: the installed catalog (0100_rbac_rls.sql, 0200_audit_log.sql and the
-- generated policies of every core and nwind entity)
-- ---------------------------------------------------------------------------
SELECT is(
    (SELECT string_agg(schemaname || '.' || tablename || '.' || policyname, ', '
                       ORDER BY schemaname, tablename, policyname)
     FROM pg_policies
     WHERE pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'installed catalog: no policy calls rbac.has_permission(), rbac.user_role_ids() or common.jl_request_context() outside a sub-select');

-- ---------------------------------------------------------------------------
-- Part 2: the generators
-- ---------------------------------------------------------------------------

-- create_dd_table (entity INSERT, managed by default)
INSERT INTO entities (table_name, singular, singular_label, plural_label, description,
    module_id, view_permission, edit_permission, id_column, label_column)
VALUES ('policy_form_initplan', 'policy_form_initplan_item', 'Policy Form InitPlan', 'Policy Form InitPlans',
    'policy form probe', 1, 'public:read', 'nwind:manage', 'id', 'label');

SELECT is(
    (SELECT string_agg(policyname || ': ' || coalesce(qual, '-') || ' / ' || coalesce(with_check, '-'), '; ')
     FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'create_dd_table: no bare rbac.has_permission() or common.jl_request_context() in the generated policies');

SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND (qual IS NULL OR qual ~ 'SELECT rbac\.has_permission\(')
       AND (with_check IS NULL OR with_check ~ 'SELECT rbac\.has_permission\(')),
    4,
    'create_dd_table: SELECT, INSERT, UPDATE and DELETE policies are all in the sub-select form');

-- update_entity_policies (INSERT policy) + build_select_rule_policy, permission-only branch
-- (SELECT/UPDATE/DELETE), both fired by an edit_permission change
UPDATE entities SET edit_permission = 'admin' WHERE table_name = 'policy_form_initplan';

SELECT is(
    (SELECT string_agg(policyname || ': ' || coalesce(qual, '-') || ' / ' || coalesce(with_check, '-'), '; ')
     FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'edit_permission change: no bare per-row call in the rebuilt policies');

SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND (qual IS NULL OR qual ~ 'SELECT rbac\.has_permission\(')
       AND (with_check IS NULL OR with_check ~ 'SELECT rbac\.has_permission\(')),
    4,
    'edit_permission change: all four rebuilt policies are in the sub-select form');

-- build_select_rule_policy, rule branch: UPDATE/DELETE keep the permission check next to the
-- per-row rule function; the permission half must still be the sub-select form
UPDATE entities SET select_rule = '{"!=":[{"var":"label"},""]}'::jsonb
WHERE table_name = 'policy_form_initplan';

SELECT is(
    (SELECT string_agg(policyname || ': ' || coalesce(qual, '-') || ' / ' || coalesce(with_check, '-'), '; ')
     FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'select_rule set: no bare per-row call next to the rule function');

SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND policyname IN ('policy_form_initplan_update_policy', 'policy_form_initplan_delete_policy')
       AND qual ~ 'SELECT rbac\.has_permission\('
       AND qual ~ 'select_rule_policy_form_initplan\('),
    2,
    'select_rule set: UPDATE and DELETE combine the sub-select-form permission check with the rule function');

-- The positive control for the jl_request_context half of the sweep: all three rule-branch
-- policies must reach the context through a sub-select. Without a count the strip-and-search
-- above passes just as well on policies that stopped calling it at all.
SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND qual ~ 'SELECT \(*common\.jl_request_context\('),
    3,
    'select_rule set: SELECT, UPDATE and DELETE all resolve the request context through a sub-select');

SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND qual ~ 'select_rule_policy_form_initplan\(.*jl_request_context'),
    3,
    'select_rule set: the context is passed into the rule predicate rather than resolved inside it');

-- build_select_rule_policy, rule branch with terms checked as SQL: a column against $user_id and
-- a column in $role_ids read the caller in the policy itself, each through a sub-select
UPDATE entities SET select_rule = '{"or": [{"==": [{"var": "created_by"}, {"var": "$user_id"}]}, {"in": [{"var": "updated_by"}, {"var": "$role_ids"}]}]}'::jsonb
WHERE table_name = 'policy_form_initplan';

SELECT is(
    (SELECT string_agg(policyname || ': ' || coalesce(qual, '-') || ' / ' || coalesce(with_check, '-'), '; ')
     FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'terms checked as SQL: no bare per-row call of a reader of the caller');

SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND qual ~ 'created_by = \(\(\( SELECT common\.jl_request_context\(\)'
       AND qual ~ 'updated_by = ANY \(\( SELECT rbac\.user_role_ids\(\)'),
    3,
    'terms checked as SQL: SELECT, UPDATE and DELETE compare the columns with the caller read through sub-selects');

-- build_select_rule_policy, permission-only branch again (rule removed)
UPDATE entities SET select_rule = '{}'::jsonb WHERE table_name = 'policy_form_initplan';

SELECT is(
    (SELECT string_agg(policyname || ': ' || coalesce(qual, '-') || ' / ' || coalesce(with_check, '-'), '; ')
     FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'select_rule cleared: no bare per-row call in the restored policies');

SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_initplan'
       AND (qual IS NULL OR qual ~ 'SELECT rbac\.has_permission\(')
       AND (with_check IS NULL OR with_check ~ 'SELECT rbac\.has_permission\(')),
    4,
    'select_rule cleared: all four restored policies are in the sub-select form');

-- enable_dd_table (0180_managed_enable.sql): entity defined unmanaged, then managed
INSERT INTO entities (table_name, singular, singular_label, plural_label, description,
    module_id, view_permission, edit_permission, id_column, label_column, managed)
VALUES ('policy_form_unmanaged', 'policy_form_unmanaged_item', 'Policy Form Unmanaged', 'Policy Form Unmanageds',
    'policy form probe, managed toggle', 1, 'public:read', 'nwind:manage', 'id', 'label', FALSE);

UPDATE entities SET managed = TRUE WHERE table_name = 'policy_form_unmanaged';

SELECT is(
    (SELECT string_agg(policyname || ': ' || coalesce(qual, '-') || ' / ' || coalesce(with_check, '-'), '; ')
     FROM pg_policies
     WHERE tablename = 'policy_form_unmanaged'
       AND pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'enable_dd_table: no bare per-row call in the policies of a managed-toggled entity');

SELECT is(
    (SELECT count(*)::int FROM pg_policies
     WHERE tablename = 'policy_form_unmanaged'
       AND (qual IS NULL OR qual ~ 'SELECT rbac\.has_permission\(')
       AND (with_check IS NULL OR with_check ~ 'SELECT rbac\.has_permission\(')),
    4,
    'enable_dd_table: all four policies are in the sub-select form');

-- ---------------------------------------------------------------------------
-- Final sweep: the catalog including everything the generators just built
-- ---------------------------------------------------------------------------
SELECT is(
    (SELECT string_agg(schemaname || '.' || tablename || '.' || policyname, ', '
                       ORDER BY schemaname, tablename, policyname)
     FROM pg_policies
     WHERE pg_temp.has_bare_reader(qual, with_check)),
    NULL::text,
    'final sweep: no policy anywhere calls rbac.has_permission(), rbac.user_role_ids() or common.jl_request_context() outside a sub-select');

SELECT * FROM finish();
ROLLBACK;
