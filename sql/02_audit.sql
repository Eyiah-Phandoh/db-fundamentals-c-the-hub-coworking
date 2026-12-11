-- =====================================================================
-- The Hub Coworking: audit trail
--
-- "When a booking or a price is changed, she wants to know who changed
-- it and when." Every INSERT, UPDATE and DELETE on hub.booking and
-- hub.plan_price writes one row to hub.audit_log, with the old and new
-- row, the actor and the time.
--
-- The actor comes from the session setting `app.user`, set by the
-- application for each transaction:
--     SELECT set_config('app.user', 'Manager', true);   -- true = this transaction only
-- It must name an existing staff member, or start with 'system:' for
-- automated jobs (e.g. 'system:seed'). A change with no valid actor is
-- refused (A-25). The audit log is append-only (A-27).
--
-- Run after sql/01_schema.sql (which rebuilds the hub schema):
--   psql -h localhost -U postgres -d hub_coworking -v ON_ERROR_STOP=1 -f sql/02_audit.sql
-- =====================================================================

\set ON_ERROR_STOP on

BEGIN;
SET LOCAL search_path = hub, public;

-- ---------------------------------------------------------------------
-- Who is making this change?
-- ---------------------------------------------------------------------

CREATE FUNCTION current_actor() RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = hub, pg_temp
AS $$
DECLARE
    v_actor text := nullif(btrim(current_setting('app.user', true)), '');
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'No actor for an audited change: set app.user for this transaction'
            USING ERRCODE = 'insufficient_privilege',
                  HINT = 'SELECT set_config(''app.user'', ''<staff display name>'', true);';
    END IF;

    IF v_actor ~ '^system:[^[:space:]]+$'
       OR EXISTS (SELECT 1 FROM staff s WHERE s.display_name = v_actor) THEN
        RETURN v_actor;
    END IF;

    RAISE EXCEPTION 'Unknown actor "%": app.user must be a staff display name or start with "system:"', v_actor
        USING ERRCODE = 'insufficient_privilege';
END;
$$;
COMMENT ON FUNCTION current_actor() IS 'Validated actor from app.user: a staff display name or system:<job> (A-25)';

-- ---------------------------------------------------------------------
-- Record one change
-- ---------------------------------------------------------------------

-- TG_ARGV[0] is the name of the table's primary-key column.
CREATE FUNCTION audit_row_change() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hub, pg_temp
AS $$
DECLARE
    v_actor  text := current_actor();
    v_old    jsonb;
    v_new    jsonb;
BEGIN
    IF TG_OP <> 'INSERT' THEN v_old := to_jsonb(OLD); END IF;
    IF TG_OP <> 'DELETE' THEN v_new := to_jsonb(NEW); END IF;

    INSERT INTO audit_log (table_name, row_pk, action, old_row, new_row, changed_by)
    VALUES (TG_TABLE_NAME,
            coalesce(v_new, v_old) ->> TG_ARGV[0],
            TG_OP,
            v_old,
            v_new,
            v_actor);

    RETURN NULL;  -- AFTER trigger: return value is ignored
END;
$$;
COMMENT ON FUNCTION audit_row_change() IS 'Writes one audit_log row per changed row; argument = primary-key column name (A-16, A-26)';

-- AFTER triggers: a change refused by a constraint never reaches the log.
-- Updates that change nothing are not logged (WHEN clause).

CREATE TRIGGER booking_audit_insert_delete
    AFTER INSERT OR DELETE ON booking
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('booking_id');

CREATE TRIGGER booking_audit_update
    AFTER UPDATE ON booking
    FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*)
    EXECUTE FUNCTION audit_row_change('booking_id');

CREATE TRIGGER plan_price_audit_insert_delete
    AFTER INSERT OR DELETE ON plan_price
    FOR EACH ROW EXECUTE FUNCTION audit_row_change('plan_price_id');

CREATE TRIGGER plan_price_audit_update
    AFTER UPDATE ON plan_price
    FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*)
    EXECUTE FUNCTION audit_row_change('plan_price_id');

-- ---------------------------------------------------------------------
-- The audit log is append-only
-- ---------------------------------------------------------------------

CREATE FUNCTION audit_log_block_change() RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'audit_log is append-only: % is not allowed', TG_OP
        USING ERRCODE = 'insufficient_privilege';
END;
$$;

CREATE TRIGGER audit_log_no_update_delete
    BEFORE UPDATE OR DELETE ON audit_log
    FOR EACH ROW EXECUTE FUNCTION audit_log_block_change();

CREATE TRIGGER audit_log_no_truncate
    BEFORE TRUNCATE ON audit_log
    FOR EACH STATEMENT EXECUTE FUNCTION audit_log_block_change();

COMMIT;
