-- Test that JWT claims update user records on subsequent logins
-- Verifies that given_name (first_name) and family_name (last_name) are
-- updated when a user calls get_userinfo() with new JWT claims
BEGIN;

SELECT plan(13);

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

SELECT * FROM finish();
ROLLBACK;
