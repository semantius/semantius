-- =====================================================
-- A function in public is API (0965)
-- =====================================================
-- PostgREST serves every function in `public` that the request role may execute
-- as POST /rpc/<name>, and a function whose one argument is a table's row type
-- as a computed column of that table. Its OpenAPI spec, which the self-hosted
-- compose files emit with ignore-privileges, lists every function in public to
-- anyone, executable or not. So public holds the API and nothing else: the
-- functions clients are meant to call (pg_temp.rpc_allowlist below) and the
-- computed columns the data dictionary generates. Every other function lives
-- in `common`, which PostgREST does not expose; one that a policy, a trigger
-- or a SECURITY INVOKER function needs at the caller's rights keeps its grant
-- to semantius_user there. pgcrypto lives in the schema extensions, which no
-- request role may use (0010_core.sql).
--
-- A new function in public fails TEST 1 until it is added to the allowlist,
-- and a grant to a role the allowlist does not name fails TEST 2, which is
-- the point: publishing a function, and to whom, is a decision, not a side
-- effect of where a helper happened to be created.
--
--   1. every function in public is on the allowlist or a generated computed
--      column
--   2. each of them is executable by exactly the roles it is meant for
--   3. every allowlisted function exists, so the list cannot rot
--   4. no role but the owners can create objects in public or common
--   5. no role but the owners can use the schema pgcrypto is in
--   6. every computed column takes its row as an unnamed parameter, so
--      PostgREST serves them as columns and not as RPCs
--   7. no table or view in public shares its name with a function there
BEGIN;

SELECT plan(7);

-- Signatures as proname(oidvectortypes(proargtypes)): argument types only, no
-- parameter names, so renaming a parameter does not touch the list. grantees
-- are the roles granted EXECUTE besides the owners; a role that holds one of
-- them (authenticated, a platform's anonymous role) reaches it through that.
CREATE TEMP TABLE rpc_allowlist (
    sig      TEXT PRIMARY KEY,
    grantees TEXT NOT NULL DEFAULT 'semantius_user'
) ON COMMIT DROP;
INSERT INTO pg_temp.rpc_allowlist (sig) VALUES
    ('delete_api_key(text)'),
    ('entity_name(tasks)'),
    ('evaluate_json_logic(jsonb, jsonb)'),
    ('fix_id_sequence(text)'),
    ('generate_api_key(bigint, text)'),
    ('get_file_content(text, text, text)'),
    ('get_file_url(text, text, text, integer)'),
    ('get_module_cubes(text)'),
    ('get_record_by_id(text, text)'),
    ('get_schema(text)'),
    ('get_user_cubes()'),
    ('get_userinfo()'),
    ('has_consultation(text, text, text)'),
    ('has_permission(text)'),
    ('is_raci_actor(text, text, text)'),
    ('list_api_keys(bigint)'),
    ('my_tasks()'),
    ('queue_archive(text, bigint)'),
    ('queue_delete(text, bigint)'),
    ('queue_pop(text)'),
    ('queue_read(text, integer, integer)'),
    ('record_ref_canonical(text)');
-- A signed file URL downloads without a login.
INSERT INTO pg_temp.rpc_allowlist (sig, grantees) VALUES
    ('get_file(text, text, text, text, bigint, integer, text)', 'semantius_anonymous, semantius_user');

-- The persisted entities have no is_a or has_a family. One is created here so
-- that every generator that writes a function has run before the inventory:
-- the family's views, write routines and dispatch, and on a family member a
-- select_rule, rules, a reference, a file and a filter field, read through the
-- subtype's view as well.
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix,
                      view_permission, edit_permission, select_rule, validation_rules)
VALUES ('rpcs_parties', 'Party', 'Parties', 1, 'typeid', 'rpcspty', 'public:read', 'admin',
        '{"==":[1,1]}'::jsonb,
        '[{"code":"99851","message":"always true","jsonlogic":{"==":[1,1]}}]'::jsonb);
INSERT INTO fields (table_name, field_name, title, format, field_order, reference_table, filter) VALUES
    ('rpcs_parties', 'owner_id', 'Owner',  'reference', 30, 'users', '{}'),
    ('rpcs_parties', 'amount',   'Amount', 'number',    40, '',      '{}'),
    ('rpcs_parties', 'doc',      'Doc',    'file',      50, '',      '{}'),
    ('rpcs_parties', 'is_big',   'Is big', 'filter',    60, '',
     '{"filter": {">": [{"var": "amount"}, 100]}}');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix,
                      id_refentity, view_permission, edit_permission)
VALUES ('rpcs_people', 'Person', 'People', 1, 'is_a', 'rpcsppl', 'rpcs_parties', 'public:read', 'admin');
INSERT INTO entities (table_name, singular_label, plural_label, module_id, id_type,
                      id_refentity, view_permission, edit_permission)
VALUES ('rpcs_party_notes', 'Party Note', 'Party Notes', 1, 'has_a', 'rpcs_parties', 'public:read', 'admin');

-- Every function in public, with what makes it allowed there and who may
-- execute it.
--
-- A computed column is one the generators wrote, which their marker at the top
-- of its body says (dd_generated_body), under a name and on a row type the
-- data dictionary's rows call for: one argument of the row type of an
-- entity's relation, named _label, <f>_label for a reference or parent field,
-- attached_to_label for the attached_to field, <f>_url for a file field, <f>
-- for a filter, or <f>_get for a multi-reference (dd_computed_column_name, the
-- generators' own naming), or <type>_links for an is_a type of an attachable entity. Fields are read through
-- dd_family_fields, as the generators read them, so the inherited fields of an
-- is_a or has_a entity count. A hand-written function of such a name is no
-- computed column.
--
-- Grantees are read from the ACL rather than from has_function_privilege for a
-- fixed set of request roles, so a grant to PUBLIC, to a role a platform adds
-- or to any role created later shows up. A function without an ACL is
-- executable by PUBLIC (acldefault). The owner is left out, and so is
-- semantius_owner, the role SECURITY DEFINER code runs as, which owns the
-- functions after 9900_owner_hardening.sql.
CREATE TEMP TABLE public_functions ON COMMIT DROP AS
WITH computed AS (
    SELECT x.name, to_regtype(format('public.%I', e.table_name))::oid AS rowtype
      FROM entities e
     CROSS JOIN LATERAL (
           SELECT '_label'
           UNION ALL
           SELECT CASE WHEN f.ctype = 'attached_to' THEN 'attached_to_label'
                       ELSE common.dd_computed_column_name(f.format, f.field_name) END
             FROM common.dd_family_fields(e.table_name) f
            WHERE f.ctype = 'attached_to'
               OR common.dd_computed_column_name(f.format, f.field_name) IS NOT NULL
           UNION ALL
           SELECT e.table_name || '_links' WHERE common.dd_type_links_sql(e.table_name) IS NOT NULL
         ) AS x(name)
)
SELECT p.proname || '(' || oidvectortypes(p.proargtypes) || ')' AS sig,
       a.grantees AS allowlist_grantees,
       coalesce(p.proargnames[1], '') = '' AS unnamed_parameter,
       (p.pronargs = 1
        AND p.prosrc ~ '^[[:space:]]*-- Generated by rebuild_entity_(function_columns|filter_functions|multi_references)\M'
        AND EXISTS (SELECT 1 FROM computed c
                     WHERE c.name = p.proname AND c.rowtype = p.proargtypes[0])) AS computed_column,
       (SELECT string_agg(r.name, ', ' ORDER BY r.name)
          FROM (SELECT DISTINCT CASE g.grantee WHEN 0 THEN 'PUBLIC'
                                ELSE g.grantee::regrole::text END AS name
                  FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) g
                 WHERE g.privilege_type = 'EXECUTE'
                   AND g.grantee <> p.proowner
                   AND g.grantee IS DISTINCT FROM to_regrole('semantius_owner')::oid) r) AS grantees
  FROM pg_proc p
  LEFT JOIN pg_temp.rpc_allowlist a ON a.sig = p.proname || '(' || oidvectortypes(p.proargtypes) || ')'
 WHERE p.pronamespace = 'public'::regnamespace;

-- =====================================================
-- TEST 1: public holds the API, nothing else
-- =====================================================

SELECT is(
    (SELECT string_agg(sig, ', ' ORDER BY sig)
       FROM pg_temp.public_functions
      WHERE allowlist_grantees IS NULL AND NOT computed_column),
    NULL,
    'every function in public is on the RPC allowlist or a generated computed column'
);

-- =====================================================
-- TEST 2: each is executable by exactly the roles it is meant for
-- =====================================================
-- An RPC by the roles its allowlist row names, a computed column by the
-- request role.

SELECT is(
    (SELECT string_agg(sig || ': ' || coalesce(grantees, 'nobody'), '; ' ORDER BY sig)
       FROM pg_temp.public_functions
      WHERE grantees IS DISTINCT FROM CASE
                WHEN allowlist_grantees IS NOT NULL THEN allowlist_grantees
                WHEN computed_column THEN 'semantius_user'
            END),
    NULL,
    'every function in public is executable by exactly the roles it is meant for'
);

-- =====================================================
-- TEST 3: every allowlisted function exists
-- =====================================================

SELECT is(
    (SELECT string_agg(sig, ', ' ORDER BY sig)
       FROM pg_temp.rpc_allowlist
      WHERE to_regprocedure('public.' || sig) IS NULL),
    NULL,
    'every function on the RPC allowlist exists in public'
);

-- =====================================================
-- TEST 4: nobody but the owners creates objects in public or common
-- =====================================================
-- Functions pin search_path = public, pg_temp and call the helpers in common
-- with the schema. A role that could create a function in public could put
-- one of its own in front of a name SECURITY DEFINER code calls unqualified,
-- and one in common an overload that a qualified call resolves to; either way
-- definer code would run it. Read from the ACL, like the grantees above, so
-- any grantee counts.

SELECT is(
    (SELECT string_agg(n.nspname || ': ' || CASE a.grantee WHEN 0 THEN 'PUBLIC'
                                                ELSE a.grantee::regrole::text END,
                       ', ' ORDER BY n.nspname, a.grantee)
       FROM pg_namespace n
      CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a
      WHERE n.nspname IN ('public', 'common')
        AND a.privilege_type = 'CREATE'
        AND a.grantee <> n.nspowner
        AND a.grantee IS DISTINCT FROM to_regrole('semantius_owner')::oid),
    NULL,
    'no role but the owners can create objects in public or common'
);

-- =====================================================
-- TEST 5: no request role can use the schema pgcrypto is in
-- =====================================================
-- CREATE EXTENSION leaves pgcrypto's functions executable by PUBLIC, and only
-- their owner can take that back, which on a platform such as Neon is the
-- bootstrap superuser. A role that may not use their schema cannot call them,
-- and PostgREST, which does not expose the schema, cannot serve them. pgcrypto
-- in public, where every role has USAGE, fails here.

SELECT is(
    (SELECT coalesce(string_agg(n.nspname || ': ' || CASE a.grantee WHEN 0 THEN 'PUBLIC'
                                                         ELSE a.grantee::regrole::text END,
                                ', ' ORDER BY a.grantee), 'none')
       FROM pg_extension e
       JOIN pg_namespace n ON n.oid = e.extnamespace
      CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a
      WHERE e.extname = 'pgcrypto'
        AND a.privilege_type = 'USAGE'
        AND a.grantee <> n.nspowner
        AND a.grantee IS DISTINCT FROM to_regrole('semantius_owner')::oid),
    'none',
    'no role but the owners can use the schema pgcrypto is in'
);

-- =====================================================
-- TEST 6: the computed columns are no RPCs
-- =====================================================
-- PostgREST serves a function of one row-type parameter as a computed column
-- either way, and also under /rpc when the parameter has a name. Without one,
-- a client selects _label, <fk>_label, attached_to_label, <f>_url, a filter
-- and a multi-reference's <f>_get as columns and cannot call them with a row
-- of its own making.

SELECT is(
    (SELECT string_agg(sig, ', ' ORDER BY sig)
       FROM pg_temp.public_functions
      WHERE computed_column AND NOT unnamed_parameter),
    NULL,
    'every computed column takes its row as an unnamed parameter, so PostgREST serves none of them as an RPC'
);

-- =====================================================
-- TEST 7: no table or view shares its name with a function
-- =====================================================
-- The Neon Data API routes GET /<name> to a function of that name in public,
-- whatever its arguments, and the table or view of the same name is then no
-- longer readable. The data dictionary names its computed columns so that no
-- table can carry their names (dd_computed_column_name), and
-- reserve_table_namespace (0180_managed_enable.sql) refuses an entity named
-- like any function in public; this pins the catalog as a whole, the
-- functions a migration defines included.

SELECT is(
    (SELECT string_agg(DISTINCT p.proname, ', ' ORDER BY p.proname)
       FROM pg_proc p
       JOIN pg_class c ON c.relname = p.proname
                      AND c.relnamespace = 'public'::regnamespace
                      AND c.relkind IN ('r', 'v', 'm', 'f', 'p')
      WHERE p.pronamespace = 'public'::regnamespace),
    NULL,
    'no table or view in public shares its name with a function there'
);

SELECT * FROM finish();
ROLLBACK;
