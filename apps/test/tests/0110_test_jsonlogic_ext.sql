-- JsonLogic extension operators (value_changed, has_permission, require_permission,
-- get_record_by_id, let, set_record, throw_error, concat).
--
-- Record fixtures use the persisted Northwind module (module_name 'Northwind',
-- description 'Northwind Sample Database', view via 'nwind:view'). Its id is
-- resolved by slug as admin into a temp table (modules is RLS-filtered) and
-- never hard-coded.
BEGIN;

SELECT plan(195);

SELECT authenticate_as('user3');
CREATE TEMP TABLE nw AS SELECT id FROM modules WHERE module_slug = 'nwind';

-- Rule under test:
-- target_start_date is null OR target_completion_date is null OR target_start_date <= target_completion_date

SELECT is(
    evaluate_json_logic(
        '{"or":[{"==":[{"var":"target_start_date"},null]},{"==":[{"var":"target_completion_date"},null]},{"<=":[{"var":"target_start_date"},{"var":"target_completion_date"}]}]}'::jsonb,
        '{"target_start_date":null,"target_completion_date":"2026-01-05"}'::jsonb
    ),
    'true'::jsonb,
    'date rule: null start date should pass'
);

SELECT is(
    evaluate_json_logic(
        '{"or":[{"==":[{"var":"target_start_date"},null]},{"==":[{"var":"target_completion_date"},null]},{"<=":[{"var":"target_start_date"},{"var":"target_completion_date"}]}]}'::jsonb,
        '{"target_start_date":"2026-01-01","target_completion_date":null}'::jsonb
    ),
    'true'::jsonb,
    'date rule: null completion date should pass'
);

SELECT is(
    evaluate_json_logic(
        '{"or":[{"==":[{"var":"target_start_date"},null]},{"==":[{"var":"target_completion_date"},null]},{"<=":[{"var":"target_start_date"},{"var":"target_completion_date"}]}]}'::jsonb,
        '{"target_start_date":"2026-01-01","target_completion_date":"2026-01-05"}'::jsonb
    ),
    'true'::jsonb,
    'date rule: ordered dates should pass'
);

SELECT is(
    evaluate_json_logic(
        '{"or":[{"==":[{"var":"target_start_date"},null]},{"==":[{"var":"target_completion_date"},null]},{"<=":[{"var":"target_start_date"},{"var":"target_completion_date"}]}]}'::jsonb,
        '{"target_start_date":"2026-01-05","target_completion_date":"2026-01-01"}'::jsonb
    ),
    'false'::jsonb,
    'date rule: reversed dates should fail'
);

SELECT is(
    evaluate_json_logic(
        '{"<=":[{"var":"target_start_date"},"2026-01-05"]}'::jsonb,
        jsonb_build_object('target_start_date', to_jsonb('2026-01-01'::date))
    ),
    'true'::jsonb,
    'iso compare: SQL date value should compare correctly with ISO date string literal'
);

SELECT is(
    evaluate_json_logic(
        '{"<=":[{"var":"target_start_date"},"2026-01-05"]}'::jsonb,
        jsonb_build_object('target_start_date', to_jsonb('2026-01-10'::date))
    ),
    'false'::jsonb,
    'iso compare: SQL date value greater than ISO date string literal should fail'
);

SELECT is(
    evaluate_json_logic(
        '{"<=":[{"var":"target_start_date"},"2026-01-05T00:00:00Z"]}'::jsonb,
        jsonb_build_object('target_start_date', to_jsonb('2026-01-01'::date))
    ),
    'true'::jsonb,
    'iso compare (Z): SQL date value should compare correctly with YYYY-MM-DDTHH:MM:SSZ'
);

SELECT is(
    evaluate_json_logic(
        '{"<=":[{"var":"target_start_date"},"2026-01-05T00:00:00Z"]}'::jsonb,
        jsonb_build_object('target_start_date', to_jsonb('2026-01-10'::date))
    ),
    'false'::jsonb,
    'iso compare (Z): SQL date value greater than YYYY-MM-DDTHH:MM:SSZ should fail'
);

SELECT is(
    evaluate_json_logic(
        '{"<=":[{"var":"target_start_date"},"2026-01-05T00:00:00+02:00"]}'::jsonb,
        jsonb_build_object('target_start_date', to_jsonb('2026-01-01'::date))
    ),
    'true'::jsonb,
    'iso compare (+02:00): SQL date value should compare correctly with YYYY-MM-DDTHH:MM:SS+02:00'
);

SELECT is(
    evaluate_json_logic(
        '{"<=":[{"var":"target_start_date"},"2026-01-05T00:00:00+02:00"]}'::jsonb,
        jsonb_build_object('target_start_date', to_jsonb('2026-01-10'::date))
    ),
    'false'::jsonb,
    'iso compare (+02:00): SQL date value greater than YYYY-MM-DDTHH:MM:SS+02:00 should fail'
);

-- =====================================================
-- value_changed tests
-- =====================================================

-- value_changed: no $old key => always true (new record)
SELECT is(
    evaluate_json_logic(
        '{"value_changed":"status"}'::jsonb,
        '{"status":"approved"}'::jsonb
    ),
    'true'::jsonb,
    'value_changed: no $old in data should return true (new record)'
);

-- value_changed: $old is null => always true
SELECT is(
    evaluate_json_logic(
        '{"value_changed":"status"}'::jsonb,
        '{"status":"approved","$old":null}'::jsonb
    ),
    'true'::jsonb,
    'value_changed: $old is null should return true'
);

-- value_changed: value actually changed
SELECT is(
    evaluate_json_logic(
        '{"value_changed":"status"}'::jsonb,
        '{"status":"approved","$old":{"status":"pending"}}'::jsonb
    ),
    'true'::jsonb,
    'value_changed: status changed from pending to approved should return true'
);

-- value_changed: value did NOT change
SELECT is(
    evaluate_json_logic(
        '{"value_changed":"status"}'::jsonb,
        '{"status":"pending","$old":{"status":"pending"}}'::jsonb
    ),
    'false'::jsonb,
    'value_changed: status unchanged should return false'
);

-- value_changed: field missing in $old but present in current => changed
SELECT is(
    evaluate_json_logic(
        '{"value_changed":"status"}'::jsonb,
        '{"status":"approved","$old":{}}'::jsonb
    ),
    'true'::jsonb,
    'value_changed: field missing in $old but present in current should return true'
);

-- value_changed: field present in $old but missing in current => changed
SELECT is(
    evaluate_json_logic(
        '{"value_changed":"status"}'::jsonb,
        '{"$old":{"status":"pending"}}'::jsonb
    ),
    'true'::jsonb,
    'value_changed: field in $old but missing in current should return true'
);

-- =====================================================
-- has_permission tests (returns true/false, never throws)
-- =====================================================

-- user3 (admin) should return true for has_permission admin
SELECT authenticate_as('user3');

SELECT is(
    evaluate_json_logic(
        '{"has_permission":"admin"}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'has_permission: user3 (admin) should return true for admin'
);

-- user2 (sales) should return true for has_permission nwind:view
SELECT authenticate_as('user2');

SELECT is(
    evaluate_json_logic(
        '{"has_permission":"nwind:view"}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'has_permission: user2 (sales) should return true for nwind:view'
);

-- user1 (basic user) should return false for has_permission admin (no exception)
SELECT authenticate_as('user1');

SELECT is(
    evaluate_json_logic(
        '{"has_permission":"admin"}'::jsonb,
        '{}'::jsonb
    ),
    'false'::jsonb,
    'has_permission: user1 should return false for admin (no exception)'
);

-- user1 should return false for has_permission nwind:view
SELECT is(
    evaluate_json_logic(
        '{"has_permission":"nwind:view"}'::jsonb,
        '{}'::jsonb
    ),
    'false'::jsonb,
    'has_permission: user1 should return false for nwind:view'
);

-- user2 (sales) should return false for has_permission admin
SELECT authenticate_as('user2');

SELECT is(
    evaluate_json_logic(
        '{"has_permission":"admin"}'::jsonb,
        '{}'::jsonb
    ),
    'false'::jsonb,
    'has_permission: user2 (sales) should return false for admin'
);

-- user3 (admin) should also return true for nwind:view (admin implies all)
SELECT authenticate_as('user3');

SELECT is(
    evaluate_json_logic(
        '{"has_permission":"nwind:view"}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'has_permission: user3 (admin) should return true for nwind:view (admin implies all)'
);

-- =====================================================
-- require_permission tests
-- =====================================================

-- user3 (admin) should succeed with require_permission admin
SELECT authenticate_as('user3');

SELECT is(
    evaluate_json_logic(
        '{"require_permission":"admin"}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'require_permission: user3 (admin) should pass admin check'
);

-- user2 (sales) should succeed with require_permission nwind:view
SELECT authenticate_as('user2');

SELECT is(
    evaluate_json_logic(
        '{"require_permission":"nwind:view"}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'require_permission: user2 (sales) should pass nwind:view check'
);

-- user1 (basic user) should fail with require_permission admin
SELECT authenticate_as('user1');

SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        '{"require_permission":"admin"}'::jsonb,
        '{}'::jsonb
    )
    $$,
    '42501',
    NULL,
    'require_permission: user1 should fail admin check'
);

-- user1 should fail with require_permission nwind:view
SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        '{"require_permission":"nwind:view"}'::jsonb,
        '{}'::jsonb
    )
    $$,
    '42501',
    NULL,
    'require_permission: user1 should fail nwind:view check'
);

-- user2 (sales) should fail with require_permission admin
SELECT authenticate_as('user2');

SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        '{"require_permission":"admin"}'::jsonb,
        '{}'::jsonb
    )
    $$,
    '42501',
    NULL,
    'require_permission: user2 (sales) should fail admin check'
);

-- user3 (admin) should also pass nwind:view (admin implies all)
SELECT authenticate_as('user3');

SELECT is(
    evaluate_json_logic(
        '{"require_permission":"nwind:view"}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'require_permission: user3 (admin) should pass nwind:view check (admin implies all)'
);

-- =====================================================
-- Complex: when status changed AND new status is "approved"
--          => require_permission admin
-- Rule: {"if":[{"and":[{"value_changed":"status"},{"==": [{"var":"status"},"approved"]}]}, {"require_permission":"admin"}, true]}
-- =====================================================

-- Case 1: value changed=YES, user has permission=YES => true
SELECT authenticate_as('user3');

SELECT is(
    evaluate_json_logic(
        '{"if":[{"and":[{"value_changed":"status"},{"==":[{"var":"status"},"approved"]}]},{"require_permission":"admin"},true]}'::jsonb,
        '{"status":"approved","$old":{"status":"pending"}}'::jsonb
    ),
    'true'::jsonb,
    'complex: status changed to approved, admin user => true (permission passes)'
);

-- Case 2: value changed=YES, user lacks permission=NO => error
SELECT authenticate_as('user1');

SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        '{"if":[{"and":[{"value_changed":"status"},{"==":[{"var":"status"},"approved"]}]},{"require_permission":"admin"},true]}'::jsonb,
        '{"status":"approved","$old":{"status":"pending"}}'::jsonb
    )
    $$,
    '42501',
    NULL,
    'complex: status changed to approved, non-admin user => error'
);

-- Case 3: value changed=NO, user has permission=YES => true (skip permission check)
SELECT authenticate_as('user3');

SELECT is(
    evaluate_json_logic(
        '{"if":[{"and":[{"value_changed":"status"},{"==":[{"var":"status"},"approved"]}]},{"require_permission":"admin"},true]}'::jsonb,
        '{"status":"approved","$old":{"status":"approved"}}'::jsonb
    ),
    'true'::jsonb,
    'complex: status NOT changed, admin user => true (condition false, returns default)'
);

-- Case 4: value changed=NO, user lacks permission=NO => true (skip permission check)
SELECT authenticate_as('user1');

SELECT is(
    evaluate_json_logic(
        '{"if":[{"and":[{"value_changed":"status"},{"==":[{"var":"status"},"approved"]}]},{"require_permission":"admin"},true]}'::jsonb,
        '{"status":"approved","$old":{"status":"approved"}}'::jsonb
    ),
    'true'::jsonb,
    'complex: status NOT changed, non-admin user => true (condition false, skip permission)'
);

-- Case 5: value changed=YES but new status is NOT approved, admin user => true (skip)
SELECT authenticate_as('user3');

SELECT is(
    evaluate_json_logic(
        '{"if":[{"and":[{"value_changed":"status"},{"==":[{"var":"status"},"approved"]}]},{"require_permission":"admin"},true]}'::jsonb,
        '{"status":"pending","$old":{"status":"draft"}}'::jsonb
    ),
    'true'::jsonb,
    'complex: status changed but not to approved, admin => true (condition false)'
);

-- Case 6: value changed=YES but new status is NOT approved, non-admin user => true (skip)
SELECT authenticate_as('user1');

SELECT is(
    evaluate_json_logic(
        '{"if":[{"and":[{"value_changed":"status"},{"==":[{"var":"status"},"approved"]}]},{"require_permission":"admin"},true]}'::jsonb,
        '{"status":"pending","$old":{"status":"draft"}}'::jsonb
    ),
    'true'::jsonb,
    'complex: status changed but not to approved, non-admin => true (condition false)'
);

-- =====================================================
-- get_record_by_id tests
-- =====================================================

-- get_record_by_id: existing entity and existing record
SELECT authenticate_as('user3');

SELECT isnt(
    get_record_by_id('modules', (SELECT id::text FROM nw)),
    NULL,
    'get_record_by_id: should return a record for the existing Northwind module'
);

SELECT is(
    (get_record_by_id('modules', (SELECT id::text FROM nw))) ->> 'module_name',
    'Northwind',
    'get_record_by_id: returned Northwind module should have module_name Northwind'
);

-- get_record_by_id: existing entity but non-existing record
SELECT is(
    get_record_by_id('modules', '999999'),
    NULL,
    'get_record_by_id: should return NULL for non-existing record id'
);

-- get_record_by_id: non-existing entity
SELECT is(
    get_record_by_id('nonexistent_table', '1'),
    NULL,
    'get_record_by_id: should return NULL for non-existing entity'
);

-- =====================================================
-- get_record_by_id / set_record: RLS bypass must be CLOSED
-- =====================================================
-- get_record_by_id is SECURITY DEFINER (bypasses RLS), so it must return exactly
-- what the RLS SELECT policy lets the caller see - no more and no less. For
-- 'modules' that policy admits an admin or a holder of the module row's own
-- view_permission; the Northwind module's is nwind:view. So user1 (no
-- nwind:view) gets NULL, here and through the JsonLogic set_record operator that
-- wraps get_record_by_id, while user2 (nwind:view through Northwind Sales) gets
-- the same row a direct SELECT returns.

-- user1 (basic, no nwind:view) must NOT read the Northwind module
SELECT authenticate_as('user1');

SELECT is(
    get_record_by_id('modules', (SELECT id::text FROM nw)),
    NULL,
    'security: user1 (no nwind:view) must get NULL from get_record_by_id on modules (no RLS bypass)'
);

-- user2 (Northwind Sales, holds nwind:view) reads the module as RLS allows
SELECT authenticate_as('user2');

SELECT is(
    (get_record_by_id('modules', (SELECT id::text FROM nw))) ->> 'module_name',
    'Northwind',
    'security: user2 (holds nwind:view) reads the Northwind module via get_record_by_id, as RLS allows'
);

-- user1 must NOT read a module field via the set_record operator
SELECT authenticate_as('user1');

SELECT is(
    evaluate_json_logic(
        format('{"set_record":["mod", "modules", %s, {"var":"mod.module_name"}]}', (SELECT id FROM nw))::jsonb,
        '{}'::jsonb
    ),
    'null'::jsonb,
    'security: user1 must not read module_name via set_record (definer lookup is permission-checked)'
);

-- user1 must NOT obtain the whole record via set_record
SELECT is(
    evaluate_json_logic(
        format('{"set_record":["mod", "modules", %s, {"var":"mod"}]}', (SELECT id FROM nw))::jsonb,
        '{}'::jsonb
    ),
    'null'::jsonb,
    'security: user1 must not read the whole module record via set_record'
);

-- positive control: admin (user3) is still allowed. This also restores the
-- user3 auth context expected by the let / set_record tests that follow.
SELECT authenticate_as('user3');

SELECT is(
    (get_record_by_id('modules', (SELECT id::text FROM nw))) ->> 'module_name',
    'Northwind',
    'security: admin (user3) still reads the Northwind module via get_record_by_id (positive control)'
);

-- =====================================================
-- let operation tests
-- =====================================================

-- let: bind a value and use it in logic
SELECT is(
    evaluate_json_logic(
        '{"let":["x", 42, {"var":"x"}]}'::jsonb,
        '{}'::jsonb
    ),
    '42'::jsonb,
    'let: bind x=42 and read via var should return 42'
);

-- let: bind a computed value and use in arithmetic
SELECT is(
    evaluate_json_logic(
        '{"let":["total", {"+":[10, 20]}, {"*":[{"var":"total"}, 2]}]}'::jsonb,
        '{}'::jsonb
    ),
    '60'::jsonb,
    'let: bind total=30 and multiply by 2 should return 60'
);

-- let: bound value should merge with existing data
SELECT is(
    evaluate_json_logic(
        '{"let":["y", 100, {"+":[{"var":"x"}, {"var":"y"}]}]}'::jsonb,
        '{"x": 5}'::jsonb
    ),
    '105'::jsonb,
    'let: bound y=100 merged with data x=5 should sum to 105'
);

-- =====================================================
-- set_record operation tests
-- =====================================================

-- set_record: load a module record and access its fields
SELECT is(
    evaluate_json_logic(
        format('{"set_record":["mod", "modules", %s, {"var":"mod.module_name"}]}', (SELECT id FROM nw))::jsonb,
        '{}'::jsonb
    ),
    '"Northwind"'::jsonb,
    'set_record: load the Northwind module and read module_name should return Northwind'
);

-- set_record: load non-existing record, variable should be null
SELECT is(
    evaluate_json_logic(
        '{"set_record":["mod", "modules", 999999, {"var":"mod"}]}'::jsonb,
        '{}'::jsonb
    ),
    'null'::jsonb,
    'set_record: non-existing record should set variable to null'
);

-- set_record: load record and use id from data
SELECT is(
    evaluate_json_logic(
        '{"set_record":["mod", "modules", {"var":"module_id"}, {"var":"mod.module_name"}]}'::jsonb,
        jsonb_build_object('module_id', (SELECT id FROM nw))
    ),
    '"Northwind"'::jsonb,
    'set_record: load module by id from data should return Northwind'
);

-- set_record: non-existing entity should set variable to null
SELECT is(
    evaluate_json_logic(
        '{"set_record":["rec", "nonexistent_table", 1, {"var":"rec"}]}'::jsonb,
        '{}'::jsonb
    ),
    'null'::jsonb,
    'set_record: non-existing entity should set variable to null'
);

-- set_record inside map: the element is a bare id, not an object, and the
-- loaded record is readable under its name in the body
SELECT is(
    evaluate_json_logic(
        format('{"map":[[%s], {"set_record":["m", "modules", {"var":""}, {"var":"m.module_name"}]}]}', (SELECT id FROM nw))::jsonb,
        '{}'::jsonb
    ),
    '["Northwind"]'::jsonb,
    'set_record: inside map over bare ids the loaded record is readable by its name'
);

-- =====================================================
-- throw_error operation tests
-- =====================================================

-- throw_error: should raise an exception
SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        '{"throw_error":"Order is already shipped"}'::jsonb,
        '{}'::jsonb
    )
    $$,
    '99000',
    'Order is already shipped',
    'throw_error: should raise exception with given message'
);

-- throw_error: used in if condition (should not throw when condition is false)
SELECT is(
    evaluate_json_logic(
        '{"if":[false, {"throw_error":"should not happen"}, true]}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'throw_error: should not throw when if condition is false'
);

-- throw_error: should throw when if condition is true
SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        '{"if":[true, {"throw_error":"condition met"}, true]}'::jsonb,
        '{}'::jsonb
    )
    $$,
    '99000',
    'condition met',
    'throw_error: should throw when if condition is true'
);

-- throw_error: the three-argument form carries a code and parameters, and each
-- parameter keeps the JSON type its expression evaluated to. That is the whole
-- point of the shape: a client formats with ICU, whose plural and number rules
-- select on the JSON type, so a number arriving as "3" would neither pluralize
-- nor localize. docs/error-contract.md, "Parameter values".
SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        '{"throw_error":["Order ${id} is already shipped", "99017", ["id", {"var":"id"}]]}'::jsonb,
        '{"id": 42}'::jsonb
    )
    $$,
    '99017',
    'Order ${id} is already shipped',
    'throw_error: the three-argument form raises the code it was given'
);

SELECT is(
    catch_error_hint($$
        SELECT evaluate_json_logic(
            '{"throw_error":["Order ${id} is already shipped", "99017", ["id", {"var":"id"}]]}'::jsonb,
            '{"id": 42}'::jsonb)
    $$),
    '{"id": 42}'::jsonb,
    'throw_error: the parameters arrive as the JSON hint object'
);

SELECT is(
    jsonb_typeof(catch_error_hint($$
        SELECT evaluate_json_logic(
            '{"throw_error":["m", "99017", ["n", {"var":"n"}]]}'::jsonb,
            '{"n": 3}'::jsonb)
    $$) -> 'n'),
    'number',
    'throw_error: a numeric parameter arrives as a JSON number'
);

SELECT is(
    jsonb_typeof(catch_error_hint($$
        SELECT evaluate_json_logic(
            '{"throw_error":["m", "99017", ["flag", {"var":"flag"}]]}'::jsonb,
            '{"flag": true}'::jsonb)
    $$) -> 'flag'),
    'boolean',
    'throw_error: a boolean parameter arrives as a JSON boolean'
);

SELECT is(
    jsonb_typeof(catch_error_hint($$
        SELECT evaluate_json_logic(
            '{"throw_error":["m", "99017", ["who", {"var":"who"}]]}'::jsonb,
            '{"who": "ann"}'::jsonb)
    $$) -> 'who'),
    'string',
    'throw_error: a text parameter arrives as a JSON string'
);

SELECT is(
    catch_error_hint($$
        SELECT evaluate_json_logic('{"throw_error":"plain"}'::jsonb, '{}'::jsonb)
    $$),
    '{}'::jsonb,
    'throw_error: the one-argument form carries an empty hint object'
);

-- The code is the SQLSTATE the failure raises, so it has to be one, and class
-- 99 is the space reserved for whoever writes the rule.
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"throw_error":["m", "42501", []]}'::jsonb, '{}'::jsonb)$$,
    '90911',
    'throw_error code must be a class 99 number, not ${code_given}',
    'throw_error: a code outside class 99 is refused'
);

SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"throw_error":["m", "99017", ["entity", "x"]]}'::jsonb, '{}'::jsonb)$$,
    '90912',
    'throw_error parameter ${name} uses a reserved name',
    'throw_error: a reserved parameter name is refused'
);

SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"throw_error":["m", "99017", ["rows", {"var":"rows"}]]}'::jsonb, '{"rows": [1, 2]}'::jsonb)$$,
    '90913',
    'throw_error parameter ${name} must be a scalar value, not ${json_type}',
    'throw_error: an array parameter value is refused'
);

SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"throw_error":["m", "99017", ["id"]]}'::jsonb, '{}'::jsonb)$$,
    '90914',
    'throw_error parameters must be a flat list of name and value pairs',
    'throw_error: an odd-length parameter list is refused'
);

-- An unknown operator is a rule-authoring mistake, and carries the operator it
-- could not find as a parameter rather than baked into the sentence.
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"no_such_op":[1,2]}'::jsonb, '{}'::jsonb)$$,
    '90910',
    'Unrecognized operation: ${op}',
    'an unknown operator raises 90910 with the name in the hint'
);

-- =====================================================
-- Complex scenario: set_record + throw_error for validation
-- Load a module, check a condition, throw error if met
-- =====================================================

-- Scenario: load module by id, if description contains "Sample", throw error
SELECT throws_ok(
    $$
    SELECT evaluate_json_logic(
        format('{"set_record":["mod", "modules", %s, {"if":[{"in":["Sample", {"var":"mod.description"}]}, {"throw_error":"Cannot modify sample module"}, true]}]}', (SELECT id FROM nw))::jsonb,
        '{}'::jsonb
    )
    $$,
    '99000',
    'Cannot modify sample module',
    'complex: set_record + throw_error should throw when condition matches'
);

-- Scenario: load module by id, if description contains "NonExistent", should pass
SELECT is(
    evaluate_json_logic(
        format('{"set_record":["mod", "modules", %s, {"if":[{"in":["NonExistent", {"var":"mod.description"}]}, {"throw_error":"Should not happen"}, true]}]}', (SELECT id FROM nw))::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'complex: set_record + throw_error should not throw when condition does not match'
);

-- =====================================================
-- concat operation tests
-- =====================================================

-- concat: two strings
SELECT is(
    evaluate_json_logic(
        '{"concat":["Hello", " World"]}'::jsonb,
        '{}'::jsonb
    ),
    '"Hello World"'::jsonb,
    'concat: two strings should concatenate'
);

-- concat: single string
SELECT is(
    evaluate_json_logic(
        '{"concat":["Hello"]}'::jsonb,
        '{}'::jsonb
    ),
    '"Hello"'::jsonb,
    'concat: single string should return as-is'
);

-- concat: no arguments
SELECT is(
    evaluate_json_logic(
        '{"concat":[]}'::jsonb,
        '{}'::jsonb
    ),
    '""'::jsonb,
    'concat: no arguments should return empty string'
);

-- concat: empty strings
SELECT is(
    evaluate_json_logic(
        '{"concat":["", ""]}'::jsonb,
        '{}'::jsonb
    ),
    '""'::jsonb,
    'concat: empty strings should return empty string'
);

-- concat: integer values
SELECT is(
    evaluate_json_logic(
        '{"concat":["ID-", 42]}'::jsonb,
        '{}'::jsonb
    ),
    '"ID-42"'::jsonb,
    'concat: string and integer should concatenate'
);

-- concat: float values
SELECT is(
    evaluate_json_logic(
        '{"concat":["Price: $", 19.99]}'::jsonb,
        '{}'::jsonb
    ),
    '"Price: $19.99"'::jsonb,
    'concat: string and float should concatenate'
);

-- concat: boolean true
SELECT is(
    evaluate_json_logic(
        '{"concat":["Active: ", true]}'::jsonb,
        '{}'::jsonb
    ),
    '"Active: true"'::jsonb,
    'concat: string and boolean true should concatenate'
);

-- concat: boolean false
SELECT is(
    evaluate_json_logic(
        '{"concat":["Enabled: ", false]}'::jsonb,
        '{}'::jsonb
    ),
    '"Enabled: false"'::jsonb,
    'concat: string and boolean false should concatenate'
);

-- concat: null treated as empty string
SELECT is(
    evaluate_json_logic(
        '{"concat":["Hello", null, " World"]}'::jsonb,
        '{}'::jsonb
    ),
    '"Hello World"'::jsonb,
    'concat: null between strings should be treated as empty string'
);

-- concat: all nulls
SELECT is(
    evaluate_json_logic(
        '{"concat":[null, null, null]}'::jsonb,
        '{}'::jsonb
    ),
    '""'::jsonb,
    'concat: all nulls should return empty string'
);

-- concat: date string value
SELECT is(
    evaluate_json_logic(
        '{"concat":["Due: ", "2026-01-15"]}'::jsonb,
        '{}'::jsonb
    ),
    '"Due: 2026-01-15"'::jsonb,
    'concat: date string should concatenate as text'
);

-- concat: date-time string value
SELECT is(
    evaluate_json_logic(
        '{"concat":["Created: ", "2026-01-15T10:30:00Z"]}'::jsonb,
        '{}'::jsonb
    ),
    '"Created: 2026-01-15T10:30:00Z"'::jsonb,
    'concat: date-time string should concatenate as text'
);

-- concat: using var to get string field
SELECT is(
    evaluate_json_logic(
        '{"concat":["Name: ", {"var":"name"}]}'::jsonb,
        '{"name": "Alice"}'::jsonb
    ),
    '"Name: Alice"'::jsonb,
    'concat: var string field should concatenate'
);

-- concat: using var to get integer field
SELECT is(
    evaluate_json_logic(
        '{"concat":["Order #", {"var":"order_id"}]}'::jsonb,
        '{"order_id": 1234}'::jsonb
    ),
    '"Order #1234"'::jsonb,
    'concat: var integer field should concatenate'
);

-- concat: using var to get null field
SELECT is(
    evaluate_json_logic(
        '{"concat":["Value: ", {"var":"missing_field"}]}'::jsonb,
        '{"other": 1}'::jsonb
    ),
    '"Value: "'::jsonb,
    'concat: var returning null should be treated as empty string'
);

-- concat: using var to get boolean field
SELECT is(
    evaluate_json_logic(
        '{"concat":["Status: ", {"var":"active"}]}'::jsonb,
        '{"active": true}'::jsonb
    ),
    '"Status: true"'::jsonb,
    'concat: var boolean field should concatenate'
);

-- concat: using var to get date field
SELECT is(
    evaluate_json_logic(
        '{"concat":["Start: ", {"var":"start_date"}]}'::jsonb,
        '{"start_date": "2026-03-01"}'::jsonb
    ),
    '"Start: 2026-03-01"'::jsonb,
    'concat: var date field should concatenate'
);

-- concat: using var to get date-time field
SELECT is(
    evaluate_json_logic(
        '{"concat":["At: ", {"var":"created_at"}]}'::jsonb,
        '{"created_at": "2026-03-01T14:30:00Z"}'::jsonb
    ),
    '"At: 2026-03-01T14:30:00Z"'::jsonb,
    'concat: var date-time field should concatenate'
);

-- concat: multiple types mixed
SELECT is(
    evaluate_json_logic(
        '{"concat":["User ", {"var":"name"}, " (ID:", {"var":"id"}, ") active=", {"var":"active"}]}'::jsonb,
        '{"name": "Bob", "id": 7, "active": false}'::jsonb
    ),
    '"User Bob (ID:7) active=false"'::jsonb,
    'concat: mixed types from var should concatenate correctly'
);

-- concat: null var fields mixed with values
SELECT is(
    evaluate_json_logic(
        '{"concat":[{"var":"first"}, " ", {"var":"middle"}, " ", {"var":"last"}]}'::jsonb,
        '{"first": "John", "middle": null, "last": "Doe"}'::jsonb
    ),
    '"John  Doe"'::jsonb,
    'concat: null var field in middle should be empty string'
);

-- concat: with set_record - load module and concat fields
SELECT is(
    evaluate_json_logic(
        format('{"set_record":["mod", "modules", %s, {"concat":["Module: ", {"var":"mod.module_name"}]}]}', (SELECT id FROM nw))::jsonb,
        '{}'::jsonb
    ),
    '"Module: Northwind"'::jsonb,
    'concat: with set_record should concat module fields'
);

-- concat: nested in if condition
SELECT is(
    evaluate_json_logic(
        '{"if":[true, {"concat":["Yes: ", 42]}, "no"]}'::jsonb,
        '{}'::jsonb
    ),
    '"Yes: 42"'::jsonb,
    'concat: nested in if should work'
);

-- concat: with computed argument
SELECT is(
    evaluate_json_logic(
        '{"concat":["Sum is ", {"+":[1, 2, 3]}]}'::jsonb,
        '{}'::jsonb
    ),
    '"Sum is 6"'::jsonb,
    'concat: with computed argument should work'
);

-- concat: with negative number
SELECT is(
    evaluate_json_logic(
        '{"concat":["Balance: ", -100]}'::jsonb,
        '{}'::jsonb
    ),
    '"Balance: -100"'::jsonb,
    'concat: negative number should concatenate'
);

-- concat: with zero
SELECT is(
    evaluate_json_logic(
        '{"concat":["Count: ", 0]}'::jsonb,
        '{}'::jsonb
    ),
    '"Count: 0"'::jsonb,
    'concat: zero should concatenate (not be treated as empty)'
);

-- concat: with false (should not be treated as empty)
SELECT is(
    evaluate_json_logic(
        '{"concat":["Flag: ", false, " done"]}'::jsonb,
        '{}'::jsonb
    ),
    '"Flag: false done"'::jsonb,
    'concat: false should concatenate (not be treated as empty)'
);

-- =====================================================
-- Date operators: what only the server can answer
-- =====================================================
-- The answers every evaluator must agree on are in 0100_test_jsonlogic.json. These
-- are the refusals, which the browser swallows, the epoch forms, which it cannot
-- compute, and the independence from the session's settings.

SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["today",1,"day"]}'::jsonb, '{}'::jsonb)$$,
    '90915', '${operator} needs an ISO 8601 date or date-time, not ${value}',
    'dates: today is refused, or a stored value would depend on the day the rule ran');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["infinity",1,"day"]}'::jsonb, '{}'::jsonb)$$,
    '90915', '${operator} needs an ISO 8601 date or date-time, not ${value}',
    'dates: infinity is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_part":["J2461406","year"]}'::jsonb, '{}'::jsonb)$$,
    '90915', '${operator} needs an ISO 8601 date or date-time, not ${value}',
    'dates: a Julian date is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"to_date":["01/02/2026"]}'::jsonb, '{}'::jsonb)$$,
    '90915', '${operator} needs an ISO 8601 date or date-time, not ${value}',
    'dates: a locale format is refused, because its meaning follows DateStyle');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":[5,1,"day"]}'::jsonb, '{}'::jsonb)$$,
    '90915', '${operator} needs an ISO 8601 date or date-time, not ${value}',
    'dates: a number is a date only to to_date');
SELECT is(
    catch_error_hint($$SELECT evaluate_json_logic('{"date_add":["today",1,"day"]}'::jsonb, '{}'::jsonb)$$),
    '{"operator":"date_add","value":"today"}'::jsonb,
    'dates: 90915 carries the operator and the value');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-02-30",1,"day"]}'::jsonb, '{}'::jsonb)$$,
    '22008', NULL,
    'dates: a well-formed impossible date raises PostgreSQL''s own error');

SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01",1,"fortnight"]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: an unknown unit is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01",30]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: a number with no unit is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01",1,"hour"]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: date_add refuses a sub-day unit on a date-only value');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","PT1H"]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: date_add refuses a duration with a time part on a date-only value');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_trunc":["2026-01-01","minute"]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: date_trunc refuses a sub-day unit on a date-only value');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_part":["2026-01-01","hour"]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: date_part refuses a sub-day part on a date-only value');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_part":["2026-01-01","century"]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: an unknown part is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_diff":["2026-01-02","2026-01-01","fortnight"]}'::jsonb, '{}'::jsonb)$$,
    '90916', '${operator} cannot use ${unit} on this value',
    'dates: date_diff refuses an unknown unit');
SELECT is(
    catch_error_hint($$SELECT evaluate_json_logic('{"date_add":["2026-01-01",1,"fortnight"]}'::jsonb, '{}'::jsonb)$$),
    '{"operator":"date_add","unit":"fortnight"}'::jsonb,
    'dates: 90916 carries the operator and the unit');

SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_format":["2026-01-01","TMMon"]}'::jsonb, '{}'::jsonb)$$,
    '90917', '${operator} cannot use the pattern ${pattern}',
    'dates: a locale-dependent pattern is refused, or a stored label would follow lc_time');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_format":["2026-01-01","YYYY foo"]}'::jsonb, '{}'::jsonb)$$,
    '90917', '${operator} cannot use the pattern ${pattern}',
    'dates: text outside the token list is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_format":["2026-01-01","HH24:MI"]}'::jsonb, '{}'::jsonb)$$,
    '90917', '${operator} cannot use the pattern ${pattern}',
    'dates: a time-of-day token is refused on a date-only value');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_format":["2026-01-01",null]}'::jsonb, '{}'::jsonb)$$,
    '90917', '${operator} cannot use the pattern ${pattern}',
    'dates: a null pattern is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_format":["2026-01-01",""]}'::jsonb, '{}'::jsonb)$$,
    '90917', '${operator} cannot use the pattern ${pattern}',
    'dates: an empty pattern is refused');
SELECT is(
    catch_error_hint($$SELECT evaluate_json_logic('{"date_format":["2026-01-01","TMMon"]}'::jsonb, '{}'::jsonb)$$),
    '{"operator":"date_format","pattern":"TMMon"}'::jsonb,
    'dates: 90917 carries the operator and the pattern');

SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01",1.5,"day"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: a fractional amount is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","abc","day"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: a non-numeric amount is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","P"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: a duration with no fields is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","PT"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: a duration with an empty time part is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","P1DT"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: a duration ending in T is refused');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","1 day"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: PostgreSQL interval text is refused, so the browser need parse only one grammar');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","-P1D"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: a leading minus is refused; PostgreSQL signs each field');
SELECT throws_ok(
    $$SELECT evaluate_json_logic('{"date_add":["2026-01-01","P1.5D"]}'::jsonb, '{}'::jsonb)$$,
    '90918', '${operator} needs a whole number or an ISO 8601 duration, not ${value}',
    'dates: a fraction outside the seconds field is refused');
SELECT is(
    catch_error_hint($$SELECT evaluate_json_logic('{"date_add":["2026-01-01",1.5,"day"]}'::jsonb, '{}'::jsonb)$$),
    '{"operator":"date_add","value":1.5}'::jsonb,
    'dates: 90918 carries the operator and the value');

-- Arithmetic on a date yields epoch seconds on the server, NaN in the browser.
SELECT is(
    evaluate_json_logic('{"to_date":[{"-":[{"var":"term_end"},{"*":[30,86400]}]}]}'::jsonb, '{"term_end":"2026-12-31"}'::jsonb),
    '"2026-12-01"'::jsonb,
    'dates: to_date turns the epoch integer of date arithmetic back into a date');
SELECT is(
    evaluate_json_logic('{"to_date":[{"max":["2026-01-05","2026-03-01"]}]}'::jsonb, '{}'::jsonb),
    '"2026-03-01"'::jsonb,
    'dates: to_date turns the epoch integer of max back into a date');

-- =====================================================
-- Arithmetic and comparison where only the server can answer
-- =====================================================
-- These rules either have no JavaScript counterpart (an offset in a date string
-- is no number there) or JavaScript answers with a value JSON cannot hold (NaN,
-- Infinity), so none of them can sit in the shared corpus. jl_eval and jl_call
-- return a raised error as a value: a rule that raises inside a bare statement
-- would abort the file and hide every assertion after it.
CREATE FUNCTION pg_temp.jl_eval(p_rule text, p_data text DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql AS $$
BEGIN
    RETURN evaluate_json_logic(p_rule::jsonb, p_data::jsonb);
EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('raised', SQLSTATE, 'message', SQLERRM);
END;
$$;
CREATE FUNCTION pg_temp.jl_call(p_sql text) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
    v_result text;
BEGIN
    EXECUTE p_sql INTO v_result;
    RETURN COALESCE(v_result, 'SQL NULL');
EXCEPTION WHEN OTHERS THEN
    RETURN 'raised ' || SQLSTATE || ': ' || SQLERRM;
END;
$$;

-- A zero divisor has no result. SQL refuses the division, and a rule that
-- answered null instead would store "no value" where its author made a
-- mistake, so / and % both raise, with an error of the interpreter's own class
-- and not the bare one of the arithmetic underneath. The same holds for any
-- result that is not a finite number.
SELECT is(COALESCE(pg_temp.jl_eval('{"%":[1,0]}') ->> 'raised', 'no error'), '90920',
    'arithmetic: a zero divisor in % raises an interpreter error');
SELECT is(COALESCE(pg_temp.jl_eval('{"/":[1,0]}') ->> 'raised', 'no error'), '90920',
    'arithmetic: a zero divisor in / raises an interpreter error');
SELECT is(COALESCE(pg_temp.jl_eval('{"+":["Infinity",1]}') ->> 'raised', 'no error'), '90920',
    'arithmetic: a result that is not finite raises an interpreter error');

-- A whole result beyond the bigint range is still a number: narrowing it to
-- bigint would raise 22003, and JavaScript has no such limit. The product is in
-- the shared corpus (0100_test_jsonlogic.json); the operands below are beyond
-- what JavaScript holds exactly, so these stay here.
SELECT is(pg_temp.jl_eval('{"+":[50000000000000000000,50000000000000000000]}'), '100000000000000000000'::jsonb,
    'arithmetic: a sum beyond the bigint range is returned');
SELECT is(pg_temp.jl_eval('{"-":[0,100000000000000000000]}'), '-100000000000000000000'::jsonb,
    'arithmetic: a difference beyond the bigint range is returned');
SELECT is(pg_temp.jl_eval('{"/":[200000000000000000000,2]}'), '100000000000000000000'::jsonb,
    'arithmetic: a quotient beyond the bigint range is returned');
SELECT is(pg_temp.jl_eval('{"max":[100000000000000000000,1]}'), '100000000000000000000'::jsonb,
    'arithmetic: a maximum beyond the bigint range is returned');
SELECT is(pg_temp.jl_eval('{"min":[-100000000000000000000,1]}'), '-100000000000000000000'::jsonb,
    'arithmetic: a minimum beyond the bigint range is returned');

-- A negative length stops that many characters before the end of the text, and
-- one that reaches back past the start leaves nothing. The case with start 0 is
-- in the shared corpus.
SELECT is(pg_temp.jl_eval('{"substr":["abc",1,-5]}'), '""'::jsonb,
    'substr: a negative length past the start gives the empty text from a later start too');

-- A date-time string with an offset names an instant, and subtraction measures the
-- distance between instants: the offset moves the instant, it is not dropped.
SELECT is(pg_temp.jl_eval('{"-":["2026-01-05T01:00:00+02:00","2026-01-04T23:00:00Z"]}'), '0'::jsonb,
    'arithmetic: two spellings of one instant are 0 seconds apart');
SELECT is(pg_temp.jl_eval('{"-":["2026-01-05T01:00:00Z","2026-01-05T01:00:00+02:00"]}'), '7200'::jsonb,
    'arithmetic: 01:00Z is two hours after 01:00+02:00');
-- The distance never depends on the session's zone, and a date is UTC midnight in
-- every zone: with the clocks changing on 2026-03-29 in Berlin, a local midnight
-- would make that day 82800 seconds long.
SET LOCAL timezone = 'Europe/Berlin';
SELECT is(pg_temp.jl_eval('{"-":["2026-01-05T01:00:00+02:00","2026-01-04T23:00:00Z"]}'), '0'::jsonb,
    'arithmetic: two spellings of one instant are 0 seconds apart in another zone');
SELECT is(pg_temp.jl_eval('{"-":["2026-03-30","2026-03-29"]}'), '86400'::jsonb,
    'arithmetic: consecutive dates are 86400 seconds apart on the day the clocks change');
-- A date-time without an offset is UTC as well: read in the session's zone,
-- the two hours across the change of the clocks would be one.
SELECT is(pg_temp.jl_eval('{"-":["2026-03-29T03:00:00","2026-03-29T01:00:00"]}'), '7200'::jsonb,
    'arithmetic: date-times without an offset are read as UTC, not in the session zone');
RESET timezone;

-- A string of the shape of a date that is no real date has no number, like any
-- other string that carries none.
SELECT is(pg_temp.jl_eval('{">":["2026-02-30",0]}'), 'false'::jsonb,
    'comparison: a date of the right shape that is no real date is no number');

-- A string that only the date parser reads as a number is not one in JavaScript,
-- and which strings the parser reads follows the session's DateStyle: 01/02/2026
-- is a date under MDY, DMY and German, and an error under YMD. 13/02/2026 is a
-- date under DMY only. None of them compares as a number.
SET LOCAL datestyle = 'ISO, MDY';
SELECT is(pg_temp.jl_eval('{">":["01/02/2026",0]}'), 'false'::jsonb,
    'comparison: a slash date is no number under DateStyle ISO, MDY');
SET LOCAL datestyle = 'ISO, DMY';
SELECT is(pg_temp.jl_eval('{">":["01/02/2026",0]}'), 'false'::jsonb,
    'comparison: a slash date is no number under DateStyle ISO, DMY');
SELECT is(pg_temp.jl_eval('{">":["13/02/2026",0]}'), 'false'::jsonb,
    'comparison: a day-first slash date is no number under DateStyle ISO, DMY');
SET LOCAL datestyle = 'ISO, YMD';
SELECT is(pg_temp.jl_eval('{">":["01/02/2026",0]}'), 'false'::jsonb,
    'comparison: a slash date is no number under DateStyle ISO, YMD');
SET LOCAL datestyle = 'German';
SELECT is(pg_temp.jl_eval('{">":["01/02/2026",0]}'), 'false'::jsonb,
    'comparison: a slash date is no number under DateStyle German');
RESET datestyle;

-- The coercion helpers, called directly. An array or an object has no number; SQL
-- NULL is the empty text and a falsy value rather than an error.
SELECT is(pg_temp.jl_call($$SELECT common.jl_try_number('[1,2]'::jsonb)$$), 'SQL NULL',
    'jl_try_number: an array has no number');
SELECT is(pg_temp.jl_call($$SELECT common.jl_try_number('{"a":1}'::jsonb)$$), 'SQL NULL',
    'jl_try_number: an object has no number');
SELECT is(pg_temp.jl_call($$SELECT '[' || common.jl_to_text(NULL::jsonb) || ']'$$), '[]',
    'jl_to_text: SQL NULL is the empty text');
SELECT is(pg_temp.jl_call($$SELECT common.jl_truthy(NULL::jsonb)$$), 'false',
    'jl_truthy: SQL NULL is falsy');
SELECT is(pg_temp.jl_call($$SELECT common.jl_loose_eq('[1,2]'::jsonb, '{"a":1}'::jsonb)$$), 'false',
    'jl_loose_eq: an array and an object are different');
SELECT is(pg_temp.jl_call($$SELECT common.jl_loose_eq(NULL::jsonb, NULL::jsonb)$$), 'true',
    'jl_loose_eq: two SQL NULLs are equal');
SELECT is(pg_temp.jl_call($$SELECT common.jl_loose_eq(NULL::jsonb, '1'::jsonb)$$), 'false',
    'jl_loose_eq: a SQL NULL is not equal to a value');
SELECT is(pg_temp.jl_call($$SELECT common.jl_loose_eq('1'::jsonb, NULL::jsonb)$$), 'false',
    'jl_loose_eq: a value is not equal to a SQL NULL');
SELECT is(pg_temp.jl_call($$SELECT common.jl_try_number(NULL::jsonb)$$), 'SQL NULL',
    'jl_try_number: SQL NULL has no number');

-- At any instant one of these two zones is on a different calendar day from UTC.
SET LOCAL timezone = 'Pacific/Kiritimati';
SET LOCAL intervalstyle = 'postgres';
SELECT is(evaluate_json_logic('{"date_add":["2026-01-31T23:30:00Z",1,"month"]}'::jsonb, '{}'::jsonb),
    '"2026-02-28T23:30:00+00:00"'::jsonb, 'dates at UTC+14: date_add is UTC');
SELECT is(evaluate_json_logic('{"date_add":["2026-11-18T23:30:00Z","P1D"]}'::jsonb, '{}'::jsonb),
    '"2026-11-19T23:30:00+00:00"'::jsonb, 'dates at UTC+14: date_add with a duration is UTC');
SELECT is(evaluate_json_logic('{"date_diff":["2026-11-19T00:30:00Z","2026-11-18T23:30:00Z","hour"]}'::jsonb, '{}'::jsonb),
    '1'::jsonb, 'dates at UTC+14: date_diff is UTC');
SELECT is(evaluate_json_logic('{"date_part":["2026-11-18T13:00:00","hour"]}'::jsonb, '{}'::jsonb),
    '13'::jsonb, 'dates at UTC+14: a date-time with no offset is read as UTC');
SELECT is(evaluate_json_logic('{"date_trunc":["2026-11-18T23:30:00Z","day"]}'::jsonb, '{}'::jsonb),
    '"2026-11-18T00:00:00+00:00"'::jsonb, 'dates at UTC+14: date_trunc is UTC');
SELECT is(evaluate_json_logic('{"to_date":["2026-11-18T23:30:00Z"]}'::jsonb, '{}'::jsonb),
    '"2026-11-18"'::jsonb, 'dates at UTC+14: to_date is UTC');
SELECT is(evaluate_json_logic('{"date_format":["2026-11-18T23:30:00Z","DD HH24"]}'::jsonb, '{}'::jsonb),
    '"18 23"'::jsonb, 'dates at UTC+14: date_format is UTC');

SET LOCAL timezone = 'Pacific/Pago_Pago';
SELECT is(evaluate_json_logic('{"date_add":["2026-01-31T23:30:00Z",1,"month"]}'::jsonb, '{}'::jsonb),
    '"2026-02-28T23:30:00+00:00"'::jsonb, 'dates at UTC-11: date_add is UTC');
SELECT is(evaluate_json_logic('{"date_add":["2026-11-18T23:30:00Z","P1D"]}'::jsonb, '{}'::jsonb),
    '"2026-11-19T23:30:00+00:00"'::jsonb, 'dates at UTC-11: date_add with a duration is UTC');
SELECT is(evaluate_json_logic('{"date_diff":["2026-11-19T00:30:00Z","2026-11-18T23:30:00Z","hour"]}'::jsonb, '{}'::jsonb),
    '1'::jsonb, 'dates at UTC-11: date_diff is UTC');
SELECT is(evaluate_json_logic('{"date_part":["2026-11-18T13:00:00","hour"]}'::jsonb, '{}'::jsonb),
    '13'::jsonb, 'dates at UTC-11: a date-time with no offset is read as UTC');
SELECT is(evaluate_json_logic('{"date_trunc":["2026-11-18T23:30:00Z","day"]}'::jsonb, '{}'::jsonb),
    '"2026-11-18T00:00:00+00:00"'::jsonb, 'dates at UTC-11: date_trunc is UTC');
SELECT is(evaluate_json_logic('{"to_date":["2026-11-18T23:30:00Z"]}'::jsonb, '{}'::jsonb),
    '"2026-11-18"'::jsonb, 'dates at UTC-11: to_date is UTC');
SELECT is(evaluate_json_logic('{"date_format":["2026-11-18T23:30:00Z","DD HH24"]}'::jsonb, '{}'::jsonb),
    '"18 23"'::jsonb, 'dates at UTC-11: date_format is UTC');

-- =====================================================
-- Arithmetic over text that carries no number
-- =====================================================
-- JavaScript computes with NaN and answers NaN, which JSON cannot hold, and a
-- result that is not a finite number is an error here. Reading the text as 0
-- instead would let a rule compute with a mistyped value as if nothing were
-- wrong. Null and the empty string are no mistake: a field that was left
-- empty counts as 0, as Number(null) and Number('') do.
SELECT is(COALESCE(pg_temp.jl_eval('{"+":["abc",1]}') ->> 'raised', 'no error'), '90920',
    'no number: + over text that carries no number raises');
SELECT is(COALESCE(pg_temp.jl_eval('{"-":["abc",1]}') ->> 'raised', 'no error'), '90920',
    'no number: - over text that carries no number raises');
SELECT is(COALESCE(pg_temp.jl_eval('{"*":["abc",2]}') ->> 'raised', 'no error'), '90920',
    'no number: * over text that carries no number raises');
SELECT is(COALESCE(pg_temp.jl_eval('{"/":["abc",2]}') ->> 'raised', 'no error'), '90920',
    'no number: / over text that carries no number raises');
SELECT is(COALESCE(pg_temp.jl_eval('{"%":["abc",2]}') ->> 'raised', 'no error'), '90920',
    'no number: % over text that carries no number raises');
SELECT is(COALESCE(pg_temp.jl_eval('{"max":["abc",1]}') ->> 'raised', 'no error'), '90920',
    'no number: max over text that carries no number raises');
SELECT is(COALESCE(pg_temp.jl_eval('{"min":["abc",1]}') ->> 'raised', 'no error'), '90920',
    'no number: min over text that carries no number raises');
SELECT is(pg_temp.jl_eval('{"+":[null,1]}'), '1'::jsonb,
    'no number: null still counts as 0');
SELECT is(pg_temp.jl_eval('{"+":["",1]}'), '1'::jsonb,
    'no number: the empty string still counts as 0');

-- =====================================================
-- Number text in the forms JavaScript reads
-- =====================================================
-- Number() reads a hexadecimal, an octal and a binary integer, none of them
-- with a sign, and it has no range error: an exponent beyond what a double
-- holds is Infinity, and one below it is 0. numeric raises 22003 for both, so
-- the interpreter answers by the sign of the exponent itself. Infinity orders
-- above every number and is no finite result in arithmetic.
SELECT is(pg_temp.jl_eval('{"==":["0x10",16]}'), 'true'::jsonb,
    'number text: a hexadecimal integer is its value');
SELECT is(pg_temp.jl_eval('{"==":["0o17",15]}'), 'true'::jsonb,
    'number text: an octal integer is its value');
SELECT is(pg_temp.jl_eval('{"==":["0b11",3]}'), 'true'::jsonb,
    'number text: a binary integer is its value');
SELECT is(pg_temp.jl_eval('{"==":["-0x10",-16]}'), 'false'::jsonb,
    'number text: a hexadecimal integer with a sign is no number');
SELECT is(pg_temp.jl_eval('{">":["1e200000",0]}'), 'true'::jsonb,
    'number text: an exponent beyond the range is Infinity, above every number');
SELECT is(COALESCE(pg_temp.jl_eval('{"+":["1e200000",1]}') ->> 'raised', 'no error'), '90920',
    'number text: and arithmetic over it has no finite result');
SELECT is(pg_temp.jl_eval('{"==":["1e-200000",0]}'), 'true'::jsonb,
    'number text: an exponent below the range is 0');

-- =====================================================
-- The operator list a rule is checked against when it is saved
-- =====================================================
-- The data dictionary refuses a rule that names an unknown operator when the entity
-- is saved, by walking the rule against jl_operators(). That list is a second
-- copy of what evaluate_json_logic dispatches on, so the two are compared
-- here: every `op = '...'` in the evaluator's source, against the list. An
-- operator added to the evaluator alone would be refused at every save, and
-- one added to the list alone would be saved and then fail on a record.
SELECT is(
    (SELECT array_agg(DISTINCT m[1] ORDER BY m[1])
       FROM pg_catalog.pg_proc p,
            regexp_matches(p.prosrc, $re$\mop = '([^']+)'$re$, 'g') AS m
      WHERE p.oid = 'public.evaluate_json_logic(jsonb, jsonb)'::regprocedure),
    (SELECT array_agg(o ORDER BY o) FROM unnest(common.jl_operators()) AS o),
    'jl_operators lists exactly the operators evaluate_json_logic dispatches on');

-- jl_rule_problem counts the arguments of an operation by jl_operator_arity,
-- so every operator of the list needs a count there, and nothing else does.
SELECT is(
    (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(common.jl_operator_arity()) AS k),
    (SELECT array_agg(o ORDER BY o) FROM unnest(common.jl_operators()) AS o),
    'jl_operator_arity gives a count for exactly the operators of jl_operators');

-- is_raci_actor compares its letter with raci_assignments.raci, so the letters
-- the save accepts are the values that field can hold.
SELECT is(
    (SELECT array_agg(l ORDER BY l) FROM unnest(common.jl_raci_letters()) AS l),
    (SELECT array_agg(v ->> 'value' ORDER BY v ->> 'value')
       FROM fields f, jsonb_array_elements(f.enum_values) AS v
      WHERE f.table_name = 'raci_assignments' AND f.field_name = 'raci'),
    'jl_raci_letters lists exactly the values of raci_assignments.raci');

-- The walk follows the evaluator: every argument it would evaluate, at any
-- depth, and nothing it would not. An object with several keys and the empty
-- object are values. The name of `let`, and the name and the entity of
-- `set_record`, are never evaluated, so what stands there is not an operator.
SELECT is(
    ARRAY[
        common.jl_unknown_operator('{"if":[{"var":"a"},{"nope":[1]},null]}'::jsonb),
        common.jl_unknown_operator('[{"var":"a"},{"nope":1}]'::jsonb),
        common.jl_unknown_operator('{"merge":[{"a":1,"b":2},{}]}'::jsonb),
        common.jl_unknown_operator('{"let":[{"a_name":1},1,{"var":"x"}]}'::jsonb),
        common.jl_unknown_operator('{"let":["x",{"nope":1},{"var":"x"}]}'::jsonb),
        common.jl_unknown_operator('{"set_record":[{"a_name":1},{"an_entity":1},{"an_id_rule":1},1]}'::jsonb),
        common.jl_unknown_operator('"text"'::jsonb),
        common.jl_unknown_operator(NULL::jsonb)
    ],
    ARRAY['nope', 'nope', NULL, NULL, 'nope', 'an_id_rule', NULL, NULL],
    'jl_unknown_operator finds an unknown operator wherever the evaluator would evaluate it, and nowhere else');

-- =====================================================
-- The keys a rule reads from its data
-- =====================================================
-- jl_row_keys is what decides whether a rule gets $old and whether a field a
-- rule names may be renamed. It follows the evaluator: the key of a var, of
-- missing, of missing_some and of value_changed is a key of the data where
-- the evaluator would read the data; a key that is computed, or empty, comes
-- back as NULL; a name bound by let or set_record is no key inside the body
-- that binds it; and the second argument of filter, map, all, none, some and
-- reduce is read on an element of the list, not on the data. It is the
-- owner's helper, so the assertions run as the owner.
RESET ROLE;
SET LOCAL search_path TO public, pgtap;

CREATE FUNCTION pg_temp.jl_keys(p_rule TEXT) RETURNS TEXT[] LANGUAGE sql AS $$
    SELECT array_agg(COALESCE(k, '(any)') ORDER BY k) FROM common.jl_row_keys(p_rule::jsonb) AS k;
$$;

SELECT is(pg_temp.jl_keys('{"and":[{"var":"a.b"},{"var":["c",{"var":"d"}]},{"missing":["e","f"]},{"value_changed":"g"}]}'),
    ARRAY['$old', 'a.b', 'c', 'd', 'e', 'f', 'g'],
    'jl_row_keys: var, the default of a var, missing and value_changed, which reads $old as well');
SELECT is(pg_temp.jl_keys('{"missing_some":[{"var":"need"},["a","b"]]}'),
    ARRAY['a', 'b', 'need'],
    'jl_row_keys: the keys of missing_some, and what its count reads');
SELECT is(pg_temp.jl_keys('{"or":[{"var":{"cat":["x",{"var":"y"}]}},{"var":""},{"missing":[{"var":"z"}]}]}'),
    ARRAY['y', 'z', '(any)', '(any)', '(any)'],
    'jl_row_keys: a computed key and the empty key can read anything, and what computes a key is read too');
SELECT is(pg_temp.jl_keys('{"let":["x",{"var":"a"},{"set_record":["p","some_entity",{"var":"b"},{"cat":[{"var":"x.y"},{"var":"p.q"},{"var":"c"}]}]}]}'),
    ARRAY['a', 'b', 'c'],
    'jl_row_keys: a path below a name that let or set_record binds is no key of the data');
SELECT is(pg_temp.jl_keys('{"reduce":[{"filter":[{"var":"rows"},{"var":"qty"}]},{"+":[{"var":"current"},{"var":"accumulator"}]},{"var":"start"}]}'),
    ARRAY['rows', 'start'],
    'jl_row_keys: what filter and reduce evaluate on an element of the list is not read from the data');
SELECT is(pg_temp.jl_keys('{"map":[[{"var":"m"}],{"var":"inner"}]}') || pg_temp.jl_keys('{"cat":["a",1,null,{"k":1,"l":2}]}'),
    ARRAY['m'],
    'jl_row_keys: a list of rules is walked, and a value reads nothing');

SELECT * FROM finish();
ROLLBACK;
