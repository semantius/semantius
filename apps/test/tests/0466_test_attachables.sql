-- Attachable entities (0450_attachables.sql): what the data dictionary keeps for
-- them, what it refuses, and what deletes, truncates and drops of a target do.
--   PART 1  attached_to, the link entity with is_parent, the parent link, the
--           permissions, get_schema
--   PART 2  what cannot be attachable, or a target, the protected link entity,
--           and the assignee marker
--   PART 3  turning attachable on and off
--   PART 4  deleting, truncating, switching off and dropping a target
--   PART 5  renames of a target and of an attachable entity, ensure_entities
-- and for an is_a entity of an attachable one, which is attachable on its own:
--   PART 6  what it copies from its base, and what stays its own
--   PART 7  attaching asks for the entity itself, for the parent and for links
--   PART 8  a link needs its rights and its rules
--   PART 9  switching off for a target, the entity and the base
--   PART 10 the delete of a target
--   PART 11 an is_a entity of comments, loops, ensure_entities
--   PART 12 entity_name, the entity of a task in the inbox
--   PART 13 <entity>_links, its links as a relationship
-- The attach step and the policies are 0625_test_attach_policies.sql.
--
-- Fixture entities use the 'atx' prefix; everything is rolled back.
BEGIN;

SELECT plan(197);

SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('atx_order', 'Order', 'Orders', 1, 'public:read', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('atx_case', 'Case', 'Cases', 1, 'public:read', 'admin', 'typeid', 'atxcase');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('atx_bug', 'Bug', 'Bugs', 1, 'is_a', 'atxbug', 'atx_case');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      attachable, attach_permission, attach_on_target_delete)
VALUES ('atx_note', 'Note', 'Notes', 1, 'public:read', 'admin', TRUE, 'view', 'cascade'),
       ('atx_doc', 'Doc', 'Docs', 1, 'public:read', 'admin', TRUE, 'edit', 'restrict'),
       ('atx_todo', 'Todo', 'Todos', 1, 'public:read', 'admin', TRUE, 'view', 'cascade');
INSERT INTO entity_attachables (target, attachable)
VALUES ('atx_order', 'atx_note'), ('atx_case', 'atx_note'), ('atx_order', 'atx_doc'),
       ('atx_order', 'atx_todo'), ('atx_case', 'atx_todo');

INSERT INTO atx_order (label) VALUES ('o1'), ('o2'), ('o3'), ('o4'), ('o5'), ('o6');
INSERT INTO atx_case (label) VALUES ('c1');
INSERT INTO atx_bug (label) VALUES ('b1');

CREATE FUNCTION pg_temp.oref(p_label text) RETURNS text LANGUAGE sql AS
$$ SELECT 'atx_order:' || id FROM atx_order WHERE label = p_label $$;

-- =====================================================
-- PART 1: what the data dictionary keeps
-- =====================================================
SELECT is(
    (SELECT f.format || ' ' || f.ctype || ' ' || f.input_type || ' ' || c.is_nullable
       FROM fields f
       JOIN information_schema.columns c ON c.table_schema = 'public' AND c.table_name = f.table_name AND c.column_name = f.field_name
      WHERE f.table_name = 'atx_note' AND f.field_name = 'attached_to'),
    'reference-polymorph attached_to default NO',
    'an attachable entity gets the optional reference-polymorph field attached_to, ctype attached_to, empty for no parent');

SELECT ok(pg_get_indexdef('public.idx_atx_note_attached_to'::regclass) LIKE '%(attached_to text_pattern_ops)%',
    'attached_to is indexed with text_pattern_ops, for lookups by the prefix of one table''s references');

SELECT is(
    (SELECT string_agg(table_name || ' ' || link_of, ', ' ORDER BY table_name) FROM entities
      WHERE table_name IN ('atx_note_links', 'atx_doc_links', 'atx_todo_links')),
    'atx_doc_links atx_doc, atx_note_links atx_note, atx_todo_links atx_todo',
    'every attachable entity gets its link entity <entity>_links, marked with link_of');

SELECT is(
    (SELECT string_agg(field_name || ' ' || format || ' ' || reference_table || ' ' || reference_delete_mode || ' ' || ctype
                       || ' ' || input_type, ', ' ORDER BY field_order)
       FROM fields WHERE table_name = 'atx_doc_links' AND field_name IN ('atx_doc_id', 'attached_to', 'is_parent')),
    'atx_doc_id parent atx_doc cascade  required, attached_to reference-polymorph   attached_to required, is_parent boolean    readonly',
    'the link entity holds the attachable record (a parent, cascading), a target and the readonly is_parent');

SELECT ok(pg_get_indexdef('public.atx_doc_links_attached_to_unique'::regclass) LIKE 'CREATE UNIQUE INDEX%(attached_to text_pattern_ops, atx_doc_id)%'
          AND NOT EXISTS (SELECT 1 FROM pg_indexes i
                           WHERE i.schemaname = 'public' AND i.tablename = 'atx_doc_links'
                             AND i.indexname IN ('idx_atx_doc_links_attached_to', 'atx_doc_links_search_vector_idx')),
    'a record is linked to a target once, by the one index of attached_to; the empty label is not searched');

SELECT is(pg_get_indexdef('public.atx_doc_links_is_parent_unique'::regclass),
    'CREATE UNIQUE INDEX atx_doc_links_is_parent_unique ON public.atx_doc_links USING btree (atx_doc_id) WHERE is_parent',
    'a record has at most one parent link');

SELECT is((SELECT id FROM entity_attachables WHERE target = 'atx_order' AND attachable = 'atx_note'), 'atx_order.atx_note',
    'entity_attachables is keyed like a junction table: target.attachable');

-- The parent link: written by the database after the insert of a record with
-- a parent, and only then.
INSERT INTO atx_todo (label, attached_to) VALUES ('tp', pg_temp.oref('o6')), ('te', '');
INSERT INTO atx_todo (label) VALUES ('tn');
SELECT is(
    (SELECT string_agg(t.label || ' ' || coalesce(t.attached_to = pg_temp.oref('o6'), FALSE) || ' '
                       || (t.attached_to = '') || ' '
                       || coalesce((SELECT string_agg((l.attached_to = t.attached_to) || '/' || l.is_parent, ' ')
                                      FROM atx_todo_links l WHERE l.atx_todo_id = t.id), '-'),
                       ', ' ORDER BY t.label)
       FROM atx_todo t WHERE t.label IN ('tp', 'tn', 'te')),
    'te false true -, tn false true -, tp true false true/true',
    'a record inserted with a parent gets its parent link, is_parent true; one without, and one sent with an empty attached_to, get none');
SELECT is((SELECT _label(l) FROM atx_todo_links l JOIN atx_todo t ON t.id = l.atx_todo_id WHERE t.label = 'tp'), 'tp',
    'a link row is labeled by its attachable record');
DELETE FROM atx_todo WHERE label IN ('tp', 'tn', 'te');
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_todo_links), 'the parent link goes with its record');

-- The permissions of the pattern.
SELECT is(
    (SELECT string_agg(p.permission_name || ' ' || p.module_id, ', ' ORDER BY p.permission_name)
       FROM permissions p WHERE p.permission_name LIKE 'atx\_note:%'),
    'atx_note:manage_all 1, atx_note:view_all 1',
    'an attachable entity gets <entity>:view_all and <entity>:manage_all in its module');
SELECT ok(EXISTS (SELECT 1 FROM permission_hierarchy
                   WHERE including_permission_name = 'atx_note:manage_all' AND included_permission_name = 'atx_note:view_all'),
    'manage_all includes view_all');
SELECT is((SELECT count(*)::int FROM role_permissions
            WHERE role_id = 2 AND permission_name IN ('atx_note:view_all', 'atx_note:manage_all')), 2,
    'both are granted to the Administrator role');
SELECT is((SELECT select_rule FROM entities WHERE table_name = 'atx_note'),
    '{"or": [{"has_permission": "atx_note:view_all"}, {"!=": [{"var": "attached_to"}, ""]},
             {"==": [{"var": "created_by"}, {"var": "$user_id"}]}]}'::jsonb,
    'an attachable entity that writes no select_rule gets the default: view_all, a parent, or mine');

-- Read as the rows of fields: by whoever sees the rows of both its entities in
-- entities, and written with admin.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('atx_hidden', 'Hidden', 'Hiddens', 1, 'admin', 'admin');
INSERT INTO entity_attachables (target, attachable) VALUES ('atx_hidden', 'atx_note');
SELECT authenticate_as('user1');
SELECT is((SELECT string_agg(id, ', ' ORDER BY id) FROM entity_attachables WHERE attachable = 'atx_note'),
    'atx_case.atx_note, atx_order.atx_note',
    'a plain user reads the targets of the entities it sees, not one naming an entity it does not see');
SELECT is(get_record_by_id('entity_attachables', 'atx_hidden.atx_note'), NULL,
    'and get_record_by_id answers the same');
SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_case', 'atx_doc')$$,
    '42501', NULL,
    'a plain user switches no target on');
UPDATE entity_attachables SET target = target WHERE attachable = 'atx_note';
DELETE FROM entity_attachables WHERE attachable = 'atx_note';
SELECT authenticate_as('user3');
SELECT is((SELECT count(*)::int FROM entity_attachables WHERE attachable = 'atx_note'), 3,
    'nor changes or switches off one');
DELETE FROM entity_attachables WHERE target = 'atx_hidden';
DELETE FROM entities WHERE table_name = 'atx_hidden';

SELECT is(
    (SELECT ((get_schema('atx_note')::jsonb) -> 'attachable') || ((get_schema('atx_note')::jsonb) -> 'attach_targets')),
    '[true, "atx_case", "atx_order"]'::jsonb,
    'get_schema reports that an entity is attachable, and its targets');

SELECT is((get_schema('atx_order')::jsonb) -> 'attachables',
    '[{"entity_name": "atx_doc",  "singular_label": "Doc",  "plural_label": "Docs",
       "icon_name": "", "view_permission": "public:read", "edit_permission": "admin"},
      {"entity_name": "atx_note", "singular_label": "Note", "plural_label": "Notes",
       "icon_name": "", "view_permission": "public:read", "edit_permission": "admin"},
      {"entity_name": "atx_todo", "singular_label": "Todo", "plural_label": "Todos",
       "icon_name": "", "view_permission": "public:read", "edit_permission": "admin"}]'::jsonb,
    'get_schema reports the attachable entities of a target entity, with their labels, icon and permissions');

SELECT is(jsonb_path_query_array((get_schema('atx_bug')::jsonb) -> 'attachables', '$[*].entity_name'),
    '["atx_note", "atx_todo"]'::jsonb,
    'an is_a subtype reports the attachable entities its base admits');

SELECT ok(NOT ((get_schema('atx_order')::jsonb) ? 'attachable'),
    'an entity that is not attachable reports no attachable');

SELECT is((get_schema('atx_note')::jsonb) -> 'attachables', '[]'::jsonb,
    'an entity nothing can be attached to reports an empty attachables list');

-- =====================================================
-- PART 2: what is refused
-- =====================================================
SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity,
                            attachable, attach_permission, attach_on_target_delete)
      VALUES ('atx_sub', 'Sub', 'Subs', 1, 'is_a', 'atxsub', 'atx_case', TRUE, 'view', 'cascade')$$,
    '91002', NULL, 'an is_a entity is not attachable while its base is not');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, id_refentity, attachable,
                            attach_permission, attach_on_target_delete)
      VALUES ('atx_more', 'More', 'Mores', 1, 'has_a', 'atx_case', TRUE, 'view', 'cascade')$$,
    '91002', NULL, 'a has_a entity cannot be attachable');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, attachable, attach_permission,
                            attach_on_target_delete)
      VALUES ('atx_a_name_that_is_long', 'Long', 'Longs', 1, TRUE, 'view', 'cascade')$$,
    '91004', NULL, 'an attachable entity''s name has at most 22 bytes, so its link field fits');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, managed, attachable, attach_permission,
                            attach_on_target_delete)
      VALUES ('atx_loose', 'Loose', 'Looses', 1, FALSE, TRUE, 'view', 'cascade')$$,
    '91001', NULL, 'an unmanaged entity cannot be attachable');

SELECT throws_ok(
    $$UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade'
       WHERE table_name = 'user_permissions'$$,
    '91003', NULL, 'a system table with a computed key cannot be attachable');

SELECT throws_ok(
    $$UPDATE entities SET managed = FALSE WHERE table_name = 'atx_order'$$,
    '91006', NULL, 'a listed target stays managed');

INSERT INTO entities (table_name, singular_label, plural_label, module_id)
VALUES ('atx_own', 'Own', 'Owns', 1);
INSERT INTO fields (table_name, field_name, title, format) VALUES ('atx_own', 'attached_to', 'Attached to', 'int32');
SELECT throws_ok(
    $$UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade'
       WHERE table_name = 'atx_own'$$,
    '91022', NULL, 'an entity with a field attached_to of its own cannot keep its parent there');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, attachable, attach_on_target_delete)
      VALUES ('atx_bare', 'Bare', 'Bares', 1, TRUE, 'cascade')$$,
    '23514', 'new row for relation "entities" violates check constraint "attach_permission_set"',
    'an attachable entity names its attach permission');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, attachable, attach_permission)
      VALUES ('atx_bare', 'Bare', 'Bares', 1, TRUE, 'view')$$,
    '23514', 'new row for relation "entities" violates check constraint "attach_on_target_delete_set"',
    'and what a delete of a record''s parent does');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id)
      VALUES ('atx_some_links', 'Link', 'Links', 1)$$,
    '23514', 'new row for relation "entities" violates check constraint "links_name_is_link"',
    'a name ending in _links is kept for link entities');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, entity_type)
      VALUES ('atx_poly', 'Poly', 'Polys', 1, 'polymorph_junction')$$,
    '23514', 'new row for relation "entities" violates check constraint "polymorph_junction_is_link"',
    'so is the entity type polymorph_junction, on a new entity');

SELECT throws_ok(
    $$UPDATE entities SET entity_type = 'polymorph_junction' WHERE table_name = 'atx_order'$$,
    '23514', 'new row for relation "entities" violates check constraint "polymorph_junction_is_link"',
    'and on an existing one');

SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('permissions', 'atx_note')$$,
    '91014', NULL, 'an entity whose key can be renamed cannot be a target');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, managed)
VALUES ('atx_ghost', 'Ghost', 'Ghosts', 1, FALSE);
SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_ghost', 'atx_note')$$,
    '91010', NULL, 'an unmanaged entity cannot be a target');

SELECT throws_ok(
    $$UPDATE entity_attachables SET target = 'atx_case' WHERE target = 'atx_order' AND attachable = 'atx_doc'$$,
    '91008', NULL, 'a row of entity_attachables is not changed in place');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, id_refentity)
VALUES ('atx_extra', 'Extra', 'Extras', 1, 'has_a', 'atx_case');
SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_extra', 'atx_note')$$,
    '91011', NULL, 'a has_a entity cannot be a target: its base is');

SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_note', 'atx_note')$$,
    '91013', NULL, 'an attachable entity cannot be a target of itself');

SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_doc_links', 'atx_note')$$,
    '91012', NULL, 'a link entity cannot be a target');

SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_case', 'atx_order')$$,
    '91009', NULL, 'an entity that is not attachable cannot be switched on');

-- The protected link entity. Its row in entities and its fields rows are the
-- data dictionary's only where something depends on them, and the
-- administrator's everywhere else; protect_link_entity (0450_attachables.sql)
-- gives the reason for each locked column. The form shows exactly the locked
-- columns readonly. atx_pin_links is changed here and nowhere else.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      attachable, attach_permission, attach_on_target_delete)
VALUES ('atx_pin', 'Pin', 'Pins', 1, 'public:read', 'admin', TRUE, 'view', 'cascade');

SELECT is((SELECT entity_type FROM entities WHERE table_name = 'atx_pin_links'), 'polymorph_junction',
    'a link entity is a polymorph junction');

-- What a form sends on save: the whole row, with nothing changed.
SELECT lives_ok(
    $$UPDATE entities
         SET table_name = 'atx_pin_links', singular = 'atx_pin_link', plural = 'atx_pin_links',
             singular_label = 'Pin Link', plural_label = 'Pin Links',
             description = 'The records Pins are attached to, their parents among them', icon_name = 'link', name_sort = '900',
             module_id = 1, view_permission = 'public:read', edit_permission = 'admin',
             id_column = 'id', id_type = 'auto_increment', type_prefix = '', type_digits = 0,
             label_column = 'label', label_parent = '', order_column = '', managed = TRUE,
             edit_mode = 'auto', cube_mode = 'auto', audit_log = FALSE, entity_type = 'polymorph_junction',
             computed_fields = '[]', validation_rules = '[]', select_rule = '{}',
             catalog_entity_code = '', catalog_owner_module = '', catalog_entity_aliases = '[]',
             attachable = FALSE, attach_permission = '', attach_on_target_delete = '', link_of = 'atx_pin'
       WHERE table_name = 'atx_pin_links'$$,
    'a save of a link entity''s row that changes nothing passes');

SELECT lives_ok(
    $$UPDATE fields SET field_name = field_name, format = format, input_type = input_type, title = title
       WHERE table_name = 'atx_pin_links'$$,
    'and so does a save of its fields rows');

-- The locked columns of its row.
SELECT throws_ok(
    $$UPDATE entities SET table_name = 'atx_pin_lnk' WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'a link entity keeps its name');

SELECT throws_ok(
    $$UPDATE entities SET module_id = (SELECT id FROM modules WHERE module_slug = 'nwind')
       WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'its module');

SELECT throws_ok(
    $$UPDATE entities SET view_permission = 'admin' WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'its view permission');

SELECT throws_ok(
    $$UPDATE entities SET edit_permission = 'public:read' WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'its edit permission');

SELECT throws_ok(
    $$UPDATE entities SET managed = FALSE WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'stays managed');

SELECT throws_ok(
    $$UPDATE entities SET entity_type = 'catalog' WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'stays a polymorph junction');

-- protect_link_entity lets the owner through; polymorph_junction_is_link
-- still keeps the type.
RESET ROLE;
SELECT throws_ok(
    $$UPDATE entities SET entity_type = 'junction' WHERE table_name = 'atx_pin_links'$$,
    '23514', 'new row for relation "entities" violates check constraint "polymorph_junction_is_link"',
    'even for the owner');
SELECT authenticate_as('user3');

-- label_parent is not locked, but dd_is_junction() is TRUE for a polymorph
-- junction, so its label stays the one of its attachable record.
SELECT throws_ok(
    $$UPDATE entities SET label_parent = 'atx_pin_id' WHERE table_name = 'atx_pin_links'$$,
    '90225', NULL, 'it takes no label_parent, as a junction');

SELECT throws_ok(
    $$UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade'
       WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'is not attachable itself');

SELECT throws_ok(
    $$UPDATE entities SET link_of = NULL WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'and stays the link entity of its attachable entity');

SELECT throws_ok(
    $$UPDATE entities SET link_of = 'atx_pin' WHERE table_name = 'atx_order'$$,
    '91007', NULL, 'no other entity becomes a link entity');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id, link_of)
      VALUES ('atx_fake', 'Fake', 'Fakes', 1, 'atx_pin')$$,
    '91007', NULL, 'none is created directly');

SELECT throws_ok(
    $$DELETE FROM entities WHERE table_name = 'atx_pin_links'$$,
    '91007', NULL, 'and none is deleted directly');

-- Its other columns.
SELECT lives_ok(
    $$UPDATE entities
         SET singular = 'atx_pin_ref', singular_label = 'Pin Reference', plural_label = 'Pin References',
             description = 'Records a pin is shown on', icon_name = 'paperclip', name_sort = '950',
             edit_mode = 'modal', cube_mode = 'disabled', label_column_label = 'Note',
             catalog_entity_code = 'pin_reference', catalog_owner_module = 'pins'
       WHERE table_name = 'atx_pin_links'$$,
    'its labels, description, icon and the other columns nothing depends on are the administrator''s');

SELECT is(
    (SELECT concat_ws(' | ', singular, singular_label, plural_label, description, icon_name, name_sort,
                      edit_mode, cube_mode, label_column_label, catalog_entity_code, catalog_owner_module)
       FROM entities WHERE table_name = 'atx_pin_links')
    || ' | ' || (SELECT title FROM fields WHERE table_name = 'atx_pin_links' AND field_name = 'label'),
    'atx_pin_ref | Pin Reference | Pin References | Records a pin is shown on | paperclip | 950 | modal | disabled | Note | pin_reference | pins | Note',
    'and are stored, the label column''s title on the label field as well');

SELECT lives_ok(
    $$UPDATE entities
         SET audit_log = TRUE, order_column = 'position',
             validation_rules = '[{"code": "99466", "message": "a pin link names a target",
                                   "jsonlogic": {"!!": [{"var": "attached_to"}]}}]',
             select_rule = '{"!!": [{"var": "attached_to"}]}'
       WHERE table_name = 'atx_pin_links'$$,
    'so are its audit log, its row order and its rules');

SELECT is(
    (SELECT concat_ws(' | ', audit_log, order_column, validation_rules -> 0 ->> 'code', select_rule::text)
       FROM entities WHERE table_name = 'atx_pin_links'),
    't | position | 99466 | {"!!": [{"var": "attached_to"}]}',
    'and they are stored');

-- Its fields: the locked changes.
SELECT throws_ok(
    $$DELETE FROM fields WHERE table_name = 'atx_pin_links' AND field_name = 'atx_pin_id'$$,
    '91007', NULL, 'the link field of a link entity is not deleted');

SELECT throws_ok(
    $$UPDATE fields SET field_name = 'pin_id' WHERE table_name = 'atx_pin_links' AND field_name = 'atx_pin_id'$$,
    '91007', NULL, 'nor renamed');

SELECT throws_ok(
    $$UPDATE fields SET format = 'reference' WHERE table_name = 'atx_pin_links' AND field_name = 'atx_pin_id'$$,
    '91007', NULL, 'nor given another format');

SELECT throws_ok(
    $$UPDATE fields SET input_type = 'default' WHERE table_name = 'atx_pin_links' AND field_name = 'attached_to'$$,
    '91007', NULL, 'and the target stays required');

SELECT throws_ok(
    $$DELETE FROM fields WHERE table_name = 'atx_pin_links' AND field_name = 'is_parent'$$,
    '91007', NULL, 'is_parent is not deleted');

SELECT throws_ok(
    $$UPDATE fields SET field_name = 'parent' WHERE table_name = 'atx_pin_links' AND field_name = 'is_parent'$$,
    '91007', NULL, 'nor renamed');

SELECT throws_ok(
    $$UPDATE fields SET format = 'int32' WHERE table_name = 'atx_pin_links' AND field_name = 'is_parent'$$,
    '91007', NULL, 'nor given another format');

-- Its fields: everything else.
SELECT lives_ok(
    $$UPDATE fields
         SET title = 'Pin', description = 'The pin shown', width = 'w', field_order = 35,
             reference_delete_mode = 'restrict', unique_value = TRUE
       WHERE table_name = 'atx_pin_links' AND field_name = 'atx_pin_id'$$,
    'the link field''s title, description, layout, delete mode and uniqueness are the administrator''s');

SELECT lives_ok(
    $$UPDATE fields SET title = 'Shown on', description = 'Where the pin is shown'
       WHERE table_name = 'atx_pin_links' AND field_name = 'attached_to'$$,
    'so are the target''s title and description');

SELECT lives_ok(
    $$INSERT INTO fields (table_name, field_name, title, format) VALUES ('atx_pin_links', 'note', 'Note', 'text')$$,
    'a link entity takes fields of its own');

SELECT lives_ok(
    $$DELETE FROM fields WHERE table_name = 'atx_pin_links' AND field_name = 'note'$$,
    'and gives them up again');

SELECT is(
    (SELECT string_agg(concat_ws(' ', field_name, title, reference_delete_mode, unique_value), ', '
                       ORDER BY field_name COLLATE "C")
       FROM fields WHERE table_name = 'atx_pin_links' AND field_name IN ('atx_pin_id', 'attached_to', 'note')),
    'attached_to Shown on  f, atx_pin_id Pin restrict t',
    'and the changes are stored');

SELECT ok(EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'public' AND indexname = 'atx_pin_links_is_parent_unique'),
    'the parent link index survives a unique_value of the link field');

-- The form: the input type a field gets on a record, its input_type_rule
-- evaluated against the record as the client does, its input_type without one.
CREATE FUNCTION pg_temp.form_input_type(p_entity text, p_field text, p_record jsonb) RETURNS text LANGUAGE sql AS
$$ SELECT CASE WHEN f.input_type_rule = '{}'::jsonb THEN f.input_type
               ELSE evaluate_json_logic(f.input_type_rule, p_record) #>> '{}' END
     FROM fields f WHERE f.table_name = p_entity AND f.field_name = p_field $$;

SELECT is(
    (SELECT string_agg(c || ' ' || pg_temp.form_input_type('entities', c, (SELECT to_jsonb(e) FROM entities e
                                                                             WHERE e.table_name = 'atx_pin_links')),
                       ', ' ORDER BY c COLLATE "C")
       FROM unnest(ARRAY['attachable', 'edit_permission', 'entity_type', 'link_of', 'managed', 'module_id', 'table_name',
                         'view_permission']) AS c),
    'attachable readonly, edit_permission readonly, entity_type readonly, link_of readonly, managed readonly, module_id readonly, table_name readonly, view_permission readonly',
    'the form shows the locked columns of a link entity readonly');

SELECT is(
    (SELECT string_agg(c || ' ' || pg_temp.form_input_type('entities', c, (SELECT to_jsonb(e) FROM entities e
                                                                             WHERE e.table_name = 'atx_order')),
                       ', ' ORDER BY c COLLATE "C")
       FROM unnest(ARRAY['attachable', 'edit_permission', 'entity_type', 'link_of', 'managed', 'module_id', 'table_name',
                         'view_permission']) AS c),
    'attachable default, edit_permission default, entity_type required, link_of readonly, managed default, module_id required, table_name required, view_permission default',
    'and those of every other entity as before');

SELECT is(
    (SELECT string_agg(c, ', ' ORDER BY c COLLATE "C")
       FROM unnest(ARRAY['singular', 'singular_label', 'plural_label', 'description', 'icon_name', 'name_sort',
                         'edit_mode', 'cube_mode', 'id_column', 'label_column', 'label_column_label',
                         'order_column', 'audit_log', 'computed_fields', 'validation_rules', 'select_rule',
                         'catalog_entity_code', 'catalog_owner_module', 'catalog_entity_aliases']) AS c
      WHERE pg_temp.form_input_type('entities', c, (SELECT to_jsonb(e) FROM entities e
                                                     WHERE e.table_name = 'atx_pin_links'))
            IN ('readonly', 'disabled', 'hidden')),
    NULL,
    'and leaves its other columns editable');

SELECT is(
    (SELECT string_agg(r.field_name || '.' || c || ' ' || pg_temp.form_input_type('fields', c, to_jsonb(r)), ', '
                       ORDER BY r.field_name COLLATE "C", c COLLATE "C")
       FROM fields r CROSS JOIN unnest(ARRAY['field_name', 'format', 'input_type']) AS c
      WHERE r.table_name = 'atx_pin_links' AND r.field_name IN ('atx_pin_id', 'attached_to', 'is_parent', 'label')),
    'attached_to.field_name required, attached_to.format required, attached_to.input_type readonly, atx_pin_id.field_name readonly, atx_pin_id.format readonly, atx_pin_id.input_type required, is_parent.field_name readonly, is_parent.format readonly, is_parent.input_type required, label.field_name required, label.format required, label.input_type required',
    'the fields form shows the link field''s and is_parent''s name and format and the target''s input type readonly, and nothing else');

-- The assignee marker: a reference to users or roles on an entity that is
-- not an is_a or has_a subtype, which a request may set and clear; every
-- other marker stays locked. As user3, a request.
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode)
VALUES ('atx_pin', 'owner_user', 'Owner', 'reference', 'users', 'clear'),
       ('atx_pin', 'owner_role', 'Team', 'reference', 'roles', 'clear'),
       ('atx_pin', 'owner_code', 'Code', 'text', '', ''),
       ('atx_order', 'clerk', 'Clerk', 'reference', 'users', 'clear');
SELECT lives_ok(
    $$UPDATE fields SET ctype = 'assignee' WHERE table_name = 'atx_pin' AND field_name IN ('owner_user', 'owner_role')$$,
    'a request marks a reference to users or roles of an attachable entity as an assignee field');
SELECT is(
    (SELECT select_rule FROM entities WHERE table_name = 'atx_pin'),
    '{"or": [{"has_permission": "atx_pin:view_all"}, {"!=": [{"var": "attached_to"}, ""]},
             {"==": [{"var": "created_by"}, {"var": "$user_id"}]},
             {"in": [{"var": "owner_role"}, {"var": "$role_ids"}]},
             {"==": [{"var": "owner_user"}, {"var": "$user_id"}]}]}'::jsonb,
    'and the default rule takes the assignee fields in');
SELECT ok((SELECT qual FROM pg_policies WHERE tablename = 'atx_pin' AND cmd = 'UPDATE') LIKE '%owner_user = %'
          AND (SELECT qual FROM pg_policies WHERE tablename = 'atx_pin' AND cmd = 'UPDATE') LIKE '%owner_role = ANY %',
    'as does the change side of the policies');
SELECT lives_ok(
    $$UPDATE fields SET ctype = '' WHERE table_name = 'atx_pin' AND field_name = 'owner_role'$$,
    'a request clears the marker');
SELECT ok((SELECT select_rule FROM entities WHERE table_name = 'atx_pin')::text NOT LIKE '%owner_role%'
          AND (SELECT qual FROM pg_policies WHERE tablename = 'atx_pin' AND cmd = 'UPDATE') NOT LIKE '%owner_role%',
    'and the rule and the policies let the field go');
SELECT lives_ok(
    $$UPDATE fields SET title = 'Owner user' WHERE table_name = 'atx_pin' AND field_name = 'owner_user'$$,
    'an assignee field is an ordinary field otherwise');
SELECT throws_ok(
    $$UPDATE fields SET ctype = 'assignee' WHERE table_name = 'atx_pin' AND field_name = 'owner_code'$$,
    '91029', NULL, 'a field that is no reference to users or roles is no assignee field');
SELECT lives_ok(
    $$UPDATE fields SET ctype = 'assignee' WHERE table_name = 'atx_order' AND field_name = 'clerk'$$,
    'an entity that is not attachable takes the marker as well');
SELECT ok((SELECT select_rule FROM entities WHERE table_name = 'atx_order') = '{}'::jsonb
          AND (SELECT qual FROM pg_policies WHERE tablename = 'atx_order' AND cmd = 'UPDATE') NOT LIKE '%clerk%',
    'and only stores it: its select_rule and its policies stay as they are');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, view_permission, edit_permission,
                      attachable, attach_permission, attach_on_target_delete)
VALUES ('atx_rootish', 'Rootish', 'Rootishes', 1, 'typeid', 'atxroot', 'public:read', 'admin', TRUE, 'view', 'cascade');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('atx_leafish', 'Leafish', 'Leafishes', 1, 'is_a', 'atxleaf', 'atx_rootish');
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode)
VALUES ('atx_leafish', 'reviewer', 'Reviewer', 'reference', 'users', 'clear');
SELECT throws_ok(
    $$UPDATE fields SET ctype = 'assignee' WHERE table_name = 'atx_leafish' AND field_name = 'reviewer'$$,
    '91029', NULL, 'nor a field of an is_a subtype: the marker goes on the root');
SELECT throws_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, ctype) VALUES ('atx_pin', 'owner_x', 'X', 'text', 'assignee')$$,
    '91029', NULL, 'and a field inserted with the marker is checked the same way');
SELECT throws_ok(
    $$UPDATE fields SET ctype = 'core' WHERE table_name = 'atx_pin' AND field_name = 'owner_code'$$,
    '90214', NULL, 'every other marker stays locked to a request');
SELECT throws_ok(
    $$UPDATE fields SET ctype = 'assignee' WHERE table_name = 'atx_pin' AND field_name = 'attached_to'$$,
    '90214', NULL, 'and a marked field is not turned into an assignee field');
SELECT throws_ok(
    $$UPDATE fields SET ctype = '' WHERE table_name = 'atx_pin' AND field_name = 'created_by'$$,
    '90214', NULL, 'nor is another marker cleared');

-- =====================================================
-- PART 3: turning attachable on and off
-- =====================================================
INSERT INTO atx_note (label, attached_to) VALUES ('n1', pg_temp.oref('o1'));
SELECT throws_ok(
    $$UPDATE entities SET attachable = FALSE WHERE table_name = 'atx_note'$$,
    '91005', NULL, 'attachable cannot change while the entity has records');

INSERT INTO entities (table_name, singular_label, plural_label, module_id)
VALUES ('atx_tmp', 'Tmp', 'Tmps', 1);
INSERT INTO fields (table_name, field_name, title, format, reference_table, reference_delete_mode)
VALUES ('atx_tmp', 'owner', 'Owner', 'reference', 'users', 'clear');
UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade'
 WHERE table_name = 'atx_tmp';
SELECT ok(EXISTS (SELECT 1 FROM fields WHERE table_name = 'atx_tmp' AND field_name = 'attached_to' AND ctype = 'attached_to')
          AND EXISTS (SELECT 1 FROM entities WHERE table_name = 'atx_tmp_links')
          AND EXISTS (SELECT 1 FROM permissions WHERE permission_name = 'atx_tmp:view_all')
          AND EXISTS (SELECT 1 FROM permission_hierarchy WHERE id = 'atx_tmp:manage_all.atx_tmp:view_all')
          AND (SELECT select_rule FROM entities WHERE table_name = 'atx_tmp') ? 'or',
    'turning attachable on brings attached_to, the link entity, the permissions with their hierarchy row and the default rule');
UPDATE fields SET ctype = 'assignee' WHERE table_name = 'atx_tmp' AND field_name = 'owner';
INSERT INTO entity_attachables (target, attachable) VALUES ('atx_order', 'atx_tmp');
UPDATE entities SET attachable = FALSE WHERE table_name = 'atx_tmp';
SELECT ok(NOT EXISTS (SELECT 1 FROM entity_attachables WHERE attachable = 'atx_tmp')
          AND NOT EXISTS (SELECT 1 FROM entities WHERE table_name = 'atx_tmp_links')
          AND NOT EXISTS (SELECT 1 FROM fields WHERE table_name = 'atx_tmp' AND field_name = 'attached_to')
          AND NOT EXISTS (SELECT 1 FROM permissions WHERE permission_name LIKE 'atx\_tmp:%')
          AND (SELECT ctype FROM fields WHERE table_name = 'atx_tmp' AND field_name = 'owner') = 'assignee'
          AND (SELECT select_rule FROM entities WHERE table_name = 'atx_tmp') = '{}'::jsonb
          AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.atx_tmp'::regclass
                                                    AND tgname IN ('d_attach_check', 'd_attach_parent')),
    'leaving attachable removes them, the targets, the default rule and the attach step, and keeps the assignee markers');
INSERT INTO atx_tmp (label) VALUES ('plain now');
SELECT ok(EXISTS (SELECT 1 FROM atx_tmp WHERE label = 'plain now'),
    'and the entity takes records under its own policies');

DELETE FROM atx_tmp;
UPDATE entities SET select_rule = '{"==": [{"var": "label"}, "mine"]}' WHERE table_name = 'atx_tmp';
UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade'
 WHERE table_name = 'atx_tmp';
UPDATE entities SET attachable = FALSE WHERE table_name = 'atx_tmp';
SELECT is((SELECT select_rule FROM entities WHERE table_name = 'atx_tmp'), '{"==": [{"var": "label"}, "mine"]}'::jsonb,
    'an entity''s own select_rule is kept on becoming attachable and on leaving it');
UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade', select_rule = '{}'
 WHERE table_name = 'atx_tmp';
SELECT ok((SELECT select_rule FROM entities WHERE table_name = 'atx_tmp')
          = '{"or": [{"has_permission": "atx_tmp:view_all"}, {"!=": [{"var": "attached_to"}, ""]},
                     {"==": [{"var": "created_by"}, {"var": "$user_id"}]},
                     {"==": [{"var": "owner"}, {"var": "$user_id"}]}]}'::jsonb
          AND (SELECT qual FROM pg_policies WHERE tablename = 'atx_tmp' AND cmd = 'UPDATE') LIKE '%owner = %',
    'and an attachable entity whose rule is cleared gets the default, with the assignee field kept through off and on');

INSERT INTO modules (module_name, module_slug, description, view_permission)
VALUES ('Atx One', 'atxone', 'attachables fixture', 'user:read'),
       ('Atx Two', 'atxtwo', 'attachables fixture', 'user:read');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, attachable, attach_permission, attach_on_target_delete)
VALUES ('atx_mover', 'Mover', 'Movers', (SELECT id FROM modules WHERE module_slug = 'atxone'), TRUE, 'view', 'cascade');
UPDATE entities SET module_id = (SELECT id FROM modules WHERE module_slug = 'atxtwo') WHERE table_name = 'atx_mover';
DELETE FROM modules WHERE module_slug = 'atxone';
SELECT ok(EXISTS (SELECT 1 FROM entities WHERE table_name = 'atx_mover_links'
                     AND module_id = (SELECT id FROM modules WHERE module_slug = 'atxtwo'))
          AND (SELECT count(*) FROM permissions WHERE permission_name LIKE 'atx\_mover:%'
                  AND module_id = (SELECT id FROM modules WHERE module_slug = 'atxtwo')) = 2,
    'the link entity and the permissions move with their attachable entity to another module, so the old module''s delete leaves them');

-- A module holding an attachable entity created before its target, with
-- records attached: whichever of the two the delete reaches first, the other
-- is not left half done.
INSERT INTO modules (module_name, module_slug, description, view_permission)
VALUES ('Atx Mix', 'atxmix', 'attachables fixture', 'user:read');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, attachable, attach_permission, attach_on_target_delete)
VALUES ('atx_mix_note', 'Mix Note', 'Mix Notes', (SELECT id FROM modules WHERE module_slug = 'atxmix'), TRUE, 'view', 'cascade');
INSERT INTO entities (table_name, singular_label, plural_label, module_id)
VALUES ('atx_mix_target', 'Mix Target', 'Mix Targets', (SELECT id FROM modules WHERE module_slug = 'atxmix'));
INSERT INTO entity_attachables (target, attachable) VALUES ('atx_mix_target', 'atx_mix_note');
INSERT INTO atx_mix_target (label) VALUES ('mt');
INSERT INTO atx_mix_note (label, attached_to) SELECT 'mn', 'atx_mix_target:' || id FROM atx_mix_target;
SELECT lives_ok($$DELETE FROM modules WHERE module_slug = 'atxmix'$$,
    'a module holding an attachable entity and its target is deleted with records attached');

-- Following a target is refused when the target's records follow the
-- attachable entity's in turn: the policies would read each other without
-- end. Every attachable entity reads its records' parents.
INSERT INTO entity_attachables (target, attachable) VALUES ('atx_note', 'atx_doc');
SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_doc', 'atx_note')$$,
    '91024', NULL, 'an entity whose records follow the attachable entity''s cannot be its target');
INSERT INTO entity_attachables (target, attachable) VALUES ('atx_todo', 'atx_doc');
SELECT throws_ok(
    $$INSERT INTO entity_attachables (target, attachable) VALUES ('atx_doc', 'atx_todo')$$,
    '91024', NULL, 'nor can two attachable entities be each other''s targets');
DELETE FROM entity_attachables
 WHERE (target, attachable) IN (('atx_note', 'atx_doc'), ('atx_todo', 'atx_doc'));

-- =====================================================
-- PART 4: deleting, truncating, switching off, dropping
-- =====================================================
SELECT ok(EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.atx_order'::regclass AND tgname = 'attached_del')
          AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.atx_order'::regclass AND tgname = 'attached_trc')
          AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.atx_case'::regclass AND tgname = 'attached_del')
          AND to_regprocedure('common.attached_atx_order(text[])') IS NOT NULL,
    'every target table carries attached_del and attached_trc and its delete step attached_<t>, an is_a target its root');

DELETE FROM atx_order WHERE label = 'o1';
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_note WHERE label = 'n1')
          AND NOT EXISTS (SELECT 1 FROM atx_note_links WHERE attached_to = pg_temp.oref('o1')),
    'cascade: deleting the parent deletes the record attached to it, and its parent link');

INSERT INTO atx_doc (label, attached_to) VALUES ('d2', pg_temp.oref('o2')), ('d3', pg_temp.oref('o3'));
SELECT throws_ok(
    $$DELETE FROM atx_order WHERE label = 'o2'$$,
    '91016', NULL, 'restrict: a parent cannot be deleted while a record has it as its parent');

INSERT INTO atx_doc_links (atx_doc_id, attached_to)
SELECT id, pg_temp.oref('o4') FROM atx_doc WHERE label = 'd3';
DELETE FROM atx_order WHERE label = 'o4';
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_doc_links WHERE NOT is_parent) AND EXISTS (SELECT 1 FROM atx_doc WHERE label = 'd3'),
    'deleting a further record removes the link and keeps the record');

INSERT INTO atx_todo (label) VALUES ('t1'), ('t2'), ('t3');
INSERT INTO atx_todo (label, attached_to) VALUES ('t4', pg_temp.oref('o5'));
INSERT INTO atx_todo_links (atx_todo_id, attached_to)
SELECT t.id, pg_temp.oref('o5') FROM atx_todo t WHERE t.label IN ('t1', 't2')
UNION ALL
SELECT t.id, 'atx_case:' || (SELECT id FROM atx_case WHERE label = 'c1') FROM atx_todo t WHERE t.label = 't2';
DELETE FROM atx_order WHERE label = 'o5';
SELECT is((SELECT string_agg(t.label || ' ' || (SELECT count(*) FROM atx_todo_links l WHERE l.atx_todo_id = t.id), ', '
                          ORDER BY t.label)
             FROM atx_todo t),
    't1 0, t2 1, t3 0',
    'the links to the deleted record go, its child goes with it; a record without a parent that lost its last link stays, as one created without any');

-- An is_a family of an attachable entity: a subtype record is attached through
-- the root's attached_to and deleted through its subtype's view.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      id_type, type_prefix, attachable, attach_permission, attach_on_target_delete)
VALUES ('atx_memo', 'Memo', 'Memos', 1, 'public:read', 'admin', 'typeid', 'atxmemo', TRUE, 'view', 'cascade');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('atx_voice_memo', 'Voice Memo', 'Voice Memos', 1, 'is_a', 'atxvmemo', 'atx_memo');
INSERT INTO entity_attachables (target, attachable) VALUES ('atx_order', 'atx_memo'), ('atx_order', 'atx_voice_memo');
INSERT INTO atx_order (label) VALUES ('o7');
INSERT INTO atx_voice_memo (label, attached_to) VALUES ('vm', pg_temp.oref('o7'));
SELECT is((SELECT l.attached_to FROM atx_memo_links l JOIN atx_memo m ON m.id = l.atx_memo_id WHERE m.label = 'vm' AND l.is_parent),
    pg_temp.oref('o7'),
    'is_a attachable: a subtype record written through its view gets its parent link');
DELETE FROM atx_order WHERE label = 'o7';
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_memo WHERE label = 'vm') AND NOT EXISTS (SELECT 1 FROM atx_memo_links),
    'is_a attachable: deleting the parent deletes the subtype record, every part of it');

INSERT INTO atx_note (label, attached_to) VALUES ('nb', 'atx_case:' || (SELECT id FROM atx_bug WHERE label = 'b1'));
SELECT is((SELECT attached_to FROM atx_note WHERE label = 'nb'), 'atx_bug:' || (SELECT id FROM atx_bug WHERE label = 'b1'),
    'is_a: a reference through the base is stored under the subtype');
DELETE FROM atx_bug WHERE label = 'b1';
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_note WHERE label = 'nb'),
    'is_a: deleting the subtype record reaches the delete step on the root');

-- The same under a typenumber root: the delete step reads the subtype from
-- the prefix of a Typed Number key.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('atx_tkt', 'Ticket', 'Tickets', 1, 'public:read', 'admin', 'typenumber', 'ATXT');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('atx_inc', 'Incident', 'Incidents', 1, 'is_a', 'ATXINC', 'atx_tkt');
INSERT INTO entity_attachables (target, attachable) VALUES ('atx_tkt', 'atx_note');
INSERT INTO atx_tkt (label) VALUES ('k1');
INSERT INTO atx_inc (label) VALUES ('i1');

INSERT INTO atx_note (label, attached_to) VALUES ('nk', 'atx_tkt:' || (SELECT id FROM atx_tkt WHERE label = 'k1'));
INSERT INTO atx_note (label, attached_to) VALUES ('ni', 'atx_tkt:' || (SELECT id FROM atx_inc WHERE label = 'i1'));
SELECT is((SELECT string_agg(attached_to, ', ' ORDER BY label) FROM atx_note WHERE label IN ('nk', 'ni')),
    'atx_inc:ATXINC-1, atx_tkt:ATXT-1',
    'typenumber: a record is attached to by its Typed Number key, a subtype record under its subtype');

SELECT throws_ok(
    $$INSERT INTO atx_note (label, attached_to) VALUES ('nx', 'atx_tkt:atxt-1')$$,
    '91018', NULL, 'typenumber: a key that is no Typed Number is refused as no record');

DELETE FROM atx_tkt WHERE id = 'ATXINC-1';
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_note WHERE label = 'ni') AND EXISTS (SELECT 1 FROM atx_note WHERE label = 'nk'),
    'typenumber is_a: a delete through the root is dispatched to the subtype and reaches its attachments');

DELETE FROM atx_tkt WHERE label = 'k1';
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_note WHERE label = 'nk'),
    'typenumber: deleting a root record deletes what is attached to it');

SELECT throws_ok(
    $$DELETE FROM entity_attachables WHERE target = 'atx_order' AND attachable = 'atx_doc'$$,
    '91015', NULL, 'a target cannot be switched off while records are attached there');

SELECT throws_ok(
    $$DELETE FROM entities WHERE table_name = 'atx_order'$$,
    '91015', NULL, 'nor can the target entity be dropped');

DELETE FROM entity_attachables WHERE target = 'atx_case' AND attachable = 'atx_note';
SELECT ok(NOT EXISTS (SELECT 1 FROM entity_attachables WHERE target = 'atx_case' AND attachable = 'atx_note'),
    'a target with nothing attached is switched off');

RESET ROLE;
SELECT throws_ok(
    $$TRUNCATE atx_order$$,
    '91017', NULL, 'a TRUNCATE fires no delete step, so it is refused while records are attached');
SELECT authenticate_as('user3');

-- =====================================================
-- PART 5: renames, ensure_entities
-- =====================================================
INSERT INTO atx_doc_links (atx_doc_id, attached_to) SELECT id, pg_temp.oref('o3') FROM atx_doc WHERE label = 'd2';
UPDATE entities SET table_name = 'atx_orders' WHERE table_name = 'atx_order';
SELECT is((SELECT string_agg(split_part(x.attached_to, ':', 1), ', ')
             FROM (SELECT attached_to FROM atx_doc UNION ALL SELECT attached_to FROM atx_doc_links) x),
    'atx_orders, atx_orders, atx_orders, atx_orders, atx_orders',
    'a rename of the target rewrites the references to it, in attached_to and in the link entity');

INSERT INTO atx_note (label, attached_to) SELECT 'n6', 'atx_orders:' || id FROM atx_orders WHERE label = 'o6';
DELETE FROM atx_orders WHERE label = 'o6';
SELECT ok(NOT EXISTS (SELECT 1 FROM atx_note WHERE label = 'n6')
          AND to_regprocedure('common.attached_atx_orders(text[])') IS NOT NULL
          AND to_regprocedure('common.attached_atx_order(text[])') IS NULL,
    'after the rename the delete step works under the new name');

INSERT INTO atx_doc_links (atx_doc_id, attached_to)
SELECT d.id, 'atx_orders:' || (SELECT id FROM atx_orders WHERE label = 'o2') FROM atx_doc d WHERE d.label = 'd3';
RESET ROLE;
INSERT INTO user_permissions (user_id, permission_name)
SELECT u.id, 'atx_doc:manage_all' FROM users u WHERE u.external_id = 'user1';
SELECT authenticate_as('user3');
SELECT throws_ok(
    $$UPDATE entities SET table_name = 'atx_doc_with_a_long_name' WHERE table_name = 'atx_doc'$$,
    '91004', NULL, 'a rename of an attachable entity to a name longer than 22 bytes is refused before its link entity is renamed');
UPDATE entities SET table_name = 'atx_file' WHERE table_name = 'atx_doc';
SELECT is(
    (SELECT count(*)::int FROM atx_file_links l JOIN atx_file f ON f.id = l.atx_file_id WHERE f.label = 'd3' AND NOT l.is_parent),
    1,
    'a rename of the attachable entity renames its link entity and the link field, links kept');
SELECT ok(to_regclass('public.atx_file_links_is_parent_unique') IS NOT NULL
          AND to_regclass('public.atx_doc_links_is_parent_unique') IS NULL,
    'and the parent link index with it');
SELECT is(
    (SELECT string_agg(p.permission_name, ', ' ORDER BY p.permission_name) FROM permissions p
      WHERE p.permission_name LIKE 'atx\_doc:%' OR p.permission_name LIKE 'atx\_file:%'),
    'atx_file:manage_all, atx_file:view_all',
    'its permissions are renamed with it');
SELECT ok(EXISTS (SELECT 1 FROM user_permissions up JOIN users u ON u.id = up.user_id
                   WHERE u.external_id = 'user1' AND up.permission_name = 'atx_file:manage_all')
          AND EXISTS (SELECT 1 FROM permission_hierarchy WHERE id = 'atx_file:manage_all.atx_file:view_all'),
    'and keep their grants and their hierarchy row');
SELECT is((SELECT select_rule -> 'or' -> 0 FROM entities WHERE table_name = 'atx_file'),
    '{"has_permission": "atx_file:view_all"}'::jsonb,
    'and the default rule names the new permission');

SELECT throws_ok(
    $$UPDATE atx_file_links SET attached_to = attached_to || '0'$$,
    '91026', 'A link of ${attachable} to ${reference} is not changed',
    'a link is removed and added, never changed');
SELECT throws_ok(
    $$UPDATE atx_file_links SET is_parent = NOT is_parent$$,
    '91026', NULL,
    'nor is its is_parent flipped');
SELECT lives_ok(
    $$UPDATE atx_file_links SET attached_to = attached_to, atx_file_id = atx_file_id, is_parent = is_parent$$,
    'an update that sends a link''s values as they are passes');

-- ensure_entities is the migration runner's, run as the connecting role.
RESET ROLE;
SELECT is(
    (SELECT common.ensure_entities('{"version": 1, "entity_attachables": [{"target": "atx_case", "attachable": "atx_file"},
                                                                    {"target": "atx_orders", "attachable": "atx_file"}]}'::jsonb)
            -> 'entity_attachables' -> 'created'),
    '["atx_file on atx_case"]'::jsonb,
    'ensure_entities adds the targets a definition lists and has not');

SELECT ok(EXISTS (SELECT 1 FROM entity_attachables WHERE target = 'atx_orders' AND attachable = 'atx_note'),
    'and removes none it does not list');
SELECT authenticate_as('user3');

DELETE FROM entities WHERE table_name = 'atx_todo';
SELECT ok(NOT EXISTS (SELECT 1 FROM entities WHERE table_name = 'atx_todo_links')
          AND NOT EXISTS (SELECT 1 FROM permissions WHERE permission_name LIKE 'atx\_todo:%'),
    'deleting an attachable entity deletes its link entity and its permissions');

-- The parts below: att_emp and att_proj are targets. att_task is attachable,
-- att_onb is_a att_task, att_it is_a att_onb. user3 is an administrator, user1
-- holds public:read and public:write.
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('att_emp', 'Employee', 'Employees', 1, 'public:read', 'admin'),
       ('att_proj', 'Project', 'Projects', 1, 'public:read', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      id_type, type_prefix, attachable, attach_permission, attach_on_target_delete)
VALUES ('att_task', 'Task', 'Tasks', 1, 'public:read', 'public:read', 'typeid', 'atttask', TRUE, 'view', 'cascade');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('att_onb', 'Onboarding', 'Onboardings', 1, 'public:read', 'public:read', 'is_a', 'attonb', 'att_task');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('att_it', 'IT setup', 'IT setups', 1, 'public:read', 'public:read', 'is_a', 'attit', 'att_onb');
INSERT INTO att_emp (label) VALUES ('e1'), ('e2'), ('e3');
INSERT INTO att_proj (label) VALUES ('p1');

CREATE FUNCTION pg_temp.emp(p_label text) RETURNS text LANGUAGE sql AS $$ SELECT 'att_emp:' || id FROM att_emp WHERE label = p_label $$;
CREATE FUNCTION pg_temp.proj() RETURNS text LANGUAGE sql AS $$ SELECT 'att_proj:' || id FROM att_proj WHERE label = 'p1' $$;
-- The settings of the entities of this file that are attachable.
CREATE FUNCTION pg_temp.settings() RETURNS text LANGUAGE sql AS $$
    SELECT string_agg(format('%s:%s:%s', table_name, attach_permission, attach_on_target_delete), ' ' ORDER BY table_name)
      FROM entities WHERE table_name IN ('att_task', 'att_onb', 'att_it') AND attachable $$;

-- =====================================================
-- PART 6: Copied once, then its own
-- =====================================================
SELECT is(pg_temp.settings(), 'att_it:view:cascade att_onb:view:cascade att_task:view:cascade',
    'a new is_a type copies attachable and its two settings from its base, at every level');
SELECT is((SELECT string_agg(e.table_name, ' ' ORDER BY e.table_name) FROM entities e WHERE e.is_attachable AND e.table_name LIKE 'att\_%'),
    'att_it att_onb att_task', 'and is in the list of attachable entities');
SELECT ok(NOT EXISTS (SELECT 1 FROM entities WHERE table_name IN ('att_onb_links', 'att_it_links'))
      AND NOT EXISTS (SELECT 1 FROM permissions WHERE permission_name LIKE 'att\_onb:%' OR permission_name LIKE 'att\_it:%')
      AND NOT EXISTS (SELECT 1 FROM fields WHERE table_name IN ('att_onb', 'att_it') AND field_name = 'attached_to')
      AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'att_onb_ext'::regclass AND tgname LIKE 'd\_attach%'),
    'it gets no attached_to, link entity, permissions or triggers of its own');
SELECT is((SELECT select_rule FROM entities WHERE table_name = 'att_onb'), '{}'::jsonb, 'nor a select_rule');
SELECT lives_ok($$INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
                  VALUES ('att_a_name_of_more_than_22', 'Long', 'Longs', 1, 'is_a', 'attlong', 'att_task')$$,
    'nor the name limit of the link entity it does not have');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix)
VALUES ('att_asset', 'Asset', 'Assets', 1, 'typeid', 'attasset');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('att_laptop', 'Laptop', 'Laptops', 1, 'is_a', 'attlap', 'att_asset');
SELECT is((SELECT attachable FROM entities WHERE table_name = 'att_laptop'), FALSE, 'a type of a base that is not attachable is not');
SELECT throws_ok($$UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade' WHERE table_name = 'att_laptop'$$,
    '91002', NULL, 'and cannot become so');
SELECT throws_ok($$INSERT INTO entity_attachables (target, attachable) VALUES ('att_emp', 'att_laptop')$$,
    '91009', NULL, 'nor be switched on for a target');

SELECT throws_ok($$UPDATE entities SET attach_permission = 'edit' WHERE table_name = 'att_onb'$$,
    '91030', NULL, 'the two settings are the base''s');
UPDATE entities SET attach_permission = 'edit', attach_on_target_delete = 'restrict' WHERE table_name = 'att_task';
SELECT is(pg_temp.settings(), 'att_it:edit:restrict att_onb:edit:restrict att_task:edit:restrict', 'whose change reaches every level');
UPDATE entities SET attach_permission = 'view', attach_on_target_delete = 'cascade' WHERE table_name = 'att_task';

UPDATE entities SET attachable = FALSE WHERE table_name = 'att_it';
SELECT is(pg_temp.settings(), 'att_onb:view:cascade att_task:view:cascade', 'a type is switched off on its own');
UPDATE entities SET attachable = TRUE WHERE table_name = 'att_it';
SELECT is(pg_temp.settings(), 'att_it:view:cascade att_onb:view:cascade att_task:view:cascade', 'and on again');

-- =====================================================
-- PART 7: Attaching asks for the type
-- =====================================================
INSERT INTO entity_attachables (target, attachable) VALUES ('att_emp', 'att_onb'), ('att_proj', 'att_task');
SELECT lives_ok($$INSERT INTO att_onb (label, attached_to) VALUES ('onb1', pg_temp.emp('e1'))$$, 'a type is attached where it is listed');
SELECT throws_ok($$INSERT INTO att_onb (label, attached_to) VALUES ('x', pg_temp.proj())$$,
    '91019', NULL, 'and not where only its base is');
SELECT lives_ok($$INSERT INTO att_task (label, attached_to) VALUES ('task1', pg_temp.proj())$$, 'the base is attached where it is listed');
SELECT throws_ok($$INSERT INTO att_task (label, attached_to) VALUES ('x', pg_temp.emp('e1'))$$,
    '91019', NULL, 'and not where only its type is');
SELECT throws_ok($$INSERT INTO att_it (label, attached_to) VALUES ('x', pg_temp.emp('e1'))$$,
    '91019', NULL, 'nor is a type one level further down');

SELECT is((get_schema('att_onb')::jsonb) -> 'attach_targets', '["att_emp"]'::jsonb, 'get_schema names the targets of the type');
SELECT is(jsonb_path_query_array((get_schema('att_emp')::jsonb) -> 'attachables', '$[*].entity_name'), '["att_onb"]'::jsonb,
    'and the type on the target');

SELECT throws_ok($$INSERT INTO att_task_links (att_task_id, attached_to) SELECT id, pg_temp.proj() FROM att_onb WHERE label = 'onb1'$$,
    '91019', NULL, 'a further link asks for the type too');
INSERT INTO entity_attachables (target, attachable) VALUES ('att_proj', 'att_onb');
SELECT lives_ok($$INSERT INTO att_task_links (att_task_id, attached_to) SELECT id, pg_temp.proj() FROM att_onb WHERE label = 'onb1'$$,
    'and is written once the type is listed');

SELECT authenticate_as('user1');
SELECT is((SELECT string_agg(label, ' ' ORDER BY label) FROM att_task), 'onb1 task1',
    'who sees the parent sees the record, also where only the type is listed');
SELECT is((SELECT count(*)::int FROM att_task_links), 3, 'and its links');
SELECT isnt((SELECT get_record_by_id('att_onb', id) FROM att_onb WHERE label = 'onb1'), NULL, 'and get_record_by_id answers the same');

-- =====================================================
-- PART 8: A link needs the rights and rules of the type
-- =====================================================
SELECT authenticate_as('user3');
INSERT INTO att_onb (label, attached_to) VALUES ('onb2', pg_temp.emp('e2'));
RESET ROLE;
INSERT INTO user_permissions (user_id, permission_name)
SELECT u.id, 'att_task:manage_all' FROM users u WHERE u.external_id = 'user1';
SELECT authenticate_as('user1');
SELECT lives_ok($$INSERT INTO att_task_links (att_task_id, attached_to) SELECT id, pg_temp.proj() FROM att_onb WHERE label = 'onb2'$$,
    'who may change the record may link it');
SELECT authenticate_as('user3');
UPDATE entities SET edit_permission = 'admin' WHERE table_name = 'att_onb';
SELECT authenticate_as('user1');
SELECT throws_ok($$DELETE FROM att_task_links l USING att_onb o WHERE l.att_task_id = o.id AND o.label = 'onb2' AND NOT l.is_parent$$,
    '91023', NULL, 'without the edit permission of the type a link is not removed');
SELECT throws_ok($$INSERT INTO att_task_links (att_task_id, attached_to) SELECT id, pg_temp.emp('e3') FROM att_onb WHERE label = 'onb2'$$,
    '91023', NULL, 'nor written, though the caller may change records of the base');
SELECT authenticate_as('user3');
SELECT lives_ok($$DELETE FROM att_task_links l USING att_onb o WHERE l.att_task_id = o.id AND o.label = 'onb2' AND NOT l.is_parent$$,
    'with it, it is');
UPDATE entities SET edit_permission = 'public:read',
       validation_rules = '[{"code": "99021", "message": "closed", "jsonlogic": {"!=": [{"var": "label"}, "onb2"]}}]'::jsonb
 WHERE table_name = 'att_onb';
SELECT throws_ok($$INSERT INTO att_task_links (att_task_id, attached_to) SELECT id, pg_temp.emp('e3') FROM att_onb WHERE label = 'onb2'$$,
    '99021', NULL, 'a rule of the type refuses a link as it refuses an update');
UPDATE entities SET validation_rules = '[]'::jsonb WHERE table_name = 'att_onb';

-- =====================================================
-- PART 9: Switching off
-- =====================================================
SELECT throws_ok($$DELETE FROM entity_attachables WHERE target = 'att_proj' AND attachable = 'att_task'$$,
    '91015', NULL, 'a target is not switched off while records of the entity are attached there');
DELETE FROM att_task WHERE label = 'task1';
SELECT lives_ok($$DELETE FROM entity_attachables WHERE target = 'att_proj' AND attachable = 'att_task'$$,
    'records of its types, linked there on a row of their own, do not count');
SELECT throws_ok($$DELETE FROM entity_attachables WHERE target = 'att_proj' AND attachable = 'att_onb'$$,
    '91015', NULL, 'for the type they do, a link included');
SELECT throws_ok($$UPDATE entities SET attachable = FALSE WHERE table_name = 'att_onb'$$,
    '91015', NULL, 'nor is a type switched off while records of it are attached');

-- =====================================================
-- PART 10: The delete of a target
-- =====================================================
-- Created and renamed after the delete step of att_emp was built.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('att_late', 'Late', 'Lates', 1, 'public:read', 'public:read', 'is_a', 'attlate', 'att_task'),
       ('att_gone', 'Gone', 'Gones', 1, 'public:read', 'public:read', 'is_a', 'attgone', 'att_task');
INSERT INTO entity_attachables (target, attachable) VALUES ('att_emp', 'att_late'), ('att_emp', 'att_gone'), ('att_emp', 'att_it');
INSERT INTO att_late (label, attached_to) VALUES ('late', pg_temp.emp('e3'));
INSERT INTO att_it (label, attached_to) VALUES ('it', pg_temp.emp('e3'));
UPDATE entities SET table_name = 'att_later' WHERE table_name = 'att_late';
DELETE FROM entities WHERE table_name = 'att_gone';
SELECT lives_ok($$DELETE FROM att_emp WHERE label = 'e3'$$,
    'a target is deleted with records of types created or renamed later, and after a type was deleted');
SELECT is((SELECT count(*)::int FROM att_task WHERE label IN ('late', 'it')), 0, 'which go with it');
SELECT is((SELECT (SELECT count(*) FROM att_later) + (SELECT count(*) FROM att_it))::int, 0, 'every part of them');
SELECT ok(EXISTS (SELECT 1 FROM entity_attachables WHERE target = 'att_emp' AND attachable = 'att_later'),
    'a renamed type keeps its targets');

UPDATE entities SET attach_on_target_delete = 'restrict' WHERE table_name = 'att_task';
SELECT throws_ok($$DELETE FROM att_emp WHERE label = 'e1'$$, '91016', NULL, 'restrict holds for a type as well');
UPDATE entities SET attach_on_target_delete = 'cascade' WHERE table_name = 'att_task';
DELETE FROM att_emp;
SELECT is((SELECT count(*)::int FROM att_task), 0, 'and cascade takes the rest');

UPDATE entities SET attachable = FALSE WHERE table_name = 'att_onb';
SELECT is(pg_temp.settings(), 'att_task:view:cascade', 'a type that is switched off takes the types based on it along');
SELECT is((SELECT string_agg(attachable, ' ') FROM entity_attachables WHERE target IN ('att_emp', 'att_proj')), 'att_later',
    'and they lose their targets');
UPDATE entities SET attachable = FALSE WHERE table_name = 'att_task';
SELECT ok(NOT EXISTS (SELECT 1 FROM entities e WHERE e.table_name LIKE 'att\_%' AND e.attachable)
      AND NOT EXISTS (SELECT 1 FROM entity_attachables WHERE target = 'att_emp'), 'so does the root');
UPDATE entities SET attachable = TRUE WHERE table_name = 'att_task';
SELECT is(pg_temp.settings(), 'att_task:view:cascade', 'switching it on again leaves its types as they are');
UPDATE entities SET attachable = TRUE WHERE table_name = 'att_onb';

-- =====================================================
-- PART 11: A type of comments, loops, ensure_entities
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('att_review', 'Review comment', 'Review comments', 1, 'public:read', 'public:write', 'is_a', 'attreview', 'comments');
INSERT INTO entity_attachables (target, attachable) VALUES ('att_proj', 'att_review');
SELECT is((SELECT count(*)::int FROM entities WHERE table_name = 'att_review' AND attachable), 1, 'a type of comments is attachable');
SELECT throws_ok($$INSERT INTO comments (label, attached_to) VALUES ('plain', pg_temp.proj())$$,
    '91019', NULL, 'and listed without comments themselves');

INSERT INTO entity_attachables (target, attachable) VALUES ('att_review', 'att_onb');
SELECT throws_ok($$INSERT INTO entity_attachables (target, attachable) VALUES ('att_task', 'att_review')$$,
    '91024', NULL, 'a loop is found through the rows of a type');

RESET ROLE;
CREATE TEMP TABLE att_def AS
SELECT '{"version": 1, "entities": [{"entity": {"table_name": "att_file_type", "module_name": "_core", "singular_label": "Off", "plural_label": "Offs",
         "id_type": "is_a", "id_refentity": "att_task", "type_prefix": "attoff", "attachable": false,
         "attach_permission": "", "attach_on_target_delete": "", "fields": []}}]}'::jsonb AS def;
SELECT common.ensure_entities(def) FROM att_def;
SELECT is((SELECT attachable FROM entities WHERE table_name = 'att_file_type'), FALSE, 'ensure_entities applies a false of the file at once');
SELECT is((SELECT common.ensure_entities(def) -> 'entities' FROM att_def), '{"created": [], "updated": []}'::jsonb, 'and a second run changes nothing');

-- =====================================================
-- PART 12: entity_name
-- =====================================================
SELECT authenticate_as('user3');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('att_step', 'Step', 'Steps', 1, 'public:read', 'public:write', 'is_a', 'ATTSTEP', 'tasks');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('att_substep', 'Substep', 'Substeps', 1, 'public:read', 'public:write', 'is_a', 'ATTSUB', 'att_step');
SELECT authenticate_as('user1');
INSERT INTO tasks (title) VALUES ('att en task');
INSERT INTO att_step (title) VALUES ('att en step');
INSERT INTO att_substep (title) VALUES ('att en substep');
SELECT is((SELECT string_agg(m.title || '=' || m.entity_name, ', ' ORDER BY m.title) FROM my_tasks() m WHERE m.title LIKE 'att en %'),
    'att en step=att_step, att en substep=att_substep, att en task=tasks',
    'my_tasks names the entity of each task, its is_a type at any depth');
SELECT is((SELECT string_agg(t.entity_name, ', ' ORDER BY t.title) FROM tasks t WHERE t.title LIKE 'att en %'),
    'att_step, att_substep, tasks', 'and so does a read of tasks');
SELECT authenticate_as('user3');
UPDATE entities SET table_name = 'att_stage' WHERE table_name = 'att_step';
SELECT authenticate_as('user1');
SELECT is((SELECT m.entity_name FROM my_tasks() m WHERE m.title = 'att en step'), 'att_stage', 'under its present name');

-- =====================================================
-- PART 13: <type>_links
-- =====================================================
-- The links of a record as PostgREST embeds them, each as type:number of rows.
SELECT authenticate_as('user3');
CREATE FUNCTION pg_temp.links(p_type text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE r text;
BEGIN
    EXECUTE format('SELECT string_agg(t.label || %L || (SELECT count(*) FROM public.%I(t)), %L ORDER BY t.label) FROM %I t',
                   ':', p_type || '_links', ' ', p_type) INTO r;
    RETURN r;
END $$;
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('atl_case', 'Case', 'Cases', 1, 'public:read', 'admin'), ('atl_secret', 'Secret', 'Secrets', 1, 'admin', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('atl_memo', 'Memo', 'Memos', 1, 'public:read', 'public:read', 'typeid', 'atlmemo');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('atl_note', 'Note', 'Notes', 1, 'public:read', 'public:read', 'is_a', 'atlnote', 'atl_memo');
SELECT hasnt_function('public', 'atl_note_links', 'a type of a base that is not attachable has no links');
UPDATE entities SET attachable = TRUE, attach_permission = 'view', attach_on_target_delete = 'cascade' WHERE table_name = 'atl_memo';
SELECT has_function('public', 'atl_note_links', 'it has them once the base is switched on');
UPDATE entities SET attachable = TRUE WHERE table_name = 'atl_note';
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('atl_sub', 'Sub', 'Subs', 1, 'public:read', 'public:read', 'is_a', 'atlsub', 'atl_note');
INSERT INTO entity_attachables (target, attachable) SELECT t, a FROM unnest(ARRAY['atl_case', 'atl_secret']) t, unnest(ARRAY['atl_note', 'atl_sub']) a;
INSERT INTO atl_case (label) VALUES ('c');
INSERT INTO atl_secret (label) VALUES ('s');
INSERT INTO atl_note (label, attached_to) SELECT 'n', 'atl_case:' || id FROM atl_case;
INSERT INTO atl_note (label) VALUES ('none');
INSERT INTO atl_sub (label, attached_to) SELECT 'sub', 'atl_case:' || id FROM atl_case;
INSERT INTO atl_memo_links (atl_memo_id, attached_to) SELECT n.id, 'atl_secret:' || s.id FROM atl_note n, atl_secret s WHERE n.label = 'n';
SELECT is(pg_temp.links('atl_note'), 'n:2 none:0 sub:1', 'a type reads its links, those of the type below it included');
SELECT is(pg_temp.links('atl_sub'), 'sub:1', 'and so does that type');
SELECT authenticate_as('user1');
SELECT is((SELECT count(*)::int FROM atl_note n, LATERAL atl_note_links(n) l WHERE n.label = 'n'), 1,
    'a link to a record the caller cannot see is not among them');
SELECT authenticate_as('user3');
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('atl_note', 'extra', 'Extra', 'text', 90);
SELECT is(pg_temp.links('atl_note'), 'n:2 none:0 sub:1', 'after a field change of the type');
UPDATE entities SET table_name = 'atl_remark' WHERE table_name = 'atl_note';
SELECT is(pg_temp.links('atl_remark'), 'n:2 none:0 sub:1', 'after a rename of the type');
SELECT hasnt_function('public', 'atl_note_links', 'without the old name');
UPDATE entities SET table_name = 'atl_paper' WHERE table_name = 'atl_memo';
SELECT is(pg_temp.links('atl_remark') || ' | ' || pg_temp.links('atl_sub'), 'n:2 none:0 sub:1 | sub:1', 'after a rename of the base');
UPDATE entities SET attachable = TRUE WHERE table_name = 'atl_remark';
DELETE FROM atl_paper;
UPDATE entities SET attachable = FALSE WHERE table_name = 'atl_paper';
SELECT hasnt_function('public', 'atl_remark_links', 'they go when the base is switched off');
UPDATE entities SET attachable = TRUE WHERE table_name = 'atl_paper';
SELECT has_function('public', 'atl_remark_links', 'and come back with it');
RESET ROLE;
SELECT lives_ok($$
    WITH m AS (INSERT INTO modules (module_name, module_slug, description, view_permission) VALUES ('Atl', 'atlmod', 'x', 'user:read') RETURNING id),
         r AS (INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, attachable, attach_permission, attach_on_target_delete)
               SELECT 'atm_root', 'R', 'Rs', id, 'public:read', 'admin', 'typeid', 'atmroot', TRUE, 'view', 'cascade' FROM m RETURNING module_id)
    SELECT 1 FROM r;
    INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
    SELECT t, 'T', 'Ts', m.id, 'is_a', p, 'atm_root' FROM modules m, (VALUES ('atm_a', 'atma'), ('atm_b', 'atmb')) v(t, p) WHERE m.module_slug = 'atlmod';
    DELETE FROM modules WHERE module_slug = 'atlmod'$$, 'a module with a base and its types is deleted');

SELECT * FROM finish();
ROLLBACK;
