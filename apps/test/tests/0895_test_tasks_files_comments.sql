-- Tasks, files and comments (0460_tasks_files_comments.jsonc,
-- 0470_tasks_files_comments.sql), the three attachable entities, each with and
-- without a parent (0450_attachables.sql).
--   PART 1  the permissions they are written with, and the generated ones
--   PART 2  tasks without a parent: who sees them, claiming, delegating,
--           reassigning, changing, deleting
--   PART 3  tasks with a parent: one call, the parent decides
--   PART 4  my_tasks(), the inbox, and is_open, the open tasks
--   PART 5  files: the file in content, its bytes in files_blobs, the size, the
--           description, the uploader, a personal file and its download
--   PART 6  comments: the label, the author, editing with the parent, notes
--   PART 7  links and the delete of a parent, held to the task's rules
--
-- user1 and user2 hold the User role, user2 also Northwind Sales (nwind:view,
-- nwind:manage); user3 is the administrator, who holds the generated
-- <entity>:view_all and <entity>:manage_all as every permission. tfc_case is
-- seen by everyone and edited with nwind:manage (user2), tfc_secret is seen
-- with nwind:view, tfc_folder is seen and edited by everyone.
-- Fixture entities use the 'tfc' prefix; everything is rolled back.
BEGIN;

SELECT plan(83);

-- A grant of one permission to one test user, as the owner.
CREATE FUNCTION pg_temp.grant_to(p_user text, p_permission text) RETURNS void LANGUAGE sql AS $$
    INSERT INTO user_permissions (user_id, permission_name)
    SELECT u.id, p_permission FROM users u WHERE u.external_id = p_user;
$$;

-- The key of a task or a file, by its title or name, past row-level security.
CREATE FUNCTION pg_temp.tid(p_title text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
    RETURN (SELECT t.id::text FROM public.tasks t WHERE t.title = p_title);
END $$;
CREATE FUNCTION pg_temp.fid(p_name text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
    RETURN (SELECT f.id FROM public.files f WHERE f.name = p_name);
END $$;

SELECT authenticate_as('user3');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('tfc_case', 'Case', 'Cases', 1, 'public:read', 'nwind:manage'),
       ('tfc_secret', 'Secret', 'Secrets', 1, 'nwind:view', 'nwind:manage'),
       ('tfc_folder', 'Folder', 'Folders', 1, 'public:read', 'public:read');
INSERT INTO entity_attachables (target, attachable)
SELECT t, a FROM unnest(ARRAY['tfc_case', 'tfc_secret', 'tfc_folder']) t, unnest(ARRAY['tasks', 'files', 'comments']) a;
INSERT INTO tfc_case (label) VALUES ('Case one');
INSERT INTO tfc_secret (label) VALUES ('Secret one');
INSERT INTO tfc_folder (label) VALUES ('Folder one');
DO $$
BEGIN
    PERFORM set_config('tfc.case', (SELECT 'tfc_case:' || id FROM tfc_case), true);
    PERFORM set_config('tfc.secret', (SELECT 'tfc_secret:' || id FROM tfc_secret), true);
    PERFORM set_config('tfc.folder', (SELECT 'tfc_folder:' || id FROM tfc_folder), true);
    PERFORM set_config('tfc.user_role', (SELECT id::text FROM roles WHERE role_name = 'User'), true);
END $$;

-- =====================================================
-- PART 1: the permissions
-- =====================================================
SELECT authenticate_as('user1');
SELECT ok(rbac.has_permission('public:write'), 'the User role holds public:write, the edit permission of the three');
SELECT ok(EXISTS (SELECT 1 FROM roles WHERE role_name = 'User'), 'roles are seen with public:read, so a task can name its role');
SELECT is(
    (SELECT string_agg(concat_ws(' ', table_name, attachable, attach_permission, attach_on_target_delete), ', ' ORDER BY table_name)
       FROM entities WHERE table_name IN ('tasks', 'files', 'comments')),
    'comments t view cascade, files t edit cascade, tasks t view cascade',
    'the three are attachable, and a record goes with its parent');
SELECT authenticate_as('user3');
SELECT is(
    (SELECT string_agg(p.permission_name || ' ' || (r.role_id IS NOT NULL), ', ' ORDER BY p.permission_name)
       FROM permissions p
       LEFT JOIN role_permissions r ON r.permission_name = p.permission_name AND r.role_id = 2
      WHERE p.permission_name ~ '^(tasks|files|comments):(view|manage)_all$'),
    'comments:manage_all true, comments:view_all true, files:manage_all true, files:view_all true, tasks:manage_all true, tasks:view_all true',
    'each of the three has <entity>:view_all and <entity>:manage_all, granted to the Administrator role; the seeded tasks:* are taken over');
SELECT is(
    (SELECT count(*)::int FROM permission_hierarchy
      WHERE (including_permission_name, included_permission_name)
            IN (('tasks:manage_all', 'tasks:view_all'), ('files:manage_all', 'files:view_all'),
                ('comments:manage_all', 'comments:view_all'))),
    3,
    'and manage_all includes view_all, once each');
SELECT is(
    (SELECT string_agg(field_name, ', ' ORDER BY field_name) FROM fields WHERE table_name = 'tasks' AND ctype = 'assignee'),
    'assigned_role, assigned_user',
    'a task''s assignee fields are marked, so they count for "mine"');

-- =====================================================
-- PART 2: tasks without a parent
-- =====================================================
SELECT authenticate_as('user1');
INSERT INTO tasks (title) VALUES ('tfc mine');
SELECT is(
    (SELECT created_by || ' ' || status || ' ' || priority || ' ' || (attached_to = '') FROM tasks WHERE title = 'tfc mine'),
    '1001 10 30 true',
    'a task records its creator, and starts open (10) with normal priority (30), without a parent');
-- A task's key is a Typed Number without padding. Other tests and the nwind
-- sample take numbers too, and a rolled-back insert keeps the number it took,
-- so the number is compared with the counter, not with a constant.
SELECT is((SELECT id::text FROM tasks WHERE title = 'tfc mine'), 'TASK-' || currval('public.tasks_id_seq'),
    'a task''s key is TASK- and the next number of the counter');
SELECT throws_ok($$INSERT INTO tasks (id, title) VALUES ('TASK-0' || currval('public.tasks_id_seq') + 1000, 'tfc padded')$$,
    '90287', NULL,
    'a supplied task key with a leading zero is refused: at the current width a number has one spelling');
INSERT INTO tasks (title, assigned_user) VALUES ('tfc for user2', 1002);

SELECT authenticate_as('user2');
SELECT is((SELECT string_agg(title, ', ' ORDER BY title) FROM tasks WHERE title LIKE 'tfc %'), 'tfc for user2',
    'a task without a parent is seen by its assignee and not by others');

SELECT authenticate_as('user3');
INSERT INTO tasks (title, assigned_role) VALUES ('tfc queued', current_setting('tfc.user_role')::bigint);
SELECT is((SELECT count(*)::int FROM tasks WHERE title LIKE 'tfc %'), 3,
    'a holder of tasks:view_all sees every task');

SELECT authenticate_as('user1');
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc queued'),
    'a task in a role''s queue is seen by the members of the role');

SELECT throws_ok(
    $$UPDATE tasks SET assigned_user = 1001, title = 'tfc grabbed' WHERE title = 'tfc queued'$$,
    '90279', NULL,
    'claiming changes nothing but the assignee');
UPDATE tasks SET assigned_user = 1001 WHERE title = 'tfc queued';
SELECT is((SELECT assigned_user FROM tasks WHERE title = 'tfc queued'), 1001::bigint,
    'a member of the role claims a task without an assignee');

SELECT authenticate_as('user2');
SELECT throws_ok(
    $$UPDATE tasks SET assigned_user = 1002 WHERE title = 'tfc queued'$$,
    '90279', NULL,
    'a claimed task cannot be claimed again');

SELECT authenticate_as('user1');
UPDATE tasks SET assigned_user = 1002 WHERE title = 'tfc queued';
SELECT authenticate_as('user2');
SELECT is((SELECT assigned_user FROM tasks WHERE title = 'tfc queued'), 1002::bigint,
    'the assignee delegates the task');

SELECT authenticate_as('user1');
SELECT throws_ok(
    $$UPDATE tasks SET title = 'tfc renamed' WHERE title = 'tfc queued'$$,
    '90279', NULL,
    'a member of the role who is neither its assignee nor its creator does not change it');
DELETE FROM tasks WHERE title = 'tfc queued';
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc queued'),
    'but deletes it, though a colleague has taken it');

SELECT authenticate_as('user3');
INSERT INTO tasks (title, assigned_role) VALUES ('tfc by admin', current_setting('tfc.user_role')::bigint);
SELECT authenticate_as('user2');
DELETE FROM tasks WHERE title = 'tfc by admin';
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc by admin'),
    'a member of the role deletes a task waiting in its queue in one step');

SELECT authenticate_as('user1');
DELETE FROM tasks WHERE title = 'tfc for user2';
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc for user2'), 'the creator deletes the task');

UPDATE tasks SET status = '50' WHERE title = 'tfc mine';
SELECT ok((SELECT completed_at IS NOT NULL FROM tasks WHERE title = 'tfc mine'), 'completed_at is set when the task is done');
UPDATE tasks SET status = '10' WHERE title = 'tfc mine';
SELECT ok((SELECT completed_at IS NULL FROM tasks WHERE title = 'tfc mine'), 'and cleared when it is no longer done');

SELECT authenticate_as('user3');
UPDATE tasks SET description = 'looked at' WHERE title = 'tfc mine';
SELECT is((SELECT description || ' ' || created_by FROM tasks WHERE title = 'tfc mine'), 'looked at 1001',
    'a holder of tasks:manage_all changes any task, and the creator is kept');

-- Handing a task over: the new row is held to the read policy, which no
-- longer names the assignee, and the row move lets it pass.
INSERT INTO tasks (title, assigned_user) VALUES ('tfc handover', 1002);
SELECT authenticate_as('user2');
SELECT lives_ok(
    $$UPDATE tasks SET assigned_user = 1001 WHERE title = 'tfc handover' RETURNING id, assigned_user$$,
    'the assignee hands a task without a parent to someone else, reading the row back as a client does');
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc handover'),
    'and does not see it afterwards');

RESET ROLE;
SELECT pg_temp.grant_to('user2', 'tasks:view_all');
SELECT authenticate_as('user2');
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc mine'),
    'a holder of tasks:view_all sees a task of another user');
UPDATE tasks SET description = 'by user2' WHERE title = 'tfc mine';
DELETE FROM tasks WHERE title = 'tfc mine';
SELECT is((SELECT coalesce(description, '') FROM tasks WHERE title = 'tfc mine'), 'looked at',
    'but neither changes nor deletes it');
SELECT is(get_record_by_id('tasks', pg_temp.tid('tfc mine')) ->> 'title', 'tfc mine',
    'and get_record_by_id reads it for it, as the policy does');
RESET ROLE;
DELETE FROM user_permissions WHERE permission_name = 'tasks:view_all';
SELECT authenticate_as('user2');
SELECT ok(get_record_by_id('tasks', pg_temp.tid('tfc mine')) IS NULL
          AND evaluate_json_logic(jsonb_build_object('set_record', jsonb_build_array('t', 'tasks', pg_temp.tid('tfc mine'),
                                                                                      '{"var": "t.title"}'::jsonb)), '{}'::jsonb) = 'null'::jsonb,
    'without it get_record_by_id and set_record answer NULL for another user''s task, as the policy does');

-- =====================================================
-- PART 3: tasks with a parent
-- =====================================================
SELECT authenticate_as('user1');
SELECT lives_ok(
    $$INSERT INTO tasks (title, attached_to) VALUES ('tfc on case', current_setting('tfc.case')) RETURNING id$$,
    'a task on a record is created in one call');
SELECT is((SELECT l.attached_to || ' ' || l.is_parent FROM tasks_links l JOIN tasks t ON t.id = l.tasks_id WHERE t.title = 'tfc on case'),
    current_setting('tfc.case') || ' true',
    'with its parent link');
SELECT authenticate_as('user2');
INSERT INTO tasks (title, attached_to, assigned_user) VALUES ('tfc for user1 on case', current_setting('tfc.case'), 1001);
INSERT INTO tasks (title, attached_to, assigned_role) VALUES ('tfc queued on case', current_setting('tfc.case'), current_setting('tfc.user_role')::bigint);
INSERT INTO tasks (title, attached_to) VALUES ('tfc of user2 on case', current_setting('tfc.case'));
INSERT INTO tasks (title, attached_to, assigned_user) VALUES ('tfc for user1 on secret', current_setting('tfc.secret'), 1001);
SELECT authenticate_as('user1');
SELECT is((SELECT string_agg(title, ', ' ORDER BY title) FROM tasks WHERE attached_to <> '' AND title LIKE 'tfc %'),
    'tfc for user1 on case, tfc of user2 on case, tfc on case, tfc queued on case',
    'a task with a parent is seen by whoever sees the parent, assigned to them or not');
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc for user1 on secret')
          AND get_record_by_id('tasks', pg_temp.tid('tfc for user1 on secret')) IS NULL,
    'and not by an assignee who cannot see the parent');
RESET ROLE;
SELECT pg_temp.grant_to('user1', 'tasks:view_all');
SELECT authenticate_as('user1');
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc for user1 on secret'),
    'nor does tasks:view_all reach a task on a record the holder cannot see');
RESET ROLE;
DELETE FROM user_permissions WHERE permission_name = 'tasks:view_all';
SELECT authenticate_as('user1');

UPDATE tasks SET status = '50' WHERE title = 'tfc for user1 on case';
SELECT is((SELECT status FROM tasks WHERE title = 'tfc for user1 on case'), '50',
    'its assignee changes it with only view on the parent');
SELECT throws_ok(
    $$UPDATE tasks SET title = 'tfc grabbed on case' WHERE title = 'tfc queued on case'$$,
    '90279', NULL,
    'a member of its role with read-only access to the parent may only claim it');
UPDATE tasks SET assigned_user = 1001 WHERE title = 'tfc queued on case';
SELECT is((SELECT assigned_user FROM tasks WHERE title = 'tfc queued on case'), 1001::bigint,
    'and claims it');
UPDATE tasks SET title = 'tfc taken' WHERE title = 'tfc of user2 on case';
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc taken'),
    'who sees the parent and is neither its editor, the creator nor an assignee does not change the task');

SELECT authenticate_as('user2');
UPDATE tasks SET priority = '50' WHERE title = 'tfc on case';
SELECT is((SELECT priority FROM tasks WHERE title = 'tfc on case'), '50',
    'an editor of the parent changes its tasks, whoever created them');
DELETE FROM tasks WHERE title = 'tfc on case';
SELECT ok(NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc on case'), 'and deletes them');

-- =====================================================
-- PART 4: my_tasks() and is_open
-- =====================================================
SELECT authenticate_as('user1');
INSERT INTO tasks (title, assigned_user, due_at, priority) VALUES
    ('tfc mt later', 1001, '2026-12-02 09:00:00+00', '30'),
    ('tfc mt soon low', 1001, '2026-12-01 09:00:00+00', '10'),
    ('tfc mt soon high', 1001, '2026-12-01 09:00:00+00', '50');
INSERT INTO tasks (title, assigned_user, snoozed_until) VALUES
    ('tfc mt snoozed', 1001, '2999-01-01 00:00:00+00'),
    ('tfc mt woken', 1001, '2000-01-01 00:00:00+00');
INSERT INTO tasks (title, assigned_user, due_at, status) VALUES ('tfc mt in progress', 1001, '2026-12-01 12:00:00+00', '30');
INSERT INTO tasks (title, assigned_user, status) VALUES ('tfc mt done', 1001, '50'), ('tfc mt canceled', 1001, '90');
INSERT INTO tasks (title, assigned_role) VALUES ('tfc mt queue', current_setting('tfc.user_role')::bigint);

SELECT is(
    (SELECT string_agg(m.title, ', ' ORDER BY m.ordinality) FROM my_tasks() WITH ORDINALITY AS m WHERE m.title LIKE 'tfc mt %'),
    'tfc mt soon high, tfc mt soon low, tfc mt in progress, tfc mt later, tfc mt woken, tfc mt queue',
    'my_tasks: tasks still to do (open or in progress) of the caller and of its roles'' queues, not snoozed, by due date then priority; not done or canceled ones');
SELECT ok(NOT EXISTS (SELECT 1 FROM my_tasks() m WHERE m.title = 'tfc for user1 on secret')
          AND EXISTS (SELECT 1 FROM my_tasks() m WHERE m.title = 'tfc queued on case'),
    'a task with a parent is in the inbox only when the parent is visible');

SELECT ok(NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.my_tasks()'::regprocedure),
    'my_tasks runs as the caller, under the tasks'' own row-level security');

SELECT authenticate_as('user2');
SELECT is((SELECT count(*)::int FROM my_tasks() WHERE title LIKE 'tfc mt %'), 1,
    'another user''s inbox holds only the queue task they share a role for');

-- A task its creator gave to nobody is in the creator's inbox, with or without
-- a parent. One given to another user, or to a role the creator does not hold,
-- is not.
RESET ROLE;
SELECT set_config('tfc.other_role', (SELECT id::text FROM roles WHERE slug = 'northwind_sales'), true);
SELECT authenticate_as('user1');
INSERT INTO tasks (title) VALUES ('tfc own');
INSERT INTO tasks (title, attached_to) VALUES ('tfc own on case', current_setting('tfc.case'));
INSERT INTO tasks (title, snoozed_until) VALUES ('tfc own snoozed', '2999-01-01 00:00:00+00');
INSERT INTO tasks (title, status) VALUES ('tfc own done', '50');
INSERT INTO tasks (title, assigned_user) VALUES ('tfc own for user2', 1002);
INSERT INTO tasks (title, assigned_role) VALUES ('tfc own for sales', current_setting('tfc.other_role')::bigint);
SELECT is((SELECT string_agg(title, ', ' ORDER BY title) FROM my_tasks() WHERE title LIKE 'tfc own%'),
    'tfc own, tfc own on case',
    'the inbox holds the open tasks the caller created and gave to nobody, not the ones given to another user or role, snoozed or done');
SELECT authenticate_as('user2');
SELECT is((SELECT string_agg(title, ', ' ORDER BY title) FROM my_tasks() WHERE title LIKE 'tfc own%'),
    'tfc own for sales, tfc own for user2',
    'those are in the inbox of the user and of the members of the role, and a visible task given to nobody is in its creator''s alone');
SELECT authenticate_as('user1');
UPDATE tasks SET assigned_user = 1002 WHERE title = 'tfc own';
SELECT ok(NOT EXISTS (SELECT 1 FROM my_tasks() WHERE title = 'tfc own'),
    'a task leaves its creator''s inbox once it is given to someone else');

SELECT is(
    (SELECT concat_ws(' ', title, format, ctype, input_type) FROM fields WHERE table_name = 'tasks' AND field_name = 'is_open'),
    'Open tasks filter filter disabled',
    'tasks carry the filter field Open tasks');
SELECT is((SELECT string_agg(title, ', ' ORDER BY title) FROM tasks t WHERE t.is_open = true AND title LIKE 'tfc own%'),
    'tfc own, tfc own for sales, tfc own for user2, tfc own on case, tfc own snoozed',
    'is_open is every task still to do, whoever it is for, snoozed ones included');
SELECT ok(NOT EXISTS (SELECT 1 FROM my_tasks() m WHERE m.is_open IS DISTINCT FROM true)
          AND (SELECT string_agg(v ->> 'value' || ':' || is_open(jsonb_populate_record(NULL::tasks, jsonb_build_object('status', v ->> 'value'))), ' ' ORDER BY v ->> 'value')
                 FROM fields f, jsonb_array_elements(f.enum_values) v
                WHERE f.table_name = 'tasks' AND f.field_name = 'status') = '10:true 30:true 50:false 90:false',
    'it is true for Open and In Progress only, and for every task of the inbox');

-- =====================================================
-- PART 5: files
-- =====================================================
SELECT authenticate_as('user1');
-- content is a file field: the bytes go in as base64 (AQID is 01 02 03) and
-- are stored in files_blobs, content keeps the metadata.
INSERT INTO files (name, content, attached_to)
VALUES ('tfc a.bin', '{"file_name": "a.bin", "content_type": "application/octet-stream", "content": "AQID"}',
        current_setting('tfc.folder'));
SELECT is((SELECT size || ' ' || created_by FROM files WHERE name = 'tfc a.bin'), '3 1001',
    'a file''s size is the length of its contents, and it records its uploader');
SELECT is((SELECT (content - ARRAY['sha256', 'id'])::text || ' ' || (content ->> 'id' = id)::text
             FROM files WHERE name = 'tfc a.bin'),
    '{"size": 3, "field": "content", "entity": "files", "file_name": "a.bin", "content_type": "application/octet-stream"} true',
    'content keeps the metadata the client sent, the size, and the entity, id and field of the file, not the bytes');
UPDATE files SET content = '{"file_name": "a.bin", "content": "AQIDBAU="}' WHERE name = 'tfc a.bin';
SELECT is((SELECT size FROM files WHERE name = 'tfc a.bin'), 5::bigint, 'the size follows the contents');
SELECT is((SELECT b.content FROM files f JOIN files_blobs b ON b.record_id = f.id AND b.field_name = 'content'
            WHERE f.name = 'tfc a.bin'),
    '\x0102030405'::bytea,
    'the bytes are in files_blobs, readable by whoever sees the file');
SELECT ok(NOT EXISTS (SELECT 1 FROM information_schema.columns
                       WHERE table_schema = 'public' AND table_name = 'files' AND column_name = 'content_type'),
    'files has no content_type column: the media type is part of content');
UPDATE files SET description = 'The **zymurgy** report' WHERE name = 'tfc a.bin';
SELECT is((SELECT f.description || ' ' || (f.search_vector @@ to_tsquery('simple', 'zymurgy'))::text
                  || ' ' || (SELECT d.format FROM fields d WHERE d.table_name = 'files' AND d.field_name = 'description')
             FROM files f WHERE f.name = 'tfc a.bin'),
    'The **zymurgy** report true markdown',
    'a file has a markdown description, which is part of its full-text search');

SELECT authenticate_as('user2');
UPDATE files SET size = 99 WHERE name = 'tfc a.bin';
SELECT is((SELECT size || ' ' || created_by FROM files WHERE name = 'tfc a.bin'), '5 1001',
    'nobody writes the size, and the uploader is kept');

SELECT authenticate_as('user3');
UPDATE entities SET edit_permission = 'admin' WHERE table_name = 'tfc_folder';
SELECT authenticate_as('user1');
UPDATE files SET name = 'tfc a2.bin' WHERE name = 'tfc a.bin';
SELECT ok(EXISTS (SELECT 1 FROM files WHERE name = 'tfc a2.bin'),
    'the uploader keeps control of their file after losing edit on the record');
SELECT authenticate_as('user2');
UPDATE files SET name = 'tfc a3.bin' WHERE name = 'tfc a2.bin';
SELECT ok(NOT EXISTS (SELECT 1 FROM files WHERE name = 'tfc a3.bin'),
    'while another user who sees the record and may not edit it does not change the file');

SELECT authenticate_as('user1');
INSERT INTO files (name, content) VALUES ('tfc own.bin', '{"file_name": "own.bin", "content": "AA=="}');
SELECT ok(EXISTS (SELECT 1 FROM files WHERE name = 'tfc own.bin' AND attached_to = '')
          AND get_file_url('files', pg_temp.fid('tfc own.bin'), 'content') IS NOT NULL,
    'a file without a parent is a personal file: its uploader sees it and gets its download URL');
SELECT authenticate_as('user2');
SELECT ok(NOT EXISTS (SELECT 1 FROM files WHERE name = 'tfc own.bin')
          AND get_record_by_id('files', pg_temp.fid('tfc own.bin')) IS NULL
          AND get_file_url('files', pg_temp.fid('tfc own.bin'), 'content') IS NULL,
    'another user neither sees it nor gets it from get_record_by_id, nor a signed URL for it');
SELECT authenticate_as('user3');
SELECT ok(get_file_url('files', pg_temp.fid('tfc own.bin'), 'content') IS NOT NULL,
    'a holder of files:view_all gets the URL, as it sees the file');

-- =====================================================
-- PART 6: comments
-- =====================================================
SELECT authenticate_as('user1');
INSERT INTO comments (body, attached_to) VALUES (repeat('abcdefghij', 9), current_setting('tfc.case'));
SELECT is((SELECT label FROM comments WHERE created_by = 1001), repeat('abcdefghij', 8),
    'the label of a comment is the first 80 characters of its body');

SELECT authenticate_as('user2');
UPDATE comments SET body = 'edited by user2' WHERE created_by = 1001;
SELECT is((SELECT body || ' ' || created_by FROM comments WHERE created_by = 1001), 'edited by user2 1001',
    'who may edit the parent edits its comments, and the author is kept');

SELECT authenticate_as('user1');
UPDATE comments SET body = 'edited by its author' WHERE created_by = 1001;
SELECT is((SELECT body FROM comments WHERE created_by = 1001), 'edited by its author',
    'the author edits their own comment with only view on the record');

SELECT authenticate_as('user3');
UPDATE entities SET edit_permission = 'admin' WHERE table_name = 'tfc_case';
SELECT authenticate_as('user2');
UPDATE comments SET body = 'again' WHERE created_by = 1001;
SELECT is((SELECT body FROM comments WHERE created_by = 1001), 'edited by its author',
    'who may not edit the parent does not edit another user''s comment');
SELECT is((SELECT count(*)::int FROM comments WHERE created_by = 1001), 1, 'but still sees it');

SELECT authenticate_as('user1');
INSERT INTO comments (body) VALUES ('a note to self');
SELECT authenticate_as('user2');
SELECT ok(NOT EXISTS (SELECT 1 FROM comments WHERE body = 'a note to self'),
    'a comment without a parent is a personal note, which another user does not see');

SELECT authenticate_as('user3');
SELECT is(jsonb_path_query_array((get_schema('tfc_case')::jsonb) -> 'attachables', '$[*].entity_name'),
    '["comments", "files", "tasks"]'::jsonb,
    'the target reports the three');

INSERT INTO tasks_links (tasks_id, attached_to) SELECT id, current_setting('tfc.case') FROM tasks WHERE title = 'tfc mt later';
DELETE FROM tfc_case;
SELECT is(
    (SELECT count(*)::int FROM comments WHERE attached_to = current_setting('tfc.case'))
    + (SELECT count(*)::int FROM tasks WHERE attached_to = current_setting('tfc.case'))
    + (SELECT count(*)::int FROM tasks_links WHERE attached_to = current_setting('tfc.case')),
    0,
    'deleting the parent deletes its comments and tasks, and removes the links to it');
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc mt later'),
    'and a task without a parent that was shown on it stays, without the link');

-- =====================================================
-- PART 7: links and the delete of a parent
-- =====================================================
-- A link row is written on behalf of its task, so adding or removing one needs
-- the right to change the task: the pattern's "mine", tasks:manage_all or an
-- editor of the parent, and the rule 90279, which limits a member of the
-- task's role to claiming it. The delete of a parent removes the links to it,
-- as a foreign-key cascade would, so it neither needs those rights nor tells
-- of the tasks; a task without a parent that lost its last link stays.
SELECT authenticate_as('user3');
UPDATE entities SET edit_permission = 'public:read' WHERE table_name = 'tfc_case';
INSERT INTO tfc_case (label) VALUES ('Case two'), ('Case three');
DO $$
BEGIN
    PERFORM set_config('tfc.case2', (SELECT 'tfc_case:' || id FROM tfc_case WHERE label = 'Case two'), true);
    PERFORM set_config('tfc.case3', (SELECT 'tfc_case:' || id FROM tfc_case WHERE label = 'Case three'), true);
END $$;
INSERT INTO tasks (title, assigned_role) VALUES ('tfc admin queued', current_setting('tfc.user_role')::bigint);
INSERT INTO tasks (title) VALUES ('tfc admin solo');
DO $$
BEGIN
    PERFORM set_config('tfc.solo', (SELECT id FROM tasks WHERE title = 'tfc admin solo'), true);
END $$;
INSERT INTO tasks_links (tasks_id, attached_to)
SELECT id, current_setting('tfc.case2') FROM tasks WHERE title = 'tfc admin queued';

SELECT authenticate_as('user1');
SELECT throws_ok(
    $$INSERT INTO tasks_links (tasks_id, attached_to)
      SELECT id, current_setting('tfc.case3') FROM tasks WHERE title = 'tfc admin queued'$$,
    '90279', NULL,
    'a member of the task''s role, who may only claim it, does not link it to a record');
SELECT throws_ok(
    $$DELETE FROM tasks_links WHERE attached_to = current_setting('tfc.case2')$$,
    '90279', NULL,
    'nor removes its link while the record it links to exists');
SELECT throws_ok(
    $$INSERT INTO tasks_links (tasks_id, attached_to) VALUES (current_setting('tfc.solo'), current_setting('tfc.case3'))$$,
    '91021', 'No record ${reference} to link to ${target}',
    'a task the caller does not see is not linked');

RESET ROLE;
SELECT pg_temp.grant_to('user2', 'tasks:view_all');
SELECT authenticate_as('user2');
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc admin solo'),
    'a holder of tasks:view_all sees a task of another user');
SELECT throws_ok(
    $$INSERT INTO tasks_links (tasks_id, attached_to)
      SELECT id, current_setting('tfc.case3') FROM tasks WHERE title = 'tfc admin solo'$$,
    '91023', NULL,
    'but does not link it to a record: linking needs the right to change the task');
RESET ROLE;
DELETE FROM user_permissions WHERE permission_name = 'tasks:view_all';

SELECT authenticate_as('user1');
SELECT lives_ok(
    $$DELETE FROM tfc_case WHERE label = 'Case two'$$,
    'who may delete a record deletes it, though it may not change a task linked to it');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc admin queued')
          AND NOT EXISTS (SELECT 1 FROM tasks_links l JOIN tasks t ON t.id = l.tasks_id WHERE t.title = 'tfc admin queued'),
    'and the task that lost its last link stays, without links');

-- A task of user1 on a record of user2, and one on that record and another.
SELECT authenticate_as('user2');
INSERT INTO tfc_case (label) VALUES ('Case of user2');
SELECT authenticate_as('user1');
INSERT INTO tasks (title) VALUES ('tfc u1 only there'), ('tfc u1 there and elsewhere');
INSERT INTO tasks_links (tasks_id, attached_to)
SELECT t.id, 'tfc_case:' || c.id FROM tasks t, tfc_case c
 WHERE t.title IN ('tfc u1 only there', 'tfc u1 there and elsewhere') AND c.label = 'Case of user2'
UNION ALL
SELECT t.id, current_setting('tfc.case3') FROM tasks t WHERE t.title = 'tfc u1 there and elsewhere';
SELECT authenticate_as('user2');
SELECT lives_ok($$DELETE FROM tfc_case WHERE label = 'Case of user2'$$,
    'the owner of a record deletes it, whatever tasks of others are linked to it');
SELECT authenticate_as('user1');
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc u1 only there')
          AND NOT EXISTS (SELECT 1 FROM tasks_links l JOIN tasks t ON t.id = l.tasks_id WHERE t.title = 'tfc u1 only there')
          AND (SELECT string_agg(l.attached_to, ', ') FROM tasks_links l JOIN tasks t ON t.id = l.tasks_id
                WHERE t.title = 'tfc u1 there and elsewhere') = current_setting('tfc.case3'),
    'the task linked only to it stays without links; one with a link left keeps that link');

-- A privileged direct session - the installer, a seed, an import, a module
-- delete - has no user and passes the rule.
RESET ROLE;
DO $$
BEGIN
    PERFORM set_config('request.jwt.claims', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.roles', '', true);
END $$;
UPDATE tasks SET title = 'tfc admin solo, renamed by the installer' WHERE title = 'tfc admin solo';
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc admin solo, renamed by the installer'),
    'a privileged session changes a task it neither created nor is assigned');

-- An administrator without tasks:manage_all deletes a module through the API,
-- whose records carry tasks of others: one with a parent there, one shown
-- there.
INSERT INTO roles (role_name, description) VALUES ('Tfc Admins', 'admin without tasks:manage_all');
INSERT INTO role_permissions (role_id, permission_name) SELECT id, 'admin' FROM roles WHERE role_name = 'Tfc Admins';
INSERT INTO user_roles (user_id, role_id)
SELECT u.id, r.id FROM users u, roles r WHERE u.external_id = 'user1' AND r.role_name = 'Tfc Admins';
INSERT INTO modules (module_name, module_slug, description, view_permission)
VALUES ('Tfc Module', 'tfcmod', 'tasks fixture', 'user:read');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('tfc_deal', 'Deal', 'Deals', (SELECT id FROM modules WHERE module_slug = 'tfcmod'), 'public:read', 'admin');
INSERT INTO entity_attachables (target, attachable) VALUES ('tfc_deal', 'tasks');
INSERT INTO tfc_deal (label) VALUES ('Deal one');
SELECT authenticate_as('user3');
INSERT INTO tasks (title) VALUES ('tfc about the deal');
INSERT INTO tasks_links (tasks_id, attached_to)
SELECT t.id, 'tfc_deal:' || d.id FROM tasks t, tfc_deal d WHERE t.title = 'tfc about the deal';
INSERT INTO tasks (title, attached_to) SELECT 'tfc on the deal', 'tfc_deal:' || id FROM tfc_deal;
SELECT authenticate_as('user1');
SELECT lives_ok($$DELETE FROM modules WHERE module_slug = 'tfcmod'$$,
    'an administrator without tasks:manage_all deletes a module whose records carry tasks of others');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc about the deal')
          AND NOT EXISTS (SELECT 1 FROM tasks_links l JOIN tasks t ON t.id = l.tasks_id WHERE t.title = 'tfc about the deal')
          AND NOT EXISTS (SELECT 1 FROM tasks WHERE title = 'tfc on the deal'),
    'and the task on its record goes with it, while the one shown there stays, without the link');

SELECT * FROM finish();
ROLLBACK;
