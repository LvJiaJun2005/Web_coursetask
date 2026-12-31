-- D4-1: auditable dispatch attempts, explicit technician responses and database-enforced assignment ownership.
-- V1-V9 remain immutable. All dispatch writes are performed by app_runtime through narrow column grants.

INSERT INTO app.permissions(permission_code,description) VALUES
 ('WORK_ORDER_DISPATCH','Assign or reassign a technician within the administrator regional scope')
ON CONFLICT (permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
VALUES ('BUSINESS_ADMIN','WORK_ORDER_DISPATCH')
ON CONFLICT DO NOTHING;

-- System-generated timeout events have no human actor. Human actions retain their actor ID.
ALTER TABLE app.work_order_events ALTER COLUMN actor_id DROP NOT NULL;

DO $$
DECLARE c RECORD;
BEGIN
 FOR c IN
   SELECT conname FROM pg_constraint
   WHERE conrelid='app.work_order_events'::regclass AND contype='c'
     AND pg_get_constraintdef(oid) ILIKE '%event_code%'
 LOOP
   EXECUTE format('ALTER TABLE app.work_order_events DROP CONSTRAINT %I',c.conname);
 END LOOP;
END $$;

ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED'
 ));

CREATE TABLE app.work_order_assignments (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 assignment_no INTEGER NOT NULL CHECK(assignment_no>0),
 assignment_mode VARCHAR(12) NOT NULL CHECK(assignment_mode IN ('NORMAL','FORCED')),
 assigned_by BIGINT NOT NULL REFERENCES app.users(id),
 assigned_to BIGINT NOT NULL REFERENCES app.users(id),
 assigned_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 response_deadline TIMESTAMPTZ,
 status VARCHAR(24) NOT NULL DEFAULT 'PENDING_RESPONSE'
   CHECK(status IN ('PENDING_RESPONSE','ACCEPTED','DECLINED','EXPIRED','REVOKED')),
 note VARCHAR(1000),
 responded_by BIGINT REFERENCES app.users(id),
 responded_at TIMESTAMPTZ,
 response_reason VARCHAR(1000),
 response_idempotency_key VARCHAR(80),
 response_digest CHAR(64),
 resolved_by BIGINT REFERENCES app.users(id),
 resolved_at TIMESTAMPTZ,
 resolution_reason VARCHAR(1000),
 idempotency_key VARCHAR(80) NOT NULL
   CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_assignment_number UNIQUE(work_order_id,assignment_no),
 CONSTRAINT uq_work_order_assignment_request UNIQUE(assigned_by,idempotency_key),
 CONSTRAINT ck_work_order_assignment_deadline CHECK(
   (assignment_mode='NORMAL' OR response_deadline IS NOT NULL)
   AND (response_deadline IS NULL OR response_deadline>assigned_at)
 ),
 CONSTRAINT ck_work_order_assignment_response_key CHECK(
   (response_idempotency_key IS NULL AND response_digest IS NULL)
   OR (response_idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'
       AND response_digest ~ '^[0-9a-f]{64}$')
 ),
 CONSTRAINT ck_work_order_assignment_state CHECK(
   (status='PENDING_RESPONSE'
     AND responded_by IS NULL AND responded_at IS NULL AND response_reason IS NULL
     AND response_idempotency_key IS NULL AND response_digest IS NULL
     AND resolved_by IS NULL AND resolved_at IS NULL AND resolution_reason IS NULL)
   OR
   (status='ACCEPTED'
     AND responded_by=assigned_to AND responded_at IS NOT NULL AND response_reason IS NULL
     AND response_idempotency_key IS NOT NULL AND response_digest IS NOT NULL
     AND resolved_by IS NULL AND resolved_at IS NULL AND resolution_reason IS NULL)
   OR
   (status='DECLINED'
     AND responded_by=assigned_to AND responded_at IS NOT NULL
     AND length(btrim(response_reason))>0
     AND response_idempotency_key IS NOT NULL AND response_digest IS NOT NULL
     AND resolved_by=assigned_to AND resolved_at=responded_at
     AND resolution_reason=response_reason)
   OR
   (status='EXPIRED'
     AND responded_by IS NULL AND responded_at IS NULL AND response_reason IS NULL
     AND response_idempotency_key IS NULL AND response_digest IS NULL
     AND resolved_by IS NULL AND resolved_at IS NOT NULL
     AND length(btrim(resolution_reason))>0)
   OR
   (status='REVOKED'
     AND resolved_by IS NOT NULL AND resolved_at IS NOT NULL
     AND length(btrim(resolution_reason))>0
     AND (
       (responded_by IS NULL AND responded_at IS NULL AND response_reason IS NULL
        AND response_idempotency_key IS NULL AND response_digest IS NULL)
       OR
       (responded_by=assigned_to AND responded_at IS NOT NULL AND response_reason IS NULL
        AND response_idempotency_key IS NOT NULL AND response_digest IS NOT NULL)
     ))
 )
);

-- One active primary technician per work order. Accepted remains active until repair starts or is revoked.
CREATE UNIQUE INDEX uq_work_order_assignment_active
 ON app.work_order_assignments(work_order_id)
 WHERE status IN ('PENDING_RESPONSE','ACCEPTED');
CREATE UNIQUE INDEX uq_work_order_assignment_response_key
 ON app.work_order_assignments(responded_by,response_idempotency_key)
 WHERE response_idempotency_key IS NOT NULL;
CREATE INDEX ix_work_order_assignment_technician
 ON app.work_order_assignments(assigned_to,status,response_deadline,assigned_at DESC);
CREATE INDEX ix_work_order_assignment_history
 ON app.work_order_assignments(work_order_id,assignment_no DESC);
CREATE INDEX ix_work_order_assignment_failures
 ON app.work_order_assignments(work_order_id,assignment_mode,status);

CREATE FUNCTION app.validate_work_order_assignment_insert() RETURNS trigger LANGUAGE plpgsql AS $assignment_insert$
DECLARE order_region BIGINT; order_status VARCHAR(32);
BEGIN
 IF NEW.status<>'PENDING_RESPONSE' OR NEW.responded_by IS NOT NULL OR NEW.responded_at IS NOT NULL
    OR NEW.response_reason IS NOT NULL OR NEW.response_idempotency_key IS NOT NULL
    OR NEW.response_digest IS NOT NULL OR NEW.resolved_by IS NOT NULL OR NEW.resolved_at IS NOT NULL
    OR NEW.resolution_reason IS NOT NULL THEN
   RAISE EXCEPTION 'A new dispatch attempt must await a technician response';
 END IF;

 SELECT region_id_snapshot,status INTO order_region,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF order_region IS NULL OR order_status NOT IN ('PENDING_DISPATCH','DISPATCHED') THEN
   RAISE EXCEPTION 'Only a pending or not-yet-started dispatched work order can receive an assignment';
 END IF;

 IF NOT EXISTS(
   SELECT 1 FROM app.users u
   WHERE u.id=NEW.assigned_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
 ) OR NOT EXISTS(
   SELECT 1 FROM app.effective_region_permissions p
   JOIN app.active_region_ancestry a
     ON p.region_id IS NULL OR p.region_id=a.ancestor_id
   WHERE p.user_id=NEW.assigned_by AND p.permission_code='WORK_ORDER_DISPATCH'
     AND a.region_id=order_region
 ) OR NOT EXISTS(
   SELECT 1 FROM app.effective_region_permissions p
   JOIN app.active_region_ancestry a
     ON p.region_id IS NULL OR p.region_id=a.ancestor_id
   WHERE p.user_id=NEW.assigned_by AND p.permission_code='WORK_ORDER_READ_SCOPED'
     AND a.region_id=order_region
 ) THEN
   RAISE EXCEPTION 'The dispatcher must have current work-order read and dispatch authority in the order region';
 END IF;

 IF NOT EXISTS(
   SELECT 1 FROM app.users u
   JOIN app.user_region_memberships m
     ON m.user_id=u.id AND m.membership_type='SERVICE_AREA'
   JOIN app.active_region_ancestry a
     ON a.region_id=order_region AND a.ancestor_id=m.region_id
   WHERE u.id=NEW.assigned_to AND u.role_code='TECHNICIAN' AND u.status='ACTIVE'
 ) THEN
   RAISE EXCEPTION 'The assignee must be an active technician serving the work-order region';
 END IF;

 IF EXISTS(
   SELECT 1 FROM app.work_order_assignments a
   WHERE a.work_order_id=NEW.work_order_id AND a.status IN ('PENDING_RESPONSE','ACCEPTED')
 ) THEN
   RAISE EXCEPTION 'A work order can have only one active primary technician assignment';
 END IF;

 IF NEW.assignment_no<>(
   SELECT COALESCE(max(a.assignment_no),0)+1
   FROM app.work_order_assignments a WHERE a.work_order_id=NEW.work_order_id
 ) THEN
   RAISE EXCEPTION 'Dispatch attempt numbers must be sequential within the locked work order';
 END IF;
 RETURN NEW;
END $assignment_insert$;
CREATE TRIGGER work_order_assignment_insert_guard
 BEFORE INSERT ON app.work_order_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_assignment_insert();

CREATE FUNCTION app.protect_work_order_assignment() RETURNS trigger LANGUAGE plpgsql AS $assignment_update$
DECLARE order_status VARCHAR(32);
BEGIN
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Dispatch attempts are retained as history';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.assignment_no IS DISTINCT FROM OLD.assignment_no
    OR NEW.assignment_mode IS DISTINCT FROM OLD.assignment_mode
    OR NEW.assigned_by IS DISTINCT FROM OLD.assigned_by
    OR NEW.assigned_to IS DISTINCT FROM OLD.assigned_to
    OR NEW.assigned_at IS DISTINCT FROM OLD.assigned_at
    OR NEW.response_deadline IS DISTINCT FROM OLD.response_deadline
    OR NEW.note IS DISTINCT FROM OLD.note
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
   RAISE EXCEPTION 'Dispatch attempt identity and request facts are immutable';
 END IF;

 IF NOT (
   (OLD.status='PENDING_RESPONSE' AND NEW.status IN ('ACCEPTED','DECLINED','EXPIRED','REVOKED'))
   OR (OLD.status='ACCEPTED' AND NEW.status='REVOKED')
 ) THEN
   RAISE EXCEPTION 'Invalid dispatch attempt state transition';
 END IF;

 SELECT status INTO order_status FROM app.work_orders WHERE id=OLD.work_order_id FOR UPDATE;
 IF order_status IS DISTINCT FROM 'DISPATCHED' THEN
   RAISE EXCEPTION 'A dispatch attempt can only be resolved while the work order is dispatched';
 END IF;

 IF NEW.status IN ('ACCEPTED','DECLINED') THEN
   IF NEW.responded_by IS DISTINCT FROM OLD.assigned_to
      OR NEW.responded_at IS NULL OR NEW.responded_at<OLD.assigned_at
      OR (OLD.response_deadline IS NOT NULL AND NEW.responded_at>OLD.response_deadline)
      OR NOT EXISTS(
        SELECT 1 FROM app.users u
        JOIN app.user_region_memberships m
          ON m.user_id=u.id AND m.membership_type='SERVICE_AREA'
        JOIN app.active_region_ancestry a
          ON a.region_id=(SELECT region_id_snapshot FROM app.work_orders WHERE id=OLD.work_order_id)
         AND a.ancestor_id=m.region_id
        WHERE u.id=OLD.assigned_to AND u.role_code='TECHNICIAN' AND u.status='ACTIVE'
      ) THEN
     RAISE EXCEPTION 'A technician response must come from the active assigned technician serving the work-order region and arrive before the deadline';
   END IF;
   IF NEW.status='ACCEPTED' AND (NEW.response_reason IS NOT NULL
      OR NEW.response_idempotency_key IS NULL OR NEW.response_digest IS NULL
      OR NEW.resolved_by IS NOT NULL OR NEW.resolved_at IS NOT NULL OR NEW.resolution_reason IS NOT NULL) THEN
     RAISE EXCEPTION 'An acceptance requires an idempotent response record and no refusal or resolution reason';
   END IF;
   IF NEW.status='DECLINED' AND (NEW.response_reason IS NULL OR length(btrim(NEW.response_reason))=0
      OR NEW.response_idempotency_key IS NULL OR NEW.response_digest IS NULL
      OR NEW.resolved_by IS DISTINCT FROM OLD.assigned_to
      OR NEW.resolved_at IS DISTINCT FROM NEW.responded_at
      OR NEW.resolution_reason IS DISTINCT FROM NEW.response_reason) THEN
     RAISE EXCEPTION 'A refusal requires a reason and an idempotent response record';
   END IF;
 ELSIF NEW.status='EXPIRED' THEN
   IF OLD.response_deadline IS NULL OR NEW.resolved_at IS NULL
      OR NEW.resolved_at<OLD.response_deadline
      OR NEW.resolved_by IS NOT NULL OR NEW.resolution_reason IS NULL
      OR length(btrim(NEW.resolution_reason))=0 THEN
     RAISE EXCEPTION 'A dispatch can expire only after its configured response deadline';
   END IF;
 ELSIF NEW.status='REVOKED' THEN
   IF NEW.resolved_by IS NULL OR NEW.resolved_at IS NULL
      OR NEW.resolution_reason IS NULL OR length(btrim(NEW.resolution_reason))=0
      OR NOT EXISTS(SELECT 1 FROM app.users u
        WHERE u.id=NEW.resolved_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE')
      OR NOT EXISTS(
        SELECT 1 FROM app.effective_region_permissions p
        JOIN app.active_region_ancestry a
          ON p.region_id IS NULL OR p.region_id=a.ancestor_id
        WHERE p.user_id=NEW.resolved_by AND p.permission_code='WORK_ORDER_DISPATCH'
          AND a.region_id=(SELECT region_id_snapshot FROM app.work_orders WHERE id=OLD.work_order_id)
      )
      OR NOT EXISTS(
        SELECT 1 FROM app.effective_region_permissions p
        JOIN app.active_region_ancestry a
          ON p.region_id IS NULL OR p.region_id=a.ancestor_id
        WHERE p.user_id=NEW.resolved_by AND p.permission_code='WORK_ORDER_READ_SCOPED'
          AND a.region_id=(SELECT region_id_snapshot FROM app.work_orders WHERE id=OLD.work_order_id)
      ) THEN
     RAISE EXCEPTION 'Revoking a dispatch requires an active administrator with regional dispatch authority and a reason';
   END IF;
 END IF;
 RETURN NEW;
END $assignment_update$;
CREATE TRIGGER work_order_assignment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_assignments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_assignment();

CREATE FUNCTION app.require_work_order_assignment_event() RETURNS trigger LANGUAGE plpgsql AS $assignment_event$
DECLARE expected_code VARCHAR(40); expected_actor BIGINT;
BEGIN
 IF TG_OP='INSERT' THEN
   expected_code:='ASSIGNMENT_CREATED';
   expected_actor:=NEW.assigned_by;
 ELSE
   IF NEW.status=OLD.status THEN RETURN NULL; END IF;
   CASE NEW.status
     WHEN 'ACCEPTED' THEN expected_code:='ASSIGNMENT_ACCEPTED'; expected_actor:=NEW.responded_by;
     WHEN 'DECLINED' THEN expected_code:='ASSIGNMENT_DECLINED'; expected_actor:=NEW.responded_by;
     WHEN 'EXPIRED' THEN expected_code:='ASSIGNMENT_EXPIRED'; expected_actor:=NULL;
     WHEN 'REVOKED' THEN expected_code:='ASSIGNMENT_REVOKED'; expected_actor:=NEW.resolved_by;
     ELSE RAISE EXCEPTION 'Unsupported dispatch event transition';
   END CASE;
 END IF;

 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code=expected_code
     AND e.actor_id IS NOT DISTINCT FROM expected_actor
     AND e.details->>'assignmentId'=NEW.id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Every dispatch attempt transition requires a matching append-only work-order event';
 END IF;
 RETURN NULL;
END $assignment_event$;
CREATE CONSTRAINT TRIGGER work_order_assignment_event_required
 AFTER INSERT OR UPDATE ON app.work_order_assignments
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_assignment_event();

-- Extend the D3 guard without weakening its immutable snapshot, row-version or priority-history rules.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
BEGIN
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_no IS DISTINCT FROM OLD.work_order_no
    OR NEW.facility_id IS DISTINCT FROM OLD.facility_id
    OR NEW.facility_no_snapshot IS DISTINCT FROM OLD.facility_no_snapshot
    OR NEW.facility_name_snapshot IS DISTINCT FROM OLD.facility_name_snapshot
    OR NEW.region_id_snapshot IS DISTINCT FROM OLD.region_id_snapshot
    OR NEW.region_name_snapshot IS DISTINCT FROM OLD.region_name_snapshot
    OR NEW.facility_category_id IS DISTINCT FROM OLD.facility_category_id
    OR NEW.facility_category_name_snapshot IS DISTINCT FROM OLD.facility_category_name_snapshot
    OR NEW.fault_category_id IS DISTINCT FROM OLD.fault_category_id
    OR NEW.global_category_version_id IS DISTINCT FROM OLD.global_category_version_id
    OR NEW.region_category_version_id IS DISTINCT FROM OLD.region_category_version_id
    OR NEW.event_description IS DISTINCT FROM OLD.event_description
    OR NEW.created_by IS DISTINCT FROM OLD.created_by
    OR NEW.current_acceptance_user_id IS DISTINCT FROM OLD.current_acceptance_user_id
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1
    OR NEW.updated_at<OLD.updated_at THEN
   RAISE EXCEPTION 'Work-order identity, snapshots and version are protected';
 END IF;

 -- D3 priority changes remain a separate, reasoned and append-only operation.
 IF NEW.priority IS DISTINCT FROM OLD.priority THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR OLD.status IN ('CLOSED','CANCELLED','TERMINATED')
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_priority_changes h
        WHERE h.work_order_id=OLD.id AND h.old_priority=OLD.priority AND h.new_priority=NEW.priority
          AND h.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Only an audited work-order priority change is permitted';
   END IF;
   RETURN NEW;
 END IF;

 -- Assignment changes must be backed by a current attempt and an event in this transaction.
 IF NEW.status='DISPATCHED' AND NEW.current_technician_user_id IS NOT NULL
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED') THEN
   SELECT a.id,a.status,a.assigned_by INTO assignment_id,assignment_status,assignment_actor
   FROM app.work_order_assignments a
   WHERE a.work_order_id=OLD.id AND a.assigned_to=NEW.current_technician_user_id
     AND a.status IN ('PENDING_RESPONSE','ACCEPTED')
   ORDER BY a.assignment_no DESC LIMIT 1;
   IF assignment_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='ASSIGNMENT_CREATED'
       AND e.actor_id=assignment_actor AND e.details->>'assignmentId'=assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'A dispatched work order must reference a newly created active assignment';
   END IF;
   RETURN NEW;
 END IF;

 -- Decline, timeout and pre-start revocation return the order to pending dispatch.
 IF NEW.status='PENDING_DISPATCH' AND NEW.current_technician_user_id IS NULL
    AND OLD.status='DISPATCHED' THEN
   SELECT a.id,a.status,a.resolved_by INTO assignment_id,assignment_status,assignment_actor
   FROM app.work_order_assignments a
   WHERE a.work_order_id=OLD.id AND a.status IN ('DECLINED','EXPIRED','REVOKED')
     AND a.resolved_at>=transaction_timestamp()
   ORDER BY a.assignment_no DESC LIMIT 1;
   required_event:=CASE assignment_status
     WHEN 'DECLINED' THEN 'ASSIGNMENT_DECLINED'
     WHEN 'EXPIRED' THEN 'ASSIGNMENT_EXPIRED'
     WHEN 'REVOKED' THEN 'ASSIGNMENT_REVOKED'
     ELSE NULL END;
   IF assignment_id IS NULL OR required_event IS NULL
      OR EXISTS(SELECT 1 FROM app.work_order_assignments a
        WHERE a.work_order_id=OLD.id AND a.status IN ('PENDING_RESPONSE','ACCEPTED'))
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_events e
        WHERE e.work_order_id=OLD.id AND e.event_code=required_event
          AND e.actor_id IS NOT DISTINCT FROM assignment_actor
          AND e.details->>'assignmentId'=assignment_id::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Returning a work order to pending dispatch requires a resolved assignment and matching event';
   END IF;
   RETURN NEW;
 END IF;

 RAISE EXCEPTION 'Only audited priority or dispatch transitions are permitted in D4-1';
END $work_order_update$;

-- The application may update only these D4 columns; triggers validate every state transition.
GRANT UPDATE(status,current_technician_user_id) ON app.work_orders TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_assignments FROM app_runtime;
GRANT SELECT ON app.work_order_assignments TO app_runtime;
GRANT INSERT (work_order_id,assignment_no,assignment_mode,assigned_by,assigned_to,assigned_at,
 response_deadline,note,idempotency_key,request_digest)
 ON app.work_order_assignments TO app_runtime;
GRANT UPDATE (status,responded_by,responded_at,response_reason,response_idempotency_key,
 response_digest,resolved_by,resolved_at,resolution_reason)
 ON app.work_order_assignments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_assignments_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_assignments IS
 'Append-only dispatch attempts; only the single response/resolution transition is mutable, with a matching work_order_event.';
