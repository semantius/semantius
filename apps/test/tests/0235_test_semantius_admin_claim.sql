-- =====================================================
-- The semantius_admin claim of a Semantius Cloud token (0235)
-- =====================================================
-- semantius-auth puts semantius_admin on the token of every member of the
-- organization the token is for: true for a member at admin level, false below
-- it, and no claim for anybody else. rbac.semantius_admin_claim()
-- (0080_rbac_functions.sql) reads it only from a token whose issuer is
-- https://<host>.semantius.cloud/api/auth, in a database with a jwt_aud
-- setting, outside an OAuth bearer session:
--   * true: get_userinfo() assigns the Administrator role. Nothing else does,
--     so a promotion waits for the next sign-in.
--   * any other value: get_userinfo() removes the role, and before that every
--     reader of the caller's own roles and permissions already leaves it out.
--   * absent: nothing changes.
--
-- The bearer-session exclusion is not tested here: a test cannot make
-- system_user an oauth: identity.
--
-- Every request is set up from scratch by the helpers below, and the whole
-- file rolls back, the removal of the last Administrator included.
BEGIN;

SELECT plan(26);

-- user_roles is the administrators' to read, and the caller under test often
-- is not one, so the stored assignment is read as the installer.
CREATE FUNCTION pg_temp.holds_administrator(p_external_id TEXT) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT EXISTS (SELECT 1 FROM user_roles ur
                     JOIN users u ON u.id = ur.user_id
                     JOIN roles r ON r.id = ur.role_id
                    WHERE u.external_id = p_external_id AND r.role_name = 'Administrator')
$$;

-- What a new request starts from: no request context cached.
CREATE FUNCTION pg_temp.clear_context() RETURNS void LANGUAGE sql AS $$
    SELECT set_config('app.current_user_id', NULL, false);
    SELECT set_config('app.current_external_id', NULL, false);
    SELECT set_config('app.user_permissions', NULL, false);
    SELECT set_config('app.context_initialized', NULL, false);
    SELECT set_config('app.current_role_ids', NULL, false);
$$;

-- A request carrying the token semantius-auth mints for p_sub, as Neon-style
-- claim settings: p_admin is the semantius_admin claim ('' for none), p_iss
-- the issuer. The email is the stored one, so get_userinfo() does not change
-- it, or a made-up one for a user signing in for the first time.
CREATE FUNCTION pg_temp.sign_in(p_sub TEXT, p_admin TEXT,
        p_iss TEXT DEFAULT 'https://acme.semantius.cloud/api/auth') RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_email TEXT;
BEGIN
    RESET ROLE;
    SELECT email INTO v_email FROM users WHERE external_id = p_sub;
    PERFORM set_config('request.jwt.claims', '', true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claim.sub', p_sub, true);
    PERFORM set_config('request.jwt.claim.email', COALESCE(v_email, p_sub || '@test.com'), true);
    PERFORM set_config('request.jwt.claim.name', '', true);
    PERFORM set_config('request.jwt.claim.given_name', '', true);
    PERFORM set_config('request.jwt.claim.family_name', '', true);
    PERFORM set_config('request.jwt.claim.aud', 'tenant://org-1', true);
    PERFORM set_config('request.jwt.claim.iss', p_iss, true);
    PERFORM set_config('request.jwt.claim.semantius_admin', p_admin, true);
    PERFORM pg_temp.clear_context();
    SET ROLE semantius_user;
    PERFORM set_config('search_path', 'pgtap, public', true);
END
$$;

-- The same token as one request.jwt.claims blob, the shape PostgREST sends,
-- with p_admin as a JSON value. The Neon-style settings are blanked so that
-- rbac.uid() fans the blob out into them.
CREATE FUNCTION pg_temp.sign_in_blob(p_sub TEXT, p_admin JSONB) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_email TEXT;
BEGIN
    RESET ROLE;
    SELECT email INTO v_email FROM users WHERE external_id = p_sub;
    PERFORM set_config('request.jwt.claim.' || k, '', true)
       FROM unnest(ARRAY['role', 'sub', 'email', 'name', 'given_name', 'family_name',
                         'aud', 'iss', 'semantius_admin']) AS k;
    PERFORM set_config('request.jwt.claims', jsonb_build_object(
        'sub', p_sub, 'role', 'authenticated', 'email', v_email,
        'aud', 'tenant://org-1', 'iss', 'https://acme.semantius.cloud/api/auth',
        'semantius_admin', p_admin)::text, true);
    PERFORM pg_temp.clear_context();
    SET ROLE semantius_user;
    PERFORM set_config('search_path', 'pgtap, public', true);
END
$$;

-- =====================================================
-- SETUP
-- =====================================================
-- A RACI process whose accountable role is Administrator, for is_raci_actor.
-- Built as user3 before jwt_aud exists, since authenticate_as sends no
-- audience.
SELECT authenticate_as('user3');

INSERT INTO processes (module_id, process_key, name) VALUES (1, 'sac_proc', 'Semantius Admin Claim Process');

INSERT INTO raci_assignments (process_id, raci, role_id, consult_mode)
SELECT p.id, 'accountable', r.id, '10'
FROM processes p, roles r WHERE p.process_key = 'sac_proc' AND r.role_name = 'Administrator';

-- A gate names an entity (a foreign key), so the governed entity exists first.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, view_permission, edit_permission)
VALUES ('sac_ent', 'Claim Test Entity', 'Claim Test Entities', 1, 'public:read', 'admin');
INSERT INTO fields (table_name, field_name, title, format, field_order)
VALUES ('sac_ent', 'status', 'Status', 'text', 20);

INSERT INTO process_gates (process_id, entity, gate_kind, to_state, state_column, emits_events)
SELECT id, 'sac_ent', 'approval', 'done', 'status', FALSE
FROM processes WHERE process_key = 'sac_proc';

RESET ROLE;
INSERT INTO _settings (name, value) VALUES ('jwt_aud', 'tenant://org-1')
ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value;
SELECT set_config('test.admin_role', (SELECT id::text FROM roles WHERE role_name = 'Administrator'), true);

-- Test 1: the precondition of the last-Administrator tests below
SELECT is(
    (SELECT count(*)::integer FROM user_roles WHERE role_id = current_setting('test.admin_role')::bigint),
    1,
    'setup: user3 is the only Administrator');

-- =====================================================
-- GROUP A: when the claim does not apply, nothing changes
-- =====================================================
SELECT pg_temp.sign_in('user3', '');
SELECT ok(rbac.has_permission('admin'),
    'no claim: an Administrator in the database stays one');
SELECT ok(is_raci_actor('sac_ent', 'done', 'accountable'),
    'no claim: the Administrator role makes the caller a RACI actor');

SELECT pg_temp.sign_in('user3', 'false', 'https://issuer.example');
SELECT ok(rbac.has_permission('admin'),
    'another issuer''s semantius_admin claim is ignored');

SELECT pg_temp.sign_in('user3', 'false', 'https://acme.semantius.cloud.evil.example/api/auth');
SELECT ok(rbac.has_permission('admin'),
    'a look-alike of the semantius.cloud issuer is not trusted with the claim');

-- Without jwt_aud, rbac.uid() accepts a token minted for any organization.
RESET ROLE;
UPDATE _settings SET value = '' WHERE name = 'jwt_aud';
SELECT pg_temp.sign_in('user3', 'false');
SELECT ok(rbac.has_permission('admin'),
    'without a jwt_aud setting the claim is ignored: nothing ties the token to this organization');
RESET ROLE;
UPDATE _settings SET value = 'tenant://org-1' WHERE name = 'jwt_aud';

-- =====================================================
-- GROUP B: false withholds the role at once, without a write
-- =====================================================
SELECT pg_temp.sign_in('user3', 'false');
SELECT ok(NOT rbac.has_permission('admin'),
    'false: the Administrator role stops counting with the first such token');
SELECT ok(NOT (current_setting('test.admin_role')::bigint = ANY (rbac.user_role_ids())),
    'false: user_role_ids leaves the Administrator role out');
SELECT ok(NOT (current_setting('test.admin_role')::bigint = ANY (rbac.caller_role_ids())),
    'false: caller_role_ids, the $role_ids of a filter function, leaves it out');
SELECT ok(NOT rbac.user_has_permission('user3', 'admin'),
    'false: user_has_permission about oneself leaves it out');
SELECT ok(NOT EXISTS (SELECT 1 FROM rbac.get_user_permissions('user3') WHERE permission_name = 'admin'),
    'false: get_user_permissions about oneself leaves it out');
SELECT ok(NOT is_raci_actor('sac_ent', 'done', 'accountable'),
    'false: the Administrator role no longer makes the caller a RACI actor');
SELECT ok(pg_temp.holds_administrator('user3'),
    'false: nothing is written before get_userinfo(); the assignment is still stored');

-- =====================================================
-- GROUP C: get_userinfo() writes what the claim says
-- =====================================================
SELECT ok(NOT (public.get_userinfo() -> 'roles' @> '[{"role_name": "Administrator"}]'::jsonb),
    'false: get_userinfo() removes the Administrator role');
SELECT ok(NOT pg_temp.holds_administrator('user3'),
    'false: the assignment is gone from user_roles');
SELECT is(rbac.count_enabled_administrators(), 0,
    'false: the claim wins over the last Administrator; assert_administrator_remains does not refuse it');

SELECT pg_temp.sign_in('user3', 'true');
SELECT ok(NOT rbac.has_permission('admin'),
    'true: a promotion waits for get_userinfo()');
SELECT ok(public.get_userinfo() -> 'roles' @> '[{"role_name": "Administrator"}]'::jsonb,
    'true: get_userinfo() assigns the Administrator role');
SELECT ok(pg_temp.holds_administrator('user3'),
    'true: the assignment is stored');
SELECT ok(rbac.has_permission('admin'),
    'true: the rest of the request has the Administrator''s permissions');

-- =====================================================
-- GROUP D: the claim inside a request.jwt.claims blob
-- =====================================================
SELECT pg_temp.sign_in_blob('user1', 'true'::jsonb);
SELECT ok(public.get_userinfo() -> 'roles' @> '[{"role_name": "Administrator"}]'::jsonb,
    'blob: a JSON true assigns the Administrator role');

SELECT pg_temp.sign_in_blob('user1', 'false'::jsonb);
SELECT ok(NOT rbac.has_permission('admin'),
    'blob: a JSON false withholds it at once');
SELECT ok(NOT (public.get_userinfo() -> 'roles' @> '[{"role_name": "Administrator"}]'::jsonb),
    'blob: a JSON false makes get_userinfo() remove it');

-- =====================================================
-- GROUP E: the first-user bootstrap
-- =====================================================
-- With no Administrator left, the users trigger elects the next principal that
-- signs in for the first time. A false claim takes that election back; without
-- a claim it stands, which shows the election did run in the false case.
SELECT pg_temp.sign_in('user3', 'false');
SELECT public.get_userinfo();
SELECT is(rbac.count_enabled_administrators(), 0,
    'setup: no Administrator is left');

SELECT pg_temp.sign_in('sac_newcomer_a', 'false');
SELECT ok(NOT (public.get_userinfo() -> 'roles' @> '[{"role_name": "Administrator"}]'::jsonb),
    'false on a first sign-in takes back the bootstrap election');

SELECT pg_temp.sign_in('sac_newcomer_b', '');
SELECT ok(public.get_userinfo() -> 'roles' @> '[{"role_name": "Administrator"}]'::jsonb,
    'without a claim the bootstrap elects the next first sign-in as before');

SELECT * FROM finish();
ROLLBACK;
