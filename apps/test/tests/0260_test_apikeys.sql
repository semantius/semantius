-- Test API key generation and validation
-- Seeded UAT key for user 1002: sk-seed001002-ab12cd340123456789abcdef01234567
-- Seeded UAT key for user 1003: sk-seed001003-ad22cd340123456789abcdef01234567
SELECT 'Seeded API key for user 1002 (UAT): sk-seed001002-ab12cd340123456789abcdef01234567' AS info;
SELECT 'Seeded API key for user 1003 (UAT): sk-seed001003-ad22cd340123456789abcdef01234567' AS info;

BEGIN;

SELECT plan(45);

-- =====================================================
-- TEST: _apikeys table exists
-- =====================================================

-- Test 1: _apikeys table exists in database
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = '_apikeys' AND table_schema = 'public')),
    '_apikeys table should exist in database'
);

-- Test 2: _apikeys table has RLS enabled
SELECT ok(
    (SELECT relrowsecurity FROM pg_class WHERE relname = '_apikeys'),
    '_apikeys table should have RLS enabled'
);

-- Test 3: _apikeys is NOT in entities metadata (internal table)
SELECT ok(
    (SELECT NOT EXISTS (SELECT 1 FROM entities WHERE table_name = '_apikeys')),
    '_apikeys should NOT be in entities metadata'
);

-- Test 4: _apikeys has key_id unique index (the one the column's UNIQUE builds;
-- it serves the lookup by key_id on every API-key request)
SELECT is(
    (SELECT indexdef FROM pg_indexes
      WHERE schemaname = 'public' AND indexname = '_apikeys_key_id_key'),
    'CREATE UNIQUE INDEX _apikeys_key_id_key ON public._apikeys USING btree (key_id)',
    'Unique index on key_id should exist'
);

-- Test 5a: _apikeys has description column
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = '_apikeys' AND column_name = 'description'
    )),
    '_apikeys table should have a description column'
);

-- Test 5b: _apikeys has last_used_at column
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = '_apikeys' AND column_name = 'last_used_at'
    )),
    '_apikeys table should have a last_used_at column'
);

-- =====================================================
-- TEST: seeded API key for user 1002 persists from migration
-- =====================================================

RESET ROLE;

-- Test 5: seeded key record exists in _apikeys for user 1002
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM _apikeys WHERE user_id = 1002 AND key_id = 'sk-seed001002')),
    'Seeded API key record should exist for user 1002'
);

-- Test 6: seeded key validates correctly and returns user_id 1002
SELECT ok(
    (SELECT common.validate_api_key('sk-seed001002-ab12cd340123456789abcdef01234567') = 1002),
    'validate_api_key should return 1002 for the seeded UAT key'
);

-- Test 6b: seeded key record exists in _apikeys for user 1003
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM _apikeys WHERE user_id = 1003 AND key_id = 'sk-seed001003')),
    'Seeded API key record should exist for user 1003'
);

-- Test 6c: seeded key validates correctly and returns user_id 1003
SELECT ok(
    (SELECT common.validate_api_key('sk-seed001003-ad22cd340123456789abcdef01234567') = 1003),
    'validate_api_key should return 1003 for the seeded UAT key'
);

-- =====================================================
-- TEST: generate_api_key for current user (user3 = admin)
-- =====================================================

-- Authenticate as admin user (user3 has Administrator role)
SELECT authenticate_as('user3');

-- Test 7: Generate API key for current user (p_user_id=0) returns a JSON object
SELECT ok(
    (SELECT jsonb_typeof(generate_api_key(0)) = 'object'),
    'generate_api_key(0) should return a JSON object'
);

-- Test 7b: The api_key field in the returned JSON starts with uk-
SELECT ok(
    (SELECT generate_api_key(0)->>'api_key' LIKE 'uk-%'),
    'generate_api_key(0) api_key field should start with uk-'
);

-- Test 8: Generated key is stored in _apikeys
-- Reset to superuser to read _apikeys (RLS blocks semantius_user)
RESET ROLE;
SELECT ok(
    (SELECT COUNT(*) >= 1 FROM _apikeys WHERE user_id = 1003),
    'API key record should exist for user3 (id 1003)'
);

-- =====================================================
-- TEST: generate_api_key for specific user (admin only)
-- =====================================================

-- Authenticate as admin again
SELECT authenticate_as('user3');

-- Test 9: Admin can generate key for another user
SELECT ok(
    (SELECT generate_api_key(1001)->>'api_key' LIKE 'sk-%'),
    'generate_api_key(1001) by admin should return a key starting with sk-'
);

-- =====================================================
-- TEST: Non-admin cannot generate key for another user
-- =====================================================

-- Authenticate as non-admin user
SELECT authenticate_as('user1');

-- Test 10: Non-admin cannot generate key for another user
SELECT throws_ok(
    $$ SELECT generate_api_key(1002) $$,
    '42501',
    NULL,
    'Non-admin should not be able to generate key for another user'
);

-- =====================================================
-- TEST: validate_api_key
-- =====================================================

-- Authenticate as admin to generate a known key
SELECT authenticate_as('user3');

-- Generate a new key and validate it
-- Need superuser to call validate_api_key (not granted to semantius_user)
DO $$
DECLARE
    v_key TEXT;
    v_user_id INTEGER;
BEGIN
    -- Generate key as authenticated user
    v_key := generate_api_key(0)->>'api_key';

    -- Switch to superuser to call validate_api_key
    RESET ROLE;

    -- Validate the key
    v_user_id := common.validate_api_key(v_key);

    -- Store results for test assertions
    PERFORM set_config('test.generated_key', v_key, true);
    PERFORM set_config('test.validated_user_id', COALESCE(v_user_id::TEXT, ''), true);
END $$;

-- Test 11: validate_api_key returns correct user_id for valid key
SELECT ok(
    (SELECT current_setting('test.validated_user_id', true) = '1003'),
    'validate_api_key should return user_id 1003 for a valid key generated by user3'
);

-- Test 12: validate_api_key returns NULL for invalid key
RESET ROLE;
SELECT ok(
    (SELECT common.validate_api_key('uk-invalid-invalidinvalidinvalidinvalid') IS NULL),
    'validate_api_key should return NULL for an invalid key'
);

-- Test 13: validate_api_key returns NULL for empty string
SELECT ok(
    (SELECT common.validate_api_key('') IS NULL),
    'validate_api_key should return NULL for empty string'
);

-- Test 14: validate_api_key returns NULL for NULL input
SELECT ok(
    (SELECT common.validate_api_key(NULL) IS NULL),
    'validate_api_key should return NULL for NULL input'
);

-- Test 15: a real key id with the wrong secret must not authenticate.
--
-- This is the only assertion in the file that reaches the secret comparison.
-- Every other negative case returns before it: an unknown key id fails the
-- lookup, and the empty and NULL inputs fail the guard on the first line. So
-- without this, the one branch that decides whether a presented secret is the
-- right one is never executed, and an inverted comparison - or a crypt() call
-- replaced by a constant - would authenticate any secret against any key id a
-- caller can guess or observe, with the suite still fully green.
--
-- The key id is everything up to the LAST dash, so it must be split the way the
-- function splits it; split_part(key, '-', 1) would yield "uk" and degrade this
-- into another unknown-key-id case that pins nothing. Secrets are 32 hex
-- characters, so a run of 'z' cannot collide with the real one.
SELECT is(
    common.validate_api_key(
        substring(current_setting('test.generated_key', true)
                  FROM 1 FOR length(current_setting('test.generated_key', true))
                              - position('-' IN reverse(current_setting('test.generated_key', true))))
        || '-' || repeat('z', 32)
    ),
    NULL,
    'validate_api_key should reject a valid key id presented with the wrong secret'
);

-- Test 16: a key with no separator at all cannot be split into id and secret.
SELECT is(
    common.validate_api_key('nodashatall'), NULL,
    'validate_api_key should reject a key containing no separator'
);

-- Test 17: a key whose id half is empty names no record to look up.
SELECT is(
    common.validate_api_key('-secretonly'), NULL,
    'validate_api_key should reject a key with an empty key id'
);

-- =====================================================
-- TEST: generate_api_key with description
-- =====================================================

SELECT authenticate_as('user3');

-- Test 15: generate_api_key with description stores description
DO $$
DECLARE
    v_key TEXT;
BEGIN
    v_key := generate_api_key(0, 'My integration key')->>'api_key';
    PERFORM set_config('test.desc_key_id', extract_api_key_id(v_key), true);
END $$;

RESET ROLE;
SELECT ok(
    (SELECT description = 'My integration key'
     FROM _apikeys
     WHERE key_id = current_setting('test.desc_key_id', true)),
    'generate_api_key should store description in _apikeys'
);

-- =====================================================
-- TEST: validate_api_key updates last_used_at
-- =====================================================

-- Generate a key and verify last_used_at is NULL before validation
SELECT authenticate_as('user3');

DO $$
DECLARE
    v_key TEXT;
BEGIN
    v_key := generate_api_key(0, 'Test last_used_at')->>'api_key';
    PERFORM set_config('test.last_used_key', v_key, true);
    PERFORM set_config('test.last_used_key_id', extract_api_key_id(v_key), true);
END $$;

RESET ROLE;

-- Test 16: last_used_at is NULL before first validation
SELECT ok(
    (SELECT last_used_at IS NULL FROM _apikeys WHERE key_id = current_setting('test.last_used_key_id', true)),
    'last_used_at should be NULL before first validation'
);

-- Validate the key with RESET ROLE, as every other passing call to
-- validate_api_key in this file does: it is an internal authentication primitive
-- with no grant to the request role and none to PUBLIC. The one call made as the
-- request role is the refusal asserted below.
DO $$
BEGIN
    PERFORM common.validate_api_key(current_setting('test.last_used_key', true));
END $$;

-- Test 17: last_used_at is updated after validation
SELECT ok(
    (SELECT last_used_at IS NOT NULL FROM _apikeys WHERE key_id = current_setting('test.last_used_key_id', true)),
    'last_used_at should be updated after validate_api_key succeeds'
);

-- =====================================================
-- TEST: validate_api_key is not reachable by the request role
-- =====================================================
-- It cannot carry an rbac.uid() check - it is what establishes an identity -
-- so a grant would hand any session, authenticated or not, a bcrypt call at
-- cost 10 per request and a timing oracle: the key_id lookup returns before
-- crypt(), so a known key id takes measurably longer to reject than an unknown
-- one. Asserted as user3, the administrator, because this is a missing grant
-- rather than a missing permission.

SELECT authenticate_as('user3');

-- Test 17b
SELECT throws_ok(
    $$SELECT common.validate_api_key('sk-seed001002-ab12cd340123456789abcdef01234567')$$,
    '42501',
    NULL,
    'validate_api_key should not be callable by the request role'
);

-- =====================================================
-- TEST: list_api_keys
-- =====================================================

-- Test 18: list_api_keys returns a JSON array for current user
SELECT authenticate_as('user2');
SELECT ok(
    (SELECT jsonb_typeof(list_api_keys(0)) = 'array'),
    'list_api_keys(0) should return a JSON array'
);

-- Test 19: list_api_keys for current user contains seeded key
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM jsonb_array_elements(list_api_keys(0)) AS k
        WHERE k->>'key_id' = 'sk-seed001002'
    )),
    'list_api_keys(0) for user2 should include the seeded key'
);

-- Test 20: list_api_keys result does not contain secret_hash
SELECT ok(
    (SELECT NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(list_api_keys(0)) AS k
        WHERE k ? 'secret_hash'
    )),
    'list_api_keys should not expose secret_hash'
);

-- Test 21: admin can list keys for another user
SELECT authenticate_as('user3');
SELECT ok(
    (SELECT EXISTS (
        SELECT 1 FROM jsonb_array_elements(list_api_keys(1002)) AS k
        WHERE k->>'key_id' = 'sk-seed001002'
    )),
    'Admin should be able to list keys for another user'
);

-- Test 22: non-admin cannot list keys for another user
SELECT authenticate_as('user1');
SELECT throws_ok(
    $$ SELECT list_api_keys(1002) $$,
    '42501',
    NULL,
    'Non-admin should not be able to list keys for another user'
);

-- =====================================================
-- TEST: delete_api_key
-- =====================================================

-- Generate a key for user3 to delete as their own
SELECT authenticate_as('user3');

DO $$
DECLARE
    v_key TEXT;
BEGIN
    v_key := generate_api_key(0, 'Key to self-delete')->>'api_key';
    PERFORM set_config('test.self_delete_key_id', extract_api_key_id(v_key), true);
END $$;

-- Test 23: user can delete their own key
SELECT ok(
    (SELECT delete_api_key(current_setting('test.self_delete_key_id', true))),
    'User should be able to delete their own API key'
);

-- Verify key is gone
RESET ROLE;
SELECT ok(
    (SELECT NOT EXISTS (SELECT 1 FROM _apikeys WHERE key_id = current_setting('test.self_delete_key_id', true))),
    'Deleted API key should no longer exist in _apikeys'
);

-- Generate a key for user2 that admin will delete
SELECT authenticate_as('user2');

DO $$
DECLARE
    v_key TEXT;
BEGIN
    v_key := generate_api_key(0, 'Key for admin to delete')->>'api_key';
    PERFORM set_config('test.admin_delete_key_id', extract_api_key_id(v_key), true);
END $$;

-- Test 25: admin can delete key belonging to another user
SELECT authenticate_as('user3');
SELECT ok(
    (SELECT delete_api_key(current_setting('test.admin_delete_key_id', true))),
    'Admin should be able to delete a key belonging to another user'
);

-- Test 26: non-admin cannot delete key belonging to another user, and gets the
-- answer an unknown key id gets: a refusal of its own would tell the caller
-- that the key id exists.
-- Generate a fresh key for user2 first
SELECT authenticate_as('user2');

DO $$
DECLARE
    v_key TEXT;
BEGIN
    v_key := generate_api_key(0, 'Key non-admin cannot delete')->>'api_key';
    PERFORM set_config('test.nonadmin_delete_key_id', extract_api_key_id(v_key), true);
END $$;

SELECT authenticate_as('user1');
SELECT throws_ok(
    format($$ SELECT delete_api_key('%s') $$, current_setting('test.nonadmin_delete_key_id', true))::text,
    '90402',
    'API key not found',
    'Non-admin is told that a key belonging to another user does not exist'
);

RESET ROLE;
SELECT ok(
    (SELECT EXISTS (SELECT 1 FROM _apikeys WHERE key_id = current_setting('test.nonadmin_delete_key_id', true))),
    'and the key belonging to the other user is still there'
);

-- =====================================================
-- TEST: an unknown target is refused with its own code
-- =====================================================
-- The admin check passes first, so the refusal below is the existence test and
-- nothing else. The user id is far above anything the sequence has issued.

SELECT authenticate_as('user3');

SELECT throws_ok(
    $$ SELECT generate_api_key(987654321) $$,
    '90401',
    'User with id ${user_id} does not exist',
    'generate_api_key refuses a user id that does not exist'
);

SELECT is(
    catch_error_hint($$ SELECT generate_api_key(987654321) $$),
    '{"user_id": 987654321}'::jsonb,
    'generate_api_key 90401 hint carries the user id'
);

SELECT throws_ok(
    $$ SELECT list_api_keys(987654321) $$,
    '90401',
    'User with id ${user_id} does not exist',
    'list_api_keys refuses a user id that does not exist'
);

SELECT is(
    catch_error_hint($$ SELECT list_api_keys(987654321) $$),
    '{"user_id": 987654321}'::jsonb,
    'list_api_keys 90401 hint carries the user id'
);

-- A key id nobody holds gets the same answer whoever asks, so the refusal tells
-- a non-admin nothing about keys that belong to other users.
SELECT throws_ok(
    $$ SELECT delete_api_key('uk-nosuchkey00') $$,
    '90402',
    'API key not found',
    'delete_api_key refuses a key id that does not exist (administrator)'
);

SELECT authenticate_as('user1');

SELECT throws_ok(
    $$ SELECT delete_api_key('uk-nosuchkey00') $$,
    '90402',
    'API key not found',
    'delete_api_key refuses a key id that does not exist (plain user)'
);

-- =====================================================
-- TEST: the key of a disabled user
-- =====================================================
-- A disabled user is refused when the token is resolved, but the key itself
-- must not validate: validate_api_key is what mints the token, and a key that
-- validates also records a use that never happened. Enabling the user is all
-- it takes for the key to work again.
RESET ROLE;

UPDATE _apikeys SET last_used_at = '2026-01-01 12:34:00+00' WHERE key_id = 'sk-seed001002';
UPDATE users SET is_disabled = TRUE WHERE id = 1002;

SELECT is(
    common.validate_api_key('sk-seed001002-ab12cd340123456789abcdef01234567'), NULL,
    'validate_api_key returns NULL for the key of a disabled user'
);

SELECT is(
    (SELECT last_used_at FROM _apikeys WHERE key_id = 'sk-seed001002'),
    '2026-01-01 12:34:00+00'::timestamptz,
    'and does not record a use of it'
);

UPDATE users SET is_disabled = FALSE WHERE id = 1002;

SELECT is(
    common.validate_api_key('sk-seed001002-ab12cd340123456789abcdef01234567'), 1002::bigint,
    'the key validates again once the user is enabled'
);

SELECT * FROM finish();
ROLLBACK;

