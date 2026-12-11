-- D2-3 foundation: versioned fault taxonomy and immutable report facts.
-- V1-V6 remain unchanged. Public/API behavior is implemented in subsequent commits.

INSERT INTO app.permissions(permission_code,description) VALUES
 ('FAULT_CATEGORY_MANAGE','Create and publish global or regional fault category versions'),
 ('FAULT_REPORT_READ','Read fault reports within currently authorized regions'),
 ('FAULT_REPORT_REVIEW','Review and verify fault reports within currently authorized regions'),
 ('FAULT_REPORT_CREATE','Submit fault reports'),
 ('FAULT_REPORT_READ_OWN','Read own fault reports');
INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'BUSINESS_ADMIN',permission_code FROM app.permissions
WHERE permission_code IN ('FAULT_CATEGORY_MANAGE','FAULT_REPORT_READ','FAULT_REPORT_REVIEW');
INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'CAMPUS_USER',permission_code FROM app.permissions
WHERE permission_code IN ('FAULT_REPORT_CREATE','FAULT_REPORT_READ_OWN');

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
CREATE INDEX ix_region_fault_categories_region ON app.region_fault_categories(region_id,status,level);

-- Validate immutable taxonomy identity, parent scope/depth, and the one-to-one
-- global mapping of each regional category version to a global level-1/2 version.
CREATE FUNCTION app.validate_fault_category_version() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
 category_level SMALLINT;
 parent_level SMALLINT;
 parent_category BIGINT;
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
     SELECT level INTO parent_level FROM app.fault_categories WHERE id=parent_category;
     IF category_level<>parent_level+1 OR NEW.parent_category_version_id IS NULL OR NOT EXISTS(
       SELECT 1 FROM app.fault_category_versions v
       WHERE v.id=NEW.parent_category_version_id AND v.category_id=parent_category
         AND v.version=(SELECT current_version FROM app.fault_categories WHERE id=parent_category)
     ) THEN RAISE EXCEPTION 'Global category parent version mismatch'; END IF;
   END IF;
 ELSE
   SELECT level,parent_id,region_id INTO category_level,parent_category,category_region
     FROM app.region_fault_categories WHERE id=NEW.category_id;
   SELECT c.level,v.status,c.status INTO mapped_global_level,mapped_global_status,mapped_category_status
     FROM app.fault_category_versions v JOIN app.fault_categories c ON c.id=v.category_id
     WHERE v.id=NEW.global_category_version_id AND v.version=c.current_version;
   IF mapped_global_level IS NULL OR mapped_global_level NOT IN (1,2)
      OR mapped_global_status<>'ACTIVE' OR mapped_category_status<>'ACTIVE' THEN
     RAISE EXCEPTION 'Regional category must map to an active global level 1 or 2 version';
   END IF;
   IF NEW.region_id<>category_region THEN RAISE EXCEPTION 'Regional category version scope mismatch'; END IF;
   IF parent_category IS NULL THEN
     IF category_level<>1 OR NEW.parent_category_version_id IS NOT NULL THEN
       RAISE EXCEPTION 'Invalid regional root category version';
     END IF;
   ELSE
     SELECT level INTO parent_level FROM app.region_fault_categories
       WHERE id=parent_category AND region_id=category_region;
     IF parent_level IS NULL OR category_level<>parent_level+1 OR NEW.parent_category_version_id IS NULL OR NOT EXISTS(
       SELECT 1 FROM app.region_fault_category_versions v
       WHERE v.id=NEW.parent_category_version_id AND v.category_id=parent_category AND v.region_id=category_region
         AND v.version=(SELECT current_version FROM app.region_fault_categories WHERE id=parent_category)
     ) THEN RAISE EXCEPTION 'Regional category parent version mismatch'; END IF;
   END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER fault_category_version_guard BEFORE INSERT ON app.fault_category_versions
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_category_version();
CREATE TRIGGER region_fault_category_version_guard BEFORE INSERT ON app.region_fault_category_versions
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_category_version();

CREATE FUNCTION app.protect_fault_category_identity() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.code IS DISTINCT FROM OLD.code OR NEW.level IS DISTINCT FROM OLD.level OR NEW.parent_id IS DISTINCT FROM OLD.parent_id
 THEN RAISE EXCEPTION 'Fault category identity is immutable'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER fault_category_identity_guard BEFORE UPDATE ON app.fault_categories
 FOR EACH ROW EXECUTE FUNCTION app.protect_fault_category_identity();
CREATE FUNCTION app.protect_region_fault_category_identity() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.region_id IS DISTINCT FROM OLD.region_id OR NEW.code IS DISTINCT FROM OLD.code OR
    NEW.level IS DISTINCT FROM OLD.level OR NEW.parent_id IS DISTINCT FROM OLD.parent_id
 THEN RAISE EXCEPTION 'Regional fault category identity is immutable'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER region_fault_category_identity_guard BEFORE UPDATE ON app.region_fault_categories
 FOR EACH ROW EXECUTE FUNCTION app.protect_region_fault_category_identity();

CREATE SEQUENCE app.fault_report_number_seq AS BIGINT;
CREATE TABLE app.fault_reports (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_no VARCHAR(40) NOT NULL UNIQUE DEFAULT ('RPT-' || nextval('app.fault_report_number_seq')::text),
 reporter_user_id BIGINT NOT NULL REFERENCES app.users(id),
 submitted_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 observed_at TIMESTAMPTZ NOT NULL,
 original_region_id BIGINT NOT NULL REFERENCES app.regions(id),
 original_facility_id BIGINT REFERENCES app.facilities(id),
 facility_category_id BIGINT REFERENCES app.facility_categories(id),
 original_global_category_version_id BIGINT NOT NULL REFERENCES app.fault_category_versions(id),
 original_region_category_version_id BIGINT REFERENCES app.region_fault_category_versions(id),
 location_text VARCHAR(300),
 component_text VARCHAR(120),
 description VARCHAR(3000) NOT NULL,
 CHECK(observed_at<=submitted_at+INTERVAL '5 minutes'),
 CHECK(original_facility_id IS NOT NULL OR (facility_category_id IS NOT NULL AND location_text IS NOT NULL))
);
CREATE INDEX ix_fault_reports_reporter ON app.fault_reports(reporter_user_id,submitted_at DESC,id DESC);
CREATE INDEX ix_fault_reports_region ON app.fault_reports(original_region_id,submitted_at DESC,id DESC);
CREATE TABLE app.fault_report_idempotency (
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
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
 ) INTO global_version_valid;
 IF NOT global_version_valid THEN
   RAISE EXCEPTION 'Report must reference a current active global level 1 or 2 category version';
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
 IF NOT EXISTS(SELECT 1 FROM app.active_region_ancestry WHERE region_id=NEW.original_region_id) THEN
   RAISE EXCEPTION 'Report region is inactive';
 END IF;
 IF NEW.original_facility_id IS NULL AND NOT EXISTS(
   SELECT 1 FROM app.regions r WHERE r.id=NEW.original_region_id AND r.parent_id IS NOT NULL
    AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=r.id AND child.status='ACTIVE')
 ) THEN
   RAISE EXCEPTION 'A report without a facility must target an active leaf region';
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80} (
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL)),
 CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_idempotency,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 CHECK(request_digest ~ '^[0-9a-f]{64} (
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
)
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 CHECK(request_digest ~ '^[0-9a-f]{64}
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 CHECK(request_digest ~ '^[0-9a-f]{64} (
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
)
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
)
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 CHECK(request_digest ~ '^[0-9a-f]{64} (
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
)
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64} RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
),
 report_id BIGINT NOT NULL UNIQUE REFERENCES app.fault_reports(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,idempotency_key)
);

CREATE FUNCTION app.validate_fault_report_facts() RETURNS trigger LANGUAGE plpgsql AS $fault_report$
DECLARE
 mapped_global_version BIGINT;
 regional_version_region BIGINT;
 facility_region BIGINT;
 facility_category BIGINT;
 facility_status VARCHAR(16);
 facility_public BOOLEAN;
BEGIN
 IF NEW.original_region_category_version_id IS NOT NULL THEN
   SELECT global_category_version_id,region_id INTO mapped_global_version,regional_version_region
     FROM app.region_fault_category_versions WHERE id=NEW.original_region_category_version_id;
   IF mapped_global_version IS NULL OR mapped_global_version<>NEW.original_global_category_version_id
      OR regional_version_region<>NEW.original_region_id THEN
     RAISE EXCEPTION 'Report category mapping does not match the original region';
   END IF;
 END IF;
 IF NEW.original_facility_id IS NOT NULL THEN
   SELECT region_id,category_id,status,public_visible
     INTO facility_region,facility_category,facility_status,facility_public
     FROM app.facilities WHERE id=NEW.original_facility_id;
   IF facility_region IS NULL OR facility_region<>NEW.original_region_id
      OR facility_category IS DISTINCT FROM NEW.facility_category_id OR facility_status<>'ACTIVE' OR NOT facility_public THEN
     RAISE EXCEPTION 'Report facility is not a matching public active facility';
   END IF;
 END IF;
 RETURN NEW;
END $fault_report$;
CREATE TRIGGER fault_report_facts_guard BEFORE INSERT ON app.fault_reports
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
CREATE TABLE app.fault_report_supplements (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 content VARCHAR(2000) NOT NULL,
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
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
 idempotency_key VARCHAR(80) NOT NULL,
 request_digest CHAR(64) NOT NULL,
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(actor_id,idempotency_key),
 CHECK(decision<>'REJECT' OR (new_status='REJECTED' AND public_reject_reason IS NOT NULL))
);
CREATE INDEX ix_fault_report_reviews_history ON app.fault_report_reviews(report_id,created_at,id);
CREATE INDEX ix_fault_report_supplements_history ON app.fault_report_supplements(report_id,created_at,id);

-- Runtime can append report facts and audit history, but cannot rewrite them.
REVOKE UPDATE,DELETE ON app.fault_category_versions,app.region_fault_category_versions,
 app.fault_reports,app.fault_report_supplements,app.fault_report_reviews FROM app_runtime;
REVOKE DELETE ON app.fault_categories,app.region_fault_categories,app.fault_report_state FROM app_runtime;
