# Changes

## 0.6.0

- **Rollups over attached records.** A rollup may name the `attached_to` of an
  attachable entity, or of an `is_a` subtype of one at any depth, as its
  `link_field`: `{"link_field": "approval_tasks.attached_to", "function":
  "count", "include_hidden_rows": true}` on a request counts its approval
  tasks. Such a total moves once, **at the end of the transaction**, so a rule
  of the parent only ever judges the final value and refuses at `COMMIT`; an
  update of the parent recomputes it first. `include_hidden_rows` is always
  required. The parent cannot be an `is_a` or `has_a` entity or have `is_a`
  subtypes (`90249`). `90262` has a new message text.
  `docs/rollup-fields.md`.
- **Attachable `is_a` types.** An `is_a` type of an attachable entity, such as
  `onboarding_tasks` based on `tasks`, is attachable on its own. A new type copies
  `attachable` from its base, is listed by `entities?is_attachable=eq.true`, and
  is switched on per target entity by rows of its own in `entity_attachables`:
  onboarding tasks for employees and not for projects. It can be switched off
  and on again while its base is attachable (`91002`, new text).
  `attach_permission` and `attach_on_target_delete` stay those of the base
  (`91030`). Deleting a target no longer fails when a type was created or renamed
  after its base was switched on.
  **Changes to act on:** a row of the base no longer admits records of its types
  (`91019`), and a link of a record of a type also needs the rights and rules of
  the type (`91023`). Before you update a 0.5.0 database, list its types:
  `SELECT a.table_name, s.table_name FROM entities a CROSS JOIN LATERAL
  common.dd_is_a_subtypes(a.table_name) s WHERE a.attachable`. The update leaves
  them as they are, not attachable. After it, set `attachable` on each and add a row
  for every target its records are attached to or should be. Do this before you
  switch the base off for a target: records of a type without a row there are not
  counted, and nobody but a role that bypasses row-level security would see them
  any more.
- **Open tasks.** `public.my_tasks()` lists the caller's tasks still to do,
  open or in progress: assigned to the caller, unassigned in the queue of one
  of the caller's roles, or created by the caller and given to no user and no
  role. The new filter field `tasks.is_open` (Open tasks) is true for every
  task still to do. The computed column `entity_name` of `tasks` and
  `my_tasks()` names the entity of a task, its `is_a` type at any depth, so a
  client can open the form of the type: `my_tasks?select=*,entity_name`.
- **`files.description`** is a searchable markdown field.
- **Enum presentation.** An edit of an enum value's label, description, color or
  icon no longer replaces the CHECK constraint of the column, which locked the
  table and left the constraint `NOT VALID`.

## 0.5.0

First early-access release, and the first release of the rebuilt packaging.
It follows the 0.5.0-beta1 pre-release. The extension is now a **thin
installer**: `CREATE EXTENSION pg_semantius` creates only the cluster roles,
the `semantius` schema and its functions, and `CALL semantius.migrate()`
installs the core schema as ordinary objects.

- `semantius.migrate()` is a **procedure**, called with `CALL` outside a
  transaction block. It commits after every migration file, takes a session
  advisory lock for the whole run (a second migrator fails at once with
  "another migration is running"), and after a failing file still runs the
  9900 files (owner hardening) before re-raising the original error. The
  files that committed before the failure stay, and the next `CALL` resumes
  there.
- **Repeatable migrations.** A `.sql` or `.jsonc` migration runs again whenever
  its text changes; a `.once.sql` / `.once.jsonc` file runs exactly once. The
  ledger key is `<app>.<full file name>` with the file's value, `<ts>.<sha256>`
  for a core file (the UTC time of the release that last changed it, and the
  SHA-256 of its text), and `pending()` / `status()` follow the same rules.
  Entity metadata is declared in `.jsonc` files (the semantius-cli export
  format) and applied by the new `common.ensure_entities()`, which creates
  what is missing and updates what differs, never deleting;
  `common.jsonc_to_jsonb()` parses the files.
- **Refused updates.** Before the first file, `migrate()` and the CLI refuse,
  changing nothing, a database a newer build migrated ("use a newer
  pg_semantius") and one whose core run-once files were recorded with other
  values ("replace the database with a fresh install"). A database installed
  from the 0.5.0-beta1 pre-release is refused that way and has to be
  reinstalled: core run-once files changed after it.
- The core migrations are renumbered `0010`, `0020`, ... and split into
  `.once.sql` (tables, indexes, seeds), repeatable `.sql` (functions, triggers,
  policies) and `.jsonc` (entity metadata). A database installed from an
  earlier 0.5.0 build has ledger rows under the old names and must be
  reinstalled.
- The RLS policies of the ten bootstrap tables are generated by the data
  dictionary (`common.create_entity_policies()`), like those of every other
  entity. `modules` rows are visible through the `select_rule`
  "admin, or the row's own `view_permission`", so `get_record_by_id()` returns
  what RLS returns. `user_bookmarks.user_id` is a computed field set to the
  current user on insert and kept afterwards; a bookmark written without claims
  is refused (`90207`).
- **Rollup fields.** A field of an ordinary format whose value the database
  computes over the records of a child entity: `sum`, `min`, `max`, `avg` or
  `count` of a child field, over the records whose `reference` or `parent`
  field points at the record, with an optional JsonLogic filter (a compiled
  subset). The definition is the new `fields.rollup` column; the field's
  `ctype` is derived as `rollup`. Generated triggers on the child keep the
  value current, a guard on the parent keeps it from being written by hand,
  existing records are recomputed when a definition is created or changed,
  and a child write that only moves a total neither bumps the parent's
  `updated_at` nor writes an audit row. Errors `90261`-`90269`;
  `docs/rollup-fields.md`.
- **`created_by` and `updated_by` on every entity.** Next to `updated_at` and
  `created_at`, every entity and the core tables `modules`, `roles`,
  `permissions`, `users`, `entities` and `fields` get two references to
  `users` (ctype `audit`) that the database records: the caller on INSERT, the
  caller in `updated_by` on an UPDATE that changes something, and `created_at`
  and `created_by` kept on UPDATE. A value a client sends is replaced; only a
  BYPASSRLS role keeps its own. A change of these columns alone writes no audit
  row. A user who created or last changed a record that remains cannot be
  deleted (`ON DELETE RESTRICT`), except through an entity whose records go
  with their user (a cascading reference to users, such as
  `user_bookmarks.user_id`), whose audit fields carry no foreign key.
  The four audit fields come last, at field orders 999990 (`updated_at`),
  999994 (`updated_by`), 999996 (`created_at`) and 999998 (`created_by`), in
  that physical order too. `tasks`, `files` and `comments` drop their own
  computed `created_by` for it. Errors `90297` (a computed field targets an
  audit field) and `90298` (a lookalike `created_by` or `updated_by` refuses the
  managed flip). **Clients that embed `users` through PostgREST must name the
  relationship**: every table has at least two foreign keys to `users`, so
  `select=*,users(*)` fails with `PGRST201`. Use the column as a hint,
  `users!created_by(display_name)`, aliases to embed both
  (`creator:users!created_by(...),editor:users!updated_by(...)`), or the
  `created_by_label` and `updated_by_label` companions, which need no
  embedding. On the view of an is_a or has_a entity `updated_by` is computed
  from its levels and cannot be embedded. `get_module_cubes` includes `users`
  and follows references only from the module entities the caller sees.
- **A computed rule applies to existing records when it is saved.** Adding or
  changing an entity's `computed_fields` recomputes the records whose value
  moves, and a record that cannot take its new value refuses the save (`90908`).
  Removing a rule keeps the values and clears the `computed` marker. This pass
  and the rollup one are recalculations: they move no `updated_at` and write no
  audit row, queue message or RACI event, on any table they reach, and those
  tables take no other writes until the saving transaction commits.
- **`ctype` marks derived fields.** A field one of the entity's
  `computed_fields` names carries `ctype = 'computed'`, derived like `rollup`
  and never set by hand. Neither marker makes the field core
  (`dd_ctype_is_core`), so both leave it deletable; a `rollup` field stays
  renameable, a `computed` one does not, because its rule names it (`90275`).
  A label column that a rule computes carries `computed_label` and keeps the
  label's protection. `input_type` stays as the author set it: a client
  renders a visible `computed`, `computed_label` or `rollup` field disabled
  from its `ctype`. A field has one derivation (`90907`, `90261`).
- **The label marker follows `entities.label_column`.** Pointing it at another
  field makes that field the label (`label` or `computed_label`) and the
  previous one an ordinary field, and rebuilds `search_vector` when either is
  searchable. A field that carries another marker cannot become the label
  (`90270`).
- **Text and multiline fields are searchable unless the writer says
  otherwise.** A field written without `searchable` gets `true` when its
  format is `text` or `multiline` and it is not a rollup, `false` otherwise; a
  value the writer supplies is kept. `fields.searchable` has no column default;
  a trigger fills it. Adding a searchable field to a table that has rows rewrites the table to
  rebuild `search_vector`, so a text field added to a large table that does
  not need search sets `searchable: false`.
- Every generated function body (the record-rule and select-rule functions,
  the rollup functions) is dollar-quoted with a tag derived from the body
  itself (`dd_dollar_quote`). A fixed tag could be ended by the same tag
  written into a validation message, a computed field's name or a rule, which
  would have handed the rest of the text to the `EXECUTE` that creates the
  function, run as the owner. Existing generated functions need no rebuild:
  the risk was in generating them, not in the generated text.

- Backup is a plain `pg_dump` and restore a single-pass `pg_restore`, on the
  same cluster or a fresh one, followed by
  `ALTER DATABASE newdb SET timezone = 'UTC';` and
  `ALTER DATABASE newdb SET intervalstyle = 'iso_8601';`. No flags, no
  `PGOPTIONS`, no three passes.
- `DROP EXTENSION` never causes data loss: it removes the `semantius` schema
  and its functions and nothing else, and never needs `CASCADE`.
- Custom fields added to core entities survive dump and restore.
- `schema = public` and `encoding = 'UTF8'` in the control file; no
  `requires`, so `CASCADE` can no longer install pgcrypto into the wrong
  schema. LATIN1 and SQL_ASCII databases are refused.
- New `semantius.pending()`, `semantius.version()` and `semantius.status()`.
- `_versions` gained a `checksum` column, written by both install paths and compared by both to decide what runs. For a core file it holds `<ts>.<sha256>`.
- `rbac.uid()` accepts a token that carries **no** `role` claim when its `roles`
  claim contains `authenticated`. Microsoft Entra ID is the case this exists
  for: `role` and `roles` are both in its restricted claim set, so no
  claims-mapping policy can emit `role`, and an app role named `authenticated`
  arrives as `"roles": ["authenticated"]` instead. PostgREST selects the
  database role from that same array (`jwt-role-claim-key = .roles[0]`), so both
  ends of one token read the same thing. A `role` claim holding any other value
  is still refused.
- A token from Microsoft Entra ID, recognized by its `iss` claim, identifies its
  user as `entra.<tid>.<oid>` rather than by `sub`. Entra's `sub` is pairwise:
  each app registration receives a different one for the same person, so a
  second client or a re-created registration would have produced a second
  user. An Entra token without `tid` or `oid` is refused (`90009`).
- New `public.fix_id_sequence(p_table)`: after an import that wrote explicit
  ids, moves the table's id sequence past `max(id)` so the next ordinary insert
  does not fail with 23505. Callable by holders of the entity's
  `edit_permission` who see the entity in the catalog; anybody else gets
  `42501`. An unknown table answers that `42501` too, and `90231` to a holder
  of `admin`. It never lowers a sequence and answers `90232` (retry) when the
  table stays locked by another writer for 2 s.
- `modules.module_slug` is optional: a module saved with an empty slug gets
  one derived from `module_name` (lowercase, each run of other characters
  becoming one hyphen), on insert and on an update that clears it. A slug that
  is set is never rewritten, so renaming a module keeps its URLs.
- The field metadata of the core tables now carries the same defaults as their
  columns, so a record created through the generated UI gets the column's
  default instead of an empty value: `modules.access_scope` (`custom`, now
  required), `modules.home_page` (`/`), `modules.module_type` (`domain`),
  `modules.view_permission` (`user:read`), `roles.origin` and
  `permission_hierarchy.origin` (`user`), `entities.computed_fields` and
  `entities.validation_rules` (`[]`). Creating a module in the UI failed with
  `valid_access_scope` before.
- A field with `input_type` `required` now refuses a missing value at the table,
  so API writes are covered as well as forms. A write leaving one missing fails
  with `90258`. This includes the label an entity gets automatically, so an entity
  whose writers send no label sets that field to `default`. Checks go on
  `NOT VALID`, and `migrate()` adds them to existing fields one table per
  transaction. A field whose rows already have missing values is skipped with a
  warning, and a later `migrate()` adds its check once they are clean. Existing rows
  are never changed. A field can be changed to required, or added as required with
  no usable default to a table with rows, while rows have no value for it: each
  such row stays readable and refuses every update with `90258` until the value is
  filled in. A parent field whose default is the current user is still refused on
  a table with rows (`90259`), and `required` with delete mode `clear` with `90257`.
  On the entities whose rows the platform inserts itself (`users` at a first
  sign-in, `user_roles`, `role_permissions`, `raci_events` and the rows of a
  `.jsonc` file), a required field the platform does not supply needs a default
  that meets the requirement (`90216`).
- A `parent` field cannot use delete mode `clear` (`90282`). Its column is
  `NOT NULL`, so every delete of a parent record that had children failed
  with 23502. Use `restrict` or `cascade`, or a `reference` with `clear`.
- `fields.reference_delete_mode` defaults to empty instead of `restrict`, so a
  field that is not a `reference` or `parent` no longer shows a delete rule it
  does not have. On a `reference` or `parent`, empty builds `ON DELETE
  RESTRICT`, as `restrict` does; a client that reads the value back gets `""`
  where it got `"restrict"` before.
- A `reference` or `parent` field to `users` takes `CURRENT_USER` or
  `$user_id` as its default, the way a date field takes `CURRENT_DATE`: a write
  that leaves the field out stores the signed-in user's id (NULL in a session
  without claims), and `get_schema` returns the default as written. Such a field
  could not be created before: PostgreSQL's own `CURRENT_USER`, the role name,
  does not fit the key of `users`. A default never changes existing records, so
  adding such a field to a table with rows leaves those rows empty, and a
  required one or a `parent` is refused there with `90259`. The token is refused
  where it cannot mean the user (`90283`); `CURRENT_USER` on a text field keeps
  storing the role name.
- A date, date-time or time field takes `today`, `tomorrow`, `yesterday`, `now`,
  `$today` or `$now` as its default, and every record reads the day or the clock
  again when it is written. Before, the words were quoted, PostgreSQL converted
  them once when the default was set, and every record got the day the field was
  saved. The day is the UTC day, as `$today` in a rule: `CURRENT_DATE`, `now()`,
  `LOCALTIME` and the other keywords on a date or time field, and `CURRENT_DATE`
  on a date-time field (midnight), now mean the UTC day or clock as well, where
  they read the session's time zone before. In a session in UTC, the default, they
  store what they did. A moment on a date-time field is unchanged. A column keeps
  the default it has until the field's default is set again. Any other default
  naming one of the words, such as `tomorrow 09:00` or `$today + 1`, is refused
  (`90284`); `get_schema` returns the default as written.
- A required enum with no explicit default no longer takes its first value when a
  write leaves it out: the write fails with `90258`.
- Deleting an entity that fields of other entities reference is refused with
  `90260`, which names the fields. The delete used to succeed and leave them
  pointing at nothing, with their columns and values in place and every edit of
  the field refused with `90212`. Delete those fields or point them at another
  entity first. A module delete is refused the same way by a reference from another
  module, so two modules that reference each other need one such field removed
  first. Fields already left that way are not repaired; they can be edited, deleted
  or pointed at an existing entity.
- Renaming an entity with a field that references the entity itself no longer fails
  with `90212`.
- `modules.access_scope` takes `custom`, `basic`, `advanced`, `gated` or `raci`
  instead of `basic` or `full`, and the default is `custom`. This is not an
  upgrade path for an existing 0.5.0-beta1 install, which has to be reinstalled
  to get them.
- `raci_assignments.consult_mode` takes `10` (read), `30` (notify) or `50`
  (block) instead of `read`, `notify` or `block`, and `raci_events.status`
  takes `10` (pending), `30` (sent) or `50` (acted) instead of `pending`,
  `sent` or `acted`; an event below `50` is still open. Two-digit numbers sort
  as text in the order of strength and of the lifecycle. A client that writes
  `sent` or `acted` writes `30` or `50`. An existing 0.5.0-beta1 install has
  to be reinstalled to get them.
- `get_schema()` no longer gives a reference to a text-keyed entity
  (`permissions`, `entities`) the empty string as its default. The column is
  nullable and `''` names no row, so a form that saved it failed the foreign
  key: creating a module with `manage_permission` left empty failed with
  `modules_manage_permission_fkey`.
- **Selectable key types, and 64-bit keys by default.** Every entity declares
  its key type in the new `entities.id_type`, chosen when the entity is created
  and never changed afterwards (`90233`):
  - `auto_increment` (the default): `BIGINT GENERATED BY DEFAULT AS IDENTITY`,
    id field format `int64`. Explicit ids are still accepted, and importers
    move the sequence with `fix_id_sequence()` afterwards.
  - `bigint` and `text`: supplied by the caller. The id field is `required`
    while empty and `readonly` once set (an `input_type_rule`), and
    `get_schema()` lists it in `required`.
  - `uuid`: a time-ordered UUIDv7 from the new `common.uuid_v7()` (native
    `uuidv7()` on PostgreSQL 18, a PL/pgSQL fallback on 17).
  - `typeid`: a prefixed, sortable Typed Id, following the
    [TypeID specification](https://github.com/jetify-com/typeid), such as
    `acct_01h455vb4pex5vsknk084sn02q`, stored in the new
    `common.typeid` domain (text, `COLLATE "C"`, format check
    `typeid_format`) and filled by a trigger when the insert brings none. The
    prefix is `entities.type_prefix`: Typed Id grammar, unique among the prefixes
    in use, and changeable. After a change new ids take the new prefix,
    existing ids keep the old one, and an id with a former prefix can no
    longer be inserted (`90237`), so re-importing an export taken before the
    change fails for the rows it would add. A released prefix may be taken by
    another entity. `get_schema()` reports typeid keys and references to them
    as `type: string` with a Typed Id `pattern`; Typed Id is a key type, not a
    field format. A Typed Id costs about 30 bytes per key and per referencing
    column, against 16 for a `uuid` and 8 for a `bigint`.
  - `typenumber`: a Typed Number a person can read and type, such as
    `TASK-125`, stored in the new `common.typenumber` domain (text,
    `COLLATE "C"`, format check `typenumber_format`): `type_prefix`, a
    letter and up to 9 more letters or digits in either case (`INC`, `inc`;
    the case is kept, so they are two prefixes), and a number from a
    counter of the entity, padded with zeros to the new
    `entities.type_digits` (0 to 18, 0 = no padding). Details below.
  - `computed` only describes the system tables whose key is a generated
    column (`fields` and the four junction tables); a new entity cannot use
    it (`90234`).

  A reference or parent column takes the type of the key it points at; for an
  entity without a table yet, the type its `id_type` gives, and for an unknown
  one `BIGINT` (was `INTEGER`). Registering an entity onto an existing table,
  or switching `managed` on for one, is refused when the table's key column
  does not match `id_type` or is missing (`90235`); `auto_increment` accepts a
  `bigint` identity or `bigserial`, not an int4 `serial`. Switching `managed`
  on is also refused when the entity already has an id field row whose format
  is not the one its `id_type` gives (`90239`): the switch never rewrites
  metadata, so switching it on and off again leaves everything as it was.
- **Subtypes and extensions: `is_a` and `has_a`.** Two more key types share
  the Typed Id or Typed Number key of the entity named in the new
  `entities.id_refentity` (set once, `90241`; `ON UPDATE CASCADE` follows a
  rename of the base):
  - `is_a`: a subtype of a `typeid`, `typenumber` or `is_a` entity, with a
    prefix of its own that never changes (`90245`) and follows its root's
    grammar (`90288`). Every record is exactly one type, named by its id's
    prefix, and has a part at every level of its chain: the root table holds
    every record's root row.
  - `has_a`: an optional extension of a `typeid` or `typenumber` entity; a base record has at
    most one of each. An insert without an id, or with one no visible base
    record has, creates the base record too; the id of an existing base record
    attaches to it (a base value that differs from the stored one is refused,
    `90246`). A delete detaches; the base record stays, and cannot be deleted
    while it has an extension (`90251`).

  Such an entity is the view `<entity>` (`security_invoker`) over its own
  fields in the new table `<entity>_ext` and the tables of its bases; the
  entity's policies are on `<entity>_ext`, so a record needs the permissions of
  every level. Entity names ending in `_ext` are reserved. Writes go through the
  view's INSTEAD OF trigger to the generated `common.record_write_<entity>` of
  the record's own type, which writes every part, runs every derived level's
  computed fields and validation rules (now `common.record_rules_<entity>`,
  which the `compute_validate_<entity>` trigger of a plain entity wraps) and
  locks every level it writes first, skipping the record whole when one cannot
  be locked. A write through a supertype - the root table or a supertype's view
  - is carried down to the record's own type. Parts are never written directly
  (`90244`) and deletes never cascade into them. `get_schema()` describes the
  whole record, marks inherited properties with `inherited_from` and lists a
  has_a base's `extensions`; every schema RPC and `get_record_by_id()` require
  the view permission of every level. Search on the view spans every level but
  cannot use the GIN indexes. An upsert on the view fails with `42P10`;
  `ensure_entities()` writes the records of such an entity through the view,
  and lists a base before the entities based on it. Refused with `90249`: an
  `order_column`, a queue mapping or a RACI gate on such an entity, and a
  cascading reference field on an `is_a` entity. The other new codes:
  `90240` (what an entity may be based on), `90242` (label columns come from
  the base), `90243` (field names unique along a chain), `90247` and `90248`
  (deleting an entity that has records or dependents; a module delete is
  refused while a family entity of the module has records), `90250` (table
  name in use), `90252` (a base stays managed). A family's views and routines
  are rebuilt whenever its fields or members change; that DDL is kept out of
  `audit_ddl_logs`, which records the change that caused it. The rebuild marks
  its transaction in the new owner-only table `audit.generated_ddl`, so no
  other role can keep its own DDL out of the log.
- **Changing a family.**
  - `entities.id_column` is set when an entity is created and cannot change,
    for every key type (`90253`, next to `90233`). The key column is created
    under that name, and a changed row renamed nothing.
  - A change of a root's `label_column`, directly or by renaming its label
    field, reaches every level below it. `ensure_entities()` no longer writes
    `label_column` or `label_parent` of an `is_a` or `has_a` entity, which are
    always the root's, so a file exported before such a change still applies,
    and applies again unchanged.
  - `entities.is_child` of an `is_a` or `has_a` entity also follows the parent
    fields of the levels above it.
  - Renaming a base rebuilds the `select_rule` functions of the entities based
    on it; reads of such an entity failed with `42P01` before.
  - A new `is_a` entity cannot take a prefix that rows of its root still carry
    (`90254`). An update or delete, through the root or a supertype's view, of
    a record that has no part in the subtype its id names is refused (`90255`)
    instead of reported as done.
  - A base field changed through a `has_a` extension of a subtype record is
    written by the subtype's write routine, so the rules and edit permissions
    of every `is_a` level apply to it; they were passed by before.
  - `ensure_entities()` writes records from the deepest `is_a` level up, then
    the bases, then the `has_a` entities, so an export that lists a subtype
    record under its root as well applies. A subtype record that references a
    record of its own base in the same file is refused (`22023`).
  - A change that rebuilds a family (a field of any level, a searchable change,
    a rename, a root prefix change, rules of a level) or deletes a family
    entity is refused while an object the dictionary did not create is built
    on one of the family's views (`90256`). The rebuild dropped such an object
    without a word before.
- **Inserts keep the values of fields added later.** A row inserted into a
  `typeid` table without an id, or into a table with an order column without a
  position, is rebuilt by a trigger. In a session that had inserted into the
  table before, that trigger kept handing back the table's old columns once a
  field was added and the table rewritten (a searchable change): a new
  nullable column lost the value the insert brought without an error, and a
  NOT NULL one failed with `23502`. Both triggers now build the row against
  the table as it is.
- **Renaming an entity with an order column renames its auto-assign trigger.**
  Left under the old name, a later `order_column` change kept the old trigger,
  which then failed every insert with `42703`.
- **Record keys are immutable.** Every dictionary table, and `users`,
  `modules`, `roles` and `_apikeys`, carries a `pk_immutable` trigger: an
  update that changes the key is refused (`90236`); one that writes the
  unchanged key back passes. `entities.table_name` and
  `permissions.permission_name` stay renamable, and the generated keys of the
  junction tables still follow their key columns.
- **The core tables are 64-bit.** `users`, `modules`, `roles` and `_apikeys`
  have `BIGINT` identity keys, and every column referencing them is `BIGINT`,
  as are `audit_record_logs.user_id` and `audit_ddl_logs.user_id` (field format
  `int64`). Signatures changed accordingly: `rbac.get_user_by_external_id`,
  `rbac.upsert_user_from_jwt`, `rbac.user_id`, `rbac.user_id_or_null`,
  `audit.current_user_id` and `common.validate_api_key` return `BIGINT`;
  `rbac.get_user_permissions_by_id`, `public.generate_api_key` and
  `public.list_api_keys` take a `BIGINT` user id (the `INTEGER` versions are
  dropped). `get_schema()` casts integer defaults with `::BIGINT`.
- `get_record_by_id(p_entity_name TEXT, p_id TEXT)` replaces
  `get_record_by_id(TEXT, INTEGER)` and works for every key type; the id is
  cast to the key's own type. `get_record_by_id(p_entity TEXT, p_record_id
  BIGINT)` keeps numeric SQL callers working. The different parameter names
  keep PostgREST's overload choice unambiguous: `{p_entity_name, p_id}` and
  `{p_entity, p_record_id}` each reach one function. An id that is not a valid
  value of the key type raises `90238` for a caller who may see the entity
  (anybody else still gets `NULL`), so JsonLogic `set_record` now fails on a
  malformed id instead of loading nothing. `set_record` passes the id as text,
  with a whole JSON number normalized first (`5.0` becomes `5`).
- `user_bookmarks.entity_id` is text, the key of the bookmarked record of any
  key type; `''` means "no record".
- Generated client types: `deno task kyselygen` types 64-bit integers as
  `number`, like PostgREST (the `Int8` string alias is gone), and the generated
  file's header asks for `pg.types.setTypeParser(20, Number)` - process-wide,
  and exact only up to 2^53. `deno task drizzlegen` builds each key from its
  `id_type` (`bigint(..., { mode: "number" }).generatedByDefaultAsIdentity()`
  for `auto_increment`) and references with the target key's type. Generated
  keys (`auto_increment`, `uuid`, `typeid`) are optional on insert in both.
- **Not an upgrade path for an earlier 0.5.0-beta1 install**: the key and
  column types above change inside `.once` files that such a database has
  already run. Reinstall it. `.jsonc` exports taken from an older instance that
  declare an id or user id field as `int32` must be edited to `int64` before
  they are imported, because a core field's format cannot change.
- **Rules are checked when they are saved.** A `select_rule`, validation rule or
  computed field that names an operator the evaluator does not implement is
  refused (`90909`), wherever in the rule the operator stands. A `select_rule`
  or validation rule that is not one JsonLogic operation, a literal such as
  `true` included, is refused (`90919`): the evaluator reads it as a value,
  which is truthy, so it passed every record. The check runs on every write of
  the entity, so an entity that stores such a rule cannot be saved again until
  the rule is put right. A stored `select_rule` that is no operation hides
  every row.
- **A new or changed rule is checked for the mistakes the evaluator answers
  without an error**, the same ones the Semantius app refuses: an object with
  several keys anywhere in the rule, a computed field's constant object
  included (`90923`); an argument count the operator does not take, such as
  `>=` with three (`90921`); a literal argument of the wrong kind, such as a
  misspelled date unit, a RACI letter or a `throw_error` code outside class 99
  (`90922`); and a variable with no value where it is read, a `$` name other
  than the six the rules are given or one read inside the logic of `map`,
  `filter`, `reduce`, `all`, `none` or `some` (`90924`). The hint carries the
  JSON pointer to the mistake. A computed field's name and a validation
  rule's message must be text (`90900`, `90903`), on every entity. These
  checks apply only to a rule that is new or changed, so a rule stored before
  them keeps working and does not block other edits of its entity.
- **JsonLogic follows JavaScript more closely.** A string counts as a number
  only when `Number()` reads it, or when it is an ISO 8601 date or date-time
  (its epoch seconds, offset honored); `NaN`, `infinity`, `today` and locale
  dates no longer do. Ordering against a string that carries no number is
  false. `/` and `%` with a zero divisor, and any arithmetic result of
  Infinity or NaN, raise `90920`; `/` used to return null. A whole result
  beyond the 64-bit range is returned. `in` with a null needle, `substr` with
  a negative length past the start, and `===` / `!==` with one argument answer
  as JavaScript does.
- **`external_id` is written by an administrator only.** A caller without
  `admin` can neither change the `external_id` of a user nor insert a user
  with one (42501, `hint.code` `90107`). A holder of `user:manage` still
  creates agents and edits every other column; a person's row comes from the
  first sign-in or from an administrator.
- **Internal tables cannot be entities.** A table name that starts with `_`
  (`_settings`, `_apikeys`) is refused on insert into `entities`, on a rename
  and on adoption (`90271`).
- **Names that would be cut are refused.** A table name longer than 41 bytes
  is refused on insert, rename and adoption (`90273`): the longest name
  generated from it adds 22 bytes and PostgreSQL cuts an identifier at 63. A
  field whose generated index name is already used, as table `a_b` with field
  `c` and table `a` with field `b_c` spell the same one, is refused (`90274`).
- **A write may move a record out of the writer's own `select_rule`.** A
  keyed `UPDATE` that reassigns a record, and an `INSERT ... RETURNING` of a
  record outside the rule, used to fail with 42501 because PostgreSQL holds
  the new row to the read policy. The row being written now passes that one
  check; afterward the rule hides it from the writer. `SECURITY.md` describes
  the mechanism.
- **`UPDATE` and `DELETE` of an entity without a `select_rule` require the
  view permission.** Their policies checked the `edit_permission` only, and
  PostgreSQL holds the rows an `UPDATE` or `DELETE` touches to the read policy
  only when the statement reads a column. A holder of the edit permission
  without the `view_permission` could read no row, yet overwrite every row with
  constants and delete every row with a statement that reads none
  (`UPDATE t SET c = 'x'`, `DELETE FROM t`, `WHERE true`, `RETURNING 1`).
  `UPDATE` and `DELETE` now require both permissions; an `INSERT` and the new
  values of an `UPDATE` still need the edit permission only.
- **`admin` includes `public:read`.** A second seeded `permission_hierarchy`
  row, `origin` `system` like `user:manage -> user:read`. `public:read` and
  `admin` are the view and edit permission an entity gets by default, and the
  `UPDATE` and `DELETE` of an entity without a `select_rule` check both, so a
  session whose OAuth scopes name `admin` alone can read and change the records
  of such an entity, and a role or user granted `admin` without `public:read`
  holds it as well. The row is seeded by `0090_rbac_seed.once.sql`, next to
  `user:manage -> user:read`, so a deleted row stays deleted.
- **A new permission is granted to role 2, whatever its name.** The grant
  went to the role named `Administrator`, while every guard of the last
  Administrator keys on role 2: a renamed role 2 got no new permission, and
  another role that took the name got every one.
- **Switching an entity back to managed rebuilds its `INSERT` policy.** An
  existing `<table>_insert_policy` was kept, so an entity switched to
  unmanaged, given another `edit_permission` and switched back kept `INSERT`
  on the old permission. The policy is now dropped and recreated from the
  current `edit_permission`, as the `SELECT`, `UPDATE` and `DELETE` policies
  already were; a hand-written policy of that name on an adopted table is
  replaced too. This happens only when `managed` goes from false to true.
- **A role or an entity that RACI events name cannot be deleted.**
  `raci_events.target_role_id` is a reference to `roles` with delete mode
  `restrict`, where deleting the role deleted its events, and
  `raci_events.entity` is a reference to `entities` with delete mode
  `restrict`, where it was free text that kept the events of a deleted
  entity under its name. PostgreSQL refuses the delete, naming
  `raci_events_target_role_id_fkey` or `raci_events_entity_fkey` (SQLSTATE
  23001 on PostgreSQL 18, 23503 on earlier versions); an event for a name
  that is no entity is refused with 23503. Renaming an entity still carries
  its events along.
- **The foreign keys of the core tables do what `get_schema` says.** A role
  that a module names as its default viewer, manager or admin role cannot be
  deleted (`restrict`): PostgreSQL refuses the delete with SQLSTATE 23001 on
  PostgreSQL 18 and 23503 on earlier versions, where it was 23503 on every
  version. Deleting a module still deletes its own roles, its default roles among them.
  `get_schema` said `clear` for the three, and for a role's `module_id`, which
  deleted the role with its module and now reads `cascade`. Deleting a user who assigned a role or granted a permission keeps
  the assignment or the grant and empties `assigned_by` or `granted_by`
  (`clear`, as `get_schema` said), where the delete was refused. The delete
  mode and the target of a core field cannot be changed (`90285`, `90286`): the
  dictionary would replace the constraint the migrations write by hand, such as
  the deferred one of `modules.view_permission`. Renaming `users`, `roles` or
  `permissions` would re-point core fields and is refused with `90286`.
- A `role_permissions` row inserted without `granted_by` records the caller,
  as `user_permissions` does; it stayed empty before.
- **`assigned_by` and `granted_by` are recorded by the database.** On
  `user_roles`, `role_permissions` and `user_permissions` an INSERT records the
  caller, and a value naming another user is refused, as is any UPDATE that
  changes the column (42501, `hint.code` `90109`). An INSERT used to keep
  whatever value it was sent, and an UPDATE could change it, so anyone allowed
  to assign roles could record the assignment as another user's. A role with
  BYPASSRLS, such as the owner running a migration or an import, is exempt.
  The three fields are `disabled` inputs, like `assigned_at` and `granted_at`,
  so a form no longer offers them.
- **A `time` field is nullable**, like `date`, and has no default unless
  `default_value` sets one. A required `time` field refuses a missing value
  with `90258`.
- **`unique_value` works on every column type.** The partial unique index
  leaves out NULL, and the empty string on a TEXT column only; a `date`,
  `date-time` or `uuid` field could not be made unique before.
- **A rollup filter with a date operator refuses a child it cannot read**
  with `90272`, naming the rollup, in place of `90915`, `22003` or `22008`: a
  date of `infinity`, a year beyond 9999, an amount beyond the integer range.
- **An entity's rows in `entities` and `fields` are visible only to whoever
  may view or edit it.** `entities` carries a `select_rule`: a row is visible
  to a holder of `admin`, or of the entity's `view_permission` or
  `edit_permission`, and for an `is_a` or `has_a` entity only when its base's
  row is visible too, every level up to the root. A row of `fields` is visible
  exactly when the row of its entity in `entities` is: one semi-join on
  `entities` in the policies of `fields`, applied by `get_record_by_id()` as
  well. Every holder of `public:read` read every row of both tables.
  Non-admins no longer see the entity rows of `modules`, `roles`,
  `permissions` and the other entities they may not view, and a user whom a
  `select_rule` admits to records without either permission sees no metadata
  of the entity. Writes to both tables still need `admin`.
- **The schema functions follow the same rule.** `get_schema()`,
  `build_schema_for_table()`, `get_schema_children()`,
  `get_module_cubes()`, `get_user_cubes()` and the `90238` of
  `get_record_by_id()` describe an entity to exactly the callers who see its
  row in `entities`: the edit permission and `admin` count as well as the view
  permission, on every level. A caller who may not see an entity gets exactly
  the answer for a missing one, `Table "<name>" not found in entities` in
  every field of the error; the message `not found in tables metadata` is
  gone. `get_schema_children()` lists a child only for a caller who sees it,
  and nothing under a parent the caller does not see. A reference to an entity
  the caller does not see keeps `reference_table` and the type and Typed Id
  pattern of its own column, and loses `reference_table_id_column`,
  `reference_table_label_column`, `reference_table_singular_label` and
  `reference_table_plural_label`; its `<fk>_label` description names the
  table instead of its label. `docs/authorization.md` (I8) and `SECURITY.md`
  list what still shows that an entity exists.
- **A rule's leading `has_permission` terms are checked once per statement.**
  The terms at the start of a `select_rule`'s top-level `or` that name their
  permission in the rule, such as the `admin` term of the rules of `entities`
  and `modules`, go into the generated `SELECT`, `UPDATE` and `DELETE` policies
  as sub-selects in front of the per-row rule, so a holder of one of them no
  longer pays a rule evaluation per row. Which rows are visible to whom does
  not change.
- A role moved from a module to no module bumps the version of the module it
  left.
- **The API key of a disabled user does not validate.** `validate_api_key()`
  returns NULL for it and records no use; the key works again once the user
  is enabled.
- **A disabled user cannot sign in.** `get_userinfo()` refuses a disabled
  user with 42501 and `hint.code` `90013` before it writes anything, so a
  refused sign-in neither refreshes `last_seen` nor copies the token's claims.
  Every other request of a disabled user answers 90013 too, and 90006 now
  means only that the caller has no user record yet. `users.is_disabled` is
  `NOT NULL DEFAULT FALSE`.
- **The last-Administrator guard covers every route.** Besides the deletes
  and the disable, it refuses an UPDATE that points the last Administrator's
  `user_roles` row at another role or user (42501, `hint.code` `90104`), and
  removing or re-pointing the grant of `admin` to role 2 and deleting or
  renaming the permission `admin` (42501, `hint.code` `90108`). The hints of
  both say that a direct connection as a role with BYPASSRLS is exempt; a
  superuser without BYPASSRLS is not.
- The generated `select_rule_<entity>(row, context)` answers false when it
  is handed no context. It answered true for any row under a rule such as
  `user_id == $user_id`, because null equals null.
- A `select_rule` that raises on a row still hides the row, and now says
  so: a WARNING names the entity and the SQLSTATE, once per transaction and
  entity. The message of the error is not repeated, because it can quote a
  value of the hidden row.
- A computed field or validation rule sees `$old` whenever it can read
  it: also when the key of a `var`, `missing` or `missing_some` is computed,
  as in `{"var": [{"cat": ["$ol", "d.label"]}, "none"]}`, which read null
  before.
- **A field's `input_type_rule` is checked when the field is saved**, as
  the rules of an entity are: one that names an unknown operator is refused
  (`90909`), under the rule name `<field>.input_type_rule`.
- **`duration`, `binary` and `uuid` fields work without a `default_value`.**
  A `duration` column defaults to no time and a `binary` column to no bytes;
  a `uuid` field is nullable, like `date`, and a required one refuses a
  missing value with `90258`. A row that left such a field out, and adding
  one to a table that has rows, failed with 23502 before.
- **A changed `precision` of a `number` field alters the column.** It was
  recorded in the dictionary only, and `get_schema()` reported a scale the
  column did not have. Lowering it rounds the values the column holds, and
  any change of scale rewrites the table under an exclusive lock.
- **A field name whose generated names would be cut is refused** (`90276`):
  the relation name, the field name and 10 bytes have to fit 63, on insert
  and on a rename, and a table cannot be renamed to a longer name under
  which one of its fields would no longer fit. Two long field names of one
  table could share a constraint before.
- A rename of a field or of a table whose new generated index name is
  already carried by the index of another table is refused with `90274`, as
  creating such a field is; it failed with 42P07 before. A field rename also
  no longer renames an index of another table that spells the old name.
- A table rename rewrites only the entity argument of `set_record` in the
  rules of other entities. It replaced every text equal to the old table
  name before: a compared value, the name a `let` binds, a message.
- **A field that a rule names cannot be renamed** (`90275`). A rename
  rewrote no computed field, validation rule, `select_rule` or
  `input_type_rule`, which then read a name that was gone. The rules of the
  entity and of every is_a or has_a entity below it count, and the error
  names the rule to change first.
- A field that its entity names as `label_parent` keeps a reference
  format: changing it away from `reference` or `parent` is refused
  (`90277`). The composed label fell back to the record's own before.
- **The JsonLogic interpreter, four more answers of the reference.**
  `{"var": "a.-1"}` finds nothing, where it returned the last element of the
  array. An array compared with `==` or `!=` against a number or a string is
  joined with commas first, so `[] == 0` and `[5] == 5` are true. `+`, `-`,
  `*`, `/`, `%`, `max` and `min` over text that carries no number raise
  `90920`, where they computed with 0; null and the empty string stay 0.
  Number text with an exponent beyond what `numeric` holds is `Infinity`, or
  0 for a negative exponent, where it raised 22003.
- **Rollup filters, four places where the compiled filter answered
  otherwise than a validation rule.** Text is ordered by code point
  (`COLLATE "C"`), not by the column's collation. `===` and `!==` between a
  column and a literal of another JSON type are refused when the definition
  is saved (`90265`), and so are a number against text and a string in an
  `in` list against a number. A number is compared with a `number` column as
  it is written, not rounded to the column's decimals.
- **Every function lists `pg_temp` last in its `search_path`.** PostgreSQL
  looks a table name up in the session's temporary schema first unless the
  path says otherwise, and the request role may create temporary tables: a
  session that runs SQL as the request role could create a temporary table
  named `users` and be taken for any user, an administrator included. Not
  reachable through PostgREST.
- **Names the dictionary generates or matches by pattern.** An
  `order_column` that names a column the table already has is refused
  (`90278`); clearing it dropped that column with its data. A process gate
  names an entity: `process_gates.entity` is a reference to `entities`, so a
  gate for a name that is no entity is refused (23503), a rename carries the
  gates along, and the gates of an entity are deleted with it. A gate written
  for a name that was no entity, or left behind by a deleted entity, never got
  its triggers before. The rule predicate of an entity whose
  name ends in `_label` is no longer dropped with its label functions. A
  rollup whose function would carry the name of another parent's guard is
  refused (`90280`), and so is one whose function name is already used by a
  rollup over another link (`90281`): a name too long for an identifier is
  shortened with 8 digits of md5 and can equal another. A queue name has the
  shape of a table name, `^[a-z_][a-z0-9_]*$`, and at most 47 bytes
  (`90505`), and a queue mapping whose trigger name would not fit 63 bytes is
  refused (`90506`), as is a rename of the mapped table under which one of
  its mapping's trigger names would not fit; a queue trigger of no current
  mapping is renamed unchecked. An `order_column` longer than 63 bytes is
  refused. The request role may no longer execute
  `pgmq.convert_archive_partitioned`.
- Changing the `event_handler` or `queue_id` of a queue mapping reinstalls
  its triggers, so a write to the table enqueues what the edited mapping
  covers. The triggers of the old handler and queue stayed before.
- The request role's EXECUTE on `rbac` functions is granted with each
  function, so it does not depend on which role runs `migrate()`.
- `delete_api_key()` answers `90402` to a caller without `admin` who names
  a key of another user, as for a key that does not exist; it answered 42501
  before, which told the caller that the key id is in use.
- No generator wraps a generated function body in a fixed dollar tag; a
  column default containing such a tag used to end the body early.
- **Record references.** A record of any entity and key type is named
  `<table>:<key>`. The canonical spelling (`record_ref_canonical()`) casts
  the key to its type and back and names an is_a record by the subtype its
  key's prefix belongs to. A rename of an entity rewrites the references to it.
- **A function in `public` is API.** PostgREST serves every function in
  `public` that a request role may execute as `/rpc/<name>`, and its OpenAPI
  spec lists every function there. `public` now holds only the RPCs clients
  call and the computed columns the data dictionary generates, which take
  their row as an unnamed parameter and so are no RPCs; every other
  function, the helpers of the data dictionary and of the JsonLogic
  interpreter included, is in `common`, which PostgREST does not expose.
  `ping()`, `get_user_modules()`, `build_schema_for_table()` and
  `get_schema_children()` are no longer RPCs. `get_schemas()` is gone (call
  `get_schema()` once per table), so is `get_record_by_id(text, bigint)` (pass
  the key as text), and `dd_record_ref_canonical()` is called as
  `record_ref_canonical()`. Direct SQL that names an internal
  function writes `common.<name>`, as `common.validate_api_key()`.
- **No function in `public` shares a table's name.** The Neon Data API serves
  `GET /<name>` from a function of that name in `public` whatever its
  parameters, so `users.roles`, read as `roles(users)`, answered `GET /roles`.
  The names are now chosen so that this cannot happen:
  - A multi-reference `<field>` is read as `<field>_get`, and `get_schema`
    reports the property under that name. A client writes it by replacing the
    `_get` with `_set` (it appended `_set` before), and tells a
    multi-reference by its `format`. `GET /users?select=roles` becomes
    `select=roles_get`.
  - A filter's name starts with `is_`, `has_` or `filter_` (90928); the core
    filters already do.
  - A field name may not end in `_get` (91105, which refused `_set` alone).
  - A table name may not start with `is_`, `has_` or `filter_`, nor end in
    `_label`, `_url` or `_get` (90208), nor be the name of a function in
    `public` (90209).
- **pgcrypto moves to the schema `extensions`.** In `public` its functions
  were RPCs that every role could call, the anonymous one included, and only
  their owner can revoke them, which on Neon is the bootstrap superuser.
  `migrate()` creates `extensions` and installs pgcrypto there; PostgREST does
  not expose the schema, no request role may use it, and the Semantius
  functions call `extensions.<function>`. A pgcrypto installed in another
  schema is refused with a hint. Other code in the database that calls
  pgcrypto without a schema needs `extensions` on its search_path.
- **Typed Number keys.** An entity with `id_type` `typenumber` numbers its
  records `<type_prefix>-<number>`, such as `TASK-125` or, with
  `type_digits` 7, `INC-0000042`. The counter is a sequence named like an
  identity sequence, `<table>_<key>_seq`, owned by the key column, so it is
  renamed and dropped with the table and granted with it. Each is_a subtype
  counts with a counter of its own (`INC-00001`, `CHG-00001`) in its root's
  digits; a has_a extension takes its new keys from its base. Anyone may
  supply a key, as with an identity: it must carry the current prefix
  (`90237`) and be written with the current digits (`90287`), so a number has
  one spelling at the entity's current width; keys given before a change of
  the digits keep theirs. A supplied key does not move the counter;
  `fix_id_sequence()` and `ensure_entities()` move it past the highest number
  of the prefix, and `fix_id_sequence()` of a has_a entity answers `NULL`, as
  its keys come from its base's counter. A change of the prefix or of the
  digits applies to new numbers only. Numbers have
  gaps, and their order is the order of insert, not of commit. `get_schema()`
  reports the keys and references to them with a Typed Number `pattern`.
- **Attachable entities.** `entities.attachable` makes an entity's records
  attachable to records of the target entities listed in the new table
  `entity_attachables`, with one structure and one permission pattern for
  every attachable entity. A record has an optional parent, set on insert in
  the field `attached_to` (empty for none) and never changed, and the link
  entity `<entity>_links` the dictionary keeps names every record it is
  attached to: its parent, in the one row marked `is_parent`, which the
  database writes with the record, and the further records a client links it
  to. A client asks the same way for the records on a record, whatever their
  entity (`<t>_links.attached_to=eq.<reference>`), and creates a record on a
  parent in one call. A row of `entity_attachables` is seen by whoever sees
  both its entities, as a row of `fields` is, and written with `admin`. A
  record with a parent is read by whoever reads the parent and passes the
  entity's `select_rule`, and changed by whoever may edit the parent, or reads
  it and is "mine" (the creator, or an assignee field, `ctype` `assignee`,
  naming the caller or one of the caller's roles) or holds
  `<entity>:manage_all`; a record without a parent is read by "mine" and
  holders of `<entity>:view_all`, and changed by "mine" and holders of
  `<entity>:manage_all`. The entity's view and edit permissions always apply,
  and neither permission reaches past the parent. The dictionary creates the
  two permissions, renames and drops them with the entity, and gives an
  entity that writes no `select_rule` the default one; a request may set and
  clear the `ctype` `assignee` on a reference to users or roles of any entity
  that is not an is_a or has_a subtype (`91029`), which counts while the
  entity is attachable and stays when that is switched off.
  `attach_permission` says whether attaching
  needs to see or to edit the target; adding or removing a link also needs the
  right to change the record (`91023`). `attach_on_target_delete` says whether
  the delete of a parent cascades to its records or is refused. The delete of
  a target removes the links to it, as a foreign-key cascade, past the
  attachable entity's rules, which hold a link back only while its target
  exists; a record without a parent that loses its last link stays. The
  records it cascades to are held to the rules. A TRUNCATE is refused while
  records are attached. A module delete takes what is attached to the
  module's records along. Two attachable entities cannot be each other's
  targets (`91024`). `get_schema()` reports `attachable` and
  `attach_targets` on an attachable entity, and `attachables` on every
  entity: the attachable entities whose records can be attached to its
  records, each with its `entity_name`, `singular_label`, `plural_label`,
  `icon_name`, `view_permission` and `edit_permission`, `[]` where there are
  none. An update that changes `attached_to` is refused (`91025`), and so is
  one that changes a link row (`91026`); a client's link to a record's own
  parent (`91027`) and a client's parent link, written or removed (`91028`),
  are refused. Errors `91001`-`91029`, a block of their own.
- **Tasks, files and comments** ship as attachable entities, each with
  `<entity>:view_all`, `<entity>:manage_all` and `attach_on_target_delete`
  `cascade`. `tasks` (Typed Number keys `TASK-1`, `TASK-2`, ...) have a
  status of `10` (Open, the default), `30` (In Progress), `50` (Done) or `90`
  (Canceled), below `50` still to do, and a priority of `10` (Low), `30`
  (Normal, the default) or `50` (High). Both are two-digit numbers, which sort
  as text in the order of the lifecycle and of urgency. They mark
  `assigned_user` and `assigned_role` as their assignee fields: a task without
  a parent is seen by its assignee, its creator, the members of its role and
  holders of `tasks:view_all`, one with a parent by whoever sees the parent. A
  member of the task's role who is neither its assignee nor its creator may
  only claim it, a task without an assignee (`90279`); they may delete it. A
  session without a user, such as the installer's, passes. `public.my_tasks()`
  lists the caller's tasks still to do, open or in progress. `files` keep their content in the row, with a
  size the database sets, and their uploader keeps control of them; a file
  without a parent is its uploader's. A comment's author edits it with only
  view on its parent; a comment without a parent is a personal note. Files
  and comments keep Typed Id keys. nwind switches the three on for orders and
  customers and seeds open sample tasks `TASK-1` to `TASK-12` with six
  customers as their parents, which go with the customer and with a delete of
  the module.
- **New permissions** `public:write` (the edit permission of the three, held
  by the User role), and the `view_all` and `manage_all` permissions of each
  attachable entity, which the Administrator role holds. A rule may read
  `$role_ids`, the ids of the caller's roles.
- **Roles are readable by every user** (`view_permission` `public:read`), so a
  task can name its role.
- Removed: the `pg_extension_config_dump` registry, the three-pass restore
  procedure and the `pg_semantius.skip_audit` workaround, none of which are
  needed once no table is an extension member.
