# The Semantius CLI (`pg_semantius`)

Deploys the schema, runs the pgTAP suite, and generates the PostgreSQL
extension. It ships two ways, and they are the same program:

- `deno task <command>` from a checkout of this repository
- `pg_semantius <command>`, a single self-contained executable

Every example below works either way.

- Overview and quick start: [README.md](README.md)
- Cutting a release: [RELEASE.md](RELEASE.md)
- Local PostgreSQL to point it at: [pgdocker/README.md](pgdocker/README.md)

---

## Install the binary

The executable is attached to every
[release](https://github.com/semantius/semantius/releases).

```bash
curl -fsSL https://raw.githubusercontent.com/semantius/semantius/main/install.sh | bash
```

```powershell
irm https://raw.githubusercontent.com/semantius/semantius/main/install.ps1 | iex
```

| Asset | Platform |
|---|---|
| `pg_semantius-cli-linux-x64` | Linux, x86-64 |
| `pg_semantius-cli-linux-arm64` | Linux, ARM64 |
| `pg_semantius-cli-darwin-arm64` | macOS, Apple Silicon |
| `pg_semantius-cli-windows-x64.exe` | Windows, x64 |
| `pg_semantius-cli-windows-arm64.exe` | Windows, ARM64 |
| `checksums.txt` | SHA-256 of all five |

The `-cli-` in the name separates these from the extension's assets on the
same release page — `pg_semantius--<version>.sql`, `pg_semantius.control` and
the PGXN archive `pg_semantius-<version>.zip`, whose names PostgreSQL and PGXN
fix and which therefore cannot move. The installed command is `pg_semantius`
either way. Releases up to v0.5.0-beta1 published the binaries without the
infix; both installers fall back to those names.

There is no macOS x64 build; on an Intel Mac, run the CLI from a checkout.

The binary carries the `_core`, `nwind` and `test` SQL of the release it came
from, so `pg_semantius migrate --apps _core` works in an empty directory. If the
working directory does have an `apps/<name>`, that copy is used instead of the
embedded one, per app, and the CLI says so on the line it prints. So a project
with its own `apps/myapp` still gets `_core` from the binary.

A `_core` taken from `./apps/_core` is applied as it is, but each file whose
text this build does not carry is recorded with a plain hash instead of the
build's value, and a released `pg_semantius` refuses to update a database that
recorded one of its run-once files that way. So before it opens a connection,
the binary's `migrate` (and `migrate --script`) lists those files and asks
`Type 'Y' to apply it anyway:`. Any other answer, or no terminal to ask, exits 1
with nothing applied; `--confirm` skips the question. `reset` and `retest` do
not ask, since they rebuild the database. A run from a checkout
(`deno task migrate`) does not ask either: it is a development build.

Commands that act on _every_ app rather than a named one — `test` — read only
the working directory's own `apps/` when it has one. In a project holding just
`apps/myapp`, `pg_semantius test` runs that project's suites and not the `test`
and `nwind` suites the binary carries, which would fail unless those apps had
been migrated too. From a directory with no `apps/` of its own, the shipped
suites are what run, which is how you check an install. `--apps
<names>`
overrides both: `pg_semantius test --apps myapp,test` runs exactly those two,
and the execution order is always the central `test` suite first (it seeds the
identities the others assert against), then the rest by name.

Some commands have database-side prerequisites, which are not dependencies of
the binary: `test` needs pgTAP in the target database
(`pg_semantius migrate
--apps test` installs it), `--coverage` needs
`plpgsql_check` on the server for statement-level data (without it,
function-level data is still reported), and `lint-sql` needs `plpgsql_check`
too. Beyond that the binary needs nothing at
all — no Deno, no `node_modules`, no network other than the PostgreSQL
connection.

`lint` and `format` are the exceptions: they lint or format a source tree, so
they exist only when the CLI runs from a checkout and the binary does not offer
them. `init`, which scaffolds a new project in the current directory, works from
the binary too.

### Building it yourself

```bash
deno task build-cli        # this platform, into dist/
deno task build-cli:all    # all five published targets
```

The file is named after the platform it was built for, so `dist/` holds
`pg_semantius-cli-windows-x64.exe` on Windows,
`pg_semantius-cli-linux-x64` on Linux, and so on.
`deno task build-cli --help` lists every name.

### Running what you just built

`dist/` is not on your PATH, so a fresh build is run by path. From the
repository root:

```bash
./dist/pg_semantius-cli-linux-x64 --version          # Linux / macOS
```

```powershell
.\dist\pg_semantius-cli-windows-x64.exe --version    # Windows
```

From anywhere else, give the full path —
`C:\dev\semantius\dist\pg_semantius-cli-windows-x64.exe`,
`~/src/semantius/dist/pg_semantius-cli-linux-x64`. Commands that read a
`.env.<name>` profile still resolve it against the _current_ directory, so run
those from the repository root or pass `--database-url` instead.

To type `pg_semantius` instead, copy it where the installers put it, so a later
`install.sh` / `install.ps1` replaces it rather than leaving a second copy:

```bash
mkdir -p ~/.local/bin
cp dist/pg_semantius-cli-linux-x64 ~/.local/bin/pg_semantius
```

```powershell
Copy-Item dist\pg_semantius-cli-windows-x64.exe "$env:LOCALAPPDATA\Programs\Semantius\pg_semantius.exe"
```

On Windows that directory is created and added to PATH by `install.ps1`; if you
have never run it, create the directory and add it to your PATH once. On
Linux/macOS, `install.sh` puts it in `/usr/local/bin` when that directory is
writable, so copy it there in that case, and in `~/.local/bin` otherwise, which
must be on your PATH.

---

## CLI usage (`packages/cli`)

The command tasks are defined in the root `deno.json` and run
`packages/cli/cli.ts`; `build-cli`, `build-cli:all`, `bundle-sql` and
`setup-session-role` run scripts in `scripts/`, and `check` type-checks
`packages/cli/cli.ts`.

```bash
deno task [COMMAND] [OPTIONS]
```

### Options

| Flag | Description |
|---|---|
| `-h, --help` | Show help message |
| `--version` | Show version information |
| `-v, --verbose` | Enable verbose output |
| `--apps <APPS>` | Comma-separated app names (for `migrate`, `extension`, `test`) |
| `--confirm` | Skip the confirmation prompt (for `dropall`, `reset`, `retest`), and for `migrate` the question before it applies a `_core` from `./apps/_core` that this build does not carry |
| `--script` | Generate SQL file instead of executing (`migrate.sql` for `migrate`, `dropall.sql` for `dropall`) |
| `--tap` | Plain TAP output (for `test`) |
| `--failfast` | Stop after the first failed test file (for `test`, `retest`) |
| `--output <PATH>` | Where to write (for `extension`, default `./extension`; `drizzlegen`, default `./drizzle/schema`; `kyselygen`, default `./kysely/types.ts`) |
| `--check` | Compare `./extension` with the migrations and write nothing; exit 1 when it is stale (for `extension`) |
| `--release <PATH>` | Release mode, for `release.sh` (for `extension`, not with `--check`): `PATH` is the `versions.json` of the tag the release follows. A file keeps a real ts that `./extension` or that tag records for its text, and every other file gets the run's UTC time. Without it, such a file gets the ts `99999999999999`, which every released `pg_semantius` refuses as newer than itself |
| `--release-status <STATUS>` | The `META.json` `release_status` of the version, `stable`, `testing` or `unstable` (for `extension`, not with `--check`). It is recorded in `versions.json`, so a regeneration without the flag keeps it; a new version starts at `testing` |
| `--allow-edited-migrations` | Waive the check that refuses an edit to a migration an earlier version shipped (for `extension`) |
| `--env <ENV>` | Load `.env.<ENV>` instead of `.env.local` |
| `--database-url <URL>` | Database URL — overrides `DATABASE_URL` env var and `.env` file |
| `--coverage` | Measure which functions/statements/tables the pgTAP suite executes (for `test` and `retest`); writes `coverage/` |
| `--coverage-min <PCT>` | Exit 1 when function coverage is below `PCT` percent (implies `--coverage`) |

### Commands

| Command | Description |
|---|---|
| `init` | Initialize a new project |
| `connect` | Test the database connection |
| `test` | Run pgTAP tests (`--apps <names>` to pick which apps' suites) |
| `lint-sql` | Run `plpgsql_check` over every PL/pgSQL function of a migrated database and write `coverage/lint.txt`; exits 0 whatever it finds, and 1 when it cannot run, as without `plpgsql_check` on the server |
| `lint` | Run Deno linter (checkout only) |
| `format` / `fmt` | Format code (checkout only) |
| `migrate` | Execute SQL migrations for specified apps |
| `extension` | Generate the Semantius core PostgreSQL extension into `extension/` |
| `dropall` | **DESTRUCTIVE** — drop ALL objects in public schema |
| `reset` | **DESTRUCTIVE** — dropall + migrate `_core` only (no sample data, no tests) |
| `retest` | **DESTRUCTIVE** — dropall + migrate `_core,nwind,test` + run tests |
| `docgen` | Generate `schema.md` from entity metadata |
| `drizzlegen` | Generate a Drizzle ORM schema (one file per module) from the catalog |
| `kyselygen` | Generate Kysely type definitions (one file) from the catalog |
| `testgen_jsonlogic` | Generate `apps/test/tests/0100_test_jsonlogic.sql` from `0100_test_jsonlogic.json` and `0115_test_jsonlogic_check.sql` from `0115_test_jsonlogic_check.json` |
| `bundle-sql` | Bundle SQL files for Node.js/serverless deployment (`deno task` only) |

`deno task build-cli` and `deno task build-cli:all` compile the `pg_semantius`
binary; they are build tooling, not CLI commands. There is deliberately no task
called plain `build`: this repository produces three artifacts, and each one is
named — `build-cli` for the binary, `extension <ver>` for the PostgreSQL
extension, `docker-postgres/build.sh` for the database image.

### Examples

```bash
# Test connection
deno task connect --verbose

# Supply the database URL directly (overrides .env)
deno task connect --database-url "postgresql://user:pass@host:5432/db"

# Run migrations (nwind before test: the test seed assigns user2 to the Northwind Sales role)
deno task migrate --apps _core,nwind,test --verbose
deno task migrate --apps nwind --database-url "postgresql://..."

# Generate a migration SQL script without executing
deno task migrate --apps _core --script

# Generate the PostgreSQL extension (control + versioned SQL) into ./extension/
# For a release use ./release.sh instead - it also tests, commits and tags.
deno task extension 0.5.0

# Check that ./extension still matches the migrations: writes nothing, exits 1
# and names the changed migrations when it is stale. The pgdocker extension
# harnesses run this before installing the build.
deno task extension 0.5.0 --check

# Drop all database objects (requires confirmation)
deno task dropall --confirm

# Full cycle: drop all + migrate _core,nwind,test + run tests
deno task retest --confirm
deno task retest --confirm --failfast

# Reset to a bare _core schema (no sample data, no tests)
deno task reset --confirm

# Use a different environment file
deno task connect --env staging
deno task migrate --apps nwind --env staging

# Run pgTAP tests (apps/test/tests first, then every other apps/*/tests, sorted by filename)
deno task test
deno task test --tap   # plain TAP output
deno task test 03*     # only files whose name matches the prefix (here the RBAC range)

# Same suite with coverage: which core functions, PL/pgSQL statements and tables
# the tests execute. Statement-level data needs the plpgsql_check extension on
# the server (the pgdocker dev images); without it only function-level data is
# reported. Reports: coverage/summary.json, coverage/uncovered.md, coverage/lcov.info
deno task test --coverage
deno task test --coverage --coverage-min 80   # exit 1 below 80% function coverage
```

### Databases `migrate` refuses

`migrate` reads the version manifest it was built with,
`extension/versions.json`, for the value each `_core` file records (a binary
carries it inside). When it cannot read it, it exits 1 before it connects,
naming the manifest, and `reset` and `retest` exit before they drop anything.
Then, before the first file, it refuses two kinds of database, changing
nothing:

- **One a newer build migrated**: a row whose ts is later than this build's ts
  for that file, or, for a file this build does not have or has no ts for, a
  row whose ts is later than this build's newest ts. The message is `_core in
  this database contains <file> from a newer pg_semantius build (<ts>); this
  runner's newest is <ts>; use a newer pg_semantius`; its first ts is the
  row's, the second this build's newest. An older binary is refused this way
  even when it is only asked to deploy a module: `_core` is always part of the
  run. (A binary released without these checks refuses nothing.)
- **One it cannot update**: a run-once file recorded with a value other than
  this build's, or a file this build does not have, recorded with a ts no later
  than this build's newest. A run-once file never runs again, so such a
  database would never get this build's schema. The message ends with `this
  database cannot be updated; replace the database with a fresh install`.

The script mode writes the same checks into `migrate.sql`, before the first
file. [RELEASE.md](RELEASE.md#how-a-change-reaches-an-existing-database) has
the full rules.

---

## Environment configuration

Copy `.env.example` to `.env.local` and set your connection string:

```bash
DATABASE_URL='postgresql://username:password@host:port/database?sslmode=require'
```

| Flag | File loaded |
|---|---|
| _(none)_ | `.env.local` |
| `--env pgdocker-cli` | `.env.pgdocker-cli` |
| `--env pgdocker-ext` | `.env.pgdocker-ext` |
| `--env test` | `.env.test` |
| `--env staging` | `.env.staging` |

The `--database-url` flag takes the highest priority and overrides both the
`.env` file and the `DATABASE_URL` environment variable.

### Local pgdocker database

There are two ready-made profiles for the local [pgdocker](pgdocker/) stacks,
both connecting as the `postgres` DBA:

- `.env.pgdocker-cli` — the plain CLI-testing container on `localhost:5432`.
- `.env.pgdocker-ext` — the extension container on `localhost:5433`.

Edit them to match your `pgdocker/.env` (password, port, database), then either:

- use one per-command: `deno task migrate --apps _core --env pgdocker-cli`, or
- make one the default: `cp .env.pgdocker-cli .env.local`.

---

## Safety warnings

### `dropall`

Permanently deletes **ALL** objects in the public schema (tables, views,
functions, sequences, types, and user-owned schemas). **Cannot be undone.**
Without `--confirm` it asks you to type `Y` first:

```bash
deno task dropall --confirm
```

### `reset`

Combines `dropall --confirm` → `migrate --apps _core` (no sample data, no
tests). Without `--confirm` it asks you to type `yes` first:

```bash
deno task reset --confirm
```

### `retest`

Combines `dropall --confirm` → `migrate --apps nwind,test` (`_core` is prepended
automatically) → `test`. Without `--confirm` it asks you to type `yes` first:

```bash
deno task retest --confirm
```
