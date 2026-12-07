# Semantius Postgres Extension

pg_semantius brings the configurable data model of platforms like Salesforce or
ServiceNow into your own PostgreSQL: custom objects, fields, permissions and
validation rules, defined at runtime and enforced by Postgres itself.
It is the core of [Semantius](https://www.semantius.com), a database-first
backend: permissions and business logic run inside PostgreSQL, through Row Level
Security (RLS) and custom RBAC, so an agent, a script, a SQL client and the web
app all pass through the same checks.

- **A model, not just tables:** entities and fields carry labels, descriptions
  and relationships; saving one creates or changes the real table at once.
- **Business rules in JsonLogic:** validation, computed fields, row visibility
  and named filters, written as JSON and enforced by the database.
- **Permissions inside PostgreSQL:** roles and permissions become row-level
  security on every table, with per-row rules such as owner or assignee.
- **Audit trail:** who created and last changed each record, an optional full
  change history, and a log of schema changes.
- **Tasks, comments and files on any record:** built in, and attachable to the
  entities you choose.
- **Users from the API's JWT:** behind PostgREST or the Neon Data API, which
  verify the token, the caller gets a user record on the first call and can be
  disabled at once.
- **Three ways to run it:** written in pure SQL and PL/pgSQL, it runs as a
  Postgres extension, as a schema the CLI deploys to Neon and other managed
  hosts, or as the
  [complete self-hosted stack](https://github.com/semantius/semantius-self-hosted)
  with its [model-driven web app](https://github.com/semantius/semantius-app).

[![The Entities catalog in the Semantius web app](docs/app-grid.png)](https://github.com/semantius/semantius-app)

## What it is

At its center is the
[data catalog](https://www.semantius.com/docs/data-catalog): modules, entities
and fields, permissions and roles, and business rules, kept as rows in ordinary
tables. Saving an entity creates its table, columns and row-level security
policies in the same transaction, and PostgREST then serves it as a REST
endpoint. On top of the catalog come JsonLogic rules (computed fields,
validation, row visibility), rollup fields, RACI, audit logs of records and
schema changes, API keys and a message queue.

This repository ships the core two ways, both documented under
[pg_semantius](https://www.semantius.com/docs/pg-semantius):

- the **`pg_semantius` extension**, for a self-hosted PostgreSQL 18 server
  ([extension/README.md](extension/README.md)), also published as the
  `ghcr.io/semantius/postgres` image with the extension installed;
- the **`pg_semantius` CLI**, which deploys the same schema over an ordinary
  connection, for Neon, Supabase and other hosts that do not allow custom
  extensions ([CLI.md](CLI.md)).

Semantius Cloud and the
[self-hosting stack](https://www.semantius.com/docs/self-hosted) are built on
this core.

## Features

At the center is the semantic model: the entities and fields of your domain,
what they mean, how they relate, who may see them and which rules apply. It is
kept as rows inside PostgreSQL, and the database enforces it for every client.

- **A model, not just tables:** entities and fields carry labels, descriptions
  and relationships; saving one creates or changes the real table at once.
- **Business rules in JsonLogic:** validation, computed fields, row visibility
  and named filters, written as JSON and enforced by the database.
- **Permissions inside PostgreSQL:** roles and permissions become row-level
  security on every table, with per-row rules such as owner or assignee.
- **Users from the API's JWT:** behind PostgREST or the Neon Data API, which
  verify the token, the caller gets a user record on the first call and can be
  disabled at once.
- **Audit trail:** who created and last changed each record, an optional full
  change history, and a log of schema changes.
- **Tasks, comments and files on any record:** built in, and attachable to the
  entities you choose.

## Repository structure

This is a **pnpm monorepo**. The two main packages are:

```
packages/
├── core/  @semantius/core — shared migration logic (Deno + Node.js)
└── cli/   @semantius/cli  — Deno CLI for local development
```

Each Deno package (`core`, `cli`) has its own `deno.json` — this is the standard
Deno workspace pattern and is equivalent to how each npm package in a pnpm
workspace has its own `package.json`.

**Samples live in [`bearer-auth-experimental/examples/`](bearer-auth-experimental/examples/),
not in `examples/`.** All of them were built around PostgreSQL 18 OAuth bearer
authentication, which is **not ready for production** for our use cases — it runs
on self-hosted PostgreSQL 18 only and no session pooler supports it
([docs/bearer-mode-status.md](docs/bearer-mode-status.md)). The two samples with a
database tier also run in `DB_AUTH_MODE=session`, which needs none of that
machinery and is built for Neon and Supabase; that path rests entirely on app-tier
discipline, and the folder's README says what that costs before you copy it.

---

## Prerequisites

To run the CLI from this checkout:

- [Deno](https://deno.land/) 2.9.3+ — the floor is set by `deno task build-cli`,
  which cross-compiles the released binaries and needs a `deno compile` target
  that arrived in 2.9.3
- [pnpm](https://pnpm.io/) 10.26+ (for the Node.js packages)
- PostgreSQL database

To run the released `pg_semantius` binary, none of the above — only the
database. See [CLI.md](CLI.md).

**For Copilot coding agents** — the following domains must be on the custom
allow list:

- `deno.land` — Deno standard library
- `jsr.io` — JSR package registry
- `neon.tech` — Neon database

---

## Quick start

```bash
# Clone and enter the repo
git clone https://github.com/semantius/semantius.git
cd semantius

# Copy env template and add your database URL
cp .env.example .env.local
# Edit .env.local and set DATABASE_URL

# Test the database connection
deno task connect

# Deploy core + Northwind sample module + test identities, then run tests
deno task retest --confirm
```

---

## The CLI

Installing the `pg_semantius` binary or building it from source, running what
you built, every command and flag, the `.env` profiles, and what `dropall` /
`reset` / `retest` destroy: **[CLI.md](CLI.md)**.

The one-liners, for reference:

```bash
curl -fsSL https://raw.githubusercontent.com/semantius/semantius/main/install.sh | bash
```

```powershell
irm https://raw.githubusercontent.com/semantius/semantius/main/install.ps1 | iex
```

---

## PostgreSQL extension (alternative distribution)

For self-hosted PostgreSQL 18 (superuser) you can install Semantius core as a
**PostgreSQL extension** instead of deploying it with `deno task migrate`. It's an
**additional** channel — managed providers (Neon/Supabase) don't allow custom
extensions, so it's self-hosted only, and it replaces nothing.

User documentation: [pg_semantius](https://www.semantius.com/docs/pg-semantius)
on semantius.com. The README shipped with the extension is
[extension/README.md](extension/README.md).

### Install (end users)

```bash
pgxn install pg_semantius      # from PGXN
# ...or download pg_semantius-<ver>.zip from a GitHub Release, unzip, then:
make install
```

Then, in the target database, two statements — and **no `CASCADE`**:

```sql
CREATE EXTENSION pg_semantius;   -- roles, the `semantius` schema, its functions
CALL semantius.migrate();        -- pgcrypto, schemas, data dictionary, seed rows
```

`CREATE EXTENSION` is deliberately thin: it creates only the four cluster roles
(`authenticated`, `semantius_user`, `semantius_authenticator`,
`semantius_owner`), the `semantius` schema and its functions. `migrate()` then
installs the core schema as **ordinary objects**, not extension members, which
is what makes a plain `pg_dump`, a single-pass `pg_restore` and a harmless
`DROP EXTENSION` work. `CASCADE` is omitted on purpose: it would install
pgcrypto into the caller's default creation schema, while `migrate()` puts it
in the schema `extensions`, which PostgREST does not expose.

The [pgdocker](pgdocker/) stack can also build a ready-to-run image with the
extension baked in — see `pg-ext-create` in
[pgdocker/README.md](pgdocker/README.md#two-ways-to-load-semantius-core), and
`pg-ext-lifecycle.sh` for the install/backup/restore/drop proof.

### Build & release (maintainers)

```bash
./release.sh v0.5.0              # check, show the plan, then ask
./release.sh v0.5.0 --dry-run    # check and show the plan, then stop
```

The argument is the tag. A bare `0.5.0` works too and means the same thing: the
tag is `v0.5.0`, while the extension itself is versioned `0.5.0` in
`default_version`, `META.json` and `pg_semantius--0.5.0.sql`.

One script builds a version: it checks the migrations against the released
tags, regenerates `extension/` in release mode, runs the full suite on both
install paths plus the lifecycle proof, tests the update of a database the
previous release built, builds the DB image locally, commits the build, proves
the generator is deterministic, then tags and pushes. Pushing the tag starts the
release workflow, which rebuilds from a clean checkout and publishes the GitHub
Release and the GHCR image — locally to prove it is green, in CI to prove it is
reproducible.

**One version for the whole repo.** Every artifact shares a single version, so
releases are tagged `v<version>` (e.g. `v0.5.0`), not per-artifact. The tag is
what CI builds *from*; `extension/versions.json` is what may be built — the
highest version there is mutable and can be re-released, and is frozen once a
higher one exists. A final release's run-once files are frozen as soon as it is
tagged: a re-release of it may change only repeatable files and add files after
its last one.

Versioning follows the [pgTAP](https://github.com/theory/pgtap/tree/main/sql)
model: **one current full install plus an accumulated chain of upgrade scripts.**
Both embed the whole migration bundle and are derived automatically. An upgrade
script is the same installer, replacing `migrate()` and recreating the
read-only functions; `migrate()` decides per file from `_versions` what is due,
so one code path serves install, upgrade and re-run. Before the first file it
refuses a database a newer build migrated, and one this build cannot update
(see [RELEASE.md](RELEASE.md#how-a-change-reaches-an-existing-database)).

PGXN is the exception: a release there is permanent, so it is never automated.
`./scripts/pgxn-release.sh <version>` uploads the archive the GitHub
Release already published, after verifying it.

**[RELEASE.md](RELEASE.md) is the maintainer guide** — the mutability rule, how
a change reaches an existing database, and what a release produces.

---

## Apps (`apps/`)

Migrations and tests are organized into **apps**:

```
apps/
├── _core/     # Core schema: RBAC, RLS, data dictionary
├── test/      # pgTAP framework, authenticate_as() helper, test identities (users, API keys)
└── nwind/     # Northwind sample module: the only persisted sample data, with its own pgTAP tests
```

Each app folder follows this structure:

```
apps/<appName>/
├── migrations/   # .sql and .jsonc files executed in sorted order (0010_*, 0020_* …)
└── tests/        # pgTAP SQL test files
```

The `_core` app is always migrated first regardless of which apps you specify.
Migrate `nwind` before `test` (`--apps _core,nwind,test`): the test seed assigns
user2 to the `Northwind Sales` role, which the nwind module defines.

`deno task test` runs `apps/test/tests` first and then every other app's
`tests/` folder (e.g. `apps/nwind/tests`), each sorted by filename.
