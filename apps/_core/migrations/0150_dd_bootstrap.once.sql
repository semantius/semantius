-- =====================================================
-- DATA DICTIONARY BOOTSTRAP
-- =====================================================
-- Runs once: the entities rows of the eleven core tables, the CHECK constraints
-- of entities and fields, and the fields rows of the core tables. The
-- data dictionary's own triggers do not exist yet, so the steps they would have
-- taken for these tables run in 0240_dd_bootstrap_complete.once.sql.

-- =====================================================
-- SEED CORE TABLES METADATA
-- =====================================================
-- Add metadata for core RBAC and dynamic table system tables
-- These are marked with a non-empty ctype (core) to indicate they are protected system columns

-- Insert entities metadata for core tables
--
-- entity_type: the pure junctions are stamped explicitly (entity_type='junction' is authoritative; see
-- dd_is_junction in 0180_managed_enable.sql). The structural test is two parent FK legs with no relationship payload of their
-- own — audit/provenance columns (assigned_at/assigned_by, granted_at/granted_by, origin, created_at)
-- don't count. permission_hierarchy qualifies: its two legs both point at permissions and its only
-- non-leg fields are origin (provenance) and created_at (audit). Stamping it is authoritative — the
-- dd_is_junction heuristic alone would miss it because origin is not an audit-named/ctype column.
-- The link entities <entity>_links are stamped polymorph_junction by 0450_attachables.sql, not here.
-- This seed runs before the entity_type-watching triggers (0180_managed_enable.sql); the
-- label-function backfill in 0240_dd_bootstrap_complete.once.sql then builds the junction-shaped
-- labels for all entities. The other core tables are catalog (definitions admins maintain and other
-- rows point to), except users, which is operational_record: the actors themselves, provisioned at
-- sign-in and edited under user:manage rather than admin.
--
-- roles is seen with public:read, so that a user can give a task a role, whose
-- members it then waits for, and see which role a task has
-- (0460_tasks_files_comments.jsonc). Who holds a role stays admin-only, in
-- user_roles.
--
-- Rule 90702 accepts an empty module_slug: auto_set_module_slug (0070_rbac_schema.sql) derives one
-- from module_name, and a
-- name with no ASCII letter or digit derives nothing, which leaves the column default.
--
-- modules carries a select_rule: a module row is visible to an administrator
-- and to whoever holds that row's own view_permission. A non-empty select_rule
-- replaces the entity's view_permission for row access, so the entity's
-- view_permission ('admin') then only decides who sees the modules entity
-- itself: its row here, and its schema through get_schema() and its siblings.
-- Expressing the rule as metadata rather than as a policy a migration declares is what
-- lets get_record_by_id and set_record, which apply the data dictionary's
-- predicate, return exactly what RLS returns.
--
-- entities carries one as well. The row of an entity, with its rules and the
-- names of its permissions, is visible to a holder of admin and to a holder of
-- the row's own view_permission or edit_permission: an editor has to find the
-- entity to write its records. For an is_a or has_a entity the base has to be
-- visible too, which the rule asks by reading the base's row through
-- set_record: get_record_by_id applies this same rule to that row, and so on
-- up to the root, because a record is stored at every level and an entity
-- whose base the caller may not see is not one it can read. Anybody else
-- learns nothing from the catalog about the entity. dd_entity_viewable asks
-- the same question, so get_schema() and its siblings answer as for a missing
-- entity exactly when the row is hidden here.
--
-- A field row is visible exactly when the entities row its table_name points
-- at is. build_select_rule_policy (0210_computed_validation.sql) writes that
-- rule into the policies of fields as one semi-join on entities, and
-- get_record_by_id (0160_dd_functions.sql) asks the same question. It is built
-- in rather than metadata because a select_rule on fields would read the
-- entities row through set_record once per field row.
INSERT INTO entities (table_name, singular, plural, singular_label, plural_label, description, module_id, view_permission, edit_permission, id_column, label_column, validation_rules, entity_type, audit_log, order_column, select_rule, id_type, icon_name, name_sort)
VALUES 
    ('entities', 'entity', 'entities', 'Entity', 'Entities', 'Catalog of tables in Semantius', (SELECT id FROM modules WHERE module_name = '_core'), 'public:read', 'admin', 'table_name', 'singular_label',
     '[{"code":"90201","message":"catalog_entity_code is write-once: it cannot be changed once set","source_module":"platform","jsonlogic":{"if":[{"value_changed":"catalog_entity_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_entity_code"},""]}]},true]}},{"code":"90233","message":"id_type is set when an entity is created and cannot be changed","source_module":"platform","jsonlogic":{"if":[{"value_changed":"id_type"},{"==":[{"var":"$old"},null]},true]}},{"code":"90253","message":"id_column is set when an entity is created and cannot be changed","source_module":"platform","jsonlogic":{"if":[{"value_changed":"id_column"},{"==":[{"var":"$old"},null]},true]}},{"code":"90245","message":"type_prefix of an is_a entity is set when it is created","source_module":"platform","jsonlogic":{"if":[{"and":[{"==":[{"var":"id_type"},"is_a"]},{"value_changed":"type_prefix"}]},{"==":[{"var":"$old"},null]},true]}}]'::jsonb, 'catalog', TRUE, '',
     '{"or": [{"has_permission": "admin"}, {"and": [{"or": [{"has_permission": {"var": "view_permission"}}, {"has_permission": {"var": "edit_permission"}}]}, {"or": [{"!": [{"var": "id_refentity"}]}, {"set_record": ["base", "entities", {"var": "id_refentity"}, {"!!": [{"var": "base"}]}]}]}]}]}'::jsonb,
     'text', 'table', '220'),
    ('fields', 'field', 'fields', 'Field', 'Fields', 'Catalog of the fields that make up a table', (SELECT id FROM modules WHERE module_name = '_core'), 'public:read', 'admin', 'id', 'title',
     '[{"code":"90202","message":"catalog_field_code is write-once: it cannot be changed once set","source_module":"platform","jsonlogic":{"if":[{"value_changed":"catalog_field_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_field_code"},""]}]},true]}}]'::jsonb, 'catalog', TRUE, 'field_order', '{}'::jsonb, 'computed', 'columns-3', '900'),
    ('users', 'user', 'users', 'User', 'Users', 'Users and agents', (SELECT id FROM modules WHERE module_name = '_core'), 'user:read', 'user:manage', 'id', 'display_name', '[]'::jsonb, 'operational_record', TRUE, '', '{}'::jsonb, 'auto_increment', 'users', '100'),
    ('modules', 'module', 'modules', 'Module', 'Modules', 'Groups of related tables and permissions', (SELECT id FROM modules WHERE module_name = '_core'), 'admin', 'admin', 'id', 'module_name',
     '[{"code":"90701","message":"catalog_module_code is write-once: it cannot be changed once set","source_module":"platform","jsonlogic":{"if":[{"value_changed":"catalog_module_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_module_code"},""]}]},true]}},{"code":"90702","message":"module_slug must be lowercase, start with a letter or digit, and contain only a-z, 0-9, ''-'' and ''_''","source_module":"platform","jsonlogic":{"or":[{"==":[{"var":"module_slug"},""]},{"is_match":[{"var":"module_slug"},"^[a-z0-9][a-z0-9_-]*$"]}]}}]'::jsonb, 'catalog', TRUE, '', '{"or": [{"has_permission": "admin"}, {"has_permission": {"var": "view_permission"}}]}'::jsonb, 'auto_increment', 'blocks', '200'),
    ('roles', 'role', 'roles', 'Role', 'Roles', 'Groups of permissions that can be assigned to users', (SELECT id FROM modules WHERE module_name = '_core'), 'public:read', 'admin', 'id', 'role_name',
     '[{"code":"90203","message":"roles.origin is set on INSERT and cannot be changed","source_module":"platform","jsonlogic":{"if":[{"value_changed":"origin"},{"==":[{"var":"$old"},null]},true]}},{"code":"90204","message":"system role slugs cannot be changed after creation","source_module":"platform","jsonlogic":{"if":[{"and":[{"value_changed":"slug"},{"==":[{"var":"origin"},"system"]}]},{"==":[{"var":"$old"},null]},true]}},{"code":"90206","message":"catalog_role_code is write-once: it cannot be changed once set","source_module":"platform","jsonlogic":{"if":[{"value_changed":"catalog_role_code"},{"or":[{"==":[{"var":"$old"},null]},{"==":[{"var":"$old.catalog_role_code"},""]}]},true]}}]'::jsonb, 'catalog', TRUE, '', '{}'::jsonb, 'auto_increment', 'shield-user', '120'),
    ('permissions', 'permission', 'permissions', 'Permission', 'Permissions', 'System permissions that can be assigned to roles and organized via hierarchy', (SELECT id FROM modules WHERE module_name = '_core'), 'admin', 'admin', 'permission_name', 'permission_name', '[]'::jsonb, 'catalog', TRUE, '', '{}'::jsonb, 'text', 'key-round', '130'),
    ('user_roles', 'user_role', 'user_roles', 'User Role', 'User Roles', 'Many-to-many mapping between users and roles', (SELECT id FROM modules WHERE module_name = '_core'), 'admin', 'admin', 'id', 'id', '[]'::jsonb, 'junction', TRUE, '', '{}'::jsonb, 'computed', 'user-check', '900'),
    ('role_permissions', 'role_permission', 'role_permissions', 'Role Permission', 'Role Permissions', 'Many-to-many mapping between roles and permissions', (SELECT id FROM modules WHERE module_name = '_core'), 'admin', 'admin', 'id', 'id', '[]'::jsonb, 'junction', TRUE, '', '{}'::jsonb, 'computed', 'shield-check', '900'),
    ('user_permissions', 'user_permission', 'user_permissions', 'User Permission', 'User Permissions', 'Many-to-many mapping between users and permissions for direct per-user permission grants', (SELECT id FROM modules WHERE module_name = '_core'), 'admin', 'admin', 'id', 'id', '[]'::jsonb, 'junction', TRUE, '', '{}'::jsonb, 'computed', 'user-lock', '900'),
    ('permission_hierarchy', 'permission_hierarchy', 'permission_hierarchy', 'Permission Hierarchy', 'Permission Hierarchy', 'Defines permission inclusion (including permission implies included permissions)', (SELECT id FROM modules WHERE module_name = '_core'), 'admin', 'admin', 'id', 'id',
     '[{"code":"90205","message":"permission_hierarchy.origin is set on INSERT and cannot be changed","source_module":"platform","jsonlogic":{"if":[{"value_changed":"origin"},{"==":[{"var":"$old"},null]},true]}}]'::jsonb, 'junction', TRUE, '', '{}'::jsonb, 'computed', 'list-tree', '900'),
    -- The target entities of the attachable entities (0450_attachables.sql),
    -- which the administrator switches on. Catalog facts, read and written as
    -- the rows of fields are: a row is seen by whoever sees the rows of both its
    -- entities in entities (build_select_rule_policy), and written with admin.
    ('entity_attachables', 'entity_attachable', 'entity_attachables', 'Entity Attachable', 'Entity Attachables', 'The target entities whose records the records of an attachable entity can be attached to', (SELECT id FROM modules WHERE module_name = '_core'), 'public:read', 'admin', 'id', 'id', '[]'::jsonb, 'junction', TRUE, '', '{}'::jsonb, 'computed', 'paperclip', '900');

-- =====================================================
-- ADD ENUM CONSTRAINTS AND INSERT FIELD METADATA USING DRY PRINCIPLE
-- =====================================================
-- Define enum value arrays ONCE and use for both CHECK constraints and field metadata
-- This ensures no duplication and maintains consistency

DO $$
DECLARE
  -- Define all enum value arrays in one place
  format_values TEXT[] := ARRAY(
    SELECT k FROM json_object_keys(common.dd_formats()) WITH ORDINALITY AS t(k, n) ORDER BY n
  );
  input_type_values TEXT[] := ARRAY['default', 'required', 'readonly', 'disabled', 'hidden'];
  -- These values are codes, so their enum_values carry a display label per
  -- value; the CHECK constraints take the values alone.
  width_entries JSONB := '[{"value": "default", "label": "Automatic"}, {"value": "s", "label": "Small"},
                           {"value": "m", "label": "Medium"}, {"value": "w", "label": "Wide"}]';
  width_values TEXT[] := ARRAY(
    SELECT e ->> 'value' FROM jsonb_array_elements(width_entries) WITH ORDINALITY AS t(e, n) ORDER BY n
  );
  -- rollup (0440_rollup.sql), computed (0210_computed_validation.sql) and filter
  -- (0180_managed_enable.sql) are derived from a rollup definition, from the
  -- entity's computed_fields and from a field of format filter; they are the
  -- managed markers that do not make a core column (dd_ctype_is_core).
  -- computed_label is derived the same way for the label column, and stays core
  -- like label.
  -- attached_to marks the field of an attachable entity that holds its parent
  -- (0450_attachables.sql), which the data dictionary creates, and is core.
  -- assignee marks a reference to users or roles that names who a record of
  -- an attachable entity is assigned to; it is the one marker a request
  -- may set and clear (lock_field_ctype), and it is not core.
  ctype_entries JSONB := '[{"value": "", "label": "Regular field"}, {"value": "id", "label": "Primary key"},
                           {"value": "label", "label": "Display label"}, {"value": "audit", "label": "Audit column"},
                           {"value": "core", "label": "System column"},
                           {"value": "rollup", "label": "Rollup (aggregated by the database)"},
                           {"value": "computed", "label": "Computed (by a rule of the entity)"},
                           {"value": "computed_label", "label": "Computed display label (by a rule of the entity)"},
                           {"value": "attached_to", "label": "Attached to (the parent record)"},
                           {"value": "assignee", "label": "Assignee (who the record is assigned to)"},
                           {"value": "filter", "label": "Filter (computed by the database)"}]';
  ctype_values TEXT[] := ARRAY(
    SELECT e ->> 'value' FROM jsonb_array_elements(ctype_entries) WITH ORDINALITY AS t(e, n) ORDER BY n
  );
  reference_delete_mode_entries JSONB := '[{"value": "", "label": "Not set"},
                                           {"value": "restrict", "label": "Restrict (block the delete)"},
                                           {"value": "clear", "label": "Clear (set this field to empty)"},
                                           {"value": "cascade", "label": "Cascade (delete this record too)"}]';
  reference_delete_mode_values TEXT[] := ARRAY(
    SELECT e ->> 'value' FROM jsonb_array_elements(reference_delete_mode_entries) WITH ORDINALITY AS t(e, n) ORDER BY n
  );
  edit_mode_values TEXT[] := ARRAY['auto', 'sidebar', 'modal', 'page'];
  cube_mode_values TEXT[] := ARRAY['disabled', 'auto'];
  cube_type_values TEXT[] := ARRAY['auto', 'dimension', 'measure', 'disabled'];
BEGIN
  -- Add enum constraints
  EXECUTE format(
    'ALTER TABLE fields ADD CONSTRAINT valid_format CHECK (format = ANY(%L))',
    format_values
  );

  EXECUTE format(
    'ALTER TABLE fields ADD CONSTRAINT valid_input_type CHECK (input_type = ANY(%L))',
    input_type_values
  );
  
  EXECUTE format(
    'ALTER TABLE fields ADD CONSTRAINT valid_width CHECK (width = ANY(%L))',
    width_values
  );
  
  EXECUTE format(
    'ALTER TABLE fields ADD CONSTRAINT valid_ctype CHECK (ctype = ANY(%L))',
    ctype_values
  );
  
  EXECUTE format(
    'ALTER TABLE fields ADD CONSTRAINT valid_reference_delete_mode CHECK (reference_delete_mode = ANY(%L))',
    reference_delete_mode_values
  );

  EXECUTE format(
    'ALTER TABLE entities ADD CONSTRAINT valid_edit_mode CHECK (edit_mode = ANY(%L))',
    edit_mode_values
  );

  EXECUTE format(
    'ALTER TABLE entities ADD CONSTRAINT valid_cube_mode CHECK (cube_mode = ANY(%L))',
    cube_mode_values
  );

  EXECUTE format(
    'ALTER TABLE fields ADD CONSTRAINT valid_cube_type CHECK (cube_type = ANY(%L))',
    cube_type_values
  );
  
  -- Insert field metadata for fields table using the same enum arrays
  -- Note: fields table has a generated primary key (id = table_name || '.' || field_name)
  -- All field definitions for the fields table are consolidated here with NO duplication
  -- input_type_rule: the format-dependent fields default to 'hidden' and become visible/required
  -- only when the selected format makes them meaningful.
  INSERT INTO fields (table_name, field_name, title, description, default_value, format, is_pk, field_order, input_type, width, ctype, searchable, enum_values, reference_table, reference_delete_mode, relationship_label, input_type_rule)
  VALUES
      ('fields', 'id',                   'Id',                   'Generated identifier (table_name.field_name)',                           '',         'text',      TRUE,  10,     'readonly', 'default', 'id',    FALSE, NULL,                            '',          '',        '', '{}'::jsonb),
      ('fields', 'table_name',           'Entity',           '',                                                                       '',         'parent',    FALSE, 20,     'default',  'default', 'core',  TRUE,  NULL,                            'entities',  'cascade', 'has fields', '{}'::jsonb),
      ('fields', 'field_name',           'Field Name',           'Physical column name in database',                                       '',         'text',      FALSE, 30,     'required', 'default', 'core',  TRUE,  NULL,                            '',          '',        '', '{"if":[{"and":[{"==":[{"substr":[{"var":"table_name"},-6]},"_links"]},{"or":[{"==":[{"var":"field_name"},{"cat":[{"substr":[{"var":"table_name"},0,-6]},"_id"]}]},{"==":[{"var":"field_name"},"is_parent"]}]}]},"readonly","required"]}'::jsonb),
      ('fields', 'format',               'Format',               '',                                   'text',     'enum',      FALSE, 40,     'required', 'default', 'core',  FALSE, to_jsonb(format_values),         '',          '',        '', '{"if":[{"and":[{"==":[{"substr":[{"var":"table_name"},-6]},"_links"]},{"or":[{"==":[{"var":"field_name"},{"cat":[{"substr":[{"var":"table_name"},0,-6]},"_id"]}]},{"==":[{"var":"field_name"},"is_parent"]}]}]},"readonly","required"]}'::jsonb),
      ('fields', 'title',                'Title',                'Display name of the field. Left empty, it is generated from field_name (address_line_1 -> Address Line 1); on an entity''s label field, without a leading entity name (company_name on companies -> Name).', '',         'text',      FALSE, 50,     'default',  'default', 'label', TRUE,  NULL,                            '',          '',        '', '{}'::jsonb),
      ('fields', 'description',          'Description',          '',                                                                       '',         'text',      FALSE, 60,     'default',  'w',       'core',  TRUE,  NULL,                            '',          '',        '', '{}'::jsonb),
      ('fields', 'is_pk',                'Is Primary Key',       'Cannot change after the field is created',                                                                       '',         'boolean',   FALSE, 70,     'default',  'default', 'core',  FALSE, NULL,                            '',          '',        '', '{}'::jsonb),
      ('fields', 'default_value',        'Default Value',        'Column default: a literal value or one of the argument-less SQL expressions the data dictionary accepts, such as CURRENT_TIMESTAMP',                                                                       '',         'text',      FALSE, 90,     'hidden',   'default', 'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"in":[{"var":"format"},["boolean","file","filter"]]},"hidden","default"]}'::jsonb),
      ('fields', 'field_order',          'Field Order',          '',                                                                       '',         'int32',     FALSE, 100,    'default',  'default', 'core',  FALSE, NULL,                            '',          '',        '', '{}'::jsonb),
      ('fields', 'input_type',           'Input Type',           'How the UI presents the field for input; input_type_rule can override it per record. On a required field with no input_type_rule, the database also refuses a missing value; a number, boolean or duration always has one, except a rating of 0.',                                                                       'default',  'enum',      FALSE, 110,    'required', 'default', 'core',  FALSE, to_jsonb(input_type_values),     '',          '',        '', '{"if":[{"and":[{"==":[{"substr":[{"var":"table_name"},-6]},"_links"]},{"==":[{"var":"field_name"},"attached_to"]}]},"readonly","required"]}'::jsonb),
      ('fields', 'width',                'Width',                'default (automatic), s (small), m (medium), w (wide)',                                                                       'default',  'enum',      FALSE, 120,    'required', 'default', 'core',  FALSE, width_entries,                  '',          '',        '', '{}'::jsonb),
      ('fields', 'ctype',                'Column Type',          'Special column type: id, label, audit and core mark a column the data dictionary protects; rollup marks a field whose value the database aggregates from its rollup definition, computed a field whose value one of the entity''s computed_fields rules writes, computed_label the label column when such a rule writes it, attached_to the field holding the record reference of an attachable record''s parent, set on insert and never changed, assignee a reference to users or roles that names who the records are assigned to, which counts while the entity is attachable, and filter a field of format filter, whose value the generated function <field>(<entity>) computes from its filter definition. A form shows rollup, computed, computed_label and filter fields disabled. Derived, never set directly, except assignee, which may be set and cleared.', '',         'enum',      FALSE, 130,    'default',  'default', 'core',  FALSE, ctype_entries,                  '',          '',        '', '{}'::jsonb),
      ('fields', 'searchable',           'Searchable',           'Whether the field''s text is part of the entity''s full-text search (search_vector). Left out on insert, it is true for a text or multiline field and false for any other. The label field an entity is created with is searchable, except on a link table, whose label stays empty. Changing the searchable fields of an entity rewrites its table.', '',         'boolean',   FALSE, 150,    'hidden',   'default', 'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"in":[{"var":"format"},["string","text","multiline","markdown","html","code"]]},"default","hidden"]}'::jsonb),
      ('fields', 'enum_values',          'Enum Values',          'JSON array in display order. Each entry is a value or a {"value", "label"} object with an optional "description", "color" and "icon", e.g. ["active", {"value": "on_hold", "label": "On hold", "color": "amber"}]',                                      '',         'json',      FALSE, 160,    'hidden',   'w',       'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"==":[{"var":"format"},"enum"]},"required","hidden"]}'::jsonb),
      ('fields', 'precision',            'Precision',            'Decimal scale (digits after the decimal point) used when generating NUMERIC columns for number formats',  '2',        'int32',     FALSE, 170,    'hidden',   'default', 'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"==":[{"var":"format"},"number"]},"required","hidden"]}'::jsonb),
      ('fields', 'reference_table',      'Reference Table',      'Entity this field references, by table name, optionally followed by a colon and the name of a boolean or filter field of that entity (users:is_active_user). The field only narrows the records a lookup offers; records that do not match it are still accepted. On a multi-reference, the junction entity that holds its values instead, as <junction> or <junction>:<field>: the field is the junction''s parent field whose entity the values are keys of, and may be left out when the junction has two parent fields and exactly one of them points at another entity than this field''s; the field the junction resolves to is then stored. Required for reference, parent and multi-reference fields, empty for all others, and must name an existing entity. The entity is set when the field is created and never changed afterward, except that renaming the entity updates it; the filter may be added, changed or removed at any time. The whole value of a multi-reference is set when the field is created, except that renaming the junction or its field updates it.', '',         'text',      FALSE, 180,    'hidden',   'default', 'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"in":[{"var":"format"},["reference","parent","multi-reference"]]},"required","hidden"]}'::jsonb),
      ('fields', 'reference_delete_mode','Reference Delete Mode','What happens to this record when the referenced record is deleted: restrict (the delete is blocked), clear (this field is set to NULL) or cascade (this record is deleted too). Ignored on fields that are not a reference or parent; on one of those, empty acts as restrict. Empty on a multi-reference, whose junction''s parent fields decide what a delete does.',                        '',         'enum',      FALSE, 190,    'hidden',   'default', 'core',  FALSE, reference_delete_mode_entries,  '', '',     '', '{"if":[{"in":[{"var":"format"},["reference","parent"]]},"required","hidden"]}'::jsonb),
      ('fields', 'relationship_label',   'Relationship Label',   'Verb describing what the referenced entity does to/with this entity (e.g. employs, heads). Used for ER diagram and navigation labels.', 'has',      'text',      FALSE, 200,    'hidden',   'default', 'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"in":[{"var":"format"},["reference","parent","multi-reference"]]},"required","hidden"]}'::jsonb),
      ('fields', 'singular_label_parent','Singular Label Parent','Custom singular label for this entity''s records where the parent entity lists them, when format is parent; overrides this entity''s singular_label there when set','',        'text',      FALSE, 210,    'hidden',   'default', 'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"==":[{"var":"format"},"parent"]},"default","hidden"]}'::jsonb),
      ('fields', 'plural_label_parent',  'Plural Label Parent',  'Custom plural label for this entity''s records where the parent entity lists them, when format is parent; overrides this entity''s plural_label there when set', '',         'text',      FALSE, 220,    'hidden',   'default', 'core',  FALSE, NULL,                            '',          '',        '', '{"if":[{"==":[{"var":"format"},"parent"]},"default","hidden"]}'::jsonb),
      ('fields', 'unique_value',         'Unique Value',         'When enabled, values in this column must be unique. NULL and empty strings are not checked.', '', 'boolean', FALSE, 230, 'hidden',  'default', 'core', FALSE, NULL,                           '',          '',        '', '{"if":[{"in":[{"var":"format"},["boolean","multiline","markdown","html","code","json","file","jsonlogic","jsonlogic-select","filter","jsonlogic-filter","jsonlogic-validation","jsonlogic-computed","jsonlogic-input-type","jsonlogic-rollup","object","array"]]},"hidden","default"]}'::jsonb),
      ('fields', 'cube_type',            'Cube Type',            'Role of the field in the generated OLAP cube (dimension or measure); auto lets the platform choose, disabled leaves the field out',                                                                       'auto',     'enum',      FALSE, 240,    'required', 'default', 'core',  FALSE, to_jsonb(cube_type_values),      '',          '',        '', '{}'::jsonb),
      ('fields', 'input_type_rule',      'Input Type Rule',      'JsonLogic rule evaluated client-side against the record being edited. It returns an input_type (default, required, readonly, disabled or hidden) that replaces the static input_type. Empty = no rule.', '',         'jsonlogic-input-type', FALSE, 265,    'default',  'w',       'core',  FALSE, NULL,                            '',          '',        '', '{}'::jsonb),
      ('fields', 'catalog_field_code',   'Catalog Field Code',   'Stable design-time field identity (blueprint field name, e.g. status); the field-rename join key. Write-once: set on create or filled once while empty, then never changed. Empty = not generated from a catalog spec.', '', 'text', FALSE, 260, 'default', 'default', 'core', FALSE, NULL,           '',          '',        '', '{}'::jsonb),
      ('fields', 'rollup',               'Rollup',               'Rollup definition, empty for an ordinary field. Keys: link_field (<child entity>.<reference or parent field pointing at this entity>), function (sum, min, max, avg or count), value_field (a field of the child; not with count), filter (JsonLogic over the child record, restricted to and, or, !, !!, comparisons, in, var and, as values, the date operators date_add, date_diff, date_part, date_trunc, to_date and date_format; optional) and include_hidden_rows (true accepts aggregating child records that readers of this entity may not see). The field keeps an ordinary format that fits the result: an integer format or number for count, one with the value field''s column type for min and max, a numeric format for sum, and number, float or double for avg; precision is copied from a number value field. The database maintains the column and sets ctype to rollup.', '', 'jsonlogic-rollup', FALSE, 270, 'default', 'w', 'core', FALSE, NULL, '', '', '', '{"if":[{"==":[{"var":"format"},"filter"]},"hidden","default"]}'::jsonb),
      ('fields', 'filter',               'Filter',               'Filter definition of a field of format filter, empty for every other field. Key: filter (JsonLogic over the entity''s record, restricted to and, or, !, !!, comparisons, in, var and, as values, the date operators date_add, date_diff, date_part, date_trunc, to_date and date_format, the request variables $now and $today, and $user_id and $role_ids to test an integer column for the caller: == or != $user_id, in $role_ids). The field has no column: the database generates the function <field>(<entity>), which tells whether a record matches and which PostgREST serves as a computed column (GET /<entity>?<field>=eq.true; a filter is only checked for true, and its opposite is a second filter with the inverted rule), and sets ctype to filter.', '', 'jsonlogic-filter', FALSE, 280, 'hidden', 'w', 'core', FALSE, NULL, '', '', '', '{"if":[{"==":[{"var":"format"},"filter"]},"required","hidden"]}'::jsonb),
      ('fields', 'created_at',           'Created At',           '',                                                                       '',         'date-time', FALSE, 999996, 'disabled', 'default', 'audit', FALSE, NULL,                            '',          '',        '', '{}'::jsonb),
      ('fields', 'updated_at',           'Updated At',           '',                                                                       '',         'date-time', FALSE, 999990, 'disabled', 'default', 'audit', FALSE, NULL,                            '',          '',        '', '{}'::jsonb);

  -- Insert edit_mode field metadata for entities table (uses edit_mode_values defined above)
  INSERT INTO fields (table_name, field_name, title, description, default_value, format, is_pk, field_order, input_type, width, ctype, searchable, enum_values, reference_table, reference_delete_mode, relationship_label)
  VALUES
      ('entities', 'edit_mode', 'Edit Mode', '', 'auto', 'enum', FALSE, 210, 'default', 's', 'core', FALSE, to_jsonb(edit_mode_values), '', '', ''),
      ('entities', 'cube_mode', 'Cube Mode', '', 'auto', 'enum', FALSE, 220, 'default', 's', 'core', FALSE, to_jsonb(cube_mode_values), '', '', '');

END $$;

-- The form shows readonly exactly what protect_link_entity
-- (0450_attachables.sql) refuses to change on a link entity, which says why
-- each is locked; everywhere else these fields keep their own input_type.
-- link_of is readonly on every entity already. The input_type_rule of each of
-- these rows, here and in the fields rows of fields above, says so:
--   entities        table_name, module_id, view_permission, edit_permission,
--                   managed, entity_type and attachable, on a row whose
--                   link_of is set.
--   fields          field_name and format of a link entity's <entity>_id and
--                   is_parent fields, and input_type of its attached_to. A
--                   fields row carries no link_of, so the rule recognizes a
--                   link entity by its name: a name ending in _links is kept
--                   for link entities (links_name_is_link,
--                   0130_dd_schema.once.sql), and a link entity is always
--                   named <entity>_links, because its name is locked and
--                   follows a rename of its attachable entity.
--
-- Insert fields metadata for entities table
-- entity_type is a closed enum; its enum_values mirror the valid_entity_type CHECK inline in
-- CREATE TABLE entities.
INSERT INTO fields (table_name, field_name, title, description, default_value, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, enum_values, input_type_rule)
VALUES
    ('entities', 'table_name',     'Table Name',     'Physical table name in database',                       '',             'text',      TRUE,  10,   'required', 'default', 'id',   TRUE,  '', '',        '', NULL, '{"if":[{"var":"link_of"},"readonly","required"]}'::jsonb),
    ('entities', 'singular',       'Singular',       'Singular form of table name (auto-derived from table_name when blank on insert)', '', 'text',      FALSE, 20,  'default',  'default', 'core', TRUE,  '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'plural',         'Plural',         'Plural form of table name, auto-assigned to table_name','',             'text',      FALSE, 30,  'readonly', 'default', 'core', TRUE,  '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'singular_label', 'Singular Label', 'Human-readable singular label for UI/reports (e.g. Customer)',          '',             'text',      FALSE, 40,  'default',  'default', 'label',TRUE,  '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'plural_label',   'Plural Label',   'Human-readable plural label for UI/reports (e.g. Customers)',            '',             'text',      FALSE, 50,  'default',  'default', 'core', TRUE,  '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'icon_name',      'Icon',           '',                                                       '',             'icon',      FALSE, 60,  'default',  'default', 'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'name_sort',      'Name Sort',      'Sort key that orders entities in navigation',            '',             'text',      FALSE, 250,  'default',  'default', 'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'description',    'Description',    '',                                                       '',             'text',      FALSE, 70,  'default',  'w',       'core', TRUE,  '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'module_id',      'Module',      '',                                                       '',             'reference', FALSE, 55,  'required', 'default', 'core', FALSE, 'modules', 'cascade', 'contains', NULL, '{"if":[{"var":"link_of"},"readonly","required"]}'::jsonb),
    ('entities', 'view_permission','View Permission', 'Permission required to SELECT from this table, and, next to the edit permission, to UPDATE and DELETE; a select_rule, when set, takes its place, and on fields the row of the field''s entity in entities does. A holder of it, of the edit permission or of admin sees this entity in the catalog: its entities and fields rows and its schema, for an is_a or has_a entity only when it sees every base as well', 'public:read',  'reference', FALSE, 90,  'default',  'default', 'core', FALSE, 'permissions', 'restrict', 'gates viewing', NULL, '{"if":[{"var":"link_of"},"readonly","default"]}'::jsonb),
    ('entities', 'edit_permission','Edit Permission', 'Permission required to INSERT, UPDATE and DELETE rows of this table; UPDATE and DELETE also need the view permission, or the select_rule when one is set, or on fields the row of the field''s entity in entities. A holder of it sees this entity in the catalog, as a holder of the view permission does', 'admin', 'reference', FALSE, 100,  'default',  'default', 'core', FALSE, 'permissions', 'restrict', 'gates editing', NULL, '{"if":[{"var":"link_of"},"readonly","default"]}'::jsonb),
    ('entities', 'id_column',      'Id Column',      'Name of primary key column',                            'id',           'text',      FALSE, 110, 'default',  'default', 'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'label_column',   'Label Column',   'Name of label/display column',                          'label',        'text',      FALSE, 150, 'default',  'default', 'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'label_column_label', 'Label Column Label', 'Title of the label field. Give it when the entity is created; left empty, it is derived from label_column without the entity''s own name (company_name on companies gives Name, region_description on regions gives Description), except that a column ending in _number, _no, _id or _code keeps it (offer_number gives Offer Number). Always equal to the label field''s title: changing either one changes both.', '', 'text', FALSE, 155, 'default', 'default', 'core', FALSE, '', '', '', NULL, '{}'::jsonb),
    ('entities', 'label_parent',   'Label Parent',   'Names the reference/parent FK that is this entity''s identity spine for the composed _label. Empty = intrinsic/self-identifying (composed label = local label).', '', 'text', FALSE, 160, 'default', 'default', 'core', FALSE, '', '', '', NULL, '{}'::jsonb),
    ('entities', 'order_column',   'Order Column',   'Store a fixed row order in this column',                '',             'text',      FALSE, 170, 'default',  'default', 'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'managed',        'Managed',        'When disabled, changes to this entity and its fields run no DDL',       'true',         'boolean',   FALSE, 180, 'default',  'default', 'core', FALSE, '', '',        '', NULL, '{"if":[{"var":"link_of"},"readonly","default"]}'::jsonb),
    ('entities', 'searchable',     'Searchable',     'Auto-computed: true when any field of the entity''s record is searchable, the fields of its is_a or has_a bases included', '',    'boolean',   FALSE, 190, 'disabled', 'default', 'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'is_child',       'Is Child',       'Auto-computed from the parent fields', '',       'boolean',   FALSE, 200, 'disabled', 'default', 'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'audit_log',      'Audit Log',      'When enabled, DML operations on this table are logged to audit_record_logs', 'false', 'boolean', FALSE, 230, 'default', 'default', 'core', FALSE, '', '', 'has', NULL, '{}'::jsonb),
    ('entities', 'computed_fields','Computed Fields', 'JsonLogic derivations evaluated on every write',        '[]',           'jsonlogic-computed', FALSE, 410, 'default',  'w',       'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'validation_rules','Validation Rules','JsonLogic invariants that must hold for the write to succeed','[]',   'jsonlogic-validation', FALSE, 420, 'default',  'w',       'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'select_rule',    'Select Rule',    'JsonLogic rule for the per-row SELECT, UPDATE and DELETE RLS policies',         '',             'jsonlogic-select', FALSE, 430, 'default',  'w',       'core', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'entity_type',    'Entity Type',    'What kind of data this entity holds. operational_workflow: records move through a gated lifecycle (even one gated step such as draft to submitted counts). operational_record: everyday business records without such a lifecycle. catalog: reference or lookup data maintained by admins. junction: a pure link between entities through two or more parent fields, with no payload fields of its own. polymorph_junction: the link entity <entity>_links of an attachable entity, with one parent field and attached_to, a record reference to any entity; the data dictionary creates and maintains it. The platform labels the rows of both by the records they link. computed: every field is derived and never written directly. unclassified: not classified yet (the default).', 'unclassified', 'enum', FALSE, 240, 'required', 's', 'core', FALSE, '', '', '', '[{"value": "operational_workflow", "label": "Operational workflow"}, {"value": "operational_record", "label": "Operational record"}, {"value": "catalog", "label": "Catalog"}, {"value": "junction", "label": "Junction"}, {"value": "polymorph_junction", "label": "Polymorph junction"}, {"value": "computed", "label": "Computed"}, {"value": "unclassified", "label": "Unclassified"}]'::jsonb, '{"if":[{"var":"link_of"},"readonly","required"]}'::jsonb),
    ('entities', 'catalog_entity_code',    'Catalog Entity Code',    'Stable canonical identity this entity realizes (domain-map code, e.g. vendors); the rename/dialect/silo join key. table_name holds the deployed name. Write-once: set on create or filled once while empty, then never changed. Empty = not generated from a catalog spec.', '', 'text', FALSE, 290, 'default', 'default', 'core', FALSE, '', '', '', NULL, '{}'::jsonb),
    ('entities', 'catalog_owner_module', 'Catalog Owner Module', 'For an embedded-master placeholder, the slug of the module that should own this entity. Soft pointer (not an FK); empty when this module is the owner or the entity is local.', '', 'text', FALSE, 300, 'default', 'default', 'core', FALSE, '', '', '', NULL, '{}'::jsonb),
    ('entities', 'catalog_entity_aliases', 'Catalog Entity Aliases', 'Reuse/merge record: JSON array of {alias_code, source_domain, source_module, decided}. Append-only. Empty array = never a merge target.', '[]', 'json', FALSE, 400, 'default', 'w', 'core', FALSE, '', '', '', NULL, '{}'::jsonb),
    ('entities', 'created_at',     'Created At',     '',                                                       '',             'date-time', FALSE, 999996, 'disabled', 'default', 'audit', FALSE, '', '',        '', NULL, '{}'::jsonb),
    ('entities', 'updated_at',     'Updated At',     '',                                                       '',             'date-time', FALSE, 999990, 'disabled', 'default', 'audit', FALSE, '', '',        '', NULL, '{}'::jsonb);

-- The key type, its prefix and digits, and the base of an entity. Their own
-- INSERT because they carry an input_type_rule, which the statement above does
-- not list. id_type is readonly once the entity exists (created_at is set by
-- the database, so a record being created has none): rule 90233 refuses the
-- change anyway, and the UI should not offer it. type_prefix is asked for only
-- when the key type is typeid, typenumber or is_a, where it is required, and
-- type_digits only for typenumber. id_refentity is asked for only for is_a and
-- has_a, required while the entity is created and readonly afterwards,
-- because 90241 refuses the change. The inline CHECKs in
-- 0130_dd_schema.once.sql hold their values, for the reason given at
-- valid_entity_type.
INSERT INTO fields (table_name, field_name, title, description, default_value, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, enum_values, input_type_rule)
VALUES
    ('entities', 'id_type', 'Id Type', 'Key type of the table, chosen once when the entity is created. auto_increment: a 64-bit number the database assigns (the default). bigint: a 64-bit number the caller supplies. text: a text key the caller supplies. uuid: a time-ordered UUIDv7 the database assigns. typeid: a prefixed, sortable Typed Id such as acct_01h455vb4pex5vsknk084sn02q, assigned by the database. typenumber: a prefixed number a person can read and type, such as TASK-125, assigned by the database from a counter of the entity. is_a: a subtype of the typeid, typenumber or is_a entity named in id_refentity; each record is exactly one type, shares the key of its base record and carries the subtype''s own prefix. has_a: an optional extension of the typeid or typenumber entity named in id_refentity; a base record has at most one, and it takes the base record''s key. computed: system tables whose key is generated from other columns; not available for new entities.', 'auto_increment', 'enum', FALSE, 120, 'required', 'default', 'core', FALSE, '', '', '', '[{"value": "auto_increment", "label": "Auto-increment number"}, {"value": "bigint", "label": "Number (supplied by the caller)"}, {"value": "text", "label": "Text (supplied by the caller)"}, {"value": "uuid", "label": "UUIDv7"}, {"value": "typeid", "label": "Typed Id"}, {"value": "typenumber", "label": "Typed auto-increment number"}, {"value": "is_a", "label": "Subtype of another entity (is_a)"}, {"value": "has_a", "label": "Extension of another entity (has_a)"}, {"value": "computed", "label": "Computed (system tables only)"}]'::jsonb, '{"if":[{"var":"created_at"},"readonly","required"]}'::jsonb),
    ('entities', 'type_prefix', 'Type Prefix', 'Prefix of the keys of a typeid, typenumber or is_a entity, which says what kind of record a key belongs to. For typeid: up to 63 lowercase letters and underscores, starting and ending with a letter (acct gives acct_01h455vb4pex5vsknk084sn02q). For typenumber: a letter and up to 9 more letters or digits, in either case (TASK gives TASK-125, inc gives inc-7); the case is kept, so INC and inc are two prefixes. An is_a entity takes the kind of its root. Unique among entities. A typeid or typenumber entity may change it later: new ids take the new prefix, existing ids keep theirs, and an id with a prefix the entity gave up is refused on insert. An is_a entity keeps the prefix it was created with, because the prefix is what says which subtype a record is.', '', 'text', FALSE, 130, 'hidden', 'default', 'core', FALSE, '', '', '', NULL, '{"if":[{"in":[{"var":"id_type"},["typeid","typenumber","is_a"]]},"required","hidden"]}'::jsonb),
    ('entities', 'type_digits', 'Type Digits', 'Minimum number of digits of the number in a typenumber key, filled with leading zeros (0 to 18; 0 = no padding): 7 gives INC-0000042. A longer number is never cut. The is_a subtypes of a typenumber entity count with counters of their own (INC-00001, CHG-00001) and use its digits. A change applies to new numbers only, and an id a caller supplies must have the current width, so a re-import of ids written before a change is refused, as with a changed prefix. Numbers have gaps, since an insert that is rolled back has used its number up, and they are given when a record is inserted, not when it commits, so their order is not the order in which records were committed.', '0', 'int32', FALSE, 135, 'hidden', 'default', 'core', FALSE, '', '', '', NULL, '{"if":[{"==":[{"var":"id_type"},"typenumber"]},"default","hidden"]}'::jsonb),
    ('entities', 'id_refentity', 'Base Entity', 'The entity an is_a or has_a entity is based on, whose key its records share. An is_a entity is based on a typeid, typenumber or is_a entity, a has_a entity on a typeid or typenumber entity. Set when the entity is created and never changed; empty for every other key type.', '', 'reference', FALSE, 140, 'hidden', 'default', 'core', FALSE, 'entities', 'restrict', 'is the base of', NULL, '{"if":[{"in":[{"var":"id_type"},["is_a","has_a"]]},{"if":[{"var":"created_at"},"readonly","required"]},"hidden"]}'::jsonb);

-- The attachable settings (0450_attachables.sql), in their own INSERT for
-- the input_type_rule: the attach permission and the parent's delete mode
-- are asked for only on an attachable entity. link_of is the data
-- dictionary's. The inline CHECKs in 0130_dd_schema.once.sql hold their
-- values, for the reason given at valid_entity_type.
INSERT INTO fields (table_name, field_name, title, description, default_value, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, enum_values, input_type_rule)
VALUES
    ('entities', 'attachable', 'Attachable', 'Whether the records of this entity are attached to records of other entities, its target entities (entity_attachables), as comments, files and tasks are. Each record has an optional parent, set when it is created and held in attached_to, and every record it is attached to, its parent among them, in the link entity <entity>_links. A record with a parent is seen by whoever sees the parent and passes the entity''s select_rule, and changed by whoever may edit the parent, or by whoever may see it and created the record, is assigned it (an assignee field) or holds <entity>:manage_all. A record without a parent is seen by its creator, its assignees and holders of <entity>:view_all, and changed by its creator, its assignees and holders of <entity>:manage_all. The data dictionary creates attached_to, the link entity, the two permissions and, for an entity without one, the select_rule. Only a managed entity that is not is_a or has_a and has a name of at most 22 bytes can be attachable; an is_a family is attachable through its root. Cannot change while the entity has records.', 'false', 'boolean', FALSE, 320, 'default', 'default', 'core', FALSE, '', '', '', NULL, '{"if":[{"var":"link_of"},"readonly","default"]}'::jsonb),
    ('entities', 'attach_permission', 'Attach Permission', 'What attaching a record needs on the target record: view, to see it; edit, to see it and to hold the edit permission of its entity. Adding or removing a link also needs the right to change the attachable record. Required on an attachable entity.', '', 'enum', FALSE, 330, 'hidden', 'default', 'core', FALSE, '', '', '', '[{"value": "view", "label": "View the target"}, {"value": "edit", "label": "Edit the target"}]'::jsonb, '{"if":[{"var":"attachable"},"required","hidden"]}'::jsonb),
    ('entities', 'attach_on_target_delete', 'Attach On Target Delete', 'What deleting a record''s parent, held in attached_to, does to the record: cascade deletes it too, as a foreign key cascade does, past its own row-level security; restrict refuses the delete while records have it as their parent. A further record in the link entity loses only the link; a record without a parent stays. Required on an attachable entity.', '', 'enum', FALSE, 340, 'hidden', 'default', 'core', FALSE, '', '', '', '[{"value": "cascade", "label": "Cascade (delete the attached records)"}, {"value": "restrict", "label": "Restrict (block the delete)"}]'::jsonb, '{"if":[{"var":"attachable"},"required","hidden"]}'::jsonb),
    ('entities', 'link_of', 'Link Of', 'The attachable entity whose link entity <entity>_links this is, empty for every other entity. The data dictionary creates, renames and drops a link entity with its attachable entity, and nobody else may change it.', '', 'reference', FALSE, 350, 'readonly', 'default', 'core', FALSE, 'entities', 'cascade', 'has the link entity', NULL, '{}'::jsonb);

-- Predefined filter of entities (format filter, docs/filter-fields.md): a
-- computed column without a column of its own, read as GET
-- /entities?is_attachable=eq.true. 0240_dd_bootstrap_complete.once.sql
-- generates its function once the generator exists. ctype is given here
-- because zz_validate_filter_field, which sets it on every later filter field,
-- does not exist yet. disabled, not readonly: an edit form sends a readonly
-- field back on save, and there is no column to write it to.
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, filter)
VALUES
    ('entities', 'is_attachable', 'Attachable entities', 'Entities whose records are attached to records of other entities, as comments, files and tasks are', 'filter', FALSE, 360, 'disabled', 'default', 'filter', FALSE,
     '{"filter": {"==": [{"var": "attachable"}, true]}}');

-- Insert fields metadata for entity_attachables table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, singular_label_parent, plural_label_parent)
VALUES
    ('entity_attachables', 'id',         'Id',         'Generated identifier (target.attachable)', 'text', TRUE, 1, 'readonly', 'default', 'id', FALSE, '', '', '', '', ''),
    ('entity_attachables', 'target',     'Target',     'The target entity, whose records the records of the attachable entity can be attached to. An is_a base admits the records of its subtypes. Removing it is refused while records are attached there.', 'parent', FALSE, 10, 'required', 'default', 'core', FALSE, 'entities', 'cascade', 'accepts attachments of', 'Attachable', 'Attachables'),
    ('entity_attachables', 'attachable', 'Attachable', 'The attachable entity switched on for the target entity', 'parent', FALSE, 20, 'required', 'default', 'core', FALSE, 'entities:is_attachable', 'cascade', 'can be attached to', 'Target', 'Targets');

-- A multi-reference of entities: the attachable entities switched on for an
-- entity, as a TEXT[] of table names. It has no column; its values are the
-- entity_attachables rows whose target is the entity, read as the computed
-- column attachables and written through the column attachables_set, which
-- the database turns into rows of entity_attachables in the same statement.
-- Both fields of entity_attachables point at entities, so the field that holds
-- the values is named (attachable), and target is the one that points back.
-- validate_reference_table resolves the value here already;
-- 0240_dd_bootstrap_complete.once.sql generates the function, the write column
-- and the triggers once the generator exists.
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
VALUES
    ('entities', 'attachables', 'Attachables', 'The attachable entities whose records can be attached to this entity''s records', 'multi-reference', FALSE, 370, 'default', 'default', 'core', FALSE, 'entity_attachables:attachable', '', 'can be attached to');

-- Insert fields metadata for users table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, default_value, unique_value)
VALUES
    ('users', 'id', 'Id', '', 'int64', TRUE, 1, 'readonly', 'default', 'id', FALSE, '', '', '', FALSE),
    ('users', 'external_id', 'External Identity', 'Identity: the JWT sub claim from the authentication provider, or entra.<tenant id>.<object id> for a Microsoft Entra ID token. Never empty: a human user must bring one, and an agent inserted without one gets agent:<uuid>.', 'text', FALSE, 10, 'readonly', 'default', 'core', TRUE, '', '', '', TRUE),
    ('users', 'email', 'Email', '', 'email', FALSE, 20, 'default', 'default', 'core', TRUE, '', '', '', FALSE),
    ('users', 'first_name', 'First Name', '', 'text', FALSE, 22, 'default', 'default', 'core', TRUE, '', '', '', FALSE),
    ('users', 'last_name', 'Last Name', '', 'text', FALSE, 23, 'default', 'default', 'core', TRUE, '', '', '', FALSE),
    ('users', 'display_name', 'Display Name', '', 'text', FALSE, 25, 'default', 'default', 'label', TRUE, '', '', '', FALSE),
    ('users', 'is_disabled', 'Is Disabled', 'A disabled user holds no permissions, and get_userinfo and every other request refuse them with 42501 (hint code 90013)', 'boolean', FALSE, 30, 'default', 'default', 'core', FALSE, '', '', 'false', FALSE),
    ('users', 'is_agent', 'Is Agent', 'A service principal (agent) rather than a person', 'boolean', FALSE, 32, 'default', 'default', '', FALSE, '', '', 'false', FALSE),
    ('users', 'settings', 'Settings', '', 'json', FALSE, 35, 'default', 'w', 'core', FALSE, '', '', '', FALSE),
    ('users', 'created_at', 'Created At', '', 'date-time', FALSE, 999996, 'disabled', 'default', 'audit', FALSE, '', '', '', FALSE),
    ('users', 'updated_at', 'Updated At', '', 'date-time', FALSE, 999990, 'disabled', 'default', 'audit', FALSE, '', '', '', FALSE),
    -- disabled, not readonly: an edit form sends a readonly field back on save,
    -- which would write the last_seen it loaded over a newer login's.
    ('users', 'last_seen', 'Last Seen', '', 'date-time', FALSE, 60, 'disabled', 'default', 'core', FALSE, '', '', '', FALSE);

-- Predefined filters of users (format filter, docs/filter-fields.md):
-- computed columns without a column of their own, read as GET
-- /users?is_active_agent=eq.true. 0240_dd_bootstrap_complete.once.sql generates
-- their functions once the generator exists. ctype is given here because
-- zz_validate_filter_field, which sets it on every later filter field, does not
-- exist yet. disabled, not readonly, for the reason given at last_seen: an
-- edit form would send the value back, and there is no column to write it to.
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, filter)
VALUES
    ('users', 'is_active', 'Active', 'Users who can sign in, people and agents alike: not disabled', 'filter', FALSE, 105, 'disabled', 'default', 'filter', FALSE,
     '{"filter": {"==": [{"var": "is_disabled"}, false]}}'),
    ('users', 'is_active_user', 'Active users', 'People who can sign in: not disabled, and not an agent', 'filter', FALSE, 110, 'disabled', 'default', 'filter', FALSE,
     '{"filter": {"and": [{"==": [{"var": "is_disabled"}, false]}, {"==": [{"var": "is_agent"}, false]}]}}'),
    ('users', 'is_active_agent', 'Active agents', 'Agents (service principals) that can sign in: not disabled', 'filter', FALSE, 120, 'disabled', 'default', 'filter', FALSE,
     '{"filter": {"and": [{"==": [{"var": "is_disabled"}, false]}, {"==": [{"var": "is_agent"}, true]}]}}');

-- Insert fields metadata for modules table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, enum_values, default_value)
VALUES
    ('modules', 'id', 'Id', '', 'int64', TRUE, 1, 'readonly', 'default', 'id', FALSE, '', '', NULL, ''),
    ('modules', 'module_name', 'Module Name', '', 'text', FALSE, 10, 'required', 'default', 'label', TRUE, '', '', NULL, ''),
    ('modules', 'description', 'Description', '', 'text', FALSE, 20, 'default', 'w', 'core', TRUE, '', '', NULL, ''),
    ('modules', 'module_type', 'Module Type', 'domain = normal module; master = promoted for sharing', 'enum', FALSE, 25, 'readonly', 'default', 'core', FALSE, '', '', '[{"value": "domain", "label": "Domain module"}, {"value": "master", "label": "Master module (shared)"}]'::jsonb, 'domain'),
    ('modules', 'view_permission', 'View Permission', 'Permission required to view this module', 'reference', FALSE, 30, 'default', 'default', 'core', FALSE, 'permissions', 'restrict', NULL, 'user:read'),
    ('modules', 'logo_color', 'Logo Color', 'Hex color code', 'color', FALSE, 36, 'default', 'default', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'icon_name', 'Icon', '', 'icon', FALSE, 37, 'default', 'default', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'home_page', 'Home Page', '', 'text', FALSE, 38, 'default', 'default', 'core', FALSE, '', '', NULL, '/'),
    ('modules', 'module_slug', 'Module Slug', 'URL-safe unique identifier for the module: lowercase, starting with a letter or digit, using only a-z, 0-9, - and _. Derived from the module name when left empty.', 'text', FALSE, 38, 'default', 'default', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'catalog_module_code', 'Catalog Module Code', 'Catalog blueprint this module was provisioned/cloned from; also the domain axis (non-unique). Empty = greenfield.', 'text', FALSE, 87, 'default', 'default', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'domain_code', 'Domain Code', 'Short uppercase code for the business domain this module belongs to (e.g. ATS, HCM, ITSM, CRM)', 'text', FALSE, 88, 'default', 'default', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'access_scope', 'Access Scope', 'Permission structure of the module', 'enum', FALSE, 46, 'required', 'default', 'core', FALSE, '', '', '[{"value": "custom", "label": "Custom permission structure"}, {"value": "basic", "label": "Two permissions: view and edit"}, {"value": "advanced", "label": "Three permissions: view, edit and admin."}, {"value": "gated", "label": "Three permissions: view, edit and admin and workflow_state gates"}, {"value": "raci", "label": "Three permissions: view, edit and admin and enforced process gates."}]'::jsonb, 'custom'),
    ('modules', 'manage_permission', 'Manage Permission', '', 'reference', FALSE, 39, 'default', 'default', 'core', FALSE, 'permissions', 'clear', NULL, ''),
    ('modules', 'admin_permission', 'Admin Permission', '', 'reference', FALSE, 40, 'default', 'default', 'core', FALSE, 'permissions', 'clear', NULL, ''),
    ('modules', 'default_viewer_role_id', 'Default Viewer Role', '', 'reference', FALSE, 41, 'default', 'default', 'core', FALSE, 'roles', 'restrict', NULL, ''),
    ('modules', 'default_manager_role_id', 'Default Manager Role', '', 'reference', FALSE, 42, 'default', 'default', 'core', FALSE, 'roles', 'restrict', NULL, ''),
    ('modules', 'default_admin_role_id', 'Default Admin Role', '', 'reference', FALSE, 43, 'default', 'default', 'core', FALSE, 'roles', 'restrict', NULL, ''),
    ('modules', 'settings', 'Settings', '', 'json', FALSE, 50, 'default', 'w', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'dashboard_config', 'Dashboard Configuration', 'Layout and widgets of the module dashboard', 'json', FALSE, 60, 'default', 'w', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'version', 'Version', 'Auto-incremented version number', 'int32', FALSE, 85, 'readonly', 'default', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'version_date', 'Version Date', '', 'date-time', FALSE, 86, 'readonly', 'default', 'core', FALSE, '', '', NULL, ''),
    ('modules', 'created_at', 'Created At', '', 'date-time', FALSE, 999996, 'disabled', 'default', 'audit', FALSE, '', '', NULL, ''),
    ('modules', 'updated_at', 'Updated At', '', 'date-time', FALSE, 999990, 'disabled', 'default', 'audit', FALSE, '', '', NULL, '');

-- Insert fields metadata for roles table (slug's unique_value matches the UNIQUE constraint on the table)
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, unique_value, enum_values, default_value)
VALUES
    ('roles', 'id',          'Id',          '',                              'int64',     TRUE,  1,  'readonly', 'default', 'id',    FALSE, '',        '',      '', FALSE, NULL, ''),
    ('roles', 'role_name',   'Role Name',   '',              'text',      FALSE, 10, 'required', 'default', 'label', TRUE,  '',        '',      '', FALSE, NULL, ''),
    ('roles', 'slug',        'Slug',        'Snake_case unique identifier for the role, derived from role_name when omitted. Cannot be changed on a system role.', 'text', FALSE, 15, 'default', 'default', 'core', FALSE, '', '', '', TRUE, NULL, ''),
    ('roles', 'catalog_role_code', 'Catalog Role Code', 'Stable catalog persona/role this role was provisioned from (lineage; non-unique). Write-once: set on create or filled once while empty, then never changed. Empty = not generated from a catalog spec.', 'text', FALSE, 60, 'default', 'default', 'core', FALSE, '', '', '', FALSE, NULL, ''),
    ('roles', 'description', 'Description', '',                              'multiline', FALSE, 20, 'default',  'w',       'core',  TRUE,  '',        '',      '', FALSE, NULL, ''),
    ('roles', 'origin',      'Origin',      'How the role was created: system (platform built-in), model (scaffold role of a domain module), model_master (scaffold role of a master module) or user (created by an admin). Set on insert and never changed.', 'enum', FALSE, 50, 'readonly', 'default', 'core', FALSE, '', '', '', FALSE, '[{"value": "system", "label": "System (built-in)"}, {"value": "model", "label": "Domain module scaffold"}, {"value": "model_master", "label": "Master module scaffold"}, {"value": "user", "label": "Created by an admin"}]'::jsonb, 'user'),
    ('roles', 'module_id',   'Module',   '',   'reference', FALSE, 30, 'default',  'default', 'core',  FALSE, 'modules', 'cascade', 'contains', FALSE, NULL, ''),
    ('roles', 'created_at',  'Created At',  '',                              'date-time', FALSE, 999996, 'disabled', 'default', 'audit', FALSE, '',        '',      '', FALSE, NULL, ''),
    ('roles', 'updated_at',  'Updated At',  '',                              'date-time', FALSE, 999990, 'disabled', 'default', 'audit', FALSE, '',        '',      '', FALSE, NULL, '');

-- Insert fields metadata for permissions table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
VALUES
    -- input_type 'required', not the 'readonly' every other ctype='id' row
    -- carries: those keys are generated by the database, this one is typed by
    -- whoever creates the permission, and readonly would make a permission
    -- impossible to create from the UI.
    ('permissions', 'permission_name', 'Permission Name', 'The permission itself, and the key other tables use to name it. Colon-separated segments of a-z, 0-9, - and _, each starting with a letter or digit, e.g. crm:read or service-catalog:view. No spaces, commas or dots: scope strings are split on commas and whitespace, and a dot would make permission_hierarchy ids ambiguous.',              'text',      TRUE,  1,  'required', 'default', 'id',    TRUE,  '',        '',      ''),
    ('permissions', 'description',     'Description',     '',                                    'multiline', FALSE, 20, 'default',  'w',       'core',  TRUE,  '',        '',      ''),
    ('permissions', 'module_id',       'Module',       '',   'reference', FALSE, 30, 'required', 'default', 'core',  FALSE, 'modules', 'cascade', 'contains'),
    ('permissions', 'created_at',      'Created At',      '',                                    'date-time', FALSE, 999996, 'disabled', 'default', 'audit', FALSE, '',        '',      ''),
    ('permissions', 'updated_at',      'Updated At',      '',                                    'date-time', FALSE, 999990, 'disabled', 'default', 'audit', FALSE, '',        '',      '');

-- The audit fields created_by and updated_by of the six core tables that
-- have them (the columns and their foreign keys are in 0060_rbac_schema.once.sql
-- and 0130_dd_schema.once.sql), as create_dd_table (0160_dd_functions.sql)
-- inserts them for every other entity. The grant junctions record the user in
-- assigned_by or granted_by instead (rbac.record_actor, 0100_rbac_rls.sql), and
-- permission_hierarchy and entity_attachables are rows only the data dictionary
-- and administrators write, through the entities whose rows they join.
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
SELECT t.table_name, v.field_name, v.title, v.description, 'reference', FALSE, v.field_order, 'disabled', 'default', 'audit', FALSE, 'users', 'restrict', v.relationship_label
  FROM (VALUES ('modules'), ('permissions'), ('roles'), ('users'), ('entities'), ('fields')) AS t(table_name)
 CROSS JOIN (VALUES
    ('updated_by', 'Updated By', 'The user who last changed the record (set by the database)', 999994, 'last updated'),
    ('created_by', 'Created By', 'The user who created the record (set by the database)', 999998, 'created')
 ) AS v(field_name, title, description, field_order, relationship_label);

-- Insert fields metadata for user_roles table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, singular_label_parent, plural_label_parent)
VALUES
    ('user_roles', 'id',          'Id',          'Generated identifier (user_id.role_id)',  'text',      TRUE,  1,  'readonly', 'default', 'id',   FALSE, '',      '',        '', '', ''),
    ('user_roles', 'user_id',     'User',     '',           'parent',    FALSE, 10, 'required', 'default', 'core', FALSE, 'users', 'cascade', 'has roles', 'Role', 'Roles'),
    ('user_roles', 'role_id',     'Role',     '',               'parent',    FALSE, 20, 'required', 'default', 'core', FALSE, 'roles', 'cascade', 'assigned to', 'User', 'Users'),
    ('user_roles', 'assigned_at', 'Assigned At', '',        'date-time', FALSE, 30, 'disabled', 'default', 'core', FALSE, '',      '',        '', '', ''),
    ('user_roles', 'assigned_by', 'Assigned By', 'The user who made the assignment. The database records the caller; a client cannot set or change it.', 'reference', FALSE, 40, 'disabled', 'default', 'core', FALSE, 'users', 'clear',   'has assigned', '', '');

-- A multi-reference of users: the roles assigned to a user, as a BIGINT[] of
-- role ids, read as the computed column roles and written through roles_set,
-- as entities.attachables above. Given as the junction alone: of the two
-- parent fields of user_roles, the one that does not point at users holds the
-- values, and the row is stored as user_roles:role_id. It comes after the
-- fields of user_roles, which validate_reference_table resolves it through.
-- The embedding of roles through user_roles has the same name
-- (users?select=*,roles(*)); a request that selects both renames one of them.
-- user_roles is admin-only, so a reader without admin reads an empty array for
-- every user, and a writer without admin is refused when roles_set inserts a
-- pair. The rules of user_roles apply to the write as to any other
-- (0100_rbac_rls.sql): the User role, role 1, cannot be removed from a user,
-- and auto_assign_user_role gives a new user that role before the write
-- applies its array, so an array without role 1 is refused (42501), on a new
-- user as on an existing one; nor can the last enabled Administrator lose
-- role 2.
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
VALUES
    ('users', 'roles', 'Roles', 'The roles assigned to this user', 'multi-reference', FALSE, 28, 'default', 'default', 'core', FALSE, 'user_roles', '', 'assigned to');

-- Insert fields metadata for role_permissions table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, singular_label_parent, plural_label_parent)
VALUES
    ('role_permissions', 'id',              'Id',              'Generated identifier (role_id.permission_name)', 'text',      TRUE,  1,  'readonly', 'default', 'id',   FALSE, '',            '',        '', '', ''),
    ('role_permissions', 'role_id',         'Role',         '',             'parent',    FALSE, 10, 'default',  'default', 'core', FALSE, 'roles',        'cascade', 'has permissions', 'Permission', 'Permissions'),
    ('role_permissions', 'permission_name', 'Permission', '',        'parent',    FALSE, 20, 'default',  'default', 'core', FALSE, 'permissions',  'cascade', 'granted to', 'Role', 'Roles'),
    ('role_permissions', 'granted_at',    'Granted At',    '',        'date-time', FALSE, 30, 'disabled', 'default', 'core', FALSE, '',             '',        '', '', ''),
    ('role_permissions', 'granted_by',    'Granted By',    'The user who made the grant. The database records the caller; a client cannot set or change it.', 'reference', FALSE, 40, 'disabled', 'default', 'core', FALSE, 'users',        'clear',   'has granted', '', '');

-- A multi-reference of roles: the permissions granted to a role, as a TEXT[]
-- of permission names, read as the computed column permission_names and
-- written through permission_names_set, as entities.attachables above. Given
-- as the junction alone: of the two parent fields of role_permissions, the one
-- that does not point at roles holds the values, and the row is stored as
-- role_permissions:permission_name. Not permissions, which is the name
-- PostgREST gives the embedding of permissions through role_permissions
-- (roles?select=*,permissions(*)). role_permissions is admin-only, so a
-- reader without admin reads an empty array for every role.
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
VALUES
    ('roles', 'permission_names', 'Permissions', 'The permissions granted to this role', 'multi-reference', FALSE, 40, 'default', 'default', 'core', FALSE, 'role_permissions', '', 'granted to');

-- Insert fields metadata for user_permissions table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, singular_label_parent, plural_label_parent)
VALUES
    ('user_permissions', 'id',              'Id',              'Generated identifier (user_id.permission_name)', 'text',      TRUE,  1,  'readonly', 'default', 'id',   FALSE, '',             '',        '', '', ''),
    ('user_permissions', 'user_id',         'User',         '',             'parent',    FALSE, 10, 'required', 'default', 'core', FALSE, 'users',         'cascade', 'has permissions', 'Permission', 'Permissions'),
    ('user_permissions', 'permission_name', 'Permission', '',        'parent',    FALSE, 20, 'required', 'default', 'core', FALSE, 'permissions',   'cascade', 'granted to', 'User', 'Users'),
    ('user_permissions', 'granted_at',    'Granted At',    '',        'date-time', FALSE, 30, 'disabled', 'default', 'core', FALSE, '',              '',        '', '', ''),
    ('user_permissions', 'granted_by',    'Granted By',    'The user who made the grant. The database records the caller; a client cannot set or change it.', 'reference', FALSE, 40, 'disabled', 'default', 'core', FALSE, 'users',         'clear',   'has granted', '', '');

-- Insert fields metadata for permission_hierarchy table
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label, singular_label_parent, plural_label_parent, enum_values, default_value)
VALUES
    ('permission_hierarchy', 'id',                        'Id',                        'Generated identifier (including_permission_name.included_permission_name)', 'text',      TRUE,  1,  'readonly', 'default', 'id',   FALSE, '',             '',        '', '', '', NULL, ''),
    ('permission_hierarchy', 'including_permission_name', 'Including Permission', 'The broader permission: holding it implies the included permission (e.g. crm:manage includes crm:read).',                     'parent',    FALSE, 10, 'default',  'default', 'core', FALSE, 'permissions',  'cascade', 'includes', 'Includes', 'Includes', NULL, ''),
    ('permission_hierarchy', 'included_permission_name',  'Included Permission',  'The narrower permission that is included by the broader one',       'parent',    FALSE, 20, 'default',  'default', 'core', FALSE, 'permissions',  'cascade', 'included in', 'Included in', 'Included in', NULL, ''),
    ('permission_hierarchy', 'origin',                'Origin',                'How this hierarchy entry was created', 'enum',      FALSE, 25, 'readonly', 'default', 'core', FALSE, '',             '',        '', '', '', '[{"value": "system", "label": "System (built-in)"}, {"value": "model", "label": "Domain module scaffold"}, {"value": "model_master", "label": "Master module scaffold"}, {"value": "user", "label": "Created by an admin"}]'::jsonb, 'user'),
    ('permission_hierarchy', 'created_at',            'Created At',            '',                                                                'date-time', FALSE, 30, 'disabled', 'default', 'audit', FALSE, '',             '',        '', '', '', NULL, '');

-- A multi-reference of permissions: the narrower permissions a permission
-- includes, as a TEXT[] of permission names, read as the computed column
-- included_permissions and written through included_permissions_set, as
-- entities.attachables above. Both fields of permission_hierarchy point at
-- permissions, so the field that holds the values is named
-- (included_permission_name), and including_permission_name is the one that
-- points back. It comes after the fields of permission_hierarchy, which
-- validate_reference_table resolves it through. A pair the write inserts takes
-- origin 'user', the column default. The write removes the pairs it leaves
-- out, except a system pair, which keep_system_permission_hierarchy
-- (0100_rbac_rls.sql) keeps, so the write is refused with 91106; a direct
-- delete of the junction removes it. The junction's own checks refuse a cycle
-- (90210), a chain deeper than 11 (90211) and a permission including itself
-- (no_self_reference).
INSERT INTO fields (table_name, field_name, title, description, format, is_pk, field_order, input_type, width, ctype, searchable, reference_table, reference_delete_mode, relationship_label)
VALUES
    ('permissions', 'included_permissions', 'Included Permissions', 'The narrower permissions that holding this permission implies (e.g. crm:manage includes crm:read)', 'multi-reference', FALSE, 40, 'default', 'default', 'core', FALSE, 'permission_hierarchy:included_permission_name', '', 'included in');
