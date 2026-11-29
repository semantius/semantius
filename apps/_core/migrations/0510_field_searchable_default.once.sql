-- =====================================================
-- fields.searchable: filled by a trigger when left out
-- =====================================================
-- set_field_searchable_default (0220_entity_insert_defaults.sql) makes a text
-- or multiline field written without a searchable value searchable. It can
-- only see a value left out as NULL, so the column loses its DEFAULT FALSE;
-- NOT NULL stays, because the trigger fills the value before the check runs.
--
-- Fields that already exist keep the value they have: turning searchable on
-- for them would rewrite every table they belong to during the upgrade
-- (update_search_vector_column).
--
-- A built-in .jsonc file numbered below this one runs before it on a fresh
-- install, while the column still defaults to FALSE, but after it on an
-- upgrade that changes the file. Every text and multiline field in those files
-- therefore states searchable, so a field added there later ends the same on
-- both paths.
ALTER TABLE fields ALTER COLUMN searchable DROP DEFAULT;

-- The fields rows of the bootstrap tables are seeded in 0150_dd_bootstrap.once.sql,
-- which never runs again on a database that already has it, so the description
-- reaches both fresh installs and upgrades from here.
UPDATE fields
   SET description = 'Whether the field''s text is part of the entity''s full-text search (search_vector). Left out on insert, it is true for a text or multiline field and false for any other. The label field an entity is created with is searchable, except on a link table, whose label stays empty. Changing the searchable fields of an entity rewrites its table.'
 WHERE table_name = 'fields' AND field_name = 'searchable';
