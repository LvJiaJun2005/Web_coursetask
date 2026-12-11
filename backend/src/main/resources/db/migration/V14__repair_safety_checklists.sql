-- D4-3 safety controls: mandatory critical checks and purpose-bound repair evidence.
-- V13 remains the immutable base repair schema; V14 adds safety assessments and evidence purpose.

ALTER TABLE app.work_order_repair_attachments
  ADD COLUMN evidence_type VARCHAR(24) NOT NULL DEFAULT 'REPAIR_RESULT'
  CHECK(evidence_type IN ('ARRIVAL','REPAIR_RESULT'));

CREATE TABLE app.work_order_repair_safety_items (
  item_code VARCHAR(40) PRIMARY KEY,
  label VARCHAR(160) NOT NULL CHECK(length(btrim(label))>0),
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
  idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
  request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
  CONSTRAINT uq_work_order_repair_safety_assessment_no UNIQUE(repair_round_id,assessment_no),
  CONSTRAINT uq_work_order_repair_safety_assessment_request UNIQUE(technician_user_id,idempotency_key)
);
CREATE INDEX ix_work_order_repair_safety_assessments_latest
 ON app.work_order_repair_safety_assessments(repair_round_id,assessment_no DESC);

CREATE FUNCTION app.validate_work_order_repair_safety_assessment_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_assessment$
DECLARE
  round_work_order BIGINT;
  round_technician BIGINT;
  round_status VARCHAR(24);
  expected_count INTEGER;
  supplied_count INTEGER;
BEGIN
  SELECT work_order_id,technician_user_id,status
    INTO round_work_order,round_technician,round_status
    FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;

  IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
     OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
     OR NOT EXISTS(SELECT 1 FROM app.work_orders
       WHERE id=NEW.work_order_id AND status='IN_PROGRESS'
         AND current_technician_user_id=NEW.technician_user_id) THEN
    RAISE EXCEPTION 'Safety assessment requires the current technician and active repair round';
  END IF;

  SELECT count(*) INTO expected_count
    FROM app.work_order_repair_safety_items WHERE active;
  SELECT count(*) INTO supplied_count
    FROM jsonb_array_elements(NEW.checks);

  IF expected_count=0 OR supplied_count<>expected_count
     OR (SELECT count(DISTINCT item->>'itemCode')
         FROM jsonb_array_elements(NEW.checks) AS checks(item))<>expected_count
     OR EXISTS(
       SELECT 1
       FROM jsonb_array_elements(NEW.checks) AS checks(item)
       LEFT JOIN app.work_order_repair_safety_items i
         ON i.item_code=item->>'itemCode' AND i.active
       WHERE i.item_code IS NULL
          OR COALESCE(item->>'outcome','') NOT IN ('PASS','FAIL','NOT_APPLICABLE')
          OR (i.is_critical AND item->>'outcome'<>'PASS')
          OR (item->>'outcome' IN ('FAIL','NOT_APPLICABLE')
              AND length(btrim(COALESCE(item->>'explanation','')))=0)
     ) THEN
    RAISE EXCEPTION 'Every active safety item requires a valid and explained assessment';
  END IF;

  NEW.assessment_status:=CASE WHEN EXISTS(
    SELECT 1 FROM jsonb_array_elements(NEW.checks) AS checks(item)
    WHERE item->>'outcome'='FAIL'
  ) THEN 'BLOCKED' ELSE 'CLEARED' END;
  NEW.checked_at:=clock_timestamp();
  RETURN NEW;
END $repair_safety_assessment$;

CREATE TRIGGER work_order_repair_safety_assessment_insert_guard
 BEFORE INSERT ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_repair_safety_assessment_insert();

CREATE FUNCTION app.protect_work_order_repair_safety_assessment()
RETURNS trigger LANGUAGE plpgsql AS $repair_safety_assessment_update$
BEGIN
  RAISE EXCEPTION 'Repair safety assessments are append-only';
END $repair_safety_assessment_update$;

CREATE TRIGGER work_order_repair_safety_assessment_update_guard
 BEFORE UPDATE OR DELETE ON app.work_order_repair_safety_assessments
 FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_repair_safety_assessment();

CREATE OR REPLACE FUNCTION app.validate_work_order_repair_attachment_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_insert$
DECLARE
  round_work_order BIGINT;
  round_technician BIGINT;
  round_status VARCHAR(24);
  existing_count INTEGER;
  existing_bytes BIGINT;
  recent_count INTEGER;
BEGIN
  IF NEW.status<>'PENDING_STORAGE' THEN
    RAISE EXCEPTION 'New repair evidence must begin in PENDING_STORAGE';
  END IF;
  SELECT work_order_id,technician_user_id,status
    INTO round_work_order,round_technician,round_status
    FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
  IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
     OR round_technician<>NEW.uploader_user_id OR round_status<>'IN_PROGRESS'
     OR NOT EXISTS(SELECT 1 FROM app.work_orders
       WHERE id=NEW.work_order_id AND status='IN_PROGRESS'
         AND current_technician_user_id=NEW.uploader_user_id) THEN
    RAISE EXCEPTION 'Repair evidence must belong to the current technician and active repair round';
  END IF;
  IF NEW.evidence_type='REPAIR_RESULT' AND NOT EXISTS(
    SELECT 1 FROM app.work_order_repair_safety_assessments s
    WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
      AND s.assessment_no=(SELECT max(latest.assessment_no)
        FROM app.work_order_repair_safety_assessments latest
        WHERE latest.repair_round_id=NEW.repair_round_id)
  ) THEN
    RAISE EXCEPTION 'A cleared safety assessment is required before repair-result evidence';
  END IF;
  SELECT count(*),COALESCE(sum(byte_size),0)
    INTO existing_count,existing_bytes
    FROM app.work_order_repair_attachments WHERE repair_round_id=NEW.repair_round_id;
  IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
    RAISE EXCEPTION 'Repair evidence quota exceeded';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('repair-attachment-rate:'||NEW.uploader_user_id::text,0));
  SELECT count(*) INTO recent_count FROM app.work_order_repair_attachments
    WHERE uploader_user_id=NEW.uploader_user_id
      AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
  IF recent_count>=20 THEN RAISE EXCEPTION 'Repair evidence rate limit exceeded'; END IF;
  RETURN NEW;
END $repair_attachment_insert$;

CREATE OR REPLACE FUNCTION app.protect_work_order_repair_attachment()
RETURNS trigger LANGUAGE plpgsql AS $repair_attachment_update$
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
  RETURN NEW;
END $repair_attachment_update$;

CREATE OR REPLACE FUNCTION app.validate_work_order_repair_submission_insert()
RETURNS trigger LANGUAGE plpgsql AS $repair_submission_insert$
DECLARE
  round_work_order BIGINT;
  round_technician BIGINT;
  round_status VARCHAR(24);
BEGIN
  SELECT work_order_id,technician_user_id,status
    INTO round_work_order,round_technician,round_status
    FROM app.work_order_repair_rounds WHERE id=NEW.repair_round_id FOR UPDATE;
  IF round_work_order IS NULL OR round_work_order<>NEW.work_order_id
     OR round_technician<>NEW.technician_user_id OR round_status<>'IN_PROGRESS'
     OR NOT EXISTS(SELECT 1 FROM app.work_orders
       WHERE id=NEW.work_order_id AND status='IN_PROGRESS'
         AND current_technician_user_id=NEW.technician_user_id)
     OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_safety_assessments s
       WHERE s.repair_round_id=NEW.repair_round_id AND s.assessment_status='CLEARED'
         AND s.assessment_no=(SELECT max(latest.assessment_no)
           FROM app.work_order_repair_safety_assessments latest
           WHERE latest.repair_round_id=NEW.repair_round_id))
     OR NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
       WHERE repair_round_id=NEW.repair_round_id AND uploader_user_id=NEW.technician_user_id
         AND evidence_type='REPAIR_RESULT' AND status='AVAILABLE') THEN
    RAISE EXCEPTION 'Repair submission requires a cleared safety assessment and available repair-result evidence';
  END IF;
  RETURN NEW;
END $repair_submission_insert$;

REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_safety_items FROM app_runtime;
GRANT SELECT ON app.work_order_repair_safety_items TO app_runtime;
REVOKE INSERT,UPDATE,DELETE ON app.work_order_repair_safety_assessments FROM app_runtime;
GRANT SELECT ON app.work_order_repair_safety_assessments TO app_runtime;
GRANT INSERT (work_order_id,repair_round_id,technician_user_id,assessment_no,checks,idempotency_key,request_digest)
 ON app.work_order_repair_safety_assessments TO app_runtime;
GRANT INSERT (evidence_type) ON app.work_order_repair_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.work_order_repair_safety_assessments_id_seq TO app_runtime;

COMMENT ON TABLE app.work_order_repair_safety_items IS
 'Versionable safety checklist dictionary; critical checks cannot be bypassed.';
COMMENT ON TABLE app.work_order_repair_safety_assessments IS
 'Append-only safety assessments. The database derives BLOCKED/CLEARED from validated checklist answers.';
