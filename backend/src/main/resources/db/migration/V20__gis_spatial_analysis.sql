-- D6: GIS spatial snapshots, server-side spatial query support and regional heatmap foundations.
-- V1-V19 remain immutable. All changes are additive and preserve existing work-order history.

INSERT INTO app.permissions(permission_code,description)
VALUES ('GIS_READ','Read GIS layers and spatial summaries within the granted region scope')
ON CONFLICT (permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
VALUES ('BUSINESS_ADMIN','GIS_READ')
ON CONFLICT DO NOTHING;

ALTER TABLE app.work_orders
  ADD COLUMN facility_location_history_id BIGINT REFERENCES app.facility_location_history(id),
  ADD COLUMN facility_point_snapshot public.geometry(Point,4326),
  ADD COLUMN region_boundary_version_id BIGINT REFERENCES app.region_boundary_versions(id),
  ADD COLUMN campus_boundary_version_id BIGINT REFERENCES app.region_boundary_versions(id),
  ADD COLUMN coordinate_verification_snapshot VARCHAR(16) NOT NULL DEFAULT 'MISSING'
    CHECK (coordinate_verification_snapshot IN ('MISSING','UNVERIFIED','VERIFIED')),
  ADD COLUMN spatial_snapshot_recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  ADD CONSTRAINT ck_work_order_spatial_snapshot_verified CHECK (
    coordinate_verification_snapshot<>'VERIFIED'
    OR (facility_point_snapshot IS NOT NULL
      AND region_boundary_version_id IS NOT NULL
      AND campus_boundary_version_id IS NOT NULL)
  );

-- Backfill each historical work order from the latest location and boundary versions
-- that were effective when that work order was created. Missing/unverified data stays explicit.
-- V9 protects runtime work-order updates through an audited priority-change guard.
-- This migration only adds derived spatial snapshots, so disable that one user trigger
-- for this bounded backfill and restore it immediately afterwards in the same transaction.
ALTER TABLE app.work_orders DISABLE TRIGGER work_order_update_guard;

WITH spatial AS (
  SELECT w.id,
    l.id AS location_id,
    l.region_id AS location_region_id,
    l.point,
    l.verification,
    l.region_boundary_id AS location_region_boundary_id,
    l.campus_boundary_id AS location_campus_boundary_id,
    rb.id AS region_boundary_id,
    rb.boundary AS region_boundary,
    cb.id AS campus_boundary_id,
    cb.boundary AS campus_boundary,
    CASE
      WHEN l.id IS NULL OR l.point IS NULL THEN 'MISSING'
      WHEN l.verification='VERIFIED'
        AND l.region_id=w.region_id_snapshot
        AND l.region_boundary_id=rb.id
        AND l.campus_boundary_id=cb.id
        AND rb.boundary IS NOT NULL AND cb.boundary IS NOT NULL
        AND public.ST_Contains(rb.boundary,l.point)
        AND public.ST_Contains(cb.boundary,l.point)
        THEN 'VERIFIED'
      ELSE 'UNVERIFIED'
    END AS coordinate_status
  FROM app.work_orders w
  LEFT JOIN LATERAL (
    SELECT h.* FROM app.facility_location_history h
    WHERE h.facility_id=w.facility_id AND h.recorded_at<=w.created_at
    ORDER BY h.recorded_at DESC,h.id DESC LIMIT 1
  ) l ON TRUE
  LEFT JOIN LATERAL (
    SELECT b.id,b.boundary FROM app.region_boundary_versions b
    WHERE b.region_id=w.region_id_snapshot AND b.effective_from<=w.created_at
    ORDER BY b.effective_from DESC,b.version DESC LIMIT 1
  ) rb ON TRUE
  LEFT JOIN LATERAL (
    SELECT b.id,b.boundary FROM app.region_boundary_versions b
    JOIN app.regions root ON root.id=b.region_id AND root.parent_id IS NULL
    WHERE b.effective_from<=w.created_at
    ORDER BY b.effective_from DESC,b.version DESC LIMIT 1
  ) cb ON TRUE
) 
UPDATE app.work_orders w
SET facility_location_history_id=s.location_id,
    facility_point_snapshot=s.point,
    region_boundary_version_id=s.region_boundary_id,
    campus_boundary_version_id=s.campus_boundary_id,
    coordinate_verification_snapshot=s.coordinate_status,
    spatial_snapshot_recorded_at=w.created_at
FROM spatial s
WHERE s.id=w.id;

ALTER TABLE app.work_orders ENABLE TRIGGER work_order_update_guard;

CREATE INDEX ix_work_order_spatial_point
  ON app.work_orders USING gist(facility_point_snapshot)
  WHERE facility_point_snapshot IS NOT NULL;
CREATE INDEX ix_work_order_spatial_region_time
  ON app.work_orders(region_id_snapshot,created_at DESC,id DESC);
CREATE INDEX ix_facility_location_geography
  ON app.facility_location_history USING gist((point::public.geography))
  WHERE point IS NOT NULL;

CREATE FUNCTION app.capture_work_order_spatial_snapshot()
RETURNS trigger LANGUAGE plpgsql AS $capture_spatial$
DECLARE
  loc RECORD;
  region_boundary_id BIGINT;
  region_boundary public.geometry(MultiPolygon,4326);
  campus_boundary_id BIGINT;
  campus_boundary public.geometry(MultiPolygon,4326);
BEGIN
  SELECT h.id,h.region_id,h.point,h.verification,h.region_boundary_id,h.campus_boundary_id
    INTO loc
  FROM app.facility_location_history h
  WHERE h.facility_id=NEW.facility_id AND h.recorded_at<=NEW.created_at
  ORDER BY h.recorded_at DESC,h.id DESC
  LIMIT 1;

  SELECT b.id,b.boundary INTO region_boundary_id,region_boundary
  FROM app.region_boundary_versions b
  WHERE b.region_id=NEW.region_id_snapshot AND b.effective_from<=NEW.created_at
  ORDER BY b.effective_from DESC,b.version DESC
  LIMIT 1;

  SELECT b.id,b.boundary INTO campus_boundary_id,campus_boundary
  FROM app.region_boundary_versions b
  JOIN app.regions root ON root.id=b.region_id AND root.parent_id IS NULL
  WHERE b.effective_from<=NEW.created_at
  ORDER BY b.effective_from DESC,b.version DESC
  LIMIT 1;

  NEW.facility_location_history_id := loc.id;
  NEW.facility_point_snapshot := loc.point;
  NEW.region_boundary_version_id := region_boundary_id;
  NEW.campus_boundary_version_id := campus_boundary_id;
  NEW.spatial_snapshot_recorded_at := NEW.created_at;

  IF loc.id IS NULL OR loc.point IS NULL THEN
    NEW.coordinate_verification_snapshot := 'MISSING';
  ELSIF loc.verification='VERIFIED'
    AND loc.region_id=NEW.region_id_snapshot
    AND loc.region_boundary_id=region_boundary_id
    AND loc.campus_boundary_id=campus_boundary_id
    AND region_boundary IS NOT NULL AND campus_boundary IS NOT NULL
    AND public.ST_Contains(region_boundary,loc.point)
    AND public.ST_Contains(campus_boundary,loc.point) THEN
    NEW.coordinate_verification_snapshot := 'VERIFIED';
  ELSE
    NEW.coordinate_verification_snapshot := 'UNVERIFIED';
  END IF;
  RETURN NEW;
END $capture_spatial$;

CREATE TRIGGER work_order_spatial_snapshot_capture
  BEFORE INSERT ON app.work_orders
  FOR EACH ROW EXECUTE FUNCTION app.capture_work_order_spatial_snapshot();

CREATE FUNCTION app.protect_work_order_spatial_snapshot()
RETURNS trigger LANGUAGE plpgsql AS $protect_spatial$
BEGIN
  IF NEW.facility_location_history_id IS DISTINCT FROM OLD.facility_location_history_id
    OR public.ST_AsEWKB(NEW.facility_point_snapshot) IS DISTINCT FROM public.ST_AsEWKB(OLD.facility_point_snapshot)
    OR NEW.region_boundary_version_id IS DISTINCT FROM OLD.region_boundary_version_id
    OR NEW.campus_boundary_version_id IS DISTINCT FROM OLD.campus_boundary_version_id
    OR NEW.coordinate_verification_snapshot IS DISTINCT FROM OLD.coordinate_verification_snapshot
    OR NEW.spatial_snapshot_recorded_at IS DISTINCT FROM OLD.spatial_snapshot_recorded_at THEN
    RAISE EXCEPTION 'Work-order spatial snapshots are immutable';
  END IF;
  RETURN NEW;
END $protect_spatial$;

CREATE TRIGGER work_order_spatial_snapshot_update_guard
  BEFORE UPDATE ON app.work_orders
  FOR EACH ROW EXECUTE FUNCTION app.protect_work_order_spatial_snapshot();

CREATE TABLE app.gis_data_quality_issues (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  facility_id BIGINT NOT NULL REFERENCES app.facilities(id),
  region_id BIGINT NOT NULL REFERENCES app.regions(id),
  location_history_id BIGINT REFERENCES app.facility_location_history(id),
  region_boundary_version_id BIGINT REFERENCES app.region_boundary_versions(id),
  campus_boundary_version_id BIGINT REFERENCES app.region_boundary_versions(id),
  issue_code VARCHAR(80) NOT NULL,
  severity VARCHAR(12) NOT NULL DEFAULT 'WARNING'
    CHECK (severity IN ('INFO','WARNING','ERROR')),
  status VARCHAR(12) NOT NULL DEFAULT 'OPEN'
    CHECK (status IN ('OPEN','RESOLVED')),
  details JSONB NOT NULL DEFAULT '{}'::jsonb,
  detected_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  resolved_at TIMESTAMPTZ,
  resolution_note VARCHAR(1000),
  CHECK ((status='OPEN' AND resolved_at IS NULL AND resolution_note IS NULL)
      OR (status='RESOLVED' AND resolved_at IS NOT NULL AND resolution_note IS NOT NULL))
);

CREATE INDEX ix_gis_quality_open_region
  ON app.gis_data_quality_issues(region_id,detected_at DESC,id DESC)
  WHERE status='OPEN';
CREATE INDEX ix_gis_quality_facility_history
  ON app.gis_data_quality_issues(facility_id,location_history_id,detected_at DESC);
CREATE UNIQUE INDEX uq_gis_quality_issue_dedupe
  ON app.gis_data_quality_issues(
    facility_id,COALESCE(location_history_id,0),issue_code,
    COALESCE(region_boundary_version_id,0),COALESCE(campus_boundary_version_id,0)
  );

-- This trigger runs with the migration owner so app_runtime receives no direct write
-- privilege on the issue ledger. A verified replacement location resolves prior issues.
CREATE FUNCTION app.record_facility_location_quality_issue()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,app,public
AS $record_location_quality$
DECLARE issue_code TEXT;
BEGIN
  IF NEW.point IS NULL THEN
    issue_code := 'COORDINATE_MISSING';
  ELSIF NEW.verification<>'VERIFIED' THEN
    issue_code := COALESCE(NEW.quality_issue,'COORDINATE_UNVERIFIED');
  ELSE
    UPDATE app.gis_data_quality_issues
    SET status='RESOLVED',resolved_at=clock_timestamp(),
        resolution_note='Superseded by a newly verified facility location record'
    WHERE facility_id=NEW.facility_id AND status='OPEN';
    RETURN NEW;
  END IF;

  INSERT INTO app.gis_data_quality_issues(
    facility_id,region_id,location_history_id,region_boundary_version_id,
    campus_boundary_version_id,issue_code,severity,details
  ) VALUES (
    NEW.facility_id,NEW.region_id,NEW.id,NEW.region_boundary_id,
    NEW.campus_boundary_id,issue_code,
    CASE WHEN issue_code IN ('OUTSIDE_OR_ON_CAMPUS_BOUNDARY','OUTSIDE_OR_ON_REGION_BOUNDARY',
      'OVERLAPPING_REGION_BOUNDARY','BOUNDARY_UNAVAILABLE') THEN 'ERROR' ELSE 'WARNING' END,
    jsonb_build_object('verification',NEW.verification,'qualityIssue',NEW.quality_issue,
      'source',NEW.source,'accuracyNote',NEW.accuracy_note,'collectedAt',NEW.collected_at)
  )
  ON CONFLICT DO NOTHING;
  RETURN NEW;
END $record_location_quality$;

CREATE TRIGGER facility_location_quality_issue
  AFTER INSERT ON app.facility_location_history
  FOR EACH ROW EXECUTE FUNCTION app.record_facility_location_quality_issue();

-- Publishing a new boundary does not silently rewrite facility coordinates. Existing
-- points that now fall outside or reference an obsolete boundary version become review items.
CREATE FUNCTION app.record_region_boundary_quality_issues()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,app,public
AS $record_boundary_quality$
DECLARE
  is_campus BOOLEAN;
  item RECORD;
  issue_code TEXT;
BEGIN
  SELECT (r.parent_id IS NULL) INTO is_campus
  FROM app.regions r WHERE r.id=NEW.region_id;

  FOR item IN
    SELECT f.id AS facility_id,f.region_id,l.id AS location_id,l.point,
      l.region_boundary_id,l.campus_boundary_id
    FROM app.facilities f
    JOIN LATERAL (
      SELECT h.* FROM app.facility_location_history h
      WHERE h.facility_id=f.id
      ORDER BY h.recorded_at DESC,h.id DESC LIMIT 1
    ) l ON TRUE
    WHERE (is_campus OR f.region_id=NEW.region_id)
      AND l.point IS NOT NULL
  LOOP
    issue_code := NULL;
    IF is_campus THEN
      IF NOT public.ST_Contains(NEW.boundary,item.point) THEN
        issue_code := 'OUTSIDE_OR_ON_CAMPUS_BOUNDARY';
      ELSIF item.campus_boundary_id IS DISTINCT FROM NEW.id THEN
        issue_code := 'CAMPUS_BOUNDARY_VERSION_STALE';
      END IF;
    ELSE
      IF NOT public.ST_Contains(NEW.boundary,item.point) THEN
        issue_code := 'OUTSIDE_OR_ON_REGION_BOUNDARY';
      ELSIF item.region_boundary_id IS DISTINCT FROM NEW.id THEN
        issue_code := 'REGION_BOUNDARY_VERSION_STALE';
      END IF;
    END IF;

    IF issue_code IS NOT NULL THEN
      INSERT INTO app.gis_data_quality_issues(
        facility_id,region_id,location_history_id,region_boundary_version_id,
        campus_boundary_version_id,issue_code,severity,details
      ) VALUES (
        item.facility_id,item.region_id,item.location_id,
        CASE WHEN is_campus THEN item.region_boundary_id ELSE NEW.id END,
        CASE WHEN is_campus THEN NEW.id ELSE item.campus_boundary_id END,
        issue_code,'WARNING',
        jsonb_build_object('publishedBoundaryVersionId',NEW.id,
          'publishedRegionId',NEW.region_id,'point',public.ST_AsGeoJSON(item.point))
      )
      ON CONFLICT DO NOTHING;
    END IF;
  END LOOP;
  RETURN NEW;
END $record_boundary_quality$;

CREATE TRIGGER region_boundary_quality_issue
  AFTER INSERT ON app.region_boundary_versions
  FOR EACH ROW EXECUTE FUNCTION app.record_region_boundary_quality_issues();

-- Backfill current coordinate/boundary issues for locations that predate V20.
WITH latest AS (
  SELECT f.id AS facility_id,l.id AS location_history_id,l.region_id,l.point,l.verification,
    l.quality_issue,l.source,l.accuracy_note,l.collected_at,l.region_boundary_id AS recorded_region_boundary_id,
    l.campus_boundary_id AS recorded_campus_boundary_id,
    rb.id AS current_region_boundary_id,rb.boundary AS current_region_boundary,
    cb.id AS current_campus_boundary_id,cb.boundary AS current_campus_boundary
  FROM app.facilities f
  JOIN LATERAL (
    SELECT h.* FROM app.facility_location_history h
    WHERE h.facility_id=f.id ORDER BY h.recorded_at DESC,h.id DESC LIMIT 1
  ) l ON TRUE
  LEFT JOIN LATERAL (
    SELECT b.id,b.boundary FROM app.region_boundary_versions b
    WHERE b.region_id=l.region_id AND b.effective_from<=CURRENT_TIMESTAMP
    ORDER BY b.effective_from DESC,b.version DESC LIMIT 1
  ) rb ON TRUE
  LEFT JOIN LATERAL (
    SELECT b.id,b.boundary FROM app.region_boundary_versions b
    JOIN app.regions root ON root.id=b.region_id AND root.parent_id IS NULL
    WHERE b.effective_from<=CURRENT_TIMESTAMP
    ORDER BY b.effective_from DESC,b.version DESC LIMIT 1
  ) cb ON TRUE
), classified AS (
  SELECT *,
    CASE
      WHEN point IS NULL THEN COALESCE(quality_issue,'COORDINATE_MISSING')
      WHEN verification<>'VERIFIED' THEN COALESCE(quality_issue,'COORDINATE_UNVERIFIED')
      WHEN current_region_boundary_id IS NULL OR current_campus_boundary_id IS NULL THEN 'BOUNDARY_UNAVAILABLE'
      WHEN NOT public.ST_Contains(current_campus_boundary,point) THEN 'OUTSIDE_OR_ON_CAMPUS_BOUNDARY'
      WHEN NOT public.ST_Contains(current_region_boundary,point) THEN 'OUTSIDE_OR_ON_REGION_BOUNDARY'
      WHEN EXISTS(
        SELECT 1 FROM app.regions other
        JOIN LATERAL (
          SELECT b.boundary FROM app.region_boundary_versions b
          WHERE b.region_id=other.id AND b.effective_from<=CURRENT_TIMESTAMP
          ORDER BY b.effective_from DESC,b.version DESC LIMIT 1
        ) ob ON TRUE
        WHERE other.id<>l.region_id AND other.parent_id IS NOT NULL
          AND other.status='ACTIVE'
          AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=other.id AND child.status='ACTIVE')
          AND public.ST_Covers(ob.boundary,l.point)
      ) THEN 'OVERLAPPING_REGION_BOUNDARY'
      WHEN recorded_region_boundary_id IS DISTINCT FROM current_region_boundary_id THEN 'REGION_BOUNDARY_VERSION_STALE'
      WHEN recorded_campus_boundary_id IS DISTINCT FROM current_campus_boundary_id THEN 'CAMPUS_BOUNDARY_VERSION_STALE'
      ELSE NULL
    END AS issue_code
  FROM latest l
)
INSERT INTO app.gis_data_quality_issues(
  facility_id,region_id,location_history_id,region_boundary_version_id,
  campus_boundary_version_id,issue_code,severity,details
)
SELECT facility_id,region_id,location_history_id,current_region_boundary_id,
  current_campus_boundary_id,issue_code,
  CASE WHEN issue_code IN ('BOUNDARY_UNAVAILABLE','OUTSIDE_OR_ON_CAMPUS_BOUNDARY',
    'OUTSIDE_OR_ON_REGION_BOUNDARY','OVERLAPPING_REGION_BOUNDARY') THEN 'ERROR' ELSE 'WARNING' END,
  jsonb_build_object('verification',verification,'qualityIssue',quality_issue,
    'source',source,'accuracyNote',accuracy_note,'collectedAt',collected_at,
    'recordedRegionBoundaryId',recorded_region_boundary_id,
    'recordedCampusBoundaryId',recorded_campus_boundary_id)
FROM classified
WHERE issue_code IS NOT NULL
ON CONFLICT DO NOTHING;

REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON app.gis_data_quality_issues FROM app_runtime;
GRANT SELECT ON app.gis_data_quality_issues TO app_runtime;

COMMENT ON COLUMN app.work_orders.facility_point_snapshot IS
  'Immutable WGS84 facility point captured at work-order creation; never follows later facility moves.';
COMMENT ON COLUMN app.work_orders.coordinate_verification_snapshot IS
  'Coordinate verification state at work-order creation; only VERIFIED snapshots enter precise spatial density analysis.';
COMMENT ON TABLE app.gis_data_quality_issues IS
  'Append-only GIS coordinate and boundary quality issue ledger; verified replacement location records resolve open issues.';
