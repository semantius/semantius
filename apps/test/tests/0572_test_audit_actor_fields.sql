-- The audit fields every entity has: updated_at, updated_by, created_at and
-- created_by. created_by and updated_by are references to users that the
-- database records (common.stamp_audit_columns, 0010_core.sql): the caller on
-- INSERT, the caller in updated_by on an UPDATE that changes something, and
-- created_at and created_by kept on UPDATE. A value a client sends is replaced;
-- a BYPASSRLS role keeps its own. A user who wrote a record that still exists
-- cannot be deleted (ON DELETE RESTRICT), except through an entity whose
-- records go with their user (dd_sync_audit_fks, 0160_dd_functions.sql).
--
-- Parts:
--   1. the catalog: field rows, columns and their order, keys, indexes, triggers
--   2. a plain entity: what a request role's writes record
--   3. a BYPASSRLS session keeps the values it sends
--   4. an is_a entity: its view and its write routine
--   5. deleting a user
--   6. the first sign-in and the core tables
--   7. the managed flip of a table created directly in SQL
--   8. no computed field targets an audit field
--
-- Fixtures: user1 (1001), user2 (1002), user3 (1003, Administrator); entities
-- and users with the 'aa' prefix, all rolled back.
BEGIN;

SELECT plan(30);

-- The tables that keep their own record of who wrote a row, or none: the grant
-- junctions name the user in assigned_by or granted_by (rbac.record_actor).
CREATE TEMP TABLE aa_excluded (table_name TEXT PRIMARY KEY);
INSERT INTO aa_excluded VALUES ('user_roles'), ('role_permissions'), ('user_permissions'),
    ('permission_hierarchy'), ('entity_attachables');

-- =====================================================
-- PART 1: the catalog
-- =====================================================

SELECT is(
    (SELECT string_agg(e.table_name, ', ' ORDER BY e.table_name)
       FROM entities e
      WHERE e.managed
        AND e.table_name NOT IN (SELECT table_name FROM aa_excluded)
        AND (SELECT count(*) FROM fields f
              WHERE f.table_name = e.table_name
                AND f.ctype = 'audit'
                AND f.input_type = 'disabled'
                AND (f.field_name, f.field_order, f.format,
                     coalesce(f.reference_table, ''), coalesce(f.reference_delete_mode, '')) IN (
                        ('updated_at', 999990, 'date-time', '', ''),
                        ('updated_by', 999994, 'reference', 'users', 'restrict'),
                        ('created_at', 999996, 'date-time', '', ''),
                        ('created_by', 999998, 'reference', 'users', 'restrict'))) <> 4),
    NULL,
    'every managed entity has the four audit fields, in their order, references to users with delete mode restrict');

SELECT is(
    (SELECT count(*)::int FROM fields
      WHERE table_name IN (SELECT table_name FROM aa_excluded)
        AND field_name IN ('created_by', 'updated_by')),
    0,
    'the grant junctions, permission_hierarchy and entity_attachables have no created_by or updated_by');

-- Each relation has its keys, indexes and stamping trigger. An entity with a
-- cascading reference to users (user_bookmarks) keeps the columns without keys.
SELECT is(
    (SELECT string_agg(e.table_name || '.' || c.col, ', ' ORDER BY e.table_name, c.col)
       FROM entities e
      CROSS JOIN (VALUES ('created_by'), ('updated_by')) AS c(col)
      WHERE e.managed
        AND e.table_name NOT IN (SELECT table_name FROM aa_excluded)
        AND NOT EXISTS (SELECT 1 FROM fields x
                         WHERE x.table_name = e.table_name AND x.reference_table = 'users'
                           AND x.reference_delete_mode = 'cascade')
        AND NOT EXISTS (
            SELECT 1 FROM pg_constraint k
             WHERE k.conrelid = to_regclass('public.' || common.dd_relation(e.table_name, e.id_type))
               AND k.contype = 'f'
               AND k.conname = common.dd_relation(e.table_name, e.id_type) || '_' || c.col || '_fkey'
               AND k.confrelid = 'public.users'::regclass
               AND k.confdeltype = 'r'
               AND k.confupdtype = 'c'
               AND NOT k.condeferrable)),
    NULL,
    'every audit reference has its foreign key to users, ON DELETE RESTRICT ON UPDATE CASCADE');

SELECT is(
    (SELECT string_agg(e.table_name, ', ' ORDER BY e.table_name)
       FROM entities e
      WHERE e.managed
        AND e.table_name NOT IN (SELECT table_name FROM aa_excluded)
        AND (NOT EXISTS (SELECT 1 FROM pg_indexes i
                          WHERE i.schemaname = 'public'
                            AND i.indexname = 'idx_' || common.dd_relation(e.table_name, e.id_type) || '_created_by')
          OR NOT EXISTS (SELECT 1 FROM pg_indexes i
                          WHERE i.schemaname = 'public'
                            AND i.indexname = 'idx_' || common.dd_relation(e.table_name, e.id_type) || '_updated_by')
          OR NOT EXISTS (SELECT 1 FROM pg_trigger t
                          WHERE t.tgrelid = to_regclass('public.' || common.dd_relation(e.table_name, e.id_type))
                            AND t.tgname = 'a_stamp_audit'))),
    NULL,
    'every relation of a managed entity has the indexes of created_by and updated_by and the trigger a_stamp_audit');

SELECT is(
    (SELECT count(*)::int FROM pg_constraint
      WHERE conrelid = 'public.user_bookmarks'::regclass
        AND conname IN ('user_bookmarks_created_by_fkey', 'user_bookmarks_updated_by_fkey'))
    + (SELECT count(*)::int FROM pg_attribute
        WHERE attrelid = 'public.user_bookmarks'::regclass AND attname IN ('created_by', 'updated_by')),
    2,
    'user_bookmarks, whose records go with their user, keeps created_by and updated_by without foreign keys');

-- The core tables end in the four audit columns, as their field order says.
-- The columns without a fields row come after them: search_vector, and the
-- write column <field>_set of a multi-reference (entities.attachables,
-- roles.permission_names), which the data dictionary adds to the table.
SELECT is(
    (SELECT string_agg(t.rel, ', ' ORDER BY t.rel)
       FROM unnest(ARRAY['modules', 'permissions', 'roles', 'users', 'entities', 'fields']) AS t(rel)
      WHERE (SELECT string_agg(x.attname, ',' ORDER BY x.attnum)
               FROM (SELECT a.attname, a.attnum FROM pg_attribute a
                      WHERE a.attrelid = ('public.' || t.rel)::regclass
                        AND a.attnum > 0 AND NOT a.attisdropped AND a.attname <> 'search_vector'
                        AND a.attname::text <> ALL (common.dd_multi_reference_write_columns(t.rel))
                      ORDER BY a.attnum DESC LIMIT 4) x)
            IS DISTINCT FROM 'updated_at,updated_by,created_at,created_by'),
    NULL,
    'the core tables end in updated_at, updated_by, created_at, created_by');

SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular, singular_label, plural_label, module_id,
    view_permission, edit_permission, audit_log)
VALUES ('aa_items', 'aa_item', 'Item', 'Items', 1, 'public:read', 'public:write', TRUE);

-- A rule that reads created_by on insert sees the value the database records.
INSERT INTO entities (table_name, singular, singular_label, plural_label, module_id,
    view_permission, edit_permission, validation_rules)
VALUES ('aa_ruled', 'aa_ruled', 'Ruled', 'Ruleds', 1, 'public:read', 'public:write',
    '[{"code": "99572", "message": "the rule saw a created_by other than the caller",
       "jsonlogic": {"or": [{"!=": [{"var": "$mode"}, "insert"]}, {"==": [{"var": "created_by"}, {"var": "$user_id"}]}]}}]');

SELECT is(
    (SELECT string_agg(attname, ', ' ORDER BY attnum) FROM pg_attribute
      WHERE attrelid = 'public.aa_items'::regclass AND attnum > 0 AND NOT attisdropped),
    'id, label, updated_at, updated_by, created_at, created_by, search_vector',
    'a new entity has the key, the label, then the four audit columns in their field order');

SELECT throws_ok(
    $$DELETE FROM fields WHERE table_name = 'aa_items' AND field_name = 'created_by'$$,
    '90217', NULL,
    'created_by cannot be deleted');

SELECT throws_ok(
    $$UPDATE fields SET field_name = 'made_by' WHERE table_name = 'aa_items' AND field_name = 'created_by'$$,
    '90218', NULL,
    'created_by cannot be renamed');

SELECT throws_ok(
    $$UPDATE fields SET reference_delete_mode = 'clear' WHERE table_name = 'aa_items' AND field_name = 'updated_by'$$,
    '90285', NULL,
    'the delete mode of updated_by cannot change');

-- =====================================================
-- PART 2: a plain entity
-- =====================================================

SELECT authenticate_as('user2');

INSERT INTO aa_items (label, created_by, updated_by, created_at)
VALUES ('a', 1001, 1001, '2020-01-01T00:00:00Z');

SELECT ok(
    (SELECT created_by = 1002 AND updated_by = 1002 AND created_at = '2020-01-01T00:00:00Z'::timestamptz
       FROM aa_items WHERE label = 'a'),
    'an insert records the caller in created_by and updated_by whatever it sent, and keeps the created_at it sent');

SELECT authenticate_as('user1');

UPDATE aa_items SET label = 'b', created_by = 1003, updated_by = 1003, created_at = '2021-01-01T00:00:00Z'
 WHERE label = 'a';

SELECT ok(
    (SELECT created_by = 1002 AND created_at = '2020-01-01T00:00:00Z'::timestamptz AND updated_by = 1001
       FROM aa_items WHERE label = 'b'),
    'an update keeps created_by and created_at and records the caller in updated_by');

SELECT authenticate_as('user2');
UPDATE aa_items SET label = label WHERE label = 'b';

SELECT is((SELECT updated_by FROM aa_items WHERE label = 'b'), 1002::bigint,
    'on a table whose updated_at trigger takes no arguments, every update moves updated_by as it moves updated_at');

RESET ROLE;
CREATE TEMP TABLE aa_audit_count AS
SELECT count(*) AS n FROM audit_record_logs WHERE table_name = 'aa_items' AND op = 'UPDATE';

SELECT authenticate_as('user1');
UPDATE aa_items SET label = label WHERE label = 'b';

RESET ROLE;
SELECT is(
    (SELECT (SELECT count(*) FROM audit_record_logs WHERE table_name = 'aa_items' AND op = 'UPDATE')
            - (SELECT n FROM aa_audit_count))::int,
    0,
    'a write that changes nothing but the audit columns writes no audit row');

SELECT is((SELECT updated_by FROM aa_items WHERE label = 'b'), 1001::bigint,
    'fixture: that write did move updated_by');

-- users ignores last_seen in its updated_at trigger: a heartbeat changes
-- nothing, so it keeps updated_at and updated_by alike.
SELECT authenticate_as('user3');
UPDATE users SET last_seen = CURRENT_TIMESTAMP WHERE id = 1002;
RESET ROLE;
SELECT is((SELECT updated_by FROM users WHERE id = 1002), NULL::bigint,
    'a write that changes only an ignored column keeps updated_by');

SELECT authenticate_as('user2');
SELECT lives_ok(
    $$INSERT INTO aa_ruled (label, created_by) VALUES ('r', 1001)$$,
    'a validation rule reads the created_by the database records, not the one sent');

-- =====================================================
-- PART 3: a BYPASSRLS session
-- =====================================================

SELECT authenticate_as('user1');
RESET ROLE;

INSERT INTO aa_items (label, created_by) VALUES ('own', 1003);

SELECT ok(
    (SELECT created_by = 1003 AND updated_by = 1001 FROM aa_items WHERE label = 'own'),
    'a BYPASSRLS session keeps the created_by it sends and gets the caller where it sends none');

SELECT set_config('request.jwt.claim.sub', '', true);
SELECT set_config('request.jwt.claim.role', '', true);

INSERT INTO aa_items (label) VALUES ('nobody');
UPDATE aa_items SET updated_by = 1002 WHERE label = 'own';

SELECT ok(
    (SELECT created_by IS NULL AND updated_by IS NULL FROM aa_items WHERE label = 'nobody')
    AND (SELECT updated_by = 1002 FROM aa_items WHERE label = 'own'),
    'a session without a user records nobody, and a BYPASSRLS update keeps the updated_by it sends');

-- =====================================================
-- PART 4: an is_a entity
-- =====================================================

SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular, singular_label, plural_label, module_id,
    view_permission, edit_permission, id_type, type_prefix)
VALUES ('aa_parties', 'aa_party', 'Party', 'Parties', 1, 'public:read', 'public:write', 'typeid', 'aapty');
INSERT INTO entities (table_name, singular, singular_label, plural_label, module_id,
    view_permission, edit_permission, id_type, type_prefix, id_refentity, validation_rules)
VALUES ('aa_orgs', 'aa_org', 'Org', 'Orgs', 1, 'public:read', 'public:write', 'is_a', 'aaorg', 'aa_parties',
    '[{"code": "99572", "message": "the rule saw a created_by other than the caller",
       "jsonlogic": {"or": [{"!=": [{"var": "$mode"}, "insert"]}, {"==": [{"var": "created_by"}, {"var": "$user_id"}]}]}}]');

SELECT authenticate_as('user2');
SELECT lives_ok(
    $$INSERT INTO aa_orgs (label, created_by, updated_by) VALUES ('org', 1001, 1001)$$,
    'is_a: a rule of a derived level reads the created_by the database records');

RESET ROLE;
SELECT ok(
    (SELECT created_by = 1002 AND updated_by = 1002 FROM aa_orgs WHERE label = 'org')
    AND (SELECT created_by = 1002 AND updated_by = 1002 FROM aa_parties WHERE label = 'org')
    AND (SELECT created_by = 1002 AND updated_by = 1002 FROM aa_orgs_ext
          WHERE id = (SELECT id FROM aa_orgs WHERE label = 'org')),
    'is_a: every level of the record and its view name the caller');

-- The view's updated_by is that of the level changed last. Set directly on the
-- root, with its triggers off: within one transaction every write has the same
-- updated_at.
ALTER TABLE aa_parties DISABLE TRIGGER USER;
UPDATE aa_parties SET updated_at = updated_at + interval '1 hour', updated_by = 1001 WHERE label = 'org';
ALTER TABLE aa_parties ENABLE TRIGGER USER;

SELECT is((SELECT updated_by FROM aa_orgs WHERE label = 'org'), 1001::bigint,
    'is_a: the view shows the updated_by of the level changed last');

-- =====================================================
-- PART 5: deleting a user
-- =====================================================

RESET ROLE;
INSERT INTO users (external_id, email, display_name) VALUES
    ('aa_writer', 'aa_writer@test.com', 'AA Writer'),
    ('aa_marker', 'aa_marker@test.com', 'AA Marker'),
    ('aa_self',   'aa_self@test.com',   'AA Self');

SELECT authenticate_as('aa_writer');
INSERT INTO aa_items (label) VALUES ('written');

SELECT authenticate_as('aa_marker');
INSERT INTO user_bookmarks (title, url) VALUES ('mark', '/aa');

RESET ROLE;
UPDATE users SET updated_by = id WHERE external_id = 'aa_self';

SELECT authenticate_as('user3');

-- PostgreSQL 18 raises 23001 (restrict_violation) and earlier versions 23503,
-- so the message common to both is matched, as in 0550_test_foreign_keys.sql.
SELECT throws_like(
    $$DELETE FROM users WHERE external_id = 'aa_writer'$$,
    'update or delete on table "users" violates %foreign key constraint "aa_items_%_by_fkey" on table "aa_items"',
    'a user who wrote a record that still exists cannot be deleted');

SELECT lives_ok(
    $$DELETE FROM users WHERE external_id = 'aa_marker'$$,
    'a user whose only records are bookmarks, which go with them, can be deleted');

SELECT lives_ok(
    $$DELETE FROM users WHERE external_id = 'aa_self'$$,
    'a user whose own users row names them in updated_by can be deleted');

-- =====================================================
-- PART 6: the first sign-in and the core tables
-- =====================================================

RESET ROLE;
SELECT set_config('request.jwt.claim.sub', 'aa_newcomer', true);
SELECT set_config('request.jwt.claim.email', 'aa_newcomer@test.com', true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.name', '', true);
SELECT set_config('request.jwt.claim.given_name', '', true);
SELECT set_config('request.jwt.claim.family_name', '', true);
SELECT set_config('app.current_user_id', NULL, false);
SELECT set_config('app.current_external_id', NULL, false);
SELECT set_config('app.user_permissions', NULL, false);
SELECT set_config('app.context_initialized', NULL, false);
SET ROLE semantius_user;
SELECT set_config('search_path', 'pgtap, public', true);
SELECT public.get_userinfo() IS NOT NULL;

RESET ROLE;
SELECT ok(
    (SELECT created_by IS NULL AND updated_by IS NULL FROM users WHERE external_id = 'aa_newcomer'),
    'the users row of a first sign-in names nobody: it is written before its user can be resolved');

SELECT authenticate_as('user3');
INSERT INTO modules (module_name, module_slug, description, view_permission)
VALUES ('AA Module', 'aa_module', 'A module an administrator creates', 'public:read');

RESET ROLE;
SELECT ok(
    (SELECT created_by = 1003 AND updated_by = 1003 FROM modules WHERE module_slug = 'aa_module'),
    'a core table records the administrator who wrote the row');

-- =====================================================
-- PART 7: the managed flip of a table created directly in SQL
-- =====================================================

RESET ROLE;
CREATE TABLE public.aa_hand (id bigserial PRIMARY KEY, label text NOT NULL DEFAULT '');
CREATE TABLE public.aa_hand_bad (id bigserial PRIMARY KEY, label text NOT NULL DEFAULT '', created_by text);
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'semantius_owner') THEN
        ALTER TABLE public.aa_hand OWNER TO semantius_owner;
        ALTER SEQUENCE public.aa_hand_id_seq OWNER TO semantius_owner;
        ALTER TABLE public.aa_hand_bad OWNER TO semantius_owner;
        ALTER SEQUENCE public.aa_hand_bad_id_seq OWNER TO semantius_owner;
    END IF;
END $$;
INSERT INTO public.aa_hand (label) VALUES ('before');

SELECT authenticate_as('user3');
INSERT INTO entities (table_name, singular, singular_label, plural_label, module_id, managed)
VALUES ('aa_hand', 'aa_hand', 'Hand', 'Hands', 1, false),
       ('aa_hand_bad', 'aa_hand_bad', 'Bad Hand', 'Bad Hands', 1, false);
UPDATE entities SET managed = true WHERE table_name = 'aa_hand';

RESET ROLE;
SELECT ok(
    EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'aa_hand_created_by_fkey' AND confdeltype = 'r')
    AND EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'aa_hand_updated_by_fkey' AND confdeltype = 'r')
    AND EXISTS (SELECT 1 FROM pg_indexes WHERE indexname = 'idx_aa_hand_created_by')
    AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.aa_hand'::regclass AND tgname = 'a_stamp_audit')
    AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.aa_hand'::regclass AND tgname = 'update_aa_hand_updated_at')
    AND (SELECT created_by IS NULL AND updated_by IS NULL FROM public.aa_hand WHERE label = 'before'),
    'the managed flip gives an adopted table the audit columns, their keys and both triggers; its rows name nobody');

SELECT authenticate_as('user3');
SELECT throws_ok(
    $$UPDATE entities SET managed = true WHERE table_name = 'aa_hand_bad'$$,
    '90298', NULL,
    'a created_by column that is not a reference to users refuses the managed flip');

-- =====================================================
-- PART 8: no computed field targets an audit field
-- =====================================================

SELECT throws_ok(
    $$UPDATE entities SET computed_fields = '[{"name": "created_by", "jsonlogic": 1003}]' WHERE table_name = 'aa_items'$$,
    '90297', NULL,
    'a computed field cannot target created_by');

SELECT * FROM finish();
ROLLBACK;
