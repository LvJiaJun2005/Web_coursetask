-- D3: duplicate-work-order review, manual report association and append-only correction history.
INSERT INTO app.permissions(permission_code,description) VALUES
 ('WORK_ORDER_CREATE','Create work orders from reviewed fault reports'),
 ('WORK_ORDER_LINK','Manually associate reviewed fault reports with active work orders'),
 ('WORK_ORDER_CORRECT','Correct an existing report-to-work-order association'),
 ('WORK_ORDER_PRIORITY_MANAGE','Change work-order priority with an auditable reason')
ON CONFLICT (permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'BUSINESS_ADMIN',permission_code FROM app.permissions
WHERE permission_code IN ('WORK_ORDER_CREATE','WORK_ORDER_LINK','WORK_ORDER_CORRECT','WORK_ORDER_PRIORITY_MANAGE')
ON CONFLICT DO NOTHING;

CREATE SEQUENCE app.work_order_number_seq AS BIGINT START WITH 1 INCREMENT BY 1 NO CYCLE;

CREATE TABLE app.work_orders (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_no VARCHAR(32) NOT NULL UNIQUE CHECK(work_order_no ~ '^WO-[0-9]{8}-[0-9]{8}$'),
 facility_id BIGINT NOT NULL REFERENCES app.facilities(id),
 facility_no_snapshot VARCHAR(40) NOT NULL CHECK(length(btrim(facility_no_snapshot))>0),
 facility_name_snapshot VARCHAR(120) NOT NULL CHECK(length(btrim(facility_name_snapshot))>0),
 region_id_snapshot BIGINT NOT NULL REFERENCES app.regions(id),
 region_name_snapshot VARCHAR(120) NOT NULL CHECK(length(btrim(region_name_snapshot))>0),
 facility_category_id BIGINT NOT NULL REFERENCES app.facility_categories(id),
 facility_category_name_snapshot VARCHAR(120) NOT NULL CHECK(length(btrim(facility_category_name_snapshot))>0),
 fault_category_id BIGINT NOT NULL REFERENCES app.fault_categories(id),
 global_category_version_id BIGINT NOT NULL REFERENCES app.fault_category_versions(id),
 region_category_version_id BIGINT REFERENCES app.region_fault_category_versions(id),
 event_description VARCHAR(5000) NOT NULL CHECK(length(btrim(event_description))>0),
 priority VARCHAR(12) NOT NULL CHECK(priority IN ('NORMAL','HIGH','URGENT')),
 status VARCHAR(32) NOT NULL DEFAULT 'PENDING_DISPATCH'
   CHECK(status IN ('PENDING_DISPATCH','DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING','CLOSED','CANCELLED','TERMINATED')),
 created_by BIGINT NOT NULL REFERENCES app.users(id),
 current_technician_user_id BIGINT REFERENCES app.users(id),
 current_acceptance_user_id BIGINT NOT NULL REFERENCES app.users(id),
 row_version BIGINT NOT NULL DEFAULT 0 CHECK(row_version>=0),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX ix_work_orders_region_status_created ON app.work_orders(region_id_snapshot,status,created_at DESC,id DESC);
CREATE INDEX ix_work_orders_facility_category_status ON app.work_orders(facility_id,fault_category_id,status,created_at DESC);

CREATE TABLE app.work_order_report_links (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 link_type VARCHAR(16) NOT NULL CHECK(link_type IN ('INITIAL','ADDITIONAL','CORRECTION')),
 status VARCHAR(12) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','REVOKED')),
 linked_by BIGINT NOT NULL REFERENCES app.users(id),
 linked_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 link_reason VARCHAR(1000) NOT NULL CHECK(length(btrim(link_reason))>0),
 revoked_by BIGINT REFERENCES app.users(id),
 revoked_at TIMESTAMPTZ,
 revoke_reason VARCHAR(1000),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(linked_by,idempotency_key),
 CHECK((status='ACTIVE' AND revoked_by IS NULL AND revoked_at IS NULL AND revoke_reason IS NULL)
    OR (status='REVOKED' AND revoked_by IS NOT NULL AND revoked_at IS NOT NULL AND length(btrim(revoke_reason))>0))
);
CREATE UNIQUE INDEX uq_work_order_report_active ON app.work_order_report_links(report_id) WHERE status='ACTIVE';
CREATE INDEX ix_work_order_report_links_order ON app.work_order_report_links(work_order_id,status,linked_at,id);
CREATE INDEX ix_work_order_report_links_report ON app.work_order_report_links(report_id,linked_at,id);

CREATE TABLE app.work_order_link_corrections (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 source_work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 target_work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 source_link_id BIGINT NOT NULL REFERENCES app.work_order_report_links(id),
 target_link_id BIGINT NOT NULL REFERENCES app.work_order_report_links(id),
 reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(source_work_order_id<>target_work_order_id)
);
CREATE INDEX ix_work_order_link_corrections_report ON app.work_order_link_corrections(report_id,created_at,id);

CREATE TABLE app.work_order_priority_changes (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 old_priority VARCHAR(12) NOT NULL CHECK(old_priority IN ('NORMAL','HIGH','URGENT')),
 new_priority VARCHAR(12) NOT NULL CHECK(new_priority IN ('NORMAL','HIGH','URGENT')),
 reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(old_priority<>new_priority)
);
CREATE INDEX ix_work_order_priority_history ON app.work_order_priority_changes(work_order_id,created_at,id);

CREATE TABLE app.work_order_events (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 event_code VARCHAR(40) NOT NULL CHECK(event_code IN ('WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED')),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 details JSONB NOT NULL DEFAULT '{}'::jsonb,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX ix_work_order_events_history ON app.work_order_events(work_order_id,created_at,id);

CREATE FUNCTION app.validate_work_order_insert() RETURNS trigger LANGUAGE plpgsql AS $work_order_insert$
BEGIN
 IF NEW.status<>'PENDING_DISPATCH' OR NEW.current_technician_user_id IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'New work orders must begin pending dispatch without an assigned technician';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users u WHERE u.id=NEW.created_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.users u
      JOIN app.user_region_memberships m ON m.user_id=u.id AND m.membership_type='SERVICE_AREA'
      JOIN app.active_region_ancestry a ON a.region_id=NEW.region_id_snapshot AND a.ancestor_id=m.region_id
      WHERE u.id=NEW.current_acceptance_user_id AND u.role_code='ACCEPTOR' AND u.status='ACTIVE'
    ) THEN
   RAISE EXCEPTION 'Work order creator must be active admin and acceptance user must be active and assigned to the work-order region';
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
CREATE TRIGGER work_order_insert_guard BEFORE INSERT ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_insert();

CREATE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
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
    OR NEW.status IS DISTINCT FROM OLD.status
    OR NEW.created_by IS DISTINCT FROM OLD.created_by
    OR NEW.current_technician_user_id IS DISTINCT FROM OLD.current_technician_user_id
    OR NEW.current_acceptance_user_id IS DISTINCT FROM OLD.current_acceptance_user_id
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.row_version<>OLD.row_version+1
    OR NEW.updated_at<OLD.updated_at
    OR NEW.priority=OLD.priority
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_priority_changes h
      WHERE h.work_order_id=OLD.id AND h.old_priority=OLD.priority AND h.new_priority=NEW.priority
        AND h.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only audited work-order priority changes are permitted in D3';
 END IF;
 IF OLD.status IN ('CLOSED','CANCELLED','TERMINATED') THEN
   RAISE EXCEPTION 'A terminal work order cannot change priority';
 END IF;
 RETURN NEW;
END $work_order_update$;
CREATE TRIGGER work_order_update_guard BEFORE UPDATE ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_update();

CREATE FUNCTION app.validate_work_order_report_link_insert() RETURNS trigger LANGUAGE plpgsql AS $work_order_link_insert$
DECLARE
 report_facility BIGINT; report_region BIGINT; report_facility_category BIGINT;
 report_fault_category BIGINT; report_global_version BIGINT; report_region_version BIGINT;
 report_status VARCHAR(32); order_facility BIGINT; order_region BIGINT;
 order_facility_category BIGINT; order_fault_category BIGINT; order_global_version BIGINT;
 order_region_version BIGINT; order_status VARCHAR(32);
BEGIN
 SELECT COALESCE(s.verified_facility_id,r.original_facility_id),
        COALESCE(s.verified_region_id,r.original_region_id),r.facility_category_id,
        gv.category_id,r.original_global_category_version_id,
        COALESCE(s.verified_region_category_version_id,r.original_region_category_version_id),s.status
   INTO report_facility,report_region,report_facility_category,report_fault_category,
        report_global_version,report_region_version,report_status
 FROM app.fault_reports r
 JOIN app.fault_report_state s ON s.report_id=r.id
 JOIN app.fault_category_versions gv ON gv.id=r.original_global_category_version_id
 WHERE r.id=NEW.report_id
 FOR UPDATE OF s;
 SELECT facility_id,region_id_snapshot,facility_category_id,fault_category_id,
        global_category_version_id,region_category_version_id,status
   INTO order_facility,order_region,order_facility_category,order_fault_category,
        order_global_version,order_region_version,order_status
 FROM app.work_orders WHERE id=NEW.work_order_id;
 IF report_facility IS NULL OR report_region IS NULL OR report_fault_category IS NULL
    OR order_facility IS NULL OR order_region IS NULL OR order_fault_category IS NULL THEN
   RAISE EXCEPTION 'A report must have a verified facility, region and fault category before work-order linking';
 END IF;
 IF report_facility<>order_facility OR report_region<>order_region
    OR report_facility_category<>order_facility_category
    OR report_fault_category<>order_fault_category THEN
   RAISE EXCEPTION 'A report can only link to a work order with the same facility, region and immutable category snapshots';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users u WHERE u.id=NEW.linked_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE') THEN
   RAISE EXCEPTION 'Only an active business administrator can link reports to work orders';
 END IF;
 IF NEW.link_type='INITIAL' AND NOT EXISTS(
   SELECT 1 FROM app.work_orders w WHERE w.id=NEW.work_order_id AND w.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'An initial report link must be created in the same transaction as its work order';
 END IF;
 IF order_status NOT IN ('PENDING_DISPATCH','DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING') THEN
   RAISE EXCEPTION 'A terminal work order cannot receive another report';
 END IF;
 IF (NEW.link_type IN ('INITIAL','ADDITIONAL') AND report_status<>'UNDER_REVIEW')
    OR (NEW.link_type='CORRECTION' AND report_status<>'LINKED_TO_WORK_ORDER') THEN
   RAISE EXCEPTION 'Report state does not permit this work-order link operation';
 END IF;
 IF NEW.status<>'ACTIVE' OR NEW.revoked_by IS NOT NULL OR NEW.revoked_at IS NOT NULL OR NEW.revoke_reason IS NOT NULL THEN
   RAISE EXCEPTION 'New work-order report links must be active';
 END IF;
 IF NEW.link_type='INITIAL' AND EXISTS(
   SELECT 1 FROM app.work_order_report_links l WHERE l.work_order_id=NEW.work_order_id
 ) THEN
   RAISE EXCEPTION 'Only the first report may use the INITIAL link type';
 END IF;
 RETURN NEW;
END $work_order_link_insert$;
CREATE TRIGGER work_order_report_link_insert_guard BEFORE INSERT ON app.work_order_report_links
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_report_link_insert();

CREATE FUNCTION app.protect_work_order_report_link() RETURNS trigger LANGUAGE plpgsql AS $work_order_link_guard$
BEGIN
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Work-order report links are append-only';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.report_id IS DISTINCT FROM OLD.report_id
    OR NEW.link_type IS DISTINCT FROM OLD.link_type
    OR NEW.linked_by IS DISTINCT FROM OLD.linked_by
    OR NEW.linked_at IS DISTINCT FROM OLD.linked_at
    OR NEW.link_reason IS DISTINCT FROM OLD.link_reason
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'ACTIVE' OR NEW.status<>'REVOKED'
    OR NEW.revoked_by IS NULL OR NEW.revoked_at IS NULL OR NEW.revoke_reason IS NULL
    OR length(btrim(NEW.revoke_reason))=0 THEN
   RAISE EXCEPTION 'Only an ACTIVE to REVOKED report-link transition is permitted';
 END IF;
 RETURN NEW;
END $work_order_link_guard$;
CREATE TRIGGER work_order_report_link_update_guard BEFORE UPDATE ON app.work_order_report_links
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_report_link();
CREATE TRIGGER work_order_report_link_delete_guard BEFORE DELETE ON app.work_order_report_links
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_report_link();
CREATE FUNCTION app.require_work_order_report_state_link() RETURNS trigger LANGUAGE plpgsql AS $report_link_state$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.fault_report_state s
   WHERE s.report_id=NEW.report_id AND s.status='LINKED_TO_WORK_ORDER'
 ) OR NOT EXISTS(
   SELECT 1 FROM app.work_order_report_links l
   WHERE l.report_id=NEW.report_id AND l.status='ACTIVE'
 ) THEN
   RAISE EXCEPTION 'Every committed report association requires LINKED_TO_WORK_ORDER state and one active link';
 END IF;
 RETURN NULL;
END $report_link_state$;
CREATE CONSTRAINT TRIGGER work_order_link_requires_report_state
 AFTER INSERT OR UPDATE ON app.work_order_report_links DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_work_order_report_state_link();


CREATE FUNCTION app.validate_work_order_link_correction() RETURNS trigger LANGUAGE plpgsql AS $work_order_correction$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_report_links old_link
   JOIN app.work_order_report_links new_link ON new_link.id=NEW.target_link_id
   WHERE old_link.id=NEW.source_link_id AND old_link.report_id=NEW.report_id
     AND old_link.work_order_id=NEW.source_work_order_id AND old_link.status='REVOKED'
     AND new_link.report_id=NEW.report_id AND new_link.work_order_id=NEW.target_work_order_id
     AND old_link.revoked_by=NEW.actor_id AND old_link.revoke_reason=NEW.reason
     AND new_link.status='ACTIVE' AND new_link.link_type='CORRECTION'
     AND new_link.linked_by=NEW.actor_id AND new_link.link_reason=NEW.reason
 ) THEN
   RAISE EXCEPTION 'A link correction must reference the revoked source and active target links';
 END IF;
 RETURN NEW;
END $work_order_correction$;
CREATE TRIGGER work_order_link_correction_guard BEFORE INSERT ON app.work_order_link_corrections
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_link_correction();
CREATE FUNCTION app.require_work_order_link_correction() RETURNS trigger LANGUAGE plpgsql AS $link_correction_required$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.work_order_link_corrections c
   JOIN app.work_order_report_links target ON target.id=c.target_link_id
   WHERE c.source_link_id=NEW.id AND c.report_id=NEW.report_id
     AND c.source_work_order_id=NEW.work_order_id
     AND target.status='ACTIVE' AND target.report_id=NEW.report_id
 ) THEN
   RAISE EXCEPTION 'A revoked report link must have a matching correction record and active replacement link';
 END IF;
 RETURN NULL;
END $link_correction_required$;
CREATE CONSTRAINT TRIGGER work_order_link_requires_correction
 AFTER UPDATE ON app.work_order_report_links DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW WHEN (OLD.status='ACTIVE' AND NEW.status='REVOKED')
 EXECUTE FUNCTION app.require_work_order_link_correction();


CREATE FUNCTION app.validate_work_order_priority_change() RETURNS trigger LANGUAGE plpgsql AS $priority_change$
DECLARE current_priority VARCHAR(12); current_status VARCHAR(32);
BEGIN
 SELECT priority,status INTO current_priority,current_status FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 IF current_priority IS NULL OR current_priority<>NEW.old_priority OR current_status IN ('CLOSED','CANCELLED','TERMINATED')
    OR NOT EXISTS(SELECT 1 FROM app.users u WHERE u.id=NEW.actor_id AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE') THEN
   RAISE EXCEPTION 'Work order or actor is not eligible for this priority change';
 END IF;
 RETURN NEW;
END $priority_change$;
CREATE TRIGGER work_order_priority_change_guard BEFORE INSERT ON app.work_order_priority_changes
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_priority_change();

CREATE FUNCTION app.require_initial_work_order_link() RETURNS trigger LANGUAGE plpgsql AS $initial_link$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM app.work_order_report_links WHERE work_order_id=NEW.id AND link_type='INITIAL' AND status='ACTIVE') THEN
   RAISE EXCEPTION 'Every new work order must be created with its initial report link';
 END IF;
 RETURN NULL;
END $initial_link$;
CREATE CONSTRAINT TRIGGER work_order_requires_initial_report
 AFTER INSERT ON app.work_orders DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_initial_work_order_link();

CREATE OR REPLACE FUNCTION app.validate_fault_report_state_update() RETURNS trigger LANGUAGE plpgsql AS $fault_state_update$
DECLARE
 original_region BIGINT;
 original_category BIGINT;
 original_region_category_version BIGINT;
BEGIN
 IF NEW.row_version<>OLD.row_version+1 THEN
   RAISE EXCEPTION 'Fault report state version must increase by exactly one';
 END IF;
 IF NOT (
   (OLD.status='PENDING_FACILITY_VERIFICATION' AND NEW.status IN ('PENDING_REVIEW','REJECTED')) OR
   (OLD.status='PENDING_REVIEW' AND NEW.status IN ('UNDER_REVIEW','REJECTED')) OR
   (OLD.status='UNDER_REVIEW' AND NEW.status IN ('REJECTED','LINKED_TO_WORK_ORDER'))
 ) THEN
   RAISE EXCEPTION 'Invalid fault report state transition';
 END IF;
 IF OLD.status='PENDING_FACILITY_VERIFICATION' AND NEW.status='PENDING_REVIEW' THEN
   SELECT original_region_id,facility_category_id,original_region_category_version_id
     INTO original_region,original_category,original_region_category_version
     FROM app.fault_reports WHERE id=NEW.report_id;
   IF NEW.verified_facility_id IS NULL OR NEW.verified_region_id IS DISTINCT FROM original_region
      OR NEW.verified_region_category_version_id IS DISTINCT FROM original_region_category_version
      OR NOT EXISTS(
        SELECT 1 FROM app.facilities f
        JOIN app.facility_categories fc ON fc.id=f.category_id AND fc.status='ACTIVE'
        WHERE f.id=NEW.verified_facility_id AND f.region_id=original_region
          AND f.category_id=original_category AND f.status='ACTIVE' AND f.public_visible
          AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=f.region_id AND child.status='ACTIVE')
      ) THEN
     RAISE EXCEPTION 'Facility verification must reference a matching active public facility in the original region';
   END IF;
 ELSE
   IF NEW.verified_facility_id IS DISTINCT FROM OLD.verified_facility_id
      OR NEW.verified_region_id IS DISTINCT FROM OLD.verified_region_id
      OR NEW.verified_region_category_version_id IS DISTINCT FROM OLD.verified_region_category_version_id THEN
     RAISE EXCEPTION 'Only facility verification may change verified report fields';
   END IF;
 END IF;
 IF NEW.status='LINKED_TO_WORK_ORDER' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_report_links l WHERE l.report_id=NEW.report_id AND l.status='ACTIVE'
 ) THEN
   RAISE EXCEPTION 'A linked report must have one active work-order association';
 END IF;
 RETURN NEW;
END $fault_state_update$;

ALTER TABLE app.fault_report_state DROP CONSTRAINT fault_report_state_status_check;
ALTER TABLE app.fault_report_state ADD CONSTRAINT fault_report_state_status_check
 CHECK(status IN ('PENDING_FACILITY_VERIFICATION','PENDING_REVIEW','UNDER_REVIEW','LINKED_TO_WORK_ORDER','REJECTED'));

ALTER TABLE app.fault_report_reviews DROP CONSTRAINT fault_report_reviews_decision_check;
ALTER TABLE app.fault_report_reviews DROP CONSTRAINT fault_report_reviews_check;
ALTER TABLE app.fault_report_reviews ADD CONSTRAINT fault_report_reviews_decision_check
 CHECK(decision IN ('BEGIN_REVIEW','VERIFY_FACILITY','REJECT','CREATE_WORK_ORDER','LINK_EXISTING'));
ALTER TABLE app.fault_report_reviews ADD CONSTRAINT fault_report_reviews_check CHECK(
 (decision='VERIFY_FACILITY' AND old_status='PENDING_FACILITY_VERIFICATION'
   AND new_status='PENDING_REVIEW' AND after_values->>'verifiedFacilityId' IS NOT NULL
   AND public_reject_reason IS NULL)
 OR (decision='BEGIN_REVIEW' AND old_status='PENDING_REVIEW'
   AND new_status='UNDER_REVIEW' AND public_reject_reason IS NULL)
 OR (decision='REJECT' AND old_status IN ('PENDING_FACILITY_VERIFICATION','PENDING_REVIEW','UNDER_REVIEW')
   AND new_status='REJECTED' AND public_reject_reason IS NOT NULL)
 OR (decision='CREATE_WORK_ORDER' AND old_status='UNDER_REVIEW'
   AND new_status='LINKED_TO_WORK_ORDER' AND after_values->>'workOrderId' IS NOT NULL
   AND public_reject_reason IS NULL)
 OR (decision='LINK_EXISTING' AND old_status='UNDER_REVIEW'
   AND new_status='LINKED_TO_WORK_ORDER' AND after_values->>'workOrderId' IS NOT NULL
   AND public_reject_reason IS NULL)
);

CREATE FUNCTION app.protect_work_order_append_only() RETURNS trigger LANGUAGE plpgsql AS $work_order_append_only$
BEGIN
 RAISE EXCEPTION 'Work-order history records are append-only';
END $work_order_append_only$;
CREATE TRIGGER work_order_priority_delete_guard BEFORE DELETE ON app.work_order_priority_changes
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_append_only();
CREATE TRIGGER work_order_priority_update_guard BEFORE UPDATE ON app.work_order_priority_changes
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_append_only();
CREATE TRIGGER work_order_correction_delete_guard BEFORE DELETE ON app.work_order_link_corrections
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_append_only();
CREATE TRIGGER work_order_correction_update_guard BEFORE UPDATE ON app.work_order_link_corrections
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_append_only();
CREATE TRIGGER work_order_events_delete_guard BEFORE DELETE ON app.work_order_events
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_append_only();
CREATE TRIGGER work_order_events_update_guard BEFORE UPDATE ON app.work_order_events
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_append_only();

-- Runtime can create work orders and append link/history rows, but cannot forge state or rewrite history.
REVOKE INSERT,UPDATE,DELETE ON app.work_orders FROM app_runtime;
GRANT SELECT ON app.work_orders TO app_runtime;
GRANT INSERT (work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,region_id_snapshot,
 region_name_snapshot,facility_category_id,facility_category_name_snapshot,fault_category_id,
 global_category_version_id,region_category_version_id,event_description,priority,created_by,current_acceptance_user_id)
 ON app.work_orders TO app_runtime;
GRANT UPDATE(priority,row_version,updated_at) ON app.work_orders TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_orders_id_seq,app.work_order_number_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_report_links FROM app_runtime;
GRANT SELECT ON app.work_order_report_links TO app_runtime;
GRANT INSERT (work_order_id,report_id,link_type,linked_by,link_reason,idempotency_key,request_digest)
 ON app.work_order_report_links TO app_runtime;
GRANT UPDATE(status,revoked_by,revoked_at,revoke_reason) ON app.work_order_report_links TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_report_links_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_link_corrections FROM app_runtime;
GRANT SELECT,INSERT (report_id,source_work_order_id,target_work_order_id,source_link_id,target_link_id,reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_link_corrections TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_link_corrections_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_priority_changes FROM app_runtime;
GRANT SELECT,INSERT (work_order_id,old_priority,new_priority,reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_priority_changes TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_priority_changes_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_events FROM app_runtime;
GRANT SELECT,INSERT (work_order_id,event_code,actor_id,details) ON app.work_order_events TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_events_id_seq TO app_runtime;
