# Rollup fields

A rollup field holds an aggregate over the records of a child entity: the sum
of an order's line amounts, the number of tickets a customer has open, the
latest shipping date of an order's lines. The database maintains it. This page
records the rules and the reasons; what each function and trigger does is in
`apps/_core/migrations/0440_rollup.sql` and `schema.md`.

## What a rollup is

A rollup is a **property of a field, not a format**. The field keeps an
ordinary format, because the format is what drives forms and grids, and the
definition in `fields.rollup` is what makes it a rollup:

```jsonc
{
  "link_field":  "order_details.order_id",   // <child entity>.<reference or parent field pointing at this entity>, or <attachable entity>.attached_to
  "function":    "sum",                      // sum | min | max | avg | count
  "value_field": "amount",                   // a field of the child; required unless function is count, forbidden with count
  "filter":      {"==": [{"var": "status"}, "open"]},  // optional, see "The filter"
  "include_hidden_rows": true                // optional, see "Hidden child rows"
}
```

The field's `ctype` becomes `rollup`. It is derived from the definition, never
sent by a client, and it is the marker to query for: `WHERE ctype = 'rollup'`,
`/fields?ctype=eq.rollup`, the `ctype` of every property `get_schema()`
returns, the `(rollup)` mark in `schema.md`. Unlike the other managed markers
(`id`, `label`, `audit`, `core`), `rollup` does not make a core column: the
field stays the administrator's to rename, to retype within its column type
and to delete (`dd_ctype_is_core` in `0160_dd_functions.sql` is the one
predicate every protection keys on).

## The result type follows the value field

The format of the rollup field has to fit what it holds, and the data dictionary
refuses a definition whose format does not (90268):

| function | value field | format of the rollup field |
|---|---|---|
| `count` | none | an integer format (`int64` recommended) or `number` |
| `sum` | a numeric format | a numeric format; `number` keeps every digit, an integer format is the administrator's choice and overflow is theirs |
| `avg` | a numeric format | `number`, `float` or `double` |
| `min`, `max` | a numeric, text-typed, `date` or `date-time` format | the same column type as the value field: `email` over `text` passes (both TEXT), `date` over `date-time` does not |

**Decimal places are copied.** When the value field is a `number`, the rollup
field takes its `precision` when it is saved with a definition, so a sum of
three-decimal amounts has three decimals. An `avg` over integers keeps the
rollup field's own precision. A later precision change on the value field
alters the child's column and leaves the rollup field alone: it keeps the
precision it copied and its column the scale, and the totals stay right at
that scale. The rollup takes the value field's new precision the next time it
is saved with a change of its definition, format or precision, and its column
follows.

**Empty aggregates.** A parent with no matching child holds the format's zero
value: `0` for numbers, `''` for text, and NULL for `date` and `date-time`,
which are nullable formats. `sum` and `avg` are computed in `numeric` whatever
the value column is, so an integer sum cannot overflow and a float sum is
exact before it is cast to the column.

**Changing the type.** A definition that needs another column type
(`sum(amount)` to `max(ship_date)`) is a format change, and goes through the
usual rule for one: 90223, drop and recreate the field.

Keys, booleans, times, durations, UUIDs, binaries and JSON cannot be
aggregated (90264); nothing a rollup column could hold comes out of them.

## Which entities qualify

The child must point at the parent through a `reference` or `parent` field,
named in `link_field` as `<child>.<field>` (90262). A tree is allowed: the
child may be the parent itself. A rollup may aggregate another rollup (a sum
of totals), but a chain of rollups that comes back to the field is refused
(90267). A field has one derivation: a field one of the entity's
`computed_fields` names (`ctype = 'computed'`) cannot be a rollup (90261), and
a computed rule cannot name a rollup field (90907), because the rule would run
after the rollup guard and overwrite the aggregate. An unmanaged entity on
either side keeps the definition as metadata; the objects are generated when
both are managed.

`is_a` and `has_a` entities keep a record in several tables, which decides what
they can be in a rollup (90249 otherwise):

| | `reference` or `parent` link | `attached_to` link |
|---|---|---|
| the parent is an `is_a` or `has_a` entity | refused: the total is written to one table, past the rules of the other levels | refused |
| the parent has `is_a` subtypes | allowed | refused: the subtype's rules would not see the total move |
| the child is an `is_a` entity | refused: the triggers of the link see the write of one table, not of the record | allowed |
| the child is a `has_a` entity | refused | refused: a base record can have several extensions |

## Attached records

A task, file or comment names its parent in `attached_to`, which can hold a
record of any target entity, so it is no reference field. A rollup may still
aggregate over it: name the attachable entity, or an `is_a` subtype of one at any
depth, and `attached_to`. This counts the rejected approvals of a purchase
request, where `approval_tasks` is an `is_a` of `tasks`:

```jsonc
// on purchase_requests
{"link_field": "approval_tasks.attached_to", "function": "count",
 "filter": {"==": [{"var": "decision"}, "rejected"]}, "include_hidden_rows": true}
```

The value field and the filter may name fields of the subtype and fields it
inherits. Only the parent in `attached_to` counts, never the further records a
task is shown on (`<entity>_links`). `entity_attachables` has to list
`approval_tasks` itself for `purchase_requests`; a row for `tasks` does not admit
it. Without that row the rollup is accepted and stays 0, since nothing can be
attached.

**Such a total moves once, at the end of the transaction.** An approval task is
stored in two tables, and one edit of it can write both. Recomputed after each
statement, the request would pass through totals that never were true, and a rule
on the request would refuse a correct edit because of one. So a statement only
notes the parents it touched, in `common.rollup_pending`, and one deferred
trigger recomputes each of them when the transaction ends
(`apps/_core/migrations/0495_rollup_attached.sql`). What follows from that:

- When a rule of the parent refuses the total, the error arrives at `COMMIT` and
  undoes the whole transaction. PostgREST runs each request as one transaction,
  so its client gets the usual error response.
- Inside a transaction, a read of the parent shows the old total until the end. An
  update of the parent itself recomputes its totals first, so its rules never
  judge an old one.
- `SET CONSTRAINTS ... IMMEDIATE` makes the recalculation run earlier. Nothing a
  client can do makes it not run.

**Write the parent's rule on the state, not on the change.** Someone can add an
approval task while another user approves the request. "An approved request has no
open task and at least one approved one" is checked again when the new task
commits, and refuses it:

```jsonc
{"or": [{"!=": [{"var": "status"}, "approved"]},
        {"and": [{"==": [{"var": "open_approvals"}, 0]},
                 {">":  [{"var": "approved_approvals"}, 0]}]}]}
```

A rule that only looks at the moment the status changes would let it through.

**A user who can only view the request still affects it.** Attaching a task needs
view access to its parent, not edit access (unless `attach_permission` is
`edit`). Such a write moves the request's totals and runs its rules, queue
messages and RACI triggers as the user who wrote the task.

**A loop.** A chain of rollups that comes back to the field is also refused (90267)
when it passes through filter columns, once one of its links is `attached_to`: at
the end of a transaction such a loop would not end by itself, and the commit
would not return. The check follows rollups only. A loop that passes through a
computed field is not found; do not build one.

## Hidden child rows

The aggregate is computed as the data dictionary owner over **every** child record
and stored on the parent, where every holder of the parent's view permission
reads it. When the child is more restricted than the parent, because it has a
`select_rule` of its own or a different `view_permission` (which may be
narrower; the data dictionary does not try to prove otherwise), or when it is
linked through `attached_to`, whose readers the attachable entity's rule decides,
the rollup would
show readers of the parent a sum, count, minimum or maximum over rows their
row security hides, a capability the access-checked `set_record` path never
had. Such a rollup is refused (90269) unless its definition carries
`"include_hidden_rows": true`. The flag is the administrator's decision, on
record in the definition. Giving a child a restriction while unflagged
rollups aggregate over it is refused with the same code, so a restriction
added later cannot turn an existing rollup into a leak. `SECURITY.md` lists
the flag among the things the extension does not protect against.

## What is generated

All generated as the data dictionary owner, so they bypass row security (the
maintenance has to see every child row and write a parent the writing user may
not be allowed to edit):

- `common.rollup_<child>_<link>()`, one per child table and link field, with
  four statement-level triggers on the child table (`<name>_ins`, `_upd`,
  `_del`, `_trc`). It locks the parents a statement touched, then recomputes
  every rollup column that aggregates through that link for them, one UPDATE per
  statement, and writes a parent only when a value moved. After `TRUNCATE` it
  recomputes every parent.
- `common.rollup_guard_<parent>()` behind the row trigger `a_rollup_guard` on
  the parent table. No client can write a rollup column: on INSERT it is
  the empty aggregate, on UPDATE a changed value is recomputed. The guard
  sorts before `compute_validate_trigger`, so the parent's computed fields see
  the true value. `input_type` stays as the author set it: the guard
  overwrites whatever a form submits, and a client renders a visible field
  with ctype `rollup` disabled. `required`, `searchable` and `unique_value` are
  refused (90261).
- The parent's `update_<parent>_updated_at` and `audit_i_u_d` triggers carry
  the rollup columns as ignored columns.
- For rollups over `attached_to`, instead of the function per link:
  `common.rollup_attached_<parent>(text[])`, which locks and recomputes the given
  records of the parent, and the triggers `rollup_note_ins`, `_upd`, `_del` and
  `_trc` on each table a counted record is stored in. The guard recomputes these
  columns on every UPDATE of the parent, changed or not.

Names longer than an identifier allows are shortened with an md5 tail, which
two links can share, and a name of 58 characters is kept as it is and can equal
a shortened one. A rollup whose function name a rollup over another link
already uses is refused (90281), so two names never silently become one.
Nothing here may be created any other way; `AGENTS.md` lists the generated objects.

## What happens on the parent

A child write that moves a total runs the parent's **own trigger stack**: its
`computed_fields` and `validation_rules` (evaluated as the user who wrote the
child), its queue mappings and its RACI triggers. That is deliberate: a rule
such as "the total stays under the credit limit" is a rule across records, and
a queue consumer wants to know when a total changed. The cost is that a parent
rule testing the writer's permission blocks child writes by users who cannot
edit the parent, and that queue traffic grows with child writes.

Two things do **not** happen. `updated_at` and `updated_by` do not move and no
audit row is written when a child write changes nothing but rollup columns: a
moved total is not an edit of the parent record. The trigger that keeps
`updated_at` therefore carries the rollup columns as arguments, which also means
a write that changes nothing does not move `updated_at` or `updated_by` (the behavior
`common.update_updated_at_column` describes for tables that opt in). When a
real column of the parent changes, the audit row still carries the rollup
columns in `record` and `old_record`; only the gate ignores them.

  ## The filter

  The filter is JsonLogic over the child record, compiled to SQL by
  `jsonlogic_to_sql_condition` (`0055_jsonlogic_to_sql.sql`, which filter fields
  share), never interpreted: it runs inside a generated aggregate as the owner on
  every child write. It is a closed subset, and
  `docs/jsonlogic-optimization-candidates.md` §5 records why that subset exists
  next to the one interpreter:

  | JsonLogic | SQL |
  |---|---|
  | `{"and": [a, b, ...]}`, `{"or": [...]}` | `(a AND b)`, `(a OR b)` |
  | `{"!": x}`, `{"!!": x}` | `NOT (x)`, `(x)` |
  | `==`, `===` / `!=`, `!==` | `a IS NOT DISTINCT FROM b` / `a IS DISTINCT FROM b`, so `null` compares as JsonLogic expects. `===` and `!==` compare the types first, so a literal of another JSON type than the column's is refused: a string against a number column, a number against a text column |
  | `<`, `<=`, `>`, `>=` | `a < b`; `<` and `<=` also take three operands (`a < b AND b < c`). A NULL side yields NULL and **excludes** the row, where the interpreter would read NULL as 0. Text is ordered by code point (`COLLATE "C"`), as the interpreter orders it, whatever the collation of the column |
  | `{"in": [x, [l1, l2]]}` | `x IN (l1, l2)`, literals only in the list, never empty. A string in the list against a number is refused: the interpreter looks for the value itself in the list, where a number equals no string |
  | `{"var": "column"}` | the child's column: a plain name, present in the catalog, of type text, boolean, integer, numeric, float, date, timestamp, time, uuid, Typed Id or Typed Number. A Typed Id or Typed Number literal compared with one is checked against its grammar |
  | a string, number or boolean | a literal cast to the type of the column it is compared with. Against a `number` column it is compared as it is written, not rounded to the column's decimals: `1.501` equals no value of a two-decimal column. A number against text (a text column or `date_format`) is refused: cast to text it would equal only the value written that way and order as text, where the interpreter reads both sides as numbers and `"10.0"` equals 10. Written as a string, it is text on both sides |
  | a bare `{"var": "flag"}` | a boolean column as a condition |
  | `date_add`, `date_diff`, `date_part`, `date_trunc`, `to_date`, `date_format` as a value | a call of the interpreter's own `jl_date_*` function for each child, so the filter and a validation rule cannot disagree |

  A date operator takes a date or date-time column, an ISO 8601 literal or another
  date operator as its date. Its unit, part or pattern is a literal, and its amount
  is a literal or an integer column. A duration column is accepted only as the
  duration of `date_add` on a date-time, because on a date column a value with a
  time of day would fail an otherwise valid child write. Everything the operator
  would refuse is refused when the definition is saved, and so is a blank date or
  amount, whose value could only ever be null.

  A column can still hold a value the operator has no answer for: a date of
  `infinity`, a year beyond 9999, an amount beyond the integer range, or one that
  carries the date past the last timestamp. Counting such a child in or out
  would both be a guess, so its write is refused with 90272, which names the
  rollup.

  A date literal compared with a date or date-time column has to be ISO 8601 and is
  read in UTC, and a date column compared with a date-time is read as midnight
  UTC, whatever the TimeZone of the session that writes the child.

  A date operator over a column of the child costs one function call per
  sibling, with an exception block, a subtransaction each time
  (`jsonlogic_to_sql_date_value`); `date_add`, `date_trunc` and `to_date` over
  literals compile to native SQL with the same arithmetic and cost nothing per
  sibling (`docs/jsonlogic-optimization-candidates.md` §5); every other
  operator is SQL the aggregate evaluates itself. On the local pgdocker container,
  on 2026-11-15, one child write under a parent with 10,000 children took 89 to
  97 ms with a `date_part` filter and 1.1 to 1.9 ms with a plain one.

  **Where the compiled filter answers otherwise than the interpreter.** The
  filter compares values of the column's type, the interpreter the JSON a row
  turns into. Four places follow from that and are meant:

  - `!` over a comparison that is NULL. SQL's `NOT` keeps NULL, so a row whose
    column is NULL is in neither `{">": [{"var": "n"}, 5]}` nor its negation.
    The interpreter always answers true or false, so the row is in one of the
    two. Write `{"or": [{"==": [{"var": "n"}, null]}, ...]}` to count it.
  - A date-time literal equals the column whatever its spelling:
    `2026-02-20T12:00:00Z` and `2026-02-20T12:00:00+00:00` are one moment. The
    interpreter compares the text.
  - A UUID literal equals the column in capitals as in lower case.
  - A number with a fraction against an integer column is refused when the
    definition is saved, where the interpreter would compare the two numbers.

  Where a literal of another type than its value would count other rows on the
  two sides (`===` or `!==` across types, a number against text, a string in an
  `in` list against a number), the filter is refused when the definition is
  saved instead.

  One insert of several fields may create a child's fields and the rollups over
  them together: a definition may name, as its `link_field`, its `value_field` or
  in its filter, a field whose row comes earlier in the same statement. A field
  whose row comes later is refused as if it did not exist.

  Everything else is refused when the definition is saved (90265) and the error
  names what was refused: any other operator (`if`, arithmetic, `cat`,
  `substr`, `merge`, `missing`, `some`, the other custom operators), a request
  variable (`$user_id`, `$now`, `$today`: a rollup can only be kept correct by
  triggers if it depends on the child row alone), a path, a `var` with a
  default, an operator object with two keys, a literal the column cannot be cast
  from (caught by an `EXPLAIN` probe at save time, so not at the first child
  write).

  Why this is safe to run as the owner: a column name reaches the SQL only after
  it was found in `pg_attribute` of the child relation and only through `%I`; a
  literal only through `%L` with a cast to a type name taken from the catalog;
  operators come from a fixed list; and the generated body is wrapped in a
  dollar tag derived from the body itself, so no literal can end it early.

## Lifecycle

- **Creating a rollup, or changing its definition,** recomputes every parent
  record whose stored value differs (a backfill): one pass over the parent
  table, row locks on the rows that change, no rewrite. The guard recomputes
  each changed row once more.
- **A backfill is a recalculation, not an edit.** Unlike a child write, it moves
  no `updated_at` or `updated_by` and writes no audit row, queue message or RACI event, on the
  parent or on any rollup parent above it. Those tables take no other writes
  until its transaction commits. Saving a computed rule applies it to existing
  records the same way, and a record that cannot take its new value refuses the
  save (90908), so a computed field over a rollup is never left behind.
- **Removing the definition** (`rollup` back to `{}`, the field stays) keeps the
  last values as ordinary data, clears the `rollup` marker and drops the
  generated objects. The field becomes an ordinary, editable field. Removing a
  computed rule works the same way.
- **Renames** are followed: a renamed child or parent table, link field, value
  field, filtered column or rollup field rewrites the definitions that name it
  and regenerates the objects under the new names.
- **Deleting** the link field, the value field, or the child entity is refused
  while a rollup of another entity depends on it (90266), unless the same
  module delete takes both sides along. Deleting the rollup field drops the
  generated objects when it was the last one through its link, and returns the
  parent's `updated_at` and audit triggers to their plain form.
- **Attached records** follow the same rules. Pending totals are brought up to
  date before a rename of an entity, and before and after a backfill, so a
  backfill of tasks leaves no trace on their parents either. A module delete that
  takes the parent entity recomputes nothing for it.
- **A `.jsonc` definition** may list a rollup before the child entity it
  aggregates over: `ensure_entities` applies rollup fields after every other
  field of every entity, which is why a rollup's column lands after its
  entity's other columns.

## Cost and concurrency

A statement that touches children of N parents runs N aggregate queries per
rollup column through that link; the link field's index keeps each one to the
siblings. It first locks those parents in key order, with `FOR NO KEY UPDATE`, so
concurrent writes to children of one parent wait for each other until commit, even
when no total moves. A foreign key check takes a weaker lock and does not wait.

Key order makes two statements through one link over the same parents queue rather
than deadlock. It cannot order locks taken in separate steps, so these can still
deadlock:

- **Two links to one parent table.** A child locks through each link in turn, so a
  transfer from A to B and one from B to A can cross.
- **A tree.** A statement with children under both a node and its parent locks the
  two in key order, usually parent first, while a write under the node alone locks
  the node and then climbs to the parent.
- **A parent, then its child.** A transaction that writes a parent and then a child
  can cross a write to that child, which holds the child row while it waits for the
  parent, even when that write moves no total.

- **Deleting a parent while its attachments are edited.** The delete holds the
  parent and waits for the task; the edit holds the task and waits for the parent
  when it commits.

PostgreSQL aborts one transaction with `40P01`. It changes nothing, so the totals
stay right, and its writer has to retry it.

The lock comes before the aggregate because the aggregate has to see the writer
ahead. An UPDATE that waits for a row lock keeps the value it computed from its
snapshot, which could not see the other writer's children, and rechecks
`IS DISTINCT FROM` against the row that writer committed. Two inserts under a
`count`, or two that add the same amount, compute the same value, so the second
skips the row and its children are never counted. Nor can the lock be skipped when
a total looks unchanged: a writer inserting 3 under a `max` of 10 sees no change
while another deletes the 10 without seeing the 3. The pgTAP suite runs in one
session and cannot show any of this; `pgdocker/pg-rollup-race.sh` does.

A rollup over `attached_to` takes the same locks in the same order, at the end of
the transaction, so writers wait for each other only while they commit. The work
does not grow with the number of statements: on the local pgdocker container, on
2026-12-31, the commit of 1,000 changed approvals of one request took 13 to
50 ms, for three totals, whether one statement or a thousand had changed them.

The filter compiler has no depth bound and the save-time probe plans whatever was
written, the same trusted-administrator residual `SECURITY.md` accepts for rules.
