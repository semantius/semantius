/**
 * Tests of the drizzle generator's column mapping for the rating, color, icon
 * and file formats, and of enum entries that carry a description, color and icon.
 *
 *   deno test -A packages/cli/commands/drizzlegen_test.ts
 */

import {
  baseBuilder,
  defaultModifier,
  effectiveEnumValues,
  type EnumEntry,
  type FieldRecord,
} from "./drizzlegen.ts";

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
    precision: 2,
    reference_table: "",
    reference_delete_mode: "",
    ...extra,
  };
}

Deno.test("drizzlegen: rating is an integer column", () => {
  const { fn } = baseBuilder(field("rating"), new Map());
  assert(fn === "integer", `rating should build integer, got ${fn}`);
});

Deno.test("drizzlegen: a rating default is a number", () => {
  const modifier = defaultModifier(field("rating", { default_value: "3" }));
  assert(modifier === ".default(3)", `unexpected rating default: ${modifier}`);
});

Deno.test("drizzlegen: color and icon are text columns", () => {
  for (const format of ["color", "icon"]) {
    const { fn } = baseBuilder(field(format), new Map());
    assert(fn === "text", `${format} should build text, got ${fn}`);
  }
});

// A file field's column is JSONB holding the file's metadata, so it maps as
// json does; by name alone it would build a text column.
Deno.test("drizzlegen: file is a jsonb column without a default", () => {
  const { fn } = baseBuilder(field("file"), new Map());
  assert(fn === "jsonb", `file should build jsonb, got ${fn}`);
  const modifier = defaultModifier(field("file", { default_value: "{}" }));
  assert(modifier === "", `a file default should be skipped, got ${modifier}`);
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

Deno.test("drizzlegen: enum entries with description, color and icon yield only their values", () => {
  const values = effectiveEnumValues("required", entries);
  assert(
    JSON.stringify(values) === JSON.stringify(["on_hold", "active"]),
    `expected the values only, got ${JSON.stringify(values)}`,
  );
});

Deno.test("drizzlegen: an enum column with description, color and icon is typed by its values", () => {
  const { args } = baseBuilder(
    field("enum", { input_type: "required", enum_values: entries }),
    new Map(),
  );
  assert(
    args === '"f", { enum: ["on_hold", "active"] }',
    `unexpected enum args: ${args}`,
  );
});

// The kinds of jsonlogic are JSONB columns like jsonlogic; by name alone they
// would fall through to text.
Deno.test("drizzlegen: the jsonlogic kinds are jsonb columns without a default", () => {
  for (const format of ["jsonlogic-filter", "jsonlogic-rollup", "jsonlogic-select"]) {
    const { fn } = baseBuilder(field(format), new Map());
    assert(fn === "jsonb", `${format} should build jsonb, got ${fn}`);
    const mod = defaultModifier(field(format, { default_value: "{}" }));
    assert(mod === "", `${format} should take no default, got ${mod}`);
  }
});

// reference_table may name a boolean or filter field after a colon
// (entities:is_active), which only narrows a lookup: the column is typed after
// the key of the entity before the colon.
Deno.test("drizzlegen: a filtered reference is typed after its entity's key", () => {
  const keys = new Map([["entities", "string"]]);
  const { fn } = baseBuilder(field("reference", { reference_table: "entities:is_active" }), keys);
  assert(fn === "text", `entities:is_active should build text, got ${fn}`);
});

// multi-reference stores its value as a reference does, for now.
Deno.test("drizzlegen: multi-reference is typed and defaulted as a reference", () => {
  const keys = new Map([["entities", "string"]]);
  const typed = baseBuilder(field("multi-reference", { reference_table: "entities:is_active" }), keys);
  assert(typed.fn === "text", `a multi-reference to entities should build text, got ${typed.fn}`);
  const unknown = baseBuilder(field("multi-reference", { reference_table: "nowhere" }), keys);
  assert(unknown.fn === "bigint", `a multi-reference to an unknown entity should build bigint, got ${unknown.fn}`);
  const modifier = defaultModifier(field("multi-reference", { reference_table: "users", default_value: "1" }));
  assert(modifier === "", `a multi-reference default should be skipped, got ${modifier}`);
});
