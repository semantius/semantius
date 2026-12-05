-- =====================================================
-- PUBLIC FUNCTIONS
-- =====================================================
-- User-facing functions in the public schema
-- These provide convenient access to RBAC and user information
-- =====================================================

-- =====================================================
-- GET USER MODULES (Helper function)
-- =====================================================
-- Get modules the current user has permission to view
-- This function manually filters modules by permission since it may be
-- called from a SECURITY DEFINER context where RLS is bypassed
-- Used internally by get_userinfo()
CREATE OR REPLACE FUNCTION public.get_user_modules()
RETURNS JSONB AS $$
BEGIN
    RETURN COALESCE(
        (SELECT jsonb_agg(to_jsonb(m) ORDER BY m.module_name)
        FROM modules m
        WHERE rbac.has_any_permission('admin', m.view_permission)),
        '[]'::jsonb
    );
END;
-- STABLE: writes no row, so PostgREST serves it over GET.
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_user_modules IS 
'Returns modules array filtered by RLS. Used internally by get_userinfo().';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.get_user_modules() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_user_modules() TO semantius_user;

-- =====================================================
-- GET USER INFO
-- =====================================================

-- Get current authenticated user's information
-- Returns the user record from the users table for the current JWT as JSON
-- IMPORTANT: This function creates/updates the user record and updates last_seen
-- Clients should call this function when they detect a new login to initialize the user
-- A disabled user is refused (42501, hint code 90013, raised by
-- rbac.upsert_user_from_jwt) before anything is written: the token is valid,
-- but the principal may not use the system, so a sign-in must not succeed.
CREATE OR REPLACE FUNCTION public.get_userinfo()
RETURNS JSONB AS $$
DECLARE
    v_external_id TEXT;
    v_email TEXT;
    v_display_name TEXT;
    v_first_name TEXT;
    v_last_name TEXT;
    v_user_id BIGINT;
    v_result JSONB;
    v_roles JSONB;
    v_permissions JSONB;
    v_modules JSONB;
BEGIN
    -- Get current user from JWT
    v_external_id := rbac.uid();

    -- A date-time sent with no offset is read in the session's zone before any of
    -- our code runs, and the API's durations follow the session's interval style.
    -- Only the database defaults set in 0020_settings.once.sql make those right, and
    -- a plain logical restore drops them without an error. So a session without them
    -- is refused here, at the start of a login, instead of storing the wrong instant
    -- unnoticed. The live values are read rather than the stored defaults because
    -- they are what this connection actually uses.
    IF current_setting('TimeZone') <> 'UTC' OR current_setting('IntervalStyle') <> 'iso_8601' THEN
        RAISE EXCEPTION 'Database ${database} must run in UTC with ISO 8601 durations, but this session has time zone ${time_zone} and interval style ${interval_style}. Run ALTER DATABASE ${database} SET timezone = ''UTC'' and ALTER DATABASE ${database} SET intervalstyle = ''iso_8601'', then reconnect.'
            USING ERRCODE = '90011',
                  HINT = jsonb_build_object('database', current_database(),
                                            'time_zone', current_setting('TimeZone'),
                                            'interval_style', current_setting('IntervalStyle'))::text;
    END IF;

    -- Get claims from JWT
    v_email := current_setting('request.jwt.claim.email', true);
    v_display_name := current_setting('request.jwt.claim.name', true);
    v_first_name := current_setting('request.jwt.claim.given_name', true);
    v_last_name := current_setting('request.jwt.claim.family_name', true);

    -- Create or update user record and update last_seen
    v_user_id := rbac.upsert_user_from_jwt(v_external_id, v_email, v_display_name, v_first_name, v_last_name);
    
    -- Verify user was created/found successfully
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Failed to create or find user: external_id = ${external_id}'
            USING ERRCODE = '90008',
                  HINT = jsonb_build_object('external_id', v_external_id)::text;
    END IF;

    -- Build roles array with role details
    SELECT COALESCE(jsonb_agg(
        jsonb_build_object(
            'role_id', r.id,
            'role_name', r.role_name,
            'description', r.description,
            'module_id', r.module_id,
            'assigned_at', ur.assigned_at
        ) ORDER BY r.role_name
    ), '[]'::jsonb)
    INTO v_roles
    FROM user_roles ur
    JOIN roles r ON ur.role_id = r.id
    WHERE ur.user_id = v_user_id;
    
    -- Build permissions array (all effective permissions including inherited)
    SELECT COALESCE(jsonb_agg(
        permission_name ORDER BY permission_name
    ), '[]'::jsonb)
    INTO v_permissions
    FROM rbac.get_user_permissions_by_id(v_user_id);

    -- Prime the context cache with the permissions just computed above, rather
    -- than leaving get_user_modules() -> has_any_permission() to reach
    -- ensure_context_initialized() and resolve the identical set a second time.
    -- The recursive permission query is the expensive part of this function, and
    -- on a first login it would otherwise run twice in one call.
    PERFORM set_config('app.current_user_id', v_user_id::TEXT, true);
    PERFORM set_config('app.current_external_id', v_external_id, true);
    PERFORM set_config('app.user_permissions', COALESCE(
        (SELECT string_agg(p.value #>> '{}', ',' ORDER BY p.value #>> '{}')
         FROM jsonb_array_elements(v_permissions) AS p(value)),
        ''
    ), true);
    PERFORM set_config('app.context_initialized', 'true', true);
    -- As in rbac.ensure_context_initialized: the role ids rbac.caller_role_ids()
    -- kept belong to the context this replaces.
    PERFORM set_config('app.current_role_ids', '', true);

    -- Build modules array (filtered by permissions via helper function)
    v_modules := public.get_user_modules();
    
    -- Build the final JSON result
    SELECT jsonb_build_object(
        'user_id', u.id,
        'external_id', u.external_id,
        'email', u.email,
        'display_name', u.display_name,
        'first_name', u.first_name,
        'last_name', u.last_name,
        'is_disabled', u.is_disabled,
        'created_at', u.created_at,
        'updated_at', u.updated_at,
        'last_seen', u.last_seen,
        'roles', v_roles,
        'permissions', v_permissions,
        'modules', v_modules
    )
    INTO v_result
    FROM users u
    WHERE u.id = v_user_id;
    
    -- Final safety check (should never be NULL after previous validations)
    IF v_result IS NULL THEN
        RAISE EXCEPTION 'Unexpected error: unable to build user info JSON for user_id = ${user_id}'
            USING ERRCODE = '90010',
                  HINT = jsonb_build_object('user_id', v_user_id)::text;
    END IF;
    
    RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_userinfo IS
'Returns complete user profile with roles, permissions, and modules. Creates/updates user from JWT claims (email, name, given_name, family_name). Call on login. A disabled user is refused with 42501 (hint code 90013) and nothing is written.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.get_userinfo() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_userinfo() TO semantius_user;

-- =====================================================
-- GET SCHEMA CHILDREN
-- =====================================================

-- Get child relationships for a table
-- Returns an array of fields that reference the given table with format='parent'
-- Each child entry includes: fields.id, fields.title, entities.singular_label,
-- entities.plural_label, entities.id_column, entities.label_column
--
-- As SECURITY DEFINER this function reads entities and fields without their
-- RLS, and it is reachable as an RPC by every signed-in user. So it applies
-- the catalog's visibility rule (0150_dd_bootstrap.once.sql) itself, through
-- dd_entity_viewable: a child is listed only when the caller sees the child's
-- entity, and only under a parent the caller sees. Without that, it would
-- hand any caller the names, labels and key columns of the entities that hang
-- off a table, which RLS keeps from it. A parent the caller may not see
-- answers with the empty list, as a table that does not exist or is nobody's
-- parent does, so the answer does not say whether it exists.
CREATE OR REPLACE FUNCTION public.get_schema_children(p_table_name TEXT)
RETURNS JSON AS $$
DECLARE
    v_result JSON;
BEGIN
    PERFORM rbac.uid();

    IF NOT dd_entity_viewable(p_table_name) THEN
        RETURN '[]'::json;
    END IF;

    SELECT COALESCE(
        json_agg(
            json_build_object(
                'id', f.id,
                'title', f.title,
                'singular_label', e.singular_label,
                'plural_label', e.plural_label,
                'singular_label_parent', f.singular_label_parent,
                'plural_label_parent', f.plural_label_parent,
                'id_column', e.id_column,
                'label_column', e.label_column
            ) ORDER BY f.id
        ),
        '[]'::json
    )
    INTO v_result
    FROM fields f
    JOIN entities e ON f.table_name = e.table_name
    WHERE dd_reference_target(f.reference_table) = p_table_name
      AND f.format = 'parent'
      AND dd_entity_viewable(e.table_name);

    RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_schema_children IS 
'Returns array of child relationships (fields with format=''parent'') that reference the given table, limited to the child entities the caller sees in the catalog (dd_entity_viewable); empty when the caller does not see the table itself, as for a table that does not exist. Each entry contains field id, title, and the child entity''s singular_label, plural_label, id_column, and label_column.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.get_schema_children(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_schema_children(TEXT) TO semantius_user;

-- =====================================================
-- THE SHAPE OF A KEY (Internal helper)
-- =====================================================

-- A Typed Id or Typed Number key, and every reference to one, is described by
-- its shape: both are key types, not field formats (the format stays string),
-- so the schema is where a client learns what a valid value looks like. The
-- pattern accepts any valid prefix; which prefix a new id must carry, and the
-- digits of a Typed Number, are enforced by the database on insert, and a
-- reference may hold ids minted under an entity's earlier prefix or digits.
-- The property of a key or a reference carries it, and the items of a
-- multi-reference.
CREATE OR REPLACE FUNCTION public.dd_key_pattern(p_key_type REGTYPE)
RETURNS JSONB AS $$
    SELECT CASE p_key_type
        WHEN 'common.typeid'::regtype
        THEN jsonb_build_object('pattern', '^([a-z]([a-z_]{0,61}[a-z])?_)?[0-7][0123456789abcdefghjkmnpqrstvwxyz]{25}$')
        WHEN 'common.typenumber'::regtype
        THEN jsonb_build_object('pattern', '^[A-Za-z][A-Za-z0-9]{0,9}-[0-9]{1,18}$')
        ELSE '{}'::jsonb
    END
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.dd_key_pattern(REGTYPE) IS
'The JSON Schema pattern of a key of the given type, {"pattern": ...} for a Typed Id or Typed Number key, {} for any other. Used by dd_schema_properties.';

REVOKE EXECUTE ON FUNCTION public.dd_key_pattern(REGTYPE) FROM PUBLIC;

-- =====================================================
-- SCHEMA PROPERTIES OF AN ENTITY (Internal helper)
-- =====================================================

-- The JSON Schema property of every field of an entity's record, in order,
-- with whether the field is required. The fields are dd_family_fields: for an
-- is_a or has_a entity its root's and every level's fields first, each marked
-- with "inherited_from": <the entity that owns it>, then its own. p_own_only
-- keeps the entity's own fields without its key, which is how a has_a base
-- lists its extensions. Not granted: build_schema_for_table, the one caller,
-- runs as the definer and has made the permission check.
CREATE OR REPLACE FUNCTION public.dd_schema_properties(p_table_name TEXT, p_own_only BOOLEAN)
RETURNS TABLE (field_name TEXT, sort_order NUMERIC, property JSONB, is_required BOOLEAN) AS $$
    WITH ent AS (
        SELECT e.id_column, e.id_type FROM entities e WHERE e.table_name = p_table_name
    ),
    ordered_fields AS (
        SELECT
            f.table_name AS owner,
            f.ordinality AS ord,
            f.field_name,
            f.format,
            f.title,
            f.description,
            f.default_value,
            f.input_type,
            f.width,
            f.field_order,
            CASE WHEN jsonb_typeof(f.enum_values) = 'array' THEN f.enum_values ELSE NULL END AS enum_values,
            f.reference_table,
            f.reference_delete_mode,
            f.ctype,
            f.searchable,
            f.cube_type,
            f.singular_label_parent,
            f.plural_label_parent,
            f.unique_value,
            f."precision",
            f.relationship_label,
            f.input_type_rule,
            -- Join with tables to get id_column and label_column when reference_table is set
            -- COALESCE to empty string is intentional: provides consistent output when referenced table
            -- doesn't exist or is missing columns. The JSON assembly below emits
            -- these four only for a field whose format is a reference, whose
            -- reference_table is not empty and whose referenced entity the
            -- caller sees, so an empty string never reaches the output as a value.
            COALESCE(t.id_column, '') AS reference_table_id_column,
            COALESCE(t.label_column, '') AS reference_table_label_column,
            COALESCE(t.singular_label, '') AS reference_table_singular_label,
            COALESCE(t.plural_label, '') AS reference_table_plural_label,
            -- Whether the caller sees the referenced entity in the catalog. The
            -- four values above come from that entity's own row, which RLS hides
            -- from a caller who does not see it, so they are left out for that
            -- caller: of the target, the property keeps reference_table, the
            -- name the field row itself holds, and the key type of the target,
            -- which its own column follows (key_type and json_type below),
            -- and nothing else.
            (t.table_name IS NOT NULL AND dd_entity_viewable(t.table_name)) AS reference_visible,
            -- The key type the property holds a value of: the entity's own for
            -- its key column (dd_key_type), the referenced entity's for a
            -- reference and the target's for a multi-reference
            -- (dd_reference_lookup), as the key column declares it, so an is_a
            -- or has_a key is its root's Typed Id or Typed Number. An entity
            -- without a table has no key column yet, so there it is the type
            -- its id_type will give the key, as field_data_type types a
            -- reference to it. Drives the key pattern below. It describes the
            -- values of this field, so it stays when the referenced entity is
            -- hidden, as the JSON type does.
            CASE
                WHEN f.table_name = p_table_name AND f.field_name = ent.id_column
                THEN coalesce(dd_key_type(p_table_name), dd_id_type_data_type(ent.id_type)::regtype)
                ELSE lk.key_type::regtype
            END AS key_type,
            -- The property's JSON type. A reference takes the type of the key it
            -- points at, so entities/permissions come out "string" and users
            -- "integer"; a hard-coded list of text-keyed tables would go stale the
            -- first time an entity changes its key. A multi-reference is an
            -- array, whose items are typed as a reference to its target.
            field_json_type(f.format, f.reference_table) AS json_type,
            CASE WHEN f.format = 'multi-reference' THEN field_json_type('reference', lk.target) END AS items_json_type,
            lk.junction,
            lk.named_field,
            lk.back_field,
            lk.reference_table_name,
            f.rollup,
            f.filter,
            ent.id_column AS entity_id_column,
            ent.id_type AS entity_id_type
        FROM dd_family_fields(p_table_name) WITH ORDINALITY AS f
        CROSS JOIN ent
        -- What the field points at (dd_reference_lookup): for a reference the
        -- entity of <table>:<field>, whose property keeps the stored value,
        -- filter included, for the client to split; for a multi-reference the
        -- target its junction's named field points at, resolved as the field
        -- was, with the named field's own reference_table as the pick list.
        LEFT JOIN LATERAL dd_reference_lookup(f.format, f.reference_table, f.table_name, f.field_name) lk ON TRUE
        LEFT JOIN entities t ON t.table_name = lk.target
        WHERE NOT p_own_only
           OR (f.table_name = p_table_name AND f.field_name <> ent.id_column)
    )
    SELECT
        field_name,
        (ord::numeric * 1000) AS sort_order,
        (jsonb_build_object(
            'type', json_type,
            'title', title,
            'description', description,
            'inputMode', input_type,
            'width', width,
            'field_order', field_order
        ) ||
        -- Add ctype field if present
        CASE
            WHEN ctype IS NOT NULL AND ctype != ''
            THEN jsonb_build_object('ctype', ctype)
            ELSE '{}'::jsonb
        END ||
        -- Add is_core field — derived from ctype, not stored (core =
        -- dd_ctype_is_core, which leaves the derived rollup marker out)
        jsonb_build_object('is_core', dd_ctype_is_core(ctype)) ||
        -- Add searchable field
        jsonb_build_object('searchable', searchable) ||
        -- Add cube_type field
        jsonb_build_object('cube_type', cube_type) ||
        -- Add unique_value field
        jsonb_build_object('unique_value', unique_value) ||
        -- Add precision only for number formats
        CASE
            WHEN format_to_json_type(format)::text = '"number"'
            THEN jsonb_build_object('precision', "precision")
            ELSE '{}'::jsonb
        END ||
        -- Add input_type_rule only when a non-empty JsonLogic rule is set
        CASE
            WHEN input_type_rule IS NOT NULL AND input_type_rule != '{}'::jsonb
            THEN jsonb_build_object('input_type_rule', input_type_rule)
            ELSE '{}'::jsonb
        END ||
        jsonb_build_object('format', format) ||
        -- A rollup field carries its definition (0440_rollup.sql), so a client
        -- can show what the value is computed from.
        CASE
            WHEN rollup <> '{}'::jsonb
            THEN jsonb_build_object('rollup', rollup)
            ELSE '{}'::jsonb
        END ||
        -- A filter field has no column: its value is computed by the function
        -- <field>(<entity>) from its definition, so a client reads it by
        -- naming it and never writes it.
        CASE
            WHEN format = 'filter'
            THEN jsonb_build_object('filter', filter, 'writable', false)
            ELSE '{}'::jsonb
        END ||
        -- A field of an is_a or has_a entity's record that one of its bases
        -- owns: it is written through this entity like its own fields, and
        -- changed in the data dictionary through the entity that owns it.
        CASE
            WHEN owner <> p_table_name
            THEN jsonb_build_object('inherited_from', owner)
            ELSE '{}'::jsonb
        END ||
        -- A Typed Id or Typed Number key, and every reference to one, is
        -- described by its shape (dd_key_pattern).
        CASE WHEN format = 'multi-reference' THEN '{}'::jsonb ELSE dd_key_pattern(key_type) END ||
        -- A multi-reference: an array of its target's keys, described by the
        -- type and shape of one key; the value stored, the junction it reads
        -- through, and in reference_table_name the table its lookup reads, the
        -- named field's own reference_table with the filter of its pick list,
        -- which a client splits as it splits reference_table. A client reads
        -- the field by its name and writes the array to <field>_set, which this
        -- property does not describe; the convention belongs to the format.
        CASE
            WHEN format = 'multi-reference' AND junction IS NOT NULL
            THEN jsonb_build_object(
                'items', jsonb_build_object('type', items_json_type) || dd_key_pattern(key_type),
                'reference_table', reference_table,
                'relationship_label', relationship_label,
                'junction', jsonb_build_object('table', junction, 'field', named_field, 'back_field', back_field),
                'reference_table_name', reference_table_name
            )
            ELSE '{}'::jsonb
        END ||
        -- Add enum field if enum_values is present
        CASE
            WHEN enum_values IS NOT NULL AND jsonb_array_length(enum_values) > 0
            THEN jsonb_build_object('enum', effective_enum_values(input_type, enum_values))
            ELSE '{}'::jsonb
        END ||
        -- Add reference_table field if format is 'reference' or 'parent'
        CASE
            WHEN dd_is_fk_format(format) AND reference_table != ''
            THEN jsonb_build_object(
                'reference_table', reference_table,
                'reference_delete_mode', reference_delete_mode,
                'relationship_label', relationship_label
            )
            ELSE '{}'::jsonb
        END ||
        -- and what it takes from the referenced entity's row, for a caller who
        -- sees it; for a multi-reference, its target's
        CASE
            WHEN (dd_is_fk_format(format) OR format = 'multi-reference') AND reference_table != '' AND reference_visible
            THEN jsonb_build_object(
                'reference_table_id_column', reference_table_id_column,
                'reference_table_label_column', reference_table_label_column,
                'reference_table_singular_label', reference_table_singular_label,
                'reference_table_plural_label', reference_table_plural_label
            )
            ELSE '{}'::jsonb
        END ||
        -- Add singular_label_parent / plural_label_parent for parent fields when set
        CASE
            WHEN format = 'parent' AND singular_label_parent != ''
            THEN jsonb_build_object(
                'singular_label_parent', singular_label_parent,
                'plural_label_parent', plural_label_parent
            )
            ELSE '{}'::jsonb
        END ||
        -- Add default field separately to handle type conversion properly
        CASE
            -- A filter field is never written, so it has no default, and a
            -- multi-reference is written through its write column.
            WHEN format IN ('filter', 'multi-reference') THEN '{}'::jsonb
            -- Enum: use effective default (its explicit default, else '')
            WHEN format = 'enum' THEN
                jsonb_build_object('default', effective_enum_default(default_value, input_type, enum_values))
            WHEN default_value IS NOT NULL AND trim(default_value) != '' THEN
                CASE
                    -- The current-user default comes back as written, as CURRENT_DATE does
                    -- on a date: the schema describes the field, not one caller, and the
                    -- database fills in the id when a write leaves the field out. It is
                    -- not a number, so it never reaches the integer cast below.
                    WHEN dd_is_current_user_default(format, reference_table, default_value)
                        THEN jsonb_build_object('default', trim(default_value))
                    WHEN json_type::text = '"integer"' THEN jsonb_build_object('default', (default_value::BIGINT))
                    WHEN json_type::text = '"number"' THEN jsonb_build_object('default', (default_value::NUMERIC))
                    WHEN json_type::text = '"boolean"' THEN jsonb_build_object('default', (default_value::BOOLEAN))
                    WHEN json_type::text IN ('"object"', '"array"') THEN jsonb_build_object('default', default_value::jsonb)
                    -- For strings, trim quotes if present (handles SQL literal strings like 'active')
                    ELSE jsonb_build_object('default', trim(both '''' from default_value))
                END
            -- For string types without explicit default, add empty string default. Not for a
            -- reference to a text-keyed entity (permissions, entities): its column is nullable
            -- and '' names no row, so a client that saves the default fails the foreign key.
            -- With no default the client starts it empty and leaves it out of the write, as it
            -- does for a reference to an integer-keyed entity.
            -- Nor for the key: '' is not a key a text entity may be saved
            -- under, and a uuid or Typed Id key is generated when it is left out.
            WHEN json_type::text = '"string"' AND NOT dd_is_fk_format(format)
                 AND coalesce(ctype, '') <> 'id' THEN jsonb_build_object('default', '')
            -- For JSON types without explicit default, add empty object default
            WHEN format IN ('json', 'jsonlogic', 'jsonlogic-select', 'jsonlogic-filter', 'jsonlogic-validation',
                            'jsonlogic-computed', 'jsonlogic-input-type', 'jsonlogic-rollup', 'file')
                THEN jsonb_build_object('default', '{}'::jsonb)
            ELSE '{}'::jsonb
        END) AS property,
        -- The key is required when the caller supplies it (bigint, text) and
        -- left out when the database generates it or, for has_a, when it is
        -- optional.
        ((field_name = entity_id_column AND entity_id_type IN ('bigint', 'text'))
         OR (is_nullable(format) = FALSE
             AND field_name != entity_id_column
             AND field_name NOT IN ('created_at', 'updated_at')
             AND default_value IS NULL
             AND format NOT IN ('json', 'jsonlogic', 'jsonlogic-select', 'jsonlogic-filter', 'jsonlogic-validation',
                                'jsonlogic-computed', 'jsonlogic-input-type', 'jsonlogic-rollup', 'file', 'filter'))) AS is_required
    FROM ordered_fields
    ORDER BY ord;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.dd_schema_properties(TEXT, BOOLEAN) IS
'The JSON Schema property and the required flag of every field of an entity''s record (dd_family_fields), in order; inherited fields carry inherited_from. With p_own_only, the entity''s own fields without its key. Used by build_schema_for_table.';

REVOKE EXECUTE ON FUNCTION public.dd_schema_properties(TEXT, BOOLEAN) FROM PUBLIC;

-- =====================================================
-- GET SCHEMA FOR TABLE (Internal helper)
-- =====================================================

-- Helper that builds a schema JSON for a single table. Self-gating: it applies the
-- catalog's visibility check itself and raises, for a table the caller may not
-- see, the undefined_table of a missing one, so it is safe to expose directly to
-- the request role.
-- Used by get_schema()/get_schemas()/get_*_cubes() so any future change applies to all.
CREATE OR REPLACE FUNCTION public.build_schema_for_table(p_table_name TEXT)
RETURNS JSON AS $$
DECLARE
    v_table_record RECORD;
    v_result JSON;
    v_cache_version TEXT;
    v_db_version    TEXT;
    v_properties    JSON;
    v_required      JSON;
    v_extensions    JSON;
    v_attach_targets JSON;
    v_attachables   JSON;
BEGIN
    PERFORM rbac.uid();

    SELECT * INTO v_table_record
    FROM entities
    WHERE table_name = p_table_name;

    -- The visibility check. build_schema_for_table is granted to the request
    -- role and reachable as /rpc/build_schema_for_table, and as SECURITY
    -- DEFINER it reads entities and fields without their RLS. So it applies
    -- the check of get_schema() itself, and a direct call answers as
    -- get_schema() does: the schema goes only to a caller who sees the
    -- entity's row in entities (dd_entity_viewable). Anybody else gets the
    -- error of a table that has no entities row, raised by the same
    -- statement, so that no field of it, the context with its line number
    -- included, tells the two apart. Without the check, every caller would
    -- get here the entities and fields rows that RLS keeps from it. Its four
    -- callers make the same check before they call.
    IF NOT FOUND OR NOT dd_entity_viewable(p_table_name) THEN
        SELECT value INTO v_cache_version FROM _settings WHERE name = 'cache_version';
        SELECT value INTO v_db_version    FROM _settings WHERE name = 'db_version';
        RAISE EXCEPTION 'Table "%" not found in entities', p_table_name
            USING ERRCODE = 'undefined_table',
                  DETAIL = json_build_object('cache_current', v_cache_version IS NOT NULL AND v_db_version IS NOT NULL AND v_cache_version >= v_db_version)::text;
    END IF;

    -- Build properties object from fields
    -- Each field becomes a property with JSON Schema attributes (dd_schema_properties).
    -- Derived composed-label columns are surfaced as ORDINARY properties, discriminated only by
    -- ctype (_label / fk_label) and ordered so each <fk>_label sits immediately after its
    -- field. They are read-only computed columns (writable:false) and absent from the fields
    -- catalog / read_field.
    --
    -- The computed column <f>_url of a file field is not reported. It signs a
    -- download URL for each row, which runs the read check of get_record_by_id
    -- per record, and a client that selects every property reported here would
    -- pay that on every list it reads. A client selects <f>_url by name when it
    -- needs a link, or calls get_file_url with the entity, id and field the
    -- file's value holds (common.file_blobs).
    WITH family AS (
        SELECT f.*, f.ordinality AS ord
        FROM dd_family_fields(p_table_name) WITH ORDINALITY AS f
    ),
    label_props AS (
        SELECT
            '_label'::text AS field_name,
            (COALESCE((SELECT ord FROM family WHERE dd_ctype_is_label(ctype) ORDER BY ord LIMIT 1), 1)::numeric * 1000 + 1) AS sort_order,
            jsonb_build_object(
                'type', 'string', 'format', 'text',
                'title', v_table_record.singular_label,
                'description', 'Composed, human-readable label folded from the parent chain',
                'inputMode', 'readonly', 'width', 'default',
                'field_order', COALESCE((SELECT field_order FROM family
                                         WHERE dd_ctype_is_label(ctype)
                                         ORDER BY ord LIMIT 1), 1),
                'ctype', '_label', 'is_core', false, 'searchable', false,
                'writable', false, 'selectable', true,
                'source', NULLIF(v_table_record.label_parent, '')
            ) AS property_value
        UNION ALL
        SELECT
            f.field_name || '_label',
            (f.ord::numeric * 1000 + 1) AS sort_order,
            jsonb_build_object(
                'type', 'string', 'format', 'text',
                'title', f.title,
                -- The referenced entity's label only for a caller who sees
                -- that entity; anybody else gets the name of the entity the
                -- field holds. The entity alone, without a :<field> filter:
                -- these name where the label comes from.
                'description', 'Composed label of the referenced '
                               || COALESCE(e2.singular_label, dd_reference_target(f.reference_table)),
                'inputMode', 'readonly', 'width', 'default',
                'field_order', f.field_order,
                'ctype', 'fk_label', 'is_core', false, 'searchable', false,
                'writable', false, 'selectable', true,
                'reference_table', dd_reference_target(f.reference_table),
                'source', jsonb_build_object('field', f.field_name, 'reference_table', dd_reference_target(f.reference_table))
            )
        FROM family f
        LEFT JOIN entities e2 ON e2.table_name = dd_reference_target(f.reference_table)
                             AND dd_entity_viewable(e2.table_name)
        WHERE public.dd_is_fk_format(f.format)
          AND f.reference_table <> ''
          -- collision-aware: a real column owning the <fk>_label name wins, so add no phantom
          AND NOT EXISTS (SELECT 1 FROM family f2
                          WHERE f2.field_name = f.field_name || '_label')
    ),
    field_props AS (
        SELECT * FROM public.dd_schema_properties(p_table_name, FALSE)
    ),
    all_props AS (
        SELECT field_name, sort_order, property AS property_value
        FROM field_props
        UNION ALL
        SELECT field_name, sort_order, property_value FROM label_props
    )
    SELECT COALESCE((SELECT json_object_agg(field_name, property_value ORDER BY sort_order)
                       FROM all_props), '{}'::json),
           COALESCE((SELECT json_agg(field_name ORDER BY sort_order)
                       FROM field_props WHERE is_required), '[]'::json)
      INTO v_properties, v_required;

    -- A has_a base lists the extensions its records may have, those the
    -- caller sees, each with its own fields.
    SELECT json_agg(json_build_object(
               'table', x.table_name,
               'properties', COALESCE((SELECT json_object_agg(p.field_name, p.property ORDER BY p.sort_order)
                                         FROM public.dd_schema_properties(x.table_name, TRUE) p), '{}'::json),
               'required', COALESCE((SELECT json_agg(p.field_name ORDER BY p.sort_order)
                                       FROM public.dd_schema_properties(x.table_name, TRUE) p
                                      WHERE p.is_required), '[]'::json))
             ORDER BY x.table_name)
      INTO v_extensions
      FROM entities x
     WHERE x.id_refentity = p_table_name
       AND x.id_type = 'has_a'
       AND dd_entity_viewable(x.table_name);

    -- An attachable entity (0450_attachables.sql) names its target entities,
    -- and every entity the attachable entities whose records can be attached
    -- to its records, a base's included; each only as far as the caller sees
    -- it. attachables is on every schema, empty where nothing can be attached,
    -- so a client reads it without first asking whether it is there. Each
    -- entry carries what a client needs to offer the attachable entity
    -- without fetching its schema: its labels, its icon and the permissions
    -- that gate it. They come from an entities row the caller sees, whose
    -- columns entities' RLS hands it anyway, so they tell it nothing RLS
    -- keeps from it.
    IF v_table_record.attachable THEN
        SELECT COALESCE(json_agg(ea.target ORDER BY ea.target), '[]'::json)
          INTO v_attach_targets
          FROM entity_attachables ea
         WHERE ea.attachable = p_table_name
           AND dd_entity_viewable(ea.target);
    END IF;
    -- From entities rather than entity_attachables: an attachable entity
    -- switched on for both a subtype and its base is listed once.
    SELECT COALESCE(json_agg(json_build_object(
               'entity_name', e.table_name,
               'singular_label', e.singular_label,
               'plural_label', e.plural_label,
               'icon_name', e.icon_name,
               'view_permission', e.view_permission,
               'edit_permission', e.edit_permission) ORDER BY e.table_name), '[]'::json)
      INTO v_attachables
      FROM entities e
     WHERE e.table_name IN (SELECT ea.attachable
                              FROM entity_attachables ea
                             WHERE ea.target IN (SELECT a.table_name FROM dd_ancestors(p_table_name) a))
       AND dd_entity_viewable(e.table_name);

    -- Build the final JSON Schema result. The derived _label / <fk>_label columns are ordinary
    -- entries inside `properties` (marked by ctype _label / fk_label) — there is no separate list.
    -- children: fields in other tables that reference this one with format='parent'.
    -- module_slug rides inside `table` next to module_id because the id alone is a dead end
    -- for a client: get_module_cubes() matches on modules.module_slug, so a consumer holding
    -- only the numeric id must fetch the module list before it can ask for the rest of the
    -- cube. The slug is the module's URL identifier and carries nothing the modules RLS
    -- policy protects, so handing it out to a caller who sees the entity leaks nothing.
    -- The rest of the module row is a different matter: settings, dashboard_config, the
    -- three permission columns and the default_*_role_ids are readable only with 'admin' or
    -- the module's own view_permission, which this SECURITY DEFINER function bypasses, and
    -- an entity's view_permission is often public:read. They stay in get_user_modules().
    -- The write columns <field>_set of the multi-references of entities
    -- (entities.attachables) are left out of it: they are NULL in storage, and
    -- the schema does not describe them anywhere.
    -- "extensions" is present only on a has_a base, "attachable" and "attach_targets" only
    -- on an attachable entity; "attachables" is always present, [] on an entity that is no
    -- target. json_object_agg over the ordered pairs keeps the key order a client sees,
    -- which a jsonb concatenation would not; the keys after additionalProperties are left
    -- out when they have no value.
    SELECT json_object_agg(k.key, k.value ORDER BY k.n)
      INTO v_result
      FROM (VALUES
          (1, '$schema', to_json('https://semantius.com/meta/sem-schema/v1'::text)),
          (2, '$id', to_json('https://example.com/schemas/' || p_table_name || '.schema.json')),
          (3, 'title', to_json(v_table_record.singular_label)),
          (4, 'description', to_json(v_table_record.description)),
          (5, 'table', to_json(to_jsonb(v_table_record)
                  - dd_multi_reference_write_columns('entities')
                  || jsonb_build_object(
                  'module_slug',
                  (SELECT m.module_slug FROM modules m WHERE m.id = v_table_record.module_id)))),
          (6, 'type', to_json('object'::text)),
          (7, 'properties', v_properties),
          (8, 'required', v_required),
          (9, 'children', public.get_schema_children(p_table_name)),
          (10, 'additionalProperties', to_json(false)),
          (11, 'extensions', v_extensions),
          (12, 'attachable', CASE WHEN v_table_record.attachable THEN to_json(true) END),
          (13, 'attach_targets', v_attach_targets),
          (14, 'attachables', v_attachables)
      ) AS k(n, key, value)
     WHERE k.n <= 10 OR k.value IS NOT NULL;

    RETURN v_result;
END;
-- STABLE: it only reads the data dictionary, and its callers get_schema, get_schemas,
-- get_module_cubes and get_user_cubes are STABLE already. Raising is not a side
-- effect, and PostgREST serves a STABLE function over GET.
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.build_schema_for_table IS
'Builds a schema JSON for a single table. Self-gating: returns it only to a caller who sees the entity in the catalog (dd_entity_viewable: admin, or the view_permission or edit_permission of every level an is_a/has_a entity is stored in) and raises for anybody else exactly the error of a missing table, matching get_schema(). The properties are those of the whole record, inherited ones marked inherited_from; a reference to an entity the caller does not see carries its name and nothing taken from its row. A has_a base lists the extensions the caller sees; an attachable entity attachable (true) and the target entities the caller sees (attach_targets); every entity lists the attachable entities the caller sees whose records can be attached to its records (attachables: entity_name, singular_label, plural_label, icon_name, view_permission, edit_permission), an empty array where there are none. Used by get_schema()/get_schemas()/get_module_cubes()/get_user_cubes() for consistent output from a single implementation.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.build_schema_for_table(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.build_schema_for_table(TEXT) TO semantius_user;

-- =====================================================
-- GET SCHEMA
-- =====================================================

-- Get schema information for a table in extended JSON Schema format
-- Returns JSON Schema with table metadata and properties
-- Raises an error when the table is not found
CREATE OR REPLACE FUNCTION public.get_schema(p_table_name TEXT)
RETURNS JSON AS $$
DECLARE
    v_cache_version TEXT;
    v_db_version    TEXT;
BEGIN
    PERFORM rbac.uid();

    IF NOT dd_entity_viewable(p_table_name) THEN
        SELECT value INTO v_cache_version FROM _settings WHERE name = 'cache_version';
        SELECT value INTO v_db_version    FROM _settings WHERE name = 'db_version';
        RAISE EXCEPTION 'Table "%" not found in entities', p_table_name
            USING ERRCODE = 'undefined_table',
                  DETAIL = json_build_object('cache_current', v_cache_version IS NOT NULL AND v_db_version IS NOT NULL AND v_cache_version >= v_db_version)::text;
    END IF;

    RETURN public.build_schema_for_table(p_table_name);
END;
-- STABLE: writes no row.
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_schema IS 
'Returns table schema in extended JSON Schema format with table metadata in a table object and fields as properties. Raises undefined_table, "not found in entities", if the table is not found or the caller does not see it in the catalog, the same error for both.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.get_schema(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_schema(TEXT) TO semantius_user;

-- =====================================================
-- GET SCHEMAS
-- =====================================================

-- Get schemas for multiple tables in extended JSON Schema format
-- Accepts a comma-separated list of table names
-- Returns a JSON array of schemas, one per table
-- Each schema uses the same format as get_schema()
-- Raises an error if any table is not found or the caller does not see it in
-- the catalog: one statement raises both, as in get_schema()
CREATE OR REPLACE FUNCTION public.get_schemas(p_table_names TEXT)
RETURNS JSON AS $$
DECLARE
    v_table_name TEXT;
    v_schemas JSON[] := ARRAY[]::JSON[];
    v_schema JSON;
BEGIN
    PERFORM rbac.uid();

    FOREACH v_table_name IN ARRAY string_to_array(p_table_names, ',')
    LOOP
        v_table_name := trim(v_table_name);
        -- Skip blank entries that result from leading/trailing commas or spaces
        IF v_table_name = '' THEN
            CONTINUE;
        END IF;

        -- Raise error if table not found in entities metadata
        IF NOT dd_entity_viewable(v_table_name) THEN
            RAISE EXCEPTION 'Table "%" not found in entities', v_table_name
                USING ERRCODE = 'undefined_table';
        END IF;

        v_schema := public.build_schema_for_table(v_table_name);
        v_schemas := array_append(v_schemas, v_schema);
    END LOOP;

    RETURN array_to_json(v_schemas);
END;
-- STABLE: writes no row.
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_schemas IS 
'Returns an array of table schemas in extended JSON Schema format for the given comma-separated list of table names. Raises an error (undefined_table) if any table is not found or the current user does not see it in the catalog, the same error for both, matching the error behavior of get_schema(). Delegates per-table schema building to build_schema_for_table().';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.get_schemas(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_schemas(TEXT) TO semantius_user;

-- =====================================================
-- PING
-- =====================================================

CREATE OR REPLACE FUNCTION public.ping()
RETURNS TABLE(
    server_time TIMESTAMPTZ,
    current_user_name TEXT,
    current_role_name TEXT,
    session_user_name TEXT
) AS $$
BEGIN
    RETURN QUERY SELECT 
        NOW() as server_time,
        current_user::TEXT as current_user_name,
        current_role::TEXT as current_role_name,
        session_user::TEXT as session_user_name;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.ping IS 
'Returns the current server timestamp and user information as a table. Useful for testing connectivity and server time.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.ping() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.ping() TO semantius_user;

-- =====================================================
-- HAS PERMISSION (public RPC wrapper)
-- =====================================================

-- Thin public-schema wrapper over rbac.has_permission() so the permission
-- check is reachable as a PostgREST RPC (POST /rpc/has_permission with body
-- {"p_permission_name": "..."}). The rbac schema itself is not exposed by
-- PostgREST, so callers cannot invoke rbac.has_permission() directly.
--
-- Companion RACI operators is_raci_actor(text,text,text) and
-- has_consultation(text,text,text) are already public-schema functions
-- granted to semantius_user (see 0370_raci.sql), so they are already
-- reachable as /rpc/is_raci_actor and /rpc/has_consultation. Only
-- has_permission needed a public wrapper.
--
-- Returns TRUE when the current authenticated user holds the named
-- permission; FALSE otherwise. Never throws for a missing permission
-- (mirrors rbac.has_permission semantics); rbac.uid() still enforces that
-- a valid JWT context is present.
CREATE OR REPLACE FUNCTION public.has_permission(p_permission_name TEXT)
RETURNS BOOLEAN AS $$
BEGIN
    PERFORM rbac.uid();
    RETURN rbac.has_permission(p_permission_name);
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.has_permission IS
'Public RPC wrapper over rbac.has_permission(). Returns TRUE when the current authenticated user holds the named permission. Exposed in the public schema so PostgREST can serve it as /rpc/has_permission, since the rbac schema is not exposed.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.has_permission(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.has_permission(TEXT) TO semantius_user;

-- =====================================================
-- GET MODULE CUBE
-- =====================================================

-- Returns schemas for all entities that form the "cube" for a given module:
--   1. All entities that directly belong to the module.
--   2. All entities referenced via the reference_table field of any field
--      that belongs to one of those module entities the caller sees. Every
--      entity references users through created_by and updated_by, so
--      without that condition the cube of a module the caller sees nothing
--      of would still hold users.
-- Entities are sorted alphabetically and deduplicated. Tables the caller does
-- not see in the catalog (dd_entity_viewable) are silently skipped.
-- Returns a JSON array of schemas in the same format as get_schema().
-- The p_module_name parameter is matched against modules.module_slug (URL-safe
-- identifier), not modules.module_name. The parameter name is preserved for
-- PostgREST RPC wire compatibility.
CREATE OR REPLACE FUNCTION public.get_module_cubes(p_module_name TEXT)
RETURNS SETOF JSON AS $$
DECLARE
    v_table_record RECORD;
    v_schema JSON;
BEGIN
    PERFORM rbac.uid();

    -- Yields the entity row, not just its name, so the loop needs no second
    -- lookup; the join is also the existence test for reference_table.
    FOR v_table_record IN
        SELECT DISTINCT e.table_name, e.view_permission
        FROM entities e
        WHERE e.table_name IN (
            -- All entities belonging to the module
            SELECT me.table_name
            FROM entities me
            JOIN modules m ON m.id = me.module_id
            WHERE m.module_slug = p_module_name

            UNION

            -- All entities referenced via reference_table from fields of module
            -- entities. Not through a multi-reference, whose reference_table
            -- names its junction: the cube has no column to join it by.
            SELECT dd_reference_target(f.reference_table)
            FROM fields f
            JOIN entities fe ON fe.table_name = f.table_name
            JOIN modules m ON m.id = fe.module_id
            WHERE m.module_slug = p_module_name
              AND f.reference_table != ''
              AND f.format <> 'multi-reference'
              AND dd_entity_viewable(fe.table_name)
        )
        ORDER BY e.table_name
    LOOP
        -- build_schema_for_table checks again: it is self-gating as an RPC of
        -- its own, and the repeat is a second get_record_by_id of its row.
        IF dd_entity_viewable(v_table_record.table_name) THEN
            v_schema := public.build_schema_for_table(v_table_record.table_name);
            IF v_schema IS NOT NULL THEN
                RETURN NEXT v_schema;
            END IF;
        END IF;
    END LOOP;
END;
-- STABLE: writes no row.
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_module_cubes IS
'Returns a JSON array of schemas (same format as get_schema()) for the distinct set of entities that form the logical cube for a given module: all entities belonging to the module plus all entities referenced via reference_table from fields of those entities the caller sees. The p_module_name parameter is matched against modules.module_slug (URL-safe identifier), not modules.module_name; the parameter name is preserved for PostgREST RPC wire compatibility. Tables the caller does not see in the catalog (dd_entity_viewable: admin, or the view_permission or edit_permission of every level) are silently skipped.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.get_module_cubes(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_module_cubes(TEXT) TO semantius_user;

-- =====================================================
-- GET USER CUBES
-- =====================================================

-- Returns schemas for all entities across all modules that the caller sees in
-- the catalog (dd_entity_viewable). Referenced tables are not additionally
-- included — they will already appear when the caller sees them directly.
-- Returns a JSON array of schemas in the same format as get_schema().
CREATE OR REPLACE FUNCTION public.get_user_cubes()
RETURNS SETOF JSON AS $$
DECLARE
    v_table_record RECORD;
    v_schema JSON;
BEGIN
    PERFORM rbac.uid();

    FOR v_table_record IN
        SELECT e.table_name, e.view_permission
        FROM entities e
        ORDER BY e.table_name
    LOOP
        IF dd_entity_viewable(v_table_record.table_name) THEN
            v_schema := public.build_schema_for_table(v_table_record.table_name);
            IF v_schema IS NOT NULL THEN
                RETURN NEXT v_schema;
            END IF;
        END IF;
    END LOOP;
END;
-- STABLE: writes no row.
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION public.get_user_cubes IS
'Returns a JSON array of schemas (same format as get_schema()) for all entities that the caller sees in the catalog (dd_entity_viewable: admin, or the view_permission or edit_permission of every level), across all modules.';

-- Revoke default PUBLIC execute, then grant only to semantius_user
REVOKE EXECUTE ON FUNCTION public.get_user_cubes() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_user_cubes() TO semantius_user;

-- =====================================================
-- FIX ID SEQUENCE
-- =====================================================

-- After an import writes explicit ids, the id sequence lags behind them and the
-- next ordinary insert fails with 23505. This moves the entity's sequence past
-- them: past max(id), or for a Typed Number key the entity's counter past the
-- highest number its prefix has. dd_id_sequence_sync (0160_dd_functions.sql)
-- does both, and answers NULL for a key without a sequence of its own, a
-- has_a extension among them: its new keys come from its base's counter,
-- which is moved through the base.
--
-- Callable by whoever may insert into the table: the entity's edit_permission,
-- held by a caller who sees the entity in the catalog (dd_entity_viewable).
-- The edit permission alone does not show an is_a or has_a entity whose base
-- the caller does not see, and without the second check such an entity would
-- answer NULL, which says that it exists. Non-admins get the same 42501 (90106)
-- for an unknown table as for a denied or hidden one. Never 42P01, whose 404
-- reads as "no such RPC".
-- SECURITY DEFINER because the request role cannot setval, and under RLS its
-- max(id) would miss the rows it cannot see.
-- The lock keeps inserts out between max() and setval: of the table, or of the
-- family's root table, which holds every typenumber key. While it waits, every
-- later writer of the table queues behind it, so lock_timeout caps the wait at
-- 2 s and the timeout becomes 90232 (retry) instead of 55P03 (HTTP 500).
-- The sequence is never lowered: that would re-issue the ids of deleted rows.
-- A table the definer does not own fails at the LOCK with 42501.
CREATE OR REPLACE FUNCTION public.fix_id_sequence(p_table TEXT)
RETURNS BIGINT AS $$
DECLARE
    v_edit_permission TEXT;
    v_next BIGINT;
BEGIN
    PERFORM rbac.uid();

    SELECT e.edit_permission INTO v_edit_permission
    FROM public.entities e
    WHERE e.table_name = p_table;

    -- edit_permission is NOT NULL, so NULL here means there is no such entity.
    IF v_edit_permission IS NULL AND rbac.has_permission('admin') THEN
        RAISE EXCEPTION 'Table ${table} is not an entity'
            USING ERRCODE = '90231',
                  HINT = jsonb_build_object('table', p_table)::text;
    END IF;
    IF v_edit_permission IS NULL OR NOT rbac.has_permission(v_edit_permission)
       OR NOT dd_entity_viewable(p_table) THEN
        RAISE EXCEPTION 'Permission denied: cannot fix the id sequence of ${table}'
            USING ERRCODE = 'insufficient_privilege',
                  HINT = jsonb_build_object('code', '90106', 'table', p_table)::text;
    END IF;

    BEGIN
        v_next := dd_id_sequence_sync(p_table, FALSE);
    EXCEPTION WHEN lock_not_available THEN
        RAISE EXCEPTION 'Table ${table} is busy, try again'
            USING ERRCODE = '90232',
                  HINT = jsonb_build_object(
                      'table', p_table,
                      'hint', 'Another transaction is writing to ${table}. Retry when it has finished.')::text;
    END;
    RETURN v_next;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp SET lock_timeout = '2s';

COMMENT ON FUNCTION public.fix_id_sequence(TEXT) IS
'Moves the id sequence of an entity table past its highest id, or the counter of a Typed Number key past the highest number of the entity''s prefix, after an import wrote explicit ids. Returns the next id or number, or NULL when the key has neither, as for a has_a entity, whose new keys come from its base. Requires the entity''s edit_permission and that the caller sees the entity in the catalog (dd_entity_viewable); anybody else gets 42501 (90106). An unknown table answers that 42501 too, and 90231 to a holder of admin. Never lowers the sequence; gives up with 90232 when the table stays locked by another writer for 2 s.';

REVOKE EXECUTE ON FUNCTION public.fix_id_sequence(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fix_id_sequence(TEXT) TO semantius_user;
