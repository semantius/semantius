-- =====================================================
-- COMMON SCHEMA - Reusable Database Functions
-- =====================================================
-- Repeatable: the extension, the two API roles (guarded), the common schema
-- and its trigger function. The first tables are in 0020_settings.once.sql.

-- pgcrypto, for the API keys and the signed file URLs, lives in the schema
-- extensions, where hosted platforms such as Supabase keep it too. In public,
-- PostgREST would serve each of its functions as an RPC to every role, the
-- anonymous one included, because CREATE EXTENSION leaves them executable by
-- PUBLIC, and only their owner could take that back: of a trusted extension
-- that a non-superuser creates, as on Neon, that is the bootstrap superuser.
-- The schema is what this install controls instead. PostgREST does not expose
-- it, and no request role may use it: the Semantius functions that call
-- pgcrypto are SECURITY DEFINER and name it extensions.<function>, and
-- 9900_owner_hardening.sql lets the role they run as use the schema.
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

DO $$
DECLARE
    v_schema TEXT := (SELECT e.extnamespace::regnamespace::text FROM pg_extension e WHERE e.extname = 'pgcrypto');
BEGIN
    IF v_schema IS DISTINCT FROM 'extensions' THEN
        RAISE EXCEPTION 'pgcrypto must be installed in schema extensions, not in %', v_schema
            USING ERRCODE = '55000',
                  HINT = 'As the owner of the extension: ALTER EXTENSION pgcrypto SET SCHEMA extensions. Code that calls pgcrypto without a schema then needs extensions on its search_path.';
    END IF;
END $$;

-- Ensure the authenticated role exists (create it if missing)
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticated') THEN
        CREATE ROLE authenticated NOLOGIN;
        RAISE NOTICE 'Role authenticated created';
    END IF;
END
$$;

-- ======================================================================================================================
-- COMMON SCHEMA - neondb_owner cannot switch to authenticated, add a new role semantius_user inheriting authenticated
-- ======================================================================================================================

DO $$
BEGIN
    -- Check if semantius_user role is missing
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'semantius_user') THEN
        
        CREATE ROLE semantius_user INHERIT NOLOGIN;
        
            -- Grant authenticated to semantius_user
            GRANT semantius_user TO authenticated;

            -- Grant semantius_user to the installing role, but never to a
            -- superuser: it already bypasses every check, and the membership
            -- is a test artifact that survives DROP EXTENSION.
            IF NOT (SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user) THEN
                EXECUTE format('GRANT semantius_user TO %I', current_user);
            END IF;
        
        RAISE NOTICE 'Role semantius_user created with INHERIT and granted authenticated role';
    END IF;
END $$;

-- The anonymous request role: what a request without a token may do, which is
-- downloading a file through a signed URL (get_file,
-- 0470_tasks_files_comments.sql) and nothing else. The role PostgREST runs
-- such a request as has a different name per deployment (anonymous on Neon,
-- anon with the PostgREST of docker-postgres and the self-hosted stack), so
-- each deployment grants this role to its own WITH INHERIT TRUE: anon is
-- created NOINHERIT, and since PostgreSQL 16 a membership granted without the
-- option takes the member's NOINHERIT, which would give it none of the
-- privileges.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'semantius_anonymous') THEN
        CREATE ROLE semantius_anonymous NOLOGIN;
    END IF;
END $$;

GRANT USAGE ON SCHEMA public TO semantius_anonymous;

-- Let the installing role switch to semantius_anonymous, as it can to
-- semantius_user, so a test can act as a request without a token
-- (0507_test_file_downloads.sql). Since PostgreSQL 16 a non-superuser that
-- creates a role holds it only WITH ADMIN, and SET ROLE needs SET: without
-- this, neondb_owner on Neon and postgres on Supabase are refused (42501).
-- INHERIT FALSE: the installing role gains none of its privileges. Never a
-- superuser, which may switch to any role. Outside the creation above, so a
-- database whose role already exists gets it too (dropall keeps roles). A role
-- created by another role, which the installing one holds no ADMIN on, is
-- skipped with a NOTICE, as 0030_session_authenticator.sql does.
DO $$
BEGIN
    IF NOT (SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user) THEN
        BEGIN
            EXECUTE format('GRANT semantius_anonymous TO %I WITH INHERIT FALSE, SET TRUE', current_user);
        EXCEPTION WHEN insufficient_privilege THEN
            RAISE NOTICE 'Skipped GRANT semantius_anonymous TO %: it holds no ADMIN OPTION on semantius_anonymous, so a test cannot act as the anonymous role here; grant it as a privileged role if needed.', current_user;
        END;
    END IF;
END $$;

-- Create the common schema
CREATE SCHEMA IF NOT EXISTS common;

COMMENT ON SCHEMA common IS 'Shared database objects and functions used across multiple schemas';

-- Function to automatically update updated_at timestamp
--
-- updated_at and updated_by move together: updated_by is recorded by
-- common.stamp_audit_columns, which runs before the record rules, and this
-- trigger, which runs after them, is the one that knows whether the write
-- changed anything. A write that changed nothing keeps both. created_by and
-- updated_by are ignored in the comparison like updated_at: a_stamp_audit has
-- already given them the values the database records, so they can never be
-- what makes a write a change.
CREATE OR REPLACE FUNCTION common.update_updated_at_column()
RETURNS TRIGGER AS $$
DECLARE
    v_ignored TEXT[];
    v_old     JSONB;
BEGIN
    IF TG_NARGS > 0 THEN
        -- Generated columns are left out of the comparison. A stored or
        -- virtual generated column follows its base columns, so it can never
        -- be the sole reason for a bump, and PostgreSQL leaves its value in
        -- NEW unspecified inside a BEFORE trigger. The catalog read costs one
        -- indexed lookup per row and runs only for tables that opt in.
        SELECT array_agg(attname::text) INTO v_ignored
        FROM pg_attribute
        WHERE attrelid = TG_RELID AND attnum > 0 AND NOT attisdropped AND attgenerated <> '';
        -- Every operand is an array, never a bare string literal:
        -- with an untyped 'updated_at' on the right, PostgreSQL's || operator
        -- resolution picks the anyarray||anyarray candidate and tries to parse
        -- the literal as array syntax, raising "malformed array literal"
        -- instead of appending it as an element.
        v_ignored := TG_ARGV || COALESCE(v_ignored, ARRAY[]::TEXT[])
                     || ARRAY['updated_at', 'updated_by', 'created_by'];
        v_old := to_jsonb(OLD);
        IF (to_jsonb(NEW) - v_ignored) = (v_old - v_ignored) THEN
            NEW.updated_at := OLD.updated_at;
            -- Guarded: a table outside the data dictionary may use this
            -- trigger without having updated_by, and PL/pgSQL resolves the
            -- field only when the assignment runs.
            IF v_old ? 'updated_by' THEN
                NEW.updated_by := OLD.updated_by;
            END IF;
            RETURN NEW;
        END IF;
    END IF;
    NEW.updated_at := CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = common, pg_temp;

COMMENT ON FUNCTION common.update_updated_at_column() IS 'Trigger function to automatically update updated_at column on row modification. Given trigger arguments, first compares NEW and OLD ignoring updated_at, updated_by, created_by, any generated column and the named arguments; a row that agrees outside those columns keeps its updated_at and updated_by rather than bumping them, so a client cannot move them by resubmitting one either, and tables that pass no arguments keep the unconditional bump.';

-- Explicit: PostgreSQL grants EXECUTE to PUBLIC on every new function, and the
-- default-privilege revoke for `common` in 0020_settings.once.sql cannot take
-- that grant away (the comment there says why). A trigger function needs no EXECUTE
-- privilege to fire: PostgreSQL checks it once, at CREATE TRIGGER time. Every
-- CREATE TRIGGER naming this function is either a plain statement in a migration
-- (0070_rbac_schema.sql, 0140_dd_schema.sql), which the installer runs, or is
-- built by SECURITY DEFINER data dictionary code (0160_dd_functions.sql,
-- 0180_managed_enable.sql), which runs as the owner. Both already hold
-- EXECUTE without the PUBLIC grant.
REVOKE EXECUTE ON FUNCTION common.update_updated_at_column() FROM PUBLIC;

-- created_by and updated_by name the user who created a record and the one who
-- last changed it, and created_at says when it was created. They are the
-- record's audit trail, so a client does not choose them: anyone who can write
-- a record could otherwise make it look like another user's, or older than it
-- is. The value a write brings is replaced by the one the database records,
-- silently, as updated_at is, so a client that saves a whole record back works
-- unchanged.
--
-- A role with BYPASSRLS keeps what it sends, as at rbac.record_actor
-- (0100_rbac_rls.sql): a migration, a seed or an import that runs as the owner
-- may record who really wrote a row. It still gets the recorded value where it
-- sends nothing. The same exemption lets a foreign key's ON UPDATE CASCADE
-- through, which runs as the table's owner.
--
-- SECURITY INVOKER: inside a definer function current_user is the owner, and
-- every caller would be exempt. A data dictionary function that writes rows on
-- a caller's behalf runs as the owner, and its rows still name the caller,
-- because it sends no value for these columns.
CREATE OR REPLACE FUNCTION common.audit_value(p_sent anyelement, p_recorded anyelement)
RETURNS anyelement AS $$
    SELECT CASE
        WHEN p_sent IS NULL OR p_sent = p_recorded THEN p_recorded
        WHEN (SELECT r.rolbypassrls FROM pg_catalog.pg_roles r WHERE r.rolname = current_user) THEN p_sent
        ELSE p_recorded
    END;
$$ LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp;

COMMENT ON FUNCTION common.audit_value(anyelement, anyelement) IS
'The value an audit column takes: p_recorded, the value the database records, unless the write sent a different non-NULL p_sent and the current role has BYPASSRLS. Shared by common.stamp_audit_columns and the write routines of is_a and has_a entities.';

REVOKE EXECUTE ON FUNCTION common.audit_value(anyelement, anyelement) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.audit_value(anyelement, anyelement) TO semantius_user;

-- The trigger a_stamp_audit, BEFORE INSERT OR UPDATE on every table with the
-- audit columns. An INSERT records the caller in created_by and updated_by and
-- keeps the created_at it was sent, so an import keeps the dates of the
-- records it brings. An UPDATE keeps created_at and created_by and records the
-- caller in updated_by; update_<table>_updated_at gives updated_by back its old
-- value when the write changed nothing, which it can only tell after the rules.
--
-- The name sorts before compute_validate_trigger, so computed fields and
-- validation rules read the values the database records, not the ones a client
-- sent. It sorts after a_auto_order_*, a_ext_write_guard, a_is_a_dispatch,
-- a_raci_gate_on_* and a_rollup_guard, which refuse or reroute a write before
-- anything is recorded for it.
--
-- The caller is rbac.user_id_or_null(): NULL in a session without a user (a
-- migration, a seed), and on the users row of a first sign-in, which does not
-- exist yet when it is inserted. A context that cannot be read at all (a cached
-- user id that is not a number, which only a direct session can write) records
-- no user either rather than aborting the write, as audit.current_user_id
-- (0200_audit_log.sql) logs user 0 for it: the audit columns describe a write,
-- they do not decide whether it happens.
CREATE OR REPLACE FUNCTION common.stamp_audit_columns()
RETURNS TRIGGER AS $$
DECLARE
    v_caller BIGINT;
BEGIN
    BEGIN
        v_caller := rbac.user_id_or_null();
    EXCEPTION
        WHEN OTHERS THEN
            v_caller := NULL;
    END;
    IF TG_OP = 'INSERT' THEN
        NEW.created_by := common.audit_value(NEW.created_by, v_caller);
        NEW.updated_by := common.audit_value(NEW.updated_by, v_caller);
    ELSE
        NEW.created_at := common.audit_value(NEW.created_at, OLD.created_at);
        NEW.created_by := common.audit_value(NEW.created_by, OLD.created_by);
        -- An unchanged updated_by is the stored value sent back with the
        -- rest of the record, not a value the write brings.
        NEW.updated_by := common.audit_value(
            CASE WHEN NEW.updated_by IS DISTINCT FROM OLD.updated_by THEN NEW.updated_by END,
            v_caller);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = common, pg_temp;

COMMENT ON FUNCTION common.stamp_audit_columns() IS
'Trigger function of a_stamp_audit (BEFORE INSERT OR UPDATE): records the caller in created_by and updated_by on INSERT; keeps created_at and created_by and records the caller in updated_by on UPDATE. A value the write sends is replaced, unless the role has BYPASSRLS (common.audit_value). SECURITY INVOKER so that exemption tests the real caller.';

-- No EXECUTE for anyone: a trigger function needs none to fire (see above).
REVOKE EXECUTE ON FUNCTION common.stamp_audit_columns() FROM PUBLIC;
