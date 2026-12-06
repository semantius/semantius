-- =====================================================
-- DYNAMIC TABLE MANAGEMENT SCHEMA
-- =====================================================
-- This schema allows runtime definition of tables and their fields
-- Integrates with RBAC system for permission-based access control
-- =====================================================

-- =====================================================
-- ENTITIES TABLE
-- =====================================================
-- Stores metadata about dynamically created tables
-- Runs once: the entities and fields tables and their indexes. Their trigger
-- functions and grants are in 0140_dd_schema.sql, their own data dictionary rows
-- in 0150_dd_bootstrap.once.sql.

CREATE TABLE IF NOT EXISTS entities (
    table_name TEXT PRIMARY KEY,
    singular TEXT NOT NULL DEFAULT '',
    plural TEXT DEFAULT '',  -- Nullable because trigger auto-sets it before constraint check
    singular_label TEXT NOT NULL DEFAULT '',
    plural_label TEXT NOT NULL DEFAULT '',
    module_id BIGINT NOT NULL REFERENCES modules(id) ON DELETE CASCADE,
    icon_name TEXT NOT NULL DEFAULT '',
    description TEXT DEFAULT '',
    -- RESTRICT, not the deferred NO ACTION modules.view_permission needs: an
    -- entity is always created after the permissions it names, so an immediate
    -- check fails early instead of at commit.
    view_permission TEXT NOT NULL DEFAULT 'public:read'
        REFERENCES permissions(permission_name) ON DELETE RESTRICT ON UPDATE CASCADE,
    edit_permission TEXT NOT NULL DEFAULT 'admin'
        REFERENCES permissions(permission_name) ON DELETE RESTRICT ON UPDATE CASCADE,
    id_column TEXT NOT NULL DEFAULT 'id',
    -- The key type of the entity's table, chosen when the entity is created
    -- and never changed afterwards (rule 90233 in 0150_dd_bootstrap.once.sql):
    -- changing it would rewrite every key and every foreign key pointing at
    -- one. auto_increment is a 64-bit identity; computed labels only the system
    -- tables whose key is a generated column, and no managed entity may take it.
    -- typeid and typenumber keys carry the entity's type_prefix. is_a (a
    -- subtype) and has_a (an optional extension) share the key of the entity
    -- named in id_refentity.
    id_type TEXT NOT NULL DEFAULT 'auto_increment',
    -- The prefix of a typeid, typenumber or is_a entity's keys, '' for every
    -- other key type. A typeid or typenumber entity may change it: new ids take
    -- the new prefix, existing ids keep theirs, because a key is never
    -- rewritten. An is_a entity may not (rule 90245): the prefix of an id is
    -- what says which subtype a record is, so it has to mean the same thing for
    -- good.
    type_prefix TEXT NOT NULL DEFAULT '',
    -- The minimum digit count of a typenumber key's number, padded with
    -- zeros; 0 pads nothing. An is_a subtype numbers with its root's. A change
    -- applies to the numbers given from then on; the keys already given keep
    -- their spelling.
    type_digits INTEGER NOT NULL DEFAULT 0,
    -- The entity an is_a or has_a entity is based on, NULL for every other key
    -- type. Its records share the base's key, so the base is chosen when the
    -- entity is created and never changes (90241, 0160_dd_functions.sql).
    -- RESTRICT keeps a base from being deleted under its dependents, ON UPDATE
    -- CASCADE carries a rename of the base.
    id_refentity TEXT REFERENCES entities(table_name) ON DELETE RESTRICT ON UPDATE CASCADE,
    label_column TEXT NOT NULL DEFAULT 'label',
    -- The label field's title, here so a caller can give it in the same insert
    -- that creates the entity. fields.title stays the source; triggers in
    -- 0160_dd_functions.sql keep this a copy of it.
    label_column_label TEXT NOT NULL DEFAULT '',
    label_parent TEXT NOT NULL DEFAULT '',  -- Composed-label identity spine: names a reference/parent FK on this entity (empty = intrinsic; composed _label = local label)
    order_column TEXT NOT NULL DEFAULT '',
    managed BOOLEAN NOT NULL DEFAULT TRUE,
    searchable BOOLEAN NOT NULL DEFAULT FALSE,
    is_child BOOLEAN NOT NULL DEFAULT FALSE,
    edit_mode TEXT NOT NULL DEFAULT 'auto',
    cube_mode TEXT NOT NULL DEFAULT 'auto',
    audit_log BOOLEAN NOT NULL DEFAULT FALSE,
    entity_type TEXT NOT NULL DEFAULT 'unclassified',    -- kind of data held; editable; the platform acts only on 'junction' and 'polymorph_junction' (dd_is_junction in 0180_managed_enable.sql)
    name_sort TEXT NOT NULL DEFAULT '',
    -- Catalog codes: which catalog blueprint this entity was built from. The modeler writes them so a
    -- later run can find the entity again after a rename or merge. They default empty, which is what
    -- an entity created outside the catalog has.
    catalog_entity_code TEXT NOT NULL DEFAULT '',        -- canonical domain-map code; rename/dialect/silo join key
    catalog_owner_module TEXT NOT NULL DEFAULT '',       -- soft slug pointer to the catalog owner module (not an FK)
    -- Attachable entities (0450_attachables.sql): the records of an
    -- attachable entity are attached to records of the target entities listed
    -- in entity_attachables. Each record has an optional parent in the field
    -- attached_to, and every record it is attached to, its parent among them,
    -- in the link entity <entity>_links. attach_permission is what attaching
    -- needs on the target (view or edit), attach_on_target_delete what a delete
    -- of the parent does to the record (cascade or restrict); neither has a
    -- neutral default, so both are required on an attachable entity.
    -- link_of marks a link entity with its attachable entity; it is NULL, not
    -- '', on every other entity, as id_refentity is, because it is a foreign
    -- key. A table name ending in _links is kept for link entities.
    attachable BOOLEAN NOT NULL DEFAULT FALSE,
    attach_permission TEXT NOT NULL DEFAULT ''
        CONSTRAINT valid_attach_permission CHECK (attach_permission IN ('', 'view', 'edit')),
    attach_on_target_delete TEXT NOT NULL DEFAULT ''
        CONSTRAINT valid_attach_on_target_delete CHECK (attach_on_target_delete IN ('', 'cascade', 'restrict')),
    link_of TEXT REFERENCES entities(table_name) ON DELETE CASCADE ON UPDATE CASCADE,
    catalog_entity_aliases JSONB NOT NULL DEFAULT '[]'::jsonb, -- append-only [{alias_code, source_domain, ...}] merge ledger
    computed_fields JSONB NOT NULL DEFAULT '[]'::jsonb,
    validation_rules JSONB NOT NULL DEFAULT '[]'::jsonb,
    select_rule JSONB NOT NULL DEFAULT '{}'::jsonb,
    -- The audit columns, last and in their field order, with the foreign keys
    -- add_dd_field (0160_dd_functions.sql) gives an audit field, under the
    -- names it gives them.
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by BIGINT
        CONSTRAINT entities_updated_by_fkey REFERENCES users(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by BIGINT
        CONSTRAINT entities_created_by_fkey REFERENCES users(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,

    -- Validate table_name follows PostgreSQL naming conventions. Names ending
    -- in _ext are reserved: <entity>_ext is the table that stores the own
    -- fields of an is_a or has_a entity, and code that sees one derives the
    -- entity from it by cutting the suffix.
    CONSTRAINT valid_table_name CHECK (table_name ~ '^[a-z_][a-z0-9_]*$' AND table_name !~ '_ext$'),

    -- Validate column names follow PostgreSQL naming conventions
    CONSTRAINT valid_id_column CHECK (id_column ~ '^[a-z_][a-z0-9_]*$'),
    CONSTRAINT valid_label_column CHECK (label_column ~ '^[a-z_][a-z0-9_]*$'),
    -- label_parent is empty (intrinsic) or a column-name identifier (validated against the
    -- fields catalog by the validate_label_parent trigger in 0180_managed_enable.sql).
    CONSTRAINT valid_label_parent CHECK (label_parent = '' OR label_parent ~ '^[a-z_][a-z0-9_]*$'),

    -- Ensure plural matches table_name (plural is auto-assigned and not changeable)
    CONSTRAINT plural_matches_table_name CHECK (plural = table_name),

    -- computed_fields and validation_rules must be JSON arrays
    CONSTRAINT computed_fields_is_array CHECK (jsonb_typeof(computed_fields) = 'array'),
    CONSTRAINT validation_rules_is_array CHECK (jsonb_typeof(validation_rules) = 'array'),
    -- select_rule must be a JSON object
    CONSTRAINT select_rule_is_object CHECK (jsonb_typeof(select_rule) = 'object'),
    -- entity_type is a closed set; 'unclassified' is its empty value, so '' is rejected.
    -- This inline CHECK is the only one on the column: the field-metadata seed in
    -- 0150_dd_bootstrap.once.sql runs before the
    -- add_dd_field trigger exists, so the data dictionary builds no enum CHECK of its own for it.
    -- catalog_entity_aliases must be a JSON array.
    CONSTRAINT valid_entity_type CHECK (entity_type IN
        ('operational_workflow', 'operational_record', 'catalog', 'junction', 'polymorph_junction', 'computed', 'unclassified')),
    CONSTRAINT catalog_entity_aliases_is_array CHECK (jsonb_typeof(catalog_entity_aliases) = 'array'),
    -- At most 63 bytes: a longer name is not the name the column would carry.
    CONSTRAINT valid_order_column CHECK (order_column = '' OR (order_column ~ '^[a-z_][a-z0-9_]*$'
                                                               AND octet_length(order_column) <= 63)),
    -- Inline, like valid_entity_type and for the same reason: the id_type
    -- field row is seeded before the data dictionary's enum trigger exists.
    CONSTRAINT valid_id_type CHECK (id_type IN
        ('auto_increment', 'bigint', 'text', 'uuid', 'typeid', 'typenumber', 'is_a', 'has_a', 'computed')),
    -- The two prefix grammars. A Typed Id prefix is the TypeID specification's:
    -- up to 63 lowercase letters and underscores, starting and ending with a
    -- letter. A Typed Number prefix is a letter and up to 9 more letters or
    -- digits, in upper or lower case (TASK, inc, Inc2), with no underscore,
    -- hyphen or LIKE wildcard, which dd_id_sequence_sync relies on when it
    -- matches keys with LIKE '<prefix>-%'. The prefix is concatenated into
    -- every id, so nothing outside them may get in. A Typed Number key always
    -- has a hyphen and a Typed Id never has one, so common.type_prefix tells
    -- them apart by the hyphen. The case is part of the prefix, as everywhere
    -- in a key (COLLATE "C"): inc-1 and INC-1 are two keys. A typeid entity
    -- takes the first grammar, a typenumber entity the second, and an is_a
    -- entity the one of its root (90288, check_entity_family in
    -- 0160_dd_functions.sql), since a lowercase prefix of letters only (inc)
    -- is in both.
    CONSTRAINT valid_type_prefix CHECK (type_prefix = ''
        OR (type_prefix ~ '^[a-z]([a-z_]{0,61}[a-z])?$' AND id_type IN ('typeid', 'is_a'))
        OR (type_prefix ~ '^[A-Za-z][A-Za-z0-9]{0,9}$' AND id_type IN ('typenumber', 'is_a'))),
    -- A typeid, typenumber or is_a entity has a prefix and no other kind has
    -- one. The Typed Id spec allows an empty prefix, but a bare suffix says
    -- nothing about which entity an id belongs to, which is the reason to
    -- choose Typed Ids at all, and an is_a record's type is read from its
    -- prefix. A has_a entity mints no ids: its records take the key of the
    -- base record they extend.
    CONSTRAINT type_prefix_matches_id_type CHECK ((id_type IN ('typeid', 'typenumber', 'is_a')) = (type_prefix <> '')),
    -- At most 18 digits, so the number of every key fits a bigint. Only a
    -- typenumber entity pads; an is_a subtype numbers with its root's digits.
    CONSTRAINT valid_type_digits CHECK (type_digits BETWEEN 0 AND 18
                                        AND (type_digits = 0 OR id_type = 'typenumber')),
    -- Exactly the is_a and has_a entities name a base.
    CONSTRAINT id_refentity_matches_id_type CHECK ((id_type IN ('is_a', 'has_a')) = (id_refentity IS NOT NULL)),
    -- An is_a or has_a entity is a view over tables the data dictionary built and
    -- writes through routines it generated; without them there is nothing an
    -- unmanaged one could describe.
    CONSTRAINT derived_entity_managed CHECK (id_type NOT IN ('is_a', 'has_a') OR managed),
    CONSTRAINT attach_permission_set CHECK (NOT attachable OR attach_permission <> ''),
    CONSTRAINT attach_on_target_delete_set CHECK (NOT attachable OR attach_on_target_delete <> ''),
    CONSTRAINT links_name_is_link CHECK (table_name !~ '_links$' OR link_of IS NOT NULL),
    -- entity_type states the structure of an entity, and the structure of a
    -- polymorph junction, one parent field and attached_to, is one only the
    -- data dictionary creates: the link entity of an attachable entity.
    -- protect_link_entity() (0450_attachables.sql) keeps an ordinary role from
    -- changing a link entity's entity_type, but the owner and the data
    -- dictionary's own writes pass it, so for them this CHECK is the only
    -- guard. It also keeps the value off every entity that is not a link entity.
    CONSTRAINT polymorph_junction_is_link CHECK ((entity_type = 'polymorph_junction') = (link_of IS NOT NULL))
);

CREATE INDEX idx_entities_module ON entities(module_id);
-- A RESTRICT foreign key into this same table: every entity delete and rename
-- scans it, and the family code looks dependents up by it.
CREATE INDEX idx_entities_id_refentity ON entities(id_refentity);
-- Only the prefixes in use now are unique. An entity that changes its prefix
-- releases the old one, and another entity may take it, so two entities can
-- have ids with the same prefix: an id's prefix names the entity it was minted
-- for at the time, not necessarily the one that holds it today. Within a
-- family the prefix is what says which subtype a record is, so a new is_a
-- entity cannot take a prefix that rows of its root still carry (90254,
-- check_entity_family in 0160_dd_functions.sql).
CREATE UNIQUE INDEX unique_current_type_prefix ON entities(type_prefix) WHERE type_prefix <> '';
-- The two permission columns are RESTRICT foreign keys, so every permission
-- delete and every rename scans them. The data dictionary builds idx_<table>_<field>
-- for a reference field it creates; these are declared in the migrations, so their
-- indexes are too.
CREATE INDEX idx_entities_view_permission ON entities(view_permission);
CREATE INDEX idx_entities_edit_permission ON entities(edit_permission);
-- A cascading foreign key into this same table, and the way the data dictionary
-- finds an attachable entity's link entity.
CREATE INDEX idx_entities_link_of ON entities(link_of);
CREATE INDEX idx_entities_updated_by ON entities(updated_by);
CREATE INDEX idx_entities_created_by ON entities(created_by);

-- =====================================================
-- FIELDS TABLE
-- =====================================================
-- Stores metadata about fields in dynamically created tables

CREATE TABLE IF NOT EXISTS fields (
    id TEXT GENERATED ALWAYS AS (table_name || '.' || field_name) STORED PRIMARY KEY,
    -- ON UPDATE CASCADE carries a rename of entities.table_name (0170_dd_rename.sql) to the fields rows.
    table_name TEXT NOT NULL REFERENCES entities(table_name) ON DELETE CASCADE ON UPDATE CASCADE,
    field_name TEXT NOT NULL DEFAULT '',
    format TEXT NOT NULL DEFAULT 'text',
    title TEXT NOT NULL DEFAULT '',
    description TEXT DEFAULT '',
    is_pk BOOLEAN NOT NULL DEFAULT FALSE,
    -- A default is a value (or one of the argument-less SQL expressions
    -- quote_default_value() allow-lists), never a statement: the data dictionary
    -- interpolates it into ALTER TABLE ... DEFAULT, so statement separators and
    -- comment markers are rejected outright as a second line of defense.
    default_value TEXT DEFAULT ''
        CONSTRAINT valid_default_value CHECK (
            length(default_value) <= 200
            AND default_value !~ '[;[:cntrl:]]'
            AND position('--' IN default_value) = 0
            AND position('/*' IN default_value) = 0
        ),
    field_order INTEGER NOT NULL DEFAULT 0,
    input_type TEXT NOT NULL DEFAULT 'default',
    width TEXT NOT NULL DEFAULT 'default',
    ctype TEXT DEFAULT '',
    -- No column default: a value left out reaches set_field_searchable_default
    -- (0220_entity_insert_defaults.sql) as NULL and is filled from the format
    -- there. A default would be written in its place and look like an explicit
    -- FALSE. Every insert that runs before that trigger exists states the value.
    searchable BOOLEAN NOT NULL,
    enum_values JSONB DEFAULT NULL,
    "precision" SMALLINT NOT NULL DEFAULT 2,
    reference_table TEXT NOT NULL DEFAULT '',  -- Empty string means no reference (consistent with no-null policy)
    reference_delete_mode TEXT NOT NULL DEFAULT '',  -- Empty on a reference or parent builds ON DELETE RESTRICT; on any other field there is no delete rule to show
    relationship_label TEXT NOT NULL DEFAULT 'has',
    singular_label_parent TEXT NOT NULL DEFAULT '',
    plural_label_parent TEXT NOT NULL DEFAULT '',
    unique_value BOOLEAN NOT NULL DEFAULT FALSE,
    cube_type TEXT NOT NULL DEFAULT 'auto',
    -- Catalog/blueprint provenance (v0.1.2): stable design-time field identity (blueprint field name);
    -- the field-rename join key. Empty = created outside the deploy pipeline.
    catalog_field_code TEXT NOT NULL DEFAULT '',
    input_type_rule JSONB NOT NULL DEFAULT '{}'::jsonb,
    -- A rollup definition (0440_rollup.sql): the field's value is an aggregate
    -- over the records of a child entity, maintained by the database. Empty
    -- for an ordinary field; the field's ctype is derived as 'rollup' from it.
    rollup JSONB NOT NULL DEFAULT '{}'::jsonb,
    -- A filter definition (0180_managed_enable.sql): {"filter": <JsonLogic>}
    -- of a field of format filter, which has no column; its value is computed
    -- by the generated function <field>(<entity>). Empty for every other field.
    filter JSONB NOT NULL DEFAULT '{}'::jsonb,
    -- The audit columns, as on entities.
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by BIGINT
        CONSTRAINT fields_updated_by_fkey REFERENCES users(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by BIGINT
        CONSTRAINT fields_created_by_fkey REFERENCES users(id)
        ON DELETE RESTRICT ON UPDATE CASCADE,

    -- Unique constraint on table_name and field_name
    CONSTRAINT fields_table_field_unique UNIQUE (table_name, field_name),
    
    -- Validate field_name follows PostgreSQL naming conventions
    CONSTRAINT valid_field_name CHECK (field_name ~ '^[a-z_][a-z0-9_]*$'),
    

    
    -- Ensure precision is within a reasonable range for NUMERIC scale
    CONSTRAINT valid_precision CHECK ("precision" >= 0 AND "precision" <= 18),

    -- Ensure reference_table is set when format is 'reference', 'parent' or
    -- 'multi-reference': the formats dd_is_fk_format (0120) lists, and the
    -- multi-reference, which names its junction there
    -- (dd_multi_reference_resolve, 0140_dd_schema.sql).
    CONSTRAINT reference_requires_table CHECK (
        (format IN ('reference', 'parent', 'multi-reference') AND reference_table != '')
        OR (format NOT IN ('reference', 'parent', 'multi-reference'))
    ),

    -- Ensure format is 'reference', 'parent' or 'multi-reference' when reference_table is set
    CONSTRAINT reference_table_requires_reference_format CHECK (
        (reference_table != '' AND format IN ('reference', 'parent', 'multi-reference')) OR (reference_table = '')
    ),

    -- Shape only, like select_rule_is_object; the keys of a rollup definition
    -- are validated by zz_validate_rollup_field (0440_rollup.sql).
    CONSTRAINT rollup_is_object CHECK (jsonb_typeof(rollup) = 'object'),

    -- Shape only, as for rollup; zz_validate_filter_field
    -- (0180_managed_enable.sql) validates the definition.
    CONSTRAINT filter_is_object CHECK (jsonb_typeof(filter) = 'object')
);

-- Add this partial unique index:
CREATE UNIQUE INDEX one_pk_per_table_idx
ON fields (table_name)
WHERE is_pk;-- Ensure only one primary key per table    

-- A lookup by table_name alone is served by fields_table_field_unique, which
-- starts with that column, so it has no index of its own.
CREATE INDEX idx_fields_name ON fields(field_name);
CREATE INDEX idx_fields_is_pk ON fields(is_pk) WHERE is_pk = TRUE;
-- On the table part of <table>:<field> (dd_reference_target, 0120), the way
-- every lookup by entity reads it. Not partial: a lookup by the table part
-- does not imply reference_table != '', so a partial index would never be
-- chosen for it.
CREATE INDEX idx_fields_reference_table ON fields(common.dd_reference_target(reference_table));
CREATE INDEX idx_fields_updated_by ON fields(updated_by);
CREATE INDEX idx_fields_created_by ON fields(created_by);

-- =====================================================
-- ENTITY ATTACHABLES TABLE
-- =====================================================
-- The target entities of an attachable entity: a row switches the attachable
-- entity on for the target, whose records its records may then be attached
-- to (0450_attachables.sql). Keyed like the junction tables of
-- 0060_rbac_schema.once.sql, by a generated id joining both names with '.'
-- (a table name has none) and unique on the pair. Deleting either entity
-- deletes the row, which a trigger refuses while records are attached; a
-- rename carries along.

CREATE TABLE IF NOT EXISTS entity_attachables (
    id TEXT GENERATED ALWAYS AS (target || '.' || attachable) STORED PRIMARY KEY,
    target TEXT NOT NULL REFERENCES entities(table_name) ON DELETE CASCADE ON UPDATE CASCADE,
    attachable TEXT NOT NULL REFERENCES entities(table_name) ON DELETE CASCADE ON UPDATE CASCADE,
    UNIQUE (target, attachable)
);

CREATE INDEX idx_entity_attachables_attachable ON entity_attachables(attachable);

-- =====================================================
-- ENABLE RLS ON METADATA TABLES
-- =====================================================

ALTER TABLE entities ENABLE ROW LEVEL SECURITY;
ALTER TABLE fields ENABLE ROW LEVEL SECURITY;
ALTER TABLE entity_attachables ENABLE ROW LEVEL SECURITY;

-- =====================================================
-- RAW RESPONSES
-- =====================================================
-- PostgREST passes the result of a function that returns the domain "*/*"
-- through unchanged, for any Accept header, with the Content-Type the function
-- sets in response.headers. Since PostgREST 12 such a media type handler is
-- the only way to answer with raw bytes; anything else is JSON, and a bytea
-- in JSON is hex text. The file downloads (get_file_content and get_file,
-- 0470_tasks_files_comments.sql) return it, so an <img src> gets the image.
CREATE DOMAIN public."*/*" AS BYTEA;

COMMENT ON DOMAIN public."*/*" IS
'Raw response body: PostgREST returns a function result of this type unchanged, for any Accept header, with the headers the function sets in response.headers.';
