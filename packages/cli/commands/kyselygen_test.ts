/**
 * Tests of the kysely generator's column types for the rating, color, icon and
 * file formats, and of enum entries that carry a description, color and icon.
 *
 *   deno test -A packages/cli/commands/kyselygen_test.ts
 */

import {
  columnType,
  effectiveEnumValues,
  type EnumEntry,
  type FieldRecord,
  multiReferenceSetType,
} from "./kyselygen.ts";

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

function field(format: string, extra: Partial<FieldRecord> = {}): FieldRecord {
  return {
    table_name: "items",
    field_name: "f",
    format,
    is_pk: false,
    default_value: "",
    field_order: 1,
    input_type: "default",
    enum_values: null,
    reference_table: "",
    ...extra,
  };
}

Deno.test("kyselygen: rating is a number", () => {
  const type = columnType(field("rating"), new Set(), new Map());
  assert(type === "number", `rating should be number, got ${type}`);
});

Deno.test("kyselygen: color and icon are strings", () => {
  for (const format of ["color", "icon"]) {
    const type = columnType(field(format), new Set(), new Map());
    assert(type === "string", `${format} should be string, got ${type}`);
  }
});

// A file field's column is JSONB holding the file's metadata, so it maps as
// json does; by name alone it would fall through to a string.
Deno.test("kyselygen: file is Json", () => {
  const used: Parameters<typeof columnType>[1] = new Set();
  const type = columnType(field("file"), used, new Map());
  assert(type === "Json", `file should be Json, got ${type}`);
  assert(used.has("Json"), "file should import Json");
});

const entries: EnumEntry[] = [
  {
    value: "on_hold",
    label: "On hold",
    description: "Waiting on the customer",
    color: "amber",
    icon: "circle-pause",
  },
  "active",
];

Deno.test("kyselygen: enum entries with description, color and icon yield only their values", () => {
  const values = effectiveEnumValues("required", entries);
  assert(
    JSON.stringify(values) === JSON.stringify(["on_hold", "active"]),
    `expected the values only, got ${JSON.stringify(values)}`,
  );
});

Deno.test("kyselygen: an enum column with description, color and icon is typed by its values", () => {
  const type = columnType(
    field("enum", { input_type: "required", enum_values: entries }),
    new Set(),
    new Map(),
  );
  assert(type === '"on_hold" | "active"', `unexpected enum type: ${type}`);
});

// The kinds of jsonlogic are JSONB columns like jsonlogic; by name alone they
// would fall through to a string.
Deno.test("kyselygen: the jsonlogic kinds are Json", () => {
  for (const format of ["jsonlogic-filter", "jsonlogic-rollup", "jsonlogic-select"]) {
    const type = columnType(field(format), new Set(), new Map());
    assert(type === "Json", `${format} should be Json, got ${type}`);
  }
});

// reference_table may name a boolean or filter field after a colon
// (entities:is_active), which only narrows a lookup: the column is typed after
// the key of the entity before the colon.
Deno.test("kyselygen: a filtered reference is typed after its entity's key", () => {
  const keys = new Map([["entities", "string"]]);
  const type = columnType(field("reference", { reference_table: "entities:is_active" }), new Set(), keys);
  assert(type === "string | null", `entities:is_active should be string | null, got ${type}`);
});

// A multi-reference has no column: its values are the rows of its junction. It
// is written through <field>_set, a nullable array of its target's key type.
Deno.test("kyselygen: a multi-reference's write column is an array of its target's key", () => {
  const keys = new Map([["entities", "string"], ["users", "int64"]]);
  const typed = multiReferenceSetType("entities", new Set(), keys);
  assert(typed === "string[] | null", `a multi-reference to entities should be string[] | null, got ${typed}`);
  const numeric = multiReferenceSetType("users", new Set(), keys);
  assert(numeric === "number[] | null", `a multi-reference to users should be number[] | null, got ${numeric}`);
  const unknown = multiReferenceSetType(undefined, new Set(), keys);
  assert(unknown === "number[] | null", `a multi-reference to an unknown entity should be number[] | null, got ${unknown}`);
});
