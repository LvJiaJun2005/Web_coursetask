-- D4-2: verified technician skills/credentials and immutable, versioned category requirements.
INSERT INTO app.permissions(permission_code,description) VALUES
 ('TECHNICIAN_QUALIFICATION_SUBMIT','Submit own technician skill and credential evidence'),
 ('TECHNICIAN_QUALIFICATION_REVIEW','Review technician qualifications within authorized service regions')
ON CONFLICT (permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'TECHNICIAN','TECHNICIAN_QUALIFICATION_SUBMIT'
ON CONFLICT DO NOTHING;
INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'BUSINESS_ADMIN','TECHNICIAN_QUALIFICATION_REVIEW'
ON CONFLICT DO NOTHING;

CREATE TABLE app.technician_qualifications (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 qualification_code VARCHAR(64) NOT NULL UNIQUE
   CHECK(qualification_code ~ '^[A-Z][A-Z0-9_]{1,63}$'),
 qualification_type VARCHAR(16) NOT NULL CHECK(qualification_type IN ('SKILL','CERTIFICATE')),
 name VARCHAR(120) NOT NULL CHECK(length(btrim(name))>0),
 description VARCHAR(500),
 requires_expiry BOOLEAN NOT NULL DEFAULT false,
 status VARCHAR(16) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','DISABLED')),
 row_version BIGINT NOT NULL DEFAULT 0 CHECK(row_version>=0),
 created_by BIGINT NOT NULL REFERENCES app.users(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 updated_by BIGINT REFERENCES app.users(id),
 updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 change_reason VARCHAR(1000),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 UNIQUE(created_by,idempotency_key),
 CHECK((status='ACTIVE' AND updated_by IS NULL AND change_reason IS NULL AND row_version=0)
    OR (status='DISABLED' AND updated_by IS NOT NULL AND length(btrim(change_reason))>0 AND row_version=1))
);

CREATE FUNCTION app.validate_technician_qualification_catalog() RETURNS trigger LANGUAGE plpgsql AS $qualification_catalog$
BEGIN
 IF TG_OP='INSERT' THEN
   IF NEW.status<>'ACTIVE' OR NEW.row_version<>0 OR NEW.updated_by IS NOT NULL
      OR NEW.change_reason IS NOT NULL
      OR NOT EXISTS(
        SELECT 1 FROM app.users u
        JOIN app.effective_region_permissions p ON p.user_id=u.id
        WHERE u.id=NEW.created_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
          AND p.permission_code='FAULT_CATEGORY_MANAGE' AND p.region_id IS NULL
      ) THEN
     RAISE EXCEPTION 'Qualification catalog entries require an active campus-authorized administrator';
   END IF;
   RETURN NEW;
 END IF;
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Qualification catalog history cannot be deleted';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.qualification_code IS DISTINCT FROM OLD.qualification_code
    OR NEW.qualification_type IS DISTINCT FROM OLD.qualification_type
    OR NEW.name IS DISTINCT FROM OLD.name
    OR NEW.description IS DISTINCT FROM OLD.description
    OR NEW.requires_expiry IS DISTINCT FROM OLD.requires_expiry
    OR NEW.created_by IS DISTINCT FROM OLD.created_by
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR OLD.status<>'ACTIVE' OR NEW.status<>'DISABLED'
    OR NEW.row_version<>OLD.row_version+1
    OR NEW.updated_at<CURRENT_TIMESTAMP
    OR NEW.change_reason IS NULL OR length(btrim(NEW.change_reason))=0
    OR NOT EXISTS(
      SELECT 1 FROM app.users u
      JOIN app.effective_region_permissions p ON p.user_id=u.id
      WHERE u.id=NEW.updated_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
        AND p.permission_code='FAULT_CATEGORY_MANAGE' AND p.region_id IS NULL
    )
    OR EXISTS(
      SELECT 1 FROM app.fault_category_qualification_requirements r
      JOIN app.fault_category_qualification_sets s ON s.id=r.set_id AND s.status='CURRENT'
      WHERE r.qualification_id=OLD.id
    ) THEN
   RAISE EXCEPTION 'Qualification catalog entries may only be disabled with campus authority after removing current requirements';
 END IF;
 RETURN NEW;
END $qualification_catalog$;
CREATE TRIGGER technician_qualification_catalog_guard
 BEFORE INSERT OR UPDATE OR DELETE ON app.technician_qualifications
 FOR EACH ROW EXECUTE FUNCTION app.validate_technician_qualification_catalog();

CREATE TABLE app.technician_qualification_records (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 technician_user_id BIGINT NOT NULL REFERENCES app.users(id),
 qualification_id BIGINT NOT NULL REFERENCES app.technician_qualifications(id),
 region_id BIGINT NOT NULL REFERENCES app.regions(id),
 credential_number VARCHAR(120),
 valid_from DATE NOT NULL DEFAULT CURRENT_DATE,
 valid_until DATE,
 evidence_description VARCHAR(1000) NOT NULL CHECK(length(btrim(evidence_description))>0),
 status VARCHAR(16) NOT NULL DEFAULT 'PENDING' CHECK(status IN ('PENDING','VERIFIED','REJECTED','REVOKED')),
 row_version BIGINT NOT NULL DEFAULT 0 CHECK(row_version>=0),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 UNIQUE(technician_user_id,idempotency_key),
 CHECK(valid_until IS NULL OR valid_until>valid_from)
);
CREATE UNIQUE INDEX uq_technician_qualification_active
 ON app.technician_qualification_records(technician_user_id,qualification_id,region_id)
 WHERE status IN ('PENDING','VERIFIED');
CREATE INDEX ix_technician_qualification_review
 ON app.technician_qualification_records(region_id,status,submitted_at,id);
CREATE INDEX ix_technician_qualification_lookup
 ON app.technician_qualification_records(technician_user_id,region_id,status,qualification_id);

CREATE TABLE app.technician_qualification_reviews (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 record_id BIGINT NOT NULL REFERENCES app.technician_qualification_records(id),
 decision VARCHAR(16) NOT NULL CHECK(decision IN ('APPROVE','REJECT','REVOKE')),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(actor_id,idempotency_key)
);
CREATE INDEX ix_technician_qualification_reviews_record
 ON app.technician_qualification_reviews(record_id,created_at,id);

CREATE FUNCTION app.validate_technician_qualification_record_insert() RETURNS trigger LANGUAGE plpgsql AS $qualification_record_insert$
DECLARE
 expiry_required BOOLEAN;
BEGIN
 SELECT requires_expiry INTO expiry_required
 FROM app.technician_qualifications
 WHERE id=NEW.qualification_id AND status='ACTIVE';
 IF expiry_required IS NULL THEN
   RAISE EXCEPTION 'The selected qualification is unavailable';
 END IF;
 IF expiry_required AND NEW.valid_until IS NULL THEN
   RAISE EXCEPTION 'This qualification requires an expiry date';
 END IF;
 IF NEW.status<>'PENDING' OR NEW.row_version<>0 OR NEW.updated_at<NEW.submitted_at
    OR NOT EXISTS(
      SELECT 1 FROM app.users u
      JOIN app.user_region_memberships m
        ON m.user_id=u.id AND m.membership_type='SERVICE_AREA' AND m.region_id=NEW.region_id
      JOIN app.regions r ON r.id=m.region_id AND r.status='ACTIVE'
      WHERE u.id=NEW.technician_user_id AND u.role_code='TECHNICIAN' AND u.status='ACTIVE'
    ) THEN
   RAISE EXCEPTION 'Qualification evidence must be submitted by an active technician for their assigned service region';
 END IF;
 RETURN NEW;
END $qualification_record_insert$;
CREATE TRIGGER technician_qualification_record_insert_guard
 BEFORE INSERT ON app.technician_qualification_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_technician_qualification_record_insert();

CREATE FUNCTION app.validate_technician_qualification_review_insert() RETURNS trigger LANGUAGE plpgsql AS $qualification_review_insert$
DECLARE
 record_status VARCHAR(16);
 record_region BIGINT;
 record_valid_from DATE;
 record_valid_until DATE;
BEGIN
 SELECT status,region_id,valid_from,valid_until
 INTO record_status,record_region,record_valid_from,record_valid_until
 FROM app.technician_qualification_records WHERE id=NEW.record_id FOR UPDATE;
 IF record_status IS NULL
    OR (NEW.decision IN ('APPROVE','REJECT') AND record_status<>'PENDING')
    OR (NEW.decision='REVOKE' AND record_status<>'VERIFIED')
    OR NOT EXISTS(
      SELECT 1 FROM app.users u
      JOIN app.effective_region_permissions p ON p.user_id=u.id
      JOIN app.active_region_ancestry a
        ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE u.id=NEW.actor_id AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
        AND p.permission_code='TECHNICIAN_QUALIFICATION_REVIEW'
        AND a.region_id=record_region
    )
    OR NOT EXISTS(
      SELECT 1 FROM app.effective_region_permissions p
      JOIN app.active_region_ancestry a
        ON p.region_id IS NULL OR p.region_id=a.ancestor_id
      WHERE p.user_id=NEW.actor_id AND p.permission_code='WORK_ORDER_READ_SCOPED'
        AND a.region_id=record_region
    )
    OR (NEW.decision='APPROVE' AND (
      record_valid_until IS NOT NULL AND record_valid_until<CURRENT_DATE
    )) THEN
   RAISE EXCEPTION 'Qualification review requires an authorized administrator in the record region and a valid status transition';
 END IF;
 RETURN NEW;
END $qualification_review_insert$;
CREATE TRIGGER technician_qualification_review_insert_guard
 BEFORE INSERT ON app.technician_qualification_reviews
 FOR EACH ROW EXECUTE FUNCTION app.validate_technician_qualification_review_insert();

CREATE FUNCTION app.protect_technician_qualification_review() RETURNS trigger LANGUAGE plpgsql AS $qualification_review_append_only$
BEGIN
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Qualification review history is append-only';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.record_id IS DISTINCT FROM OLD.record_id
    OR NEW.decision IS DISTINCT FROM OLD.decision
    OR NEW.actor_id IS DISTINCT FROM OLD.actor_id
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
   RAISE EXCEPTION 'Qualification review history is append-only';
 END IF;
 RETURN NEW;
END $qualification_review_append_only$;
CREATE TRIGGER technician_qualification_review_append_only
 BEFORE UPDATE OR DELETE ON app.technician_qualification_reviews
 FOR EACH ROW EXECUTE FUNCTION app.protect_technician_qualification_review();

CREATE FUNCTION app.validate_technician_qualification_record_update() RETURNS trigger LANGUAGE plpgsql AS $qualification_record_update$
DECLARE
 decision_code VARCHAR(16);
 review_actor BIGINT;
BEGIN
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Technician qualification evidence is retained as history';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.technician_user_id IS DISTINCT FROM OLD.technician_user_id
    OR NEW.qualification_id IS DISTINCT FROM OLD.qualification_id
    OR NEW.region_id IS DISTINCT FROM OLD.region_id
    OR NEW.credential_number IS DISTINCT FROM OLD.credential_number
    OR NEW.valid_from IS DISTINCT FROM OLD.valid_from
    OR NEW.valid_until IS DISTINCT FROM OLD.valid_until
    OR NEW.evidence_description IS DISTINCT FROM OLD.evidence_description
    OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.row_version<>OLD.row_version+1
    OR NEW.updated_at<CURRENT_TIMESTAMP THEN
   RAISE EXCEPTION 'Technician qualification evidence identity is immutable';
 END IF;
 SELECT decision,actor_id INTO decision_code,review_actor
 FROM app.technician_qualification_reviews
 WHERE record_id=OLD.id AND created_at>=transaction_timestamp()
 ORDER BY id DESC LIMIT 1;
 IF (OLD.status='PENDING' AND NEW.status='VERIFIED' AND decision_code='APPROVE')
    OR (OLD.status='PENDING' AND NEW.status='REJECTED' AND decision_code='REJECT')
    OR (OLD.status='VERIFIED' AND NEW.status='REVOKED' AND decision_code='REVOKE') THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Qualification status changes require a matching immutable review event';
END $qualification_record_update$;
CREATE TRIGGER technician_qualification_record_update_guard
 BEFORE UPDATE OR DELETE ON app.technician_qualification_records
 FOR EACH ROW EXECUTE FUNCTION app.validate_technician_qualification_record_update();

CREATE TABLE app.fault_category_qualification_sets (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 global_category_version_id BIGINT NOT NULL REFERENCES app.fault_category_versions(id),
 version_no BIGINT NOT NULL CHECK(version_no>0),
 status VARCHAR(16) NOT NULL DEFAULT 'CURRENT' CHECK(status IN ('CURRENT','RETIRED')),
 reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
 created_by BIGINT NOT NULL REFERENCES app.users(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 retired_by BIGINT REFERENCES app.users(id),
 retired_at TIMESTAMPTZ,
 retirement_reason VARCHAR(1000),
 UNIQUE(global_category_version_id,version_no),
 UNIQUE(created_by,idempotency_key),
 CHECK((status='CURRENT' AND retired_by IS NULL AND retired_at IS NULL AND retirement_reason IS NULL)
    OR (status='RETIRED' AND retired_by IS NOT NULL AND retired_at IS NOT NULL
      AND retirement_reason IS NOT NULL AND length(btrim(retirement_reason))>0))
);
CREATE UNIQUE INDEX uq_fault_category_qualification_set_current
 ON app.fault_category_qualification_sets(global_category_version_id) WHERE status='CURRENT';

CREATE TABLE app.fault_category_qualification_requirements (
 set_id BIGINT NOT NULL REFERENCES app.fault_category_qualification_sets(id),
 qualification_id BIGINT NOT NULL REFERENCES app.technician_qualifications(id),
 requirement_level VARCHAR(12) NOT NULL CHECK(requirement_level IN ('REQUIRED','PREFERRED')),
 created_by BIGINT NOT NULL REFERENCES app.users(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(set_id,qualification_id)
);
CREATE INDEX ix_fault_category_qualification_requirements_qualification
 ON app.fault_category_qualification_requirements(qualification_id,set_id,requirement_level);

CREATE FUNCTION app.validate_fault_category_qualification_set_insert() RETURNS trigger LANGUAGE plpgsql AS $qualification_set_insert$
DECLARE
 category_status VARCHAR(16);
 category_current_version BIGINT;
 next_version BIGINT;
BEGIN
 SELECT c.status,c.current_version INTO category_status,category_current_version
 FROM app.fault_category_versions v
 JOIN app.fault_categories c ON c.id=v.category_id
 WHERE v.id=NEW.global_category_version_id
 FOR UPDATE OF v,c;
 SELECT COALESCE(max(version_no),0)+1 INTO next_version
 FROM app.fault_category_qualification_sets
 WHERE global_category_version_id=NEW.global_category_version_id;
 IF category_status<>'ACTIVE' OR category_current_version IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.fault_category_versions v
      WHERE v.id=NEW.global_category_version_id AND v.version=category_current_version AND v.status='ACTIVE')
    OR NEW.status<>'CURRENT' OR NEW.version_no<>next_version
    OR NEW.retired_by IS NOT NULL OR NEW.retired_at IS NOT NULL OR NEW.retirement_reason IS NOT NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.users u
      JOIN app.effective_region_permissions p ON p.user_id=u.id
      WHERE u.id=NEW.created_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
        AND p.permission_code='FAULT_CATEGORY_MANAGE' AND p.region_id IS NULL
    ) THEN
   RAISE EXCEPTION 'Qualification requirement sets must be published against the current active global category version by a campus administrator';
 END IF;
 RETURN NEW;
END $qualification_set_insert$;
CREATE TRIGGER fault_category_qualification_set_insert_guard
 BEFORE INSERT ON app.fault_category_qualification_sets
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_category_qualification_set_insert();

CREATE FUNCTION app.validate_fault_category_qualification_set_update() RETURNS trigger LANGUAGE plpgsql AS $qualification_set_update$
BEGIN
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Qualification requirement set history cannot be deleted';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.global_category_version_id IS DISTINCT FROM OLD.global_category_version_id
    OR NEW.version_no IS DISTINCT FROM OLD.version_no
    OR NEW.reason IS DISTINCT FROM OLD.reason
    OR NEW.created_by IS DISTINCT FROM OLD.created_by
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR OLD.status<>'CURRENT' OR NEW.status<>'RETIRED'
    OR NEW.retired_by IS NULL OR NEW.retired_at IS NULL
    OR NEW.retirement_reason IS NULL OR length(btrim(NEW.retirement_reason))=0
    OR NOT EXISTS(
      SELECT 1 FROM app.users u
      JOIN app.effective_region_permissions p ON p.user_id=u.id
      WHERE u.id=NEW.retired_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
        AND p.permission_code='FAULT_CATEGORY_MANAGE' AND p.region_id IS NULL
    ) THEN
   RAISE EXCEPTION 'Only a campus administrator may retire an immutable qualification requirement set with a reason';
 END IF;
 RETURN NEW;
END $qualification_set_update$;
CREATE TRIGGER fault_category_qualification_set_update_guard
 BEFORE UPDATE OR DELETE ON app.fault_category_qualification_sets
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_category_qualification_set_update();

CREATE FUNCTION app.validate_fault_category_qualification_requirement_insert() RETURNS trigger LANGUAGE plpgsql AS $qualification_requirement_insert$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.fault_category_qualification_sets s
   JOIN app.technician_qualifications q ON q.id=NEW.qualification_id AND q.status='ACTIVE'
   JOIN app.users u ON u.id=NEW.created_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
   JOIN app.effective_region_permissions p ON p.user_id=u.id
   WHERE s.id=NEW.set_id AND s.status='CURRENT'
     AND p.permission_code='FAULT_CATEGORY_MANAGE' AND p.region_id IS NULL
 ) THEN
   RAISE EXCEPTION 'Only active qualifications may be added to a current set by a campus administrator';
 END IF;
 RETURN NEW;
END $qualification_requirement_insert$;
CREATE TRIGGER fault_category_qualification_requirement_insert_guard
 BEFORE INSERT ON app.fault_category_qualification_requirements
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_category_qualification_requirement_insert();

CREATE FUNCTION app.protect_fault_category_qualification_requirement() RETURNS trigger LANGUAGE plpgsql AS $qualification_requirement_append_only$
BEGIN
 RAISE EXCEPTION 'Qualification requirement rows are immutable; publish a new requirement set instead';
END $qualification_requirement_append_only$;
CREATE TRIGGER fault_category_qualification_requirement_append_only
 BEFORE UPDATE OR DELETE ON app.fault_category_qualification_requirements
 FOR EACH ROW EXECUTE FUNCTION app.protect_fault_category_qualification_requirement();

ALTER TABLE app.work_orders
 ADD COLUMN qualification_requirement_set_id BIGINT
 REFERENCES app.fault_category_qualification_sets(id);

CREATE FUNCTION app.validate_work_order_qualification_snapshot() RETURNS trigger LANGUAGE plpgsql AS $work_order_qualification_snapshot$
DECLARE
 current_set_id BIGINT;
BEGIN
 IF TG_OP='UPDATE' THEN
   IF NEW.qualification_requirement_set_id IS DISTINCT FROM OLD.qualification_requirement_set_id THEN
     RAISE EXCEPTION 'Work-order qualification requirement snapshot is immutable';
   END IF;
   RETURN NEW;
 END IF;
 PERFORM 1 FROM app.fault_category_versions
 WHERE id=NEW.global_category_version_id FOR SHARE;
 SELECT id INTO current_set_id
 FROM app.fault_category_qualification_sets
 WHERE global_category_version_id=NEW.global_category_version_id AND status='CURRENT';
 IF NEW.qualification_requirement_set_id IS DISTINCT FROM current_set_id THEN
   RAISE EXCEPTION 'New work orders must snapshot the current qualification requirement set';
 END IF;
 RETURN NEW;
END $work_order_qualification_snapshot$;
CREATE TRIGGER work_order_qualification_snapshot_guard
 BEFORE INSERT OR UPDATE ON app.work_orders
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_qualification_snapshot();

-- Enforce required qualifications again at the database boundary. FOR SHARE
-- serializes dispatch against a concurrent credential revocation.
CREATE FUNCTION app.validate_work_order_assignment_qualification() RETURNS trigger LANGUAGE plpgsql AS $assignment_qualification$
DECLARE
 order_region BIGINT;
 requirement_set BIGINT;
 required_qualification BIGINT;
BEGIN
 SELECT region_id_snapshot,qualification_requirement_set_id
 INTO order_region,requirement_set
 FROM app.work_orders WHERE id=NEW.work_order_id;
 IF requirement_set IS NULL THEN
   RETURN NEW;
 END IF;
 FOR required_qualification IN
   SELECT qualification_id FROM app.fault_category_qualification_requirements
   WHERE set_id=requirement_set AND requirement_level='REQUIRED'
 LOOP
   PERFORM q.id
   FROM app.technician_qualification_records q
   JOIN app.active_region_ancestry a
     ON a.region_id=order_region AND a.ancestor_id=q.region_id
   WHERE q.technician_user_id=NEW.assigned_to
     AND q.qualification_id=required_qualification
     AND q.status='VERIFIED' AND q.valid_from<=CURRENT_DATE
     AND (q.valid_until IS NULL OR q.valid_until>=CURRENT_DATE)
   FOR SHARE OF q;
   IF NOT FOUND THEN
     RAISE EXCEPTION 'The assigned technician lacks a current required qualification for this work order';
   END IF;
 END LOOP;
 RETURN NEW;
END $assignment_qualification$;
CREATE TRIGGER work_order_assignment_qualification_guard
 BEFORE INSERT ON app.work_order_assignments
 FOR EACH ROW EXECUTE FUNCTION app.validate_work_order_assignment_qualification();

-- The app may create qualification submissions, append review events and retire
-- catalog entries/requirement sets, but cannot rewrite evidence or qualification history.
REVOKE INSERT,UPDATE,DELETE ON app.technician_qualifications FROM app_runtime;
GRANT SELECT ON app.technician_qualifications TO app_runtime;
GRANT INSERT (qualification_code,qualification_type,name,description,requires_expiry,created_by,idempotency_key,request_digest)
 ON app.technician_qualifications TO app_runtime;
GRANT UPDATE (status,row_version,updated_by,updated_at,change_reason)
 ON app.technician_qualifications TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.technician_qualifications_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.technician_qualification_records FROM app_runtime;
GRANT SELECT ON app.technician_qualification_records TO app_runtime;
GRANT INSERT (technician_user_id,qualification_id,region_id,credential_number,valid_from,valid_until,
 evidence_description,idempotency_key,request_digest)
 ON app.technician_qualification_records TO app_runtime;
GRANT UPDATE (status,row_version,updated_at) ON app.technician_qualification_records TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.technician_qualification_records_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.technician_qualification_reviews FROM app_runtime;
GRANT SELECT ON app.technician_qualification_reviews TO app_runtime;
GRANT INSERT (record_id,decision,actor_id,reason,idempotency_key,request_digest)
 ON app.technician_qualification_reviews TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.technician_qualification_reviews_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_category_qualification_sets FROM app_runtime;
GRANT SELECT ON app.fault_category_qualification_sets TO app_runtime;
GRANT INSERT (global_category_version_id,version_no,reason,created_by,idempotency_key,request_digest)
 ON app.fault_category_qualification_sets TO app_runtime;
GRANT UPDATE (status,retired_by,retired_at,retirement_reason)
 ON app.fault_category_qualification_sets TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_category_qualification_sets_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_category_qualification_requirements FROM app_runtime;
GRANT SELECT ON app.fault_category_qualification_requirements TO app_runtime;
GRANT INSERT (set_id,qualification_id,requirement_level,created_by)
 ON app.fault_category_qualification_requirements TO app_runtime;

GRANT INSERT (qualification_requirement_set_id) ON app.work_orders TO app_runtime;

COMMENT ON TABLE app.technician_qualifications IS
 'Stable dictionary of technician skills and credentials; disabling does not rewrite historical evidence.';
COMMENT ON TABLE app.technician_qualification_records IS
 'Region-scoped technician qualification evidence. Only verified, currently valid records satisfy dispatch requirements.';
COMMENT ON TABLE app.fault_category_qualification_sets IS
 'Immutable versioned qualification requirements bound to a global fault-category version; work orders snapshot the set.';
