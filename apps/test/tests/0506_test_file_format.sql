-- File fields (0160_dd_functions.sql, FILE FIELDS): the table <t>_blobs and
-- the trigger e_file_blobs, what a write of a file field does, who may write
-- and read the bytes, how the bytes follow the record, and when the field and
-- the entity may be renamed or deleted. The downloads are
-- 0507_test_file_downloads.sql.
--   PART 1  the table and the trigger come with the first file field
--   PART 2  writing a file field
--   PART 3  a rule that writes the key, required, no default
--   PART 4  rights
--   PART 5  upserts and the check at commit
--   PART 6  lifecycle: record, field, entity, TRUNCATE
--   PART 7  families: is_a, has_a, the root's dispatch, the managed flip
--   PART 8  refusals: format changes, names, computed fields, unmanaged
--   PART 9  no bytes in the record
--
-- The foreign key of <t>_blobs and zz_blob_check are deferred, and this file
-- rolls back: a check is asserted by setting its constraint IMMEDIATE, which
-- runs the pending checks at once, as 0340_test_permission_name_key.sql does.
--
-- base64 and sha256 of the files used here:
--   hello  aGVsbG8=  2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824
--   world  d29ybGQ=  486ea46224d1bb4fb680f34f7c9ad96a8f24ec88be73ea8e5a6c65260e9cb8a7
--   abc    YWJj      ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
--   (none) ""        e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
--
-- Fixture entities use the 'ff' prefix; everything is rolled back.
BEGIN;

SELECT plan(81);

-- The arguments of a table's e_file_blobs trigger, comma-separated.
CREATE FUNCTION pg_temp.blob_args(p_rel regclass) RETURNS text LANGUAGE sql AS $$
    SELECT replace(encode(tgargs, 'escape'), '\000', ',')
      FROM pg_trigger WHERE tgrelid = p_rel AND tgname = 'e_file_blobs'
$$;

-- The generated objects of a blob table, by name.
CREATE FUNCTION pg_temp.blob_objects(p_rel regclass) RETURNS text LANGUAGE sql AS $$
    SELECT string_agg(x, ', ' ORDER BY x)
      FROM (SELECT c.relname::text FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid WHERE i.indrelid = p_rel
            UNION ALL
            SELECT conname::text FROM pg_constraint WHERE conrelid = p_rel AND contype = 'f'
            UNION ALL
            SELECT polname::text FROM pg_policy WHERE polrelid = p_rel
            UNION ALL
            SELECT tgname::text FROM pg_trigger WHERE tgrelid = p_rel AND NOT tgisinternal) s(x)
$$;

SELECT authenticate_as('user3');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, audit_log)
VALUES ('ff_doc', 'Doc', 'Docs', 1, 'public:read', 'admin', TRUE);

-- =====================================================
-- PART 1: the table and the trigger come with the first file field
-- =====================================================
SELECT ok(to_regclass('public.ff_doc_blobs') IS NULL,
    'an entity without file fields has no blob table');

INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('ff_doc', 'pdf', 'PDF', 'file', 30);

SELECT is(pg_temp.blob_objects('public.ff_doc_blobs'),
    'ff_doc_blobs_key, ff_doc_blobs_pkey, ff_doc_blobs_record_id_fkey, ff_doc_blobs_select_policy, zz_blob_check',
    'the first file field creates ff_doc_blobs with its key, unique index, foreign key, policy and check');

SELECT is(pg_temp.blob_args('public.ff_doc'), 'id,pdf,',
    'and e_file_blobs on the entity, with the key column and the file field');

INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('ff_doc', 'scan', 'Scan', 'file', 40),
       ('ff_doc', 'code', 'Code', 'text', 50);
UPDATE fields SET unique_value = TRUE WHERE table_name = 'ff_doc' AND field_name = 'code';

SELECT is(pg_temp.blob_args('public.ff_doc'), 'id,pdf,scan,',
    'a second file field shares the table, and e_file_blobs takes both');

SELECT ok((SELECT relrowsecurity FROM pg_class WHERE oid = 'public.ff_doc_blobs'::regclass)
          AND has_table_privilege('semantius_user', 'public.ff_doc_blobs', 'SELECT')
          AND NOT has_table_privilege('semantius_user', 'public.ff_doc_blobs', 'INSERT')
          AND NOT has_table_privilege('semantius_user', 'public.ff_doc_blobs', 'UPDATE')
          AND NOT has_table_privilege('semantius_user', 'public.ff_doc_blobs', 'DELETE'),
    'the blob table has row security, and the request role may only select it');

SELECT is((SELECT string_agg(column_name || ' ' || is_generated, ', ' ORDER BY ordinal_position)
             FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = 'ff_doc_blobs'),
    'id ALWAYS, record_id NEVER, field_name NEVER, content NEVER, size ALWAYS, sha256 ALWAYS',
    'id, size and sha256 are generated');

SELECT is((SELECT string_agg(attname, ', ' ORDER BY attnum) FROM pg_attribute
            WHERE attrelid = 'public.ff_doc_blobs'::regclass AND attgenerated = 's'),
    'id, size, sha256',
    'and stored: a key cannot be virtual, and a virtual sha256 would hash on every read');

-- =====================================================
-- PART 2: writing a file field
-- =====================================================
INSERT INTO ff_doc (label, code, pdf)
VALUES ('d1', 'C1', '{"file_name": "a.txt", "content_type": "text/plain", "note": "kept",
                      "size": 99, "sha256": "bogus", "entity": "other", "id": "0", "field": "other",
                      "content": "aGVsbG8="}');

SELECT is((SELECT pdf FROM ff_doc WHERE label = 'd1'),
    (SELECT jsonb_build_object('entity', 'ff_doc', 'id', id::text, 'field', 'pdf') FROM ff_doc WHERE label = 'd1')
    || '{"file_name": "a.txt", "content_type": "text/plain", "note": "kept", "size": 5,
         "sha256": "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"}'::jsonb,
    'the field keeps every key sent but content, with the size and sha256 of the stored bytes and the entity, id and field of the file in place of the client''s');

-- The stored value, which the writes below that send the file back keep.
SELECT set_config('ff.d1pdf', (SELECT pdf::text FROM ff_doc WHERE label = 'd1'), true);

SELECT is((SELECT encode(b.content, 'escape') || '|' || b.size || '|' || b.sha256 FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id
            WHERE d.label = 'd1' AND b.field_name = 'pdf'),
    'hello|5|2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
    'the bytes are in ff_doc_blobs, one row for the record and field');

SELECT is((SELECT scan FROM ff_doc WHERE label = 'd1'), '{}'::jsonb,
    'a file field left out of the insert is {} and has no file');

-- A file stored before its value carried entity, id and field, made here by
-- taking the three off with e_file_blobs disabled.
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
ALTER TABLE ff_doc DISABLE TRIGGER e_file_blobs;
UPDATE ff_doc SET pdf = pdf - ARRAY['entity', 'id', 'field'] WHERE label = 'd1';
ALTER TABLE ff_doc ENABLE TRIGGER e_file_blobs;
SELECT authenticate_as('user3');

UPDATE ff_doc SET label = 'd1' WHERE label = 'd1';
SELECT is((SELECT pdf ->> 'sha256' FROM ff_doc WHERE label = 'd1'),
    '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
    'an update that leaves the field out keeps the file');

SELECT is((SELECT pdf FROM ff_doc WHERE label = 'd1'), current_setting('ff.d1pdf')::jsonb,
    'and fills in the entity, id and field of a file stored without them');

UPDATE ff_doc SET pdf = pdf WHERE label = 'd1';
SELECT is((SELECT count(*)::int FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id
            WHERE d.label = 'd1' AND b.field_name = 'pdf' AND b.content = 'hello'::bytea
              AND d.pdf ->> 'note' = 'kept'),
    1,
    'an update that sends the field back as stored keeps bytes and metadata');

UPDATE ff_doc SET pdf = (pdf - ARRAY['entity', 'id']) || '{"field": "other"}' WHERE label = 'd1';
SELECT is((SELECT pdf FROM ff_doc WHERE label = 'd1'), current_setting('ff.d1pdf')::jsonb,
    'the stored file sent back without its entity and id, or with another field, is not refused for missing content, and the three are written again');

SELECT throws_ok($$UPDATE ff_doc SET pdf = '{"file_name": "b.txt"}' WHERE label = 'd1'$$,
    '90294', NULL,
    'metadata without content is refused: stored metadata belongs to stored bytes');

SELECT throws_ok($$UPDATE ff_doc SET pdf = '"a.txt"' WHERE label = 'd1'$$,
    '90294', NULL,
    'a value that is not an object is refused');

SELECT throws_ok($$UPDATE ff_doc SET pdf = '{"content": "not base64!"}' WHERE label = 'd1'$$,
    '22023', NULL,
    'content that is not base64 is refused by decode');

UPDATE ff_doc SET pdf = '{"content": "d29ybGQ="}', scan = '{"file_name": "s.png", "content": ""}' WHERE label = 'd1';
SELECT is((SELECT string_agg(b.field_name || ' ' || b.size, ', ' ORDER BY b.field_name)
             FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id WHERE d.label = 'd1'),
    'pdf 5, scan 0',
    'two file fields in one write, one of them a file of no bytes');

SELECT is((SELECT pdf - ARRAY['entity', 'id', 'field'] FROM ff_doc WHERE label = 'd1'),
    '{"size": 5, "sha256": "486ea46224d1bb4fb680f34f7c9ad96a8f24ec88be73ea8e5a6c65260e9cb8a7"}'::jsonb,
    'a new file replaces the metadata as well: only what was sent with it is kept');

UPDATE ff_doc SET scan = '{}' WHERE label = 'd1';
SELECT ok(NOT EXISTS (SELECT 1 FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id
                       WHERE d.label = 'd1' AND b.field_name = 'scan'),
    'setting a file field to {} removes its file');

-- A file replaced by one of the same name and size changes the record.
UPDATE ff_doc SET pdf = '{"file_name": "a.txt", "content": "aGVsbG8="}' WHERE label = 'd1';
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
ALTER TABLE ff_doc DISABLE TRIGGER update_ff_doc_updated_at;
UPDATE ff_doc SET updated_at = '2020-01-01 00:00:00+00' WHERE label = 'd1';
ALTER TABLE ff_doc ENABLE TRIGGER update_ff_doc_updated_at;
SELECT authenticate_as('user3');
UPDATE ff_doc SET pdf = '{"file_name": "a.txt", "content": "d29ybGQ="}' WHERE label = 'd1';

SELECT is((SELECT (pdf ->> 'sha256') || ' ' || (updated_at > '2020-01-01 00:00:00+00') FROM ff_doc WHERE label = 'd1'),
    '486ea46224d1bb4fb680f34f7c9ad96a8f24ec88be73ea8e5a6c65260e9cb8a7 true',
    'a file replaced by one of the same name and size changes sha256 and updated_at');

SELECT ok(EXISTS (SELECT 1 FROM audit_record_logs
                   WHERE table_name = 'ff_doc' AND op = 'UPDATE'
                     AND record -> 'pdf' ->> 'sha256' = '486ea46224d1bb4fb680f34f7c9ad96a8f24ec88be73ea8e5a6c65260e9cb8a7'
                     AND old_record -> 'pdf' ->> 'sha256' = '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824'),
    'and the audit log records the change');

-- =====================================================
-- PART 3: a rule that writes the key, required, no default
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      id_type, computed_fields)
VALUES ('ff_keyed', 'Keyed', 'Keyeds', 1, 'public:read', 'admin', 'text',
        '[{"name": "id", "jsonlogic": {"cat": ["k-", {"var": "label"}]}}]');
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('ff_keyed', 'doc', 'Doc', 'file', 30);
INSERT INTO ff_keyed (label, doc) VALUES ('one', '{"content": "YWJj"}');

SELECT is((SELECT record_id FROM ff_keyed_blobs), 'k-one',
    'a rule that writes the key on insert: the bytes are stored under the key the rule leaves');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('ff_req', 'Req', 'Reqs', 1, 'public:read', 'admin');
INSERT INTO fields (table_name, field_name, title, format, field_order, input_type)
VALUES ('ff_req', 'doc', 'Doc', 'file', 30, 'required');

SELECT throws_ok($$INSERT INTO ff_req (label) VALUES ('none')$$, '90258', NULL,
    'a required file field refuses a record without a file');

SELECT lives_ok($$INSERT INTO ff_req (label, doc) VALUES ('one', '{"content": "YWJj"}')$$,
    'and takes one with a file');

SELECT throws_ok($$UPDATE ff_req SET doc = '{}'$$, '90258', NULL,
    'and refuses removing it');

SELECT throws_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, field_order, default_value)
      VALUES ('ff_req', 'other', 'Other', 'file', 40, '{"file_name": "x.txt"}')$$,
    '90294', NULL,
    'a file field cannot have a default: it would be metadata without the file');

SELECT throws_ok($$UPDATE fields SET default_value = '{"file_name": "x.txt"}' WHERE table_name = 'ff_req' AND field_name = 'doc'$$,
    '90294', NULL,
    'nor be given one later');

-- =====================================================
-- PART 4: rights
-- =====================================================
INSERT INTO ff_doc (label, code, pdf) VALUES ('d2', 'C2', '{"content": "YWJj"}');

SELECT authenticate_as('user1');

UPDATE ff_doc SET pdf = '{"content": "aGVsbG8="}' WHERE label = 'd2';
SELECT is((SELECT b.content FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id WHERE d.label = 'd2'),
    'abc'::bytea,
    'a caller whose update the record''s policy refuses changes no bytes');

SELECT throws_ok($$INSERT INTO ff_doc (label, pdf) VALUES ('d3', '{"content": "aGVsbG8="}')$$, '42501', NULL,
    'a caller who may not insert the record stores no bytes either');

SELECT is((SELECT count(*)::int FROM ff_doc_blobs), 2,
    'a caller sees the blob rows of the records it sees');

SELECT throws_ok($$INSERT INTO ff_doc_blobs (record_id, field_name, content) VALUES (1, 'pdf', 'x')$$, '42501', NULL,
    'no request role writes a blob table directly');

SELECT authenticate_as('user3');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission,
                      validation_rules)
VALUES ('ff_locked', 'Locked', 'Lockeds', 1, 'admin', 'admin',
        '[{"code": "99001", "message": "locked", "jsonlogic": {"!=": [{"var": "$old.label"}, "locked"]}}]');
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('ff_locked', 'doc', 'Doc', 'file', 30);
INSERT INTO ff_locked (label, doc) VALUES ('locked', '{"content": "YWJj"}');

SELECT throws_ok($$UPDATE ff_locked SET doc = '{"content": "aGVsbG8="}'$$, '99001', NULL,
    'an update the record''s rules refuse is refused with its bytes');

SELECT is((SELECT content FROM ff_locked_blobs), 'abc'::bytea,
    'and the stored file stays');

SELECT authenticate_as('user1');
SELECT is((SELECT count(*)::int FROM ff_locked_blobs), 0,
    'a caller who cannot see a record sees none of its blob rows');
SELECT authenticate_as('user3');

-- =====================================================
-- PART 5: upserts and the check at commit
-- =====================================================
INSERT INTO ff_doc (id, label, pdf)
SELECT id, 'd2', '{"content": "aGVsbG8="}' FROM ff_doc WHERE label = 'd2'
ON CONFLICT (id) DO UPDATE SET pdf = EXCLUDED.pdf;

SELECT is((SELECT encode(b.content, 'escape') || ' ' || (d.pdf ->> 'size') FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id
            WHERE d.label = 'd2'),
    'hello 5',
    'an upsert that conflicts on the key stores the file in its update');

INSERT INTO ff_doc (id, label, pdf)
SELECT id, 'd2', '{"content": "YWJj"}' FROM ff_doc WHERE label = 'd2'
ON CONFLICT DO NOTHING;

SELECT is((SELECT b.content FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id WHERE d.label = 'd2'),
    'hello'::bytea,
    'ON CONFLICT DO NOTHING stores nothing');

INSERT INTO ff_doc (label, code, pdf) VALUES ('d9', 'C2', '{"content": "YWJj"}') ON CONFLICT DO NOTHING;
SELECT is((SELECT count(*)::int FROM ff_doc_blobs), 2,
    'an insert that conflicts on a unique field stores nothing for a record that is never inserted');

SELECT lives_ok(
    $$INSERT INTO ff_doc (id, label, pdf)
      SELECT id, 'd2b', pdf FROM ff_doc WHERE label = 'd2'
      ON CONFLICT (id) DO UPDATE SET label = EXCLUDED.label, pdf = EXCLUDED.pdf$$,
    'an upsert that sends the stored metadata back is not refused for its missing content');

SELECT is((SELECT b.content FROM ff_doc_blobs b JOIN ff_doc d ON d.id = b.record_id WHERE d.label = 'd2b'),
    'hello'::bytea,
    'and keeps the file');

SELECT throws_ok($$INSERT INTO ff_doc (label, code, pdf) VALUES ('d9', 'C2', '{"content": "YWJj"}')$$, '23505', NULL,
    'a plain insert that conflicts fails on the constraint');

-- A stored file that is not the one its record names, as a concurrent insert
-- can leave behind (pgdocker/pg-file-race.sh), is refused at commit.
CREATE FUNCTION pg_temp.mismatch() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    UPDATE ff_doc_blobs SET content = 'other' WHERE field_name = 'pdf'
       AND record_id = (SELECT id FROM ff_doc WHERE label = 'd2b');
    SET CONSTRAINTS public.zz_blob_check IMMEDIATE;
END $$;
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT throws_ok($$SELECT pg_temp.mismatch()$$, '90291', NULL,
    'zz_blob_check refuses a stored file whose sha256 differs from its record''s (90291)');
SET CONSTRAINTS ALL DEFERRED;

SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$,
    'the files written so far pass their foreign key and zz_blob_check');
SET CONSTRAINTS ALL DEFERRED;
SELECT authenticate_as('user3');

-- =====================================================
-- PART 6: lifecycle: record, field, entity, TRUNCATE
-- =====================================================
INSERT INTO ff_doc (label, pdf, scan) VALUES ('d4', '{"content": "YWJj"}', '{"content": "aGVsbG8="}');
DELETE FROM ff_doc WHERE label = 'd2b';
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT is((SELECT count(*)::int FROM ff_doc_blobs b WHERE NOT EXISTS (SELECT 1 FROM ff_doc d WHERE d.id = b.record_id)), 0,
    'a deleted record''s files go with it');
SELECT authenticate_as('user3');

SELECT throws_ok($$UPDATE fields SET field_name = 'scan2' WHERE table_name = 'ff_doc' AND field_name = 'scan'$$,
    '90299', NULL,
    'a file field cannot be renamed while files are stored in it: each stored value names its field');

UPDATE ff_doc SET scan = '{}' WHERE label = 'd4';
UPDATE fields SET field_name = 'scan2' WHERE table_name = 'ff_doc' AND field_name = 'scan';
SELECT is(pg_temp.blob_args('public.ff_doc'), 'id,pdf,scan2,',
    'it is renamed once it holds no file, and e_file_blobs is rebuilt with it');

UPDATE ff_doc SET scan2 = '{"content": "aGVsbG8="}' WHERE label = 'd4';
SELECT is((SELECT scan2 ->> 'field' FROM ff_doc WHERE label = 'd4'), 'scan2',
    'a file stored after the rename names the new field');

DELETE FROM fields WHERE table_name = 'ff_doc' AND field_name = 'scan2';
SELECT is((SELECT string_agg(DISTINCT field_name, ', ') FROM ff_doc_blobs), 'pdf',
    'a deleted file field''s files go with it');
SELECT is(pg_temp.blob_args('public.ff_doc'), 'id,pdf,',
    'and e_file_blobs keeps the other file fields');

SELECT throws_ok($$UPDATE entities SET table_name = 'ff_paper' WHERE table_name = 'ff_doc'$$,
    '90299', NULL,
    'an entity cannot be renamed while files are stored in it: each stored value names its entity');

UPDATE ff_doc SET pdf = '{}';
UPDATE entities SET table_name = 'ff_paper' WHERE table_name = 'ff_doc';
SELECT is(pg_temp.blob_objects('public.ff_paper_blobs'),
    'ff_paper_blobs_key, ff_paper_blobs_pkey, ff_paper_blobs_record_id_fkey, ff_paper_blobs_select_policy, zz_blob_check',
    'an entity rename renames the blob table, its indexes, foreign key and policy');
-- PostgreSQL 18 keeps NOT NULL as named constraints; 17 and earlier have none.
SELECT is((SELECT string_agg(conname, ', ' ORDER BY conname) FROM pg_constraint
            WHERE conrelid = 'public.ff_paper_blobs'::regclass AND contype = 'n'),
    CASE WHEN current_setting('server_version_num')::int >= 180000
         THEN 'ff_paper_blobs_content_not_null, ff_paper_blobs_field_name_not_null, ff_paper_blobs_id_not_null, ff_paper_blobs_record_id_not_null'
    END,
    'and its NOT NULL constraints');
SELECT ok(to_regclass('public.ff_doc_blobs') IS NULL AND pg_temp.blob_args('public.ff_paper') = 'id,pdf,',
    'the old name is gone, and e_file_blobs keeps its fixed name');

INSERT INTO ff_paper (label, pdf) VALUES ('d5', '{"content": "aGk="}');
SELECT is((SELECT pdf ->> 'entity' FROM ff_paper WHERE label = 'd5'), 'ff_paper',
    'a file stored after the rename names the new entity');
SELECT lives_ok($$INSERT INTO ff_paper (label, pdf) VALUES ('d6', '{"content": "aGk="}')$$,
    'a renamed entity takes new files');

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT throws_ok($$TRUNCATE ff_paper$$, '0A000', NULL,
    'TRUNCATE of the entity alone is refused while its blob table references it');
SET CONSTRAINTS ALL IMMEDIATE;
SELECT lives_ok($$TRUNCATE ff_paper, ff_paper_blobs$$,
    'TRUNCATE that names both empties both');
SET CONSTRAINTS ALL DEFERRED;
SELECT authenticate_as('user3');

INSERT INTO ff_paper (label, pdf) VALUES ('d7', '{"content": "aGk="}');
DELETE FROM fields WHERE table_name = 'ff_paper' AND field_name = 'pdf';
SELECT ok(to_regclass('public.ff_paper_blobs') IS NULL
          AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.ff_paper'::regclass AND tgname = 'e_file_blobs'),
    'the last file field takes the blob table and e_file_blobs with it, in the transaction that wrote a file');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('ff_tmp', 'Tmp', 'Tmps', 1, 'public:read', 'admin');
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_tmp', 'doc', 'Doc', 'file', 30);
INSERT INTO ff_tmp (label, doc) VALUES ('t1', '{"content": "aGk="}');
DELETE FROM entities WHERE table_name = 'ff_tmp';
SELECT ok(to_regclass('public.ff_tmp_blobs') IS NULL AND to_regclass('public.ff_tmp') IS NULL,
    'a dropped entity takes its blob table with it');

-- =====================================================
-- PART 7: families: is_a, has_a, the root's dispatch, the managed flip
-- =====================================================
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('ff_case', 'Case', 'Cases', 1, 'public:read', 'public:write', 'typeid', 'ffcase');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('ff_bug', 'Bug', 'Bugs', 1, 'public:read', 'admin', 'is_a', 'ffbug', 'ff_case');
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('ff_case', 'att', 'Attachment', 'file', 30),
       ('ff_bug', 'shot', 'Screenshot', 'file', 30);

SELECT is(pg_temp.blob_args('public.ff_case') || ' ' || pg_temp.blob_args('public.ff_bug_ext'),
    'id,att, id,shot,',
    'an is_a subtype''s own file field has its own blob table and trigger, on its _ext table');

INSERT INTO ff_bug (label, att, shot) VALUES ('b1', '{"content": "YWJj"}', '{"content": "aGVsbG8="}');

SELECT is((SELECT (att - ARRAY['sha256', 'id'])::text || ' ' || (shot - ARRAY['sha256', 'id'])::text || ' '
                   || (att ->> 'id' = id AND shot ->> 'id' = id)::text
             FROM ff_bug WHERE label = 'b1'),
    '{"size": 3, "field": "att", "entity": "ff_case"} {"size": 5, "field": "shot", "entity": "ff_bug"} true',
    'a write through the view stores the root''s and the subtype''s files, each naming the entity that owns its field');

SELECT is((SELECT encode((SELECT content FROM ff_case_blobs WHERE record_id = b.id), 'escape') || ' ' ||
                  encode((SELECT content FROM ff_bug_blobs WHERE record_id = b.id), 'escape')
             FROM ff_bug b WHERE label = 'b1'),
    'abc hello',
    'each in the blob table of the entity that owns the field');

UPDATE ff_case SET att = '{"content": "aGk="}' WHERE label = 'b1';
SELECT is((SELECT encode((SELECT content FROM ff_case_blobs WHERE record_id = b.id), 'escape') || ' ' || (b.att ->> 'size')
             FROM ff_bug b WHERE label = 'b1'),
    'hi 2',
    'a write on the is_a root for a subtype record stores the root''s file');

SELECT authenticate_as('user2');
UPDATE ff_bug SET shot = '{"content": "aGk="}' WHERE label = 'b1';
SELECT authenticate_as('user3');
SELECT is((SELECT content FROM ff_bug_blobs), 'hello'::bytea,
    'a level the write routine cannot lock stores nothing');

SELECT lives_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_case', 'note', 'Note', 'text', 40)$$,
    'a field change in a family with file fields and their <f>_url is not refused (90256)');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('ff_person', 'Person', 'People', 1, 'public:read', 'public:write', 'typeid', 'ffper');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, id_refentity)
VALUES ('ff_staff', 'Staff', 'Staff', 1, 'public:read', 'public:write', 'has_a', 'ff_person');
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_staff', 'badge', 'Badge', 'file', 30);
INSERT INTO ff_staff (label, badge) VALUES ('s1', '{"file_name": "badge.png", "content": "YWJj"}');

SELECT is((SELECT encode((SELECT content FROM ff_staff_blobs WHERE record_id = s.id), 'escape') || ' ' || (s.badge ->> 'file_name')
             FROM ff_staff s WHERE label = 's1'),
    'abc badge.png',
    'a has_a extension''s file field, written through its view');

SELECT is((SELECT confrelid::regclass::text FROM pg_constraint WHERE conname = 'ff_staff_blobs_record_id_fkey'),
    'ff_staff_ext',
    'and its blob table references the extension''s part of the record');

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, managed)
VALUES ('ff_flip', 'Flip', 'Flips', 1, 'public:read', 'admin', FALSE);
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_flip', 'doc', 'Doc', 'file', 30);
SELECT ok(to_regclass('public.ff_flip_blobs') IS NULL,
    'an unmanaged entity''s file field gets no blob table');
UPDATE entities SET managed = TRUE WHERE table_name = 'ff_flip';
SELECT ok(to_regclass('public.ff_flip_blobs') IS NOT NULL AND pg_temp.blob_args('public.ff_flip') = 'id,doc,',
    'the flip to managed creates the blob table and e_file_blobs');

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
CREATE TABLE public.ff_adopt (
    id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    label TEXT NOT NULL DEFAULT '',
    doc JSONB NOT NULL DEFAULT '{}',
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
INSERT INTO ff_adopt (label, doc) VALUES ('a1', '{"file_name": "x.txt"}');
-- Adoption runs as the data dictionary's owner, which has to own the table, as in
-- 0435_test_entity_id_types.sql.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'semantius_owner') THEN
        ALTER TABLE public.ff_adopt OWNER TO semantius_owner;
        ALTER SEQUENCE public.ff_adopt_id_seq OWNER TO semantius_owner;
    END IF;
END $$;
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, managed)
VALUES ('ff_adopt', 'Adopt', 'Adopts', 1, 'public:read', 'admin', FALSE);
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_adopt', 'doc', 'Doc', 'file', 30);
SELECT throws_ok($$UPDATE entities SET managed = TRUE WHERE table_name = 'ff_adopt'$$, '90296', NULL,
    'a managed flip that adopts a table whose file column holds values is refused: their files are not stored');
SELECT authenticate_as('user3');

-- =====================================================
-- PART 8: refusals: format changes, names, computed fields, unmanaged
-- =====================================================
INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_req', 'meta', 'Meta', 'json', 50);

SELECT throws_ok($$UPDATE fields SET format = 'json' WHERE table_name = 'ff_req' AND field_name = 'doc'$$, '90290', NULL,
    'a file field cannot become json: its bytes would stay behind');
SELECT throws_ok($$UPDATE fields SET format = 'file' WHERE table_name = 'ff_req' AND field_name = 'meta'$$, '90290', NULL,
    'a json field cannot become a file field: it would hold metadata without bytes');

SELECT throws_ok(
    $$INSERT INTO entities (table_name, singular_label, plural_label, module_id) VALUES ('ff_x_blobs', 'X', 'Xs', 1)$$,
    '90292', NULL,
    'an entity named <x>_blobs is refused: it is the name of a blob table');
SELECT throws_ok($$UPDATE entities SET table_name = 'ff_req_blobs' WHERE table_name = 'ff_req'$$, '90292', NULL,
    'and so is a rename to one');

SELECT throws_ok(
    $$UPDATE entities SET computed_fields = '[{"name": "doc", "jsonlogic": {"var": "meta"}}]' WHERE table_name = 'ff_req'$$,
    '90293', NULL,
    'a computed field cannot write a file field');
SELECT throws_ok(
    $$UPDATE entities SET computed_fields = '[{"name": "att", "jsonlogic": {"var": "label"}}]' WHERE table_name = 'ff_bug'$$,
    '90293', NULL,
    'nor can a subtype''s rule write its root''s file field');

UPDATE entities SET computed_fields = '[{"name": "later", "jsonlogic": {"var": "label"}}]' WHERE table_name = 'ff_req';
SELECT throws_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_req', 'later', 'Later', 'file', 60)$$,
    '90293', NULL,
    'a file field cannot be created that a computed rule already names');
UPDATE entities SET computed_fields = '[{"name": "later2", "jsonlogic": {"var": "label"}}]' WHERE table_name = 'ff_bug';
SELECT throws_ok(
    $$INSERT INTO fields (table_name, field_name, title, format, field_order) VALUES ('ff_case', 'later2', 'Later', 'file', 60)$$,
    '90293', NULL,
    'nor one on a root that a subtype''s rule names');

SELECT throws_ok($$UPDATE entities SET managed = FALSE WHERE table_name = 'ff_req'$$, '90296', NULL,
    'an entity with file fields cannot become unmanaged');

-- =====================================================
-- PART 9: no bytes in the record
-- =====================================================
SELECT ok((SELECT NOT (r -> 'shot' ? 'content') AND r::text NOT LIKE '%aGVsbG8=%'
             FROM (SELECT get_record_by_id('ff_bug', id::text) AS r FROM ff_bug WHERE label = 'b1') s),
    'a record read whole holds the file''s metadata and not its bytes');

SELECT ok(NOT EXISTS (SELECT 1 FROM audit_record_logs
                       WHERE table_name IN ('ff_doc', 'ff_paper')
                         AND (coalesce(record::text, '') LIKE '%aGVsbG8=%' OR coalesce(old_record::text, '') LIKE '%aGVsbG8=%'
                              OR coalesce(record::text, '') LIKE '%"content"%')),
    'the audit log never holds a file''s bytes');

SELECT * FROM finish();
ROLLBACK;
