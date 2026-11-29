-- The RACI system, and the user_process_raci view's access control.
--
-- Each part sets up its own fixtures; a part after the first starts by
-- restoring the connection's role and the runner's search_path. Parts:
--   1. RACI system
--   2. user_process_raci does not leak to non-admins
--   3. no process gate on an is_a or has_a entity (90249)
--   4. a request context that holds no user id
--   5. the entity and the role an event names
BEGIN;

SELECT plan(92);

-- =====================================================
-- PART 1: RACI system
-- =====================================================
-- Validates the RACI catalog entities, SQL functions,
-- JsonLogic operators, emit trigger, and queue wiring.
-- All operations run as admin (user3) unless noted.
--
-- Fixtures: the governed entity is an ephemeral DD entity `raci_probe` created
-- in-tx (module 1, public:read / admin) with a declared `status` enum field
-- (draft | approved | rejected, default 'draft') — no raw ALTER TABLE, no owner
-- dance. Three rows are inserted and their ids captured in a TEMP table:
-- probe_a (manually inserted events), probe_b (emit-trigger transitions),
-- probe_c (queue wiring). RACI roles: R/C = Northwind Sales (apps/nwind),
-- A = Administrator, I = User. The emit-trigger INSTALLER (install/drop on the
-- emits_events toggle) is covered by 0860_test_raci_gates_emit_trigger.sql.

-- Authenticate as admin for all RACI setup
SELECT authenticate_as('user3');

-- =====================================================
-- FIXTURES: governed DD entity (ephemeral, rolled back)
-- =====================================================
INSERT INTO entities (table_name, singular, plural, singular_label, plural_label,
                      description, module_id, view_permission, edit_permission,
                      id_column, label_column)
VALUES ('raci_probe', 'raci_probe', 'raci_probes', 'RACI Probe', 'RACI Probes',
        'raci runtime test entity', 1, 'public:read', 'admin', 'id', 'name');

INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('raci_probe', 'status', 'Status', 'enum', 'required',
        '["draft", "approved", "rejected"]'::jsonb, 'draft');

INSERT INTO raci_probe (name) VALUES ('probe_a'), ('probe_b'), ('probe_c');

CREATE TEMP TABLE _rp ON COMMIT DROP AS
SELECT (SELECT id FROM raci_probe WHERE name = 'probe_a') AS a_id,
       (SELECT id FROM raci_probe WHERE name = 'probe_b') AS b_id,
       (SELECT id FROM raci_probe WHERE name = 'probe_c') AS c_id;

-- =====================================================
-- GROUP 1: users.is_agent column
-- =====================================================

-- Test 1
SELECT has_column('public', 'users', 'is_agent',
    'users.is_agent column should exist');

-- Test 2: defaults to FALSE
SELECT is(
    (SELECT is_agent FROM users WHERE external_id = 'user1'),
    FALSE,
    'users.is_agent should default to FALSE for existing users'
);

-- Test 3: registered in fields
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM fields WHERE table_name = 'users' AND field_name = 'is_agent')),
    'is_agent should be registered in fields metadata'
);

-- Test 4: can be set to TRUE
UPDATE users SET is_agent = TRUE WHERE external_id = 'user1';
SELECT is(
    (SELECT is_agent FROM users WHERE external_id = 'user1'),
    TRUE,
    'users.is_agent can be set to TRUE'
);
UPDATE users SET is_agent = FALSE WHERE external_id = 'user1';

-- =====================================================
-- GROUP 2: Schema existence
-- =====================================================

-- Test 5: processes entity metadata
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM entities WHERE table_name = 'processes')),
    'processes entity metadata should exist'
);

-- Test 6: processes physical table
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'processes'
    )),
    'processes physical table should exist'
);

-- Test 8: raci_assignments entity metadata
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM entities WHERE table_name = 'raci_assignments')),
    'raci_assignments entity metadata should exist'
);

-- Test 9: raci_assignments physical table
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'raci_assignments'
    )),
    'raci_assignments physical table should exist'
);

-- Test 10: process_gates entity metadata
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM entities WHERE table_name = 'process_gates')),
    'process_gates entity metadata should exist'
);

-- Test 11: process_gates physical table
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'process_gates'
    )),
    'process_gates physical table should exist'
);

-- Test 12: raci_events entity metadata
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM entities WHERE table_name = 'raci_events')),
    'raci_events entity metadata should exist'
);

-- Test 13: raci_events physical table
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'raci_events'
    )),
    'raci_events physical table should exist'
);

-- Test 14: processes RLS enabled
SELECT ok(
    (SELECT relrowsecurity FROM pg_class WHERE relname = 'processes'),
    'processes should have RLS enabled'
);

-- Test 15: raci_events RLS enabled
SELECT ok(
    (SELECT relrowsecurity FROM pg_class WHERE relname = 'raci_events'),
    'raci_events should have RLS enabled'
);

-- =====================================================
-- GROUP 3: processes constraints and fields
-- =====================================================

-- Test 16: id_column and label_column
SELECT is(
    (SELECT id_column FROM entities WHERE table_name = 'processes'),
    'id',
    'processes id_column should be id'
);

-- Test 17
SELECT is(
    (SELECT label_column FROM entities WHERE table_name = 'processes'),
    'name',
    'processes label_column should be name'
);

-- Test 18: field count
SELECT is(
    (SELECT COUNT(*)::integer FROM fields WHERE table_name = 'processes'),
    10,
    'processes should have 10 registered fields'
);

-- Test 19: Insert a process (admin can)
INSERT INTO processes (module_id, process_key, name, description, ordering)
VALUES (1, 'make_offer', 'Make Offer', 'Job offer approval process', 10);

SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM processes WHERE process_key = 'make_offer')),
    'Admin can insert a process'
);

-- Test 20: Duplicate process_key within same module rejected
SELECT throws_ok(
    $$INSERT INTO processes (module_id, process_key, name) VALUES (1, 'make_offer', 'Dup')$$,
    '23505',
    NULL,
    'Duplicate process_key within the same module should be rejected'
);

-- Test 20b: a process without a module is unique by its key among the
-- processes without a module. The index on (module_id, process_key) cannot
-- say so: two NULL module_ids never collide, so a second index covers them.
INSERT INTO processes (process_key, name) VALUES ('global_probe', 'Global Probe');

SELECT throws_ok(
    $$INSERT INTO processes (process_key, name) VALUES ('global_probe', 'Global Dup')$$,
    '23505',
    'duplicate key value violates unique constraint "idx_processes_global_key"',
    'Duplicate process_key among the processes without a module should be rejected'
);

-- Test 20c: the same key inside a module names another process
SELECT lives_ok(
    $$INSERT INTO processes (module_id, process_key, name) VALUES (1, 'global_probe', 'Module Probe')$$,
    'A process in a module may share its key with a process without a module'
);

DELETE FROM processes WHERE process_key = 'global_probe';

-- Test 21: invalid process_key (not snake_case) rejected
SELECT throws_ok(
    $$INSERT INTO processes (module_id, process_key, name) VALUES (1, 'Bad Key!', 'Bad')$$,
    '23514',
    NULL,
    'process_key must match snake_case pattern'
);

-- =====================================================
-- GROUP 4: raci_assignments constraints
-- =====================================================

-- Test 22: raci enum validated
SELECT throws_ok(
    $$INSERT INTO raci_assignments (process_id, raci, role_id)
      SELECT id, 'bad_letter', (SELECT id FROM roles WHERE role_name = 'Administrator')
      FROM processes WHERE process_key = 'make_offer'$$,
    '23514',
    NULL,
    'raci must be a valid RACI letter'
);

-- Test 23: field count
SELECT is(
    (SELECT COUNT(*)::integer FROM fields WHERE table_name = 'raci_assignments'),
    11,
    'raci_assignments should have 11 registered fields'
);

-- Insert the RACI matrix for make_offer
INSERT INTO raci_assignments (process_id, raci, role_id, consult_mode)
SELECT p.id, 'responsible', r.id, 'read'
FROM   processes p, roles r
WHERE  p.process_key = 'make_offer' AND r.role_name = 'Northwind Sales';

INSERT INTO raci_assignments (process_id, raci, role_id, consult_mode)
SELECT p.id, 'accountable', r.id, 'read'
FROM   processes p, roles r
WHERE  p.process_key = 'make_offer' AND r.role_name = 'Administrator';

INSERT INTO raci_assignments (process_id, raci, role_id, consult_mode)
SELECT p.id, 'consulted', r.id, 'block'
FROM   processes p, roles r
WHERE  p.process_key = 'make_offer' AND r.role_name = 'Northwind Sales';

-- Informed is held by `User` (role id 1) — deliberately a DIFFERENT role from
-- Consulted (`Northwind Sales`) and Accountable (`Administrator`) so the emit
-- tests below can assert C and I in isolation (a bug emitting two consulted /
-- zero informed would otherwise pass when C and I share a role).
INSERT INTO raci_assignments (process_id, raci, role_id, consult_mode)
SELECT p.id, 'informed', r.id, 'read'
FROM   processes p, roles r
WHERE  p.process_key = 'make_offer' AND r.role_name = 'User';

-- Test 24: Assignments were inserted
SELECT is(
    (SELECT COUNT(*)::integer FROM raci_assignments ra
     JOIN processes p ON p.id = ra.process_id
     WHERE p.process_key = 'make_offer'),
    4,
    'Four RACI assignments (R/A/C/I) should be inserted'
);

-- Test 24b: computed `name` label mirrors the raci enum value
SELECT is(
    (SELECT ra.name FROM raci_assignments ra
     JOIN processes p ON p.id = ra.process_id
     WHERE p.process_key = 'make_offer' AND ra.raci = 'accountable'),
    'accountable',
    'raci_assignments.name (computed) should mirror the raci letter'
);

-- Test 25: Accountable uniqueness invariant
SELECT throws_ok(
    $$INSERT INTO raci_assignments (process_id, raci, role_id)
      SELECT p.id, 'accountable', r.id
      FROM   processes p, roles r
      WHERE  p.process_key = 'make_offer' AND r.role_name = 'Northwind Sales'$$,
    '23505',
    NULL,
    'At most one accountable per process should be enforced'
);

-- Test 25b: one assignment per process, role and letter
SELECT throws_ok(
    $$INSERT INTO raci_assignments (process_id, raci, role_id, consult_mode)
      SELECT p.id, 'responsible', r.id, 'read'
      FROM   processes p, roles r
      WHERE  p.process_key = 'make_offer' AND r.role_name = 'Northwind Sales'$$,
    '23505',
    'duplicate key value violates unique constraint "raci_assignments_process_role_raci_key"',
    'The same role holding the same letter twice on one process should be rejected'
);

-- Test 26: consult_mode validation
SELECT throws_ok(
    $$UPDATE raci_assignments SET consult_mode = 'bad_mode'
      WHERE raci = 'consulted'
        AND process_id = (SELECT id FROM processes WHERE process_key = 'make_offer')$$,
    '23514',
    NULL,
    'consult_mode must be read, notify, or block'
);

-- Test 27: idx_raci_one_accountable partial index exists
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE tablename = 'raci_assignments'
          AND indexname = 'idx_raci_one_accountable'
    )),
    'idx_raci_one_accountable partial unique index should exist'
);

-- =====================================================
-- GROUP 5: process_gates
-- =====================================================

-- Test 28: gate_kind validation
SELECT throws_ok(
    $$INSERT INTO process_gates (process_id, entity, gate_kind, to_state)
      SELECT id, 'raci_probe', 'bad_kind', 'approved'
      FROM processes WHERE process_key = 'make_offer'$$,
    '23514',
    NULL,
    'gate_kind must be a valid enum value'
);

-- Test 29: Insert a valid process_gate
INSERT INTO process_gates (process_id, entity, gate_kind, to_state, state_column, emits_events)
SELECT id, 'raci_probe', 'approval', 'approved', 'status', FALSE
FROM   processes WHERE process_key = 'make_offer';

SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM process_gates
        WHERE entity = 'raci_probe' AND to_state = 'approved' AND emits_events = FALSE
    )),
    'process_gate should be insertable for admin'
);

-- Test 29a: one gate per process, entity, gate kind and target state
SELECT throws_ok(
    $$INSERT INTO process_gates (process_id, entity, gate_kind, to_state, state_column, emits_events)
      SELECT id, 'raci_probe', 'approval', 'approved', 'status', FALSE
      FROM   processes WHERE process_key = 'make_offer'$$,
    '23505',
    'duplicate key value violates unique constraint "process_gates_process_entity_gate_state_key"',
    'A second gate for the same process, entity, kind and state should be rejected'
);

-- Test 29b: computed `name` label mirrors the gate_kind enum value
SELECT is(
    (SELECT name FROM process_gates
     WHERE entity = 'raci_probe' AND to_state = 'approved'),
    'approval',
    'process_gates.name (computed) should mirror gate_kind'
);

-- Test 30: emits_events defaults FALSE
SELECT is(
    (SELECT emits_events FROM process_gates
     WHERE entity = 'raci_probe' AND to_state = 'approved'),
    FALSE,
    'emits_events should default to FALSE'
);

-- Test 31: state_column defaults to status
SELECT is(
    (SELECT state_column FROM process_gates
     WHERE entity = 'raci_probe' AND to_state = 'approved'),
    'status',
    'state_column should default to status'
);

-- Test 32: field count
SELECT is(
    (SELECT COUNT(*)::integer FROM fields WHERE table_name = 'process_gates'),
    12,
    'process_gates should have 12 registered fields'
);

-- =====================================================
-- GROUP 6: raci_events
-- =====================================================

-- Test 33: raci field restricted to consulted/informed
SELECT throws_ok(
    $$INSERT INTO raci_events (process_id, entity, record_id, raci, target_role_id, status)
      SELECT p.id, 'raci_probe', (SELECT a_id::text FROM _rp), 'accountable', r.id, 'pending'
      FROM processes p, roles r
      WHERE p.process_key = 'make_offer' AND r.role_name = 'Administrator'$$,
    '23514',
    NULL,
    'raci_events.raci must be consulted or informed'
);

-- Test 34: status validation
SELECT throws_ok(
    $$INSERT INTO raci_events (process_id, entity, record_id, raci, target_role_id, status)
      SELECT p.id, 'raci_probe', (SELECT a_id::text FROM _rp), 'consulted', r.id, 'bad_status'
      FROM processes p, roles r
      WHERE p.process_key = 'make_offer' AND r.role_name = 'Administrator'$$,
    '23514',
    NULL,
    'raci_events.status must be pending, sent, or acted'
);

-- Test 35: Insert a valid raci_event manually (for probe_a)
INSERT INTO raci_events (process_id, entity, record_id, raci, target_role_id, status)
SELECT p.id, 'raci_probe', (SELECT a_id::text FROM _rp), 'consulted', r.id, 'pending'
FROM   processes p, roles r
WHERE  p.process_key = 'make_offer' AND r.role_name = 'Administrator';

SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM raci_events
        WHERE entity = 'raci_probe' AND record_id = (SELECT a_id::text FROM _rp) AND raci = 'consulted'
    )),
    'Valid raci_event should be insertable'
);

-- Test 36: acted_at is nullable by default
SELECT ok(
    (SELECT acted_at IS NULL FROM raci_events
     WHERE entity = 'raci_probe' AND record_id = (SELECT a_id::text FROM _rp)),
    'raci_events.acted_at should be NULL by default'
);

-- Test 37: field count
SELECT is(
    (SELECT COUNT(*)::integer FROM fields WHERE table_name = 'raci_events'),
    12,
    'raci_events should have 12 registered fields'
);

-- =====================================================
-- GROUP 7: is_raci_actor SQL function
-- =====================================================

-- Test 38: Function exists
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON p.pronamespace = n.oid
        WHERE p.proname = 'is_raci_actor' AND n.nspname = 'public'
    )),
    'is_raci_actor function should exist in public schema'
);

-- Test 39: Returns TRUE for user3 (Administrator = accountable for make_offer/approved)
SELECT is(
    is_raci_actor('raci_probe', 'approved', 'accountable'),
    TRUE,
    'is_raci_actor should return TRUE for user3 as accountable'
);

-- Test 40: Returns FALSE for wrong letter
SELECT is(
    is_raci_actor('raci_probe', 'approved', 'responsible'),
    FALSE,
    'is_raci_actor should return FALSE when user does not hold that letter'
);

-- Test 41: Returns FALSE for unknown entity/state
SELECT is(
    is_raci_actor('nonexistent_table', 'nonexistent_state', 'accountable'),
    FALSE,
    'is_raci_actor should return FALSE for unknown entity/state'
);

-- =====================================================
-- GROUP 8: has_consultation SQL function
-- =====================================================

-- Test 42: Function exists
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON p.pronamespace = n.oid
        WHERE p.proname = 'has_consultation' AND n.nspname = 'public'
    )),
    'has_consultation function should exist in public schema'
);

-- Test 43: Returns FALSE when event is still pending
SELECT is(
    has_consultation('raci_probe', 'approved', (SELECT a_id::text FROM _rp)),
    FALSE,
    'has_consultation should return FALSE when consulted event is pending'
);

-- Test 44: Returns TRUE after event is acted
UPDATE raci_events
SET    status = 'acted', acted_at = CURRENT_TIMESTAMP
WHERE  entity = 'raci_probe' AND record_id = (SELECT a_id::text FROM _rp) AND raci = 'consulted';

SELECT is(
    has_consultation('raci_probe', 'approved', (SELECT a_id::text FROM _rp)),
    TRUE,
    'has_consultation should return TRUE after consulted event is acted'
);

-- =====================================================
-- GROUP 9: user_process_raci view
-- =====================================================

-- Test 45: View exists
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM information_schema.views
        WHERE table_schema = 'public' AND table_name = 'user_process_raci'
    )),
    'user_process_raci view should exist'
);

-- Test 46: View returns rows for user3 as accountable for make_offer
SELECT ok(
    (SELECT COUNT(*) > 0
     FROM user_process_raci upr
     JOIN users u ON u.id = upr.user_id
     WHERE u.external_id = 'user3'
       AND upr.process_key = 'make_offer'
       AND upr.raci = 'accountable'),
    'user_process_raci should show user3 as accountable for make_offer'
);

-- =====================================================
-- GROUP 10: JsonLogic operators
-- =====================================================

-- Test 47: is_raci_actor operator returns true
SELECT is(
    evaluate_json_logic(
        '{"is_raci_actor": ["raci_probe", "approved", "accountable"]}'::jsonb,
        '{}'::jsonb
    ),
    'true'::jsonb,
    'is_raci_actor JsonLogic operator should return true for accountable user'
);

-- Test 48: is_raci_actor operator returns false
SELECT is(
    evaluate_json_logic(
        '{"is_raci_actor": ["raci_probe", "approved", "responsible"]}'::jsonb,
        '{}'::jsonb
    ),
    'false'::jsonb,
    'is_raci_actor JsonLogic operator should return false when not responsible'
);

-- Test 49: has_consultation operator returns true (event acted above)
SELECT is(
    evaluate_json_logic(
        jsonb_build_object('has_consultation',
            jsonb_build_array('raci_probe', 'approved', (SELECT a_id::text FROM _rp))),
        '{}'::jsonb
    ),
    'true'::jsonb,
    'has_consultation JsonLogic operator should return true after consultation acted'
);

-- Test 50: has_consultation operator returns false for unknown record
SELECT is(
    evaluate_json_logic(
        '{"has_consultation": ["raci_probe", "approved", "999"]}'::jsonb,
        '{}'::jsonb
    ),
    'false'::jsonb,
    'has_consultation JsonLogic operator should return false for record with no acted event'
);

-- Test 51: is_raci_actor composable inside if expression
SELECT is(
    evaluate_json_logic(
        '{"if": [
            {"is_raci_actor": ["raci_probe", "approved", "accountable"]},
            "yes",
            "no"
         ]}'::jsonb,
        '{}'::jsonb
    ),
    '"yes"'::jsonb,
    'is_raci_actor should be composable inside JsonLogic if'
);

-- =====================================================
-- GROUP 11: Emit trigger (runtime behavior)
-- =====================================================
-- raci_probe already has the declared `status` column (enum, default 'draft').
-- Enable emit for the gate; the installer puts raci_emit_on_raci_probe on the
-- table (install/drop on the toggle is asserted in 0860, not here).
UPDATE process_gates
SET    emits_events = TRUE
WHERE  entity = 'raci_probe' AND to_state = 'approved';

-- Test 53: raci_emit_trigger_fn function exists
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON p.pronamespace = n.oid
        WHERE p.proname = 'raci_emit_trigger_fn' AND n.nspname = 'public'
    )),
    'raci_emit_trigger_fn trigger function should exist'
);

-- Clean any existing events for probe_b before transition tests
DELETE FROM raci_events WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp);

-- Transition probe_b → 'approved': emit trigger should fire
UPDATE raci_probe SET status = 'approved' WHERE id = (SELECT b_id FROM _rp);

-- Test 54: Events created for C/I actors
SELECT ok(
    (SELECT COUNT(*) >= 1
     FROM raci_events
     WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp) AND status = 'pending'),
    'Emit trigger should insert raci_events on status transition to approved'
);

-- Test 55: Only C/I events created (no R or A)
SELECT ok(
    (SELECT NOT EXISTS (
        SELECT 1 FROM raci_events
        WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp)
          AND raci NOT IN ('consulted', 'informed')
    )),
    'Emit trigger should only insert events for consulted/informed actors'
);

-- Test 56: Exact count matches C/I assignment count for this process
SELECT is(
    (SELECT COUNT(*)::integer FROM raci_events
     WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp) AND status = 'pending'),
    (SELECT COUNT(*)::integer FROM raci_assignments ra
     JOIN processes p ON p.id = ra.process_id
     WHERE p.process_key = 'make_offer' AND ra.raci IN ('consulted', 'informed')),
    'Number of raci_events should match C/I assignment count'
);

-- Test 56b: exactly ONE consulted event, targeting the Consulted role (Northwind Sales).
-- With C and I on distinct roles this isolates the consulted letter — a bug that
-- emitted two consulted events (or mislabelled informed as consulted) fails here.
SELECT is(
    (SELECT COUNT(*)::integer FROM raci_events
     WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp) AND status = 'pending'
       AND raci = 'consulted'
       AND target_role_id = (SELECT id FROM roles WHERE role_name = 'Northwind Sales')),
    1,
    'Emit should create exactly one consulted event targeting the Northwind Sales role'
);

-- Test 56c: exactly ONE informed event, targeting the Informed role (User).
-- Proves informed is emitted on its own letter to its own role, not collapsed
-- into the consulted count.
SELECT is(
    (SELECT COUNT(*)::integer FROM raci_events
     WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp) AND status = 'pending'
       AND raci = 'informed'
       AND target_role_id = (SELECT id FROM roles WHERE role_name = 'User')),
    1,
    'Emit should create exactly one informed event targeting the User role'
);

-- Test 57: Re-entering the same state does NOT create duplicate events
UPDATE raci_probe SET status = 'approved' WHERE id = (SELECT b_id FROM _rp);   -- already approved → no re-emit

SELECT is(
    (SELECT COUNT(*)::integer FROM raci_events
     WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp) AND status = 'pending'),
    (SELECT COUNT(*)::integer FROM raci_assignments ra
     JOIN processes p ON p.id = ra.process_id
     WHERE p.process_key = 'make_offer' AND ra.raci IN ('consulted', 'informed')),
    'Re-entering same state should not create duplicate raci_events'
);

-- Test 58: Transitioning away then back DOES emit again
DELETE FROM raci_events WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp);
UPDATE raci_probe SET status = 'draft'    WHERE id = (SELECT b_id FROM _rp);
UPDATE raci_probe SET status = 'approved' WHERE id = (SELECT b_id FROM _rp);

SELECT ok(
    (SELECT COUNT(*) >= 1
     FROM raci_events
     WHERE entity = 'raci_probe' AND record_id = (SELECT b_id::text FROM _rp) AND status = 'pending'),
    'Transitioning back to approved should create new raci_events'
);

-- =====================================================
-- GROUP 12: Queue wiring
-- =====================================================

-- Test 60: raci_notify queue exists
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM queues WHERE queue_name = 'raci_notify')),
    'raci_notify queue should exist'
);

-- Test 61: queue_table_events entry for raci_events → raci_notify
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM queue_table_events qte
        JOIN queues q ON q.id = qte.queue_id
        WHERE q.queue_name = 'raci_notify'
          AND qte.table_name = 'raci_events'
          AND qte.event_handler = 'insert'
    )),
    'raci_events should be wired to raci_notify queue via queue_table_events'
);

-- Test 62: Inserting a raci_event triggers a queue message
-- (the gate is still emits_events = TRUE from group 11)

-- Purge any existing messages from earlier steps
RESET ROLE;
SELECT pgmq.delete('raci_notify', msg_id)
FROM   pgmq.read('raci_notify', 0, 100);

-- Re-authenticate as admin
SET ROLE semantius_user;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'user3', true);

-- Clear old events and trigger a fresh transition on probe_c
DELETE FROM raci_events WHERE entity = 'raci_probe' AND record_id = (SELECT c_id::text FROM _rp);
UPDATE raci_probe SET status = 'draft'    WHERE id = (SELECT c_id FROM _rp);
UPDATE raci_probe SET status = 'approved' WHERE id = (SELECT c_id FROM _rp);

-- Read the queue ONCE as owner (pgmq requires elevated access; a second read in
-- this txn would hit the visibility timeout) and capture the messages so several
-- properties can be asserted against the same enqueued payloads.
RESET ROLE;
CREATE TEMP TABLE _raci_notify_msgs ON COMMIT DROP AS
SELECT message FROM pgmq.read('raci_notify', 0, 20);

-- Test 62: a raci_events INSERT enqueues a raci_notify message
SELECT ok(
    (SELECT COUNT(*) > 0
     FROM _raci_notify_msgs
     WHERE message->>'table' = 'raci_events'
       AND message->>'op'    = 'INSERT'),
    'Inserting raci_events should enqueue a message in raci_notify'
);

-- Test 62b: the enqueued messages carry message_type = 'entity_event'
SELECT ok(
    (SELECT bool_and(message->>'message_type' = 'entity_event')
     FROM _raci_notify_msgs
     WHERE message->>'table' = 'raci_events'),
    'raci_notify messages for raci_events should have message_type=entity_event'
);

-- Test 62c: each message's id_value matches an actually-inserted raci_events row
-- (the C/I events emitted for the probe_c transition), proving the payload
-- identifies the real row, not a placeholder.
SELECT ok(
    (SELECT bool_and(
                (message->>'id_value')::integer IN (
                    SELECT id FROM raci_events
                    WHERE entity = 'raci_probe' AND record_id = (SELECT c_id::text FROM _rp)
                ))
     FROM _raci_notify_msgs
     WHERE message->>'table' = 'raci_events'),
    'each raci_notify message id_value should match an inserted raci_events row id'
);

-- =====================================================
-- GROUP 13: Catalog is admin-write-gated (negative RLS)
-- =====================================================
-- Every write above ran as admin (user3). Prove the RACI catalog rejects a
-- write from a non-privileged user behaviorally, not just by policy shape.
-- Stash valid ids as admin so the attempt fails ONLY on RLS (42501), not a bad FK.
SELECT authenticate_as('user3');
CREATE TEMP TABLE _raci_rls_ids ON COMMIT DROP AS
SELECT (SELECT id FROM processes WHERE process_key = 'make_offer') AS process_id,
       (SELECT id FROM roles     WHERE role_name   = 'User')        AS role_id;

-- Test 63: user1 (non-admin) cannot INSERT into raci_assignments
SELECT authenticate_as('user1');
SELECT throws_ok(
    $$ INSERT INTO raci_assignments (process_id, raci, role_id, consult_mode)
       SELECT process_id, 'informed', role_id, 'read' FROM _raci_rls_ids $$,
    '42501', NULL,
    'Non-admin user1 must not be able to INSERT into raci_assignments (RLS 42501)'
);

-- Restore the admin role for any subsequent steps.
SELECT authenticate_as('user3');

-- =====================================================
-- GROUP 13: consult_mode = block holds the process, not the write
-- =====================================================
-- consult_mode is the opt-in: read and notify hold nothing, and what block
-- opts into is narrow - while a blocking consultation on a record is
-- unacted, that record does not change a state column any gate governs. Every
-- other column still accepts writes, and the statement still succeeds; a
-- consultation somebody else has to complete must not cost the editor in front
-- of the record the rest of their edit.
--
-- The consultation is raised BY entering to_state, so what a blocking one holds
-- is the record's next move, not the one that asked for it. That is the sequence
-- asserted below: probe_gate enters 'approved' freely, the emit trigger raises
-- the consultation, and 'approved' is where it stays until that consultation
-- acts.
--
-- The gate is still emits_events = TRUE from group 11, and Northwind Sales holds
-- the make_offer consultation with consult_mode = 'block' from group 4.

SELECT authenticate_as('user3');

INSERT INTO raci_probe (name) VALUES ('probe_gate');

CREATE TEMP TABLE _rpg ON COMMIT DROP AS
SELECT (SELECT id FROM raci_probe WHERE name = 'probe_gate') AS g_id;

-- Entering the gated state is not held: nothing is pending on the record yet,
-- and the consultation this raises is the one that gates what comes next.
UPDATE raci_probe SET status = 'approved' WHERE id = (SELECT g_id FROM _rpg);

-- Test 64
SELECT is(
    (SELECT status FROM raci_probe WHERE id = (SELECT g_id FROM _rpg)),
    'approved',
    'entering the gated state is not held by the consultation it raises'
);

-- Test 65: and the blocking consultation now exists, unacted
SELECT is(
    (SELECT count(*)::integer FROM raci_events
      WHERE entity = 'raci_probe' AND record_id = (SELECT g_id::text FROM _rpg)
        AND raci = 'consulted' AND status <> 'acted'),
    1,
    'entering the gated state raised a consulted event that is still pending'
);

-- The write that matters: one statement moving the state AND another column.
UPDATE raci_probe
SET    status = 'rejected',
       name   = 'probe_gate_edited'
WHERE  id = (SELECT g_id FROM _rpg);

-- Test 66
SELECT is(
    (SELECT status FROM raci_probe WHERE id = (SELECT g_id FROM _rpg)),
    'approved',
    'a blocking consultation holds the state column at its stored value'
);

-- Test 67: the point of holding rather than refusing - the rest of the edit lands
SELECT is(
    (SELECT name FROM raci_probe WHERE id = (SELECT g_id FROM _rpg)),
    'probe_gate_edited',
    'the same statement writes every other column'
);

-- Test 68: and it is not an error the writer has to handle
SELECT lives_ok(
    $$UPDATE raci_probe SET status = 'rejected' WHERE name = 'probe_gate_edited'$$,
    'a held transition is a successful statement, not a raised one'
);

-- Save again. Once the consultation is acted the same write goes through, and
-- nothing replayed the one that was held.
UPDATE raci_events
SET    status = 'acted', acted_at = CURRENT_TIMESTAMP
WHERE  entity = 'raci_probe' AND record_id = (SELECT g_id::text FROM _rpg)
  AND  raci = 'consulted';

-- Test 69
SELECT is(
    (SELECT status FROM raci_probe WHERE id = (SELECT g_id FROM _rpg)),
    'approved',
    'acting on the consultation does not replay the transition that was held'
);

UPDATE raci_probe SET status = 'rejected' WHERE id = (SELECT g_id FROM _rpg);

-- Test 70
SELECT is(
    (SELECT status FROM raci_probe WHERE id = (SELECT g_id FROM _rpg)),
    'rejected',
    'the same write succeeds once the consultation has acted'
);

-- The opt-in is real: the same setup with consult_mode = read holds nothing.
INSERT INTO raci_probe (name) VALUES ('probe_mode');

CREATE TEMP TABLE _rpm ON COMMIT DROP AS
SELECT (SELECT id FROM raci_probe WHERE name = 'probe_mode') AS m_id;

UPDATE raci_assignments ra
SET    consult_mode = 'read'
FROM   processes p
WHERE  p.id = ra.process_id AND p.process_key = 'make_offer' AND ra.raci = 'consulted';

UPDATE raci_probe SET status = 'approved' WHERE id = (SELECT m_id FROM _rpm);

-- Test 71: the consultation is raised whatever the mode - only gating differs
SELECT is(
    (SELECT count(*)::integer FROM raci_events
      WHERE entity = 'raci_probe' AND record_id = (SELECT m_id::text FROM _rpm)
        AND raci = 'consulted' AND status <> 'acted'),
    1,
    'a read consultation is raised exactly as a blocking one is'
);

UPDATE raci_probe SET status = 'rejected' WHERE id = (SELECT m_id FROM _rpm);

-- Test 72
SELECT is(
    (SELECT status FROM raci_probe WHERE id = (SELECT m_id FROM _rpm)),
    'rejected',
    'a pending consultation in read mode holds nothing'
);

-- Test 73: the gate reads the mode live, so switching it back holds again
UPDATE raci_assignments ra
SET    consult_mode = 'block'
FROM   processes p
WHERE  p.id = ra.process_id AND p.process_key = 'make_offer' AND ra.raci = 'consulted';

UPDATE raci_probe SET status = 'approved' WHERE id = (SELECT m_id FROM _rpm);

SELECT is(
    (SELECT status FROM raci_probe WHERE id = (SELECT m_id FROM _rpm)),
    'rejected',
    'switching the mode back to block holds the next transition, with no reinstall'
);

-- Test 74: the record-scoped answer is not reachable from the request role. It
-- ignores the caller by design, so over RPC it would be the existence oracle the
-- caller-scope on has_consultation exists to close.
SELECT authenticate_as('user1');
SELECT throws_ok(
    $$SELECT raci_blocking_consultation_pending('raci_probe', '1')$$,
    '42501', NULL,
    'raci_blocking_consultation_pending is not callable by the request role'
);

SELECT authenticate_as('user3');

-- =====================================================
-- Finish
-- =====================================================

-- =====================================================
-- PART 2: user_process_raci does not leak to non-admins
-- =====================================================
-- The user_process_raci view must not leak the RBAC/RACI graph to non-admins.
--
-- The view (user_process_raci in 0370_raci.sql) is GRANTed to semantius_user. It is created
-- WITH security_invoker = true, so it reads user_roles / raci_assignments / processes under the
-- caller's admin-gated RLS. Without it the view would execute as its owner (the BYPASSRLS
-- migration role), and any authenticated user would read the entire user→role→raci→process
-- graph through it (docs/authorization.md I-roles).
--
-- Fixtures: user1=1001 (User role only), user3=1003 (Administrator).

RESET ROLE;
SET LOCAL search_path TO public, pgtap;

-- =====================================================
-- SETUP (admin): one RACI assignment for the Administrator role (held by user3, NOT user1).
-- =====================================================
SELECT authenticate_as('user3');

INSERT INTO processes (name, process_key) VALUES ('Leak Test Process', 'leak_test_proc');

INSERT INTO raci_assignments (process_id, role_id, raci)
VALUES (
    (SELECT id FROM processes WHERE process_key = 'leak_test_proc'),
    (SELECT id FROM roles WHERE role_name = 'Administrator'),
    'accountable'
);

-- setup valid: admin sees the seeded assignment via the view
SELECT is(
    (SELECT count(*)::int FROM user_process_raci WHERE process_key = 'leak_test_proc'),
    1,
    'setup: admin sees the seeded RACI assignment through the view'
);

-- =====================================================
-- As user1 (non-admin, holds only the User role).
-- =====================================================
SELECT authenticate_as('user1');

-- sanity: the base raci_assignments table is correctly admin-gated (user1 sees none)
SELECT is(
    (SELECT count(*)::int FROM raci_assignments),
    0,
    'sanity: user1 cannot read the admin-gated raci_assignments table directly'
);

-- the leak: user1 must NOT read the RACI graph via the definer view
SELECT is(
    (SELECT count(*)::int FROM user_process_raci WHERE process_key = 'leak_test_proc'),
    0,
    'user_process_raci view must NOT leak RACI assignments to a non-admin (needs security_invoker)'
);

-- =====================================================
-- PART 3: no process gate on an is_a or has_a entity
-- =====================================================
-- A gate holds a state column of the entity's table in place and emits per
-- row written; a derived entity's records span several tables (90249).

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix)
VALUES ('rg_parties', 'Party', 'Parties', 1, 'typeid', 'rgpty');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('rg_deals', 'Deal', 'Deals', 1, 'is_a', 'rgdeal', 'rg_parties');
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('rg_deals', 'stage', 'Stage', 'text', 30);
INSERT INTO processes (module_id, process_key, name) VALUES (1, 'fam_deal', 'Deal');

SELECT throws_ok(
    $$ INSERT INTO process_gates (process_id, entity, gate_kind, to_state, state_column)
       SELECT id, 'rg_deals', 'approval', 'won', 'stage' FROM processes WHERE process_key = 'fam_deal' $$,
    '90249', NULL,
    'a process gate on an is_a entity is refused');

-- =====================================================
-- PART 4: a request context that holds no user id
-- =====================================================
-- is_raci_actor and has_consultation take the caller's id from rbac.user_id().
-- A context that is marked initialized for the caller's subject but carries no id
-- names nobody: ensure_context_initialized always writes the id with the rest, so
-- only a session that writes the app.* settings by hand, as a direct SQL session
-- can, produces this state. rbac.user_id() refuses it like a session without a
-- user (42501, 90012), so both refuse instead of answering for nobody. Each call
-- is first made against the intact context as a control: user3 is accountable for
-- the make_offer gate and the consulted event of probe_a has been acted.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

SELECT is(
    is_raci_actor('raci_probe', 'approved', 'accountable'),
    TRUE,
    'control: is_raci_actor is TRUE for the accountable user from an intact context'
);

SELECT is(
    has_consultation('raci_probe', 'approved', (SELECT a_id::text FROM _rp)),
    TRUE,
    'control: has_consultation is TRUE for a participant from an intact context'
);

-- The context stays initialized for user3; only the cached id is blank.
SELECT set_config('app.current_user_id', '', true);

SELECT is(
    catch_error_hint($$SELECT is_raci_actor('raci_probe', 'approved', 'accountable')$$) ->> 'code',
    '90012',
    'is_raci_actor refuses a cached context that holds no user id (90012)'
);

SELECT throws_ok(
    $$SELECT has_consultation('raci_probe', 'approved', (SELECT a_id::text FROM _rp))$$,
    '42501', NULL,
    'has_consultation refuses it as well'
);

-- =====================================================
-- PART 5: the entity and the role an event names
-- =====================================================
-- raci_events.entity references entities and raci_events.target_role_id
-- references roles, both with delete mode restrict: an entity or a role that
-- events name cannot be deleted, and PostgreSQL refuses, naming the foreign
-- key. ON DELETE RESTRICT raises 23001 (restrict_violation) on PostgreSQL 18
-- but 23503 (foreign_key_violation) on PG<=17, so the message common to both,
-- with the constraint's name, is matched rather than either code (as in
-- 0550_test_foreign_keys.sql). A rename of the entity carries its events along.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id)
VALUES ('evt_ref_ent', 'Event Ref', 'Event Refs', 1);
INSERT INTO roles (role_name, description) VALUES ('Event Ref Role', 'Named by a raci event');
INSERT INTO processes (module_id, process_key, name) VALUES (1, 'evt_ref', 'Event Ref');
INSERT INTO raci_events (process_id, entity, record_id, raci, target_role_id, status)
SELECT p.id, 'evt_ref_ent', '1', 'informed', r.id, 'pending'
  FROM processes p, roles r
 WHERE p.process_key = 'evt_ref' AND r.role_name = 'Event Ref Role';

SELECT throws_like(
    $$ DELETE FROM roles WHERE role_name = 'Event Ref Role' $$,
    'update or delete on table "roles" violates %foreign key constraint "raci_events_target_role_id_fkey" on table "raci_events"',
    'a role that a raci event names cannot be deleted');

SELECT throws_like(
    $$ DELETE FROM entities WHERE table_name = 'evt_ref_ent' $$,
    'update or delete on table "entities" violates %foreign key constraint "raci_events_entity_fkey" on table "raci_events"',
    'an entity that a raci event names cannot be deleted');

UPDATE entities SET table_name = 'evt_ref_moved' WHERE table_name = 'evt_ref_ent';

SELECT is(
    (SELECT string_agg(entity, ', ') FROM raci_events
      WHERE process_id = (SELECT id FROM processes WHERE process_key = 'evt_ref')),
    'evt_ref_moved',
    'an entity rename moves the raci events that name it');

SELECT * FROM finish();
ROLLBACK;
