-- The audit log: DML and DDL audit, and the TRUNCATE path.
--
-- Each part sets up its own fixtures; a part after the first starts by
-- restoring the connection's role and the runner's search_path. Parts:
--   1. Audit log
--   2. TRUNCATE audit path
--   3. audit of is_a and has_a records
--   4. the acting user when the request context cannot be read
--   5. audit.enable_tracking called directly
--   6. a table that becomes managed after its entity asked for audit
--   7. who may read and prune the logs
BEGIN;

SELECT plan(99);

-- =====================================================
-- PART 1: Audit log
-- =====================================================
-- Tests for audit log system.
--
-- Covers:
--   1. DML audit: INSERT, UPDATE, DELETE are logged to audit_record_logs
--   2. DML audit disabled: no records logged when audit_log=FALSE
--   3. Audit toggle: changing audit_log enables/disables tracking
--   4. DDL audit: schema changes are logged to audit_ddl_logs
--   5. New entities get audit triggers automatically
--   6. audit_log field metadata exists in entities schema
--   7. user_id is captured from JWT context
--   8. record_pk is captured for easy lookup
--   9. audit tables registered in entities/fields metadata
--  10. _core tables have audit enabled
--  11. an upsert logs INSERT and UPDATE across the two trigger shapes
--  12. the request role cannot write the log it appears in

-- Authenticate as admin
SELECT authenticate_as('user3');

-- =====================================================
-- SETUP: Create a test entity for audit testing
-- =====================================================

INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column, audit_log
) VALUES (
    'audit_test_items', 'item', 'Audit Test Item', 'Audit Test Items',
    'Test entity for audit log tests',
    1, 'public:read', 'nwind:manage', 'id', 'item_name', TRUE
);

-- Add a text field
INSERT INTO fields (
    table_name, field_name, title, format, field_order, input_type, width
) VALUES (
    'audit_test_items', 'status', 'Status', 'text', 10, 'default', 'default'
);

-- =====================================================
-- TEST 0: audit_log=TRUE persists after entity creation
-- =====================================================

SELECT is(
    (SELECT audit_log FROM entities WHERE table_name = 'audit_test_items'),
    TRUE,
    'audit_log=TRUE should persist after entity creation'
);

-- =====================================================
-- TEST 1: audit_log column defaults to FALSE on entities
-- =====================================================

-- Create entity without specifying audit_log - should default to FALSE
INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column
) VALUES (
    'audit_default_test', 'item', 'Default Test', 'Default Tests',
    'Test default audit_log value',
    1, 'public:read', 'nwind:manage', 'id', 'item_name'
);

SELECT is(
    (SELECT audit_log FROM entities WHERE table_name = 'audit_default_test'),
    FALSE,
    'audit_log should default to FALSE for new entities'
);

-- =====================================================
-- TEST 2: audit triggers exist when audit_log=TRUE
-- =====================================================

SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'audit_test_items'
          AND c.relnamespace = 'public'::regnamespace
          AND t.tgname = 'audit_i_u_d'
    ),
    'audit_i_u_d trigger should exist on audit_test_items (audit_log=TRUE)'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'audit_test_items'
          AND c.relnamespace = 'public'::regnamespace
          AND t.tgname = 'audit_t'
    ),
    'audit_t trigger should exist on audit_test_items (audit_log=TRUE)'
);

-- =====================================================
-- TEST 3: No audit triggers when audit_log=FALSE (default)
-- =====================================================

SELECT ok(
    NOT EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'audit_default_test'
          AND c.relnamespace = 'public'::regnamespace
          AND t.tgname = 'audit_i_u_d'
    ),
    'audit_i_u_d trigger should NOT exist on audit_default_test (audit_log=FALSE default)'
);

-- =====================================================
-- TEST 4: INSERT is logged to audit_record_logs
-- =====================================================

-- Clear any existing audit records for our test table
DELETE FROM audit_record_logs
WHERE table_name = 'audit_test_items';

-- Insert a test record
INSERT INTO audit_test_items (item_name, status)
VALUES ('Widget Alpha', 'active');

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'),
    1,
    'INSERT should be logged to audit_record_logs'
);

-- Verify the logged record contains the new data
SELECT ok(
    (SELECT record->>'item_name' = 'Widget Alpha'
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'
     LIMIT 1),
    'Audit record should contain the inserted data'
);

-- =====================================================
-- TEST 5: record_pk is captured
-- =====================================================

SELECT ok(
    (SELECT record_pk != '' AND record_pk IS NOT NULL
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'
     LIMIT 1),
    'Audit INSERT record should have a non-empty record_pk'
);

-- =====================================================
-- TEST 6: user_id is captured from JWT context
-- =====================================================

SELECT ok(
    (SELECT user_id > 0
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'
     LIMIT 1),
    'Audit INSERT record should have a non-zero user_id from JWT'
);

-- =====================================================
-- TEST 7: UPDATE is logged to audit_record_logs
-- =====================================================

UPDATE audit_test_items SET status = 'inactive'
WHERE item_name = 'Widget Alpha';

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'UPDATE'),
    1,
    'UPDATE should be logged to audit_record_logs'
);

-- Verify old_record contains old value
SELECT ok(
    (SELECT old_record->>'status' = 'active'
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'UPDATE'
     LIMIT 1),
    'Audit UPDATE old_record should contain previous value'
);

-- Verify record contains new value
SELECT ok(
    (SELECT record->>'status' = 'inactive'
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'UPDATE'
     LIMIT 1),
    'Audit UPDATE record should contain new value'
);

-- =====================================================
-- TEST 8: DELETE is logged to audit_record_logs
-- =====================================================

DELETE FROM audit_test_items WHERE item_name = 'Widget Alpha';

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'DELETE'),
    1,
    'DELETE should be logged to audit_record_logs'
);

-- Verify old_record contains the deleted data
SELECT ok(
    (SELECT old_record->>'item_name' = 'Widget Alpha'
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'DELETE'
     LIMIT 1),
    'Audit DELETE old_record should contain deleted data'
);

-- =====================================================
-- TEST 9: Disable audit_log via toggle
-- =====================================================

-- Clear audit records
DELETE FROM audit_record_logs WHERE table_name = 'audit_test_items';

-- Disable audit logging
UPDATE entities SET audit_log = FALSE
WHERE table_name = 'audit_test_items';

SELECT is(
    (SELECT audit_log FROM entities WHERE table_name = 'audit_test_items'),
    FALSE,
    'audit_log should be FALSE after disabling'
);

-- Verify audit triggers are removed
-- Every audit trigger, not just the row-level one: an audited table carries
-- four, and naming only one turns this control green while insert and delete
-- logging carries on.
SELECT is(
    (SELECT count(*)::int FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'audit_test_items'
          AND c.relnamespace = 'public'::regnamespace
          AND starts_with(t.tgname::text, 'audit_')),
    0,
    'no audit trigger should exist after disabling audit_log'
);

SELECT ok(
    NOT EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'audit_test_items'
          AND c.relnamespace = 'public'::regnamespace
          AND t.tgname = 'audit_t'
    ),
    'audit_t trigger should NOT exist after disabling audit_log'
);

-- =====================================================
-- TEST 10: DML not logged when audit_log=FALSE
-- =====================================================

INSERT INTO audit_test_items (item_name, status)
VALUES ('Widget Beta', 'active');

UPDATE audit_test_items SET status = 'inactive'
WHERE item_name = 'Widget Beta';

DELETE FROM audit_test_items WHERE item_name = 'Widget Beta';

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'audit_test_items'),
    0,
    'No DML operations should be logged when audit_log=FALSE'
);

-- =====================================================
-- TEST 11: Re-enable audit_log via toggle
-- =====================================================

UPDATE entities SET audit_log = TRUE
WHERE table_name = 'audit_test_items';

SELECT is(
    (SELECT audit_log FROM entities WHERE table_name = 'audit_test_items'),
    TRUE,
    'audit_log should be TRUE after re-enabling'
);

-- Verify audit triggers are back
SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'audit_test_items'
          AND c.relnamespace = 'public'::regnamespace
          AND t.tgname = 'audit_i_u_d'
    ),
    'audit_i_u_d trigger should exist after re-enabling audit_log'
);

-- =====================================================
-- TEST 12: DML logged again after re-enabling
-- =====================================================

-- Clear audit records
DELETE FROM audit_record_logs WHERE table_name = 'audit_test_items';

INSERT INTO audit_test_items (item_name, status)
VALUES ('Widget Gamma', 'active');

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'),
    1,
    'INSERT should be logged after re-enabling audit_log'
);

-- =====================================================
-- TEST 13: DDL audit - schema changes are logged
-- =====================================================

-- The DDL event trigger logs all DDL commands.
-- Creating and altering tables (via entity system) generates DDL.
-- Verify that audit_ddl_logs has records from our entity creation.

SELECT ok(
    (SELECT count(*) FROM audit_ddl_logs WHERE command_tag = 'CREATE TABLE') > 0,
    'DDL audit should have logged CREATE TABLE events'
);

SELECT ok(
    (SELECT count(*) FROM audit_ddl_logs WHERE command_tag = 'CREATE INDEX') > 0,
    'DDL audit should have logged CREATE INDEX events'
);

SELECT ok(
    (SELECT count(*) FROM audit_ddl_logs WHERE command_tag = 'CREATE TRIGGER') > 0,
    'DDL audit should have logged CREATE TRIGGER events'
);

-- =====================================================
-- TEST 14: audit_log field metadata exists in entities schema
-- =====================================================

SELECT ok(
    EXISTS (
        SELECT 1 FROM fields
        WHERE table_name = 'entities'
          AND field_name = 'audit_log'
    ),
    'audit_log field metadata should exist in fields table for entities'
);

SELECT is(
    (SELECT format FROM fields
     WHERE table_name = 'entities' AND field_name = 'audit_log'),
    'boolean',
    'audit_log field should have format=boolean'
);

SELECT is(
    (SELECT default_value FROM fields
     WHERE table_name = 'entities' AND field_name = 'audit_log'),
    'false',
    'audit_log field should have default_value=false'
);

-- =====================================================
-- TEST 15: Audit record has correct metadata
-- =====================================================

SELECT ok(
    (SELECT record_id IS NOT NULL
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'
     LIMIT 1),
    'Audit INSERT record should have a non-null record_id'
);

SELECT ok(
    (SELECT ts IS NOT NULL
     FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'
     LIMIT 1),
    'Audit record should have a non-null timestamp'
);

-- =====================================================
-- TEST 16: audit tables are in public schema (no separate audit namespace)
-- =====================================================

SELECT ok(
    EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public'
          AND table_name = 'audit_record_logs'
    ),
    'audit_record_logs should be in public schema'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public'
          AND table_name = 'audit_ddl_logs'
    ),
    'audit_ddl_logs should be in public schema'
);

-- =====================================================
-- TEST 17: audit tables are registered in entities metadata
-- =====================================================

SELECT ok(
    EXISTS (
        SELECT 1 FROM entities
        WHERE table_name = 'audit_record_logs'
    ),
    'audit_record_logs should be registered in entities'
);

SELECT ok(
    EXISTS (
        SELECT 1 FROM entities
        WHERE table_name = 'audit_ddl_logs'
    ),
    'audit_ddl_logs should be registered in entities'
);

-- =====================================================
-- TEST 18: audit tables have field metadata
-- =====================================================

SELECT ok(
    (SELECT count(*) FROM fields
     WHERE table_name = 'audit_record_logs') > 0,
    'audit_record_logs should have field metadata in fields table'
);

SELECT ok(
    (SELECT count(*) FROM fields
     WHERE table_name = 'audit_ddl_logs') > 0,
    'audit_ddl_logs should have field metadata in fields table'
);

-- =====================================================
-- TEST 19: _core tables have audit_log enabled
-- =====================================================

SELECT is(
    (SELECT count(*)::integer FROM entities
     WHERE table_name IN ('entities', 'fields', 'users', 'modules', 'roles', 'permissions',
                           'user_roles', 'role_permissions', 'user_permissions', 'permission_hierarchy')
       AND audit_log = TRUE),
    10,
    'All 10 _core tables should have audit_log=TRUE'
);

-- Verify audit triggers exist on _core tables
SELECT is(
    (SELECT array_agg(t.tgname::text ORDER BY t.tgname) FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'users'
          AND c.relnamespace = 'public'::regnamespace
          AND starts_with(t.tgname::text, 'audit_')),
    ARRAY['audit_d', 'audit_i', 'audit_i_u_d', 'audit_t'],
    'users (_core) table should have the full set of audit triggers'
);

-- An upsert splits across the two shapes: the update half is logged row by row
-- as it executes, the insert half once at end of statement. Both must land, and
-- with the right op.
INSERT INTO users (external_id, email, display_name)
VALUES ('audit-upsert-probe', 'upsert@probe.test', 'Upsert Probe')
ON CONFLICT (external_id) WHERE external_id IS NOT NULL AND external_id <> '' DO UPDATE SET display_name = EXCLUDED.display_name;

INSERT INTO users (external_id, email, display_name)
VALUES ('audit-upsert-probe', 'upsert@probe.test', 'Upsert Probe Two')
ON CONFLICT (external_id) WHERE external_id IS NOT NULL AND external_id <> '' DO UPDATE SET display_name = EXCLUDED.display_name;

SELECT is(
    (SELECT array_agg(op::text ORDER BY op::text) FROM audit_record_logs
     WHERE table_name = 'users'
       AND COALESCE(record ->> 'external_id', old_record ->> 'external_id') = 'audit-upsert-probe'),
    ARRAY['INSERT', 'UPDATE'],
    'an upsert logs one INSERT and one UPDATE across the two trigger shapes'
);

-- =====================================================
-- TEST 19b: last_seen is presence, not evidence - a heartbeat writes no
-- audit row, an attempt to move updated_at directly writes none either, and
-- neither does a genuine no-op; a real change still logs exactly one row
-- with updated_at bumped. All four run against user1's own row: CURRENT_TIMESTAMP
-- is transaction start, so proving a bump by value needs an OLD reading from
-- outside this transaction - user1's row was last touched by the seed
-- migration, a separate, already-committed transaction, so any real change
-- made here reads later than it regardless of how many statements this
-- transaction has already run.
-- =====================================================

DELETE FROM audit_record_logs
WHERE table_name = 'users'
  AND COALESCE(record ->> 'external_id', old_record ->> 'external_id') = 'user1';

UPDATE users SET last_seen = CURRENT_TIMESTAMP WHERE external_id = 'user1';

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'users'
       AND COALESCE(record ->> 'external_id', old_record ->> 'external_id') = 'user1'),
    0,
    'a last_seen-only UPDATE on users writes no audit row'
);

UPDATE users SET updated_at = CURRENT_TIMESTAMP WHERE external_id = 'user1';

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'users'
       AND COALESCE(record ->> 'external_id', old_record ->> 'external_id') = 'user1'),
    0,
    'an UPDATE naming only updated_at writes no audit row (the column resets itself)'
);

UPDATE users SET email = email WHERE external_id = 'user1';

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'users'
       AND COALESCE(record ->> 'external_id', old_record ->> 'external_id') = 'user1'),
    0,
    'a genuine no-op UPDATE (SET email = email) writes no audit row'
);

UPDATE users SET email = 'audit-real-change@test.com' WHERE external_id = 'user1';

SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'users'
       AND COALESCE(record ->> 'external_id', old_record ->> 'external_id') = 'user1'),
    1,
    'a real change still writes exactly one audit row'
);

SELECT ok(
    (SELECT (record ->> 'updated_at')::timestamptz > (old_record ->> 'updated_at')::timestamptz
     FROM audit_record_logs
     WHERE table_name = 'users'
       AND COALESCE(record ->> 'external_id', old_record ->> 'external_id') = 'user1'),
    'a real change still bumps updated_at'
);

SELECT is(
    (SELECT t.tgnargs::integer FROM pg_trigger t
     JOIN pg_class c ON t.tgrelid = c.oid
     WHERE c.relname = 'users' AND c.relnamespace = 'public'::regnamespace
       AND t.tgname = 'audit_i_u_d'),
    1,
    'audit_i_u_d on users carries exactly one ignored-column argument (last_seen)'
);

-- pgTAP cannot count calls; this proves the early exit is reachable before
-- any helper runs, which is what makes a skipped row free rather than merely
-- unlogged. pgdocker/measure_hot_path.ts counts the calls for real.
SELECT ok(strpos(p.prosrc, 'RETURN NEW') > 0
      AND strpos(p.prosrc, 'RETURN NEW') < strpos(p.prosrc, 'audit.primary_key_columns('),
    'insert_update_delete_trigger: the skip returns before any helper is called')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'audit' AND p.proname = 'insert_update_delete_trigger';

-- =====================================================
-- TEST 20: DDL audit logs use user_id (not session user name)
-- =====================================================

SELECT ok(
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = 'audit_ddl_logs'
          AND column_name = 'user_id'
    ),
    'audit_ddl_logs should have user_id column (not user_name)'
);

-- =====================================================
-- TEST 21: the log is append-only from outside, prunable by an admin
-- =====================================================
-- The five SECURITY DEFINER trigger functions are the only writers. A log its
-- own subject can append to proves nothing: a request role with INSERT can write
-- a row carrying any user_id and any command_tag it likes, and the row is
-- indistinguishable from one a trigger wrote. Deleting stays with the
-- administrator - that is how an operator prunes the log, and TEST 4 and TEST 12
-- above rely on it.

SELECT authenticate_as('user1');

-- A row that would be accepted on its merits: every NOT NULL column is present
-- and all four CHECK constraints hold, so 42501 is the privilege check refusing
-- it and not a malformed statement passing for a defense.
SELECT throws_ok(
    $$INSERT INTO audit_record_logs
          (record_id, record_pk, op, user_id, table_oid, table_schema, table_name, record)
      VALUES ('00000000-0000-0000-0000-000000000001', '1003', 'INSERT', 1003,
              'public.users'::regclass, 'public', 'users', '{"id": 1003}'::jsonb)$$,
    '42501',
    NULL,
    'a plain user cannot forge a record-audit row'
);

SELECT throws_ok(
    $$INSERT INTO audit_ddl_logs (command_tag, object_identity, query_text, user_id)
      VALUES ('DROP TABLE', 'public.users', 'nothing to see here', 1003)$$,
    '42501',
    NULL,
    'a plain user cannot forge a DDL-audit row'
);

-- The definer triggers are unaffected: this INSERT into an audited table still
-- produces its audit row, written by audit.insert_update_delete_trigger().
SELECT authenticate_as('user2');
INSERT INTO audit_test_items (item_name, status) VALUES ('Widget Delta', 'active');

SELECT authenticate_as('user3');
SELECT is(
    (SELECT count(*)::integer FROM audit_record_logs
     WHERE table_name = 'audit_test_items' AND op = 'INSERT'
       AND record->>'item_name' = 'Widget Delta'),
    1,
    'the definer trigger still writes the audit row for a normal insert'
);

SELECT lives_ok(
    $$DELETE FROM audit_record_logs WHERE table_name = 'audit_test_items'$$,
    'an administrator can still prune the record-audit log'
);

-- =====================================================
-- CLEANUP
-- =====================================================

DELETE FROM entities WHERE table_name = 'audit_test_items';
DELETE FROM entities WHERE table_name = 'audit_default_test';

-- =====================================================
-- PART 2: TRUNCATE audit path
-- =====================================================
-- audit.truncate_trigger() (0200_audit_log.sql) was never executed by the
-- suite: part 1 covers INSERT/UPDATE/DELETE and DDL audit only. TRUNCATE needs
-- the TRUNCATE privilege, which semantius_user does not have on entity tables,
-- so the statement itself runs as the owner (RESET ROLE); the entity and its
-- rows are created as admin (user3) exactly like part 1 does.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;

SELECT authenticate_as('user3');

INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column, audit_log
) VALUES (
    'audit_trunc_items', 'item', 'Audit Truncate Item', 'Audit Truncate Items',
    'Test entity for the TRUNCATE audit path',
    1, 'public:read', 'admin', 'id', 'item_name', TRUE
);

INSERT INTO fields (table_name, field_name, title, format, field_order, input_type, width)
VALUES ('audit_trunc_items', 'status', 'Status', 'text', 10, 'default', 'default');

INSERT INTO audit_trunc_items (item_name, status) VALUES ('a', 'x'), ('b', 'y');

SELECT is(
    (SELECT count(*)::int FROM audit_record_logs WHERE table_name = 'audit_trunc_items' AND op = 'INSERT'),
    2, 'fixture: the two inserts are audited');

SELECT throws_ok($$TRUNCATE audit_trunc_items$$, '42501', NULL,
    'the request role cannot TRUNCATE an entity table');

RESET ROLE;
TRUNCATE audit_trunc_items;

SELECT is((SELECT count(*)::int FROM audit_trunc_items), 0, 'fixture: the table is empty after TRUNCATE');
SELECT is(
    (SELECT count(*)::int FROM audit_record_logs WHERE table_name = 'audit_trunc_items' AND op = 'TRUNCATE'),
    1, 'TRUNCATE writes exactly one statement-level audit row');
SELECT is(
    (SELECT record_id IS NULL AND old_record_id IS NULL AND record IS NULL AND old_record IS NULL AND record_pk = ''
       FROM audit_record_logs WHERE table_name = 'audit_trunc_items' AND op = 'TRUNCATE'),
    true, 'the TRUNCATE audit row carries no record payload');
SELECT is(
    (SELECT table_schema::text || '.' || table_name::text
       FROM audit_record_logs WHERE table_name = 'audit_trunc_items' AND op = 'TRUNCATE'),
    'public.audit_trunc_items', 'the TRUNCATE audit row names the truncated table');

-- =====================================================
-- PART 3: audit of is_a and has_a records
-- =====================================================
-- Audit is per physical table: a derived entity's audit_log flag audits its
-- own <entity>_ext, and the part in its base's table is logged when the base
-- is audited.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, audit_log)
VALUES ('au_parties', 'Party', 'Parties', 1, 'typeid', 'aupty', TRUE);
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity, audit_log)
VALUES ('au_orgs', 'Org', 'Orgs', 1, 'is_a', 'auorg', 'au_parties', TRUE);
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('au_orgs', 'vat', 'VAT', 'text', 30);

INSERT INTO au_orgs (label, vat) VALUES ('o1', 'X1');

SELECT is(
    (SELECT string_agg(table_name || ':' || op, ', ' ORDER BY table_name)
       FROM audit_record_logs WHERE table_name IN ('au_parties', 'au_orgs', 'au_orgs_ext')),
    'au_orgs_ext:INSERT, au_parties:INSERT',
    'family audit: each part of a record is logged by the table that stores it');

SELECT ok(
    EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.au_orgs_ext'::regclass AND tgname = 'audit_i')
    AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.au_orgs'::regclass AND tgname LIKE 'audit\_%'),
    'family audit: the audit triggers sit on <entity>_ext, not on the view');

-- A field change on a family entity rebuilds the family's views, write
-- routines and triggers. The rebuild follows from the change and stays out of
-- audit_ddl_logs: the field insert logs the same DDL as one on a plain entity,
-- on the family entity's own table.
INSERT INTO entities (table_name, singular_label, plural_label, module_id)
VALUES ('au_plain', 'Plain', 'Plains', 1);
CREATE TEMP TABLE au_ddl_marks (step TEXT, max_id BIGINT);
INSERT INTO au_ddl_marks SELECT 'start', coalesce(max(id), 0) FROM audit_ddl_logs;
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('au_plain', 'note', 'Note', 'text', 40);
INSERT INTO au_ddl_marks SELECT 'plain', coalesce(max(id), 0) FROM audit_ddl_logs;
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('au_orgs', 'note', 'Note', 'text', 40);

SELECT is(
    (SELECT string_agg(command_tag || ' ' || replace(object_identity, 'au_orgs_ext', '<t>'), ', ' ORDER BY id)
       FROM audit_ddl_logs WHERE id > (SELECT max_id FROM au_ddl_marks WHERE step = 'plain')),
    (SELECT string_agg(command_tag || ' ' || replace(object_identity, 'au_plain', '<t>'), ', ' ORDER BY id)
       FROM audit_ddl_logs
      WHERE id > (SELECT max_id FROM au_ddl_marks WHERE step = 'start')
        AND id <= (SELECT max_id FROM au_ddl_marks WHERE step = 'plain')),
    'family audit: a field insert logs its own DDL only, not the rebuild of the family''s views and routines');

RESET ROLE;
SELECT ok(
    NOT EXISTS (SELECT 1 FROM audit.generated_ddl)
    AND EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'public.au_orgs'::regclass AND attname = 'note'),
    'family audit: the rebuild ran, and its marker is gone once it is done, so later DDL is logged again');

SELECT authenticate_as('user3');
SELECT throws_ok($$ INSERT INTO audit.generated_ddl DEFAULT VALUES $$,
    '42501', NULL,
    'family audit: the request role cannot mark DDL as generated, so it cannot keep its own out of the log');

-- =====================================================
-- PART 4: the acting user when the request context cannot be read
-- =====================================================
-- audit.current_user_id() derives the user through rbac. When that fails (here
-- because the cached user id is not a number) the audit trigger that asked must
-- not abort the write it records: the user id falls back to 0, the value a
-- session without a user (a migration, a seed) gets.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column, audit_log
) VALUES (
    'audit_ctx_items', 'item', 'Audit Context Item', 'Audit Context Items',
    'Test entity for the unreadable-context audit path',
    1, 'public:read', 'admin', 'id', 'label', TRUE
);

-- Warms the context: from here rbac.user_id() reads the cached value back.
SELECT is(rbac.user_id(), (SELECT id FROM users WHERE external_id = 'user3'),
    'fixture: the request context is initialized for user3');

RESET ROLE;
SELECT set_config('app.current_user_id', 'not-a-number', true);

SELECT is(catch_error($$SELECT rbac.user_id()$$) ->> 'code', '22P02',
    'fixture: with an unreadable cached user id rbac.user_id() raises');

SELECT is(audit.current_user_id(), 0::bigint,
    'audit.current_user_id: falls back to 0 when the user id cannot be derived');

SELECT lives_ok($$INSERT INTO audit_ctx_items (label) VALUES ('c1')$$,
    'an audited write succeeds although the acting user cannot be derived');

SELECT is(
    (SELECT user_id FROM audit_record_logs WHERE table_name = 'audit_ctx_items' AND op = 'INSERT'),
    0::bigint,
    'and its audit row carries user_id 0');

-- authenticate_as discards the cached context, the unreadable value included, so
-- the parts below start from a context that is derived afresh.
SELECT authenticate_as('user3');

-- =====================================================
-- PART 5: audit.enable_tracking called directly
-- =====================================================
-- manage_audit_log is the usual caller. These cases call the function itself:
-- a table it must refuse, and a table that already carries a wider audit_i_u_d.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;

-- An audit row is keyed by the row it describes, so a table without a primary
-- key cannot be audited.
CREATE TABLE public.audit_nopk (a INT, b TEXT);

SELECT throws_ok(
    $$SELECT audit.enable_tracking('public.audit_nopk'::regclass)$$,
    '90601',
    'Table ${table} cannot be audited because it has no primary key',
    'enable_tracking refuses a table without a primary key');

SELECT is(
    catch_error_hint($$SELECT audit.enable_tracking('public.audit_nopk'::regclass)$$) ->> 'table',
    'public.audit_nopk',
    'and the error names the table, schema-qualified');

SELECT is(
    (SELECT count(*)::int FROM pg_trigger
      WHERE tgrelid = 'public.audit_nopk'::regclass AND starts_with(tgname::text, 'audit_')),
    0,
    'and it leaves no audit trigger behind');

-- A table can carry an audit_i_u_d that fires on INSERT as well as UPDATE (built
-- directly in SQL, or restored from a dump taken with a wider trigger). Next to audit_i
-- it would log every insert twice, so enable_tracking narrows it to UPDATE.
SELECT authenticate_as('user3');
INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column
) VALUES (
    'audit_wide_items', 'item', 'Audit Wide Item', 'Audit Wide Items',
    'Test entity that starts with a wide audit_i_u_d',
    1, 'public:read', 'admin', 'id', 'label'
);

RESET ROLE;
SELECT lives_ok(
    $$CREATE TRIGGER audit_i_u_d AFTER INSERT OR UPDATE ON public.audit_wide_items
      FOR EACH ROW EXECUTE FUNCTION audit.insert_update_delete_trigger()$$,
    'fixture: audit_i_u_d fires on INSERT and UPDATE');

SELECT ok(
    (SELECT (tgtype & 4) <> 0 FROM pg_trigger
      WHERE tgrelid = 'public.audit_wide_items'::regclass AND tgname = 'audit_i_u_d'),
    'fixture: the wide audit_i_u_d includes the INSERT event');

SELECT lives_ok($$SELECT audit.enable_tracking('public.audit_wide_items'::regclass)$$,
    'enable_tracking accepts a table that already carries a wide audit_i_u_d');

SELECT ok(
    (SELECT (tgtype & 1) <> 0 AND (tgtype & 16) <> 0 AND (tgtype & 12) = 0 FROM pg_trigger
      WHERE tgrelid = 'public.audit_wide_items'::regclass AND tgname = 'audit_i_u_d'),
    'audit_i_u_d is rebuilt as a row trigger for UPDATE only');

SELECT is(
    (SELECT array_agg(tgname::text ORDER BY tgname) FROM pg_trigger
      WHERE tgrelid = 'public.audit_wide_items'::regclass AND starts_with(tgname::text, 'audit_')),
    ARRAY['audit_d', 'audit_i', 'audit_i_u_d', 'audit_t'],
    'and the table carries the full set of audit triggers');

SELECT lives_ok(
    $$INSERT INTO audit_wide_items (label) VALUES ('w1');
      UPDATE audit_wide_items SET label = 'w2' WHERE label = 'w1';
      DELETE FROM audit_wide_items WHERE label = 'w2'$$,
    'writes to the rebuilt table succeed');

SELECT is(
    (SELECT array_agg(op::text ORDER BY op::text) FROM audit_record_logs
      WHERE table_name = 'audit_wide_items'),
    ARRAY['DELETE', 'INSERT', 'UPDATE'],
    'an insert, an update and a delete log one row each, none twice');

-- =====================================================
-- PART 6: a table that becomes managed after its entity asked for audit
-- =====================================================
-- An unmanaged entity has no table, so audit_log = TRUE cannot install anything
-- yet. The triggers go on when the physical table appears, that is when managed
-- turns TRUE; audit_log itself does not change in that update.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column, managed, audit_log
) VALUES
    ('audit_flip_items', 'item', 'Audit Flip Item', 'Audit Flip Items',
     'Unmanaged entity that asks for audit', 1, 'public:read', 'admin', 'id', 'label', FALSE, TRUE),
    ('audit_flip_plain', 'item', 'Audit Flip Plain', 'Audit Flip Plains',
     'Unmanaged entity that does not ask for audit', 1, 'public:read', 'admin', 'id', 'label', FALSE, FALSE);

SELECT is(to_regclass('public.audit_flip_items')::text, NULL,
    'fixture: an unmanaged entity has no table');

SELECT lives_ok(
    $$UPDATE entities SET managed = TRUE WHERE table_name IN ('audit_flip_items', 'audit_flip_plain')$$,
    'making the entities managed succeeds');

SELECT is(
    (SELECT array_agg(tgname::text ORDER BY tgname) FROM pg_trigger
      WHERE tgrelid = 'public.audit_flip_items'::regclass AND starts_with(tgname::text, 'audit_')),
    ARRAY['audit_d', 'audit_i', 'audit_i_u_d', 'audit_t'],
    'the table created by the flip carries the full set of audit triggers when audit_log is TRUE');

SELECT is(
    (SELECT count(*)::int FROM pg_trigger
      WHERE tgrelid = 'public.audit_flip_plain'::regclass AND starts_with(tgname::text, 'audit_')),
    0,
    'and none when audit_log is FALSE');

SELECT lives_ok($$INSERT INTO audit_flip_items (label) VALUES ('f1')$$,
    'a write to the newly managed table succeeds');

SELECT is(
    (SELECT count(*)::int FROM audit_record_logs
      WHERE table_name = 'audit_flip_items' AND op = 'INSERT'),
    1,
    'and is audited');

-- =====================================================
-- PART 7: who may read and prune the logs
-- =====================================================
-- audit_record_logs and audit_ddl_logs are readable and deletable only by a
-- holder of admin (their row security policies). Everyone else sees an empty
-- log and deletes nothing, without an error. Part 1 covers the administrator's
-- prune; this part covers the callers the policies exclude, and reads the log
-- back as the owner to show their attempts removed nothing.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column, audit_log
) VALUES (
    'audit_rls_items', 'item', 'Audit Row Security Item', 'Audit Row Security Items',
    'Test entity that leaves a row in each log', 1, 'public:read', 'admin', 'id', 'label', TRUE
);
INSERT INTO audit_rls_items (label) VALUES ('seen only by an administrator');

RESET ROLE;
-- A data-modifying CTE cannot sit inside a sub-select, so the number of rows a
-- DELETE removed comes from a helper that runs the statement as the caller.
CREATE FUNCTION pg_temp.deleted_rows(p_sql TEXT) RETURNS INT LANGUAGE plpgsql AS $$
DECLARE
    v_rows INT;
BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RETURN v_rows;
END;
$$;

-- The owner's view, kept for the comparison after the excluded callers have
-- tried to delete: one record row, and as many DDL rows as creating the entity
-- logged.
SELECT set_config('audit_test.ddl_rows',
    (SELECT count(*)::text FROM audit_ddl_logs WHERE object_identity LIKE 'public.audit\_rls\_items%'),
    true);

SELECT is(
    (SELECT count(*)::int FROM audit_record_logs WHERE table_name = 'audit_rls_items'),
    1,
    'fixture: the owner sees the record-audit row');
SELECT ok(
    current_setting('audit_test.ddl_rows')::int > 0,
    'fixture: the owner sees the DDL-audit rows of the entity');

-- user1 has no role that grants admin; user2 is a Northwind Sales member and
-- holds none either.
SELECT authenticate_as('user1');
SELECT is((SELECT count(*)::int FROM audit_record_logs), 0,
    'user1 reads no record-audit row');
SELECT is((SELECT count(*)::int FROM audit_ddl_logs), 0,
    'user1 reads no DDL-audit row');
SELECT is(
    pg_temp.deleted_rows($$DELETE FROM audit_record_logs WHERE table_name = 'audit_rls_items'$$),
    0,
    'user1 deletes no record-audit row');
SELECT is(
    pg_temp.deleted_rows($$DELETE FROM audit_ddl_logs WHERE object_identity LIKE 'public.audit\_rls\_items%'$$),
    0,
    'user1 deletes no DDL-audit row');

SELECT authenticate_as('user2');
SELECT is((SELECT count(*)::int FROM audit_record_logs), 0,
    'user2 reads no record-audit row');
SELECT is((SELECT count(*)::int FROM audit_ddl_logs), 0,
    'user2 reads no DDL-audit row');
SELECT is(
    pg_temp.deleted_rows($$DELETE FROM audit_record_logs WHERE table_name = 'audit_rls_items'$$),
    0,
    'user2 deletes no record-audit row');
SELECT is(
    pg_temp.deleted_rows($$DELETE FROM audit_ddl_logs WHERE object_identity LIKE 'public.audit\_rls\_items%'$$),
    0,
    'user2 deletes no DDL-audit row');

RESET ROLE;
SELECT is(
    (SELECT count(*)::int FROM audit_record_logs WHERE table_name = 'audit_rls_items'),
    1,
    'the owner still finds the record-audit row after the excluded callers tried to delete it');
SELECT is(
    (SELECT count(*)::text FROM audit_ddl_logs WHERE object_identity LIKE 'public.audit\_rls\_items%'),
    current_setting('audit_test.ddl_rows'),
    'and every DDL-audit row');

-- user3 holds admin: the same statements read and delete.
SELECT authenticate_as('user3');
SELECT is(
    (SELECT count(*)::int FROM audit_record_logs WHERE table_name = 'audit_rls_items'),
    1,
    'user3 reads the record-audit row');
SELECT is(
    (SELECT count(*)::text FROM audit_ddl_logs WHERE object_identity LIKE 'public.audit\_rls\_items%'),
    current_setting('audit_test.ddl_rows'),
    'and the DDL-audit rows');
SELECT is(
    pg_temp.deleted_rows($$DELETE FROM audit_record_logs WHERE table_name = 'audit_rls_items'$$),
    1,
    'user3 deletes the record-audit row');
SELECT is(
    pg_temp.deleted_rows($$DELETE FROM audit_ddl_logs WHERE object_identity LIKE 'public.audit\_rls\_items%'$$)::text,
    current_setting('audit_test.ddl_rows'),
    'and the DDL-audit rows');

RESET ROLE;
SELECT is(
    (SELECT count(*)::int FROM audit_record_logs WHERE table_name = 'audit_rls_items')
    + (SELECT count(*)::int FROM audit_ddl_logs WHERE object_identity LIKE 'public.audit\_rls\_items%'),
    0,
    'the owner confirms they are gone');

SELECT * FROM finish();
ROLLBACK;
