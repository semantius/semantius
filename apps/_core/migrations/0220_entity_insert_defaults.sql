-- =====================================================
-- MIGRATION: entity defaults
-- =====================================================
-- What an entity gets for a field the caller leaves blank: singular from
-- table_name, singular_label from singular, and label_column_label (the label
-- field's title) from label_column. A field left without a title gets one from
-- its field_name, and one left without searchable is searchable when it is a
-- text or multiline field. A value the caller supplies is kept.
-- plural is set by auto_set_plural (0140_dd_schema.sql).

-- =====================================================
-- FUNCTION: snake_to_label
-- =====================================================
-- Convert a snake_case identifier into a human-readable Title Case label.
--   'tenant_name'     -> 'Tenant Name'
--   'city'            -> 'City'
--   'address_line_1'  -> 'Address Line 1'
-- Collapses runs of underscores and trims leading/trailing ones.
CREATE OR REPLACE FUNCTION public.snake_to_label(p_input TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SET search_path = public, pg_temp
AS $$
    SELECT initcap(trim(regexp_replace(coalesce(p_input, ''), '_+', ' ', 'g')));
$$;

COMMENT ON FUNCTION public.snake_to_label(TEXT) IS
'Converts a snake_case identifier to a Title Case label (e.g. tenant_name -> Tenant Name).';

REVOKE EXECUTE ON FUNCTION public.snake_to_label(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.snake_to_label(TEXT) TO semantius_user;

-- =====================================================
-- FUNCTION: dd_label_field_title
-- =====================================================
-- The label field's default title: label_column in words, without a leading
-- entity name. On companies, company_name is "Name", for the same reason a
-- phone field there is "Phone" and not "Company Phone". A column ending in
-- _number, _no, _id or _code keeps the entity name, because "Number" or "Id"
-- alone says nothing. The plural forms are tried too: singular is derived
-- naively (addresses gives addresse) or supplied as free text.
CREATE OR REPLACE FUNCTION public.dd_label_field_title(
    p_label_column TEXT,
    p_singular     TEXT,
    p_table_name   TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, pg_temp
AS $$
DECLARE
    v_prefix TEXT;
BEGIN
    IF p_label_column !~ '_(number|no|id|code)$' THEN
        SELECT p INTO v_prefix
          FROM unnest(ARRAY[p_table_name,
                            lower(p_singular),
                            regexp_replace(p_table_name, 'ies$', 'y'),
                            regexp_replace(p_table_name, 'es$', ''),
                            regexp_replace(p_table_name, 's$', '')]) AS p
         WHERE p <> '' AND starts_with(p_label_column, p || '_')
         ORDER BY length(p) DESC
         LIMIT 1;
    END IF;

    RETURN public.snake_to_label(
        CASE WHEN v_prefix IS NULL THEN p_label_column
             ELSE substr(p_label_column, length(v_prefix) + 2)
        END);
END;
$$;

COMMENT ON FUNCTION public.dd_label_field_title(TEXT, TEXT, TEXT) IS
'Default title of an entity''s label field: label_column in words without a leading entity singular or plural (company_name on companies -> Name), except for a column ending in _number, _no, _id or _code (offer_number -> Offer Number).';

REVOKE EXECUTE ON FUNCTION public.dd_label_field_title(TEXT, TEXT, TEXT) FROM PUBLIC;
-- set_entity_defaults runs as the caller.
GRANT EXECUTE ON FUNCTION public.dd_label_field_title(TEXT, TEXT, TEXT) TO semantius_user;

-- =====================================================
-- TRIGGER FUNCTION: set_entity_defaults
-- =====================================================
-- BEFORE INSERT, so create_dd_table (AFTER INSERT) creates the label field
-- with its final title and no second entities UPDATE is needed.

CREATE OR REPLACE FUNCTION public.set_entity_defaults()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    v_title TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        -- Naive de-pluralize: regular plurals and '...ies'; '...ss' and
        -- irregulars stay as they are.
        IF NEW.singular IS NULL OR NEW.singular = '' THEN
            NEW.singular := CASE
                WHEN NEW.table_name ~ 'ies$'   THEN regexp_replace(NEW.table_name, 'ies$', 'y')
                WHEN NEW.table_name ~ '[^s]s$' THEN left(NEW.table_name, length(NEW.table_name) - 1)
                ELSE NEW.table_name
            END;
        END IF;

        IF NEW.singular_label IS NULL OR NEW.singular_label = '' THEN
            NEW.singular_label := public.snake_to_label(NEW.singular);
        END IF;
    END IF;

    -- An is_a or has_a entity has no label field of its own: check_entity_family
    -- gives it its root's title.
    IF NEW.id_type IN ('is_a', 'has_a') THEN
        RETURN NEW;
    END IF;

    -- A label_column pointed at another field takes that field's title, unless
    -- the same update gives one. A label field rename finds no row under the
    -- new name yet, so the title stays.
    IF TG_OP = 'UPDATE'
       AND NEW.label_column IS DISTINCT FROM OLD.label_column
       AND NEW.label_column_label IS NOT DISTINCT FROM OLD.label_column_label THEN
        SELECT f.title INTO v_title
          FROM fields f
         WHERE f.table_name = OLD.table_name
           AND f.field_name = NEW.label_column;
        IF FOUND THEN
            NEW.label_column_label := v_title;
        END IF;
    END IF;

    IF NEW.label_column_label IS NULL OR NEW.label_column_label = '' THEN
        NEW.label_column_label := public.dd_label_field_title(
            NEW.label_column, NEW.singular, NEW.table_name);
    END IF;

    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION public.set_entity_defaults() IS
'Trigger function that fills singular (de-pluralized table_name) and singular_label (snake_to_label of singular) on insert when left blank, and label_column_label (dd_label_field_title) on insert or update when left blank. A changed label_column takes the title of the field it now names.';

REVOKE EXECUTE ON FUNCTION public.set_entity_defaults() FROM PUBLIC;

DROP TRIGGER IF EXISTS set_entity_defaults_trigger ON entities;
CREATE OR REPLACE TRIGGER set_entity_defaults_trigger
    BEFORE INSERT OR UPDATE ON entities
    FOR EACH ROW
    EXECUTE FUNCTION public.set_entity_defaults();

COMMENT ON TRIGGER set_entity_defaults_trigger ON entities IS
'Fills singular, singular_label and label_column_label when the caller leaves them blank.';

-- =====================================================
-- TRIGGER FUNCTION: set_field_defaults
-- =====================================================
-- A field written with an empty title gets one from its field_name, on insert
-- and on update, so no field is ever shown without a name. The entity's label
-- field takes dd_label_field_title, the same title an emptied
-- label_column_label gets in set_entity_defaults: clearing the title on either
-- side gives one result, and dd_label_title_from_field (0160_dd_functions.sql)
-- copies it to the entity. A rename keeps a title that is not empty, because
-- the caller may have chosen it.
--
-- BEFORE, so the AFTER triggers on fields (the column comment the data
-- dictionary writes, the label title copy) see the final title. No BEFORE
-- trigger on fields reads title, so the name order among them does not matter.
--
-- The entity is read as the caller. A caller who may write the field but not
-- see its entity gets the plain snake_to_label title, which is still a title.
CREATE OR REPLACE FUNCTION public.set_field_defaults()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    v_title TEXT;
BEGIN
    SELECT public.dd_label_field_title(NEW.field_name, e.singular, e.table_name)
      INTO v_title
      FROM entities e
     WHERE e.table_name = NEW.table_name
       AND e.label_column = NEW.field_name;

    NEW.title := coalesce(v_title, public.snake_to_label(NEW.field_name));
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION public.set_field_defaults() IS
'Trigger function that fills an empty fields.title on insert or update: dd_label_field_title for the entity''s label field, snake_to_label(field_name) for any other.';

REVOKE EXECUTE ON FUNCTION public.set_field_defaults() FROM PUBLIC;

CREATE OR REPLACE TRIGGER set_field_defaults_trigger
    BEFORE INSERT OR UPDATE ON fields
    FOR EACH ROW
    WHEN (NEW.title IS NULL OR NEW.title = '')
    EXECUTE FUNCTION public.set_field_defaults();

COMMENT ON TRIGGER set_field_defaults_trigger ON fields IS
'Fills the title of a field when the caller leaves it empty.';

-- =====================================================
-- TRIGGER FUNCTION: set_field_searchable_default
-- =====================================================
-- A text or multiline field written without a searchable value is searchable;
-- any other field is not. A value the caller supplies is kept.
--
-- fields.searchable is NOT NULL without a column default, an exception to
-- the rule that every NOT NULL column has one: a default would be written in
-- place of a value the caller left out before any trigger runs (PostgREST
-- leaves an omitted key out of its INSERT, ensure_entities writes DEFAULT for
-- it), and a BEFORE trigger could not tell it from an explicit FALSE. The
-- NOT NULL check runs after the BEFORE triggers, so this one fills the gap.
--
-- Text and multiline hold the words people search for. markdown, html and
-- code stay opt-in: the simple text search configuration would index their
-- markup and tokens as words. The entity's label field is a text field the
-- data dictionary inserts as searchable itself.
--
-- A rollup is never searchable: zz_validate_rollup_field refuses one (90261),
-- the one BEFORE trigger on fields that reads searchable, and it sorts after
-- this one by name, so it sees the value filled here.
--
-- A searchable field added to a table that has rows rebuilds its
-- search_vector, a full table rewrite under ACCESS EXCLUSIVE
-- (update_search_vector_column). A text field added to a large table that
-- does not need search states searchable false.
CREATE OR REPLACE FUNCTION public.set_field_searchable_default()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    v_is_rollup BOOLEAN := jsonb_typeof(NEW.rollup) = 'object' AND NEW.rollup <> '{}'::jsonb;
BEGIN
    NEW.searchable := NEW.format IN ('text', 'multiline') AND NOT coalesce(v_is_rollup, FALSE);
    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION public.set_field_searchable_default() IS
'Trigger function that fills fields.searchable on insert when the caller leaves it out: TRUE for a text or multiline field that is not a rollup, FALSE for any other.';

REVOKE EXECUTE ON FUNCTION public.set_field_searchable_default() FROM PUBLIC;

CREATE OR REPLACE TRIGGER set_field_searchable_default_trigger
    BEFORE INSERT ON fields
    FOR EACH ROW
    WHEN (NEW.searchable IS NULL)
    EXECUTE FUNCTION public.set_field_searchable_default();

COMMENT ON TRIGGER set_field_searchable_default_trigger ON fields IS
'Fills searchable when the caller leaves it out: TRUE for a text or multiline field, FALSE otherwise.';
