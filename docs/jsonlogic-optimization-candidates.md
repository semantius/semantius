# Finding JsonLogic optimization candidates

Last updated 2026-12-05.

Semantius stores row-visibility, computed-column and validation rules as
JsonLogic in the data dictionary, and evaluates them with the interpreter in
`0050_jsonlogic.sql`. That interpreter runs **once per row**, and it is opaque to the
query planner: no index on a column named in a rule can ever be used to satisfy
that rule.

The escape hatch is a **named operator** — a domain operator implemented once
in the interpreter and emitted as native SQL by the policy builder. Named
operators are cheap to evaluate and, where the emitted SQL is a plain column
comparison, indexable. No named operator exists yet. What a policy emits as SQL
today is four exact term shapes, in one position only, the leading run of a
`select_rule`'s top-level `or` (§6 below): `has_permission` with a literal
name, a column against `$user_id`, a column in `$role_ids`, and a text column
against a string. `is_raci_actor`, `has_consultation`, every other operator and
every other shape are interpreted.

This document is about deciding *which* operator to add next on evidence rather
than on hunch. It is a periodic review, not something to automate or to run
continuously.

Two other routes were designed and rejected before this one. Both reasons are
written out under "Do not write a general compiler" below, so this page stands
on its own.

---

## Status: open, not scheduled

This work is owned by no plan, and this document is its only record. Whether
and when to pick it up is open.

These entities ship a `select_rule`:

- `entities` and `modules` (`0150_dd_bootstrap.once.sql`), one row per entity
  and per module. The `entities` rule reads its base through `set_record` for
  every row.
- `user_bookmarks` (`0410_user_bookmarks.jsonc`), a per-user bookmarks table:
  `{"==":[{"var":"user_id"},{"var":"$user_id"}]}`.
- `tasks`, `files` and `comments` (`0460_tasks_files_comments.jsonc`), and every
  other attachable entity, which gets `dd_attach_default_rule`
  (`0450_attachables.sql`) when it has none:
  `{"or":[{"has_permission":"<t>:view_all"},{"!=":[{"var":"attached_to"},""]},{"==":[{"var":"created_by"},{"var":"$user_id"}]}, ...]}`,
  with one more term per assignee field.

`tasks`, `files` and `comments` grow with use. Their rules, the default rule of
every other attachable entity and the rule of `user_bookmarks` are made of the
term shapes of §6 alone, so their policies check the whole rule as SQL and run
no interpreter for a read. Measured on 2026-12-05 on the local pgdocker
container, over 100,000 tasks, on a connection where `app.row_move` had never
been set: a reader without `tasks:view_all` who sees 22 of them waits about 200 ms for all
of them and about 27 ms for a page of 25, where the same rule run through the
interpreter took about 10,400 ms and 9,800 ms. A holder of `tasks:view_all`
waits about 170 ms for all 100,012. Both are still sequential scans (§6).

What stays interpreted is every other shape: a term after the first term of
another shape, `is_raci_actor`, `has_consultation`, `set_record`, a permission
name read from the row, and a comparison over a column of another type. The
rules of `entities` and `modules` are such rules: their leading `admin` term is
checked once per statement, and the rest runs through the interpreter for every
row.

**What makes this urgent is the first `select_rule` of another shape on an
entity that grows.**
From that point the degradation is silent, unbounded and has no workaround: it
is linear in row count, it never raises, and an index on the rule column is
ignored. Treat that as the trigger to pick this up - not a slow-query report,
which arrives long after.

When it is picked up, it is done when both hold:

- a 100k-row scan under a named operator runs in about **20 ms or better**, with
  the rule column used as an index condition; and
- `delete_dd_field` on a column named in a policy leaves the policies intact,
  pinned by a test capable of failing (constraint 3 under "When you add one" is
  why this is part of the definition of done and not a detail).

---

## What the cost actually looks like

Two generated functions carry every rule. Each exists only for an entity that
has rules of its kind: the first for an entity with a `select_rule`, the second
for one with computed fields or validation rules.

| Function | Built by | Rules it carries |
|---|---|---|
| `select_rule_<table>(row, ctx)` | `build_select_rule_policy` (`0210_computed_validation.sql`) | the entity's `select_rule`, called from all three RLS policies |
| `common.record_rules_<table>(mode, old, data)` | `build_record_logic_trigger` (`0210_computed_validation.sql`) | the entity's computed-column expressions and validation rules, called from the row trigger function `compute_validate_<table>()`, or from the write routine of an is_a or has_a entity, which has no such trigger |

Because the name carries the table, **per-function statistics give you a
per-entity ranking for free**. That is the whole basis of the method below.

Measured 2026-09-05 on `postgres18-cli`, on a schema where the request context
had already been hoisted to one resolution per statement: a 100k-row
table, `user_id` spread over 50 users so the caller owns 2,000 rows (2%), rule
`{"==": [{"var":"user_id"}, {"var":"$user_id"}]}`. The helper was a
byte-for-byte copy of what `build_select_rule_policy` generated at the time for
the shipped `user_bookmarks` rule; one rolled-back transaction, second of two
runs, `EXPLAIN (ANALYZE, TIMING OFF)`.

| Query | Interpreted | Native | Native + index |
|---|---|---|---|
| Full scan | **4,693 ms** | 7.9 ms | 1.1 ms |
| `count(*)` | 4,546 ms | 8.8 ms | 0.8 ms |
| `LIMIT 20`, page 1 | 33 ms | 0.2 ms | — |
| `OFFSET 1980 LIMIT 20` | **3,182 ms** | 6.8 ms | — |
| `ORDER BY title LIMIT 20` | **3,344 ms** | 8.2 ms | — |
| Floor, `USING (true)` | 4.6 ms | — | — |

End-to-end that was about **45 µs per row**, against 17.21 µs for the rule
evaluation alone — the difference is the SECURITY DEFINER PL/pgSQL frame and the
`to_jsonb(p_row)` around it. Three optimizations already in the measured schema
(a cheaper warm permission check, an interpreter that reads a JSON key without
querying the database, and the hoisted request context) touch neither, which is
why the baseline was ~4.7 s.

**Pagination does not save you.** Page 1 was genuinely cheap, but any *sorted*
page, and any page past the first, cost ~3.2 s: a sort must see every visible
row before it can return twenty. The exposure is the ordinary UI grid, not a
rare admin query.

An index on the rule column changes nothing while the rule is interpreted —
measured at 4,204 ms with the index present and ignored
(`Seq Scan ... Filter: select_rule_<t>(...)`). Indexing, partitioning and
`ANALYZE` are all inert against an opaque predicate. There is no cheaper
mitigation than a named operator.

---

## Signal 1 — which rules are actually hot

Per-function timing is **off by default** (`track_functions = none`). Turn it on
for a measurement window; it is not free, so turn it off again afterwards.

```sql
-- Cluster-wide, so every session contributes. Needs a reload, not a restart.
ALTER SYSTEM SET track_functions = 'pl';
SELECT pg_reload_conf();

-- Optional: start from zero so the window is well defined.
SELECT pg_stat_reset();
```

Leave it running under representative load — a working day is usually enough.
Then:

```sql
SELECT p.proname                                              AS fn,
       s.calls,
       round(s.total_time::numeric, 1)                        AS total_ms,
       round((s.total_time / NULLIF(s.calls, 0))::numeric, 4) AS ms_per_call
FROM   pg_stat_user_functions s
JOIN   pg_proc p ON p.oid = s.funcid
WHERE  p.proname LIKE 'select\_rule\_%'
   OR  p.proname LIKE 'compute\_validate\_%'
   OR  p.proname LIKE 'record\_rules\_%'
ORDER  BY s.total_time DESC;
```

Read `total_ms` first, not `ms_per_call`: a cheap rule called constantly costs
more than an expensive one called twice. `select_rule_<t>` exists in a one-argument
and a two-argument form — the two-argument one does the work; the one-argument
wrapper only resolves the request context for `get_record_by_id`. Likewise
`compute_validate_<t>` is the trigger function around `record_rules_<t>`, so
its time includes the rules'; an is_a or has_a entity shows `record_rules_<t>`
only.

Turn tracking off when the window closes:

```sql
ALTER SYSTEM RESET track_functions;
SELECT pg_reload_conf();
```

**Caveats.** Statistics are cluster-wide and cumulative since the last reset, so
a window without a reset mixes in whatever came before. They do not survive
`pg_stat_reset()` or a crash. And a rule that is slow but only ever runs on a
small table will still rank low — which is correct, and is why signal 3 exists.

---

## Signal 2 — which shapes people actually write

Independent of speed: what does the rule vocabulary look like across the whole
installation? A shape written once is not worth an operator however slow it is.

```sql
WITH RECURSIVE nodes(n) AS (
    SELECT select_rule
    FROM   entities
    WHERE  select_rule IS NOT NULL AND select_rule <> '{}'::jsonb
  UNION ALL
    SELECT x.v
    FROM   nodes, LATERAL (
        SELECT value AS v FROM jsonb_each(n)            WHERE jsonb_typeof(n) = 'object'
        UNION ALL
        SELECT value      FROM jsonb_array_elements(n)  WHERE jsonb_typeof(n) = 'array'
    ) x
)
SELECT k AS operator, count(*) AS uses
FROM   nodes, LATERAL jsonb_object_keys(n) k
WHERE  jsonb_typeof(n) = 'object'
GROUP  BY 1
ORDER  BY 2 DESC, 1;
```

To see whole rules rather than operator frequencies — usually more informative,
because it is the *shape* that becomes an operator, not the operator that appears
in it:

```sql
SELECT select_rule::text AS rule, count(*) AS entities,
       string_agg(table_name, ', ' ORDER BY table_name) AS used_by
FROM   entities
WHERE  select_rule IS NOT NULL AND select_rule <> '{}'::jsonb
GROUP  BY 1
ORDER  BY 2 DESC;
```

`computed_fields` and `validation_rules` hold **arrays of wrapper objects**, not
bare rules — each element carries the rule under a `jsonlogic` key alongside
`name`, or `code` and `message`. Seed the recursion from that key, or the census
counts the wrapper keys as operators:

```sql
-- replaces the first branch of the CTE above
    SELECT elem -> 'jsonlogic'
    FROM   entities, LATERAL jsonb_array_elements(
               COALESCE(validation_rules, '[]'::jsonb)) elem
    WHERE  elem -> 'jsonlogic' IS NOT NULL
```

---

## Signal 3 — does the table have the row count to matter

A rule is only a problem on a table large enough for per-row cost to show.

```sql
SELECT e.table_name,
       e.select_rule::text AS rule,
       c.reltuples::bigint AS approx_rows
FROM   entities e
JOIN   pg_class c ON c.relname = e.table_name
WHERE  e.select_rule IS NOT NULL AND e.select_rule <> '{}'::jsonb
ORDER  BY c.reltuples DESC;
```

`reltuples` is an estimate maintained by `ANALYZE`; `-1` means never analyzed.

---

## Deciding

A shape earns a named operator when it is **hot** (signal 1), **repeated**
(signal 2) and **on a table with rows** (signal 3). Any one of the three alone is
not enough:

- hot but written once → fix that one entity, or accept it
- repeated but always tiny → no benefit to buy
- large table but the rule is rarely evaluated → not on a hot path

Beyond the three signals, prefer a shape that:

1. **Reduces to a plain column comparison.** That is what becomes an index
   condition. A shape whose native form contains a sub-select — anything of the
   form `has_permission(...) OR <column test>` — is fast but *not* indexable,
   because every arm of an `OR` has to be index-matchable for the planner to use
   a bitmap. Measured 2026-09-05: variant with an `OR has_permission` arm stayed
   a sequential scan with the index present.
2. **Names something a person would recognize** — "is the owner", "not expired",
   "in my department". If you cannot name it in three words it is probably two
   operators, or none.
3. **Can be defined without inheriting the generic operators' coercion rules.**
   This is the main reason to prefer a named operator over recognizing a generic
   expression: `{">=": [{"var":"valid_to"}, {"var":"$today"}]}` compares two
   strings as text in code-point order, and any other pair as numbers: a string
   side through `jl_try_number`, which reads an ISO 8601 date or date-time as
   its epoch seconds, and any other side through `jl_to_number`, which reads
   null, an array and an object as 0. A named `not_expired` operator resolves
   the column against `pg_attribute` and compares dates as dates. The generic
   path follows the reference where two strings compare as text and where a
   string that carries no number makes the comparison false rather than
   raising, pinned by the corpus sections on string comparison and on ordering
   such a string in `0100_test_jsonlogic.json`. It departs from the reference
   for a date string compared with anything but a string: the reference reads
   no number in it, and Semantius reads its epoch seconds. It also departs for
   two strings with a character above U+FFFF, which the reference orders by
   UTF-16 code unit and Semantius by code point (`0050_jsonlogic.sql`, the
   ordering operators). Either way it cannot know that a column is a date,
   which is the point.

## Confirming the win before committing

Two checks, on a copy, before writing the operator:

```sql
-- 1. Is it actually the rule, and not the query?
EXPLAIN (ANALYZE, TIMING OFF, COSTS OFF) SELECT * FROM <table>;
--    Look for: Seq Scan ... Filter: select_rule_<table>(...)
--              Rows Removed by Filter: <large>

-- 2. Would the native form be indexable? Try it in SQL.
CREATE INDEX ON <table> (<rule column>);
ANALYZE <table>;
--    then EXPLAIN a query with the native predicate written out and look for
--    "Index Cond". If it is a Seq Scan, the shape is fast but not indexable —
--    still worth doing, but say so when you write it down.
```

Run both inside a transaction you roll back. The request role cannot create
indexes, so this is a DBA-side exercise; `pgdocker/pg-ext-lifecycle.sh` is where
an assertion of this kind belongs if you want it pinned.

## When you add one

A named operator is not just an interpreter branch. Four constraints below are
not obvious and were each established the hard way; the rest is bookkeeping.

### The mechanical parts

- a branch in `evaluate_json_logic` (`0050_jsonlogic.sql`)
- the operator in `jl_operators()` and its argument count in
  `jl_operator_arity()` (`0050_jsonlogic.sql`); `0110_test_jsonlogic_ext.sql`
  fails when the dispatch and the two lists disagree
- its checks in `jl_rule_problem`, with cases in
  `apps/test/tests/0115_test_jsonlogic_check.json`, which the checker of the
  Semantius app (sem-schema's `jsonlogic/validate.ts`) runs as well
- the operator in sem-schema's operator table (`operators.ts`), whose sync test
  searches `evaluate_json_logic` for its comparison, and in the browser
  evaluator, which runs the same rules
- native emission in `build_select_rule_policy` (`0210_computed_validation.sql`)
- corpus cases in `apps/test/tests/0100_test_jsonlogic.json`, regenerated with
  `deno task testgen_jsonlogic`
- a test that the interpreted and native forms agree, including on NULL

`jsonlogic_to_sql_condition` (`0055_jsonlogic_to_sql.sql`) refuses an operator
it does not know, so a new one stays out of rollup filters and filter fields
until it is added there with the proof §4 demands.

### 1. The operator must consume the request context itself

Do **not** try to gate authentication with a separate
`(SELECT common.jl_request_context()) IS NOT NULL AND ...` conjunct. An InitPlan is
evaluated lazily, so once the predicate becomes an index condition the gate is
left as a filter over the index output and never runs first. Requiring the
operator itself to reference `$user_id` / `$today` / `$now` or `has_permission`
makes the gate intrinsic instead.

**The honest claim is parity with today, not an absolute guarantee.** The gate
fires on the first tuple the scan filters, or before the first tuple when the
predicate is an index condition (runtime index keys are evaluated in
`ExecReScanIndexScan`, even on an empty table). On any plan that yields zero
tuples neither fires — which is exactly today's behavior, where
`select_rule_<t>()` is never called either. Consequence to accept: the same query
on the same data can answer 42501 or zero rows depending on the plan chosen,
**so a gate test must insert a row first** or it proves nothing.

This permanently excludes context-free operators. That is a deliberate
consequence, not a gap to close later.

The four term shapes of §6 are the one exception. Their `$role_ids` term and
their comparison with a text read no context, and they are gated by exactly
such a separate conjunct, `(SELECT common.jl_request_context()) IS NOT NULL`,
in front of the terms. The gate holds there because the same `or` always
carries a term no index can answer: the per-row predicate, or, for a rule made
of those terms alone, its row move check. The policy therefore never becomes an
index condition, it stays a filter evaluated left to right, and the gate runs
on the first row a scan reaches. A named operator meant to be an index
condition cannot rely on that.

### 2. Resolve the column against the catalog, not against `format`

Check `pg_attribute.atttypid` against an explicit allowlist. Do **not** derive
the type from the field's `format`: `format_to_data_type` (`0160_dd_functions.sql`)
falls through to `TEXT` for anything it does not recognize, and a native
`text = int` has no operator — so `CREATE POLICY` would fail *inside* a `fields`
trigger, at DDL time, where it is worst. A `boolean` column diverges for a
different reason (`jl_loose_eq` in `0050_jsonlogic.sql` coerces it through
`jl_to_number`).

The same check is what stops migration `0410_user_bookmarks.jsonc` failing:
`ensure_entities` inserts the entity row carrying the rule before its fields,
`user_id` among them, so at policy-build time the column does not exist yet. The emission must
degrade to the interpreted form rather than raise.

### 3. The `fields` lifecycle hook — three arms, all AFTER

Naming a column inside an RLS policy creates a column-level dependency the
interpreted helper never had, and the data-dictionary field lifecycle was
written assuming no such dependency exists. Model the trigger on
`dd_function_columns_sync_field` / `zzz_function_columns_field_*` (`0180_managed_enable.sql`) — the
same shape, not a novel construct — with the `entities.select_rule <> '{}'` gate
*inside* the function, because a trigger `WHEN` clause cannot query `entities`.

- **AFTER INSERT.** Fields arrive after the entity row, so an operator that could
  not resolve its column at entity-insert must be retried once the column exists.
  Must sort after `add_field_trigger` (`0160_dd_functions.sql`), which runs the
  `ALTER TABLE ... ADD COLUMN`; a `zzz_` prefix guarantees that.
- **AFTER DELETE — mandatory.** `delete_dd_field` runs `DROP COLUMN ... CASCADE`
  from a BEFORE DELETE trigger (`0160_dd_functions.sql`). Against a native policy that
  CASCADE drops all three policies, leaving RLS enabled with none — every read
  returns zero rows and nothing raises. This is the failure that must not ship.
- **AFTER UPDATE, with `field_name` in the `WHEN` clause.** Keep the clause tight
  or `rename_dd_reference_tables` (`0170_dd_rename.sql`) rebuilds a policy for every
  referencing entity on every table rename.

Renaming a column that a rule reads needs no arm: a field that the entity's
`select_rule` names cannot be renamed (90275), so the rule is changed first and
that save rebuilds the policy. The check finds a column through `var`,
`missing`, `missing_some` and `value_changed` only (`jl_row_keys` in
`0050_jsonlogic.sql`). A named operator that takes a column name as a plain
argument has to be added to it, with a test that the rename is refused.

Budget about ten extra DDL events per field on rule-bearing entities, and weigh
them against what a field insert costs without them. Adding a plain scalar field
skips the label-function rebuild when it cannot change a generated body: it is
not the entity's label column or `label_parent`, it is not named
`<fk>_label` after a reference field, and the entity has fewer than two
`parent` fields (`dd_function_columns_sync_field`, `0180_managed_enable.sql`). The two
flag updates on `entities` write only when the flag actually changes. Recorded
on 2026-09-06, such a field insert cost about 1.9 ms and two DDL events - the
`ALTER TABLE ... ADD COLUMN` and the schema reload. Ten more would be a
five-fold increase against that base, not a marginal addition. Measure before
assuming the budget is affordable.

### 4. Do not write a general compiler, and do not recognize shapes either

**Shape recognition was the second rejected route**: a registry of recognizers,
each matching one literal rule shape by jsonb template equality, emitting native
SQL on a match and falling back to the interpreter otherwise. Four reasons it
lost to named operators, recorded 2026-09-05:

- **Almost the whole cost was proving equivalence**, and that burden exists only
  because a generic expression inherits the generic operators' coercion rules.
  Template matching, near-miss controls, a three-way differential and an md5
  drift tripwire over `jl_loose_eq` / `jl_to_number` were all in service of
  proving that two independently written predicates agree on cases nobody chose.
- **Its own deferred shape was the evidence.** Temporal validity
  (`{">=":[{"var":"col"},{"var":"$today"}]}`) was identified as the obvious
  second shape and then deferred, entirely because `>=` inherits the generic
  operators' coercion rules. A named `not_expired` operator has none of that.
  The shape was hard only because of the approach.
- **Performance becomes visible rather than accidental.** Under recognition,
  whether an entity is fast depends on whether its rule happens to match a
  template the author cannot see; rewording it silently costs 500x.
- **The backwards-compatibility argument is thin here.** Two rules ship
  (`user_bookmarks`, `modules`), both on tables that stay small.

§6 is the exception: four exact term shapes, recognized in the leading run of
a `select_rule` only, whose equivalence with the interpreter is short enough
to state in full there.

A general JsonLogic-to-SQL translator was designed and rejected twice. It is a
second implementation of a 51-operator language, so the two drift silently, and
review passes kept finding semantic divergences between the
interpreter and the obvious SQL mapping. Named operators exist precisely so that
neither side has to reverse-engineer the other: an operator is defined once and
both implementations derive from that definition, instead of two independently
written predicates having to be proven equal on cases nobody chose.

### 5. The first exception: the compiled condition subset

Two consumers run a JsonLogic condition as SQL, and both **compile** it with
`jsonlogic_to_sql_condition` (`0055_jsonlogic_to_sql.sql`) instead of
interpreting it:

- a rollup field (`docs/rollup-fields.md`, `0440_rollup.sql`), whose optional
  filter narrows the child records of a generated SQL aggregate that runs as
  the data dictionary owner on every child write;
- a filter field (`docs/filter-fields.md`, `0180_managed_enable.sql`), whose
  rule is the body of a generated SQL function over the entity's row, inlined
  into the query that filters by it.

These are different consumers from the rules above and are held to a different
standard, which is what makes them acceptable next to §4:

- **It is a closed subset, not a translator.** `and`, `or`, `!`, `!!`, `==`,
  `===`, `!=`, `!==`, `<`, `<=`, `>`, `>=` (`<` and `<=` also with three
  operands), `in` with a list of literals, `var` naming a plain column of the
  child record, and the date operators as values. `===` and `!==` between a
  column and a literal of another JSON type are refused, because the answer is
  the same for every row. So are a number against text, which the interpreter
  reads as a number, and a string in an `in` list against a number, which the
  interpreter never finds there. Every other operator, every path and every
  default is refused naming what was refused (90265 for a rollup, 90925
  for a filter field). Nothing is
  approximated. A rollup refuses every request variable: its value is stored,
  and a stored total cannot depend on the day a child was written. A filter
  field admits `$now` and `$today`, which compile to `CURRENT_TIMESTAMP` and
  the UTC date, the values `jl_request_context` gives a rule. It also admits
  `$user_id` and `$role_ids` in three forms over an integer column (`==` and
  `!=` `$user_id`, `in` `$role_ids`), which compile to `rbac.caller_id()` and
  `rbac.caller_role_ids()`: SQL functions PostgreSQL inlines, which read the
  request context the permission readers cache and never raise. A filter
  field's value is computed for each read and stored nowhere, so it may depend
  on who reads it, as it depends on when through `$now`.
- **Its semantics are SQL's, stated as such.** `==` and `!=` compile to
  `IS [NOT] DISTINCT FROM`, so `null` compares as JsonLogic expects; an ordering
  comparison against a NULL column excludes the row where
  `evaluate_json_logic` would have read NULL as 0; a string meets a number only
  through an explicit cast to the column's type. Two points follow the
  interpreter instead: text is ordered by code point (`COLLATE "C"`), whatever
  the collation of the column, and a literal compared with a `number` column
  is cast to plain `numeric`, so it is compared as written and not rounded to
  the column's decimals. A date compared with a date-time is read as midnight
  UTC, as `jl_date_utc` reads a date, whatever the session's TimeZone: neither a
  rollup's trigger nor an inlined filter function can set the zone it runs in.
  The same rule text can therefore mean something slightly different in a
  validation rule and in a compiled condition, and the documentation of rollups
  and filter fields says so instead of promising parity. A filter field's rule
  is made two-valued with `IS TRUE` where a condition can be NULL, never with a
  `COALESCE`: PostgreSQL counts a `COALESCE` as possibly leaky, and under
  row-level security never makes a condition that contains one an index
  condition.
- **The §2 and §3 rules hold.** A `var` is resolved against `pg_attribute` of
  the relation, never against `format`; the column type must be in an
  explicit allow-list; and the fields lifecycle rebuilds or drops the generated
  objects from AFTER triggers on `fields` and `entities`.
- **Nothing admin-written reaches the SQL text unquoted.** Identifiers through
  `%I` after the catalog lookup, literals through `%L` with a cast to a type
  name taken from `format_type` (plain `numeric` for a `number` column). A
  rollup's compiled text is probed with `EXPLAIN` when the definition is saved
  and its generated body is wrapped in a dollar tag derived from the body
  itself; so is a filter function's body, which PostgreSQL parses when it is
  created, and in which every function, and every type that is not an SQL
  keyword, is named with its schema.

The subset must not grow into coercion-dependent operators (arithmetic, `cat`,
`substr`, `if`, the other custom operators) without the equivalence proof §4
demands for a native emission. A rollup or a filter that needs more belongs to a
named operator defined for both implementations, or to a computed field.

The date operators are in the subset because they need no open-ended proof.
Over a column they compile to calls of the same `jl_date_*` functions the
interpreter runs, so there is no native emission to compare, and
`0555_test_rollup.sql` still runs each of them both ways over the same rows.
Over arguments that are the same for every record (literals, `$now`, `$today`),
`date_add`, `date_trunc` and `to_date` compile to native SQL, because a call per
record of a value that cannot change across the statement costs about 12 µs per
record for nothing. That native SQL is the arithmetic of those three functions
themselves: a UTC timestamp to the second, plus `make_interval` or an ISO 8601
duration, or `date_trunc`, or the date. `0556_test_filter_fields.sql` pins the
equivalence over every unit, month ends, a leap day, durations, offsets, `$now`
and `$today`, nested, in a session zone other than UTC. `date_part`,
`date_diff` and `date_format` keep the call. Their arguments are limited to columns of a date,
date-time, integer or duration type, literals and other date operators, and the
operator is run once with sample values when the definition is saved, so a
filter that could never work is refused there (90265, or 90925 for a filter
field). A column can still hold
a value no sample stands for: a date of `infinity`, a year beyond 9999, an
amount beyond the integer range. The write of such a child is refused with
90272, which names the rollup, and the read of such a record through a filter
with 90926, which names the filter.

### 6. The second exception: leading terms of four exact shapes

`build_select_rule_policy` (`0210_computed_validation.sql`) does recognize
shapes: four of them, and only in the leading run of a `select_rule`'s
top-level `or`. A rule that is a single term counts as an `or` of that term.
Each term of the run goes into the policy as SQL, ORed in front of the per-row
predicate, behind the gate `(SELECT common.jl_request_context()) IS NOT NULL`,
which keeps 42501 for a session without valid claims:

| Term | Policy SQL |
|---|---|
| `{"has_permission": "<name>"}` | `(SELECT rbac.has_permission('<name>'))` |
| `{"==": [{"var": c}, {"var": "$user_id"}]}`, either order | `c = ((SELECT common.jl_request_context()) ->> '$user_id')::bigint` |
| `{"in": [{"var": c}, {"var": "$role_ids"}]}` | `c = ANY ((SELECT rbac.user_role_ids())::bigint[])` |
| `{"==" or "!=": [{"var": c}, "<string>"]}` | `c IS [NOT] DISTINCT FROM '<string>'` |

A reader whom one of them admits pays no per-row evaluation of the rule. Every
read of the caller is a sub-select, an InitPlan run once per statement, so the
planner never runs it while it plans (the volatility contract).

**Exact shapes only.** `has_permission` takes a literal name, because a name
read from the row differs per row. The other three take exactly two operands
(the interpreter evaluates every operand, so a third that raises would hide
the row), a `var` that is a single key holding a plain column name, without a
path or a default, and a column of the policy's relation whose catalog type is
`smallint`, `integer` or `bigint` for the two terms that read the caller and
`text` for the comparison with a string. With another type, such as `varchar`,
`bpchar` or an enum, the SQL comparison can disagree with the interpreter, or
`CREATE POLICY` can fail. The terms that read the caller are recognized by
`jsonlogic_to_sql_condition_caller_check` (`0055_jsonlogic_to_sql.sql`), the
check the filter compiler of §5 makes as well, so the two never disagree about
which comparison is one of them. The first term of any other shape ends the
run, and so does a column that does not exist yet.

**Why the answer is the interpreter's.**

- `has_permission` calls `rbac.has_permission`, which the interpreter's
  `has_permission` calls too.
- `==` is `jl_loose_eq` (`0050_jsonlogic.sql`), which compares two values of
  the same JSON type as they are. An integer column and `$user_id` are two
  numbers there, compared by value, as SQL's `=` compares two integers; a text
  column and a string are two strings, compared by their characters, as SQL
  compares two texts. A NULL column is false on both sides: `jl_loose_eq` of
  null and a number or a string is false, SQL's `=` is NULL, which a policy
  reads as false, and `IS NOT DISTINCT FROM` is false. `!=` is the negation
  on both sides, so it is true for a NULL column under both. `$user_id` itself
  is never null: `jl_request_context` raises rather than answer without a
  user.
- `in` with a list looks for the value among its elements by jsonb equality,
  which for numbers is equality by value: what `= ANY` answers over the same
  `rbac.user_role_ids()` that `$role_ids` is made of. A NULL column is found
  in neither.
- `or` stops at its first truthy term, left to right, so whenever a term of
  the run holds the rule holds, and when none holds the per-row predicate
  evaluates the whole rule, the run included. Only a leading run qualifies: a
  term after one that raises is not reached when that one raises, which hides
  the row, and checking it up front would let the row through. None of the
  four shapes raises.

On an attachable entity the view permission is ANDed in front as well.
