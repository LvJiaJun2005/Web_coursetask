-- V19: permit the narrowly defined D5 rework-dispatch transition without weakening D4 dispatch guards.
-- V10 and V18 remain immutable. Rework dispatch must revoke the prior accepted assignment,
-- record its matching event, and create the next assignment in the same transaction.

CREATE OR REPLACE FUNCTION app.validate_work_order_assignment_insert() RETURNS trigger LANGUAGE plpgsql AS $assignment_insert$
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
 IF order_region IS NULL OR order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','REWORKING') THEN
   RAISE EXCEPTION 'Only a pending, dispatched, or reworking work order can receive an assignment';
 END IF;

 -- A rework dispatch is allowed only after the previous accepted technician assignment
 -- has been revoked in this same transaction with its matching append-only event.
 IF order_status='REWORKING' AND NOT EXISTS(
   SELECT 1
   FROM app.work_orders w
   JOIN app.work_order_repair_rounds r
     ON r.work_order_id=w.id
    AND r.round_no=(
      SELECT max(r2.round_no) FROM app.work_order_repair_rounds r2
      WHERE r2.work_order_id=w.id
    )
   WHERE w.id=NEW.work_order_id
     AND r.status='REWORK_REQUIRED'
     AND r.technician_user_id=w.current_technician_user_id
     AND EXISTS(
       SELECT 1
       FROM app.work_order_assignments a
       JOIN app.work_order_events e
         ON e.work_order_id=a.work_order_id
        AND e.event_code='ASSIGNMENT_REVOKED'
        AND e.actor_id=NEW.assigned_by
        AND e.details->>'assignmentId'=a.id::text
        AND e.details->>'reworkDispatch'='true'
        AND e.created_at>=transaction_timestamp()
       WHERE a.work_order_id=w.id
         AND a.assigned_to=w.current_technician_user_id
         AND a.status='REVOKED'
         AND a.resolved_by=NEW.assigned_by
         AND a.resolved_at>=transaction_timestamp()
     )
 ) THEN
   RAISE EXCEPTION 'A rework dispatch requires the latest rejected repair round and a same-transaction revocation of its previous assignment';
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

CREATE OR REPLACE FUNCTION app.protect_work_order_assignment() RETURNS trigger LANGUAGE plpgsql AS $assignment_update$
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
 IF order_status IS DISTINCT FROM 'DISPATCHED'
    AND NOT (
      order_status='REWORKING'
      AND OLD.status='ACCEPTED'
      AND NEW.status='REVOKED'
      AND EXISTS(
        SELECT 1
        FROM app.work_orders w
        JOIN app.work_order_repair_rounds r
          ON r.work_order_id=w.id
         AND r.round_no=(
           SELECT max(r2.round_no) FROM app.work_order_repair_rounds r2
           WHERE r2.work_order_id=w.id
         )
        WHERE w.id=OLD.work_order_id
          AND w.current_technician_user_id=OLD.assigned_to
          AND r.technician_user_id=OLD.assigned_to
          AND r.status='REWORK_REQUIRED'
      )
    ) THEN
   RAISE EXCEPTION 'A dispatch attempt can only be resolved while dispatched or during a validated rework dispatch';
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

