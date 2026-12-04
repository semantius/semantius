-- Test composed record labels: label_parent + _label / <fk>_label
-- Covers composition, fallback/degrade, security (viewer-relative, no leak),
-- currency, junctions, discovery, name reservation, validation,
-- and the labels of is_a and has_a entities, which are functions of their views.
BEGIN;

SELECT plan(46);

-- =====================================================
-- SETUP: build a candidate -> application -> interview -> scorecard identity chain
-- (spines are nullable 'reference' FKs with ON DELETE clear so null/degrade/delete cases work),
-- plus a heuristic junction (two parent legs to candidates). Done as admin (user3).
-- =====================================================
SELECT authenticate_as('user3');

-- lt_candidates: root, intrinsic label. view='admin' so user1 cannot read it (security tests).
INSERT INTO entities (table_name, singular, singular_label, plural_label, description, module_id, view_permission, edit_permission, id_column, label_column)
VALUES ('lt_candidates', 'lt_candidate', 'Candidate', 'Candidates', 'test candidates', 1, 'admin', 'admin', 'id', 'full_name');

-- lt_applications: relational, spine = candidate_id. view public so user1 can read the child.
INSERT INTO entities (table_name, singular, singular_label, plural_label, description, module_id, view_permission, edit_permission, id_column, label_column)
VALUES ('lt_applications', 'lt_application', 'Application', 'Applications', 'test applications', 1, 'public:read', 'admin', 'id', 'job_title');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_applications', 'candidate_id', 'Candidate', 'reference', 20, 'lt_candidates', 'clear');
UPDATE entities SET label_parent = 'candidate_id' WHERE table_name = 'lt_applications';
-- app3 below has an empty local label on purpose, so this label is not required.
UPDATE fields SET input_type = 'default' WHERE table_name = 'lt_applications' AND field_name = 'job_title';

-- lt_interviews: relational, spine = application_id.
INSERT INTO entities (table_name, singular, singular_label, plural_label, description, module_id, view_permission, edit_permission, id_column, label_column)
VALUES ('lt_interviews', 'lt_interview', 'Interview', 'Interviews', 'test interviews', 1, 'public:read', 'admin', 'id', 'stage');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_interviews', 'application_id', 'Application', 'reference', 20, 'lt_applications', 'clear');
UPDATE entities SET label_parent = 'application_id' WHERE table_name = 'lt_interviews';

-- lt_scorecards: relational, spine = interview_id (the original "Scorecard 6" problem).
INSERT INTO entities (table_name, singular, singular_label, plural_label, description, module_id, view_permission, edit_permission, id_column, label_column)
VALUES ('lt_scorecards', 'lt_scorecard', 'Scorecard', 'Scorecards', 'test scorecards', 1, 'public:read', 'admin', 'id', 'score_date');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_scorecards', 'interview_id', 'Interview', 'reference', 20, 'lt_interviews', 'clear');
UPDATE entities SET label_parent = 'interview_id' WHERE table_name = 'lt_scorecards';

-- lt_link: heuristic junction (two parent legs to candidates, no payload field).
INSERT INTO entities (table_name, singular, singular_label, plural_label, description, module_id, view_permission, edit_permission, id_column, label_column)
VALUES ('lt_link', 'lt_link', 'Link', 'Links', 'test junction', 1, 'public:read', 'admin', 'id', 'label');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_link', 'left_id', 'Left', 'parent', 20, 'lt_candidates', 'cascade'),
       ('lt_link', 'right_id', 'Right', 'parent', 30, 'lt_candidates', 'cascade');

-- Data
INSERT INTO lt_candidates (full_name) VALUES ('Chen Wei'), ('Jane Roe'), ('Temp Cand');
INSERT INTO lt_applications (job_title, candidate_id)
VALUES ('Sr Backend Engineer', (SELECT id FROM lt_candidates WHERE full_name = 'Chen Wei'));
INSERT INTO lt_interviews (stage, application_id)
VALUES ('phone screen', (SELECT id FROM lt_applications WHERE job_title = 'Sr Backend Engineer'));
INSERT INTO lt_scorecards (score_date, interview_id)
VALUES ('2026-06-13', (SELECT id FROM lt_interviews WHERE stage = 'phone screen'));
-- app2: null spine (A5); app3: empty local + spine set (A7); app4 on Temp Cand (D3 delete)
INSERT INTO lt_applications (job_title, candidate_id) VALUES ('Solo App', NULL);
INSERT INTO lt_applications (job_title, candidate_id)
VALUES ('', (SELECT id FROM lt_candidates WHERE full_name = 'Chen Wei'));
INSERT INTO lt_applications (job_title, candidate_id)
VALUES ('Temp App', (SELECT id FROM lt_candidates WHERE full_name = 'Temp Cand'));
-- junction row pairing Chen Wei (left) and Jane Roe (right)
INSERT INTO lt_link (label, left_id, right_id)
VALUES ('pair',
        (SELECT id FROM lt_candidates WHERE full_name = 'Chen Wei'),
        (SELECT id FROM lt_candidates WHERE full_name = 'Jane Roe'));

-- =====================================================
-- A. Composition (as admin / full visibility)
-- =====================================================
SELECT is(
    (SELECT public._label(c) FROM lt_candidates c WHERE c.full_name = 'Chen Wei'),
    'Chen Wei',
    'A1: root entity _label is the local label');

SELECT is(
    (SELECT public._label(a) FROM lt_applications a WHERE a.job_title = 'Sr Backend Engineer'),
    'Chen Wei › Sr Backend Engineer',
    'A2: relational _label folds parent._label › local');

SELECT is(
    (SELECT public._label(s) FROM lt_scorecards s WHERE s.score_date = '2026-06-13'),
    'Chen Wei › Sr Backend Engineer › phone screen › 2026-06-13',
    'A4: depth-3 chain folds the candidate into the scorecard label');

SELECT is(
    (SELECT public.interview_id_label(s) FROM lt_scorecards s WHERE s.score_date = '2026-06-13'),
    'Chen Wei › Sr Backend Engineer › phone screen',
    'B1: <fk>_label companion equals the parent composed label');

SELECT is(
    (SELECT public._label(a) FROM lt_applications a WHERE a.job_title = 'Solo App'),
    'Solo App',
    'A5: null spine degrades to local label (no leading separator)');

SELECT is(
    (SELECT public._label(a) FROM lt_applications a WHERE a.candidate_id IS NOT NULL AND a.job_title = ''),
    'Chen Wei',
    'A7: empty local + spine set yields parent chain only (no trailing separator)');

SELECT ok(
    (SELECT public.candidate_id_label(a) FROM lt_applications a WHERE a.job_title = 'Solo App') IS NULL,
    'B3: companion of a null FK is null');

-- =====================================================
-- J. Junction (as admin)
-- =====================================================
SELECT is(
    (SELECT public._label(l) FROM lt_link l WHERE l.label = 'pair'),
    'Chen Wei › Jane Roe',
    'J1/J2: junction _label combines its parent legs (no local term)');

-- =====================================================
-- D. Currency (no write to descendants)
-- =====================================================
UPDATE lt_candidates SET full_name = 'Chen Wei Updated' WHERE full_name = 'Chen Wei';
SELECT is(
    (SELECT public._label(a) FROM lt_applications a WHERE a.job_title = 'Sr Backend Engineer'),
    'Chen Wei Updated › Sr Backend Engineer',
    'D1: renaming an ancestor is reflected on next read, no descendant write');

UPDATE lt_applications SET candidate_id = (SELECT id FROM lt_candidates WHERE full_name = 'Jane Roe')
WHERE job_title = 'Solo App';
SELECT is(
    (SELECT public._label(a) FROM lt_applications a WHERE a.job_title = 'Solo App'),
    'Jane Roe › Solo App',
    'D2: re-pointing the spine FK changes _label immediately');

DELETE FROM lt_candidates WHERE full_name = 'Temp Cand';
SELECT is(
    (SELECT public._label(a) FROM lt_applications a WHERE a.job_title = 'Temp App'),
    'Temp App',
    'D3: deleting the parent (ON DELETE clear) degrades to local');

-- =====================================================
-- H. Discovery via get_schema — derived label columns are ORDINARY properties,
-- discriminated only by ctype (_label / fk_label); there is no separate list.
-- =====================================================
SELECT is(
    (public.get_schema('lt_applications')::jsonb)->'properties'->'_label'->>'ctype',
    '_label',
    'H1: _label is a property, discriminated by ctype "_label"');

SELECT is(
    (public.get_schema('lt_applications')::jsonb)->'properties'->'_label'->>'source',
    'candidate_id',
    'H9: _label property source reflects the spine FK (label_parent)');

SELECT is(
    (public.get_schema('lt_applications')::jsonb)->'properties'->'candidate_id_label'->>'ctype',
    'fk_label',
    'H4: <fk>_label companion is a property with ctype "fk_label"');

SELECT is(
    (public.get_schema('lt_applications')::jsonb)->'properties'->'candidate_id_label'->>'reference_table',
    'lt_candidates',
    'H4: <fk>_label companion property names its referenced table');

SELECT ok(
    NOT ((public.get_schema('lt_applications')::jsonb) ? 'label_columns'),
    'no separate label_columns list — derived columns live in properties');

-- =====================================================
-- F. Name reservation and label_parent validation — still admin
-- =====================================================
SELECT throws_ok(
    $$INSERT INTO fields (table_name, field_name, title, format) VALUES ('lt_scorecards', '_secret', 'X', 'text')$$,
    '90224', NULL,
    'F1: field name starting with "_" is rejected');

-- The "_label" SUFFIX is NOT reserved: denormalized display columns like customer_label are common.
SELECT lives_ok(
    $$INSERT INTO fields (table_name, field_name, title, format) VALUES ('lt_scorecards', 'customer_label', 'X', 'text')$$,
    'F2: a field name ending in "_label" is allowed (suffix is not reserved)');

SELECT lives_ok(
    $$INSERT INTO fields (table_name, field_name, title, format) VALUES ('lt_scorecards', 'extra_note', 'Note', 'text')$$,
    'F3: an ordinary field name is allowed');

-- Collision-aware: a REAL column that owns a <fk>_label name wins over the generated companion.
-- lt_scorecards has the FK interview_id (companion interview_id_label); add a real interview_id_label.
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('lt_scorecards', 'interview_id_label', 'Authored Label', 'text', 80);
SELECT ok(
    ((public.get_schema('lt_scorecards')::jsonb)->'properties' ? 'interview_id_label')
    AND COALESCE((public.get_schema('lt_scorecards')::jsonb)->'properties'->'interview_id_label'->>'ctype','') <> 'fk_label',
    'collision: the authored interview_id_label is a normal property, not a generated fk_label companion');
SELECT is(
    (SELECT s.interview_id_label FROM lt_scorecards s WHERE s.score_date = '2026-06-13'),
    '',
    'collision: the real column wins (returns its own value, not the composed label)');

SELECT throws_ok(
    $$UPDATE entities SET label_parent = 'score_date' WHERE table_name = 'lt_scorecards'$$,
    '90227', NULL,
    'F6: label_parent naming a non-FK field is rejected');

SELECT throws_ok(
    $$UPDATE entities SET label_parent = 'no_such_field' WHERE table_name = 'lt_scorecards'$$,
    '90226', NULL,
    'F7: label_parent naming a non-existent field is rejected');

-- self-reference: a spine FK pointing at its own entity is rejected
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_candidates', 'self_ref', 'Self', 'reference', 50, 'lt_candidates', 'clear');
SELECT throws_ok(
    $$UPDATE entities SET label_parent = 'self_ref' WHERE table_name = 'lt_candidates'$$,
    '90228', NULL,
    'F8a: self-referential label_parent is rejected');

-- cycle: candidates -> applications -> candidates
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_candidates', 'app_ref', 'App', 'reference', 60, 'lt_applications', 'clear');
SELECT throws_ok(
    $$UPDATE entities SET label_parent = 'app_ref' WHERE table_name = 'lt_candidates'$$,
    '90230', NULL,
    'F8b: a label_parent edit forming a cycle is rejected');

-- label_parent targeting a junction (F10) and set on a junction (F11)
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_scorecards', 'link_ref', 'Link', 'reference', 70, 'lt_link', 'clear');
SELECT throws_ok(
    $$UPDATE entities SET label_parent = 'link_ref' WHERE table_name = 'lt_scorecards'$$,
    '90229', NULL,
    'F10: label_parent targeting a junction is rejected');

SELECT throws_ok(
    $$UPDATE entities SET label_parent = 'left_id' WHERE table_name = 'lt_link'$$,
    '90225', NULL,
    'F11: label_parent set on a junction entity is rejected');

-- =====================================================
-- K. The label rebuild is skipped for a field that cannot change a body
-- =====================================================
-- rebuild_entity_function_columns drops and recreates _label plus one function
-- per reference field, and every one of those is a DDL event. Most fields
-- cannot change any of those bodies, so dd_function_columns_sync_field() skips the
-- rebuild for them on INSERT. Skipping one that WAS needed fails silently - a
-- stale <fk>_label keeps answering with the old body - so each case below
-- checks the identity of the generated function, not just its output: a
-- rebuild drops and recreates, so the OID moves.
--
-- Two of the gate's five branches are not separate tests here. label_parent:
-- validate_label_parent only accepts a reference/parent field as a spine, so
-- inserting one is already the reference case. label_column: the data
-- data dictionary creates the label field together with the entity and refuses to
-- delete it afterwards, so that branch fires on every entity creation - every
-- composition assertion above depends on it.
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular, singular_label, plural_label, description, module_id, view_permission, edit_permission, id_column, label_column)
VALUES ('lt_gate', 'lt_gate', 'Gate', 'Gates', 'label rebuild gate probe', 1, 'public:read', 'admin', 'id', 'label');
INSERT INTO lt_gate (label) VALUES ('gate one');

CREATE TEMP TABLE lt_oid(tag text, oid oid);
INSERT INTO lt_oid VALUES ('start', to_regprocedure('public._label(public.lt_gate)')::oid);

-- A plain scalar field: no body reads it, so no rebuild.
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('lt_gate', 'note', 'Note', 'string', 30);

SELECT is(
    to_regprocedure('public._label(public.lt_gate)')::oid,
    (SELECT oid FROM lt_oid WHERE tag = 'start'),
    'K1: a plain scalar field does not rebuild the label functions');

SELECT is(
    (SELECT public._label(g) FROM lt_gate g WHERE g.label = 'gate one'),
    'gate one',
    'K1: and the composed label still answers');

-- A reference field adds an <fk>_label companion, so it must rebuild.
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('lt_gate', 'cand_id', 'Candidate', 'reference', 40, 'lt_candidates', 'clear');

SELECT isnt(
    to_regprocedure('public._label(public.lt_gate)')::oid,
    (SELECT oid FROM lt_oid WHERE tag = 'start'),
    'K2: a reference field rebuilds, and its cand_id_label companion exists: '
        || COALESCE(to_regprocedure('public.cand_id_label(public.lt_gate)')::text, 'MISSING'));

-- A junction is recognized by a heuristic that reads EVERY field, so one plain
-- payload field flips the _label body from the combined parent legs to the
-- local term. lt_link has two parent legs.
INSERT INTO lt_oid VALUES ('link', to_regprocedure('public._label(public.lt_link)')::oid);
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('lt_link', 'note', 'Note', 'string', 40);

SELECT isnt(
    to_regprocedure('public._label(public.lt_link)')::oid,
    (SELECT oid FROM lt_oid WHERE tag = 'link'),
    'K3: a plain field on an entity with two parent legs rebuilds');

-- A field whose name collides with an <fk>_label companion: a real column wins,
-- so the function it would shadow has to go.
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('lt_gate', 'cand_id_label', 'Candidate Label', 'string', 50);

SELECT is(
    to_regprocedure('public.cand_id_label(public.lt_gate)')::text,
    NULL,
    'K4: a field colliding with an <fk>_label companion rebuilds and drops it');

-- =====================================================
-- C/J. Security: viewer-relative labels, no parent leak (as user1, who lacks 'admin')
-- user1 can read lt_applications (public:read) but NOT lt_candidates (admin).
-- =====================================================
SELECT authenticate_as('user1');

SELECT is(
    (SELECT public._label(a) FROM lt_applications a WHERE a.job_title = 'Sr Backend Engineer'),
    'Sr Backend Engineer',
    'C2: caller who cannot read the parent sees _label degraded to local');

SELECT ok(
    (SELECT public._label(a) FROM lt_applications a WHERE a.job_title = 'Sr Backend Engineer') NOT LIKE '%Chen Wei%',
    'C2: hidden parent label never leaks through _label');

SELECT ok(
    COALESCE((SELECT public._label(l) FROM lt_link l WHERE l.label = 'pair'), '') NOT LIKE '%Chen Wei%',
    'J3: junction with hidden legs leaks nothing');

-- =====================================================
-- Labels of is_a and has_a entities
-- =====================================================
-- A derived entity's label functions take its view's row: _label is its
-- base's composed label, and every reference field of the record, inherited
-- ones included, gets its <fk>_label.

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id)
VALUES ('lb_orgs', 'Org', 'Orgs', 1);
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix)
VALUES ('lb_people', 'Person', 'People', 1, 'typeid', 'lbppl');
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode, field_order)
VALUES ('lb_people', 'referrer_id', 'Referrer', 'reference', 'lb_people', 'clear', 30),
       ('lb_people', 'org_id', 'Organization', 'reference', 'lb_orgs', 'clear', 40);
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('lb_staff', 'Staff', 'Staff', 1, 'is_a', 'lbstf', 'lb_people');
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode, field_order)
VALUES ('lb_staff', 'manager_id', 'Manager', 'reference', 'lb_people', 'clear', 30);
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, id_refentity)
VALUES ('lb_contacts', 'Contact', 'Contacts', 1, 'has_a', 'lb_people');

INSERT INTO lb_orgs (label) VALUES ('Acme');
INSERT INTO lb_people (label) VALUES ('Ada');
INSERT INTO lb_staff (label, referrer_id, manager_id, org_id)
SELECT 'Bob', p.id, p.id, o.id FROM lb_people p, lb_orgs o WHERE p.label = 'Ada';
INSERT INTO lb_contacts (id) SELECT id FROM lb_people WHERE label = 'Ada';

SELECT is((SELECT public._label(s) FROM lb_staff s WHERE s.label = 'Bob'), 'Bob',
    'family labels: _label of a subtype record is its base''s composed label');
SELECT is((SELECT public.manager_id_label(s) FROM lb_staff s WHERE s.label = 'Bob'), 'Ada',
    'family labels: a reference field of the subtype gets its <fk>_label on the view');
SELECT is((SELECT public.referrer_id_label(s) FROM lb_staff s WHERE s.label = 'Bob'), 'Ada',
    'family labels: so does a reference field it inherits');
SELECT is((SELECT public._label(c) FROM lb_contacts c), 'Ada',
    'family labels: an extension is labeled like the record it extends');

UPDATE entities SET label_parent = 'org_id' WHERE table_name = 'lb_people';
SELECT is((SELECT public._label(s) FROM lb_staff s WHERE s.label = 'Bob'), 'Acme › Bob',
    'family labels: the base''s identity spine composes into the subtype''s label');

-- An extension whose base table is not there (it was renamed directly in SQL, say, and
-- the view followed it) cannot compose its base's label, so its _label is its
-- own local label instead of a call that names a table that is gone.
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
ALTER TABLE lb_people RENAME TO lb_people_moved;
SELECT lives_ok($$SELECT public.rebuild_entity_function_columns('lb_contacts')$$,
    'family labels: the label functions of an extension are rebuilt while its base table is missing');
SELECT is((SELECT public._label(c) FROM lb_contacts c), 'Ada',
    'family labels: and its _label is the record''s own label');

-- =====================================================
-- The field an entity names as its label_parent keeps a reference format
-- =====================================================
-- label_parent is checked when the entity is written: it has to name a
-- reference or parent field. The field can change afterward, and a spine that
-- is no reference any more composes nothing: the label would fall back to the
-- record's own without a word. So the format change is refused while an entity
-- names the field. Once none does, it gets past this guard and meets
-- update_dd_field, which refuses it because leaving the reference format
-- clears reference_table, set when the field was created (90289).
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('lpf_parents',  'Lpf Parent', 'Lpf Parents',  1, 'public:read', 'admin'),
       ('lpf_children', 'Lpf Child',  'Lpf Children', 1, 'public:read', 'admin');
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode, field_order)
VALUES ('lpf_children', 'parent_id', 'Parent', 'reference', 'lpf_parents', 'clear', 20);
UPDATE entities SET label_parent = 'parent_id' WHERE table_name = 'lpf_children';

SELECT is(
    COALESCE(catch_error($$UPDATE fields SET format = 'int64', reference_table = '', reference_delete_mode = ''
                            WHERE table_name = 'lpf_children' AND field_name = 'parent_id'$$) ->> 'code', 'no error'),
    '90277',
    'label_parent: the field an entity names as its spine cannot leave the reference format');

SELECT ok(
    catch_error_hint($$UPDATE fields SET format = 'int64', reference_table = '', reference_delete_mode = ''
                        WHERE table_name = 'lpf_children' AND field_name = 'parent_id'$$)::text LIKE '%lpf_children%',
    'label_parent: and the refusal names the entity');

SELECT is(
    (SELECT format FROM fields WHERE table_name = 'lpf_children' AND field_name = 'parent_id'),
    'reference',
    'label_parent: the field is still a reference');

UPDATE fields SET format = 'reference', reference_table = 'lpf_parents', reference_delete_mode = 'clear'
 WHERE table_name = 'lpf_children' AND field_name = 'parent_id' AND format <> 'reference';
UPDATE entities SET label_parent = '' WHERE table_name = 'lpf_children';

SELECT is(
    catch_error($$UPDATE fields SET format = 'int64', reference_table = '', reference_delete_mode = ''
                   WHERE table_name = 'lpf_children' AND field_name = 'parent_id'$$) ->> 'code',
    '90289',
    'label_parent: once no entity names the field, this guard lets the change pass and the write-once reference_table refuses it');

SELECT * FROM finish();
ROLLBACK;
