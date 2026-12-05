-- =====================================================
-- entities, fields and roles: the layout of their forms
-- =====================================================
-- The generated form lays out the fields of an entity in field_order, two to a
-- row unless a width says otherwise. A json or jsonlogic field is a tall code
-- editor across the whole row, so each form keeps them together at its end,
-- after the short inputs, rather than splitting the short inputs apart.
--
-- On entities, module_id follows the labels: the module is part of what an
-- entity is named and where it lives, and it is required, so it belongs at the
-- top with the other required fields rather than below the free-text
-- description. edit_mode and cube_mode are short enums and take a small width,
-- as entity_type does.
--
-- The code editors of entities (catalog_entity_aliases, computed_fields,
-- validation_rules, select_rule) sit in the pinned range at and above 900000,
-- right before the audit fields (999990 to 999998), because
-- auto_set_order_value (0230_entity_order_column.sql) appends a field added
-- without a field_order after the highest value below 900000: a field added to
-- entities later then lands above these editors instead of after them.
--
-- On fields, input_type_rule follows catalog_field_code, next to rollup, the
-- other code editor at the end of the form.
--
-- On roles, origin and then catalog_role_code close the form: both are
-- lineage set when the role is created (origin read-only, catalog_role_code
-- write-once), not part of what an admin edits. They sit in the pinned range
-- for the same reason as the code editors of entities, so a field added to
-- roles later lands above them.
--
-- The fields rows of entities, fields and roles are seeded in
-- 0150_dd_bootstrap.once.sql, which never runs again on a database that
-- already has it, so the layout reaches both fresh installs and upgrades from
-- here.
UPDATE fields SET field_order = 55
 WHERE table_name = 'entities' AND field_name = 'module_id';

UPDATE fields SET width = 's'
 WHERE table_name = 'entities' AND field_name IN ('edit_mode', 'cube_mode');

UPDATE fields
   SET field_order = v.field_order
  FROM (VALUES ('catalog_entity_aliases', 999950), ('computed_fields', 999960),
               ('validation_rules', 999970), ('select_rule', 999980))
       AS v(field_name, field_order)
 WHERE fields.table_name = 'entities' AND fields.field_name = v.field_name;

UPDATE fields SET field_order = 265
 WHERE table_name = 'fields' AND field_name = 'input_type_rule';

UPDATE fields
   SET field_order = v.field_order
  FROM (VALUES ('origin', 999950), ('catalog_role_code', 999960))
       AS v(field_name, field_order)
 WHERE fields.table_name = 'roles' AND fields.field_name = v.field_name;
