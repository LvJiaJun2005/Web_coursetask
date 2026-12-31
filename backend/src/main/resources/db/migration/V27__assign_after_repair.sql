-- Preserve legacy assignment history, create future assignments only after submission.
ALTER TABLE app.work_orders ALTER COLUMN current_acceptance_user_id DROP NOT NULL;
DROP TRIGGER work_order_acceptance_assignment_bootstrap ON app.work_orders;
DROP FUNCTION app.create_initial_work_order_acceptance_assignment();
CREATE OR REPLACE FUNCTION app.validate_work_order_insert() RETURNS trigger LANGUAGE plpgsql AS $work_order_insert$
BEGIN
 IF NEW.status<>'PENDING_DISPATCH' OR NEW.current_technician_user_id IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'New work orders must begin pending dispatch without an assigned technician';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users u WHERE u.id=NEW.created_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE')
    OR NEW.current_acceptance_user_id IS NOT NULL THEN
   RAISE EXCEPTION 'An active admin must create the order without an acceptor';
 END IF;
 IF NOT EXISTS(
   SELECT 1 FROM app.facilities f
   JOIN app.regions r ON r.id=NEW.region_id_snapshot
   JOIN app.facility_categories fc ON fc.id=NEW.facility_category_id
   WHERE f.id=NEW.facility_id AND f.facility_no=NEW.facility_no_snapshot
     AND f.name=NEW.facility_name_snapshot AND r.region_name=NEW.region_name_snapshot
     AND fc.name=NEW.facility_category_name_snapshot
 ) THEN
   RAISE EXCEPTION 'Work order facility and region display snapshots must match the locked source records';
 END IF;
 IF NOT EXISTS(
   SELECT 1 FROM app.fault_category_versions v
   WHERE v.id=NEW.global_category_version_id AND v.category_id=NEW.fault_category_id
 ) OR (NEW.region_category_version_id IS NOT NULL AND NOT EXISTS(
   SELECT 1 FROM app.region_fault_category_versions rv
   WHERE rv.id=NEW.region_category_version_id AND rv.region_id=NEW.region_id_snapshot
     AND rv.global_category_version_id=NEW.global_category_version_id
 )) THEN
   RAISE EXCEPTION 'Work order immutable fault-category snapshot is inconsistent';
 END IF;
 RETURN NEW;
END $work_order_insert$;
CREATE OR REPLACE FUNCTION app.validate_work_order_acceptance_assignment_insert()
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
 IF order_region IS NULL OR order_status <> 'PENDING_ACCEPTANCE'
    OR (SELECT status FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id
        ORDER BY round_no DESC LIMIT 1) IS DISTINCT FROM 'SUBMITTED'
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
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
          OR (NEW.supersedes_assignment_id IS NOT NULL
            AND p.permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
        )
    ) THEN
   RAISE EXCEPTION 'Acceptance assignment requires an active administrator with regional authority';
 END IF;
 RETURN NEW;
END $d5_acceptance_assignment_insert$;
CREATE OR REPLACE FUNCTION app.require_work_order_acceptance_assignment_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_assignment_event$
BEGIN
 IF NEW.supersedes_assignment_id IS NULL THEN
   IF NOT EXISTS(
     SELECT 1 FROM app.work_order_events e
     WHERE e.work_order_id=NEW.work_order_id AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.details->>'assignmentNo'='1'
       AND e.actor_id=NEW.assigned_by
       AND e.details->>'newAcceptorUserId'=NEW.acceptor_user_id::text
       AND e.created_at>=transaction_timestamp()
   ) THEN
     RAISE EXCEPTION 'An initial acceptance assignment requires its first assignment event';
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
CREATE OR REPLACE FUNCTION app.require_work_order_acceptance_current_event()
RETURNS trigger LANGUAGE plpgsql AS $d5_acceptance_current_event$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_acceptance_assignments a
   JOIN app.work_order_events e ON e.work_order_id=a.work_order_id
   WHERE a.id=NEW.assignment_id AND a.work_order_id=NEW.work_order_id
     AND e.event_code='ACCEPTANCE_ASSIGNEE_CHANGED' AND e.details->>'assignmentNo'='1' AND e.actor_id=NEW.updated_by
     AND e.details->>'newAcceptorUserId'=a.acceptor_user_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Initial current acceptance pointer requires the first assignment event';
 END IF;
 RETURN NULL;
END $d5_acceptance_current_event$;
