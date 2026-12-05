-- fields.reference_table holds <table> or <table>:<field>. The field, a boolean
-- or filter field of the entity's record, narrows the records a lookup offers
-- and nothing else: a record that does not match it is still accepted, and the
-- foreign key stays the only check. Everything that reaches the entity's data
-- reads the table part (dd_reference_target), on an index built on that call.
--
-- Tested here: the helpers and the index; the form of the value (91100), its
-- entity (90212) and its filter field (91101); that the filter may change
-- while the entity may not (90289), the foreign key staying as it was; the
-- renames of the entity and of the filter field; the delete of the filter
-- field (91102) and the format changes already refused elsewhere; the readers
-- of the table part (90260, get_schema_children, assignees, a current-user
-- default, get_schema); multi-reference, which is a reference for now; and
-- ensure_entities with a filter field later in the document.
--
-- Fixtures: user3 = Administrator.

BEGIN;

SELECT plan(43);

-- EXPLAIN as text, for the index check.
CREATE FUNCTION pg_temp.rf_plan(p_sql TEXT) RETURNS TEXT AS $$
DECLARE
    v_line TEXT;
    v_plan TEXT := '';
BEGIN
    FOR v_line IN EXECUTE 'EXPLAIN ' || p_sql LOOP
        v_plan := v_plan || v_line || E'\n';
    END LOOP;
    RETURN v_plan;
END;
$$ LANGUAGE plpgsql;

-- =====================================================
-- PART 1: the helpers and the index
-- =====================================================
SELECT is(
    concat_ws('|', dd_reference_target('users:is_active_user'), dd_reference_filter('users:is_active_user'),
                   dd_reference_target('users'), dd_reference_filter('users')),
    'users|is_active_user|users|',
    'dd_reference_target and dd_reference_filter split <table>:<field>');

-- The pinned search_path keeps the helper from being inlined, so the index has
-- to be built on the call itself for a lookup by the call to find it.
SET LOCAL enable_seqscan = off;
SELECT matches(
    pg_temp.rf_plan($$SELECT 1 FROM fields WHERE dd_reference_target(reference_table) = 'users'$$),
    'idx_fields_reference_table',
    'a lookup by dd_reference_target(reference_table) uses idx_fields_reference_table');
RESET enable_seqscan;

-- =====================================================
-- Fixtures
-- =====================================================
SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('rf_teams',  'Rf Team',  'Rf Teams',  1, 'public:read', 'admin'),
       ('rf_groups', 'Rf Group', 'Rf Groups', 1, 'public:read', 'admin'),
       ('rf_tasks',  'Rf Task',  'Rf Tasks',  1, 'public:read', 'admin'),
       ('rf_notes',  'Rf Note',  'Rf Notes',  1, 'public:read', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('rf_party', 'Rf Party', 'Rf Parties', 1, 'public:read', 'admin', 'typeid', 'rfparty');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('rf_person', 'Rf Person', 'Rf Persons', 1, 'public:read', 'admin', 'is_a', 'rfperson', 'rf_party'),
       ('rf_org',    'Rf Org',    'Rf Orgs',    1, 'public:read', 'admin', 'is_a', 'rforg',    'rf_party');

INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('rf_teams',  'is_open',    'Open',    'boolean', 20),
       ('rf_teams',  'is_big',     'Big',     'boolean', 30),
       ('rf_teams',  'motto',      'Motto',   'text',    40),
       ('rf_groups', 'is_open',    'Open',    'boolean', 20),
       ('rf_tasks',  'is_done',    'Done',    'boolean', 20),
       ('rf_party',  'is_vip',     'VIP',     'boolean', 20),
       ('rf_org',    'is_partner', 'Partner', 'boolean', 20);

-- =====================================================
-- PART 2: what is refused
-- =====================================================
SELECT is(
    (SELECT string_agg(v || ' ' || coalesce(catch_error(format(
                $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                  VALUES ('rf_tasks', 'bad_id', 'Bad', 'reference', 90, %L)$$, v)) ->> 'code', 'none'), ', ' ORDER BY o)
       FROM unnest(ARRAY['Rf_teams', 'rf_teams:', ':is_open', 'rf_teams:is_open:x', 'rf_teams.is_open', 'rf_teams: is_open'])
            WITH ORDINALITY AS t(v, o)),
    'Rf_teams 91100, rf_teams: 91100, :is_open 91100, rf_teams:is_open:x 91100, rf_teams.is_open 91100, rf_teams: is_open 91100',
    'a value that is not <table> or <table>:<field> is refused with 91100');

SELECT is(
    (SELECT jsonb_build_object('code', e ->> 'code', 'message', e ->> 'message', 'hint', e ->> 'hint')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('rf_tasks', 'bad_id', 'Bad', 'reference', 90, 'rf_teams.is_open')$$) AS e),
    jsonb_build_object('code', '91100',
                       'message', 'reference_table ${reference_table} of field ${field_name} on ${table} is not an entity name, optionally followed by a colon and a field name',
                       'hint', jsonb_build_object('reference_table', 'rf_teams.is_open', 'field_name', 'bad_id',
                                                  'table', 'rf_tasks')::text),
    'and 91100 names the value, the field and its entity');

SELECT is(
    (SELECT jsonb_build_object('code', e ->> 'code', 'hint', e ->> 'hint')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('rf_tasks', 'bad_id', 'Bad', 'reference', 90, 'rf_nowhere:is_open')$$) AS e),
    jsonb_build_object('code', '90212', 'hint', jsonb_build_object('table', 'rf_nowhere')::text),
    'an entity that does not exist is refused with 90212, which names the entity without the filter');

SELECT is(
    (SELECT jsonb_build_object('code', e ->> 'code', 'message', e ->> 'message', 'hint', e ->> 'hint')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('rf_tasks', 'bad_id', 'Bad', 'reference', 90, 'rf_teams:no_such')$$) AS e),
    jsonb_build_object('code', '91101',
                       'message', 'Field ${field_name} on ${table} filters ${reference_entity} by ${filter}, which is not a boolean or filter field of ${reference_entity}',
                       'hint', jsonb_build_object('field_name', 'bad_id', 'table', 'rf_tasks',
                                                  'reference_entity', 'rf_teams', 'filter', 'no_such')::text),
    'a filter that names no field of the entity is refused with 91101');

SELECT is(
    (SELECT string_agg(coalesce(catch_error(format(
                $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                  VALUES ('rf_tasks', 'bad_id', 'Bad', 'reference', 90, %L)$$, v)) ->> 'code', 'none'), ', ' ORDER BY o)
       FROM unnest(ARRAY['rf_teams:motto', 'rf_person:is_partner']) WITH ORDINALITY AS t(v, o)),
    '91101, 91101',
    'so is a text field, and a boolean field of another member of the family');

-- =====================================================
-- PART 3: what is accepted
-- =====================================================
SELECT lives_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
      VALUES ('rf_tasks', 'team_id',        'Team',        'reference', 30, 'rf_teams:is_open',     'restrict'),
             ('rf_tasks', 'owner_id',       'Owner',       'reference', 40, 'users:is_active_user', 'clear'),
             ('rf_tasks', 'person_id',      'Person',      'reference', 50, 'rf_person:is_vip',     'clear'),
             ('rf_tasks', 'group_id',       'Group',       'reference', 60, 'rf_groups:is_open',    'clear'),
             ('rf_teams', 'parent_team_id', 'Parent team', 'reference', 50, 'rf_teams:is_open',     'clear'),
             ('rf_notes', 'task_id',        'Task',        'parent',    20, 'rf_tasks:is_done',     'cascade')$$,
    'a boolean field, a filter field (users:is_active_user), a field of the base of an is_a entity, a self-reference and a parent field are accepted');

SELECT is(
    (SELECT string_agg(conname || '>' || confrelid::regclass::text, ', ' ORDER BY conname)
       FROM pg_constraint
      WHERE conname IN ('rf_tasks_owner_id_fkey', 'rf_tasks_person_id_fkey', 'rf_tasks_team_id_fkey')),
    'rf_tasks_owner_id_fkey>users, rf_tasks_person_id_fkey>rf_person_ext, rf_tasks_team_id_fkey>rf_teams',
    'and each foreign key references the entity before the colon');

-- =====================================================
-- PART 4: the filter may change, the entity may not
-- =====================================================
SELECT set_config('rf.team_fk', (SELECT oid::text FROM pg_constraint WHERE conname = 'rf_tasks_team_id_fkey'), TRUE);

SELECT lives_ok(
    $$UPDATE fields SET reference_table = 'rf_teams' WHERE table_name = 'rf_tasks' AND field_name = 'team_id'$$,
    'the filter may be removed');
SELECT lives_ok(
    $$UPDATE fields SET reference_table = 'rf_teams:is_open' WHERE table_name = 'rf_tasks' AND field_name = 'team_id'$$,
    'added');
SELECT lives_ok(
    $$UPDATE fields SET reference_table = 'rf_teams:is_big' WHERE table_name = 'rf_tasks' AND field_name = 'team_id'$$,
    'and changed');
SELECT is(
    (SELECT oid::text FROM pg_constraint WHERE conname = 'rf_tasks_team_id_fkey'),
    current_setting('rf.team_fk'),
    'and the foreign key stays the one the field was created with');

SELECT is(
    catch_error($$UPDATE fields SET reference_table = 'rf_groups:is_open'
                   WHERE table_name = 'rf_tasks' AND field_name = 'team_id'$$) ->> 'code',
    '90289',
    'the entity stays write-once: rf_teams:is_big cannot become rf_groups:is_open');

SELECT lives_ok(
    $$UPDATE fields SET reference_table = 'users:is_active_user' WHERE table_name = 'rf_tasks' AND field_name = 'created_by'$$,
    'the filter of a core field may change');

-- =====================================================
-- PART 5: multi-reference is a reference
-- =====================================================
SELECT is(
    catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order)
                   VALUES ('rf_tasks', 'loose_ids', 'Loose', 'multi-reference', 80)$$) ->> 'code',
    '23514',
    'a multi-reference field needs an entity (reference_requires_table)');

SELECT lives_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
      VALUES ('rf_tasks', 'watcher_ids', 'Watchers', 'multi-reference', 80, 'users:is_active_user', 'clear'),
             ('rf_tasks', 'team_ids',    'Teams',    'multi-reference', 81, 'rf_teams:is_open',     'clear'),
             ('rf_tasks', 'group_ids',   'Groups',   'multi-reference', 82, 'rf_groups',            'restrict')$$,
    'a multi-reference field takes an entity, with a filter or without, and delete mode clear');

SELECT is(
    (SELECT data_type || ' ' || is_nullable FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'rf_tasks' AND column_name = 'watcher_ids'),
    (SELECT data_type || ' ' || is_nullable FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'rf_tasks' AND column_name = 'owner_id'),
    'and gets the column a reference to its entity gets: the type of the key, nullable');

SELECT is(
    (SELECT confrelid::regclass::text || ' ' || confdeltype::text FROM pg_constraint WHERE conname = 'rf_tasks_watcher_ids_fkey'),
    'users n',
    'and a foreign key to the entity before the colon, ON DELETE SET NULL for clear');

SELECT is(
    (SELECT jsonb_build_object('reference_table', p -> 'watcher_ids' ->> 'reference_table',
                               'type', p -> 'watcher_ids' ->> 'type')
       FROM (SELECT get_schema('rf_tasks')::jsonb -> 'properties' AS p) s),
    (SELECT jsonb_build_object('reference_table', p -> 'owner_id' ->> 'reference_table',
                               'type', p -> 'owner_id' ->> 'type')
       FROM (SELECT get_schema('rf_tasks')::jsonb -> 'properties' AS p) s),
    'and get_schema describes it as it describes a reference');

-- =====================================================
-- PART 6: renames
-- =====================================================
SELECT lives_ok($$UPDATE entities SET table_name = 'rf_squads' WHERE table_name = 'rf_teams'$$,
    'an entity that filtered references name may be renamed');
SELECT is(
    (SELECT string_agg(table_name || '.' || field_name || '=' || reference_table, ', ' ORDER BY table_name, field_name)
       FROM fields WHERE dd_reference_target(reference_table) = 'rf_squads'),
    'rf_squads.parent_team_id=rf_squads:is_open, rf_tasks.team_id=rf_squads:is_big, rf_tasks.team_ids=rf_squads:is_open',
    'and the rename rewrites the entity and keeps the filter, on a self-reference and a multi-reference too');

SELECT lives_ok($$UPDATE fields SET field_name = 'is_active' WHERE table_name = 'rf_squads' AND field_name = 'is_open'$$,
    'a field that references filter by may be renamed');
SELECT is(
    (SELECT string_agg(table_name || '.' || field_name || '=' || reference_table, ', ' ORDER BY table_name, field_name)
       FROM fields
      WHERE (table_name, field_name) IN (('rf_squads', 'parent_team_id'), ('rf_tasks', 'team_ids'), ('rf_tasks', 'group_id'))),
    'rf_squads.parent_team_id=rf_squads:is_active, rf_tasks.group_id=rf_groups:is_open, rf_tasks.team_ids=rf_squads:is_active',
    'and the rename rewrites the filters that name it, on its own entity only');

SELECT lives_ok($$UPDATE fields SET field_name = 'is_key' WHERE table_name = 'rf_party' AND field_name = 'is_vip'$$,
    'a field of the base of an is_a entity may be renamed');
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'rf_tasks' AND field_name = 'person_id'),
    'rf_person:is_key',
    'and the rename rewrites the filter of a reference to the subtype');

-- =====================================================
-- PART 7: the filter field stays while references filter by it
-- =====================================================
SELECT is(
    (SELECT jsonb_build_object('code', e ->> 'code', 'message', e ->> 'message', 'hint', e ->> 'hint')
       FROM catch_error($$DELETE FROM fields WHERE table_name = 'rf_squads' AND field_name = 'is_big'$$) AS e),
    jsonb_build_object('code', '91102',
                       'message', 'Field ${field_name} on ${table} cannot be deleted while ${fields} filter by it',
                       'hint', jsonb_build_object('table', 'rf_squads', 'field_name', 'is_big',
                                                  'fields', 'rf_tasks.team_id',
                                                  'hint', 'Remove the filter from those fields first.')::text),
    'a field that a reference filters by cannot be deleted (91102)');

SELECT is(
    catch_error($$UPDATE fields SET format = 'text' WHERE table_name = 'rf_squads' AND field_name = 'is_big'$$) ->> 'code',
    '90223',
    'nor become a text field: 90223 refuses a boolean whose column would change type');

SELECT is(
    catch_error($$UPDATE fields SET format = 'boolean' WHERE table_name = 'users' AND field_name = 'is_active_user'$$) ->> 'code',
    '90925',
    'and a filter field stays one: 90925 keeps the format filter write-once');

UPDATE fields SET reference_table = 'rf_squads' WHERE table_name = 'rf_tasks' AND field_name = 'team_id';
SELECT lives_ok($$DELETE FROM fields WHERE table_name = 'rf_squads' AND field_name = 'is_big'$$,
    'once the filter is removed, the field can be deleted');

-- On an unmanaged entity the format of a field may change, so a filter may
-- come to name a field that is no longer boolean; it never names nothing. The
-- delete is still refused, and a rename, which would leave the filter on a
-- field that is no boolean, is refused by the check of the rewritten filter.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, managed)
VALUES ('rf_loose', 'Rf Loose', 'Rf Loose', 1, 'public:read', 'admin', FALSE);
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('rf_loose', 'is_on', 'On', 'boolean', 20);
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('rf_loose', 'parent_id', 'Parent', 'reference', 30, 'rf_loose:is_on', 'clear');
UPDATE fields SET format = 'text' WHERE table_name = 'rf_loose' AND field_name = 'is_on';
SELECT is(
    (SELECT string_agg(coalesce(catch_error(q) ->> 'code', 'none'), ', ' ORDER BY o)
       FROM unnest(ARRAY[$$DELETE FROM fields WHERE table_name = 'rf_loose' AND field_name = 'is_on'$$,
                         $$UPDATE fields SET field_name = 'is_up' WHERE table_name = 'rf_loose' AND field_name = 'is_on'$$])
            WITH ORDINALITY AS t(q, o)),
    '91102, 91101',
    'on an unmanaged entity, a filtered-by field that is no longer boolean still cannot be deleted (91102), nor renamed (91101)');

-- =====================================================
-- PART 8: readers of the entity part
-- =====================================================
SELECT is(
    (SELECT jsonb_build_object('code', e ->> 'code', 'fields', (e ->> 'hint')::jsonb ->> 'fields')
       FROM catch_error($$DELETE FROM entities WHERE table_name = 'rf_groups'$$) AS e),
    jsonb_build_object('code', '90260', 'fields', 'rf_tasks.group_id, rf_tasks.group_ids'),
    'an entity that a filtered reference and a multi-reference name cannot be deleted (90260)');

SELECT is(
    (SELECT string_agg(c ->> 'id', ', ') FROM json_array_elements(get_schema_children('rf_tasks')::json) AS c),
    'rf_notes.task_id',
    'get_schema_children finds a parent field with a filter');

INSERT INTO rf_person (label, is_key) VALUES ('Pat', FALSE);
SELECT lives_ok(
    $$INSERT INTO rf_tasks (label, person_id) SELECT 'Task for Pat', id FROM rf_person WHERE label = 'Pat'$$,
    'a record may reference a record the filter leaves out: the filter only narrows a lookup');

INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('rf_tasks', 'agent_id', 'Agent', 'reference', 70, 'users:is_active_agent', 'clear');
SELECT lives_ok(
    $$UPDATE fields SET ctype = 'assignee' WHERE table_name = 'rf_tasks' AND field_name = 'agent_id'$$,
    'a reference to users:is_active_agent may be an assignee field');

SELECT lives_ok(
    $$UPDATE fields SET default_value = 'CURRENT_USER' WHERE table_name = 'rf_tasks' AND field_name = 'owner_id'$$,
    'CURRENT_USER may be the default of a reference to users:is_active_user');
INSERT INTO rf_tasks (label) VALUES ('Mine');
SELECT is(
    (SELECT owner_id FROM rf_tasks WHERE label = 'Mine'),
    rbac.user_id(),
    'and a new record takes the signed-in user');

SELECT is(
    (SELECT jsonb_build_object('reference_table', p -> 'owner_id' ->> 'reference_table',
                               'reference_table_id_column', p -> 'owner_id' ->> 'reference_table_id_column',
                               'label_reference_table', p -> 'owner_id_label' ->> 'reference_table',
                               'label_source', p -> 'owner_id_label' -> 'source' ->> 'reference_table')
       FROM (SELECT get_schema('rf_tasks')::jsonb -> 'properties' AS p) s),
    jsonb_build_object('reference_table', 'users:is_active_user', 'reference_table_id_column', 'id',
                       'label_reference_table', 'users', 'label_source', 'users'),
    'get_schema emits the stored value and takes the rest from the entity; the <fk>_label names the entity alone');

-- =====================================================
-- PART 9: ensure_entities, and the assignees as the owner reads them
-- =====================================================
RESET ROLE;
SET LOCAL search_path TO public, pgtap;

SELECT is(dd_attach_assignees('rf_tasks'), '{"agent_id": "users"}'::jsonb,
    'the assignee field names the entity alone');

-- The reference comes first; the boolean and the filter field it names come
-- later, the filter field last of all.
CREATE TEMP TABLE rf_doc ON COMMIT DROP AS SELECT '{
    "version": 1,
    "entities": [
        {"entity": {"table_name": "rf_ee_tickets", "module_name": "_core", "singular_label": "RF Ticket", "plural_label": "RF Tickets",
                    "view_permission": "public:read", "edit_permission": "admin", "id_column": "id", "label_column": "label",
                    "fields": [
                        {"field_name": "desk_id", "title": "Desk", "format": "reference", "field_order": 10,
                         "reference_table": "rf_ee_desks:is_open", "reference_delete_mode": "clear"},
                        {"field_name": "hot_desk_id", "title": "Hot desk", "format": "reference", "field_order": 20,
                         "reference_table": "rf_ee_desks:is_hot", "reference_delete_mode": "clear"}
                    ]}},
        {"entity": {"table_name": "rf_ee_desks", "module_name": "_core", "singular_label": "RF Desk", "plural_label": "RF Desks",
                    "view_permission": "public:read", "edit_permission": "admin", "id_column": "id", "label_column": "label",
                    "fields": [
                        {"field_name": "is_open", "title": "Open", "format": "boolean", "field_order": 10},
                        {"field_name": "is_hot", "title": "Hot", "format": "filter", "field_order": 20,
                         "filter": {"filter": {"==": [{"var": "is_open"}, true]}}}
                    ]}}
    ]}'::jsonb AS doc;
CREATE TEMP TABLE rf_run (r JSONB) ON COMMIT DROP;

SELECT lives_ok($$INSERT INTO rf_run SELECT public.ensure_entities(doc) FROM rf_doc$$,
    'ensure_entities: references filtered by a boolean and a filter field of an entity later in the document apply');
SELECT is(
    (SELECT string_agg(field_name || '=' || reference_table, ', ' ORDER BY field_name)
       FROM fields WHERE table_name = 'rf_ee_tickets' AND field_name LIKE '%desk_id'),
    'desk_id=rf_ee_desks:is_open, hot_desk_id=rf_ee_desks:is_hot',
    'and the fields carry their filters');
SELECT is((SELECT r -> 'fields' -> 'updated' FROM rf_run), '[]'::jsonb,
    'and they are reported as created only');
SELECT is((SELECT public.ensure_entities(doc) -> 'fields' FROM rf_doc), '{"created": [], "updated": []}'::jsonb,
    'and applied again, the document changes no field');

SELECT * FROM finish();
ROLLBACK;
