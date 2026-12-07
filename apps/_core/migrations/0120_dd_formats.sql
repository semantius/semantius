-- =====================================================
-- FIELD FORMATS
-- =====================================================
-- Repeatable. The valid_format CHECK on fields is built from dd_formats() once,
-- in 0150_dd_bootstrap.once.sql, so a new format also needs a .once. file that
-- rebuilds that constraint.

-- =====================================================
-- FIELD FORMATS
-- =====================================================
-- SemSchema's formats.json, verbatim. json, not jsonb: jsonb does not keep key
-- order, and the key order is the order the fields.format enum offers.

CREATE OR REPLACE FUNCTION common.dd_formats()
RETURNS json LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $f$ SELECT $formats${
  "text": {
    "type": "string",
    "description": "Single-line text"
  },
  "number": {
    "type": "number",
    "description": "Any number"
  },
  "boolean": {
    "type": "boolean",
    "description": "true or false"
  },
  "date": {
    "type": "string",
    "description": "Full date, RFC 3339 (2026-09-15)"
  },
  "date-time": {
    "type": "string",
    "description": "Date and time, RFC 3339 (2026-09-15T14:30:00Z)"
  },
  "reference": {
    "type": [
      "integer",
      "string"
    ],
    "description": "Key of a record in another entity"
  },
  "enum": {
    "type": "string",
    "description": "One of the values listed in enum"
  },
  "multiline": {
    "type": "string",
    "description": "Multi-line text"
  },
  "file": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "Metadata of a file, as a JSON value or JSON text that parses to one; validates the same as json"
  },
  "markdown": {
    "type": "string",
    "description": "Markdown text"
  },
  "html": {
    "type": "string",
    "description": "HTML markup; must contain at least one tag"
  },
  "time": {
    "type": "string",
    "description": "Time of day, RFC 3339 (14:30:00Z)"
  },
  "duration": {
    "type": "string",
    "description": "Duration, ISO 8601 (P3DT4H)"
  },
  "parent": {
    "type": [
      "integer",
      "string"
    ],
    "description": "Key of the record that owns this one"
  },
  "email": {
    "type": "string",
    "description": "Email address, RFC 5321; Unicode allowed as in RFC 6531 (jörg@müller.de); validates the same as idn-email"
  },
  "url": {
    "type": "string",
    "description": "URL with an http, https or ftp scheme"
  },
  "integer": {
    "type": "integer",
    "description": "Any integer"
  },
  "rating": {
    "type": "integer",
    "description": "Rating from 0 to 5, where 0 means not rated"
  },
  "color": {
    "type": "string",
    "description": "HTML Color"
  },
  "icon": {
    "type": "string",
    "description": "Internal icon name or external SVG file url"
  },
  "reference-polymorph": {
    "type": "string",
    "description": "Key of a record in one of several entities, written <table>:<key> (users:42, tickets:tkt_01h2x)"
  },
  "multi-reference": {
    "type": "array",
    "description": "Primary keys of records in another entity"
  },
  "filter": {
    "type": "boolean",
    "description": "Predefined filter: true when the record matches the JsonLogic rule of the field's filter definition; computed by the database, the field has no column"
  },
  "json": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "JSON value, or JSON text that parses to one; validates the same as file"
  },
  "code": {
    "type": "string",
    "description": "Source code"
  },
  "jsonata": {
    "type": "string",
    "description": "JSONata expression"
  },
  "jsonlogic": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "JsonLogic rule, checked against the operators of the Semantius backend"
  },
  "jsonlogic-select": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "JsonLogic rule deciding which records a user may read, with a true or false result; validates the same as jsonlogic"
  },
  "jsonlogic-filter": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "Filter definition, an object with its JsonLogic rule under filter, deciding which records are included; the rule validates the same as jsonlogic"
  },
  "jsonlogic-validation": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "Validation rules, an array of {code, message, jsonlogic}; validates the same as jsonlogic"
  },
  "jsonlogic-computed": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "Computed fields, an array of {name, jsonlogic}; validates the same as jsonlogic"
  },
  "jsonlogic-input-type": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "JsonLogic rule whose result is the input type of a field (required, hidden, ...); validates the same as jsonlogic"
  },
  "jsonlogic-rollup": {
    "type": [
      "object",
      "array",
      "string",
      "number",
      "integer",
      "boolean",
      "null"
    ],
    "description": "Rollup definition, an object with its JsonLogic rule under filter; the rule validates the same as jsonlogic"
  },
  "uuid": {
    "type": "string",
    "description": "UUID, RFC 4122"
  },
  "password": {
    "type": "string",
    "description": "Password"
  },
  "uri": {
    "type": "string",
    "description": "Absolute URI, RFC 3986; Unicode allowed as in an IRI (https://müller.de/straße); validates the same as iri"
  },
  "uri-reference": {
    "type": "string",
    "description": "URI or relative reference, RFC 3986; Unicode allowed as in an IRI (/straße, #top); validates the same as iri-reference"
  },
  "iri": {
    "type": "string",
    "description": "Absolute IRI, RFC 3987 (https://müller.de/straße); validates the same as uri"
  },
  "iri-reference": {
    "type": "string",
    "description": "IRI or relative reference, RFC 3987 (/straße, #top); validates the same as uri-reference"
  },
  "uri-template": {
    "type": "string",
    "description": "URI template, RFC 6570 (/users/{id})"
  },
  "idn-email": {
    "type": "string",
    "description": "Internationalized email address, RFC 6531 (jörg@müller.de); validates the same as email"
  },
  "hostname": {
    "type": "string",
    "description": "Host name, RFC 1123; Unicode allowed as in RFC 5890 (müller.de, xn--mller-kva.de); validates the same as idn-hostname"
  },
  "idn-hostname": {
    "type": "string",
    "description": "Internationalized host name, RFC 5890 (müller.de, xn--mller-kva.de); validates the same as hostname"
  },
  "ipv4": {
    "type": "string",
    "description": "IPv4 address"
  },
  "ipv6": {
    "type": "string",
    "description": "IPv6 address"
  },
  "regex": {
    "type": "string",
    "description": "Regular expression"
  },
  "json-pointer": {
    "type": "string",
    "description": "JSON Pointer, RFC 6901 (/a/0)"
  },
  "json-pointer-uri-fragment": {
    "type": "string",
    "description": "JSON Pointer as a URI fragment (#/a/0)"
  },
  "relative-json-pointer": {
    "type": "string",
    "description": "Relative JSON Pointer (1/a)"
  },
  "byte": {
    "type": "string",
    "description": "Base64-encoded data, RFC 4648, without line breaks"
  },
  "binary": {
    "type": "string",
    "description": "Binary data"
  },
  "int32": {
    "type": "integer",
    "description": "Signed 32-bit integer"
  },
  "int64": {
    "type": "integer",
    "description": "Signed 64-bit integer"
  },
  "float": {
    "type": "number",
    "description": "Single-precision floating-point number"
  },
  "double": {
    "type": "number",
    "description": "Double-precision floating-point number"
  },
  "string": {
    "type": "string",
    "description": "Any string"
  },
  "object": {
    "type": "object",
    "description": "Any JSON object"
  },
  "array": {
    "type": "array",
    "description": "Any JSON array"
  }
}$formats$::json $f$;

COMMENT ON FUNCTION common.dd_formats() IS
'The field formats (SemSchema formats.json): format name -> {type, description}, in the order the fields.format enum offers them.';

REVOKE EXECUTE ON FUNCTION common.dd_formats() FROM PUBLIC;

-- =====================================================
-- REFERENCE FORMATS AND THE PARTS OF reference_table
-- =====================================================
-- Here rather than beside the functions that use them: 0130 builds
-- idx_fields_reference_table on dd_reference_target, and the SQL functions of
-- 0160 call dd_is_fk_format, so both have to exist before those files run.

-- The one list of the formats whose field points at a record of another
-- entity through reference_table and a foreign key column of its own. Each
-- such field gets a <fk>_label companion; the generator and get_schema() both
-- call this, so the advertised set never drifts from the built set. A
-- multi-reference is not one of them: it has no column, and its values are the
-- rows of a junction entity (dd_multi_reference_resolve, 0140_dd_schema.sql),
-- so none of the column, the foreign key, the delete mode or the label
-- companion applies to it.
CREATE OR REPLACE FUNCTION common.dd_is_fk_format(p_format TEXT)
RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$ SELECT p_format IN ('reference', 'parent') $$;

COMMENT ON FUNCTION common.dd_is_fk_format(TEXT) IS
'TRUE when a field format denotes a foreign-key relationship (reference or parent): the field names its entity in reference_table and gets a foreign key and a <fk>_label companion.';

-- The one place that spells the name of the computed column a field gets.
-- PostgREST serves a function of one row-type argument in public as a column
-- of that name, and the Neon Data API routes GET /<name> to a function of that
-- name whatever its arguments, so no table may share it. The names are chosen
-- so that none can: a table may not end in _label, _url or _get, nor start
-- like a filter (dd_is_filter_name), which reserve_table_namespace
-- (0180_managed_enable.sql) enforces.
CREATE OR REPLACE FUNCTION common.dd_computed_column_name(p_format TEXT, p_field_name TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$
    SELECT CASE
             WHEN common.dd_is_fk_format(p_format) THEN p_field_name || '_label'
             WHEN p_format = 'file' THEN p_field_name || '_url'
             WHEN p_format = 'filter' THEN p_field_name
             WHEN p_format = 'multi-reference' THEN p_field_name || '_get'
           END
$$;

COMMENT ON FUNCTION common.dd_computed_column_name(TEXT, TEXT) IS
'The name of the computed column the data dictionary generates for a field of the given format: <f>_label for a reference or parent, <f>_url for a file, <f> for a filter (whose name dd_is_filter_name admits), <f>_get for a multi-reference, which is written as <f>_set. NULL for a format without one.';

-- A filter is named like a yes/no question about the record, and only so:
-- the prefix is what keeps a filter from ever sharing a table's name.
CREATE OR REPLACE FUNCTION common.dd_is_filter_name(p_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$ SELECT p_name ~ '^(is|has|filter)_' $$;

COMMENT ON FUNCTION common.dd_is_filter_name(TEXT) IS
'TRUE for a name a filter field may carry, and no table may: one starting with is_, has_ or filter_.';

-- reference_table holds <table> or <table>:<field>. On a reference or parent
-- field the field narrows the records a lookup offers to those where that
-- boolean or filter field of the entity is true; everything that reaches the
-- entity's data reads the table part. On a multi-reference field the table is
-- the junction and the field its parent field whose entity holds the values.
-- The index on fields is built on dd_reference_target(reference_table): the
-- pinned search_path keeps the call from being inlined, so a lookup finds the
-- index only through this same call, never through split_part.
CREATE OR REPLACE FUNCTION common.dd_reference_target(p_reference_table TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$ SELECT split_part(p_reference_table, ':', 1) $$;

COMMENT ON FUNCTION common.dd_reference_target(TEXT) IS
'The entity a reference_table value names: the part before the colon of <table>:<field>, or the whole value. For a multi-reference, the junction.';

CREATE OR REPLACE FUNCTION common.dd_reference_filter(p_reference_table TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$ SELECT split_part(p_reference_table, ':', 2) $$;

COMMENT ON FUNCTION common.dd_reference_filter(TEXT) IS
'The field part of a reference_table value: the part after the colon of <table>:<field>, or '''' when there is none. For a reference or parent, the field its entity is filtered by; for a multi-reference, the parent field of the junction whose entity holds the values.';

-- Pure functions of their arguments: off PUBLIC but available to the request
-- role, whose triggers call them.
REVOKE EXECUTE ON FUNCTION common.dd_is_fk_format(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_reference_target(TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_reference_filter(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_is_fk_format(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_reference_target(TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_reference_filter(TEXT) TO semantius_user;
REVOKE EXECUTE ON FUNCTION common.dd_computed_column_name(TEXT, TEXT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.dd_is_filter_name(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_computed_column_name(TEXT, TEXT) TO semantius_user;
GRANT EXECUTE ON FUNCTION common.dd_is_filter_name(TEXT) TO semantius_user;
