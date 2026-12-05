/**
 * fields.reference_table holds `<table>` or `<table>:<field>`. The field is a
 * boolean or filter field of that entity and only narrows the records a lookup
 * offers, so everything that reaches the entity's data reads the table part.
 * Mirrors public.dd_reference_target() and public.dd_is_fk_format()
 * (apps/_core/migrations/0120_dd_formats.sql).
 */

/** The formats whose field references an entity through reference_table. */
export type FkFormat = "reference" | "parent" | "multi-reference";

/** Mirror of public.dd_is_fk_format(format). */
export function isFkFormat(format: string): format is FkFormat {
  return format === "reference" || format === "parent" ||
    format === "multi-reference";
}

/** Mirror of public.dd_reference_target(reference_table): the entity alone. */
export function referenceTarget(referenceTable: string): string {
  return referenceTable.split(":")[0];
}
