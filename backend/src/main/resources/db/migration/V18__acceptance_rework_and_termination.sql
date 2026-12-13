-- D5: acceptance assignment, immutable decisions, rework and controlled termination.
-- V1-V17 remain immutable. The original D3 current_acceptance_user_id stays protected;
-- the append-only assignment history below is the sole source of the current D5 assignee.

ALTER TABLE app.work_orders
 ADD COLUMN acceptance_version BIGINT NOT NULL DEFAULT 0 CHECK(acceptance_version>=0);

INSERT INTO app.permissions(permission_code,description) VALUES
 ('WORK_ORDER_ACCEPTANCE_MANAGE','Assign or replace an acceptance user within the administrator regional scope')
ON CONFLICT(permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
VALUES ('BUSINESS_ADMIN','WORK_ORDER_ACCEPTANCE_MANAGE')
ON CONFLICT DO NOTHING;

CREATE TABLE app.work_order_acceptance_check_items (
 item_code VARCHAR(40) PRIMARY KEY,
 label VARCHAR(160) NOT NULL CHECK(length(btrim(label))>0),
 is_critical BOOLEAN NOT NULL,
 sort_order INTEGER NOT NULL UNIQUE CHECK(sort_order>0),
 active BOOLEAN NOT NULL DEFAULT TRUE
);

INSERT INTO app.work_order_acceptance_check_items(item_code,label,is_critical,sort_order) VALUES
 ('FAULT_RESOLVED','故障现象已排除，设施恢复正常运行',TRUE,1),
 ('RESULT_EVIDENCE','维修结果及现场证据完整、清晰',TRUE,2),
 ('SAFETY_COMPLIANCE','维修安全检查记录完整且已通过',TRUE,3),
 ('SITE_RESTORED','作业现场已清理并恢复',FALSE,4);

CREATE TABLE app.work_order_acceptance_assignments (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 assignment_no INTEGER NOT NULL CHECK(assignment_no>0),
 acceptor_user_id BIGINT NOT NULL REFERENCES app.users(id),
 assigned_by BIGINT NOT NULL REFERENCES app.users(id),
 assigned_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
 supersedes_assignment_id BIGINT,
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_acceptance_assignment_no UNIQUE(work_order_id,assignment_no),
 CONSTRAINT uq_work_order_acceptance_assignment_request UNIQUE(assigned_by,idempotency_key),
 CONSTRAINT uq_work_order_acceptance_assignment_identity UNIQUE(work_order_id,id),
 CONSTRAINT fk_work_order_acceptance_assignment_supersedes
   FOREIGN KEY(work_order_id,supersedes_assignment_id)
   REFERENCES app.work_order_acceptance_assignments(work_order_id,id)
);

CREATE UNIQUE INDEX uq_work_order_acceptance_assignment_superseded_once
 ON app.work_order_acceptance_assignments(work_order_id,supersedes_assignment_id)
 WHERE supersedes_assignment_id IS NOT NULL;
CREATE INDEX ix_work_order_acceptance_assignment_history
 ON app.work_order_acceptance_assignments(work_order_id,assignment_no DESC);
CREATE INDEX ix_work_order_acceptance_assignment_user
 ON app.work_order_acceptance_assignments(acceptor_user_id,assigned_at DESC);

-- The assignment history itself is strictly append-only. This small current-pointer table
-- holds only the mutable state of the latest assignment and never rewrites historical rows.
CREATE TABLE app.work_order_acceptance_current (
 work_order_id BIGINT PRIMARY KEY REFERENCES app.work_orders(id),
 assignment_id BIGINT NOT NULL UNIQUE,
 status VARCHAR(16) NOT NULL CHECK(status IN ('ACTIVE','RESOLVED','CANCELLED','INACTIVE')),
 updated_by BIGINT NOT NULL REFERENCES app.users(id),
 updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT fk_work_order_acceptance_current_assignment
   FOREIGN KEY(work_order_id,assignment_id)
   REFERENCES app.work_order_acceptance_assignments(work_order_id,id)
);

-- Backfill one immutable assignment row for every existing work order.
INSERT INTO app.work_order_acceptance_assignments(
 work_order_id,assignment_no,acceptor_user_id,assigned_by,assigned_at,reason,
 supersedes_assignment_id,idempotency_key,request_digest
)
SELECT w.id,1,w.current_acceptance_user_id,w.created_by,w.created_at,
 'D5 V18 migration: original D3 acceptance assignee',NULL,
 'd5-migrate-'||w.id::text,repeat('0',64)
FROM app.work_orders w
WHERE NOT EXISTS(
 SELECT 1 FROM app.work_order_acceptance_assignments a WHERE a.work_order_id=w.id
);

-- Legacy accounts that no longer qualify remain visible in history but are not made active.
INSERT INTO app.work_order_acceptance_current(work_order_id,assignment_id,status,updated_by,updated_at)
SELECT w.id,a.id,
 CASE WHEN w.status IN ('CLOSED','CANCELLED','TERMINATED') OR NOT EXISTS(
   SELECT 1 FROM app.users u
   WHERE u.id=w.current_acceptance_user_id AND u.role_code='ACCEPTOR' AND u.status='ACTIVE'
     AND EXISTS(SELECT 1 FROM app.user_region_memberships m
       JOIN app.active_region_ancestry ar ON ar.ancestor_id=m.region_id
       WHERE m.user_id=u.id AND m.membership_type='SERVICE_AREA' AND ar.region_id=w.region_id_snapshot)
     AND NOT EXISTS(SELECT 1 FROM app.work_order_repair_rounds r
       WHERE r.work_order_id=w.id AND r.technician_user_id=u.id)
 ) THEN 'INACTIVE' ELSE 'ACTIVE' END,
 w.created_by,w.updated_at
FROM app.work_orders w
JOIN app.work_order_acceptance_assignments a
 ON a.work_order_id=w.id AND a.assignment_no=1;

CREATE TABLE app.work_order_acceptance_decisions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 acceptance_assignment_id BIGINT NOT NULL REFERENCES app.work_order_acceptance_assignments(id),
 acceptor_user_id BIGINT NOT NULL REFERENCES app.users(id),
 decision VARCHAR(12) NOT NULL CHECK(decision IN ('ACCEPT','REJECT')),
 opinion VARCHAR(2000) NOT NULL CHECK(length(btrim(opinion))>0),
 rejection_reason VARCHAR(1000),
 checks JSONB NOT NULL CHECK(jsonb_typeof(checks)='array'),
 work_order_row_version BIGINT NOT NULL CHECK(work_order_row_version>=0),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 decided_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_acceptance_decision_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_acceptance_decision_request UNIQUE(acceptor_user_id,idempotency_key),
 CONSTRAINT ck_work_order_acceptance_decision_reason CHECK(
   (decision='ACCEPT' AND rejection_reason IS NULL)
   OR (decision='REJECT' AND rejection_reason IS NOT NULL AND length(btrim(rejection_reason))>0)
 )
);
CREATE INDEX ix_work_order_acceptance_decision_history
 ON app.work_order_acceptance_decisions(work_order_id,decided_at DESC,id);

CREATE TABLE app.work_order_termination_requests (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 requested_by BIGINT NOT NULL REFERENCES app.users(id),
 requested_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 requested_work_order_status VARCHAR(32) NOT NULL,
 requested_work_order_row_version BIGINT NOT NULL CHECK(requested_work_order_row_version>=0),
 reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
 evidence_description VARCHAR(2000) NOT NULL CHECK(length(btrim(evidence_description))>0),
 status VARCHAR(16) NOT NULL DEFAULT 'PENDING' CHECK(status IN ('PENDING','APPROVED','REJECTED')),
 decided_by BIGINT REFERENCES app.users(id),
 decided_at TIMESTAMPTZ,
 decision_reason VARCHAR(1000),
 decision_idempotency_key VARCHAR(80),
 decision_request_digest CHAR(64),
 decided_work_order_status VARCHAR(32),
 decided_work_order_row_version BIGINT CHECK(decided_work_order_row_version>=0),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_termination_request UNIQUE(requested_by,idempotency_key),
 CONSTRAINT ck_work_order_termination_decision CHECK(
   (status='PENDING' AND decided_by IS NULL AND decided_at IS NULL AND decision_reason IS NULL
     AND decision_idempotency_key IS NULL AND decision_request_digest IS NULL
     AND decided_work_order_status IS NULL AND decided_work_order_row_version IS NULL)
   OR
   (status IN ('APPROVED','REJECTED') AND decided_by IS NOT NULL AND decided_at IS NOT NULL
     AND decision_reason IS NOT NULL AND length(btrim(decision_reason))>0
     AND decision_idempotency_key ~ '^[A-Za-z0-9._:-]{8,64}
 )
);
CREATE UNIQUE INDEX uq_work_order_termination_pending
 ON app.work_order_termination_requests(work_order_id) WHERE status='PENDING';
CREATE UNIQUE INDEX uq_work_order_termination_decision_key
 ON app.work_order_termination_requests(decided_by,decision_idempotency_key)
 WHERE decision_idempotency_key IS NOT NULL;
CREATE INDEX ix_work_order_termination_history
 ON app.work_order_termination_requests(work_order_id,requested_at DESC,id);

-- Preserve every D4 event and add only the D5 lifecycle events.
ALTER TABLE app.work_order_events DROP CONSTRAINT ck_work_order_events_event_code;
ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED',
   'REPAIR_ROUND_STARTED','ARRIVAL_CONFIRMED','REPAIR_RECORD_ADDED','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNEE_CHANGED','WORK_ORDER_ACCEPTED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_APPROVED','WORK_ORDER_TERMINATION_REJECTED'
  ));

-- Preserve all D4 notification codes, including V17's REPAIR_SUBMITTED.
ALTER TABLE app.user_notifications DROP CONSTRAINT ck_user_notifications_notification_code;
ALTER TABLE app.user_notifications
 ADD CONSTRAINT ck_user_notifications_notification_code CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNED','ACCEPTANCE_COMPLETED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_DECIDED'
  ));

CREATE FUNCTION app.validate_work_order_acceptance_assignment_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_insert$
DECLARE
 order_region BIGINT; order_status VARCHAR(32); expected_no INTEGER;
 current_assignment_id BIGINT; current_status VARCHAR(16);
BEGIN
 SELECT region_id_snapshot,status INTO order_region,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(assignment_no),0)+1 INTO expected_no
 FROM app.work_order_acceptance_assignments WHERE work_order_id=NEW.work_order_id;
 SELECT assignment_id,status INTO current_assignment_id,current_status
 FROM app.work_order_acceptance_current WHERE work_order_id=NEW.work_order_id FOR UPDATE;
 IF order_region IS NULL OR order_status IN ('CLOSED','CANCELLED','TERMINATED')
    OR NEW.assignment_no<>expected_no THEN
   RAISE EXCEPTION 'An acceptance assignment requires an open order and the next unique assignment number';
 END IF;
 IF current_assignment_id IS NULL THEN
   IF NEW.assignment_no<>1 OR NEW.supersedes_assignment_id IS NOT NULL THEN
     RAISE EXCEPTION 'The first acceptance assignment cannot supersede a previous assignment';
   END IF;
 ELSE
   IF NEW.supersedes_assignment_id IS DISTINCT FROM current_assignment_id
      OR current_status NOT IN ('ACTIVE','INACTIVE') THEN
     RAISE EXCEPTION 'A replacement must supersede the current unresolved assignment';
   END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id) THEN
   RAISE EXCEPTION 'The acceptance user must be active, cover the service region and have no repair-role conflict';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.assigned_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.assigned_by AND a.region_id=order_region
        AND (
          (NEW.supersedes_assignment_id IS NULL
            AND p.permission_code IN ('WORK_ORDER_CREATE','WORK_ORDER_DISPATCH','WORK_ORDER_ACCEPTANCE_MANAGE'))
          OR (NEW.supersedes_assignment_id IS NOT NULL
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
        )
    ) THEN
   RAISE EXCEPTION 'Acceptance assignment requires an active administrator with regional authority';
 END IF;
 RETURN NEW;
END $d5_acceptance_assignment_insert$;
CREATE TRIGGER work_order_acceptance_assignment_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_assignment_insert();

-- Assignment rows are genuinely append-only. Lifecycle state lives in the current pointer.
CREATE FUNCTION app.protect_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_update$
BEGIN
 RAISE EXCEPTION 'Acceptance assignment history is append-only';
END $d5_acceptance_assignment_update$;
CREATE TRIGGER work_order_acceptance_assignment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_assignment();

CREATE FUNCTION app.create_initial_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_bootstrap$
DECLARE assignment_id BIGINT;
BEGIN
 INSERT INTO app.work_order_acceptance_assignments(
   work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,supersedes_assignment_id,
   idempotency_key,request_digest
 ) VALUES (
   NEW.id,1,NEW.current_acceptance_user_id,NEW.created_by,
   '工单创建时的初始验收指派',NULL,'initial:'||NEW.id::text,repeat('0',64)
 ) RETURNING id INTO assignment_id;
 INSERT INTO app.work_order_acceptance_current(
   work_order_id,assignment_id,status,updated_by
 ) VALUES (NEW.id,assignment_id,'ACTIVE',NEW.created_by);
 RETURN NEW;
END $d5_acceptance_assignment_bootstrap$;
CREATE TRIGGER work_order_acceptance_assignment_bootstrap
 AFTER INSERT ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.create_initial_work_order_acceptance_assignment();

CREATE FUNCTION app.require_work_order_acceptance_assignment_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_event$
BEGIN
 IF NEW.supersedes_assignment_id IS NULL THEN
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='WORK_ORDER_CREATED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'acceptanceUserId'=NEW.acceptor_user_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'An initial acceptance assignment requires its work-order creation event';
   END IF;
 ELSE
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'previousAssignmentId'=NEW.supersedes_assignment_id::text
       AND e.details->>'newAcceptorUserId'=NEW.acceptor_user_id::text
       AND e.details->>'assignmentNo'=NEW.assignment_no::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'A replacement acceptance assignment requires a matching audited event';
   END IF;
 END IF;
 RETURN NULL;
END $d5_acceptance_assignment_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_assignment_event_required
 AFTER INSERT ON app.work_order_acceptance_assignments
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_assignment_event();

CREATE FUNCTION app.protect_work_order_acceptance_current()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'The current acceptance pointer cannot be deleted'; END IF;
 IF TG_OP='INSERT' THEN
   IF NEW.status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_assignments a
     WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
       AND a.assignment_no=1 AND a.supersedes_assignment_id IS NULL
       AND a.assigned_by=NEW.updated_by
   ) THEN
     RAISE EXCEPTION 'The initial current acceptance pointer must reference its first assignment';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.updated_at<OLD.updated_at OR NEW.updated_by IS NULL THEN
   RAISE EXCEPTION 'Current acceptance pointer identity is protected';
 END IF;
 IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id THEN
   IF OLD.status NOT IN ('ACTIVE','INACTIVE') OR NEW.status<>'ACTIVE'
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_acceptance_assignments a
        JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
        WHERE a.id=NEW.assignment_id AND a.work_order_id=OLD.work_order_id
          AND a.supersedes_assignment_id=OLD.assignment_id
          AND a.assigned_by=NEW.updated_by
          AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.actor_id=NEW.updated_by
          AND e.details->>'previousAssignmentId'=OLD.assignment_id::text
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Changing the current acceptance user requires a matching replacement assignment and event';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.status='RESOLVED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_acceptance_decisions d
   WHERE d.work_order_id=OLD.work_order_id AND d.acceptance_assignment_id=OLD.assignment_id
     AND d.decision='ACCEPT' AND d.acceptor_user_id=NEW.updated_by
 ) THEN
   RETURN NEW;
 END IF;
 IF NEW.status='CANCELLED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_termination_requests t
   JOIN app.work_order_events e ON e.work_order_id=t.work_order_id
   WHERE t.work_order_id=OLD.work_order_id AND t.status='APPROVED'
     AND t.decided_by=NEW.updated_by AND t.decided_at>=transaction_timestamp()
     AND e.event_code='WORK_ORDER_TERMINATION_APPROVED' AND e.actor_id=NEW.updated_by
     AND e.details->>'terminationRequestId'=t.id::text
     AND e.details->>'acceptanceAssignmentId'=OLD.assignment_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Current acceptance state may only be replaced, resolved or cancelled by its audited workflow';
END $d5_acceptance_current_update$;
CREATE TRIGGER work_order_acceptance_current_update_guard
 BEFORE INSERT OR UPDATE OR DELETE ON app.work_order_acceptance_current
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_current();

CREATE FUNCTION app.require_work_order_acceptance_current_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_event$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_acceptance_assignments a
   JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
   WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
     AND e.event_code='WORK_ORDER_CREATED' AND e.actor_id=NEW.updated_by
     AND e.details->>'acceptanceUserId'=a.acceptor_user_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Initial current acceptance pointer requires the work-order creation event';
 END IF;
 RETURN NULL;
END $d5_acceptance_current_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_current_event_required
 AFTER INSERT ON app.work_order_acceptance_current
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_current_event();

CREATE FUNCTION app.validate_work_order_acceptance_decision_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_insert$
DECLARE order_status VARCHAR(32); order_version BIGINT; order_region BIGINT;
        round_status VARCHAR(24); round_technician BIGINT; latest_round BIGINT;
        item_count INTEGER; distinct_count INTEGER; required_event VARCHAR(40);
BEGIN
 SELECT status,row_version,region_id_snapshot INTO order_status,order_version,order_region
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,technician_user_id INTO round_status,round_technician
 FROM app.work_order_repair_rounds
 WHERE id=NEW.repair_round_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT id INTO latest_round FROM app.work_order_repair_rounds
 WHERE work_order_id=NEW.work_order_id ORDER BY round_no DESC,id DESC LIMIT 1;
 required_event:=CASE NEW.decision
   WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
   WHEN 'REJECT' THEN 'WORK_ORDER_REWORK_REQUIRED'
   ELSE NULL END;
 IF order_status<>'PENDING_ACCEPTANCE' OR order_version<>NEW.work_order_row_version
    OR round_status<>'SUBMITTED' OR latest_round IS DISTINCT FROM NEW.repair_round_id
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.work_order_id=NEW.work_order_id
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_acceptance_current c
      JOIN app.work_order_acceptance_assignments a
        ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
      WHERE c.work_order_id=NEW.work_order_id AND c.assignment_id=NEW.acceptance_assignment_id
        AND c.status='ACTIVE' AND a.acceptor_user_id=NEW.acceptor_user_id
    )
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id)
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR required_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=NEW.work_order_id AND e.event_code=required_event
        AND e.actor_id=NEW.acceptor_user_id
        AND e.details->>'repairRoundId'=NEW.repair_round_id::text
        AND e.details->>'acceptanceAssignmentId'=NEW.acceptance_assignment_id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Acceptance decision requires the current assigned, conflict-free acceptor and latest submitted repair round';
 END IF;

 SELECT count(*) INTO item_count FROM app.work_order_acceptance_check_items WHERE active;
 IF item_count=0 OR NEW.checks IS NULL OR jsonb_typeof(NEW.checks)<>'array'
    OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active acceptance checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT item.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS item(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_acceptance_check_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'result','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'result'='NOT_APPLICABLE')
      OR (submitted.value->>'result' IN ('FAIL','NOT_APPLICABLE')
          AND length(btrim(COALESCE(submitted.value->>'note','')))=0)
 ) THEN
   RAISE EXCEPTION 'Acceptance checklist contains invalid outcomes or missing explanations';
 END IF;
 IF NEW.decision='ACCEPT' AND EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A failed acceptance check cannot be accepted';
 END IF;
 IF NEW.decision='REJECT' AND NOT EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A rejected acceptance decision requires at least one failed check';
 END IF;
 RETURN NEW;
END $d5_acceptance_decision_insert$;
CREATE TRIGGER work_order_acceptance_decision_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_decision_insert();

CREATE FUNCTION app.protect_work_order_acceptance_decision()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_update$
BEGIN
 RAISE EXCEPTION 'Acceptance decisions are immutable';
END $d5_acceptance_decision_update$;
CREATE TRIGGER work_order_acceptance_decision_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_decision();

CREATE FUNCTION app.validate_work_order_termination_request_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_insert$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
BEGIN
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR order_version<>NEW.requested_work_order_row_version
    OR order_status<>NEW.requested_work_order_status
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS')
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.requested_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.requested_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    ) THEN
   RAISE EXCEPTION 'Termination request requires an authorized administrator and a safely stoppable work order';
 END IF;
 RETURN NEW;
END $d5_termination_insert$;
CREATE TRIGGER work_order_termination_request_insert_guard
 BEFORE INSERT ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_termination_request_insert();

CREATE FUNCTION app.protect_work_order_termination_request()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_update$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
        expected_event VARCHAR(40);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Termination request history is retained'; END IF;
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=OLD.work_order_id FOR UPDATE;
 expected_event:=CASE NEW.status
   WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
   WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
   ELSE NULL END;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
    OR NEW.requested_at IS DISTINCT FROM OLD.requested_at
    OR NEW.requested_work_order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR NEW.requested_work_order_row_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.evidence_description IS DISTINCT FROM OLD.evidence_description
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING' OR NEW.status NOT IN ('APPROVED','REJECTED')
    OR NEW.decided_work_order_status IS DISTINCT FROM order_status
    OR NEW.decided_work_order_row_version IS DISTINCT FROM order_version
    OR (NEW.status='APPROVED' AND (
      order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
      OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
        WHERE work_order_id=OLD.work_order_id AND status='IN_PROGRESS')
    ))
    OR NEW.decided_by IS NULL OR NEW.decided_by=OLD.requested_by
    OR NEW.decided_at IS NULL OR NEW.decision_reason IS NULL
    OR length(btrim(NEW.decision_reason))=0
    OR NEW.decision_idempotency_key IS NULL OR NEW.decision_request_digest IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.decided_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.decided_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    )
    OR expected_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code=expected_event
        AND e.actor_id=NEW.decided_by AND e.details->>'terminationRequestId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Termination request may receive one authorized, independently approved decision only';
 END IF;
 RETURN NEW;
END $d5_termination_update$;
CREATE TRIGGER work_order_termination_request_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_termination_request();

CREATE FUNCTION app.require_work_order_termination_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_event$
DECLARE expected_event VARCHAR(40); expected_actor BIGINT;
BEGIN
 IF TG_OP='INSERT' THEN
   expected_event:='WORK_ORDER_TERMINATION_REQUESTED';
   expected_actor:=NEW.requested_by;
 ELSE
   expected_event:=CASE NEW.status
     WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
     WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
     ELSE NULL END;
   expected_actor:=NEW.decided_by;
 END IF;
 IF expected_event IS NULL OR NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code=expected_event
     AND e.actor_id=expected_actor AND e.details->>'terminationRequestId'=NEW.id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Termination request changes require a matching append-only event';
 END IF;
 RETURN NULL;
END $d5_termination_event$;
CREATE CONSTRAINT TRIGGER work_order_termination_event_required
 AFTER INSERT OR UPDATE ON app.work_order_termination_requests
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_termination_event();

-- D5 extends the existing D4 round guard. A submitted round may be finalized once only
-- when a matching immutable acceptance decision and event already exist.
CREATE OR REPLACE FUNCTION app.protect_work_order_repair_round()
RETURNS trigger LANGUAGE plpgsql AS $d5_repair_round_update$
DECLARE expected_decision VARCHAR(12);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair round history is retained'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.round_no IS DISTINCT FROM OLD.round_no
    OR NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
    OR NEW.technician_user_id IS DISTINCT FROM OLD.technician_user_id
    OR NEW.started_at IS DISTINCT FROM OLD.started_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1 THEN
   RAISE EXCEPTION 'Repair round identity and history are protected';
 END IF;
 IF OLD.status='IN_PROGRESS' AND NEW.status='SUBMITTED'
    AND NEW.submitted_at IS NOT NULL
    AND EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    AND EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RETURN NEW;
 END IF;
 IF OLD.status='SUBMITTED' AND NEW.status IN ('ACCEPTED','REWORK_REQUIRED')
    AND NEW.submitted_at IS NOT DISTINCT FROM OLD.submitted_at THEN
   expected_decision:=CASE NEW.status
     WHEN 'ACCEPTED' THEN 'ACCEPT'
     WHEN 'REWORK_REQUIRED' THEN 'REJECT'
     ELSE NULL END;
   IF expected_decision IS NOT NULL AND EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.repair_round_id=OLD.id AND d.work_order_id=OLD.work_order_id
       AND d.decision=expected_decision
       AND e.event_code=CASE expected_decision
         WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
         ELSE 'WORK_ORDER_REWORK_REQUIRED' END
       AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=OLD.id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RETURN NEW;
   END IF;
 END IF;
 RAISE EXCEPTION 'Repair round finalization requires one matching immutable acceptance decision';
END $d5_repair_round_update$;

-- Preserve every D4 work-order transition branch and add D5's audited transitions.
CREATE OR REPLACE FUNCTION app.validate_work_order_update()
RETURNS trigger LANGUAGE plpgsql AS $d5_work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
 acceptance_decision_id BIGINT;
 acceptance_assignment_id BIGINT;
 termination_request_id BIGINT;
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
    OR NEW.acceptance_version<OLD.acceptance_version
    OR NEW.acceptance_version>OLD.acceptance_version+1
    OR NEW.updated_at<OLD.updated_at THEN
   RAISE EXCEPTION 'Work-order identity, snapshots and versions are protected';
 END IF;

 IF NEW.priority IS DISTINCT FROM OLD.priority THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NEW.acceptance_version IS DISTINCT FROM OLD.acceptance_version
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

 IF NEW.acceptance_version=OLD.acceptance_version+1 THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.priority IS DISTINCT FROM OLD.priority
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_events e
        JOIN app.work_order_acceptance_current c
          ON c.work_order_id=e.work_order_id AND c.status='ACTIVE'
        JOIN app.work_order_acceptance_assignments a
          ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
        WHERE e.work_order_id=OLD.id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
          AND e.actor_id=a.assigned_by
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Acceptance assignment changes require an audited active assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='DISPATCHED' AND NEW.current_technician_user_id IS NOT NULL
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','REWORKING') THEN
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

 IF NEW.status='IN_PROGRESS' AND OLD.status='DISPATCHED'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='IN_PROGRESS' ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_ROUND_STARTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Starting repair requires a current repair round and matching event';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='PENDING_ACCEPTANCE' AND OLD.status='IN_PROGRESS'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='SUBMITTED' AND submitted_at>=transaction_timestamp()
   ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_repair_submissions s
     WHERE s.repair_round_id=repair_round_id AND s.work_order_id=OLD.id
       AND s.technician_user_id=NEW.current_technician_user_id
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_SUBMITTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Repair submission and event are required before entering pending acceptance';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status IN ('CLOSED','REWORKING') AND OLD.status='PENDING_ACCEPTANCE'
    AND NEW.current_technician_user_id IS NOT DISTINCT FROM OLD.current_technician_user_id THEN
   SELECT d.id,d.acceptance_assignment_id INTO acceptance_decision_id,acceptance_assignment_id
   FROM app.work_order_acceptance_decisions d
   JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
   WHERE d.work_order_id=OLD.id
     AND r.status=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPTED' ELSE 'REWORK_REQUIRED' END
     AND d.decision=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPT' ELSE 'REJECT' END
   ORDER BY r.round_no DESC LIMIT 1;
   required_event:=CASE NEW.status
     WHEN 'CLOSED' THEN 'WORK_ORDER_ACCEPTED'
     WHEN 'REWORKING' THEN 'WORK_ORDER_REWORK_REQUIRED'
     ELSE NULL END;
   IF acceptance_decision_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.id=acceptance_decision_id AND d.acceptance_assignment_id=acceptance_assignment_id
       AND e.event_code=required_event AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=d.repair_round_id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Closing or returning a work order requires a matching final acceptance decision and event';
   END IF;
   IF NEW.status='CLOSED' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='RESOLVED'
   ) THEN
     RAISE EXCEPTION 'An accepted work order must resolve its current acceptance assignment';
   END IF;
   IF NEW.status='REWORKING' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) THEN
     RAISE EXCEPTION 'A rework order must retain its current active acceptance assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='TERMINATED'
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    AND NEW.current_technician_user_id IS NULL THEN
   SELECT id INTO termination_request_id
   FROM app.work_order_termination_requests
   WHERE work_order_id=OLD.id AND status='APPROVED'
     AND decided_at>=transaction_timestamp()
   ORDER BY decided_at DESC,id DESC LIMIT 1;
   IF termination_request_id IS NULL OR EXISTS(
     SELECT 1 FROM app.work_order_assignments
     WHERE work_order_id=OLD.id AND status IN ('PENDING_RESPONSE','ACCEPTED')
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_repair_rounds
     WHERE work_order_id=OLD.id AND status='IN_PROGRESS'
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='WORK_ORDER_TERMINATION_APPROVED'
       AND e.details->>'terminationRequestId'=termination_request_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Termination requires independent approval and closure of active dispatch and acceptance assignments';
   END IF;
   RETURN NEW;
 END IF;

 RAISE EXCEPTION 'Only audited D3/D4/D5 work-order transitions are permitted';
END $d5_work_order_update$;

-- Runtime may append history and close only the explicitly permitted state columns.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_assignments FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_assignments TO app_runtime;
GRANT INSERT (work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,
 supersedes_assignment_id,idempotency_key,request_digest)
 ON app.work_order_acceptance_assignments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_assignments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_current FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_current TO app_runtime;
GRANT INSERT (work_order_id,assignment_id,status,updated_by)
 ON app.work_order_acceptance_current TO app_runtime;
GRANT UPDATE (assignment_id,status,updated_by,updated_at)
 ON app.work_order_acceptance_current TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_decisions FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_decisions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,acceptance_assignment_id,acceptor_user_id,decision,
 opinion,rejection_reason,checks,work_order_row_version,idempotency_key,request_digest)
 ON app.work_order_acceptance_decisions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_decisions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_termination_requests FROM app_runtime;
GRANT SELECT ON app.work_order_termination_requests TO app_runtime;
GRANT INSERT (work_order_id,requested_by,requested_work_order_status,requested_work_order_row_version,
 reason,evidence_description,idempotency_key,request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT UPDATE (status,decided_by,decided_at,decision_reason,decision_idempotency_key,decision_request_digest,
 decided_work_order_status,decided_work_order_row_version)
 ON app.work_order_termination_requests TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_termination_requests_id_seq TO app_runtime;

GRANT SELECT ON app.work_order_acceptance_check_items TO app_runtime;
GRANT UPDATE(acceptance_version) ON app.work_orders TO app_runtime;

COMMENT ON TABLE app.work_order_acceptance_assignments IS
 'Strictly append-only acceptance assignment history. Supersedes links preserve every historical assignment without updating prior rows.';
COMMENT ON TABLE app.work_order_acceptance_current IS
 'Single mutable pointer to the current acceptance assignment and its lifecycle state; assignment history remains immutable.';
COMMENT ON TABLE app.work_order_acceptance_decisions IS
 'Immutable final acceptance decisions. Each repair round has at most one decision and acceptance/rework transitions are transactionally coupled.';
COMMENT ON TABLE app.work_order_termination_requests IS
 'Audited special termination requests. A different authorized regional administrator must approve; active repair rounds cannot be terminated by this workflow.';
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_termination_request UNIQUE(requested_by,idempotency_key),
 CONSTRAINT ck_work_order_termination_decision CHECK(
   (status='PENDING' AND decided_by IS NULL AND decided_at IS NULL AND decision_reason IS NULL
     AND decision_idempotency_key IS NULL AND decision_request_digest IS NULL)
   OR
   (status IN ('APPROVED','REJECTED') AND decided_by IS NOT NULL AND decided_at IS NOT NULL
     AND decision_reason IS NOT NULL AND length(btrim(decision_reason))>0
     AND decision_idempotency_key ~ '^[A-Za-z0-9._:-]{8,64}$'
     AND decision_request_digest ~ '^[0-9a-f]{64}$'
     AND decided_by<>requested_by)
 )
);
CREATE UNIQUE INDEX uq_work_order_termination_pending
 ON app.work_order_termination_requests(work_order_id) WHERE status='PENDING';
CREATE UNIQUE INDEX uq_work_order_termination_decision_key
 ON app.work_order_termination_requests(decided_by,decision_idempotency_key)
 WHERE decision_idempotency_key IS NOT NULL;
CREATE INDEX ix_work_order_termination_history
 ON app.work_order_termination_requests(work_order_id,requested_at DESC,id);

-- Preserve every D4 event and add only the D5 lifecycle events.
ALTER TABLE app.work_order_events DROP CONSTRAINT ck_work_order_events_event_code;
ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED',
   'REPAIR_ROUND_STARTED','ARRIVAL_CONFIRMED','REPAIR_RECORD_ADDED','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNEE_CHANGED','WORK_ORDER_ACCEPTED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_APPROVED','WORK_ORDER_TERMINATION_REJECTED'
  ));

-- Preserve all D4 notification codes, including V17's REPAIR_SUBMITTED.
ALTER TABLE app.user_notifications DROP CONSTRAINT ck_user_notifications_notification_code;
ALTER TABLE app.user_notifications
 ADD CONSTRAINT ck_user_notifications_notification_code CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNED','ACCEPTANCE_COMPLETED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_DECIDED'
  ));

CREATE FUNCTION app.validate_work_order_acceptance_assignment_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_insert$
DECLARE
 order_region BIGINT; order_status VARCHAR(32); expected_no INTEGER;
 current_assignment_id BIGINT; current_status VARCHAR(16);
BEGIN
 SELECT region_id_snapshot,status INTO order_region,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(assignment_no),0)+1 INTO expected_no
 FROM app.work_order_acceptance_assignments WHERE work_order_id=NEW.work_order_id;
 SELECT assignment_id,status INTO current_assignment_id,current_status
 FROM app.work_order_acceptance_current WHERE work_order_id=NEW.work_order_id FOR UPDATE;
 IF order_region IS NULL OR order_status IN ('CLOSED','CANCELLED','TERMINATED')
    OR NEW.assignment_no<>expected_no THEN
   RAISE EXCEPTION 'An acceptance assignment requires an open order and the next unique assignment number';
 END IF;
 IF current_assignment_id IS NULL THEN
   IF NEW.assignment_no<>1 OR NEW.supersedes_assignment_id IS NOT NULL THEN
     RAISE EXCEPTION 'The first acceptance assignment cannot supersede a previous assignment';
   END IF;
 ELSE
   IF NEW.supersedes_assignment_id IS DISTINCT FROM current_assignment_id
      OR current_status NOT IN ('ACTIVE','INACTIVE') THEN
     RAISE EXCEPTION 'A replacement must supersede the current unresolved assignment';
   END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id) THEN
   RAISE EXCEPTION 'The acceptance user must be active, cover the service region and have no repair-role conflict';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.assigned_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.assigned_by AND a.region_id=order_region
        AND (
          (NEW.supersedes_assignment_id IS NULL
            AND p.permission_code IN ('WORK_ORDER_CREATE','WORK_ORDER_DISPATCH','WORK_ORDER_ACCEPTANCE_MANAGE'))
          OR (NEW.supersedes_assignment_id IS NOT NULL
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
        )
    ) THEN
   RAISE EXCEPTION 'Acceptance assignment requires an active administrator with regional authority';
 END IF;
 RETURN NEW;
END $d5_acceptance_assignment_insert$;
CREATE TRIGGER work_order_acceptance_assignment_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_assignment_insert();

-- Assignment rows are genuinely append-only. Lifecycle state lives in the current pointer.
CREATE FUNCTION app.protect_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_update$
BEGIN
 RAISE EXCEPTION 'Acceptance assignment history is append-only';
END $d5_acceptance_assignment_update$;
CREATE TRIGGER work_order_acceptance_assignment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_assignment();

CREATE FUNCTION app.create_initial_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_bootstrap$
DECLARE assignment_id BIGINT;
BEGIN
 INSERT INTO app.work_order_acceptance_assignments(
   work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,supersedes_assignment_id,
   idempotency_key,request_digest
 ) VALUES (
   NEW.id,1,NEW.current_acceptance_user_id,NEW.created_by,
   '工单创建时的初始验收指派',NULL,'initial:'||NEW.id::text,repeat('0',64)
 ) RETURNING id INTO assignment_id;
 INSERT INTO app.work_order_acceptance_current(
   work_order_id,assignment_id,status,updated_by
 ) VALUES (NEW.id,assignment_id,'ACTIVE',NEW.created_by);
 RETURN NEW;
END $d5_acceptance_assignment_bootstrap$;
CREATE TRIGGER work_order_acceptance_assignment_bootstrap
 AFTER INSERT ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.create_initial_work_order_acceptance_assignment();

CREATE FUNCTION app.require_work_order_acceptance_assignment_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_event$
BEGIN
 IF NEW.supersedes_assignment_id IS NULL THEN
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='WORK_ORDER_CREATED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'acceptanceUserId'=NEW.acceptor_user_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'An initial acceptance assignment requires its work-order creation event';
   END IF;
 ELSE
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'previousAssignmentId'=NEW.supersedes_assignment_id::text
       AND e.details->>'newAcceptorUserId'=NEW.acceptor_user_id::text
       AND e.details->>'assignmentNo'=NEW.assignment_no::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'A replacement acceptance assignment requires a matching audited event';
   END IF;
 END IF;
 RETURN NULL;
END $d5_acceptance_assignment_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_assignment_event_required
 AFTER INSERT ON app.work_order_acceptance_assignments
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_assignment_event();

CREATE FUNCTION app.protect_work_order_acceptance_current()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'The current acceptance pointer cannot be deleted'; END IF;
 IF TG_OP='INSERT' THEN
   IF NEW.status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_assignments a
     WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
       AND a.assignment_no=1 AND a.supersedes_assignment_id IS NULL
       AND a.assigned_by=NEW.updated_by
   ) THEN
     RAISE EXCEPTION 'The initial current acceptance pointer must reference its first assignment';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.updated_at<OLD.updated_at OR NEW.updated_by IS NULL THEN
   RAISE EXCEPTION 'Current acceptance pointer identity is protected';
 END IF;
 IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id THEN
   IF OLD.status NOT IN ('ACTIVE','INACTIVE') OR NEW.status<>'ACTIVE'
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_acceptance_assignments a
        JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
        WHERE a.id=NEW.assignment_id AND a.work_order_id=OLD.work_order_id
          AND a.supersedes_assignment_id=OLD.assignment_id
          AND a.assigned_by=NEW.updated_by
          AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.actor_id=NEW.updated_by
          AND e.details->>'previousAssignmentId'=OLD.assignment_id::text
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Changing the current acceptance user requires a matching replacement assignment and event';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.status='RESOLVED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_acceptance_decisions d
   WHERE d.work_order_id=OLD.work_order_id AND d.acceptance_assignment_id=OLD.assignment_id
     AND d.decision='ACCEPT' AND d.acceptor_user_id=NEW.updated_by
 ) THEN
   RETURN NEW;
 END IF;
 IF NEW.status='CANCELLED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_termination_requests t
   JOIN app.work_order_events e ON e.work_order_id=t.work_order_id
   WHERE t.work_order_id=OLD.work_order_id AND t.status='APPROVED'
     AND t.decided_by=NEW.updated_by AND t.decided_at>=transaction_timestamp()
     AND e.event_code='WORK_ORDER_TERMINATION_APPROVED' AND e.actor_id=NEW.updated_by
     AND e.details->>'terminationRequestId'=t.id::text
     AND e.details->>'acceptanceAssignmentId'=OLD.assignment_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Current acceptance state may only be replaced, resolved or cancelled by its audited workflow';
END $d5_acceptance_current_update$;
CREATE TRIGGER work_order_acceptance_current_update_guard
 BEFORE INSERT OR UPDATE OR DELETE ON app.work_order_acceptance_current
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_current();

CREATE FUNCTION app.require_work_order_acceptance_current_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_event$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_acceptance_assignments a
   JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
   WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
     AND e.event_code='WORK_ORDER_CREATED' AND e.actor_id=NEW.updated_by
     AND e.details->>'acceptanceUserId'=a.acceptor_user_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Initial current acceptance pointer requires the work-order creation event';
 END IF;
 RETURN NULL;
END $d5_acceptance_current_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_current_event_required
 AFTER INSERT ON app.work_order_acceptance_current
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_current_event();

CREATE FUNCTION app.validate_work_order_acceptance_decision_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_insert$
DECLARE order_status VARCHAR(32); order_version BIGINT; order_region BIGINT;
        round_status VARCHAR(24); round_technician BIGINT; latest_round BIGINT;
        item_count INTEGER; distinct_count INTEGER; required_event VARCHAR(40);
BEGIN
 SELECT status,row_version,region_id_snapshot INTO order_status,order_version,order_region
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,technician_user_id INTO round_status,round_technician
 FROM app.work_order_repair_rounds
 WHERE id=NEW.repair_round_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT id INTO latest_round FROM app.work_order_repair_rounds
 WHERE work_order_id=NEW.work_order_id ORDER BY round_no DESC,id DESC LIMIT 1;
 required_event:=CASE NEW.decision
   WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
   WHEN 'REJECT' THEN 'WORK_ORDER_REWORK_REQUIRED'
   ELSE NULL END;
 IF order_status<>'PENDING_ACCEPTANCE' OR order_version<>NEW.work_order_row_version
    OR round_status<>'SUBMITTED' OR latest_round IS DISTINCT FROM NEW.repair_round_id
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.work_order_id=NEW.work_order_id
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_acceptance_current c
      JOIN app.work_order_acceptance_assignments a
        ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
      WHERE c.work_order_id=NEW.work_order_id AND c.assignment_id=NEW.acceptance_assignment_id
        AND c.status='ACTIVE' AND a.acceptor_user_id=NEW.acceptor_user_id
    )
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id)
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR required_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=NEW.work_order_id AND e.event_code=required_event
        AND e.actor_id=NEW.acceptor_user_id
        AND e.details->>'repairRoundId'=NEW.repair_round_id::text
        AND e.details->>'acceptanceAssignmentId'=NEW.acceptance_assignment_id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Acceptance decision requires the current assigned, conflict-free acceptor and latest submitted repair round';
 END IF;

 SELECT count(*) INTO item_count FROM app.work_order_acceptance_check_items WHERE active;
 IF item_count=0 OR NEW.checks IS NULL OR jsonb_typeof(NEW.checks)<>'array'
    OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active acceptance checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT item.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS item(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_acceptance_check_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'result','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'result'='NOT_APPLICABLE')
      OR (submitted.value->>'result' IN ('FAIL','NOT_APPLICABLE')
          AND length(btrim(COALESCE(submitted.value->>'note','')))=0)
 ) THEN
   RAISE EXCEPTION 'Acceptance checklist contains invalid outcomes or missing explanations';
 END IF;
 IF NEW.decision='ACCEPT' AND EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A failed acceptance check cannot be accepted';
 END IF;
 IF NEW.decision='REJECT' AND NOT EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A rejected acceptance decision requires at least one failed check';
 END IF;
 RETURN NEW;
END $d5_acceptance_decision_insert$;
CREATE TRIGGER work_order_acceptance_decision_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_decision_insert();

CREATE FUNCTION app.protect_work_order_acceptance_decision()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_update$
BEGIN
 RAISE EXCEPTION 'Acceptance decisions are immutable';
END $d5_acceptance_decision_update$;
CREATE TRIGGER work_order_acceptance_decision_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_decision();

CREATE FUNCTION app.validate_work_order_termination_request_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_insert$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
BEGIN
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR order_version<>NEW.requested_work_order_row_version
    OR order_status<>NEW.requested_work_order_status
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS')
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.requested_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.requested_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    ) THEN
   RAISE EXCEPTION 'Termination request requires an authorized administrator and a safely stoppable work order';
 END IF;
 RETURN NEW;
END $d5_termination_insert$;
CREATE TRIGGER work_order_termination_request_insert_guard
 BEFORE INSERT ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_termination_request_insert();

CREATE FUNCTION app.protect_work_order_termination_request()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_update$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
        expected_event VARCHAR(40);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Termination request history is retained'; END IF;
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=OLD.work_order_id FOR UPDATE;
 expected_event:=CASE NEW.status
   WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
   WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
   ELSE NULL END;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
    OR NEW.requested_at IS DISTINCT FROM OLD.requested_at
    OR NEW.requested_work_order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR NEW.requested_work_order_row_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.evidence_description IS DISTINCT FROM OLD.evidence_description
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING' OR NEW.status NOT IN ('APPROVED','REJECTED')
    OR order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR order_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR (NEW.status='APPROVED' AND EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=OLD.work_order_id AND status='IN_PROGRESS'))
    OR NEW.decided_by IS NULL OR NEW.decided_by=OLD.requested_by
    OR NEW.decided_at IS NULL OR NEW.decision_reason IS NULL
    OR length(btrim(NEW.decision_reason))=0
    OR NEW.decision_idempotency_key IS NULL OR NEW.decision_request_digest IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.decided_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.decided_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    )
    OR expected_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code=expected_event
        AND e.actor_id=NEW.decided_by AND e.details->>'terminationRequestId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Termination request may receive one authorized, independently approved decision only';
 END IF;
 RETURN NEW;
END $d5_termination_update$;
CREATE TRIGGER work_order_termination_request_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_termination_request();

CREATE FUNCTION app.require_work_order_termination_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_event$
DECLARE expected_event VARCHAR(40); expected_actor BIGINT;
BEGIN
 IF TG_OP='INSERT' THEN
   expected_event:='WORK_ORDER_TERMINATION_REQUESTED';
   expected_actor:=NEW.requested_by;
 ELSE
   expected_event:=CASE NEW.status
     WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
     WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
     ELSE NULL END;
   expected_actor:=NEW.decided_by;
 END IF;
 IF expected_event IS NULL OR NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code=expected_event
     AND e.actor_id=expected_actor AND e.details->>'terminationRequestId'=NEW.id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Termination request changes require a matching append-only event';
 END IF;
 RETURN NULL;
END $d5_termination_event$;
CREATE CONSTRAINT TRIGGER work_order_termination_event_required
 AFTER INSERT OR UPDATE ON app.work_order_termination_requests
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_termination_event();

-- D5 extends the existing D4 round guard. A submitted round may be finalized once only
-- when a matching immutable acceptance decision and event already exist.
CREATE OR REPLACE FUNCTION app.protect_work_order_repair_round()
RETURNS trigger LANGUAGE plpgsql AS $d5_repair_round_update$
DECLARE expected_decision VARCHAR(12);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair round history is retained'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.round_no IS DISTINCT FROM OLD.round_no
    OR NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
    OR NEW.technician_user_id IS DISTINCT FROM OLD.technician_user_id
    OR NEW.started_at IS DISTINCT FROM OLD.started_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1 THEN
   RAISE EXCEPTION 'Repair round identity and history are protected';
 END IF;
 IF OLD.status='IN_PROGRESS' AND NEW.status='SUBMITTED'
    AND NEW.submitted_at IS NOT NULL
    AND EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    AND EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RETURN NEW;
 END IF;
 IF OLD.status='SUBMITTED' AND NEW.status IN ('ACCEPTED','REWORK_REQUIRED')
    AND NEW.submitted_at IS NOT DISTINCT FROM OLD.submitted_at THEN
   expected_decision:=CASE NEW.status
     WHEN 'ACCEPTED' THEN 'ACCEPT'
     WHEN 'REWORK_REQUIRED' THEN 'REJECT'
     ELSE NULL END;
   IF expected_decision IS NOT NULL AND EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.repair_round_id=OLD.id AND d.work_order_id=OLD.work_order_id
       AND d.decision=expected_decision
       AND e.event_code=CASE expected_decision
         WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
         ELSE 'WORK_ORDER_REWORK_REQUIRED' END
       AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=OLD.id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RETURN NEW;
   END IF;
 END IF;
 RAISE EXCEPTION 'Repair round finalization requires one matching immutable acceptance decision';
END $d5_repair_round_update$;

-- Preserve every D4 work-order transition branch and add D5's audited transitions.
CREATE OR REPLACE FUNCTION app.validate_work_order_update()
RETURNS trigger LANGUAGE plpgsql AS $d5_work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
 acceptance_decision_id BIGINT;
 acceptance_assignment_id BIGINT;
 termination_request_id BIGINT;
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
    OR NEW.acceptance_version<OLD.acceptance_version
    OR NEW.acceptance_version>OLD.acceptance_version+1
    OR NEW.updated_at<OLD.updated_at THEN
   RAISE EXCEPTION 'Work-order identity, snapshots and versions are protected';
 END IF;

 IF NEW.priority IS DISTINCT FROM OLD.priority THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NEW.acceptance_version IS DISTINCT FROM OLD.acceptance_version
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

 IF NEW.acceptance_version=OLD.acceptance_version+1 THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.priority IS DISTINCT FROM OLD.priority
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_events e
        JOIN app.work_order_acceptance_current c
          ON c.work_order_id=e.work_order_id AND c.status='ACTIVE'
        JOIN app.work_order_acceptance_assignments a
          ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
        WHERE e.work_order_id=OLD.id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
          AND e.actor_id=a.assigned_by
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Acceptance assignment changes require an audited active assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='DISPATCHED' AND NEW.current_technician_user_id IS NOT NULL
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','REWORKING') THEN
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

 IF NEW.status='IN_PROGRESS' AND OLD.status='DISPATCHED'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='IN_PROGRESS' ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_ROUND_STARTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Starting repair requires a current repair round and matching event';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='PENDING_ACCEPTANCE' AND OLD.status='IN_PROGRESS'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='SUBMITTED' AND submitted_at>=transaction_timestamp()
   ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_repair_submissions s
     WHERE s.repair_round_id=repair_round_id AND s.work_order_id=OLD.id
       AND s.technician_user_id=NEW.current_technician_user_id
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_SUBMITTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Repair submission and event are required before entering pending acceptance';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status IN ('CLOSED','REWORKING') AND OLD.status='PENDING_ACCEPTANCE'
    AND NEW.current_technician_user_id IS NOT DISTINCT FROM OLD.current_technician_user_id THEN
   SELECT d.id,d.acceptance_assignment_id INTO acceptance_decision_id,acceptance_assignment_id
   FROM app.work_order_acceptance_decisions d
   JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
   WHERE d.work_order_id=OLD.id
     AND r.status=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPTED' ELSE 'REWORK_REQUIRED' END
     AND d.decision=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPT' ELSE 'REJECT' END
   ORDER BY r.round_no DESC LIMIT 1;
   required_event:=CASE NEW.status
     WHEN 'CLOSED' THEN 'WORK_ORDER_ACCEPTED'
     WHEN 'REWORKING' THEN 'WORK_ORDER_REWORK_REQUIRED'
     ELSE NULL END;
   IF acceptance_decision_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.id=acceptance_decision_id AND d.acceptance_assignment_id=acceptance_assignment_id
       AND e.event_code=required_event AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=d.repair_round_id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Closing or returning a work order requires a matching final acceptance decision and event';
   END IF;
   IF NEW.status='CLOSED' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='RESOLVED'
   ) THEN
     RAISE EXCEPTION 'An accepted work order must resolve its current acceptance assignment';
   END IF;
   IF NEW.status='REWORKING' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) THEN
     RAISE EXCEPTION 'A rework order must retain its current active acceptance assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='TERMINATED'
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    AND NEW.current_technician_user_id IS NULL THEN
   SELECT id INTO termination_request_id
   FROM app.work_order_termination_requests
   WHERE work_order_id=OLD.id AND status='APPROVED'
     AND decided_at>=transaction_timestamp()
   ORDER BY decided_at DESC,id DESC LIMIT 1;
   IF termination_request_id IS NULL OR EXISTS(
     SELECT 1 FROM app.work_order_assignments
     WHERE work_order_id=OLD.id AND status IN ('PENDING_RESPONSE','ACCEPTED')
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_repair_rounds
     WHERE work_order_id=OLD.id AND status='IN_PROGRESS'
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='WORK_ORDER_TERMINATION_APPROVED'
       AND e.details->>'terminationRequestId'=termination_request_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Termination requires independent approval and closure of active dispatch and acceptance assignments';
   END IF;
   RETURN NEW;
 END IF;

 RAISE EXCEPTION 'Only audited D3/D4/D5 work-order transitions are permitted';
END $d5_work_order_update$;

-- Runtime may append history and close only the explicitly permitted state columns.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_assignments FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_assignments TO app_runtime;
GRANT INSERT (work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,
 supersedes_assignment_id,idempotency_key,request_digest)
 ON app.work_order_acceptance_assignments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_assignments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_current FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_current TO app_runtime;
GRANT INSERT (work_order_id,assignment_id,status,updated_by)
 ON app.work_order_acceptance_current TO app_runtime;
GRANT UPDATE (assignment_id,status,updated_by,updated_at)
 ON app.work_order_acceptance_current TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_decisions FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_decisions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,acceptance_assignment_id,acceptor_user_id,decision,
 opinion,rejection_reason,checks,work_order_row_version,idempotency_key,request_digest)
 ON app.work_order_acceptance_decisions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_decisions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_termination_requests FROM app_runtime;
GRANT SELECT ON app.work_order_termination_requests TO app_runtime;
GRANT INSERT (work_order_id,requested_by,requested_work_order_status,requested_work_order_row_version,
 reason,evidence_description,idempotency_key,request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT UPDATE (status,decided_by,decided_at,decision_reason,decision_idempotency_key,decision_request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_termination_requests_id_seq TO app_runtime;

GRANT SELECT ON app.work_order_acceptance_check_items TO app_runtime;
GRANT UPDATE(acceptance_version) ON app.work_orders TO app_runtime;

COMMENT ON TABLE app.work_order_acceptance_assignments IS
 'Strictly append-only acceptance assignment history. Supersedes links preserve every historical assignment without updating prior rows.';
COMMENT ON TABLE app.work_order_acceptance_current IS
 'Single mutable pointer to the current acceptance assignment and its lifecycle state; assignment history remains immutable.';
COMMENT ON TABLE app.work_order_acceptance_decisions IS
 'Immutable final acceptance decisions. Each repair round has at most one decision and acceptance/rework transitions are transactionally coupled.';
COMMENT ON TABLE app.work_order_termination_requests IS
 'Audited special termination requests. A different authorized regional administrator must approve; active repair rounds cannot be terminated by this workflow.';

     AND decision_request_digest ~ '^[0-9a-f]{64}
 )
);
CREATE UNIQUE INDEX uq_work_order_termination_pending
 ON app.work_order_termination_requests(work_order_id) WHERE status='PENDING';
CREATE UNIQUE INDEX uq_work_order_termination_decision_key
 ON app.work_order_termination_requests(decided_by,decision_idempotency_key)
 WHERE decision_idempotency_key IS NOT NULL;
CREATE INDEX ix_work_order_termination_history
 ON app.work_order_termination_requests(work_order_id,requested_at DESC,id);

-- Preserve every D4 event and add only the D5 lifecycle events.
ALTER TABLE app.work_order_events DROP CONSTRAINT ck_work_order_events_event_code;
ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED',
   'REPAIR_ROUND_STARTED','ARRIVAL_CONFIRMED','REPAIR_RECORD_ADDED','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNEE_CHANGED','WORK_ORDER_ACCEPTED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_APPROVED','WORK_ORDER_TERMINATION_REJECTED'
  ));

-- Preserve all D4 notification codes, including V17's REPAIR_SUBMITTED.
ALTER TABLE app.user_notifications DROP CONSTRAINT ck_user_notifications_notification_code;
ALTER TABLE app.user_notifications
 ADD CONSTRAINT ck_user_notifications_notification_code CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNED','ACCEPTANCE_COMPLETED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_DECIDED'
  ));

CREATE FUNCTION app.validate_work_order_acceptance_assignment_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_insert$
DECLARE
 order_region BIGINT; order_status VARCHAR(32); expected_no INTEGER;
 current_assignment_id BIGINT; current_status VARCHAR(16);
BEGIN
 SELECT region_id_snapshot,status INTO order_region,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(assignment_no),0)+1 INTO expected_no
 FROM app.work_order_acceptance_assignments WHERE work_order_id=NEW.work_order_id;
 SELECT assignment_id,status INTO current_assignment_id,current_status
 FROM app.work_order_acceptance_current WHERE work_order_id=NEW.work_order_id FOR UPDATE;
 IF order_region IS NULL OR order_status IN ('CLOSED','CANCELLED','TERMINATED')
    OR NEW.assignment_no<>expected_no THEN
   RAISE EXCEPTION 'An acceptance assignment requires an open order and the next unique assignment number';
 END IF;
 IF current_assignment_id IS NULL THEN
   IF NEW.assignment_no<>1 OR NEW.supersedes_assignment_id IS NOT NULL THEN
     RAISE EXCEPTION 'The first acceptance assignment cannot supersede a previous assignment';
   END IF;
 ELSE
   IF NEW.supersedes_assignment_id IS DISTINCT FROM current_assignment_id
      OR current_status NOT IN ('ACTIVE','INACTIVE') THEN
     RAISE EXCEPTION 'A replacement must supersede the current unresolved assignment';
   END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id) THEN
   RAISE EXCEPTION 'The acceptance user must be active, cover the service region and have no repair-role conflict';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.assigned_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.assigned_by AND a.region_id=order_region
        AND (
          (NEW.supersedes_assignment_id IS NULL
            AND p.permission_code IN ('WORK_ORDER_CREATE','WORK_ORDER_DISPATCH','WORK_ORDER_ACCEPTANCE_MANAGE'))
          OR (NEW.supersedes_assignment_id IS NOT NULL
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
        )
    ) THEN
   RAISE EXCEPTION 'Acceptance assignment requires an active administrator with regional authority';
 END IF;
 RETURN NEW;
END $d5_acceptance_assignment_insert$;
CREATE TRIGGER work_order_acceptance_assignment_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_assignment_insert();

-- Assignment rows are genuinely append-only. Lifecycle state lives in the current pointer.
CREATE FUNCTION app.protect_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_update$
BEGIN
 RAISE EXCEPTION 'Acceptance assignment history is append-only';
END $d5_acceptance_assignment_update$;
CREATE TRIGGER work_order_acceptance_assignment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_assignment();

CREATE FUNCTION app.create_initial_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_bootstrap$
DECLARE assignment_id BIGINT;
BEGIN
 INSERT INTO app.work_order_acceptance_assignments(
   work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,supersedes_assignment_id,
   idempotency_key,request_digest
 ) VALUES (
   NEW.id,1,NEW.current_acceptance_user_id,NEW.created_by,
   '工单创建时的初始验收指派',NULL,'initial:'||NEW.id::text,repeat('0',64)
 ) RETURNING id INTO assignment_id;
 INSERT INTO app.work_order_acceptance_current(
   work_order_id,assignment_id,status,updated_by
 ) VALUES (NEW.id,assignment_id,'ACTIVE',NEW.created_by);
 RETURN NEW;
END $d5_acceptance_assignment_bootstrap$;
CREATE TRIGGER work_order_acceptance_assignment_bootstrap
 AFTER INSERT ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.create_initial_work_order_acceptance_assignment();

CREATE FUNCTION app.require_work_order_acceptance_assignment_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_event$
BEGIN
 IF NEW.supersedes_assignment_id IS NULL THEN
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='WORK_ORDER_CREATED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'acceptanceUserId'=NEW.acceptor_user_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'An initial acceptance assignment requires its work-order creation event';
   END IF;
 ELSE
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'previousAssignmentId'=NEW.supersedes_assignment_id::text
       AND e.details->>'newAcceptorUserId'=NEW.acceptor_user_id::text
       AND e.details->>'assignmentNo'=NEW.assignment_no::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'A replacement acceptance assignment requires a matching audited event';
   END IF;
 END IF;
 RETURN NULL;
END $d5_acceptance_assignment_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_assignment_event_required
 AFTER INSERT ON app.work_order_acceptance_assignments
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_assignment_event();

CREATE FUNCTION app.protect_work_order_acceptance_current()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'The current acceptance pointer cannot be deleted'; END IF;
 IF TG_OP='INSERT' THEN
   IF NEW.status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_assignments a
     WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
       AND a.assignment_no=1 AND a.supersedes_assignment_id IS NULL
       AND a.assigned_by=NEW.updated_by
   ) THEN
     RAISE EXCEPTION 'The initial current acceptance pointer must reference its first assignment';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.updated_at<OLD.updated_at OR NEW.updated_by IS NULL THEN
   RAISE EXCEPTION 'Current acceptance pointer identity is protected';
 END IF;
 IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id THEN
   IF OLD.status NOT IN ('ACTIVE','INACTIVE') OR NEW.status<>'ACTIVE'
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_acceptance_assignments a
        JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
        WHERE a.id=NEW.assignment_id AND a.work_order_id=OLD.work_order_id
          AND a.supersedes_assignment_id=OLD.assignment_id
          AND a.assigned_by=NEW.updated_by
          AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.actor_id=NEW.updated_by
          AND e.details->>'previousAssignmentId'=OLD.assignment_id::text
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Changing the current acceptance user requires a matching replacement assignment and event';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.status='RESOLVED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_acceptance_decisions d
   WHERE d.work_order_id=OLD.work_order_id AND d.acceptance_assignment_id=OLD.assignment_id
     AND d.decision='ACCEPT' AND d.acceptor_user_id=NEW.updated_by
 ) THEN
   RETURN NEW;
 END IF;
 IF NEW.status='CANCELLED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_termination_requests t
   JOIN app.work_order_events e ON e.work_order_id=t.work_order_id
   WHERE t.work_order_id=OLD.work_order_id AND t.status='APPROVED'
     AND t.decided_by=NEW.updated_by AND t.decided_at>=transaction_timestamp()
     AND e.event_code='WORK_ORDER_TERMINATION_APPROVED' AND e.actor_id=NEW.updated_by
     AND e.details->>'terminationRequestId'=t.id::text
     AND e.details->>'acceptanceAssignmentId'=OLD.assignment_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Current acceptance state may only be replaced, resolved or cancelled by its audited workflow';
END $d5_acceptance_current_update$;
CREATE TRIGGER work_order_acceptance_current_update_guard
 BEFORE INSERT OR UPDATE OR DELETE ON app.work_order_acceptance_current
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_current();

CREATE FUNCTION app.require_work_order_acceptance_current_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_event$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_acceptance_assignments a
   JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
   WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
     AND e.event_code='WORK_ORDER_CREATED' AND e.actor_id=NEW.updated_by
     AND e.details->>'acceptanceUserId'=a.acceptor_user_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Initial current acceptance pointer requires the work-order creation event';
 END IF;
 RETURN NULL;
END $d5_acceptance_current_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_current_event_required
 AFTER INSERT ON app.work_order_acceptance_current
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_current_event();

CREATE FUNCTION app.validate_work_order_acceptance_decision_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_insert$
DECLARE order_status VARCHAR(32); order_version BIGINT; order_region BIGINT;
        round_status VARCHAR(24); round_technician BIGINT; latest_round BIGINT;
        item_count INTEGER; distinct_count INTEGER; required_event VARCHAR(40);
BEGIN
 SELECT status,row_version,region_id_snapshot INTO order_status,order_version,order_region
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,technician_user_id INTO round_status,round_technician
 FROM app.work_order_repair_rounds
 WHERE id=NEW.repair_round_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT id INTO latest_round FROM app.work_order_repair_rounds
 WHERE work_order_id=NEW.work_order_id ORDER BY round_no DESC,id DESC LIMIT 1;
 required_event:=CASE NEW.decision
   WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
   WHEN 'REJECT' THEN 'WORK_ORDER_REWORK_REQUIRED'
   ELSE NULL END;
 IF order_status<>'PENDING_ACCEPTANCE' OR order_version<>NEW.work_order_row_version
    OR round_status<>'SUBMITTED' OR latest_round IS DISTINCT FROM NEW.repair_round_id
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.work_order_id=NEW.work_order_id
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_acceptance_current c
      JOIN app.work_order_acceptance_assignments a
        ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
      WHERE c.work_order_id=NEW.work_order_id AND c.assignment_id=NEW.acceptance_assignment_id
        AND c.status='ACTIVE' AND a.acceptor_user_id=NEW.acceptor_user_id
    )
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id)
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR required_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=NEW.work_order_id AND e.event_code=required_event
        AND e.actor_id=NEW.acceptor_user_id
        AND e.details->>'repairRoundId'=NEW.repair_round_id::text
        AND e.details->>'acceptanceAssignmentId'=NEW.acceptance_assignment_id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Acceptance decision requires the current assigned, conflict-free acceptor and latest submitted repair round';
 END IF;

 SELECT count(*) INTO item_count FROM app.work_order_acceptance_check_items WHERE active;
 IF item_count=0 OR NEW.checks IS NULL OR jsonb_typeof(NEW.checks)<>'array'
    OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active acceptance checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT item.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS item(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_acceptance_check_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'result','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'result'='NOT_APPLICABLE')
      OR (submitted.value->>'result' IN ('FAIL','NOT_APPLICABLE')
          AND length(btrim(COALESCE(submitted.value->>'note','')))=0)
 ) THEN
   RAISE EXCEPTION 'Acceptance checklist contains invalid outcomes or missing explanations';
 END IF;
 IF NEW.decision='ACCEPT' AND EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A failed acceptance check cannot be accepted';
 END IF;
 IF NEW.decision='REJECT' AND NOT EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A rejected acceptance decision requires at least one failed check';
 END IF;
 RETURN NEW;
END $d5_acceptance_decision_insert$;
CREATE TRIGGER work_order_acceptance_decision_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_decision_insert();

CREATE FUNCTION app.protect_work_order_acceptance_decision()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_update$
BEGIN
 RAISE EXCEPTION 'Acceptance decisions are immutable';
END $d5_acceptance_decision_update$;
CREATE TRIGGER work_order_acceptance_decision_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_decision();

CREATE FUNCTION app.validate_work_order_termination_request_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_insert$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
BEGIN
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR order_version<>NEW.requested_work_order_row_version
    OR order_status<>NEW.requested_work_order_status
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS')
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.requested_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.requested_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    ) THEN
   RAISE EXCEPTION 'Termination request requires an authorized administrator and a safely stoppable work order';
 END IF;
 RETURN NEW;
END $d5_termination_insert$;
CREATE TRIGGER work_order_termination_request_insert_guard
 BEFORE INSERT ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_termination_request_insert();

CREATE FUNCTION app.protect_work_order_termination_request()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_update$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
        expected_event VARCHAR(40);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Termination request history is retained'; END IF;
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=OLD.work_order_id FOR UPDATE;
 expected_event:=CASE NEW.status
   WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
   WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
   ELSE NULL END;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
    OR NEW.requested_at IS DISTINCT FROM OLD.requested_at
    OR NEW.requested_work_order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR NEW.requested_work_order_row_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.evidence_description IS DISTINCT FROM OLD.evidence_description
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING' OR NEW.status NOT IN ('APPROVED','REJECTED')
    OR order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR order_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR (NEW.status='APPROVED' AND EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=OLD.work_order_id AND status='IN_PROGRESS'))
    OR NEW.decided_by IS NULL OR NEW.decided_by=OLD.requested_by
    OR NEW.decided_at IS NULL OR NEW.decision_reason IS NULL
    OR length(btrim(NEW.decision_reason))=0
    OR NEW.decision_idempotency_key IS NULL OR NEW.decision_request_digest IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.decided_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.decided_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    )
    OR expected_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code=expected_event
        AND e.actor_id=NEW.decided_by AND e.details->>'terminationRequestId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Termination request may receive one authorized, independently approved decision only';
 END IF;
 RETURN NEW;
END $d5_termination_update$;
CREATE TRIGGER work_order_termination_request_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_termination_request();

CREATE FUNCTION app.require_work_order_termination_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_event$
DECLARE expected_event VARCHAR(40); expected_actor BIGINT;
BEGIN
 IF TG_OP='INSERT' THEN
   expected_event:='WORK_ORDER_TERMINATION_REQUESTED';
   expected_actor:=NEW.requested_by;
 ELSE
   expected_event:=CASE NEW.status
     WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
     WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
     ELSE NULL END;
   expected_actor:=NEW.decided_by;
 END IF;
 IF expected_event IS NULL OR NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code=expected_event
     AND e.actor_id=expected_actor AND e.details->>'terminationRequestId'=NEW.id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Termination request changes require a matching append-only event';
 END IF;
 RETURN NULL;
END $d5_termination_event$;
CREATE CONSTRAINT TRIGGER work_order_termination_event_required
 AFTER INSERT OR UPDATE ON app.work_order_termination_requests
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_termination_event();

-- D5 extends the existing D4 round guard. A submitted round may be finalized once only
-- when a matching immutable acceptance decision and event already exist.
CREATE OR REPLACE FUNCTION app.protect_work_order_repair_round()
RETURNS trigger LANGUAGE plpgsql AS $d5_repair_round_update$
DECLARE expected_decision VARCHAR(12);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair round history is retained'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.round_no IS DISTINCT FROM OLD.round_no
    OR NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
    OR NEW.technician_user_id IS DISTINCT FROM OLD.technician_user_id
    OR NEW.started_at IS DISTINCT FROM OLD.started_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1 THEN
   RAISE EXCEPTION 'Repair round identity and history are protected';
 END IF;
 IF OLD.status='IN_PROGRESS' AND NEW.status='SUBMITTED'
    AND NEW.submitted_at IS NOT NULL
    AND EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    AND EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RETURN NEW;
 END IF;
 IF OLD.status='SUBMITTED' AND NEW.status IN ('ACCEPTED','REWORK_REQUIRED')
    AND NEW.submitted_at IS NOT DISTINCT FROM OLD.submitted_at THEN
   expected_decision:=CASE NEW.status
     WHEN 'ACCEPTED' THEN 'ACCEPT'
     WHEN 'REWORK_REQUIRED' THEN 'REJECT'
     ELSE NULL END;
   IF expected_decision IS NOT NULL AND EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.repair_round_id=OLD.id AND d.work_order_id=OLD.work_order_id
       AND d.decision=expected_decision
       AND e.event_code=CASE expected_decision
         WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
         ELSE 'WORK_ORDER_REWORK_REQUIRED' END
       AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=OLD.id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RETURN NEW;
   END IF;
 END IF;
 RAISE EXCEPTION 'Repair round finalization requires one matching immutable acceptance decision';
END $d5_repair_round_update$;

-- Preserve every D4 work-order transition branch and add D5's audited transitions.
CREATE OR REPLACE FUNCTION app.validate_work_order_update()
RETURNS trigger LANGUAGE plpgsql AS $d5_work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
 acceptance_decision_id BIGINT;
 acceptance_assignment_id BIGINT;
 termination_request_id BIGINT;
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
    OR NEW.acceptance_version<OLD.acceptance_version
    OR NEW.acceptance_version>OLD.acceptance_version+1
    OR NEW.updated_at<OLD.updated_at THEN
   RAISE EXCEPTION 'Work-order identity, snapshots and versions are protected';
 END IF;

 IF NEW.priority IS DISTINCT FROM OLD.priority THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NEW.acceptance_version IS DISTINCT FROM OLD.acceptance_version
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

 IF NEW.acceptance_version=OLD.acceptance_version+1 THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.priority IS DISTINCT FROM OLD.priority
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_events e
        JOIN app.work_order_acceptance_current c
          ON c.work_order_id=e.work_order_id AND c.status='ACTIVE'
        JOIN app.work_order_acceptance_assignments a
          ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
        WHERE e.work_order_id=OLD.id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
          AND e.actor_id=a.assigned_by
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Acceptance assignment changes require an audited active assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='DISPATCHED' AND NEW.current_technician_user_id IS NOT NULL
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','REWORKING') THEN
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

 IF NEW.status='IN_PROGRESS' AND OLD.status='DISPATCHED'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='IN_PROGRESS' ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_ROUND_STARTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Starting repair requires a current repair round and matching event';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='PENDING_ACCEPTANCE' AND OLD.status='IN_PROGRESS'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='SUBMITTED' AND submitted_at>=transaction_timestamp()
   ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_repair_submissions s
     WHERE s.repair_round_id=repair_round_id AND s.work_order_id=OLD.id
       AND s.technician_user_id=NEW.current_technician_user_id
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_SUBMITTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Repair submission and event are required before entering pending acceptance';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status IN ('CLOSED','REWORKING') AND OLD.status='PENDING_ACCEPTANCE'
    AND NEW.current_technician_user_id IS NOT DISTINCT FROM OLD.current_technician_user_id THEN
   SELECT d.id,d.acceptance_assignment_id INTO acceptance_decision_id,acceptance_assignment_id
   FROM app.work_order_acceptance_decisions d
   JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
   WHERE d.work_order_id=OLD.id
     AND r.status=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPTED' ELSE 'REWORK_REQUIRED' END
     AND d.decision=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPT' ELSE 'REJECT' END
   ORDER BY r.round_no DESC LIMIT 1;
   required_event:=CASE NEW.status
     WHEN 'CLOSED' THEN 'WORK_ORDER_ACCEPTED'
     WHEN 'REWORKING' THEN 'WORK_ORDER_REWORK_REQUIRED'
     ELSE NULL END;
   IF acceptance_decision_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.id=acceptance_decision_id AND d.acceptance_assignment_id=acceptance_assignment_id
       AND e.event_code=required_event AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=d.repair_round_id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Closing or returning a work order requires a matching final acceptance decision and event';
   END IF;
   IF NEW.status='CLOSED' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='RESOLVED'
   ) THEN
     RAISE EXCEPTION 'An accepted work order must resolve its current acceptance assignment';
   END IF;
   IF NEW.status='REWORKING' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) THEN
     RAISE EXCEPTION 'A rework order must retain its current active acceptance assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='TERMINATED'
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    AND NEW.current_technician_user_id IS NULL THEN
   SELECT id INTO termination_request_id
   FROM app.work_order_termination_requests
   WHERE work_order_id=OLD.id AND status='APPROVED'
     AND decided_at>=transaction_timestamp()
   ORDER BY decided_at DESC,id DESC LIMIT 1;
   IF termination_request_id IS NULL OR EXISTS(
     SELECT 1 FROM app.work_order_assignments
     WHERE work_order_id=OLD.id AND status IN ('PENDING_RESPONSE','ACCEPTED')
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_repair_rounds
     WHERE work_order_id=OLD.id AND status='IN_PROGRESS'
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='WORK_ORDER_TERMINATION_APPROVED'
       AND e.details->>'terminationRequestId'=termination_request_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Termination requires independent approval and closure of active dispatch and acceptance assignments';
   END IF;
   RETURN NEW;
 END IF;

 RAISE EXCEPTION 'Only audited D3/D4/D5 work-order transitions are permitted';
END $d5_work_order_update$;

-- Runtime may append history and close only the explicitly permitted state columns.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_assignments FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_assignments TO app_runtime;
GRANT INSERT (work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,
 supersedes_assignment_id,idempotency_key,request_digest)
 ON app.work_order_acceptance_assignments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_assignments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_current FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_current TO app_runtime;
GRANT INSERT (work_order_id,assignment_id,status,updated_by)
 ON app.work_order_acceptance_current TO app_runtime;
GRANT UPDATE (assignment_id,status,updated_by,updated_at)
 ON app.work_order_acceptance_current TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_decisions FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_decisions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,acceptance_assignment_id,acceptor_user_id,decision,
 opinion,rejection_reason,checks,work_order_row_version,idempotency_key,request_digest)
 ON app.work_order_acceptance_decisions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_decisions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_termination_requests FROM app_runtime;
GRANT SELECT ON app.work_order_termination_requests TO app_runtime;
GRANT INSERT (work_order_id,requested_by,requested_work_order_status,requested_work_order_row_version,
 reason,evidence_description,idempotency_key,request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT UPDATE (status,decided_by,decided_at,decision_reason,decision_idempotency_key,decision_request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_termination_requests_id_seq TO app_runtime;

GRANT SELECT ON app.work_order_acceptance_check_items TO app_runtime;
GRANT UPDATE(acceptance_version) ON app.work_orders TO app_runtime;

COMMENT ON TABLE app.work_order_acceptance_assignments IS
 'Strictly append-only acceptance assignment history. Supersedes links preserve every historical assignment without updating prior rows.';
COMMENT ON TABLE app.work_order_acceptance_current IS
 'Single mutable pointer to the current acceptance assignment and its lifecycle state; assignment history remains immutable.';
COMMENT ON TABLE app.work_order_acceptance_decisions IS
 'Immutable final acceptance decisions. Each repair round has at most one decision and acceptance/rework transitions are transactionally coupled.';
COMMENT ON TABLE app.work_order_termination_requests IS
 'Audited special termination requests. A different authorized regional administrator must approve; active repair rounds cannot be terminated by this workflow.';
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_termination_request UNIQUE(requested_by,idempotency_key),
 CONSTRAINT ck_work_order_termination_decision CHECK(
   (status='PENDING' AND decided_by IS NULL AND decided_at IS NULL AND decision_reason IS NULL
     AND decision_idempotency_key IS NULL AND decision_request_digest IS NULL)
   OR
   (status IN ('APPROVED','REJECTED') AND decided_by IS NOT NULL AND decided_at IS NOT NULL
     AND decision_reason IS NOT NULL AND length(btrim(decision_reason))>0
     AND decision_idempotency_key ~ '^[A-Za-z0-9._:-]{8,64}$'
     AND decision_request_digest ~ '^[0-9a-f]{64}$'
     AND decided_by<>requested_by)
 )
);
CREATE UNIQUE INDEX uq_work_order_termination_pending
 ON app.work_order_termination_requests(work_order_id) WHERE status='PENDING';
CREATE UNIQUE INDEX uq_work_order_termination_decision_key
 ON app.work_order_termination_requests(decided_by,decision_idempotency_key)
 WHERE decision_idempotency_key IS NOT NULL;
CREATE INDEX ix_work_order_termination_history
 ON app.work_order_termination_requests(work_order_id,requested_at DESC,id);

-- Preserve every D4 event and add only the D5 lifecycle events.
ALTER TABLE app.work_order_events DROP CONSTRAINT ck_work_order_events_event_code;
ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED',
   'REPAIR_ROUND_STARTED','ARRIVAL_CONFIRMED','REPAIR_RECORD_ADDED','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNEE_CHANGED','WORK_ORDER_ACCEPTED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_APPROVED','WORK_ORDER_TERMINATION_REJECTED'
  ));

-- Preserve all D4 notification codes, including V17's REPAIR_SUBMITTED.
ALTER TABLE app.user_notifications DROP CONSTRAINT ck_user_notifications_notification_code;
ALTER TABLE app.user_notifications
 ADD CONSTRAINT ck_user_notifications_notification_code CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNED','ACCEPTANCE_COMPLETED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_DECIDED'
  ));

CREATE FUNCTION app.validate_work_order_acceptance_assignment_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_insert$
DECLARE
 order_region BIGINT; order_status VARCHAR(32); expected_no INTEGER;
 current_assignment_id BIGINT; current_status VARCHAR(16);
BEGIN
 SELECT region_id_snapshot,status INTO order_region,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(assignment_no),0)+1 INTO expected_no
 FROM app.work_order_acceptance_assignments WHERE work_order_id=NEW.work_order_id;
 SELECT assignment_id,status INTO current_assignment_id,current_status
 FROM app.work_order_acceptance_current WHERE work_order_id=NEW.work_order_id FOR UPDATE;
 IF order_region IS NULL OR order_status IN ('CLOSED','CANCELLED','TERMINATED')
    OR NEW.assignment_no<>expected_no THEN
   RAISE EXCEPTION 'An acceptance assignment requires an open order and the next unique assignment number';
 END IF;
 IF current_assignment_id IS NULL THEN
   IF NEW.assignment_no<>1 OR NEW.supersedes_assignment_id IS NOT NULL THEN
     RAISE EXCEPTION 'The first acceptance assignment cannot supersede a previous assignment';
   END IF;
 ELSE
   IF NEW.supersedes_assignment_id IS DISTINCT FROM current_assignment_id
      OR current_status NOT IN ('ACTIVE','INACTIVE') THEN
     RAISE EXCEPTION 'A replacement must supersede the current unresolved assignment';
   END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id) THEN
   RAISE EXCEPTION 'The acceptance user must be active, cover the service region and have no repair-role conflict';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.assigned_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.assigned_by AND a.region_id=order_region
        AND (
          (NEW.supersedes_assignment_id IS NULL
            AND p.permission_code IN ('WORK_ORDER_CREATE','WORK_ORDER_DISPATCH','WORK_ORDER_ACCEPTANCE_MANAGE'))
          OR (NEW.supersedes_assignment_id IS NOT NULL
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
        )
    ) THEN
   RAISE EXCEPTION 'Acceptance assignment requires an active administrator with regional authority';
 END IF;
 RETURN NEW;
END $d5_acceptance_assignment_insert$;
CREATE TRIGGER work_order_acceptance_assignment_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_assignment_insert();

-- Assignment rows are genuinely append-only. Lifecycle state lives in the current pointer.
CREATE FUNCTION app.protect_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_update$
BEGIN
 RAISE EXCEPTION 'Acceptance assignment history is append-only';
END $d5_acceptance_assignment_update$;
CREATE TRIGGER work_order_acceptance_assignment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_assignment();

CREATE FUNCTION app.create_initial_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_bootstrap$
DECLARE assignment_id BIGINT;
BEGIN
 INSERT INTO app.work_order_acceptance_assignments(
   work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,supersedes_assignment_id,
   idempotency_key,request_digest
 ) VALUES (
   NEW.id,1,NEW.current_acceptance_user_id,NEW.created_by,
   '工单创建时的初始验收指派',NULL,'initial:'||NEW.id::text,repeat('0',64)
 ) RETURNING id INTO assignment_id;
 INSERT INTO app.work_order_acceptance_current(
   work_order_id,assignment_id,status,updated_by
 ) VALUES (NEW.id,assignment_id,'ACTIVE',NEW.created_by);
 RETURN NEW;
END $d5_acceptance_assignment_bootstrap$;
CREATE TRIGGER work_order_acceptance_assignment_bootstrap
 AFTER INSERT ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.create_initial_work_order_acceptance_assignment();

CREATE FUNCTION app.require_work_order_acceptance_assignment_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_event$
BEGIN
 IF NEW.supersedes_assignment_id IS NULL THEN
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='WORK_ORDER_CREATED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'acceptanceUserId'=NEW.acceptor_user_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'An initial acceptance assignment requires its work-order creation event';
   END IF;
 ELSE
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'previousAssignmentId'=NEW.supersedes_assignment_id::text
       AND e.details->>'newAcceptorUserId'=NEW.acceptor_user_id::text
       AND e.details->>'assignmentNo'=NEW.assignment_no::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'A replacement acceptance assignment requires a matching audited event';
   END IF;
 END IF;
 RETURN NULL;
END $d5_acceptance_assignment_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_assignment_event_required
 AFTER INSERT ON app.work_order_acceptance_assignments
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_assignment_event();

CREATE FUNCTION app.protect_work_order_acceptance_current()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'The current acceptance pointer cannot be deleted'; END IF;
 IF TG_OP='INSERT' THEN
   IF NEW.status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_assignments a
     WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
       AND a.assignment_no=1 AND a.supersedes_assignment_id IS NULL
       AND a.assigned_by=NEW.updated_by
   ) THEN
     RAISE EXCEPTION 'The initial current acceptance pointer must reference its first assignment';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.updated_at<OLD.updated_at OR NEW.updated_by IS NULL THEN
   RAISE EXCEPTION 'Current acceptance pointer identity is protected';
 END IF;
 IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id THEN
   IF OLD.status NOT IN ('ACTIVE','INACTIVE') OR NEW.status<>'ACTIVE'
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_acceptance_assignments a
        JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
        WHERE a.id=NEW.assignment_id AND a.work_order_id=OLD.work_order_id
          AND a.supersedes_assignment_id=OLD.assignment_id
          AND a.assigned_by=NEW.updated_by
          AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.actor_id=NEW.updated_by
          AND e.details->>'previousAssignmentId'=OLD.assignment_id::text
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Changing the current acceptance user requires a matching replacement assignment and event';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.status='RESOLVED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_acceptance_decisions d
   WHERE d.work_order_id=OLD.work_order_id AND d.acceptance_assignment_id=OLD.assignment_id
     AND d.decision='ACCEPT' AND d.acceptor_user_id=NEW.updated_by
 ) THEN
   RETURN NEW;
 END IF;
 IF NEW.status='CANCELLED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_termination_requests t
   JOIN app.work_order_events e ON e.work_order_id=t.work_order_id
   WHERE t.work_order_id=OLD.work_order_id AND t.status='APPROVED'
     AND t.decided_by=NEW.updated_by AND t.decided_at>=transaction_timestamp()
     AND e.event_code='WORK_ORDER_TERMINATION_APPROVED' AND e.actor_id=NEW.updated_by
     AND e.details->>'terminationRequestId'=t.id::text
     AND e.details->>'acceptanceAssignmentId'=OLD.assignment_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Current acceptance state may only be replaced, resolved or cancelled by its audited workflow';
END $d5_acceptance_current_update$;
CREATE TRIGGER work_order_acceptance_current_update_guard
 BEFORE INSERT OR UPDATE OR DELETE ON app.work_order_acceptance_current
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_current();

CREATE FUNCTION app.require_work_order_acceptance_current_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_event$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_acceptance_assignments a
   JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
   WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
     AND e.event_code='WORK_ORDER_CREATED' AND e.actor_id=NEW.updated_by
     AND e.details->>'acceptanceUserId'=a.acceptor_user_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Initial current acceptance pointer requires the work-order creation event';
 END IF;
 RETURN NULL;
END $d5_acceptance_current_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_current_event_required
 AFTER INSERT ON app.work_order_acceptance_current
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_current_event();

CREATE FUNCTION app.validate_work_order_acceptance_decision_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_insert$
DECLARE order_status VARCHAR(32); order_version BIGINT; order_region BIGINT;
        round_status VARCHAR(24); round_technician BIGINT; latest_round BIGINT;
        item_count INTEGER; distinct_count INTEGER; required_event VARCHAR(40);
BEGIN
 SELECT status,row_version,region_id_snapshot INTO order_status,order_version,order_region
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,technician_user_id INTO round_status,round_technician
 FROM app.work_order_repair_rounds
 WHERE id=NEW.repair_round_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT id INTO latest_round FROM app.work_order_repair_rounds
 WHERE work_order_id=NEW.work_order_id ORDER BY round_no DESC,id DESC LIMIT 1;
 required_event:=CASE NEW.decision
   WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
   WHEN 'REJECT' THEN 'WORK_ORDER_REWORK_REQUIRED'
   ELSE NULL END;
 IF order_status<>'PENDING_ACCEPTANCE' OR order_version<>NEW.work_order_row_version
    OR round_status<>'SUBMITTED' OR latest_round IS DISTINCT FROM NEW.repair_round_id
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.work_order_id=NEW.work_order_id
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_acceptance_current c
      JOIN app.work_order_acceptance_assignments a
        ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
      WHERE c.work_order_id=NEW.work_order_id AND c.assignment_id=NEW.acceptance_assignment_id
        AND c.status='ACTIVE' AND a.acceptor_user_id=NEW.acceptor_user_id
    )
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id)
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR required_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=NEW.work_order_id AND e.event_code=required_event
        AND e.actor_id=NEW.acceptor_user_id
        AND e.details->>'repairRoundId'=NEW.repair_round_id::text
        AND e.details->>'acceptanceAssignmentId'=NEW.acceptance_assignment_id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Acceptance decision requires the current assigned, conflict-free acceptor and latest submitted repair round';
 END IF;

 SELECT count(*) INTO item_count FROM app.work_order_acceptance_check_items WHERE active;
 IF item_count=0 OR NEW.checks IS NULL OR jsonb_typeof(NEW.checks)<>'array'
    OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active acceptance checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT item.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS item(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_acceptance_check_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'result','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'result'='NOT_APPLICABLE')
      OR (submitted.value->>'result' IN ('FAIL','NOT_APPLICABLE')
          AND length(btrim(COALESCE(submitted.value->>'note','')))=0)
 ) THEN
   RAISE EXCEPTION 'Acceptance checklist contains invalid outcomes or missing explanations';
 END IF;
 IF NEW.decision='ACCEPT' AND EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A failed acceptance check cannot be accepted';
 END IF;
 IF NEW.decision='REJECT' AND NOT EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A rejected acceptance decision requires at least one failed check';
 END IF;
 RETURN NEW;
END $d5_acceptance_decision_insert$;
CREATE TRIGGER work_order_acceptance_decision_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_decision_insert();

CREATE FUNCTION app.protect_work_order_acceptance_decision()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_update$
BEGIN
 RAISE EXCEPTION 'Acceptance decisions are immutable';
END $d5_acceptance_decision_update$;
CREATE TRIGGER work_order_acceptance_decision_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_decision();

CREATE FUNCTION app.validate_work_order_termination_request_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_insert$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
BEGIN
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR order_version<>NEW.requested_work_order_row_version
    OR order_status<>NEW.requested_work_order_status
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS')
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.requested_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.requested_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    ) THEN
   RAISE EXCEPTION 'Termination request requires an authorized administrator and a safely stoppable work order';
 END IF;
 RETURN NEW;
END $d5_termination_insert$;
CREATE TRIGGER work_order_termination_request_insert_guard
 BEFORE INSERT ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_termination_request_insert();

CREATE FUNCTION app.protect_work_order_termination_request()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_update$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
        expected_event VARCHAR(40);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Termination request history is retained'; END IF;
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=OLD.work_order_id FOR UPDATE;
 expected_event:=CASE NEW.status
   WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
   WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
   ELSE NULL END;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
    OR NEW.requested_at IS DISTINCT FROM OLD.requested_at
    OR NEW.requested_work_order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR NEW.requested_work_order_row_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.evidence_description IS DISTINCT FROM OLD.evidence_description
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING' OR NEW.status NOT IN ('APPROVED','REJECTED')
    OR order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR order_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR (NEW.status='APPROVED' AND EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=OLD.work_order_id AND status='IN_PROGRESS'))
    OR NEW.decided_by IS NULL OR NEW.decided_by=OLD.requested_by
    OR NEW.decided_at IS NULL OR NEW.decision_reason IS NULL
    OR length(btrim(NEW.decision_reason))=0
    OR NEW.decision_idempotency_key IS NULL OR NEW.decision_request_digest IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.decided_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.decided_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    )
    OR expected_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code=expected_event
        AND e.actor_id=NEW.decided_by AND e.details->>'terminationRequestId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Termination request may receive one authorized, independently approved decision only';
 END IF;
 RETURN NEW;
END $d5_termination_update$;
CREATE TRIGGER work_order_termination_request_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_termination_request();

CREATE FUNCTION app.require_work_order_termination_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_event$
DECLARE expected_event VARCHAR(40); expected_actor BIGINT;
BEGIN
 IF TG_OP='INSERT' THEN
   expected_event:='WORK_ORDER_TERMINATION_REQUESTED';
   expected_actor:=NEW.requested_by;
 ELSE
   expected_event:=CASE NEW.status
     WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
     WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
     ELSE NULL END;
   expected_actor:=NEW.decided_by;
 END IF;
 IF expected_event IS NULL OR NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code=expected_event
     AND e.actor_id=expected_actor AND e.details->>'terminationRequestId'=NEW.id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Termination request changes require a matching append-only event';
 END IF;
 RETURN NULL;
END $d5_termination_event$;
CREATE CONSTRAINT TRIGGER work_order_termination_event_required
 AFTER INSERT OR UPDATE ON app.work_order_termination_requests
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_termination_event();

-- D5 extends the existing D4 round guard. A submitted round may be finalized once only
-- when a matching immutable acceptance decision and event already exist.
CREATE OR REPLACE FUNCTION app.protect_work_order_repair_round()
RETURNS trigger LANGUAGE plpgsql AS $d5_repair_round_update$
DECLARE expected_decision VARCHAR(12);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair round history is retained'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.round_no IS DISTINCT FROM OLD.round_no
    OR NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
    OR NEW.technician_user_id IS DISTINCT FROM OLD.technician_user_id
    OR NEW.started_at IS DISTINCT FROM OLD.started_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1 THEN
   RAISE EXCEPTION 'Repair round identity and history are protected';
 END IF;
 IF OLD.status='IN_PROGRESS' AND NEW.status='SUBMITTED'
    AND NEW.submitted_at IS NOT NULL
    AND EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    AND EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RETURN NEW;
 END IF;
 IF OLD.status='SUBMITTED' AND NEW.status IN ('ACCEPTED','REWORK_REQUIRED')
    AND NEW.submitted_at IS NOT DISTINCT FROM OLD.submitted_at THEN
   expected_decision:=CASE NEW.status
     WHEN 'ACCEPTED' THEN 'ACCEPT'
     WHEN 'REWORK_REQUIRED' THEN 'REJECT'
     ELSE NULL END;
   IF expected_decision IS NOT NULL AND EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.repair_round_id=OLD.id AND d.work_order_id=OLD.work_order_id
       AND d.decision=expected_decision
       AND e.event_code=CASE expected_decision
         WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
         ELSE 'WORK_ORDER_REWORK_REQUIRED' END
       AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=OLD.id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RETURN NEW;
   END IF;
 END IF;
 RAISE EXCEPTION 'Repair round finalization requires one matching immutable acceptance decision';
END $d5_repair_round_update$;

-- Preserve every D4 work-order transition branch and add D5's audited transitions.
CREATE OR REPLACE FUNCTION app.validate_work_order_update()
RETURNS trigger LANGUAGE plpgsql AS $d5_work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
 acceptance_decision_id BIGINT;
 acceptance_assignment_id BIGINT;
 termination_request_id BIGINT;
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
    OR NEW.acceptance_version<OLD.acceptance_version
    OR NEW.acceptance_version>OLD.acceptance_version+1
    OR NEW.updated_at<OLD.updated_at THEN
   RAISE EXCEPTION 'Work-order identity, snapshots and versions are protected';
 END IF;

 IF NEW.priority IS DISTINCT FROM OLD.priority THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NEW.acceptance_version IS DISTINCT FROM OLD.acceptance_version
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

 IF NEW.acceptance_version=OLD.acceptance_version+1 THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.priority IS DISTINCT FROM OLD.priority
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_events e
        JOIN app.work_order_acceptance_current c
          ON c.work_order_id=e.work_order_id AND c.status='ACTIVE'
        JOIN app.work_order_acceptance_assignments a
          ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
        WHERE e.work_order_id=OLD.id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
          AND e.actor_id=a.assigned_by
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Acceptance assignment changes require an audited active assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='DISPATCHED' AND NEW.current_technician_user_id IS NOT NULL
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','REWORKING') THEN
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

 IF NEW.status='IN_PROGRESS' AND OLD.status='DISPATCHED'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='IN_PROGRESS' ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_ROUND_STARTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Starting repair requires a current repair round and matching event';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='PENDING_ACCEPTANCE' AND OLD.status='IN_PROGRESS'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='SUBMITTED' AND submitted_at>=transaction_timestamp()
   ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_repair_submissions s
     WHERE s.repair_round_id=repair_round_id AND s.work_order_id=OLD.id
       AND s.technician_user_id=NEW.current_technician_user_id
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_SUBMITTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Repair submission and event are required before entering pending acceptance';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status IN ('CLOSED','REWORKING') AND OLD.status='PENDING_ACCEPTANCE'
    AND NEW.current_technician_user_id IS NOT DISTINCT FROM OLD.current_technician_user_id THEN
   SELECT d.id,d.acceptance_assignment_id INTO acceptance_decision_id,acceptance_assignment_id
   FROM app.work_order_acceptance_decisions d
   JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
   WHERE d.work_order_id=OLD.id
     AND r.status=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPTED' ELSE 'REWORK_REQUIRED' END
     AND d.decision=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPT' ELSE 'REJECT' END
   ORDER BY r.round_no DESC LIMIT 1;
   required_event:=CASE NEW.status
     WHEN 'CLOSED' THEN 'WORK_ORDER_ACCEPTED'
     WHEN 'REWORKING' THEN 'WORK_ORDER_REWORK_REQUIRED'
     ELSE NULL END;
   IF acceptance_decision_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.id=acceptance_decision_id AND d.acceptance_assignment_id=acceptance_assignment_id
       AND e.event_code=required_event AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=d.repair_round_id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Closing or returning a work order requires a matching final acceptance decision and event';
   END IF;
   IF NEW.status='CLOSED' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='RESOLVED'
   ) THEN
     RAISE EXCEPTION 'An accepted work order must resolve its current acceptance assignment';
   END IF;
   IF NEW.status='REWORKING' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) THEN
     RAISE EXCEPTION 'A rework order must retain its current active acceptance assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='TERMINATED'
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    AND NEW.current_technician_user_id IS NULL THEN
   SELECT id INTO termination_request_id
   FROM app.work_order_termination_requests
   WHERE work_order_id=OLD.id AND status='APPROVED'
     AND decided_at>=transaction_timestamp()
   ORDER BY decided_at DESC,id DESC LIMIT 1;
   IF termination_request_id IS NULL OR EXISTS(
     SELECT 1 FROM app.work_order_assignments
     WHERE work_order_id=OLD.id AND status IN ('PENDING_RESPONSE','ACCEPTED')
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_repair_rounds
     WHERE work_order_id=OLD.id AND status='IN_PROGRESS'
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='WORK_ORDER_TERMINATION_APPROVED'
       AND e.details->>'terminationRequestId'=termination_request_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Termination requires independent approval and closure of active dispatch and acceptance assignments';
   END IF;
   RETURN NEW;
 END IF;

 RAISE EXCEPTION 'Only audited D3/D4/D5 work-order transitions are permitted';
END $d5_work_order_update$;

-- Runtime may append history and close only the explicitly permitted state columns.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_assignments FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_assignments TO app_runtime;
GRANT INSERT (work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,
 supersedes_assignment_id,idempotency_key,request_digest)
 ON app.work_order_acceptance_assignments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_assignments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_current FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_current TO app_runtime;
GRANT INSERT (work_order_id,assignment_id,status,updated_by)
 ON app.work_order_acceptance_current TO app_runtime;
GRANT UPDATE (assignment_id,status,updated_by,updated_at)
 ON app.work_order_acceptance_current TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_decisions FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_decisions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,acceptance_assignment_id,acceptor_user_id,decision,
 opinion,rejection_reason,checks,work_order_row_version,idempotency_key,request_digest)
 ON app.work_order_acceptance_decisions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_decisions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_termination_requests FROM app_runtime;
GRANT SELECT ON app.work_order_termination_requests TO app_runtime;
GRANT INSERT (work_order_id,requested_by,requested_work_order_status,requested_work_order_row_version,
 reason,evidence_description,idempotency_key,request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT UPDATE (status,decided_by,decided_at,decision_reason,decision_idempotency_key,decision_request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_termination_requests_id_seq TO app_runtime;

GRANT SELECT ON app.work_order_acceptance_check_items TO app_runtime;
GRANT UPDATE(acceptance_version) ON app.work_orders TO app_runtime;

COMMENT ON TABLE app.work_order_acceptance_assignments IS
 'Strictly append-only acceptance assignment history. Supersedes links preserve every historical assignment without updating prior rows.';
COMMENT ON TABLE app.work_order_acceptance_current IS
 'Single mutable pointer to the current acceptance assignment and its lifecycle state; assignment history remains immutable.';
COMMENT ON TABLE app.work_order_acceptance_decisions IS
 'Immutable final acceptance decisions. Each repair round has at most one decision and acceptance/rework transitions are transactionally coupled.';
COMMENT ON TABLE app.work_order_termination_requests IS
 'Audited special termination requests. A different authorized regional administrator must approve; active repair rounds cannot be terminated by this workflow.';

     AND decided_work_order_status IS NOT NULL AND decided_work_order_row_version IS NOT NULL
     AND decided_by<>requested_by)
 )
);
CREATE UNIQUE INDEX uq_work_order_termination_pending
 ON app.work_order_termination_requests(work_order_id) WHERE status='PENDING';
CREATE UNIQUE INDEX uq_work_order_termination_decision_key
 ON app.work_order_termination_requests(decided_by,decision_idempotency_key)
 WHERE decision_idempotency_key IS NOT NULL;
CREATE INDEX ix_work_order_termination_history
 ON app.work_order_termination_requests(work_order_id,requested_at DESC,id);

-- Preserve every D4 event and add only the D5 lifecycle events.
ALTER TABLE app.work_order_events DROP CONSTRAINT ck_work_order_events_event_code;
ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED',
   'REPAIR_ROUND_STARTED','ARRIVAL_CONFIRMED','REPAIR_RECORD_ADDED','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNEE_CHANGED','WORK_ORDER_ACCEPTED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_APPROVED','WORK_ORDER_TERMINATION_REJECTED'
  ));

-- Preserve all D4 notification codes, including V17's REPAIR_SUBMITTED.
ALTER TABLE app.user_notifications DROP CONSTRAINT ck_user_notifications_notification_code;
ALTER TABLE app.user_notifications
 ADD CONSTRAINT ck_user_notifications_notification_code CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNED','ACCEPTANCE_COMPLETED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_DECIDED'
  ));

CREATE FUNCTION app.validate_work_order_acceptance_assignment_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_insert$
DECLARE
 order_region BIGINT; order_status VARCHAR(32); expected_no INTEGER;
 current_assignment_id BIGINT; current_status VARCHAR(16);
BEGIN
 SELECT region_id_snapshot,status INTO order_region,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(assignment_no),0)+1 INTO expected_no
 FROM app.work_order_acceptance_assignments WHERE work_order_id=NEW.work_order_id;
 SELECT assignment_id,status INTO current_assignment_id,current_status
 FROM app.work_order_acceptance_current WHERE work_order_id=NEW.work_order_id FOR UPDATE;
 IF order_region IS NULL OR order_status IN ('CLOSED','CANCELLED','TERMINATED')
    OR NEW.assignment_no<>expected_no THEN
   RAISE EXCEPTION 'An acceptance assignment requires an open order and the next unique assignment number';
 END IF;
 IF current_assignment_id IS NULL THEN
   IF NEW.assignment_no<>1 OR NEW.supersedes_assignment_id IS NOT NULL THEN
     RAISE EXCEPTION 'The first acceptance assignment cannot supersede a previous assignment';
   END IF;
 ELSE
   IF NEW.supersedes_assignment_id IS DISTINCT FROM current_assignment_id
      OR current_status NOT IN ('ACTIVE','INACTIVE') THEN
     RAISE EXCEPTION 'A replacement must supersede the current unresolved assignment';
   END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id) THEN
   RAISE EXCEPTION 'The acceptance user must be active, cover the service region and have no repair-role conflict';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.assigned_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.assigned_by AND a.region_id=order_region
        AND (
          (NEW.supersedes_assignment_id IS NULL
            AND p.permission_code IN ('WORK_ORDER_CREATE','WORK_ORDER_DISPATCH','WORK_ORDER_ACCEPTANCE_MANAGE'))
          OR (NEW.supersedes_assignment_id IS NOT NULL
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
        )
    ) THEN
   RAISE EXCEPTION 'Acceptance assignment requires an active administrator with regional authority';
 END IF;
 RETURN NEW;
END $d5_acceptance_assignment_insert$;
CREATE TRIGGER work_order_acceptance_assignment_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_assignment_insert();

-- Assignment rows are genuinely append-only. Lifecycle state lives in the current pointer.
CREATE FUNCTION app.protect_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_update$
BEGIN
 RAISE EXCEPTION 'Acceptance assignment history is append-only';
END $d5_acceptance_assignment_update$;
CREATE TRIGGER work_order_acceptance_assignment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_assignment();

CREATE FUNCTION app.create_initial_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_bootstrap$
DECLARE assignment_id BIGINT;
BEGIN
 INSERT INTO app.work_order_acceptance_assignments(
   work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,supersedes_assignment_id,
   idempotency_key,request_digest
 ) VALUES (
   NEW.id,1,NEW.current_acceptance_user_id,NEW.created_by,
   '工单创建时的初始验收指派',NULL,'initial:'||NEW.id::text,repeat('0',64)
 ) RETURNING id INTO assignment_id;
 INSERT INTO app.work_order_acceptance_current(
   work_order_id,assignment_id,status,updated_by
 ) VALUES (NEW.id,assignment_id,'ACTIVE',NEW.created_by);
 RETURN NEW;
END $d5_acceptance_assignment_bootstrap$;
CREATE TRIGGER work_order_acceptance_assignment_bootstrap
 AFTER INSERT ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.create_initial_work_order_acceptance_assignment();

CREATE FUNCTION app.require_work_order_acceptance_assignment_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_event$
BEGIN
 IF NEW.supersedes_assignment_id IS NULL THEN
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='WORK_ORDER_CREATED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'acceptanceUserId'=NEW.acceptor_user_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'An initial acceptance assignment requires its work-order creation event';
   END IF;
 ELSE
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'previousAssignmentId'=NEW.supersedes_assignment_id::text
       AND e.details->>'newAcceptorUserId'=NEW.acceptor_user_id::text
       AND e.details->>'assignmentNo'=NEW.assignment_no::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'A replacement acceptance assignment requires a matching audited event';
   END IF;
 END IF;
 RETURN NULL;
END $d5_acceptance_assignment_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_assignment_event_required
 AFTER INSERT ON app.work_order_acceptance_assignments
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_assignment_event();

CREATE FUNCTION app.protect_work_order_acceptance_current()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'The current acceptance pointer cannot be deleted'; END IF;
 IF TG_OP='INSERT' THEN
   IF NEW.status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_assignments a
     WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
       AND a.assignment_no=1 AND a.supersedes_assignment_id IS NULL
       AND a.assigned_by=NEW.updated_by
   ) THEN
     RAISE EXCEPTION 'The initial current acceptance pointer must reference its first assignment';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.updated_at<OLD.updated_at OR NEW.updated_by IS NULL THEN
   RAISE EXCEPTION 'Current acceptance pointer identity is protected';
 END IF;
 IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id THEN
   IF OLD.status NOT IN ('ACTIVE','INACTIVE') OR NEW.status<>'ACTIVE'
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_acceptance_assignments a
        JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
        WHERE a.id=NEW.assignment_id AND a.work_order_id=OLD.work_order_id
          AND a.supersedes_assignment_id=OLD.assignment_id
          AND a.assigned_by=NEW.updated_by
          AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.actor_id=NEW.updated_by
          AND e.details->>'previousAssignmentId'=OLD.assignment_id::text
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Changing the current acceptance user requires a matching replacement assignment and event';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.status='RESOLVED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_acceptance_decisions d
   WHERE d.work_order_id=OLD.work_order_id AND d.acceptance_assignment_id=OLD.assignment_id
     AND d.decision='ACCEPT' AND d.acceptor_user_id=NEW.updated_by
 ) THEN
   RETURN NEW;
 END IF;
 IF NEW.status='CANCELLED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_termination_requests t
   JOIN app.work_order_events e ON e.work_order_id=t.work_order_id
   WHERE t.work_order_id=OLD.work_order_id AND t.status='APPROVED'
     AND t.decided_by=NEW.updated_by AND t.decided_at>=transaction_timestamp()
     AND e.event_code='WORK_ORDER_TERMINATION_APPROVED' AND e.actor_id=NEW.updated_by
     AND e.details->>'terminationRequestId'=t.id::text
     AND e.details->>'acceptanceAssignmentId'=OLD.assignment_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Current acceptance state may only be replaced, resolved or cancelled by its audited workflow';
END $d5_acceptance_current_update$;
CREATE TRIGGER work_order_acceptance_current_update_guard
 BEFORE INSERT OR UPDATE OR DELETE ON app.work_order_acceptance_current
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_current();

CREATE FUNCTION app.require_work_order_acceptance_current_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_event$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_acceptance_assignments a
   JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
   WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
     AND e.event_code='WORK_ORDER_CREATED' AND e.actor_id=NEW.updated_by
     AND e.details->>'acceptanceUserId'=a.acceptor_user_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Initial current acceptance pointer requires the work-order creation event';
 END IF;
 RETURN NULL;
END $d5_acceptance_current_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_current_event_required
 AFTER INSERT ON app.work_order_acceptance_current
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_current_event();

CREATE FUNCTION app.validate_work_order_acceptance_decision_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_insert$
DECLARE order_status VARCHAR(32); order_version BIGINT; order_region BIGINT;
        round_status VARCHAR(24); round_technician BIGINT; latest_round BIGINT;
        item_count INTEGER; distinct_count INTEGER; required_event VARCHAR(40);
BEGIN
 SELECT status,row_version,region_id_snapshot INTO order_status,order_version,order_region
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,technician_user_id INTO round_status,round_technician
 FROM app.work_order_repair_rounds
 WHERE id=NEW.repair_round_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT id INTO latest_round FROM app.work_order_repair_rounds
 WHERE work_order_id=NEW.work_order_id ORDER BY round_no DESC,id DESC LIMIT 1;
 required_event:=CASE NEW.decision
   WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
   WHEN 'REJECT' THEN 'WORK_ORDER_REWORK_REQUIRED'
   ELSE NULL END;
 IF order_status<>'PENDING_ACCEPTANCE' OR order_version<>NEW.work_order_row_version
    OR round_status<>'SUBMITTED' OR latest_round IS DISTINCT FROM NEW.repair_round_id
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.work_order_id=NEW.work_order_id
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_acceptance_current c
      JOIN app.work_order_acceptance_assignments a
        ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
      WHERE c.work_order_id=NEW.work_order_id AND c.assignment_id=NEW.acceptance_assignment_id
        AND c.status='ACTIVE' AND a.acceptor_user_id=NEW.acceptor_user_id
    )
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id)
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR required_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=NEW.work_order_id AND e.event_code=required_event
        AND e.actor_id=NEW.acceptor_user_id
        AND e.details->>'repairRoundId'=NEW.repair_round_id::text
        AND e.details->>'acceptanceAssignmentId'=NEW.acceptance_assignment_id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Acceptance decision requires the current assigned, conflict-free acceptor and latest submitted repair round';
 END IF;

 SELECT count(*) INTO item_count FROM app.work_order_acceptance_check_items WHERE active;
 IF item_count=0 OR NEW.checks IS NULL OR jsonb_typeof(NEW.checks)<>'array'
    OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active acceptance checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT item.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS item(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_acceptance_check_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'result','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'result'='NOT_APPLICABLE')
      OR (submitted.value->>'result' IN ('FAIL','NOT_APPLICABLE')
          AND length(btrim(COALESCE(submitted.value->>'note','')))=0)
 ) THEN
   RAISE EXCEPTION 'Acceptance checklist contains invalid outcomes or missing explanations';
 END IF;
 IF NEW.decision='ACCEPT' AND EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A failed acceptance check cannot be accepted';
 END IF;
 IF NEW.decision='REJECT' AND NOT EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A rejected acceptance decision requires at least one failed check';
 END IF;
 RETURN NEW;
END $d5_acceptance_decision_insert$;
CREATE TRIGGER work_order_acceptance_decision_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_decision_insert();

CREATE FUNCTION app.protect_work_order_acceptance_decision()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_update$
BEGIN
 RAISE EXCEPTION 'Acceptance decisions are immutable';
END $d5_acceptance_decision_update$;
CREATE TRIGGER work_order_acceptance_decision_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_decision();

CREATE FUNCTION app.validate_work_order_termination_request_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_insert$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
BEGIN
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR order_version<>NEW.requested_work_order_row_version
    OR order_status<>NEW.requested_work_order_status
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS')
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.requested_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.requested_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    ) THEN
   RAISE EXCEPTION 'Termination request requires an authorized administrator and a safely stoppable work order';
 END IF;
 RETURN NEW;
END $d5_termination_insert$;
CREATE TRIGGER work_order_termination_request_insert_guard
 BEFORE INSERT ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_termination_request_insert();

CREATE FUNCTION app.protect_work_order_termination_request()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_update$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
        expected_event VARCHAR(40);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Termination request history is retained'; END IF;
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=OLD.work_order_id FOR UPDATE;
 expected_event:=CASE NEW.status
   WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
   WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
   ELSE NULL END;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
    OR NEW.requested_at IS DISTINCT FROM OLD.requested_at
    OR NEW.requested_work_order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR NEW.requested_work_order_row_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.evidence_description IS DISTINCT FROM OLD.evidence_description
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING' OR NEW.status NOT IN ('APPROVED','REJECTED')
    OR order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR order_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR (NEW.status='APPROVED' AND EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=OLD.work_order_id AND status='IN_PROGRESS'))
    OR NEW.decided_by IS NULL OR NEW.decided_by=OLD.requested_by
    OR NEW.decided_at IS NULL OR NEW.decision_reason IS NULL
    OR length(btrim(NEW.decision_reason))=0
    OR NEW.decision_idempotency_key IS NULL OR NEW.decision_request_digest IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.decided_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.decided_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    )
    OR expected_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code=expected_event
        AND e.actor_id=NEW.decided_by AND e.details->>'terminationRequestId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Termination request may receive one authorized, independently approved decision only';
 END IF;
 RETURN NEW;
END $d5_termination_update$;
CREATE TRIGGER work_order_termination_request_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_termination_request();

CREATE FUNCTION app.require_work_order_termination_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_event$
DECLARE expected_event VARCHAR(40); expected_actor BIGINT;
BEGIN
 IF TG_OP='INSERT' THEN
   expected_event:='WORK_ORDER_TERMINATION_REQUESTED';
   expected_actor:=NEW.requested_by;
 ELSE
   expected_event:=CASE NEW.status
     WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
     WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
     ELSE NULL END;
   expected_actor:=NEW.decided_by;
 END IF;
 IF expected_event IS NULL OR NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code=expected_event
     AND e.actor_id=expected_actor AND e.details->>'terminationRequestId'=NEW.id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Termination request changes require a matching append-only event';
 END IF;
 RETURN NULL;
END $d5_termination_event$;
CREATE CONSTRAINT TRIGGER work_order_termination_event_required
 AFTER INSERT OR UPDATE ON app.work_order_termination_requests
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_termination_event();

-- D5 extends the existing D4 round guard. A submitted round may be finalized once only
-- when a matching immutable acceptance decision and event already exist.
CREATE OR REPLACE FUNCTION app.protect_work_order_repair_round()
RETURNS trigger LANGUAGE plpgsql AS $d5_repair_round_update$
DECLARE expected_decision VARCHAR(12);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair round history is retained'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.round_no IS DISTINCT FROM OLD.round_no
    OR NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
    OR NEW.technician_user_id IS DISTINCT FROM OLD.technician_user_id
    OR NEW.started_at IS DISTINCT FROM OLD.started_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1 THEN
   RAISE EXCEPTION 'Repair round identity and history are protected';
 END IF;
 IF OLD.status='IN_PROGRESS' AND NEW.status='SUBMITTED'
    AND NEW.submitted_at IS NOT NULL
    AND EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    AND EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RETURN NEW;
 END IF;
 IF OLD.status='SUBMITTED' AND NEW.status IN ('ACCEPTED','REWORK_REQUIRED')
    AND NEW.submitted_at IS NOT DISTINCT FROM OLD.submitted_at THEN
   expected_decision:=CASE NEW.status
     WHEN 'ACCEPTED' THEN 'ACCEPT'
     WHEN 'REWORK_REQUIRED' THEN 'REJECT'
     ELSE NULL END;
   IF expected_decision IS NOT NULL AND EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.repair_round_id=OLD.id AND d.work_order_id=OLD.work_order_id
       AND d.decision=expected_decision
       AND e.event_code=CASE expected_decision
         WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
         ELSE 'WORK_ORDER_REWORK_REQUIRED' END
       AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=OLD.id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RETURN NEW;
   END IF;
 END IF;
 RAISE EXCEPTION 'Repair round finalization requires one matching immutable acceptance decision';
END $d5_repair_round_update$;

-- Preserve every D4 work-order transition branch and add D5's audited transitions.
CREATE OR REPLACE FUNCTION app.validate_work_order_update()
RETURNS trigger LANGUAGE plpgsql AS $d5_work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
 acceptance_decision_id BIGINT;
 acceptance_assignment_id BIGINT;
 termination_request_id BIGINT;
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
    OR NEW.acceptance_version<OLD.acceptance_version
    OR NEW.acceptance_version>OLD.acceptance_version+1
    OR NEW.updated_at<OLD.updated_at THEN
   RAISE EXCEPTION 'Work-order identity, snapshots and versions are protected';
 END IF;

 IF NEW.priority IS DISTINCT FROM OLD.priority THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NEW.acceptance_version IS DISTINCT FROM OLD.acceptance_version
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

 IF NEW.acceptance_version=OLD.acceptance_version+1 THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.priority IS DISTINCT FROM OLD.priority
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_events e
        JOIN app.work_order_acceptance_current c
          ON c.work_order_id=e.work_order_id AND c.status='ACTIVE'
        JOIN app.work_order_acceptance_assignments a
          ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
        WHERE e.work_order_id=OLD.id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
          AND e.actor_id=a.assigned_by
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Acceptance assignment changes require an audited active assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='DISPATCHED' AND NEW.current_technician_user_id IS NOT NULL
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','REWORKING') THEN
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

 IF NEW.status='IN_PROGRESS' AND OLD.status='DISPATCHED'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='IN_PROGRESS' ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_ROUND_STARTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Starting repair requires a current repair round and matching event';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='PENDING_ACCEPTANCE' AND OLD.status='IN_PROGRESS'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='SUBMITTED' AND submitted_at>=transaction_timestamp()
   ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_repair_submissions s
     WHERE s.repair_round_id=repair_round_id AND s.work_order_id=OLD.id
       AND s.technician_user_id=NEW.current_technician_user_id
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_SUBMITTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Repair submission and event are required before entering pending acceptance';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status IN ('CLOSED','REWORKING') AND OLD.status='PENDING_ACCEPTANCE'
    AND NEW.current_technician_user_id IS NOT DISTINCT FROM OLD.current_technician_user_id THEN
   SELECT d.id,d.acceptance_assignment_id INTO acceptance_decision_id,acceptance_assignment_id
   FROM app.work_order_acceptance_decisions d
   JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
   WHERE d.work_order_id=OLD.id
     AND r.status=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPTED' ELSE 'REWORK_REQUIRED' END
     AND d.decision=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPT' ELSE 'REJECT' END
   ORDER BY r.round_no DESC LIMIT 1;
   required_event:=CASE NEW.status
     WHEN 'CLOSED' THEN 'WORK_ORDER_ACCEPTED'
     WHEN 'REWORKING' THEN 'WORK_ORDER_REWORK_REQUIRED'
     ELSE NULL END;
   IF acceptance_decision_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.id=acceptance_decision_id AND d.acceptance_assignment_id=acceptance_assignment_id
       AND e.event_code=required_event AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=d.repair_round_id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Closing or returning a work order requires a matching final acceptance decision and event';
   END IF;
   IF NEW.status='CLOSED' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='RESOLVED'
   ) THEN
     RAISE EXCEPTION 'An accepted work order must resolve its current acceptance assignment';
   END IF;
   IF NEW.status='REWORKING' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) THEN
     RAISE EXCEPTION 'A rework order must retain its current active acceptance assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='TERMINATED'
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    AND NEW.current_technician_user_id IS NULL THEN
   SELECT id INTO termination_request_id
   FROM app.work_order_termination_requests
   WHERE work_order_id=OLD.id AND status='APPROVED'
     AND decided_at>=transaction_timestamp()
   ORDER BY decided_at DESC,id DESC LIMIT 1;
   IF termination_request_id IS NULL OR EXISTS(
     SELECT 1 FROM app.work_order_assignments
     WHERE work_order_id=OLD.id AND status IN ('PENDING_RESPONSE','ACCEPTED')
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_repair_rounds
     WHERE work_order_id=OLD.id AND status='IN_PROGRESS'
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='WORK_ORDER_TERMINATION_APPROVED'
       AND e.details->>'terminationRequestId'=termination_request_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Termination requires independent approval and closure of active dispatch and acceptance assignments';
   END IF;
   RETURN NEW;
 END IF;

 RAISE EXCEPTION 'Only audited D3/D4/D5 work-order transitions are permitted';
END $d5_work_order_update$;

-- Runtime may append history and close only the explicitly permitted state columns.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_assignments FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_assignments TO app_runtime;
GRANT INSERT (work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,
 supersedes_assignment_id,idempotency_key,request_digest)
 ON app.work_order_acceptance_assignments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_assignments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_current FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_current TO app_runtime;
GRANT INSERT (work_order_id,assignment_id,status,updated_by)
 ON app.work_order_acceptance_current TO app_runtime;
GRANT UPDATE (assignment_id,status,updated_by,updated_at)
 ON app.work_order_acceptance_current TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_decisions FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_decisions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,acceptance_assignment_id,acceptor_user_id,decision,
 opinion,rejection_reason,checks,work_order_row_version,idempotency_key,request_digest)
 ON app.work_order_acceptance_decisions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_decisions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_termination_requests FROM app_runtime;
GRANT SELECT ON app.work_order_termination_requests TO app_runtime;
GRANT INSERT (work_order_id,requested_by,requested_work_order_status,requested_work_order_row_version,
 reason,evidence_description,idempotency_key,request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT UPDATE (status,decided_by,decided_at,decision_reason,decision_idempotency_key,decision_request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_termination_requests_id_seq TO app_runtime;

GRANT SELECT ON app.work_order_acceptance_check_items TO app_runtime;
GRANT UPDATE(acceptance_version) ON app.work_orders TO app_runtime;

COMMENT ON TABLE app.work_order_acceptance_assignments IS
 'Strictly append-only acceptance assignment history. Supersedes links preserve every historical assignment without updating prior rows.';
COMMENT ON TABLE app.work_order_acceptance_current IS
 'Single mutable pointer to the current acceptance assignment and its lifecycle state; assignment history remains immutable.';
COMMENT ON TABLE app.work_order_acceptance_decisions IS
 'Immutable final acceptance decisions. Each repair round has at most one decision and acceptance/rework transitions are transactionally coupled.';
COMMENT ON TABLE app.work_order_termination_requests IS
 'Audited special termination requests. A different authorized regional administrator must approve; active repair rounds cannot be terminated by this workflow.';
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_termination_request UNIQUE(requested_by,idempotency_key),
 CONSTRAINT ck_work_order_termination_decision CHECK(
   (status='PENDING' AND decided_by IS NULL AND decided_at IS NULL AND decision_reason IS NULL
     AND decision_idempotency_key IS NULL AND decision_request_digest IS NULL)
   OR
   (status IN ('APPROVED','REJECTED') AND decided_by IS NOT NULL AND decided_at IS NOT NULL
     AND decision_reason IS NOT NULL AND length(btrim(decision_reason))>0
     AND decision_idempotency_key ~ '^[A-Za-z0-9._:-]{8,64}$'
     AND decision_request_digest ~ '^[0-9a-f]{64}$'
     AND decided_by<>requested_by)
 )
);
CREATE UNIQUE INDEX uq_work_order_termination_pending
 ON app.work_order_termination_requests(work_order_id) WHERE status='PENDING';
CREATE UNIQUE INDEX uq_work_order_termination_decision_key
 ON app.work_order_termination_requests(decided_by,decision_idempotency_key)
 WHERE decision_idempotency_key IS NOT NULL;
CREATE INDEX ix_work_order_termination_history
 ON app.work_order_termination_requests(work_order_id,requested_at DESC,id);

-- Preserve every D4 event and add only the D5 lifecycle events.
ALTER TABLE app.work_order_events DROP CONSTRAINT ck_work_order_events_event_code;
ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED',
   'REPAIR_ROUND_STARTED','ARRIVAL_CONFIRMED','REPAIR_RECORD_ADDED','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNEE_CHANGED','WORK_ORDER_ACCEPTED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_APPROVED','WORK_ORDER_TERMINATION_REJECTED'
  ));

-- Preserve all D4 notification codes, including V17's REPAIR_SUBMITTED.
ALTER TABLE app.user_notifications DROP CONSTRAINT ck_user_notifications_notification_code;
ALTER TABLE app.user_notifications
 ADD CONSTRAINT ck_user_notifications_notification_code CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED',
   'ACCEPTANCE_ASSIGNED','ACCEPTANCE_COMPLETED','WORK_ORDER_REWORK_REQUIRED',
   'WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_DECIDED'
  ));

CREATE FUNCTION app.validate_work_order_acceptance_assignment_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_insert$
DECLARE
 order_region BIGINT; order_status VARCHAR(32); expected_no INTEGER;
 current_assignment_id BIGINT; current_status VARCHAR(16);
BEGIN
 SELECT region_id_snapshot,status INTO order_region,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(assignment_no),0)+1 INTO expected_no
 FROM app.work_order_acceptance_assignments WHERE work_order_id=NEW.work_order_id;
 SELECT assignment_id,status INTO current_assignment_id,current_status
 FROM app.work_order_acceptance_current WHERE work_order_id=NEW.work_order_id FOR UPDATE;
 IF order_region IS NULL OR order_status IN ('CLOSED','CANCELLED','TERMINATED')
    OR NEW.assignment_no<>expected_no THEN
   RAISE EXCEPTION 'An acceptance assignment requires an open order and the next unique assignment number';
 END IF;
 IF current_assignment_id IS NULL THEN
   IF NEW.assignment_no<>1 OR NEW.supersedes_assignment_id IS NOT NULL THEN
     RAISE EXCEPTION 'The first acceptance assignment cannot supersede a previous assignment';
   END IF;
 ELSE
   IF NEW.supersedes_assignment_id IS DISTINCT FROM current_assignment_id
      OR current_status NOT IN ('ACTIVE','INACTIVE') THEN
     RAISE EXCEPTION 'A replacement must supersede the current unresolved assignment';
   END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id) THEN
   RAISE EXCEPTION 'The acceptance user must be active, cover the service region and have no repair-role conflict';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users
   WHERE id=NEW.assigned_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.assigned_by AND a.region_id=order_region
        AND (
          (NEW.supersedes_assignment_id IS NULL
            AND p.permission_code IN ('WORK_ORDER_CREATE','WORK_ORDER_DISPATCH','WORK_ORDER_ACCEPTANCE_MANAGE'))
          OR (NEW.supersedes_assignment_id IS NOT NULL
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
        )
    ) THEN
   RAISE EXCEPTION 'Acceptance assignment requires an active administrator with regional authority';
 END IF;
 RETURN NEW;
END $d5_acceptance_assignment_insert$;
CREATE TRIGGER work_order_acceptance_assignment_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_assignment_insert();

-- Assignment rows are genuinely append-only. Lifecycle state lives in the current pointer.
CREATE FUNCTION app.protect_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_update$
BEGIN
 RAISE EXCEPTION 'Acceptance assignment history is append-only';
END $d5_acceptance_assignment_update$;
CREATE TRIGGER work_order_acceptance_assignment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_assignments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_assignment();

CREATE FUNCTION app.create_initial_work_order_acceptance_assignment()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_bootstrap$
DECLARE assignment_id BIGINT;
BEGIN
 INSERT INTO app.work_order_acceptance_assignments(
   work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,supersedes_assignment_id,
   idempotency_key,request_digest
 ) VALUES (
   NEW.id,1,NEW.current_acceptance_user_id,NEW.created_by,
   '工单创建时的初始验收指派',NULL,'initial:'||NEW.id::text,repeat('0',64)
 ) RETURNING id INTO assignment_id;
 INSERT INTO app.work_order_acceptance_current(
   work_order_id,assignment_id,status,updated_by
 ) VALUES (NEW.id,assignment_id,'ACTIVE',NEW.created_by);
 RETURN NEW;
END $d5_acceptance_assignment_bootstrap$;
CREATE TRIGGER work_order_acceptance_assignment_bootstrap
 AFTER INSERT ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.create_initial_work_order_acceptance_assignment();

CREATE FUNCTION app.require_work_order_acceptance_assignment_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_event$
BEGIN
 IF NEW.supersedes_assignment_id IS NULL THEN
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='WORK_ORDER_CREATED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'acceptanceUserId'=NEW.acceptor_user_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'An initial acceptance assignment requires its work-order creation event';
   END IF;
 ELSE
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'previousAssignmentId'=NEW.supersedes_assignment_id::text
       AND e.details->>'newAcceptorUserId'=NEW.acceptor_user_id::text
       AND e.details->>'assignmentNo'=NEW.assignment_no::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'A replacement acceptance assignment requires a matching audited event';
   END IF;
 END IF;
 RETURN NULL;
END $d5_acceptance_assignment_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_assignment_event_required
 AFTER INSERT ON app.work_order_acceptance_assignments
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_assignment_event();

CREATE FUNCTION app.protect_work_order_acceptance_current()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'The current acceptance pointer cannot be deleted'; END IF;
 IF TG_OP='INSERT' THEN
   IF NEW.status<>'ACTIVE' OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_assignments a
     WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
       AND a.assignment_no=1 AND a.supersedes_assignment_id IS NULL
       AND a.assigned_by=NEW.updated_by
   ) THEN
     RAISE EXCEPTION 'The initial current acceptance pointer must reference its first assignment';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.updated_at<OLD.updated_at OR NEW.updated_by IS NULL THEN
   RAISE EXCEPTION 'Current acceptance pointer identity is protected';
 END IF;
 IF NEW.assignment_id IS DISTINCT FROM OLD.assignment_id THEN
   IF OLD.status NOT IN ('ACTIVE','INACTIVE') OR NEW.status<>'ACTIVE'
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_acceptance_assignments a
        JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
        WHERE a.id=NEW.assignment_id AND a.work_order_id=OLD.work_order_id
          AND a.supersedes_assignment_id=OLD.assignment_id
          AND a.assigned_by=NEW.updated_by
          AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.actor_id=NEW.updated_by
          AND e.details->>'previousAssignmentId'=OLD.assignment_id::text
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Changing the current acceptance user requires a matching replacement assignment and event';
   END IF;
   RETURN NEW;
 END IF;
 IF NEW.status='RESOLVED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_acceptance_decisions d
   WHERE d.work_order_id=OLD.work_order_id AND d.acceptance_assignment_id=OLD.assignment_id
     AND d.decision='ACCEPT' AND d.acceptor_user_id=NEW.updated_by
 ) THEN
   RETURN NEW;
 END IF;
 IF NEW.status='CANCELLED' AND OLD.status='ACTIVE' AND EXISTS(
   SELECT 1 FROM app.work_order_termination_requests t
   JOIN app.work_order_events e ON e.work_order_id=t.work_order_id
   WHERE t.work_order_id=OLD.work_order_id AND t.status='APPROVED'
     AND t.decided_by=NEW.updated_by AND t.decided_at>=transaction_timestamp()
     AND e.event_code='WORK_ORDER_TERMINATION_APPROVED' AND e.actor_id=NEW.updated_by
     AND e.details->>'terminationRequestId'=t.id::text
     AND e.details->>'acceptanceAssignmentId'=OLD.assignment_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Current acceptance state may only be replaced, resolved or cancelled by its audited workflow';
END $d5_acceptance_current_update$;
CREATE TRIGGER work_order_acceptance_current_update_guard
 BEFORE INSERT OR UPDATE OR DELETE ON app.work_order_acceptance_current
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_current();

CREATE FUNCTION app.require_work_order_acceptance_current_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_event$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_acceptance_assignments a
   JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
   WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
     AND e.event_code='WORK_ORDER_CREATED' AND e.actor_id=NEW.updated_by
     AND e.details->>'acceptanceUserId'=a.acceptor_user_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Initial current acceptance pointer requires the work-order creation event';
 END IF;
 RETURN NULL;
END $d5_acceptance_current_event$;
CREATE CONSTRAINT TRIGGER work_order_acceptance_current_event_required
 AFTER INSERT ON app.work_order_acceptance_current
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_acceptance_current_event();

CREATE FUNCTION app.validate_work_order_acceptance_decision_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_insert$
DECLARE order_status VARCHAR(32); order_version BIGINT; order_region BIGINT;
        round_status VARCHAR(24); round_technician BIGINT; latest_round BIGINT;
        item_count INTEGER; distinct_count INTEGER; required_event VARCHAR(40);
BEGIN
 SELECT status,row_version,region_id_snapshot INTO order_status,order_version,order_region
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,technician_user_id INTO round_status,round_technician
 FROM app.work_order_repair_rounds
 WHERE id=NEW.repair_round_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT id INTO latest_round FROM app.work_order_repair_rounds
 WHERE work_order_id=NEW.work_order_id ORDER BY round_no DESC,id DESC LIMIT 1;
 required_event:=CASE NEW.decision
   WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
   WHEN 'REJECT' THEN 'WORK_ORDER_REWORK_REQUIRED'
   ELSE NULL END;
 IF order_status<>'PENDING_ACCEPTANCE' OR order_version<>NEW.work_order_row_version
    OR round_status<>'SUBMITTED' OR latest_round IS DISTINCT FROM NEW.repair_round_id
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.work_order_id=NEW.work_order_id
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_acceptance_current c
      JOIN app.work_order_acceptance_assignments a
        ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
      WHERE c.work_order_id=NEW.work_order_id AND c.assignment_id=NEW.acceptance_assignment_id
        AND c.status='ACTIVE' AND a.acceptor_user_id=NEW.acceptor_user_id
    )
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.acceptor_user_id AND role_code='ACCEPTOR' AND status='ACTIVE')
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND technician_user_id=NEW.acceptor_user_id)
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      WHERE m.user_id=NEW.acceptor_user_id AND m.membership_type='SERVICE_AREA'
        AND a.region_id=order_region
    )
    OR required_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=NEW.work_order_id AND e.event_code=required_event
        AND e.actor_id=NEW.acceptor_user_id
        AND e.details->>'repairRoundId'=NEW.repair_round_id::text
        AND e.details->>'acceptanceAssignmentId'=NEW.acceptance_assignment_id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Acceptance decision requires the current assigned, conflict-free acceptor and latest submitted repair round';
 END IF;

 SELECT count(*) INTO item_count FROM app.work_order_acceptance_check_items WHERE active;
 IF item_count=0 OR NEW.checks IS NULL OR jsonb_typeof(NEW.checks)<>'array'
    OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active acceptance checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT item.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS item(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_acceptance_check_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'result','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'result'='NOT_APPLICABLE')
      OR (submitted.value->>'result' IN ('FAIL','NOT_APPLICABLE')
          AND length(btrim(COALESCE(submitted.value->>'note','')))=0)
 ) THEN
   RAISE EXCEPTION 'Acceptance checklist contains invalid outcomes or missing explanations';
 END IF;
 IF NEW.decision='ACCEPT' AND EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A failed acceptance check cannot be accepted';
 END IF;
 IF NEW.decision='REJECT' AND NOT EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   WHERE submitted.value->>'result'='FAIL'
 ) THEN
   RAISE EXCEPTION 'A rejected acceptance decision requires at least one failed check';
 END IF;
 RETURN NEW;
END $d5_acceptance_decision_insert$;
CREATE TRIGGER work_order_acceptance_decision_insert_guard
 BEFORE INSERT ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_acceptance_decision_insert();

CREATE FUNCTION app.protect_work_order_acceptance_decision()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_decision_update$
BEGIN
 RAISE EXCEPTION 'Acceptance decisions are immutable';
END $d5_acceptance_decision_update$;
CREATE TRIGGER work_order_acceptance_decision_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_acceptance_decisions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_acceptance_decision();

CREATE FUNCTION app.validate_work_order_termination_request_insert()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_insert$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
BEGIN
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR order_version<>NEW.requested_work_order_row_version
    OR order_status<>NEW.requested_work_order_status
    OR EXISTS(SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS')
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.requested_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.requested_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    ) THEN
   RAISE EXCEPTION 'Termination request requires an authorized administrator and a safely stoppable work order';
 END IF;
 RETURN NEW;
END $d5_termination_insert$;
CREATE TRIGGER work_order_termination_request_insert_guard
 BEFORE INSERT ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_termination_request_insert();

CREATE FUNCTION app.protect_work_order_termination_request()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_update$
DECLARE order_region BIGINT; order_status VARCHAR(32); order_version BIGINT;
        expected_event VARCHAR(40);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Termination request history is retained'; END IF;
 SELECT region_id_snapshot,status,row_version
 INTO order_region,order_status,order_version
 FROM app.work_orders WHERE id=OLD.work_order_id FOR UPDATE;
 expected_event:=CASE NEW.status
   WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
   WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
   ELSE NULL END;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
    OR NEW.requested_at IS DISTINCT FROM OLD.requested_at
    OR NEW.requested_work_order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR NEW.requested_work_order_row_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.evidence_description IS DISTINCT FROM OLD.evidence_description
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING' OR NEW.status NOT IN ('APPROVED','REJECTED')
    OR order_status IS DISTINCT FROM OLD.requested_work_order_status
    OR order_version IS DISTINCT FROM OLD.requested_work_order_row_version
    OR order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    OR (NEW.status='APPROVED' AND EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds
      WHERE work_order_id=OLD.work_order_id AND status='IN_PROGRESS'))
    OR NEW.decided_by IS NULL OR NEW.decided_by=OLD.requested_by
    OR NEW.decided_at IS NULL OR NEW.decision_reason IS NULL
    OR length(btrim(NEW.decision_reason))=0
    OR NEW.decision_idempotency_key IS NULL OR NEW.decision_request_digest IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.decided_by AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.decided_by AND p.permission_code='WORK_ORDER_DISPATCH'
        AND a.region_id=order_region
    )
    OR expected_event IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code=expected_event
        AND e.actor_id=NEW.decided_by AND e.details->>'terminationRequestId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Termination request may receive one authorized, independently approved decision only';
 END IF;
 RETURN NEW;
END $d5_termination_update$;
CREATE TRIGGER work_order_termination_request_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_termination_requests
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_termination_request();

CREATE FUNCTION app.require_work_order_termination_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_termination_event$
DECLARE expected_event VARCHAR(40); expected_actor BIGINT;
BEGIN
 IF TG_OP='INSERT' THEN
   expected_event:='WORK_ORDER_TERMINATION_REQUESTED';
   expected_actor:=NEW.requested_by;
 ELSE
   expected_event:=CASE NEW.status
     WHEN 'APPROVED' THEN 'WORK_ORDER_TERMINATION_APPROVED'
     WHEN 'REJECTED' THEN 'WORK_ORDER_TERMINATION_REJECTED'
     ELSE NULL END;
   expected_actor:=NEW.decided_by;
 END IF;
 IF expected_event IS NULL OR NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code=expected_event
     AND e.actor_id=expected_actor AND e.details->>'terminationRequestId'=NEW.id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Termination request changes require a matching append-only event';
 END IF;
 RETURN NULL;
END $d5_termination_event$;
CREATE CONSTRAINT TRIGGER work_order_termination_event_required
 AFTER INSERT OR UPDATE ON app.work_order_termination_requests
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_termination_event();

-- D5 extends the existing D4 round guard. A submitted round may be finalized once only
-- when a matching immutable acceptance decision and event already exist.
CREATE OR REPLACE FUNCTION app.protect_work_order_repair_round()
RETURNS trigger LANGUAGE plpgsql AS $d5_repair_round_update$
DECLARE expected_decision VARCHAR(12);
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair round history is retained'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.round_no IS DISTINCT FROM OLD.round_no
    OR NEW.assignment_id IS DISTINCT FROM OLD.assignment_id
    OR NEW.technician_user_id IS DISTINCT FROM OLD.technician_user_id
    OR NEW.started_at IS DISTINCT FROM OLD.started_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1 THEN
   RAISE EXCEPTION 'Repair round identity and history are protected';
 END IF;
 IF OLD.status='IN_PROGRESS' AND NEW.status='SUBMITTED'
    AND NEW.submitted_at IS NOT NULL
    AND EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    AND EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RETURN NEW;
 END IF;
 IF OLD.status='SUBMITTED' AND NEW.status IN ('ACCEPTED','REWORK_REQUIRED')
    AND NEW.submitted_at IS NOT DISTINCT FROM OLD.submitted_at THEN
   expected_decision:=CASE NEW.status
     WHEN 'ACCEPTED' THEN 'ACCEPT'
     WHEN 'REWORK_REQUIRED' THEN 'REJECT'
     ELSE NULL END;
   IF expected_decision IS NOT NULL AND EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.repair_round_id=OLD.id AND d.work_order_id=OLD.work_order_id
       AND d.decision=expected_decision
       AND e.event_code=CASE expected_decision
         WHEN 'ACCEPT' THEN 'WORK_ORDER_ACCEPTED'
         ELSE 'WORK_ORDER_REWORK_REQUIRED' END
       AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=OLD.id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RETURN NEW;
   END IF;
 END IF;
 RAISE EXCEPTION 'Repair round finalization requires one matching immutable acceptance decision';
END $d5_repair_round_update$;

-- Preserve every D4 work-order transition branch and add D5's audited transitions.
CREATE OR REPLACE FUNCTION app.validate_work_order_update()
RETURNS trigger LANGUAGE plpgsql AS $d5_work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
 acceptance_decision_id BIGINT;
 acceptance_assignment_id BIGINT;
 termination_request_id BIGINT;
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
    OR NEW.acceptance_version<OLD.acceptance_version
    OR NEW.acceptance_version>OLD.acceptance_version+1
    OR NEW.updated_at<OLD.updated_at THEN
   RAISE EXCEPTION 'Work-order identity, snapshots and versions are protected';
 END IF;

 IF NEW.priority IS DISTINCT FROM OLD.priority THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NEW.acceptance_version IS DISTINCT FROM OLD.acceptance_version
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

 IF NEW.acceptance_version=OLD.acceptance_version+1 THEN
   IF NEW.status IS DISTINCT FROM OLD.status
      OR NEW.priority IS DISTINCT FROM OLD.priority
      OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
      OR NOT EXISTS(
        SELECT 1 FROM app.work_order_events e
        JOIN app.work_order_acceptance_current c
          ON c.work_order_id=e.work_order_id AND c.status='ACTIVE'
        JOIN app.work_order_acceptance_assignments a
          ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
        WHERE e.work_order_id=OLD.id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED'
          AND e.actor_id=a.assigned_by
          AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
          AND e.details->>'assignmentNo'=a.assignment_no::text
          AND e.created_at>=transaction_timestamp()
      ) THEN
     RAISE EXCEPTION 'Acceptance assignment changes require an audited active assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='DISPATCHED' AND NEW.current_technician_user_id IS NOT NULL
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','REWORKING') THEN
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

 IF NEW.status='IN_PROGRESS' AND OLD.status='DISPATCHED'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='IN_PROGRESS' ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_ROUND_STARTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Starting repair requires a current repair round and matching event';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='PENDING_ACCEPTANCE' AND OLD.status='IN_PROGRESS'
    AND NEW.current_technician_user_id=OLD.current_technician_user_id
    AND NEW.current_technician_user_id IS NOT NULL THEN
   SELECT id INTO repair_round_id FROM app.work_order_repair_rounds
   WHERE work_order_id=OLD.id AND technician_user_id=NEW.current_technician_user_id
     AND status='SUBMITTED' AND submitted_at>=transaction_timestamp()
   ORDER BY round_no DESC LIMIT 1;
   IF repair_round_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_repair_submissions s
     WHERE s.repair_round_id=repair_round_id AND s.work_order_id=OLD.id
       AND s.technician_user_id=NEW.current_technician_user_id
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='REPAIR_SUBMITTED'
       AND e.actor_id=NEW.current_technician_user_id
       AND e.details->>'repairRoundId'=repair_round_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Repair submission and event are required before entering pending acceptance';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status IN ('CLOSED','REWORKING') AND OLD.status='PENDING_ACCEPTANCE'
    AND NEW.current_technician_user_id IS NOT DISTINCT FROM OLD.current_technician_user_id THEN
   SELECT d.id,d.acceptance_assignment_id INTO acceptance_decision_id,acceptance_assignment_id
   FROM app.work_order_acceptance_decisions d
   JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
   WHERE d.work_order_id=OLD.id
     AND r.status=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPTED' ELSE 'REWORK_REQUIRED' END
     AND d.decision=CASE NEW.status WHEN 'CLOSED' THEN 'ACCEPT' ELSE 'REJECT' END
   ORDER BY r.round_no DESC LIMIT 1;
   required_event:=CASE NEW.status
     WHEN 'CLOSED' THEN 'WORK_ORDER_ACCEPTED'
     WHEN 'REWORKING' THEN 'WORK_ORDER_REWORK_REQUIRED'
     ELSE NULL END;
   IF acceptance_decision_id IS NULL OR NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_decisions d
     JOIN app.work_order_events e ON e.work_order_id=d.work_order_id
     WHERE d.id=acceptance_decision_id AND d.acceptance_assignment_id=acceptance_assignment_id
       AND e.event_code=required_event AND e.actor_id=d.acceptor_user_id
       AND e.details->>'repairRoundId'=d.repair_round_id::text
       AND e.details->>'acceptanceAssignmentId'=d.acceptance_assignment_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Closing or returning a work order requires a matching final acceptance decision and event';
   END IF;
   IF NEW.status='CLOSED' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='RESOLVED'
   ) THEN
     RAISE EXCEPTION 'An accepted work order must resolve its current acceptance assignment';
   END IF;
   IF NEW.status='REWORKING' AND NOT EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) THEN
     RAISE EXCEPTION 'A rework order must retain its current active acceptance assignment';
   END IF;
   RETURN NEW;
 END IF;

 IF NEW.status='TERMINATED'
    AND OLD.status IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')
    AND NEW.current_technician_user_id IS NULL THEN
   SELECT id INTO termination_request_id
   FROM app.work_order_termination_requests
   WHERE work_order_id=OLD.id AND status='APPROVED'
     AND decided_at>=transaction_timestamp()
   ORDER BY decided_at DESC,id DESC LIMIT 1;
   IF termination_request_id IS NULL OR EXISTS(
     SELECT 1 FROM app.work_order_assignments
     WHERE work_order_id=OLD.id AND status IN ('PENDING_RESPONSE','ACCEPTED')
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_acceptance_current
     WHERE work_order_id=OLD.id AND status='ACTIVE'
   ) OR EXISTS(
     SELECT 1 FROM app.work_order_repair_rounds
     WHERE work_order_id=OLD.id AND status='IN_PROGRESS'
   ) OR NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=OLD.id AND e.event_code='WORK_ORDER_TERMINATION_APPROVED'
       AND e.details->>'terminationRequestId'=termination_request_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'Termination requires independent approval and closure of active dispatch and acceptance assignments';
   END IF;
   RETURN NEW;
 END IF;

 RAISE EXCEPTION 'Only audited D3/D4/D5 work-order transitions are permitted';
END $d5_work_order_update$;

-- Runtime may append history and close only the explicitly permitted state columns.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_assignments FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_assignments TO app_runtime;
GRANT INSERT (work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,
 supersedes_assignment_id,idempotency_key,request_digest)
 ON app.work_order_acceptance_assignments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_assignments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_current FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_current TO app_runtime;
GRANT INSERT (work_order_id,assignment_id,status,updated_by)
 ON app.work_order_acceptance_current TO app_runtime;
GRANT UPDATE (assignment_id,status,updated_by,updated_at)
 ON app.work_order_acceptance_current TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_acceptance_decisions FROM app_runtime;
GRANT SELECT ON app.work_order_acceptance_decisions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,acceptance_assignment_id,acceptor_user_id,decision,
 opinion,rejection_reason,checks,work_order_row_version,idempotency_key,request_digest)
 ON app.work_order_acceptance_decisions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_acceptance_decisions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_termination_requests FROM app_runtime;
GRANT SELECT ON app.work_order_termination_requests TO app_runtime;
GRANT INSERT (work_order_id,requested_by,requested_work_order_status,requested_work_order_row_version,
 reason,evidence_description,idempotency_key,request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT UPDATE (status,decided_by,decided_at,decision_reason,decision_idempotency_key,decision_request_digest)
 ON app.work_order_termination_requests TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_termination_requests_id_seq TO app_runtime;

GRANT SELECT ON app.work_order_acceptance_check_items TO app_runtime;
GRANT UPDATE(acceptance_version) ON app.work_orders TO app_runtime;

COMMENT ON TABLE app.work_order_acceptance_assignments IS
 'Strictly append-only acceptance assignment history. Supersedes links preserve every historical assignment without updating prior rows.';
COMMENT ON TABLE app.work_order_acceptance_current IS
 'Single mutable pointer to the current acceptance assignment and its lifecycle state; assignment history remains immutable.';
COMMENT ON TABLE app.work_order_acceptance_decisions IS
 'Immutable final acceptance decisions. Each repair round has at most one decision and acceptance/rework transitions are transactionally coupled.';
COMMENT ON TABLE app.work_order_termination_requests IS
 'Audited special termination requests. A different authorized regional administrator must approve; active repair rounds cannot be terminated by this workflow.';
