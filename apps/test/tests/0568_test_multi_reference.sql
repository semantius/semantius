-- Multi-reference fields (docs/multi-reference.md): a field that holds several
-- keys of one entity, its target, as the rows of a junction entity. It has no
-- column: the generated function <field>_get(<entity>) reads the values, and the
-- generated column <field>_set takes a write, which its triggers turn into the
-- junction's rows in the same statement, with the caller's rights.
--   PART 1   resolving reference_table: the junction, its named and back field,
--            the target (90212, 91103)
--   PART 2   the owning entity is a plain entity (91104)
--   PART 3   the types of the values, of the write column and in get_schema
--   PART 4   reading
--   PART 5   writing, and the generic readers of a row
--   PART 6   upserts (91107)
--   PART 7   the caller's rights (42501, 91106)
--   PART 8   deletes of records
--   PART 9   the pair index (91108)
--   PART 10  the field's own rules (91104, 91105)
--   PART 11  ensure_entities
--   PART 12  entities.attachables
--   PART 13  roles.permission_names
--   PART 14  renames, changes of the junction (91103), 90260, deletes of the
--            field and of the entity
--   PART 15  users.roles
--   PART 16  permissions.included_permissions
--   PART 17  a value stored in the hand-off before the statement (91109)
--
-- Fixtures: user1 holds public:read and public:write, user2 is a member of
-- Northwind Sales, user3 is an administrator. Fixture entities use the 'mr'
-- prefix; everything is rolled back.
BEGIN;

SELECT plan(112);

SELECT authenticate_as('user3');

-- A junction entity: two parent fields, the back field first. Nothing writes
-- its label, so it is not required: the record is named by the two it links.
CREATE FUNCTION pg_temp.mr_junction(p_name TEXT, p_back TEXT, p_back_entity TEXT,
                                    p_named TEXT, p_named_entity TEXT, p_named_mode TEXT DEFAULT 'cascade')
RETURNS VOID LANGUAGE plpgsql AS $fn$
BEGIN
    INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, entity_type)
    VALUES (p_name, p_name, p_name, 1, 'public:read', 'admin', 'junction');
    UPDATE fields SET input_type = 'default' WHERE table_name = p_name AND field_name = 'label';
    INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
    VALUES (p_name, p_back, p_back, 'parent', 10, p_back_entity, 'cascade'),
           (p_name, p_named, p_named, 'parent', 20, p_named_entity, p_named_mode);
END
$fn$;

-- The codes a list of statements raises, 'none' for one that does not.
CREATE FUNCTION pg_temp.mr_codes(p_sql TEXT[]) RETURNS TEXT LANGUAGE sql AS $fn$
    SELECT string_agg(coalesce(catch_error(q) ->> 'code', 'none'), ', ' ORDER BY o)
      FROM unnest(p_sql) WITH ORDINALITY AS t(q, o)
$fn$;

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('mr_owners', 'Owner', 'Owners', 1, 'public:read', 'admin'),
       ('mr_tags',   'Tag',   'Tags',   1, 'public:read', 'admin'),
       ('mr_people', 'Person', 'People', 1, 'public:read', 'admin'),
       ('mr_types',  'Type',  'Types',  1, 'public:read', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type)
VALUES ('mr_codes', 'Code', 'Codes', 1, 'public:read', 'admin', 'text'),
       ('mr_uuids', 'Uuid', 'Uuids', 1, 'public:read', 'admin', 'uuid');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('mr_tids',  'Tid',  'Tids',  1, 'public:read', 'admin', 'typeid', 'mrtid'),
       ('mr_nums',  'Num',  'Nums',  1, 'public:read', 'admin', 'typenumber', 'MRN'),
       ('mr_roots', 'Root', 'Roots', 1, 'public:read', 'admin', 'typeid', 'mrroot'),
       ('mr_tnums', 'Tnum', 'Tnums', 1, 'public:read', 'admin', 'typenumber', 'MRT');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
VALUES ('mr_tid_subs', 'Tid Sub', 'Tid Subs', 1, 'is_a', 'mrtidsub', 'mr_tids');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, id_refentity)
VALUES ('mr_tid_more', 'Tid More', 'Tid Mores', 1, 'has_a', 'mr_tids');

SELECT pg_temp.mr_junction('mr_owner_tags', 'owner_id', 'mr_owners', 'tag_id', 'mr_tags');
INSERT INTO mr_tags (label) VALUES ('t1'), ('t2'), ('t3'), ('t4');
INSERT INTO mr_owners (label) VALUES ('o1'), ('o2'), ('o3');

CREATE FUNCTION pg_temp.tag(p_label TEXT) RETURNS BIGINT LANGUAGE sql AS
$fn$ SELECT id FROM public.mr_tags WHERE label = p_label $fn$;
-- The labels of an array of tag ids, in its order: the values read as names.
CREATE FUNCTION pg_temp.tags(p_ids BIGINT[]) RETURNS TEXT LANGUAGE sql AS
$fn$ SELECT '{' || coalesce(string_agg(t.label, ',' ORDER BY u.o), '') || '}'
       FROM unnest(p_ids) WITH ORDINALITY AS u(id, o) JOIN public.mr_tags t ON t.id = u.id $fn$;

-- =====================================================
-- PART 1: resolving reference_table
-- =====================================================
SELECT lives_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
      VALUES ('mr_owners', 'tags', 'Tags', 'multi-reference', 50, 'mr_owner_tags'),
             ('mr_tags', 'owners', 'Owners', 'multi-reference', 50, 'mr_owner_tags:owner_id')$$,
    'a multi-reference takes a junction alone, or a junction and its field');

SELECT is(
    (SELECT string_agg(table_name || '.' || field_name || '=' || reference_table, ', ' ORDER BY table_name)
       FROM fields WHERE format = 'multi-reference' AND table_name IN ('mr_owners', 'mr_tags')),
    'mr_owners.tags=mr_owner_tags:tag_id, mr_tags.owners=mr_owner_tags:owner_id',
    'a junction given alone is stored with the field that holds the values, the one that points away from the entity');

-- A junction that links two records of one entity: both fields point at it.
SELECT pg_temp.mr_junction('mr_friendships', 'person_id', 'mr_people', 'friend_id', 'mr_people');
SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_people', 'friends', 'Friends', 'multi-reference', 50, 'mr_friendships')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_people', 'friends', 'Friends', 'multi-reference', 50, 'mr_friendships:friend_id')$$]),
    '91103, none',
    'a junction that links two records of the entity needs the field named; named, the other field points back');

SELECT is(
    (SELECT jsonb_build_object('code', e ->> 'code', 'message', e ->> 'message', 'hint', (e ->> 'hint')::jsonb)
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('mr_people', 'buddies', 'Buddies', 'multi-reference', 60, 'mr_friendships')$$) AS e),
    jsonb_build_object('code', '91103',
                       'message', 'Field ${field_name} on ${table} cannot read through ${junction}: ${problem}',
                       'hint', jsonb_build_object('field_name', 'buddies', 'table', 'mr_people', 'junction', 'mr_friendships',
                                                  'problem', 'mr_friendships has 0 parent fields that point at an entity other than mr_people, not 1, so the field must be named (mr_friendships:<field>)')),
    '91103 names the field, its entity, the junction and the problem');

-- Junctions that do not resolve, one problem each.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('mr_plain', 'Plain', 'Plains', 1, 'public:read', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, entity_type, managed)
VALUES ('mr_unmanaged', 'Unmanaged', 'Unmanageds', 1, 'public:read', 'admin', 'junction', FALSE);
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity, entity_type)
VALUES ('mr_tid_pairs', 'Tid Link', 'Tid Links', 1, 'is_a', 'mrtidpair', 'mr_tids', 'junction');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, entity_type)
VALUES ('mr_one', 'One', 'Ones', 1, 'public:read', 'admin', 'junction');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('mr_plain', 'owner_id', 'Owner', 'parent', 10, 'mr_owners', 'cascade'),
       ('mr_plain', 'tag_id', 'Tag', 'parent', 20, 'mr_tags', 'cascade'),
       ('mr_unmanaged', 'owner_id', 'Owner', 'parent', 10, 'mr_owners', 'cascade'),
       ('mr_unmanaged', 'tag_id', 'Tag', 'parent', 20, 'mr_tags', 'cascade'),
       ('mr_one', 'owner_id', 'Owner', 'parent', 10, 'mr_owners', 'cascade');
SELECT pg_temp.mr_junction('mr_three', 'owner_id', 'mr_owners', 'tag_id', 'mr_tags');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('mr_three', 'person_id', 'Person', 'parent', 30, 'mr_people', 'cascade');
SELECT pg_temp.mr_junction('mr_tag_codes', 'tag_id', 'mr_tags', 'code_id', 'mr_codes');

SELECT is(
    (SELECT string_agg(v || ' ' || coalesce(catch_error(format(
                $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                  VALUES ('mr_owners', 'bad', 'Bad', 'multi-reference', 90, %L)$$, v)) ->> 'code', 'none'), ', ' ORDER BY o)
       FROM unnest(ARRAY['mr_nowhere', 'mr_plain', 'mr_unmanaged', 'mr_tid_pairs', 'mr_one', 'mr_three',
                         'mr_owner_tags:label', 'mr_tag_codes:code_id']) WITH ORDINALITY AS t(v, o)),
    'mr_nowhere 90212, mr_plain 91103, mr_unmanaged 91103, mr_tid_pairs 91103, mr_one 91103, mr_three 91103, '
    || 'mr_owner_tags:label 91103, mr_tag_codes:code_id 91103',
    'refused: no entity (90212); an entity_type other than junction, an unmanaged or is_a junction, one or three parent fields without a field named, a field that is no parent field, and no field that points back (91103)');

-- =====================================================
-- PART 2: the owning entity is a plain entity
-- =====================================================
SELECT pg_temp.mr_junction('mr_sub_tags', 'sub_id', 'mr_tid_subs', 'tag_id', 'mr_tags');
SELECT pg_temp.mr_junction('mr_more_tags', 'more_id', 'mr_tid_more', 'tag_id', 'mr_tags');
SELECT pg_temp.mr_junction('mr_tid_tags', 'tid_id', 'mr_tids', 'tag_id', 'mr_tags');
SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_tid_subs', 'tags', 'Tags', 'multi-reference', 50, 'mr_sub_tags')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_tid_more', 'tags', 'Tags', 'multi-reference', 50, 'mr_more_tags')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_tids', 'tags', 'Tags', 'multi-reference', 50, 'mr_tid_tags')$$]),
    '91104, 91104, 91104',
    'an is_a or has_a entity cannot own a multi-reference, nor an entity with one below it (91104)');

SELECT pg_temp.mr_junction('mr_root_tags', 'root_id', 'mr_roots', 'tag_id', 'mr_tags');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
VALUES ('mr_roots', 'tags', 'Tags', 'multi-reference', 50, 'mr_root_tags');
SELECT is(
    (SELECT (e ->> 'code') || ' ' || ((e ->> 'hint')::jsonb ->> 'problem')
       FROM catch_error($$INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
                          VALUES ('mr_root_subs', 'Root Sub', 'Root Subs', 1, 'is_a', 'mrrootsub', 'mr_roots')$$) AS e),
    '91104 its entity is not a plain entity: a managed entity that is not an is_a or has_a entity and has none below it',
    'and no is_a or has_a entity is created below an entity that owns one');

-- =====================================================
-- PART 3: the types
-- =====================================================
SELECT pg_temp.mr_junction('mr_types_tags',  'type_id', 'mr_types', 'tag_id',  'mr_tags');
SELECT pg_temp.mr_junction('mr_types_codes', 'type_id', 'mr_types', 'code_id', 'mr_codes');
SELECT pg_temp.mr_junction('mr_types_uuids', 'type_id', 'mr_types', 'uuid_id', 'mr_uuids');
SELECT pg_temp.mr_junction('mr_types_tids',  'type_id', 'mr_types', 'tid_id',  'mr_tids');
SELECT pg_temp.mr_junction('mr_types_nums',  'type_id', 'mr_types', 'num_id',  'mr_nums');
INSERT INTO fields (table_name, field_name, title, description, format, field_order, reference_table)
VALUES ('mr_types', 'tags',  'Tags',  'The tags of the type', 'multi-reference', 50, 'mr_types_tags'),
       ('mr_types', 'codes', 'Codes', '', 'multi-reference', 60, 'mr_types_codes'),
       ('mr_types', 'uuids', 'Uuids', '', 'multi-reference', 70, 'mr_types_uuids'),
       ('mr_types', 'tids',  'Tids',  '', 'multi-reference', 80, 'mr_types_tids'),
       ('mr_types', 'nums',  'Nums',  '', 'multi-reference', 90, 'mr_types_nums');

SELECT is(
    (SELECT string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod) || ' ' || CASE WHEN a.attnotnull THEN 'NOT NULL' ELSE 'NULL' END
                       || ' ' || coalesce(pg_get_expr(d.adbin, d.adrelid), 'no default'), ', ' ORDER BY a.attname)
       FROM pg_attribute a
       LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
      WHERE a.attrelid = 'public.mr_types'::regclass AND a.attname LIKE '%\_set' AND NOT a.attisdropped),
    'codes_set text[] NULL no default, nums_set common.typenumber[] NULL no default, tags_set bigint[] NULL no default, '
    || 'tids_set common.typeid[] NULL no default, uuids_set uuid[] NULL no default',
    'the write column <field>_set is a nullable array of the target''s key type, without a default');

SELECT is(
    (SELECT string_agg(p.proname || ' ' || p.prorettype::regtype::text || ' ' || CASE WHEN p.prosecdef THEN 'definer' ELSE 'invoker' END,
                       ', ' ORDER BY p.proname)
       FROM pg_proc p
      WHERE p.pronamespace = 'public'::regnamespace AND p.pronargs = 1
        AND p.proargtypes[0] = 'public.mr_types'::regtype
        AND p.proname IN ('tags_get', 'codes_get', 'uuids_get', 'tids_get', 'nums_get')),
    'codes_get text[] invoker, nums_get common.typenumber[] invoker, tags_get bigint[] invoker, tids_get common.typeid[] invoker, uuids_get uuid[] invoker',
    'the read function <field>_get(<entity>) returns the same array, as the caller');

SELECT is(
    (SELECT string_agg(k || ' ' || (p -> k -> 'items' ->> 'type') || CASE WHEN p -> k -> 'items' ? 'pattern' THEN ' pattern' ELSE '' END,
                       ', ' ORDER BY k)
       FROM (SELECT get_schema('mr_types')::jsonb -> 'properties' AS p) s,
            unnest(ARRAY['tags_get', 'codes_get', 'uuids_get', 'tids_get', 'nums_get']) AS k),
    'codes_get string, nums_get string pattern, tags_get integer, tids_get string pattern, uuids_get string',
    'get_schema names each <field>_get and types the items after the target''s key, with the pattern of a Typed Id or Typed Number');

SELECT is(
    (SELECT (p -> 'tags_get') - ARRAY['title', 'description', 'inputMode', 'width', 'field_order', 'is_core', 'searchable',
                                  'cube_type', 'unique_value', 'relationship_label']
       FROM (SELECT get_schema('mr_types')::jsonb -> 'properties' AS p) s),
    jsonb_build_object(
        'type', 'array', 'items', jsonb_build_object('type', 'integer'), 'format', 'multi-reference',
        'reference_table', 'mr_types_tags:tag_id',
        'junction', jsonb_build_object('table', 'mr_types_tags', 'field', 'tag_id', 'back_field', 'type_id'),
        'reference_table_name', 'mr_tags',
        'reference_table_id_column', 'id', 'reference_table_label_column', 'label',
        'reference_table_singular_label', 'Tag', 'reference_table_plural_label', 'Tags'),
    'get_schema describes the field under its read name: an array, the stored value, the junction, the table its lookup reads, the target''s columns; no default, no delete mode, no write column');

SELECT ok(
    NOT (get_schema('mr_types')::jsonb -> 'required') ? 'tags_get'
    AND NOT (get_schema('mr_types')::jsonb -> 'properties') ? 'tags'
    AND get_schema('mr_types')::text NOT LIKE '%tags\_set%'
    AND obj_description('public.tags_get(public.mr_types)'::regprocedure, 'pg_proc') = 'The tags of the type'
    AND obj_description('public.codes_get(public.mr_types)'::regprocedure, 'pg_proc') = 'Codes',
    'it is never required, neither the stored name nor the write column appears in the schema, and the function carries the field''s description, or its title');

-- =====================================================
-- PART 4: reading
-- =====================================================
INSERT INTO mr_owner_tags (owner_id, tag_id)
SELECT o.id, t.id FROM mr_owners o, mr_tags t
 WHERE o.label = 'o1' AND t.label IN ('t3', 't1', 't2');

SELECT is(
    (SELECT string_agg(o.label || ' ' || pg_temp.tags(tags_get(o)), ', ' ORDER BY o.label) FROM mr_owners o),
    'o1 {t1,t2,t3}, o2 {}, o3 {}',
    'the read function returns the junction''s values of the record, sorted, and an empty array, never NULL');

SELECT is(
    (SELECT string_agg(t.label || ' ' || cardinality(owners_get(t)), ', ' ORDER BY t.label) FROM mr_tags t),
    't1 1, t2 1, t3 1, t4 0',
    'and the other side reads the same junction');

-- The junction's row-level security applies to the reader: a select_rule
-- that hides one pair.
UPDATE mr_owner_tags SET label = 'hidden' WHERE tag_id = pg_temp.tag('t2');
UPDATE entities SET select_rule = '{"!=": [{"var": "label"}, "hidden"]}' WHERE table_name = 'mr_owner_tags';
SELECT authenticate_as('user1');
SELECT is(
    (SELECT pg_temp.tags(tags_get(o)) FROM mr_owners o WHERE o.label = 'o1'),
    '{t1,t3}',
    'a reader reads the values whose junction rows it sees');
SELECT authenticate_as('user3');
UPDATE entities SET select_rule = '{}' WHERE table_name = 'mr_owner_tags';
DELETE FROM mr_owner_tags;

-- =====================================================
-- PART 5: writing
-- =====================================================
CREATE FUNCTION pg_temp.mr_insert_returning() RETURNS TEXT LANGUAGE plpgsql AS $fn$
DECLARE
    v TEXT;
BEGIN
    INSERT INTO public.mr_owners (label, tags_set) VALUES ('w1', ARRAY[pg_temp.tag('t1'), pg_temp.tag('t2')])
    RETURNING tags_get(mr_owners.*)::text || ' ' || coalesce(tags_set::text, 'NULL') INTO v;
    RETURN v;
END
$fn$;

SELECT is(pg_temp.mr_insert_returning(), '{} NULL',
    'the response of the write shows the values from before it, and NULL for the write column');
SELECT is(
    (SELECT pg_temp.tags(tags_get(o)) || ' ' || coalesce(o.tags_set::text, 'NULL') FROM mr_owners o WHERE o.label = 'w1'),
    '{t1,t2} NULL',
    'an INSERT with <field>_set creates the junction rows, and the column stays NULL in storage');

UPDATE mr_owners SET label = 'w1' WHERE label = 'w1';
UPDATE mr_owners SET tags_set = NULL WHERE label = 'w1';
SELECT is((SELECT pg_temp.tags(tags_get(o)) FROM mr_owners o WHERE o.label = 'w1'), '{t1,t2}',
    'an UPDATE that leaves the column out, or writes NULL, changes nothing');

UPDATE mr_owners SET tags_set = ARRAY[pg_temp.tag('t3'), pg_temp.tag('t2'), pg_temp.tag('t3')] WHERE label = 'w1';
SELECT is(
    (SELECT pg_temp.tags(tags_get(o)) || ' ' || (SELECT count(*) FROM mr_owner_tags j WHERE j.owner_id = o.id)
       FROM mr_owners o WHERE o.label = 'w1'),
    '{t2,t3} 2',
    'a write replaces the values: t1 goes, t3 comes, t2 stays, and a value given twice is one row');

UPDATE mr_owners SET tags_set = '{}' WHERE label = 'w1';
SELECT is((SELECT pg_temp.tags(tags_get(o)) FROM mr_owners o WHERE o.label = 'w1'), '{}',
    'an empty array removes every value');

SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$UPDATE mr_owners SET tags_set = ARRAY[NULL::bigint] WHERE label = 'w1'$$,
        $$UPDATE mr_owners SET tags_set = ARRAY[987654321::bigint] WHERE label = 'w1'$$,
        $$INSERT INTO mr_owners (id, label, tags_set) VALUES (NULL, 'nk', ARRAY[pg_temp.tag('t1')])$$]),
    '23502, 23503, 23502',
    'a NULL value is refused like a NULL key of the junction, a key the target does not have like any foreign key, and a record whose key is NULL by its own NOT NULL');

INSERT INTO mr_owners (label, tags_set)
VALUES ('m1', ARRAY[pg_temp.tag('t1')]),
       ('m2', ARRAY[pg_temp.tag('t2'), pg_temp.tag('t3')]),
       ('m3', NULL),
       ('m4', '{}');
SELECT is(
    (SELECT string_agg(o.label || ' ' || pg_temp.tags(tags_get(o)), ', ' ORDER BY o.label) FROM mr_owners o WHERE o.label LIKE 'm_'),
    'm1 {t1}, m2 {t2,t3}, m3 {}, m4 {}',
    'a multi-row INSERT gives each record its own values');

INSERT INTO mr_roots (label, tags_set) VALUES ('r1', ARRAY[pg_temp.tag('t4')]);
SELECT pg_temp.mr_junction('mr_tnum_tags', 'tnum_id', 'mr_tnums', 'tag_id', 'mr_tags');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
VALUES ('mr_tnums', 'tags', 'Tags', 'multi-reference', 50, 'mr_tnum_tags');
INSERT INTO mr_tnums (label, tags_set) VALUES ('n1', ARRAY[pg_temp.tag('t1'), pg_temp.tag('t4')]);
SELECT is(
    (SELECT pg_temp.tags(tags_get(r)) FROM mr_roots r WHERE r.label = 'r1')
    || ' ' || (SELECT pg_temp.tags(tags_get(n)) || ' ' || (n.id LIKE 'MRT-%')::text FROM mr_tnums n WHERE n.label = 'n1'),
    '{t4} {t1,t4} true',
    'an entity with a Typed Id or Typed Number key takes the values under the key its trigger assigns');

-- Targets keyed by text, uuid, Typed Id and Typed Number: the values are
-- written and read as keys of that type.
INSERT INTO mr_codes (id, label) VALUES ('c2', 'c2'), ('c1', 'c1');
INSERT INTO mr_uuids (label) VALUES ('u1'), ('u2');
INSERT INTO mr_tids (label) VALUES ('d1'), ('d2');
INSERT INTO mr_nums (label) VALUES ('n1'), ('n2');
INSERT INTO mr_types (label, codes_set, uuids_set, tids_set, nums_set)
VALUES ('ty1', ARRAY['c2', 'c1'],
        (SELECT array_agg(id) FROM mr_uuids), (SELECT array_agg(id) FROM mr_tids), (SELECT array_agg(id) FROM mr_nums));
SELECT is(
    (SELECT concat_ws(' ', codes_get(t)::text,
                      (uuids_get(t) = (SELECT array_agg(id ORDER BY id) FROM mr_uuids))::text,
                      (tids_get(t) = (SELECT array_agg(id ORDER BY id) FROM mr_tids))::text,
                      (nums_get(t) = (SELECT array_agg(id ORDER BY id) FROM mr_nums))::text,
                      (SELECT count(*) FROM mr_types_uuids) + (SELECT count(*) FROM mr_types_tids) + (SELECT count(*) FROM mr_types_nums))
       FROM mr_types t WHERE t.label = 'ty1'),
    '{c1,c2} true true true 6',
    'a write through a text, uuid, Typed Id or Typed Number target stores the pairs, read back as keys of the target''s type');

-- A write of <field>_set is an edit of the record, so the stamps move to the
-- writer. Inside one transaction updated_at is CURRENT_TIMESTAMP before and
-- after, so updated_by shows it: a write without claims first records no
-- user, then user3's write records user3. Not with session_replication_role,
-- nor with a stamp the owner writes: the first needs superuser and the second
-- BYPASSRLS, which the suite must not require (Neon, Supabase).
RESET ROLE;
DO $$
BEGIN
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', '', true);
END $$;
UPDATE public.mr_owners SET updated_by = NULL WHERE label = 'o2';
SELECT set_config('mr.planted_by',
                  coalesce((SELECT o.updated_by::text FROM public.mr_owners o WHERE o.label = 'o2'), 'none'), true);
SELECT authenticate_as('user3');
UPDATE mr_owners SET tags_set = ARRAY[pg_temp.tag('t1')] WHERE label = 'o2';
SELECT is(
    current_setting('mr.planted_by') || ' '
    || (SELECT u.external_id FROM mr_owners o JOIN users u ON u.id = o.updated_by WHERE o.label = 'o2'),
    'none user3',
    'a write of <field>_set moves updated_by to the writer');

-- What reads the stored row sees the write column NULL: the audit log, the
-- record reader, and the read policy, here a select_rule that hides every row
-- whose write column holds a value. Search is in PART 13.
UPDATE entities SET audit_log = TRUE, select_rule = '{"==": [{"var": "tags_set"}, null]}' WHERE table_name = 'mr_owners';
INSERT INTO mr_owners (label, tags_set) VALUES ('w2', ARRAY[pg_temp.tag('t3')]);
SELECT is(
    (SELECT concat_ws(' ', (SELECT (l.record -> 'tags_set')::text FROM audit_record_logs l
                             WHERE l.table_name = 'mr_owners' AND l.record ->> 'id' = o.id::text
                             ORDER BY l.id DESC LIMIT 1),
                           (get_record_by_id('mr_owners', o.id::text) -> 'tags_set')::text,
                           pg_temp.tags(tags_get(o)))
       FROM mr_owners o WHERE o.label = 'w2'),
    'null null {t3}',
    'the audit log and the record reader see the write column NULL, as it is stored');
SELECT authenticate_as('user1');
SELECT is(
    (SELECT string_agg(o.label, ',' ORDER BY o.label) FROM mr_owners o WHERE o.label IN ('o1', 'o2', 'w2')),
    'o1,o2,w2',
    'the read policy sees it NULL too: the select_rule hides no record, the one just written included');
SELECT authenticate_as('user3');
UPDATE entities SET audit_log = FALSE, select_rule = '{}' WHERE table_name = 'mr_owners';
DELETE FROM mr_owners WHERE label = 'w2';

-- =====================================================
-- PART 6: upserts
-- =====================================================
INSERT INTO fields (table_name, field_name, title, format, field_order, unique_value)
VALUES ('mr_owners', 'code', 'Code', 'text', 60, TRUE);
UPDATE mr_owners SET code = 'C1' WHERE label = 'o3';

INSERT INTO mr_owners (id, label, tags_set)
SELECT o.id, 'o3', ARRAY[pg_temp.tag('t2')] FROM mr_owners o WHERE o.label = 'o3'
    ON CONFLICT (id) DO UPDATE SET tags_set = EXCLUDED.tags_set, label = EXCLUDED.label;
SELECT is((SELECT pg_temp.tags(tags_get(o)) FROM mr_owners o WHERE o.label = 'o3'), '{t2}',
    'an upsert on the key applies the values to the record that exists');

SELECT is(
    (SELECT (e ->> 'code') || ' ' || (e ->> 'message') || ' ' || ((e ->> 'hint')::jsonb - 'keys')::text
       FROM catch_error($$INSERT INTO mr_owners (label, code, tags_set) VALUES ('o3 again', 'C1', ARRAY[pg_temp.tag('t3')])
                          ON CONFLICT (code) WHERE code IS NOT NULL AND code != '' DO UPDATE SET tags_set = EXCLUDED.tags_set$$) AS e),
    '91107 ${field_name} on ${table} was written but not applied '
    || jsonb_build_object('hint', 'Upsert on the key, or write the record before its values.',
                          'field_name', 'tags', 'table', 'mr_owners')::text,
    'an upsert whose conflict target is another column applies the values to no row, and raises 91107 rather than losing them');

SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$INSERT INTO mr_owners (id, label, tags_set)
          SELECT o.id, 'o3', ARRAY[pg_temp.tag('t3')] FROM mr_owners o WHERE o.label = 'o3'
              ON CONFLICT (id) DO NOTHING$$]),
    '91107',
    'and so does DO NOTHING on a record that exists');

SELECT is((SELECT pg_temp.tags(tags_get(o)) FROM mr_owners o WHERE o.label = 'o3'), '{t2}',
    'neither changed the values');

-- =====================================================
-- PART 7: the caller's rights
-- =====================================================
-- user1 may write documents. The junction mr_doc_marks is admin's to write,
-- mr_doc_notes everybody's, but its select_rule hides the secret rows.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('mr_docs',  'Doc',  'Docs',  1, 'public:read', 'public:write'),
       ('mr_marks', 'Mark', 'Marks', 1, 'public:read', 'admin');
SELECT pg_temp.mr_junction('mr_doc_marks', 'doc_id', 'mr_docs', 'mark_id', 'mr_marks');
SELECT pg_temp.mr_junction('mr_doc_notes', 'doc_id', 'mr_docs', 'note_id', 'mr_marks');
UPDATE entities SET edit_permission = 'public:write', select_rule = '{"!=": [{"var": "label"}, "secret"]}'
 WHERE table_name = 'mr_doc_notes';
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
VALUES ('mr_docs', 'marks', 'Marks', 'multi-reference', 50, 'mr_doc_marks'),
       ('mr_docs', 'notes', 'Notes', 'multi-reference', 60, 'mr_doc_notes');
INSERT INTO mr_marks (label) VALUES ('k1'), ('k2'), ('k3');
INSERT INTO mr_docs (label, marks_set) SELECT 'd1', ARRAY[id] FROM mr_marks WHERE label = 'k1';
INSERT INTO mr_doc_notes (doc_id, note_id, label)
SELECT d.id, k.id, CASE k.label WHEN 'k2' THEN 'secret' ELSE '' END
  FROM mr_docs d, mr_marks k WHERE d.label = 'd1' AND k.label IN ('k1', 'k2');

SELECT authenticate_as('user1');
SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$INSERT INTO mr_docs (label, marks_set) SELECT 'd2', ARRAY[id] FROM mr_marks WHERE label = 'k1'$$]),
    '42501',
    'a pair the caller may not insert into the junction is refused with 42501');

SELECT is(
    (SELECT (e ->> 'code') || ' ' || (e ->> 'message') || ' ' || (e ->> 'hint')
       FROM catch_error($$UPDATE mr_docs SET marks_set = '{}' WHERE label = 'd1'$$) AS e),
    '91106 ${field_name} on ${table} could not remove ${values}: the junction ${junction} refuses the delete '
    || jsonb_build_object('field_name', 'marks', 'table', 'mr_docs', 'values', (SELECT id::text FROM mr_marks WHERE label = 'k1'),
                          'junction', 'mr_doc_marks')::text,
    'a junction row the caller sees but may not delete raises 91106 instead of staying behind silently');

UPDATE mr_docs SET notes_set = (SELECT array_agg(id) FROM mr_marks WHERE label IN ('k2', 'k3')) WHERE label = 'd1';
SELECT is((SELECT string_agg(k.label, ',' ORDER BY k.label) FROM mr_docs d, mr_marks k
            WHERE d.label = 'd1' AND k.id = ANY (notes_get(d))),
    'k3',
    'a pair that exists but is hidden from the caller is not written again and raises nothing; the caller reads what it sees');

UPDATE mr_docs SET notes_set = '{}' WHERE label = 'd1';
RESET ROLE;
SELECT is(
    (SELECT string_agg(k.label || ' ' || j.label, ',' ORDER BY k.label)
       FROM public.mr_doc_notes j JOIN public.mr_marks k ON k.id = j.note_id),
    'k2 secret',
    'a caller who sees part of the junction changes that part and leaves the rest');
SELECT authenticate_as('user3');

-- =====================================================
-- PART 8: deletes of records
-- =====================================================
SELECT pg_temp.mr_junction('mr_owner_pins', 'owner_id', 'mr_owners', 'pin_id', 'mr_marks', 'restrict');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
VALUES ('mr_owners', 'pins', 'Pins', 'multi-reference', 70, 'mr_owner_pins');
UPDATE mr_owners SET pins_set = (SELECT array_agg(id) FROM mr_marks WHERE label = 'k3') WHERE label = 'm1';

DELETE FROM mr_owners WHERE label = 'm2';
SELECT is(
    (SELECT count(*)::int FROM mr_owner_tags j WHERE NOT EXISTS (SELECT 1 FROM mr_owners o WHERE o.id = j.owner_id)),
    0,
    'deleting a record deletes its junction rows, through the back field''s cascade');

DELETE FROM mr_tags WHERE label = 't1';
SELECT is(
    (SELECT string_agg(o.label || ' ' || pg_temp.tags(tags_get(o)), ', ' ORDER BY o.label) FROM mr_owners o WHERE o.label IN ('m1', 'o2')),
    'm1 {}, o2 {}',
    'deleting a target removes it from every record''s values');

-- ON DELETE RESTRICT raises 23001 (restrict_violation) on PostgreSQL 18 and
-- 23503 (foreign_key_violation) before (Neon, Supabase), so either code passes,
-- as in 0550_test_foreign_keys.sql.
SELECT ok(
    pg_temp.mr_codes(ARRAY[$$DELETE FROM mr_marks WHERE label = 'k3'$$]) IN ('23001', '23503'),
    'a named field with delete mode restrict refuses the delete of a target that a record holds');

-- =====================================================
-- PART 9: the pair index
-- =====================================================
SELECT is(
    (SELECT count(*)::int FROM pg_index i
      WHERE i.indrelid = 'public.mr_owner_tags'::regclass AND i.indisunique AND i.indnkeyatts = 2),
    1,
    'the two multi-references that read through mr_owner_tags, one from each side, share one unique index on the pair');
SELECT is(
    (SELECT pg_get_indexdef(i.indexrelid) FROM pg_index i
      WHERE i.indrelid = 'public.mr_owner_tags'::regclass AND i.indisunique AND i.indnkeyatts = 2),
    'CREATE UNIQUE INDEX mr_owner_tags_owner_id_tag_id_key ON public.mr_owner_tags USING btree (owner_id, tag_id)',
    'the data dictionary created it, on the back field and the named field');

SELECT pg_temp.mr_junction('mr_pre', 'a_id', 'mr_owners', 'b_id', 'mr_tags');
RESET ROLE;
CREATE UNIQUE INDEX mr_pre_custom ON public.mr_pre (b_id, a_id);
SELECT authenticate_as('user3');
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
VALUES ('mr_owners', 'pres', 'Pres', 'multi-reference', 80, 'mr_pre');
SELECT is(
    (SELECT string_agg(c.relname, ', ') FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
      WHERE i.indrelid = 'public.mr_pre'::regclass AND i.indisunique AND i.indnkeyatts = 2),
    'mr_pre_custom',
    'a unique index on the pair in the other order is used, not a second one created');

SELECT pg_temp.mr_junction('mr_dup', 'a_id', 'mr_owners', 'b_id', 'mr_tags');
INSERT INTO mr_dup (a_id, b_id)
SELECT o.id, t.id FROM mr_owners o, mr_tags t, generate_series(1, 2) g WHERE o.label = 'o1' AND t.label IN ('t2', 't3');
SELECT is(
    (SELECT jsonb_build_object('code', e ->> 'code', 'message', e ->> 'message', 'hint', (e ->> 'hint')::jsonb - 'pair')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('mr_owners', 'dups', 'Dups', 'multi-reference', 90, 'mr_dup')$$) AS e),
    jsonb_build_object('code', '91108',
                       'message', '${junction} has ${count} duplicate pairs of ${fields}, starting with ${pair}',
                       'hint', jsonb_build_object('junction', 'mr_dup', 'count', 2, 'fields', 'a_id, b_id',
                                                  'hint', 'Delete the duplicate rows of the junction, then write the field again.')),
    'a junction with duplicate pairs refuses the index, and with it the field (91108)');

-- =====================================================
-- PART 10: the field's own rules
-- =====================================================
SELECT is(
    (SELECT string_agg(k || ' ' || coalesce(catch_error(format(
                $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, %s)
                  VALUES ('mr_people', 'pals', 'Pals', 'multi-reference', 90, 'mr_friendships:friend_id', %s)$$, c, v)) ->> 'code', 'none'),
                       ', ' ORDER BY o)
       FROM (VALUES (1, 'key', 'is_pk', 'TRUE'), (2, 'required', 'input_type', '''required'''),
                    (3, 'searchable', 'searchable', 'TRUE'), (4, 'unique', 'unique_value', 'TRUE'),
                    (5, 'rollup', 'rollup', '''{"link_field": "mr_friendships.person_id", "function": "count"}'''),
                    (6, 'default', 'default_value', '''x'''), (7, 'delete mode', 'reference_delete_mode', '''cascade'''),
                    (8, 'assignee', 'ctype', '''assignee''')) AS t(o, k, c, v)),
    'key 91104, required 91104, searchable 91104, unique 91104, rollup 91104, default 91104, delete mode 91104, assignee 91029',
    'a multi-reference is no key, not required, searchable, unique or a rollup, has no default or delete mode (91104), and is no assignee field (91029, which is raised first)');

-- A computed rule writes neither the field nor its write column, refused
-- from the field's side and from the rule's with the same code and problem.
UPDATE entities SET computed_fields = '[{"name": "pals", "jsonlogic": "x"}, {"name": "buds_set", "jsonlogic": "x"}]'
 WHERE table_name = 'mr_people';
SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_people', 'pals', 'Pals', 'multi-reference', 90, 'mr_friendships:friend_id')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_people', 'buds', 'Buds', 'multi-reference', 90, 'mr_friendships:friend_id')$$,
        $$UPDATE entities SET computed_fields = '[{"name": "friends", "jsonlogic": "x"}]' WHERE table_name = 'mr_people'$$,
        $$UPDATE entities SET computed_fields = '[{"name": "friends_set", "jsonlogic": "x"}]' WHERE table_name = 'mr_people'$$,
        $$UPDATE entities SET label_parent = 'friends' WHERE table_name = 'mr_people'$$]),
    '91104, 91104, 91104, 91104, 90227',
    'no computed rule writes a multi-reference or its write column, from either side (91104), and label_parent cannot name it (90227)');
SELECT is(
    (SELECT string_agg((e ->> 'code') || ' ' || ((e ->> 'hint')::jsonb ->> 'field_name') || ': ' || ((e ->> 'hint')::jsonb ->> 'problem'),
                       ' | ' ORDER BY o)
       FROM unnest(ARRAY[
                $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                  VALUES ('mr_people', 'buds', 'Buds', 'multi-reference', 90, 'mr_friendships:friend_id')$$,
                $$UPDATE entities SET computed_fields = '[{"name": "friends_set", "jsonlogic": "x"}]' WHERE table_name = 'mr_people'$$])
            WITH ORDINALITY AS t(q, o), catch_error(q) AS e),
    '91104 buds: a computed_fields rule of the entity writes buds_set, its write column, which holds NULL in storage | '
    || '91104 friends: a computed_fields rule of the entity writes friends_set, its write column, which holds NULL in storage',
    '91104 names the multi-reference and the write column the rule writes, from either side');
UPDATE entities SET computed_fields = '[]' WHERE table_name = 'mr_people';

-- Deleting a field leaves the label_parent that names it behind, so 90227
-- alone would let a multi-reference be created under the name.
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
VALUES ('mr_people', 'mentor', 'Mentor', 'reference', 95, 'mr_tags', 'restrict');
UPDATE entities SET label_parent = 'mentor' WHERE table_name = 'mr_people';
DELETE FROM fields WHERE table_name = 'mr_people' AND field_name = 'mentor';
SELECT is(
    (SELECT (e ->> 'code') || ' ' || ((e ->> 'hint')::jsonb ->> 'problem')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('mr_people', 'mentor', 'Mentor', 'multi-reference', 95, 'mr_friendships:friend_id')$$) AS e),
    '91104 the label_parent of the entity names it, and it is no reference',
    'nor is one created under the name a label_parent kept after its field was deleted');
UPDATE entities SET label_parent = '' WHERE table_name = 'mr_people';

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, managed)
VALUES ('mr_loose', 'Loose', 'Looses', 1, 'public:read', 'admin', FALSE);
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('mr_loose', 'note', 'Note', 'text', 10),
       ('mr_people', 'note', 'Note', 'text', 70);
SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$UPDATE fields SET format = 'multi-reference' WHERE table_name = 'mr_loose' AND field_name = 'note'$$,
        $$UPDATE fields SET format = 'multi-reference', reference_table = 'mr_friendships:friend_id'
           WHERE table_name = 'mr_people' AND field_name = 'note'$$,
        $$UPDATE fields SET format = 'text', reference_table = '' WHERE table_name = 'mr_people' AND field_name = 'friends'$$]),
    '91104, 90223, 90223',
    'the format is set when the field is created (91104), refused first by 90223 where the column type would change');

SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('mr_people', 'reset', 'Reset', 'text', 80)$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('mr_people', 'reset_set', 'Reset', 'text', 80)$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('mr_people', 'reset_get', 'Reset', 'text', 80)$$,
        $$UPDATE fields SET field_name = 'note_set' WHERE table_name = 'mr_people' AND field_name = 'note'$$,
        $$UPDATE fields SET field_name = 'note_get' WHERE table_name = 'mr_people' AND field_name = 'note'$$,
        $$UPDATE fields SET field_name = 'friend_set' WHERE table_name = 'mr_people' AND field_name = 'friends'$$]),
    'none, 91105, 91105, 91105, 91105, 91105',
    'a field name ending in _get or _set is refused on insert and on rename (91105)');

SELECT is(
    (SELECT (e ->> 'message') || ' ' || (e ->> 'hint')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order)
                          VALUES ('mr_people', 'x_get', 'X', 'text', 80)$$) AS e),
    'Field name ${field_name} is reserved: a name ending in "_get" or "_set" is the read or write column of a multi-reference '
    || jsonb_build_object(
           'hint', 'Name the field ${base}: a multi-reference ${base} is read as ${base}_get and written as ${base}_set.',
           'field_name', 'x_get', 'table', 'mr_people', 'base', 'x')::text,
    '91105 names the field, its entity and the name to use instead');

-- A filter's function is named <field>, a multi-reference's <field>_get, and
-- no field name ends in _get: the two never share a function. The read
-- function's name is checked like a filter's, and multi-references of one
-- name are overloads.
SELECT pg_temp.mr_junction('mr_people_tags', 'person_id', 'mr_people', 'tag_id', 'mr_tags');
SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, filter)
          VALUES ('mr_people', 'is_tagged', 'Tagged', 'filter', 90, '{"filter": true}')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, filter)
          VALUES ('mr_people', 'is_tagged_get', 'Tagged', 'filter', 90, '{"filter": true}')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_tags', 'is_tagged', 'Tagged', 'multi-reference', 90, 'mr_people_tags:person_id')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_people', 'lo', 'Lo', 'multi-reference', 90, 'mr_people_tags')$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
          VALUES ('mr_people', 'tags', 'Tags', 'multi-reference', 90, 'mr_people_tags')$$]),
    'none, 91105, none, 91104, none',
    'a filter and a multi-reference of one name keep apart, a read function cannot take a function''s name (lo_get), multi-references of one name are overloads');
SELECT is(
    (SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.proname)
       FROM pg_catalog.pg_proc p
      WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('is_tagged', 'is_tagged_get')),
    'is_tagged(mr_people), is_tagged_get(mr_tags)',
    'the filter is_tagged and the multi-reference is_tagged generate is_tagged and is_tagged_get');

RESET ROLE;
ALTER TABLE public.mr_people ADD COLUMN extra_set TEXT;
CREATE FUNCTION public.probe_get() RETURNS INT LANGUAGE sql AS 'SELECT 1';
SELECT authenticate_as('user3');
SELECT is(
    (SELECT (e ->> 'code') || ' ' || ((e ->> 'hint')::jsonb ->> 'problem')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('mr_people', 'probe', 'Probe', 'multi-reference', 90, 'mr_people_tags')$$) AS e),
    '91104 the name probe_get is taken by a function, or reserved for one the data dictionary generates',
    'nor the name of a function in public that is no multi-reference''s read');
SELECT is(
    (SELECT (e ->> 'code') || ' ' || ((e ->> 'hint')::jsonb ->> 'problem')
       FROM catch_error($$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
                          VALUES ('mr_people', 'extra', 'Extra', 'multi-reference', 90, 'mr_people_tags')$$) AS e),
    '91104 the column extra_set, which would be its write column, exists already',
    'and its write column must be free');

-- =====================================================
-- PART 11: ensure_entities
-- =====================================================
RESET ROLE;
SET LOCAL search_path TO public, pgtap;

-- The multi-reference comes first, its junction last, its value without a field.
CREATE TEMP TABLE mr_doc ON COMMIT DROP AS SELECT '{
    "version": 1,
    "entities": [
        {"entity": {"table_name": "mr_ee_owners", "module_name": "_core", "singular_label": "MR Owner", "plural_label": "MR Owners",
                    "view_permission": "public:read", "edit_permission": "admin",
                    "fields": [
                        {"field_name": "tags", "title": "Tags", "format": "multi-reference", "field_order": 10,
                         "reference_table": "mr_ee_pairs"}
                    ]}},
        {"entity": {"table_name": "mr_ee_tags", "module_name": "_core", "singular_label": "MR Tag", "plural_label": "MR Tags",
                    "view_permission": "public:read", "edit_permission": "admin", "fields": []}},
        {"entity": {"table_name": "mr_ee_pairs", "module_name": "_core", "singular_label": "MR Link", "plural_label": "MR Links",
                    "view_permission": "public:read", "edit_permission": "admin", "entity_type": "junction",
                    "fields": [
                        {"field_name": "label", "input_type": "default"},
                        {"field_name": "owner_id", "title": "Owner", "format": "parent", "field_order": 10,
                         "reference_table": "mr_ee_owners", "reference_delete_mode": "cascade"},
                        {"field_name": "tag_id", "title": "Tag", "format": "parent", "field_order": 20,
                         "reference_table": "mr_ee_tags", "reference_delete_mode": "cascade"}
                    ]}}
    ]}'::jsonb AS doc;

SELECT lives_ok($$SELECT common.ensure_entities(doc) FROM mr_doc$$,
    'ensure_entities: a multi-reference whose junction comes later in the document applies');
SELECT is(
    (SELECT reference_table || ' ' || (to_regprocedure('public.tags_get(public.mr_ee_owners)') IS NOT NULL)::text
       FROM fields WHERE table_name = 'mr_ee_owners' AND field_name = 'tags'),
    'mr_ee_pairs:tag_id true',
    'and its value is stored with the field it resolves to, its function generated');
SELECT is((SELECT common.ensure_entities(doc) -> 'fields' FROM mr_doc), '{"created": [], "updated": []}'::jsonb,
    'and applied again, the value without a field matches the stored one: no change');

-- An export carries the write columns of entities, roles and permissions as
-- they are stored, NULL. A document may hold them with any value; they are
-- accepted and dropped, since a document grants through entity_attachables,
-- role_permissions and permission_hierarchy.
SELECT is(
    (SELECT jsonb_build_object('entities', r -> 'entities', 'roles', r -> 'roles', 'permissions', r -> 'permissions')
       FROM common.ensure_entities('{"version": 1, "module": {"module_name": "_core"},
                "permissions": [{"permission_name": "user:manage", "included_permissions_set": null}],
                "roles": [{"slug": "user", "permission_names_set": null}],
                "entities": [{"entity": {"table_name": "mr_ee_tags", "attachables_set": null, "fields": []}}]}'::jsonb) AS r),
    '{"entities": {"created": [], "updated": []}, "roles": {"created": [], "updated": []}, "permissions": {"created": [], "updated": []}}'::jsonb,
    'ensure_entities: an entity, a role and a permission exported with their write columns apply again with no change');
SELECT is(
    (SELECT jsonb_build_object('entities', r -> 'entities', 'roles', r -> 'roles', 'permissions', r -> 'permissions')
       FROM common.ensure_entities('{"version": 1, "module": {"module_name": "_core"},
                "permissions": [{"permission_name": "user:manage", "included_permissions_set": ["public:read"]}],
                "roles": [{"slug": "user", "permission_names_set": ["admin"]}],
                "entities": [{"entity": {"table_name": "mr_ee_tags", "attachables_set": ["comments"], "fields": []}}]}'::jsonb) AS r),
    '{"entities": {"created": [], "updated": []}, "roles": {"created": [], "updated": []}, "permissions": {"created": [], "updated": []}}'::jsonb,
    'and with a value there, too');
SELECT is(
    (SELECT count(*)::int FROM entity_attachables WHERE target = 'mr_ee_tags')
    + (SELECT count(*)::int FROM role_permissions rp JOIN roles ro ON ro.id = rp.role_id
        WHERE ro.slug = 'user' AND rp.permission_name = 'admin')
    || ' ' || (SELECT string_agg(included_permission_name, ',' ORDER BY included_permission_name)
                FROM permission_hierarchy WHERE including_permission_name = 'user:manage'),
    '0 user:read',
    'which grants nothing: no attachable switched on, no permission granted, and user:manage still includes user:read alone');

SELECT authenticate_as('user3');

-- =====================================================
-- PART 12: entities.attachables
-- =====================================================
SELECT is(
    (SELECT reference_table || ' ' || ctype FROM fields WHERE table_name = 'entities' AND field_name = 'attachables'),
    'entity_attachables:attachable core',
    'entities.attachables reads through entity_attachables, its field named: both fields point at entities');

SELECT is(
    (SELECT attachables_get(e)::text || ' ' || pg_typeof(attachables_get(e))::text FROM entities e WHERE e.table_name = 'orders'),
    '{comments,files,tasks} text[]',
    'it reads the attachable entities switched on for an entity as a TEXT[]');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, attachables_set)
VALUES ('mr_cases', 'Case', 'Cases', 1, 'public:read', 'admin', ARRAY['comments']);
SELECT is(
    (SELECT attachables_get(e)::text || ' ' || (to_regclass('public.mr_cases') IS NOT NULL)::text
       FROM entities e WHERE e.table_name = 'mr_cases'),
    '{comments} true',
    'an INSERT of a new entity with attachables_set switches attachables on for it, its table already created');

-- A write of attachables_set is an edit of the entity, as any other, so its
-- module's version moves. updated_at cannot show it inside one transaction,
-- where it is CURRENT_TIMESTAMP before and after.
RESET ROLE;
SELECT set_config('mr.module_version',
                  (SELECT m.version::text FROM public.modules m JOIN public.entities e ON e.module_id = m.id
                    WHERE e.table_name = 'mr_cases'), true);
SELECT authenticate_as('user3');
UPDATE entities SET attachables_set = ARRAY['tasks', 'files'] WHERE table_name = 'mr_cases';
SELECT is(
    (SELECT attachables_get(e)::text FROM entities e WHERE e.table_name = 'mr_cases')
    || ' ' || (SELECT string_agg(attachable, ',' ORDER BY attachable) FROM entity_attachables WHERE target = 'mr_cases'),
    '{files,tasks} files,tasks',
    'writing attachables_set switches attachables on and off');
SELECT is(
    (SELECT (m.version > current_setting('mr.module_version')::bigint)::text
       FROM entities e JOIN modules m ON m.id = e.module_id WHERE e.table_name = 'mr_cases'),
    'true',
    'and moves its module''s version, as any edit of the entity');

INSERT INTO mr_cases (label) VALUES ('case 1');
INSERT INTO tasks (title, attached_to) SELECT 'mr task', 'mr_cases:' || id FROM mr_cases WHERE label = 'case 1';
SELECT is(
    pg_temp.mr_codes(ARRAY[$$UPDATE entities SET attachables_set = ARRAY['files'] WHERE table_name = 'mr_cases'$$]),
    '91015',
    'a removal entity_attachables refuses, while records are attached there, is refused');

-- An entity created attachable gets its link entity from an AFTER trigger of
-- entities: an INSERT into entities nested in the one that writes the values,
-- whose own statement ends before the outer row's values are applied. Named by
-- the trigger depth, the setting keeps the outer value from the nested
-- statement's check, which would take it for a leftover (91107).
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      attachable, attach_permission, attach_on_target_delete, attachables_set)
VALUES ('mr_notes', 'Note', 'Notes', 1, 'public:read', 'admin', TRUE, 'view', 'cascade', ARRAY['comments']);
SELECT is(
    (SELECT attachables_get(e)::text || ' ' || (to_regclass('public.mr_notes_links') IS NOT NULL)::text
       FROM entities e WHERE e.table_name = 'mr_notes'),
    '{comments} true',
    'an entity created attachable with attachables_set gets its link entity, written in a nested statement, and its values');

SELECT is(
    (SELECT jsonb_build_object('reference_table_name', p -> 'attachables_get' ->> 'reference_table_name',
                               'items', p -> 'attachables_get' -> 'items',
                               'junction', p -> 'attachables_get' -> 'junction')
       FROM (SELECT get_schema('entities')::jsonb -> 'properties' AS p) s),
    jsonb_build_object('reference_table_name', 'entities:is_attachable', 'items', jsonb_build_object('type', 'string'),
                       'junction', jsonb_build_object('table', 'entity_attachables', 'field', 'attachable', 'back_field', 'target')),
    'get_schema(''entities'') offers the attachable entities as the pick list of attachables');

SELECT ok(
    get_schema('entities')::text NOT LIKE '%attachables\_set%'
    AND NOT (get_schema('fields')::jsonb -> 'table') ? 'attachables_set'
    AND NOT (get_schema('entities')::text || get_schema('roles')::text LIKE '%\_set"%'),
    'and no schema carries attachables_set, the table key of an entity included');

-- =====================================================
-- PART 13: roles.permission_names
-- =====================================================
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'roles' AND field_name = 'permission_names'),
    'role_permissions:permission_name',
    'roles.permission_names, given as role_permissions, is stored with the field that points away from roles');

INSERT INTO permissions (permission_name, description, module_id) VALUES ('mrtest:read', '', 1), ('mrtest:write', '', 1);
INSERT INTO roles (role_name, permission_names_set) VALUES ('MR Role', ARRAY['mrtest:read', 'mrtest:write']);
SELECT is(
    (SELECT permission_names_get(r)::text || ' ' || pg_typeof(permission_names_get(r))::text || ' ' || pg_typeof(r.id)::text
            || ' ' || format_type(a.atttypid, a.atttypmod)
       FROM roles r, pg_attribute a
      WHERE r.slug = 'mr_role' AND a.attrelid = 'public.roles'::regclass AND a.attname = 'permission_names_set'),
    '{mrtest:read,mrtest:write} text[] bigint text[]',
    'a role of a BIGINT key reads its permissions as a TEXT[], written through permission_names_set, a TEXT[]');

SELECT is(
    (SELECT string_agg(rp.permission_name || ' ' || (rp.granted_by = (SELECT id FROM users WHERE external_id = 'user3'))::text,
                       ', ' ORDER BY rp.permission_name)
       FROM role_permissions rp JOIN roles r ON r.id = rp.role_id WHERE r.slug = 'mr_role'),
    'mrtest:read true, mrtest:write true',
    'writing permission_names_set grants, and role_permissions records the caller in granted_by');

UPDATE roles SET permission_names_set = ARRAY['mrtest:write'] WHERE slug = 'mr_role';
SELECT is((SELECT permission_names_get(r)::text FROM roles r WHERE r.slug = 'mr_role'), '{mrtest:write}',
    'and revokes');

-- roles is admin's to write: row-level security leaves a non-admin no row to
-- update, so its write of permission_names_set reaches no write trigger.
SELECT authenticate_as('user2');
WITH u AS (UPDATE roles SET permission_names_set = ARRAY['admin'] WHERE slug = 'mr_role' RETURNING 1)
SELECT is((SELECT count(*)::int FROM u), 0,
    'a non-admin''s write of permission_names_set updates no role');
SELECT is(
    (SELECT permission_names_get(r)::text FROM roles r WHERE r.slug = 'mr_role'),
    '{}',
    'a reader without admin reads no permission of any role: role_permissions is admin''s');
SELECT authenticate_as('user3');
SELECT is(
    (SELECT permission_names_get(r)::text || ' ' || (SELECT count(*) FROM role_permissions rp WHERE rp.role_id = r.id)
       FROM roles r WHERE r.slug = 'mr_role'),
    '{mrtest:write} 1',
    'and the junction is as it was');

UPDATE permissions SET permission_name = 'mrtest:edit' WHERE permission_name = 'mrtest:write';
SELECT is((SELECT permission_names_get(r)::text FROM roles r WHERE r.slug = 'mr_role'), '{mrtest:edit}',
    'a renamed permission shows its new name on the next read');
DELETE FROM permissions WHERE permission_name = 'mrtest:edit';
SELECT is((SELECT permission_names_get(r)::text FROM roles r WHERE r.slug = 'mr_role'), '{}',
    'and a deleted one is gone from the values');

SELECT is(
    (SELECT (p -> 'permission_names_get' -> 'items' ->> 'type') || ' ' || (p -> 'permission_names_get' ->> 'reference_table_name')
       FROM (SELECT get_schema('roles')::jsonb -> 'properties' AS p) s),
    'string permissions',
    'get_schema(''roles'') types the items as strings, the type of a permission''s key, and offers the permissions as the pick list');

UPDATE roles SET permission_names_set = ARRAY['mrtest:read'] WHERE slug = 'mr_role';
SELECT is(
    (SELECT (l.record -> 'permission_names_set')::text || ' ' || (get_record_by_id('roles', r.id::text) -> 'permission_names_set')::text
            || ' ' || (r.search_vector @@ to_tsquery('simple', 'mrtest'))::text
       FROM roles r, audit_record_logs l
      WHERE r.slug = 'mr_role' AND l.table_name = 'roles' AND l.record ->> 'id' = r.id::text
      ORDER BY l.id DESC LIMIT 1),
    'null null false',
    'the audit log, the record reader and search see the write column NULL, as it is stored');

-- =====================================================
-- PART 14: renames, changes of the junction, deletes
-- =====================================================
UPDATE fields SET field_name = 'tag_list' WHERE table_name = 'mr_owners' AND field_name = 'tags';
SELECT is(
    concat_ws(' ', (to_regprocedure('public.tags_get(public.mr_owners)') IS NULL)::text,
                   (to_regprocedure('public.tag_list_get(public.mr_owners)') IS NOT NULL)::text,
                   (SELECT count(*) FROM pg_attribute WHERE attrelid = 'public.mr_owners'::regclass AND attname = 'tags_set' AND NOT attisdropped),
                   (SELECT count(*) FROM pg_attribute WHERE attrelid = 'public.mr_owners'::regclass AND attname = 'tag_list_set' AND NOT attisdropped)),
    'true true 0 1',
    'renaming the field renames its function and its write column');
UPDATE mr_owners SET tag_list_set = ARRAY[pg_temp.tag('t3')] WHERE label = 'o1';
SELECT is((SELECT pg_temp.tags(tag_list_get(o)) FROM mr_owners o WHERE o.label = 'o1'), '{t3}',
    'and the field is written and read under its new name');

UPDATE entities SET table_name = 'mr_holders' WHERE table_name = 'mr_owners';
UPDATE mr_holders SET tag_list_set = (SELECT array_agg(id) FROM mr_tags WHERE label IN ('t3', 't4')) WHERE label = 'o1';
SELECT is(
    concat_ws(' ', (SELECT string_agg(t.label, ',' ORDER BY t.label) FROM mr_holders o, mr_tags t
                     WHERE o.label = 'o1' AND t.id = ANY (tag_list_get(o))),
                   (to_regprocedure('common.multi_reference_write_mr_holders()') IS NOT NULL)::text,
                   (to_regprocedure('common.multi_reference_write_mr_owners()') IS NULL)::text),
    't3,t4 true true',
    'renaming the owning entity keeps the field working, its write function renamed');

UPDATE entities SET table_name = 'mr_holder_tags' WHERE table_name = 'mr_owner_tags';
UPDATE fields SET field_name = 'tag_ref' WHERE table_name = 'mr_holder_tags' AND field_name = 'tag_id';
UPDATE fields SET field_name = 'holder_id' WHERE table_name = 'mr_holder_tags' AND field_name = 'owner_id';
SELECT is(
    (SELECT string_agg(table_name || '.' || field_name || '=' || reference_table, ', ' ORDER BY table_name)
       FROM fields WHERE format = 'multi-reference' AND common.dd_reference_target(reference_table) = 'mr_holder_tags'),
    'mr_holders.tag_list=mr_holder_tags:tag_ref, mr_tags.owners=mr_holder_tags:holder_id',
    'renaming the junction and its fields rewrites the value of the multi-references on both sides');
UPDATE mr_holders SET tag_list_set = (SELECT array_agg(id) FROM mr_tags WHERE label = 't4') WHERE label = 'o1';
SELECT is(
    (SELECT string_agg(t.label || ' ' || (SELECT string_agg(o.label, ',') FROM mr_holders o WHERE o.id = ANY (owners_get(t))), ', ' ORDER BY t.label)
       FROM mr_tags t WHERE t.label IN ('t3', 't4')),
    't4 o1',
    'and both still read and write through it');

SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$UPDATE fields SET reference_table = 'mr_friendships:person_id' WHERE table_name = 'mr_people' AND field_name = 'friends'$$,
        $$INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, reference_delete_mode)
          VALUES ('mr_types_tags', 'type2_id', 'Type 2', 'parent', 30, 'mr_types', 'cascade')$$,
        $$DELETE FROM fields WHERE table_name = 'mr_types_tags' AND field_name = 'tag_id'$$,
        $$UPDATE fields SET format = 'reference' WHERE table_name = 'mr_types_tags' AND field_name = 'tag_id'$$,
        $$UPDATE entities SET entity_type = 'catalog' WHERE table_name = 'mr_types_tags'$$,
        $$UPDATE entities SET managed = FALSE WHERE table_name = 'mr_types_tags'$$]),
    '90289, 91103, 91103, 91103, 91103, 91103',
    'the value is write-once (90289), and a change of the junction that breaks it is refused: a parent field pointing back, a field deleted or turned into a reference, entity_type, managed (91103)');

SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$DELETE FROM entities WHERE table_name = 'mr_types_tags'$$,
        $$DELETE FROM entities WHERE table_name = 'mr_uuids'$$,
        $$DELETE FROM entities WHERE table_name = 'mr_types'$$]),
    '90260, 90260, 90260',
    'the junction, the target and the owning entity cannot be deleted while the multi-reference reads through them (90260)');

DELETE FROM fields WHERE table_name = 'mr_types' AND field_name = 'nums';
SELECT is(
    concat_ws(' ', (to_regprocedure('public.nums_get(public.mr_types)') IS NULL)::text,
                   (SELECT count(*) FROM pg_attribute WHERE attrelid = 'public.mr_types'::regclass AND attname = 'nums_set' AND NOT attisdropped),
                   (SELECT string_agg(DISTINCT a.attname, ',' ORDER BY a.attname)
                      FROM pg_trigger t, unnest(t.tgattr::int2[]) x, pg_attribute a
                     WHERE t.tgrelid = 'public.mr_types'::regclass AND t.tgname LIKE 'zzzz\_multi\_reference%'
                       AND a.attrelid = t.tgrelid AND a.attnum = x)),
    'true 0 codes_set,tags_set,tids_set,uuids_set',
    'deleting the field drops its function and its write column, and the triggers name the remaining write columns');

DELETE FROM fields WHERE table_name = 'mr_docs' AND format = 'multi-reference';
SELECT is(
    concat_ws(' ', (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.mr_docs'::regclass AND tgname LIKE 'zzzz\_multi\_reference%'),
                   (to_regprocedure('common.multi_reference_write_mr_docs()') IS NULL)::text,
                   (SELECT count(*) FROM pg_index i WHERE i.indrelid = 'public.mr_doc_marks'::regclass AND i.indisunique AND i.indnkeyatts = 2)),
    '0 true 1',
    'with its last multi-reference an entity loses the triggers and the write function; the pair index stays');

-- A module delete takes the owning entity, its junction and its target along,
-- and the write function with the owner's table.
INSERT INTO modules (module_name, module_slug, description, view_permission) VALUES ('MR Module', 'mrmod', '', 'user:read');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
SELECT 'mr_m_owners', 'M Owner', 'M Owners', id, 'public:read', 'admin' FROM modules WHERE module_slug = 'mrmod'
UNION ALL
SELECT 'mr_m_tags', 'M Tag', 'M Tags', id, 'public:read', 'admin' FROM modules WHERE module_slug = 'mrmod';
SELECT pg_temp.mr_junction('mr_m_pairs', 'owner_id', 'mr_m_owners', 'tag_id', 'mr_m_tags');
UPDATE entities SET module_id = (SELECT id FROM modules WHERE module_slug = 'mrmod') WHERE table_name = 'mr_m_pairs';
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table)
VALUES ('mr_m_owners', 'tags', 'Tags', 'multi-reference', 50, 'mr_m_pairs');
SELECT ok(
    (SELECT c::jsonb -> 'properties' -> 'tags_get' ->> 'format' FROM get_module_cubes('mrmod') c
      WHERE c::jsonb -> 'table' ->> 'table_name' = 'mr_m_owners') = 'multi-reference'
    AND NOT EXISTS (SELECT 1 FROM get_module_cubes('mrmod') c WHERE c::text LIKE '%\_set"%'),
    'get_module_cubes describes the multi-reference of the module''s entity, and no cube carries a write column');
SELECT lives_ok($$DELETE FROM modules WHERE module_slug = 'mrmod'$$,
    'a module that holds a multi-reference, its junction and its target is deleted');
SELECT ok(
    to_regclass('public.mr_m_owners') IS NULL AND to_regclass('public.mr_m_pairs') IS NULL
    AND to_regprocedure('common.multi_reference_write_mr_m_owners()') IS NULL,
    'and the write function goes with the owning entity''s table');

-- =====================================================
-- PART 15: users.roles
-- =====================================================
SELECT authenticate_as('user3');
SELECT is(
    (SELECT reference_table || ' ' || (SELECT string_agg(field_name, ',' ORDER BY field_order)
                                         FROM fields WHERE table_name = 'users' AND field_order BETWEEN 25 AND 30)
       FROM fields WHERE table_name = 'users' AND field_name = 'roles'),
    'user_roles:role_id display_name,roles,is_disabled',
    'users.roles, given as user_roles, is stored with the field that points away from users, and comes before is_disabled');

INSERT INTO roles (role_name) VALUES ('MR Staff');
INSERT INTO roles (role_name, permission_names_set) VALUES ('MR Managers', ARRAY['user:manage']);
INSERT INTO users (external_id, email, display_name, roles_set)
VALUES ('mr_staff', 'mr_staff@test.com', 'MR Staff', ARRAY[1, (SELECT id FROM roles WHERE slug = 'mr_staff')]);
SELECT is(
    (SELECT (roles_get(u) = ARRAY[1, r.id])::text || ' ' || pg_typeof(roles_get(u))::text || ' ' || format_type(a.atttypid, a.atttypmod)
            || ' ' || (SELECT (ur.assigned_by = 1003)::text FROM user_roles ur WHERE ur.user_id = u.id AND ur.role_id = r.id)
       FROM users u, roles r, pg_attribute a
      WHERE u.external_id = 'mr_staff' AND r.slug = 'mr_staff'
        AND a.attrelid = 'public.users'::regclass AND a.attname = 'roles_set'),
    'true bigint[] bigint[] true',
    'a user created with roles_set holds the User role and the role given, read as a BIGINT[] of role ids, and user_roles records the caller in assigned_by');

SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$UPDATE users SET roles_set = ARRAY[(SELECT id FROM roles WHERE slug = 'mr_staff')] WHERE external_id = 'mr_staff'$$,
        $$INSERT INTO users (external_id, email, display_name, roles_set)
          VALUES ('mr_staff2', 'mr_staff2@test.com', 'MR Staff 2', ARRAY[(SELECT id FROM roles WHERE slug = 'mr_staff')])$$]),
    '42501, 42501',
    'an array without the User role is refused: user_roles keeps role 1, which a new user is given before the array applies');

SELECT is(
    catch_error($$UPDATE users u SET roles_set = array_remove(roles_get(u), 2::bigint) WHERE external_id = 'user3'$$) ->> 'message',
    'This would leave the system without an enabled Administrator',
    'and the last enabled Administrator keeps role 2');

-- user1 gets user:manage, so it may write users but not user_roles.
UPDATE users u SET roles_set = roles_get(u) || (SELECT id FROM roles WHERE slug = 'mr_managers') WHERE u.external_id = 'user1';
SELECT authenticate_as('user1');
SELECT is(
    (SELECT roles_get(u)::text FROM users u WHERE u.external_id = 'mr_staff') || ' '
    || pg_temp.mr_codes(ARRAY[
        $$UPDATE users SET roles_set = ARRAY[1, (SELECT id FROM roles WHERE slug = 'mr_managers')] WHERE external_id = 'mr_staff'$$]),
    '{} 42501',
    'a holder of user:manage without admin reads no role of any user, and is refused when roles_set would assign one: user_roles is admin''s');
SELECT authenticate_as('user3');

SELECT is(
    (SELECT (p -> 'roles_get' -> 'items' ->> 'type') || ' ' || (p -> 'roles_get' ->> 'reference_table_name')
       FROM (SELECT get_schema('users')::jsonb -> 'properties' AS p) s),
    'integer roles',
    'get_schema(''users'') types the items as integers, the type of a role''s key, and offers the roles as the pick list');

-- =====================================================
-- PART 16: permissions.included_permissions
-- =====================================================
SELECT is(
    (SELECT reference_table FROM fields WHERE table_name = 'permissions' AND field_name = 'included_permissions'),
    'permission_hierarchy:included_permission_name',
    'permissions.included_permissions names the field of permission_hierarchy that holds the values: both of its fields point at permissions');

INSERT INTO permissions (permission_name, description, module_id) VALUES ('mrp:read', '', 1), ('mrp:write', '', 1);
INSERT INTO permissions (permission_name, description, module_id, included_permissions_set)
VALUES ('mrp:manage', '', 1, ARRAY['mrp:read', 'mrp:write']);
SELECT is(
    (SELECT included_permissions_get(p)::text || ' ' || pg_typeof(included_permissions_get(p))::text || ' '
            || (SELECT string_agg(DISTINCT ph.origin, ',') FROM permission_hierarchy ph
                 WHERE ph.including_permission_name = p.permission_name)
       FROM permissions p WHERE p.permission_name = 'mrp:manage'),
    '{mrp:read,mrp:write} text[] user',
    'a permission created with included_permissions_set includes them, read as a TEXT[] of names, and the pairs take origin user');

SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$UPDATE permissions SET included_permissions_set = ARRAY['mrp:manage'] WHERE permission_name = 'mrp:read'$$,
        $$UPDATE permissions SET included_permissions_set = ARRAY['mrp:read'] WHERE permission_name = 'mrp:read'$$]),
    '90210, 23514',
    'the junction''s checks apply: a cycle is refused (90210), and so is a permission that includes itself');

UPDATE permissions SET included_permissions_set = ARRAY['mrp:read'] WHERE permission_name = 'mrp:manage';
SELECT is((SELECT included_permissions_get(p)::text FROM permissions p WHERE p.permission_name = 'mrp:manage'), '{mrp:read}',
    'a write removes a pair it leaves out that an administrator added');

-- A system pair is kept from the write (keep_system_permission_hierarchy,
-- 0100_rbac_rls.sql): user:manage includes user:read, seeded with origin system.
SELECT is(
    (SELECT (e ->> 'code') || ' ' || ((e ->> 'hint')::jsonb ->> 'values')
       FROM catch_error($$UPDATE permissions SET included_permissions_set = '{}' WHERE permission_name = 'user:manage'$$) AS e)
    || ' ' || (SELECT origin FROM permission_hierarchy WHERE id = 'user:manage.user:read'),
    '91106 user:read system',
    'but not a system pair: the write is refused with 91106 naming it, and the pair stays');

SELECT set_config('app.multi_reference_delete', 'permission_hierarchy', true);
DELETE FROM permission_hierarchy WHERE id = 'user:manage.user:read';
SELECT set_config('mr.kept', (SELECT count(*) FROM permission_hierarchy WHERE id = 'user:manage.user:read')::text, true);
SELECT set_config('app.multi_reference_delete', '', true);
DELETE FROM permission_hierarchy WHERE id = 'user:manage.user:read';
SELECT is(
    current_setting('mr.kept') || ' ' || (SELECT count(*) FROM permission_hierarchy WHERE id = 'user:manage.user:read'),
    '1 0',
    'a direct delete removes a system pair; a session that names the junction in app.multi_reference_delete itself only keeps its own delete from doing so');

UPDATE permissions SET included_permissions_set = ARRAY['user:read'] WHERE permission_name = 'user:manage';
SELECT is((SELECT origin FROM permission_hierarchy WHERE id = 'user:manage.user:read'), 'user',
    'a pair the write adds back is a user pair');

INSERT INTO permission_hierarchy (including_permission_name, included_permission_name, origin)
VALUES ('mrp:manage', 'mrp:write', 'system');
DELETE FROM permissions WHERE permission_name = 'mrp:write';
SELECT is((SELECT count(*)::int FROM permission_hierarchy WHERE id = 'mrp:manage.mrp:write'), 0,
    'deleting a permission still takes its system pairs along');

SELECT is(
    (SELECT (p -> 'included_permissions_get' -> 'items' ->> 'type') || ' ' || (p -> 'included_permissions_get' ->> 'reference_table_name')
       FROM (SELECT get_schema('permissions')::jsonb -> 'properties' AS p) s),
    'string permissions',
    'get_schema(''permissions'') types the items as strings, the type of a permission''s key, and offers the permissions as the pick list');

-- =====================================================
-- PART 17: a value stored in the hand-off before the statement
-- =====================================================
-- The array goes from the BEFORE to the AFTER trigger in a setting the session
-- can write too. A statement that starts with values already there is refused
-- (91109): the AFTER trigger would write them to the junction with the rights
-- of whatever statement writes the record.
SELECT set_config('app.multi_reference_' || 'public.mr_holders'::regclass::oid || '_tag_list_1',
                  jsonb_build_object((SELECT id FROM mr_holders WHERE label = 'o1')::text,
                                     jsonb_build_array(pg_temp.tag('t1')))::text,
                  true);
SELECT is(
    pg_temp.mr_codes(ARRAY[
        $$UPDATE mr_holders SET tag_list_set = ARRAY[pg_temp.tag('t2')] WHERE label = 'o1'$$,
        $$INSERT INTO mr_holders (label) VALUES ('p1')$$,
        $$UPDATE mr_holders SET label = 'o1' WHERE label = 'o1'$$]),
    '91109, 91109, none',
    'a value stored before the statement refuses every INSERT and every UPDATE of the write column, whether it writes values or not; an UPDATE that leaves the column out never reads it');
SELECT is((SELECT pg_temp.tags(tag_list_get(o)) FROM mr_holders o WHERE o.label = 'o1'), '{t4}',
    'and the stored value never reaches the junction');

SELECT set_config('app.multi_reference_' || 'public.mr_holders'::regclass::oid || '_tag_list_1', '', true);
UPDATE mr_holders SET tag_list_set = ARRAY[pg_temp.tag('t2')] WHERE label = 'o1';
SELECT is((SELECT pg_temp.tags(tag_list_get(o)) FROM mr_holders o WHERE o.label = 'o1'), '{t2}',
    'with the setting empty the same write goes through');

-- The first login of a new principal: get_userinfo, SECURITY DEFINER, inserts
-- the users row with the owner's rights. A value stored for the key that row
-- takes would otherwise assign roles 1 and 2, Administrator, with those
-- rights. The guard refuses the INSERT before its row is formed, so the
-- refused login takes no key from the sequence, and the next one takes the
-- key the value was stored for: the last assertion shows it was the right one.
RESET ROLE;
SELECT set_config('mr.next_user_id', (nextval(pg_get_serial_sequence('public.users', 'id')) + 1)::text, true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'mr_newcomer', true);
SELECT set_config('request.jwt.claim.email', 'mr_newcomer@test.com', true);
SELECT set_config('request.jwt.claim.name', 'MR Newcomer', true);
SELECT set_config('request.jwt.claim.given_name', '', true);
SELECT set_config('request.jwt.claim.family_name', '', true);
SELECT set_config('app.current_user_id', NULL, false);
SELECT set_config('app.current_external_id', NULL, false);
SELECT set_config('app.user_permissions', NULL, false);
SELECT set_config('app.context_initialized', NULL, false);
SELECT set_config('app.oauth_scopes', NULL, false);
SET ROLE semantius_user;
SELECT set_config('search_path', 'pgtap, public', true);
SELECT set_config('app.multi_reference_' || 'public.users'::regclass::oid || '_roles_1',
                  jsonb_build_object(current_setting('mr.next_user_id'), jsonb_build_array(1, 2))::text,
                  true);
SELECT is(catch_error($$SELECT get_userinfo()$$) ->> 'code', '91109',
    'a value stored for the key of a first login refuses get_userinfo instead of assigning the roles it names');

SELECT set_config('app.multi_reference_' || 'public.users'::regclass::oid || '_roles_1', '', true);
SELECT is(
    (SELECT string_agg(r ->> 'role_id', ',') FROM jsonb_array_elements(get_userinfo() -> 'roles') r),
    '1',
    'with the setting empty the first login goes through, and the newcomer holds only the User role');
RESET ROLE;
SELECT is(
    (SELECT id::text FROM users WHERE external_id = 'mr_newcomer'),
    current_setting('mr.next_user_id'),
    'under the key the value was stored for, so the refused login would have applied it');

SELECT * FROM finish();
ROLLBACK;
