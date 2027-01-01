-- =====================================================
-- ATTACHABLE ENTITIES
-- =====================================================
-- An attachable entity's records are attached to records of other entities,
-- its targets: comments, files and tasks on an order or a customer. Whether
-- an entity is attachable is a property of the entity (entities.attachable);
-- the target entities it may be attached to are the rows of
-- entity_attachables. A target record is named by its record reference
-- (<table_name>:<key>, 0160_dd_functions.sql), so a target can be a record of
-- any entity and any key type.
--
-- Every attachable entity has one structure. A record has an optional parent,
-- set on insert in attached_to and never changed ('' is no parent), and its
-- link entity <entity>_links names every record it is attached to: its parent,
-- in the one link row marked is_parent, which the database writes and removes
-- with the record or the parent, and the further records it is shown on. A
-- client queries all of them the same way, through the link entity.
--
-- And one permission pattern. "Mine" is: the caller created the record, or one
-- of its assignee fields (ctype assignee) names the caller or one of the
-- caller's roles.
--
--                 with a parent                    without a parent
--   read          the parent is visible            mine, or <entity>:view_all
--   change,       the parent is editable, or the   mine, or <entity>:manage_all
--   delete        parent is visible and (mine, or
--                 <entity>:manage_all)
--
-- The entity's own view_permission and edit_permission always apply, and no
-- permission reaches past the parent. The read side is the entity's
-- select_rule, JsonLogic a module may customize, ANDed with the view
-- permission inside select_rule_<entity> and with the parent's visibility in
-- the policies; an entity that writes none gets the default
-- (dd_attach_default_rule). The change side is generated from created_by and
-- the assignee fields (dd_attach_change_sql, 0160_dd_functions.sql) and is not
-- customizable, so a customized read rule does not change who may change a
-- record.
--
-- What the data dictionary keeps for it, all generated from the catalog:
--   attached_to               the field of an attachable entity and of its
--                             link entity: text, ctype attached_to (a core
--                             marker), optional on the entity and required on
--                             the link entity, set on insert and never
--                             changed, indexed with text_pattern_ops so a
--                             lookup by a table's references can use it
--   <entity>_links            the link entity, entities.link_of = the entity:
--                             its <entity>_id (a parent, cascading) and
--                             attached_to, unique together
--                             (<link>_attached_to_unique), and is_parent, true
--                             on at most one row of a record
--                             (<link>_is_parent_unique); maintained by the
--                             data dictionary alone
--   <entity>:view_all,        the permissions of the pattern, created,
--   <entity>:manage_all       renamed and dropped with the entity, manage_all
--                             including view_all
--   d_attach_check            the attach step (common.attach_check) on the
--                             attachable table and its link table
--   d_attach_parent           the same function after the insert of a record
--                             with a parent, which writes its parent link
--   attached_del/_trc         the delete and truncate triggers of every target
--                             (common.attached_step), and common.attached_<t>,
--                             its delete step (dd_build_attached_triggers)
--   the policies              built by build_select_rule_policy
--                             (0210_computed_validation.sql) from
--                             dd_attach_policy_terms
--   attached_to_label         the target's composed label
--                             (rebuild_entity_function_columns,
--                             0180_managed_enable.sql)
-- dd_attach_refresh rebuilds what depends on the targets and settings
-- whenever they change.
--
-- An is_a type of an attachable entity is an attachable entity of its own: it
-- has the flag, and its own rows in entity_attachables say where its records
-- can be attached, whatever its base lists. What it shares with its base is the
-- storage: attached_to is a field of the root, so the field, the link entity,
-- the two permissions, the policies and the triggers exist once, on the root,
-- whose triggers fire for every record of the family and read its type from
-- the key. On the other side a target listed as a base admits the records of
-- its is_a subtypes: this is a choice, since a subtype's record is a row of the
-- base's list as well, where the base's attachments are offered.
--
-- An attach and the changes that would leave it without a target or a setting
-- are kept apart by locks, at READ COMMITTED, the default and PostgREST's
-- level: the attach step locks the target row and the row of
-- entity_attachables that admits it FOR KEY SHARE, so a delete of the target
-- and a switch-off wait for the attach to commit and then find the attachment;
-- a change of attachable locks the entity's table before it looks for
-- records. pgdocker/pg-attach-race.sh
-- runs these races. A delete or a switch-off at REPEATABLE READ may still miss
-- an attachment committed just before it.

-- =====================================================
-- The settings of an attachable entity
-- =====================================================
-- What an entity may be, checked before anything is built. An attachable
-- entity is a managed entity whose table the data dictionary builds (91001),
-- and without a computed key (91003). A has_a entity is not attachable
-- (91002): its record is its base's record, which is attached or not as a
-- whole. Its name
-- has at most 22 bytes, so its link field <entity>_id on <entity>_links stays
-- within the field-name limit (reserve_field_name_length, 91004). A link
-- entity is refused by protect_link_entity below. attachable changes only
-- while the entity has no records: its records keep their parents in
-- attached_to and their links in the link entity, and a change would leave
-- them without (91005). A listed target stays managed: its delete step lives
-- on its table (91006). An attachable entity gets the field attached_to from
-- the data dictionary, so a field of that name it already has is refused
-- (91022). A change of attachable first locks the entity's table ACCESS
-- EXCLUSIVE, so a record being inserted concurrently is either committed and
-- counted, or waits for the new setting.
--
-- An is_a entity copies attachable from its base when it is created. From then
-- on the value is its own, to switch off and on, with one limit: it can be on
-- only while its base is (91002). That is a technical limit, attached_to being
-- a field of the base, and for the same reason a base that is switched off
-- takes its is_a entities along (dd_attach_entity_changed). 91003, 91004,
-- 91005 and 91022 are about the field and the link entity, which such an
-- entity does not get, so they are not asked of it. What guards its records is
-- 91015: switching it off deletes its rows of entity_attachables. Its
-- attach_permission and attach_on_target_delete are those of its base (91030).
-- That is a choice: the policies and the delete step read them once for the
-- family.
--
-- The link table needs no lock of its
-- own: a link row names a record of the table (a NOT NULL foreign key), and
-- the rebuild of the policies that follows takes ACCESS EXCLUSIVE anyway, so
-- taking it first leaves no lock to upgrade.
-- A rename of an attachable entity to a longer name reaches 91004 here: the
-- rename of its link entity (dd_attach_link_rename, which runs first) waits
-- for a name that fits.
-- An attachable entity always has a select_rule, so its records are read on
-- the select_rule path, where get_record_by_id and the row move read what the
-- policies read: one that has none, on insert, on becoming attachable or
-- when it is cleared, gets the default (dd_attach_default_rule). The default
-- names <entity>:view_all, so a rename rewrites a rule that is still the
-- default, and leaving attachable clears it.
-- As the definer, the record check sees rows the caller cannot read.

-- The longest name of an attachable entity, 22 bytes: its link field
-- <entity>_id on <entity>_links must fit the field-name limit
-- (reserve_field_name_length, 0180_managed_enable.sql).
CREATE OR REPLACE FUNCTION common.dd_attach_name_max()
RETURNS INTEGER AS $$
    SELECT 22;
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_name_max() IS
'The longest name of an attachable entity in bytes, 22: its link field <entity>_id has to fit the field-name limit of <entity>_links.';

-- The WHEN of b_attach_link_rename_trigger reads it as the writer of entities.
REVOKE EXECUTE ON FUNCTION common.dd_attach_name_max() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION common.dd_attach_name_max() TO semantius_user;

-- The assignee fields of an entity, {"<field>": "users" | "roles"}.
CREATE OR REPLACE FUNCTION common.dd_attach_assignees(p_table_name TEXT)
RETURNS JSONB AS $$
    SELECT coalesce(jsonb_object_agg(f.field_name, common.dd_reference_target(f.reference_table)), '{}'::jsonb)
      FROM fields f
     WHERE f.table_name = p_table_name AND f.ctype = 'assignee';
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_assignees(TEXT) IS
'The assignee fields (ctype assignee) of an entity, as an object of field name and the table it references, users or roles.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_assignees(TEXT) FROM PUBLIC;

-- The select_rule an attachable entity gets when it writes none, for the
-- given assignee fields (dd_attach_assignees). <entity>:view_all comes first,
-- so the policy checks it once per statement (build_select_rule_policy); "has
-- a parent" next lets every record with a parent pass, so such a record
-- follows its parent alone, which the policies add; then "mine": created_by,
-- and each assignee field, a user one against $user_id and a role one against
-- $role_ids. An empty attached_to is no parent, as everywhere else.
CREATE OR REPLACE FUNCTION common.dd_attach_default_rule(p_table_name TEXT, p_assignees JSONB)
RETURNS JSONB AS $$
    SELECT jsonb_build_object('or',
               jsonb_build_array(jsonb_build_object('has_permission', p_table_name || ':view_all'),
                                 '{"!=": [{"var": "attached_to"}, ""]}'::jsonb,
                                 '{"==": [{"var": "created_by"}, {"var": "$user_id"}]}'::jsonb)
               || coalesce((SELECT jsonb_agg(CASE WHEN a.value = 'roles'
                                                  THEN jsonb_build_object('in', jsonb_build_array(
                                                           jsonb_build_object('var', a.key), '{"var": "$role_ids"}'::jsonb))
                                                  ELSE jsonb_build_object('==', jsonb_build_array(
                                                           jsonb_build_object('var', a.key), '{"var": "$user_id"}'::jsonb))
                                             END ORDER BY a.key)
                              FROM jsonb_each_text(p_assignees) AS a), '[]'::jsonb));
$$ LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_default_rule(TEXT, JSONB) IS
'The default select_rule of an attachable entity with the given assignee fields: <entity>:view_all, or a parent, or created_by or an assignee field naming the caller or one of the caller''s roles.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_default_rule(TEXT, JSONB) FROM PUBLIC;

-- Refuses p_attachable following p_target when reading the records of
-- p_target follows, through the targets of attachable entities, to the
-- records of p_attachable's family (91024). The policy of an attachable
-- record reads its parent, and the parent's own policy reads its own parent
-- in turn (the policy of a link row reads its record as well), so the
-- policies of both would read each other without end. A family counts by its
-- root, whose policies read the targets of every type.
CREATE OR REPLACE FUNCTION common.dd_attach_cycle_check(p_target TEXT, p_attachable TEXT)
RETURNS VOID AS $$
BEGIN
    IF EXISTS (WITH RECURSIVE reach(root) AS (
                   SELECT a.table_name FROM common.dd_ancestors(p_target) a WHERE a.depth = 0
                   UNION
                   SELECT t.table_name
                     FROM reach r
                     JOIN entities e ON e.table_name = r.root AND e.attachable
                     JOIN entity_attachables ea
                       ON ea.attachable = ANY (ARRAY(SELECT e.table_name
                                                     UNION ALL
                                                     SELECT s.table_name FROM common.dd_is_a_subtypes(e.table_name) s))
                    CROSS JOIN LATERAL common.dd_ancestors(ea.target) t
                    WHERE t.depth = 0)
               SELECT 1 FROM reach r
                 JOIN common.dd_ancestors(p_attachable) a ON a.depth = 0 AND a.table_name = r.root) THEN
        RAISE EXCEPTION 'The records of ${target} follow those of ${attachable}, so ${attachable} cannot follow ${target}'
            USING ERRCODE = '91024',
                  HINT = jsonb_build_object('target', p_target, 'attachable', p_attachable,
                                            'hint', 'Reading either would read the other without end.')::text;
    END IF;
END;
$$ LANGUAGE plpgsql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_cycle_check(TEXT, TEXT) IS
'Refuses (91024) an attachable entity following a target whose records follow, through the targets of attachable entities, the records of the attachable entity''s family.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_cycle_check(TEXT, TEXT) FROM PUBLIC;

CREATE OR REPLACE FUNCTION common.check_entity_attach()
RETURNS TRIGGER AS $$
DECLARE
    v_rows   BOOLEAN := FALSE;
    v_listed TEXT;
    v_type   BOOLEAN := NEW.id_type = 'is_a';
    v_base   entities%ROWTYPE;
BEGIN
    IF v_type THEN
        -- Shared, so a base being switched off at the same time is either
        -- seen here or waits and then finds this row.
        IF TG_OP = 'INSERT' OR (NEW.attachable AND NOT OLD.attachable) THEN
            SELECT * INTO v_base FROM entities WHERE table_name = NEW.id_refentity FOR SHARE;
        ELSE
            SELECT * INTO v_base FROM entities WHERE table_name = NEW.id_refentity;
        END IF;
        -- An unknown base is left to check_entity_family and the foreign key.
        IF FOUND THEN
            IF NEW.attachable AND NOT v_base.attachable AND (TG_OP = 'INSERT' OR NOT OLD.attachable) THEN
                RAISE EXCEPTION 'Entity ${table} cannot be attachable while its base ${base} is not'
                    USING ERRCODE = '91002',
                          HINT = jsonb_build_object('table', NEW.table_name, 'base', NEW.id_refentity,
                                                    'hint', 'Make the base attachable first.')::text;
            END IF;
            IF TG_OP = 'INSERT' THEN
                NEW.attachable := v_base.attachable AND NEW.managed;
                NEW.attach_permission := v_base.attach_permission;
                NEW.attach_on_target_delete := v_base.attach_on_target_delete;
            ELSIF (NEW.attach_permission, NEW.attach_on_target_delete)
                  IS DISTINCT FROM (OLD.attach_permission, OLD.attach_on_target_delete)
              AND (NEW.attach_permission, NEW.attach_on_target_delete)
                  IS DISTINCT FROM (v_base.attach_permission, v_base.attach_on_target_delete) THEN
                RAISE EXCEPTION 'attach_permission and attach_on_target_delete of ${table} come from its base ${base}'
                    USING ERRCODE = '91030',
                          HINT = jsonb_build_object('table', NEW.table_name, 'base', NEW.id_refentity)::text;
            END IF;
        END IF;
    END IF;

    IF NEW.attachable THEN
        IF NOT NEW.managed THEN
            RAISE EXCEPTION 'Entity ${table} is not managed and cannot be attachable'
                USING ERRCODE = '91001',
                      HINT = jsonb_build_object('table', NEW.table_name)::text;
        END IF;
        IF NEW.id_type = 'has_a' THEN
            RAISE EXCEPTION 'Entity ${table} keeps its records in a base and cannot be attachable'
                USING ERRCODE = '91002',
                      HINT = jsonb_build_object('table', NEW.table_name,
                                                'hint', 'Attach the record of its base.')::text;
        END IF;
        IF NEW.id_type = 'computed' THEN
            RAISE EXCEPTION 'Entity ${table} has a computed key and cannot be attachable'
                USING ERRCODE = '91003',
                      HINT = jsonb_build_object('table', NEW.table_name)::text;
        END IF;
        IF NOT v_type AND octet_length(NEW.table_name) > common.dd_attach_name_max() THEN
            RAISE EXCEPTION 'Entity name ${table} is ${length} bytes long: the name of an attachable entity fits only up to ${max} bytes'
                USING ERRCODE = '91004',
                      HINT = jsonb_build_object('table', NEW.table_name, 'length', octet_length(NEW.table_name),
                                                'max', common.dd_attach_name_max())::text;
        END IF;
        IF NOT v_type AND EXISTS (SELECT 1 FROM fields f
                    WHERE f.table_name = NEW.table_name AND f.field_name = 'attached_to'
                      AND f.ctype <> 'attached_to') THEN
            RAISE EXCEPTION 'Entity ${table} has a field attached_to of its own, which an attachable entity keeps for its parent'
                USING ERRCODE = '91022',
                      HINT = jsonb_build_object('table', NEW.table_name,
                                                'hint', 'Rename the field.')::text;
        END IF;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF NOT v_type AND OLD.attachable IS DISTINCT FROM NEW.attachable AND OLD.managed
           AND to_regclass(format('public.%I', common.dd_relation(OLD.table_name, OLD.id_type))) IS NOT NULL THEN
            EXECUTE format('LOCK TABLE public.%I IN ACCESS EXCLUSIVE MODE', common.dd_relation(OLD.table_name, OLD.id_type));
            EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I)', common.dd_relation(OLD.table_name, OLD.id_type))
               INTO v_rows;
            IF v_rows THEN
                RAISE EXCEPTION 'attachable cannot change on ${table} while it has records'
                    USING ERRCODE = '91005',
                          HINT = jsonb_build_object('table', NEW.table_name)::text;
            END IF;
        END IF;

        IF OLD.managed AND NOT NEW.managed THEN
            SELECT min(ea.attachable) INTO v_listed
              FROM entity_attachables ea
             WHERE ea.target = NEW.table_name;
            IF v_listed IS NOT NULL THEN
                RAISE EXCEPTION 'Entity ${target} stays managed while ${attachable} lists it as a target'
                    USING ERRCODE = '91006',
                          HINT = jsonb_build_object('target', NEW.table_name, 'attachable', v_listed)::text;
            END IF;
        END IF;

        -- The default rule names the entity: a rename takes it along, and an
        -- entity that leaves attachable leaves it, while it is still the
        -- default. The fields rows carry the old name until the rename's
        -- cascade.
        IF OLD.attachable AND NOT v_type
           AND NEW.select_rule = common.dd_attach_default_rule(OLD.table_name, common.dd_attach_assignees(OLD.table_name)) THEN
            IF NOT NEW.attachable THEN
                NEW.select_rule := '{}'::jsonb;
            ELSIF OLD.table_name IS DISTINCT FROM NEW.table_name THEN
                NEW.select_rule := common.dd_attach_default_rule(NEW.table_name, common.dd_attach_assignees(OLD.table_name));
            END IF;
        END IF;
    END IF;

    IF NEW.attachable AND NOT v_type AND NEW.select_rule = '{}'::jsonb THEN
        NEW.select_rule := common.dd_attach_default_rule(NEW.table_name,
                               CASE WHEN TG_OP = 'UPDATE' THEN common.dd_attach_assignees(OLD.table_name) ELSE '{}'::jsonb END);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.check_entity_attach() IS
'BEFORE INSERT OR UPDATE trigger on entities: refuses attachable on an entity that is not managed (91001), is has_a, or is_a with a base that is not attachable (91002), has a computed key (91003), a name longer than 22 bytes (91004) or a field attached_to of its own (91022), a change of attachable while the entity has records (91005), and unmanaging an entity that is a listed target (91006). Gives a new is_a entity the attachable, attach_permission and attach_on_target_delete of its base, and refuses other values of the last two later (91030). Gives an attachable entity without a select_rule the default one (dd_attach_default_rule), renames the default with the entity and clears it when the entity leaves attachable.';

REVOKE EXECUTE ON FUNCTION common.check_entity_attach() FROM PUBLIC;

CREATE OR REPLACE TRIGGER check_entity_attach_trigger
    BEFORE INSERT OR UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.check_entity_attach();

-- A link entity <entity>_links (entities.link_of = <entity>) is created, kept
-- and dropped by the data dictionary. Anybody but the data dictionary's own
-- code (BYPASSRLS, as fields_ctype_lock tells it apart; the definer triggers
-- below and the cascades of entities.link_of run as the owner and pass) is
-- refused (91007) exactly the changes below, each for the reason given. Every
-- other column is the administrator's, and a write that changes none of these
-- passes, so a form that sends the whole row back saves. The form shows the
-- locked columns readonly (their input_type_rule, 0150_dd_bootstrap.once.sql).
--
-- Its row in entities:
--   insert, delete  the data dictionary creates the link entity when its
--                   entity becomes attachable and drops it when the entity
--                   leaves attachable (dd_attach_entity_changed). One inserted
--                   directly belongs to no attachable entity; one deleted
--                   directly takes the table the attachable entity keeps its links
--                   in.
--   table_name      the delete step of every target names the link table
--                   (dd_build_attached_triggers) and is not rebuilt when only
--                   the link entity is renamed, so a delete of a target record
--                   would name a table that is gone; and a rename of the
--                   attachable entity renames it to <entity>_links again
--                   (dd_attach_link_rename).
--   module_id       set to the attachable entity's module whenever that entity
--                   changes (dd_attach_entity_changed): modules cascade their
--                   delete to their entities, so a link entity in another
--                   module would be deleted with that module while its
--                   attachable entity still needs it.
--   view_permission, edit_permission
--                   set to the attachable entity's whenever that entity changes
--                   (dd_attach_entity_changed): a record's links are seen and
--                   changed under the permissions of the record's entity, and
--                   a value of the link entity's own would be overwritten by
--                   the next change of the attachable entity.
--   managed         an unmanaged entity gets no DDL and no policy rebuild
--                   (build_select_rule_policy, 0210_computed_validation.sql):
--                   its policies would stop following the attachable entity,
--                   and a rename of that entity would rename the link entity's
--                   row but not its table.
--   entity_type     polymorph_junction, as the data dictionary creates it: its
--                   second leg is attached_to, not a parent field.
--                   dd_is_junction() treats it as a junction, so its rows are
--                   labeled by their attachable record
--                   (rebuild_entity_function_columns, 0180_managed_enable.sql),
--                   and the link row's own label is left empty, so with any
--                   non-junction type every link row would show no label.
--   attachable      its attached_to already carries the attached_to marker, so
--                   attachable would take the link's target column as a
--                   parent, and leaving attachable afterwards would delete that
--                   column with the field (dd_attach_entity_changed).
--   link_of         what makes the row the link entity: every lookup of the
--                   link entity goes through it, and on any other entity it
--                   would make that one a link entity.
--
-- Its fields rows:
--   <entity>_id     not deleted, renamed or given another format: the attach
--                   step (common.attach_check), the policies
--                   (dd_attach_policy_terms, 0210_computed_validation.sql) and
--                   <link>_attached_to_unique find the record through this
--                   parent column by that name, and a rename of the attachable
--                   entity renames it (dd_attach_link_rename). Its ctype is
--                   empty, so the core field protections do not cover it.
--   is_parent       not deleted, renamed or given another format: the attach
--                   step finds the parent link by it, and
--                   <link>_is_parent_unique keeps one per record through it.
--                   Its ctype is empty as well.
--   attached_to     its input_type stays required: the attach step leaves an
--                   empty target to the required check of attached_to. The
--                   core field protections cover its name, format, default and
--                   deletion.
CREATE OR REPLACE FUNCTION common.protect_link_entity()
RETURNS TRIGGER AS $$
DECLARE
    v_privileged BOOLEAN;
    v_table      TEXT;
    v_link_of    TEXT;
BEGIN
    SELECT rolbypassrls INTO v_privileged FROM pg_roles WHERE rolname = current_user;
    IF COALESCE(v_privileged, FALSE) THEN
        RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    END IF;

    IF TG_TABLE_NAME = 'entities' THEN
        IF TG_OP = 'INSERT' THEN
            IF NEW.link_of IS NOT NULL THEN
                v_table := NEW.table_name;
            END IF;
        ELSIF TG_OP = 'DELETE' THEN
            IF OLD.link_of IS NOT NULL THEN
                v_table := OLD.table_name;
            END IF;
        ELSIF (OLD.link_of IS NOT NULL OR NEW.link_of IS NOT NULL)
              AND (OLD.table_name, OLD.module_id, OLD.view_permission, OLD.edit_permission,
                   OLD.managed, OLD.entity_type, OLD.attachable, OLD.link_of)
                  IS DISTINCT FROM
                  (NEW.table_name, NEW.module_id, NEW.view_permission, NEW.edit_permission,
                   NEW.managed, NEW.entity_type, NEW.attachable, NEW.link_of) THEN
            v_table := OLD.table_name;
        END IF;
    ELSIF TG_OP <> 'INSERT' THEN
        -- A field of its own may be added to a link entity; a field moved
        -- between entities is refused for every field (90221).
        SELECT e.link_of INTO v_link_of
          FROM entities e
         WHERE e.table_name = OLD.table_name AND e.link_of IS NOT NULL;
        IF v_link_of IS NOT NULL
           AND ((OLD.field_name IN (v_link_of || '_id', 'is_parent')
                 AND (TG_OP = 'DELETE'
                      OR (OLD.field_name, OLD.format) IS DISTINCT FROM (NEW.field_name, NEW.format)))
                OR (TG_OP = 'UPDATE' AND OLD.field_name = 'attached_to'
                    AND OLD.input_type IS DISTINCT FROM NEW.input_type)) THEN
            v_table := OLD.table_name;
        END IF;
    END IF;
    IF v_table IS NOT NULL THEN
        RAISE EXCEPTION '${table} is a link entity the data dictionary maintains'
            USING ERRCODE = '91007',
                  HINT = jsonb_build_object('table', v_table,
                                            'hint', 'Change the attachable entity it belongs to instead.')::text;
    END IF;
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.protect_link_entity() IS
'BEFORE INSERT OR UPDATE OR DELETE trigger on entities and fields: refuses anybody but the data dictionary (91007) an insert or delete of a link entity''s row, a change of its table_name, module_id, view_permission, edit_permission, managed, entity_type, attachable or link_of, a link_of on any other entity, a delete, rename or format change of its <entity>_id and is_parent fields and an input_type change of its attached_to. Every other change of a link entity and its fields passes.';

REVOKE EXECUTE ON FUNCTION common.protect_link_entity() FROM PUBLIC;

CREATE OR REPLACE TRIGGER protect_link_entity_trigger
    BEFORE INSERT OR UPDATE OR DELETE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.protect_link_entity();

CREATE OR REPLACE TRIGGER protect_link_entity_trigger
    BEFORE INSERT OR UPDATE OR DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.protect_link_entity();

-- =====================================================
-- The target entities: entity_attachables
-- =====================================================
-- A row switches an attachable entity on for a target entity. A row changes
-- only with a rename of one of its entities, which the foreign keys carry; any
-- other change is a delete and an insert, so that each is checked (91008).
-- The entity is attachable (91009). A target carries the
-- delete step on its table and has a key that never changes, so it is a
-- managed entity (91010) with a table of its own - not has_a, whose base is
-- the target (91011), nor a link entity (91012) - outside the attachable
-- entity's family, itself included (91013), one whose records do not follow
-- the attachable entity's in turn (dd_attach_cycle_check, 91024), with an
-- immutable key
-- (pk_immutable): neither a computed system table nor permissions or
-- entities, whose keys are renamed with ON UPDATE CASCADE (91014). An entity
-- that does not exist is left to the foreign keys.
--
-- 91009 is a technical limit: the records of an entity that is not attachable
-- have no attached_to to name the target in. An is_a type of an attachable
-- entity is listed like any other attachable entity, and a row of its base does
-- not list it: with tasks alone listed for projects, no other type of task can
-- be attached to a project.
CREATE OR REPLACE FUNCTION common.check_entity_attachable_row()
RETURNS TRIGGER AS $$
DECLARE
    v_attachable entities%ROWTYPE;
    v_target     entities%ROWTYPE;
    v_hint       TEXT := jsonb_build_object('target', NEW.target, 'attachable', NEW.attachable)::text;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF EXISTS (SELECT 1 FROM entities e WHERE e.table_name = OLD.target)
           AND EXISTS (SELECT 1 FROM entities e WHERE e.table_name = OLD.attachable) THEN
            RAISE EXCEPTION 'The target ${target} of ${attachable} is not changed in place'
                USING ERRCODE = '91008',
                      HINT = jsonb_build_object('target', NEW.target, 'attachable', NEW.attachable,
                                                'hint', 'Delete the row of entity_attachables and insert the new one.')::text;
        END IF;
        RETURN NEW;
    END IF;

    SELECT * INTO v_attachable FROM entities WHERE table_name = NEW.attachable;
    SELECT * INTO v_target FROM entities WHERE table_name = NEW.target;
    IF v_attachable.table_name IS NULL OR v_target.table_name IS NULL THEN
        RETURN NEW;
    END IF;
    IF NOT v_attachable.attachable THEN
        RAISE EXCEPTION 'Entity ${attachable} is not attachable and cannot be switched on for ${target}'
            USING ERRCODE = '91009', HINT = v_hint;
    END IF;
    IF NOT v_target.managed THEN
        RAISE EXCEPTION 'Entity ${target} is not managed and cannot be a target of ${attachable}'
            USING ERRCODE = '91010', HINT = v_hint;
    END IF;
    IF v_target.id_type = 'has_a' THEN
        RAISE EXCEPTION 'Entity ${target} keeps its records in its base and cannot be a target of ${attachable}'
            USING ERRCODE = '91011',
                  HINT = jsonb_build_object('target', NEW.target, 'attachable', NEW.attachable,
                                            'hint', 'List its base as the target.')::text;
    END IF;
    IF v_target.link_of IS NOT NULL THEN
        RAISE EXCEPTION 'Entity ${target} is a link entity and cannot be a target of ${attachable}'
            USING ERRCODE = '91012', HINT = v_hint;
    END IF;
    IF NEW.target IN (SELECT f.table_name FROM common.dd_family(NEW.attachable) f) THEN
        RAISE EXCEPTION 'Entity ${target} is of the family of ${attachable} and cannot be its target'
            USING ERRCODE = '91013', HINT = v_hint;
    END IF;
    PERFORM common.dd_attach_cycle_check(NEW.target, NEW.attachable);
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t
                    WHERE t.tgrelid = to_regclass(format('public.%I', common.dd_relation(v_target.table_name, v_target.id_type)))
                      AND t.tgname = 'pk_immutable') THEN
        RAISE EXCEPTION 'The key of ${target} can change, so it cannot be a target of ${attachable}'
            USING ERRCODE = '91014', HINT = v_hint;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.check_entity_attachable_row() IS
'BEFORE INSERT OR UPDATE trigger on entity_attachables: refuses any change of a row but the rename its foreign keys carry (91008), an entity that is not attachable (91009), and a target that is not managed (91010), has_a (91011), a link entity (91012), of the attachable entity''s family (91013), whose records follow the attachable entity''s (91024) or whose key can change (91014).';

REVOKE EXECUTE ON FUNCTION common.check_entity_attachable_row() FROM PUBLIC;

CREATE OR REPLACE TRIGGER check_entity_attachable_row_trigger
    BEFORE INSERT OR UPDATE ON entity_attachables
    FOR EACH ROW
    EXECUTE FUNCTION common.check_entity_attachable_row();

-- Whether records of an attachable entity are attached to records of one of
-- the given tables, in attached_to or in its link entity. Both are the root's
-- and hold the records of the whole family, so those of other types are told
-- apart by the prefix of their key, as dd_record_ref does: a root's own records
-- are the ones that carry the prefix of no is_a type. The patterns are
-- constant prefixes, so the text_pattern_ops index of attached_to serves them.
-- SECURITY INVOKER: its callers are definer triggers and run as the owner, so
-- an attachment the caller cannot see still counts.
CREATE OR REPLACE FUNCTION common.dd_attachments_exist(p_attachable TEXT, p_tables TEXT[])
RETURNS BOOLEAN AS $$
DECLARE
    v_found    BOOLEAN;
    v_match    TEXT;
    v_root     TEXT;
    v_prefix   TEXT;
    v_prefixes TEXT[];
    r          RECORD;
BEGIN
    SELECT a.table_name INTO v_root FROM common.dd_ancestors(p_attachable) a WHERE a.depth = 0;
    SELECT e.type_prefix INTO v_prefix FROM entities e WHERE e.table_name = p_attachable AND e.id_type = 'is_a';
    SELECT array_agg(s.type_prefix) INTO v_prefixes FROM common.dd_is_a_subtypes(p_attachable) s;
    SELECT string_agg(format('x.attached_to LIKE %L', common.dd_ref_like(t)), ' OR ')
      INTO v_match
      FROM unnest(p_tables) AS t;
    IF v_match IS NULL THEN
        RETURN FALSE;
    END IF;
    FOR r IN
        SELECT common.dd_relation(e.table_name, e.id_type) AS rel,
               CASE WHEN e.link_of IS NULL THEN e.id_column ELSE e.link_of || '_id' END AS key
          FROM fields f
          JOIN entities e ON e.table_name = f.table_name
         WHERE f.ctype = 'attached_to'
           AND (e.table_name = v_root OR e.link_of = v_root)
    LOOP
        CONTINUE WHEN to_regclass(format('public.%I', r.rel)) IS NULL;
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I x WHERE (%s)%s)', r.rel, v_match,
                       CASE WHEN v_prefix IS NOT NULL
                                THEN format(' AND common.type_prefix(x.%I::text) = %L', r.key, v_prefix)
                            WHEN v_prefixes IS NOT NULL
                                THEN format(' AND common.type_prefix(x.%I::text) <> ALL (%L::text[])', r.key, v_prefixes)
                            ELSE ''
                       END) INTO v_found;
        IF v_found THEN
            RETURN TRUE;
        END IF;
    END LOOP;
    RETURN FALSE;
END;
$$ LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attachments_exist(TEXT, TEXT[]) IS
'TRUE when records of the attachable entity itself, not of its is_a types, are attached to a record of one of the tables, in attached_to or in the link entity, whether or not the caller can see them.';

REVOKE EXECUTE ON FUNCTION common.dd_attachments_exist(TEXT, TEXT[]) FROM PUBLIC;

-- Switching an attachable entity off for a target, by a delete of the row or
-- by the cascade of deleting the target entity, is refused while its records
-- are attached there (91015): they would keep a target nothing admits any
-- more, and whose delete step is gone. Only records of that very entity count:
-- those of its is_a types stand on rows of their own. The records of the target's is_a
-- subtypes count, since a base admits them. An attachable entity or module
-- deleted in the same statement takes its records along, and does not count.
CREATE OR REPLACE FUNCTION common.check_entity_attachable_delete()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM entities e JOIN modules m ON m.id = e.module_id
                    WHERE e.table_name = OLD.attachable) THEN
        RETURN OLD;
    END IF;
    IF common.dd_attachments_exist(OLD.attachable,
                            ARRAY[OLD.target] || ARRAY(SELECT s.table_name FROM common.dd_is_a_subtypes(OLD.target) s)) THEN
        RAISE EXCEPTION 'Records of ${attachable} are attached to ${target}'
            USING ERRCODE = '91015',
                  HINT = jsonb_build_object('attachable', OLD.attachable, 'target', OLD.target,
                                            'hint', 'Delete those records or their links first.')::text;
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.check_entity_attachable_delete() IS
'BEFORE DELETE trigger on entity_attachables: refuses switching an attachable entity off for a target entity, or deleting the target, while its records are attached to records of the target or of its is_a subtypes (91015).';

REVOKE EXECUTE ON FUNCTION common.check_entity_attachable_delete() FROM PUBLIC;

CREATE OR REPLACE TRIGGER check_entity_attachable_delete_trigger
    BEFORE DELETE ON entity_attachables
    FOR EACH ROW
    EXECUTE FUNCTION common.check_entity_attachable_delete();

CREATE OR REPLACE FUNCTION common.dd_entity_attachables_changed()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM common.dd_attach_refresh(ARRAY[OLD.attachable, OLD.target]);
    ELSE
        PERFORM common.dd_attach_refresh(ARRAY[NEW.attachable, NEW.target]);
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_entity_attachables_changed() IS
'AFTER INSERT OR UPDATE OR DELETE trigger on entity_attachables: rebuilds what depends on the targets of the attachable entity (dd_attach_refresh).';

REVOKE EXECUTE ON FUNCTION common.dd_entity_attachables_changed() FROM PUBLIC;

CREATE OR REPLACE TRIGGER zz_entity_attachables_changed_trigger
    AFTER INSERT OR UPDATE OR DELETE ON entity_attachables
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_entity_attachables_changed();

-- =====================================================
-- The attach step: d_attach_check and d_attach_parent
-- =====================================================
-- On insert of an attachable record with a parent, or of a link row,
-- common.attach_target checks the target. The reference is spelled
-- canonically first (dd_record_ref_canonical): text that is no reference, a
-- table that is no entity and a key that is no value of its type give none.
-- get_record_by_id then checks the caller's read rights on every level of the
-- record and answers NULL alike for a record that does not exist and one the
-- caller cannot see, so the one refusal for all of them (91018) tells nothing
-- about records the caller cannot see. The target's table must be one the
-- attachable entity admits (dd_attach_targets: a listed target or an is_a
-- subtype of one, 91019). The attachable entity asked is the record's own type,
-- read from its key (dd_record_ref), not the root whose table the trigger is
-- on; the row of entity_attachables that admits it is
-- locked FOR KEY SHARE first, so a switch-off waits for this attach to commit
-- and then finds its record (91015), and one that committed while this waited
-- admits nothing any more. With the attach permission edit the caller must
-- hold the edit permission of every level of it (91020). Last, the target row
-- is locked FOR KEY SHARE, so a concurrent delete of it waits until the
-- attachment is committed and its delete step then finds it; a delete that
-- committed while the attach waited leaves no row to lock, and the attach is
-- refused as for a record that does not exist. The reference is written in its
-- canonical spelling. An empty attached_to is a record without a parent, to
-- the policies, the rules and get_record_by_id alike; on a link row the
-- required check of attached_to refuses it.
--
-- The parent link: after the insert of a record with a parent, the same
-- function, as d_attach_parent, writes the link row that names the parent,
-- is_parent true, so the link entity lists every record the record is attached
-- to. After the insert, because the link's foreign key needs the record (an
-- is_a record is written through its view, whose routine inserts the root row).
-- That link passes without the link checks, the insert has checked the parent
-- already: a link row with is_parent is accepted only when it names its
-- record's attached_to and the record has no parent link yet, which holds only
-- for the row written here, and is refused otherwise (91028). The parent link
-- goes only with its record or with its parent: its delete is refused while
-- both exist (91028), so the record's own cascade, the delete step of the
-- parent and the purge of a module delete pass. A client's link to the
-- record's own parent is refused (91027): the database wrote it already.
--
-- A link row is written on behalf of its attachable record, so adding or
-- removing one needs the right to change that record and the attach
-- permission on the target. On delete the policies of the link entity hold
-- both (dd_attach_policy_terms). On insert the record must be visible to the
-- caller (91021), the caller may change it (the change side of the pattern,
-- dd_attach_change_sql, 91023), and the target meets the attach permission
-- (common.attach_target); the link entity's own policy holds the record's edit
-- permission. All of these are the root's. A record of an is_a type is also
-- held to its type, on insert and on delete, as an update through the type's
-- view would be: visible on every level, and the edit permission of every
-- level (common.attach_may_change, 91023). Then, on insert and on delete, the
-- record's own rules are asked on every level,
-- as for an update of it that changes nothing (common.attach_record_rules): a
-- task's rule 90279 limits a member of its role to claiming it. A link whose
-- target record is gone passes (dd_attach_target_exists): the delete step of a
-- target removes the links to it as a foreign-key cascade would, and a link to
-- a record that no longer exists is no change of the attachable record. A
-- record that is gone itself (its delete cascades to its links) has nothing to
-- ask.
--
-- A parent is set on insert and never changed: an update that changes
-- attached_to of an attachable record is refused (91025), and so is one that
-- changes a link row's record, target or is_parent (91026), since a link is
-- removed and added, never changed. An update that sends the stored values
-- passes.
--
-- SECURITY DEFINER, owned by the owner: they read entity_attachables and the
-- attachable records and lock the target, and get_record_by_id, which
-- authenticates through rbac.uid(), answers for the caller's own rights. A
-- privileged direct session (dd_privileged_session, a migration's seed) is not
-- held to the edit permissions, the change right nor the rules;
-- get_record_by_id reads for it unchecked.

-- Whether the caller holds every edit permission of a target's levels
-- (dd_attach_targets), as attaching with the attach permission edit needs.
CREATE OR REPLACE FUNCTION common.dd_attach_may_edit(p_permissions TEXT[])
RETURNS BOOLEAN AS $$
    SELECT common.dd_privileged_session()
        OR NOT EXISTS (SELECT 1 FROM unnest(p_permissions) AS p WHERE NOT rbac.has_permission(p));
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_may_edit(TEXT[]) IS
'TRUE when the caller holds every one of the edit permissions of a target''s levels, or runs a privileged direct session.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_may_edit(TEXT[]) FROM PUBLIC;

CREATE OR REPLACE FUNCTION common.attach_target(p_attachable TEXT, p_ref TEXT, p_edit BOOLEAN)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_ref    TEXT := common.dd_record_ref_canonical(p_ref);
    v_split  RECORD;
    v_target RECORD;
    v_locked INTEGER;
BEGIN
    SELECT * INTO v_split FROM common.dd_record_ref_split(v_ref);
    IF v_ref IS NOT NULL AND get_record_by_id(v_split.table_name, v_split.key) IS NOT NULL THEN
        PERFORM 1
           FROM entity_attachables ea
          WHERE ea.attachable = p_attachable
            AND ea.target IN (SELECT a.table_name FROM common.dd_ancestors(v_split.table_name) a)
            FOR KEY SHARE;
        SELECT * INTO v_target FROM common.dd_attach_targets(p_attachable) t WHERE t.table_name = v_split.table_name;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Records of ${attachable} cannot be attached to ${target}'
                USING ERRCODE = '91019',
                      HINT = jsonb_build_object('attachable', p_attachable, 'target', v_split.table_name)::text;
        END IF;
        IF p_edit AND NOT common.dd_attach_may_edit(v_target.edit_permissions) THEN
            RAISE EXCEPTION 'Attaching ${attachable} records to ${reference} needs the edit permission of ${target}'
                USING ERRCODE = '91020',
                      HINT = jsonb_build_object('attachable', p_attachable, 'reference', v_ref,
                                                'target', v_split.table_name)::text;
        END IF;
        -- rels[1] is the root's table, which holds a row for every record.
        EXECUTE format('SELECT 1 FROM public.%I t WHERE t.%I = $1::%s FOR KEY SHARE',
                       v_target.rels[1], v_target.id_column, v_target.key_type)
           INTO v_locked
          USING v_split.key;
    END IF;

    -- No reference, not found, not visible, or deleted while the lock waited.
    IF v_locked IS NULL THEN
        RAISE EXCEPTION 'No record ${reference} to attach ${attachable} records to'
            USING ERRCODE = '91018',
                  HINT = jsonb_build_object('reference', p_ref, 'attachable', p_attachable)::text;
    END IF;
    RETURN v_ref;
END;
$$;

COMMENT ON FUNCTION common.attach_target(TEXT, TEXT, BOOLEAN) IS
'The attach step for one target: refuses a target table the attachable entity does not admit (91019) and, with p_edit, a target whose levels'' edit permission the caller lacks (91020); locks the target row FOR KEY SHARE and refuses text that is no reference, a record that does not exist, that the caller cannot see or that a delete removed meanwhile, alike (91018). Returns the canonical reference.';

REVOKE EXECUTE ON FUNCTION common.attach_target(TEXT, TEXT, BOOLEAN) FROM PUBLIC;

-- Whether the record a reference names still exists, as the owner sees it:
-- the row in the table of the family's root, of an entity whose module is not
-- being deleted. A record of a target a module delete is dropping counts as
-- gone (dd_attach_target_purge runs before its table is dropped).
CREATE OR REPLACE FUNCTION common.dd_attach_target_exists(p_ref TEXT)
RETURNS BOOLEAN AS $$
DECLARE
    v_split RECORD;
    v_root  entities%ROWTYPE;
    v_found BOOLEAN;
BEGIN
    SELECT * INTO v_split FROM common.dd_record_ref_split(p_ref);
    SELECT e.* INTO v_root
      FROM common.dd_ancestors(v_split.table_name) a
      JOIN entities e ON e.table_name = a.table_name
      JOIN modules m ON m.id = e.module_id
     WHERE a.depth = 0;
    IF NOT FOUND OR to_regclass(format('public.%I', v_root.table_name)) IS NULL
       OR common.dd_key_cast(v_split.key, common.dd_key_type(v_root.table_name)) IS NULL THEN
        RETURN FALSE;
    END IF;
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I t WHERE t.%I = $1::%s)',
                   v_root.table_name, v_root.id_column, common.dd_key_type(v_root.table_name))
       INTO v_found
      USING v_split.key;
    RETURN v_found;
END;
-- SECURITY INVOKER: its caller, common.attach_check, runs as the owner.
$$ LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_target_exists(TEXT) IS
'Whether the record a record reference names exists, read past row-level security; a record of an entity whose module is being deleted counts as gone.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_target_exists(TEXT) FROM PUBLIC;

-- Whether the caller may change a record of the given type: sees it, and holds
-- the edit permission of every level it is stored in. The policies on the
-- link entity ask this of the root alone.
CREATE OR REPLACE FUNCTION common.attach_may_change(p_type TEXT, p_key TEXT)
RETURNS BOOLEAN AS $$
    SELECT common.dd_privileged_session()
        OR (public.get_record_by_id(p_type, p_key) IS NOT NULL
            AND common.dd_attach_may_edit((SELECT array_agg(DISTINCT e.edit_permission)
                                             FROM common.dd_ancestors(p_type) a
                                             JOIN entities e ON e.table_name = a.table_name)));
$$ LANGUAGE sql STABLE SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.attach_may_change(TEXT, TEXT) IS
'TRUE when the caller sees the record and holds the edit permission of every level of its type, or runs a privileged direct session.';

REVOKE EXECUTE ON FUNCTION common.attach_may_change(TEXT, TEXT) FROM PUBLIC;

-- The rules of an attachable record asked as for an update that changes
-- nothing (mode update, the record as $old and as the new record), the record
-- read as the owner. Every level of its type is asked, root first: the root
-- with its own row, as its table's trigger does, and the others with the whole
-- record, as the type's write routine does. A record that is gone, a level
-- without rules and a privileged direct session pass.
CREATE OR REPLACE FUNCTION common.attach_record_rules(p_attachable TEXT, p_key TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_row JSONB;
    r     RECORD;
BEGIN
    IF common.dd_privileged_session() THEN
        RETURN;
    END IF;
    FOR r IN
        SELECT 'record_rules_' || e.table_name AS rules,
               CASE WHEN a.depth = 0 THEN e.table_name ELSE p_attachable END AS source,
               e.id_column
          FROM common.dd_ancestors(p_attachable) a
          JOIN entities e ON e.table_name = a.table_name
         WHERE to_regprocedure(format('common.%I(text, jsonb, jsonb)', 'record_rules_' || e.table_name)) IS NOT NULL
         ORDER BY a.depth
    LOOP
        EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE t.%I = $1::%s',
                       r.source, r.id_column, common.dd_key_type(p_attachable))
           INTO v_row
          USING p_key;
        IF v_row IS NOT NULL THEN
            EXECUTE format('SELECT common.%I(''update'', $1, $1)', r.rules) USING v_row;
        END IF;
    END LOOP;
END;
$$;

COMMENT ON FUNCTION common.attach_record_rules(TEXT, TEXT) IS
'Evaluates the rules of an attachable record, those of every level of its type, as for an update that changes nothing, so a failing validation rule refuses; a record that is gone, a level without rules and a privileged direct session pass.';

REVOKE EXECUTE ON FUNCTION common.attach_record_rules(TEXT, TEXT) FROM PUBLIC;

CREATE OR REPLACE FUNCTION common.attach_check()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_entity     entities%ROWTYPE;
    v_attachable entities%ROWTYPE;
    v_link       TEXT;
    v_link_field TEXT;
    v_key_type   TEXT;
    v_ref        TEXT;
    v_record     TEXT;
    v_type       TEXT;
    v_row        JSONB;
    v_found      BOOLEAN;
BEGIN
    SELECT * INTO v_entity FROM entities WHERE table_name = TG_TABLE_NAME;
    IF v_entity.link_of IS NOT NULL THEN
        SELECT * INTO v_attachable FROM entities WHERE table_name = v_entity.link_of;
        v_link_field := v_attachable.table_name || '_id';
    ELSE
        v_attachable := v_entity;
    END IF;
    v_key_type := common.dd_key_type(v_attachable.table_name)::text;

    -- d_attach_parent: the record is stored, so its parent link can name it.
    IF TG_WHEN = 'AFTER' THEN
        SELECT l.table_name INTO v_link FROM entities l WHERE l.link_of = v_attachable.table_name;
        EXECUTE format('INSERT INTO public.%I (%I, attached_to, is_parent) VALUES ($1::%s, $2, TRUE)',
                       v_link, v_attachable.table_name || '_id', v_key_type)
          USING to_jsonb(NEW) ->> v_attachable.id_column, to_jsonb(NEW) ->> 'attached_to';
        RETURN NULL;
    END IF;

    -- The type of the record: the is_a type its key's prefix names, else the
    -- entity itself. The key is there already, given by a default or by a
    -- trigger that sorts before this one.
    v_record := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END
                ->> coalesce(v_link_field, v_attachable.id_column);
    v_type := coalesce((common.dd_record_ref_split(common.dd_record_ref(v_attachable.table_name, v_record))).table_name,
                       v_attachable.table_name);

    -- Only a link table has the trigger on delete. A link to a record that is
    -- gone is removed without the rules, and so is the parent link of a record
    -- that is gone.
    IF TG_OP = 'DELETE' THEN
        IF common.dd_attach_target_exists(to_jsonb(OLD) ->> 'attached_to') THEN
            IF (to_jsonb(OLD) ->> 'is_parent')::boolean
               AND common.dd_attach_target_exists(common.dd_record_ref(v_attachable.table_name, v_record)) THEN
                RAISE EXCEPTION 'The link of ${reference} to its parent ${parent} goes only with the record or the parent'
                    USING ERRCODE = '91028',
                          HINT = jsonb_build_object('reference', common.dd_record_ref(v_attachable.table_name, v_record),
                                                    'parent', to_jsonb(OLD) ->> 'attached_to',
                                                    'hint', 'Delete the record instead.')::text;
            END IF;
            IF v_type <> v_attachable.table_name
               AND common.dd_attach_target_exists(common.dd_record_ref(v_type, v_record))
               AND NOT common.attach_may_change(v_type, v_record) THEN
                RAISE EXCEPTION 'Linking ${reference} needs the right to change it'
                    USING ERRCODE = '91023',
                          HINT = jsonb_build_object('reference', common.dd_record_ref(v_type, v_record),
                                                    'target', to_jsonb(OLD) ->> 'attached_to')::text;
            END IF;
            PERFORM common.attach_record_rules(v_type, v_record);
        END IF;
        RETURN OLD;
    END IF;

    v_ref := to_jsonb(NEW) ->> 'attached_to';

    IF TG_OP = 'UPDATE' THEN
        IF EXISTS (SELECT 1 FROM unnest(ARRAY['attached_to', v_link_field, CASE WHEN v_link_field IS NOT NULL THEN 'is_parent' END]) AS c(name)
                    WHERE c.name IS NOT NULL AND to_jsonb(NEW) -> c.name IS DISTINCT FROM to_jsonb(OLD) -> c.name) THEN
            IF v_link_field IS NULL THEN
                RAISE EXCEPTION 'The parent ${reference} of a record of ${attachable} is not changed'
                    USING ERRCODE = '91025',
                          HINT = jsonb_build_object('reference', to_jsonb(OLD) ->> 'attached_to',
                                                    'attachable', v_attachable.table_name,
                                                    'hint', 'Delete the record and attach a new one.')::text;
            END IF;
            RAISE EXCEPTION 'A link of ${attachable} to ${reference} is not changed'
                USING ERRCODE = '91026',
                      HINT = jsonb_build_object('reference', to_jsonb(OLD) ->> 'attached_to',
                                                'attachable', v_attachable.table_name,
                                                'hint', 'Remove the link and add the new one.')::text;
        END IF;
    END IF;

    IF TG_OP = 'INSERT' AND v_link_field IS NOT NULL THEN
        -- The parent link d_attach_parent writes: it names its record's
        -- attached_to, and the record has none yet. Every other one is a
        -- client's.
        IF (to_jsonb(NEW) ->> 'is_parent')::boolean THEN
            EXECUTE format('SELECT $2 <> '''' AND a.attached_to = $2 AND NOT EXISTS (SELECT 1 FROM public.%I l WHERE l.%I = a.%I AND l.is_parent)
                              FROM public.%I a WHERE a.%I = $1::%s',
                           TG_TABLE_NAME, v_link_field, v_attachable.id_column,
                           v_attachable.table_name, v_attachable.id_column, v_key_type)
               INTO v_found
              USING v_record, v_ref;
            IF coalesce(v_found, FALSE) THEN
                RETURN NEW;
            END IF;
            RAISE EXCEPTION 'The link of ${reference} to its parent is written by the database'
                USING ERRCODE = '91028',
                      HINT = jsonb_build_object('reference', common.dd_record_ref(v_attachable.table_name, v_record),
                                                'hint', 'Create the record with attached_to, or add a link without is_parent.')::text;
        END IF;
    END IF;

    -- An update keeps its parent or link as it is, and an insert of a record
    -- without a parent, or of a link without a target, which the required
    -- check of attached_to refuses, has nothing to check.
    IF TG_OP = 'INSERT' AND v_ref <> '' THEN
        v_ref := common.attach_target(v_type, v_ref, v_attachable.attach_permission = 'edit');
    END IF;

    IF TG_OP = 'INSERT' AND v_ref <> '' AND v_link_field IS NOT NULL THEN
        v_row := get_record_by_id(v_type, v_record);
        IF v_row IS NULL THEN
            RAISE EXCEPTION 'No record ${reference} to link to ${target}'
                USING ERRCODE = '91021',
                      HINT = jsonb_build_object('reference', common.dd_record_ref(v_attachable.table_name, v_record),
                                                'target', v_ref)::text;
        END IF;
        IF v_row ->> 'attached_to' = v_ref THEN
            RAISE EXCEPTION '${target} is the parent of ${reference}, which is linked to it already'
                USING ERRCODE = '91027',
                      HINT = jsonb_build_object('reference', common.dd_record_ref(v_attachable.table_name, v_record),
                                                'target', v_ref,
                                                'hint', 'The database writes the link of a record to its parent.')::text;
        END IF;
        -- The change side of the pattern, read as the owner: the record is
        -- visible (above), so the parent is too, and what is left of "the
        -- parent is editable" is its edit permissions.
        IF NOT common.dd_privileged_session() THEN
            EXECUTE format('SELECT %s FROM public.%I a WHERE a.%I = $1::%s',
                           common.dd_attach_change_sql(v_attachable.table_name, 'a'),
                           v_attachable.table_name, v_attachable.id_column, v_key_type)
               INTO v_found
              USING v_record;
            IF NOT coalesce(v_found, FALSE)
               OR (v_type <> v_attachable.table_name AND NOT common.attach_may_change(v_type, v_record)) THEN
                RAISE EXCEPTION 'Linking ${reference} needs the right to change it'
                    USING ERRCODE = '91023',
                          HINT = jsonb_build_object('reference', common.dd_record_ref(v_attachable.table_name, v_record),
                                                    'target', v_ref)::text;
            END IF;
        END IF;
        PERFORM common.attach_record_rules(v_type, v_record);
    END IF;

    -- The canonical reference, when it is not the one sent. The row is
    -- rebuilt through EXECUTE, which plans against the table as it is now, as
    -- common.typeid_assign explains, and only last: NEW is a record of the
    -- statement's row type afterwards, which the statements above were not
    -- planned for.
    IF v_ref IS DISTINCT FROM to_jsonb(NEW) ->> 'attached_to' THEN
        EXECUTE 'SELECT r.* FROM jsonb_populate_record($1, $2) AS r'
           INTO NEW USING NEW, jsonb_build_object('attached_to', v_ref);
    END IF;
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION common.attach_check() IS
'Trigger function of an attachable entity''s table (d_attach_check BEFORE INSERT OR UPDATE, d_attach_parent AFTER INSERT of a record with a parent) and of its link table (d_attach_check BEFORE INSERT OR UPDATE OR DELETE). On insert checks a parent or link target through common.attach_target, for the record''s own is_a type, and writes its canonical reference; after the insert of a record with a parent writes its parent link (is_parent). A link row''s record must be visible (91021) and changeable by the caller (91023), its target must not be the record''s parent (91027), and the record''s rules pass, on insert and on the delete of a link whose target still exists (common.attach_record_rules); a parent link is accepted only as the database writes it and is not deleted while its record and parent exist (91028). On update refuses a changed attached_to (91025) and a changed link row (91026).';

REVOKE EXECUTE ON FUNCTION common.attach_check() FROM PUBLIC;

-- =====================================================
-- The delete step on every target: attached_del and attached_trc
-- =====================================================
-- Every target table carries two statement-level triggers of
-- common.attached_step: after a delete it hands the keys of the deleted rows
-- to the table's delete step common.attached_<t>, and before a TRUNCATE, which
-- fires no delete triggers, it refuses while anything is attached to the table
-- (91017). They sit on the table that stores the target's records: for an is_a
-- target the root's, whose rows every subtype record has. The trigger names
-- carry no table name, so a rename leaves them as they are.
--
-- common.attached_<t>(keys) is generated per target table and rebuilt like the
-- rollup functions (rollup_build_link, 0440_rollup.sql). The reference of a
-- key names the subtype its prefix belongs to. For those references it
--   * refuses, for an attachable entity whose attach_on_target_delete is
--     restrict, while a record has one of them as its parent (91016), and
--     otherwise deletes those records, their parent links with them;
--   * removes the link rows that name them. Their target is gone, so the
--     attachable entity's rules do not hold them back (common.attach_check);
--     a record without a parent that lost its last link stays, as one
--     created without any does.
-- The deletes run as the definer, past the row-level security of the
-- attachable entity, as a foreign-key cascade does; its row triggers, its
-- rules among them, run as they do for one. A record of an is_a attachable
-- entity is deleted through the view of its subtype, whose write routine
-- removes every part: a delete of the root row alone would be refused by the
-- parts that reference it. The step names the types that are listed for the
-- target and no others. A type has to be listed before a record of it can be
-- attached, and every change of the list rebuilds the step, a rename included,
-- so a type created or renamed after the step was built is not missed.
CREATE OR REPLACE FUNCTION common.attached_step()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_names      TEXT[] := ARRAY[TG_TABLE_NAME::text] || ARRAY(SELECT s.table_name FROM common.dd_is_a_subtypes(TG_TABLE_NAME) s);
    v_keys       TEXT[];
    v_attachable TEXT;
BEGIN
    IF TG_OP = 'TRUNCATE' THEN
        SELECT ea.attachable INTO v_attachable
          FROM entity_attachables ea
         WHERE ea.target = ANY (v_names)
           AND common.dd_attachments_exist(ea.attachable, v_names)
         ORDER BY ea.attachable
         LIMIT 1;
        IF FOUND THEN
            RAISE EXCEPTION '${table} cannot be truncated while ${attachable} records are attached to its records'
                USING ERRCODE = '91017',
                      HINT = jsonb_build_object('table', TG_TABLE_NAME, 'attachable', v_attachable)::text;
        END IF;
        RETURN NULL;
    END IF;
    -- TG_ARGV[0] is the key column (dd_build_attached_triggers).
    EXECUTE format('SELECT array_agg(o.%I::text) FROM old_rows o', TG_ARGV[0]) INTO v_keys;
    IF v_keys IS NOT NULL THEN
        EXECUTE format('SELECT common.%I($1)', 'attached_' || TG_TABLE_NAME) USING v_keys;
    END IF;
    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION common.attached_step() IS
'Statement-level trigger function of a target table (attached_del, attached_trc): after a delete, runs the table''s delete step common.attached_<table> for the deleted keys; refuses a TRUNCATE while records are attached to the table or its is_a subtypes (91017).';

REVOKE EXECUTE ON FUNCTION common.attached_step() FROM PUBLIC;

CREATE OR REPLACE FUNCTION common.dd_build_attached_triggers(p_root TEXT)
RETURNS VOID AS $fn$
DECLARE
    v_fn      TEXT := 'attached_' || p_root;
    v_root    entities%ROWTYPE;
    v_ref     TEXT;
    v_del     TEXT := '';
    v_link    TEXT;
    v_rels    TEXT[];
    v_names   TEXT[];
    v_hit     BOOLEAN := FALSE;
    r         RECORD;
BEGIN
    EXECUTE format('DROP FUNCTION IF EXISTS common.%I(text[])', v_fn);

    SELECT * INTO v_root FROM entities WHERE table_name = p_root;
    IF NOT FOUND OR to_regclass(format('public.%I', p_root)) IS NULL THEN
        RETURN;
    END IF;
    v_names := ARRAY[p_root] || ARRAY(SELECT s.table_name FROM common.dd_is_a_subtypes(p_root) s);

    -- The reference of a key (dd_record_ref).
    SELECT format('(CASE common.type_prefix(o.k)%s ELSE %L END || o.k)',
                  string_agg(format(' WHEN %L THEN %L', s.type_prefix, s.table_name || ':'), '' ORDER BY s.depth, s.table_name),
                  p_root || ':')
      INTO v_ref
      FROM common.dd_is_a_subtypes(p_root) s
    HAVING count(*) > 0;
    v_ref := coalesce(v_ref, format('(%L || o.k)', p_root || ':'));

    FOR r IN
        SELECT a.*
          FROM entities a
         WHERE a.attachable AND a.managed
           AND v_root.managed AND v_root.id_type NOT IN ('is_a', 'has_a', 'computed')
           AND to_regclass(format('public.%I', a.table_name)) IS NOT NULL
           -- One whose module a module delete is taking takes its records along.
           AND EXISTS (SELECT 1 FROM modules m WHERE m.id = a.module_id)
           -- One round per family: the types share the root's tables.
           AND a.id_type <> 'is_a'
         ORDER BY a.table_name
    LOOP
        -- The listed types, the furthest from the root first and the root last,
        -- when it is listed itself. Not the types that are not listed: they
        -- have no records here, and their names would go stale unnoticed.
        v_rels := ARRAY(SELECT f.table_name
                          FROM (SELECT r.table_name, 0 AS depth
                                UNION ALL
                                SELECT s.table_name, s.depth FROM common.dd_is_a_subtypes(r.table_name) s) f
                         WHERE to_regclass(format('public.%I', f.table_name)) IS NOT NULL
                           AND EXISTS (SELECT 1 FROM entity_attachables ea
                                        WHERE ea.attachable = f.table_name AND ea.target = ANY (v_names))
                         ORDER BY f.depth DESC, f.table_name);
        CONTINUE WHEN cardinality(v_rels) = 0;
        SELECT l.table_name INTO v_link FROM entities l WHERE l.link_of = r.table_name;

        IF r.attach_on_target_delete = 'restrict' THEN
            v_hit := TRUE;
            v_del := v_del || format($S$
    SELECT x.attached_to INTO v_hit FROM public.%1$I x WHERE x.attached_to = ANY (v_refs) LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'Record ${reference} cannot be deleted while ${attachable} records are attached to it'
            USING ERRCODE = '91016',
                  HINT = jsonb_build_object('reference', v_hit, 'attachable', %2$L)::text;
    END IF;$S$, r.table_name, r.table_name);
        ELSE
            v_del := v_del || (SELECT string_agg(format(E'\n    DELETE FROM public.%I x WHERE x.attached_to = ANY (v_refs);', rel), '' ORDER BY n)
                                 FROM unnest(v_rels) WITH ORDINALITY AS u(rel, n));
        END IF;

        IF v_link IS NOT NULL THEN
            v_del := v_del || format(E'\n    DELETE FROM public.%I l WHERE l.attached_to = ANY (v_refs);', v_link);
        END IF;
    END LOOP;

    IF v_del = '' THEN
        EXECUTE format('DROP TRIGGER IF EXISTS attached_del ON public.%I', p_root);
        EXECUTE format('DROP TRIGGER IF EXISTS attached_trc ON public.%I', p_root);
        RETURN;
    END IF;

    EXECUTE format('CREATE FUNCTION common.%I(p_keys text[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS %s',
                   v_fn, common.dd_generated_body('dd_build_attached_triggers', format($B$
DECLARE
    v_refs TEXT[];%3$s
BEGIN
    SELECT array_agg(%1$s) INTO v_refs FROM unnest(p_keys) AS o(k);
    IF v_refs IS NULL THEN
        RETURN;
    END IF;%2$s
END;
$B$, v_ref, v_del,
         -- The variables the steps above use, and only those.
         CASE WHEN v_hit THEN E'\n    v_hit  TEXT;' ELSE '' END)));
    EXECUTE format('REVOKE EXECUTE ON FUNCTION common.%I(text[]) FROM PUBLIC', v_fn);
    EXECUTE format('COMMENT ON FUNCTION common.%I(text[]) IS %L', v_fn,
        format('The delete step of %s for the given keys: refuses or cascades the records attached to them and removes their link rows. Run by common.attached_step after a delete, and by dd_attach_target_purge when a module delete drops the table.', p_root));
    EXECUTE format('CREATE OR REPLACE TRIGGER attached_del AFTER DELETE ON public.%I REFERENCING OLD TABLE AS old_rows
                        FOR EACH STATEMENT EXECUTE FUNCTION common.attached_step(%L)', p_root, v_root.id_column);
    EXECUTE format('CREATE OR REPLACE TRIGGER attached_trc BEFORE TRUNCATE ON public.%I
                        FOR EACH STATEMENT EXECUTE FUNCTION common.attached_step()', p_root);
END;
$fn$ LANGUAGE plpgsql SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_build_attached_triggers(TEXT) IS
'Drops and, when attachable entities list the table or one of its is_a subtypes as a target, regenerates the delete step common.attached_<table>(text[]) and the triggers attached_del (AFTER DELETE, statement level) and attached_trc (BEFORE TRUNCATE) of common.attached_step on the table.';

REVOKE EXECUTE ON FUNCTION common.dd_build_attached_triggers(TEXT) FROM PUBLIC;

-- A target entity deleted by a module delete takes the attachments to its
-- records along, as deleting each record would (its delete step), and its
-- records count as gone for the links (dd_attach_target_exists): the rows
-- are dropped with the table, which fires no delete trigger, and the
-- attachments would keep a target that is gone. The module's row is gone
-- already when the cascade reaches its entities, as delete_dd_table relies
-- on. The delete step is built again first: an attachable entity of the same
-- module may be gone already, or be going with the module and take its records
-- along, and the cascade that would rebuild it runs only at the end of the
-- statement. A target entity deleted on its own is refused while records are
-- attached (91015). Runs before delete_table_trigger drops the table.
-- The function behind the entity's rollups over attached_to goes first
-- (rollup_build_guard, 0440_rollup.sql): the deleted attachments would move the
-- totals of records that are about to go as well, and a rule of theirs could
-- refuse the module delete.
CREATE OR REPLACE FUNCTION common.dd_attach_target_purge()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM modules m WHERE m.id = OLD.module_id)
       AND to_regprocedure(format('common.%I(text[])', 'attached_' || OLD.table_name)) IS NOT NULL THEN
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I(text[])', common.rollup_attached_name(OLD.table_name));
        PERFORM common.dd_build_attached_triggers(OLD.table_name);
        IF to_regprocedure(format('common.%I(text[])', 'attached_' || OLD.table_name)) IS NOT NULL THEN
            EXECUTE format('SELECT common.%I(ARRAY(SELECT t.%I::text FROM public.%I t))',
                           'attached_' || OLD.table_name, OLD.id_column, OLD.table_name);
        END IF;
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_target_purge() IS
'BEFORE DELETE trigger on entities: when a module delete deletes a target entity, runs its delete step over all its records, so what is attached to them goes as it would with each record.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_target_purge() FROM PUBLIC;

CREATE OR REPLACE TRIGGER b_attach_target_purge_trigger
    BEFORE DELETE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_attach_target_purge();

-- =====================================================
-- Keeping it all up to date
-- =====================================================
-- What depends on an attachable entity's targets and settings, rebuilt for
-- the attachable entities concerned by a change of the given entities: those
-- named, and those that list one of their families as a target. An is_a type
-- of an attachable entity stands for its root, which has the tables, and the
-- rows of every type of the family count. For each, its
-- policies and those of its link entity (build_select_rule_policy, which
-- reads dd_attach_policy_terms), their label functions (attached_to_label),
-- and the attach step on both tables; then the delete step of every target
-- table concerned.
CREATE OR REPLACE FUNCTION common.dd_attach_refresh(p_tables TEXT[])
RETURNS VOID AS $$
DECLARE
    v_family TEXT[];
    v_owners TEXT[];
    v_roots  TEXT[];
    v_link   TEXT;
    v_rel    TEXT;
    r        RECORD;
BEGIN
    SELECT array_agg(DISTINCT f.table_name)
      INTO v_family
      FROM unnest(p_tables) AS t(name)
     CROSS JOIN LATERAL (SELECT t.name AS table_name
                         UNION SELECT x.table_name FROM common.dd_family(t.name) x) f;

    -- The roots of the entities listed for one of them.
    SELECT array_agg(DISTINCT x.table_name)
      INTO v_owners
      FROM entity_attachables ea
     CROSS JOIN LATERAL common.dd_ancestors(ea.attachable) x
     WHERE ea.target = ANY (v_family)
       AND x.depth = 0;

    -- The attachable entities concerned, and a named entity that has left
    -- attachable: its attached_to went with the policies, the label function
    -- and d_attach_parent that read it, and d_attach_check stays behind.
    FOR r IN
        SELECT a.*
          FROM entities a
         WHERE a.managed
           AND a.id_type <> 'is_a'
           AND ((a.attachable
                 AND (a.table_name = ANY (v_family) OR a.table_name = ANY (v_owners)))
                OR (a.table_name = ANY (p_tables)
                    AND EXISTS (SELECT 1 FROM pg_trigger t
                                 WHERE t.tgrelid = to_regclass(format('public.%I', common.dd_relation(a.table_name, a.id_type)))
                                   AND t.tgname = 'd_attach_check')))
         ORDER BY a.table_name
    LOOP
        PERFORM common.build_select_rule_policy(r.table_name);
        PERFORM common.rebuild_entity_function_columns(r.table_name);
        v_rel := common.dd_relation(r.table_name, r.id_type);
        IF r.attachable THEN
            EXECUTE format('CREATE OR REPLACE TRIGGER d_attach_check BEFORE INSERT OR UPDATE ON public.%I
                                FOR EACH ROW EXECUTE FUNCTION common.attach_check()', v_rel);
            EXECUTE format('CREATE OR REPLACE TRIGGER d_attach_parent AFTER INSERT ON public.%I
                                FOR EACH ROW WHEN (NEW.attached_to <> '''') EXECUTE FUNCTION common.attach_check()', v_rel);
        ELSE
            EXECUTE format('DROP TRIGGER IF EXISTS d_attach_check ON public.%I', v_rel);
            EXECUTE format('DROP TRIGGER IF EXISTS d_attach_parent ON public.%I', v_rel);
        END IF;

        SELECT l.table_name INTO v_link FROM entities l WHERE l.link_of = r.table_name;
        IF v_link IS NOT NULL AND to_regclass(format('public.%I', v_link)) IS NOT NULL THEN
            PERFORM common.build_select_rule_policy(v_link);
            PERFORM common.rebuild_entity_function_columns(v_link);
            EXECUTE format('CREATE OR REPLACE TRIGGER d_attach_check BEFORE INSERT OR UPDATE OR DELETE ON public.%I
                                FOR EACH ROW EXECUTE FUNCTION common.attach_check()', v_link);
        END IF;

        v_family := v_family || ARRAY(
            SELECT ea.target
              FROM entity_attachables ea
             WHERE ea.attachable = ANY (ARRAY(SELECT r.table_name
                                              UNION ALL
                                              SELECT s.table_name FROM common.dd_is_a_subtypes(r.table_name) s)));
    END LOOP;

    SELECT array_agg(DISTINCT a.table_name)
      INTO v_roots
      FROM unnest(v_family) AS t(name)
     CROSS JOIN LATERAL common.dd_ancestors(t.name) a
     WHERE a.depth = 0;
    FOR r IN SELECT unnest(coalesce(v_roots, ARRAY[]::TEXT[])) AS table_name LOOP
        PERFORM common.dd_build_attached_triggers(r.table_name);
    END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_refresh(TEXT[]) IS
'Rebuilds, for the attachable entities concerned by the given entities (named, or listing one of their families as a target), their policies and those of their link entities, their label functions and their attach step (d_attach_check, d_attach_parent), and the delete step of every target table concerned. Called whenever targets, attach settings, assignee fields, permissions, names, members of a target family or managed flags change.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_refresh(TEXT[]) FROM PUBLIC;

-- An entity's attach settings, name, permissions, rule or family changed.
--   * An is_a type gets none of what follows, its root has it. Switched off, it
--     loses its rows of entity_attachables, which 91015 refuses while records
--     of it are attached.
--   * An entity that is switched off takes the is_a entities based on it
--     along, level by level, and its attach_permission and
--     attach_on_target_delete reach them the same way. Switching it on does
--     not: attachable is a type's own once it exists.
--   * Becoming attachable: the entity gets the field attached_to, inserted by
--     the data dictionary as create_dd_table inserts the label field, the
--     link entity <entity>_links, and the permissions <entity>:view_all and
--     <entity>:manage_all with the hierarchy row "manage_all includes
--     view_all" (check_entity_attach has given it the default rule). The
--     permissions are created only where they are missing: tasks:view_all
--     and tasks:manage_all are seeded (0090_rbac_seed.once.sql) and taken
--     over this way. A new permission is granted to the Administrator role
--     (auto_grant_permission_to_administrator). Leaving attachable removes
--     them again - attached_to by clearing its ctype first, as
--     dd_label_marker_follow does, since a core field cannot be deleted - and
--     its targets. The assignee markers stay, so attachable can be switched
--     off and on again without losing them; they count again once it is on.
--     91005 has made sure there are no records.
--   * A rename drops the delete step generated under the old name
--     (dd_attach_link_rename has carried the link entity along) and renames
--     the two permissions; their foreign keys carry the grants and the
--     hierarchy row along.
--   * The link entity keeps the permissions and the module of its attachable
--     entity, and the two permissions its module, so a module delete does not
--     take them from an entity that moved away.
-- Then dd_attach_refresh rebuilds what depends on it.
CREATE OR REPLACE FUNCTION common.dd_attach_entity_changed()
RETURNS TRIGGER AS $$
DECLARE
    v_link TEXT;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        UPDATE entities e
           SET attachable = e.attachable AND NEW.attachable,
               attach_permission = NEW.attach_permission,
               attach_on_target_delete = NEW.attach_on_target_delete
         WHERE e.id_refentity IN (OLD.table_name, NEW.table_name)
           AND e.id_type = 'is_a'
           AND ((e.attachable AND NOT NEW.attachable)
                OR (e.attach_permission, e.attach_on_target_delete)
                   IS DISTINCT FROM (NEW.attach_permission, NEW.attach_on_target_delete));

        -- The two settings of an is_a type are read from its root, so their
        -- arrival rebuilds nothing. It must not: a base that is just being
        -- switched on has no attached_to yet for the triggers to name.
        IF NEW.id_type = 'is_a'
           AND (OLD.attachable, OLD.table_name, OLD.view_permission, OLD.edit_permission, OLD.select_rule, OLD.managed, OLD.module_id)
               IS NOT DISTINCT FROM
               (NEW.attachable, NEW.table_name, NEW.view_permission, NEW.edit_permission, NEW.select_rule, NEW.managed, NEW.module_id) THEN
            RETURN NULL;
        END IF;
    END IF;

    -- Only a target has a delete step to drop, only an attachable entity
    -- permissions, and only an is_a subtype a family whose targets change.
    IF TG_OP = 'DELETE' THEN
        IF to_regprocedure(format('common.%I(text[])', 'attached_' || OLD.table_name)) IS NOT NULL THEN
            EXECUTE format('DROP FUNCTION common.%I(text[])', 'attached_' || OLD.table_name);
        END IF;
        IF OLD.attachable AND OLD.id_type <> 'is_a' THEN
            DELETE FROM permissions
             WHERE permission_name IN (OLD.table_name || ':view_all', OLD.table_name || ':manage_all');
        END IF;
        IF OLD.id_type = 'is_a' THEN
            PERFORM common.dd_attach_refresh(ARRAY[OLD.id_refentity]);
        END IF;
        RETURN NULL;
    END IF;

    -- Only an attachable entity, a target and the members of their families
    -- have anything here to keep up to date.
    IF TG_OP = 'UPDATE' AND NOT OLD.attachable AND NOT NEW.attachable
       AND NOT EXISTS (SELECT 1
                         FROM common.dd_family(NEW.table_name) f
                         JOIN entities e ON e.table_name = f.table_name
                        WHERE e.attachable
                           OR EXISTS (SELECT 1 FROM entity_attachables ea WHERE ea.target = f.table_name)) THEN
        RETURN NULL;
    END IF;

    IF TG_OP = 'UPDATE' AND OLD.table_name IS DISTINCT FROM NEW.table_name THEN
        EXECUTE format('DROP FUNCTION IF EXISTS common.%I(text[])', 'attached_' || OLD.table_name);
        IF OLD.attachable AND OLD.id_type <> 'is_a' THEN
            UPDATE permissions SET permission_name = NEW.table_name || ':view_all'
             WHERE permission_name = OLD.table_name || ':view_all';
            UPDATE permissions SET permission_name = NEW.table_name || ':manage_all'
             WHERE permission_name = OLD.table_name || ':manage_all';
        END IF;
    END IF;

    SELECT l.table_name INTO v_link FROM entities l WHERE l.link_of = NEW.table_name;

    IF NEW.id_type = 'is_a' THEN
        IF NOT NEW.attachable THEN
            DELETE FROM entity_attachables WHERE attachable = NEW.table_name;
        END IF;
    ELSIF NEW.attachable AND (TG_OP = 'INSERT' OR NOT OLD.attachable) THEN
        IF NOT EXISTS (SELECT 1 FROM fields f
                        WHERE f.table_name = NEW.table_name AND f.field_name = 'attached_to') THEN
            INSERT INTO fields (table_name, field_name, title, description, format, field_order, input_type, ctype)
            VALUES (NEW.table_name, 'attached_to', 'Attached to',
                    'The parent of the record, the record it belongs to and follows, as its record reference <table_name>:<key>; empty for a record without a parent. Set when the record is created and never changed.',
                    'reference-polymorph', 25, 'default', 'attached_to');
        END IF;

        IF v_link IS NULL THEN
            v_link := NEW.table_name || '_links';
            INSERT INTO entities (table_name, singular, singular_label, plural_label, description, module_id,
                                  view_permission, edit_permission, id_type, entity_type, link_of, icon_name, name_sort)
            VALUES (v_link, NEW.table_name || '_link', NEW.singular_label || ' Link', NEW.singular_label || ' Links',
                    format('The records %s are attached to, their parents among them', NEW.plural_label), NEW.module_id,
                    NEW.view_permission, NEW.edit_permission, 'auto_increment', 'polymorph_junction', NEW.table_name,
                    'link', '900');
            -- A link row needs no label of its own, its record and its target
            -- say what it is: the label stays empty, so it is neither
            -- required nor searched.
            UPDATE fields SET input_type = 'default', searchable = FALSE WHERE table_name = v_link AND field_name = 'label';
            INSERT INTO fields (table_name, field_name, title, description, format, field_order, input_type,
                                reference_table, reference_delete_mode, relationship_label, ctype)
            VALUES (v_link, NEW.table_name || '_id', NEW.singular_label,
                    format('The %s record that is attached', NEW.singular_label), 'parent', 30, 'required',
                    NEW.table_name, 'cascade', 'is attached through', ''),
                   (v_link, 'attached_to', 'Attached to',
                    'A record the attachable record is attached to, its parent or a further record it is shown on, as its record reference <table_name>:<key>. Set when the link is created and never changed.',
                    'reference-polymorph', 40, 'required', '', '', 'has', 'attached_to'),
                   (v_link, 'is_parent', 'Is Parent',
                    'Whether the link names the record''s parent, its attached_to. The database writes that link when the record is created with a parent, and it goes only with the record or the parent.',
                    'boolean', 50, 'readonly', '', '', '', '');
            -- One link per record and target, and the one index of
            -- attached_to (add_dd_field builds none for a link table): led by
            -- it under text_pattern_ops, it also serves the lookups by the
            -- prefix of a table's references. attached_to comes first because
            -- the data dictionary builds idx_<link>_<entity>_id for the parent
            -- field whenever its foreign key is rebuilt, and an index led by
            -- that column would only repeat it. Named as a unique_value index
            -- of its first column, so a rename of the table carries the name
            -- along (0170_dd_rename.sql).
            PERFORM common.dd_index_name_free(v_link, v_link, 'attached_to', v_link || '_attached_to_unique');
            EXECUTE format('CREATE UNIQUE INDEX %I ON public.%I (attached_to text_pattern_ops, %I)',
                           v_link || '_attached_to_unique', v_link, NEW.table_name || '_id');
            -- At most one parent link per record. Named after is_parent, so a
            -- rename of the table carries the name along as well, and neither
            -- field's unique_value can take the index: <entity>_id's has a
            -- name of its own, and is_parent's finds this name on an index led
            -- by another column (90274).
            PERFORM common.dd_index_name_free(v_link, v_link, NEW.table_name || '_id', v_link || '_is_parent_unique');
            EXECUTE format('CREATE UNIQUE INDEX %I ON public.%I (%I) WHERE is_parent',
                           v_link || '_is_parent_unique', v_link, NEW.table_name || '_id');
            -- The types that exist already were last built before there was a
            -- link table for their <type>_links to read.
            PERFORM common.rebuild_entity_function_columns(s.table_name) FROM common.dd_is_a_subtypes(NEW.table_name) s;
        END IF;

        INSERT INTO permissions (permission_name, description, module_id)
        VALUES (NEW.table_name || ':view_all', format('See every record of %s', NEW.plural_label), NEW.module_id),
               (NEW.table_name || ':manage_all',
                format('Change and delete every record of %s (includes %s)', NEW.plural_label, NEW.table_name || ':view_all'),
                NEW.module_id)
        ON CONFLICT (permission_name) DO NOTHING;
        INSERT INTO permission_hierarchy (including_permission_name, included_permission_name, origin)
        VALUES (NEW.table_name || ':manage_all', NEW.table_name || ':view_all', 'system')
        ON CONFLICT (including_permission_name, included_permission_name) DO NOTHING;
    ELSIF TG_OP = 'UPDATE' AND OLD.attachable AND NOT NEW.attachable THEN
        UPDATE fields SET ctype = '' WHERE table_name = NEW.table_name AND ctype = 'attached_to';
        DELETE FROM fields WHERE table_name = NEW.table_name AND field_name = 'attached_to';
        IF v_link IS NOT NULL THEN
            DELETE FROM entities WHERE table_name = v_link;
            v_link := NULL;
        END IF;
        DELETE FROM entity_attachables WHERE attachable = NEW.table_name;
        DELETE FROM permissions
         WHERE permission_name IN (NEW.table_name || ':view_all', NEW.table_name || ':manage_all');
    END IF;

    -- The link entity follows its attachable entity's permissions and module,
    -- and the two permissions its module.
    UPDATE entities
       SET view_permission = NEW.view_permission, edit_permission = NEW.edit_permission, module_id = NEW.module_id
     WHERE table_name = v_link
       AND (view_permission, edit_permission, module_id)
           IS DISTINCT FROM (NEW.view_permission, NEW.edit_permission, NEW.module_id);
    IF NEW.attachable AND NEW.id_type <> 'is_a' THEN
        UPDATE permissions SET module_id = NEW.module_id
         WHERE permission_name IN (NEW.table_name || ':view_all', NEW.table_name || ':manage_all')
           AND module_id IS DISTINCT FROM NEW.module_id;
    END IF;

    PERFORM common.dd_attach_refresh(ARRAY[NEW.table_name]);
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_entity_changed() IS
'AFTER INSERT, UPDATE and DELETE trigger on entities: gives an entity that becomes attachable the attached_to field, the link entity and the permissions <entity>:view_all and <entity>:manage_all with their hierarchy row, and removes them and its targets when it leaves attachable, keeping its assignee markers; renames the permissions with the entity and drops them with it; gives the link entity the attachable entity''s permissions and module and the two permissions its module; drops the delete step of a deleted or renamed target; switches the is_a entities based on an entity off with it, carries its other two settings to them, and removes the targets of an is_a entity that is switched off; and rebuilds what depends on targets and settings (dd_attach_refresh).';

REVOKE EXECUTE ON FUNCTION common.dd_attach_entity_changed() FROM PUBLIC;

-- A rename of an attachable entity renames its link entity <entity>_links
-- and the link field <entity>_id with it. Before the entity's own rename
-- (rename_table_trigger sorts after this one), because the rename of the link
-- entity is a rename of its own: it sets the marker dd.table_rename that the
-- triggers of its fields rows check, and the fields rows of the entity
-- renamed here are moved by a cascade whose triggers fire only after every
-- AFTER trigger of this statement, so they must find this entity's marker
-- there. Run here, the rename of the link entity is complete before the
-- entity's begins. a_reserve_table_namespace_trigger has checked the new name
-- before; a name longer than an attachable entity's (dd_attach_name_max) is
-- left to check_entity_attach (91004), which runs after this trigger.
CREATE OR REPLACE FUNCTION common.dd_attach_link_rename()
RETURNS TRIGGER AS $$
BEGIN
    UPDATE entities SET table_name = NEW.table_name || '_links' WHERE link_of = OLD.table_name;
    UPDATE fields SET field_name = NEW.table_name || '_id'
     WHERE table_name = NEW.table_name || '_links' AND field_name = OLD.table_name || '_id';
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_link_rename() IS
'BEFORE UPDATE trigger on entities: when an attachable entity is renamed, renames its link entity to <new name>_links and the link field to <new name>_id first.';

REVOKE EXECUTE ON FUNCTION common.dd_attach_link_rename() FROM PUBLIC;

CREATE OR REPLACE TRIGGER b_attach_link_rename_trigger
    BEFORE UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.table_name IS DISTINCT FROM NEW.table_name AND OLD.attachable AND OLD.id_type <> 'is_a'
          AND octet_length(NEW.table_name) <= common.dd_attach_name_max())
    EXECUTE FUNCTION common.dd_attach_link_rename();

CREATE OR REPLACE TRIGGER zz_attach_entity_insert_trigger
    AFTER INSERT ON entities
    FOR EACH ROW
    WHEN (NEW.attachable OR NEW.id_type = 'is_a')
    EXECUTE FUNCTION common.dd_attach_entity_changed();

CREATE OR REPLACE TRIGGER zz_attach_entity_update_trigger
    AFTER UPDATE ON entities
    FOR EACH ROW
    WHEN (OLD.attachable IS DISTINCT FROM NEW.attachable
       OR OLD.attach_permission IS DISTINCT FROM NEW.attach_permission
       OR OLD.attach_on_target_delete IS DISTINCT FROM NEW.attach_on_target_delete
       OR OLD.table_name IS DISTINCT FROM NEW.table_name
       OR OLD.view_permission IS DISTINCT FROM NEW.view_permission
       OR OLD.edit_permission IS DISTINCT FROM NEW.edit_permission
       OR OLD.select_rule IS DISTINCT FROM NEW.select_rule
       OR OLD.managed IS DISTINCT FROM NEW.managed
       OR OLD.module_id IS DISTINCT FROM NEW.module_id)
    EXECUTE FUNCTION common.dd_attach_entity_changed();

CREATE OR REPLACE TRIGGER zz_attach_entity_delete_trigger
    AFTER DELETE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_attach_entity_changed();

-- =====================================================
-- The assignee fields: ctype assignee
-- =====================================================
-- An assignee field names who a record is assigned to, a user or a role, and
-- counts for "mine": in the default rule (dd_attach_default_rule) and in the
-- change side of the policies (dd_attach_change_sql). A request may set and
-- clear the marker (lock_field_ctype, 0160_dd_functions.sql), so a model built
-- through the API can mark its fields; it is not core, so the field stays the
-- administrator's to rename, change and delete. It marks a reference to users
-- or roles, refused anywhere else (91029), on any entity but an is_a or has_a
-- subtype: their fields live in an _ext table, where the root's policies
-- cannot read them, so the marker goes on the root's fields. The entity need
-- not be attachable: the marker does nothing until it is, and it stays when
-- attachable is switched off. A field has one ctype, so a rollup or computed
-- field, which the database sets, is no assignee field.
CREATE OR REPLACE FUNCTION common.check_field_assignee()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT (NEW.format = 'reference'
            AND common.dd_reference_target(NEW.reference_table) IN ('users', 'roles')
            AND EXISTS (SELECT 1 FROM entities e
                         WHERE e.table_name = NEW.table_name AND e.id_type NOT IN ('is_a', 'has_a'))) THEN
        RAISE EXCEPTION 'Field ${field_name} of ${table} cannot be an assignee field: an assignee field is a reference to users or roles, on an entity that is not an is_a or has_a subtype'
            USING ERRCODE = '91029',
                  HINT = jsonb_build_object('table', NEW.table_name, 'field_name', NEW.field_name,
                                            'hint', 'Mark the field on the root of the family.')::text;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.check_field_assignee() IS
'BEFORE INSERT OR UPDATE trigger on fields: refuses the ctype assignee on a field that is not a reference to users or roles, or on an is_a or has_a subtype (91029).';

REVOKE EXECUTE ON FUNCTION common.check_field_assignee() FROM PUBLIC;

-- After fields_ctype_lock, which decides whether the caller may set the
-- marker at all. Not on the cascade of a rename, which moves table_name and
-- reference_table and leaves the marker where it stands.
CREATE OR REPLACE TRIGGER zz_attach_assignee_check
    BEFORE INSERT OR UPDATE OF ctype, format ON fields
    FOR EACH ROW
    WHEN (NEW.ctype = 'assignee')
    EXECUTE FUNCTION common.check_field_assignee();

-- A marker set, cleared, or deleted with its field changes "mine" of an
-- attachable entity: the policies are rebuilt, and a select_rule that is a
-- default rule becomes the
-- default of the markers now. A rule is a default one when it is the default
-- of the assignee terms it holds after its first three: one statement may
-- change several markers, so the markers before this row's change are not
-- known here.
CREATE OR REPLACE FUNCTION common.dd_attach_assignee_changed()
RETURNS TRIGGER AS $$
DECLARE
    v_table TEXT := CASE WHEN TG_OP = 'DELETE' THEN OLD.table_name ELSE NEW.table_name END;
    v_rule  JSONB;
    v_held  JSONB;
BEGIN
    IF (coalesce(OLD.ctype, '') <> 'assignee' AND coalesce(NEW.ctype, '') <> 'assignee')
       OR (TG_OP = 'UPDATE' AND OLD.ctype IS NOT DISTINCT FROM NEW.ctype)
       OR NOT EXISTS (SELECT 1 FROM entities e WHERE e.table_name = v_table AND e.attachable) THEN
        RETURN NULL;
    END IF;
    SELECT e.select_rule INTO v_rule FROM entities e WHERE e.table_name = v_table;
    IF jsonb_typeof(v_rule -> 'or') = 'array' THEN
        SELECT coalesce(jsonb_object_agg(coalesce(t.term -> 'in' -> 0 ->> 'var', t.term -> '==' -> 0 ->> 'var'),
                                         CASE WHEN t.term ? 'in' THEN 'roles' ELSE 'users' END), '{}'::jsonb)
          INTO v_held
          FROM jsonb_array_elements(v_rule -> 'or') WITH ORDINALITY AS t(term, n)
         WHERE t.n > 3 AND jsonb_typeof(t.term) = 'object';
        IF v_rule = common.dd_attach_default_rule(v_table, v_held) THEN
            UPDATE entities SET select_rule = common.dd_attach_default_rule(v_table, common.dd_attach_assignees(v_table))
             WHERE table_name = v_table;
        END IF;
    END IF;
    PERFORM common.dd_attach_refresh(ARRAY[v_table]);
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

COMMENT ON FUNCTION common.dd_attach_assignee_changed() IS
'AFTER INSERT, UPDATE OF ctype and DELETE trigger on fields: when an assignee marker of an attachable entity comes or goes, moves a default select_rule along and rebuilds the policies (dd_attach_refresh).';

REVOKE EXECUTE ON FUNCTION common.dd_attach_assignee_changed() FROM PUBLIC;

-- After add_field_trigger, which creates the column the policies read.
CREATE OR REPLACE TRIGGER zz_attach_assignee_changed
    AFTER INSERT OR UPDATE OF ctype OR DELETE ON fields
    FOR EACH ROW
    EXECUTE FUNCTION common.dd_attach_assignee_changed();

-- On an upgrade the data dictionary's definer code already runs as
-- semantius_owner, while a function new in this file stays owned by the
-- installer until 9900_owner_hardening.sql runs last.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'semantius_owner') THEN
        GRANT EXECUTE ON FUNCTION
            common.dd_attachments_exist(TEXT, TEXT[]),
            common.attach_record_rules(TEXT, TEXT),
            common.attach_target(TEXT, TEXT, BOOLEAN),
            common.attached_step(),
            common.dd_attach_may_edit(TEXT[]),
            common.dd_attach_cycle_check(TEXT, TEXT),
            common.dd_attach_name_max(),
            common.dd_attach_assignees(TEXT),
            common.dd_attach_default_rule(TEXT, JSONB),
            common.dd_build_attached_triggers(TEXT),
            common.dd_attach_refresh(TEXT[])
        TO semantius_owner;
    END IF;
END $$;
