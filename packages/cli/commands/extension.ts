/**
 * Extension command implementation (CLI).
 *
 * Packages the core SQL migrations as a PostgreSQL extension — an *additional*
 * distribution channel for self-hosted PostgreSQL (see pgdocker/), alongside
 * the `migrate` deploy used for Neon/Supabase. It does not replace anything.
 *
 * It generates, into the output directory (default ./extension):
 *   - <name>.control            extension metadata (default_version, schema, ...)
 *   - <name>--<version>.sql      current full install (thin installer)
 *   - <name>--<prev>--<version>.sql  upgrade script (migrations added since prev)
 *   - versions.json             manifest of each version's migration set + values,
 *                               and its PGXN release_status
 *   - META.json                 PGXN distribution manifest
 *   - Makefile                  PGXS makefile so self-hosters can `make install`
 *   - README.md                 install instructions
 *
 * Versioning follows the pgTAP model: a single current full install plus an
 * accumulated chain of upgrade scripts (so `ALTER EXTENSION ... UPDATE` works).
 * Both embed the whole migration bundle and are derived automatically: migrate()
 * decides per file from `_versions` what to run, so an upgrade runs the files
 * added since the prior version (per versions.json) and every changed repeatable
 * file. Editing a released `.once.` file, removing a released file, or adding one
 * that sorts before the last released file is refused.
 *
 * Each file's value in versions.json, and in the `_versions` rows the bundle
 * writes, is `<ts>.<sha256>`; a plain SHA-256 value, as the published
 * 0.5.0-beta1's entries are, names no build. A development build gives every
 * file it changed the ts UNRELEASED_TS (developmentValue); only a release run,
 * `--release <path>` with the versions.json of the tag it follows, gives them
 * a real one (releaseValues). The runners read the ts to refuse a database a
 * newer build migrated.
 *
 * SHAPE: a THIN INSTALLER, not a concatenation of the migrations.
 *
 * The script creates only the cluster roles, the `semantius` schema and that
 * schema's functions. Everything else — the relations, their triggers, policies
 * and seed rows — is created later by `semantius.migrate()`, which runs OUTSIDE
 * any extension script, so none of it becomes an extension member. That single
 * property is what makes a plain `pg_dump`/single-pass `pg_restore` work and
 * `DROP EXTENSION` harmless.
 *
 * Install is therefore two statements:
 *   CREATE EXTENSION pg_semantius;
 *   CALL semantius.migrate();
 *
 * migrate() is a PROCEDURE that commits after every migration file, the same
 * one-transaction-per-file shape as the CLI runner, and applies the run rules
 * documented in packages/core/src/migrate.ts: repeatable files run again when
 * their value changes, `.once.` files run once, the 9900 files follow any
 * pass that ran something. Before the first file it refuses, as the CLI does,
 * a database a newer build migrated and one whose `_core` run-once files were
 * recorded with other values.
 *
 * The migration text is embedded VERBATIM in dollar-quoted EXECUTE blocks: no
 * rewriting, no lifting of CREATE EXTENSION (0010_core.sql creates pgcrypto itself,
 * inside migrate(), under a pinned `search_path = public`), no audit silencer,
 * no `pg_extension_config_dump` (there are no member tables to register).
 *
 * The schema is `semantius`, not `pg_semantius`: PostgreSQL reserves the `pg_`
 * prefix for system schemas. The extension keeps the `pg_semantius` name.
 */

import {
  compareFileNames,
  FINAL_MIGRATION_NUMBER,
  getVersionsTableSql,
  isFinal,
  isJsonc,
  isOnce,
  isStamped,
  JSONC_TAG,
  UNRELEASED_TS,
  versionHash,
  versionTs,
  wrapJsonc,
} from "@semantius/core";
import { resolveAppDir, validateAppNames } from "../assets.ts";
import {
  loadMigrationFiles,
  migrationTag,
  versionCheckSql,
} from "./migrate.ts";

/**
 * The schema the installer owns. NOT `pg_semantius`: PostgreSQL refuses
 * `CREATE SCHEMA pg_semantius` with `unacceptable schema name / The prefix
 * "pg_" is reserved for system schemas`. Extension names and custom GUC
 * classes may use the prefix; schema names may not.
 */
const INSTALLER_SCHEMA = "semantius";

/** Schemas the migrations create, checked for stray extension membership. */
const CORE_SCHEMAS = ["public", "common", "rbac", "audit", "pgmq"];

/** Extensions allowed to own objects in those schemas after migrate(). */
const MEMBERSHIP_ALLOWLIST = ["pgcrypto", "plpgsql_check"];

/** Dollar tag wrapping the migrate() body. */
const OUTER_TAG = "$pgsem_migrate_body$";

/** LF-normalizes text: local CRLF checkouts and CI's LF blobs must hash
 * and embed identically, or the release guard fails on line endings alone.
 * Exported for `extension_test.ts`, the only check that can fail on its
 * removal: the generated files are CR-free either way. */
export function toLf(text: string): string {
  return text.replace(/\r\n/g, "\n").replace(/\r/g, "\n");
}

/**
 * PGXN-style version manifest. Records, per released version, the set of source
 * migrations it contained and each one's value, `<ts>.<sha256>` (isStamped in
 * @semantius/core) — so a later run can compute the upgrade delta and detect
 * edits to already-released migrations, and the runners can tell which build
 * last changed each file.
 */
interface VersionsManifest {
  versions: Record<
    string,
    { release_status?: ReleaseStatus; files: Record<string, string> }
  >;
}

/** The release_status values the PGXN Meta Spec accepts. */
export const RELEASE_STATUSES = ["stable", "testing", "unstable"] as const;
export type ReleaseStatus = typeof RELEASE_STATUSES[number];

/**
 * The META.json release_status of a version. An explicit `--release-status`
 * wins; otherwise the version keeps the status versions.json records for it,
 * and a version with none is "testing". It has to be READ BACK rather than
 * passed on every run: CI's porcelain guard, release.sh's reproducibility check
 * and pgxn-release.sh all regenerate without flags and refuse any difference,
 * so a status that lived only in the flag would make every stable build fail
 * them. A new version starts at "testing" because PGXN keeps every upload
 * forever, and "stable" is a claim worth making on purpose.
 */
export function resolveReleaseStatus(
  requested: string | undefined,
  recorded: unknown,
): ReleaseStatus {
  if (requested !== undefined) {
    if (!isReleaseStatus(requested)) {
      throw new Error(
        `invalid release status "${requested}"; one of: ${
          RELEASE_STATUSES.join(", ")
        }`,
      );
    }
    return requested;
  }
  return isReleaseStatus(recorded) ? recorded : "testing";
}

function isReleaseStatus(value: unknown): value is ReleaseStatus {
  return typeof value === "string" &&
    (RELEASE_STATUSES as readonly string[]).includes(value);
}

interface ExtensionOptions {
  apps: string;
  version: string;
  name: string;
  outputDir: string;
  /**
   * Waive the released-migration check. OFF by default: a `.once.` migration an
   * earlier version already shipped may not be edited, and no shipped migration
   * may be removed or renamed. A `.once.` file never runs again on a database
   * that has it, so an edit reaches fresh installs only, and the edited file
   * gets a new value, with which every runner of this build refuses a database
   * that recorded the old one ("replace the database with a fresh install"):
   * a deliberate hot-patch therefore strands every database built before it.
   * The ledger key is the file name, so a rename runs the file a second time.
   * Repeatable `.sql`/`.jsonc` files stay editable - that
   * is what they are for. Migrations added IN THIS version are editable, which
   * falls out of two things that must not be "fixed": highestVersionBelow()'s
   * strict `< 0` filter (a version is never its own prev, so regenerating the
   * highest version skips the check entirely) and the `k in prevFiles` test in
   * the edit detection below.
   */
  allowEditedMigrations?: boolean;
  /**
   * Compare the migrations with the set versions.json records for `version`
   * and write nothing; exit 1 when they differ. The pgdocker extension
   * harnesses install whatever build is in the output directory, so without
   * this a migration change is silently tested against the previous core.
   */
  check?: boolean;
  /**
   * Release mode: the path of the versions.json of the tag this release is
   * compared with (releaseValues). Without it the build is a development
   * build, whose changed files carry UNRELEASED_TS (developmentValue).
   */
  release?: string;
  /**
   * The META.json release_status to record for `version` (resolveReleaseStatus).
   * Without it the version keeps the status versions.json records.
   */
  releaseStatus?: string;
}

export async function extensionCommand(
  options: ExtensionOptions,
): Promise<void> {
  const { version, name, outputDir } = options;
  const apps = !options.apps || options.apps.trim() === ""
    ? "_core"
    : options.apps;

  // Every guard below is built on compareVersions() giving a total order, so a
  // version it cannot rank is refused rather than silently ranked as NaN.
  if (!isValidVersion(version)) {
    console.error(
      `Error: invalid version "${version}". Dotted numbers with an optional ` +
        `semver pre-release (1.2.3, 1.2.3-rc.1). Build metadata (+sha) is not ` +
        `accepted: semver says it does not affect precedence, which would make ` +
        `two distinct versions compare equal. "--" and a trailing "-" are not ` +
        `accepted either: the first is the separator in the upgrade-script ` +
        `filename, the second is rejected by PostgreSQL.`,
    );
    Deno.exit(1);
  }

  // --check compares the hashes alone and writes nothing, so there is no ts for
  // a release manifest to decide.
  if (options.check && options.release !== undefined) {
    console.error("Error: --release cannot be combined with --check.");
    Deno.exit(1);
  }
  if (options.check && options.releaseStatus !== undefined) {
    console.error("Error: --release-status cannot be combined with --check.");
    Deno.exit(1);
  }
  // Validated before anything is read or written; the recorded value is
  // resolved against it once the manifest is loaded.
  if (options.releaseStatus !== undefined) {
    try {
      resolveReleaseStatus(options.releaseStatus, undefined);
    } catch (error) {
      console.error(`Error: ${(error as Error).message}.`);
      Deno.exit(1);
    }
  }

  const action = options.check ? "Checking" : "Generating";
  console.log(`${action} "${name}" extension v${version}...`);

  const appList = apps
    .split(",")
    .map((app) => app.trim())
    .filter((app) => app.length > 0);

  if (appList.length === 0) {
    console.error("No valid app names found");
    console.log("Provide comma-separated app names: app1,app2,app3");
    Deno.exit(1);
  }
  validateAppNames(appList);

  console.info(`Bundling app(s): ${appList.join(", ")}`);

  // Collect extension dependencies lifted out of the migration bodies.
  const requires = new Set<string>();

  const header = [
    `-- ${name} PostgreSQL extension`,
    `-- Version: ${version}`,
    `-- Generated by \`deno task extension\` from apps/{${
      appList.join(",")
    }}/migrations`,
    `-- DO NOT EDIT MANUALLY - regenerate after changing migrations.`,
    `--`,
    `-- Install:  CREATE EXTENSION ${name};`,
    `--           CALL ${INSTALLER_SCHEMA}.migrate();`,
    ``,
    ``,
  ].join("\n");

  // Collect every migration (in filename order) with its raw + processed SQL.
  const migs: {
    app: string;
    name: string;
    content: string;
    processed: string;
    /** SHA-256 of the LF-normalized source: the hash part of its value. */
    hash: string;
  }[] = [];

  for (const app of appList) {
    const resolved = await resolveAppDir(app);
    if (!resolved) {
      console.warn(`App not found, skipping: ${app}`);
      continue;
    }

    let migrationFiles;
    try {
      migrationFiles = await loadMigrationFiles(resolved.dir, app);
    } catch (error) {
      console.error(error instanceof Error ? error.message : String(error));
      Deno.exit(1);
    }

    if (migrationFiles.length === 0) {
      console.info(`No migration files found for ${app}`);
      continue;
    }

    console.info(`Found ${migrationFiles.length} migration file(s) for ${app}`);

    for (const migration of migrationFiles) {
      if (!migration.content.trim()) {
        console.warn(`  Warning: Migration file ${migration.name} is empty`);
        continue;
      }
      // Verbatim, only LF-normalized. Nothing is lifted or rewritten: the
      // migrations run inside migrate(), not inside an extension script, so
      // 0010_core.sql's own `CREATE EXTENSION pgcrypto` is legal there. A `.jsonc` runs
      // as the same ensure_entities() call every runner makes; its hash is of
      // the file text, as in every other runner.
      const content = toLf(migration.content);
      if (!isJsonc(migration.name)) {
        lintMigration(`${app}/${migration.name}`, content);
      }
      migs.push({
        app,
        name: migration.name,
        content,
        processed: isJsonc(migration.name) ? wrapJsonc(content) : content,
        hash: await sha256hex(content),
      });
    }
  }

  if (migs.length === 0) {
    console.error("No migration SQL was bundled; nothing to generate.");
    Deno.exit(1);
  }

  // Every dollar tag the installer emits must be absent from every body, or
  // an embedded migration would terminate its own EXECUTE early.
  assertNoTagCollisions(migs);

  // -- Versioning (pgTAP-style): one current full install + an accumulated
  //    chain of upgrade scripts, with a manifest tracking each version's
  //    migration set so deltas (and edits to released migrations) are detected.
  const manifestPath = `${outputDir}/versions.json`;
  const manifest = await loadManifest(manifestPath);

  if (options.check) {
    const recorded = manifest.versions[version]?.files;
    if (!recorded) {
      console.error(
        `No build of ${version} in ${manifestPath}. Run: deno task extension ${version}`,
      );
      Deno.exit(1);
    }
    // The hash part only: a build stamps the values itself (developmentValue,
    // releaseValues), so a ts that differs says nothing about the migrations.
    const current: Record<string, string> = {};
    for (const m of migs) current[`${m.app}/${m.name}`] = m.hash;
    const changed = Object.keys(current).filter((k) =>
      k in recorded && versionHash(recorded[k]) !== current[k]
    );
    const added = Object.keys(current).filter((k) => !(k in recorded));
    const removed = Object.keys(recorded).filter((k) => !(k in current));
    if (changed.length + added.length + removed.length === 0) {
      console.log(`${outputDir} is current for ${version}.`);
      return;
    }
    console.error(`${outputDir} is stale for ${version}:`);
    for (const k of changed) console.error(`  changed  ${k}`);
    for (const k of added) console.error(`  added    ${k}`);
    for (const k of removed) console.error(`  removed  ${k}`);
    console.error(`Run: deno task extension ${version}`);
    Deno.exit(1);
  }

  // Read before anything is written: a release run that cannot read the tag's
  // manifest must not stamp a build.
  const tag = options.release === undefined
    ? undefined
    : await readReleaseManifest(options.release);

  await Deno.mkdir(outputDir, { recursive: true });

  // Every protection below lives inside `if (prev)`, and loadManifest returns an
  // empty manifest both for a missing file and for valid JSON of the wrong
  // shape. Deleting or truncating versions.json therefore disables the whole
  // released-migration check - so say so rather than proceeding silently.
  if (Object.keys(manifest.versions).length === 0) {
    console.warn(
      `No version history in ${manifestPath}: treating ${version} as a first ` +
        `build, so every migration is editable and no released-migration check ` +
        `runs. If that is unexpected, restore the manifest before generating.`,
    );
  }

  // A version stays mutable only while it is the highest version in the manifest:
  // it may be regenerated, re-tagged and re-released until a higher version is
  // committed, after which it is frozen. Without this check, regenerating a
  // superseded version silently corrupts the output directory - `prev` is
  // undefined (nothing sorts BELOW it), so no edit detection runs,
  // pruneStaleScripts deletes the HIGHER full install, the higher upgrade script
  // survives (both its endpoints are still in the manifest) but now points at a
  // version that has no full install, and default_version moves backwards.
  // See RELEASE.md.
  const superseded = Object.keys(manifest.versions)
    .filter((v) => compareVersions(v, version) > 0)
    .sort(compareVersions);
  if (superseded.length > 0) {
    console.error(
      `Error: version ${version} is frozen - ${manifestPath} already holds ` +
        `${
          superseded.join(", ")
        }. Regenerating it would delete the higher full ` +
        `install and move default_version backwards. Generate ` +
        `${superseded[superseded.length - 1]} or a higher version instead.`,
    );
    Deno.exit(1);
  }

  const currentFiles: Record<string, string> = {};
  for (const m of migs) currentFiles[`${m.app}/${m.name}`] = m.hash;

  // `prev` is the highest version STRICTLY below the target, so a version is
  // never its own prev: regenerating the highest build skips this whole block and
  // every one of its migrations stays editable. That is the first half of the
  // rule ("0.5.0 allows changing all existing migrations"); the second half is
  // the `k in prevFiles` test below, which exempts migrations added in THIS
  // version. Do not relax either without reading RELEASE.md.
  const prev = highestVersionBelow(version, manifest);

  // Each file's value, from what the manifest recorded before this run.
  const recorded: Record<string, string | undefined> = {};
  for (const k of Object.keys(currentFiles)) {
    recorded[k] = recordedValue(manifest, version, prev, k);
  }
  let values: Record<string, string>;
  if (tag) {
    values = releaseValues(
      currentFiles,
      recorded,
      tag.files,
      latestRealTs(manifest, tag.manifest),
      new Date(),
    );
  } else {
    values = {};
    for (const [k, hash] of Object.entries(currentFiles)) {
      values[k] = developmentValue(recorded[k], hash);
    }
  }
  // What the installer embeds: each file with the value it records.
  const bundle = migs.map((m) => ({
    ...m,
    checksum: values[`${m.app}/${m.name}`],
  }));

  if (prev) {
    const prevFiles = manifest.versions[prev].files;
    const added = migs.filter((m) => !(`${m.app}/${m.name}` in prevFiles));
    // The hash part only: this generator rewrites the ts itself (a plain value
    // becomes stamped, UNRELEASED_TS becomes the release's ts) while the text
    // stays the same, so a whole-value comparison would flag every such file
    // as edited.
    const edited = migs.filter((m) => {
      const k = `${m.app}/${m.name}`;
      return isOnce(m.name) && k in prevFiles &&
        versionHash(prevFiles[k]) !== currentFiles[k];
    });
    const removed = Object.keys(prevFiles).filter((k) => !(k in currentFiles));

    // A file added after a release must sort after every file that release
    // contains, or it runs mid-sequence on a fresh install but last on an
    // upgrade, and the two databases can differ. The 9900 files are exempt on
    // both sides: they run last either way.
    const lastReleased = new Map<string, string>();
    for (const k of Object.keys(prevFiles)) {
      const slash = k.indexOf("/");
      const app = k.slice(0, slash);
      const file = k.slice(slash + 1);
      if (/^\d{4}_/.test(file) && isFinal(file)) continue;
      const cur = lastReleased.get(app);
      if (cur === undefined || compareFileNames(file, cur) > 0) {
        lastReleased.set(app, file);
      }
    }
    const misplaced = added.filter((m) => {
      const last = lastReleased.get(m.app);
      return !isFinal(m.name) && last !== undefined &&
        compareFileNames(m.name, last) < 0;
    });

    const enforce = options.allowEditedMigrations !== true;
    const complain = (msg: string) =>
      enforce ? console.error(msg) : console.warn(msg);
    const label = enforce ? "Error" : "Warning";

    // A misplaced file is harmless only when no database the earlier version
    // built can be updated by this build. That holds when the build also
    // edits a run-once file the earlier version shipped: every one of its
    // databases ran that file, so every runner refuses it with "replace the
    // database with a fresh install", and no upgrade runs the misplaced file
    // out of order. A version re-tagged before anyone kept a database of it
    // is that case, and only that case waives the rule.
    const waiveMisplaced = !enforce && edited.length > 0;
    if (misplaced.length > 0) {
      const say = waiveMisplaced ? console.warn : console.error;
      say(
        `${waiveMisplaced ? "Warning" : "Error"}: ${misplaced.length} ` +
          `migration(s) added since ${prev} sort before a file ${prev} ` +
          `already shipped:`,
      );
      for (const m of misplaced) {
        say(
          `  - ${m.app}/${m.name} (last shipped: ${lastReleased.get(m.app)})`,
        );
      }
      say(
        waiveMisplaced
          ? `Waived by --allow-edited-migrations: the run-once files edited ` +
            `below make every database ${prev} built a fresh install, so ` +
            `none is upgraded out of order.`
          : `They would run mid-sequence on a fresh install but last on an ` +
            `upgrade. Renumber them after the last shipped file (below ` +
            `${FINAL_MIGRATION_NUMBER}), or, for a re-tag that also edits a ` +
            `run-once file ${prev} shipped, pass --allow-edited-migrations.`,
      );
    }

    if (edited.length > 0) {
      complain(
        `${label}: ${edited.length} run-once migration(s) that ${prev} ` +
          `already shipped were edited in place:`,
      );
      for (const m of edited) complain(`  - ${m.app}/${m.name}`);
      complain(
        `A .once. file never runs again on a database that has it, so the ` +
          `edit would reach fresh installs only, and this build would refuse ` +
          `every database that has the file with "replace the database with a ` +
          `fresh install". Add a new .once. file instead.`,
      );
    }
    if (removed.length > 0) {
      complain(
        `${label}: ${removed.length} migration(s) from ${prev} no longer ` +
          `exist (removed or renamed); the upgrade cannot undo them, and a ` +
          `renamed file runs again:`,
      );
      for (const k of removed) complain(`  - ${k}`);
    }
    if (enforce && (edited.length > 0 || removed.length > 0)) {
      console.error(
        "Refusing to generate over a migration an earlier version shipped. " +
          "Pass --allow-edited-migrations to hot-patch one on purpose.",
      );
      Deno.exit(1);
    }
    if (misplaced.length > 0 && !waiveMisplaced) Deno.exit(1);

    const upgradeHeader = [
      `-- ${name} extension upgrade: ${prev} -> ${version}`,
      `-- Generated by \`deno task extension\` from migrations added since ${prev}.`,
      `-- DO NOT EDIT MANUALLY.`,
      ``,
      ``,
    ].join("\n");
    // An upgrade is the SAME installer, minus `CREATE SCHEMA` (the schema
    // already exists), with CREATE OR REPLACE for migrate() and a drop and
    // create for the read-only functions (see renderInstaller). The whole
    // bundle is embedded, not just the delta: migrate() decides per file from
    // `_versions` (new files, changed repeatable files, the 9900 files), so one
    // code path serves install, upgrade and re-run.
    await Deno.writeTextFile(
      `${outputDir}/${name}--${prev}--${version}.sql`,
      toLf(upgradeHeader + renderInstaller(name, bundle, { upgrade: true })),
    );
    console.info(
      `Wrote upgrade ${name}--${prev}--${version}.sql ` +
        `(${added.length} new migration(s), full bundle)`,
    );
  }

  // Record this version's migration set FIRST, so the prune below sees the
  // version being generated as a known one, then drop everything in the output
  // directory that the manifest does not account for.
  const releaseStatus = resolveReleaseStatus(
    options.releaseStatus,
    manifest.versions[version]?.release_status,
  );
  manifest.versions[version] = { release_status: releaseStatus, files: values };
  await Deno.writeTextFile(manifestPath, serializeManifest(manifest));
  const pruned = await pruneStaleScripts(
    outputDir,
    name,
    version,
    new Set(Object.keys(manifest.versions)),
  );

  const controlPath = `${outputDir}/${name}.control`;
  const sqlPath = `${outputDir}/${name}--${version}.sql`;
  const makefilePath = `${outputDir}/Makefile`;
  const readmePath = `${outputDir}/README.md`;
  const metaPath = `${outputDir}/META.json`;

  await Deno.writeTextFile(
    controlPath,
    toLf(buildControlFile(name, version, requires)),
  );
  // Full install = header + the thin installer. No audit silencer, no seeded
  // `_versions` rows, no pg_dump registration: nothing here creates a table.
  const installSql = header + renderInstaller(name, bundle, { upgrade: false });
  await Deno.writeTextFile(sqlPath, toLf(installSql));
  await Deno.writeTextFile(makefilePath, toLf(buildMakefile(name)));
  await Deno.writeTextFile(
    readmePath,
    toLf(buildReadme(name, version, requires, await readRepoIntro())),
  );
  // META.json is the PGXN distribution manifest (https://pgxn.org/meta/spec.txt).
  await Deno.writeTextFile(
    metaPath,
    toLf(buildMetaJson(name, version, requires, releaseStatus)),
  );

  const sqlBytes = new TextEncoder().encode(installSql).length;

  console.log("");
  console.log(`Extension generated in ${outputDir}/ (version ${version}):`);
  console.log(`  ${name}.control`);
  console.log(
    `  ${name}--${version}.sql  (${formatBytes(sqlBytes)})  [full install]`,
  );
  if (prev) console.log(`  ${name}--${prev}--${version}.sql  [upgrade]`);
  console.log(
    `  versions.json  (${Object.keys(manifest.versions).length} version(s))`,
  );
  console.log(`  Makefile, README.md`);
  console.log(`  META.json  (release_status ${releaseStatus})`);
  for (const f of pruned) {
    console.log(`  (removed ${f}: not accounted for by versions.json)`);
  }
  if (requires.size > 0) {
    console.log(`  requires: ${[...requires].sort().join(", ")}`);
  }
  console.log("");
  console.log(`Install:  CREATE EXTENSION ${name};`);
  console.log(`          CALL ${INSTALLER_SCHEMA}.migrate();`);
  if (prev) {
    console.log(`Upgrade:  ALTER EXTENSION ${name} UPDATE TO '${version}';`);
    console.log(`          CALL ${INSTALLER_SCHEMA}.migrate();`);
  }
  console.log("Extension generation completed!");
}

/** Escapes single quotes for safe embedding in a SQL string literal. */
function escapeSqlLiteral(text: string): string {
  return text.replace(/'/g, "''");
}

/** SHA-256 hex digest of a string (used to fingerprint migration sources).
 * Exported with `toLf` so `extension_test.ts` can pin the hash part of what
 * the manifest records. */
export async function sha256hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(text),
  );
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

/**
 * Semver precedence (semver.org §11), minus build metadata. Must stay in exact
 * agreement with `semver_cmp` in `scripts/semver.sh` - every guard in this file
 * and in release.sh is built on the two producing the same total order.
 *
 * Note what is NOT true here: `sort -V` orders 0.6.0 BEFORE 0.6.0-beta, i.e. it
 * treats a pre-release as higher. Semver is the opposite, and so is this.
 */
export function compareVersions(a: string, b: string): number {
  const [aCore, ...aRest] = stripV(a).split("-");
  const [bCore, ...bRest] = stripV(b).split("-");
  const aPre = aRest.join("-");
  const bPre = bRest.join("-");

  // Numeric core, field by field; missing fields are 0.
  const pa = aCore.split(".").map((n) => Number(n));
  const pb = bCore.split(".").map((n) => Number(n));
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const da = pa[i] ?? 0;
    const db = pb[i] ?? 0;
    if (da !== db) return da < db ? -1 : 1;
  }

  // A version WITHOUT a pre-release outranks the same core WITH one.
  if (!aPre && !bPre) return 0;
  if (!aPre) return 1;
  if (!bPre) return -1;

  const ia = aPre.split(".");
  const ib = bPre.split(".");
  for (let i = 0; i < Math.max(ia.length, ib.length); i++) {
    // All shared identifiers equal: the one with MORE identifiers is higher.
    if (i >= ia.length) return -1;
    if (i >= ib.length) return 1;
    const x = ia[i];
    const y = ib[i];
    const xNum = /^\d+$/.test(x);
    const yNum = /^\d+$/.test(y);
    if (xNum && yNum) {
      const nx = Number(x);
      const ny = Number(y);
      if (nx !== ny) return nx < ny ? -1 : 1;
      continue;
    }
    // Numeric identifiers always rank below alphanumeric ones.
    if (xNum) return -1;
    if (yNum) return 1;
    if (x !== y) return x < y ? -1 : 1;
  }
  return 0;
}

function stripV(v: string): string {
  return v.startsWith("v") ? v.slice(1) : v;
}

/**
 * A version this project accepts: dotted numbers with an optional semver
 * pre-release. Build metadata (`+sha`) is refused rather than ignored - semver
 * says it does not affect precedence, which would make two distinct manifest
 * keys compare equal, and every guard here needs a total order. `--` is refused
 * because it is the separator in `<name>--<from>--<to>.sql`, and a leading or
 * trailing `-` because PostgreSQL rejects it in an extension version.
 */
export function isValidVersion(v: string): boolean {
  if (v.includes("+") || v.includes("--") || v.endsWith("-")) return false;
  return /^\d+(\.\d+)*(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$/.test(v);
}

/** Highest manifest version strictly below `target`, or undefined if none. */
function highestVersionBelow(
  target: string,
  manifest: VersionsManifest,
): string | undefined {
  const prior = Object.keys(manifest.versions)
    .filter((v) => compareVersions(v, target) < 0)
    .sort(compareVersions);
  return prior[prior.length - 1];
}

/** Loads the version manifest, returning an empty one if absent. */
async function loadManifest(path: string): Promise<VersionsManifest> {
  try {
    const parsed = JSON.parse(await Deno.readTextFile(path));
    return parsed && typeof parsed === "object" && parsed.versions
      ? parsed as VersionsManifest
      : { versions: {} };
  } catch (error) {
    if (error instanceof Deno.errors.NotFound) return { versions: {} };
    throw error;
  }
}

/**
 * The tag's files in release mode: those of the highest version in the
 * manifest at `path`, plus the manifest itself. Unlike loadManifest it refuses
 * a missing file and one without such a version: without the tag's values a
 * release would give every file a new ts, and a new ts on an unchanged
 * run-once file would make the release refuse every database that has it.
 */
async function readReleaseManifest(
  path: string,
): Promise<{ manifest: VersionsManifest; files: Record<string, string> }> {
  let parsed: unknown;
  try {
    parsed = JSON.parse(await Deno.readTextFile(path));
  } catch (error) {
    console.error(
      `Error: cannot read the release manifest ${path}: ${
        error instanceof Error ? error.message : String(error)
      }`,
    );
    Deno.exit(1);
  }
  const versions = typeof parsed === "object" && parsed !== null
    ? (parsed as { versions?: unknown }).versions
    : undefined;
  const names = typeof versions === "object" && versions !== null
    ? Object.keys(versions).sort(compareVersions)
    : [];
  const highest = names[names.length - 1];
  const files = highest === undefined
    ? undefined
    : (versions as Record<string, { files?: unknown } | null>)[highest]?.files;
  if (typeof files !== "object" || files === null) {
    console.error(
      `Error: the release manifest ${path} records no version with a file ` +
        `list; --release takes the versions.json of the tag this release is ` +
        `compared with.`,
    );
    Deno.exit(1);
  }
  return {
    manifest: parsed as VersionsManifest,
    files: files as Record<string, string>,
  };
}

/**
 * The value a regeneration starts from: the file's entry under `version`, or,
 * when that version does not list the file, its entry under `prev`.
 */
function recordedValue(
  manifest: VersionsManifest,
  version: string,
  prev: string | undefined,
  key: string,
): string | undefined {
  return manifest.versions[version]?.files[key] ??
    (prev === undefined ? undefined : manifest.versions[prev]?.files[key]);
}

/**
 * A file's value in a development build. A stamped value whose hash still
 * matches is kept; anything else (a changed file, a plain value, or no value
 * at all) becomes UNRELEASED_TS with the current hash. Only a release run
 * writes a real ts, so a build from a working tree never passes for a
 * release, and every released runner refuses a database it installed.
 */
export function developmentValue(
  recorded: string | undefined,
  hash: string,
): string {
  return recorded !== undefined && isStamped(recorded) &&
      versionHash(recorded) === hash
    ? recorded
    : `${UNRELEASED_TS}.${hash}`;
}

/** The ts a release wrote: any stamped ts but UNRELEASED_TS. */
function realTs(value: string | undefined): string | undefined {
  const ts = value === undefined ? undefined : versionTs(value);
  return ts === UNRELEASED_TS ? undefined : ts;
}

/** The latest real ts any version of these manifests records. */
export function latestRealTs(
  ...manifests: VersionsManifest[]
): string | undefined {
  let latest: string | undefined;
  for (const manifest of manifests) {
    for (const entry of Object.values(manifest.versions)) {
      for (const value of Object.values(entry?.files ?? {})) {
        const ts = realTs(value);
        if (ts !== undefined && (latest === undefined || ts > latest)) {
          latest = ts;
        }
      }
    }
  }
  return latest;
}

/** A date as a ts: UTC, YYYYMMDDHHMMSS. */
function tsOf(date: Date): string {
  return date.toISOString().slice(0, 19).replace(/[-T:]/g, "");
}

/**
 * The ts a release run gives the files it changes: UTC now, but never earlier
 * than one second after `latestReal`. ts values must rise with every release
 * for the runners' "newer" check to hold, and a clock that runs behind, or two
 * releases within one second, would otherwise break that.
 */
export function releaseTs(now: Date, latestReal: string | undefined): string {
  const current = tsOf(now);
  if (latestReal === undefined) return current;
  const next = tsOf(
    new Date(
      Date.UTC(
        Number(latestReal.slice(0, 4)),
        Number(latestReal.slice(4, 6)) - 1,
        Number(latestReal.slice(6, 8)),
        Number(latestReal.slice(8, 10)),
        Number(latestReal.slice(10, 12)),
        Number(latestReal.slice(12, 14)),
      ) + 1000,
    ),
  );
  return next > current ? next : current;
}

/**
 * The values of a release build. Each file gets the first of these that
 * applies:
 *   1. its working-tree value (`recorded`), if it has a real ts and its hash
 *      matches: a restarted release keeps what its first run wrote;
 *   2. the tag's value, if it has a real ts and the same hash: a file that is
 *      back at its released text keeps the released ts, so a database that
 *      has it is not refused as changed. A plain tag value does not count, as
 *      it says nothing about which build wrote it;
 *   3. the run's ts (releaseTs), one value for all such files.
 */
export function releaseValues(
  hashes: Record<string, string>,
  recorded: Record<string, string | undefined>,
  tag: Record<string, string>,
  latestReal: string | undefined,
  now: Date,
): Record<string, string> {
  const runTs = releaseTs(now, latestReal);
  const values: Record<string, string> = {};
  for (const [key, hash] of Object.entries(hashes)) {
    const keep = [recorded[key], tag[key]].find((v): v is string =>
      v !== undefined && realTs(v) !== undefined && versionHash(v) === hash
    );
    values[key] = keep ?? `${runTs}.${hash}`;
  }
  return values;
}

/** Serializes the manifest with versions and file keys sorted, for stable diffs. */
function serializeManifest(manifest: VersionsManifest): string {
  const versions: VersionsManifest["versions"] = {};
  for (const v of Object.keys(manifest.versions).sort(compareVersions)) {
    const files: Record<string, string> = {};
    for (const k of Object.keys(manifest.versions[v].files).sort()) {
      files[k] = manifest.versions[v].files[k];
    }
    // Ahead of the file list, where a diff shows a status change at a glance.
    // A version built before the status was recorded keeps having none.
    const status = manifest.versions[v].release_status;
    versions[v] = status === undefined
      ? { files }
      : { release_status: status, files };
  }
  return JSON.stringify({ versions }, null, 2) + "\n";
}

/**
 * Removes generated SQL that the manifest no longer accounts for: full installs
 * (`<name>--<version>.sql`) other than `keepVersion`, and upgrade scripts
 * (`<name>--<from>--<to>.sql`) whose `<from>` or `<to>` is not a known version.
 * Returns the removed filenames.
 *
 * Why an upgrade script is not simply left alone: `make install` copies every
 * SQL file in the directory, and PostgreSQL offers each `<from>--<to>` pair it
 * finds as an `ALTER EXTENSION ... UPDATE` path. A pair the manifest does not
 * know is a path nobody generated a migration set for, and nothing downstream
 * can tell it from a real one. Such a file needs no mistake to appear -
 * discarding version history leaves the whole chain orphaned.
 * `scripts/archive-manifest.sh --check` guards the release archive; this guards
 * every build, including the ones a Dockerfile glob picks up locally.
 * `scripts/check-prune-orphans.sh` pins it.
 *
 * A live chain survives: both endpoints are manifest versions, and `make
 * install` needs the whole chain, not only the links ending at `keepVersion`.
 */
async function pruneStaleScripts(
  dir: string,
  name: string,
  keepVersion: string,
  knownVersions: Set<string>,
): Promise<string[]> {
  const prefix = `${name}--`;
  const removed: string[] = [];
  for await (const entry of Deno.readDir(dir)) {
    if (!entry.isFile) continue;
    if (!entry.name.startsWith(prefix) || !entry.name.endsWith(".sql")) {
      continue;
    }
    const mid = entry.name.slice(prefix.length, -".sql".length);
    const parts = mid.split("--");
    const keep = parts.length === 1
      ? mid === keepVersion
      : parts.length === 2 && knownVersions.has(parts[0]) &&
        knownVersions.has(parts[1]);
    if (!keep) {
      await Deno.remove(`${dir}/${entry.name}`);
      removed.push(entry.name);
    }
  }
  return removed;
}

/** Builds the .control file contents. */
function buildControlFile(
  name: string,
  version: string,
  requires: Set<string>,
): string {
  const lines = [
    `# ${name} extension control file`,
    "# Generated by `deno task extension` - do not edit manually.",
    `comment = 'Semantius core: RBAC, RLS, data dictionary, and message queue'`,
    `default_version = '${version}'`,
    // Pins the extension to `public`: PostgreSQL then ignores the caller's
    // search_path for it and refuses `CREATE EXTENSION ... SCHEMA other` with
    // `extension "<name>" must be installed in schema "public"`. `public`
    // always exists, so nothing is auto-created, and pg_dump emits
    // `WITH SCHEMA public`, which matches on restore.
    `schema = public`,
    `relocatable = false`,
    // The script creates cluster roles: superuser only.
    `superuser = true`,
    // Migrations carry UTF-8 text. This rejects a LATIN1 database; the
    // script's own pg_encoding_to_char check additionally rejects SQL_ASCII,
    // which would silently accept raw bytes.
    `encoding = 'UTF8'`,
  ];

  // Deliberately NO `requires`. `CREATE EXTENSION ... CASCADE` would install
  // pgcrypto into the CALLER's default creation schema, and the Semantius
  // functions call it as extensions.<function>. 0010_core.sql creates it
  // itself, in that schema, and refuses one installed anywhere else; META
  // keeps it as a runtime prereq.
  void requires;

  return lines.join("\n") + "\n";
}

/** Builds a PGXS Makefile that installs every generated version script. */
function buildMakefile(name: string): string {
  return [
    `# Generated by \`deno task extension\` - do not edit manually.`,
    `# Installs the ${name} extension into PostgreSQL's extension directory.`,
    `#   make install   (uses pg_config; may need sudo)`,
    ``,
    `EXTENSION = ${name}`,
    `DATA = $(wildcard ${name}--*.sql)`,
    ``,
    `PG_CONFIG ?= pg_config`,
    `PGXS := $(shell $(PG_CONFIG) --pgxs)`,
    `include $(PGXS)`,
    ``,
  ].join("\n");
}

/**
 * Builds the PGXN distribution manifest (META.json, Meta Spec 1.0.0) so the
 * extension can be published to and installed from PGXN (`pgxn install pg_semantius`).
 * Version is kept in sync with the generated SQL on every run.
 */
function buildMetaJson(
  name: string,
  version: string,
  requires: Set<string>,
  releaseStatus: ReleaseStatus,
): string {
  // pgcrypto is a RUNTIME prerequisite but deliberately not a control-file
  // `requires`: CASCADE would install it into the caller's default creation
  // schema. migrate() creates it in `extensions` itself.
  const prereqRequires: Record<string, string> = {
    PostgreSQL: "18.0.0",
    pgcrypto: "0",
  };

  const meta = {
    name,
    abstract:
      "Configurable data model: runtime custom objects, fields, permissions, and business rules.",
    description:
      "pg_semantius brings the configurable data model of platforms like " +
      "Salesforce or ServiceNow into your own PostgreSQL: custom objects, " +
      "fields, permissions and validation rules, defined at runtime and " +
      "enforced by Postgres itself. Hosts that do not allow custom extensions " +
      "get the same schema from the pg_semantius CLI.",
    version,
    maintainer: ["adenin TECHNOLOGIES <support@adenin.com>"],
    license: "mit",
    // PGXN readers use this to decide whether a build is meant for
    // production. Recorded per version in versions.json (resolveReleaseStatus).
    release_status: releaseStatus,
    provides: {
      [name]: {
        abstract:
          "Configurable data model: runtime custom objects, fields, permissions, and business rules.",
        file: `${name}--${version}.sql`,
        docfile: "README.md",
        version,
      },
    },
    prereqs: {
      runtime: {
        requires: prereqRequires,
      },
    },
    // PGXN shows homepage, repository and bugtracker as three separate links,
    // so the homepage is the user documentation rather than the repository
    // again.
    resources: {
      homepage: "https://www.semantius.com/pg-semantius",
      bugtracker: {
        web: "https://github.com/semantius/semantius/issues",
      },
      repository: {
        url: "https://github.com/semantius/semantius.git",
        web: "https://github.com/semantius/semantius",
        type: "git",
      },
    },
    generated_by: "deno task extension",
    // PGXN reads this from the archive; the file is hand-maintained in
    // extension/CHANGES.md and copied into the archive by the release job. It
    // carries no build date, so the release guard's diff stays stable.
    no_index: { file: ["CHANGES.md"] },
    "meta-spec": {
      version: "1.0.0",
      url: "https://pgxn.org/meta/spec.txt",
    },
    tags: [
      "data model",
      "custom fields",
      "permissions",
      "business rules",
      "schema",
      "metadata",
      "rbac",
      "rls",
      "row level security",
      "data dictionary",
      "security",
      "postgrest",
      "JsonLogic",
    ],
  };

  // Record extension dependencies (e.g. pgcrypto) as runtime prereqs too.
  for (const dep of [...requires].sort()) {
    prereqRequires[dep] = "0";
  }

  return JSON.stringify(meta, null, 2) + "\n";
}

const REPO_URL = "https://github.com/semantius/semantius";

/**
 * Resolved against this module, not the working directory, so a build started
 * from a subdirectory still finds it. A compiled CLI carries no README.
 */
const REPO_README = new URL("../../../README.md", import.meta.url);

/** The archive README's opening when the repository README is not at hand. */
const FALLBACK_INTRO =
  `Semantius core for PostgreSQL: role-based access control, row-level security,
a semantic data dictionary, and a message queue.`;

const IMAGE_FILE = /\.(png|jpe?g|gif|svg|webp)$/i;

/**
 * The repository README's opening section, for the top of the archive README,
 * so PGXN introduces the extension in the same words as GitHub.
 */
async function readRepoIntro(): Promise<string> {
  let readme: string;
  try {
    readme = await Deno.readTextFile(REPO_README);
  } catch (error) {
    if (!(error instanceof Deno.errors.NotFound)) throw error;
    console.warn(
      `No repository README at ${REPO_README.href}: the archive README opens ` +
        `with the short summary instead.`,
    );
    return FALLBACK_INTRO;
  }
  const intro = extractIntro(readme);
  if (intro === "") {
    console.warn(
      `The repository README has no text between its title and its first ` +
        `"## " heading: the archive README opens with the short summary instead.`,
    );
    return FALLBACK_INTRO;
  }
  return intro;
}

/**
 * The text between a Markdown file's `# ` title and its first `## ` heading,
 * with trailing spaces and blank-line runs collapsed. Lines inside code fences
 * are not headings: a `# comment` in a shell block would otherwise end the
 * section.
 *
 * Relative link and image targets are made absolute against `ref` of the
 * repository, because the archive ships none of the files they point at and
 * PGXN would resolve them against its own dist URL. An image goes through
 * GitHub's `raw` path so it renders as an image, not as the blob page.
 */
export function extractIntro(
  readme: string,
  repoUrl = REPO_URL,
  ref = "main",
): string {
  const lines = toLf(readme).split("\n");
  let start = -1;
  let end = lines.length;
  let inFence = false;
  for (let i = 0; i < lines.length; i++) {
    if (/^\s*(```|~~~)/.test(lines[i])) inFence = !inFence;
    if (inFence) continue;
    if (start < 0 && /^# /.test(lines[i])) {
      start = i;
    } else if (start >= 0 && /^## /.test(lines[i])) {
      end = i;
      break;
    }
  }
  if (start < 0) return "";
  const body = lines.slice(start + 1, end)
    .map((line) => line.trimEnd())
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
  return body.replace(/\]\(([^)\s]+)\)/g, (match, target: string) => {
    // A scheme (https:, mailto:) or an in-page anchor is already absolute.
    if (/^[a-z][a-z0-9+.-]*:/i.test(target) || target.startsWith("#")) {
      return match;
    }
    const path = target.replace(/^\.?\//, "");
    const kind = IMAGE_FILE.test(path.split(/[?#]/)[0]) ? "raw" : "blob";
    return `](${repoUrl}/${kind}/${ref}/${path})`;
  });
}

/**
 * Builds the CONSUMER README shipped inside the PGXN archive.
 *
 * Consumer-only: after the repository README's introduction (`intro`), it
 * documents installing, upgrading, backing up, restoring and uninstalling a
 * released build. Repo paths, deno tasks and harness scripts belong in the
 * repository README, not here - a reader of the archive has none of them.
 */
export function buildReadme(
  name: string,
  version: string,
  requires: Set<string>,
  intro: string,
): string {
  const S = INSTALLER_SCHEMA;
  void requires; // dependencies are documented inline, not via control `requires`
  return `# ${name} ${version}

${intro}

Documentation: [pg_semantius](https://www.semantius.com/docs/pg-semantius) and
the [data catalog](https://www.semantius.com/docs/data-catalog) it installs.
Source: [semantius/semantius](https://github.com/semantius/semantius).

## Install

Two statements, as a superuser with the \`BYPASSRLS\` attribute, in a UTF8 database:

\`\`\`sql
CREATE EXTENSION ${name};
CALL ${S}.migrate();
\`\`\`

\`${S}.migrate()\` is a procedure that commits after every migration file, so
run it as its own statement, not inside \`BEGIN\` / \`COMMIT\` or \`psql -1\`
(PostgreSQL refuses that with SQLSTATE 2D000 before anything is written). If a
file fails, the files before it stay applied, the error names the file, and the
next \`CALL\` continues from there.

Do **not** use \`CASCADE\`. \`CREATE EXTENSION\` creates only the cluster roles,
the \`${S}\` schema and its functions. \`${S}.migrate()\` then installs the
core schema - tables, functions, triggers, policies and seed rows - as
**ordinary objects**. They are deliberately *not* extension members, which is
what makes a plain backup, a single-pass restore and a harmless
\`DROP EXTENSION\` possible.

\`pgcrypto\` is a runtime prerequisite. \`${S}.migrate()\` creates it in the
schema \`extensions\`, which PostgREST does not expose and no request role may
use, so its functions are no RPCs; if it is already installed in another schema
the install refuses with a hint. Other code in the database that calls pgcrypto
without a schema needs \`extensions\` on its search_path.

## Upgrade

Install the newer version's files on the server, then run in each database:

\`\`\`sql
ALTER EXTENSION ${name} UPDATE;
CALL ${S}.migrate();
\`\`\`

\`ALTER EXTENSION ... UPDATE\` replaces the installer and nothing else;
\`migrate()\` applies whatever is due. Both are safe to re-run.
\`${S}.pending()\` and \`${S}.status()\` are part of the installer, so they
answer for the version the database's installer is at: between the two
statements, \`SELECT * FROM ${S}.pending()\` lists what the new version's
\`migrate()\` would apply.

What is due is decided per file from \`public._versions\`, which records each
file's name and its value, \`<ts>.<sha256>\`: the UTC time of the release that
last changed the file, and the SHA-256 of its text.

- a file with no row runs;
- a repeatable file (\`NNNN_name.sql\`, \`NNNN_name.jsonc\`: functions,
  triggers, views, policies, entity definitions) runs again when its value
  changed;
- a run-once file (\`NNNN_name.once.sql\`: tables, columns, seed rows) never
  runs again;
- the files numbered 9900 and above (ownership hardening) run after any pass
  that ran something.

So a build that changed a function reaches an existing install on the next
\`migrate()\`. A change made directly in SQL to an object a repeatable file creates
stays until that file changes again; to re-apply that file anyway, clear its
checksum: \`UPDATE public._versions SET checksum = NULL WHERE name = '...';\`.

### Databases migrate() refuses

Before the first file, \`migrate()\` refuses two kinds of database, with
SQLSTATE 55000. A refusal changes nothing and releases the migration lock.

- **A newer build migrated it**: a row's ts is later than this build's ts for
  that file, or a row for a file this build does not have carries a ts later
  than this build's newest. The message names the file, the row's ts and this
  build's newest ts, and ends with *use a newer pg_semantius, then ALTER
  EXTENSION ${name} UPDATE and CALL ${S}.migrate()*.
  An older installer meets this after a restore onto a server whose extension
  files are older than the dump's.
- **It cannot be brought to this build's schema**: it recorded a run-once file
  with a value other than this build's, or it recorded a file this build does
  not have with a ts no later than this build's newest. A run-once file never
  runs again, so such a database would never get the schema this build's
  files create. The message ends with *this database cannot be updated;
  replace the database with a fresh install*: install this version into a new
  database and move the data across.

A row whose checksum is NULL is never refused. \`${S}.pending()\` does not
run these checks, so on a refused database it still lists the files that are
due, and \`${S}.status()\` lists the refused run-once files in
\`changed_versions\`.

### A re-release of the same version

A re-release keeps the version number, and there is no update path from a
version to itself, so \`ALTER EXTENSION ... UPDATE\` leaves the installer as
it was. Install the re-released files on the server, then:

\`\`\`sql
DROP EXTENSION ${name};
CREATE EXTENSION ${name};
CALL ${S}.migrate();
\`\`\`

\`DROP EXTENSION\` removes only the installer (see Uninstall), so the data
stays, and \`migrate()\` then applies what the re-release changed, or refuses
the database as above.

## Functions

| Function | Purpose |
|---|---|
| \`CALL ${S}.migrate()\` | Applies the bundled migrations that are due. Superuser only, one transaction per file, fails at once while another migration runs. |
| \`${S}.pending()\` | Bundled migrations that are due by the run rules above. Works before the first migrate(), and does not run migrate()'s refusal checks. |
| \`${S}.version()\` | Version of the installed bundle (the installer, not the installed schema). |
| \`${S}.status()\` | Applied/pending counts, unknown migrations (ledger rows this bundle does not have, among them those of apps the CLI deployed), run-once migrations recorded with a value other than this bundle's, ownership and default-ACL drift, and whether \`jwt_aud\` is set. |

\`\\dx\` shows the *installer's* version, which is not necessarily the state of
the installed schema; \`${S}.status()\` is the authority.

## Backup and restore

Backup is a plain dump and restore is a single pass. No flags, no environment
variables, no ordering rules:

\`\`\`sh
pg_dump -Fc -d appdb -f appdb.dump          # as a superuser or a BYPASSRLS role
createdb -T template0 -E UTF8 newdb
pg_restore -d newdb appdb.dump              # one pass, same cluster or a fresh one
psql -d newdb -c "ALTER DATABASE newdb SET timezone = 'UTC';"
psql -d newdb -c "ALTER DATABASE newdb SET intervalstyle = 'iso_8601';"
\`\`\`

\`-Fp\` piped to psql, \`-j\` and \`-1\` all work too. Facts worth knowing:

- Restore into an **empty** database. Do not run \`migrate()\` first: the dump's
  own \`CREATE EXTENSION\` recreates the roles and functions.
- Restore onto a server whose extension files are the dump's version or
  **newer**. The dump's \`CREATE EXTENSION\` names no version, so it installs
  the server's default version, and an older installer's \`migrate()\` refuses
  the restored database as one a newer build migrated.
- The two \`ALTER DATABASE\` statements give the new database the
  \`timezone\` and \`intervalstyle\` that \`migrate()\` set. \`pg_dump\` and
  \`pg_restore\` carry them only with \`--create\`, and \`get_userinfo()\`
  refuses a session without them (90011).
- Restore as a superuser **named like the installing one** (\`postgres\` in the
  shipped images) and **not** with \`--no-owner\`. A differently named superuser
  still gets working data. On a cluster that has no role of the installer's
  name, the schemas and event triggers stay owned by the restorer and the
  installer's default-privilege entries are lost. Semantius's own \`rbac\`
  functions do not depend on them: each one the request role may run is
  granted to it with its definition. A function created directly in \`rbac\`
  gets EXECUTE for the request role from the default-privilege entries of
  \`rbac\` only when the role they name, the installing role or
  \`semantius_owner\`, creates it; one that another role creates, the restorer
  included, is PUBLIC-executable, and so executable by the request role, until
  it is revoked from PUBLIC, and then only its owner and superusers can run it.
  \`${S}.status()\` reports \`default_acls_ok\`, which tests only that the role
  calling it has a default-privilege entry, in any schema.
- On a **fresh cluster** the four roles are recreated by the dump's
  \`CREATE EXTENSION\`, but they are NOLOGIN and without passwords: rerun your
  deployment's login step.
- If the extension files are **absent** on the target server, the dump's
  \`CREATE EXTENSION\` and \`COMMENT ON EXTENSION\` fail and everything else
  restores, so the database still works. On a fresh cluster the four roles are
  then missing too: create them first (\`pg_dumpall --globals-only\`).
- A dump taken **after** \`DROP EXTENSION\` carries no \`CREATE EXTENSION\`, so
  the same rule applies.
- UTF8 databases only. LATIN1 and SQL_ASCII are refused at install time.

## Uninstall

\`DROP EXTENSION ${name}\` removes the \`${S}\` schema and its functions and
**nothing else** - never CASCADE, never any data. To remove Semantius
completely, in this order (step 3 **deletes all data**):

\`\`\`sql
DROP EXTENSION ${name};
DROP EVENT TRIGGER track_ddl_changes, track_ddl_drops, pgrst_ddl_watch, pgrst_drop_watch;
DROP OWNED BY semantius_owner CASCADE;      -- deletes all Semantius data
DROP SCHEMA IF EXISTS common, rbac, audit, pgmq CASCADE;
DROP TABLE IF EXISTS public._versions;
DROP OWNED BY semantius_user, authenticated, semantius_authenticator, semantius_anonymous;
-- only if no other database in this cluster uses them:
DROP ROLE semantius_user, authenticated, semantius_authenticator, semantius_anonymous, semantius_owner;
\`\`\`

The event triggers go first because they fire on every drop below them. The
recipe leaves \`pgcrypto\` installed, in the schema \`extensions\`, and keeps the \`timezone\` and
\`intervalstyle\` settings \`migrate()\` gave the database.

## Roles

Created by \`CREATE EXTENSION\` (cluster-wide, never dropped with it). All four
are NOLOGIN and passwordless; grant LOGIN and a password per environment to the
roles your deployment logs in as, never to \`semantius_owner\`, which
\`CREATE EXTENSION\` and \`ALTER EXTENSION ... UPDATE\` refuse once it can log in.

| Role | Purpose |
|---|---|
| \`semantius_owner\` | Owns the core objects; the identity the SECURITY DEFINER data dictionary code runs as. NOLOGIN NOSUPERUSER NOINHERIT BYPASSRLS. |
| \`semantius_user\` | The request role. Subject to RLS. No default access to tables in \`public\`; the data dictionary grants each table it creates or adopts. |
| \`authenticated\` | Holds \`semantius_user\`; what an authenticated session acts as. |
| \`semantius_authenticator\` | Session-mode login role; NOINHERIT, can only \`SET ROLE authenticated\`. |

An existing role is verified rather than adopted: if one of these already
exists with unexpected attributes, or \`semantius_owner\` already has members,
the install refuses.

## Session settings the caller controls

\`migrate()\` pins \`search_path\`, \`standard_conforming_strings\` and
\`check_function_bodies\`, and forces \`session_replication_role = origin\`,
before every file, so an unusual session cannot change what gets installed. It
still fails, by design, under \`default_transaction_read_only\`, a
\`statement_timeout\` shorter than the install, or a \`lock_timeout\` shorter
than a lock wait the install meets.

## Runtime configuration

The code reads these settings from the session:

| Setting | Set by |
|---|---|
| \`request.jwt.claims\` | PostgREST or your app tier, per request |
| \`request.jwt.claim.sub\`, \`request.jwt.claim.email\`, \`request.jwt.claim.role\`, \`request.jwt.claim.roles\`, \`request.jwt.claim.name\`, \`request.jwt.claim.given_name\`, \`request.jwt.claim.family_name\`, \`request.jwt.claim.aud\`, \`request.jwt.claim.iss\`, \`request.jwt.claim.tid\`, \`request.jwt.claim.oid\`, \`request.jwt.claim.semantius_admin\` | the same, one GUC per claim (Neon/Supabase style); \`rbac.uid()\` also writes them, per transaction, when it fans out \`request.jwt.claims\` and when it sets the \`role\` and \`sub\` it resolved |
| \`app.oauth_scopes\` | your app tier, to confine a session to the permissions a scope list names and everything they include; unset or empty means no confinement |
| \`app.current_user_id\`, \`app.user_permissions\`, \`app.oauth_scopes_expanded\`, \`app.oauth_scopes_expanded_for\`, \`app.current_external_id\`, \`app.context_initialized\`, \`app.current_role_ids\`, \`app.bumping_module_version\`, \`app.bearer_cache_notice\` | the RBAC code and the module-version triggers, per transaction |
| \`app.row_move\`, \`app.row_move_secret\`, \`app.select_rule_warned\` | the generated \`select_rule\` predicates and the \`zz_row_move\` triggers of an entity with a \`select_rule\`, per transaction |
| \`dd.table_rename\` | the data dictionary, during a table rename |
| \`semantius.notice_level\` | \`ensure_entities()\`, per transaction, to keep the caller's \`client_min_messages\` for its NOTICEs: the data dictionary code runs \`SET LOCAL client_min_messages = WARNING\` to silence the notices of the DDL it runs, and that lasts to the end of the transaction |

DDL emits \`NOTIFY pgrst, 'reload schema'\` so PostgREST reloads its cache, and
the audit event triggers record both DDL and drops in
\`public.audit_ddl_logs\`.

One row of \`public._settings\` is worth setting deliberately. \`jwt_aud\`
pins the audience \`rbac.uid()\` accepts: with the row present and non-empty, a
token whose \`aud\` claim does not carry that value is rejected with 42501;
without it the audience is not checked at all and any token from the trusted
issuer is accepted. That is the same default Neon applies when a provider's audience is
left blank, and it is a real choice rather than an oversight - set the row when
more than one audience is minted from your issuer.
\`${S}.status().jwt_aud_set\` reports whether it is set. The trust model this
sits inside is in \`SECURITY.md\`, under "Session mode trusts the application
tier".

A token from Microsoft Entra ID is identified by its \`iss\` claim
(\`login.microsoftonline.com/<tenant>/v2.0\`, \`sts.windows.net/<tenant>/\` or
\`<name>.ciamlogin.com/<tenant>/v2.0\`), and its user is \`entra.<tid>.<oid>\`, not its
\`sub\`: Entra issues a different \`sub\` to every app registration, so two
clients of one database would otherwise see the same person as two users.
\`users.external_id\` holds that value, so a user created ahead of time must
be given it. An app tier that sets the per-claim GUCs instead of
\`request.jwt.claims\` must set \`iss\`, \`tid\` and \`oid\` too.

## Errors

| SQLSTATE | Message |
|---|---|
| - | \`permission denied to create extension "${name}"\` / \`Must be superuser to create this extension\` |
| - | \`extension "${name}" must be installed in schema "public"\` |
| 42501 | \`permission denied for schema ${S}\` |
| 42501 | \`${S}.migrate() must be run by a superuser (current_user is ...)\` |
| 55000 | \`${name} requires a UTF8 database\` |
| 55000 | \`the pgmq extension is installed; ${name} vendors its own pgmq schema\` |
| 55000 | \`pgcrypto must be installed in schema extensions, not in <schema>\` |
| 55000 | \`existing role <role> has unexpected attributes\` |
| 55000 | \`existing role semantius_owner already has members\` |
| 55000 | \`${S}.migrate() cannot run inside a CREATE/ALTER EXTENSION script\` |
| 55000 | \`_core in this database contains <file> from a newer pg_semantius build (<ts>); this runner's newest is <ts>; use a newer pg_semantius, then ALTER EXTENSION ${name} UPDATE and CALL ${S}.migrate()\` |
| 55000 | \`run-once migration <file> in this database differs from this version: this database cannot be updated; replace the database with a fresh install\` |
| 55000 | \`migration <file> in this database is not part of this version: this database cannot be updated; replace the database with a fresh install\` |
| 55P03 | \`another migration is running\` |
| 2D000 | \`invalid transaction termination\` (\`CALL ${S}.migrate()\` inside a transaction block) |
| P0001 | \`migration <app>.<file> failed: <message> (SQLSTATE <code>)\` |

## Requirements

PostgreSQL 18 (the only tested version), a UTF8 database, and superuser rights
with the \`BYPASSRLS\` attribute to install. Security model and reporting: see
\`SECURITY.md\` in this archive.
`;
}

/** Human-readable byte size. */
function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

/**
 * Splits SQL into top-level statements, ignoring semicolons inside comments,
 * single-quoted literals and dollar-quoted bodies (removed spans become a
 * space, so statement boundaries survive).
 *
 * A naive scan cannot tell a standalone `SET search_path = ...` from the
 * identically spelled ATTRIBUTE CLAUSE of a CREATE FUNCTION, which these
 * migrations write at column 0 (0140_dd_schema.sql, 0180_managed_enable.sql,
 * 0340_queue.sql, ...).
 */
function topLevelStatements(sql: string): string[] {
  let out = "";
  let i = 0;
  while (i < sql.length) {
    const two = sql.slice(i, i + 2);
    if (two === "--") {
      const nl = sql.indexOf("\n", i);
      i = nl === -1 ? sql.length : nl;
      out += " ";
      continue;
    }
    if (two === "/*") {
      let depth = 1;
      let j = i + 2;
      while (j < sql.length && depth > 0) {
        if (sql.slice(j, j + 2) === "/*") {
          depth++;
          j += 2;
        } else if (sql.slice(j, j + 2) === "*/") {
          depth--;
          j += 2;
        } else j++;
      }
      i = j;
      out += " ";
      continue;
    }
    if (sql[i] === "'") {
      let j = i + 1;
      while (j < sql.length) {
        if (sql[j] === "'" && sql[j + 1] === "'") j += 2;
        else if (sql[j] === "'") {
          j++;
          break;
        } else j++;
      }
      i = j;
      out += " ";
      continue;
    }
    const dollar = /^\$([A-Za-z_][A-Za-z0-9_]*)?\$/.exec(sql.slice(i));
    if (dollar) {
      const tag = dollar[0];
      const end = sql.indexOf(tag, i + tag.length);
      i = end === -1 ? sql.length : end + tag.length;
      out += " ";
      continue;
    }
    out += sql[i];
    i++;
  }
  return out.split(";").map((x) => x.trim()).filter((x) => x.length > 0);
}

/**
 * Refuses constructs that the CLI runner accepts but migrate() cannot run
 * safely. migrate() gives every file its own transaction too, but all files run
 * in ONE session and through EXECUTE inside a procedure:
 *   - a top-level SET/RESET would leak into every later file of the session
 *     (SET LOCAL is fine: it ends with the file's transaction);
 *   - transaction control inside EXECUTE would break the per-file commit;
 *   - CREATE INDEX CONCURRENTLY and COPY ... FROM STDIN cannot run there.
 * None of these exist today; the lint keeps it that way. `.jsonc` files are
 * not linted: they run as one generated SELECT.
 */
function lintMigration(label: string, content: string): void {
  const banned =
    /^(SET\s+(?!LOCAL\b)|RESET\b|BEGIN\b|COMMIT\b|ROLLBACK\b|START\s+TRANSACTION|SAVEPOINT\b|CREATE\s+INDEX\s+CONCURRENTLY|COPY\b[\s\S]*\bFROM\s+STDIN)/i;
  for (const statement of topLevelStatements(content)) {
    if (banned.test(statement)) {
      console.error(
        `Migration lint failed in ${label}: ${
          statement.replace(/\s+/g, " ").slice(0, 80)
        }`,
      );
      console.error(
        "migrate() applies every migration in one session through EXECUTE, " +
          "so this would affect the files that follow it or cannot run there.",
      );
      Deno.exit(1);
    }
  }
}

/**
 * Every dollar tag the installer emits must be absent from every migration
 * body, or an embedded migration would terminate its own EXECUTE early and the
 * script would fail in a way that is very hard to read.
 */
function assertNoTagCollisions(
  migs: { app: string; name: string; content: string }[],
): void {
  // JSONC_TAG quotes the text of every `.jsonc` file inside its EXECUTE.
  const tags = [OUTER_TAG, JSONC_TAG, ...migs.map(migrationTag)];
  for (const m of migs) {
    for (const tag of tags) {
      if (m.content.includes(tag)) {
        console.error(
          `Dollar tag ${tag} occurs inside ${m.app}/${m.name}; it cannot be ` +
            "used to quote the embedded migration.",
        );
        Deno.exit(1);
      }
    }
  }
}

/**
 * Renders the whole extension script: roles, schema, and the functions.
 *
 * `upgrade` omits `CREATE SCHEMA` (it already exists), replaces migrate() with
 * CREATE OR REPLACE, and drops pending(), version() and status() before
 * creating them again. CREATE OR REPLACE cannot change a function's result
 * type, so the first release that changes status()'s columns would otherwise
 * fail `ALTER EXTENSION ... UPDATE` with 42P13. Dropping a member inside its
 * own extension's script is allowed, and the CREATE that follows makes the new
 * function a member again. The cost: an EXECUTE grant someone added on one of
 * the three directly does not survive an upgrade. They are superuser-only by
 * design, and the schema grants no USAGE, so no supported setup has one.
 *
 * Exported for `extension_test.ts`, which pins the drop-before-create order.
 */
export function renderInstaller(
  name: string,
  migs: {
    app: string;
    name: string;
    content: string;
    /** What EXECUTE runs: the file, or the ensure_entities() call of a `.jsonc`. */
    processed: string;
    /** The file's value, as `_versions.checksum` records it. */
    checksum: string;
  }[],
  opts: { upgrade: boolean },
): string {
  const S = INSTALLER_SCHEMA;
  const orReplace = opts.upgrade ? "CREATE OR REPLACE" : "CREATE";
  const names = migs.map((m) => `${m.app}.${m.name}`);

  // Runs inside the ledger block below, whose handler releases the lock, so a
  // refusal leaves the lock free and nothing changed.
  const versionCheck = versionCheckSql(
    migs.filter((m) => m.app === "_core").map((m) => ({
      name: m.name,
      value: m.checksum,
      once: isOnce(m.name),
    })),
    {
      unlock: false,
      newerAdvice:
        `, then ALTER EXTENSION ${name} UPDATE and CALL ${S}.migrate()`,
    },
  );

  // One block per file, in run order, each followed by COMMIT. The session
  // settings are set again before every file because set_config(..., true)
  // ends with the transaction, and a procedure that commits cannot carry SET
  // clauses. The EXCEPTION block is the file's subtransaction: a failure rolls
  // back only that file, records the error, and lets the 9900 files run before
  // it is raised (the same rule as executeMigrations() in @semantius/core).
  // SET CONSTRAINTS ALL IMMEDIATE moves the deferred-constraint checks from
  // the COMMIT, where no handler could catch them, into the block.
  let prevApp: string | undefined;
  const steps = migs.map((m) => {
    const tag = migrationTag(m);
    const versionName = escapeSqlLiteral(`${m.app}.${m.name}`);
    const due = isOnce(m.name)
      ? `NOT v_found`
      : `(NOT v_found OR v_sum IS DISTINCT FROM '${m.checksum}')`;
    const condition = isFinal(m.name)
      ? `v_ran OR (v_failed_file IS NULL AND ${due})`
      : `v_failed_file IS NULL AND ${due}`;
    const appStart = m.app === prevApp ? "" : `
  -- App ${m.app}: v_ran records whether any of its files ran in this pass.
  v_ran := false;
`;
    prevApp = m.app;
    return `${appStart}
  -- ${m.app}.${m.name}
  PERFORM pg_catalog.set_config('search_path', 'public', true);
  PERFORM pg_catalog.set_config('standard_conforming_strings', 'on', true);
  PERFORM pg_catalog.set_config('check_function_bodies', 'on', true);
  PERFORM pg_catalog.set_config('session_replication_role', 'origin', true);
  BEGIN
    SELECT v.checksum INTO v_sum FROM public._versions v WHERE v.name = '${versionName}';
    v_found := FOUND;
    IF ${condition} THEN
      v_ran := true;
      RAISE NOTICE '${name}: applying ${versionName}';
      EXECUTE ${tag}${m.processed}${tag};
      SET CONSTRAINTS ALL IMMEDIATE;
      INSERT INTO public._versions (name, checksum)
        VALUES ('${versionName}', '${m.checksum}')
        ON CONFLICT (name) DO UPDATE
        SET checksum = EXCLUDED.checksum, created_at = CURRENT_TIMESTAMP;
      v_applied := v_applied + 1;
    ELSE
      v_skipped := v_skipped + 1;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    -- Without this the whole embedded migration is reported as CONTEXT.
    GET STACKED DIAGNOSTICS
      v_state  = RETURNED_SQLSTATE,
      v_msg    = MESSAGE_TEXT,
      v_detail = PG_EXCEPTION_DETAIL,
      v_hint   = PG_EXCEPTION_HINT,
      v_ctx    = PG_EXCEPTION_CONTEXT;
    IF v_failed_file IS NULL THEN
      v_failed_file := '${versionName}';
      v_fail_state := v_state;
      v_fail_msg := v_msg;
      v_fail_detail := coalesce(v_detail, '');
      v_fail_hint := coalesce(nullif(v_hint, ''), 'at: ' ||
                     split_part(coalesce(v_ctx, ''), E'\\n', 1));
    ELSE
      v_also := v_also || format(E'\\n%s also failed afterwards: %s (SQLSTATE %s)',
                                 '${versionName}', v_msg, v_state);
    END IF;
  END;
  COMMIT;
`;
  }).join("");

  // What pending() and status() decide from: every file with its value and
  // its run rule, in run order.
  const fileList = JSON.stringify(
    migs.map((m) => ({
      app: m.app,
      name: `${m.app}.${m.name}`,
      checksum: m.checksum,
      once: isOnce(m.name),
      final: isFinal(m.name),
    })),
  ).replace(/'/g, "''");

  // The full install renders this as the empty line it has always had, so the
  // install script does not change when only the upgrade path does.
  const readOnlyDrops = opts.upgrade
    ? `-- The read-only functions are dropped and created again below: CREATE OR
-- REPLACE cannot change a function's result type, so a release that changes
-- status()'s columns would fail here otherwise. An EXECUTE grant added on one
-- of them directly does not survive the upgrade.
DROP FUNCTION IF EXISTS ${S}.status();
DROP FUNCTION IF EXISTS ${S}.pending();
DROP FUNCTION IF EXISTS ${S}.version();
`
    : "";

  return `-- =====================================================
-- Thin installer. This script creates ONLY cluster roles, the ${S} schema
-- and its functions and procedure. The core relations, their triggers, policies and seed
-- rows are created by ${S}.migrate(), which runs OUTSIDE any extension
-- script, so none of them becomes an extension member. That is what makes a
-- plain pg_dump / single-pass pg_restore work and DROP EXTENSION harmless.
-- =====================================================

-- 1. Database encoding. The control file's encoding = 'UTF8' rejects LATIN1,
--    but a SQL_ASCII database would accept raw bytes, so check explicitly.
DO $pgsem_encoding$
BEGIN
  IF (SELECT pg_catalog.pg_encoding_to_char(encoding)
        FROM pg_catalog.pg_database WHERE datname = current_database())
     <> 'UTF8' THEN
    RAISE EXCEPTION '${name} requires a UTF8 database (this one is %)',
      (SELECT pg_catalog.pg_encoding_to_char(encoding)
         FROM pg_catalog.pg_database WHERE datname = current_database())
      USING ERRCODE = '55000',
            HINT = 'createdb -T template0 -E UTF8';
  END IF;
END
$pgsem_encoding$;

-- 2. Cluster roles. Roles are shared objects: never extension members, never
--    dropped by DROP EXTENSION. They are created here so that the
--    CREATE EXTENSION inside a RESTORED DUMP provisions them before the dump's
--    own GRANT / CREATE POLICY / OWNER TO statements run.
--
--    An existing role is VERIFIED, not adopted: otherwise a CREATEROLE user
--    could pre-create semantius_owner with itself as a member and would own
--    every core table after a restore.
DO $pgsem_roles$
DECLARE
  r pg_catalog.pg_roles%ROWTYPE;
BEGIN
  SELECT * INTO r FROM pg_catalog.pg_roles WHERE rolname = 'semantius_owner';
  IF NOT FOUND THEN
    CREATE ROLE semantius_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
      NOREPLICATION NOINHERIT BYPASSRLS;
    COMMENT ON ROLE semantius_owner IS
      'Owner of the Semantius core objects and the role its SECURITY DEFINER data dictionary code runs as.';
  ELSE
    IF r.rolsuper OR r.rolcanlogin OR r.rolcreaterole OR r.rolcreatedb
       OR r.rolreplication OR r.rolinherit OR NOT r.rolbypassrls THEN
      RAISE EXCEPTION 'existing role semantius_owner has unexpected attributes'
        USING ERRCODE = '55000',
              DETAIL = 'expected NOSUPERUSER NOLOGIN NOCREATEROLE NOCREATEDB NOREPLICATION NOINHERIT BYPASSRLS',
              HINT = 'DROP ROLE semantius_owner, or fix it with ALTER ROLE, then retry';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members m
                WHERE m.roleid = r.oid) THEN
      RAISE EXCEPTION 'existing role semantius_owner already has members'
        USING ERRCODE = '55000',
              DETAIL = 'a member of semantius_owner would own every Semantius object after a restore',
              HINT = 'REVOKE semantius_owner FROM the listed roles, then retry';
    END IF;
  END IF;

  -- The other three may legitimately have LOGIN (pgdocker/init/10-roles.sql
  -- relies on it), but never superuser or BYPASSRLS.
  FOREACH r.rolname IN ARRAY ARRAY['authenticated', 'semantius_user', 'semantius_authenticator']
  LOOP
    SELECT * INTO r FROM pg_catalog.pg_roles WHERE rolname = r.rolname;
    IF FOUND AND (r.rolsuper OR r.rolbypassrls OR r.rolcreaterole
                  OR r.rolcreatedb OR r.rolreplication) THEN
      RAISE EXCEPTION 'existing role % has unexpected attributes', r.rolname
        USING ERRCODE = '55000',
              DETAIL = 'expected NOSUPERUSER NOBYPASSRLS NOCREATEROLE NOCREATEDB NOREPLICATION';
    END IF;
  END LOOP;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'semantius_user') THEN
    CREATE ROLE semantius_user INHERIT NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members m
                  JOIN pg_catalog.pg_roles g ON g.oid = m.roleid
                  JOIN pg_catalog.pg_roles n ON n.oid = m.member
                 WHERE g.rolname = 'semantius_user' AND n.rolname = 'authenticated') THEN
    GRANT semantius_user TO authenticated;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'semantius_authenticator') THEN
    CREATE ROLE semantius_authenticator NOLOGIN NOSUPERUSER NOINHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members m
                  JOIN pg_catalog.pg_roles g ON g.oid = m.roleid
                  JOIN pg_catalog.pg_roles n ON n.oid = m.member
                 WHERE g.rolname = 'authenticated' AND n.rolname = 'semantius_authenticator') THEN
    GRANT authenticated TO semantius_authenticator WITH INHERIT FALSE, SET TRUE;
  END IF;
END
$pgsem_roles$;
${
    opts.upgrade ? "" : `
-- 3. The one schema this extension owns: a member, dropped with the extension.
--    NOT via the control file's \`schema\` parameter, which would create a
--    NON-member schema that survives DROP EXTENSION. No GRANT USAGE: only
--    superusers call these functions.
CREATE SCHEMA ${S};
COMMENT ON SCHEMA ${S} IS
  'Installer for the ${name} extension. Holds migrate()/pending()/version()/status(); no data.';
`
  }
${readOnlyDrops}
-- 4. The installer, a PROCEDURE so it can commit after every file. Not
--    SECURITY DEFINER: current_user, session_user and the superuser check
--    must be the CALLER's, which 0010_core.sql, 0100_rbac_rls.sql and
--    9900_owner_hardening.sql rely on. It pins the
--    settings the migrations assume with set_config() before every file
--    (a procedure that commits cannot have SET clauses), so a hostile or
--    merely unusual session cannot change what gets installed.
${
    opts.upgrade
      ? `DROP FUNCTION IF EXISTS ${S}.migrate();\n`
      : ""
  }${orReplace} PROCEDURE ${S}.migrate(INOUT summary jsonb DEFAULT NULL)
LANGUAGE plpgsql
AS ${OUTER_TAG}
DECLARE
  v_applied int := 0;
  v_skipped int := 0;
  v_start   timestamptz := clock_timestamp();
  v_state text; v_msg text; v_detail text; v_hint text; v_ctx text;
  v_bad   text;
  v_sum   text;
  v_found boolean;
  v_ran   boolean := false;
  v_failed_file text;
  v_fail_state text; v_fail_msg text; v_fail_detail text; v_fail_hint text;
  v_also  text := '';
  v_check_table text;
  v_check_next  text;
BEGIN
  PERFORM pg_catalog.set_config('search_path', 'public', true);

  IF NOT (SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user) THEN
    RAISE EXCEPTION '${S}.migrate() must be run by a superuser (current_user is %)', current_user
      USING ERRCODE = '42501';
  END IF;

  IF (SELECT pg_catalog.pg_encoding_to_char(encoding)
        FROM pg_catalog.pg_database WHERE datname = current_database()) <> 'UTF8' THEN
    RAISE EXCEPTION '${name} requires a UTF8 database' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pgmq') THEN
    RAISE EXCEPTION 'the pgmq extension is installed; ${name} vendors its own pgmq schema and would overwrite it'
      USING ERRCODE = '55000',
            HINT = 'DROP EXTENSION pgmq, or install into a different database';
  END IF;

  -- Refuse to run inside an extension script: everything created below would
  -- become a member of whatever extension is being created, which is exactly
  -- what this design exists to avoid.
  --
  -- The probe distinguishes the two cases by which error it raises. OUTSIDE a
  -- script pg_extension_config_dump() raises feature_not_supported (0A000).
  -- INSIDE one it gets far enough to complain that pg_class is not a member of
  -- the extension being created - a different, PostgreSQL-worded error. Catch
  -- both and decide from the flag, so the caller always sees this function's
  -- own message rather than a confusing one about pg_class.
  DECLARE
    v_in_extension_script boolean := true;
  BEGIN
    BEGIN
      PERFORM pg_catalog.pg_extension_config_dump('pg_catalog.pg_class'::regclass, '');
    EXCEPTION
      WHEN feature_not_supported THEN v_in_extension_script := false;
      WHEN OTHERS THEN v_in_extension_script := true;
    END;
    IF v_in_extension_script THEN
      RAISE EXCEPTION '${S}.migrate() cannot run inside a CREATE/ALTER EXTENSION script'
        USING ERRCODE = '55000',
              DETAIL = 'everything it creates would become a member of that extension',
              HINT = 'Run it as its own statement after CREATE EXTENSION';
    END IF;
  END;

  -- The first COMMIT comes before the lock is taken. CALL inside a transaction
  -- block (BEGIN; CALL ...; or psql -1) cannot commit, and PostgreSQL raises
  -- 2D000 right here, with nothing locked or written.
  COMMIT;

  -- One migration at a time, across the CLI runner, this procedure and the
  -- provisioners (same key everywhere). A SESSION lock, because a transaction
  -- lock would end with the first per-file COMMIT. Fail at once rather than
  -- queue: a queued run would start on a half-finished first pass.
  IF NOT pg_catalog.pg_try_advisory_lock(pg_catalog.hashtext('migrate')) THEN
    RAISE EXCEPTION 'another migration is running'
      USING ERRCODE = '55P03',
            HINT = 'wait for it to finish, then CALL ${S}.migrate() again';
  END IF;

  -- Same ledger the CLI runner uses, so either path recognizes the other's work.
  BEGIN
    PERFORM pg_catalog.set_config('search_path', 'public', true);
${getVersionsTableSql().split("\n").map((l) => (l ? "    " + l : l)).join("\n")}
    -- Refuse a database this bundle must not update, before the first file:
    -- a newer bundle migrated it, or it cannot reach this bundle's schema.
    -- The handler below releases the lock, and nothing has changed.
${(versionCheck + ";").split("\n").map((l) => (l ? "    " + l : l)).join("\n")}
  EXCEPTION WHEN OTHERS THEN
    PERFORM pg_catalog.pg_advisory_unlock(pg_catalog.hashtext('migrate'));
    RAISE;
  END;
  COMMIT;
${steps}
  PERFORM pg_catalog.set_config('search_path', 'public', true);

  IF v_failed_file IS NOT NULL THEN
    PERFORM pg_catalog.pg_advisory_unlock(pg_catalog.hashtext('migrate'));
    RAISE EXCEPTION 'migration % failed: % (SQLSTATE %)',
          v_failed_file, v_fail_msg, v_fail_state
      USING DETAIL = v_fail_detail || v_also,
            HINT   = v_fail_hint;
  END IF;

  -- The required checks fields do not have yet, one table per transaction, so that
  -- locks never pile up across tables on a live database. See
  -- dd_install_missing_checks in 0180_managed_enable.sql. The COMMIT sits outside the
  -- block because a block with an EXCEPTION clause cannot commit.
  LOOP
    PERFORM pg_catalog.set_config('search_path', 'public', true);
    PERFORM pg_catalog.set_config('standard_conforming_strings', 'on', true);
    PERFORM pg_catalog.set_config('check_function_bodies', 'on', true);
    PERFORM pg_catalog.set_config('session_replication_role', 'origin', true);
    BEGIN
      SELECT c.p_table INTO v_check_next FROM common.dd_install_missing_checks(v_check_table) c;
    EXCEPTION WHEN OTHERS THEN
      PERFORM pg_catalog.pg_advisory_unlock(pg_catalog.hashtext('migrate'));
      RAISE;
    END;
    COMMIT;
    EXIT WHEN v_check_next IS NULL;
    v_check_table := v_check_next;
  END LOOP;

  BEGIN
    -- Nothing the migrations created may belong to an extension.
    SELECT string_agg(DISTINCT e.extname, ', ') INTO v_bad
      FROM pg_depend d
      JOIN pg_extension e ON e.oid = d.refobjid
      JOIN pg_class c ON c.oid = d.objid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE d.refclassid = 'pg_extension'::regclass
       AND d.deptype = 'e'
       AND n.nspname IN (${CORE_SCHEMAS.map((x) => `'${x}'`).join(", ")})
       AND e.extname NOT IN (${
    MEMBERSHIP_ALLOWLIST.map((x) => `'${x}'`).join(", ")
  });
    IF v_bad IS NOT NULL THEN
      RAISE EXCEPTION 'core objects became members of extension(s): %', v_bad
        USING ERRCODE = '55000',
              DETAIL = 'they would be dropped with that extension and skipped by pg_dump';
    END IF;
  EXCEPTION WHEN OTHERS THEN
    PERFORM pg_catalog.pg_advisory_unlock(pg_catalog.hashtext('migrate'));
    RAISE;
  END;

  NOTIFY pgrst, 'reload schema';
  PERFORM pg_catalog.pg_advisory_unlock(pg_catalog.hashtext('migrate'));

  RAISE NOTICE '${name}: % applied, % skipped in %',
    v_applied, v_skipped, clock_timestamp() - v_start;
  summary := jsonb_build_object(
    'applied', v_applied,
    'skipped', v_skipped,
    'elapsed', (clock_timestamp() - v_start)::text);
END
${OUTER_TAG};

REVOKE EXECUTE ON PROCEDURE ${S}.migrate(jsonb) FROM PUBLIC;
COMMENT ON PROCEDURE ${S}.migrate(jsonb) IS
  'Applies the bundled core migrations as ordinary objects, one transaction per file: new files, changed repeatable files, and the 9900 files after any pass that ran something. Before the first file it refuses, changing nothing, a database a newer build migrated and one this bundle cannot update. Superuser only. CALL it outside a transaction block.';

-- 5. Read-only companions.
CREATE FUNCTION ${S}.pending() RETURNS SETOF text
LANGUAGE plpgsql STABLE
SET search_path = public
AS $pgsem_pending$
DECLARE
  v_files jsonb := '${fileList}'::jsonb;
  f       jsonb;
  v_app   text;
  v_ran   boolean := false;
  v_has   boolean := to_regclass('public._versions') IS NOT NULL;
  v_sum   text;
  v_found boolean;
BEGIN
  -- The files due by migrate()'s run rules: no ledger row; a repeatable file
  -- whose recorded value differs; a 9900 file after anything else of its app.
  -- Works before _versions exists (before the first migrate()). It leaves out
  -- migrate()'s refusal of a newer or a non-updatable database, so on such a
  -- database it still lists the files that are due.
  FOR f IN SELECT e FROM jsonb_array_elements(v_files) WITH ORDINALITY AS t(e, i) ORDER BY i
  LOOP
    IF v_app IS DISTINCT FROM f->>'app' THEN
      v_app := f->>'app';
      v_ran := false;
    END IF;
    v_found := false;
    v_sum := NULL;
    IF v_has THEN
      SELECT v.checksum INTO v_sum FROM public._versions v WHERE v.name = f->>'name';
      v_found := FOUND;
    END IF;
    IF NOT v_found
       OR ((f->>'final')::boolean AND v_ran)
       OR (NOT (f->>'once')::boolean AND v_sum IS DISTINCT FROM f->>'checksum') THEN
      v_ran := true;
      RETURN NEXT f->>'name';
    END IF;
  END LOOP;
END
$pgsem_pending$;
REVOKE EXECUTE ON FUNCTION ${S}.pending() FROM PUBLIC;
COMMENT ON FUNCTION ${S}.pending() IS
  'Bundled migrations due by migrate()''s run rules: new files, changed repeatable files, and the 9900 files that follow them. It does not run migrate()''s refusal checks.';

CREATE FUNCTION ${S}.version() RETURNS text
LANGUAGE sql STABLE
SET search_path = public
AS $pgsem_version$
  SELECT extversion FROM pg_extension WHERE extname = '${
    escapeSqlLiteral(name)
  }'
$pgsem_version$;
REVOKE EXECUTE ON FUNCTION ${S}.version() FROM PUBLIC;
COMMENT ON FUNCTION ${S}.version() IS
  'Version of the installed bundle (the installer, not the installed schema).';

CREATE FUNCTION ${S}.status()
RETURNS TABLE (
  extversion        text,
  db_version        text,
  applied           int,
  pending           int,
  unknown_versions  text[],
  changed_versions  text[],
  unowned_objects   int,
  default_acls_ok   boolean,
  jwt_aud_set       boolean
)
LANGUAGE plpgsql STABLE
SET search_path = public
AS $pgsem_status$
DECLARE
  v_all text[] := ARRAY[${
    names.map((n) => `'${escapeSqlLiteral(n)}'`).join(", ")
  }];
  v_once text[] := ARRAY[${
    migs.filter((m) => isOnce(m.name))
      .map((m) => `'${escapeSqlLiteral(`${m.app}.${m.name}`)}'`)
      .join(", ")
  }]::text[];
  v_sums jsonb := '${
    JSON.stringify(
      Object.fromEntries(migs.map((m) => [`${m.app}.${m.name}`, m.checksum])),
    ).replace(/'/g, "''")
  }'::jsonb;
BEGIN
  extversion := ${S}.version();
  db_version := NULL;
  applied := 0; pending := 0;
  unknown_versions := ARRAY[]::text[];
  changed_versions := ARRAY[]::text[];

  jwt_aud_set := false;

  IF to_regclass('public._settings') IS NOT NULL THEN
    BEGIN
      SELECT s.value INTO db_version FROM public._settings s WHERE s.name = 'db_version';
    EXCEPTION WHEN OTHERS THEN
      db_version := NULL;  -- shape differs or RLS denies: not fatal for status
    END;
    -- Whether the JWT audience is pinned. rbac.uid() checks the aud claim only
    -- when this row exists, so its absence means any token from the trusted
    -- issuer is accepted; that is a deliberate default and this reports it
    -- rather than changing it.
    BEGIN
      SELECT EXISTS (SELECT 1 FROM public._settings s
                      WHERE s.name = 'jwt_aud' AND s.value <> '')
        INTO jwt_aud_set;
    EXCEPTION WHEN OTHERS THEN
      jwt_aud_set := false;  -- shape differs or RLS denies: not fatal for status
    END;
  END IF;

  IF to_regclass('public._versions') IS NOT NULL THEN
    SELECT count(*)::int INTO applied
      FROM public._versions WHERE name = ANY(v_all);
    -- Rows this bundle does not have: those of the apps the CLI deployed on
    -- top of it (nwind, a project's own), and those of a newer bundle, as
    -- after a dump restored onto an older installer.
    SELECT coalesce(array_agg(v.name ORDER BY v.name), ARRAY[]::text[])
      INTO unknown_versions
      FROM public._versions v
     WHERE v.name LIKE '%.%' AND NOT (v.name = ANY(v_all));
    -- Run-once files recorded with a value other than this bundle's (Flyway's
    -- validate): their text differed, or a build that did not stamp its
    -- values recorded them. They are not re-run, so the database keeps what
    -- the other text created, and migrate() refuses to update a database
    -- with such a _core file. A changed repeatable file is not listed here:
    -- the next migrate() runs it, and pending() already says so.
    SELECT coalesce(array_agg(v.name ORDER BY v.name), ARRAY[]::text[])
      INTO changed_versions
      FROM public._versions v
     WHERE v.name = ANY(v_once)
       AND v.checksum IS NOT NULL
       AND v.checksum IS DISTINCT FROM (v_sums ->> v.name);
  END IF;
  SELECT count(*)::int INTO pending FROM ${S}.pending();

  SELECT count(*)::int INTO unowned_objects
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname IN (${CORE_SCHEMAS.map((x) => `'${x}'`).join(", ")})
     AND c.relkind IN ('r', 'p', 'S', 'v')
     AND c.relowner <> COALESCE(
           (SELECT oid FROM pg_catalog.pg_roles WHERE rolname = 'semantius_owner'),
           c.relowner);

  -- The installer's ALTER DEFAULT PRIVILEGES bind to the INSTALLING role, so a
  -- restore by a differently named superuser loses them.
  default_acls_ok := EXISTS (
    SELECT 1 FROM pg_default_acl a
      JOIN pg_catalog.pg_roles r ON r.oid = a.defaclrole
     WHERE r.rolname = current_user);

  RETURN NEXT;
END
$pgsem_status$;
REVOKE EXECUTE ON FUNCTION ${S}.status() FROM PUBLIC;
COMMENT ON FUNCTION ${S}.status() IS
  'Install health: version drift, pending, unknown or changed run-once migrations, ownership and default-ACL drift after a restore, and whether the JWT audience is pinned.';
`;
}
