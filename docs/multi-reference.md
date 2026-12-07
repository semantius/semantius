# Multi-reference fields

A field of format `multi-reference` holds several keys of one entity, its
target. It is read as `<field>_get` and written as `<field>_set`, both like an
array column:

```
GET /roles?select=id,role_name,permission_names_get
  -> [{"id": 10001, "role_name": "Northwind Sales", "permission_names_get": ["nwind:manage", "nwind:view"]}]
```

Its values are the rows of a junction entity. `fields.reference_table` names
the junction, as `<junction>` or `<junction>:<field>`:

```jsonc
{ "field_name": "permission_names", "format": "multi-reference", "reference_table": "role_permissions" }
{ "field_name": "attachables",      "format": "multi-reference", "reference_table": "entity_attachables:attachable" }
```

The field part names the junction's parent field that holds the values (the
named field); its entity is the target, and the values have the type of the
target's key. Another parent field of the junction points back at the field's
own entity (the back field). The field part may be left out when the junction
has exactly two parent fields and exactly one of them points at another entity;
the field the junction resolves to is then stored, so
`role_permissions` is saved as `role_permissions:permission_name`. A junction
that links two records of the same entity, such as `entity_attachables`, whose
fields both point at `entities`, needs the field named. Anything else is
refused with 91103, which names the problem.

The core entities carry four: `entities.attachables`, the attachable entities
switched on for an entity, `roles.permission_names`, the permissions granted to
a role, `users.roles`, the roles assigned to a user, and
`permissions.included_permissions`, the narrower permissions a permission
includes, read through `permission_hierarchy:included_permission_name`.

## The junction is the only source of truth

Nothing but the junction stores the values. A read computes them from it, and
a write turns into rows of it. That has three consequences, each the reason
for the design:

- **No fan-out on deletes.** Deleting a record on either side is handled by the
  foreign keys of the junction's parent fields, which delete its pairs or
  refuse the delete. An array column would have to be rewritten in every row
  that holds the deleted key, and that rewrite is what a foreign key on an
  array cannot do.
- **No drift.** There is no second copy that a direct write of the junction, an
  import or a rename could leave behind. A permission renamed cascades into
  `role_permissions` (`ON UPDATE CASCADE`), and the next read shows the new
  name.
- **The junction's read rules apply.** The read function runs as the caller,
  so the junction's row-level security decides which values a reader sees.

The read is the function `<field>_get(<entity>)`, which PostgREST serves as a
computed column. It returns the values sorted, and `[]`, never NULL, for a
record without any. PostgREST leaves computed columns out of `select=*`, so a
client names it. `get_schema` reports the field under the same name,
`<field>_get`, so the name a client reads is the name it finds there; the field
itself is stored as `<field>`. A client tells a multi-reference by its
`format`, not by the suffix.

The read function carries the suffix because a function in `public` that
shares a table's name takes over that table: Neon's Data API serves
`GET /<name>` from a function of that name whatever its parameters, so
`users.roles` read as `roles(users)` would answer `GET /roles`. A table name
cannot end in `_get` (90208), so no read function shares one.

## Writing: the column `<field>_set`

A write goes to the column `<field>_set`, an array of the target's key type,
in the same request as the rest of the record:

```
PATCH /roles?id=eq.10001   {"permission_names_set": ["nwind:view", "user:read"]}
POST  /entities            {"table_name": "invoices", ..., "attachables_set": ["comments", "files"]}
```

The database turns the array into a diff of the junction in the same statement
and transaction: the junction rows of the record that are not in the array are
deleted, and the missing pairs are inserted. Duplicates in the array collapse;
a NULL element is refused like a NULL key of the junction (23502), and a key
the target does not have like any foreign key violation (23503).

Writes go through a column of another name because PostgREST cannot write a
computed column, and a column and a function of one name resolve to the
column, which would hide the read. `get_schema` names the read, not
`<field>_set`: a client writes by replacing the `_get` of the property's name
with `_set`, a convention of the format, which the multi-select of the UI and
agents know. The column has no `fields` row, as `search_vector` has none, and
names ending in `_get` or `_set` are refused for fields (91105), so no field
can take the name of a read function or a write column.

- **NULL means "not sent", `[]` removes every value.** `<field>_set` is NULL in
  storage, and a write of NULL changes nothing. A client that saves a whole
  row back sends the NULL it read and leaves the junction alone; if the column
  read `{}`, the same save would empty it. A PATCH that leaves the key out
  touches nothing at all.
- **The response shows the array from before the write.** PostgREST builds the
  response before the junction is written, so a POST returns `[]` and a PATCH
  the previous values. A client uses the array it sent, or reads again.
- **A write of `<field>_set` is an edit of the record.** It moves
  `updated_at` and `updated_by`, and on `entities` the module version and the
  schema-cache notification, like any other edit. Everything that reads the
  stored row - the audit log, the record readers, the read policies, search -
  sees NULL. The column carries the write to the junction and holds no value
  of the record; a rule of the record cannot rely on what it sees there.
- **The last write wins on the whole set.** A write replaces the record's
  values with the array it sends. Two clients that each add one value to the
  set they read lose one of the additions; a client that needs to add or
  remove single values writes the junction directly.
- **Upserts work with the key as the conflict target.**
  `INSERT ... ON CONFLICT (<key>) DO UPDATE SET <field>_set = EXCLUDED.<field>_set`,
  which is what PostgREST sends for `Prefer: resolution=merge-duplicates`,
  applies the array to the record that exists. A value no row applies raises
  91107 instead of being lost: an upsert whose conflict target is another
  unique column, whose proposed key never becomes a stored row, and
  `ON CONFLICT DO NOTHING` (`resolution=ignore-duplicates`) on a record that
  exists.

## The caller's rights

The junction rows are written with the caller's rights: the junction's edit
permission, its row-level security and its validation rules apply as they do
to a write of the junction itself, and its own triggers run (`role_permissions`
records the caller in `granted_by`). A row is inserted with its two parent
fields alone, so every other field of the junction takes its default, and a
junction with another required field, such as a label left required, refuses
the write (90258). A pure junction is named by the two records it links, so
its label is not required.

- A pair the caller may not insert is refused with 42501, as any insert
  row-level security refuses.
- The diff deletes only the junction rows the caller sees. A row the caller
  does not see is never touched, so a caller who sees part of the junction
  changes that part and leaves the rest. A pair that exists but is hidden from
  the caller is not inserted again and raises nothing.
- Row-level security skips a visible row the caller may not delete without an
  error; the write turns that into 91106, which names the values that stay.
- The junction's own triggers refuse what they refuse on any write. A user
  never loses the User role (role 1), and the database gives every new user
  that role before the write applies its array, so a `roles_set` without
  role 1 is refused (42501) on a new user as on an existing one. The last
  enabled Administrator keeps role 2. `permission_hierarchy` refuses a cycle
  (90210), a chain deeper than 11 (90211) and a permission that includes
  itself (23514).
- A junction's trigger may keep a row that only the write would delete.
  `permission_hierarchy` keeps its system pairs (`origin` `system`), such as
  `<t>:manage_all` including `<t>:view_all`, which the platform relies on: a
  write of `included_permissions_set` that leaves one out is refused with
  91106, naming it. A direct delete of the pair removes it. The write names the
  junction in the setting `app.multi_reference_delete` while it deletes, which
  is how the trigger tells the two apart; a session that sets it itself only
  keeps its own deletes from removing such rows. Pairs a module scaffold added
  (`model`, `model_master`) are not kept, and the module's next deploy adds
  them again. The pairs the write inserts take the junction's defaults,
  `origin` `user` among them.

`roles` is `public:read`, but `role_permissions` is admin-only, so a reader
without `admin` reads `permission_names_get` as `[]` for every role. That is the
junction's read rule applying, not a missing value. The same holds for
`users.roles`: `users` is read with `user:read` and written with
`user:manage`, but `user_roles` is admin-only, so a holder of `user:manage`
without `admin` reads `[]` and is refused (42501) when a write of `roles_set`
would assign a role.

## Only the writing statement's own values reach the junction

The array goes from the BEFORE to the AFTER trigger in a transaction-local
setting, and a session can write settings too. A statement that starts while
that setting already holds values is refused (91109), so the AFTER trigger only
ever applies values that a row of the same statement carried. Without the
check, a value a session stored before calling a SECURITY DEFINER function that
writes the record would be written to the junction with the owner's rights:
`get_userinfo` inserts the `users` row of a first login, and the values would
assign whatever roles the session named. A client behind PostgREST cannot write
settings, but a session that runs SQL can. A function that the writing
statement itself calls, and that writes the entity again while the statement's
own values are pending, is refused the same way.

## Writing the junction directly

The junction is an ordinary entity, and a client may write its rows as it
always could: `POST /role_permissions {"role_id": 10001, "permission_name":
"user:read"}`. This is the way to add or remove one value without replacing
the set. The property `junction` in `get_schema` names the junction, the named
field and the back field for a client that does.

## The pick list

The values a multi-select offers are the named field's own: its
`reference_table`, filter included, which `get_schema` reports as
`reference_table_name`, the table the lookup reads. `entity_attachables.attachable`
is `entities:is_attachable`, so the multi-select of `entities.attachables`
offers attachable entities only, and `roles.permission_names` reads
`permissions`. As for a reference, the filter narrows the pick list and is not
checked on write.

## The pair index

The write inserts with `ON CONFLICT (<back field>, <named field>)`, which needs
a unique index on exactly that pair of columns. The data dictionary creates one
when the first multi-reference names the pair, unless the junction already has
a unique index on those two columns, in either order, valid, immediate,
without a predicate or expressions. It is found by its columns, never by its
name, so renames need nothing. A junction that holds duplicate pairs is refused
(91108) until they are removed. The index is built in the statement that
writes the field, and on a large junction that blocks every write to the
junction until it is built. The index stays when the last multi-reference
using it is deleted: dropping a uniqueness guarantee is not something a field
delete does on the side. `entity_attachables`, `role_permissions`,
`user_roles` and `permission_hierarchy` carry one from the start.

## What a multi-reference cannot be

It has no column, so everything that describes a column's value is refused on
it (91104): the key, required, a default, searchable, unique, a rollup, a
computed rule writing it or its write column, `label_parent` naming it, and a
delete mode, which the junction's parent fields decide; the `assignee` marker
is refused by its own check (91029). `relationship_label` stays. A name is
refused (91104) when its read function `<field>_get` would take the name of a
function in `pg_catalog`, such as `lo` for `lo_get`, or of a function in
`public` other than another multi-reference's read: fields of one name on
several entities are overloads of one read function.
The format is set when the field is created, and so is the whole
`reference_table`, the field part included: another field is another target
with another key type. Renaming the junction or its named field rewrites it.

Its entity is a plain entity: managed, not an is_a or has_a entity, and with
no is_a or has_a entity below it, which is also refused once the field exists.
The write column and its triggers belong to one table and the read function to
one row type, which a subtype's view would inherit without them. The junction
is a managed entity of `entity_type` `junction`, not an is_a or has_a entity.
A later change of the junction that breaks the resolution - a third parent
field pointing back, a parent field deleted or turned into a reference,
`entity_type` changed, `managed` switched off - is refused (91103), because
every such change resolves the multi-references that read through the junction
again.
