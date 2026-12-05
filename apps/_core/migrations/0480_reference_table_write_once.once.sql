-- =====================================================
-- fields.reference_table: the entity is set when the field is created
-- =====================================================
-- update_dd_field refuses a change of the entity in reference_table (90289):
-- the stored values of the column are keys of the referenced entity, and
-- re-pointed they would reference other records. The :<field> filter of
-- <table>:<field> only narrows what a lookup offers and keeps every stored key
-- valid, so it may be added, changed or removed at any time. The form
-- therefore keeps the value editable and requires it for the formats that
-- reference an entity; a changed entity is refused on save. The relationship
-- label is asked for on the same formats, and the delete mode on all of them
-- but a multi-reference, whose junction's parent fields decide what a delete
-- does (91104). A multi-reference names a junction, and its whole value is
-- set when the field is created.
--
-- The fields rows of the bootstrap tables are seeded in 0150_dd_bootstrap.once.sql,
-- which never runs again on a database that already has it, so the changed rule
-- and description reach both fresh installs and upgrades from here.
UPDATE fields
   SET input_type_rule = '{"if":[{"in":[{"var":"format"},["reference","parent","multi-reference"]]},"required","hidden"]}'::jsonb,
       description = 'Entity this field references, by table name, optionally followed by a colon and the name of a boolean or filter field of that entity (users:is_active_user). The field only narrows the records a lookup offers; records that do not match it are still accepted. On a multi-reference, the junction entity that holds its values instead, as <junction> or <junction>:<field>: the field is the junction''s parent field whose entity the values are keys of, and may be left out when the junction has two parent fields and exactly one of them points at another entity than this field''s; the field the junction resolves to is then stored. Required for reference, parent and multi-reference fields, empty for all others, and must name an existing entity. The entity is set when the field is created and never changed afterward, except that renaming the entity updates it; the filter may be added, changed or removed at any time. The whole value of a multi-reference is set when the field is created, except that renaming the junction or its field updates it.'
 WHERE table_name = 'fields' AND field_name = 'reference_table';

UPDATE fields
   SET input_type_rule = '{"if":[{"in":[{"var":"format"},["reference","parent","multi-reference"]]},"required","hidden"]}'::jsonb
 WHERE table_name = 'fields' AND field_name = 'relationship_label';

UPDATE fields
   SET input_type_rule = '{"if":[{"in":[{"var":"format"},["reference","parent"]]},"required","hidden"]}'::jsonb,
       description = 'What happens to this record when the referenced record is deleted: restrict (the delete is blocked), clear (this field is set to NULL) or cascade (this record is deleted too). Ignored on fields that are not a reference or parent; on one of those, empty acts as restrict. Empty on a multi-reference, whose junction''s parent fields decide what a delete does.'
 WHERE table_name = 'fields' AND field_name = 'reference_delete_mode';
