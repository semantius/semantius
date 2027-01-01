-- Test enum default-value and allowed-value handling
-- Validates the four required×default permutations described in the
-- "huge gaps" issue:
--
--   1. NOT required + explicit default  → CHECK includes '', column DEFAULT is the explicit value
--   2. NOT required + no explicit default → CHECK includes '', column DEFAULT is ''
--   3. required + explicit default       → CHECK does NOT include '', column DEFAULT is the explicit value
--   4. required + no explicit default    → CHECK does NOT include '', column DEFAULT is the first enum value
--
-- These four scenarios are exercised by creating a dedicated entity with
-- four enum fields and inspecting the resulting CHECK constraints, column
-- defaults, and the JSON Schema produced by get_schema().
--
-- Also verifies that the enum column COMMENT carries the allowed-value list
-- ("<title> (enum)" + description + values) and re-syncs on enum_values UPDATE.
--
-- Last, entries that are {value, label} pairs: only the value reaches the CHECK
-- constraint, the column default and the comment, while get_schema() returns
-- the entries as stored, with '' appended for a non-required enum as before.
--
-- Then entries that also carry a description, color and icon: again only the
-- value reaches the CHECK constraint, and get_schema() returns them as stored.
--
-- Finally, changes to an existing enum rebuild its CHECK constraint: adding and
-- removing values, required <-> optional, and switching format to and from enum.
-- A change that existing rows would violate is refused.
BEGIN;

SELECT plan(55);

-- Authenticate as admin user so we can create entities/fields
SELECT authenticate_as('user3');

-- Create a dedicated test entity for these scenarios
INSERT INTO entities (
    table_name, singular, plural, singular_label, plural_label,
    module_id, view_permission, edit_permission, id_column, label_column
)
VALUES (
    'enum_default_test',
    'Enum Default Test',
    'enum_default_test',
    'Enum Default Test',
    'Enum Default Tests',
    1,
    'public:read',
    'admin',
    'id',
    'label'
);

-- Scenario 1: NOT required + explicit default (carries a description so the
-- three-part column COMMENT format is exercised below)
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value, description)
VALUES ('enum_default_test', 'status_optional_with_default', 'Status', 'enum',
        'default', '["active", "inactive"]'::jsonb, 'inactive',
        'Account status (active, inactive, etc.)');

-- Scenario 2: NOT required + no explicit default
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('enum_default_test', 'status_optional_no_default', 'Status', 'enum',
        'default', '["red", "green", "blue"]'::jsonb, '');

-- Scenario 3: required + explicit default
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('enum_default_test', 'status_required_with_default', 'Status', 'enum',
        'required', '["low", "medium", "high"]'::jsonb, 'high');

-- Scenario 4: required + no explicit default
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('enum_default_test', 'status_required_no_default', 'Status', 'enum',
        'required', '["draft", "published", "archived"]'::jsonb, '');

-- =====================================================
-- CHECK constraints
-- =====================================================

-- Scenario 1: CHECK should include '' (non-required)
SELECT ok(
    pg_get_constraintdef((SELECT oid FROM pg_constraint
        WHERE conname = 'enum_default_test_status_optional_with_default_check')) LIKE '%''''%',
    'NOT required enum (with default) CHECK should include empty string'
);

-- Scenario 2: CHECK should include ''
SELECT ok(
    pg_get_constraintdef((SELECT oid FROM pg_constraint
        WHERE conname = 'enum_default_test_status_optional_no_default_check')) LIKE '%''''%',
    'NOT required enum (no default) CHECK should include empty string'
);

-- Scenario 3: CHECK should NOT include '' (required)
SELECT ok(
    pg_get_constraintdef((SELECT oid FROM pg_constraint
        WHERE conname = 'enum_default_test_status_required_with_default_check')) NOT LIKE '%''''%',
    'required enum (with default) CHECK should NOT include empty string'
);

-- Scenario 4: CHECK should NOT include ''
SELECT ok(
    pg_get_constraintdef((SELECT oid FROM pg_constraint
        WHERE conname = 'enum_default_test_status_required_no_default_check')) NOT LIKE '%''''%',
    'required enum (no default) CHECK should NOT include empty string'
);

-- =====================================================
-- Column DEFAULT values (PostgreSQL-side)
-- =====================================================

SELECT is(
    (SELECT column_default FROM information_schema.columns
       WHERE table_name = 'enum_default_test' AND column_name = 'status_optional_with_default'),
    '''inactive''::text',
    'NOT required enum (with default) column default should be the explicit value'
);

SELECT is(
    (SELECT column_default FROM information_schema.columns
       WHERE table_name = 'enum_default_test' AND column_name = 'status_optional_no_default'),
    '''''::text',
    'NOT required enum (no default) column default should be empty string'
);

SELECT is(
    (SELECT column_default FROM information_schema.columns
       WHERE table_name = 'enum_default_test' AND column_name = 'status_required_with_default'),
    '''high''::text',
    'required enum (with default) column default should be the explicit value'
);

SELECT is(
    (SELECT column_default FROM information_schema.columns
       WHERE table_name = 'enum_default_test' AND column_name = 'status_required_no_default'),
    '''''::text',
    'required enum (no default) column default should be the empty string, which its required check refuses'
);

-- =====================================================
-- INSERT behavior — empty string allowed only for non-required enums
-- =====================================================

-- Scenario 1: Empty string should be accepted (non-required)
SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, status_optional_with_default,
            status_required_with_default, status_required_no_default)
      VALUES ('row1', '', 'high', 'draft')$$,
    'NOT required enum (with default) should accept empty string'
);

-- Scenario 2: Empty string should be accepted
SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, status_optional_no_default,
            status_required_with_default, status_required_no_default)
      VALUES ('row2', '', 'high', 'draft')$$,
    'NOT required enum (no default) should accept empty string'
);

-- Scenario 3: Empty string should be rejected for required enums
SELECT throws_ok(
    $$INSERT INTO enum_default_test (label, status_required_with_default,
            status_required_no_default)
      VALUES ('row3', '', 'draft')$$,
    '90258',
    NULL,
    'required enum (with default) should reject empty string'
);

SELECT throws_ok(
    $$INSERT INTO enum_default_test (label, status_required_no_default,
            status_required_with_default)
      VALUES ('row4', '', 'high')$$,
    '90258',
    NULL,
    'required enum (no default) should reject empty string'
);

-- =====================================================
-- Default-value behavior — fall back when column omitted from INSERT
-- =====================================================

-- Insert a row that omits the three enum columns whose DEFAULT is a value it accepts
INSERT INTO enum_default_test (label, status_required_no_default) VALUES ('row_defaults', 'published');

SELECT is(
    (SELECT status_optional_with_default FROM enum_default_test WHERE label = 'row_defaults'),
    'inactive',
    'NOT required enum (with default) should default to the explicit value'
);

SELECT is(
    (SELECT status_optional_no_default FROM enum_default_test WHERE label = 'row_defaults'),
    '',
    'NOT required enum (no default) should default to empty string'
);

SELECT is(
    (SELECT status_required_with_default FROM enum_default_test WHERE label = 'row_defaults'),
    'high',
    'required enum (with default) should default to the explicit value'
);

SELECT throws_ok(
    $$INSERT INTO enum_default_test (label) VALUES ('row_omitted')$$,
    '90258',
    NULL,
    'required enum (no default) left out of a write is refused, not given a value nobody chose'
);

-- =====================================================
-- get_schema() should reflect the effective enum/default
-- =====================================================

SELECT ok(
    (public.get_schema('enum_default_test')::jsonb)
        ->'properties'->'status_optional_no_default'->'enum' @> '[""]'::jsonb,
    'get_schema() includes "" in enum array for NOT required enum'
);

SELECT ok(
    NOT ((public.get_schema('enum_default_test')::jsonb)
        ->'properties'->'status_required_no_default'->'enum' @> '[""]'::jsonb),
    'get_schema() does NOT include "" in enum array for required enum'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)
        ->'properties'->'status_required_no_default'->>'default',
    '',
    'get_schema() default for required enum without explicit default is the empty string'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)
        ->'properties'->'status_optional_no_default'->>'default',
    '',
    'get_schema() default for NOT required enum without explicit default is empty string'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)
        ->'properties'->'status_required_with_default'->>'inputMode',
    'required',
    'get_schema() surfaces a required enum with a default as inputMode required'
);

SELECT ok(
    NOT ((public.get_schema('enum_default_test')::jsonb)->'required' @> '["status_required_with_default"]'::jsonb),
    'get_schema() does not list a required enum with a default in the required array'
);

-- The rest of this file writes rows that do not name this field.
UPDATE fields SET default_value = 'draft'
 WHERE table_name = 'enum_default_test' AND field_name = 'status_required_no_default';

-- =====================================================
-- Enum column COMMENT carries the allowed value list
-- =====================================================

-- On create, the comment is "<title> (enum)" + description + comma-separated
-- allowed values (the declared list, without the implicit '' for non-required).
SELECT is(
    col_description(
        'public.enum_default_test'::regclass,
        (SELECT attnum FROM pg_attribute
         WHERE attrelid = 'public.enum_default_test'::regclass
           AND attname = 'status_optional_with_default')
    ),
    E'Status (enum)\n\nAccount status (active, inactive, etc.)\n\nactive, inactive',
    'Enum column comment = "title (enum)" + description + comma-separated allowed values'
);

-- Updating enum_values re-syncs the value list in the column comment
UPDATE fields
SET enum_values = '["active", "inactive", "archived"]'::jsonb
WHERE table_name = 'enum_default_test' AND field_name = 'status_optional_with_default';

SELECT is(
    col_description(
        'public.enum_default_test'::regclass,
        (SELECT attnum FROM pg_attribute
         WHERE attrelid = 'public.enum_default_test'::regclass
           AND attname = 'status_optional_with_default')
    ),
    E'Status (enum)\n\nAccount status (active, inactive, etc.)\n\nactive, inactive, archived',
    'Enum column comment value list re-syncs when enum_values changes'
);

-- =====================================================
-- {value, label} entries
-- =====================================================

SELECT is(
    common.enum_value_list('["a", {"value": "b", "label": "B"}]'::jsonb),
    '["a", "b"]'::jsonb,
    'enum_value_list takes the value of a pair and a plain entry as it is'
);

-- Required, the first entry a pair; plain and pair entries mixed. The table has rows
-- by now, and each takes the column's default, so a required field needs a real one.
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('enum_default_test', 'priority', 'Priority', 'enum', 'required',
        '[{"value": "p1", "label": "Urgent"}, "p2", {"value": "p3", "label": "Low"}]'::jsonb, 'p1');

-- Not required, pairs only
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('enum_default_test', 'stage', 'Stage', 'enum', 'default',
        '[{"value": "open", "label": "Open"}, {"value": "closed", "label": "Closed"}]'::jsonb, '');

-- Not required, and the empty value itself carries a label
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('enum_default_test', 'choice', 'Choice', 'enum', 'default',
        '[{"value": "", "label": "None"}, {"value": "yes", "label": "Yes"}]'::jsonb, '');

SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'enum_default_test_stage_check')),
    $$CHECK ((stage = ANY (ARRAY['open'::text, 'closed'::text, ''::text]))) NOT VALID$$,
    'the CHECK of a labeled enum holds the values, plus '''' when not required'
);

SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'enum_default_test_choice_check')),
    $$CHECK ((choice = ANY (ARRAY[''::text, 'yes'::text]))) NOT VALID$$,
    'a labeled '''' entry counts as the empty value, which is not added a second time'
);

SELECT is(
    (SELECT column_default FROM information_schema.columns
       WHERE table_name = 'enum_default_test' AND column_name = 'priority'),
    '''p1''::text',
    'required labeled enum: column default is its explicit value'
);

SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, priority, stage, choice) VALUES ('row_labels', 'p3', 'closed', '')$$,
    'the values of labeled entries are accepted'
);

SELECT throws_ok(
    $$INSERT INTO enum_default_test (label, priority) VALUES ('row_label_text', 'Urgent')$$,
    '23514',
    NULL,
    'a label is not a value'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)->'properties'->'priority'->'enum',
    '[{"value": "p1", "label": "Urgent"}, "p2", {"value": "p3", "label": "Low"}]'::jsonb,
    'get_schema() returns the entries of a required enum as stored'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)->'properties'->'priority'->>'default',
    'p1',
    'get_schema() default of a required labeled enum is its explicit value'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)->'properties'->'stage'->'enum',
    '[{"value": "open", "label": "Open"}, {"value": "closed", "label": "Closed"}, ""]'::jsonb,
    'get_schema() appends "" to the entries of a non-required enum'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)->'properties'->'choice'->'enum',
    '[{"value": "", "label": "None"}, {"value": "yes", "label": "Yes"}]'::jsonb,
    'get_schema() does not append "" when a labeled entry already has the empty value'
);

SELECT is(
    col_description(
        'public.enum_default_test'::regclass,
        (SELECT attnum FROM pg_attribute
         WHERE attrelid = 'public.enum_default_test'::regclass
           AND attname = 'stage')
    ),
    E'Stage (enum)\n\nopen, closed',
    'the column comment lists the values of labeled entries'
);

-- =====================================================
-- Entries with a description, color and icon
-- =====================================================

-- Not required; the first entry carries all three, the second is plain
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value)
VALUES ('enum_default_test', 'mood', 'Mood', 'enum', 'default',
        '[{"value": "calm", "label": "Calm", "description": "No rush", "color": "green", "icon": "circle-check"}, "busy"]'::jsonb, '');

SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'enum_default_test_mood_check')),
    $$CHECK ((mood = ANY (ARRAY['calm'::text, 'busy'::text, ''::text]))) NOT VALID$$,
    'the CHECK of an enum whose entries carry a description, color and icon holds the values alone'
);

SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, mood) VALUES ('row_mood', 'calm')$$,
    'the value of an entry with a description, color and icon is accepted'
);

SELECT throws_ok(
    $$INSERT INTO enum_default_test (label, mood) VALUES ('row_mood_color', 'green')$$,
    '23514',
    NULL,
    'a color is not a value'
);

SELECT is(
    (public.get_schema('enum_default_test')::jsonb)->'properties'->'mood'->'enum',
    '[{"value": "calm", "label": "Calm", "description": "No rush", "color": "green", "icon": "circle-check"}, "busy", ""]'::jsonb,
    'get_schema() returns entries with a description, color and icon as stored'
);

-- A label, description, color or icon is not part of the CHECK, so an edit of one
-- must not replace it: that locks the table and leaves the new one NOT VALID.
CREATE TEMP TABLE mood_check AS
SELECT oid FROM pg_constraint WHERE conname = 'enum_default_test_mood_check';
UPDATE fields
   SET enum_values = '[{"value": "calm", "label": "Relaxed", "description": "Later", "color": "blue", "icon": "circle"}, {"value": "busy", "label": "Busy"}]'::jsonb
 WHERE table_name = 'enum_default_test' AND field_name = 'mood';
SELECT is(
    (SELECT oid FROM pg_constraint WHERE conname = 'enum_default_test_mood_check'),
    (SELECT oid FROM mood_check),
    'an edit of labels, descriptions, colors and icons keeps the CHECK'
);
UPDATE fields SET enum_values = enum_values || '[{"value": "idle", "label": "Idle"}]'::jsonb
 WHERE table_name = 'enum_default_test' AND field_name = 'mood';
SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'enum_default_test_mood_check')),
    $$CHECK ((mood = ANY (ARRAY['calm'::text, 'busy'::text, 'idle'::text, ''::text]))) NOT VALID$$,
    'a new value replaces it'
);
UPDATE fields SET input_type = 'required', default_value = 'calm'
 WHERE table_name = 'enum_default_test' AND field_name = 'mood';
SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'enum_default_test_mood_check')),
    $$CHECK ((mood = ANY (ARRAY['calm'::text, 'busy'::text, 'idle'::text]))) NOT VALID$$,
    'and so does becoming required, which takes the empty value away'
);

-- The core enums whose values are codes carry labels, and their migration-declared
-- CHECK constraints (0150_dd_bootstrap.once.sql) still hold the values alone.
SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'valid_width')),
    $$CHECK ((width = ANY ('{default,s,m,w}'::text[])))$$,
    'valid_width holds the values of the labeled fields.width enum'
);

SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'valid_ctype')),
    $$CHECK ((ctype = ANY ('{"",id,label,audit,core,rollup,computed,computed_label,attached_to,assignee,filter}'::text[])))$$,
    'valid_ctype holds the values of the labeled fields.ctype enum'
);

SELECT is(
    pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'valid_reference_delete_mode')),
    $$CHECK ((reference_delete_mode = ANY ('{"",restrict,clear,cascade}'::text[])))$$,
    'valid_reference_delete_mode holds the values of the labeled fields.reference_delete_mode enum'
);

-- =====================================================
-- Changing an enum after it exists: the CHECK is rebuilt
-- =====================================================
-- Rows at this point: stage holds '' or 'closed', priority holds 'p1' or 'p3',
-- mood holds '' or 'calm'.

-- A value added in the middle is accepted
UPDATE fields
SET enum_values = '[{"value": "open", "label": "Open"}, {"value": "review", "label": "In review"}, {"value": "closed", "label": "Closed"}]'::jsonb
WHERE table_name = 'enum_default_test' AND field_name = 'stage';

SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, stage) VALUES ('row_stage_review', 'review')$$,
    'a value added to enum_values is accepted'
);

-- A value no row holds can be removed, and is rejected afterwards
UPDATE fields
SET enum_values = '[{"value": "review", "label": "In review"}, {"value": "closed", "label": "Closed"}]'::jsonb
WHERE table_name = 'enum_default_test' AND field_name = 'stage';

SELECT throws_ok(
    $$INSERT INTO enum_default_test (label, stage) VALUES ('row_stage_open', 'open')$$,
    '23514',
    NULL,
    'a value removed from enum_values is rejected'
);

-- Removing a value that rows still hold is refused, and the CHECK stays as it was
SELECT throws_ok(
    $$UPDATE fields SET enum_values = '[{"value": "review", "label": "In review"}]'::jsonb
      WHERE table_name = 'enum_default_test' AND field_name = 'stage'$$,
    '23514',
    NULL,
    'removing a value that rows still hold is refused'
);

SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, stage) VALUES ('row_stage_closed', 'closed')$$,
    'after the refused change the value is still accepted'
);

-- Required -> optional: '' is accepted
UPDATE fields SET input_type = 'default'
WHERE table_name = 'enum_default_test' AND field_name = 'priority';

SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, priority) VALUES ('row_priority_empty', '')$$,
    'an enum made optional accepts the empty string'
);

-- Optional -> required goes through while a row holds '': the row keeps it, as a
-- missing value rather than one outside the list, and refuses an update until a
-- value is chosen
SELECT lives_ok(
    $$UPDATE fields SET input_type = 'required'
      WHERE table_name = 'enum_default_test' AND field_name = 'priority'$$,
    'making an enum required goes through while a row holds the empty string'
);

SELECT throws_ok(
    $$UPDATE enum_default_test SET label = 'row_priority_still_empty' WHERE label = 'row_priority_empty'$$,
    '90258',
    NULL,
    'and that row refuses an update until it gets a value'
);

-- '' is rejected afterwards
DELETE FROM enum_default_test WHERE label = 'row_priority_empty';

SELECT throws_ok(
    $$INSERT INTO enum_default_test (label, priority) VALUES ('row_priority_empty2', '')$$,
    '90258',
    NULL,
    'an enum made required rejects the empty string'
);

-- enum -> text drops the CHECK
UPDATE fields SET format = 'text', enum_values = NULL
WHERE table_name = 'enum_default_test' AND field_name = 'mood';

SELECT lives_ok(
    $$INSERT INTO enum_default_test (label, mood) VALUES ('row_mood_text', 'sleepy')$$,
    'a field switched from enum to text accepts any value'
);

-- text -> enum adds it
UPDATE fields SET format = 'enum', enum_values = '["calm", "busy", "sleepy"]'::jsonb
WHERE table_name = 'enum_default_test' AND field_name = 'mood';

SELECT throws_ok(
    $$INSERT INTO enum_default_test (label, mood) VALUES ('row_mood_grumpy', 'grumpy')$$,
    '23514',
    NULL,
    'a field switched from text to enum rejects values outside enum_values'
);

SELECT * FROM finish();
ROLLBACK;
