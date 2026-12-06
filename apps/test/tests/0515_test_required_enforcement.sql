-- Required fields: a field with input_type 'required' refuses a missing value at the
-- table, so every writer is covered, not only forms. What "missing" means depends on
-- the format: NULL for the nullable formats, '' or whitespace for text, empty JSON, and
-- a rating of 0. Numbers and booleans have no missing value.
--
-- Writes run as user3, through the request role, because a required check calls its
-- raising function as the writer. Fixtures that need the owner use RESET ROLE.
BEGIN;

SELECT plan(165);

SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id)
SELECT t, t, t, 1
  FROM unnest(ARRAY['rq_target', 'rq_ref_int', 'rq_ref_text', 'rq_date', 'rq_dt', 'rq_text', 'rq_email',
                    'rq_json', 'rq_object', 'rq_array', 'rq_logic', 'rq_rating', 'rq_binary', 'rq_enum',
                    'rq_num', 'rq_bool', 'rq_uuid', 'rq_default', 'rq_computed']) AS t;

INSERT INTO fields (table_name, field_name, title, format, input_type, reference_table, reference_delete_mode, default_value) VALUES
    ('rq_ref_int',  'v', 'V', 'reference', 'required', 'rq_target',   'restrict', ''),
    ('rq_ref_text', 'v', 'V', 'reference', 'required', 'permissions', 'restrict', ''),
    ('rq_date',     'v', 'V', 'date',      'required', '', '', ''),
    ('rq_dt',       'v', 'V', 'date-time', 'required', '', '', ''),
    ('rq_text',     'v', 'V', 'text',      'required', '', '', ''),
    ('rq_email',    'v', 'V', 'email',     'required', '', '', ''),
    ('rq_json',     'v', 'V', 'json',      'required', '', '', ''),
    ('rq_object',   'v', 'V', 'object',    'required', '', '', ''),
    ('rq_array',    'v', 'V', 'array',     'required', '', '', ''),
    ('rq_logic',    'v', 'V', 'jsonlogic', 'required', '', '', ''),
    ('rq_rating',   'v', 'V', 'rating',    'required', '', '', ''),
    ('rq_binary',   'v', 'V', 'binary',    'required', '', '', ''),
    ('rq_num',      'v', 'V', 'int32',     'required', '', '', ''),
    ('rq_bool',     'v', 'V', 'boolean',   'required', '', '', ''),
    ('rq_uuid',     'v', 'V', 'uuid',      'required', '', '', ''),
    ('rq_default',  'v', 'V', 'text',      'required', '', '', 'hello'),
    ('rq_computed', 'v', 'V', 'text',      'required', '', '', '');

INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values) VALUES
    ('rq_enum', 'v', 'V', 'enum', 'required', '["a", "b"]'),
    ('rq_enum', 'w', 'W', 'enum', 'default',  '["a", "b"]');
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values, default_value) VALUES
    ('rq_default', 'e', 'E', 'enum', 'required', '["a", "b"]', 'b');

UPDATE entities SET computed_fields = '[{"name": "v", "jsonlogic": {"var": "label"}}]' WHERE table_name = 'rq_computed';

INSERT INTO rq_target (label) VALUES ('target');

-- =====================================================
-- GROUP 1: missing values are refused, format by format
-- =====================================================
SELECT throws_ok($$INSERT INTO rq_ref_int (label) VALUES ('x')$$, '90258', NULL, 'reference to an integer key: omitted');
SELECT throws_ok($$INSERT INTO rq_ref_int (label, v) VALUES ('x', NULL)$$, '90258', NULL, 'reference to an integer key: NULL');
SELECT throws_ok($$INSERT INTO rq_ref_text (label) VALUES ('x')$$, '90258', NULL, 'reference to a text key: omitted');
SELECT throws_ok($$INSERT INTO rq_ref_text (label, v) VALUES ('x', NULL)$$, '90258', NULL, 'reference to a text key: NULL');
SELECT throws_ok($$INSERT INTO rq_date (label) VALUES ('x')$$, '90258', NULL, 'date: omitted');
SELECT throws_ok($$INSERT INTO rq_date (label, v) VALUES ('x', NULL)$$, '90258', NULL, 'date: NULL');
SELECT throws_ok($$INSERT INTO rq_dt (label) VALUES ('x')$$, '90258', NULL, 'date-time: omitted');
SELECT throws_ok($$INSERT INTO rq_dt (label, v) VALUES ('x', NULL)$$, '90258', NULL, 'date-time: NULL');

SELECT throws_ok($$INSERT INTO rq_text (label) VALUES ('x')$$, '90258', NULL, 'text: omitted');
SELECT throws_ok($$INSERT INTO rq_text (label, v) VALUES ('x', '')$$, '90258', NULL, 'text: empty');
SELECT throws_ok($$INSERT INTO rq_text (label, v) VALUES ('x', ' ')$$, '90258', NULL, 'text: a space');
SELECT throws_ok($$INSERT INTO rq_text (label, v) VALUES ('x', E'\t')$$, '90258', NULL, 'text: a tab');
SELECT throws_ok($$INSERT INTO rq_text (label, v) VALUES ('x', E'\n')$$, '90258', NULL, 'text: a newline');
SELECT throws_ok($$INSERT INTO rq_email (label) VALUES ('x')$$, '90258', NULL, 'any format stored as TEXT is covered: email omitted');

SELECT throws_ok($$INSERT INTO rq_json (label) VALUES ('x')$$, '90258', NULL, 'json: omitted');
SELECT throws_ok($$INSERT INTO rq_json (label, v) VALUES ('x', '{}')$$, '90258', NULL, 'json: {}');
SELECT throws_ok($$INSERT INTO rq_json (label, v) VALUES ('x', '[]')$$, '90258', NULL, 'json: []');
SELECT throws_ok($$INSERT INTO rq_json (label, v) VALUES ('x', 'null')$$, '90258', NULL, 'json: null');
SELECT throws_ok($$INSERT INTO rq_json (label, v) VALUES ('x', '""')$$, '90258', NULL, 'json: an empty string');
SELECT throws_ok($$INSERT INTO rq_object (label) VALUES ('x')$$, '90258', NULL, 'object: omitted');
SELECT throws_ok($$INSERT INTO rq_array (label) VALUES ('x')$$, '90258', NULL, 'array: omitted');
SELECT throws_ok($$INSERT INTO rq_logic (label) VALUES ('x')$$, '90258', NULL, 'jsonlogic: omitted');

SELECT throws_ok($$INSERT INTO rq_rating (label) VALUES ('x')$$, '90258', NULL, 'rating: omitted');
SELECT throws_ok($$INSERT INTO rq_rating (label, v) VALUES ('x', 0)$$, '90258', NULL, 'rating: 0 means not rated');
SELECT throws_ok($$INSERT INTO rq_binary (label, v) VALUES ('x', '')$$, '90258', NULL, 'binary: empty');
SELECT throws_ok($$INSERT INTO rq_binary (label) VALUES ('x')$$, '90258', NULL, 'binary: omitted, which is the empty default of the column');
SELECT throws_ok($$INSERT INTO rq_uuid (label) VALUES ('x')$$, '90258', NULL, 'uuid: omitted, which is NULL in a nullable column');
SELECT throws_ok($$INSERT INTO rq_enum (label) VALUES ('x')$$, '90258', NULL, 'enum: omitted');
SELECT throws_ok($$INSERT INTO rq_enum (label, v) VALUES ('x', '')$$, '90258', NULL, 'enum: empty');

-- =====================================================
-- GROUP 2: what is not ours stays as it is
-- =====================================================
SELECT throws_ok($$INSERT INTO rq_enum (label, v) VALUES ('x', 'zzz')$$, '23514', NULL, 'an enum value outside the list still returns 23514');
SELECT throws_ok($$INSERT INTO rq_text (label, v) VALUES ('x', NULL)$$, '23502', NULL, 'explicit NULL on a NOT NULL column is the column''s own error');

-- =====================================================
-- GROUP 3: real values are accepted
-- =====================================================
SELECT lives_ok($$INSERT INTO rq_ref_int (label, v) SELECT 'ok', id FROM rq_target$$, 'reference to an integer key: a value');
SELECT lives_ok($$INSERT INTO rq_ref_text (label, v) VALUES ('ok', 'public:read')$$, 'reference to a text key: a value');
SELECT lives_ok($$INSERT INTO rq_date (label, v) VALUES ('ok', '2026-01-01')$$, 'date: a value');
SELECT lives_ok($$INSERT INTO rq_dt (label, v) VALUES ('ok', '2026-01-01T00:00:00Z')$$, 'date-time: a value');
SELECT lives_ok($$INSERT INTO rq_text (label, v) VALUES ('ok', 'x')$$, 'text: a value');
SELECT lives_ok($$INSERT INTO rq_json (label, v) VALUES ('ok', '{"a": 1}')$$, 'json: a value');
SELECT lives_ok($$INSERT INTO rq_object (label, v) VALUES ('ok', '{"a": 1}')$$, 'object: a value');
SELECT lives_ok($$INSERT INTO rq_array (label, v) VALUES ('ok', '[1]')$$, 'array: a value');
SELECT lives_ok($$INSERT INTO rq_rating (label, v) VALUES ('ok', 3)$$, 'rating: a value');
SELECT lives_ok($$INSERT INTO rq_binary (label, v) VALUES ('ok', '\x01')$$, 'binary: a value');
SELECT lives_ok($$INSERT INTO rq_enum (label, v) VALUES ('ok', 'a')$$, 'enum: a value');
SELECT lives_ok($$INSERT INTO rq_enum (label, v, w) VALUES ('ok2', 'a', '')$$, 'an optional enum beside it still accepts empty');
SELECT lives_ok($$INSERT INTO rq_num (label) VALUES ('ok')$$, 'a required number: omitted takes 0, a real value');
SELECT lives_ok($$INSERT INTO rq_num (label, v) VALUES ('ok2', 0)$$, 'a required number: 0 is a real value');
SELECT lives_ok($$INSERT INTO rq_bool (label, v) VALUES ('ok', FALSE)$$, 'a required boolean: false is a real value');
SELECT lives_ok($$INSERT INTO rq_default (label) VALUES ('ok')$$, 'explicit defaults on text and enum satisfy the check when omitted');
SELECT lives_ok($$INSERT INTO rq_computed (label) VALUES ('ok')$$, 'a computed field fills a required column before the check runs');

-- =====================================================
-- GROUP 4: updates, statements and the error itself
-- =====================================================
SELECT throws_ok($$UPDATE rq_text SET v = '' WHERE label = 'ok'$$, '90258', NULL, 'an update to a missing value is refused');
SELECT throws_ok($$UPDATE rq_ref_int SET v = NULL WHERE label = 'ok'$$, '90258', NULL, 'an update of a reference to NULL is refused');
SELECT throws_ok($$INSERT INTO rq_text (label, v) VALUES ('a', 'x'), ('b', '')$$, '90258', NULL, 'one missing value fails a multi-row insert');
SELECT is((SELECT count(*)::int FROM rq_text WHERE label IN ('a', 'b')), 0, 'and no row of it is saved');
SELECT throws_ok(
    $$INSERT INTO rq_text (id, label) SELECT id, 'z' FROM rq_text WHERE label = 'ok'
      ON CONFLICT (id) DO UPDATE SET label = EXCLUDED.label$$,
    '90258', NULL, 'a partial upsert leaving a required field out is refused even when the row exists');

DO $$
DECLARE
    v_hint TEXT;
BEGIN
    INSERT INTO rq_text (label) VALUES ('x');
EXCEPTION WHEN SQLSTATE '90258' THEN
    GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT;
    PERFORM set_config('rq.hint', v_hint, true);
END $$;
SELECT is(current_setting('rq.hint')::jsonb, '{"table": "rq_text", "field_name": "v"}'::jsonb,
    '90258 names the table and the field in its hint');

-- =====================================================
-- GROUP 5: fields that get no check
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type)
VALUES ('rq_keyed', 'K', 'K', 1, 'text');
INSERT INTO entities (table_name, singular_label, plural_label, module_id) VALUES ('rq_rule', 'R', 'R', 1), ('rq_child', 'C', 'C', 1);
INSERT INTO fields (table_name, field_name, title, format, input_type, input_type_rule)
VALUES ('rq_rule', 'v', 'V', 'text', 'required', '{"if": [{"var": "label"}, "required", "hidden"]}');
INSERT INTO fields (table_name, field_name, title, format, input_type, reference_table, reference_delete_mode)
VALUES ('rq_child', 'parent_id', 'Parent', 'parent', 'required', 'rq_target', 'cascade');

SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_keyed_id_assert'), 'a key gets no check: it is already constrained');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_rule_v_assert'), 'a field with a rule gets no check: the rule can turn required off');
SELECT lives_ok($$INSERT INTO rq_rule (label) VALUES ('x')$$, 'so a field with a rule accepts a missing value');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_child_parent_id_assert'), 'a parent gets no check');
SELECT throws_ok($$INSERT INTO rq_child (label) VALUES ('x')$$, '23503', NULL, 'an omitted parent still fails the foreign key');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_num_v_assert'), 'a number gets no check');

-- =====================================================
-- GROUP 6: changes to input_type
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id) VALUES ('rq_flip', 'F', 'F', 1);
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('rq_flip', 'v', 'V', 'text', 'default');
INSERT INTO rq_flip (label, v) VALUES ('blank', '');

SELECT lives_ok($$UPDATE fields SET input_type = 'required' WHERE table_name = 'rq_flip' AND field_name = 'v'$$,
    'changing to required goes through while a row has a missing value');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), 'and adds the check');
SELECT is((SELECT convalidated FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), FALSE, 'the check goes on NOT VALID, so nothing scans under the lock');
SELECT is((SELECT v FROM rq_flip WHERE label = 'blank'), '', 'the row with the missing value is left as it is and stays readable');
SELECT throws_ok($$UPDATE rq_flip SET label = 'blank2' WHERE label = 'blank'$$, '90258', NULL,
    'an update of its other columns is refused until the value is filled in');
SELECT lives_ok($$UPDATE rq_flip SET v = 'x' WHERE label = 'blank'$$, 'an update that fills the value goes through');
SELECT throws_ok($$INSERT INTO rq_flip (label) VALUES ('x')$$, '90258', NULL, 'and it enforces new writes at once');

CREATE TEMP TABLE rq_oid ON COMMIT DROP AS SELECT oid AS o FROM pg_constraint WHERE conname = 'rq_flip_v_assert';
UPDATE fields SET input_type = 'required' WHERE table_name = 'rq_flip' AND field_name = 'v';
SELECT is((SELECT oid FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), (SELECT o FROM rq_oid), 're-saving the same mode leaves the check alone');
UPDATE fields SET default_value = 'd' WHERE table_name = 'rq_flip' AND field_name = 'v';
SELECT is((SELECT oid FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), (SELECT o FROM rq_oid), 'changing the default leaves the check alone');
UPDATE fields SET format = 'email' WHERE table_name = 'rq_flip' AND field_name = 'v';
SELECT is((SELECT oid FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), (SELECT o FROM rq_oid), 'a format with the same condition leaves the check alone');
UPDATE fields SET format = 'text', default_value = '' WHERE table_name = 'rq_flip' AND field_name = 'v';

UPDATE fields SET input_type = 'hidden' WHERE table_name = 'rq_flip' AND field_name = 'v';
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), 'changing away from required drops the check');
SELECT lives_ok($$INSERT INTO rq_flip (label, v) VALUES ('empty', '')$$, 'and the field accepts a missing value again');
DELETE FROM rq_flip WHERE label = 'empty';

UPDATE fields SET input_type = 'required' WHERE table_name = 'rq_flip' AND field_name = 'v';
UPDATE fields SET input_type_rule = '{"if": [{"var": "label"}, "required", "hidden"]}' WHERE table_name = 'rq_flip' AND field_name = 'v';
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), 'adding a rule drops the check');
INSERT INTO rq_flip (label, v) VALUES ('empty', '');
SELECT lives_ok($$UPDATE fields SET input_type_rule = '{}' WHERE table_name = 'rq_flip' AND field_name = 'v'$$,
    'removing the rule goes through while a row has a missing value');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_flip_v_assert'), 'and adds the check');
DELETE FROM rq_flip WHERE label = 'empty';

-- =====================================================
-- GROUP 7: adding a required field to a table with rows
-- =====================================================
SELECT lives_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('rq_flip', 'n1', 'N', 'text', 'required')$$,
    'a required field with no default is added to a table with rows');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_flip_n1_assert'), 'and gets its check');
SELECT is((SELECT count(*)::int FROM rq_flip WHERE n1 = ''), (SELECT count(*)::int FROM rq_flip),
    'the rows that were there hold the missing value');
SELECT throws_ok($$UPDATE rq_flip SET label = label || '!'$$, '90258', NULL, 'and refuse an update until it is filled in');
SELECT lives_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type, default_value) VALUES ('rq_flip', 'n2', 'N', 'text', 'required', '   ')$$,
    'so is one whose default is itself a missing value');
SELECT lives_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type, default_value) VALUES ('rq_flip', 'n3', 'N', 'text', 'required', 'filled')$$,
    'a required field with a real default is accepted, and every row takes it');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_flip_n3_assert'), 'and it gets its check');

-- =====================================================
-- GROUP 8: required with delete mode clear
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id) VALUES ('rq_clear', 'C', 'C', 1);
INSERT INTO fields (table_name, field_name, title, format, input_type, reference_table, reference_delete_mode)
VALUES ('rq_clear', 'c1', 'C', 'reference', 'default', 'rq_target', 'clear'),
       ('rq_clear', 'c2', 'C', 'reference', 'required', 'rq_target', 'restrict');

SELECT throws_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type, reference_table, reference_delete_mode)
                   VALUES ('rq_clear', 'c3', 'C', 'reference', 'required', 'rq_target', 'clear')$$,
    '90257', NULL, 'a new required field with delete mode clear is refused');
SELECT throws_ok($$UPDATE fields SET input_type = 'required' WHERE table_name = 'rq_clear' AND field_name = 'c1'$$,
    '90257', NULL, 'making a clearing reference required is refused');
SELECT throws_ok($$UPDATE fields SET reference_delete_mode = 'clear' WHERE table_name = 'rq_clear' AND field_name = 'c2'$$,
    '90257', NULL, 'setting clear on a required reference is refused');

-- =====================================================
-- GROUP 9: rows that were already missing a value, and renames
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id) VALUES ('rq_old', 'O', 'O', 1);
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES
    ('rq_old', 'v', 'V', 'text', 'required'),
    ('rq_old', 'other', 'Other', 'text', 'default');

RESET ROLE;
ALTER TABLE rq_old DROP CONSTRAINT rq_old_v_assert;
INSERT INTO rq_old (label, v, other) VALUES ('old', '', 'o');
SELECT common.dd_add_required_check(f, 'rq_old') FROM fields f WHERE f.table_name = 'rq_old' AND f.field_name = 'v';
SELECT authenticate_as('user3');

SELECT is((SELECT other FROM rq_old WHERE label = 'old'), 'o', 'a row with a missing value under the check stays readable');
SELECT throws_ok($$UPDATE rq_old SET other = 'p' WHERE label = 'old'$$, '90258', NULL, 'an update of its other columns is refused');

SELECT lives_ok($$UPDATE fields SET field_name = 'renamed' WHERE table_name = 'rq_old' AND field_name = 'v'$$,
    'renaming the field is not refused because of that row');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_old_renamed_assert') AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_old_v_assert'),
    'the check moves to the new name');
DO $$
DECLARE
    v_hint TEXT;
BEGIN
    INSERT INTO rq_old (label) VALUES ('x');
EXCEPTION WHEN SQLSTATE '90258' THEN
    GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT;
    PERFORM set_config('rq.hint', v_hint, true);
END $$;
SELECT is(current_setting('rq.hint')::jsonb ->> 'field_name', 'renamed', 'the error names the field''s new name');

SELECT lives_ok($$UPDATE rq_old SET renamed = 'filled' WHERE label = 'old'$$, 'an update that fills the value works');

UPDATE entities SET table_name = 'rq_old2', plural = 'rq_old2', singular = 'rq_old2' WHERE table_name = 'rq_old';
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_old2_renamed_assert'), 'renaming the entity renames the check');
DO $$
DECLARE
    v_hint TEXT;
BEGIN
    INSERT INTO rq_old2 (label) VALUES ('x');
EXCEPTION WHEN SQLSTATE '90258' THEN
    GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT;
    PERFORM set_config('rq.hint', v_hint, true);
END $$;
SELECT is(current_setting('rq.hint')::jsonb ->> 'table', 'rq_old2', 'the error names the entity''s new name');

-- =====================================================
-- GROUP 10: labels follow the same rule
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id) VALUES ('rq_label', 'L', 'L', 1);
INSERT INTO entities (table_name, singular_label, plural_label, module_id, entity_type) VALUES ('rq_link', 'J', 'J', 1, 'junction');
INSERT INTO fields (table_name, field_name, title, format, input_type, reference_table, reference_delete_mode)
VALUES ('rq_link', 'left_id', 'Left', 'parent', 'required', 'rq_target', 'cascade'),
       ('rq_link', 'right_id', 'Right', 'parent', 'required', 'rq_target', 'cascade');

SELECT is((SELECT input_type FROM fields WHERE table_name = 'rq_label' AND field_name = 'label'), 'required', 'an auto-generated label is required');
SELECT throws_ok($$INSERT INTO rq_label DEFAULT VALUES$$, '90258', NULL, 'so a record with no label is refused');
SELECT throws_ok($$INSERT INTO rq_link (left_id, right_id) SELECT id, id FROM rq_target$$, '90258', NULL, 'on a junction too, because nothing about a label is special');
UPDATE fields SET input_type = 'default' WHERE table_name = 'rq_link' AND field_name = 'label';
SELECT lives_ok($$INSERT INTO rq_link (left_id, right_id) SELECT id, id FROM rq_target$$, 'a junction that does not require its label says so in its metadata');
SELECT is((SELECT public._label(l) FROM rq_link l), 'target › target', 'and its label still composes from the records it links');

-- =====================================================
-- GROUP 11: is_a and has_a
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix) VALUES ('rq_fam', 'F', 'F', 1, 'typeid', 'rqfam');
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('rq_fam', 'base_v', 'B', 'text', 'required');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity) VALUES ('rq_fam_sub', 'S', 'S', 1, 'is_a', 'rqsub', 'rq_fam');
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('rq_fam_sub', 'sub_v', 'S', 'text', 'required');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, id_refentity) VALUES ('rq_fam_part', 'P', 'P', 1, 'has_a', 'rq_fam');
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('rq_fam_part', 'part_v', 'P', 'text', 'required');

SELECT throws_ok($$INSERT INTO rq_fam_sub (label, base_v) VALUES ('x', 'b')$$, '90258', NULL, 'is_a: a write through the view missing the entity''s own field is refused');
SELECT throws_ok($$INSERT INTO rq_fam_sub (label, sub_v) VALUES ('x', 's')$$, '90258', NULL, 'is_a: a write through the view missing a base''s field is refused');
SELECT lives_ok($$INSERT INTO rq_fam_sub (label, base_v, sub_v) VALUES ('x', 'b', 's')$$, 'is_a: a complete write is accepted');
DO $$
DECLARE
    v_hint TEXT;
BEGIN
    INSERT INTO rq_fam_sub (label, base_v) VALUES ('y', 'b');
EXCEPTION WHEN SQLSTATE '90258' THEN
    GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT;
    PERFORM set_config('rq.hint', v_hint, true);
END $$;
SELECT is(current_setting('rq.hint')::jsonb ->> 'table', 'rq_fam_sub', 'the error names the entity, not its _ext table');

SELECT lives_ok($$INSERT INTO rq_fam (label, base_v) VALUES ('root', 'b')$$, 'has_a: a record without the part is accepted, because the check lives with the part');
SELECT throws_ok($$INSERT INTO rq_fam_part (id) SELECT id FROM rq_fam WHERE label = 'root'$$, '90258', NULL, 'has_a: attaching the part without its required field is refused');
SELECT lives_ok($$INSERT INTO rq_fam_part (id, part_v) SELECT id, 'p' FROM rq_fam WHERE label = 'root'$$, 'has_a: attaching it with the field is accepted');

-- =====================================================
-- GROUP 12: adoption only adds what is missing
-- =====================================================
RESET ROLE;
CREATE TABLE public.rq_adopt (
    id BIGSERIAL PRIMARY KEY,
    label TEXT NOT NULL DEFAULT '',
    qty INTEGER CHECK (qty > 0),
    clean TEXT NOT NULL DEFAULT 'c',
    dirty TEXT NOT NULL DEFAULT '',
    st TEXT NOT NULL DEFAULT 'a',
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'semantius_owner') THEN
        ALTER TABLE public.rq_adopt OWNER TO semantius_owner;
        ALTER SEQUENCE public.rq_adopt_id_seq OWNER TO semantius_owner;
    END IF;
END $$;
INSERT INTO public.rq_adopt (label, qty, clean, dirty, st) VALUES ('one', 1, 'c', '', 'unlisted');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, managed) VALUES ('rq_adopt', 'A', 'A', 1, FALSE);
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES
    ('rq_adopt', 'qty', 'Q', 'int32', 'default'),
    ('rq_adopt', 'clean', 'C', 'text', 'required'),
    ('rq_adopt', 'dirty', 'D', 'text', 'required');
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values) VALUES
    ('rq_adopt', 'st', 'S', 'enum', 'default', '["a", "b"]');

UPDATE entities SET managed = TRUE WHERE table_name = 'rq_adopt';

SELECT is(pg_get_constraintdef((SELECT oid FROM pg_constraint WHERE conname = 'rq_adopt_qty_check')), 'CHECK ((qty > 0))',
    'adoption leaves the table''s own inline check untouched');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_adopt_clean_assert'), 'a required column with clean rows gets its check');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_adopt_dirty_assert'), 'a required column with missing values is left unenforced');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_adopt_st_check'), 'an enum column gets its check although a row holds another value');
SELECT is((SELECT st FROM rq_adopt), 'unlisted', 'and no row was changed');

-- =====================================================
-- GROUP 13: required checks of existing fields, one table at a time
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id)
SELECT t, t, t, 1 FROM unnest(ARRAY['rq_inst_a', 'rq_inst_b', 'rq_inst_c', 'rq_inst_d']) AS t;
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES
    ('rq_inst_a', 'v', 'V', 'text', 'required'),
    ('rq_inst_b', 'v', 'V', 'text', 'required');
INSERT INTO fields (table_name, field_name, title, format, input_type, reference_table, reference_delete_mode) VALUES
    ('rq_inst_c', 'v', 'V', 'reference', 'default', 'rq_target', 'clear');
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values) VALUES
    ('rq_inst_d', 'v', 'V', 'enum', 'required', '["a", "b"]');

-- Required fields that have no check: rq_inst_b with a row that has no value,
-- rq_inst_c a reference with delete mode clear, made required past its guard.
-- rq_inst_d is a required enum without an explicit default whose column
-- default is its first value rather than ''.
ALTER TABLE rq_inst_a DROP CONSTRAINT rq_inst_a_v_assert;
ALTER TABLE rq_inst_b DROP CONSTRAINT rq_inst_b_v_assert;
ALTER TABLE rq_inst_d ALTER COLUMN v SET DEFAULT 'a';
INSERT INTO rq_inst_b (label, v) VALUES ('blank', '');
ALTER TABLE fields DISABLE TRIGGER validate_required_delete_mode_trigger;
UPDATE fields SET input_type = 'required' WHERE table_name = 'rq_inst_c' AND field_name = 'v';
ALTER TABLE fields ENABLE TRIGGER validate_required_delete_mode_trigger;
ALTER TABLE rq_inst_c DROP CONSTRAINT rq_inst_c_v_assert;

SELECT is((SELECT p_table FROM common.dd_install_missing_checks('rq_inst_')), 'rq_inst_a', 'one call handles the next table and names it');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_inst_a_v_assert'), 'a field with no check gets one');
SELECT is((SELECT p_skipped FROM common.dd_install_missing_checks('rq_inst_')), '[]'::jsonb, 'a second pass finds nothing to do');

SELECT is((SELECT p_skipped -> 0 ->> 'reason' FROM common.dd_install_missing_checks('rq_inst_a')), 'rows have no value for it',
    'a field whose rows have missing values is skipped and reported');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_inst_b_v_assert'), 'so its writers keep working');
UPDATE rq_inst_b SET v = 'x';
SELECT is((SELECT p_skipped FROM common.dd_install_missing_checks('rq_inst_a')), '[]'::jsonb, 'a later pass finds it clean');
SELECT ok(EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_inst_b_v_assert'), 'and adds its check');

SELECT is((SELECT p_skipped -> 0 ->> 'reason' FROM common.dd_install_missing_checks('rq_inst_b')), 'its delete mode is clear',
    'a required field with delete mode clear is skipped, because the check would fail every parent delete');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rq_inst_c_v_assert'), 'and gets no check');
SELECT lives_ok($$UPDATE fields SET description = 'd' WHERE table_name = 'rq_inst_c' AND field_name = 'v'$$,
    'such a field stays editable');

SELECT common.dd_install_missing_checks('rq_inst_c');
SELECT is((SELECT column_default FROM information_schema.columns WHERE table_name = 'rq_inst_d' AND column_name = 'v'), '''''::text',
    'a required enum''s first value default is reset, so an omitted value is refused');

-- The default of an is_a view is a copy, so the family has to be rebuilt with it.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix) VALUES ('rq_inst_e', 'E', 'E', 1, 'typeid', 'rqinste');
INSERT INTO fields (table_name, field_name, title, format, input_type, enum_values) VALUES ('rq_inst_e', 's', 'S', 'enum', 'required', '["a", "b"]');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity) VALUES ('rq_inst_e_sub', 'S', 'S', 1, 'is_a', 'rqinsts', 'rq_inst_e');
ALTER TABLE rq_inst_e ALTER COLUMN s SET DEFAULT 'a';
ALTER VIEW rq_inst_e_sub ALTER COLUMN s SET DEFAULT 'a';
SELECT common.dd_install_missing_checks('rq_inst_d');
SELECT is((SELECT column_default FROM information_schema.columns WHERE table_name = 'rq_inst_e_sub' AND column_name = 's'), '''''::text',
    'the is_a view takes the reset default too');

-- =====================================================
-- GROUP 14: required on a computed field
-- =====================================================
-- The rules run in a BEFORE trigger and the check is a CHECK constraint, which
-- PostgreSQL evaluates on the finished row. So the check judges the value the
-- rule produced, never the one the writer sent: a rule that fills the field
-- satisfies it, and a rule that leaves the field without a value is refused
-- whatever the writer submitted. Applying a rule to existing records is covered
-- by 0655_test_computed_backfill.sql.
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id)
SELECT t, t, t, 1 FROM unnest(ARRAY['rq_cr', 'rq_cr_date']) AS t;
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES
    ('rq_cr',      'src', 'Src', 'text', 'default'),
    ('rq_cr',      'v',   'V',   'text', 'required'),
    ('rq_cr_date', 'src', 'Src', 'date', 'default'),
    ('rq_cr_date', 'v',   'V',   'date', 'required');
UPDATE entities SET computed_fields = '[{"name": "v", "jsonlogic": {"var": "src"}}]'
 WHERE table_name IN ('rq_cr', 'rq_cr_date');

-- insert
SELECT lives_ok($$INSERT INTO rq_cr (label, src) VALUES ('a', 'x')$$, 'a rule that yields a value satisfies the check');
SELECT is((SELECT v FROM rq_cr WHERE label = 'a'), 'x', 'and the field holds the computed value');
SELECT throws_ok($$INSERT INTO rq_cr (label) VALUES ('b')$$, '90258', NULL, 'a rule that yields no value is refused');
SELECT throws_ok($$INSERT INTO rq_cr (label, src) VALUES ('b', ' ')$$, '90258', NULL, 'and so is a rule that yields blank text');
SELECT is(catch_error_hint($$INSERT INTO rq_cr (label) VALUES ('b')$$) ->> 'field_name', 'v', 'the error names the computed field');
SELECT throws_ok($$INSERT INTO rq_cr (label, src, v) VALUES ('b', '', 'typed')$$, '90258', NULL,
    'a value the writer sends does not stand in for a rule that yields none');
SELECT lives_ok($$INSERT INTO rq_cr (label, src, v) VALUES ('c', 'y', 'typed')$$, 'a value the writer sends with a rule that yields one is accepted');
SELECT is((SELECT v FROM rq_cr WHERE label = 'c'), 'y', 'and the rule''s value is the one saved');
SELECT throws_ok($$INSERT INTO rq_cr (label, src) VALUES ('m1', 'p'), ('m2', '')$$, '90258', NULL, 'one record whose rule yields no value fails a multi-row insert');
SELECT is((SELECT count(*)::int FROM rq_cr WHERE label IN ('m1', 'm2')), 0, 'and no row of it is saved');

-- update
SELECT lives_ok($$UPDATE rq_cr SET src = 'z' WHERE label = 'a'$$, 'an update of the source recomputes the field');
SELECT is((SELECT v FROM rq_cr WHERE label = 'a'), 'z', 'and the new value is saved');
SELECT throws_ok($$UPDATE rq_cr SET src = '' WHERE label = 'a'$$, '90258', NULL, 'an update after which the rule yields no value is refused');
SELECT is((SELECT v FROM rq_cr WHERE label = 'a'), 'z', 'and the record keeps its value');
SELECT throws_ok($$UPDATE rq_cr SET src = '', v = 'typed' WHERE label = 'a'$$, '90258', NULL, 'a value sent with that update does not help');
SELECT lives_ok($$UPDATE rq_cr SET v = '' WHERE label = 'a'$$, 'an update that blanks the computed field itself is accepted, because the rule refills it');
SELECT is((SELECT v FROM rq_cr WHERE label = 'a'), 'z', 'and the record holds the rule''s value');

-- a nullable format: the missing value is NULL
SELECT lives_ok($$INSERT INTO rq_cr_date (label, src) VALUES ('a', '2026-01-01')$$, 'a nullable format: a rule that yields a value satisfies the check');
SELECT is((SELECT v FROM rq_cr_date WHERE label = 'a'), '2026-01-01'::date, 'and the field holds it');
SELECT throws_ok($$INSERT INTO rq_cr_date (label) VALUES ('b')$$, '90258', NULL, 'a nullable format: a rule that yields NULL is refused');

-- is_a and has_a: the rules run in the write routine, and the check lives on the
-- entity's own table
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix) VALUES ('rq_cr_fam', 'F', 'F', 1, 'typeid', 'rqcrfam');
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('rq_cr_fam', 'base_src', 'B', 'text', 'default');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity) VALUES ('rq_cr_sub', 'S', 'S', 1, 'is_a', 'rqcrsub', 'rq_cr_fam');
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('rq_cr_sub', 'sub_v', 'S', 'text', 'required');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, id_refentity) VALUES ('rq_cr_part', 'P', 'P', 1, 'has_a', 'rq_cr_fam');
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES
    ('rq_cr_part', 'part_src', 'PS', 'text', 'default'),
    ('rq_cr_part', 'part_v',   'PV', 'text', 'required');
UPDATE entities SET computed_fields = '[{"name": "sub_v", "jsonlogic": {"var": "base_src"}}]' WHERE table_name = 'rq_cr_sub';
UPDATE entities SET computed_fields = '[{"name": "part_v", "jsonlogic": {"var": "part_src"}}]' WHERE table_name = 'rq_cr_part';

SELECT lives_ok($$INSERT INTO rq_cr_sub (label, base_src) VALUES ('s1', 'b')$$, 'is_a: a rule that yields a value satisfies the check');
SELECT is((SELECT sub_v FROM rq_cr_sub WHERE label = 's1'), 'b', 'is_a: and the field holds the computed value');
SELECT throws_ok($$INSERT INTO rq_cr_sub (label) VALUES ('s2')$$, '90258', NULL, 'is_a: a rule that yields no value is refused');
SELECT is(catch_error_hint($$INSERT INTO rq_cr_sub (label) VALUES ('s2')$$) ->> 'table', 'rq_cr_sub', 'is_a: and the error names the entity');
SELECT lives_ok($$UPDATE rq_cr_sub SET base_src = 'c' WHERE label = 's1'$$, 'is_a: an update of the source recomputes the field');
SELECT is((SELECT sub_v FROM rq_cr_sub WHERE label = 's1'), 'c', 'is_a: and the new value is saved');
SELECT throws_ok($$UPDATE rq_cr_sub SET base_src = '' WHERE label = 's1'$$, '90258', NULL, 'is_a: an update after which the rule yields no value is refused');

INSERT INTO rq_cr_fam (label) VALUES ('root');
SELECT throws_ok($$INSERT INTO rq_cr_part (id) SELECT id FROM rq_cr_fam WHERE label = 'root'$$, '90258', NULL,
    'has_a: attaching the part when the rule yields no value is refused');
SELECT lives_ok($$INSERT INTO rq_cr_part (id, part_src) SELECT id, 'p' FROM rq_cr_fam WHERE label = 'root'$$,
    'has_a: attaching it when the rule yields a value is accepted');
SELECT is((SELECT part_v FROM rq_cr_part WHERE label = 'root'), 'p', 'has_a: and the field holds the computed value');
SELECT throws_ok($$UPDATE rq_cr_part SET part_src = '' WHERE label = 'root'$$, '90258', NULL, 'has_a: an update after which the rule yields no value is refused');

-- =====================================================
-- GROUP 15: entities the platform inserts rows into
-- =====================================================
-- A first sign-in inserts a users row with the identity provider's claims and
-- nothing else, and the platform writes the rows of user_roles, role_permissions,
-- raci_events and the catalog the same way. A required field of the admin's there
-- must take a value from its default, or the platform's own insert fails.
SELECT throws_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('users', 'rq_badge', 'Badge', 'text', 'required')$$,
    '90216', NULL, 'a required field on users without a default is refused');
SELECT is(catch_error_hint($$INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('users', 'rq_badge', 'Badge', 'text', 'required')$$) - 'hint',
    '{"table": "users", "field_name": "rq_badge"}'::jsonb, '90216 names the table and the field in its hint');
SELECT throws_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('users', 'rq_photo', 'Photo', 'file', 'required')$$,
    '90216', NULL, 'and so is a required file, which no default fills');
SELECT throws_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type, reference_table, reference_delete_mode, default_value)
                   VALUES ('users', 'rq_mentor', 'Mentor', 'reference', 'required', 'users', 'restrict', 'CURRENT_USER')$$,
    '90216', NULL, 'the current-user default does not count: a first sign-in has no signed-in user');
SELECT lives_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type, default_value) VALUES ('users', 'rq_team', 'Team', 'text', 'required', 'none')$$,
    'a default that meets the requirement is accepted');
SELECT throws_ok($$UPDATE fields SET default_value = '' WHERE table_name = 'users' AND field_name = 'rq_team'$$,
    '90216', NULL, 'and cannot be taken away');
SELECT lives_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type, input_type_rule)
                  VALUES ('users', 'rq_ruled', 'Ruled', 'text', 'required', '{"if": [{"var": "email"}, "required", "hidden"]}')$$,
    'a field with an input_type_rule is accepted: it gets no check, and the form requires it');

INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('users', 'rq_nick', 'Nick', 'text', 'default');
SELECT throws_ok($$UPDATE fields SET input_type = 'required' WHERE table_name = 'users' AND field_name = 'rq_nick'$$,
    '90216', NULL, 'an existing field on users cannot be made required without a default either');

SELECT throws_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('raci_events', 'rq_note', 'Note', 'text', 'required')$$,
    '90216', NULL, 'the same holds on raci_events, which a gated state change inserts into');
SELECT throws_ok($$INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('roles', 'rq_code', 'Code', 'text', 'required')$$,
    '90216', NULL, 'and on roles, which a .jsonc file inserts into');
SELECT lives_ok($$UPDATE fields SET description = 'The process' WHERE table_name = 'raci_events' AND field_name = 'process_id'$$,
    'the platform''s own required fields there are not affected');

-- A field that already breaks the rule stays editable. The check this puts on
-- raci_events matters to no row here: nothing below writes one.
RESET ROLE;
INSERT INTO fields (table_name, field_name, title, format, input_type) VALUES ('raci_events', 'rq_old', 'Old', 'text', 'default');
ALTER TABLE fields DISABLE TRIGGER validate_required_platform_insert_trigger;
UPDATE fields SET input_type = 'required' WHERE table_name = 'raci_events' AND field_name = 'rq_old';
ALTER TABLE fields ENABLE TRIGGER validate_required_platform_insert_trigger;
SELECT authenticate_as('user3');
SELECT lives_ok($$UPDATE fields SET description = 'd' WHERE table_name = 'raci_events' AND field_name = 'rq_old'$$,
    'a field that already breaks the rule stays editable');

SELECT * FROM finish();
ROLLBACK;
