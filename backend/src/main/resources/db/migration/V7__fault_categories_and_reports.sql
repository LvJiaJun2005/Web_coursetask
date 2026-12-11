-- D2-3: versioned fault taxonomy, immutable report facts and append-only review history.
-- V1-V6 are intentionally unchanged; all additions are additive.

INSERT INTO app.permissions(permission_code,description) VALUES
 ('FAULT_CATEGORY_MANAGE','Create and publish global or regional fault category versions'),
 ('FAULT_REPORT_READ','Read fault reports within currently authorized regions'),
 ('FAULT_REPORT_REVIEW','Review and verify fault reports within currently authorized regions'),
 ('FAULT_REPORT_CREATE','Submit fault reports'),
 ('FAULT_REPORT_READ_OWN','Read own fault reports')
ON CONFLICT (permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'BUSINESS_ADMIN',permission_code FROM app.permissions
WHERE permission_code IN ('FAULT_CATEGORY_MANAGE','FAULT_REPORT_READ','FAULT_REPORT_REVIEW')
ON CONFLICT DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'CAMPUS_USER',permission_code FROM app.permissions
WHERE permission_code IN ('FAULT_REPORT_CREATE','FAULT_REPORT_READ_OWN')
ON CONFLICT DO NOTHING;

-- Global taxonomy: stable identities plus immutable version snapshots.
CREATE TABLE app.fault_categories (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 code VARCHAR(64) NOT NULL UNIQUE,
 level SMALLINT NOT NULL CHECK(level IN (1,2)),
 parent_id BIGINT REFERENCES app.fault_categories(id),
 current_version BIGINT NOT NULL DEFAULT 1 CHECK(current_version>0),
 status VARCHAR(16) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','DISABLED')),
 row_version BIGINT NOT NULL DEFAULT 0,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 CHECK ((level=1 AND parent_id IS NULL) OR (level=2 AND parent_id IS NOT NULL)),
 UNIQUE(id,level)
);

CREATE TABLE app.fault_category_versions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 category_id BIGINT NOT NULL REFERENCES app.fault_categories(id),
 version BIGINT NOT NULL CHECK(version>0),
 parent_category_version_id BIGINT REFERENCES app.fault_category_versions(id),
 name VARCHAR(120) NOT NULL,
 severity_reference VARCHAR(40),
 status VARCHAR(16) NOT NULL CHECK(status IN ('ACTIVE','DISABLED')),
 reason VARCHAR(1000) NOT NULL,
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(category_id,version),
 UNIQUE(category_id,id)
);

ALTER TABLE app.fault_categories
 ADD CONSTRAINT fk_fault_category_current_version
 FOREIGN KEY(id,current_version) REFERENCES app.fault_category_versions(category_id,version)
 DEFERRABLE INITIALLY DEFERRED;

-- Regional taxonomy: one regional version maps to exactly one global level-1/2 version.
-- Multiple regional versions may map to the same global version.
CREATE TABLE app.region_fault_categories (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 region_id BIGINT NOT NULL REFERENCES app.regions(id),
 code VARCHAR(64) NOT NULL,
 level SMALLINT NOT NULL CHECK(level BETWEEN 1 AND 3),
 parent_id BIGINT REFERENCES app.region_fault_categories(id),
 current_version BIGINT NOT NULL DEFAULT 1 CHECK(current_version>0),
 status VARCHAR(16) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','DISABLED')),
 row_version BIGINT NOT NULL DEFAULT 0,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(region_id,code),
 UNIQUE(id,region_id),
 CHECK ((level=1 AND parent_id IS NULL) OR (level>1 AND parent_id IS NOT NULL))
);

CREATE TABLE app.region_fault_category_versions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 category_id BIGINT NOT NULL,
 region_id BIGINT NOT NULL,
 version BIGINT NOT NULL CHECK(version>0),
 parent_category_version_id BIGINT REFERENCES app.region_fault_category_versions(id),
 global_category_version_id BIGINT NOT NULL REFERENCES app.fault_category_versions(id),
 name VARCHAR(120) NOT NULL,
 status VARCHAR(16) NOT NULL CHECK(status IN ('ACTIVE','DISABLED')),
 reason VARCHAR(1000) NOT NULL,
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 FOREIGN KEY(category_id,region_id) REFERENCES app.region_fault_categories(id,region_id),
 UNIQUE(category_id,version),
 UNIQUE(category_id,id)
);

ALTER TABLE app.region_fault_categories
 ADD CONSTRAINT fk_region_fault_category_current_version
 FOREIGN KEY(id,current_version) REFERENCES app.region_fault_category_versions(category_id,version)
 DEFERRABLE INITIALLY DEFERRED;

CREATE INDEX ix_region_fault_categories_region
 ON app.region_fault_categories(region_id,status,level);

-- Enforce parent identity/version lineage and one active global mapping for each
-- newly published regional category version. Parent links cannot cross regions.
CREATE FUNCTION app.validate_fault_category_version() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
 category_level SMALLINT;
 parent_level SMALLINT;
 parent_category BIGINT;
 parent_status VARCHAR(16);
 category_region BIGINT;
 mapped_global_level SMALLINT;
 mapped_global_status VARCHAR(16);
 mapped_category_status VARCHAR(16);
BEGIN
 IF TG_TABLE_NAME='fault_category_versions' THEN
   SELECT level,parent_id INTO category_level,parent_category
     FROM app.fault_categories WHERE id=NEW.category_id;
   IF parent_category IS NULL THEN
     IF category_level<>1 OR NEW.parent_category_version_id IS NOT NULL THEN
       RAISE EXCEPTION 'Invalid global root category version';
     END IF;
   ELSE
     SELECT level,status INTO parent_level,parent_status
       FROM app.fault_categories WHERE id=parent_category;
     IF parent_status<>'ACTIVE' OR category_level<>parent_level+1
       OR NEW.parent_category_version_id IS NULL OR NOT EXISTS(
         SELECT 1 FROM app.fault_category_versions v
         WHERE v.id=NEW.parent_category_version_id AND v.category_id=parent_category
           AND v.version=(SELECT current_version FROM app.fault_categories WHERE id=parent_category)
           AND v.status='ACTIVE'
       ) THEN
       RAISE EXCEPTION 'Global category parent version mismatch';
     END IF;
   END IF;
 ELSE
   SELECT level,parent_id,region_id INTO category_level,parent_category,category_region
     FROM app.region_fault_categories WHERE id=NEW.category_id;
   SELECT c.level,v.status,c.status
     INTO mapped_global_level,mapped_global_status,mapped_category_status
     FROM app.fault_category_versions v
     JOIN app.fault_categories c ON c.id=v.category_id
     WHERE v.id=NEW.global_category_version_id AND v.version=c.current_version;
   IF mapped_global_level IS NULL OR mapped_global_level NOT IN (1,2)
      OR mapped_global_status<>'ACTIVE' OR mapped_category_status<>'ACTIVE' THEN
     RAISE EXCEPTION 'Regional category must map to a current active global level 1 or 2 version';
   END IF;
   IF NEW.region_id<>category_region THEN
     RAISE EXCEPTION 'Regional category version scope mismatch';
   END IF;
   IF parent_category IS NULL THEN
     IF category_level<>1 OR NEW.parent_category_version_id IS NOT NULL THEN
       RAISE EXCEPTION 'Invalid regional root category version';
     END IF;
   ELSE
     SELECT level,status INTO parent_level,parent_status
       FROM app.region_fault_categories
       WHERE id=parent_category AND region_id=category_region;
     IF parent_level IS NULL OR parent_status<>'ACTIVE' OR category_level<>parent_level+1
       OR NEW.parent_category_version_id IS NULL OR NOT EXISTS(
         SELECT 1 FROM app.region_fault_category_versions v
         WHERE v.id=NEW.parent_category_version_id AND v.category_id=parent_category
           AND v.region_id=category_region
           AND v.version=(SELECT current_version FROM app.region_fault_categories WHERE id=parent_category)
           AND v.status='ACTIVE'
       ) THEN
       RAISE EXCEPTION 'Regional category parent version mismatch';
     END IF;
   END IF;
 END IF;
 RETURN NEW;
END $$;

CREATE TRIGGER fault_category_version_guard
 BEFORE INSERT ON app.fault_category_versions
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_category_version();

CREATE TRIGGER region_fault_category_version_guard
 BEFORE INSERT ON app.region_fault_category_versions
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_category_version();

CREATE FUNCTION app.protect_fault_category_identity() RETURNS trigger LANGUAGE plpgsql AS $fault_category_guard$
BEGIN
 IF NEW.code IS DISTINCT FROM OLD.code OR NEW.level IS DISTINCT FROM OLD.level
    OR NEW.parent_id IS DISTINCT FROM OLD.parent_id THEN
   RAISE EXCEPTION 'Fault category identity is immutable';
 END IF;
 IF NEW.current_version IS DISTINCT FROM OLD.current_version
    OR NEW.status IS DISTINCT FROM OLD.status OR NEW.row_version IS DISTINCT FROM OLD.row_version THEN
   IF NEW.current_version<>OLD.current_version+1 OR NEW.row_version<>OLD.row_version+1
      OR NOT EXISTS(SELECT 1 FROM app.fault_category_versions v
        WHERE v.category_id=OLD.id AND v.version=NEW.current_version AND v.status=NEW.status) THEN
     RAISE EXCEPTION 'Fault category pointer and row version must advance together to an existing version';
   END IF;
   IF NEW.status='DISABLED' AND EXISTS(
      SELECT 1 FROM app.fault_categories child WHERE child.parent_id=OLD.id AND child.status='ACTIVE'
   ) THEN RAISE EXCEPTION 'Disable active child categories before disabling their parent'; END IF;
 END IF;
 RETURN NEW;
END $fault_category_guard$;

CREATE TRIGGER fault_category_identity_guard
 BEFORE UPDATE ON app.fault_categories
 FOR EACH ROW EXECUTE FUNCTION app.protect_fault_category_identity();

CREATE FUNCTION app.protect_region_fault_category_identity() RETURNS trigger LANGUAGE plpgsql AS $regional_category_guard$
BEGIN
 IF NEW.region_id IS DISTINCT FROM OLD.region_id OR NEW.code IS DISTINCT FROM OLD.code
    OR NEW.level IS DISTINCT FROM OLD.level OR NEW.parent_id IS DISTINCT FROM OLD.parent_id THEN
   RAISE EXCEPTION 'Regional fault category identity is immutable';
 END IF;
 IF NEW.current_version IS DISTINCT FROM OLD.current_version
    OR NEW.status IS DISTINCT FROM OLD.status OR NEW.row_version IS DISTINCT FROM OLD.row_version THEN
   IF NEW.current_version<>OLD.current_version+1 OR NEW.row_version<>OLD.row_version+1
      OR NOT EXISTS(SELECT 1 FROM app.region_fault_category_versions v
        WHERE v.category_id=OLD.id AND v.version=NEW.current_version AND v.status=NEW.status) THEN
     RAISE EXCEPTION 'Regional category pointer and row version must advance together to an existing version';
   END IF;
   IF NEW.status='DISABLED' AND EXISTS(
      SELECT 1 FROM app.region_fault_categories child WHERE child.parent_id=OLD.id
        AND child.region_id=OLD.region_id AND child.status='ACTIVE'
   ) THEN RAISE EXCEPTION 'Disable active regional child categories before disabling their parent'; END IF;
 END IF;
 RETURN NEW;
END $regional_category_guard$;

CREATE TRIGGER region_fault_category_identity_guard
 BEFORE UPDATE ON app.region_fault_categories
 FOR EACH ROW EXECUTE FUNCTION app.protect_region_fault_category_identity();

-- Original report facts are immutable. Current workflow state is kept separately.
CREATE SEQUENCE app.fault_report_number_seq AS BIGINT;

CREATE TABLE app.fault_reports (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_no VARCHAR(40) NOT NULL UNIQUE DEFAULT ('RPT-' || nextval('app.fault_report_number_seq')::text),
 reporter_user_id BIGINT NOT NULL REFERENCES app.users(id),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 observed_at TIMESTAMPTZ NOT NULL,
 original_region_id BIGINT NOT NULL REFERENCES app.regions(id),
 original_facility_id BIGINT REFERENCES app.facilities(id),
 facility_category_id BIGINT NOT NULL REFERENCES app.facility_categories(id),
 original_global_category_version_id BIGINT NOT NULL REFERENCES app.fault_category_versions(id),
 original_region_category_version_id BIGINT REFERENCES app.region_fault_category_versions(id),
 location_text VARCHAR(300),
 component_text VARCHAR(120),
 description VARCHAR(3000) NOT NULL,
 CHECK(observed_at<=submitted_at+INTERVAL '5 minutes'),
 CHECK(original_facility_id IS NOT NULL OR (facility_category_id IS NOT NULL AND location_text IS NOT NULL))
);

CREATE INDEX ix_fault_reports_reporter
 ON app.fault_reports(reporter_user_id,submitted_at DESC,id DESC);
CREATE INDEX ix_fault_reports_region
 ON app.fault_reports(original_region_id,submitted_at DESC,id DESC);

CREATE TABLE app.fault_report_idempotency (
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 idempotency_key VARCHAR(80) NOT NULL
   CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

-- The global version is current when selected directly. A regional category version
-- retains its exact historical global mapping even after that global category advances.
-- A report must use a current active regional leaf when the region has regional taxonomy.
CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
 global_version_valid BOOLEAN;
 regional_category_valid BOOLEAN;
BEGIN
 SELECT EXISTS(
   SELECT 1 FROM app.fault_category_versions v
   JOIN app.fault_categories c ON c.id=v.category_id
   WHERE v.id=NEW.original_global_category_version_id
     AND (NEW.original_region_category_version_id IS NOT NULL OR v.version=c.current_version)
     AND v.status='ACTIVE' AND c.status='ACTIVE' AND c.level IN (1,2)
     AND (NEW.original_region_category_version_id IS NOT NULL OR NOT EXISTS(
       SELECT 1 FROM app.fault_categories child WHERE child.parent_id=c.id AND child.status='ACTIVE'))
 ) INTO global_version_valid;
 IF NOT global_version_valid THEN
   RAISE EXCEPTION 'Report must reference an active global level 1 or 2 category version';
 END IF;

 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT v.global_category_version_id,c.region_id,
     (v.version=c.current_version AND v.status='ACTIVE' AND c.status='ACTIVE'
       AND NOT EXISTS(SELECT 1 FROM app.region_fault_categories child
         WHERE child.parent_id=c.id AND child.status='ACTIVE'))
     INTO mapped_global_version,regional_version_region,regional_category_valid
   FROM app.region_fault_category_versions v
   JOIN app.region_fault_categories c ON c.id=v.category_id
   WHERE v.id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id OR NOT regional_category_valid THEN
     RAISE EXCEPTION 'Report category mapping does not match the current active regional leaf category';
   END IF;
 ELSE
   IF EXISTS(SELECT 1 FROM app.region_fault_categories c
      WHERE c.region_id=NEW.original_region_id AND c.status='ACTIVE') THEN
     RAISE EXCEPTION 'Global fallback is only available when the region has no active regional categories';
   END IF;
 END IF;

 IF NEW.facility_category_id IS NULL OR NOT EXISTS(
   SELECT 1 FROM app.facility_categories WHERE id=NEW.facility_category_id AND status='ACTIVE'
 ) THEN
   RAISE EXCEPTION 'Report must reference an active facility category';
 END IF;
 IF NOT EXISTS(
   SELECT 1 FROM app.regions r
   JOIN app.active_region_ancestry a ON a.region_id=r.id
   WHERE r.id=NEW.original_region_id
     AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=r.id AND child.status='ACTIVE')
 ) THEN
   RAISE EXCEPTION 'Report must target an active leaf region';
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT f.region_id,f.category_id,f.status,f.public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities f JOIN app.facility_categories fc ON fc.id=f.category_id AND fc.status='ACTIVE'
     WHERE f.id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id
      OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;

CREATE TRIGGER fault_report_facts_guard
 BEFORE INSERT ON app.fault_reports
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_report_facts();

CREATE TABLE app.fault_report_state (
 report_id BIGINT PRIMARY KEY REFERENCES app.fault_reports(id),
 status VARCHAR(32) NOT NULL CHECK(status IN
  ('PENDING_FACILITY_VERIFICATION','PENDING_REVIEW','UNDER_REVIEW','REJECTED')),
 verified_facility_id BIGINT REFERENCES app.facilities(id),
 verified_region_id BIGINT REFERENCES app.regions(id),
 verified_region_category_version_id BIGINT REFERENCES app.region_fault_category_versions(id),
 row_version BIGINT NOT NULL DEFAULT 0 CHECK(row_version>=0),
 updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE FUNCTION app.validate_fault_report_state_insert() RETURNS trigger LANGUAGE plpgsql AS $fault_state_insert$
DECLARE original_facility BIGINT;
BEGIN
 SELECT original_facility_id INTO original_facility FROM app.fault_reports WHERE id=NEW.report_id;
 IF NEW.row_version<>0 OR NEW.verified_facility_id IS NOT NULL OR NEW.verified_region_id IS NOT NULL
    OR NEW.verified_region_category_version_id IS NOT NULL
    OR (original_facility IS NULL AND NEW.status<>'PENDING_FACILITY_VERIFICATION')
    OR (original_facility IS NOT NULL AND NEW.status<>'PENDING_REVIEW') THEN
   RAISE EXCEPTION 'Fault report initial state must be derived from original report facts';
 END IF;
 RETURN NEW;
END $fault_state_insert$;

CREATE TRIGGER fault_report_state_insert_guard
 BEFORE INSERT ON app.fault_report_state
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_report_state_insert();

CREATE FUNCTION app.validate_fault_report_state_update() RETURNS trigger LANGUAGE plpgsql AS $fault_state_update$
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
   (OLD.status='UNDER_REVIEW' AND NEW.status='REJECTED')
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
        JOIN app.active_region_ancestry a ON a.region_id=f.region_id
        WHERE f.id=NEW.verified_facility_id AND f.region_id=original_region
          AND f.category_id=original_category AND f.status='ACTIVE' AND f.public_visible
          AND NOT EXISTS(SELECT 1 FROM app.regions child
            WHERE child.parent_id=f.region_id AND child.status='ACTIVE')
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
 RETURN NEW;
END $fault_state_update$;

CREATE TRIGGER fault_report_state_update_guard
 BEFORE UPDATE ON app.fault_report_state
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_report_state_update();

CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key)
);

CREATE TABLE app.fault_report_reviews (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 decision VARCHAR(32) NOT NULL CHECK(decision IN ('BEGIN_REVIEW','VERIFY_FACILITY','REJECT')),
 old_status VARCHAR(32) NOT NULL,
 new_status VARCHAR(32) NOT NULL,
 reason VARCHAR(1000) NOT NULL,
 internal_note VARCHAR(2000),
 public_reject_reason VARCHAR(1000),
 before_values JSONB NOT NULL DEFAULT '{}'::jsonb,
 after_values JSONB NOT NULL DEFAULT '{}'::jsonb,
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(
   (decision='VERIFY_FACILITY' AND old_status='PENDING_FACILITY_VERIFICATION'
     AND new_status='PENDING_REVIEW' AND after_values->>'verifiedFacilityId' IS NOT NULL
     AND public_reject_reason IS NULL) OR
   (decision='BEGIN_REVIEW' AND old_status='PENDING_REVIEW'
     AND new_status='UNDER_REVIEW' AND public_reject_reason IS NULL) OR
   (decision='REJECT' AND old_status IN ('PENDING_FACILITY_VERIFICATION','PENDING_REVIEW','UNDER_REVIEW')
     AND new_status='REJECTED' AND public_reject_reason IS NOT NULL)
 )
);

CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

CREATE FUNCTION app.require_fault_report_review_for_state_update() RETURNS trigger LANGUAGE plpgsql AS $fault_state_review$
BEGIN
 IF NOT EXISTS(
   SELECT 1 FROM app.fault_report_reviews h
   WHERE h.report_id=NEW.report_id AND h.old_status=OLD.status AND h.new_status=NEW.status
     AND h.created_at>=transaction_timestamp()
 ) THEN
   RAISE EXCEPTION 'Every fault report state transition requires an append-only review record';
 END IF;
 RETURN NULL;
END $fault_state_review$;

CREATE CONSTRAINT TRIGGER fault_report_state_requires_review
 AFTER UPDATE ON app.fault_report_state
 DEFERRABLE INITIALLY DEFERRED
 FOR EACH ROW EXECUTE FUNCTION app.require_fault_report_review_for_state_update();

-- Runtime may append but cannot rewrite source facts, idempotency receipts or review history.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_idempotency,app.fault_report_supplements,app.fault_report_reviews
 FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state
 FROM app_runtime;
