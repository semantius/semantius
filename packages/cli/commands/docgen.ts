/**
 * Docgen command implementation
 * Generates schema.md documentation from entities metadata
 */

import { Client } from "@postgres";
import denoJson from "../deno.json" with { type: "json" };
import { isFkFormat, referenceTarget } from "./reference_table.ts";

/** The audit fields every entity has; the schema document leaves them out. */
const AUDIT_FIELDS = ["updated_at", "updated_by", "created_at", "created_by"];

interface EntityRecord {
  table_name: string;
  singular: string;
  plural: string;
  singular_label: string;
  plural_label: string;
  icon_name: string;
  name_sort: string;
  description: string;
  module_id: number;
  view_permission: string;
  edit_permission: string;
  id_column: string;
  id_type: string;
  type_prefix: string;
  id_refentity: string | null;
  label_column: string;
  managed: boolean;
  searchable: boolean;
  created_at: string;
  updated_at: string;
}

interface FieldRecord {
  id: string;
  table_name: string;
  field_name: string;
  title: string;
  description: string;
  format: string;
  is_pk: boolean;
  default_value: string;
  field_order: number;
  input_type: string;
  width: string;
  ctype: string;
  is_core: boolean;
  searchable: boolean;
  enum_values: any;
  reference_table: string;
  reference_delete_mode: string;
  relationship_label: string;
  created_at: string;
  updated_at: string;
}

/**
 * The JSON Schema type documented for a format, read from the database's format
 * list (dd_formats()). A format whose values may be of several types (json,
 * jsonlogic) documents as `json`; a name the list does not know as `string`.
 */
function formatToJsonType(format: string, typeByFormat: Map<string, unknown>): string {
  const type = typeByFormat.get(format);
  if (Array.isArray(type)) {
    return 'json';
  }
  return typeof type === 'string' ? type : 'string';
}

/**
 * Convert a field to the JSON Schema type its property gets.
 * Mimics the logic from the field_json_type PostgreSQL function: a reference or
 * parent takes the type of the key it points at, so a reference to `entities`
 * or `permissions` documents as string and one to `users` as integer. Falls
 * back to the field's own format when the referenced entity's key is unknown.
 */
function fieldJsonType(
  field: FieldRecord,
  keyFormatByTable: Map<string, string>,
  typeByFormat: Map<string, unknown>,
): string {
  if (isFkFormat(field.format) && field.reference_table) {
    const keyFormat = keyFormatByTable.get(referenceTarget(field.reference_table));
    if (keyFormat) {
      return formatToJsonType(keyFormat, typeByFormat);
    }
  }
  return formatToJsonType(field.format, typeByFormat);
}

/**
 * A table cell's text. The driver returns JSONB columns (select_rule,
 * validation_rules, input_type_rule, ...) as objects, which String() turns into
 * "[object Object]", so they are serialized instead. Empty values, including an
 * empty object or array, show as "-".
 */
function cellText(value: unknown): string {
  if (value === null || value === undefined || value === '') {
    return '-';
  }
  if (typeof value === 'object') {
    const json = JSON.stringify(value);
    return json === '{}' || json === '[]' ? '-' : json;
  }
  return String(value);
}

export async function docgenCommand(databaseUrl: string): Promise<void> {
  console.log("Generating schema.md documentation...");
  
  const client = new Client(databaseUrl);
  
  try {
    await client.connect();
    console.log("Connected to database");
    
    // Query entities for module_id = 1 (_core module)
    const entitiesResult = await client.queryObject<EntityRecord>(
      "SELECT * FROM entities WHERE module_id = 1 ORDER BY table_name COLLATE \"C\""
    );
    
    // The format of every entity's key field, so a reference can be documented
    // with the type of the key it points at. Not restricted to the _core module:
    // a _core field may reference an entity from any module.
    const keyFormatsResult = await client.queryObject<{ table_name: string; format: string }>(
      `SELECT e.table_name, f.format
         FROM entities e
         JOIN fields f ON f.table_name = e.table_name AND f.field_name = e.id_column`
    );
    const keyFormatByTable = new Map(
      keyFormatsResult.rows.map((r) => [r.table_name, r.format] as const),
    );

    const formatTypesResult = await client.queryObject<{ format: string; type: unknown }>(
      "SELECT key AS format, value->'type' AS type FROM json_each(common.dd_formats())"
    );
    const typeByFormat = new Map(
      formatTypesResult.rows.map((r) => [r.format, r.type] as const),
    );
    
    console.log(`Found ${entitiesResult.rows.length} entities for _core module`);
    
    // Build markdown document
    let markdown = "# Database Schema Documentation\n\n";
    markdown += "This document describes the database schema for the _core module.\n\n";
    // The version, not a timestamp: release.sh regenerates and commits this file
    // on every release, and a timestamp would make each run a diff of its own.
    markdown += `**Version:** ${denoJson.version}\n\n`;
    markdown += "---\n\n";
    
    // Process each entity
    for (const entity of entitiesResult.rows) {
      console.log(`Processing entity: ${entity.table_name}`);
      
      markdown += `## Entity: ${entity.table_name}\n\n`;
      
      if (entity.description) {
        markdown += `${entity.description}\n\n`;
      }
      
      // Query fields for 'entities' table to dynamically build entity metadata.
      // The table shows the values stored in the entity's row; a filter field
      // (entities.is_attachable) is computed by a function and stores none, and
      // a multi-reference (entities.attachables) is read through its junction.
      const entityFieldsResult = await client.queryObject<FieldRecord>(
        "SELECT * FROM fields WHERE table_name = 'entities' AND field_name NOT IN ('updated_at', 'updated_by', 'created_at', 'created_by') AND format NOT IN ('filter', 'multi-reference') ORDER BY field_order, field_name"
      );
      
      // Entity metadata table
      markdown += `| field_name | label | value |\n`;
      markdown += `|------------|-------|-------|\n`;
      
      // Build rows dynamically from entities table fields
      for (const field of entityFieldsResult.rows) {
        const fieldValue = entity[field.field_name as keyof EntityRecord];
        let displayValue: string;
        
        if (fieldValue === null || fieldValue === undefined || fieldValue === '') {
          displayValue = '-';
        } else if (typeof fieldValue === 'boolean') {
          displayValue = String(fieldValue);
        } else if (field.field_name === 'table_name' || field.field_name === 'view_permission' || 
                   field.field_name === 'edit_permission' || field.field_name === 'id_column' || 
                   field.field_name === 'id_type' || field.field_name === 'type_prefix' ||
                   field.field_name === 'id_refentity' || field.field_name === 'label_column') {
          displayValue = `\`${fieldValue}\``;
        } else {
          displayValue = cellText(fieldValue);
        }
        
        markdown += `| ${field.field_name} | ${field.title} | ${displayValue} |\n`;
      }
      
      markdown += '\n';
      
      // Query field metadata to determine which columns to display
      const fieldMetadataResult = await client.queryObject<FieldRecord>(
        "SELECT * FROM fields WHERE table_name = 'fields' ORDER BY field_order"
      );
      
      // Build list of columns to display (exclude internal/redundant fields)
      // Add computed 'type' column between 'description' and 'format'
      const baseColumns = fieldMetadataResult.rows
        .filter(f => !['id', 'table_name', ...AUDIT_FIELDS].includes(f.field_name))
        .map(f => f.field_name);
      
      const displayColumns: string[] = [];
      for (const col of baseColumns) {
        displayColumns.push(col);
        if (col === 'description') {
          displayColumns.push('type'); // Insert computed type column after description
        }
      }
      
      // Query fields for this entity
      const fieldsResult = await client.queryObject<FieldRecord>(
        "SELECT * FROM fields WHERE table_name = $1 ORDER BY field_order, field_name",
        [entity.table_name]
      );
      
      console.log(`  Found ${fieldsResult.rows.length} fields`);
      
      // Fields table
      markdown += "### Fields\n\n";
      
      // Build header row dynamically
      markdown += "| " + displayColumns.join(" | ") + " |\n";
      markdown += "|" + displayColumns.map(() => "------------").join("|") + "|\n";
      
      // Build data rows dynamically
      for (const field of fieldsResult.rows) {
        // Skip the audit fields every entity has
        if (AUDIT_FIELDS.includes(field.field_name)) {
          continue;
        }
        
        const pkMarker = field.is_pk ? " 🔑" : "";
        const ctypeMarker = field.ctype ? ` (${field.ctype})` : "";
        
        const values = displayColumns.map(colName => {
          // Special handling for computed 'type' column
          if (colName === 'type') {
            return fieldJsonType(field, keyFormatByTable, typeByFormat);
          }
          
          const value = field[colName as keyof FieldRecord];
          
          // Special formatting for field_name (first column)
          if (colName === 'field_name') {
            return `\`${value}\`${pkMarker}${ctypeMarker}`;
          }
          
          // Special formatting for enum_values (JSON)
          if (colName === 'enum_values') {
            return value ? JSON.stringify(value) : "-";
          }
          
          return cellText(value);
        });
        
        markdown += "| " + values.join(" | ") + " |\n";
      }
      
      markdown += "\n---\n\n";
    }
    
    // Write to schema.md file
    const outputPath = "./schema.md";
    await Deno.writeTextFile(outputPath, markdown);
    
    console.log(`Documentation generated successfully: ${outputPath}`);
    console.log(`Total entities documented: ${entitiesResult.rows.length}`);
    
  } catch (error) {
    console.error("Failed to generate documentation:", error instanceof Error ? error.message : String(error));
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
