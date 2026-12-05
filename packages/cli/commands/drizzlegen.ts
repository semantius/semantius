/**
 * drizzlegen command implementation
 *
 * Generates a Drizzle ORM schema from the Semantius catalog (modules -> entities
 * -> fields). Emits ONE TypeScript file per module (named by module_slug) plus an
 * index.ts barrel, covering every entity defined in the catalog. Foreign-key
 * fields (format 'reference' / 'parent') become Drizzle .references() and
 * relations() so the relational query API and Drizzle Studio's relationship view
 * both work. A multi-reference field has no column: it becomes its write column
 * <field>_set, an array of its target's key type.
 *
 * The type mapping mirrors public.format_to_data_type(), public.is_nullable()
 * and dd_id_column_ddl() from apps/_core/migrations/0160_dd_functions.sql, so
 * the generated schema matches the physical tables the catalog produces. A key
 * column is built from its entity's id_type. 64-bit integers use
 * { mode: "number" }, as PostgREST returns them: exact up to 2^53. `enum` fields become
 * text(col, { enum: [...] }) — a TEXT column typed as a literal union, matching
 * the DB's TEXT + CHECK (not a native PG enum type).
 *
 *   deno task drizzlegen                                    # -> ./drizzle/schema
 *   deno task drizzlegen --output bearer-auth-experimental/examples/drizzle/src/schema
 */

import { Client } from "@postgres";
import { join } from "@std/path";
import {
  type FkFormat,
  isFkFormat,
  multiReferenceTarget,
  referenceTarget,
} from "./reference_table.ts";

interface ModuleRecord {
  id: number;
  module_name: string;
  module_slug: string;
}

interface EntityRecord {
  table_name: string;
  module_id: number | null;
  id_column: string;
  id_type: string;
  description: string;
}

/**
 * An entry of fields.enum_values: a value, or a value with its display label and
 * optionally a description, color and icon for the UI.
 */
export type EnumEntry = string | {
  value: string;
  label: string;
  description?: string;
  color?: string;
  icon?: string;
};

export interface FieldRecord {
  table_name: string;
  field_name: string;
  format: string;
  is_pk: boolean;
  default_value: string;
  field_order: number;
  input_type: string;
  enum_values: EnumEntry[] | null;
  precision: number;
  reference_table: string;
  reference_delete_mode: string;
}

/** A resolved foreign key edge: source.fkField -> target(targetIdColumn). */
interface Fk {
  src: string;
  fkField: string;
  target: string;
  format: FkFormat;
  deleteMode: string;
}

// ---- identifier / string helpers -------------------------------------------

/** snake_case -> camelCase (e.g. user_roles -> userRoles, created_at -> createdAt). */
function camelCase(s: string): string {
  return s.replace(/_+([a-z0-9])/g, (_, c: string) => c.toUpperCase())
    .replace(/^_+/, "");
}

/** Capitalize the first character. */
function upperFirst(s: string): string {
  return s.length ? s[0].toUpperCase() + s.slice(1) : s;
}

/** Strip a trailing `_id` (FK suffix) so user_id -> user, role_id -> role. */
function stripIdSuffix(s: string): string {
  return s.replace(/_id$/, "");
}

/** Mirror of the DB module_slug trigger: lowercase, non-alnum -> _, trimmed. */
function sanitizeSlug(s: string): string {
  const r = s.toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/_+/g, "_")
    .replace(/^_+|_+$/g, "");
  return r || "module";
}

/**
 * Mirror of public.is_nullable(format), for the formats that have a column (a
 * multi-reference has none; its write column is always nullable).
 */
function isNullable(format: string): boolean {
  return format === "reference" || format === "date" || format === "date-time";
}

/**
 * Mirror of public.effective_enum_values(): the set a TEXT enum column can hold.
 * Only the value of a {value, label} entry is stored in the column.
 * Non-required enums also accept '' (the implicit empty default), so we add it
 * to keep the generated literal union in sync with the DB CHECK constraint.
 */
export function effectiveEnumValues(
  inputType: string,
  entries: EnumEntry[] | null,
): string[] | null {
  if (!entries || entries.length === 0) return null;
  const values = entries.map((e) => typeof e === "object" ? e.value : e);
  if (inputType !== "required" && !values.includes("")) return [...values, ""];
  return values;
}

// ---- column type mapping (mirror of format_to_data_type) --------------------

/**
 * The Drizzle pg-core builder function + its argument list for a field.
 *
 * `keyFormatByTable` maps an entity to the format of its key field, and a
 * reference or parent is built from THAT rather than from its own format: the
 * column has the type of the key it points at, so a reference to `users` is a
 * bigint and one to `entities` or `permissions` is text. Mirrors
 * field_data_type() in the database. A reference whose target is unknown falls
 * back to bigint, the type of an auto_increment key, as the database does.
 *
 * The key itself is built from `idType`, the entity's id_type, as
 * dd_id_column_ddl() builds the column. `modifier` carries what goes after the
 * builder call for a key: the identity, or the default of a generated key, so
 * Drizzle's insert type leaves it optional.
 */
// The kinds of jsonlogic (jsonlogic-select, jsonlogic-filter, ...) say what a
// rule is for; every one is a JSONB column like jsonlogic itself
// (format_to_data_type in 0160_dd_functions.sql).
function jsonlogicKind(format: string): string {
  return format.startsWith("jsonlogic-") ? "jsonlogic" : format;
}

export function baseBuilder(
  field: FieldRecord,
  keyFormatByTable: Map<string, string>,
  idType?: string,
): { fn: string; args: string; modifier?: string } {
  const name = JSON.stringify(field.field_name);
  let f = field.format;
  const target = referenceTarget(field.reference_table ?? "");

  if (isFkFormat(f) && target && keyFormatByTable.has(target)) {
    const keyFormat = keyFormatByTable.get(target)!;
    // A key is never itself a reference, so this cannot recurse.
    f = isFkFormat(keyFormat) ? "int64" : keyFormat as FieldRecord["format"];
  }
  f = jsonlogicKind(f);

  if (field.is_pk && idType) {
    switch (idType) {
      case "auto_increment":
        return {
          fn: "bigint",
          args: `${name}, { mode: "number" }`,
          modifier: ".generatedByDefaultAsIdentity()",
        };
      case "bigint":
        return { fn: "bigint", args: `${name}, { mode: "number" }` };
      case "uuid":
        return {
          fn: "uuid",
          args: name,
          modifier: ".default(sql`common.uuid_v7()`)",
        };
      case "typeid":
      case "typenumber":
        // No column default: the a_typeid_assign or a_typenumber_assign
        // trigger fills a missing key.
        // An omitted key must reach the database as DEFAULT, which $default
        // arranges and which also makes the key optional in the insert type.
        return {
          fn: "text",
          args: name,
          modifier: ".$default(() => sql`DEFAULT`)",
        };
      // text, and computed: the generated TEXT keys of the system tables.
      default:
        return { fn: "text", args: name };
    }
  }

  switch (f) {
    case "int32":
    case "integer":
    case "rating":
      return { fn: "integer", args: name };
    case "reference":
    case "parent":
      return { fn: "bigint", args: `${name}, { mode: "number" }` };
    case "int64":
      return { fn: "bigint", args: `${name}, { mode: "number" }` };
    case "float":
      return { fn: "real", args: name };
    case "double":
      return { fn: "doublePrecision", args: name };
    case "number":
      return {
        fn: "numeric",
        args: `${name}, { precision: 18, scale: ${field.precision ?? 2} }`,
      };
    case "uuid":
      return { fn: "uuid", args: name };
    case "binary":
    case "byte":
      return { fn: "bytea", args: name };
    case "date":
      return { fn: "date", args: name };
    case "time":
      return { fn: "time", args: name };
    case "date-time":
      return { fn: "timestamp", args: `${name}, { withTimezone: true }` };
    case "duration":
      return { fn: "interval", args: name };
    case "boolean":
      return { fn: "boolean", args: name };
    case "json":
    case "file":
    case "jsonlogic":
    case "object":
    case "array":
      return { fn: "jsonb", args: name };
    case "enum": {
      // Physically a TEXT column (+ CHECK in the DB); the { enum } option types
      // it as a literal union ('a' | 'b' | …) without a native PG enum type.
      // Only the field's OWN enum values may narrow it: when f came from the
      // key of a referenced enum-keyed entity, the CHECK lives on that entity's
      // table and this column is a plain text foreign key.
      const vals = f === field.format
        ? effectiveEnumValues(field.input_type, field.enum_values)
        : null;
      if (vals && vals.length) {
        const list = vals.map((v) => JSON.stringify(v)).join(", ");
        return { fn: "text", args: `${name}, { enum: [${list}] }` };
      }
      return { fn: "text", args: name };
    }
    // text and every other string-like format -> TEXT.
    default:
      return { fn: "text", args: name };
  }
}

/**
 * The builder of the write column <field>_set of a multi-reference field, whose
 * elements have the type of its target's key, as field_data_type() types them
 * in the database; bigint when the target is unknown, as the database falls
 * back to BIGINT[]. The caller adds .array(), and the column stays nullable
 * without a default: NULL in storage, and NULL means "not sent".
 */
export function multiReferenceSetBuilder(
  field: FieldRecord,
  target: string | undefined,
  keyFormatByTable: Map<string, string>,
): { fn: string; args: string } {
  const { fn, args } = baseBuilder(
    {
      ...field,
      field_name: `${field.field_name}_set`,
      format: "reference",
      is_pk: false,
      reference_table: target ?? "",
    },
    keyFormatByTable,
  );
  return { fn, args };
}

/** Best-effort default modifier, kept conservative to stay type-safe. */
export function defaultModifier(field: FieldRecord): string {
  if (field.is_pk) return "";
  if (isFkFormat(field.format)) return "";

  if (field.field_name === "created_at" || field.field_name === "updated_at") {
    return ".defaultNow()";
  }
  const v = field.default_value ?? "";
  if (v === "") return "";

  switch (jsonlogicKind(field.format)) {
    case "boolean":
      if (v === "true" || v === "false") return `.default(${v})`;
      return "";
    case "int32":
    case "int64":
    case "integer":
    case "rating":
    case "float":
    case "double":
      return /^-?\d+(\.\d+)?$/.test(v) ? `.default(${Number(v)})` : "";
    case "number":
      return /^-?\d+(\.\d+)?$/.test(v) ? `.default(${JSON.stringify(v)})` : "";
    case "date":
    case "time":
    case "date-time":
    case "json":
    case "file":
    case "jsonlogic":
    case "object":
    case "array":
      return ""; // skip non-trivial defaults
    default:
      return `.default(${JSON.stringify(v)})`; // text-like
  }
}

export async function drizzlegenCommand(
  databaseUrl: string,
  outputDir: string,
): Promise<void> {
  console.log(`Generating Drizzle schema into ${outputDir} ...`);

  const client = new Client(databaseUrl);

  try {
    await client.connect();
    console.log("Connected to database");

    const modules = (await client.queryObject<ModuleRecord>(
      "SELECT id, module_name, module_slug FROM modules ORDER BY id",
    )).rows;
    const entities = (await client.queryObject<EntityRecord>(
      "SELECT table_name, module_id, id_column, id_type, description FROM entities ORDER BY table_name COLLATE \"C\"",
    )).rows;
    // A filter field has no column: its value is the function <field>(<entity>)
    // the database generates, which is no part of the table's schema. A
    // multi-reference has none either, and stands for its write column
    // <field>_set below.
    const fields = (await client.queryObject<FieldRecord>(
      "SELECT table_name, field_name, format, is_pk, default_value, field_order, input_type, enum_values, precision, reference_table, reference_delete_mode FROM fields WHERE format <> 'filter' ORDER BY table_name COLLATE \"C\", field_order, field_name COLLATE \"C\"",
    )).rows;

    console.log(
      `Found ${modules.length} module(s), ${entities.length} entit(y/ies), ${fields.length} field(s)`,
    );

    // --- lookup maps ---------------------------------------------------------
    const slugByModuleId = new Map<number, string>();
    for (const m of modules) {
      const slug = m.module_slug && m.module_slug.trim() !== ""
        ? m.module_slug
        : sanitizeSlug(m.module_name) || `module_${m.id}`;
      slugByModuleId.set(m.id, slug);
    }

    const tableToSlug = new Map<string, string>();
    const tableToIdCol = new Map<string, string>();
    const tableToVar = new Map<string, string>();
    const idTypeByTable = new Map<string, string>();
    for (const e of entities) {
      idTypeByTable.set(e.table_name, e.id_type);
      const slug = (e.module_id != null && slugByModuleId.has(e.module_id))
        ? slugByModuleId.get(e.module_id)!
        : "unassigned";
      tableToSlug.set(e.table_name, slug);
      tableToIdCol.set(e.table_name, e.id_column);
      tableToVar.set(e.table_name, camelCase(e.table_name));
    }

    const fieldsByTable = new Map<string, FieldRecord[]>();
    for (const f of fields) {
      if (!fieldsByTable.has(f.table_name)) fieldsByTable.set(f.table_name, []);
      fieldsByTable.get(f.table_name)!.push(f);
    }

    // The format of each entity's key field, so a reference can be built with
    // the type of the key it points at.
    const keyFormatByTable = new Map<string, string>();
    for (const f of fields) {
      if (f.field_name === tableToIdCol.get(f.table_name)) {
        keyFormatByTable.set(f.table_name, f.format);
      }
    }

    // The entity each multi-reference holds keys of, read through its junction.
    const referenceTableOf = new Map(
      fields.map((f) => [`${f.table_name}.${f.field_name}`, f.reference_table] as const),
    );
    const multiTargets = new Map<string, string | undefined>();
    for (const f of fields) {
      if (f.format !== "multi-reference") continue;
      multiTargets.set(
        `${f.table_name}.${f.field_name}`,
        multiReferenceTarget(
          f.reference_table ?? "",
          (table, field) => referenceTableOf.get(`${table}.${field}`),
        ),
      );
    }

    // --- resolve foreign keys (skip dangling targets) ------------------------
    const fks: Fk[] = [];
    for (const f of fields) {
      const target = referenceTarget(f.reference_table ?? "");
      if (
        isFkFormat(f.format) && target && tableToVar.has(target) &&
        tableToVar.has(f.table_name)
      ) {
        fks.push({
          src: f.table_name,
          fkField: f.field_name,
          target,
          format: f.format,
          deleteMode: f.reference_delete_mode,
        });
      }
    }

    // --- relation field naming (deterministic, collision-disambiguated) ------
    // one-side: on the source table, named after the FK (user_id -> user).
    const oneName = new Map<string, string>(); // key: `${src}.${fkField}`
    const usedOne = new Map<string, Set<string>>(); // per src table
    for (const fk of fks) {
      const used = usedOne.get(fk.src) ?? new Set<string>();
      let name = camelCase(stripIdSuffix(fk.fkField));
      if (used.has(name)) name = camelCase(fk.fkField);
      while (used.has(name)) name = name + "Ref";
      used.add(name);
      usedOne.set(fk.src, used);
      oneName.set(`${fk.src}.${fk.fkField}`, name);
    }

    // many-side: on the target table, named after the source table; only the
    // colliding ones (same target reached by multiple FKs with the same base)
    // get an fk-derived suffix.
    const manyName = new Map<string, string>(); // key: `${src}.${fkField}`
    const baseCount = new Map<string, number>(); // `${target}|${camel(src)}`
    for (const fk of fks) {
      const k = `${fk.target}|${camelCase(fk.src)}`;
      baseCount.set(k, (baseCount.get(k) ?? 0) + 1);
    }
    const usedMany = new Map<string, Set<string>>(); // per target table
    for (const fk of fks) {
      const used = usedMany.get(fk.target) ?? new Set<string>();
      const base = camelCase(fk.src);
      let name = base;
      if ((baseCount.get(`${fk.target}|${base}`) ?? 0) > 1) {
        name = base + upperFirst(camelCase(stripIdSuffix(fk.fkField)));
      }
      while (used.has(name)) name = name + "Ref";
      used.add(name);
      usedMany.set(fk.target, used);
      manyName.set(`${fk.src}.${fk.fkField}`, name);
    }

    // --- group tables by file (module slug) ----------------------------------
    const tablesBySlug = new Map<string, string[]>();
    for (const e of entities) {
      const slug = tableToSlug.get(e.table_name)!;
      if (!tablesBySlug.has(slug)) tablesBySlug.set(slug, []);
      tablesBySlug.get(slug)!.push(e.table_name);
    }

    await Deno.mkdir(outputDir, { recursive: true });

    const slugs = [...tablesBySlug.keys()].sort();
    for (const slug of slugs) {
      const tables = tablesBySlug.get(slug)!.sort();
      const content = renderModuleFile(slug, tables, {
        tableToSlug,
        tableToIdCol,
        tableToVar,
        keyFormatByTable,
        idTypeByTable,
        fieldsByTable,
        multiTargets,
        fks,
        oneName,
        manyName,
      });
      const path = join(outputDir, `${slug}.ts`);
      await Deno.writeTextFile(path, content);
      console.log(`  wrote ${path} (${tables.length} table(s))`);
    }

    // index.ts barrel
    const indexBody =
      "// AUTO-GENERATED by `deno task drizzlegen`. Do not edit by hand.\n\n" +
      slugs.map((s) => `export * from "./${s}";`).join("\n") + "\n";
    const indexPath = join(outputDir, "index.ts");
    await Deno.writeTextFile(indexPath, indexBody);
    console.log(`  wrote ${indexPath}`);

    console.log(
      `Drizzle schema generated: ${slugs.length} module file(s) + index.ts`,
    );
  } catch (error) {
    console.error(
      "Failed to generate Drizzle schema:",
      error instanceof Error ? error.message : String(error),
    );
    Deno.exit(1);
  } finally {
    try {
      await client.end();
      console.log("Database connection closed");
    } catch (_closeError) {
      console.warn("Warning: Could not close connection properly");
    }
  }
}

interface RenderCtx {
  tableToSlug: Map<string, string>;
  tableToIdCol: Map<string, string>;
  tableToVar: Map<string, string>;
  keyFormatByTable: Map<string, string>;
  idTypeByTable: Map<string, string>;
  fieldsByTable: Map<string, FieldRecord[]>;
  multiTargets: Map<string, string | undefined>;
  fks: Fk[];
  oneName: Map<string, string>;
  manyName: Map<string, string>;
}

/** Render one module file: imports + pgTable definitions + relations(). */
function renderModuleFile(
  slug: string,
  tables: string[],
  ctx: RenderCtx,
): string {
  const pgCore = new Set<string>(["pgTable"]);
  let needRelations = false;
  let needBytea = false;
  let needAnyPgColumn = false;
  let needSql = false;
  // external table var -> set, grouped by the file (slug) it lives in
  const externalImports = new Map<string, Set<string>>();

  const addExternal = (table: string) => {
    const targetSlug = ctx.tableToSlug.get(table)!;
    if (targetSlug === slug) return;
    if (!externalImports.has(targetSlug)) {
      externalImports.set(targetSlug, new Set());
    }
    externalImports.get(targetSlug)!.add(ctx.tableToVar.get(table)!);
  };

  const tableBlocks: string[] = [];
  const relationBlocks: string[] = [];

  for (const table of tables) {
    const varName = ctx.tableToVar.get(table)!;
    const fieldList = ctx.fieldsByTable.get(table) ?? [];

    // --- columns ---
    const colLines: string[] = [];
    for (const field of fieldList) {
      if (field.format === "multi-reference") {
        const { fn, args } = multiReferenceSetBuilder(
          field,
          ctx.multiTargets.get(`${table}.${field.field_name}`),
          ctx.keyFormatByTable,
        );
        pgCore.add(fn);
        if (fn === "bytea") needBytea = true;
        colLines.push(`  ${camelCase(`${field.field_name}_set`)}: ${fn}(${args}).array(),`);
        continue;
      }
      const prop = camelCase(field.field_name);
      const { fn, args, modifier } = baseBuilder(
        field,
        ctx.keyFormatByTable,
        ctx.idTypeByTable.get(table),
      );
      pgCore.add(fn);
      if (fn === "bytea") needBytea = true;

      let expr = `${fn}(${args})`;
      if (field.is_pk) expr += ".primaryKey()";
      if (modifier) {
        expr += modifier;
        if (modifier.includes("sql`")) needSql = true;
      }

      // Foreign key as an inline .references() thunk. The `: AnyPgColumn` return
      // annotation is required so circular references (e.g. modules <-> permissions
      // <-> roles) don't trip TS inference ("implicitly has type any"); it is
      // Drizzle's documented workaround and harmless for acyclic references.
      const target = referenceTarget(field.reference_table ?? "");
      if (isFkFormat(field.format) && target && ctx.tableToVar.has(target)) {
        const targetVar = ctx.tableToVar.get(target)!;
        const targetIdProp = camelCase(ctx.tableToIdCol.get(target)!);
        addExternal(target);
        needAnyPgColumn = true;
        const onDelete = field.format === "parent"
          ? "cascade"
          : field.reference_delete_mode === "clear"
          ? "set null"
          : field.reference_delete_mode === "cascade"
          ? "cascade"
          : ""; // restrict / empty -> PG default, omit options
        const opts = onDelete ? `, { onDelete: "${onDelete}" }` : "";
        expr +=
          `.references((): AnyPgColumn => ${targetVar}.${targetIdProp}${opts})`;
      }

      if (!field.is_pk && !isNullable(field.format)) expr += ".notNull()";
      expr += defaultModifier(field);

      colLines.push(`  ${prop}: ${expr},`);
    }

    tableBlocks.push(
      `export const ${varName} = pgTable(${JSON.stringify(table)}, {\n${
        colLines.join("\n")
      }\n});`,
    );

    // --- relations (one-side from this table's FKs, many-side into it) ---
    const ones = ctx.fks.filter((fk) => fk.src === table);
    const manys = ctx.fks.filter((fk) => fk.target === table);
    if (ones.length === 0 && manys.length === 0) continue;
    needRelations = true;

    const helpers = [
      ones.length ? "one" : "",
      manys.length ? "many" : "",
    ].filter(Boolean).join(", ");

    const relLines: string[] = [];
    for (const fk of ones) {
      const targetVar = ctx.tableToVar.get(fk.target)!;
      const targetIdProp = camelCase(ctx.tableToIdCol.get(fk.target)!);
      const fkProp = camelCase(fk.fkField);
      const name = ctx.oneName.get(`${fk.src}.${fk.fkField}`)!;
      addExternal(fk.target);
      relLines.push(
        `  ${name}: one(${targetVar}, { fields: [${varName}.${fkProp}], references: [${targetVar}.${targetIdProp}], relationName: ${
          JSON.stringify(`${fk.src}_${fk.fkField}`)
        } }),`,
      );
    }
    for (const fk of manys) {
      const srcVar = ctx.tableToVar.get(fk.src)!;
      const name = ctx.manyName.get(`${fk.src}.${fk.fkField}`)!;
      addExternal(fk.src);
      relLines.push(
        `  ${name}: many(${srcVar}, { relationName: ${
          JSON.stringify(`${fk.src}_${fk.fkField}`)
        } }),`,
      );
    }

    relationBlocks.push(
      `export const ${varName}Relations = relations(${varName}, ({ ${helpers} }) => ({\n${
        relLines.join("\n")
      }\n}));`,
    );
  }

  // --- assemble imports ---
  const lines: string[] = [];
  lines.push(
    "// AUTO-GENERATED by `deno task drizzlegen`. Do not edit by hand.",
  );
  lines.push("");
  const pgCoreImports = [...pgCore].sort().join(", ");
  lines.push(`import { ${pgCoreImports} } from "drizzle-orm/pg-core";`);
  if (needAnyPgColumn) {
    lines.push(`import type { AnyPgColumn } from "drizzle-orm/pg-core";`);
  }
  const ormImports = [needRelations ? "relations" : "", needSql ? "sql" : ""]
    .filter(Boolean).join(", ");
  if (ormImports) lines.push(`import { ${ormImports} } from "drizzle-orm";`);
  for (const targetSlug of [...externalImports.keys()].sort()) {
    const vars = [...externalImports.get(targetSlug)!].sort().join(", ");
    lines.push(`import { ${vars} } from "./${targetSlug}";`);
  }
  lines.push("");

  if (needBytea) {
    lines.push(
      `const bytea = customType<{ data: Uint8Array; driverData: Uint8Array }>({ dataType() { return "bytea"; } });`,
    );
    lines.push("");
  }

  lines.push(tableBlocks.join("\n\n"));
  if (relationBlocks.length) {
    lines.push("");
    lines.push(relationBlocks.join("\n\n"));
  }
  lines.push("");

  return lines.join("\n");
}
