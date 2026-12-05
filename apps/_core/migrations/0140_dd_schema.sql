-- =====================================================
-- DYNAMIC TABLE MANAGEMENT SCHEMA - triggers and grants
-- =====================================================
-- Repeatable. The tables are in 0130_dd_schema.once.sql.

-- The entity and the chain of bases above it, root first: depth 0 is the root,
-- the entity itself has the highest depth. A plain entity is its own chain of
-- one. id_refentity is write-once and names an entity that already existed, so
-- the chain cannot loop; the hop limit only keeps a corrupted catalog from
-- hanging the data dictionary.
-- It lives here, not with the other family helpers in 0160_dd_functions.sql,
-- because validate_reference_table below calls it for every reference filter,
-- and 0150_dd_bootstrap.once.sql inserts one (entity_attachables.attachable,
-- entities:is_attachable) before 0160 runs: defined later, the bootstrap
-- would fail with an unknown function.
CREATE OR REPLACE FUNCTION dd_ancestors(p_table_name TEXT)
RETURNS TABLE (table_name TEXT, depth INTEGER) AS $$
    WITH RECURSIVE up(table_name, id_refentity, hops) AS (
        SELECT e.table_name, e.id_refentity, 0
          FROM entities e
         WHERE e.table_name = p_table_name
        UNION ALL
        SELECT b.table_name, b.id_refentity, up.hops + 1
          FROM up
          JOIN entities b ON b.table_name = up.id_refentity
         WHERE up.hops < 64
    )
    SELECT up.table_name, (max(up.hops) OVER () - up.hops)::integer
      FROM up
     ORDER BY 2;
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION dd_ancestors(TEXT) IS
'The chain of an entity: its root at depth 0, then each is_a/has_a level, the entity itself last. A plain entity returns itself alone. Empty for an unknown entity.';

-- It reads nothing the request role cannot read itself, and
-- enforce_table_searchable_consistency, which runs as the writer of the
-- entities row, reaches it through dd_entity_searchable.
REVOKE EXECUTE ON FUNCTION dd_ancestors(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION dd_ancestors(TEXT) TO semantius_user;

-- Create trigger function to validate reference_table when not empty
-- We use a trigger instead of CHECK constraint to allow subqueries
-- SECURITY DEFINER because a locking read is subject to the UPDATE policy of
-- entities: a writer allowed on fields but not on entities would get no row and
-- therefore no lock.
CREATE OR REPLACE FUNCTION validate_reference_table()
RETURNS TRIGGER AS $$
DECLARE
    v_target TEXT := dd_reference_target(NEW.reference_table);
    v_filter TEXT := dd_reference_filter(NEW.reference_table);
    v_old    TEXT := CASE WHEN TG_OP = 'UPDATE' THEN OLD.reference_table END;
BEGIN
    -- Only a reference being set is validated. One that is not changing was
    -- checked when it was set and delete_dd_table keeps its entity from going
    -- away. Checking it again would refuse a rename of an entity that references
    -- itself: the foreign key on fields.table_name cascades the rename to the
    -- field while reference_table still holds the old name, which
    -- rename_dd_reference_tables rewrites only afterwards. Locking for it would
    -- let an edit of the field deadlock with a rename of the entity, which
    -- updates the same row.
    IF NEW.reference_table = '' OR NEW.reference_table IS NOT DISTINCT FROM v_old THEN
        RETURN NEW;
    END IF;

    IF NEW.reference_table !~ '^[a-z_][a-z0-9_]*(:[a-z_][a-z0-9_]*)?$' THEN
        RAISE EXCEPTION 'reference_table ${reference_table} of field ${field_name} on ${table} is not an entity name, optionally followed by a colon and a field name'
            USING ERRCODE = '91100',
                  HINT = jsonb_build_object('reference_table', NEW.reference_table,
                                            'field_name', NEW.field_name, 'table', NEW.table_name)::text;
    END IF;

    -- A field newly pointing at an entity holds the entity's row until it
    -- commits. delete_dd_table refuses to delete an entity that fields reference
    -- (90260), but cannot see a field that has not committed, so without the lock
    -- the delete would pass and leave the field pointing at nothing. The delete
    -- waits here instead and then sees the field; a delete that got here first
    -- makes this wait, and then finds no row. A change of the filter alone keeps
    -- the entity and takes no lock on it.
    IF v_old IS NULL OR dd_reference_target(v_old) <> v_target THEN
        PERFORM 1 FROM entities WHERE table_name = v_target FOR KEY SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Referenced table ${table} not found in entities'
                USING ERRCODE = '90212',
                      HINT = jsonb_build_object('table', v_target)::text;
        END IF;
    END IF;

    -- The filter names a boolean or filter field of the record the entity
    -- stores: its own or one of an entity it is based on (dd_ancestors, the
    -- entity included). The same reasoning as for the entity holds that
    -- field's row: a_reference_filter_guard refuses to delete a field a
    -- reference filters by (91102) and rename_dd_reference_filters rewrites
    -- the filter on a rename, and neither sees a field that has not committed.
    -- (table_name, field_name) is a key of fields, so FOR KEY SHARE holds off
    -- exactly a delete and a rename. A filter that keeps its name is not
    -- checked again: an entity rename keeps it, and any other change of the
    -- entity is refused by 90289 in update_dd_field.
    IF v_filter <> '' AND (v_old IS NULL OR dd_reference_filter(v_old) <> v_filter) THEN
        PERFORM 1 FROM fields f
         WHERE f.table_name IN (SELECT a.table_name FROM dd_ancestors(v_target) a)
           AND f.field_name = v_filter
           AND f.format IN ('boolean', 'filter')
           FOR KEY SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Field ${field_name} on ${table} filters ${reference_entity} by ${filter}, which is not a boolean or filter field of ${reference_entity}'
                USING ERRCODE = '91101',
                      HINT = jsonb_build_object('field_name', NEW.field_name, 'table', NEW.table_name,
                                                'reference_entity', v_target, 'filter', v_filter)::text;
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION validate_reference_table IS
'Trigger function that validates a reference_table being set: <table> or <table>:<field> (91100), an entity that exists (90212), and a filter that is a boolean or filter field of that entity''s record (91101). It holds the entity''s row and the filter field''s row until the field commits, so a concurrent delete of either cannot miss the field. A reference that is not changing is not checked again. Enforced via trigger (not a CHECK) so it can run a subquery.';

CREATE OR REPLACE TRIGGER validate_reference_table_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION validate_reference_table();

-- The four policies of each table are generated by create_entity_policies()
-- in 0240_dd_bootstrap_complete.once.sql, from the entities rows registered in
-- 0150_dd_bootstrap.once.sql, like those of every other entity; see the note in
-- 0100_rbac_rls.sql.

-- =====================================================
-- GRANT THE REQUEST ROLE ACCESS TO THE METADATA TABLES
-- =====================================================
-- These three are created after the one-time GRANT ... ON ALL TABLES in
-- 0110_rbac_grants.once.sql and there is no default privilege in this schema to
-- pick them up, so the request role reaches them only through this grant. It
-- comes after the RLS enable (0130_dd_schema.once.sql): a grant is what
-- publishes a table through the Data API, and with RLS on and no policy yet the
-- table stays closed to the request role until
-- 0240_dd_bootstrap_complete.once.sql generates its policies. None of them has
-- a sequence - entities is keyed by table_name, and fields.id and
-- entity_attachables.id are generated text columns.
GRANT SELECT, INSERT, UPDATE, DELETE ON entities, fields, entity_attachables TO semantius_user;

-- =====================================================
-- AUTO-SET PLURAL TRIGGER
-- =====================================================
-- Automatically sets plural to match table_name on INSERT/UPDATE
-- This ensures plural always equals table_name and ignores user input

CREATE OR REPLACE FUNCTION auto_set_plural()
RETURNS TRIGGER AS $$
BEGIN
    -- Always set plural to table_name, ignoring any provided value
    NEW.plural := NEW.table_name;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION auto_set_plural IS 
'Trigger function that automatically sets plural column to match table_name, ignoring user input';

CREATE OR REPLACE TRIGGER auto_set_plural_trigger
    BEFORE INSERT OR UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION auto_set_plural();

COMMENT ON TRIGGER auto_set_plural_trigger ON entities IS
'Automatically sets plural to match table_name on INSERT/UPDATE';

-- =====================================================
-- UPDATE TIMESTAMP TRIGGERS
-- =====================================================
-- Uses common.update_updated_at_column() from common schema

CREATE OR REPLACE TRIGGER update_entities_updated_at
    BEFORE UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.update_updated_at_column();

CREATE OR REPLACE TRIGGER update_fields_updated_at
    BEFORE UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.update_updated_at_column();

-- created_by and updated_by, as on every data dictionary table
-- (common.stamp_audit_columns, 0010_core.sql).
CREATE OR REPLACE TRIGGER a_stamp_audit
    BEFORE INSERT OR UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.stamp_audit_columns();

CREATE OR REPLACE TRIGGER a_stamp_audit
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.stamp_audit_columns();

-- =====================================================
-- PROVENANCE: catalog_entity_aliases append-only guard (v0.1.2)
-- =====================================================
-- A cross-domain reuse/merge APPENDS an alias element ({alias_code, source_domain, ...});
-- prior elements are never removed or rewritten. Enforced as a narrow BEFORE UPDATE guard
-- (cheaper + more targeted than a JsonLogic validation rule, and avoids running the full
-- compute_validate machinery for this one check): the new array must contain every element
-- of the old one (jsonb @> superset). The WHEN clause skips the no-op common case, so it is
-- inert during renames and metadata edits. Rejection raises 90213. SECURITY DEFINER +
-- pinned search_path per house style.

CREATE OR REPLACE FUNCTION enforce_catalog_aliases_append_only()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public, pg_temp
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT (NEW.catalog_entity_aliases @> OLD.catalog_entity_aliases) THEN
        RAISE EXCEPTION 'catalog_entity_aliases is append-only: existing alias elements cannot be removed or rewritten'
            USING ERRCODE = '90213';
    END IF;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION enforce_catalog_aliases_append_only IS
'BEFORE UPDATE guard on entities: catalog_entity_aliases may only grow (new array must contain all prior elements via jsonb @>). Enforces the append-only cross-domain merge ledger.';

REVOKE EXECUTE ON FUNCTION enforce_catalog_aliases_append_only() FROM PUBLIC;

CREATE OR REPLACE TRIGGER enforce_catalog_aliases_append_only_trigger
    BEFORE UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.catalog_entity_aliases IS DISTINCT FROM NEW.catalog_entity_aliases)
    EXECUTE FUNCTION enforce_catalog_aliases_append_only();

-- Revoke default PUBLIC execute on trigger functions defined in this file
REVOKE EXECUTE ON FUNCTION validate_reference_table() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION auto_set_plural() FROM PUBLIC;
