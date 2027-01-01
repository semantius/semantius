-- =====================================================
-- ROLLUPS OVER ATTACHED RECORDS: THE PENDING TABLE
-- =====================================================
-- The parent records whose rollups over attached_to have to be recomputed
-- before the running transaction ends. common.rollup_note writes them and
-- common.rollup_apply_pending removes them again (0495_rollup_attached.sql), so
-- a row never outlives its transaction, and no other transaction ever sees one.
--
-- UNLOGGED for that reason: there is nothing to recover after a crash. Row
-- level security is on without a policy, and no role gets a privilege: the two
-- functions run as the owner, and a client that could write here could have a
-- total recomputed, or, by deleting a row, left wrong.
CREATE UNLOGGED TABLE common.rollup_pending (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent     TEXT NOT NULL DEFAULT '',
    parent_key TEXT NOT NULL DEFAULT ''
);

ALTER TABLE common.rollup_pending ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON common.rollup_pending FROM PUBLIC, semantius_user;

COMMENT ON TABLE common.rollup_pending IS
'The records whose rollups over attached_to are recomputed at the end of the running transaction. Always empty to every other transaction. No client access.';
COMMENT ON COLUMN common.rollup_pending.id IS 'Key of the row';
COMMENT ON COLUMN common.rollup_pending.parent IS 'Entity of the record, the table part of its record reference';
COMMENT ON COLUMN common.rollup_pending.parent_key IS 'Key of the record as text; empty for every record of the entity, after a TRUNCATE';

-- The description a client shows next to the field, with the new kind of link.
UPDATE fields
   SET description = replace(description,
           'link_field (<child entity>.<reference or parent field pointing at this entity>)',
           'link_field (<child entity>.<reference or parent field pointing at this entity>, or <attachable entity or is_a subtype of one>.attached_to for the records attached to a record of this entity, which always needs include_hidden_rows)')
 WHERE table_name = 'fields'
   AND field_name = 'rollup';
