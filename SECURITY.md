# Security policy

## Reporting a vulnerability

Please report privately, not as a public issue.

Use GitHub's private
[security advisory](https://github.com/semantius/semantius/security/advisories/new)
form. It is the only reporting channel, and it is private until an advisory is
published.

Include enough to reproduce it: the extension version or commit, how the
database is reached (PostgREST, an app server in session mode, a direct
connection), the role and permissions of the caller, and what an attacker
gets. A proof of concept is welcome and never required.

You will get an acknowledgment within three working days and an assessment
within ten. If we disagree that something is a vulnerability, you will get the
reasoning rather than silence.

Please do not test against a database you do not run.

## What is in scope

`pg_semantius`, the PostgreSQL extension in this repository: the migrations
under `apps/_core/migrations`, the generated scripts under `extension/`, and
the tooling that generates and releases them. Anything that lets a caller do
one of these is a vulnerability:

- read or change rows their permissions do not cover, through the generated
  row-level security policies, the public RPC functions, or the queue RPCs;
- hold a permission or the Administrator role they were not granted, or act as
  another subject: the JWT gate `rbac.uid()`, the request context, the
  first-user bootstrap, API keys;
- run SQL or DDL of their choosing through the data dictionary, that is,
  metadata an administrator can edit reaching generated SQL unquoted
  (defaults, validation rules, computed fields, identifiers);
- learn about rows they cannot read, through the audit log or the change
  queue;
- leave privileges wider than documented after an install, upgrade, dump and
  restore, or drop of the extension. `DROP EXTENSION` removes only the
  `semantius` schema and its installer functions; it never touches data,
  policies or grants.

## What is not

These are documented behaviors rather than defects. If you think the reasoning
is wrong, say so, but they will not be treated as vulnerabilities.

- **A restore by a differently named superuser, on a cluster without the
  installing role, loses the installer's default privileges.** The `ALTER
  DEFAULT PRIVILEGES` entries the migrations write for the installing role
  bind to that role, so restoring a dump as a superuser with a different name,
  on a cluster that has no role of the installer's name, leaves the `common`,
  `rbac`, `audit` and `pgmq` schemas and the event triggers owned by the
  restorer and drops those entries. Semantius's own `rbac` functions do not
  depend on them: each one the request role may run is granted to it with its
  definition. `default_acls_ok` in `semantius.status()` tests only that the
  role calling it has a default-privilege entry, in any schema.
  `pg_restore --no-owner` additionally loses `OWNER TO semantius_owner`, so the
  data dictionary's SECURITY DEFINER code would run as the restorer. Restore as the
  same superuser name, without `--no-owner`.
- **A plain logical restore loses the database's UTC settings.** `timezone` and
  `intervalstyle` are set with `ALTER DATABASE`, and `pg_dump` and `pg_restore`
  carry those only with `--create`. Without them a date-time sent with no offset
  is read in the server's zone. `get_userinfo()` refuses such a session with
  90011, whose message gives the two statements to run. Connections opened
  before they run keep the old values until they reconnect.
- **A function you create directly in SQL in any of the extension's schemas is
  PUBLIC-executable.** PostgreSQL grants EXECUTE to PUBLIC on every new
  function, and the `ALTER DEFAULT PRIVILEGES ... REVOKE EXECUTE ON FUNCTIONS
  FROM PUBLIC` entries do not change that: `pg_default_acl` records only the
  privileges a schema *adds*, so a revoke of the built-in PUBLIC grant is not
  representable there and is dropped. This is a property of any install,
  restored or not. In `rbac` the `GRANT EXECUTE ... TO semantius_user` of the
  same entries does apply, but only to a function created by a role an entry
  names, the installing role or `semantius_owner`: such a function is
  PUBLIC-executable *and* executable by the request role through the grant. A
  function another role creates there directly gets no grant from them, and
  once it is revoked from PUBLIC, as `0080_rbac_functions.sql` does for the
  whole schema when it runs, only its owner and superusers can run it; the
  restore above removes the installing role's entry.
  The extension's own functions outside the vendored `pgmq` schema are revoked
  explicitly instead, and guard test `0900_test_security.sql` fails if one in
  `public`, `rbac`, `common` or `audit` is missed; a function you add needs its
  own `REVOKE`, whether or not it is SECURITY DEFINER.
- **Session mode trusts the application tier.** When an application connects
  as `semantius_authenticator`, switches to the request role and writes the
  JWT claim settings itself, that application is the trust boundary: whoever
  can run SQL as the request role can set any claim, `sub` included. Deploy
  through PostgREST or an app server you control, never hand the request role
  to end users, and set `jwt_aud` in `_settings` so tokens minted for another
  audience are rejected. That row is optional, and it counts only when its
  value is non-empty: without it the audience claim is not checked and any
  token from the trusted issuer is accepted, which is also what Neon does when
  the provider's audience is left blank. `semantius.status()` reports
  `jwt_aud_set = false` until the row is written with a non-empty value.
- **A Semantius Cloud token decides the Administrator role of its user.**
  semantius-auth sets a `semantius_admin` claim on the token of every member
  of the token's organization. `get_userinfo()` assigns role 2 when it is
  `true` and removes it on any other value, and until then every check of the
  caller's own roles and permissions leaves role 2 out. The removal goes
  through even for the last Administrator. The claim is honored only from an
  issuer of the form `https://<host>.semantius.cloud/api/auth`, only when
  `jwt_aud` is set, because the audience is what ties the claim to this
  database's organization, and never in an OAuth bearer session, where the
  client writes the claim settings itself. A token without the claim leaves
  the role as the database has it.
- **The transaction-scoped context cache is client-writable, and it stays
  that way.** The `app.*` settings written by
  `rbac.ensure_context_initialized()` are ordinary settings. Behind PostgREST
  or an app server the client never runs SQL, so they are out of reach. In a
  PostgreSQL 18 OAuth bearer session the client does run SQL, and there the
  cache is disabled and permissions are derived on every check. The obvious
  hardening - build the context once per request in a `VOLATILE` entry point
  and leave the readers pure - is **not** what happens, because it needs a
  per-request seam. The primary deployment target is Neon's managed Data API,
  which is Neon's own PostgREST: no code of ours runs per request there and
  there is no `db-pre-request` hook, so every permission check would run
  permanently cold - about 1 ms instead of 0.025 ms, and once per *row*
  wherever the JsonLogic `has_permission` operator appears. The readers keep
  their lazy write instead. Everything they write is transaction-local, so no
  request leaves anything behind, committed or rolled back; the full contract
  is in the header of `apps/test/tests/0950_test_volatility_contract.sql`,
  which pins it. Filter fields read the caller through `rbac.caller_id()` and
  `rbac.caller_role_ids()`, SQL functions PostgreSQL inlines into the caller's
  query. They trust the cache under the same test as `rbac.user_id()`, so a
  bearer session rebuilds the context instead. They never raise - without
  claims they answer NULL and an empty list, so a "mine" filter is false - and
  the role ids they cache in `app.current_role_ids` are transaction-local,
  cleared whenever the context is written. The planner may therefore run them
  while estimating, which a `col = stable_fn()` in a policy must never allow
  for a reader that raises.
- **A row being written passes its entity's `select_rule` for that one
  statement.** The write policies of an entity with a `select_rule` hold the
  row as it was to the rule and the row as it will be to the edit permission
  only. An editor may therefore move a row out of its own rule, or insert one
  outside it, and gets the row it wrote back from `RETURNING`. PostgreSQL also
  holds the new row to the read policy, so a trigger marks that row in the
  transaction-local setting `app.row_move` to let it pass. The setting is
  client-writable wherever the client runs SQL, so its value is a SHA-256 of a
  secret in `_settings`, the transaction id, the table and the key. Behind
  PostgREST or an app server a value the client writes opens nothing, and the
  writer can no longer read, update or delete the row once the statement has
  ended. A session that runs its own SQL, a bearer session, can read the
  secret: once the trigger has marked a row in a transaction, it keeps the
  secret in the transaction-local setting `app.row_move_secret`, and with it
  the session can make the token of any row and get past every
  `select_rule`. Before bearer sessions are enabled, the marking trigger has
  to read the secret from `_settings` on every row through the definer
  function and keep it in no setting, and the secret in `_settings` has to be
  replaced: it is never rotated, so a secret read once stays valid. A write
  whose new values make the rule raise is refused with 42501 only when the
  statement reads a column of the table, because only then does PostgreSQL
  hold the new row to the read policy, where a rule that raises answers false
  before the row being written is let through. A statement that reads no
  column - a plain `INSERT`, `INSERT ... RETURNING 1`, an `UPDATE` that sets
  only constants and names no column in a `WHERE` or `RETURNING` - stores the
  row, and from then on no caller for whom the rule raises can read, update or
  delete it, an administrator included unless the rule decides for them before
  the raising part; only the owner can. Wherever the rule is evaluated on a
  stored row - a read, the `USING` of an `UPDATE` or `DELETE`,
  `get_record_by_id` - a rule that raises counts as false for that row: the
  row is hidden and not written, and one WARNING per transaction and entity
  names the entity and the SQLSTATE but not the message, which can quote a
  value of the hidden row. An `INSERT` under a key that is already stored is
  not marked, so it cannot be used to read the row that holds the key.
- **The catalog hides what an entity consists of, not that it exists.** An
  entity's row in `entities`, its rows in `fields` and its schema are visible
  only to a holder of its view permission, its edit permission or `admin`, on
  every level of an `is_a` or `has_a` entity, and `get_schema` and its siblings
  answer anybody else exactly as for a table that does not exist. These still
  show that the entity exists, and part of what it holds:
  - PostgREST's OpenAPI root lists every table the request role is granted,
    which includes every managed entity table, with its columns, types and
    foreign key relationships, and `GET /<table>` answers `200 []` for a table
    whose rows the caller cannot read where it answers 404 for a missing one.
  - The table and column comments in the PostgreSQL catalog carry the
    data dictionary's labels, descriptions and enum values, and every role reads
    them, directly and through the OpenAPI root.
  - A visible row is returned as stored, with what it says of hidden
    entities: `reference_table` holds a hidden entity's name; a rollup
    definition is kept whole, so it names the child entity, the child's link
    field, the fields it aggregates and filters on and the values its filter
    compares them with; and the rules are kept whole, so a rule that reads a
    record through `set_record` names the entity and the fields it reads. A
    reference property in `get_schema` keeps the JSON type and the Typed Id or
    Typed Number pattern of its own column, which follow the key type of the
    entity it references.
    `get_schema` adds nothing else taken from a hidden entity's row.
  - Module rows are outside the rule: a visible module row shows its
    `dashboard_config`, and `modules.version` moves with changes to the
    entities and fields of the module.
- **Bearer mode is experimental.** PostgreSQL 18 OAuth bearer authentication
  with `pg_oidc_validator` is a development configuration, not a deployment
  target. Its status and the remaining hardening are in
  [docs/bearer-mode-status.md](docs/bearer-mode-status.md).
- **The extension installs as superuser, and data dictionary code runs as the
  schema owner.** Where the installer is a superuser, every core object except
  the schemas and the event triggers is owned by `semantius_owner`
  (NOSUPERUSER, BYPASSRLS) and SECURITY DEFINER data dictionary code runs with that
  role's powers; on managed platforms it runs as the installing role. An
  administrator can shape every managed table through the data dictionary. That is
  what the `admin` permission means.
- **A table created directly in SQL in `public` is invisible to the request role until
  the operator grants it.** There are no default privileges on tables or
  sequences in `public`, so a table the data dictionary did not create is
  unreachable through the Data API: a `SELECT` as the request role raises
  `42501`. The data dictionary grants each table it creates, after it has written
  that table's policies. Adoption (setting an entity's `managed` to `true`)
  does the same for a table made outside the data dictionary, whatever that table
  carried before: row-level security, the four permission policies (with a
  `select_rule`, three of them are rule policies: `SELECT`, `UPDATE` and
  `DELETE`), then the grant. The table's `<table>_select_policy`,
  `<table>_insert_policy`, `<table>_update_policy` and `<table>_delete_policy`
  are replaced by the entity's; every policy of another name keeps its
  definition. PostgreSQL ORs permissive policies together, so adoption can widen
  access: the entity's policies are added to the ones kept. A table that is
  protected by having no permission model at all is therefore refused. A name
  that starts with `_` (`_settings`, `_apikeys`) cannot be registered as an
  entity, managed or not, and the two audit log entities cannot become managed.
  Exposing an unmanaged table yourself takes the same steps in the same order:
  enable row-level security, write its policies, then
  `GRANT ... TO semantius_user`.
  Never the grant alone - it is what publishes the table, and without policies
  it publishes every row.
- **Every principal carries a non-empty `external_id`, and that is its
  identity.** A session is a JWT, and the caller is the `users` row whose
  `external_id` equals the subject the token resolves to, for users and agents
  alike: the `sub` claim, or `entra.<tid>.<oid>` for a Microsoft Entra ID
  token, whose `sub` differs per app registration; an API key
  resolves to a user id, and the JWT minted from it carries that row's
  `external_id` as `sub`. A user brings theirs from the authentication
  provider and is refused without one. An agent (`is_agent`) inserted without
  one gets a generated `agent:<uuid>` from a trigger. Only a holder of `admin`
  sets or changes an `external_id` (42501, `hint.code` `90107`): a holder of
  `user:manage` creates agents and edits every other column, and a person's
  row comes from the first sign-in or from an administrator. The column
  refuses an empty or blank string for both (`users_external_id_not_empty`).
  Uniqueness is enforced by the data dictionary's partial unique index, which
  excludes `NULL` and `''`; with the empty string refused, it is total in
  effect.
- **An API key is its owner.** A key authenticates as the user it belongs to
  and carries every permission that user holds; there is no per-key scope.
  Keep an administrator's key where you keep the administrator's password.
  The key of a disabled user does not validate: `validate_api_key()` answers
  NULL for it and records no use, and the key works again once the user is
  enabled.
- **A disabled user cannot sign in.** The database enforces `is_disabled`,
  not the identity provider, which keeps issuing tokens. `get_userinfo()`
  refuses a disabled user before it writes anything, and every other request
  is refused as well (42501, `hint.code` `90013`, HTTP 403), so a token of a
  disabled user reads and writes nothing through the database. A service that
  acts on a token without asking the database, such as a mail endpoint, does
  not see the flag and has to check it itself.
- **The last enabled Administrator cannot be removed through the API.**
  Dropping the role from the last holder, pointing that holder's `user_roles`
  row at another role or user, deleting that user, disabling them, or deleting
  the Administrator role is refused (42501, `hint.code` `90104`), because every
  route back in is itself gated on `admin` and the first-user election fires
  only when a user row is created. The role also keeps what makes its holders
  administrators: removing or re-pointing its grant of `admin`, and deleting or
  renaming the permission `admin`, are refused as well (42501, `hint.code`
  `90108`). A direct connection as a role with BYPASSRLS, such as the owner, is
  exempt, so an operator can still empty the set deliberately; the next
  principal to log in *for the first time* is then elected. A superuser
  without BYPASSRLS is not exempt.
- **A function in `public` is API, and pgcrypto is not in `public`.** `public`
  holds only the RPCs clients call and the computed columns the data
  dictionary generates, pinned by `0965_test_rpc_surface.sql`. A computed
  column takes its row as an unnamed parameter, so PostgREST serves it as a
  column and not under `/rpc`. The Neon Data API serves `GET /<name>` from a
  function of that name in `public` whatever its parameters, so no function
  there may share a table's name: the computed columns are named so that none
  can (`is_`, `has_` or `filter_` before a filter, `_label`, `_url` or `_get`
  after the others, which no table name may carry, 90208), a table may not
  take the name of an RPC (90209), and the test checks that no table or view
  shares a name with a function. Every other
  function lives in `common`, which PostgREST does not expose; a helper that a
  policy, a trigger or a SECURITY INVOKER function needs keeps its grant to
  `semantius_user` there. pgcrypto lives in the schema `extensions`, which no
  request role may use. Its functions stay executable by `PUBLIC`, as
  `CREATE EXTENSION` leaves them, because only their owner could change that,
  and on a platform such as Neon that is the bootstrap superuser; the schema
  is what keeps them out of reach. Where a platform grants request roles
  `USAGE` on `extensions` itself (Supabase does), a client that runs SQL as
  such a role can call pgcrypto directly; PostgREST still cannot.
- **pgmq's functions are executable by the request role.** It holds no
  privilege on any pgmq table, so they refuse it with 42501 at the first table
  they read, the information functions (`list_queues`, `metrics`,
  `metrics_all`, `list_topic_bindings`) included. Queue contents are reachable
  only through the queue RPCs, which require the queue's view or manage
  permission.
- **A client that runs SQL as the request role can ask whether a record is
  held by a blocking consultation.** The generated write routine of an is_a or
  has_a entity runs as the caller, and before the subtype's rules run it holds
  the family root's gated state columns. For that it calls
  `common.raci_held_state`, which is SECURITY DEFINER and executable by the
  request role, and which answers for any record of a governed entity whether
  an unacted blocking consultation holds its state.
  - Unreachable behind PostgREST or an app server: they expose `public` only.
  - Reachable where the client itself runs SQL as the request role, that is,
    session mode handed to end users or a PostgreSQL 18 bearer session.
  - `common.is_a_part_missing` has the same reach. It tells whether a family
    record is missing a part.
  - `common.raci_blocking_consultation_pending` stays revoked from the request
    role.
- **JsonLogic rules have no recursion or size limit.** A select rule or
  validation rule can be made arbitrarily expensive by the administrator who
  writes it. This is accepted as a residual denial of service by a trusted
  role. A rollup filter (`docs/rollup-fields.md`) inherits the same residual:
  its compiler is recursive without a depth bound, and the `EXPLAIN` probe at
  save time plans whatever the administrator wrote, so an absurd filter costs
  at save time and on every child write.
- **A rollup with `include_hidden_rows` shows an aggregate over rows the
  reader may not see.** A rollup aggregates child records as the owner and
  stores the result on the parent, where every holder of the parent's view
  permission reads it. When the child entity is more restricted than the parent
  (its own select rule, or another view permission), and always for records
  attached to the parent (`attached_to`), the data dictionary refuses the
  rollup (90269) unless its definition carries `"include_hidden_rows": true`;
  with the flag, the administrator has decided that readers of the parent may
  learn the sum, count, average, minimum or maximum over child rows their row
  security hides. The flag is in the definition, so the decision is on record.
- **Attaching a record can move a total on a record the writer may only view.**
  With a rollup over `attached_to`, writing a task moves the totals of its
  parent, runs the parent's rules and sends its queue messages and RACI events,
  as any child write does. Attaching needs only view access to the parent,
  unless the attachable entity's `attach_permission` is `edit`. The writer
  chooses no value: the total is computed. A rule of the parent that depends on
  such a total should test the state, not the change, so that it is checked again
  for a record attached later (`docs/rollup-fields.md`).
- **Saving a computed rule or a rollup definition rewrites stored values with no
  record audit row.** Applying it to existing records is a recalculation, so it
  moves no `updated_at` or `updated_by` and writes no audit row, queue message or RACI event. An
  administrator who may edit the data dictionary can therefore change the values of
  those columns, and only those, without an entry in `audit_record_logs`. The
  rule is in the data dictionary, so the decision is on record. The triggers are
  disabled by `ALTER TABLE` inside the saving transaction, never by a setting a
  client could write, so no other session can write past them.
- **Anything requiring superuser, the schema owner, or the database's
  environment.** That is the trust boundary of any extension. Whoever holds
  it already holds what the extension protects.

## Supported versions

The latest minor release of the extension. Fixes go to `main` and a patch
release; older minors are not backported. Releases are tested on PostgreSQL
18.

## Handling

A confirmed vulnerability gets a private advisory, a fix, and a release. The
advisory is published once the fix is available, and credits the reporter
unless they ask otherwise.
