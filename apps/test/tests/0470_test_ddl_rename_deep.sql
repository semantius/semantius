-- Deep rename test: rename an entity table_name and verify ALL metadata,
-- physical catalog objects, records, JsonLogic triggers, select_rule policies,
-- set_record references, and cross-table FK references survive correctly.
--
-- Scenario:
--   families    – standalone reference entity
--   parents     – references families, has computed_fields, validation_rules,
--                 select_rule (restrict views, compute fields, check permissions)
--   children    – has a parent reference to parents
--   nephews     – has a set_record JsonLogic to load a specific parent record
--
-- Flow:
--   1. Create all four entities with fields & JsonLogic
--   2. Insert one record per table, verify it exists; a rename that would cut
--      the name of a queue trigger is refused
--   3. Rename "parents" → "eltern"
--   4. Verify all records, metadata, catalog objects, and JsonLogic survive
--   5. Insert a second record per table (proves triggers & policies still work)
BEGIN;

SELECT plan(55);

SELECT authenticate_as('user3');

-- =====================================================
-- STEP 1: Create entities
-- =====================================================

-- 1a. families (standalone, no JsonLogic)
INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column
) VALUES (
    'rn_families', 'family', 'Family', 'Families',
    'Rename test: families', 1, 'public:read', 'nwind:manage',
    'id', 'family_name'
);

-- 1b. parents — references families, has ALL JsonLogic
INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column,
    computed_fields, validation_rules,
    select_rule
) VALUES (
    'rn_parents', 'parent', 'Parent', 'Parents',
    'Rename test: parents', 1, 'public:read', 'nwind:manage',
    'id', 'parent_name',
    -- computed_fields: derive full_title from parent_name
    '[{"name":"full_title","jsonlogic":{"cat":[{"var":"parent_name"}," (parent)"]}}]'::jsonb,
    -- validation_rules: parent_name must not be empty
    '[{"code":"99101","message":"parent_name is required","jsonlogic":{"!!":[{"var":"parent_name"}]}}]'::jsonb,
    -- select_rule: allow all (admin has permission)
    '{"has_permission":"nwind:manage"}'::jsonb
);

-- 1c. children — parent reference to parents
INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column
) VALUES (
    'rn_children', 'child', 'Child', 'Children',
    'Rename test: children', 1, 'public:read', 'nwind:manage',
    'id', 'child_name'
);

-- 1d. nephews — has a set_record JsonLogic to load a parent record
INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column,
    computed_fields
) VALUES (
    'rn_nephews', 'nephew', 'Nephew', 'Nephews',
    'Rename test: nephews', 1, 'public:read', 'nwind:manage',
    'id', 'nephew_name',
    -- computed_fields: use set_record to load a parent and derive parent_title
    '[{"name":"parent_title","jsonlogic":{"set_record":["p","rn_parents",{"var":"parent_ref"},{"var":"p.full_title"}]}}]'::jsonb
);

-- =====================================================
-- STEP 1b: Create fields
-- =====================================================

-- families: family_name is auto-created as label column; no extra fields needed

-- parents: parent_name is auto-created as label column; add family_ref and full_title
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode, field_order, input_type, width, default_value)
VALUES ('rn_parents', 'family_ref', 'Family', 'reference', 'rn_families', 'restrict', 20, 'default', 'default', '');

INSERT INTO fields (table_name, field_name, title, format, field_order, input_type, width, default_value)
VALUES ('rn_parents', 'full_title', 'Full Title', 'text', 30, 'readonly', 'default', '');

-- children: child_name is auto-created as label column; add parent_ref
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode, field_order, input_type, width, default_value)
VALUES ('rn_children', 'parent_ref', 'Parent', 'parent', 'rn_parents', 'restrict', 20, 'default', 'default', '');

-- nephews: nephew_name is auto-created as label column; add parent_ref and parent_title
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode, field_order, input_type, width, default_value)
VALUES ('rn_nephews', 'parent_ref', 'Parent Ref', 'reference', 'rn_parents', 'restrict', 20, 'default', 'default', '');

INSERT INTO fields (table_name, field_name, title, format, field_order, input_type, width, default_value)
VALUES ('rn_nephews', 'parent_title', 'Parent Title', 'text', 30, 'readonly', 'default', '');

-- =====================================================
-- STEP 1c: Create a queue with an event on rn_parents
-- =====================================================
-- This tests that queue_table_events.table_name (FK to entities)
-- is cascaded via ON UPDATE CASCADE, and queue triggers are renamed.

INSERT INTO queues (queue_name) VALUES ('rn_test_queue');

INSERT INTO queue_table_events (queue_id, event_name, table_name, event_handler)
VALUES (
    (SELECT id FROM queues WHERE queue_name = 'rn_test_queue'),
    'rn_parents_change',
    'rn_parents',
    'change'
);

-- =====================================================
-- STEP 2: Insert one record per table, verify existence
-- =====================================================

DO $$
DECLARE
    v_family_id INTEGER;
    v_parent_id INTEGER;
    v_child_id INTEGER;
    v_nephew_id INTEGER;
BEGIN
    INSERT INTO rn_families (family_name) VALUES ('Smith') RETURNING id INTO v_family_id;
    INSERT INTO rn_parents (parent_name, family_ref) VALUES ('John', v_family_id) RETURNING id INTO v_parent_id;
    INSERT INTO rn_children (child_name, parent_ref) VALUES ('Alice', v_parent_id) RETURNING id INTO v_child_id;
    INSERT INTO rn_nephews (nephew_name, parent_ref) VALUES ('Bob', v_parent_id) RETURNING id INTO v_nephew_id;
END $$;

SELECT is(
    (SELECT family_name FROM rn_families LIMIT 1),
    'Smith',
    'families: Smith record exists'
);

SELECT is(
    (SELECT parent_name FROM rn_parents LIMIT 1),
    'John',
    'parents: John record exists'
);

-- Verify computed field worked
SELECT is(
    (SELECT full_title FROM rn_parents LIMIT 1),
    'John (parent)',
    'parents: computed full_title is correct'
);

SELECT is(
    (SELECT child_name FROM rn_children LIMIT 1),
    'Alice',
    'children: Alice record exists'
);

SELECT is(
    (SELECT nephew_name FROM rn_nephews LIMIT 1),
    'Bob',
    'nephews: Bob record exists'
);

-- Verify set_record computed parent_title
SELECT is(
    (SELECT parent_title FROM rn_nephews LIMIT 1),
    'John (parent)',
    'nephews: set_record computed parent_title is correct'
);

-- Verify validation rule works (reject empty parent_name)
SELECT throws_ok(
    $$INSERT INTO rn_parents (parent_name) VALUES ('')$$,
    '99101',
    NULL,
    'parents: validation rejects empty parent_name'
);

-- =====================================================
-- PRE-RENAME CHECKS: Verify JsonLogic functions and triggers exist
-- =====================================================

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'compute_validate_rn_parents'
            AND pronamespace = 'common'::regnamespace),
    'pre-rename: compute_validate_rn_parents function exists'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'select_rule_rn_parents'
            AND pronamespace = 'common'::regnamespace),
    'pre-rename: select_rule_rn_parents function exists'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'compute_validate_rn_nephews'
            AND pronamespace = 'common'::regnamespace),
    'pre-rename: compute_validate_rn_nephews function exists'
);

-- =====================================================
-- STEP 2b: a rename that would cut a queue trigger name
-- =====================================================
-- The queue mapping of step 1c names the triggers of rn_parents
-- queue_rn_test_queue_<event>_on_<table>: 30 bytes and the table name. Under
-- a table name of 34 bytes they would have 64, one more than fits.

SELECT throws_ok(
    $$UPDATE entities SET table_name = 'rn_parents_' || repeat('x', 23) WHERE table_name = 'rn_parents'$$,
    '90506',
    'Queue ${queue} and table ${table} are too long together: the trigger name ${name} would not fit 63 bytes',
    'a rename under which a queue trigger name would not fit 63 bytes is refused'
);

-- =====================================================
-- STEP 3: RENAME parents → eltern
-- =====================================================

SELECT lives_ok(
    $$UPDATE entities SET table_name = 'rn_eltern' WHERE table_name = 'rn_parents'$$,
    'Rename rn_parents → rn_eltern should succeed'
);

-- =====================================================
-- STEP 4: Verify ALL aspects after rename
-- =====================================================

-- 4a. Physical table renamed
SELECT hasnt_table('public', 'rn_parents', 'rn_parents table should not exist after rename');
SELECT has_table('public', 'rn_eltern', 'rn_eltern table should exist after rename');

-- 4b. Records still exist with original data
SELECT is(
    (SELECT parent_name FROM rn_eltern LIMIT 1),
    'John',
    'eltern: John record still exists after rename'
);

SELECT is(
    (SELECT full_title FROM rn_eltern LIMIT 1),
    'John (parent)',
    'eltern: computed full_title still correct after rename'
);

SELECT is(
    (SELECT family_name FROM rn_families LIMIT 1),
    'Smith',
    'families: Smith record still exists after rename'
);

SELECT is(
    (SELECT child_name FROM rn_children LIMIT 1),
    'Alice',
    'children: Alice record still exists after rename'
);

SELECT is(
    (SELECT nephew_name FROM rn_nephews LIMIT 1),
    'Bob',
    'nephews: Bob record still exists after rename'
);

-- 4c. entities metadata updated
SELECT is(
    (SELECT count(*)::integer FROM entities WHERE table_name = 'rn_parents'),
    0,
    'No entities row for rn_parents after rename'
);

SELECT is(
    (SELECT count(*)::integer FROM entities WHERE table_name = 'rn_eltern'),
    1,
    'entities row exists for rn_eltern after rename'
);

-- 4d. fields metadata cascaded: table_name column updated
SELECT is(
    (SELECT count(*)::integer FROM fields WHERE table_name = 'rn_parents'),
    0,
    'No fields rows for rn_parents after rename'
);

-- Exact count: id, parent_name, family_ref, full_title and the four audit fields = 8
SELECT is(
    (SELECT count(*)::integer FROM fields WHERE table_name = 'rn_eltern'),
    8,
    'Exactly 8 fields rows should reference rn_eltern after rename'
);

-- 4d2. fields.id (generated PK = table_name.field_name) must also update
SELECT is(
    (SELECT count(*)::integer FROM fields WHERE id LIKE 'rn_parents.%'),
    0,
    'No fields.id should start with rn_parents. after rename'
);

SELECT is(
    (SELECT count(*)::integer FROM fields WHERE id LIKE 'rn_eltern.%'),
    8,
    'Exactly 8 fields.id should start with rn_eltern. after rename'
);

-- 4e. Cross-table reference_table updated (children.parent_ref → rn_eltern)
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'rn_children' AND field_name = 'parent_ref'),
    'rn_eltern',
    'children: parent_ref reference_table updated to rn_eltern'
);

-- nephews.parent_ref reference_table also updated
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'rn_nephews' AND field_name = 'parent_ref'),
    'rn_eltern',
    'nephews: parent_ref reference_table updated to rn_eltern'
);

-- No fields anywhere still reference rn_parents
SELECT is(
    (SELECT count(*)::integer FROM fields WHERE reference_table = 'rn_parents'),
    0,
    'No fields row should retain reference_table = rn_parents'
);

-- 4f. Physical FK on children still points at rn_eltern
SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_constraint c
        JOIN pg_class src ON c.conrelid = src.oid
        JOIN pg_class tgt ON c.confrelid = tgt.oid
        WHERE src.relname = 'rn_children'
          AND src.relnamespace = 'public'::regnamespace
          AND c.conname = 'rn_children_parent_ref_fkey'
          AND tgt.relname = 'rn_eltern'
    ),
    'FK rn_children_parent_ref_fkey physically references rn_eltern'
);

-- 4g. No trace of rn_parents in the public schema catalog
SELECT is_empty(
    $$
    SELECT 'pg_class: ' || relname AS artifact
    FROM   pg_class
    WHERE  relnamespace = 'public'::regnamespace
      AND  relname LIKE '%rn\_parents%' ESCAPE '\'
    UNION ALL
    SELECT 'pg_trigger: ' || t.tgname
    FROM   pg_trigger t
    JOIN   pg_class c ON t.tgrelid = c.oid
    WHERE  c.relnamespace = 'public'::regnamespace
      AND  t.tgname LIKE '%rn\_parents%' ESCAPE '\'
    UNION ALL
    SELECT 'pg_policy: ' || p.polname
    FROM   pg_policy p
    JOIN   pg_class c ON p.polrelid = c.oid
    WHERE  c.relnamespace = 'public'::regnamespace
      AND  p.polname LIKE '%rn\_parents%' ESCAPE '\'
    UNION ALL
    SELECT 'pg_constraint: ' || c.conname
    FROM   pg_constraint c
    JOIN   pg_class t ON c.conrelid = t.oid
    WHERE  t.relnamespace = 'public'::regnamespace
      AND  c.conname LIKE '%rn\_parents%' ESCAPE '\'
    UNION ALL
    SELECT 'pg_proc: ' || p.proname
    FROM   pg_proc p
    WHERE  p.pronamespace IN ('public'::regnamespace, 'common'::regnamespace)
      AND  p.proname LIKE '%rn\_parents%' ESCAPE '\'
    UNION ALL
    SELECT 'pg_indexes: ' || indexname
    FROM   pg_indexes
    WHERE  schemaname = 'public'
      AND  indexname LIKE '%rn\_parents%' ESCAPE '\'
    $$,
    'No trace of rn_parents should remain in the public schema catalog'
);

-- 4h. compute_validate function renamed
SELECT ok(
    NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'compute_validate_rn_parents'
                AND pronamespace = 'common'::regnamespace),
    'post-rename: compute_validate_rn_parents function should NOT exist'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'compute_validate_rn_eltern'
            AND pronamespace = 'common'::regnamespace),
    'post-rename: compute_validate_rn_eltern function should exist'
);

-- 4i. select_rule function renamed
SELECT ok(
    NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'select_rule_rn_parents'
                AND pronamespace = 'common'::regnamespace),
    'post-rename: select_rule_rn_parents function should NOT exist'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'select_rule_rn_eltern'
            AND pronamespace = 'common'::regnamespace),
    'post-rename: select_rule_rn_eltern function should exist'
);

-- 4j. nephews compute_validate function rebuilt (set_record ref updated)
SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'compute_validate_rn_nephews'
            AND pronamespace = 'common'::regnamespace),
    'post-rename: compute_validate_rn_nephews function still exists'
);

-- 4k. set_record reference in nephews.computed_fields updated
SELECT ok(
    (SELECT computed_fields::text FROM entities WHERE table_name = 'rn_nephews') LIKE '%rn_eltern%',
    'nephews: computed_fields set_record reference updated to rn_eltern'
);

SELECT ok(
    NOT ((SELECT computed_fields::text FROM entities WHERE table_name = 'rn_nephews') LIKE '%rn_parents%'),
    'nephews: computed_fields should NOT contain rn_parents'
);

-- 4l. queue_table_events.table_name cascaded via ON UPDATE CASCADE
SELECT is(
    (SELECT table_name FROM queue_table_events
     WHERE queue_id = (SELECT id FROM queues WHERE queue_name = 'rn_test_queue')),
    'rn_eltern',
    'queue_table_events: table_name cascaded to rn_eltern'
);

-- 4m. queue trigger on entity table renamed
SELECT ok(
    EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relname = 'rn_eltern'
          AND c.relnamespace = 'public'::regnamespace
          AND t.tgname LIKE 'queue_%_on_rn_eltern'
    ),
    'queue trigger renamed to match rn_eltern'
);

SELECT ok(
    NOT EXISTS (
        SELECT 1 FROM pg_trigger t
        JOIN pg_class c ON t.tgrelid = c.oid
        WHERE c.relnamespace = 'public'::regnamespace
          AND t.tgname LIKE 'queue_%_on_rn_parents'
    ),
    'no queue trigger should reference rn_parents'
);

-- =====================================================
-- STEP 5: Insert a second record per table
-- =====================================================

INSERT INTO rn_families (family_name) VALUES ('Jones');

SELECT is(
    (SELECT count(*)::integer FROM rn_families WHERE family_name = 'Jones'),
    1,
    'families: second record Jones inserted'
);

-- Insert into rn_eltern (the renamed table)
DO $$
DECLARE
    v_family_id INTEGER;
    v_parent_id INTEGER;
BEGIN
    SELECT id INTO v_family_id FROM rn_families WHERE family_name = 'Jones';
    INSERT INTO rn_eltern (parent_name, family_ref) VALUES ('Jane', v_family_id) RETURNING id INTO v_parent_id;
    INSERT INTO rn_children (child_name, parent_ref) VALUES ('Charlie', v_parent_id);
    INSERT INTO rn_nephews (nephew_name, parent_ref) VALUES ('Dave', v_parent_id);
END $$;

SELECT is(
    (SELECT parent_name FROM rn_eltern WHERE parent_name = 'Jane'),
    'Jane',
    'eltern: second record Jane inserted'
);

-- Verify computed field still works on new records
SELECT is(
    (SELECT full_title FROM rn_eltern WHERE parent_name = 'Jane'),
    'Jane (parent)',
    'eltern: computed full_title works on new record'
);

-- Verify validation still works after rename
SELECT throws_ok(
    $$INSERT INTO rn_eltern (parent_name) VALUES ('')$$,
    '99101',
    NULL,
    'eltern: validation still rejects empty parent_name after rename'
);

SELECT is(
    (SELECT child_name FROM rn_children WHERE child_name = 'Charlie'),
    'Charlie',
    'children: second record Charlie inserted'
);

SELECT is(
    (SELECT nephew_name FROM rn_nephews WHERE nephew_name = 'Dave'),
    'Dave',
    'nephews: second record Dave inserted'
);

-- Verify set_record still works after rename (references rn_eltern now)
SELECT is(
    (SELECT parent_title FROM rn_nephews WHERE nephew_name = 'Dave'),
    'Jane (parent)',
    'nephews: set_record computed parent_title works after rename with new record'
);

-- =====================================================
-- STEP 6: A rename rewrites the entity of a set_record and nothing else
-- =====================================================
-- The old table name can stand in a rule where it is not a table: as a text
-- the rule compares or joins, as the name a let binds, as the message of a
-- validation rule. Only the second argument of a set_record names an entity,
-- at whatever depth it stands, and only that follows the rename.
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column
) VALUES (
    'rnl_target', 'rnl_target', 'Rnl Target', 'Rnl Targets',
    'Rename test: the entity a set_record names', 1, 'public:read', 'nwind:manage',
    'id', 'label'
);

INSERT INTO entities (
    table_name, singular, singular_label, plural_label,
    description, module_id, view_permission, edit_permission,
    id_column, label_column,
    computed_fields, validation_rules
) VALUES (
    'rnl_user', 'rnl_user', 'Rnl User', 'Rnl Users',
    'Rename test: rules that spell the name of rnl_target', 1, 'public:read', 'nwind:manage',
    'id', 'label',
    '[{"name":"note","jsonlogic":{"set_record":["t","rnl_target",{"var":"target_ref"},{"cat":["rnl_target",":",{"var":"t.label"}]}]}}]'::jsonb,
    '[{"code":"99061","message":"rnl_target","jsonlogic":{"let":["rnl_target",1,{"set_record":["t","rnl_target",{"var":"target_ref"},{"==":[{"var":"rnl_target"},1]}]}]}}]'::jsonb
);

INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode, field_order)
VALUES ('rnl_user', 'target_ref', 'Target', 'reference', 'rnl_target', 'clear', 20);
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('rnl_user', 'note', 'Note', 'text', 30);

UPDATE entities SET table_name = 'rnl_ziel' WHERE table_name = 'rnl_target';

SELECT is(
    (SELECT computed_fields #>> '{0,jsonlogic,set_record,1}' FROM entities WHERE table_name = 'rnl_user'),
    'rnl_ziel',
    'set_record: the entity argument carries the new table name');

SELECT is(
    (SELECT validation_rules #>> '{0,jsonlogic,let,2,set_record,1}' FROM entities WHERE table_name = 'rnl_user'),
    'rnl_ziel',
    'set_record: the entity argument of a set_record below the top carries it as well');

SELECT is(
    (SELECT computed_fields #>> '{0,jsonlogic,set_record,3,cat,0}' FROM entities WHERE table_name = 'rnl_user'),
    'rnl_target',
    'set_record: a text equal to the old table name is left as it was');

SELECT is(
    (SELECT validation_rules #>> '{0,jsonlogic,let,0}' FROM entities WHERE table_name = 'rnl_user'),
    'rnl_target',
    'set_record: the name a let binds, equal to the old table name, is left as it was');

SELECT is(
    (SELECT validation_rules #>> '{0,jsonlogic,let,2,set_record,3,==,0,var}' FROM entities WHERE table_name = 'rnl_user'),
    'rnl_target',
    'set_record: and so is the var that reads that name');

SELECT is(
    (SELECT validation_rules #>> '{0,message}' FROM entities WHERE table_name = 'rnl_user'),
    'rnl_target',
    'set_record: a message equal to the old table name is left as it was');

-- The rewrite itself, on the two shapes no rule above has: no rule at all,
-- and a rule that is a list of rules. It is the owner's helper.
RESET ROLE;
SET LOCAL search_path TO public, pgtap;

SELECT is(common.jl_rename_set_record_entity(NULL, 'rnl_target', 'rnl_ziel'), NULL,
    'set_record: no rule is rewritten to no rule');

SELECT is(
    common.jl_rename_set_record_entity(
        '[{"set_record":["t","rnl_target",1,{"var":"t.label"}]}, "rnl_target", {"var":"rnl_target"}]'::jsonb,
        'rnl_target', 'rnl_ziel'),
    '[{"set_record":["t","rnl_ziel",1,{"var":"t.label"}]}, "rnl_target", {"var":"rnl_target"}]'::jsonb,
    'set_record: in a list of rules the entity of each set_record is rewritten and nothing else');

SELECT * FROM finish();
ROLLBACK;
