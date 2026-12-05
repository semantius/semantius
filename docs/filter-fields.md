# Filter fields

A filter field is a predefined, reusable condition over the records of an
entity, which a client reads and filters by like a boolean column:

```
GET /accounts?is_key=is.true&select=id,name,is_key
```

The field has format `filter` and no column. Its definition is the
`jsonlogic-filter` value in `fields.filter`:

```jsonc
{
  "field_name": "is_key", "format": "filter",
  "description": "Key accounts: tier KEY and active. Synonyms: strategic, top, tier 1.",
  "filter": { "filter": { "and": [ { "==": [ { "var": "tier" }, "KEY" ] },
                                   { "==": [ { "var": "status" }, "active" ] } ] } }
}
```

From it the data dictionary generates `public.is_key(rec public.accounts)
RETURNS boolean`, which PostgREST serves as a computed column, and sets the
field's ctype to `filter`. PostgREST leaves computed columns out of `select=*`,
so a client names the field. `get_schema` reports it as a boolean property with
`writable: false` and its definition.

The core entities carry four (`0150_dd_bootstrap.once.sql`):
`users.is_active`, every user that is not disabled, `users.is_active_user` and
`users.is_active_agent`, the people and the agents among them, and
`entities.is_attachable`.

## The rule

The rule is compiled by `jsonlogic_to_sql_condition`, the subset rollup
filters use (`docs/rollup-fields.md`, "The filter"), with one addition: a
filter field may read the request variables `$now` and `$today`, the moment
and the UTC date of the statement. A rollup may not, because its value is
stored. No other request variable is admitted: `$user_id` or `$role_ids` would
make the value of a record depend on who reads it, and a function of the row
must not. Everything outside the subset is refused with 90925.

The value is never NULL. Where the compiled SQL answers NULL, an ordering
comparison with a NULL column for one, the filter answers false, as the
interpreter reads a null as false. The compiled rule keeps SQL's semantics
otherwise, as a rollup filter does (`docs/rollup-fields.md`, "Where the
compiled filter answers otherwise than the interpreter"): `==` and `!=` compare
NULL as a value, and `!` around a comparison that is NULL stays false, where
the interpreter would answer true.

A date compared with a date-time is read as midnight UTC, and `$today` is the
UTC date, whatever the session's TimeZone. A rule that compares with a date
literal or a `date_add` of `$now` therefore answers the same for every client.

A date operator that meets a value it has no answer for, a date of `infinity`
or a year beyond 9999, refuses the read with 90926, as a rollup refuses the
write (90272). `date_add($now, ...)` never does.

## Why the function looks the way it does

The function is `LANGUAGE sql STABLE`, its body the one statement `SELECT
COALESCE(<rule>, FALSE)`, with no `SET` clause.

- PostgreSQL inlines an SQL function into the query that calls it only when the
  function has no `SET` clause and is not `SECURITY DEFINER`. Inlined, `WHERE
  is_key(a)` is the predicate over the columns themselves, with no function
  call per row. A filter over a large table depends on that.
- The body is a string, not an SQL-standard body (`RETURN <expr>`). Since the
  November 2026 releases (18.7, and the 14 to 17 releases of the same day,
  CVE-2026-6460), PostgreSQL refuses almost every change to a table while a
  function with an SQL-standard body takes its row type: a column added with a
  default, which every NOT NULL column the data dictionary adds has, the
  rebuild of `search_vector`, and any change of a column's type. An entity with
  a filter field could not get another field.
- Without `SET search_path`, the names of a string body are resolved with the
  search_path of the query that calls it. The function is `SECURITY INVOKER`
  and reads nothing but its row, so a search_path that resolves a name to
  something else changes only the caller's own query, with the caller's own
  rights. The compiled rule still names every function, and every type that is
  not an SQL keyword, with its schema (`pg_catalog.date_trunc`,
  `pg_catalog.text`, `public.jsonlogic_to_sql_date_value`); an operator is
  looked up in `pg_catalog` first unless the caller's search_path lists it
  later. `0910_test_no_unsafe_functions.sql` exempts filter functions from the
  pinned search_path rule for these reasons.
- A string body records no dependency on the columns it reads. The rule is
  compiled again at the end of every statement on the entity's fields instead:
  deleting a field a filter reads is refused with 90925, and renaming one
  rewrites the rule and the function.

Inlining saves the call. It rarely makes an index usable: `==` compiles to `IS
NOT DISTINCT FROM`, which no index serves, and the result is wrapped in
`COALESCE`.

A date operator over a column, such as `date_add(renew_on, 1, "day")`, compiles
to a call of the interpreter's own `jl_date_*` function per row, through a
wrapper with an exception block: about 12 µs per row. `date_add`, `date_trunc`
and `to_date` over arguments that are the same for every row - literals, `$now`,
`$today` and such operators nested - compile to native SQL with the same
arithmetic instead; `0556_test_filter_fields.sql` compares the two over 300
cases. On the local pgdocker container, on 2026-12-04, over 20,000 rows,
`signed_at >= date_add($now, -90, "day")` took about 4 ms native and about
250 ms through the per-row call.

The function is `SECURITY INVOKER` and reads nothing but the row it is given,
so row-level security decides which rows a reader sees, as for any column.

The comment of the function is the field's description, or its title when the
description is empty: that is the text PostgREST and the clients reading its
OpenAPI see, synonyms included.

## Names

The function is named after the field. A name is refused that ends in `_label`
or `_url` (the data dictionary gives those to the function columns of
reference and file fields), that starts with `select_rule_`, or that a function
in `pg_catalog` or `public` already has. A filter named `to_jsonb` would be an
exact-match overload of `pg_catalog.to_jsonb` for the entity's rows, which
every generated trigger calling `to_jsonb(NEW)` would pick up. Filters of the
same name on several entities are overloads of one another and are allowed.

## Lifecycle

- The rule is compiled at the end of the statement that writes the field, when
  every column the statement adds exists. A filter may therefore read a column
  created in the same statement, in any order. `ensure_entities` applies filter
  fields after every other field, rollups included.
- Renaming a field a filter reads rewrites the rule. Renaming the filter field
  renames the function. The format `filter` is set when the field is created
  and never changed.
- A filter field cannot be required, searchable, unique, the key, a rollup, or
  written by a computed rule (90925, and 90907 from the other side).
- A filter on an is_a or has_a entity reads its view, which shows the whole
  record. A filter of a base is generated for every entity below it too, so
  the record answers it whichever entity it is read through.

## Filters on references

A reference, parent or multi-reference field may narrow the records its lookup
offers to those where a boolean or filter field of the referenced entity is
true. `fields.reference_table` then holds `<table>:<field>`:

```jsonc
{ "field_name": "assigned_to", "format": "reference", "reference_table": "users:is_active_user" }
```

The field belongs to the entity's record, its own or one of an entity it is
based on. A client splits the value at the colon and asks for
`/users?is_active_user=is.true`. `get_schema` emits the stored value; the
`<fk>_label` property names the entity alone, because that is where the label
comes from.

- **Pick list only.** Record writes are not checked against the filter; the
  foreign key stays the only check. A record kept for history may keep a user
  who has since been disabled, and a check on write would refuse every later
  edit of that record.
- **The filter may change, the entity may not.** The stored values are keys of
  the entity, so the entity stays write-once (90289); the filter keeps every
  key valid, so it may be added, changed or removed, also on a core field.
- **Lifecycle of the named field.** A rename rewrites every filter that names
  it, including those on references to an entity based on its own. A delete is
  refused while a reference filters by it (91102): dropping the filter would
  widen a pick list, inactive users offered again, without anyone deciding it.
  A format change needs no rule of its own: a boolean is the only format with
  a BOOLEAN column, so 90223 refuses changing it on a managed entity, and the
  format `filter` is write-once. An unmanaged entity has no column, so there a
  format change stays allowed and the filter then names a field that is no
  longer boolean.
- **The lock.** Setting a filter holds the named field's row `FOR KEY SHARE`
  until the field commits, as setting the entity holds the entity's row. A
  delete or rename of the named field in another transaction waits instead of
  missing the reference that has not committed yet; edits of its other columns
  go through.
- **ensure_entities** writes a reference with its entity first and its filter
  after every field of the document exists, so the field it names may come
  later in the file, a filter field last of all.
