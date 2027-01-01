# Database Schema Documentation

This document describes the database schema for the _core module.

**Version:** 0.5.0

---

## Entity: audit_ddl_logs

DDL audit trail for schema change events

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `audit_ddl_logs` |
| singular | Singular | audit_ddl_log |
| plural | Plural | audit_ddl_logs |
| singular_label | Singular Label | Audit DDL Log |
| plural_label | Plural Label | Audit Logs Database |
| module_id | Module | 1 |
| icon_name | Icon | file-code |
| description | Description | DDL audit trail for schema change events |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `command_tag` |
| label_column_label | Label Column Label | Command Tag |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | false |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_record |
| name_sort | Name Sort | 510 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 1 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `event_time` (core) | date-time | Event Time | Start of the transaction that ran the command | string | false | - | 10 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `user_id` (core) | int64 | User | From the JWT context; 0 when unavailable, e.g. during migrations | integer | false | - | 20 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `command_tag` (label) | text | Command Tag | DDL command type (e.g. CREATE TABLE, ALTER TABLE) | string | false | - | 30 | readonly | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `object_type` (core) | text | Object Type | - | string | false | - | 40 | readonly | default | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `object_identity` (core) | text | Object Identity | Fully qualified name of the affected object | string | false | - | 50 | readonly | w | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `query_text` (core) | text | Query Text | The top-level query text that triggered the event, cut at 8192 characters | string | false | - | 60 | readonly | w | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: audit_record_logs

DML audit trail for entity table records

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `audit_record_logs` |
| singular | Singular | audit_record_log |
| plural | Plural | audit_record_logs |
| singular_label | Singular Label | Audit Record Log |
| plural_label | Plural Label | Audit Logs |
| module_id | Module | 1 |
| icon_name | Icon | history |
| description | Description | DML audit trail for entity table records |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `table_name` |
| label_column_label | Label Column Label | Table Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | false |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_record |
| name_sort | Name Sort | 500 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 1 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `record_id` (core) | uuid | Record UUID | Deterministic UUID computed from table OID and primary key values | string | false | - | 10 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `old_record_id` (core) | uuid | Old Record UUID | Record id before update/delete | string | false | - | 20 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `record_pk` (core) | text | Record Primary Key | - | string | false | - | 25 | readonly | default | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `op` (core) | text | Operation | DML operation type: INSERT, UPDATE, DELETE, TRUNCATE | string | false | - | 30 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `ts` (core) | date-time | Timestamp | - | string | false | - | 40 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `user_id` (core) | int64 | User | From the JWT context; 0 when unavailable | integer | false | - | 50 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `db_role` (core) | text | DB Role | session_user: the role that authenticated the connection. Unchanged by SET ROLE and by SECURITY DEFINER, so it names the connection rather than the execution context. The API writes as the authenticator role; any other value is an out-of-band write. | string | false | - | 52 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `is_superuser` (core) | boolean | Is Superuser | Whether the writing session had superuser privileges. On a data row that means RLS was bypassed. Reports the session, not the owner of a SECURITY DEFINER function. | boolean | false | - | 54 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `client_addr` (core) | text | Client Addr | Connecting client address (inet_client_addr()); NULL for a unix-socket connection, which means a shell on the database host rather than a client on the network | string | false | - | 56 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `table_oid` (core) | int32 | Table OID | PostgreSQL internal object identifier for the table | integer | false | - | 60 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `table_schema` (core) | text | Table Schema | - | string | false | - | 70 | readonly | default | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `table_name` (label) | text | Table Name | - | string | false | - | 80 | readonly | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `record` (core) | json | Record | Full record after INSERT/UPDATE (JSONB) | json | false | - | 90 | readonly | w | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `old_record` (core) | json | Old Record | Previous record before UPDATE/DELETE (JSONB) | json | false | - | 100 | readonly | w | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: comments

Comments on a record (their parent), seen by whoever sees the record and changed by whoever may edit it and by their author, or personal notes without a parent.

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `comments` |
| singular | Singular | comment |
| plural | Plural | comments |
| singular_label | Singular Label | Comment |
| plural_label | Plural Label | Comments |
| module_id | Module | 1 |
| icon_name | Icon | message-square |
| description | Description | Comments on a record (their parent), seen by whoever sees the record and changed by whoever may edit it and by their author, or personal notes without a parent. |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `public:write` |
| id_column | Id Column | `id` |
| id_type | Id Type | `typeid` |
| type_prefix | Type Prefix | `comment` |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `label` |
| label_column_label | Label Column Label | Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_record |
| name_sort | Name Sort | 320 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | true |
| attach_permission | Attach Permission | view |
| attach_on_target_delete | Attach On Target Delete | cascade |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | [{"name":"label","jsonlogic":{"substr":[{"var":"body"},0,80]}}] |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | {"or":[{"has_permission":"comments:view_all"},{"!=":[{"var":"attached_to"},""]},{"==":[{"var":"created_by"},{"var":"$user_id"}]}]} |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | string | Id | - | string | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `label` (computed_label) | text | Label | - | string | false | - | 20 | required | default | computed_label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `attached_to` (attached_to) | reference-polymorph | Attached to | The parent of the record, the record it belongs to and follows, as its record reference <table_name>:<key>; empty for a record without a parent. Set when the record is created and never changed. | string | false | - | 25 | default | default | attached_to | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `body` | markdown | Body | The comment | string | false | - | 30 | required | w | - | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: comments_links

The records Comments are attached to, their parents among them

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `comments_links` |
| singular | Singular | comments_link |
| plural | Plural | comments_links |
| singular_label | Singular Label | Comment Link |
| plural_label | Plural Label | Comment Links |
| module_id | Module | 1 |
| icon_name | Icon | link |
| description | Description | The records Comments are attached to, their parents among them |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `public:write` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `label` |
| label_column_label | Label Column Label | Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | polymorph_junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | comments |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `label` (label) | text | Label | - | string | false | - | 20 | default | default | label | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `comments_id` | parent | Comment | The Comment record that is attached | string | false | - | 30 | required | default | - | false | - | 2 | comments | cascade | is attached through | - | - | false | auto | - | - | - | - |
| `attached_to` (attached_to) | reference-polymorph | Attached to | A record the attachable record is attached to, its parent or a further record it is shown on, as its record reference <table_name>:<key>. Set when the link is created and never changed. | string | false | - | 40 | required | default | attached_to | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `is_parent` | boolean | Is Parent | Whether the link names the record's parent, its attached_to. The database writes that link when the record is created with a parent, and it goes only with the record or the parent. | boolean | false | - | 50 | readonly | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

## Entity: dashboards

User-configured dashboard layouts and configurations

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `dashboards` |
| singular | Singular | dashboard |
| plural | Plural | dashboards |
| singular_label | Singular Label | Dashboard |
| plural_label | Plural Label | Dashboards |
| module_id | Module | 1 |
| icon_name | Icon | layout-dashboard |
| description | Description | User-configured dashboard layouts and configurations |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `label` |
| label_column_label | Label Column Label | Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `config` | json | Configuration | - | json | false | - | 10 | default | w | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `label` (label) | text | Label | - | string | false | - | 20 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `position` | int32 | Position | - | integer | false | 0 | 20 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `module_id` | reference | Module | - | integer | false | - | 30 | default | default | - | false | - | 2 | modules | cascade | has | - | - | false | auto | - | - | - | - |
| `view_permission` | reference | View Permission | Permission required to view this dashboard | string | false | - | 40 | default | default | - | false | - | 2 | permissions | clear | has | - | - | false | auto | - | - | - | - |

---

## Entity: entities

Catalog of tables in Semantius

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `entities` |
| singular | Singular | entity |
| plural | Plural | entities |
| singular_label | Singular Label | Entity |
| plural_label | Plural Label | Entities |
| module_id | Module | 1 |
| icon_name | Icon | table |
| description | Description | Catalog of tables in Semantius |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `table_name` |
| id_type | Id Type | `text` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `singular_label` |
| label_column_label | Label Column Label | Singular Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 220 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | [{"code":"90201","message":"catalog_entity_code is write-once: it cannot be changed once set","jsonlogic":{"if":[{"value_changed":"catalog_entity_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_entity_code"},""]}]},true]},"source_module":"platform"},{"code":"90233","message":"id_type is set when an entity is created and cannot be changed","jsonlogic":{"if":[{"value_changed":"id_type"},{"==":[{"var":"$old"},null]},true]},"source_module":"platform"},{"code":"90253","message":"id_column is set when an entity is created and cannot be changed","jsonlogic":{"if":[{"value_changed":"id_column"},{"==":[{"var":"$old"},null]},true]},"source_module":"platform"},{"code":"90245","message":"type_prefix of an is_a entity is set when it is created","jsonlogic":{"if":[{"and":[{"==":[{"var":"id_type"},"is_a"]},{"value_changed":"type_prefix"}]},{"==":[{"var":"$old"},null]},true]},"source_module":"platform"}] |
| select_rule | Select Rule | {"or":[{"has_permission":"admin"},{"and":[{"or":[{"has_permission":{"var":"view_permission"}},{"has_permission":{"var":"edit_permission"}}]},{"or":[{"!":[{"var":"id_refentity"}]},{"set_record":["base","entities",{"var":"id_refentity"},{"!!":[{"var":"base"}]}]}]}]}]} |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `table_name` 🔑 (id) | text | Table Name | Physical table name in database | string | true | - | 10 | required | default | id | true | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"var":"link_of"},"readonly","required"]} | - | - |
| `singular` (core) | text | Singular | Singular form of table name (auto-derived from table_name when blank on insert) | string | false | - | 20 | default | default | core | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `plural` (core) | text | Plural | Plural form of table name, auto-assigned to table_name | string | false | - | 30 | readonly | default | core | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `singular_label` (label) | text | Singular Label | Human-readable singular label for UI/reports (e.g. Customer) | string | false | - | 40 | default | default | label | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `plural_label` (core) | text | Plural Label | Human-readable plural label for UI/reports (e.g. Customers) | string | false | - | 50 | default | default | core | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `module_id` (core) | reference | Module | - | integer | false | - | 55 | required | default | core | false | - | 2 | modules | cascade | contains | - | - | false | auto | - | {"if":[{"var":"link_of"},"readonly","required"]} | - | - |
| `icon_name` (core) | icon | Icon | - | string | false | - | 60 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `description` (core) | text | Description | - | string | false | - | 70 | default | w | core | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `view_permission` (core) | reference | View Permission | Permission required to SELECT from this table, and, next to the edit permission, to UPDATE and DELETE; a select_rule, when set, takes its place, and on fields the row of the field's entity in entities does. A holder of it, of the edit permission or of admin sees this entity in the catalog: its entities and fields rows and its schema, for an is_a or has_a entity only when it sees every base as well | string | false | public:read | 90 | default | default | core | false | - | 2 | permissions | restrict | gates viewing | - | - | false | auto | - | {"if":[{"var":"link_of"},"readonly","default"]} | - | - |
| `edit_permission` (core) | reference | Edit Permission | Permission required to INSERT, UPDATE and DELETE rows of this table; UPDATE and DELETE also need the view permission, or the select_rule when one is set, or on fields the row of the field's entity in entities. A holder of it sees this entity in the catalog, as a holder of the view permission does | string | false | admin | 100 | default | default | core | false | - | 2 | permissions | restrict | gates editing | - | - | false | auto | - | {"if":[{"var":"link_of"},"readonly","default"]} | - | - |
| `id_column` (core) | text | Id Column | Name of primary key column | string | false | id | 110 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `id_type` (core) | enum | Id Type | Key type of the table, chosen once when the entity is created. auto_increment: a 64-bit number the database assigns (the default). bigint: a 64-bit number the caller supplies. text: a text key the caller supplies. uuid: a time-ordered UUIDv7 the database assigns. typeid: a prefixed, sortable Typed Id such as acct_01h455vb4pex5vsknk084sn02q, assigned by the database. typenumber: a prefixed number a person can read and type, such as TASK-125, assigned by the database from a counter of the entity. is_a: a subtype of the typeid, typenumber or is_a entity named in id_refentity; each record is exactly one type, shares the key of its base record and carries the subtype's own prefix. has_a: an optional extension of the typeid or typenumber entity named in id_refentity; a base record has at most one, and it takes the base record's key. computed: system tables whose key is generated from other columns; not available for new entities. | string | false | auto_increment | 120 | required | default | core | false | [{"label":"Auto-increment number","value":"auto_increment"},{"label":"Number (supplied by the caller)","value":"bigint"},{"label":"Text (supplied by the caller)","value":"text"},{"label":"UUIDv7","value":"uuid"},{"label":"Typed Id","value":"typeid"},{"label":"Typed auto-increment number","value":"typenumber"},{"label":"Subtype of another entity (is_a)","value":"is_a"},{"label":"Extension of another entity (has_a)","value":"has_a"},{"label":"Computed (system tables only)","value":"computed"}] | 2 | - | - | - | - | - | false | auto | - | {"if":[{"var":"created_at"},"readonly","required"]} | - | - |
| `type_prefix` (core) | text | Type Prefix | Prefix of the keys of a typeid, typenumber or is_a entity, which says what kind of record a key belongs to. For typeid: up to 63 lowercase letters and underscores, starting and ending with a letter (acct gives acct_01h455vb4pex5vsknk084sn02q). For typenumber: a letter and up to 9 more letters or digits, in either case (TASK gives TASK-125, inc gives inc-7); the case is kept, so INC and inc are two prefixes. An is_a entity takes the kind of its root. Unique among entities. A typeid or typenumber entity may change it later: new ids take the new prefix, existing ids keep theirs, and an id with a prefix the entity gave up is refused on insert. An is_a entity keeps the prefix it was created with, because the prefix is what says which subtype a record is. | string | false | - | 130 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"in":[{"var":"id_type"},["typeid","typenumber","is_a"]]},"required","hidden"]} | - | - |
| `type_digits` (core) | int32 | Type Digits | Minimum number of digits of the number in a typenumber key, filled with leading zeros (0 to 18; 0 = no padding): 7 gives INC-0000042. A longer number is never cut. The is_a subtypes of a typenumber entity count with counters of their own (INC-00001, CHG-00001) and use its digits. A change applies to new numbers only, and an id a caller supplies must have the current width, so a re-import of ids written before a change is refused, as with a changed prefix. Numbers have gaps, since an insert that is rolled back has used its number up, and they are given when a record is inserted, not when it commits, so their order is not the order in which records were committed. | integer | false | 0 | 135 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"==":[{"var":"id_type"},"typenumber"]},"default","hidden"]} | - | - |
| `id_refentity` (core) | reference | Base Entity | The entity an is_a or has_a entity is based on, whose key its records share. An is_a entity is based on a typeid, typenumber or is_a entity, a has_a entity on a typeid or typenumber entity. Set when the entity is created and never changed; empty for every other key type. | string | false | - | 140 | hidden | default | core | false | - | 2 | entities | restrict | is the base of | - | - | false | auto | - | {"if":[{"in":[{"var":"id_type"},["is_a","has_a"]]},{"if":[{"var":"created_at"},"readonly","required"]},"hidden"]} | - | - |
| `label_column` (core) | text | Label Column | Name of label/display column | string | false | label | 150 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `label_column_label` (core) | text | Label Column Label | Title of the label field. Give it when the entity is created; left empty, it is derived from label_column without the entity's own name (company_name on companies gives Name, region_description on regions gives Description), except that a column ending in _number, _no, _id or _code keeps it (offer_number gives Offer Number). Always equal to the label field's title: changing either one changes both. | string | false | - | 155 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `label_parent` (core) | text | Label Parent | Names the reference/parent FK that is this entity's identity spine for the composed _label. Empty = intrinsic/self-identifying (composed label = local label). | string | false | - | 160 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `order_column` (core) | text | Order Column | Store a fixed row order in this column | string | false | - | 170 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `managed` (core) | boolean | Managed | When disabled, changes to this entity and its fields run no DDL | boolean | false | true | 180 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"var":"link_of"},"readonly","default"]} | - | - |
| `searchable` (core) | boolean | Searchable | Auto-computed: true when any field of the entity's record is searchable, the fields of its is_a or has_a bases included | boolean | false | - | 190 | disabled | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `is_child` (core) | boolean | Is Child | Auto-computed from the parent fields | boolean | false | - | 200 | disabled | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `edit_mode` (core) | enum | Edit Mode | - | string | false | auto | 210 | default | s | core | false | ["auto","sidebar","modal","page"] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `cube_mode` (core) | enum | Cube Mode | - | string | false | auto | 220 | default | s | core | false | ["disabled","auto"] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `audit_log` (core) | boolean | Audit Log | When enabled, DML operations on this table are logged to audit_record_logs | boolean | false | false | 230 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `entity_type` (core) | enum | Entity Type | What kind of data this entity holds. operational_workflow: records move through a gated lifecycle (even one gated step such as draft to submitted counts). operational_record: everyday business records without such a lifecycle. catalog: reference or lookup data maintained by admins. junction: a pure link between entities through two or more parent fields, with no payload fields of its own. polymorph_junction: the link entity <entity>_links of an attachable entity, with one parent field and attached_to, a record reference to any entity; the data dictionary creates and maintains it. The platform labels the rows of both by the records they link. computed: every field is derived and never written directly. unclassified: not classified yet (the default). | string | false | unclassified | 240 | required | s | core | false | [{"label":"Operational workflow","value":"operational_workflow"},{"label":"Operational record","value":"operational_record"},{"label":"Catalog","value":"catalog"},{"label":"Junction","value":"junction"},{"label":"Polymorph junction","value":"polymorph_junction"},{"label":"Computed","value":"computed"},{"label":"Unclassified","value":"unclassified"}] | 2 | - | - | - | - | - | false | auto | - | {"if":[{"var":"link_of"},"readonly","required"]} | - | - |
| `name_sort` (core) | text | Name Sort | Sort key that orders entities in navigation | string | false | - | 250 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `catalog_entity_code` (core) | text | Catalog Entity Code | Stable canonical identity this entity realizes (domain-map code, e.g. vendors); the rename/dialect/silo join key. table_name holds the deployed name. Write-once: set on create or filled once while empty, then never changed. Empty = not generated from a catalog spec. | string | false | - | 290 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `catalog_owner_module` (core) | text | Catalog Owner Module | For an embedded-master placeholder, the slug of the module that should own this entity. Soft pointer (not an FK); empty when this module is the owner or the entity is local. | string | false | - | 300 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `attachable` (core) | boolean | Attachable | Whether the records of this entity are attached to records of other entities, its target entities (entity_attachables), as comments, files and tasks are. Each record has an optional parent, set when it is created and held in attached_to, and every record it is attached to, its parent among them, in the link entity <entity>_links. A record with a parent is seen by whoever sees the parent and passes the entity's select_rule, and changed by whoever may edit the parent, or by whoever may see it and created the record, is assigned it (an assignee field) or holds <entity>:manage_all. A record without a parent is seen by its creator, its assignees and holders of <entity>:view_all, and changed by its creator, its assignees and holders of <entity>:manage_all. The data dictionary creates attached_to, the link entity, the two permissions and, for an entity without one, the select_rule. Only a managed entity that is not has_a and has a name of at most 22 bytes can be attachable. Cannot change while the entity has records. An is_a entity takes the value of its base when it is created. After that the value is its own: it can be switched off and on while its base is attachable and no record of it is attached, and its name may be longer. It shares attached_to, the link entity and the two permissions with its base, and is switched off when its base is. | boolean | false | false | 320 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"var":"link_of"},"readonly","default"]} | - | - |
| `attach_permission` (core) | enum | Attach Permission | What attaching a record needs on the target record: view, to see it; edit, to see it and to hold the edit permission of its entity. Adding or removing a link also needs the right to change the attachable record. Required on an attachable entity. An is_a entity has the value of its base. | string | false | - | 330 | hidden | default | core | false | [{"label":"View the target","value":"view"},{"label":"Edit the target","value":"edit"}] | 2 | - | - | - | - | - | false | auto | - | {"if":[{"var":"attachable"},"required","hidden"]} | - | - |
| `attach_on_target_delete` (core) | enum | Attach On Target Delete | What deleting a record's parent, held in attached_to, does to the record: cascade deletes it too, as a foreign key cascade does, past its own row-level security; restrict refuses the delete while records have it as their parent. A further record in the link entity loses only the link; a record without a parent stays. Required on an attachable entity. An is_a entity has the value of its base. | string | false | - | 340 | hidden | default | core | false | [{"label":"Cascade (delete the attached records)","value":"cascade"},{"label":"Restrict (block the delete)","value":"restrict"}] | 2 | - | - | - | - | - | false | auto | - | {"if":[{"var":"attachable"},"required","hidden"]} | - | - |
| `link_of` (core) | reference | Link Of | The attachable entity whose link entity <entity>_links this is, empty for every other entity. The data dictionary creates, renames and drops a link entity with its attachable entity, and nobody else may change it. | string | false | - | 350 | readonly | default | core | false | - | 2 | entities | cascade | has the link entity | - | - | false | auto | - | - | - | - |
| `is_attachable` (filter) | filter | Attachable entities | Entities whose records are attached to records of other entities, as comments, files and tasks are | boolean | false | - | 360 | disabled | default | filter | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | {"filter":{"==":[{"var":"attachable"},true]}} |
| `attachables` (core) | multi-reference | Attachables | The attachable entities whose records can be attached to this entity's records | array | false | - | 370 | default | default | core | false | - | 2 | entity_attachables:attachable | - | can be attached to | - | - | false | auto | - | - | - | - |
| `catalog_entity_aliases` (core) | json | Catalog Entity Aliases | Reuse/merge record: JSON array of {alias_code, source_domain, source_module, decided}. Append-only. Empty array = never a merge target. | json | false | [] | 400 | default | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `computed_fields` (core) | jsonlogic-computed | Computed Fields | JsonLogic derivations evaluated on every write | json | false | [] | 410 | default | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `validation_rules` (core) | jsonlogic-validation | Validation Rules | JsonLogic invariants that must hold for the write to succeed | json | false | [] | 420 | default | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `select_rule` (core) | jsonlogic-select | Select Rule | JsonLogic rule for the per-row SELECT, UPDATE and DELETE RLS policies | json | false | - | 430 | default | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

## Entity: entity_attachables

The target entities whose records the records of an attachable entity can be attached to

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `entity_attachables` |
| singular | Singular | entity_attachable |
| plural | Plural | entity_attachables |
| singular_label | Singular Label | Entity Attachable |
| plural_label | Plural Label | Entity Attachables |
| module_id | Module | 1 |
| icon_name | Icon | paperclip |
| description | Description | The target entities whose records the records of an attachable entity can be attached to |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `computed` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `id` |
| label_column_label | Label Column Label | Id |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | text | Id | Generated identifier (target.attachable) | string | true | - | 1 | readonly | default | id | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `target` (core) | parent | Target | The target entity, whose records the records of the attachable entity can be attached to. An is_a base admits the records of its subtypes. Removing it is refused while records are attached there. | string | false | - | 10 | required | default | core | false | - | 2 | entities | cascade | accepts attachments of | Attachable | Attachables | false | auto | - | - | - | - |
| `attachable` (core) | parent | Attachable | The attachable entity switched on for the target entity. An is_a entity needs a row of its own: a row of its base does not admit its records. | string | false | - | 20 | required | default | core | false | - | 2 | entities:is_attachable | cascade | can be attached to | Target | Targets | false | auto | - | - | - | - |

---

## Entity: fields

Catalog of the fields that make up a table

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `fields` |
| singular | Singular | field |
| plural | Plural | fields |
| singular_label | Singular Label | Field |
| plural_label | Plural Label | Fields |
| module_id | Module | 1 |
| icon_name | Icon | columns-3 |
| description | Description | Catalog of the fields that make up a table |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `computed` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `title` |
| label_column_label | Label Column Label | Title |
| label_parent | Label Parent | - |
| order_column | Order Column | field_order |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | [{"code":"90202","message":"catalog_field_code is write-once: it cannot be changed once set","jsonlogic":{"if":[{"value_changed":"catalog_field_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_field_code"},""]}]},true]},"source_module":"platform"}] |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | text | Id | Generated identifier (table_name.field_name) | string | true | - | 10 | readonly | default | id | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `table_name` (core) | parent | Entity | - | string | false | - | 20 | default | default | core | true | - | 2 | entities | cascade | has fields | - | - | false | auto | - | - | - | - |
| `field_name` (core) | text | Field Name | Physical column name in database | string | false | - | 30 | required | default | core | true | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"and":[{"==":[{"substr":[{"var":"table_name"},-6]},"_links"]},{"or":[{"==":[{"var":"field_name"},{"cat":[{"substr":[{"var":"table_name"},0,-6]},"_id"]}]},{"==":[{"var":"field_name"},"is_parent"]}]}]},"readonly","required"]} | - | - |
| `format` (core) | enum | Format | - | string | false | text | 40 | required | default | core | false | ["text","number","boolean","date","date-time","reference","enum","multiline","file","markdown","html","time","duration","parent","email","url","integer","rating","color","icon","reference-polymorph","multi-reference","filter","json","code","jsonata","jsonlogic","jsonlogic-select","jsonlogic-filter","jsonlogic-validation","jsonlogic-computed","jsonlogic-input-type","jsonlogic-rollup","uuid","password","uri","uri-reference","iri","iri-reference","uri-template","idn-email","hostname","idn-hostname","ipv4","ipv6","regex","json-pointer","json-pointer-uri-fragment","relative-json-pointer","byte","binary","int32","int64","float","double","string","object","array"] | 2 | - | - | - | - | - | false | auto | - | {"if":[{"and":[{"==":[{"substr":[{"var":"table_name"},-6]},"_links"]},{"or":[{"==":[{"var":"field_name"},{"cat":[{"substr":[{"var":"table_name"},0,-6]},"_id"]}]},{"==":[{"var":"field_name"},"is_parent"]}]}]},"readonly","required"]} | - | - |
| `title` (label) | text | Title | Display name of the field. Left empty, it is generated from field_name (address_line_1 -> Address Line 1); on an entity's label field, without a leading entity name (company_name on companies -> Name). | string | false | - | 50 | default | default | label | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `description` (core) | text | Description | - | string | false | - | 60 | default | w | core | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `is_pk` (core) | boolean | Is Primary Key | Cannot change after the field is created | boolean | false | - | 70 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `default_value` (core) | text | Default Value | Column default: a literal value or one of the argument-less SQL expressions the data dictionary accepts, such as CURRENT_TIMESTAMP | string | false | - | 90 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"in":[{"var":"format"},["boolean","file","filter"]]},"hidden","default"]} | - | - |
| `field_order` (core) | int32 | Field Order | - | integer | false | - | 100 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `input_type` (core) | enum | Input Type | How the UI presents the field for input; input_type_rule can override it per record. On a required field with no input_type_rule, the database also refuses a missing value; a number, boolean or duration always has one, except a rating of 0. | string | false | default | 110 | required | default | core | false | ["default","required","readonly","disabled","hidden"] | 2 | - | - | - | - | - | false | auto | - | {"if":[{"and":[{"==":[{"substr":[{"var":"table_name"},-6]},"_links"]},{"==":[{"var":"field_name"},"attached_to"]}]},"readonly","required"]} | - | - |
| `width` (core) | enum | Width | default (automatic), s (small), m (medium), w (wide) | string | false | default | 120 | required | default | core | false | [{"label":"Automatic","value":"default"},{"label":"Small","value":"s"},{"label":"Medium","value":"m"},{"label":"Wide","value":"w"}] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `ctype` (core) | enum | Column Type | Special column type: id, label, audit and core mark a column the data dictionary protects; rollup marks a field whose value the database aggregates from its rollup definition, computed a field whose value one of the entity's computed_fields rules writes, computed_label the label column when such a rule writes it, attached_to the field holding the record reference of an attachable record's parent, set on insert and never changed, assignee a reference to users or roles that names who the records are assigned to, which counts while the entity is attachable, and filter a field of format filter, whose value the generated function <field>(<entity>) computes from its filter definition. A form shows rollup, computed, computed_label and filter fields disabled. Derived, never set directly, except assignee, which may be set and cleared. | string | false | - | 130 | default | default | core | false | [{"label":"Regular field","value":""},{"label":"Primary key","value":"id"},{"label":"Display label","value":"label"},{"label":"Audit column","value":"audit"},{"label":"System column","value":"core"},{"label":"Rollup (aggregated by the database)","value":"rollup"},{"label":"Computed (by a rule of the entity)","value":"computed"},{"label":"Computed display label (by a rule of the entity)","value":"computed_label"},{"label":"Attached to (the parent record)","value":"attached_to"},{"label":"Assignee (who the record is assigned to)","value":"assignee"},{"label":"Filter (computed by the database)","value":"filter"}] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `searchable` (core) | boolean | Searchable | Whether the field's text is part of the entity's full-text search (search_vector). Left out on insert, it is true for a text or multiline field and false for any other. The label field an entity is created with is searchable, except on a link table, whose label stays empty. Changing the searchable fields of an entity rewrites its table. | boolean | false | - | 150 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"in":[{"var":"format"},["string","text","multiline","markdown","html","code"]]},"default","hidden"]} | - | - |
| `enum_values` (core) | json | Enum Values | JSON array in display order. Each entry is a value or a {"value", "label"} object with an optional "description", "color" and "icon", e.g. ["active", {"value": "on_hold", "label": "On hold", "color": "amber"}] | json | false | - | 160 | hidden | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"==":[{"var":"format"},"enum"]},"required","hidden"]} | - | - |
| `precision` (core) | int32 | Precision | Decimal scale (digits after the decimal point) used when generating NUMERIC columns for number formats | integer | false | 2 | 170 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"==":[{"var":"format"},"number"]},"required","hidden"]} | - | - |
| `reference_table` (core) | text | Reference Table | Entity this field references, by table name, optionally followed by a colon and the name of a boolean or filter field of that entity (users:is_active_user). The field only narrows the records a lookup offers; records that do not match it are still accepted. On a multi-reference, the junction entity that holds its values instead, as <junction> or <junction>:<field>: the field is the junction's parent field whose entity the values are keys of, and may be left out when the junction has two parent fields and exactly one of them points at another entity than this field's; the field the junction resolves to is then stored. Required for reference, parent and multi-reference fields, empty for all others, and must name an existing entity. The entity is set when the field is created and never changed afterward, except that renaming the entity updates it; the filter may be added, changed or removed at any time. The whole value of a multi-reference is set when the field is created, except that renaming the junction or its field updates it. | string | false | - | 180 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"in":[{"var":"format"},["reference","parent","multi-reference"]]},"required","hidden"]} | - | - |
| `reference_delete_mode` (core) | enum | Reference Delete Mode | What happens to this record when the referenced record is deleted: restrict (the delete is blocked), clear (this field is set to NULL) or cascade (this record is deleted too). Ignored on fields that are not a reference or parent; on one of those, empty acts as restrict. Empty on a multi-reference, whose junction's parent fields decide what a delete does. | string | false | - | 190 | hidden | default | core | false | [{"label":"Not set","value":""},{"label":"Restrict (block the delete)","value":"restrict"},{"label":"Clear (set this field to empty)","value":"clear"},{"label":"Cascade (delete this record too)","value":"cascade"}] | 2 | - | - | - | - | - | false | auto | - | {"if":[{"in":[{"var":"format"},["reference","parent"]]},"required","hidden"]} | - | - |
| `relationship_label` (core) | text | Relationship Label | Verb describing what the referenced entity does to/with this entity (e.g. employs, heads). Used for ER diagram and navigation labels. | string | false | has | 200 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"in":[{"var":"format"},["reference","parent","multi-reference"]]},"required","hidden"]} | - | - |
| `singular_label_parent` (core) | text | Singular Label Parent | Custom singular label for this entity's records where the parent entity lists them, when format is parent; overrides this entity's singular_label there when set | string | false | - | 210 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"==":[{"var":"format"},"parent"]},"default","hidden"]} | - | - |
| `plural_label_parent` (core) | text | Plural Label Parent | Custom plural label for this entity's records where the parent entity lists them, when format is parent; overrides this entity's plural_label there when set | string | false | - | 220 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"==":[{"var":"format"},"parent"]},"default","hidden"]} | - | - |
| `unique_value` (core) | boolean | Unique Value | When enabled, values in this column must be unique. NULL and empty strings are not checked. | boolean | false | - | 230 | hidden | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"in":[{"var":"format"},["boolean","multiline","markdown","html","code","json","file","jsonlogic","jsonlogic-select","filter","jsonlogic-filter","jsonlogic-validation","jsonlogic-computed","jsonlogic-input-type","jsonlogic-rollup","object","array"]]},"hidden","default"]} | - | - |
| `cube_type` (core) | enum | Cube Type | Role of the field in the generated OLAP cube (dimension or measure); auto lets the platform choose, disabled leaves the field out | string | false | auto | 240 | required | default | core | false | ["auto","dimension","measure","disabled"] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `catalog_field_code` (core) | text | Catalog Field Code | Stable design-time field identity (blueprint field name, e.g. status); the field-rename join key. Write-once: set on create or filled once while empty, then never changed. Empty = not generated from a catalog spec. | string | false | - | 260 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `input_type_rule` (core) | jsonlogic-input-type | Input Type Rule | JsonLogic rule evaluated client-side against the record being edited. It returns an input_type (default, required, readonly, disabled or hidden) that replaces the static input_type. Empty = no rule. | json | false | - | 265 | default | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `rollup` (core) | jsonlogic-rollup | Rollup | Rollup definition, empty for an ordinary field. Keys: link_field (<child entity>.<reference or parent field pointing at this entity>, or <attachable entity or is_a subtype of one>.attached_to for the records attached to a record of this entity, which always needs include_hidden_rows), function (sum, min, max, avg or count), value_field (a field of the child; not with count), filter (JsonLogic over the child record, restricted to and, or, !, !!, comparisons, in, var and, as values, the date operators date_add, date_diff, date_part, date_trunc, to_date and date_format; optional) and include_hidden_rows (true accepts aggregating child records that readers of this entity may not see). The field keeps an ordinary format that fits the result: an integer format or number for count, one with the value field's column type for min and max, a numeric format for sum, and number, float or double for avg; precision is copied from a number value field. The database maintains the column and sets ctype to rollup. | json | false | - | 270 | default | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"==":[{"var":"format"},"filter"]},"hidden","default"]} | - | - |
| `filter` (core) | jsonlogic-filter | Filter | Filter definition of a field of format filter, empty for every other field. Key: filter (JsonLogic over the entity's record, restricted to and, or, !, !!, comparisons, in, var and, as values, the date operators date_add, date_diff, date_part, date_trunc, to_date and date_format, the request variables $now and $today, and $user_id and $role_ids to test an integer column for the caller: == or != $user_id, in $role_ids). The field has no column: the database generates the function <field>(<entity>), which tells whether a record matches and which PostgREST serves as a computed column (GET /<entity>?<field>=eq.true; a filter is only checked for true, and its opposite is a second filter with the inverted rule), and sets ctype to filter. | json | false | - | 280 | hidden | w | core | false | - | 2 | - | - | - | - | - | false | auto | - | {"if":[{"==":[{"var":"format"},"filter"]},"required","hidden"]} | - | - |

---

## Entity: files

Files on a record (their parent) or a user's own, and shown on further records; the bytes are stored apart from the record, in files_blobs.

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `files` |
| singular | Singular | file |
| plural | Plural | files |
| singular_label | Singular Label | File |
| plural_label | Plural Label | Files |
| module_id | Module | 1 |
| icon_name | Icon | paperclip |
| description | Description | Files on a record (their parent) or a user's own, and shown on further records; the bytes are stored apart from the record, in files_blobs. |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `public:write` |
| id_column | Id Column | `id` |
| id_type | Id Type | `typeid` |
| type_prefix | Type Prefix | `file` |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_record |
| name_sort | Name Sort | 310 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | true |
| attach_permission | Attach Permission | edit |
| attach_on_target_delete | Attach On Target Delete | cascade |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | {"or":[{"has_permission":"files:view_all"},{"!=":[{"var":"attached_to"},""]},{"==":[{"var":"created_by"},{"var":"$user_id"}]}]} |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | string | Id | - | string | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `name` (label) | text | Name | - | string | false | - | 20 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `attached_to` (attached_to) | reference-polymorph | Attached to | The parent of the record, the record it belongs to and follows, as its record reference <table_name>:<key>; empty for a record without a parent. Set when the record is created and never changed. | string | false | - | 25 | default | default | attached_to | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `size` | int64 | Size | The size of the file in bytes (set by the database) | integer | false | - | 40 | readonly | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `content` | file | Content | The file: its file_name, content_type, size and sha256, and the entity, id and field that get_file_url takes; the bytes are written as content, in base64, and downloaded through content_url or get_file_url | json | false | - | 50 | default | w | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `description` | markdown | Description | What the file is about | string | false | - | 60 | default | w | - | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: files_links

The records Files are attached to, their parents among them

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `files_links` |
| singular | Singular | files_link |
| plural | Plural | files_links |
| singular_label | Singular Label | File Link |
| plural_label | Plural Label | File Links |
| module_id | Module | 1 |
| icon_name | Icon | link |
| description | Description | The records Files are attached to, their parents among them |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `public:write` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `label` |
| label_column_label | Label Column Label | Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | polymorph_junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | files |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `label` (label) | text | Label | - | string | false | - | 20 | default | default | label | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `files_id` | parent | File | The File record that is attached | string | false | - | 30 | required | default | - | false | - | 2 | files | cascade | is attached through | - | - | false | auto | - | - | - | - |
| `attached_to` (attached_to) | reference-polymorph | Attached to | A record the attachable record is attached to, its parent or a further record it is shown on, as its record reference <table_name>:<key>. Set when the link is created and never changed. | string | false | - | 40 | required | default | attached_to | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `is_parent` | boolean | Is Parent | Whether the link names the record's parent, its attached_to. The database writes that link when the record is created with a parent, and it goes only with the record or the parent. | boolean | false | - | 50 | readonly | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

## Entity: modules

Groups of related tables and permissions

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `modules` |
| singular | Singular | module |
| plural | Plural | modules |
| singular_label | Singular Label | Module |
| plural_label | Plural Label | Modules |
| module_id | Module | 1 |
| icon_name | Icon | blocks |
| description | Description | Groups of related tables and permissions |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `module_name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 200 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | [{"code":"90701","message":"catalog_module_code is write-once: it cannot be changed once set","jsonlogic":{"if":[{"value_changed":"catalog_module_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_module_code"},""]}]},true]},"source_module":"platform"},{"code":"90702","message":"module_slug must be lowercase, start with a letter or digit, and contain only a-z, 0-9, '-' and '_'","jsonlogic":{"or":[{"==":[{"var":"module_slug"},""]},{"is_match":[{"var":"module_slug"},"^[a-z0-9][a-z0-9_-]*$"]}]},"source_module":"platform"}] |
| select_rule | Select Rule | {"or":[{"has_permission":"admin"},{"has_permission":{"var":"view_permission"}}]} |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 1 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `module_name` (label) | text | Name | - | string | false | - | 10 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `description` (core) | text | Description | - | string | false | - | 20 | default | w | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `module_type` (core) | enum | Module Type | domain = normal module; master = promoted for sharing | string | false | domain | 25 | readonly | default | core | false | [{"label":"Domain module","value":"domain"},{"label":"Master module (shared)","value":"master"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `view_permission` (core) | reference | View Permission | Permission required to view this module | string | false | user:read | 30 | default | default | core | false | - | 2 | permissions | restrict | has | - | - | false | auto | - | - | - | - |
| `logo_color` (core) | color | Logo Color | Hex color code | string | false | - | 36 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `icon_name` (core) | icon | Icon | - | string | false | - | 37 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `home_page` (core) | text | Home Page | - | string | false | / | 38 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `module_slug` (core) | text | Module Slug | URL-safe unique identifier for the module: lowercase, starting with a letter or digit, using only a-z, 0-9, - and _. Derived from the module name when left empty. | string | false | - | 38 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `manage_permission` (core) | reference | Manage Permission | - | string | false | - | 39 | default | default | core | false | - | 2 | permissions | clear | has | - | - | false | auto | - | - | - | - |
| `admin_permission` (core) | reference | Admin Permission | - | string | false | - | 40 | default | default | core | false | - | 2 | permissions | clear | has | - | - | false | auto | - | - | - | - |
| `default_viewer_role_id` (core) | reference | Default Viewer Role | - | integer | false | - | 41 | default | default | core | false | - | 2 | roles | restrict | has | - | - | false | auto | - | - | - | - |
| `default_manager_role_id` (core) | reference | Default Manager Role | - | integer | false | - | 42 | default | default | core | false | - | 2 | roles | restrict | has | - | - | false | auto | - | - | - | - |
| `default_admin_role_id` (core) | reference | Default Admin Role | - | integer | false | - | 43 | default | default | core | false | - | 2 | roles | restrict | has | - | - | false | auto | - | - | - | - |
| `access_scope` (core) | enum | Access Scope | Permission structure of the module | string | false | custom | 46 | required | default | core | false | [{"label":"Custom permission structure","value":"custom"},{"label":"Two permissions: view and edit","value":"basic"},{"label":"Three permissions: view, edit and admin.","value":"advanced"},{"label":"Three permissions: view, edit and admin and workflow_state gates","value":"gated"},{"label":"Three permissions: view, edit and admin and enforced process gates.","value":"raci"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `settings` (core) | json | Settings | - | json | false | - | 50 | default | w | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `dashboard_config` (core) | json | Dashboard Configuration | Layout and widgets of the module dashboard | json | false | - | 60 | default | w | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `version` (core) | int32 | Version | Auto-incremented version number | integer | false | - | 85 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `version_date` (core) | date-time | Version Date | - | string | false | - | 86 | readonly | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `catalog_module_code` (core) | text | Catalog Module Code | Catalog blueprint this module was provisioned/cloned from; also the domain axis (non-unique). Empty = greenfield. | string | false | - | 87 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `domain_code` (core) | text | Domain Code | Short uppercase code for the business domain this module belongs to (e.g. ATS, HCM, ITSM, CRM) | string | false | - | 88 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: permission_hierarchy

Defines permission inclusion (including permission implies included permissions)

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `permission_hierarchy` |
| singular | Singular | permission_hierarchy |
| plural | Plural | permission_hierarchy |
| singular_label | Singular Label | Permission Hierarchy |
| plural_label | Plural Label | Permission Hierarchy |
| module_id | Module | 1 |
| icon_name | Icon | list-tree |
| description | Description | Defines permission inclusion (including permission implies included permissions) |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `computed` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `id` |
| label_column_label | Label Column Label | Id |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | [{"code":"90205","message":"permission_hierarchy.origin is set on INSERT and cannot be changed","jsonlogic":{"if":[{"value_changed":"origin"},{"==":[{"var":"$old"},null]},true]},"source_module":"platform"}] |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | text | Id | Generated identifier (including_permission_name.included_permission_name) | string | true | - | 1 | readonly | default | id | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `including_permission_name` (core) | parent | Including Permission | The broader permission: holding it implies the included permission (e.g. crm:manage includes crm:read). | string | false | - | 10 | default | default | core | false | - | 2 | permissions | cascade | includes | Includes | Includes | false | auto | - | - | - | - |
| `included_permission_name` (core) | parent | Included Permission | The narrower permission that is included by the broader one | string | false | - | 20 | default | default | core | false | - | 2 | permissions | cascade | included in | Included in | Included in | false | auto | - | - | - | - |
| `origin` (core) | enum | Origin | How this hierarchy entry was created | string | false | user | 25 | readonly | default | core | false | [{"label":"System (built-in)","value":"system"},{"label":"Domain module scaffold","value":"model"},{"label":"Master module scaffold","value":"model_master"},{"label":"Created by an admin","value":"user"}] | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

## Entity: permissions

System permissions that can be assigned to roles and organized via hierarchy

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `permissions` |
| singular | Singular | permission |
| plural | Plural | permissions |
| singular_label | Singular Label | Permission |
| plural_label | Plural Label | Permissions |
| module_id | Module | 1 |
| icon_name | Icon | key-round |
| description | Description | System permissions that can be assigned to roles and organized via hierarchy |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `permission_name` |
| id_type | Id Type | `text` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `permission_name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 130 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `permission_name` 🔑 (id) | text | Name | The permission itself, and the key other tables use to name it. Colon-separated segments of a-z, 0-9, - and _, each starting with a letter or digit, e.g. crm:read or service-catalog:view. No spaces, commas or dots: scope strings are split on commas and whitespace, and a dot would make permission_hierarchy ids ambiguous. | string | true | - | 1 | required | default | id | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `description` (core) | multiline | Description | - | string | false | - | 20 | default | w | core | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `module_id` (core) | reference | Module | - | integer | false | - | 30 | required | default | core | false | - | 2 | modules | cascade | contains | - | - | false | auto | - | - | - | - |
| `included_permissions` (core) | multi-reference | Included Permissions | The narrower permissions that holding this permission implies (e.g. crm:manage includes crm:read) | array | false | - | 40 | default | default | core | false | - | 2 | permission_hierarchy:included_permission_name | - | included in | - | - | false | auto | - | - | - | - |

---

## Entity: process_gates

Governance registry: maps entity transitions to processes

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `process_gates` |
| singular | Singular | process_gate |
| plural | Plural | process_gates |
| singular_label | Singular Label | Process Gate |
| plural_label | Plural Label | Process Gates |
| module_id | Module | 1 |
| icon_name | Icon | shield |
| description | Description | Governance registry: maps entity transitions to processes |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | [{"name":"name","jsonlogic":{"var":"gate_kind"}}] |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `name` (computed_label) | text | Name | Display label — mirrors the gate kind (computed) | string | false | - | 5 | required | default | computed_label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `process_id` | parent | Process | - | integer | false | - | 10 | required | default | - | false | - | 2 | processes | cascade | has | - | - | false | auto | - | - | - | - |
| `entity` | reference | Entity | - | string | false | - | 20 | required | default | - | false | - | 2 | entities | cascade | is governed by | - | - | false | auto | - | - | - | - |
| `gate_kind` | enum | Gate Kind | - | string | false | - | 30 | required | default | - | false | [{"label":"Approval","value":"approval"},{"label":"Submit lock","value":"submit_lock"},{"label":"Ownership","value":"ownership"},{"label":"Create","value":"create"},{"label":"Transition","value":"transition"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `to_state` | text | To State | Target lifecycle state (empty for non-state-targeted gates) | string | false | - | 40 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `state_column` | text | State Column | Column that holds the lifecycle state in the governed table | string | false | status | 50 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `emits_events` | boolean | Emits Events | When enabled, entering to_state inserts raci_events for the consulted and informed actors | boolean | false | - | 60 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: processes

RACI process catalog

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `processes` |
| singular | Singular | process |
| plural | Plural | processes |
| singular_label | Singular Label | Process |
| plural_label | Plural Label | Processes |
| module_id | Module | 1 |
| icon_name | Icon | workflow |
| description | Description | RACI process catalog |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 400 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `name` (label) | text | Name | - | string | false | - | 10 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `module_id` | reference | Module | Owning module | integer | false | - | 20 | default | default | - | false | - | 2 | modules | clear | has | - | - | false | auto | - | - | - | - |
| `process_key` | text | Process Key | Stable snake_case identifier, unique within module | string | false | - | 30 | required | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `description` | multiline | Description | - | string | false | - | 40 | default | default | - | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `ordering` | integer | Ordering | - | integer | false | - | 50 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: queue_table_events

Maps table DML events to queues

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `queue_table_events` |
| singular | Singular | queue_table_event |
| plural | Plural | queue_table_events |
| singular_label | Singular Label | Queue Table Event |
| plural_label | Plural Label | Queue Table Events |
| module_id | Module | 1 |
| icon_name | Icon | layers |
| description | Description | Maps table DML events to queues |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `event_name` |
| label_column_label | Label Column Label | Event Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `queue_id` | parent | Queue | - | integer | false | - | 5 | default | default | - | false | - | 2 | queues | cascade | has events | - | - | false | auto | - | - | - | - |
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `table_name` | reference | Entity | Table whose DML events are captured | string | false | - | 10 | required | default | - | false | - | 2 | entities | cascade | has queue events | - | - | true | auto | - | - | - | - |
| `event_handler` | enum | Event Handler | Which DML operations trigger a queue message | string | false | - | 20 | required | default | - | false | ["insert","update","upsert","delete","change"] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `event_name` (label) | text | Event Name | - | string | false | - | 20 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: queues

Message queues backed by pgmq

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `queues` |
| singular | Singular | queue |
| plural | Plural | queues |
| singular_label | Singular Label | Queue |
| plural_label | Plural Label | Queues |
| module_id | Module | 1 |
| icon_name | Icon | inbox |
| description | Description | Message queues backed by pgmq |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `queue_name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 420 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `queue_name` (label) | text | Name | - | string | false | - | 20 | required | default | label | true | - | 2 | - | - | has | - | - | true | auto | - | - | - | - |
| `view_permission` | reference | View Permission | Permission required to read messages from this queue (queue_read). Readers see the table, id and operation of every table mapped to this queue. | string | false | admin | 30 | default | default | - | false | - | 2 | permissions | restrict | gates reading | - | - | false | auto | - | - | - | - |
| `manage_permission` | reference | Manage Permission | Permission required to pop, archive or delete messages from this queue. | string | false | admin | 40 | default | default | - | false | - | 2 | permissions | restrict | gates managing | - | - | false | auto | - | - | - | - |

---

## Entity: raci_assignments

RACI matrix rows assigning roles to processes

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `raci_assignments` |
| singular | Singular | raci_assignment |
| plural | Plural | raci_assignments |
| singular_label | Singular Label | RACI Assignment |
| plural_label | Plural Label | RACI Assignments |
| module_id | Module | 1 |
| icon_name | Icon | grid-3x3 |
| description | Description | RACI matrix rows assigning roles to processes |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | [{"name":"name","jsonlogic":{"var":"raci"}}] |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `name` (computed_label) | text | Name | Display label — mirrors the raci value (computed) | string | false | - | 5 | required | default | computed_label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `process_id` | parent | Process | - | integer | false | - | 10 | required | default | - | false | - | 2 | processes | cascade | has | - | - | false | auto | - | - | - | - |
| `role_id` | reference | Role | The persona role assigned this letter | integer | false | - | 20 | required | default | - | false | - | 2 | roles | cascade | has | - | - | false | auto | - | - | - | - |
| `raci` | enum | RACI | - | string | false | - | 30 | required | default | - | false | [{"label":"Responsible (R)","value":"responsible"},{"label":"Accountable (A)","value":"accountable"},{"label":"Consulted (C)","value":"consulted"},{"label":"Informed (I)","value":"informed"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `consult_mode` | enum | Consult Mode | How a consulted actor takes part, the stronger the higher: 10 read (passive), 30 notify (push), 50 block (gate). Applies only when raci is consulted. | string | false | 10 | 40 | default | default | - | false | [{"label":"Read (passive)","value":"10"},{"label":"Notify (push)","value":"30"},{"label":"Block (gate)","value":"50"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `origin` | enum | Origin | How this row was created: system (generated by the platform) or user (created or edited by a user) | string | false | user | 50 | default | default | - | false | ["system","user"] | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: raci_events

Notify/consult audit log for RACI-governed record transitions

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `raci_events` |
| singular | Singular | raci_event |
| plural | Plural | raci_events |
| singular_label | Singular Label | RACI Event |
| plural_label | Plural Label | RACI Events |
| module_id | Module | 1 |
| icon_name | Icon | bell-ring |
| description | Description | Notify/consult audit log for RACI-governed record transitions |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `record_id` |
| label_column_label | Label Column Label | Record Id |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_workflow |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `process_id` | parent | Process | - | integer | false | - | 10 | required | default | - | false | - | 2 | processes | cascade | has | - | - | false | auto | - | - | - | - |
| `entity` | reference | Entity | - | string | false | - | 20 | required | default | - | false | - | 2 | entities | restrict | has | - | - | false | auto | - | - | - | - |
| `record_id` (label) | text | Record Id | Governed record PK, stored as text for every key type | string | false | - | 30 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `raci` | enum | RACI | RACI role of the actor. Only consulted and informed actors generate events, so these are the only values. | string | false | - | 40 | required | default | - | false | [{"label":"Consulted (C)","value":"consulted"},{"label":"Informed (I)","value":"informed"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `target_role_id` | reference | Target Role | Role to be notified or consulted | integer | false | - | 50 | required | default | - | false | - | 2 | roles | restrict | has | - | - | false | auto | - | - | - | - |
| `status` | enum | Status | 10 pending → 30 sent → 50 acted; below 50 the event is still open, acted = the consultation input was received | string | false | 10 | 60 | required | default | - | false | [{"label":"Pending","value":"10"},{"label":"Sent","value":"30"},{"label":"Acted","value":"50"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `acted_at` | date-time | Acted At | When the consulted party responded | string | false | - | 70 | disabled | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: role_permissions

Many-to-many mapping between roles and permissions

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `role_permissions` |
| singular | Singular | role_permission |
| plural | Plural | role_permissions |
| singular_label | Singular Label | Role Permission |
| plural_label | Plural Label | Role Permissions |
| module_id | Module | 1 |
| icon_name | Icon | shield-check |
| description | Description | Many-to-many mapping between roles and permissions |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `computed` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `id` |
| label_column_label | Label Column Label | Id |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | text | Id | Generated identifier (role_id.permission_name) | string | true | - | 1 | readonly | default | id | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `role_id` (core) | parent | Role | - | integer | false | - | 10 | default | default | core | false | - | 2 | roles | cascade | has permissions | Permission | Permissions | false | auto | - | - | - | - |
| `permission_name` (core) | parent | Permission | - | string | false | - | 20 | default | default | core | false | - | 2 | permissions | cascade | granted to | Role | Roles | false | auto | - | - | - | - |
| `granted_at` (core) | date-time | Granted At | - | string | false | - | 30 | disabled | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `granted_by` (core) | reference | Granted By | The user who made the grant. The database records the caller; a client cannot set or change it. | integer | false | - | 40 | disabled | default | core | false | - | 2 | users | clear | has granted | - | - | false | auto | - | - | - | - |

---

## Entity: roles

Groups of permissions that can be assigned to users

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `roles` |
| singular | Singular | role |
| plural | Plural | roles |
| singular_label | Singular Label | Role |
| plural_label | Plural Label | Roles |
| module_id | Module | 1 |
| icon_name | Icon | shield-user |
| description | Description | Groups of permissions that can be assigned to users |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `role_name` |
| label_column_label | Label Column Label | Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 120 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | [{"code":"90203","message":"roles.origin is set on INSERT and cannot be changed","jsonlogic":{"if":[{"value_changed":"origin"},{"==":[{"var":"$old"},null]},true]},"source_module":"platform"},{"code":"90204","message":"system role slugs cannot be changed after creation","jsonlogic":{"if":[{"and":[{"value_changed":"slug"},{"==":[{"var":"origin"},"system"]}]},{"==":[{"var":"$old"},null]},true]},"source_module":"platform"},{"code":"90206","message":"catalog_role_code is write-once: it cannot be changed once set","jsonlogic":{"if":[{"value_changed":"catalog_role_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_role_code"},""]}]},true]},"source_module":"platform"}] |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 1 | readonly | default | id | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `role_name` (label) | text | Name | - | string | false | - | 10 | required | default | label | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `slug` (core) | text | Slug | Snake_case unique identifier for the role, derived from role_name when omitted. Cannot be changed on a system role. | string | false | - | 15 | default | default | core | false | - | 2 | - | - | - | - | - | true | auto | - | - | - | - |
| `description` (core) | multiline | Description | - | string | false | - | 20 | default | w | core | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `module_id` (core) | reference | Module | - | integer | false | - | 30 | default | default | core | false | - | 2 | modules | cascade | contains | - | - | false | auto | - | - | - | - |
| `permission_names` (core) | multi-reference | Permissions | The permissions granted to this role | array | false | - | 40 | default | default | core | false | - | 2 | role_permissions:permission_name | - | granted to | - | - | false | auto | - | - | - | - |
| `origin` (core) | enum | Origin | How the role was created: system (platform built-in), model (scaffold role of a domain module), model_master (scaffold role of a master module) or user (created by an admin). Set on insert and never changed. | string | false | user | 50 | readonly | default | core | false | [{"label":"System (built-in)","value":"system"},{"label":"Domain module scaffold","value":"model"},{"label":"Master module scaffold","value":"model_master"},{"label":"Created by an admin","value":"user"}] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `catalog_role_code` (core) | text | Catalog Role Code | Stable catalog persona/role this role was provisioned from (lineage; non-unique). Write-once: set on create or filled once while empty, then never changed. Empty = not generated from a catalog spec. | string | false | - | 60 | default | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

## Entity: tasks

Work to do, for a user or for the members of a role, on a record (its parent) or on its own, and shown on any number of further records. A user's open tasks are their inbox (my_tasks()).

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `tasks` |
| singular | Singular | task |
| plural | Plural | tasks |
| singular_label | Singular Label | Task |
| plural_label | Plural Label | Tasks |
| module_id | Module | 1 |
| icon_name | Icon | list-checks |
| description | Description | Work to do, for a user or for the members of a role, on a record (its parent) or on its own, and shown on any number of further records. A user's open tasks are their inbox (my_tasks()). |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `public:write` |
| id_column | Id Column | `id` |
| id_type | Id Type | `typenumber` |
| type_prefix | Type Prefix | `TASK` |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `title` |
| label_column_label | Label Column Label | Title |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_workflow |
| name_sort | Name Sort | 300 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | true |
| attach_permission | Attach Permission | view |
| attach_on_target_delete | Attach On Target Delete | cascade |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | [{"name":"completed_at","jsonlogic":{"if":[{"==":[{"var":"status"},"50"]},{"if":[{"==":[{"var":"$old.status"},"50"]},{"var":"$old.completed_at"},{"var":"$now"}]},null]}}] |
| validation_rules | Validation Rules | [{"code":"90279","message":"A member of a task's role who is neither its assignee nor its creator may only claim it","jsonlogic":{"or":[{"==":[{"var":"$user_id"},null]},{"!=":[{"var":"$mode"},"update"]},{"has_permission":"tasks:manage_all"},{"==":[{"var":"$old.assigned_user"},{"var":"$user_id"}]},{"==":[{"var":"$old.created_by"},{"var":"$user_id"}]},{"!":{"in":[{"var":"$old.assigned_role"},{"var":"$role_ids"}]}},{"and":[{"==":[{"var":"$mode"},"update"]},{"==":[{"var":"$old.assigned_user"},null]},{"==":[{"var":"assigned_user"},{"var":"$user_id"}]},{"in":[{"var":"$old.assigned_role"},{"var":"$role_ids"}]},{"!":{"value_changed":"title"}},{"!":{"value_changed":"description"}},{"!":{"value_changed":"status"}},{"!":{"value_changed":"priority"}},{"!":{"value_changed":"due_at"}},{"!":{"value_changed":"snoozed_until"}},{"!":{"value_changed":"assigned_role"}}]}]},"source_module":"platform"}] |
| select_rule | Select Rule | {"or":[{"has_permission":"tasks:view_all"},{"!=":[{"var":"attached_to"},""]},{"==":[{"var":"assigned_user"},{"var":"$user_id"}]},{"==":[{"var":"created_by"},{"var":"$user_id"}]},{"in":[{"var":"assigned_role"},{"var":"$role_ids"}]}]} |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | string | Id | - | string | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `title` (label) | text | Title | - | string | false | - | 20 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `attached_to` (attached_to) | reference-polymorph | Attached to | The parent of the record, the record it belongs to and follows, as its record reference <table_name>:<key>; empty for a record without a parent. Set when the record is created and never changed. | string | false | - | 25 | default | default | attached_to | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `description` | markdown | Description | What the task is about | string | false | - | 30 | default | w | - | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `status` | enum | Status | Below 50 the task is still to do (10 open, 30 in progress); 50 done, 90 canceled | string | false | 10 | 40 | required | default | - | false | [{"icon":"circle","color":"#93C5FD","label":"Open","value":"10"},{"icon":"loader","color":"#FCD34D","label":"In Progress","value":"30"},{"icon":"circle-check","color":"#86EFAC","label":"Done","value":"50"},{"icon":"circle-x","color":"#D1D5DB","label":"Canceled","value":"90"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `priority` | enum | Priority | Orders a user's open tasks after the due date, the highest first: 10 low, 30 normal, 50 high | string | false | 30 | 50 | required | default | - | false | [{"icon":"arrow-down","color":"#D1D5DB","label":"Low","value":"10"},{"icon":"minus","label":"Normal","value":"30"},{"icon":"arrow-up","color":"#FCA5A5","label":"High","value":"50"}] | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `due_at` | date-time | Due At | When the task is due | string | false | - | 60 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `snoozed_until` | date-time | Snoozed Until | The task is left out of the inbox (my_tasks()) until then | string | false | - | 70 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `assigned_user` (assignee) | reference | Assigned User | Who does the task; empty while it waits in its role's queue | integer | false | - | 80 | default | default | assignee | false | - | 2 | users | clear | is assigned | - | - | false | auto | - | - | - | - |
| `assigned_role` (assignee) | reference | Assigned Role | The role whose members may claim the task while it has no assignee, and who see it | integer | false | - | 90 | default | default | assignee | false | - | 2 | roles | clear | queues | - | - | false | auto | - | - | - | - |
| `completed_at` (computed) | date-time | Completed At | When the task became done (set by the database) | string | false | - | 110 | readonly | default | computed | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `is_open` (filter) | filter | Open tasks | Open tasks: still to do, the status is Open or In Progress, snoozed or not. Synonyms: to do, outstanding, pending, unfinished. | boolean | false | - | 120 | disabled | default | filter | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | {"filter":{"<":[{"var":"status"},"50"]}} |

---

## Entity: tasks_links

The records Tasks are attached to, their parents among them

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `tasks_links` |
| singular | Singular | tasks_link |
| plural | Plural | tasks_links |
| singular_label | Singular Label | Task Link |
| plural_label | Plural Label | Task Links |
| module_id | Module | 1 |
| icon_name | Icon | link |
| description | Description | The records Tasks are attached to, their parents among them |
| view_permission | View Permission | `public:read` |
| edit_permission | Edit Permission | `public:write` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `label` |
| label_column_label | Label Column Label | Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | polymorph_junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | tasks |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `label` (label) | text | Label | - | string | false | - | 20 | default | default | label | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `tasks_id` | parent | Task | The Task record that is attached | string | false | - | 30 | required | default | - | false | - | 2 | tasks | cascade | is attached through | - | - | false | auto | - | - | - | - |
| `attached_to` (attached_to) | reference-polymorph | Attached to | A record the attachable record is attached to, its parent or a further record it is shown on, as its record reference <table_name>:<key>. Set when the link is created and never changed. | string | false | - | 40 | required | default | attached_to | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `is_parent` | boolean | Is Parent | Whether the link names the record's parent, its attached_to. The database writes that link when the record is created with a parent, and it goes only with the record or the parent. | boolean | false | - | 50 | readonly | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

## Entity: user_bookmarks

Manage and order your favorites for quick access to frequently used apps and records.

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `user_bookmarks` |
| singular | Singular | user_bookmark |
| plural | Plural | user_bookmarks |
| singular_label | Singular Label | User Bookmark |
| plural_label | Plural Label | Favorites |
| module_id | Module | 1 |
| icon_name | Icon | bookmark |
| description | Description | Manage and order your favorites for quick access to frequently used apps and records. |
| view_permission | View Permission | `user:read` |
| edit_permission | Edit Permission | `user:read` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `title` |
| label_column_label | Label Column Label | Title |
| label_parent | Label Parent | - |
| order_column | Order Column | row_order |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_record |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | [{"name":"user_id","jsonlogic":{"if":[{"==":[{"var":"$mode"},"insert"]},{"var":"$user_id"},{"var":"$old.user_id"}]}}] |
| validation_rules | Validation Rules | [{"code":"90207","message":"A bookmark can only be written by an authenticated user","jsonlogic":{"or":[{"==":[{"var":"$mode"},"delete"]},{"!=":[{"var":"$user_id"},null]}]},"source_module":"platform"}] |
| select_rule | Select Rule | {"==":[{"var":"user_id"},{"var":"$user_id"}]} |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `user_id` (computed) | reference | User | Owner of this bookmark (auto-assigned to current user) | integer | false | - | 10 | hidden | default | computed | false | - | 2 | users | cascade | has | - | - | false | auto | - | - | - | - |
| `title` (label) | text | Title | - | string | false | - | 20 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `url` | text | URL | - | string | false | - | 30 | default | w | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `entity_name` | text | Entity | - | string | false | - | 40 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `entity_id` | text | Record | Key of the related record in the entity table, as text for every key type (empty = no record); with entity_name it forms the record reference <entity_name>:<entity_id> | string | false | - | 50 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |

---

## Entity: user_permissions

Many-to-many mapping between users and permissions for direct per-user permission grants

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `user_permissions` |
| singular | Singular | user_permission |
| plural | Plural | user_permissions |
| singular_label | Singular Label | User Permission |
| plural_label | Plural Label | User Permissions |
| module_id | Module | 1 |
| icon_name | Icon | user-lock |
| description | Description | Many-to-many mapping between users and permissions for direct per-user permission grants |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `computed` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `id` |
| label_column_label | Label Column Label | Id |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | text | Id | Generated identifier (user_id.permission_name) | string | true | - | 1 | readonly | default | id | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `user_id` (core) | parent | User | - | integer | false | - | 10 | required | default | core | false | - | 2 | users | cascade | has permissions | Permission | Permissions | false | auto | - | - | - | - |
| `permission_name` (core) | parent | Permission | - | string | false | - | 20 | required | default | core | false | - | 2 | permissions | cascade | granted to | User | Users | false | auto | - | - | - | - |
| `granted_at` (core) | date-time | Granted At | - | string | false | - | 30 | disabled | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `granted_by` (core) | reference | Granted By | The user who made the grant. The database records the caller; a client cannot set or change it. | integer | false | - | 40 | disabled | default | core | false | - | 2 | users | clear | has granted | - | - | false | auto | - | - | - | - |

---

## Entity: user_roles

Many-to-many mapping between users and roles

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `user_roles` |
| singular | Singular | user_role |
| plural | Plural | user_roles |
| singular_label | Singular Label | User Role |
| plural_label | Plural Label | User Roles |
| module_id | Module | 1 |
| icon_name | Icon | user-check |
| description | Description | Many-to-many mapping between users and roles |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `computed` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `id` |
| label_column_label | Label Column Label | Id |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | false |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | junction |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | text | Id | Generated identifier (user_id.role_id) | string | true | - | 1 | readonly | default | id | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `user_id` (core) | parent | User | - | integer | false | - | 10 | required | default | core | false | - | 2 | users | cascade | has roles | Role | Roles | false | auto | - | - | - | - |
| `role_id` (core) | parent | Role | - | integer | false | - | 20 | required | default | core | false | - | 2 | roles | cascade | assigned to | User | Users | false | auto | - | - | - | - |
| `assigned_at` (core) | date-time | Assigned At | - | string | false | - | 30 | disabled | default | core | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `assigned_by` (core) | reference | Assigned By | The user who made the assignment. The database records the caller; a client cannot set or change it. | integer | false | - | 40 | disabled | default | core | false | - | 2 | users | clear | has assigned | - | - | false | auto | - | - | - | - |

---

## Entity: users

Users and agents

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `users` |
| singular | Singular | user |
| plural | Plural | users |
| singular_label | Singular Label | User |
| plural_label | Plural Label | Users |
| module_id | Module | 1 |
| icon_name | Icon | users |
| description | Description | Users and agents |
| view_permission | View Permission | `user:read` |
| edit_permission | Edit Permission | `user:manage` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `display_name` |
| label_column_label | Label Column Label | Display Name |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | true |
| entity_type | Entity Type | operational_record |
| name_sort | Name Sort | 100 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 1 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `external_id` (core) | text | External Identity | Identity: the JWT sub claim from the authentication provider, or entra.<tenant id>.<object id> for a Microsoft Entra ID token. Never empty: a human user must bring one, and an agent inserted without one gets agent:<uuid>. | string | false | - | 10 | readonly | default | core | true | - | 2 | - | - | has | - | - | true | auto | - | - | - | - |
| `email` (core) | email | Email | - | string | false | - | 20 | default | default | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `first_name` (core) | text | First Name | - | string | false | - | 22 | default | default | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `last_name` (core) | text | Last Name | - | string | false | - | 23 | default | default | core | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `display_name` (label) | text | Display Name | - | string | false | - | 25 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `roles` (core) | multi-reference | Roles | The roles assigned to this user | array | false | - | 28 | default | default | core | false | - | 2 | user_roles:role_id | - | assigned to | - | - | false | auto | - | - | - | - |
| `is_disabled` (core) | boolean | Is Disabled | A disabled user holds no permissions, and get_userinfo and every other request refuse them with 42501 (hint code 90013) | boolean | false | false | 30 | default | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `is_agent` | boolean | Is Agent | A service principal (agent) rather than a person | boolean | false | false | 32 | default | default | - | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `settings` (core) | json | Settings | - | json | false | - | 35 | default | w | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `last_seen` (core) | date-time | Last Seen | - | string | false | - | 60 | disabled | default | core | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `is_active` (filter) | filter | Active | Users who can sign in, people and agents alike: not disabled | boolean | false | - | 105 | disabled | default | filter | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | {"filter":{"==":[{"var":"is_disabled"},false]}} |
| `is_active_user` (filter) | filter | Active users | People who can sign in: not disabled, and not an agent | boolean | false | - | 110 | disabled | default | filter | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | {"filter":{"and":[{"==":[{"var":"is_disabled"},false]},{"==":[{"var":"is_agent"},false]}]}} |
| `is_active_agent` (filter) | filter | Active agents | Agents (service principals) that can sign in: not disabled | boolean | false | - | 120 | disabled | default | filter | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | {"filter":{"and":[{"==":[{"var":"is_disabled"},false]},{"==":[{"var":"is_agent"},true]}]}} |

---

## Entity: webhook_receiver_logs

Log of webhook receiver events

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `webhook_receiver_logs` |
| singular | Singular | webhook_receiver_log |
| plural | Plural | webhook_receiver_logs |
| singular_label | Singular Label | Webhook Receiver Log |
| plural_label | Plural Label | Webhook Receiver Logs |
| module_id | Module | 1 |
| icon_name | Icon | logs |
| description | Description | Log of webhook receiver events |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `label` |
| label_column_label | Label Column Label | Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | true |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | operational_record |
| name_sort | Name Sort | 900 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `webhook_receiver_id` | parent | Webhook Receiver | - | integer | false | - | 5 | default | default | - | false | - | 2 | webhook_receivers | cascade | has logs | - | - | false | auto | - | - | - | - |
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `message_id` | text | Message | The sender's webhook-id header, or a key derived from the request when it sends none. A delivery whose message_id already succeeded is skipped. | string | false | - | 10 | default | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `label` (label) | text | Label | - | string | false | - | 20 | default | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `webhook_timestamp` | date-time | Webhook Timestamp | Timestamp from webhook source | string | false | - | 30 | default | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `received_timestamp` | date-time | Received Timestamp | - | string | false | CURRENT_TIMESTAMP | 40 | disabled | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `payload` | json | Payload | - | json | false | - | 50 | default | w | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `result` | enum | Result | Processing result: 10=success, 20=signature failed, 30=invalid JSON, 40=target table not found, 50=insert failed, 60=JSONata transform error | string | false | 10 | 60 | default | default | - | false | [{"label":"Success","value":"10"},{"label":"Signature failed","value":"20"},{"label":"Invalid JSON","value":"30"},{"label":"Target table not found","value":"40"},{"label":"Insert failed","value":"50"},{"label":"JSONata transform error","value":"60"}] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `error_message` | text | Error Message | - | string | false | - | 70 | default | w | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

## Entity: webhook_receivers

Configuration for webhook endpoints

| field_name | label | value |
|------------|-------|-------|
| table_name | Table Name | `webhook_receivers` |
| singular | Singular | webhook_receiver |
| plural | Plural | webhook_receivers |
| singular_label | Singular Label | Webhook Receiver |
| plural_label | Plural Label | Webhook Receivers |
| module_id | Module | 1 |
| icon_name | Icon | webhook |
| description | Description | Configuration for webhook endpoints |
| view_permission | View Permission | `admin` |
| edit_permission | Edit Permission | `admin` |
| id_column | Id Column | `id` |
| id_type | Id Type | `auto_increment` |
| type_prefix | Type Prefix | - |
| type_digits | Type Digits | 0 |
| id_refentity | Base Entity | - |
| label_column | Label Column | `label` |
| label_column_label | Label Column Label | Label |
| label_parent | Label Parent | - |
| order_column | Order Column | - |
| managed | Managed | true |
| searchable | Searchable | true |
| is_child | Is Child | false |
| edit_mode | Edit Mode | auto |
| cube_mode | Cube Mode | auto |
| audit_log | Audit Log | false |
| entity_type | Entity Type | catalog |
| name_sort | Name Sort | 440 |
| catalog_entity_code | Catalog Entity Code | - |
| catalog_owner_module | Catalog Owner Module | - |
| attachable | Attachable | false |
| attach_permission | Attach Permission | - |
| attach_on_target_delete | Attach On Target Delete | - |
| link_of | Link Of | - |
| catalog_entity_aliases | Catalog Entity Aliases | - |
| computed_fields | Computed Fields | - |
| validation_rules | Validation Rules | - |
| select_rule | Select Rule | - |

### Fields

| field_name | format | title | description | type | is_pk | default_value | field_order | input_type | width | ctype | searchable | enum_values | precision | reference_table | reference_delete_mode | relationship_label | singular_label_parent | plural_label_parent | unique_value | cube_type | catalog_field_code | input_type_rule | rollup | filter |
|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|------------|
| `id` 🔑 (id) | int64 | Id | - | integer | true | - | 10 | readonly | default | id | false | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `table_name` | reference | Entity | Target table for webhook data | string | false | - | 10 | default | default | - | false | - | 2 | entities | cascade | has receivers | - | - | false | auto | - | - | - | - |
| `description` | text | Description | - | string | false | - | 20 | default | w | - | true | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `label` (label) | text | Label | - | string | false | - | 20 | required | default | label | true | - | 2 | - | - | has | - | - | false | auto | - | - | - | - |
| `auth_type` | enum | Authentication Type | hmac = HMAC signature over the body; header = expected value in a named header | string | false | none | 30 | default | default | - | false | [{"label":"None","value":"none"},{"label":"HMAC signature","value":"hmac"},{"label":"Header value","value":"header"}] | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `secret` | text | Secret | - | string | false | - | 40 | default | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `header_name` | text | Header Name | Custom header name for authentication | string | false | - | 45 | default | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `header_value` | text | Header Value | Expected value for custom header authentication | string | false | - | 46 | default | default | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |
| `jsonata` | jsonata | JSONata Expression | Optional JSONata expression to transform incoming data | string | false | - | 50 | default | w | - | false | - | 2 | - | - | - | - | - | false | auto | - | - | - | - |

---

