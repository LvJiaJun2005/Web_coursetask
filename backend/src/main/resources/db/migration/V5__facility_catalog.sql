-- D2-1: catalog only; preserve D1 identities, scopes and migrations.
INSERT INTO app.permissions(permission_code,description) VALUES
 ('REGION_READ','Read management region directory'),
 ('REGION_MANAGE','Create and rename regions within authorized scope'),
 ('REGION_BOUNDARY_MANAGE','Publish region boundary version'),
 ('FACILITY_CATEGORY_MANAGE','Maintain facility category directory'),
 ('FACILITY_READ','Read scoped facility archive'),
 ('FACILITY_CREATE','Create facility'),
 ('FACILITY_UPDATE','Update facility metadata'),
 ('FACILITY_LOCATION_MANAGE','Append location or region history'),
 ('FACILITY_STATUS_MANAGE','Change facility lifecycle'),
 ('FACILITY_REPLACE','Replace facility with a new identifier');
INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'BUSINESS_ADMIN',permission_code FROM app.permissions
WHERE permission_code IN ('REGION_READ','REGION_MANAGE','REGION_BOUNDARY_MANAGE','FACILITY_CATEGORY_MANAGE',
 'FACILITY_READ','FACILITY_CREATE','FACILITY_UPDATE','FACILITY_LOCATION_MANAGE','FACILITY_STATUS_MANAGE','FACILITY_REPLACE');

ALTER TABLE app.regions ADD COLUMN row_version BIGINT NOT NULL DEFAULT 0;
CREATE TABLE app.region_catalog_history (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 region_id BIGINT NOT NULL REFERENCES app.regions(id),
 version BIGINT NOT NULL, snapshot JSONB NOT NULL,
 reason VARCHAR(1000) NOT NULL, actor_id BIGINT REFERENCES app.users(id),
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(region_id,version)
);
INSERT INTO app.region_catalog_history(region_id,version,snapshot,reason)
SELECT id,row_version,jsonb_build_object('code',region_code,'name',region_name,'parentId',parent_id,'status',status),'V5 baseline' FROM app.regions;

CREATE TABLE app.region_boundary_versions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 region_id BIGINT NOT NULL REFERENCES app.regions(id), version BIGINT NOT NULL,
 boundary public.geometry(MultiPolygon,4326) NOT NULL,
 source VARCHAR(200) NOT NULL, reason VARCHAR(1000) NOT NULL,
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 effective_from TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(region_id,version),
 CHECK (public.ST_IsValid(boundary) AND NOT public.ST_IsEmpty(boundary))
);
CREATE INDEX ix_region_boundary_geom ON app.region_boundary_versions USING gist(boundary);

CREATE TABLE app.facility_categories (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 code VARCHAR(64) NOT NULL UNIQUE, name VARCHAR(120) NOT NULL,
 parent_id BIGINT REFERENCES app.facility_categories(id),
 status VARCHAR(16) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','DISABLED')),
 row_version BIGINT NOT NULL DEFAULT 0,
 CHECK(parent_id IS NULL OR parent_id<>id)
);
CREATE TABLE app.facility_category_versions (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 category_id BIGINT NOT NULL REFERENCES app.facility_categories(id),
 version BIGINT NOT NULL, name VARCHAR(120) NOT NULL, status VARCHAR(16) NOT NULL,
 actor_id BIGINT REFERENCES app.users(id), reason VARCHAR(1000) NOT NULL,
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(category_id,version), UNIQUE(category_id,id)
);
WITH seed AS (
 INSERT INTO app.facility_categories(code,name) VALUES ('LIGHTING','照明设施'),('ROAD','道路设施'),('EQUIPMENT','公共设备')
 RETURNING id,name,status
)
INSERT INTO app.facility_category_versions(category_id,version,name,status,reason)
SELECT id,0,name,status,'Initial editable category directory' FROM seed;

CREATE SEQUENCE app.facility_number_seq AS BIGINT;
CREATE TABLE app.facilities (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 facility_no VARCHAR(40) NOT NULL UNIQUE DEFAULT ('FAC-' || nextval('app.facility_number_seq')::text),
 name VARCHAR(120) NOT NULL,
 category_id BIGINT NOT NULL REFERENCES app.facility_categories(id),
 category_version_id BIGINT NOT NULL,
 region_id BIGINT NOT NULL REFERENCES app.regions(id),
 location_text VARCHAR(300) NOT NULL,
 installed_on DATE, responsible_department VARCHAR(120) NOT NULL,
 internal_note VARCHAR(1000), public_visible BOOLEAN NOT NULL DEFAULT FALSE,
 status VARCHAR(16) NOT NULL DEFAULT 'ACTIVE' CHECK(status IN ('ACTIVE','DISABLED','RETIRED')),
 row_version BIGINT NOT NULL DEFAULT 0,
 created_by BIGINT NOT NULL REFERENCES app.users(id),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 FOREIGN KEY(category_id,category_version_id) REFERENCES app.facility_category_versions(category_id,id)
);
CREATE INDEX ix_facility_region ON app.facilities(region_id,status,id);
CREATE INDEX ix_facility_category ON app.facilities(category_id,status);
CREATE TABLE app.facility_replacements (
 old_facility_id BIGINT PRIMARY KEY REFERENCES app.facilities(id),
 new_facility_id BIGINT NOT NULL UNIQUE REFERENCES app.facilities(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id), reason VARCHAR(1000) NOT NULL,
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 CHECK(old_facility_id<>new_facility_id)
);
CREATE TABLE app.facility_history (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 facility_id BIGINT NOT NULL REFERENCES app.facilities(id),
 version BIGINT NOT NULL, region_id BIGINT NOT NULL REFERENCES app.regions(id),
 action VARCHAR(40) NOT NULL, snapshot JSONB NOT NULL,
 reason VARCHAR(1000) NOT NULL, actor_id BIGINT NOT NULL REFERENCES app.users(id),
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(facility_id,version)
);
CREATE TABLE app.facility_region_history (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 facility_id BIGINT NOT NULL REFERENCES app.facilities(id),
 region_id BIGINT NOT NULL REFERENCES app.regions(id),
 previous_region_id BIGINT REFERENCES app.regions(id),
 actor_id BIGINT NOT NULL REFERENCES app.users(id), reason VARCHAR(1000) NOT NULL,
 effective_from TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX ix_facility_region_history ON app.facility_region_history(facility_id,id DESC);
CREATE TABLE app.facility_location_history (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 facility_id BIGINT NOT NULL REFERENCES app.facilities(id),
 region_id BIGINT NOT NULL REFERENCES app.regions(id),
 point public.geometry(Point,4326),
 verification VARCHAR(24) NOT NULL CHECK(verification IN ('MISSING','UNVERIFIED','VERIFIED')),
 quality_issue VARCHAR(80), source VARCHAR(200) NOT NULL,
 collected_at TIMESTAMPTZ, accuracy_note VARCHAR(300), reason VARCHAR(1000) NOT NULL,
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 region_boundary_id BIGINT REFERENCES app.region_boundary_versions(id),
 campus_boundary_id BIGINT REFERENCES app.region_boundary_versions(id),
 CHECK (verification<>'VERIFIED' OR (region_boundary_id IS NOT NULL AND campus_boundary_id IS NOT NULL)),
 CHECK ((point IS NULL)=(verification='MISSING')),
 CHECK (point IS NULL OR (public.ST_X(point) BETWEEN -180 AND 180 AND public.ST_Y(point) BETWEEN -90 AND 90))
);
CREATE INDEX ix_facility_location_history ON app.facility_location_history(facility_id,id DESC);
CREATE INDEX ix_facility_location_point ON app.facility_location_history USING gist(point);
CREATE TABLE app.catalog_idempotency (
 actor_id BIGINT NOT NULL REFERENCES app.users(id), action VARCHAR(80) NOT NULL,
 request_key VARCHAR(80) NOT NULL, fingerprint CHAR(64) NOT NULL,
 resource_id BIGINT NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(actor_id,action,request_key)
);

-- Runtime cannot delete business identities or rewrite historical facts.
REVOKE DELETE ON app.regions,app.facility_categories,app.facilities FROM app_runtime;
REVOKE UPDATE,DELETE ON app.region_catalog_history,app.region_boundary_versions,
 app.facility_category_versions,app.facility_history,app.facility_region_history,
 app.facility_location_history,app.facility_replacements,app.catalog_idempotency FROM app_runtime;
CREATE FUNCTION app.protect_facility_identity() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.facility_no IS DISTINCT FROM OLD.facility_no OR NEW.id IS DISTINCT FROM OLD.id THEN
  RAISE EXCEPTION 'Facility identity is immutable';
 END IF;
 IF OLD.status='RETIRED' THEN RAISE EXCEPTION 'Retired facility is immutable'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER facility_identity_guard BEFORE UPDATE ON app.facilities
 FOR EACH ROW EXECUTE FUNCTION app.protect_facility_identity();
