-- =====================================================
-- ROLLUPS OVER ATTACHED RECORDS: NOTE AND APPLY
-- =====================================================
-- Repeatable. A rollup whose link_field is the attached_to of an attachable
-- entity, or of an is_a subtype of one, counts the records attached to a record:
-- the open approval tasks of a purchase request. What is generated for it is in
-- 0440_rollup.sql (rollup_sync_attached_triggers, rollup_build_guard); this file
-- holds the two fixed functions.
--
-- Such a total moves once, at the end of the transaction. One edit of an
-- approval task writes the table of tasks and the table of approval_tasks, in
-- two statements, and a bulk edit writes them once per record. Recomputed after
-- each statement, the parent would pass through totals that never were true, and
-- a rule on the parent would refuse a correct edit for one of them.
--
--   rollup_note           after a statement on a table of the family: writes the
--                         parents it touched to common.rollup_pending
--   rollup_apply_pending  at the end of the transaction, or when rollup_flush
--                         asks for it: takes those rows and recomputes each
--                         parent once
--
-- Why a table, and not deferred triggers on the attachable tables themselves:
-- PostgreSQL refuses to alter or drop a table that has trigger events pending
-- (55006), which would break a backfill or a module delete in the transaction
-- that wrote a task. The table also turns many writes under one parent into one
-- recalculation, and lets the parents be locked in key order.
--
-- A refusal by the parent's rules therefore reaches the client at COMMIT and
-- undoes the whole transaction. Through PostgREST, which runs a request as one
-- transaction, it is the same error response as any other refusal.
--
-- A client cannot skip the recalculation. SET CONSTRAINTS can only bring it
-- forward, after which every later statement recomputes on its own, and the
-- pending table is out of a client's reach.

-- TG_ARGV: the key column; the root table to look attached_to up in, '' when
-- the trigger is on the root itself; then the parent entities to note
-- (rollup_sync_attached_triggers). On the table of a subtype the root's row is
-- there when this runs: it is inserted first and deleted last. attached_to never
-- changes after the insert, so the rows as they are after an UPDATE name the
-- same parents as before it.
CREATE OR REPLACE FUNCTION common.rollup_note()
RETURNS TRIGGER AS $fn$
DECLARE
    v_rows TEXT := CASE TG_OP WHEN 'DELETE' THEN 'old_rows' ELSE 'new_rows' END;
BEGIN
    IF TG_OP = 'TRUNCATE' THEN
        INSERT INTO common.rollup_pending (parent, parent_key)
        SELECT p.name, '' FROM unnest(TG_ARGV[2:]) AS p(name);
        RETURN NULL;
    END IF;
    EXECUTE format(
        'INSERT INTO common.rollup_pending (parent, parent_key)
         SELECT DISTINCT split_part(r.attached_to, '':'', 1), substr(r.attached_to, strpos(r.attached_to, '':'') + 1)
           FROM %s
          WHERE split_part(r.attached_to, '':'', 1) = ANY ($1)',
        CASE WHEN TG_ARGV[1] = '' THEN v_rows || ' r'
             ELSE format('%1$s n JOIN public.%2$I r ON r.%3$I = n.%3$I', v_rows, TG_ARGV[1], TG_ARGV[0]) END)
      USING TG_ARGV[2:];
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_note() IS
'Statement-level trigger function (rollup_note_ins, _upd, _del, _trc) on the tables of an attachable family: writes the parent records a statement touched, of the entities that have rollups over attached_to, to common.rollup_pending.';

REVOKE EXECUTE ON FUNCTION common.rollup_note() FROM PUBLIC;

-- The trigger fires for every noted row, and the first firing takes them all;
-- the others find their row gone, which the lookup by key answers without
-- reading the table. A total that moves here can move another one further up:
-- its parent is noted in turn, and PostgreSQL goes on firing until nothing is
-- pending. The parent entities are taken in the order of their names, so two
-- transactions that note the same ones lock them in the same order.
--
-- An entity without the function has no such rollup any more, or is going with
-- its module (dd_attach_target_purge): there is nothing to recompute.
CREATE OR REPLACE FUNCTION common.rollup_apply_pending()
RETURNS TRIGGER AS $fn$
DECLARE
    r RECORD;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM common.rollup_pending p WHERE p.id = NEW.id) THEN
        RETURN NULL;
    END IF;
    FOR r IN
        WITH taken AS (
            DELETE FROM common.rollup_pending RETURNING parent, parent_key
        )
        SELECT t.parent, common.rollup_attached_name(t.parent) AS fn,
               CASE WHEN bool_or(t.parent_key = '') THEN NULL ELSE array_agg(DISTINCT t.parent_key) END AS keys
          FROM taken t
         GROUP BY t.parent
         ORDER BY t.parent
    LOOP
        IF pg_catalog.to_regprocedure(format('common.%I(text[])', r.fn)) IS NOT NULL THEN
            EXECUTE format('SELECT common.%I($1)', r.fn) USING r.keys;
        END IF;
    END LOOP;
    RETURN NULL;
END;
$fn$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.rollup_apply_pending() IS
'Deferred constraint trigger function on common.rollup_pending: at the end of the transaction takes every noted parent record and recomputes its rollups over attached_to once, through common.rollup_attached_<parent>(text[]).';

REVOKE EXECUTE ON FUNCTION common.rollup_apply_pending() FROM PUBLIC;

-- PostgreSQL has no CREATE OR REPLACE for a constraint trigger.
DROP TRIGGER IF EXISTS rollup_apply_pending ON common.rollup_pending;
CREATE CONSTRAINT TRIGGER rollup_apply_pending
    AFTER INSERT ON common.rollup_pending
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION common.rollup_apply_pending();
