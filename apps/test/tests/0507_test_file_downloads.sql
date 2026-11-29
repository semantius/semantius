-- File downloads (0470_tasks_files_comments.sql, FILE DOWNLOADS): the bytes
-- of a file field with a token (get_file_content) and through a signed URL
-- (get_file_url, the computed column <f>_url and get_file), and the headers
-- every download sets. The storage is 0506_test_file_format.sql.
--   PART 1  get_file_content
--   PART 2  get_file_url and common.file_sign
--   PART 3  get_file: the signature, the expiry, the keys
--   PART 4  the headers
--   PART 5  the anonymous role
--   PART 6  <f>_url
--   PART 7  after a delete or a rename
--
-- base64 and sha256 of the files used here:
--   hello  aGVsbG8=  2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824
--   world  d29ybGQ=  486ea46224d1bb4fb680f34f7c9ad96a8f24ec88be73ea8e5a6c65260e9cb8a7
--   abc    YWJj      ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
--
-- Fixture entities use the 'dl' prefix; everything is rolled back.
BEGIN;

SELECT plan(46);

SELECT authenticate_as('user3');

-- The value of one parameter of a signed URL.
CREATE FUNCTION pg_temp.q(p_url text, p_key text) RETURNS text LANGUAGE sql AS $$
    SELECT substring(p_url FROM '[?&]' || p_key || '=([^&]*)')
$$;

-- The URL with one parameter changed.
CREATE FUNCTION pg_temp.alter_url(p_url text, p_key text, p_value text) RETURNS text LANGUAGE sql AS $$
    SELECT regexp_replace(p_url, '([?&]' || p_key || '=)[^&]*', '\1' || p_value)
$$;

-- get_file with the parameters of a URL, as PostgREST passes them.
CREATE FUNCTION pg_temp.fetch(p_url text) RETURNS bytea LANGUAGE sql AS $$
    SELECT public.get_file(pg_temp.q(p_url, 'entity'), pg_temp.q(p_url, 'id'), pg_temp.q(p_url, 'field'),
                           pg_temp.q(p_url, 'v'), pg_temp.q(p_url, 'expires')::bigint,
                           pg_temp.q(p_url, 'kid')::integer, pg_temp.q(p_url, 'sig'))::bytea
$$;

-- The headers the last download set, as one object.
CREATE FUNCTION pg_temp.headers() RETURNS jsonb LANGUAGE sql AS $$
    SELECT jsonb_object_agg(x.key, x.value)
      FROM jsonb_array_elements(current_setting('response.headers')::jsonb) AS e(h)
     CROSS JOIN LATERAL jsonb_each_text(e.h) AS x
$$;

-- A statement run as another role, without pgTAP, which that role cannot
-- reach: its one value, or ERROR and the SQLSTATE it raised.
CREATE FUNCTION pg_temp.as_role(p_role text, p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    v text;
BEGIN
    EXECUTE format('SET LOCAL ROLE %I', p_role);
    EXECUTE p_sql INTO v;
    RESET ROLE;
    RETURN v;
EXCEPTION WHEN OTHERS THEN
    RETURN 'ERROR ' || SQLSTATE;
END $$;

-- The call of get_file for a URL, with its parameters as literals.
CREATE FUNCTION pg_temp.get_file_sql(p_url text) RETURNS text LANGUAGE sql AS $$
    SELECT format('SELECT encode(public.get_file(%L, %L, %L, %L, %s, %s, %L), ''escape'')',
                  pg_temp.q(p_url, 'entity'), pg_temp.q(p_url, 'id'), pg_temp.q(p_url, 'field'),
                  pg_temp.q(p_url, 'v'), pg_temp.q(p_url, 'expires'), pg_temp.q(p_url, 'kid'),
                  pg_temp.q(p_url, 'sig'))
$$;

-- The seconds left until a URL expires.
CREATE FUNCTION pg_temp.left_s(p_url text) RETURNS bigint LANGUAGE sql AS $$
    SELECT pg_temp.q(p_url, 'expires')::bigint - extract(epoch FROM now())::bigint
$$;

INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('dl_doc', 'Doc', 'Docs', 1, 'public:read', 'admin'),
       ('dl_secret', 'Secret', 'Secrets', 1, 'admin', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix)
VALUES ('dl_case', 'Case', 'Cases', 1, 'public:read', 'public:write', 'typeid', 'dlcase');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission, id_type, type_prefix, id_refentity)
VALUES ('dl_bug', 'Bug', 'Bugs', 1, 'public:read', 'public:write', 'is_a', 'dlbug', 'dl_case');
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('dl_doc', 'pdf', 'PDF', 'file', 30),
       ('dl_doc', 'img', 'Image', 'file', 40),
       ('dl_secret', 'pdf', 'PDF', 'file', 30),
       ('dl_case', 'att', 'Attachment', 'file', 30);

INSERT INTO dl_doc (label, pdf)
VALUES ('d1', '{"file_name": "a.txt", "content_type": "text/plain", "note": "kept", "content": "aGVsbG8="}'),
       ('d2', '{}');
INSERT INTO dl_secret (label, pdf) VALUES ('s1', '{"content": "YWJj"}');
INSERT INTO dl_bug (label, att) VALUES ('b1', '{"content": "YWJj"}');

SELECT set_config('dl.d1', (SELECT id::text FROM dl_doc WHERE label = 'd1'), true);
SELECT set_config('dl.d2', (SELECT id::text FROM dl_doc WHERE label = 'd2'), true);
SELECT set_config('dl.s1', (SELECT id::text FROM dl_secret), true);
SELECT set_config('dl.b1', (SELECT id::text FROM dl_bug), true);

-- =====================================================
-- PART 1: get_file_content
-- =====================================================
SELECT authenticate_as('user1');

SELECT is(get_file_content('dl_doc', current_setting('dl.d1'), 'pdf')::bytea, 'hello'::bytea,
    'get_file_content returns the raw bytes of a file the caller can see');

SELECT is(pg_temp.headers(),
    jsonb_build_object(
        'Content-Type', 'text/plain',
        'Content-Disposition', 'attachment; filename*=UTF-8''''a.txt',
        'ETag', '"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"',
        'X-Content-Type-Options', 'nosniff',
        'Content-Security-Policy', 'sandbox',
        'Cache-Control', 'private, no-cache',
        'X-File-Content-Type', 'text/plain'),
    'with the headers of the metadata, the ETag of its sha256, no caching by others, and the type once more for a proxy');

SELECT throws_ok(format($$SELECT get_file_content('dl_secret', %L, 'pdf')$$, current_setting('dl.s1')),
    '42P01', 'File not found',
    'a record the caller cannot see answers 42P01, which PostgREST answers with 404');

SELECT is(
    ARRAY[catch_error_hint(format($$SELECT get_file_content('dl_secret', %L, 'pdf')$$, current_setting('dl.s1'))) ->> 'code',
          catch_error_hint($$SELECT get_file_content('dl_doc', '999999', 'pdf')$$) ->> 'code',
          catch_error_hint(format($$SELECT get_file_content('dl_doc', %L, 'pdf')$$, current_setting('dl.d2'))) ->> 'code',
          catch_error_hint(format($$SELECT get_file_content('dl_doc', %L, 'label')$$, current_setting('dl.d1'))) ->> 'code'],
    ARRAY['90295', '90295', '90295', '90295'],
    'a hidden record, an unknown record, no file and a field that is no file field get the same 90295');

SELECT throws_ok($$SELECT get_file_content('dl_doc', 'abc', 'pdf')$$, '90238', NULL,
    'a malformed id raises 90238, as get_record_by_id does');

SELECT is(get_file_content('dl_bug', current_setting('dl.b1'), 'att')::bytea, 'abc'::bytea,
    'a subtype record''s file of a root field is found through the subtype');

-- =====================================================
-- PART 2: get_file_url and common.file_sign
-- =====================================================
SELECT set_config('dl.url', get_file_url('dl_doc', current_setting('dl.d1'), 'pdf'), true);

SELECT ok(current_setting('dl.url') ~ ('^/rpc/get_file[?]entity=dl_doc&id=' || current_setting('dl.d1')
                                       || '&field=pdf&v=2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824'
                                       || '&expires=[0-9]+&kid=1&sig=[0-9a-f]{64}$'),
    'get_file_url returns the path of get_file with entity, id, field, v, expires, kid and sig');

SELECT is(pg_temp.fetch((SELECT get_file_url(d.pdf ->> 'entity', d.pdf ->> 'id', d.pdf ->> 'field') FROM dl_doc d WHERE label = 'd1'))
          || pg_temp.fetch((SELECT get_file_url(b.att ->> 'entity', b.att ->> 'id', b.att ->> 'field') FROM dl_bug b)),
    'helloabc'::bytea,
    'the entity, id and field a file''s value holds are the arguments of get_file_url, for a subtype record''s root file too');

SELECT ok(get_file_url('dl_secret', current_setting('dl.s1'), 'pdf') IS NULL
          AND get_file_url('dl_doc', '999999', 'pdf') IS NULL
          AND get_file_url('dl_doc', current_setting('dl.d2'), 'pdf') IS NULL,
    'NULL for a hidden record, an unknown record and an empty file field');

SELECT is(ARRAY[pg_temp.left_s(get_file_url('dl_doc', current_setting('dl.d1'), 'pdf')),
                pg_temp.left_s(get_file_url('dl_doc', current_setting('dl.d1'), 'pdf', 0)),
                pg_temp.left_s(get_file_url('dl_doc', current_setting('dl.d1'), 'pdf', 999999))],
    ARRAY[3600, 1, 86400]::bigint[],
    'a URL lasts an hour by default, and expires_in is clamped to 1 second through 24 hours');

SELECT ok(NOT has_function_privilege('semantius_user', 'common.file_sign(text, text, text, bigint)', 'EXECUTE')
          AND NOT has_function_privilege('semantius_anonymous', 'common.file_sign(text, text, text, bigint)', 'EXECUTE'),
    'no request role may execute common.file_sign');

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
UPDATE common.signing_keys SET is_active = FALSE;
SELECT authenticate_as('user1');
SELECT ok(get_file_url('dl_doc', current_setting('dl.d1'), 'pdf') IS NULL,
    'with no active signing key nothing is signed');
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
UPDATE common.signing_keys SET is_active = TRUE;

SELECT is(pg_temp.as_role('semantius_anonymous',
                           format($$SELECT public.get_file_url('dl_doc', %L, 'pdf')$$, current_setting('dl.d1'))),
    'ERROR 42501',
    'a request without a token cannot sign');

-- =====================================================
-- PART 3: get_file: the signature, the expiry, the keys
-- =====================================================
SELECT authenticate_as('user1');

SELECT is(pg_temp.fetch(current_setting('dl.url')), 'hello'::bytea,
    'get_file returns the bytes of a valid URL');

SELECT is(pg_temp.headers() ->> 'ETag' || ' ' || (pg_temp.headers() ->> 'Cache-Control'),
    '"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824" private, max-age='
        || pg_temp.left_s(current_setting('dl.url')),
    'with the ETag, and a browser may cache it until the URL expires');

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT is(pg_temp.as_role('semantius_anonymous', pg_temp.get_file_sql(current_setting('dl.url'))), 'hello',
    'the anonymous role downloads with the URL alone');
SELECT authenticate_as('user1');

SELECT is(
    (SELECT string_agg(a.k, ',' ORDER BY a.k)
       FROM (VALUES ('entity', 'dl_secret'), ('id', current_setting('dl.d2')), ('field', 'img'),
                    ('v', 'aa'), ('expires', '9999999999'), ('kid', '7'), ('sig', repeat('0', 64))) AS a(k, val)
      WHERE catch_error_hint(format('SELECT pg_temp.fetch(%L)', pg_temp.alter_url(current_setting('dl.url'), a.k, a.val)))
            ->> 'code' = '90110'),
    'entity,expires,field,id,kid,sig,v',
    'an altered entity, id, field, v, expires, kid or sig is refused with 90110, an unknown key included');

SELECT throws_ok(format('SELECT pg_temp.fetch(%L)', pg_temp.alter_url(current_setting('dl.url'), 'sig', repeat('0', 64))),
    '42501', 'The download URL is expired or invalid',
    'as 42501, which PostgREST answers with 401 without a token');

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT authenticate_as('user3');
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
SELECT set_config('dl.expired',
    common.file_sign('dl_doc', current_setting('dl.d1'), 'pdf', extract(epoch FROM now())::bigint - 10), true);
SELECT authenticate_as('user1');
SELECT is(catch_error_hint(format('SELECT pg_temp.fetch(%L)', current_setting('dl.expired'))) ->> 'code', '90110',
    'an expired URL is refused');

-- A rotation: the next key signs, the old one still checks what it signed,
-- and deleting it revokes those URLs.
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
INSERT INTO common.signing_keys (key_id) VALUES (2);
UPDATE common.signing_keys SET is_active = FALSE WHERE key_id = 1;
SELECT authenticate_as('user1');
SELECT set_config('dl.url2', get_file_url('dl_doc', current_setting('dl.d1'), 'pdf'), true);

SELECT is(pg_temp.q(current_setting('dl.url2'), 'kid') || ' ' || encode(pg_temp.fetch(current_setting('dl.url')), 'escape'),
    '2 hello',
    'after a rotation the new key signs, and a URL of the inactive key still downloads');

RESET ROLE;
SET LOCAL search_path TO public, pgtap;
DELETE FROM common.signing_keys WHERE key_id = 1;
SELECT authenticate_as('user1');
SELECT is(catch_error_hint(format('SELECT pg_temp.fetch(%L)', current_setting('dl.url'))) ->> 'code', '90110',
    'deleting a key revokes every URL it signed');

SELECT authenticate_as('user3');
UPDATE dl_doc SET pdf = '{"file_name": "a.txt", "content_type": "text/plain", "content": "d29ybGQ="}' WHERE label = 'd1';
SELECT authenticate_as('user1');
SELECT is(pg_temp.fetch(current_setting('dl.url2')), 'world'::bytea,
    'a URL of an older version serves the current file');

SELECT is(pg_temp.fetch(get_file_url('dl_bug', current_setting('dl.b1'), 'att')), 'abc'::bytea,
    'a URL for a subtype record''s root file downloads');

SELECT is(pg_temp.q(get_file_url('dl_bug', current_setting('dl.b1'), 'att'), 'entity'), 'dl_case',
    'and names the entity that owns the field');

-- =====================================================
-- PART 4: the headers
-- =====================================================
SELECT authenticate_as('user3');

CREATE FUNCTION pg_temp.headers_of(p_meta jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
    UPDATE dl_doc SET img = p_meta || '{"content": "YWJj"}' WHERE label = 'd2';
    PERFORM get_file_content('dl_doc', current_setting('dl.d2'), 'img');
    RETURN pg_temp.headers();
END $$;

SELECT is(pg_temp.headers_of('{"file_name": "p.png", "content_type": "image/png"}') ->> 'Content-Disposition',
    'inline; filename*=UTF-8''''p.png',
    'an image an <img> can show is sent inline');

SELECT is(pg_temp.headers_of('{"file_name": "p.svg", "content_type": "image/svg+xml"}') ->> 'Content-Disposition',
    'attachment; filename*=UTF-8''''p.svg',
    'SVG is sent as an attachment, so it does not run in the API''s origin');

SELECT is(pg_temp.headers_of('{"file_name": "a\"b\nü.txt", "content_type": "text/plain; charset=utf-8"}'),
    pg_temp.headers_of('{"file_name": "a\"b\nü.txt", "content_type": "text/plain; charset=utf-8"}')
        || jsonb_build_object('Content-Type', 'text/plain; charset=utf-8',
                              'Content-Disposition', 'attachment; filename*=UTF-8''''a%22b%0A%C3%BC.txt'),
    'a name with a quote, a line break and non-ASCII characters is percent-encoded; a media type keeps its parameters');

SELECT is(pg_temp.headers_of('{"file_name": "x.html", "content_type": "text/html\r\nX-Evil: 1"}') ->> 'Content-Type',
    'application/octet-stream',
    'a malformed media type falls back to application/octet-stream');

SELECT is(pg_temp.headers_of('{"note": 1}') - 'ETag',
    jsonb_build_object(
        'Content-Type', 'application/octet-stream',
        'Content-Disposition', 'attachment; filename*=UTF-8''''img',
        'X-Content-Type-Options', 'nosniff',
        'Content-Security-Policy', 'sandbox',
        'Cache-Control', 'private, no-cache',
        'X-File-Content-Type', 'application/octet-stream'),
    'without file_name and content_type: the field name, application/octet-stream and an attachment; other keys do not reach the headers');

SELECT is((SELECT img -> 'note' FROM dl_doc WHERE label = 'd2'), '1'::jsonb,
    'and are persisted as sent');

-- =====================================================
-- PART 5: the anonymous role
-- =====================================================
RESET ROLE;
SET LOCAL search_path TO public, pgtap;
CREATE ROLE dl_anon_inherit NOLOGIN NOINHERIT;
CREATE ROLE dl_anon_plain NOLOGIN NOINHERIT;
GRANT semantius_anonymous TO dl_anon_inherit WITH INHERIT TRUE;
GRANT semantius_anonymous TO dl_anon_plain;

SELECT ok(has_function_privilege('dl_anon_inherit', 'public.get_file(text, text, text, text, bigint, integer, text)', 'EXECUTE')
          AND NOT has_function_privilege('dl_anon_plain', 'public.get_file(text, text, text, text, bigint, integer, text)', 'EXECUTE'),
    'a NOINHERIT anonymous role may execute get_file when granted semantius_anonymous WITH INHERIT TRUE, and not without');

-- =====================================================
-- PART 6: <f>_url
-- =====================================================
SELECT authenticate_as('user1');

SELECT set_config('dl.furl', (SELECT d.pdf_url FROM dl_doc d WHERE label = 'd1'), true);

SELECT ok(current_setting('dl.furl') ~ '^/rpc/get_file[?]entity=dl_doc&id=[0-9]+&field=pdf&v=486ea4'
          AND NOT EXISTS (SELECT 1 FROM dl_doc d WHERE to_jsonb(d) ? 'pdf_url'),
    '<f>_url is a computed column: returned when selected by name, not with select=*');

SELECT is(pg_temp.fetch(current_setting('dl.furl')), 'world'::bytea,
    'get_file accepts the URL it returns');

SELECT ok((SELECT d.pdf_url IS NULL FROM dl_doc d WHERE label = 'd2'),
    'NULL for an empty file field');

SELECT ok(pdf_url(jsonb_populate_record(NULL::dl_secret,
                  jsonb_build_object('id', current_setting('dl.s1')::bigint, 'pdf', '{"sha256": "x"}'::jsonb))) IS NULL,
    'NULL for a row a caller builds for a record it cannot see');

SELECT ok((pg_temp.q(current_setting('dl.furl'), 'expires')::bigint - 300) % 600 = 0
          AND pg_temp.left_s(current_setting('dl.furl')) BETWEEN 300 AND 900,
    'it expires 5 minutes after the next 10-minute mark: every select in one window returns one URL, valid 5 to 15 minutes');

SELECT authenticate_as('user3');
UPDATE dl_doc SET pdf = '{"content": "YWJj"}' WHERE label = 'd1';
SELECT authenticate_as('user1');
SELECT isnt((SELECT d.pdf_url FROM dl_doc d WHERE label = 'd1'), current_setting('dl.furl'),
    'a replaced file gets a new URL');

SELECT is(pg_temp.fetch((SELECT b.att_url FROM dl_bug b)), 'abc'::bytea,
    'a subtype''s inherited file field has its <f>_url');

SELECT is((SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
             FROM pg_proc p WHERE p.proname LIKE '%\_url' AND p.pronamespace = 'public'::regnamespace
              AND p.proargtypes[0] IN ('public.dl_doc'::regtype, 'public.dl_bug'::regtype)),
    'att_url(dl_bug), img_url(dl_doc), pdf_url(dl_doc)',
    'every file field of a record has one, created with the field');

-- =====================================================
-- PART 7: after a delete or a rename
-- =====================================================
SELECT authenticate_as('user3');
SELECT set_config('dl.img', get_file_url('dl_doc', current_setting('dl.d2'), 'img'), true);
UPDATE dl_doc SET img = '{}' WHERE label = 'd2';
SELECT is(catch_error_hint(format('SELECT pg_temp.fetch(%L)', current_setting('dl.img'))) ->> 'code', '90295',
    'a URL of a file removed since answers 90295');

INSERT INTO dl_doc (label, pdf) VALUES ('d3', '{"content": "YWJj"}');
SELECT set_config('dl.d3', get_file_url('dl_doc', (SELECT id::text FROM dl_doc WHERE label = 'd3'), 'pdf'), true);
DELETE FROM dl_doc WHERE label = 'd3';
SELECT is(catch_error_hint(format('SELECT pg_temp.fetch(%L)', current_setting('dl.d3'))) ->> 'code', '90295',
    'a URL of a record deleted since answers 90295');

-- A file field and an entity are renamed only while they store no file
-- (90299, 0506_test_file_format.sql), so no URL outlives a rename with a file
-- behind it.
UPDATE dl_doc SET pdf = '{}';
UPDATE fields SET field_name = 'paper' WHERE table_name = 'dl_doc' AND field_name = 'pdf';

SELECT ok(to_regprocedure('public.paper_url(public.dl_doc)') IS NOT NULL
          AND to_regprocedure('public.pdf_url(public.dl_doc)') IS NULL,
    'a field rename rebuilds <f>_url under the new name');

DELETE FROM fields WHERE table_name = 'dl_doc' AND field_name = 'img';
SELECT ok(to_regprocedure('public.img_url(public.dl_doc)') IS NULL,
    '<f>_url goes with its field');

UPDATE entities SET table_name = 'dl_paper' WHERE table_name = 'dl_doc';
UPDATE dl_paper SET paper = '{"content": "YWJj"}' WHERE label = 'd1';

SELECT is(pg_temp.q((SELECT d.paper_url FROM dl_paper d WHERE label = 'd1'), 'entity'), 'dl_paper',
    'an entity rename rebuilds <f>_url, which signs for the new name');

INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('dl_paper', 'paper_url', 'Paper URL', 'text', 50);
SELECT ok(to_regprocedure('public.paper_url(public.dl_paper)') IS NULL,
    'a real column named <f>_url wins: no function is generated for it');

SELECT is((SELECT count(*)::int FROM audit_ddl_logs WHERE object_identity ~ '_url[(](public[.])?dl_'), 0,
    'the rebuilds of <f>_url leave no row in the DDL audit');

SELECT * FROM finish();
ROLLBACK;
