-- =====================================================
-- RBAC warm-path permission checks (0320)
-- =====================================================
-- A warm permission check enters one PL/pgSQL frame and does not resolve the
-- caller's identity: the cache test is inlined into the checkers, so a warm
-- check calls neither rbac.uid() nor rbac.ensure_context_initialized().
-- Calling them would cost a second frame and resolve the identity before the
-- "already initialized" shortcut, which would then sit behind all of the work
-- it is meant to skip.
--
-- Two properties have to hold with the test inlined, and this file pins both.
--
-- 1. ORDERING. Each checker carries its own copy of the bearer-session
--    test, and every copy must stay ahead of the cache read. The app.* settings
--    are ordinary GUCs that whoever holds the session can overwrite, and no
--    checker can tell a value written by rbac from one written by the client.
--    Behind PostgREST or an app server that is harmless, because the client
--    never runs SQL. A PostgreSQL 18 OAuth bearer session does run SQL as the
--    request role, so there the cache is not trusted at any point. A copy that
--    read the cache before testing for a bearer session would silently trust a
--    forged context in exactly that case.
--    pgTAP cannot open a bearer session (system_user cannot be faked), so the
--    ordering is asserted structurally here and exercised for real by
--    `pgdocker/test_bearer_cache.ts`.
--
-- 2. NO NEW WAY IN. A session carrying no valid claims at all is refused on
--    the warm path too: it compares app.current_external_id with
--    request.jwt.claim.sub, so such a session takes the cold path, where
--    rbac.uid() refuses it. This is NOT a fix for the client-writable cache
--    and is not needed in a supported deployment - behind PostgREST or an app
--    server the client never runs SQL and cannot write app.* in the first
--    place.
--
-- The speed itself is measured, not asserted: call counting needs
-- track_functions, which is superuser-only, and the suite runs against
-- whatever DATABASE_URL names.
BEGIN;

SELECT plan(22);

-- =====================================================
-- GROUP 1: structure - the inlined test, and its ordering
-- =====================================================
-- A checker that delegates the cache test to ensure_context_initialized()
-- instead of carrying it does not mention app.context_initialized at all, so
-- these are the assertions that fail for it.
SELECT ok(strpos(p.prosrc, 'app.context_initialized') > 0,
    'has_permission: reads the context cache itself, rather than only delegating')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'has_permission';

SELECT ok(strpos(p.prosrc, 'app.context_initialized') > 0,
    'has_any_permission: tests the context cache itself')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'has_any_permission';

-- The `> 0` half is required: strpos returns 0 when the needle is absent,
-- which would satisfy `<` vacuously and let a checker with no bearer test pass.
SELECT ok(strpos(p.prosrc, 'oauth:%') > 0
      AND strpos(p.prosrc, 'oauth:%') < strpos(p.prosrc, 'app.context_initialized'),
    'has_permission: the bearer test precedes the cache read')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'has_permission';

SELECT ok(strpos(p.prosrc, 'oauth:%') > 0
      AND strpos(p.prosrc, 'oauth:%') < strpos(p.prosrc, 'app.context_initialized'),
    'has_any_permission: the bearer test precedes the cache read')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'has_any_permission';

SELECT ok(strpos(p.prosrc, 'oauth:%') > 0
      AND strpos(p.prosrc, 'oauth:%') < strpos(p.prosrc, 'app.context_initialized'),
    'ensure_context_initialized: the bearer test precedes the cache read')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'ensure_context_initialized';

-- rbac.user_id() carries the same inlined test as the other two: it is called
-- once per audited row on every write path, not only once per transaction, so
-- it cannot afford to delegate to ensure_context_initialized() on a warm hit.
SELECT ok(strpos(p.prosrc, 'app.context_initialized') > 0,
    'user_id: reads the context cache itself, rather than only delegating')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'user_id';

SELECT ok(strpos(p.prosrc, 'oauth:%') > 0
      AND strpos(p.prosrc, 'oauth:%') < strpos(p.prosrc, 'app.context_initialized'),
    'user_id: the bearer test precedes the cache read')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'user_id';

-- rbac.context_is_warm() is the fifth copy, in SQL, for the readers a filter
-- function inlines (rbac.caller_id, rbac.caller_role_ids). The `<` half also
-- fails for a copy that stopped reading the cache itself: strpos then returns
-- 0 for app.context_initialized.
SELECT ok(strpos(p.prosrc, 'oauth:%') > 0
      AND strpos(p.prosrc, 'oauth:%') < strpos(p.prosrc, 'app.context_initialized'),
    'context_is_warm: the bearer test precedes the cache read')
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'rbac' AND p.proname = 'context_is_warm';

-- ensure_context_initialized calls rbac.uid() exactly once: the cold-path call
-- serves the bearer branch too, so its once-per-transaction notice needs no
-- call of its own. strpos cannot count repeats, so this counts by string length
-- instead: each occurrence removed by replace() shortens prosrc by exactly
-- length('rbac.uid()').
SELECT is(
    (SELECT (length(p.prosrc) - length(replace(p.prosrc, 'rbac.uid()', ''))) / length('rbac.uid()')
     FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'rbac' AND p.proname = 'ensure_context_initialized'),
    1,
    'ensure_context_initialized: exactly one rbac.uid() call serves both the bearer and cold branches'
);

-- The hot path tests system_user itself rather than calling this helper, which
-- must still exist: whoami reports through it and 0250 pins its result.
SELECT is(rbac.is_bearer_session(), false,
    'is_bearer_session: still present and false in a SCRAM session');

-- =====================================================
-- GROUP 2: a genuine warm cache is used (positive controls)
-- =====================================================
SELECT authenticate_as('user2');
SELECT rbac.has_permission('nwind:view');   -- cold pass populates the cache

SELECT is(rbac.has_permission('nwind:view'), true,
    'warm hit: has_permission returns the held permission');
SELECT is(rbac.has_any_permission('nwind:view', 'admin'), true,
    'warm hit: has_any_permission returns the held permission');

-- The two assertions above would pass just as well if every call rebuilt the
-- context from scratch, so they do not show the cache is used. These do: user2
-- does not hold admin and a rebuild would never produce it, so a TRUE answer can
-- only have come from the cached string. The subject is left untouched, which is
-- what separates this from the forged cache in GROUP 3 - same tampering, but
-- consistent with the session's own claims, so the warm path accepts it.
SELECT set_config('app.user_permissions', 'admin,nwind:view', true);
SELECT is(rbac.has_permission('admin'), true,
    'warm hit: has_permission answers from the cache, not from a rebuild');
SELECT is(rbac.has_any_permission('admin'), true,
    'warm hit: has_any_permission answers from the cache, not from a rebuild');
SELECT isnt(nullif(current_setting('app.current_user_id', true), ''), NULL,
    'app.current_user_id is populated whenever app.context_initialized is true');

-- Same idea, for rbac.user_id(): a session-written but self-consistent
-- app.current_user_id is trusted on the warm path rather than rebuilt from a
-- fresh lookup. 1099 is not user2's real id; a rebuild would return that
-- instead.
SELECT set_config('app.current_user_id', '1099', true);
SELECT is(rbac.user_id(), 1099::bigint,
    'warm hit: user_id answers from the cache, not from a rebuild');

-- =====================================================
-- GROUP 3: a session-written cache naming another subject is not used
-- =====================================================
-- user2 keeps its own valid claims and rewrites the cache to claim user3's
-- identity and the admin permission. A shortcut that only asked whether the
-- cache exists would return TRUE here; the warm path also compares the cached
-- subject with request.jwt.claim.sub, so both checkers rebuild instead.
SELECT set_config('app.user_permissions',    'admin', true);
SELECT set_config('app.context_initialized', 'true',  true);
SELECT set_config('app.current_external_id', 'user3', true);

SELECT is(rbac.has_permission('admin'), false,
    'forged cache: has_permission rebuilds and denies a permission user2 lacks');
SELECT is(rbac.has_any_permission('admin'), false,
    'forged cache: has_any_permission rebuilds and denies it too');

-- =====================================================
-- GROUP 4: no claims at all is still refused
-- =====================================================
-- Property 2 of the header: a session with no valid claims is refused, even
-- with a session-written warm cache.
RESET ROLE;
SET ROLE semantius_user;
SELECT set_config('request.jwt.claim.sub',  '', true);
SELECT set_config('request.jwt.claim.role', '', true);
SELECT set_config('app.user_permissions',    'admin', true);
SELECT set_config('app.context_initialized', 'true',  true);
SELECT set_config('app.current_external_id', 'user3', true);

SELECT throws_ok(
    $$ SELECT rbac.has_permission('admin') $$,
    '42501', NULL,
    'no claims: a session-written warm cache does not authenticate the session');

SELECT throws_ok(
    $$ SELECT rbac.has_permission('') $$,
    '42501', NULL,
    'no claims: a blank permission name still raises rather than returning FALSE');

SELECT throws_ok(
    $$ SELECT rbac.user_id() $$,
    '42501', NULL,
    'no claims: a session-written warm cache does not authenticate user_id() either');

-- Positive control for the assertion above: the blank name itself is what
-- returns FALSE, once the session is authenticated.
RESET ROLE;
SELECT authenticate_as('user2');
SELECT is(rbac.has_permission('  '), false,
    'authenticated: a blank permission name returns FALSE');

SELECT * FROM finish();
ROLLBACK;
