-- D4-3 follow-up: enforce the safety checklist and distinguish arrival from post-repair evidence.
-- V1-V13 remain immutable. Existing V13 attachments are classified as repair-result evidence.
-- V13's append-only trigger allows only PENDING_STORAGE -> AVAILABLE. Temporarily disable
-- that trigger so this schema-only backfill can classify already-published legacy evidence.
ALTER TABLE app.work_order_repair_attachments DISABLE TRIGGER work_order_repair_attachment_update_guard;
ALTER TABLE app.work_order_repair_attachments ADD COLUMN evidence_type VARCHAR(24);
UPDATE app.work_order_repair_attachments SET evidence_type='REPAIR_RESULT' WHERE evidence_type IS NULL;
ALTER TABLE app.work_order_repair_attachments ALTER COLUMN evidence_type SET NOT NULL;
ALTER TABLE app.work_order_repair_attachments
 ADD CONSTRAINT ck_work_order_repair_attachment_evidence_type
 CHECK(evidence_type IN ('ARRIVAL','REPAIR_RESULT'));
ALTER TABLE app.work_order_repair_attachments ENABLE TRIGGER work_order_repair_attachment_update_guard;

CREATE TABLE app.work_order_repair_safety_items (
 item_code VARCHAR(40) PRIMARY KEY,label VARCHAR(160) NOT NULL CHECK(length(btrim(label))>0),is_critical BOOLEAN NOT NULL,
 sort_order INTEGER NOT NULL UNIQUE CHECK(sort_order>0),active BOOLEAN NOT NULL DEFAULT TRUE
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
 assessment_status VARCHAR(16) NOT NULL DEFAULT 'BLOCKED' CHECK(assessment_status IN ('BLOCKED','CLEARED')),
 checks JSONB NOT NULL CHECK(jsonb_typeof(checks)='array'),
 checked_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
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
 IF NOT EXISTS(SELECT 1 FROM app.work_order_repair_records
   WHERE repair_round_id=NEW.repair_round_id AND record_type='ARRIVAL_CONFIRMED') THEN
   RAISE EXCEPTION 'Arrival must be confirmed before the safety assessment';
 END IF;
 SELECT count(*) INTO item_count FROM app.work_order_repair_safety_items WHERE active;
 IF item_count=0 OR NEW.checks IS NULL OR jsonb_typeof(NEW.checks)<>'array' THEN
   RAISE EXCEPTION 'Every active safety checklist item must be answered exactly once';
 END IF;
 IF jsonb_array_length(NEW.checks)<>item_count THEN
   RAISE EXCEPTION 'Every active safety checklist item must be answered exactly once';
 END IF;
 SELECT count(DISTINCT submitted.value->>'itemCode') INTO distinct_count
 FROM jsonb_array_elements(NEW.checks) AS submitted(value);
 IF distinct_count<>item_count OR EXISTS(
   SELECT 1 FROM jsonb_array_elements(NEW.checks) AS submitted(value)
   LEFT JOIN app.work_order_repair_safety_items item
     ON item.item_code=submitted.value->>'itemCode' AND item.active
   WHERE item.item_code IS NULL
      OR COALESCE(submitted.value->>'outcome','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
      OR (item.is_critical AND submitted.value->>'outcome'='NOT_APPLICABLE')
      OR (submitted.value->>'outcome' IN ('NOT_APPLICABLE','FAIL')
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

CREATE OR REPLACE FUNCTION app.validate_work_order_repair_record_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_record_insert$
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
   COALESCE(NEW.metadata->>'arrivalMethod','')<>'MANUAL'
   OR (NEW.metadata->>'arrivalMethod'='MANUAL' AND (
       length(btrim(COALESCE(NEW.metadata->>'arrivalExplanation','')))=0
       OR COALESCE(NEW.metadata->>'arrivalEvidenceAttachmentId','') !~ '^[0-9]+$'
       OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments a
         WHERE a.id=CASE WHEN COALESCE(NEW.metadata->>'arrivalEvidenceAttachmentId','') ~ '^[0-9]{1,18}$'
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
   SELECT 1 FROM app.work_order_repair_records AS prior_record
   WHERE prior_record.id=NEW.corrects_record_id AND prior_record.repair_round_id=NEW.repair_round_id
     AND prior_record.record_type NOT IN ('CORRECTION','TASK_ACCEPTED','STARTED')
 ) THEN
   RAISE EXCEPTION 'A correction must reference an original record in the same repair round';
 END IF;
 RETURN NEW;
END $repair_record_insert$;

CREATE OR REPLACE FUNCTION app.validate_work_order_repair_attachment_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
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
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.uploader_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.uploader_user_id AND m.membership_type='SERVICE_AREA') THEN
   RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
 END IF;
 IF NEW.evidence_type='REPAIR_RESULT' AND NOT EXISTS(
   SELECT 1 FROM app.work_order_repair_safety_assessments s
   WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
     AND s.assessment_no=(SELECT max(latest.assessment_no)
       FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=NEW.repair_round_id)
 ) THEN
   RAISE EXCEPTION 'A cleared safety assessment is required before uploading repair-result evidence';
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

CREATE OR REPLACE FUNCTION app.protect_work_order_repair_attachment()
RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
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
 -- Serialize publication with safety reassessment and round submission.
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.uploader_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.users
      WHERE id=NEW.uploader_user_id AND role_code='TECHNICIAN' AND status='ACTIVE')
    OR NOT EXISTS(SELECT 1 FROM app.user_region_memberships m
      JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
      JOIN app.work_orders w ON w.id=NEW.work_order_id AND a.region_id=w.region_id_snapshot
      WHERE m.user_id=NEW.uploader_user_id AND m.membership_type='SERVICE_AREA') THEN
   RAISE EXCEPTION 'Repair evidence can only be published by the current technician in an active repair round';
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

CREATE OR REPLACE FUNCTION app.validate_work_order_repair_submission_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE round_work_order BIGINT; round_technician BIGINT; round_status VARCHAR(24);
BEGIN
 SELECT work_order_id,technician_user_id,status
 INTO round_work_order,round_technician,round_status
 FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
 IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
    OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
    OR NOT EXISTS(SELECT 1 FROM app.work_orders
      WHERE id=NEW.work_order_id AND status='IN_PROGRESS' AND current_technician_user_id=NEW.technician_user_id)
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_records
      WHERE repair_round_id=NEW.repair_round_id AND record_type='ARRIVAL_CONFIRMED')
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
      WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id
        AND evidence_type='REPAIR_RESULT' AND status='AVAILABLE')
    OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_safety_assessments s
      WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
        AND s.assessment_no=(SELECT max(latest.assessment_no)
          FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=NEW.repair_round_id)) THEN
   RAISE EXCEPTION 'Repair submission requires arrival confirmation, a cleared safety assessment and available post-repair image evidence';
 END IF;
 RETURN NEW;
END $repair_submission_insert$;

GRANT SELECT ON app.work_order_repair_safety_items TO app_runtime;
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_safety_assessments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_safety_assessments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,assessment_no,checks,idempotency_key,request_digest)
 ON app.work_order_repair_safety_assessments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_safety_assessments_id_seq TO app_runtime;
GRANT INSERT (evidence_type) ON app.work_order_repair_attachments TO app_runtime;

COMMENT ON TABLE app.work_order_repair_safety_items IS
 'Baseline repair safety checklist; critical items cannot be marked not applicable.';
COMMENT ON TABLE app.work_order_repair_safety_assessments IS
 'Append-only safety assessments; a blocked latest assessment prevents further work until a cleared reassessment is recorded.';
COMMENT ON COLUMN app.work_order_repair_attachments.evidence_type IS
 'ARRIVAL evidence must be attached to manual arrival confirmation; REPAIR_RESULT evidence is required for submission.';
