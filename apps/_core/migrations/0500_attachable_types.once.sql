-- =====================================================
-- ATTACHABLE IS_A TYPES: FIELD DESCRIPTIONS AND LINKS
-- =====================================================
-- An is_a type of an attachable entity is attachable on its own
-- (0450_attachables.sql). These descriptions, which a client shows next to the
-- fields, said that a family is attachable through its root.
UPDATE fields
   SET description = replace(description,
           'Only a managed entity that is not is_a or has_a and has a name of at most 22 bytes can be attachable; an is_a family is attachable through its root. Cannot change while the entity has records.',
           'Only a managed entity that is not has_a and has a name of at most 22 bytes can be attachable. Cannot change while the entity has records. An is_a entity takes the value of its base when it is created. After that the value is its own: it can be switched off and on while its base is attachable and no record of it is attached, and its name may be longer. It shares attached_to, the link entity and the two permissions with its base, and is switched off when its base is.')
 WHERE table_name = 'entities' AND field_name = 'attachable';

UPDATE fields
   SET description = description || ' An is_a entity has the value of its base.'
 WHERE table_name = 'entities' AND field_name IN ('attach_permission', 'attach_on_target_delete');

UPDATE fields
   SET description = description || '. An is_a entity needs a row of its own: a row of its base does not admit its records.'
 WHERE table_name = 'entity_attachables' AND field_name = 'attachable';

-- rebuild_entity_function_columns (0180_managed_enable.sql) generates <type>_links
-- for an is_a type of an attachable entity when the type is created or changed.
-- The types that exist already get it here.
SELECT common.rebuild_entity_function_columns(e.table_name)
  FROM entities e
 WHERE common.dd_type_links_sql(e.table_name) IS NOT NULL
 ORDER BY e.table_name;
