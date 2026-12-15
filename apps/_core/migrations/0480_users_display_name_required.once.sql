-- =====================================================
-- users.display_name is required
-- =====================================================
-- display_name is the label of users: every created_by, assignee and other
-- reference to a user shows it, and a blank one shows up as an empty cell. The
-- label of an entity the data dictionary creates is required for the same reason
-- (0180_managed_enable.sql); this gives the users label the same rule.
--
-- Required is enforced at the table, not only in the form: the field trigger adds
-- the check users_display_name_assert, and every INSERT or UPDATE that leaves the
-- name blank is refused with 90258. What that means for each writer:
--   * a sign-in never writes a blank name: rbac.upsert_user_from_jwt
--     (0080_rbac_functions.sql) falls back to the given and family name, the
--     email, then the external id, when the token has no name;
--   * an administrator or an integration that creates a user or an agent has to
--     send a name;
--   * a row that is already blank keeps its blank and stays readable, but every
--     UPDATE of it is refused until a name is filled in. The check is added NOT
--     VALID for that reason (dd_add_required_check). The user's own next sign-in
--     fills it from the same fallback; a principal that never signs in, an agent
--     among them, needs an administrator to enter one before its row can change.
--     Filling every blank row here instead would be one bulk write to users, with
--     an audit entry and a new updated_at for each, which this migration does
--     not make on the operator's behalf.
--
-- The guard against a required field the platform cannot fill
-- (validate_required_platform_insert, 0160_dd_functions.sql) lets this through:
-- display_name is a platform field (ctype label), which the sign-in supplies.

UPDATE fields
   SET input_type = 'required'
 WHERE table_name = 'users'
   AND field_name = 'display_name';
