-- =====================================================
-- entities.type_prefix: a Typed Number prefix in either case
-- =====================================================
-- A Typed Number prefix is a letter and up to 9 more letters or digits, in
-- upper or lower case (INC, inc, Inc2). Nothing reads a key's kind from the
-- case of its prefix: a Typed Number key always has a hyphen and a Typed Id
-- never has one, so common.type_prefix tells them apart by the hyphen, and an
-- is_a entity's prefix is matched against its root's grammar by
-- check_entity_family (90288), because a lowercase prefix of letters only
-- (inc) is in both grammars. The case is part of the prefix, as everywhere in
-- a key (COLLATE "C"): inc-1 and INC-1 are two keys.
--
-- The Typed Id grammar is the TypeID specification's and stays as it is: up
-- to 63 lowercase letters and underscores, starting and ending with a letter.
-- A Typed Number prefix still has no underscore, hyphen or LIKE wildcard,
-- which dd_id_sequence_sync relies on when it matches keys with
-- LIKE '<prefix>-%'.
--
-- The constraint, the domain comment and the fields rows of entities were
-- created by 0130_dd_schema.once.sql, 0046_typeid.once.sql and
-- 0150_dd_bootstrap.once.sql, which never run again on a database that already
-- has them, so the rule reaches both fresh installs and upgrades from here.
-- Every stored prefix met the narrower rule, so the new constraint validates
-- without a failing row.
ALTER TABLE entities
    DROP CONSTRAINT valid_type_prefix,
    ADD CONSTRAINT valid_type_prefix CHECK (type_prefix = ''
        OR (type_prefix ~ '^[a-z]([a-z_]{0,61}[a-z])?$' AND id_type IN ('typeid', 'is_a'))
        OR (type_prefix ~ '^[A-Za-z][A-Za-z0-9]{0,9}$' AND id_type IN ('typenumber', 'is_a')));

COMMENT ON DOMAIN common.typenumber IS
'A Typed Number key such as TASK-125: a prefix of up to 10 letters and digits in either case, starting with a letter, a hyphen, and a number of 1 to 18 digits. Byte-ordered (COLLATE "C"). The key type of typenumber entities and of the columns that reference them.';

UPDATE fields
   SET description = 'Prefix of the keys of a typeid, typenumber or is_a entity, which says what kind of record a key belongs to. For typeid: up to 63 lowercase letters and underscores, starting and ending with a letter (acct gives acct_01h455vb4pex5vsknk084sn02q). For typenumber: a letter and up to 9 more letters or digits, in either case (TASK gives TASK-125, inc gives inc-7); the case is kept, so INC and inc are two prefixes. An is_a entity takes the kind of its root. Unique among entities. A typeid or typenumber entity may change it later: new ids take the new prefix, existing ids keep theirs, and an id with a prefix the entity gave up is refused on insert. An is_a entity keeps the prefix it was created with, because the prefix is what says which subtype a record is.'
 WHERE table_name = 'entities' AND field_name = 'type_prefix';
