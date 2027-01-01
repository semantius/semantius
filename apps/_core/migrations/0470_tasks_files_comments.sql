-- =====================================================
-- TASKS, FILES AND COMMENTS: what metadata does not say
-- =====================================================
-- The entities are 0460_tasks_files_comments.jsonc. Here: the size of a
-- file, which the database keeps, a user's open tasks, and the downloads of
-- the files of every file field.

-- The size of a file, in bytes, from the metadata e_file_blobs stored in
-- content (0160_dd_functions.sql). The name f_file_size places it after
-- e_file_blobs (the firing order in build_record_logic_trigger,
-- 0210_computed_validation.sql), so the size is the stored file's. 0 while
-- content is empty, and in the insert half of an upsert, which leaves content
-- as sent: size is NOT NULL. On the root table, so a file of an is_a subtype
-- gets its size as well.
CREATE OR REPLACE FUNCTION common.file_size()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    NEW.size := COALESCE((NEW.content ->> 'size')::bigint, 0);
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.file_size() IS
'BEFORE INSERT OR UPDATE trigger f_file_size of files: sets size to the size of the stored file, from its metadata in content, or 0.';

REVOKE EXECUTE ON FUNCTION common.file_size() FROM PUBLIC;

CREATE OR REPLACE TRIGGER f_file_size
    BEFORE INSERT OR UPDATE ON public.files
    FOR EACH ROW
    EXECUTE FUNCTION common.file_size();

-- The caller's open tasks, the universal inbox: the tasks still to do (a status
-- below 50: open or in progress) assigned to the caller, those without an
-- assignee that wait in the queue of one of the caller's roles, and those the
-- caller created and gave to nobody, neither a user nor a role, unless snoozed
-- until a time still to come. A task given to nobody is in no other inbox, so
-- without its creator's it would be lost. One the caller gave to someone else,
-- or to a role, is that user's or that role's work and stays out of the
-- caller's inbox. By due date, the earliest first and the undated last, then by
-- priority, the highest first (its values are two-digit numbers, which sort as
-- text).
-- SECURITY INVOKER, so the tasks' own row-level security applies and the
-- answer is never wider than a read of tasks. The two readers are sub-selects
-- the planner runs once per statement.
CREATE OR REPLACE FUNCTION public.my_tasks()
RETURNS SETOF public.tasks AS $$
    SELECT t.*
      FROM public.tasks t
     WHERE t.status < '50'
       AND (t.assigned_user = (SELECT rbac.user_id())
            OR (t.assigned_user IS NULL AND t.assigned_role IN (SELECT unnest(rbac.user_role_ids())))
            OR (t.assigned_user IS NULL AND t.assigned_role IS NULL AND t.created_by = (SELECT rbac.user_id())))
       AND (t.snoozed_until IS NULL OR t.snoozed_until <= CURRENT_TIMESTAMP)
     ORDER BY t.due_at NULLS LAST, t.priority DESC, t.id;
$$ LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.my_tasks() IS
'The caller''s open tasks (a status below 50: open or in progress): assigned to the caller, without an assignee in the queue of one of the caller''s roles, or created by the caller and assigned to no user and no role, and not snoozed until a time to come; by due date, then by priority. SECURITY INVOKER, so the tasks'' row-level security applies.';

REVOKE EXECUTE ON FUNCTION public.my_tasks() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.my_tasks() TO semantius_user;

-- The entity a task belongs to: the is_a type its key names (onboarding_tasks
-- for ONB-1, at any depth), else tasks. tasks and my_tasks() list the tasks of
-- every type with the columns of tasks alone, so a client that opens one needs
-- this to show the form of its type. A PostgREST computed column, which a client
-- selects by name: my_tasks?select=*,entity_name. The parameter has no name, or
-- PostgREST would serve it under /rpc as well.
-- SECURITY INVOKER: it reads the types as the caller, so for a type whose entity
-- the caller may not see it says tasks. A type may still hide the record by a
-- select_rule of its own; the client then finds no record there and shows the
-- one of tasks.
CREATE OR REPLACE FUNCTION public.entity_name(public.tasks)
RETURNS TEXT AS $$
    SELECT (common.dd_record_ref_split(common.dd_record_ref('tasks', $1.id))).table_name;
$$ LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.entity_name(public.tasks) IS
'The entity of a task as the caller sees it: its is_a type, read from its key, or tasks (PostgREST computed column of tasks and my_tasks()).';

REVOKE EXECUTE ON FUNCTION public.entity_name(public.tasks) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.entity_name(public.tasks) TO semantius_user;

-- =====================================================
-- FILE DOWNLOADS
-- =====================================================
-- The bytes of a file field are in <t>_blobs (0160_dd_functions.sql), and a
-- record's select never returns them. A download returns the raw bytes, not
-- JSON: every download function returns the domain "*/*"
-- (0130_dd_schema.once.sql), which PostgREST passes through unchanged for any
-- Accept header, so an <img src> gets the image. Its headers come from the
-- metadata, through response.headers.
--
-- With a token, get_file_content runs as the caller, and the row security of
-- the record and of <t>_blobs decides. Without one, as for an <img src>, which
-- sends no Authorization header, a signed URL is the permission, like an S3
-- presigned URL: an authenticated client gets it from get_file_url or from the
-- computed column <f>_url, and get_file serves it as the anonymous role,
-- checking only the signature and the expiry. The right to read the file is
-- checked when the URL is signed (common.file_sign), so a revoked right lasts
-- until the URL expires: at most 24 hours from get_file_url, 15 minutes from
-- <f>_url.
--
-- No record, a record that cannot be seen, and no file give one answer, 90295
-- raised as 42P01, which PostgREST answers with 404, as S3 does: it reveals
-- nothing about records that cannot be seen. 42P01 because PostgREST answers
-- 404 for it, as for an unknown table; P0002 (no_data_found) would answer 500,
-- like every P0 code but P0001.

-- The entity that owns a file field of an entity's family, the one whose
-- <t>_blobs holds its bytes: a subtype record's file of a field of its root is
-- the root's. NULL when no level has a file field of that name. As the
-- caller: what the caller cannot see in the catalog has no owner.
CREATE OR REPLACE FUNCTION common.dd_file_owner(p_entity TEXT, p_field TEXT)
RETURNS TEXT AS $$
    SELECT f.table_name
      FROM common.dd_ancestors(p_entity) a
      JOIN fields f ON f.table_name = a.table_name
     WHERE f.field_name = p_field
       AND f.format = 'file'
     ORDER BY a.depth
     LIMIT 1;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_file_owner(TEXT, TEXT) IS
'The entity among the family of p_entity (dd_ancestors) whose file field p_field is, and whose <entity>_blobs holds its bytes; NULL when there is none the caller sees.';

REVOKE EXECUTE ON FUNCTION common.dd_file_owner(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_file_owner(TEXT, TEXT) TO semantius_user;

-- Percent-encodes every byte of the UTF-8 text but the characters p_keep
-- matches, for a URL query value (unreserved characters) and for the
-- filename* of Content-Disposition (RFC 5987 attr-char).
CREATE OR REPLACE FUNCTION common.percent_encode(p_text TEXT, p_keep TEXT)
RETURNS TEXT AS $$
    SELECT coalesce(string_agg(CASE WHEN b < 128 AND chr(b) ~ p_keep THEN chr(b)
                                    ELSE '%' || upper(lpad(to_hex(b), 2, '0')) END,
                               '' ORDER BY i), '')
      FROM (SELECT i, get_byte(convert_to(p_text, 'UTF8'), i) AS b
              FROM generate_series(0, octet_length(convert_to(p_text, 'UTF8')) - 1) AS i) AS x;
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.percent_encode(TEXT, TEXT) IS
'Percent-encodes the UTF-8 bytes of a text, keeping the ASCII characters the pattern p_keep matches.';

REVOKE EXECUTE ON FUNCTION common.percent_encode(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.percent_encode(TEXT, TEXT) TO semantius_user;

-- The response headers of a download, as the JSON array response.headers
-- takes. The pattern is written without backslashes: a function body's
-- literals are parsed when it runs, and a session with
-- standard_conforming_strings off would read them as escapes. A file_name or content_type the client sent is used only when it is
-- usable, so a stored value can never add a header or run in the API's
-- origin:
--   Content-Type         content_type when it is a well-formed media type
--                        (type/subtype, with parameters), else
--                        application/octet-stream
--   Content-Disposition  inline for png, jpeg, gif, webp and avif, which an
--                        <img> shows; attachment for every other type, so
--                        HTML, SVG or PDF downloads instead of running; the
--                        name from file_name, else the field name, as RFC
--                        6266 filename*, percent-encoded
--   ETag                 the file's sha256
--   X-Content-Type-Options: nosniff and Content-Security-Policy: sandbox, so
--                        a file opened directly runs no script
--   Cache-Control        as the caller passes it
--   X-File-Content-Type  the Content-Type once more, for the download proxy
--                        of Semantius Cloud (semantius-auth): Neon's Data
--                        API replaces the Content-Type a function sets with
--                        application/octet-stream and passes every other
--                        header through, so the proxy restores it from this
CREATE OR REPLACE FUNCTION common.file_headers(p_meta JSONB, p_field TEXT, p_cache_control TEXT)
RETURNS TEXT AS $$
DECLARE
    v_type   TEXT := 'application/octet-stream';
    v_name   TEXT := p_field;
    v_inline BOOLEAN := FALSE;
BEGIN
    IF jsonb_typeof(p_meta -> 'content_type') = 'string'
       AND (p_meta ->> 'content_type') ~ '^[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+-]+([[:space:]]*;[[:space:]]*[A-Za-z0-9!#$&^_.+-]+=([A-Za-z0-9!#$&^_.+-]+|"[^"[:cntrl:]]*"))*$' THEN
        v_type := p_meta ->> 'content_type';
        v_inline := lower(split_part(v_type, ';', 1)) IN ('image/png', 'image/jpeg', 'image/gif', 'image/webp', 'image/avif');
    END IF;
    IF jsonb_typeof(p_meta -> 'file_name') = 'string' AND (p_meta ->> 'file_name') <> '' THEN
        v_name := p_meta ->> 'file_name';
    END IF;
    RETURN jsonb_build_array(
        jsonb_build_object('Content-Type', v_type),
        jsonb_build_object('Content-Disposition',
            CASE WHEN v_inline THEN 'inline' ELSE 'attachment' END
            || '; filename*=UTF-8''''' || common.percent_encode(v_name, '[A-Za-z0-9!#$&+.^_`|~-]')),
        jsonb_build_object('ETag', '"' || coalesce(p_meta ->> 'sha256', '') || '"'),
        jsonb_build_object('X-Content-Type-Options', 'nosniff'),
        jsonb_build_object('Content-Security-Policy', 'sandbox'),
        jsonb_build_object('Cache-Control', p_cache_control),
        jsonb_build_object('X-File-Content-Type', v_type))::text;
END;
$$ LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.file_headers(JSONB, TEXT, TEXT) IS
'The response.headers of a file download: Content-Type and Content-Disposition from the metadata''s content_type and file_name, with their fallbacks, ETag from its sha256, nosniff, a sandbox CSP, the given Cache-Control, and X-File-Content-Type, the Content-Type once more for a proxy in front of a Data API that replaces it.';

REVOKE EXECUTE ON FUNCTION common.file_headers(JSONB, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.file_headers(JSONB, TEXT, TEXT) TO semantius_user;

-- With a token: the bytes of a file, as the caller. The owner of the field is
-- found among the entity's family, so a subtype record's file of a root field
-- is found without the client knowing which table holds it. A malformed id
-- raises 90238, as get_record_by_id does.
CREATE OR REPLACE FUNCTION public.get_file_content(entity TEXT, id TEXT, field TEXT)
RETURNS "*/*" AS $$
DECLARE
    v_owner    TEXT;
    v_key      TEXT;
    v_rel      TEXT;
    v_key_type REGTYPE;
    v_meta     JSONB;
    v_content  BYTEA;
BEGIN
    PERFORM rbac.uid();

    v_owner := common.dd_file_owner(entity, field);
    IF v_owner IS NOT NULL THEN
        SELECT e.id_column, common.dd_relation(e.table_name, e.id_type) INTO v_key, v_rel
          FROM public.entities e WHERE e.table_name = v_owner;
        v_key_type := common.dd_key_type(v_owner);
    END IF;
    IF v_key_type IS NOT NULL AND id IS NOT NULL AND common.dd_key_cast(id, v_key_type) IS NULL THEN
        RAISE EXCEPTION 'Invalid record id ${id} for entity ${table}'
            USING ERRCODE = '90238',
                  HINT = jsonb_build_object('id', id, 'table', entity)::text;
    END IF;
    IF v_key_type IS NOT NULL AND to_regclass(format('public.%I', v_owner || '_blobs')) IS NOT NULL THEN
        EXECUTE format('SELECT r.%I FROM public.%I r WHERE r.%I = $1::%s', field, v_rel, v_key, v_key_type)
            INTO v_meta USING id;
        IF NOT common.dd_file_is_empty(v_meta) THEN
            EXECUTE format('SELECT b.content FROM public.%I b WHERE b.record_id = $1::%s AND b.field_name = $2',
                           v_owner || '_blobs', v_key_type)
                INTO v_content USING id, field;
        END IF;
    END IF;
    IF v_content IS NULL THEN
        RAISE EXCEPTION 'File not found'
            USING ERRCODE = '42P01',
                  HINT = jsonb_build_object('code', '90295')::text;
    END IF;

    PERFORM set_config('response.headers', common.file_headers(v_meta, field, 'private, no-cache'), true);
    RETURN v_content;
END;
$$ LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_file_content(TEXT, TEXT, TEXT) IS
'The raw bytes of the file in a record''s file field, as the caller, with Content-Type, Content-Disposition, ETag and Cache-Control: private, no-cache set through response.headers. 90295 (42P01, HTTP 404) for no such record, a record the caller cannot see and no file; 90238 for a malformed id.';

REVOKE EXECUTE ON FUNCTION public.get_file_content(TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_file_content(TEXT, TEXT, TEXT) TO semantius_user;

-- The one place that signs. It tests that the calling user may read the file
-- now: get_record_by_id returns the record of the field's owner, checking the
-- view rights of every level and an attachable record's target, and the
-- field is not empty. The URL names the owner and the record's key in its
-- canonical spelling, and carries the file's sha256 as v, so a replaced file
-- gets a new URL and a browser does not serve the old one from its cache. The
-- signature is an HMAC-SHA256 with the active key of the highest key_id over
-- the JSON array [entity, id, field, v, expires, kid], so no value can be
-- shifted into another. NULL, the same for every case, when the caller may
-- not read the file or no key is active. No request role may execute it: its
-- callers, get_file_url and the generated <f>_url, choose the expiry.
CREATE OR REPLACE FUNCTION common.file_sign(p_entity TEXT, p_id TEXT, p_field TEXT, p_expires BIGINT)
RETURNS TEXT AS $$
DECLARE
    v_owner  TEXT := common.dd_file_owner(p_entity, p_field);
    v_record JSONB;
    v_id     TEXT;
    v_v      TEXT;
    v_kid    INTEGER;
    v_secret TEXT;
BEGIN
    IF v_owner IS NULL OR p_expires IS NULL THEN
        RETURN NULL;
    END IF;
    v_record := public.get_record_by_id(v_owner, p_id);
    IF v_record IS NULL OR common.dd_file_is_empty(v_record -> p_field) THEN
        RETURN NULL;
    END IF;
    v_v := v_record -> p_field ->> 'sha256';
    v_id := v_record ->> (SELECT e.id_column FROM public.entities e WHERE e.table_name = v_owner);
    SELECT k.key_id, k.secret_key INTO v_kid, v_secret
      FROM common.signing_keys k
     WHERE k.is_active
     ORDER BY k.key_id DESC
     LIMIT 1;
    IF v_v IS NULL OR v_id IS NULL OR v_secret IS NULL THEN
        RETURN NULL;
    END IF;
    RETURN format('/rpc/get_file?entity=%s&id=%s&field=%s&v=%s&expires=%s&kid=%s&sig=%s',
                  common.percent_encode(v_owner, '[A-Za-z0-9._~-]'),
                  common.percent_encode(v_id, '[A-Za-z0-9._~-]'),
                  common.percent_encode(p_field, '[A-Za-z0-9._~-]'),
                  common.percent_encode(v_v, '[A-Za-z0-9._~-]'),
                  p_expires, v_kid,
                  encode(extensions.hmac(jsonb_build_array(v_owner, v_id, p_field, v_v, p_expires, v_kid)::text,
                                     v_secret, 'sha256'), 'hex'));
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.file_sign(TEXT, TEXT, TEXT, BIGINT) IS
'Signs the download URL /rpc/get_file?entity=&id=&field=&v=&expires=&kid=&sig= of a file the calling user may read now (get_record_by_id), with the active signing key of the highest key_id; NULL otherwise. Executable by no request role.';

REVOKE EXECUTE ON FUNCTION common.file_sign(TEXT, TEXT, TEXT, BIGINT) FROM PUBLIC;

-- A signed URL for one file, valid for expires_in seconds, clamped to 1
-- second through 24 hours: the right is checked only when the URL is signed,
-- so a revoked right lasts at most a day.
CREATE OR REPLACE FUNCTION public.get_file_url(entity TEXT, id TEXT, field TEXT, expires_in INTEGER DEFAULT 3600)
RETURNS TEXT AS $$
BEGIN
    PERFORM rbac.uid();
    RETURN common.file_sign(entity, id, field,
        extract(epoch FROM now())::bigint + least(greatest(coalesce(expires_in, 3600), 1), 86400));
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_file_url(TEXT, TEXT, TEXT, INTEGER) IS
'A signed download URL of the file in a record''s file field, for get_file, valid for expires_in seconds (default 3600, clamped to 1 through 86400); NULL when the caller may not read the record, the field holds no file, or no signing key is active.';

REVOKE EXECUTE ON FUNCTION public.get_file_url(TEXT, TEXT, TEXT, INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_file_url(TEXT, TEXT, TEXT, INTEGER) TO semantius_user;

-- The signed download, for a request with no token. The signature and the
-- expiry, and nothing else, decide: an unknown kid, an expires in the past
-- and a signature that does not match get one answer, 90110 raised as 42501.
-- The two signatures are compared through a second HMAC, so the time the
-- comparison takes reveals nothing about the expected one. Then a valid
-- signature is the permission: the record's metadata and the bytes are read
-- without row security, and the current file is served, also for an older v.
-- A record or file deleted since, and a field or entity renamed since, get
-- the 404 of 90295. SECURITY DEFINER without rbac.uid(): it is the one
-- function a request without a token may call, which is its purpose
-- (0900_test_security.sql names it as the exception).
CREATE OR REPLACE FUNCTION public.get_file(entity TEXT, id TEXT, field TEXT, v TEXT, expires BIGINT, kid INTEGER, sig TEXT)
RETURNS "*/*" AS $$
DECLARE
    v_secret   TEXT;
    v_expected TEXT;
    v_key      TEXT;
    v_rel      TEXT;
    v_key_type REGTYPE;
    v_meta     JSONB;
    v_content  BYTEA;
    v_now      BIGINT := extract(epoch FROM now())::bigint;
BEGIN
    SELECT k.secret_key INTO v_secret FROM common.signing_keys k WHERE k.key_id = kid;
    IF v_secret IS NOT NULL THEN
        v_expected := encode(extensions.hmac(jsonb_build_array(entity, id, field, v, expires, kid)::text,
                                         v_secret, 'sha256'), 'hex');
    END IF;
    IF v_secret IS NULL OR expires IS NULL OR expires < v_now OR sig IS NULL
       OR extensions.hmac(v_expected, v_secret, 'sha256') <> extensions.hmac(lower(sig), v_secret, 'sha256') THEN
        RAISE EXCEPTION 'The download URL is expired or invalid'
            USING ERRCODE = '42501',
                  HINT = jsonb_build_object('code', '90110')::text;
    END IF;

    IF EXISTS (SELECT 1 FROM public.fields f
                WHERE f.table_name = entity AND f.field_name = field AND f.format = 'file') THEN
        SELECT e.id_column, common.dd_relation(e.table_name, e.id_type) INTO v_key, v_rel
          FROM public.entities e WHERE e.table_name = entity;
        v_key_type := common.dd_key_type(entity);
    END IF;
    IF v_key_type IS NOT NULL AND common.dd_key_cast(id, v_key_type) IS NOT NULL
       AND to_regclass(format('public.%I', entity || '_blobs')) IS NOT NULL THEN
        EXECUTE format('SELECT r.%I FROM public.%I r WHERE r.%I = $1::%s', field, v_rel, v_key, v_key_type)
            INTO v_meta USING id;
        IF NOT common.dd_file_is_empty(v_meta) THEN
            EXECUTE format('SELECT b.content FROM public.%I b WHERE b.record_id = $1::%s AND b.field_name = $2',
                           entity || '_blobs', v_key_type)
                INTO v_content USING id, field;
        END IF;
    END IF;
    IF v_content IS NULL THEN
        RAISE EXCEPTION 'File not found'
            USING ERRCODE = '42P01',
                  HINT = jsonb_build_object('code', '90295')::text;
    END IF;

    PERFORM set_config('response.headers',
        common.file_headers(v_meta, field, format('private, max-age=%s', expires - v_now)), true);
    RETURN v_content;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_file(TEXT, TEXT, TEXT, TEXT, BIGINT, INTEGER, TEXT) IS
'The signed download of a file, for a request without a token: checks only the signature and the expiry of a URL from get_file_url or <f>_url (90110, 42501), then returns the raw bytes of the current file with Content-Type, Content-Disposition, ETag and Cache-Control: private, max-age=<seconds until expires> set through response.headers. 90295 (42P01, HTTP 404) for a record or file that is gone.';

REVOKE EXECUTE ON FUNCTION public.get_file(TEXT, TEXT, TEXT, TEXT, BIGINT, INTEGER, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_file(TEXT, TEXT, TEXT, TEXT, BIGINT, INTEGER, TEXT) TO semantius_user, semantius_anonymous;
