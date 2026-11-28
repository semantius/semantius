-- =============================================================================
-- 30-postgrest-anon.sql  -  the PostgREST anonymous role (OpenAPI visibility)
-- =============================================================================
-- Baked into the semantius/postgres image. Runs once at first init, AFTER
-- 20-authenticator-login.sh (so semantius_authenticator exists and is LOGIN).
--
-- Pure SQL — no env var, so it is a .sql, not a .sh. `anon` is a PURELY PostgREST
-- concept (it appears nowhere in the extension); it is the role PostgREST SET
-- ROLEs into for requests with NO (or an invalid) bearer token. Its only job is
-- to let the token-less OpenAPI (Swagger) request at `/` succeed so a docs site
-- can load the spec. Combined with PGRST_OPENAPI_MODE=ignore-privileges,
-- PostgREST emits the FULL spec regardless of anon's privileges — so anon needs
-- NO table grants.
--
-- LOCKED DOWN: anon gets schema USAGE only, never SELECT/INSERT/... on any table.
-- A token-less data request therefore fails at the GRANT level (permission
-- denied) — before RLS is even consulted — so no data is exposed even by a table
-- that forgot its RLS policy. (Authenticated requests go via `authenticated`,
-- which holds the data privileges through its membership in `semantius_user`.)
--
-- The one function it may execute is get_file, the download of a signed file
-- URL, which an <img src> requests without a token. That privilege belongs to
-- semantius_anonymous, which the extension creates; anon gets it as a member,
-- WITH INHERIT TRUE: anon is NOINHERIT, and since PostgreSQL 16 a membership
-- granted without the option takes the member's NOINHERIT, which would give
-- anon none of its privileges.
-- -----------------------------------------------------------------------------

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        CREATE ROLE anon NOLOGIN NOSUPERUSER NOINHERIT;
        RAISE NOTICE 'Role anon created (NOLOGIN NOSUPERUSER NOINHERIT)';
    END IF;

    -- Structure visibility for the OpenAPI request; NOT data access.
    GRANT USAGE ON SCHEMA public TO anon;

    -- Signed file downloads (get_file) and nothing else.
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'semantius_anonymous') THEN
        GRANT semantius_anonymous TO anon WITH INHERIT TRUE;
    END IF;

    -- PostgREST logs in as semantius_authenticator and must be able to SET ROLE
    -- anon for unauthenticated requests. SET TRUE, INHERIT FALSE — same shape as
    -- its membership in `authenticated`.
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'semantius_authenticator') THEN
        GRANT anon TO semantius_authenticator WITH INHERIT FALSE, SET TRUE;
    END IF;
END
$$;
