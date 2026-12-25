# Filter fields

A filter field is a predefined, reusable condition over the records of an
entity, which a client reads and filters by like a boolean column:

```
GET /accounts?is_key=eq.true&select=id,name,is_key
```

A filter is only ever checked for true; "Checking a filter" below says why.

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

From it the data dictionary generates `public.is_key(public.accounts)
RETURNS boolean`, which PostgREST serves as a computed column, and sets the
field's ctype to `filter`. Its parameter has no name, which is what keeps
PostgREST from serving it as an RPC under `/rpc` as well; the body reads the
row as `($1)`. PostgREST leaves computed columns out of `select=*`,
so a client names the field. `get_schema` reports it as a boolean property with
`writable: false` and its definition.

The bootstrap entities carry four (`0150_dd_bootstrap.once.sql`):
`users.is_active`, every user that is not disabled, `users.is_active_user` and
`users.is_active_agent`, the people and the agents among them, and
`entities.is_attachable`. `tasks.is_open`, every task still to do, comes with
its entity (`0460_tasks_files_comments.jsonc`).

## The rule

The rule is compiled by `jsonlogic_to_sql_condition`, the subset rollup
filters use (`docs/rollup-fields.md`, "The filter"), with two additions. A
filter field may read the request variables `$now` and `$today`, the moment
and the UTC date of the statement. And it may test an integer column for the
caller:

| Rule | Compiled SQL |
|---|---|
| `{"==": [{"var": "owner_id"}, {"var": "$user_id"}]}`, either order | `(($1).owner_id = rbac.caller_id() AND ($1).owner_id IS NOT NULL AND rbac.caller_id() IS NOT NULL)` |
| `{"!=": ...}`, the same operands | `NOT (` the form above `)` |
| `{"in": [{"var": "team_role"}, {"var": "$role_ids"}]}` | `(($1).team_role = ANY (rbac.caller_role_ids()) AND ($1).team_role IS NOT NULL)` |

Each form is false, never NULL, for a NULL column and for a session without a
user, so `!=` ("not mine") includes the records that have no owner, as the
interpreter answers. Every other use of `$user_id` or `$role_ids` is refused
with 90925 and named: an ordering comparison, a literal, a column that is not
an integer, `$role_ids` anywhere but the list of `in`. The value of a record
then depends on who reads it, as it depends on when through `$now`; nothing
stores or shares it, and row-level security still decides which records a
reader sees. A rollup may read no request variable, because its value is
stored. Everything outside the subset is refused with 90925.

The value is never NULL. Where the compiled SQL answers NULL, an ordering
comparison with a NULL column for one, the filter answers false, as the
interpreter reads a null as false. The compiled rule keeps SQL's semantics
otherwise, as a rollup filter does (`docs/rollup-fields.md`, "Where the
compiled filter answers otherwise than the interpreter"): `==` and `!=` compare
NULL as a value, and `!` around a comparison that is NULL stays false, where
the interpreter would answer true. The caller forms above are never NULL, so
this does not apply to them.

A date compared with a date-time is read as midnight UTC, and `$today` is the
UTC date, whatever the session's TimeZone. A rule that compares with a date
literal or a `date_add` of `$now` therefore answers the same for every client.

A date operator that meets a value it has no answer for, a date of `infinity`
or a year beyond 9999, refuses the read with 90926, as a rollup refuses the
write (90272). `date_add($now, ...)` never does.

## Why the function looks the way it does

The function is `LANGUAGE sql STABLE`, its body the one statement `SELECT
<rule>`, with no `SET` clause.

- The rule is two-valued without a `COALESCE`. A condition that can be NULL is
  written `(...) IS TRUE` where it stands, and a `!` over one as
  `(NOT (...)) IS TRUE`; a comparison, an `in` with literals or a bare boolean
  column whose columns are all `NOT NULL` and which holds no date operator,
  and the caller forms, need neither. `(A AND B) IS TRUE` answers what
  `COALESCE(A AND B, FALSE)` answers, and so does `A IS TRUE AND B IS TRUE`, so
  the answer is the same. A `COALESCE` is not used because PostgreSQL counts it
  as possibly leaky: under row-level security a condition that contains one
  never becomes an index condition and runs after the policy, so it would hide
  every other condition of the rule from an index.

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
  and reads nothing but its row and, for `$user_id` and `$role_ids`, the
  caller's own context, so a search_path that resolves a name to
  something else changes only the caller's own query, with the caller's own
  rights. The compiled rule still names every function, and every type that is
  not an SQL keyword, with its schema (`pg_catalog.date_trunc`,
  `pg_catalog.text`, `common.jsonlogic_to_sql_date_value`); an operator is
  looked up in `pg_catalog` first unless the caller's search_path lists it
  later. `0910_test_no_unsafe_functions.sql` exempts filter functions from the
  pinned search_path rule for these reasons.
- A string body records no dependency on the columns it reads. The rule is
  compiled again at the end of every statement on the entity's fields instead:
  deleting a field a filter reads is refused with 90925, and renaming one
  rewrites the rule and the function.

Inlining saves the call. The caller forms are index conditions: an index on
the column answers "mine", and three of them ORed give a `BitmapOr`, also
under row-level security, also next to other conditions. Comparisons with a
literal are not: `==` compiles to `IS NOT DISTINCT FROM`, which no index
serves.

`rbac.caller_id()` and `rbac.caller_role_ids()` are SQL functions PostgreSQL
inlines too: a function call per row would make every row pay a PL/pgSQL frame,
and an inlined function may not hold the sub-select through which a policy
reads the caller once per statement. They read the request context the
permission readers cache in transaction-local settings, under the same test as
`rbac.user_id()`, and never raise: without a user they answer NULL and an empty
list. The first evaluation of a transaction fills the cache, and every row
after it reads a few settings. In a PostgreSQL 18 OAuth bearer session the
cache is never trusted, and a session without a user has none, so there every
evaluation rebuilds the context. With an index that happens once per query; a
sequential scan pays it per row. On the local pgdocker container, on
2026-12-05, over 100,000 rows:

| Session | "Mine" | "Not mine", unpaged | "Not mine", `limit 25` |
|---|---|---|---|
| JWT, under row-level security | 0.017 ms (index) | 52 ms | 0.037 ms |
| No user | 0.016 ms | 1,416 ms | 0.42 ms |
| OAuth bearer | 0.22 ms | 4,228 ms | 1.8 ms |

A date operator over a column, such as `date_add(renew_on, 1, "day")`, compiles
to a call of the interpreter's own `jl_date_*` function per row, through a
wrapper with an exception block: about 12 µs per row. `date_add`, `date_trunc`
and `to_date` over arguments that are the same for every row - literals, `$now`,
`$today` and such operators nested - compile to native SQL with the same
arithmetic instead; `0556_test_filter_fields.sql` compares the two over 300
cases. On the local pgdocker container, on 2026-12-04, over 20,000 rows,
`signed_at >= date_add($now, -90, "day")` took about 4 ms native and about
250 ms through the per-row call.

The function is `SECURITY INVOKER` and reads nothing but the row it is given
and the caller's own context, so row-level security decides which rows a
reader sees, as for any column.

The comment of the function is the field's description, or its title when the
description is empty: that is the text PostgREST and the clients reading its
OpenAPI see, synonyms included.

## Checking a filter

A filter is only ever checked for true, with `?<field>=eq.true`, and always
read a page at a time (`limit`). For the opposite, define a second filter with
the inverted rule, `is_not_mine` next to `is_mine`, and check that one for true.

- PostgREST sends `eq.true` as `<field>(t) = $1`, a bind parameter. When
  PostgreSQL plans the statement with the value, it reduces `= true` to the
  rule itself, and an index can answer it. `is.true` and `is.false` become
  `IS TRUE` and `IS FALSE`, which PostgreSQL never reduces, so they use no
  index.
- PostgreSQL caches the plan of a statement by its text, and `eq.false` has the
  text of `eq.true`. In the default `plan_cache_mode` it may settle on one
  generic plan for that text, which cannot reduce `= $1` and scans. Measured on
  2026-12-05, an unpaged statement with embeddings whose first runs were mostly
  `false` did so for good: "mine" then took 10.4 ms instead of 0.1 ms over
  20,000 rows. A statement only ever run with `true`, and every paged one,
  kept the index. A second filter has its own text and its own cached plan.
- Under `plan_cache_mode = force_generic_plan` no request form keeps the index.

## Names

The function is named after the field, and a filter's name starts with `is_`,
`has_` or `filter_` (90928, on create and on rename): `is_key`, `has_open_orders`,
`filter_overdue`. Its title stays free. The prefix is what keeps a filter's
function from sharing a table's name, which no table name may start with
(90208): Neon's Data API serves `GET /<name>` from a function of that name in
`public` whatever its parameters, so a filter named like a table would take
that table over.

A name is also refused that ends in `_label` or `_url` (the data dictionary
gives those to the function columns of reference and file fields) or that a
function in `pg_catalog` or `public` already has (90925), and one that ends in
`_get`, the read of a multi-reference (91105). A filter named `has_table_privilege`
would be an exact-match overload of `pg_catalog.has_table_privilege` for the
entity's rows, and answer that call wherever the search_path reaches `public`.
Filters of the same name on several entities are overloads of one another and
are allowed.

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

A reference or parent field may narrow the records its lookup offers to those
where a boolean or filter field of the referenced entity is true.
`fields.reference_table` then holds `<table>:<field>`:

```jsonc
{ "field_name": "assigned_to", "format": "reference", "reference_table": "users:is_active_user" }
```

The field belongs to the entity's record, its own or one of an entity it is
based on. A client splits the value at the colon and asks for
`/users?is_active_user=eq.true`. `get_schema` emits the stored value; the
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

A multi-reference uses the same `<table>:<field>` form for another purpose:
there the table is its junction and the field the junction's parent field that
holds its values (`docs/multi-reference.md`). Its pick list is that parent
field's own filter.
