/**
 * kyselygen command implementation
 *
 * Generates Kysely type definitions from the Semantius catalog (modules ->
 * entities -> fields) as a SINGLE TypeScript file, following the layout of the
 * standard `kysely-codegen` tool: the helper aliases that are needed, one
 * `export interface <Table>` per table keyed by the *physical* column names
 * (snake_case — Kysely's default, matching the DB and the raw-SQL example), and
 * a final `export interface DB` mapping each physical table name to its
 * interface — the type Kysely is parameterized with (`new Kysely<DB>(…)`).
 *
 * Kysely is purely type-driven: there are no runtime table objects, only types.
 *
 * The type mapping mirrors public.format_to_data_type() / public.is_nullable()
 * (apps/_core/migrations/0160_dd_functions.sql) AND the runtime value decoding
 * the example does via node-postgres' `pg-types` (keyed by column type OID). So
 * the generated types match what a query actually returns: integers are numbers,
 * timestamps are Dates, numeric comes back as a string, jsonb as an object.
 *
 * 64-bit integers (int64 fields, and every auto_increment key and reference to
 * one) are typed `number`, as PostgREST returns them. node-postgres returns
 * int8 as a string by default, so the generated file's header tells the reader
 * to install `pg.types.setTypeParser(20, Number)`: that parser is process-wide,
 * affects every int8 column, and loses precision above 2^53 - the same limit
 * PostgREST has.
 *
 * Columns the database fills (auto_increment, uuid, typeid and typenumber keys,
 * created_at/updated_at, any field with a default) are wrapped in
 * `Generated<T>` so they are optional on insert. `enum` fields become a literal-union type ('a' | 'b' | …), matching
 * the DB's TEXT + CHECK (not a native PG enum) — with '' included for
 * non-required enums, mirroring public.effective_enum_values().
 *
 *   deno task kyselygen                                # -> ./kysely/types.ts
 *   deno task kyselygen --output bearer-auth-experimental/examples/kysely/src/types.ts
 */

import { Client } from "@postgres";
import { dirname } from "@std/path";
import {
  isFkFormat,
  multiReferenceTarget,
  referenceTarget,
} from "./reference_table.ts";

interface ModuleRecord {
  id: number;
}

interface EntityRecord {
  table_name: string;
  id_column: string;
  id_type: string;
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
  reference_table: string;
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

/** snake_case -> PascalCase, the interface name for a table (user_roles -> UserRoles). */
function pascalCase(s: string): string {
  return upperFirst(camelCase(s));
}

/** Quote an object key only if it isn't a bare JS identifier. */
function key(name: string): string {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) ? name : JSON.stringify(name);
}

/**
 * Mirror of public.is_nullable(format), for the formats that have a column (a
 * multi-reference has none; its write column is typed by multiReferenceSetType).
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

/**
 * True when the database supplies the value, so the column is optional on insert
 * and should be wrapped in Kysely's `Generated<T>`: a key the database generates
 * (id_type auto_increment, uuid, typeid or typenumber; a caller may still
 * supply one), the audit columns the database records (created_at, updated_at,
 * created_by, updated_by), and any field carrying a catalog default_value.
 */
function isGenerated(field: FieldRecord, idType?: string): boolean {
  if (field.is_pk) {
    return idType === "auto_increment" || idType === "uuid" ||
      idType === "typeid" || idType === "typenumber";
  }
  if (field.field_name === "created_at" || field.field_name === "updated_at") {
    return true; // DEFAULT now()
  }
  if (field.field_name === "created_by" || field.field_name === "updated_by") {
    return true; // recorded by the a_stamp_audit trigger
  }
  return (field.default_value ?? "") !== "";
}

// ---- column type mapping ----------------------------------------------------

/** Helper type aliases this generator may emit; only the used ones are written. */
type Alias = "Timestamp" | "Numeric" | "Json";

const ALIAS_DEFS: Record<Exclude<Alias, "Json">, string> = {
  Timestamp:
    "export type Timestamp = ColumnType<Date, Date | string, Date | string>;",
  Numeric:
    "export type Numeric = ColumnType<string, number | string, number | string>;",
};

/**
 * Header lines of the generated file: the driver setup the `number` typing of
 * 64-bit integers depends on.
 */
const INT8_NOTE = [
  "//",
  "// 64-bit integer columns (bigint keys, references to them, int64 fields) are",
  "// typed `number`, as PostgREST returns them. node-postgres returns int8 as a",
  "// string unless told otherwise, so install this once before the first query:",
  "//",
  '//   import pg from "pg";',
  "//   pg.types.setTypeParser(20, Number); // 20 = int8",
  "//",
  "// The parser is process-wide: it applies to every int8 value of every pool in",
  "// the process, and values above 2^53 lose precision - the same limit PostgREST",
  "// has.",
];

/** The five mutually-referencing aliases emitted when any jsonb column is present. */
const JSON_DEFS = [
  "export type JsonArray = JsonValue[];",
  "export type JsonObject = { [K in string]?: JsonValue };",
  "export type JsonPrimitive = boolean | number | string | null;",
  "export type JsonValue = JsonArray | JsonObject | JsonPrimitive;",
  "export type Json = JsonValue;",
].join("\n");

/**
 * The Kysely column type for a field. Records any helper aliases it needs into
 * `used`, applies nullability (mirror of is_nullable), and wraps DB-supplied
 * columns in Generated<…>.
 */
export function columnType(
  field: FieldRecord,
  used: Set<Alias>,
  keyFormatByTable: Map<string, string>,
  idType?: string,
): string {
  let base = scalarType(field, used, keyFormatByTable);
  if (!field.is_pk && isNullable(field.format)) base = `${base} | null`;
  if (isGenerated(field, idType)) base = `Generated<${base}>`;
  return base;
}

/**
 * The Kysely type of the write column <field>_set of a multi-reference field: a
 * nullable array of the type of its target's key (field_data_type() in the
 * database), or of a number when the target is unknown, as the database falls
 * back to BIGINT[]. The field itself has no column: its values are the function
 * <field>(<entity>) the database generates, which is no part of the table's
 * schema.
 */
export function multiReferenceSetType(
  target: string | undefined,
  used: Set<Alias>,
  keyFormatByTable: Map<string, string>,
): string {
  const element = scalarType(
    {
      table_name: "",
      field_name: "",
      format: "reference",
      is_pk: false,
      default_value: "",
      field_order: 0,
      input_type: "default",
      enum_values: null,
      reference_table: target ?? "",
    },
    used,
    keyFormatByTable,
  );
  return /^\w+$/.test(element) ? `${element}[] | null` : `(${element})[] | null`;
}

/** The type of a field's value, before nullability and Generated<…>. */
function scalarType(
  field: FieldRecord,
  used: Set<Alias>,
  keyFormatByTable: Map<string, string>,
): string {
  let base: string;
  // A reference is typed after the key it points at, not after its own format:
  // the column has that key's type, so a reference to `users` is a number and
  // one to `entities` or `permissions` a string. Mirrors field_data_type() in
  // the database. A key is never itself a reference, so this cannot recurse.
  let format = field.format;
  const target = referenceTarget(field.reference_table ?? "");
  if (isFkFormat(format) && target && keyFormatByTable.has(target)) {
    const keyFormat = keyFormatByTable.get(target)!;
    format = isFkFormat(keyFormat) ? "int64" : keyFormat;
  }
  // The kinds of jsonlogic (jsonlogic-select, jsonlogic-filter, ...) say what a
  // rule is for; every one is a JSONB column like jsonlogic itself
  // (format_to_data_type in 0160_dd_functions.sql).
  if (format.startsWith("jsonlogic-")) format = "jsonlogic";
  switch (format) {
    case "int32":
    case "integer":
    case "rating":
    case "float":
    case "double":
      base = "number";
      break;
    // int64, and a reference whose target is unknown (the database falls back
    // to BIGINT): number, given the int8 type parser the file header asks for.
    case "int64":
    case "reference":
    case "parent":
      base = "number";
      break;
    case "number":
      used.add("Numeric");
      base = "Numeric";
      break;
    case "uuid":
    case "time":
    case "duration":
      base = "string";
      break;
    case "binary":
    case "byte":
      base = "Buffer"; // pg-types decodes bytea -> Buffer (global, from @types/node)
      break;
    case "date":
    case "date-time":
      used.add("Timestamp");
      base = "Timestamp";
      break;
    case "boolean":
      base = "boolean";
      break;
    case "json":
    case "file":
    case "jsonlogic":
    case "object":
    case "array":
      used.add("Json");
      base = "Json";
      break;
    case "enum": {
      // Only the field's own enum values constrain it; a reference to an
      // enum-keyed entity is a plain string here, because the CHECK belongs to
      // the key's own table.
      const vals = format === field.format
        ? effectiveEnumValues(field.input_type, field.enum_values)
        : null;
      base = vals && vals.length
        ? vals.map((v) => JSON.stringify(v)).join(" | ")
        : "string";
      break;
    }
    default: // text and every other string-like format
      base = "string";
  }
  return base;
}

export async function kyselygenCommand(
  databaseUrl: string,
  outputFile: string,
): Promise<void> {
  console.log(`Generating Kysely types into ${outputFile} ...`);

  const client = new Client(databaseUrl);

  try {
    await client.connect();
    console.log("Connected to database");

    const modules = (await client.queryObject<ModuleRecord>(
      "SELECT id FROM modules ORDER BY id",
    )).rows;
    const entities = (await client.queryObject<EntityRecord>(
      "SELECT table_name, id_column, id_type FROM entities ORDER BY table_name COLLATE \"C\"",
    )).rows;
    // A filter field has no column: its value is the function <field>(<entity>)
    // the database generates, which is no part of the table's schema. A
    // multi-reference has none either, and stands for its write column
    // <field>_set below.
    const fields = (await client.queryObject<FieldRecord>(
      "SELECT table_name, field_name, format, is_pk, default_value, field_order, input_type, enum_values, reference_table FROM fields WHERE format <> 'filter' ORDER BY table_name COLLATE \"C\", field_order, field_name COLLATE \"C\"",
    )).rows;

    // The format of each entity's key field, so a reference can be typed after
    // the key it points at.
    const idColByTable = new Map(entities.map((e) => [e.table_name, e.id_column]));
    const idTypeByTable = new Map(entities.map((e) => [e.table_name, e.id_type]));
    const keyFormatByTable = new Map<string, string>();
    for (const f of fields) {
      if (f.field_name === idColByTable.get(f.table_name)) {
        keyFormatByTable.set(f.table_name, f.format);
      }
    }

    console.log(
      `Found ${modules.length} module(s), ${entities.length} entit(y/ies), ${fields.length} field(s)`,
    );

    // --- index fields by table ----------------------------------------------
    const fieldsByTable = new Map<string, FieldRecord[]>();
    for (const f of fields) {
      if (!fieldsByTable.has(f.table_name)) fieldsByTable.set(f.table_name, []);
      fieldsByTable.get(f.table_name)!.push(f);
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

    // Single file, kysely-codegen style: helper aliases, every table interface,
    // then the `DB` map. Tables (and the DB keys) are sorted by physical name.
    const allTables = entities.map((e) => e.table_name).sort();
    const content = renderFile(
      allTables,
      fieldsByTable,
      keyFormatByTable,
      idTypeByTable,
      multiTargets,
    );

    const dir = dirname(outputFile);
    if (dir && dir !== ".") await Deno.mkdir(dir, { recursive: true });
    await Deno.writeTextFile(outputFile, content);

    console.log(
      `Kysely types generated: ${allTables.length} table(s) -> ${outputFile}`,
    );
  } catch (error) {
    console.error(
      "Failed to generate Kysely types:",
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

/**
 * Render the single types file (kysely-codegen layout): the used helper aliases,
 * one `export interface <Table>` per table, then the `export interface DB` map.
 */
function renderFile(
  allTables: string[],
  fieldsByTable: Map<string, FieldRecord[]>,
  keyFormatByTable: Map<string, string>,
  idTypeByTable: Map<string, string>,
  multiTargets: Map<string, string | undefined>,
): string {
  const used = new Set<Alias>();
  let needGenerated = false;

  const interfaceBlocks: string[] = [];
  for (const table of allTables) {
    const fieldList = fieldsByTable.get(table) ?? [];
    const colLines: string[] = [];
    const idType = idTypeByTable.get(table);
    for (const field of fieldList) {
      if (field.format === "multi-reference") {
        colLines.push(
          `  ${key(`${field.field_name}_set`)}: ${
            multiReferenceSetType(
              multiTargets.get(`${table}.${field.field_name}`),
              used,
              keyFormatByTable,
            )
          };`,
        );
        continue;
      }
      if (isGenerated(field, idType)) needGenerated = true;
      colLines.push(
        `  ${key(field.field_name)}: ${
          columnType(field, used, keyFormatByTable, idType)
        };`,
      );
    }
    interfaceBlocks.push(
      `export interface ${pascalCase(table)} {\n${colLines.join("\n")}\n}`,
    );
  }

  const dbLines: string[] = ["export interface DB {"];
  for (const table of allTables) {
    dbLines.push(`  ${key(table)}: ${pascalCase(table)};`);
  }
  dbLines.push("}");

  const lines: string[] = [];
  lines.push("// AUTO-GENERATED by `deno task kyselygen`. Do not edit by hand.");
  lines.push(...INT8_NOTE);
  lines.push("");

  // ColumnType backs the Timestamp/Numeric aliases and the Generated helper.
  const needColumnType = needGenerated || used.has("Timestamp") ||
    used.has("Numeric");
  if (needColumnType) {
    lines.push(`import type { ColumnType } from "kysely";`);
    lines.push("");
  }

  // Generated<T>: kysely-codegen's conditional form, which unwraps an already-
  // ColumnType argument (e.g. Generated<Timestamp>) instead of nesting one.
  if (needGenerated) {
    lines.push(
      "export type Generated<T> = T extends ColumnType<infer S, infer I, infer U>\n" +
        "  ? ColumnType<S, I | undefined, U>\n" +
        "  : ColumnType<T, T | undefined, T>;",
    );
    lines.push("");
  }

  // Helper aliases (only the used ones), ColumnType-backed first, then Json set.
  const aliasLines: string[] = [];
  for (const a of ["Timestamp", "Numeric"] as const) {
    if (used.has(a)) aliasLines.push(ALIAS_DEFS[a]);
  }
  if (used.has("Json")) aliasLines.push(JSON_DEFS);
  if (aliasLines.length) {
    lines.push(aliasLines.join("\n"));
    lines.push("");
  }

  lines.push(interfaceBlocks.join("\n\n"));
  lines.push("");
  lines.push(dbLines.join("\n"));
  lines.push("");
  return lines.join("\n");
}
