-- Test that JWT claims update user records on subsequent logins
-- Verifies that given_name (first_name) and family_name (last_name) are
-- updated when a user calls get_userinfo() with new JWT claims
BEGIN;

SELECT plan(24);

-- =====================================================
-- TEST: Claims are stored on first call
-- =====================================================
SELECT authenticate_as('user1');

-- Verify initial display_name, first_name and last_name
SELECT is(
    (SELECT public.get_userinfo()->>'display_name'),
    'Test User',
    'user1 should have display_name Test User initially'
);

SELECT is(
    (SELECT public.get_userinfo()->>'first_name'),
    'Test',
    'user1 should have first_name Test initially'
);

SELECT is(
    (SELECT public.get_userinfo()->>'last_name'),
    'User',
    'user1 should have last_name User initially'
);

-- =====================================================
-- TEST: Claims are updated on subsequent login with new values
-- =====================================================

-- Simulate user1 logging in with updated JWT claims
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', 'user1', true);
SELECT set_config('request.jwt.claim.email', 'user@test.com', true);
SELECT set_config('request.jwt.claim.name', 'Updated Full Name', true);
SELECT set_config('request.jwt.claim.given_name', 'Updated', true);
SELECT set_config('request.jwt.claim.family_name', 'Name', true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.aud', '', true);

-- Clear context
SELECT set_config('app.current_user_id', NULL, false);
SELECT set_config('app.current_external_id', NULL, false);
SELECT set_config('app.user_permissions', NULL, false);
SELECT set_config('app.context_initialized', NULL, false);
SELECT set_config('app.oauth_scopes', NULL, false);

SET ROLE semantius_user;
SELECT set_config('search_path', 'pgtap, public', true);

-- Call get_userinfo which should update the user record
SELECT is(
    (SELECT public.get_userinfo()->>'display_name'),
    'Updated Full Name',
    'user1 display_name should be updated to Updated Full Name after new JWT claims'
);

SELECT is(
    (SELECT public.get_userinfo()->>'first_name'),
    'Updated',
    'user1 first_name should be updated to Updated after new JWT claims'
);

SELECT is(
    (SELECT public.get_userinfo()->>'last_name'),
    'Name',
    'user1 last_name should be updated to Name after new JWT claims'
);

-- =====================================================
-- TEST: sub (external_id) never changes
-- =====================================================
SELECT is(
    (SELECT public.get_userinfo()->>'external_id'),
    'user1',
    'external_id should remain user1 and never change'
);

-- =====================================================
-- TEST: Empty claims do NOT overwrite existing values
-- =====================================================

-- Simulate login with empty given_name/family_name
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', 'user1', true);
SELECT set_config('request.jwt.claim.email', 'user@test.com', true);
SELECT set_config('request.jwt.claim.name', '', true);
SELECT set_config('request.jwt.claim.given_name', '', true);
SELECT set_config('request.jwt.claim.family_name', '', true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.aud', '', true);

SELECT set_config('app.current_user_id', NULL, false);
SELECT set_config('app.current_external_id', NULL, false);
SELECT set_config('app.user_permissions', NULL, false);
SELECT set_config('app.context_initialized', NULL, false);
SELECT set_config('app.oauth_scopes', NULL, false);

SET ROLE semantius_user;
SELECT set_config('search_path', 'pgtap, public', true);

-- display_name, first_name and last_name should keep the previously updated values
SELECT is(
    (SELECT public.get_userinfo()->>'display_name'),
    'Updated Full Name',
    'display_name should not be overwritten by empty JWT claim'
);

SELECT is(
    (SELECT public.get_userinfo()->>'first_name'),
    'Updated',
    'first_name should not be overwritten by empty JWT claim'
);

SELECT is(
    (SELECT public.get_userinfo()->>'last_name'),
    'Name',
    'last_name should not be overwritten by empty JWT claim'
);

-- =====================================================
-- TEST: external_id uniqueness is enforced, and by the data dictionary
-- =====================================================
-- The table declares no UNIQUE constraint on this column. The data dictionary owns
-- it: fields.unique_value builds users_external_id_unique as a partial index
-- excluding NULL and the empty string. A second, total constraint would
-- disagree with it about '' and give upserts two possible arbiters.
RESET ROLE;
SELECT is(
    (SELECT count(*)::int FROM pg_indexes
     WHERE tablename = 'users' AND indexdef LIKE '%(external_id)%'),
    1,
    'exactly one index covers users.external_id'
);

SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE tablename = 'users'
          AND indexname = 'users_external_id_unique'
          AND indexdef LIKE 'CREATE UNIQUE INDEX%'
          AND indexdef LIKE '%external_id IS NOT NULL%'
    )),
    'the data dictionary partial unique index on users.external_id is the one that enforces it'
);

SELECT ok(
    NOT (SELECT EXISTS (
        SELECT 1 FROM information_schema.table_constraints
        WHERE table_name = 'users'
          AND constraint_type = 'UNIQUE'
          AND constraint_name LIKE '%external_id%'
    )),
    'the table declares no competing UNIQUE constraint on external_id'
);

-- =====================================================
-- TEST: display_name is required, and a sign-in never writes it blank
-- =====================================================
-- The required check refuses a blank display_name on INSERT and on every UPDATE
-- of a row, the sign-in's own included. Many tokens carry no name claim, so
-- rbac.upsert_user_from_jwt falls back to the given and family name, the email,
-- then the external id. A stored name is never replaced by that fallback: the
-- empty-claims login above keeps 'Updated Full Name'.

-- A request carrying exactly these claims, from a clean request context.
CREATE FUNCTION pg_temp.sign_in_with(p_sub TEXT, p_email TEXT, p_name TEXT, p_given TEXT, p_family TEXT)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    RESET ROLE;
    PERFORM set_config('request.jwt.claims', '', true);
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claim.aud', '', true);
    PERFORM set_config('request.jwt.claim.sub', p_sub, true);
    PERFORM set_config('request.jwt.claim.email', p_email, true);
    PERFORM set_config('request.jwt.claim.name', p_name, true);
    PERFORM set_config('request.jwt.claim.given_name', p_given, true);
    PERFORM set_config('request.jwt.claim.family_name', p_family, true);
    PERFORM set_config('app.current_user_id', NULL, false);
    PERFORM set_config('app.current_external_id', NULL, false);
    PERFORM set_config('app.user_permissions', NULL, false);
    PERFORM set_config('app.context_initialized', NULL, false);
    PERFORM set_config('app.current_role_ids', NULL, false);
    PERFORM set_config('app.oauth_scopes', NULL, false);
    SET ROLE semantius_user;
    PERFORM set_config('search_path', 'pgtap, public', true);
END
$$;

SELECT is(
    (SELECT input_type FROM fields WHERE table_name = 'users' AND field_name = 'display_name'),
    'required',
    'users.display_name is required'
);

SELECT ok(
    EXISTS (SELECT 1 FROM pg_constraint
             WHERE conrelid = 'public.users'::regclass AND conname = 'users_display_name_assert'),
    'the required check of users.display_name is on the table'
);

SELECT authenticate_as('user3');

SELECT throws_ok(
    $$ INSERT INTO users (external_id, email) VALUES ('dn-none', 'dn-none@test.com') $$,
    '90258',
    NULL,
    'an administrator cannot create a user without a display_name'
);

SELECT throws_ok(
    $$ INSERT INTO users (external_id, email, display_name) VALUES ('dn-spaces', 'dn-spaces@test.com', '   ') $$,
    '90258',
    NULL,
    'a display_name of white space alone counts as missing'
);

SELECT pg_temp.sign_in_with('dn-given', 'dn-given@test.com', '', 'Grace', 'Hopper');
SELECT is(
    public.get_userinfo()->>'display_name',
    'Grace Hopper',
    'a first sign-in without a name claim takes the given and family name'
);

SELECT pg_temp.sign_in_with('dn-email', 'dn-email@test.com', '', '', '');
SELECT is(
    public.get_userinfo()->>'display_name',
    'dn-email@test.com',
    'a first sign-in without any name takes the email'
);

SELECT pg_temp.sign_in_with('dn-sub', '', '', '', '');
SELECT is(
    public.get_userinfo()->>'display_name',
    'dn-sub',
    'a first sign-in without a name or an email takes the external id'
);

SELECT pg_temp.sign_in_with('dn-blank-claim', 'dn-blank-claim@test.com', '   ', '', '');
SELECT is(
    public.get_userinfo()->>'display_name',
    'dn-blank-claim@test.com',
    'a name claim of white space alone counts as no name'
);

-- A row that was blank before the field became required, as on an upgraded
-- database: the field is made optional, the row is written, and the field is
-- made required again, which is the path 0480_users_display_name_required.once.sql
-- takes on such a database.
SELECT authenticate_as('user3');
RESET ROLE;
UPDATE fields SET input_type = 'default' WHERE table_name = 'users' AND field_name = 'display_name';
INSERT INTO users (external_id, email, display_name, last_seen)
VALUES ('dn-legacy', 'dn-legacy@test.com', '', '2000-01-01 00:00:00+00');
UPDATE fields SET input_type = 'required' WHERE table_name = 'users' AND field_name = 'display_name';

SELECT is(
    (SELECT display_name FROM users WHERE external_id = 'dn-legacy'),
    '',
    'making display_name required leaves a row that is already blank as it is'
);

SELECT throws_ok(
    $$ UPDATE users SET first_name = 'Legacy' WHERE external_id = 'dn-legacy' $$,
    '90258',
    NULL,
    'every update of a blank row is refused until a name is filled in'
);

SELECT pg_temp.sign_in_with('dn-legacy', 'dn-legacy@test.com', '', '', '');
SELECT is(
    public.get_userinfo()->>'display_name',
    'dn-legacy@test.com',
    'the sign-in of a user whose stored display_name is blank fills it instead of being refused'
);

RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
