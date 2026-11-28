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

CREATE OR REPLACE FUNCTION dd_formats()
RETURNS json LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp
AS $f$ SELECT $formats${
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
  "html": {
    "type": "string",
    "description": "HTML markup; must contain at least one tag"
  },
  "text": {
    "type": "string",
    "description": "Single-line text"
  },
  "multiline": {
    "type": "string",
    "description": "Multi-line text"
  },
  "markdown": {
    "type": "string",
    "description": "Markdown text"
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
  "reference": {
    "type": "integer",
    "description": "Key of a record in another entity"
  },
  "parent": {
    "type": "integer",
    "description": "Key of the record that owns this one"
  },
  "reference-polymorph": {
    "type": "string",
    "description": "Key of a record in one of several entities, written <table>:<key> (users:42, tickets:tkt_01h2x)"
  },
  "enum": {
    "type": "string",
    "description": "One of the values listed in enum"
  },
  "color": {
    "type": "string",
    "description": "HTML Color"
  },
  "icon": {
    "type": "string",
    "description": "Internal icon name or external SVG file url"
  },
  "rating": {
    "type": "integer",
    "description": "Rating from 0 to 5, where 0 means not rated"
  },
  "date": {
    "type": "string",
    "description": "Full date, RFC 3339 (2026-09-15)"
  },
  "time": {
    "type": "string",
    "description": "Time of day, RFC 3339 (14:30:00Z)"
  },
  "date-time": {
    "type": "string",
    "description": "Date and time, RFC 3339 (2026-09-15T14:30:00Z)"
  },
  "duration": {
    "type": "string",
    "description": "Duration, ISO 8601 (P3DT4H)"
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
  "url": {
    "type": "string",
    "description": "URL with an http, https or ftp scheme"
  },
  "email": {
    "type": "string",
    "description": "Email address, RFC 5321; Unicode allowed as in RFC 6531 (jörg@müller.de); validates the same as idn-email"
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
  "uuid": {
    "type": "string",
    "description": "UUID, RFC 4122"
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
  "password": {
    "type": "string",
    "description": "Password"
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
  "number": {
    "type": "number",
    "description": "Any number"
  },
  "integer": {
    "type": "integer",
    "description": "Any integer"
  },
  "boolean": {
    "type": "boolean",
    "description": "true or false"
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

COMMENT ON FUNCTION dd_formats() IS
'The field formats (SemSchema formats.json): format name -> {type, description}, in the order the fields.format enum offers them.';

REVOKE EXECUTE ON FUNCTION dd_formats() FROM PUBLIC;
