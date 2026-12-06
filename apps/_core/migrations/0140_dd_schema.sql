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
CREATE OR REPLACE FUNCTION common.dd_ancestors(p_table_name TEXT)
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

COMMENT ON FUNCTION common.dd_ancestors(TEXT) IS
'The chain of an entity: its root at depth 0, then each is_a/has_a level, the entity itself last. A plain entity returns itself alone. Empty for an unknown entity.';

-- It reads nothing the request role cannot read itself, and
-- enforce_table_searchable_consistency, which runs as the writer of the
-- entities row, reaches it through dd_entity_searchable.
REVOKE EXECUTE ON FUNCTION common.dd_ancestors(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_ancestors(TEXT) TO semantius_user;

-- =====================================================
-- THE JUNCTION A MULTI-REFERENCE READS THROUGH
-- =====================================================
-- A field of format multi-reference on entity <owner> holds several keys of
-- one entity, its target. They are the rows of a junction entity, named in
-- reference_table as <junction> or <junction>:<field>. Of the junction's
-- parent fields, the named field holds the values and points at the target,
-- and the back field points at the owner. This is the one place that knows
-- how a value resolves:
--   1. with no field given, the junction has exactly two parent fields;
--   2. of those, exactly one points at an entity other than the owner, and it
--      is the named field; a junction that links two records of the owner
--      (both fields point at it) needs the field named;
--   3. a field given must be a parent field of the junction, and its entity is
--      the target;
--   4. exactly one other parent field points at the owner: the back field.
-- "Other than the owner" means the owner's own table: an owner is a plain
-- entity (no is_a or has_a level above or below it), which the field's own
-- validator holds (91104). The junction is a managed entity of entity_type
-- junction, not an is_a or has_a entity: its rows must be plain rows of one
-- table, written with ON CONFLICT on the pair.
--
-- Every reader of a multi-reference resolves through here: the validation of
-- the field and ensure_entities directly, and the rebuild of its generated
-- objects, the type functions and get_schema through dd_reference_lookup
-- (0160_dd_functions.sql), which adds the target, its key type and the pick
-- list. A rebuild resolves again after any change to the junction or its
-- fields, so a change that breaks the resolution is refused there (91103)
-- rather than leaving the field reading through a junction that no longer
-- fits.
--
-- Here rather than beside the generator in 0180_managed_enable.sql because
-- 0150_dd_bootstrap.once.sql seeds two multi-reference fields while
-- validate_reference_table below is active, and the validation needs no more
-- than this returns. p_owner NULL resolves a stored value alone, with its
-- field named, which is all a type function has; there is then no back field.
-- p_raise FALSE returns a row of NULLs instead of raising, for the type
-- functions, which must answer for any value a format change may pass them
-- before the field's own validator refuses it. Reading entities and fields as
-- the definer's code that calls it: every caller is data dictionary code or
-- get_schema, which runs as the owner.
CREATE OR REPLACE FUNCTION common.dd_multi_reference_resolve(
    p_owner TEXT,
    p_reference_table TEXT,
    p_field_name TEXT DEFAULT NULL,
    p_raise BOOLEAN DEFAULT TRUE,
    OUT junction TEXT,
    OUT named_field TEXT,
    OUT back_field TEXT)
AS $$
DECLARE
    v_junction TEXT := common.dd_reference_target(p_reference_table);
    v_field    TEXT := common.dd_reference_filter(p_reference_table);
    v_entity   entities%ROWTYPE;
    v_parents  TEXT[];
    v_targets  TEXT[];
    v_others   TEXT[];
    v_backs    TEXT[];
    v_problem  TEXT;
BEGIN
    SELECT * INTO v_entity FROM entities e WHERE e.table_name = v_junction;
    IF NOT FOUND THEN
        v_problem := format('%s is not an entity', v_junction);
    ELSIF v_entity.entity_type IS DISTINCT FROM 'junction' THEN
        v_problem := format('%s is not a junction: its entity_type is %s', v_junction, v_entity.entity_type);
    ELSIF NOT v_entity.managed THEN
        v_problem := format('%s is not managed', v_junction);
    ELSIF v_entity.id_type IN ('is_a', 'has_a') THEN
        v_problem := format('%s is an %s entity', v_junction, v_entity.id_type);
    END IF;

    IF v_problem IS NULL THEN
        SELECT array_agg(f.field_name ORDER BY f.field_order, f.field_name),
               array_agg(common.dd_reference_target(f.reference_table) ORDER BY f.field_order, f.field_name)
          INTO v_parents, v_targets
          FROM fields f
         WHERE f.table_name = v_junction
           AND f.format = 'parent';
        v_parents := coalesce(v_parents, ARRAY[]::TEXT[]);
        v_targets := coalesce(v_targets, ARRAY[]::TEXT[]);

        IF v_field = '' THEN
            IF p_owner IS NULL THEN
                v_problem := 'a stored value names its field';
            ELSIF cardinality(v_parents) <> 2 THEN
                v_problem := format('%s has %s parent fields, not 2', v_junction, cardinality(v_parents));
            ELSE
                SELECT array_agg(p.f) INTO v_others
                  FROM unnest(v_parents, v_targets) AS p(f, t)
                 WHERE p.t <> p_owner;
                IF cardinality(coalesce(v_others, ARRAY[]::TEXT[])) <> 1 THEN
                    v_problem := format('%s has %s parent fields that point at an entity other than %s, not 1, so the field must be named (%s:<field>)',
                                        v_junction, cardinality(coalesce(v_others, ARRAY[]::TEXT[])), p_owner, v_junction);
                ELSE
                    v_field := v_others[1];
                END IF;
            END IF;
        ELSIF NOT v_field = ANY (v_parents) THEN
            v_problem := format('%s is not a parent field of %s', v_field, v_junction);
        END IF;
    END IF;

    IF v_problem IS NULL THEN
        junction := v_junction;
        named_field := v_field;
        IF p_owner IS NOT NULL THEN
            SELECT array_agg(p.f) INTO v_backs
              FROM unnest(v_parents, v_targets) AS p(f, t)
             WHERE p.t = p_owner
               AND p.f <> v_field;
            IF cardinality(coalesce(v_backs, ARRAY[]::TEXT[])) <> 1 THEN
                v_problem := format('%s needs exactly one parent field other than %s that points at %s, and has %s',
                                    v_junction, v_field, p_owner, cardinality(coalesce(v_backs, ARRAY[]::TEXT[])));
            ELSE
                back_field := v_backs[1];
            END IF;
        END IF;
    END IF;

    IF v_problem IS NOT NULL THEN
        junction := NULL;
        named_field := NULL;
        back_field := NULL;
        IF p_raise THEN
            RAISE EXCEPTION 'Field ${field_name} on ${table} cannot read through ${junction}: ${problem}'
                USING ERRCODE = '91103',
                      HINT = jsonb_build_object('field_name', p_field_name, 'table', p_owner,
                                                'junction', v_junction, 'problem', v_problem)::text;
        END IF;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_multi_reference_resolve(TEXT, TEXT, TEXT, BOOLEAN) IS
'Resolves the reference_table of a multi-reference field of entity p_owner, <junction> or <junction>:<field>: the junction, its parent field that holds the values (named_field) and its parent field that points back at the owner (back_field). Raises 91103 for a value that does not resolve, or with p_raise FALSE returns NULLs. With p_owner NULL it resolves a stored value alone, without a back field. dd_reference_lookup adds the target and its key type.';

REVOKE EXECUTE ON FUNCTION common.dd_multi_reference_resolve(TEXT, TEXT, TEXT, BOOLEAN) FROM PUBLIC;

-- On an upgrade the data dictionary's definer code already runs as
-- semantius_owner, while a function new in this file stays owned by the
-- installer until 9900_owner_hardening.sql runs last, and a .jsonc file in
-- between fires the triggers that call it.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'semantius_owner') THEN
        GRANT EXECUTE ON FUNCTION common.dd_multi_reference_resolve(TEXT, TEXT, TEXT, BOOLEAN) TO semantius_owner;
    END IF;
END $$;

-- Create trigger function to validate reference_table when not empty
-- We use a trigger instead of CHECK constraint to allow subqueries
-- SECURITY DEFINER because a locking read is subject to the UPDATE policy of
-- entities: a writer allowed on fields but not on entities would get no row and
-- therefore no lock.
CREATE OR REPLACE FUNCTION common.validate_reference_table()
RETURNS TRIGGER AS $$
DECLARE
    v_target TEXT := common.dd_reference_target(NEW.reference_table);
    v_filter TEXT := common.dd_reference_filter(NEW.reference_table);
    v_old    TEXT := CASE WHEN TG_OP = 'UPDATE' THEN OLD.reference_table END;
    v_mr     RECORD;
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
    IF v_old IS NULL OR common.dd_reference_target(v_old) <> v_target THEN
        PERFORM 1 FROM entities WHERE table_name = v_target FOR KEY SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Referenced table ${table} not found in entities'
                USING ERRCODE = '90212',
                      HINT = jsonb_build_object('table', v_target)::text;
        END IF;
    END IF;

    -- A multi-reference names a junction, and its field part names the
    -- junction's parent field that holds the values. Given without one, the
    -- field the resolution finds is written into the row, so every later
    -- reader, the rename cascades and the write-once rule (90289) see the
    -- whole value. Every BEFORE trigger on fields that reads the field part
    -- sorts after this one. 90223 and the default validators sort earlier and
    -- read the value only through field_data_type, which answers for a value
    -- that does not resolve yet. A value that resolves to the stored one is
    -- unchanged and goes no further. The named and the back field hold their rows for the reason
    -- given for the filter field below: the rebuild refuses a change of the
    -- junction that breaks the resolution (91103), and cannot see a field
    -- write that has not committed.
    IF NEW.format = 'multi-reference' THEN
        v_mr := common.dd_multi_reference_resolve(NEW.table_name, NEW.reference_table, NEW.field_name);
        NEW.reference_table := v_mr.junction || ':' || v_mr.named_field;
        IF NEW.reference_table IS NOT DISTINCT FROM v_old THEN
            RETURN NEW;
        END IF;
        PERFORM 1 FROM fields f
         WHERE f.table_name = v_mr.junction
           AND f.field_name IN (v_mr.named_field, v_mr.back_field)
           FOR KEY SHARE;
        RETURN NEW;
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
    IF v_filter <> '' AND (v_old IS NULL OR common.dd_reference_filter(v_old) <> v_filter) THEN
        PERFORM 1 FROM fields f
         WHERE f.table_name IN (SELECT a.table_name FROM common.dd_ancestors(v_target) a)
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

COMMENT ON FUNCTION common.validate_reference_table IS
'Trigger function that validates a reference_table being set: <table> or <table>:<field> (91100), an entity that exists (90212), and a filter that is a boolean or filter field of that entity''s record (91101). For a multi-reference the value names a junction, which dd_multi_reference_resolve resolves (91103); a value given without its field is stored with the field the resolution finds. It holds the entity''s row and the filter field''s row, or the junction''s named and back field, until the field commits, so a concurrent delete of either cannot miss the field. A reference that is not changing is not checked again. Enforced via trigger (not a CHECK) so it can run a subquery.';

CREATE OR REPLACE TRIGGER validate_reference_table_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.validate_reference_table();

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

CREATE OR REPLACE FUNCTION common.auto_set_plural()
RETURNS TRIGGER AS $$
BEGIN
    -- Always set plural to table_name, ignoring any provided value
    NEW.plural := NEW.table_name;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.auto_set_plural IS 
'Trigger function that automatically sets plural column to match table_name, ignoring user input';

CREATE OR REPLACE TRIGGER auto_set_plural_trigger
    BEFORE INSERT OR UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.auto_set_plural();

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

CREATE OR REPLACE FUNCTION common.enforce_catalog_aliases_append_only()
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

COMMENT ON FUNCTION common.enforce_catalog_aliases_append_only IS
'BEFORE UPDATE guard on entities: catalog_entity_aliases may only grow (new array must contain all prior elements via jsonb @>). Enforces the append-only cross-domain merge ledger.';

REVOKE EXECUTE ON FUNCTION common.enforce_catalog_aliases_append_only() FROM PUBLIC;

CREATE OR REPLACE TRIGGER enforce_catalog_aliases_append_only_trigger
    BEFORE UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.catalog_entity_aliases IS DISTINCT FROM NEW.catalog_entity_aliases)
    EXECUTE FUNCTION common.enforce_catalog_aliases_append_only();

-- Revoke default PUBLIC execute on trigger functions defined in this file
REVOKE EXECUTE ON FUNCTION common.validate_reference_table() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION common.auto_set_plural() FROM PUBLIC;
