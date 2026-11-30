-- The attach step and the policies of attachable entities
-- (0450_attachables.sql, dd_attach_policy_terms in 0210_computed_validation.sql,
-- dd_attach_change_sql in 0160_dd_functions.sql).
--   PART 1  the attach step: the refusal that tells nothing, the canonical spelling
--   PART 2  reading: the parent decides, or mine and <entity>:view_all; the
--           view permission always; a narrower rule; get_record_by_id and
--           set_record answer the same
--   PART 3  changing and deleting: an editor of the parent, the creator,
--           <entity>:manage_all, not <entity>:view_all alone
--   PART 4  links: the change right and the attach permission, the parent
--           link, the three queries of a client
--   PART 5  the check runs once per statement; the policies follow the targets
--
-- atp_secret is seen and edited with nwind:view and nwind:manage (user2,
-- user3), atp_open and atp_other are seen by everyone and edited with admin
-- (user3). user1 holds neither nwind permission. user3, the administrator,
-- holds every permission, the generated <entity>:view_all and
-- <entity>:manage_all among them. atp_private is seen with nwind:view.
-- Fixture entities use the 'atp' prefix; everything is rolled back.
BEGIN;

SELECT plan(55);

-- A grant of one permission to one test user, as the owner.
CREATE FUNCTION pg_temp.grant_to(p_user text, p_permission text) RETURNS void LANGUAGE sql AS $$
    INSERT INTO user_permissions (user_id, permission_name)
    SELECT u.id, p_permission FROM users u WHERE u.external_id = p_user;
$$;

-- The key of a comment, by its label, past row-level security.
CREATE FUNCTION pg_temp.cid(p_label text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
    RETURN (SELECT c.id FROM public.atp_comment c WHERE c.label = p_label);
END $$;

SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('atp_secret', 'Secret', 'Secrets', 1, 'nwind:view', 'nwind:manage'),
       ('atp_open', 'Open', 'Opens', 1, 'public:read', 'admin'),
       ('atp_other', 'Other', 'Others', 1, 'public:read', 'admin'),
       ('atp_third', 'Third', 'Thirds', 1, 'public:read', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      attachable, attach_permission, attach_on_target_delete)
VALUES ('atp_comment', 'Comment', 'Comments', 1, 'public:read', 'public:read', TRUE, 'view', 'cascade'),
       ('atp_file', 'File', 'Files', 1, 'public:read', 'public:read', TRUE, 'edit', 'cascade'),
       ('atp_private', 'Private', 'Privates', 1, 'nwind:view', 'public:read', TRUE, 'view', 'cascade');
INSERT INTO entity_attachables (target, attachable)
SELECT t, a FROM unnest(ARRAY['atp_secret', 'atp_open', 'atp_other']) t, unnest(ARRAY['atp_comment', 'atp_file', 'atp_private']) a;

INSERT INTO atp_secret (label) VALUES ('S1');
INSERT INTO atp_open (label) VALUES ('O1');
INSERT INTO atp_other (label) VALUES ('X1');
INSERT INTO atp_third (label) VALUES ('T1');
-- The references, kept where every test user can read them.
DO $$
BEGIN
    PERFORM set_config('atp.s1', (SELECT 'atp_secret:' || id FROM atp_secret), true);
    PERFORM set_config('atp.o1', (SELECT 'atp_open:' || id FROM atp_open), true);
    PERFORM set_config('atp.x1', (SELECT 'atp_other:' || id FROM atp_other), true);
    PERFORM set_config('atp.t1', (SELECT 'atp_third:' || id FROM atp_third), true);
END $$;

-- The lines of a statement's plan.
CREATE FUNCTION pg_temp.plan_lines(p_sql text) RETURNS SETOF text LANGUAGE plpgsql AS $$
DECLARE
    l text;
BEGIN
    FOR l IN EXECUTE 'EXPLAIN (VERBOSE, COSTS OFF) ' || p_sql LOOP
        RETURN NEXT l;
    END LOOP;
END $$;

-- =====================================================
-- PART 1: the attach step
-- =====================================================
SELECT authenticate_as('user1');

SELECT throws_ok(
    format($$INSERT INTO atp_comment (label, attached_to) VALUES ('c', %L)$$, current_setting('atp.s1')),
    '91018', 'No record ${reference} to attach ${attachable} records to',
    'a parent the caller cannot see is refused');

SELECT throws_ok(
    $$INSERT INTO atp_comment (label, attached_to) VALUES ('c', 'atp_secret:999999999')$$,
    '91018', 'No record ${reference} to attach ${attachable} records to',
    'with the same refusal as one that does not exist, so it tells nothing');

SELECT throws_ok(
    $$INSERT INTO atp_comment (label, attached_to) VALUES ('c', 'garbage')$$,
    '91018', NULL,
    'text that is no reference is refused the same way');

SELECT throws_ok(
    $$INSERT INTO atp_comment (label, attached_to) VALUES ('c', 'users:1001')$$,
    '91019', NULL,
    'a target entity that has not switched the attachable entity on is refused');

SELECT authenticate_as('user2');
INSERT INTO atp_comment (label, attached_to)
VALUES ('c secret', 'atp_secret:0' || split_part(current_setting('atp.s1'), ':', 2));
SELECT is((SELECT attached_to FROM atp_comment WHERE label = 'c secret'), current_setting('atp.s1'),
    'the reference is stored in its canonical spelling');

-- =====================================================
-- PART 2: reading
-- =====================================================
SELECT authenticate_as('user3');
INSERT INTO atp_comment (label, attached_to) VALUES ('c open by user3', current_setting('atp.o1'));
SELECT authenticate_as('user1');
INSERT INTO atp_comment (label, attached_to) VALUES ('c open', current_setting('atp.o1'));
INSERT INTO atp_comment (label) VALUES ('n user1');
SELECT is((SELECT string_agg(label, ', ' ORDER BY label) FROM atp_comment), 'c open, c open by user3, n user1',
    'with a parent the parent decides: user1 sees the comments on the record it sees, not the one on the hidden record; without one it sees its own');

SELECT is((SELECT attached_to_label(c) FROM atp_comment c WHERE label = 'c open'), 'O1',
    'attached_to_label is the composed label of the parent');

SELECT is(attached_to_label(jsonb_populate_record(NULL::atp_comment, jsonb_build_object('attached_to', current_setting('atp.s1')))),
    NULL,
    'and a parent the caller cannot see shows no label');

SELECT authenticate_as('user2');
SELECT is((SELECT string_agg(label, ', ' ORDER BY label) FROM atp_comment), 'c open, c open by user3, c secret',
    'whoever sees the parents sees their comments, and not another user''s comment without a parent');

SELECT is(get_record_by_id('atp_comment', pg_temp.cid('n user1')), NULL,
    'get_record_by_id answers the same for another user''s record without a parent');
SELECT is(evaluate_json_logic(jsonb_build_object('set_record', jsonb_build_array('r', 'atp_comment', pg_temp.cid('n user1'),
                                                                                 '{"var": "r.label"}'::jsonb)), '{}'::jsonb),
    'null'::jsonb,
    'and so does set_record');

SELECT authenticate_as('user3');
SELECT is((SELECT count(*)::int FROM atp_comment), 4,
    'a holder of <entity>:view_all sees the records without a parent as well');

RESET ROLE;
SELECT pg_temp.grant_to('user1', 'atp_comment:view_all');
SELECT pg_temp.grant_to('user2', 'atp_comment:view_all');
SELECT authenticate_as('user2');
SELECT is(get_record_by_id('atp_comment', pg_temp.cid('n user1')) ->> 'label', 'n user1',
    'so does user2 once it holds atp_comment:view_all, and get_record_by_id with it');
SELECT authenticate_as('user1');
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'c secret')
          AND get_record_by_id('atp_comment', pg_temp.cid('c secret')) IS NULL,
    'but no permission reaches past the parent: atp_comment:view_all does not show a comment on a record the holder cannot see');

-- The view permission always applies: atp_private is seen with nwind:view.
INSERT INTO atp_private (label) VALUES ('p user1');
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_private),
    'the entity''s view permission always applies: user1 does not see even its own record of atp_private');
SELECT authenticate_as('user2');
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_private),
    'and the rule still does for a holder of the view permission');

-- A narrower rule limits records with a parent as well: internal notes.
SELECT authenticate_as('user3');
INSERT INTO atp_comment (label, attached_to) VALUES ('internal', current_setting('atp.o1'));
UPDATE entities
   SET select_rule = '{"or": [{"has_permission": "atp_comment:view_all"},
                              {"and": [{"!=": [{"var": "attached_to"}, ""]}, {"!=": [{"var": "label"}, "internal"]}]},
                              {"==": [{"var": "created_by"}, {"var": "$user_id"}]}]}'
 WHERE table_name = 'atp_comment';
RESET ROLE;
DELETE FROM user_permissions WHERE permission_name = 'atp_comment:view_all';
SELECT authenticate_as('user1');
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'internal')
          AND EXISTS (SELECT 1 FROM atp_comment WHERE label = 'c open by user3')
          AND get_record_by_id('atp_comment', pg_temp.cid('internal')) IS NULL,
    'a narrower rule also limits records with a parent, and get_record_by_id reads it');
SELECT authenticate_as('user3');
UPDATE entities SET select_rule = '{}' WHERE table_name = 'atp_comment';
SELECT is((SELECT select_rule -> 'or' -> 1 FROM entities WHERE table_name = 'atp_comment'),
    '{"!=": [{"var": "attached_to"}, ""]}'::jsonb,
    'a cleared rule is the default again');

-- =====================================================
-- PART 3: changing and deleting
-- =====================================================
SELECT authenticate_as('user1');
UPDATE atp_comment SET label = 'c open edited' WHERE label = 'c open';
SELECT ok(EXISTS (SELECT 1 FROM atp_comment WHERE label = 'c open edited'),
    'the creator changes its comment with only view on the parent');
UPDATE atp_comment SET label = 'by user1' WHERE label = 'c open by user3';
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'by user1'),
    'but not another user''s comment there');
UPDATE atp_comment SET label = 'n user1 edited' WHERE label = 'n user1';
SELECT ok(EXISTS (SELECT 1 FROM atp_comment WHERE label = 'n user1 edited'),
    'and changes its own record without a parent');

SELECT authenticate_as('user3');
INSERT INTO atp_comment (label, attached_to) VALUES ('c secret by user3', current_setting('atp.s1'));
SELECT authenticate_as('user2');
UPDATE atp_comment SET label = 'edited by user2' WHERE label = 'c secret by user3';
SELECT ok(EXISTS (SELECT 1 FROM atp_comment WHERE label = 'edited by user2'),
    'an editor of the parent changes the comments on it, whoever wrote them');
UPDATE atp_comment SET label = 'by user2' WHERE label = 'c open edited';
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'by user2'),
    'who sees the parent and may not edit it does not change another user''s comment');

RESET ROLE;
SELECT pg_temp.grant_to('user2', 'atp_comment:view_all');
SELECT authenticate_as('user2');
UPDATE atp_comment SET label = 'by user2' WHERE label IN ('c open edited', 'n user1 edited');
DELETE FROM atp_comment WHERE label IN ('c open edited', 'n user1 edited');
SELECT is((SELECT count(*)::int FROM atp_comment WHERE label IN ('c open edited', 'n user1 edited')), 2,
    'atp_comment:view_all alone neither changes nor deletes a record, with a parent or without');

RESET ROLE;
SELECT pg_temp.grant_to('user2', 'atp_comment:manage_all');
SELECT pg_temp.grant_to('user1', 'atp_comment:manage_all');
SELECT authenticate_as('user2');
UPDATE atp_comment SET label = label || ' by manager' WHERE label IN ('c open edited', 'n user1 edited');
SELECT is((SELECT string_agg(label, ', ' ORDER BY label) FROM atp_comment WHERE label LIKE '% by manager'),
    'c open edited by manager, n user1 edited by manager',
    'atp_comment:manage_all changes records of others, with a parent and without');
SELECT authenticate_as('user1');
UPDATE atp_comment SET label = 'by user1' WHERE label = 'edited by user2';
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'by user1'),
    'but not past the parent: user1 holds it and changes no comment on a record it cannot see');
DELETE FROM atp_comment WHERE label = 'internal';
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'internal'),
    'and deletes another user''s record with it');
RESET ROLE;
DELETE FROM user_permissions WHERE permission_name LIKE 'atp\_comment:%';

SELECT authenticate_as('user3');
SELECT throws_ok(
    $$UPDATE atp_comment SET label = 'c x', attached_to = current_setting('atp.s1') WHERE label = 'c open by user3'$$,
    '91025', 'The parent ${reference} of a record of ${attachable} is not changed',
    'the parent of a comment is not changed');
UPDATE atp_comment SET label = 'c open by user3', attached_to = current_setting('atp.o1') WHERE label = 'c open by user3';
SELECT lives_ok(
    $$UPDATE atp_comment SET attached_to = '' WHERE label = 'n user1 edited by manager'$$,
    'and an update that sends the empty one of a record without a parent passes');

-- =====================================================
-- PART 4: links
-- =====================================================
SELECT authenticate_as('user1');
SELECT throws_ok(
    format($$INSERT INTO atp_file (label, attached_to) VALUES ('f', %L)$$, current_setting('atp.o1')),
    '91020', NULL,
    'attach permission edit: attaching needs the edit permission of the target');

SELECT authenticate_as('user2');
INSERT INTO atp_file (label, attached_to) VALUES ('f secret', current_setting('atp.s1'));
SELECT throws_ok(
    format($$INSERT INTO atp_file_links (atp_file_id, attached_to) SELECT id, %L FROM atp_file$$, current_setting('atp.o1')),
    '91020', NULL,
    'a link to a further record needs the attach permission on it');

SELECT authenticate_as('user3');
INSERT INTO atp_file_links (atp_file_id, attached_to) SELECT id, current_setting('atp.o1') FROM atp_file;

SELECT authenticate_as('user1');
SELECT is((SELECT count(*)::int FROM atp_file) + (SELECT count(*)::int FROM atp_file_links), 0,
    'the parent decides: user1 sees neither the file on a hidden record nor its links, one of them to a visible record');

SELECT authenticate_as('user2');
SELECT is((SELECT count(*)::int FROM atp_file) || '/' || (SELECT count(*)::int FROM atp_file_links), '1/2',
    'who sees the parent sees the file, its parent link and the link whose both ends are visible');

-- Removing a link needs the change right and the attach permission on its
-- target, as adding one.
DELETE FROM atp_file_links WHERE NOT is_parent;
SELECT authenticate_as('user3');
SELECT is((SELECT count(*)::int FROM atp_file_links WHERE NOT is_parent), 1,
    'who may not edit the link''s target does not remove the link');
DELETE FROM atp_file_links WHERE NOT is_parent;
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_file_links WHERE NOT is_parent), 'who may change the record and edit the target does');

-- A file user2 may not change, linked to a record user2 may edit.
INSERT INTO atp_file (label, attached_to) VALUES ('f open', current_setting('atp.o1'));
SELECT authenticate_as('user2');
SELECT throws_ok(
    format($$INSERT INTO atp_file_links (atp_file_id, attached_to) SELECT id, %L FROM atp_file WHERE label = 'f open'$$,
           current_setting('atp.s1')),
    '91023', 'Linking ${reference} needs the right to change it',
    'linking a record needs the right to change it');

RESET ROLE;
SELECT pg_temp.grant_to('user2', 'atp_comment:view_all');
SELECT authenticate_as('user2');
SELECT throws_ok(
    format($$INSERT INTO atp_comment_links (atp_comment_id, attached_to) VALUES (%L, %L)$$,
           pg_temp.cid('n user1 edited by manager'), current_setting('atp.o1')),
    '91023', NULL,
    'a holder of atp_comment:view_all sees another user''s note and does not link it');
RESET ROLE;
DELETE FROM user_permissions WHERE permission_name LIKE 'atp\_comment:%';

-- The parent link and the three queries of a client.
SELECT authenticate_as('user1');
INSERT INTO atp_comment (label, attached_to) VALUES ('q own', current_setting('atp.o1')), ('q other', current_setting('atp.x1'));
INSERT INTO atp_comment_links (atp_comment_id, attached_to) VALUES (pg_temp.cid('q other')::bigint, current_setting('atp.o1'));
SELECT authenticate_as('user2');
INSERT INTO atp_comment_links (atp_comment_id, attached_to) VALUES (pg_temp.cid('c secret')::bigint, current_setting('atp.o1'));
SELECT authenticate_as('user1');
SELECT is(
    (SELECT string_agg(c.label, ', ' ORDER BY c.label) FROM atp_comment c
      WHERE EXISTS (SELECT 1 FROM atp_comment_links l WHERE l.atp_comment_id = c.id AND l.attached_to = current_setting('atp.o1'))),
    'c open by user3, c open edited by manager, q other, q own',
    'everything on a record, in one list, through the links: what belongs to it and what is shown on it, and not what the caller cannot see');
SELECT is(
    (SELECT string_agg(c.label, ', ' ORDER BY c.label) FROM atp_comment c WHERE c.attached_to = current_setting('atp.o1')),
    'c open by user3, c open edited by manager, q own',
    'only what belongs to it, through attached_to');
SELECT is(
    (SELECT string_agg(c.label, ', ' ORDER BY c.label) FROM atp_comment c
      WHERE EXISTS (SELECT 1 FROM atp_comment_links l
                     WHERE l.atp_comment_id = c.id AND l.attached_to = current_setting('atp.o1') AND NOT l.is_parent)),
    'q other',
    'only what is shown on it, the links without is_parent');

SELECT throws_ok(
    format($$INSERT INTO atp_comment_links (atp_comment_id, attached_to) VALUES (%L, %L)$$,
           pg_temp.cid('q own'), current_setting('atp.o1')),
    '91027', NULL,
    'a client''s link to the record''s own parent is refused: the database wrote it');
SELECT throws_ok(
    format($$INSERT INTO atp_comment_links (atp_comment_id, attached_to, is_parent) VALUES (%L, %L, TRUE)$$,
           pg_temp.cid('q other'), current_setting('atp.o1')),
    '91028', NULL,
    'a client does not write is_parent');
SELECT throws_ok(
    $$DELETE FROM atp_comment_links WHERE is_parent AND atp_comment_id = pg_temp.cid('q own')::bigint$$,
    '91028', NULL,
    'nor removes a parent link');
SELECT throws_ok(
    $$UPDATE atp_comment_links SET is_parent = FALSE WHERE is_parent AND atp_comment_id = pg_temp.cid('q own')::bigint$$,
    '91026', NULL,
    'nor flips one');
SELECT lives_ok(
    $$DELETE FROM atp_comment WHERE label = 'q own'$$,
    'the parent link goes with its record');

-- =====================================================
-- PART 5: once per statement, and the rebuilds
-- =====================================================
SELECT ok(
    (WITH p AS (SELECT l, row_number() OVER () AS n
                  FROM pg_temp.plan_lines('UPDATE atp_comment SET label = label') AS l)
     SELECT count(*) > 0
            AND bool_and((SELECT q.l ~ 'InitPlan' FROM p q
                           WHERE q.n < x.n AND q.l ~ '(InitPlan|SubPlan)'
                           ORDER BY q.n DESC LIMIT 1))
       FROM p x
      WHERE x.l LIKE '%has_permission(''nwind:manage''%'),
    'the parent''s edit permission in the policy is checked once per statement (an InitPlan)');

SELECT lives_ok(
    $q$DO $do$ BEGIN PERFORM set_config('request.jwt.claim.sub', '', true); PERFORM set_config('app.context_initialized', '', true);
        PERFORM pg_temp.plan_lines('SELECT * FROM atp_comment'); PERFORM pg_temp.plan_lines('UPDATE atp_comment SET label = label');
        PERFORM pg_temp.plan_lines('DELETE FROM atp_comment_links'); END $do$$q$,
    'a guarded read and write plan without claims: nothing in the policies is evaluated at plan time');

RESET ROLE;
SELECT authenticate_as('user3');
UPDATE entities SET edit_permission = 'public:read' WHERE table_name = 'atp_open';
SELECT authenticate_as('user1');
UPDATE atp_comment SET label = 'c open by user3, edited by user1' WHERE label = 'c open by user3';
SELECT ok(EXISTS (SELECT 1 FROM atp_comment WHERE label = 'c open by user3, edited by user1'),
    'a changed edit permission of the parent rebuilds the policies: user1 may edit another user''s comment there now');

SELECT authenticate_as('user3');
INSERT INTO entity_attachables (target, attachable) VALUES ('atp_third', 'atp_comment');
SELECT authenticate_as('user1');
INSERT INTO atp_comment (label, attached_to) VALUES ('c third', current_setting('atp.t1'));
SELECT ok(EXISTS (SELECT 1 FROM atp_comment WHERE label = 'c third'),
    'a target switched on is in the policies at once');

SELECT authenticate_as('user3');
UPDATE entities SET table_name = 'atp_thirds' WHERE table_name = 'atp_third';
SELECT authenticate_as('user1');
SELECT is((SELECT split_part(attached_to, ':', 1) FROM atp_comment WHERE label = 'c third'), 'atp_thirds',
    'after a rename of the parent its comments are rewritten and still visible');

SELECT authenticate_as('user3');
UPDATE entities SET view_permission = 'nwind:view' WHERE table_name = 'atp_thirds';
SELECT authenticate_as('user1');
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'c third'),
    'the parent''s own row-level security decides: hidden now, so is its comment, also to its author');

SELECT authenticate_as('user3');
UPDATE entities SET select_rule = '{"==": [{"var": "label"}, "nobody"]}'::jsonb WHERE table_name = 'atp_open';
SELECT authenticate_as('user1');
SELECT ok(NOT EXISTS (SELECT 1 FROM atp_comment WHERE label = 'c open by user3, edited by user1'),
    'so does a select_rule given to the parent later: its record is hidden, and so is its comment');

-- A subtype added under a listed target after records were attached: its
-- records are admitted and their comments seen, by the policy rebuilt then.
SELECT authenticate_as('user3');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('atp_asset', 'Asset', 'Assets', 1, 'public:read', 'admin', 'typeid', 'atpasset');
INSERT INTO entity_attachables (target, attachable) VALUES ('atp_asset', 'atp_comment');
INSERT INTO atp_asset (label) VALUES ('A1');
INSERT INTO atp_comment (label, attached_to) SELECT 'c asset', 'atp_asset:' || id FROM atp_asset;
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      id_type, type_prefix, id_refentity)
VALUES ('atp_laptop', 'Laptop', 'Laptops', 1, 'public:read', 'admin', 'is_a', 'atplap', 'atp_asset');
INSERT INTO atp_laptop (label) VALUES ('L1');
SELECT authenticate_as('user1');
INSERT INTO atp_comment (label, attached_to) SELECT 'c laptop', 'atp_laptop:' || id FROM atp_laptop;
SELECT is((SELECT string_agg(label, ', ' ORDER BY label) FROM atp_comment WHERE label IN ('c asset', 'c laptop')),
    'c asset, c laptop',
    'an is_a subtype added under a listed target later is admitted and in the policies at once');

-- A target switched off, and one dropped, leave the policies and lose their
-- delete step.
SELECT authenticate_as('user3');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('atp_fourth', 'Fourth', 'Fourths', 1, 'public:read', 'admin'),
       ('atp_fifth', 'Fifth', 'Fifths', 1, 'public:read', 'admin');
INSERT INTO entity_attachables (target, attachable) VALUES ('atp_fourth', 'atp_comment'), ('atp_fifth', 'atp_comment');
DELETE FROM entity_attachables WHERE target = 'atp_fourth' AND attachable = 'atp_comment';
SELECT ok((SELECT p.qual FROM pg_policies p WHERE p.tablename = 'atp_comment' AND p.cmd = 'SELECT') NOT LIKE '%atp_fourth%'
          AND (SELECT p.qual FROM pg_policies p WHERE p.tablename = 'atp_comment' AND p.cmd = 'SELECT') LIKE '%atp_fifth%'
          AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.atp_fourth'::regclass AND tgname = 'attached_del'),
    'a target switched off leaves the policies of the attachable entity, and its table the delete step');
DELETE FROM entities WHERE table_name = 'atp_fifth';
SELECT ok((SELECT p.qual FROM pg_policies p WHERE p.tablename = 'atp_comment' AND p.cmd = 'SELECT') NOT LIKE '%atp_fifth%'
          AND to_regprocedure('common.attached_atp_fifth(text[])') IS NULL,
    'a target entity dropped leaves the policies, and its delete step goes');

SELECT * FROM finish();
ROLLBACK;
