-- D4-3: repair execution rounds, append-only timeline, required result evidence and guarded submission.
-- V1-V12 remain immutable. Runtime writes are narrowly granted and transition guards remain authoritative.

INSERT INTO app.permissions(permission_code,description) VALUES
 ('TECHNICIAN_REPAIR_EXECUTE','Start and record repair work for the current accepted assignment')
ON CONFLICT(permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
VALUES ('TECHNICIAN','TECHNICIAN_REPAIR_EXECUTE')
ON CONFLICT DO NOTHING;

ALTER TABLE app.work_order_events DROP CONSTRAINT ck_work_order_events_event_code;
ALTER TABLE app.work_order_events
 ADD CONSTRAINT ck_work_order_events_event_code CHECK(event_code IN (
   'WORK_ORDER_CREATED','REPORT_LINKED','REPORT_LINK_CORRECTED','PRIORITY_CHANGED',
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','ASSIGNMENT_REVOKED',
   'REPAIR_ROUND_STARTED','ARRIVAL_CONFIRMED','REPAIR_RECORD_ADDED','REPAIR_SUBMITTED'
 ));

CREATE TABLE app.work_order_repair_rounds (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 round_no INTEGER NOT NULL CHECK(round_no>0),
 assignment_id BIGINT NOT NULL REFERENCES app.work_order_assignments(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 status VARCHAR(24) NOT NULL DEFAULT 'IN_PROGRESS'
   CHECK(status IN ('IN_PROGRESS','SUBMITTED','ACCEPTED','REWORK_REQUIRED','CANCELLED')),
 started_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 submitted_at TIMESTAMPTZ,
 row_version BIGINT NOT NULL DEFAULT 0 CHECK(row_version>=0),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_round_no UNIQUE(work_order_id,round_no),
 CONSTRAINT uq_work_order_repair_round_assignment UNIQUE(assignment_id),
 CONSTRAINT uq_work_order_repair_round_request UNIQUE(technician_user_id,idempotency_key),
 CONSTRAINT ck_work_order_repair_round_submission CHECK(
   (status='IN_PROGRESS' AND submitted_at IS NULL)
   OR (status IN ('SUBMITTED','ACCEPTED','REWORK_REQUIRED') AND submitted_at IS NOT NULL)
   OR (status='CANCELLED')
 )
);
CREATE UNIQUE INDEX uq_work_order_repair_round_active
 ON app.work_order_repair_rounds(work_order_id) WHERE status='IN_PROGRESS';
CREATE INDEX ix_work_order_repair_round_history
 ON app.work_order_repair_rounds(work_order_id,round_no DESC);
CREATE INDEX ix_work_order_repair_round_technician
 ON app.work_order_repair_rounds(technician_user_id,status,started_at DESC);

CREATE TABLE app.work_order_repair_records (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 record_type VARCHAR(32) NOT NULL CHECK(record_type IN (
   'TASK_ACCEPTED','STARTED','ARRIVAL_CONFIRMED','INSPECTION','MEASURE','NOTE','CORRECTION'
 )),
 content VARCHAR(4000) NOT NULL CHECK(length(btrim(content))>0),
 metadata JSONB NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(metadata)='object'),
 corrects_record_id BIGINT REFERENCES app.work_order_repair_records(id),
 correction_reason VARCHAR(1000),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_record_request UNIQUE(actor_id,idempotency_key),
 CONSTRAINT ck_work_order_repair_record_correction CHECK(
   (record_type='CORRECTION' AND corrects_record_id IS NOT NULL AND length(btrim(correction_reason))>0)
   OR (record_type<>'CORRECTION' AND corrects_record_id IS NULL AND correction_reason IS NULL)
 )
);
CREATE INDEX ix_work_order_repair_records_timeline
 ON app.work_order_repair_records(repair_round_id,created_at,id);
CREATE UNIQUE INDEX uq_work_order_repair_arrival
 ON app.work_order_repair_records(repair_round_id)
 WHERE record_type='ARRIVAL_CONFIRMED';

CREATE TABLE app.work_order_repair_attachments (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 uploader_user_id BIGINT NOT NULL REFERENCES app.users(id),
 evidence_type VARCHAR(24) NOT NULL CHECK(evidence_type IN ('ARRIVAL','REPAIR_RESULT')),
 storage_key UUID NOT NULL UNIQUE,
 original_file_name VARCHAR(140) NOT NULL
   CHECK(original_file_name !~ '[[:cntrl:]]' AND position('/' in original_file_name)=0 AND position(chr(92) in original_file_name)=0),
 media_type VARCHAR(32) NOT NULL CHECK(media_type IN ('image/jpeg','image/png')),
 byte_size INTEGER NOT NULL CHECK(byte_size BETWEEN 1 AND 10485760),
 sha256 CHAR(64) NOT NULL CHECK(sha256 ~ '^[0-9a-f]{64}$'),
 width INTEGER NOT NULL CHECK(width BETWEEN 1 AND 8000),
 height INTEGER NOT NULL CHECK(height BETWEEN 1 AND 8000),
 status VARCHAR(20) NOT NULL DEFAULT 'PENDING_STORAGE'
   CHECK(status IN ('PENDING_STORAGE','AVAILABLE')),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_attachment_request UNIQUE(uploader_user_id,idempotency_key),
 CHECK(width::BIGINT*height::BIGINT<=20000000),
 CHECK((media_type='image/png' AND right(lower(original_file_name),4)='.png') OR
       (media_type='image/jpeg' AND (right(lower(original_file_name),4)='.jpg' OR right(lower(original_file_name),5)='.jpeg')))
);
CREATE INDEX ix_work_order_repair_attachments_round
 ON app.work_order_repair_attachments(repair_round_id,created_at,id);
CREATE INDEX ix_work_order_repair_attachments_work_order
 ON app.work_order_repair_attachments(work_order_id,created_at,id);

CREATE TABLE app.work_order_repair_safety_items (
 item_code VARCHAR(40) PRIMARY KEY,
 label VARCHAR(160) NOT NULL,
 is_critical BOOLEAN NOT NULL,
 sort_order INTEGER NOT NULL UNIQUE CHECK(sort_order>0),
 active BOOLEAN NOT NULL DEFAULT TRUE
);
INSERT INTO app.work_order_repair_safety_items(item_code,label,is_critical,sort_order) VALUES
 ('AREA_CONTROL','作业区域已隔离并设置警示',TRUE,1),
 ('PPE_CONFIRMED','已按作业要求穿戴个人防护用品',TRUE,2),
 ('HAZARD_CONTROL','已识别并控制现场主要危险源',TRUE,3),
 ('SPECIAL_PERMIT','已核实是否需要特殊作业许可',FALSE,4);

CREATE TABLE app.work_order_repair_safety_assessments (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 assessment_no INTEGER NOT NULL CHECK(assessment_no>0),
 assessment_status VARCHAR(16) NOT NULL DEFAULT 'BLOCKED'
   CHECK(assessment_status IN ('BLOCKED','CLEARED')),
 checks JSONB NOT NULL CHECK(jsonb_typeof(checks)='array'),
 checked_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 diagnosis VARCHAR(2000) NOT NULL CHECK(length(btrim(diagnosis))>0),
 action_taken VARCHAR(3000) NOT NULL CHECK(length(btrim(action_taken))>0),
 result_summary VARCHAR(2000) NOT NULL CHECK(length(btrim(result_summary))>0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_submission_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_repair_submission_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_submissions_order
 ON app.work_order_repair_submissions(work_order_id,submitted_at,id);

CREATE FUNCTION app.validate_work_order_repair_round_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_round_insert$
DECLARE order_status VARCHAR(32); order_technician BIGINT; assignment_status VARCHAR(24);
        assigned_technician BIGINT; expected_round INTEGER;
BEGIN
 IF NEW.status<>'IN_PROGRESS' OR NEW.submitted_at IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'A new repair round must begin in progress';
 END IF;
 SELECT status,current_technician_user_id INTO order_status,order_technician
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,assigned_to INTO assignment_status,assigned_technician
 FROM app.work_order_assignments WHERE id=NEW.assignment_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(round_no),0)+1 INTO expected_round
 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id;
 IF order_status<>'DISPATCHED' OR order_technician IS DISTINCT FROM NEW.technician_user_id
    OR assignment_status<>'ACCEPTED' OR assigned_technician IS DISTINCT FROM NEW.technician_user_id
    OR NEW.round_no<>expected_round OR EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS'
    ) THEN
   RAISE EXCEPTION 'A repair round requires the current accepted technician assignment and next round number';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA'
    ) THEN
   RAISE EXCEPTION 'The technician must remain active and cover the work-order service region';
 END IF;
 RETURN NEW;
END $repair_round_insert$;
CREATE TRIGGER work_order_repair_round_insert_guard
 BEFORE INSERT ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_round_insert();

CREATE FUNCTION app.protect_work_order_repair_round() RETURNS trigger LANGUAGE plpgsql AS $repair_round_update$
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
    OR NEW.row_version<>OLD.row_version+1
    OR OLD.status<>'IN_PROGRESS' OR NEW.status<>'SUBMITTED'
    OR NEW.submitted_at IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only a submitted repair round transition backed by a submission and event is permitted';
 END IF;
 RETURN NEW;
END $repair_round_update$;
CREATE TRIGGER work_order_repair_round_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_round();

CREATE FUNCTION app.validate_work_order_repair_record_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24); accepted_at TIMESTAMPTZ;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.actor_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.actor_id) THEN
   RAISE EXCEPTION 'Repair records require the current technician and an active repair round';
 END IF;
 IF NEW.record_type='TASK_ACCEPTED' THEN
   SELECT a.responded_at INTO accepted_at
   FROM app.work_order_repair_rounds r
   JOIN app.work_order_assignments a ON a.id=r.assignment_id
   WHERE r.id=NEW.repair_round_id AND a.status='ACCEPTED'
     AND a.responded_by=NEW.actor_id AND a.assigned_to=NEW.actor_id;
   IF accepted_at IS NULL THEN
     RAISE EXCEPTION 'Task acceptance timeline records require the accepted current assignment';
   END IF;
   NEW.created_at:=accepted_at;
 END IF;
 IF NEW.record_type='STARTED' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code='REPAIR_ROUND_STARTED'
     AND e.actor_id=NEW.actor_id AND e.details->>'repairRoundId'=NEW.repair_round_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'A start record requires a matching repair-start event';
 END IF;
 IF NEW.record_type='ARRIVAL_CONFIRMED' AND (
   COALESCE(NEW.metadata->>'arrivalMethod','') NOT IN ('GPS','MANUAL')
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND (
       length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0
       OR COALESCE(NEW.metadata->>'arrivalEvidenceAttachmentId','') !~ '^[0-9]+
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 IF NEW.evidence_type='REPAIR_RESULT' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_safety_assessments s
   WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
     AND s.assessment_no=(SELECT max(latest.assessment_no)
       FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=NEW.repair_round_id)
 ) THEN
   RAISE EXCEPTION 'A cleared safety assessment is required before uploading repair-result evidence';
 END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.evidence_type IS DISTINCT FROM OLD.evidence_type
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 IF NEW.evidence_type='REPAIR_RESULT' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_safety_assessments s
   WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
     AND s.assessment_no=(SELECT max(latest.assessment_no)
       FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=NEW.repair_round_id)
 ) THEN
   RAISE EXCEPTION 'A cleared safety assessment is required before publishing repair-result evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id
        AND evidence_type='REPAIR_RESULT' AND status='AVAILABLE')
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_safety_assessments s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
        AND s.assessment_no=(SELECT max(latest.assessment_no)
          FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=NEW.repair_round_id)) THEN
   RAISE EXCEPTION 'Repair submission requires a cleared safety assessment and available post-repair image evidence';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

GRANT SELECT ON app.work_order_repair_safety_items TO app_runtime;
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_safety_assessments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_safety_assessments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,assessment_no,checks,idempotency_key,request_digest)
 ON app.work_order_repair_safety_assessments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_safety_assessments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,evidence_type,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_safety_items IS
 'Versioned-by-migration baseline safety checklist; critical items cannot be marked not applicable.'; 
COMMENT ON TABLE app.work_order_repair_safety_assessments IS
 'Append-only repair safety assessments; a blocked latest assessment prevents further work until a cleared reassessment is recorded.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires a cleared safety assessment, diagnosis, action, result and an available REPAIR_RESULT image.';
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 diagnosis VARCHAR(2000) NOT NULL CHECK(length(btrim(diagnosis))>0),
 action_taken VARCHAR(3000) NOT NULL CHECK(length(btrim(action_taken))>0),
 result_summary VARCHAR(2000) NOT NULL CHECK(length(btrim(result_summary))>0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_submission_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_repair_submission_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_submissions_order
 ON app.work_order_repair_submissions(work_order_id,submitted_at,id);

CREATE FUNCTION app.validate_work_order_repair_round_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_round_insert$
DECLARE order_status VARCHAR(32); order_technician BIGINT; assignment_status VARCHAR(24);
        assigned_technician BIGINT; expected_round INTEGER;
BEGIN
 IF NEW.status<>'IN_PROGRESS' OR NEW.submitted_at IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'A new repair round must begin in progress';
 END IF;
 SELECT status,current_technician_user_id INTO order_status,order_technician
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,assigned_to INTO assignment_status,assigned_technician
 FROM app.work_order_assignments WHERE id=NEW.assignment_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(round_no),0)+1 INTO expected_round
 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id;
 IF order_status<>'DISPATCHED' OR order_technician IS DISTINCT FROM NEW.technician_user_id
    OR assignment_status<>'ACCEPTED' OR assigned_technician IS DISTINCT FROM NEW.technician_user_id
    OR NEW.round_no<>expected_round OR EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS'
    ) THEN
   RAISE EXCEPTION 'A repair round requires the current accepted technician assignment and next round number';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA'
    ) THEN
   RAISE EXCEPTION 'The technician must remain active and cover the work-order service region';
 END IF;
 RETURN NEW;
END $repair_round_insert$;
CREATE TRIGGER work_order_repair_round_insert_guard
 BEFORE INSERT ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_round_insert();

CREATE FUNCTION app.protect_work_order_repair_round() RETURNS trigger LANGUAGE plpgsql AS $repair_round_update$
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
    OR NEW.row_version<>OLD.row_version+1
    OR OLD.status<>'IN_PROGRESS' OR NEW.status<>'SUBMITTED'
    OR NEW.submitted_at IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only a submitted repair round transition backed by a submission and event is permitted';
 END IF;
 RETURN NEW;
END $repair_round_update$;
CREATE TRIGGER work_order_repair_round_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_round();

CREATE FUNCTION app.validate_work_order_repair_record_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24); accepted_at TIMESTAMPTZ;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.actor_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.actor_id) THEN
   RAISE EXCEPTION 'Repair records require the current technician and an active repair round';
 END IF;
 IF NEW.record_type='TASK_ACCEPTED' THEN
   SELECT a.responded_at INTO accepted_at
   FROM app.work_order_repair_rounds r
   JOIN app.work_order_assignments a ON a.id=r.assignment_id
   WHERE r.id=NEW.repair_round_id AND a.status='ACCEPTED'
     AND a.responded_by=NEW.actor_id AND a.assigned_to=NEW.actor_id;
   IF accepted_at IS NULL THEN
     RAISE EXCEPTION 'Task acceptance timeline records require the accepted current assignment';
   END IF;
   NEW.created_at:=accepted_at;
 END IF;
 IF NEW.record_type='STARTED' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code='REPAIR_ROUND_STARTED'
     AND e.actor_id=NEW.actor_id AND e.details->>'repairRoundId'=NEW.repair_round_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'A start record requires a matching repair-start event';
 END IF;
 IF NEW.record_type='ARRIVAL_CONFIRMED' AND (
   COALESCE(NEW.metadata->>'arrivalMethod','') NOT IN ('GPS','MANUAL')
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Arrival confirmation requires GPS or an explained manual confirmation';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type<>'CORRECTION'
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';
),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_safety_assessment_no UNIQUE(repair_round_id,assessment_no),
 CONSTRAINT uq_work_order_repair_safety_assessment_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_safety_latest
 ON app.work_order_repair_safety_assessments(repair_round_id,assessment_no DESC);

CREATE FUNCTION app.validate_work_order_repair_safety_assessment_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        item_count INTEGER; distinct_count INTEGER; expected_no INTEGER;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA') THEN
   RAISE EXCEPTION 'Safety assessment requires the current technician and active repair round';
 END IF;
 SELECT count(*) INTO item_count FROM app.work_order_repair_safety_items WHERE active;
 IF jsonb_typeof(NEW.checks)<>'array' OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active safety checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT submitted.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS submitted(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1
   FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_repair_safety_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'outcome','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'outcome'='NOT_APPLICABLE')
      OR (submitted.value->>'outcome'='NOT_APPLICABLE'
          AND length(btrim(COALESCE(submitted.value->>'explanation','')))=0)
      OR (submitted.value->>'outcome'='FAIL'
          AND length(btrim(COALESCE(submitted.value->>'explanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Safety checklist outcomes are invalid or a required explanation is missing';
 END IF;
 SELECT COALESCE(max(assessment_no),0)+1 INTO expected_no
 FROM app.work_order_repair_safety_assessments WHERE repair_round_id=NEW.repair_round_id;
 IF NEW.assessment_no<>expected_no THEN
   RAISE EXCEPTION 'Safety assessment sequence is invalid';
 END IF;
 NEW.assessment_status:=CASE WHEN EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS item(value)
   WHERE item.value->>'outcome'='FAIL'
 ) THEN 'BLOCKED' ELSE 'CLEARED' END;
 RETURN NEW;
END $repair_safety_insert$;
CREATE TRIGGER work_order_repair_safety_assessment_insert_guard
 BEFORE INSERT ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_safety_assessment_insert();

CREATE FUNCTION app.protect_work_order_repair_safety_assessment()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_update$
BEGIN
 RAISE EXCEPTION 'Repair safety assessments are append-only';
END $repair_safety_update$;
CREATE TRIGGER work_order_repair_safety_assessment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_safety_assessment();

CREATE TABLE app.work_order_repair_submissions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 diagnosis VARCHAR(2000) NOT NULL CHECK(length(btrim(diagnosis))>0),
 action_taken VARCHAR(3000) NOT NULL CHECK(length(btrim(action_taken))>0),
 result_summary VARCHAR(2000) NOT NULL CHECK(length(btrim(result_summary))>0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_submission_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_repair_submission_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_submissions_order
 ON app.work_order_repair_submissions(work_order_id,submitted_at,id);

CREATE FUNCTION app.validate_work_order_repair_round_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_round_insert$
DECLARE order_status VARCHAR(32); order_technician BIGINT; assignment_status VARCHAR(24);
        assigned_technician BIGINT; expected_round INTEGER;
BEGIN
 IF NEW.status<>'IN_PROGRESS' OR NEW.submitted_at IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'A new repair round must begin in progress';
 END IF;
 SELECT status,current_technician_user_id INTO order_status,order_technician
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,assigned_to INTO assignment_status,assigned_technician
 FROM app.work_order_assignments WHERE id=NEW.assignment_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(round_no),0)+1 INTO expected_round
 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id;
 IF order_status<>'DISPATCHED' OR order_technician IS DISTINCT FROM NEW.technician_user_id
    OR assignment_status<>'ACCEPTED' OR assigned_technician IS DISTINCT FROM NEW.technician_user_id
    OR NEW.round_no<>expected_round OR EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS'
    ) THEN
   RAISE EXCEPTION 'A repair round requires the current accepted technician assignment and next round number';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA'
    ) THEN
   RAISE EXCEPTION 'The technician must remain active and cover the work-order service region';
 END IF;
 RETURN NEW;
END $repair_round_insert$;
CREATE TRIGGER work_order_repair_round_insert_guard
 BEFORE INSERT ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_round_insert();

CREATE FUNCTION app.protect_work_order_repair_round() RETURNS trigger LANGUAGE plpgsql AS $repair_round_update$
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
    OR NEW.row_version<>OLD.row_version+1
    OR OLD.status<>'IN_PROGRESS' OR NEW.status<>'SUBMITTED'
    OR NEW.submitted_at IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only a submitted repair round transition backed by a submission and event is permitted';
 END IF;
 RETURN NEW;
END $repair_round_update$;
CREATE TRIGGER work_order_repair_round_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_round();

CREATE FUNCTION app.validate_work_order_repair_record_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24); accepted_at TIMESTAMPTZ;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.actor_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.actor_id) THEN
   RAISE EXCEPTION 'Repair records require the current technician and an active repair round';
 END IF;
 IF NEW.record_type='TASK_ACCEPTED' THEN
   SELECT a.responded_at INTO accepted_at
   FROM app.work_order_repair_rounds r
   JOIN app.work_order_assignments a ON a.id=r.assignment_id
   WHERE r.id=NEW.repair_round_id AND a.status='ACCEPTED'
     AND a.responded_by=NEW.actor_id AND a.assigned_to=NEW.actor_id;
   IF accepted_at IS NULL THEN
     RAISE EXCEPTION 'Task acceptance timeline records require the accepted current assignment';
   END IF;
   NEW.created_at:=accepted_at;
 END IF;
 IF NEW.record_type='STARTED' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code='REPAIR_ROUND_STARTED'
     AND e.actor_id=NEW.actor_id AND e.details->>'repairRoundId'=NEW.repair_round_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'A start record requires a matching repair-start event';
 END IF;
 IF NEW.record_type='ARRIVAL_CONFIRMED' AND (
   COALESCE(NEW.metadata->>'arrivalMethod','') NOT IN ('GPS','MANUAL')
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Arrival confirmation requires GPS or an explained manual confirmation';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type<>'CORRECTION'
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';

       OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments a
         WHERE a.id=CASE WHEN COALESCE(NEW.metadata->>'arrivalEvidenceAttachmentId','') ~ '^[0-9]{1,18}
   ))
 ) THEN
   RAISE EXCEPTION 'Manual arrival confirmation requires an available arrival photo and explanation';
 END IF;
 IF NEW.record_type NOT IN ('TASK_ACCEPTED','STARTED','ARRIVAL_CONFIRMED') AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_safety_assessments s
   WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
     AND s.assessment_no=(SELECT max(latest.assessment_no)
       FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=NEW.repair_round_id)
 ) THEN
   RAISE EXCEPTION 'A cleared safety assessment is required before repair work records';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type NOT IN ('CORRECTION','TASK_ACCEPTED','STARTED')
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 diagnosis VARCHAR(2000) NOT NULL CHECK(length(btrim(diagnosis))>0),
 action_taken VARCHAR(3000) NOT NULL CHECK(length(btrim(action_taken))>0),
 result_summary VARCHAR(2000) NOT NULL CHECK(length(btrim(result_summary))>0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_submission_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_repair_submission_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_submissions_order
 ON app.work_order_repair_submissions(work_order_id,submitted_at,id);

CREATE FUNCTION app.validate_work_order_repair_round_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_round_insert$
DECLARE order_status VARCHAR(32); order_technician BIGINT; assignment_status VARCHAR(24);
        assigned_technician BIGINT; expected_round INTEGER;
BEGIN
 IF NEW.status<>'IN_PROGRESS' OR NEW.submitted_at IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'A new repair round must begin in progress';
 END IF;
 SELECT status,current_technician_user_id INTO order_status,order_technician
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,assigned_to INTO assignment_status,assigned_technician
 FROM app.work_order_assignments WHERE id=NEW.assignment_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(round_no),0)+1 INTO expected_round
 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id;
 IF order_status<>'DISPATCHED' OR order_technician IS DISTINCT FROM NEW.technician_user_id
    OR assignment_status<>'ACCEPTED' OR assigned_technician IS DISTINCT FROM NEW.technician_user_id
    OR NEW.round_no<>expected_round OR EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS'
    ) THEN
   RAISE EXCEPTION 'A repair round requires the current accepted technician assignment and next round number';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA'
    ) THEN
   RAISE EXCEPTION 'The technician must remain active and cover the work-order service region';
 END IF;
 RETURN NEW;
END $repair_round_insert$;
CREATE TRIGGER work_order_repair_round_insert_guard
 BEFORE INSERT ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_round_insert();

CREATE FUNCTION app.protect_work_order_repair_round() RETURNS trigger LANGUAGE plpgsql AS $repair_round_update$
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
    OR NEW.row_version<>OLD.row_version+1
    OR OLD.status<>'IN_PROGRESS' OR NEW.status<>'SUBMITTED'
    OR NEW.submitted_at IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only a submitted repair round transition backed by a submission and event is permitted';
 END IF;
 RETURN NEW;
END $repair_round_update$;
CREATE TRIGGER work_order_repair_round_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_round();

CREATE FUNCTION app.validate_work_order_repair_record_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24); accepted_at TIMESTAMPTZ;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.actor_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.actor_id) THEN
   RAISE EXCEPTION 'Repair records require the current technician and an active repair round';
 END IF;
 IF NEW.record_type='TASK_ACCEPTED' THEN
   SELECT a.responded_at INTO accepted_at
   FROM app.work_order_repair_rounds r
   JOIN app.work_order_assignments a ON a.id=r.assignment_id
   WHERE r.id=NEW.repair_round_id AND a.status='ACCEPTED'
     AND a.responded_by=NEW.actor_id AND a.assigned_to=NEW.actor_id;
   IF accepted_at IS NULL THEN
     RAISE EXCEPTION 'Task acceptance timeline records require the accepted current assignment';
   END IF;
   NEW.created_at:=accepted_at;
 END IF;
 IF NEW.record_type='STARTED' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code='REPAIR_ROUND_STARTED'
     AND e.actor_id=NEW.actor_id AND e.details->>'repairRoundId'=NEW.repair_round_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'A start record requires a matching repair-start event';
 END IF;
 IF NEW.record_type='ARRIVAL_CONFIRMED' AND (
   COALESCE(NEW.metadata->>'arrivalMethod','') NOT IN ('GPS','MANUAL')
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Arrival confirmation requires GPS or an explained manual confirmation';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type<>'CORRECTION'
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';
),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_safety_assessment_no UNIQUE(repair_round_id,assessment_no),
 CONSTRAINT uq_work_order_repair_safety_assessment_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_safety_latest
 ON app.work_order_repair_safety_assessments(repair_round_id,assessment_no DESC);

CREATE FUNCTION app.validate_work_order_repair_safety_assessment_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        item_count INTEGER; distinct_count INTEGER; expected_no INTEGER;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA') THEN
   RAISE EXCEPTION 'Safety assessment requires the current technician and active repair round';
 END IF;
 SELECT count(*) INTO item_count FROM app.work_order_repair_safety_items WHERE active;
 IF jsonb_typeof(NEW.checks)<>'array' OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active safety checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1
   FROM jsonb_array_elements(NEW.checks) submitted
   LEFT JOIN app.work_order_repair_safety_items item
     ON item.item_code=submitted->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted->>'outcome','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted->>'outcome'='NOT_APPLICABLE')
      OR (submitted->>'outcome'='NOT_APPLICABLE'
          AND length(btrim(COALESCE(submitted->>'explanation','')))=0)
      OR (submitted->>'outcome'='FAIL'
          AND length(btrim(COALESCE(submitted->>'explanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Safety checklist outcomes are invalid or a required explanation is missing';
 END IF;
 SELECT COALESCE(max(assessment_no),0)+1 INTO expected_no
 FROM app.work_order_repair_safety_assessments WHERE repair_round_id=NEW.repair_round_id;
 IF NEW.assessment_no<>expected_no THEN
   RAISE EXCEPTION 'Safety assessment sequence is invalid';
 END IF;
 NEW.assessment_status:=CASE WHEN EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) item
   WHERE item->>'outcome'='FAIL'
 ) THEN 'BLOCKED' ELSE 'CLEARED' END;
 RETURN NEW;
END $repair_safety_insert$;
CREATE TRIGGER work_order_repair_safety_assessment_insert_guard
 BEFORE INSERT ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_safety_assessment_insert();

CREATE FUNCTION app.protect_work_order_repair_safety_assessment()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_update$
BEGIN
 RAISE EXCEPTION 'Repair safety assessments are append-only';
END $repair_safety_update$;
CREATE TRIGGER work_order_repair_safety_assessment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_safety_assessment();

CREATE TABLE app.work_order_repair_submissions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 diagnosis VARCHAR(2000) NOT NULL CHECK(length(btrim(diagnosis))>0),
 action_taken VARCHAR(3000) NOT NULL CHECK(length(btrim(action_taken))>0),
 result_summary VARCHAR(2000) NOT NULL CHECK(length(btrim(result_summary))>0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_submission_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_repair_submission_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_submissions_order
 ON app.work_order_repair_submissions(work_order_id,submitted_at,id);

CREATE FUNCTION app.validate_work_order_repair_round_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_round_insert$
DECLARE order_status VARCHAR(32); order_technician BIGINT; assignment_status VARCHAR(24);
        assigned_technician BIGINT; expected_round INTEGER;
BEGIN
 IF NEW.status<>'IN_PROGRESS' OR NEW.submitted_at IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'A new repair round must begin in progress';
 END IF;
 SELECT status,current_technician_user_id INTO order_status,order_technician
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,assigned_to INTO assignment_status,assigned_technician
 FROM app.work_order_assignments WHERE id=NEW.assignment_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(round_no),0)+1 INTO expected_round
 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id;
 IF order_status<>'DISPATCHED' OR order_technician IS DISTINCT FROM NEW.technician_user_id
    OR assignment_status<>'ACCEPTED' OR assigned_technician IS DISTINCT FROM NEW.technician_user_id
    OR NEW.round_no<>expected_round OR EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS'
    ) THEN
   RAISE EXCEPTION 'A repair round requires the current accepted technician assignment and next round number';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA'
    ) THEN
   RAISE EXCEPTION 'The technician must remain active and cover the work-order service region';
 END IF;
 RETURN NEW;
END $repair_round_insert$;
CREATE TRIGGER work_order_repair_round_insert_guard
 BEFORE INSERT ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_round_insert();

CREATE FUNCTION app.protect_work_order_repair_round() RETURNS trigger LANGUAGE plpgsql AS $repair_round_update$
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
    OR NEW.row_version<>OLD.row_version+1
    OR OLD.status<>'IN_PROGRESS' OR NEW.status<>'SUBMITTED'
    OR NEW.submitted_at IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only a submitted repair round transition backed by a submission and event is permitted';
 END IF;
 RETURN NEW;
END $repair_round_update$;
CREATE TRIGGER work_order_repair_round_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_round();

CREATE FUNCTION app.validate_work_order_repair_record_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24); accepted_at TIMESTAMPTZ;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.actor_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.actor_id) THEN
   RAISE EXCEPTION 'Repair records require the current technician and an active repair round';
 END IF;
 IF NEW.record_type='TASK_ACCEPTED' THEN
   SELECT a.responded_at INTO accepted_at
   FROM app.work_order_repair_rounds r
   JOIN app.work_order_assignments a ON a.id=r.assignment_id
   WHERE r.id=NEW.repair_round_id AND a.status='ACCEPTED'
     AND a.responded_by=NEW.actor_id AND a.assigned_to=NEW.actor_id;
   IF accepted_at IS NULL THEN
     RAISE EXCEPTION 'Task acceptance timeline records require the accepted current assignment';
   END IF;
   NEW.created_at:=accepted_at;
 END IF;
 IF NEW.record_type='STARTED' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code='REPAIR_ROUND_STARTED'
     AND e.actor_id=NEW.actor_id AND e.details->>'repairRoundId'=NEW.repair_round_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'A start record requires a matching repair-start event';
 END IF;
 IF NEW.record_type='ARRIVAL_CONFIRMED' AND (
   COALESCE(NEW.metadata->>'arrivalMethod','') NOT IN ('GPS','MANUAL')
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Arrival confirmation requires GPS or an explained manual confirmation';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type<>'CORRECTION'
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';

                         THEN (NEW.metadata->>'arrivalEvidenceAttachmentId')::bigint ELSE NULL END
           AND a.work_order_id=NEW.work_order_id AND a.repair_round_id=NEW.repair_round_id
           AND a.uploader_user_id=NEW.actor_id AND a.evidence_type='ARRIVAL' AND a.status='AVAILABLE')
   ))
 ) THEN
   RAISE EXCEPTION 'Manual arrival confirmation requires an available arrival photo and explanation';
 END IF;
 IF NEW.record_type NOT IN ('TASK_ACCEPTED','STARTED','ARRIVAL_CONFIRMED') AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_safety_assessments s
   WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
     AND s.assessment_no=(SELECT max(latest.assessment_no)
       FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=NEW.repair_round_id)
 ) THEN
   RAISE EXCEPTION 'A cleared safety assessment is required before repair work records';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type NOT IN ('CORRECTION','TASK_ACCEPTED','STARTED')
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 diagnosis VARCHAR(2000) NOT NULL CHECK(length(btrim(diagnosis))>0),
 action_taken VARCHAR(3000) NOT NULL CHECK(length(btrim(action_taken))>0),
 result_summary VARCHAR(2000) NOT NULL CHECK(length(btrim(result_summary))>0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_submission_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_repair_submission_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_submissions_order
 ON app.work_order_repair_submissions(work_order_id,submitted_at,id);

CREATE FUNCTION app.validate_work_order_repair_round_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_round_insert$
DECLARE order_status VARCHAR(32); order_technician BIGINT; assignment_status VARCHAR(24);
        assigned_technician BIGINT; expected_round INTEGER;
BEGIN
 IF NEW.status<>'IN_PROGRESS' OR NEW.submitted_at IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'A new repair round must begin in progress';
 END IF;
 SELECT status,current_technician_user_id INTO order_status,order_technician
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,assigned_to INTO assignment_status,assigned_technician
 FROM app.work_order_assignments WHERE id=NEW.assignment_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(round_no),0)+1 INTO expected_round
 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id;
 IF order_status<>'DISPATCHED' OR order_technician IS DISTINCT FROM NEW.technician_user_id
    OR assignment_status<>'ACCEPTED' OR assigned_technician IS DISTINCT FROM NEW.technician_user_id
    OR NEW.round_no<>expected_round OR EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS'
    ) THEN
   RAISE EXCEPTION 'A repair round requires the current accepted technician assignment and next round number';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA'
    ) THEN
   RAISE EXCEPTION 'The technician must remain active and cover the work-order service region';
 END IF;
 RETURN NEW;
END $repair_round_insert$;
CREATE TRIGGER work_order_repair_round_insert_guard
 BEFORE INSERT ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_round_insert();

CREATE FUNCTION app.protect_work_order_repair_round() RETURNS trigger LANGUAGE plpgsql AS $repair_round_update$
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
    OR NEW.row_version<>OLD.row_version+1
    OR OLD.status<>'IN_PROGRESS' OR NEW.status<>'SUBMITTED'
    OR NEW.submitted_at IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only a submitted repair round transition backed by a submission and event is permitted';
 END IF;
 RETURN NEW;
END $repair_round_update$;
CREATE TRIGGER work_order_repair_round_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_round();

CREATE FUNCTION app.validate_work_order_repair_record_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24); accepted_at TIMESTAMPTZ;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.actor_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.actor_id) THEN
   RAISE EXCEPTION 'Repair records require the current technician and an active repair round';
 END IF;
 IF NEW.record_type='TASK_ACCEPTED' THEN
   SELECT a.responded_at INTO accepted_at
   FROM app.work_order_repair_rounds r
   JOIN app.work_order_assignments a ON a.id=r.assignment_id
   WHERE r.id=NEW.repair_round_id AND a.status='ACCEPTED'
     AND a.responded_by=NEW.actor_id AND a.assigned_to=NEW.actor_id;
   IF accepted_at IS NULL THEN
     RAISE EXCEPTION 'Task acceptance timeline records require the accepted current assignment';
   END IF;
   NEW.created_at:=accepted_at;
 END IF;
 IF NEW.record_type='STARTED' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code='REPAIR_ROUND_STARTED'
     AND e.actor_id=NEW.actor_id AND e.details->>'repairRoundId'=NEW.repair_round_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'A start record requires a matching repair-start event';
 END IF;
 IF NEW.record_type='ARRIVAL_CONFIRMED' AND (
   COALESCE(NEW.metadata->>'arrivalMethod','') NOT IN ('GPS','MANUAL')
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Arrival confirmation requires GPS or an explained manual confirmation';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type<>'CORRECTION'
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';
),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_safety_assessment_no UNIQUE(repair_round_id,assessment_no),
 CONSTRAINT uq_work_order_repair_safety_assessment_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_safety_latest
 ON app.work_order_repair_safety_assessments(repair_round_id,assessment_no DESC);

CREATE FUNCTION app.validate_work_order_repair_safety_assessment_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        item_count INTEGER; distinct_count INTEGER; expected_no INTEGER;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA') THEN
   RAISE EXCEPTION 'Safety assessment requires the current technician and active repair round';
 END IF;
 SELECT count(*) INTO item_count FROM app.work_order_repair_safety_items WHERE active;
 IF jsonb_typeof(NEW.checks)<>'array' OR jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active safety checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1
   FROM jsonb_array_elements(NEW.checks) submitted
   LEFT JOIN app.work_order_repair_safety_items item
     ON item.item_code=submitted->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted->>'outcome','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted->>'outcome'='NOT_APPLICABLE')
      OR (submitted->>'outcome'='NOT_APPLICABLE'
          AND length(btrim(COALESCE(submitted->>'explanation','')))=0)
      OR (submitted->>'outcome'='FAIL'
          AND length(btrim(COALESCE(submitted->>'explanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Safety checklist outcomes are invalid or a required explanation is missing';
 END IF;
 SELECT COALESCE(max(assessment_no),0)+1 INTO expected_no
 FROM app.work_order_repair_safety_assessments WHERE repair_round_id=NEW.repair_round_id;
 IF NEW.assessment_no<>expected_no THEN
   RAISE EXCEPTION 'Safety assessment sequence is invalid';
 END IF;
 NEW.assessment_status:=CASE WHEN EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) item
   WHERE item->>'outcome'='FAIL'
 ) THEN 'BLOCKED' ELSE 'CLEARED' END;
 RETURN NEW;
END $repair_safety_insert$;
CREATE TRIGGER work_order_repair_safety_assessment_insert_guard
 BEFORE INSERT ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_safety_assessment_insert();

CREATE FUNCTION app.protect_work_order_repair_safety_assessment()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_update$
BEGIN
 RAISE EXCEPTION 'Repair safety assessments are append-only';
END $repair_safety_update$;
CREATE TRIGGER work_order_repair_safety_assessment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_safety_assessment();

CREATE TABLE app.work_order_repair_submissions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 work_order_id BIGINT NOT NULL REFERENCES app.work_orders(id),
 repair_round_id BIGINT NOT NULL REFERENCES app.work_order_repair_rounds(id),
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 diagnosis VARCHAR(2000) NOT NULL CHECK(length(btrim(diagnosis))>0),
 action_taken VARCHAR(3000) NOT NULL CHECK(length(btrim(action_taken))>0),
 result_summary VARCHAR(2000) NOT NULL CHECK(length(btrim(result_summary))>0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT uq_work_order_repair_submission_round UNIQUE(repair_round_id),
 CONSTRAINT uq_work_order_repair_submission_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_submissions_order
 ON app.work_order_repair_submissions(work_order_id,submitted_at,id);

CREATE FUNCTION app.validate_work_order_repair_round_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_round_insert$
DECLARE order_status VARCHAR(32); order_technician BIGINT; assignment_status VARCHAR(24);
        assigned_technician BIGINT; expected_round INTEGER;
BEGIN
 IF NEW.status<>'IN_PROGRESS' OR NEW.submitted_at IS NOT NULL OR NEW.row_version<>0 THEN
   RAISE EXCEPTION 'A new repair round must begin in progress';
 END IF;
 SELECT status,current_technician_user_id INTO order_status,order_technician
 FROM app.work_orders WHERE id=NEW.work_order_id FOR UPDATE;
 SELECT status,assigned_to INTO assignment_status,assigned_technician
 FROM app.work_order_assignments WHERE id=NEW.assignment_id AND work_order_id=NEW.work_order_id FOR UPDATE;
 SELECT COALESCE(max(round_no),0)+1 INTO expected_round
 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id;
 IF order_status<>'DISPATCHED' OR order_technician IS DISTINCT FROM NEW.technician_user_id
    OR assignment_status<>'ACCEPTED' OR assigned_technician IS DISTINCT FROM NEW.technician_user_id
    OR NEW.round_no<>expected_round OR EXISTS(
      SELECT 1 FROM app.work_order_repair_rounds WHERE work_order_id=NEW.work_order_id AND status='IN_PROGRESS'
    ) THEN
   RAISE EXCEPTION 'A repair round requires the current accepted technician assignment and next round number';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM app.users WHERE id=NEW.technician_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(
      SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.technician_user_id AND m.membership_type='SERVICE_AREA'
    ) THEN
   RAISE EXCEPTION 'The technician must remain active and cover the work-order service region';
 END IF;
 RETURN NEW;
END $repair_round_insert$;
CREATE TRIGGER work_order_repair_round_insert_guard
 BEFORE INSERT ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_round_insert();

CREATE FUNCTION app.protect_work_order_repair_round() RETURNS trigger LANGUAGE plpgsql AS $repair_round_update$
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
    OR NEW.row_version<>OLD.row_version+1
    OR OLD.status<>'IN_PROGRESS' OR NEW.status<>'SUBMITTED'
    OR NEW.submitted_at IS NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_repair_submissions s
      WHERE s.repair_round_id=OLD.id AND s.work_order_id=OLD.work_order_id
        AND s.technician_user_id=OLD.technician_user_id AND s.submitted_at=NEW.submitted_at
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.work_order_events e
      WHERE e.work_order_id=OLD.work_order_id AND e.event_code='REPAIR_SUBMITTED'
        AND e.actor_id=OLD.technician_user_id AND e.details->>'repairRoundId'=OLD.id::text
        AND e.created_at>=transaction_timestamp()
    ) THEN
   RAISE EXCEPTION 'Only a submitted repair round transition backed by a submission and event is permitted';
 END IF;
 RETURN NEW;
END $repair_round_update$;
CREATE TRIGGER work_order_repair_round_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_rounds
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_round();

CREATE FUNCTION app.validate_work_order_repair_record_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24); accepted_at TIMESTAMPTZ;
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.actor_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.actor_id) THEN
   RAISE EXCEPTION 'Repair records require the current technician and an active repair round';
 END IF;
 IF NEW.record_type='TASK_ACCEPTED' THEN
   SELECT a.responded_at INTO accepted_at
   FROM app.work_order_repair_rounds r
   JOIN app.work_order_assignments a ON a.id=r.assignment_id
   WHERE r.id=NEW.repair_round_id AND a.status='ACCEPTED'
     AND a.responded_by=NEW.actor_id AND a.assigned_to=NEW.actor_id;
   IF accepted_at IS NULL THEN
     RAISE EXCEPTION 'Task acceptance timeline records require the accepted current assignment';
   END IF;
   NEW.created_at:=accepted_at;
 END IF;
 IF NEW.record_type='STARTED' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_events e
   WHERE e.work_order_id=NEW.work_order_id AND e.event_code='REPAIR_ROUND_STARTED'
     AND e.actor_id=NEW.actor_id AND e.details->>'repairRoundId'=NEW.repair_round_id::text
     AND e.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'A start record requires a matching repair-start event';
 END IF;
 IF NEW.record_type='ARRIVAL_CONFIRMED' AND (
   COALESCE(NEW.metadata->>'arrivalMethod','') NOT IN ('GPS','MANUAL')
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0)
 ) THEN
   RAISE EXCEPTION 'Arrival confirmation requires GPS or an explained manual confirmation';
 END IF;
 IF NEW.record_type='CORRECTION' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_records old
   WHERE old.id=NEW.corrects_record_id AND old.repair_round_id=NEW.repair_round_id
     AND old.record_type<>'CORRECTION'
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;
CREATE TRIGGER work_order_repair_record_insert_guard
 BEFORE INSERT ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_record_insert();

CREATE FUNCTION app.protect_work_order_repair_record() RETURNS trigger LANGUAGE plpgsql AS $repair_record_update$
BEGIN
 RAISE EXCEPTION 'Repair timeline records are append-only';
END $repair_record_update$;
CREATE TRIGGER work_order_repair_record_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_records
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_record();

CREATE FUNCTION app.validate_work_order_repair_attachment_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
        existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE'; END IF;
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id) THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Repair evidence quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
 WHERE uploader_user_id=NEW.uploader_user_id AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
 RETURN NEW;
END $repair_attachment_insert$;
CREATE TRIGGER work_order_repair_attachment_insert_guard
 BEFORE INSERT ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_attachment_insert();

CREATE FUNCTION app.protect_work_order_repair_attachment() RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Repair evidence is append-only'; END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.work_order_id IS DISTINCT FROM OLD.work_order_id
    OR NEW.repair_round_id IS DISTINCT FROM OLD.repair_round_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for repair evidence';
 END IF;
 RETURN NEW;
END $repair_attachment_update$;
CREATE TRIGGER work_order_repair_attachment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_attachment();

CREATE FUNCTION app.validate_work_order_repair_submission_insert() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id AND status='AVAILABLE') THEN
   RAISE EXCEPTION 'Repair submission requires the current technician, active round and at least one available image attachment';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;
CREATE TRIGGER work_order_repair_submission_insert_guard
 BEFORE INSERT ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_submission_insert();

CREATE FUNCTION app.protect_work_order_repair_submission() RETURNS trigger LANGUAGE plpgsql AS $repair_submission_update$
BEGIN
 RAISE EXCEPTION 'Repair submissions are immutable';
END $repair_submission_update$;
CREATE TRIGGER work_order_repair_submission_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_submissions
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_submission();

-- Extend D4-1's transition guard without weakening D3 snapshots, dispatch history or priority controls.
CREATE OR REPLACE FUNCTION app.validate_work_order_update() RETURNS trigger LANGUAGE plpgsql AS $work_order_update$
DECLARE
 assignment_id BIGINT;
 assignment_status VARCHAR(24);
 assignment_actor BIGINT;
 required_event VARCHAR(40);
 repair_round_id BIGINT;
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

 RAISE EXCEPTION 'Only audited D3/D4 work-order transitions are permitted';
END $work_order_update$;

-- Runtime can append and read repair history, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_rounds FROM app_runtime;
GRANT SELECT ON app.work_order_repair_rounds TO app_runtime;
GRANT INSERT (work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest)
 ON app.work_order_repair_rounds TO app_runtime;
GRANT UPDATE(status,submitted_at,row_version) ON app.work_order_repair_rounds TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_rounds_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_records FROM app_runtime;
GRANT SELECT ON app.work_order_repair_records TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
 correction_reason,actor_id,idempotency_key,request_digest)
 ON app.work_order_repair_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_attachments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_attachments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
 media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.work_order_repair_attachments TO app_runtime;
GRANT UPDATE(status) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_attachments_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_submissions FROM app_runtime;
GRANT SELECT ON app.work_order_repair_submissions TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,
 result_summary,idempotency_key,request_digest)
 ON app.work_order_repair_submissions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_submissions_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_rounds IS
 'One repair round per accepted assignment; the first round begins only when the technician explicitly starts work.';
COMMENT ON TABLE app.work_order_repair_records IS
 'Append-only repair timeline. Corrections append a new record and never overwrite original evidence.';
COMMENT ON TABLE app.work_order_repair_attachments IS
 'Private, normalized image evidence bound to a work order, repair round and uploading technician.';
COMMENT ON TABLE app.work_order_repair_submissions IS
 'Immutable repair result submission. Requires diagnosis, action, result and at least one available post-repair image.';
