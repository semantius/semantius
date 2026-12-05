/**
 * fields.reference_table holds `<table>` or `<table>:<field>`. On a reference
 * or parent field the field is a boolean or filter field of that entity and
 * only narrows the records a lookup offers, so everything that reaches the
 * entity's data reads the table part. On a multi-reference field the table is
 * a junction entity and the field the junction's parent field whose entity the
 * values are keys of. Mirrors public.dd_reference_target(),
 * public.dd_reference_filter() and public.dd_is_fk_format()
 * (apps/_core/migrations/0120_dd_formats.sql).
 */

/**
 * The formats whose field references an entity through reference_table with a
 * foreign key column of its own. A multi-reference has no column: its values
 * are the rows of its junction.
 */
export type FkFormat = "reference" | "parent";

/** Mirror of public.dd_is_fk_format(format). */
export function isFkFormat(format: string): format is FkFormat {
  return format === "reference" || format === "parent";
}

/** Mirror of public.dd_reference_target(reference_table): the entity alone. */
export function referenceTarget(referenceTable: string): string {
  return referenceTable.split(":")[0];
}

/** Mirror of public.dd_reference_filter(reference_table): the field part, or "". */
export function referenceField(referenceTable: string): string {
  return referenceTable.split(":")[1] ?? "";
}

/**
 * The entity whose keys a multi-reference field holds: the entity the junction's
 * named field points at. A stored value always names that field
 * (`<junction>:<field>`; validate_reference_table writes it so), so this is the
 * target public.dd_reference_lookup() returns for a stored value.
 * `referenceTableOf` gives the reference_table of a field of an entity;
 * undefined when the field or its entity is unknown.
 */
export function multiReferenceTarget(
  referenceTable: string,
  referenceTableOf: (table: string, field: string) => string | undefined,
): string | undefined {
  const junction = referenceTarget(referenceTable);
  const field = referenceField(referenceTable);
  if (!junction || !field) return undefined;
  const named = referenceTableOf(junction, field);
  return named ? referenceTarget(named) : undefined;
}
