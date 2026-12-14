#!/usr/bin/env bash
# Verify a populated V19 database upgrades to V20 without rewriting facility or work-order history.
set -Eeuo pipefail
[[ "$GITHUB_ACTIONS" == true && "$D1_SECURITY_CI" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
: "$DB_PASSWORD" "$MIGRATOR_USERNAME" "$MIGRATOR_PASSWORD"
db=d15_upgrade_ci
migration_host="$DB_HOST"
if [[ -v MIGRATION_DB_HOST ]]; then migration_host="$MIGRATION_DB_HOST"; fi
export PGPASSWORD="$DB_PASSWORD"
export MIGRATION_DB_URL="jdbc:postgresql://$migration_host:$DB_PORT/$db?currentSchema=app"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" "$@"; }
migrator_query() { PGPASSWORD="$MIGRATOR_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U "$MIGRATOR_USERNAME" -d "$db" -c "$1"; }

before_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
if [[ "$before_version" != "19" ]]; then
  echo "Expected populated upgrade database at V19 before D6 upgrade; found V$before_version." >&2
  exit 1
fi
before_orders="$(query -c "SELECT md5(COALESCE(string_agg(concat_ws('|',id,work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,region_id_snapshot,region_name_snapshot,facility_category_id,facility_category_name_snapshot,fault_category_id,global_category_version_id,COALESCE(region_category_version_id::text,''),event_description,priority,status,created_by,COALESCE(current_technician_user_id::text,''),current_acceptance_user_id,row_version,created_at::text,updated_at::text),'|' ORDER BY id),'')) FROM app.work_orders")"
before_events="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")"
before_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
before_assignments="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY id),'')) FROM app.work_order_assignments a")"
before_rounds="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.work_order_repair_rounds r")"
before_decisions="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(d)::text,'|' ORDER BY id),'')) FROM app.work_order_acceptance_decisions d")"

# Seed one pre-V20 unverified latest location so the migration's quality-issue backfill is observable.
probe_info="$(migrator_query "
  WITH candidate AS (
    SELECT f.id AS facility_id,f.region_id,
      (SELECT id FROM app.users WHERE status='ACTIVE' ORDER BY id LIMIT 1) AS actor_id
    FROM app.facilities f
    ORDER BY f.id LIMIT 1
  )
  INSERT INTO app.facility_location_history(
    facility_id,region_id,point,verification,quality_issue,source,accuracy_note,reason,actor_id,recorded_at
  )
  SELECT facility_id,region_id,public.ST_SetSRID(public.ST_MakePoint(120.5,30.5),4326),
    'UNVERIFIED','D6_UPGRADE_BACKFILL_PROBE',
    'D6 V20 upgrade test','Synthetic non-production probe coordinate',
    'Verify V20 backfills a pre-existing unverified coordinate quality issue.',actor_id,clock_timestamp()
  FROM candidate
  RETURNING facility_id || '|' || id
")"
IFS='|' read -r probe_facility_id probe_location_id <<< "$probe_info"
[[ -n "$probe_facility_id" && -n "$probe_location_id" ]]

# Seed a second unverified location effective at an existing work order's creation time.
# This guarantees the backfill creates at least one non-null immutable spatial snapshot.
snapshot_probe_info="$(migrator_query "
  WITH candidate AS (
    SELECT w.facility_id,w.region_id_snapshot AS region_id,
      (SELECT id FROM app.users WHERE status='ACTIVE' ORDER BY id LIMIT 1) AS actor_id,
      w.created_at,
      COALESCE(
        (SELECT max(h.recorded_at) FROM app.facility_location_history h
         WHERE h.facility_id=w.facility_id AND h.recorded_at<w.created_at),
        w.created_at-interval '1 microsecond'
      )+interval '1 microsecond' AS probe_recorded_at
    FROM app.work_orders w
    ORDER BY w.created_at,w.id LIMIT 1
  )
  INSERT INTO app.facility_location_history(
    facility_id,region_id,point,verification,quality_issue,source,accuracy_note,reason,actor_id,recorded_at
  )
  SELECT facility_id,region_id,public.ST_SetSRID(public.ST_MakePoint(120.6,30.6),4326),
    'UNVERIFIED','D6_UPGRADE_SNAPSHOT_PROBE',
    'D6 V20 snapshot upgrade test','Synthetic non-production historical coordinate',
    'Verify V20 backfills an immutable spatial snapshot for an existing work order.',actor_id,probe_recorded_at
  FROM candidate
  RETURNING facility_id || '|' || region_id || '|' || id
")"
IFS='|' read -r snapshot_probe_facility_id snapshot_probe_region_id snapshot_probe_location_id <<< "$snapshot_probe_info"
[[ -n "$snapshot_probe_facility_id" && -n "$snapshot_probe_region_id" && -n "$snapshot_probe_location_id" ]]
snapshot_probe_work_order_id="$(query -c "SELECT id FROM app.work_orders
  WHERE facility_id=$snapshot_probe_facility_id AND region_id_snapshot=$snapshot_probe_region_id
    AND created_at >= (SELECT recorded_at FROM app.facility_location_history WHERE id=$snapshot_probe_location_id)
  ORDER BY created_at,id LIMIT 1")"
[[ -n "$snapshot_probe_work_order_id" ]]

before_locations="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(l)::text,'|' ORDER BY id),'')) FROM app.facility_location_history l")"
before_facility_history="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(h)::text,'|' ORDER BY id),'')) FROM app.facility_history h")"
before_order_count="$(query -c "SELECT count(*) FROM app.work_orders")"

mvn -B -pl backend flyway:migrate -Dflyway.target=20
after_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
[[ "$after_version" == "20" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(concat_ws('|',id,work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,region_id_snapshot,region_name_snapshot,facility_category_id,facility_category_name_snapshot,fault_category_id,global_category_version_id,COALESCE(region_category_version_id::text,''),event_description,priority,status,created_by,COALESCE(current_technician_user_id::text,''),current_acceptance_user_id,row_version,created_at::text,updated_at::text),'|' ORDER BY id),'')) FROM app.work_orders")" == "$before_orders" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")" == "$before_events" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")" == "$before_notifications" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY id),'')) FROM app.work_order_assignments a")" == "$before_assignments" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.work_order_repair_rounds r")" == "$before_rounds" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(d)::text,'|' ORDER BY id),'')) FROM app.work_order_acceptance_decisions d")" == "$before_decisions" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(l)::text,'|' ORDER BY id),'')) FROM app.facility_location_history l")" == "$before_locations" ]]
[[ "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(h)::text,'|' ORDER BY id),'')) FROM app.facility_history h")" == "$before_facility_history" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_orders")" == "$before_order_count" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_orders
  WHERE id=$snapshot_probe_work_order_id AND facility_location_history_id=$snapshot_probe_location_id
    AND facility_point_snapshot IS NOT NULL AND coordinate_verification_snapshot='UNVERIFIED'
    AND spatial_snapshot_recorded_at=created_at")" == 1 ]]

query <<SQL | grep -qx t
SELECT
  (SELECT count(*) FROM app.work_orders WHERE coordinate_verification_snapshot NOT IN ('MISSING','UNVERIFIED','VERIFIED'))=0
  AND NOT EXISTS(
    SELECT 1 FROM app.work_orders w
    LEFT JOIN LATERAL (
      SELECT h.* FROM app.facility_location_history h
      WHERE h.facility_id=w.facility_id AND h.recorded_at<=w.created_at
      ORDER BY h.recorded_at DESC,h.id DESC LIMIT 1
    ) l ON TRUE
    WHERE w.facility_location_history_id IS DISTINCT FROM l.id
       OR public.ST_AsEWKB(w.facility_point_snapshot) IS DISTINCT FROM public.ST_AsEWKB(l.point)
  )
  AND NOT EXISTS(
    SELECT 1 FROM app.work_orders w
    WHERE w.spatial_snapshot_recorded_at IS DISTINCT FROM w.created_at
       OR (w.coordinate_verification_snapshot='VERIFIED' AND
           (w.facility_point_snapshot IS NULL OR w.region_boundary_version_id IS NULL
            OR w.campus_boundary_version_id IS NULL))
  )
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_orders'::regclass
    AND tgname='work_order_spatial_snapshot_capture' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_orders'::regclass
    AND tgname='work_order_spatial_snapshot_update_guard' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_orders'::regclass
    AND tgname='work_order_update_guard' AND tgenabled='O' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.facility_location_history'::regclass
    AND tgname='facility_location_quality_issue' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.region_boundary_versions'::regclass
    AND tgname='region_boundary_quality_issue' AND NOT tgisinternal)
  AND to_regclass('app.ix_work_order_spatial_point') IS NOT NULL
  AND to_regclass('app.ix_work_order_spatial_region_time') IS NOT NULL
  AND to_regclass('app.ix_facility_location_geography') IS NOT NULL
  AND to_regclass('app.uq_gis_quality_issue_dedupe') IS NOT NULL
  AND EXISTS(SELECT 1 FROM app.role_permissions
    WHERE role_code='BUSINESS_ADMIN' AND permission_code='GIS_READ')
  AND has_table_privilege('app_runtime','app.gis_data_quality_issues','SELECT')
  AND NOT has_table_privilege('app_runtime','app.gis_data_quality_issues','INSERT')
  AND NOT has_table_privilege('app_runtime','app.gis_data_quality_issues','UPDATE')
  AND NOT has_table_privilege('app_runtime','app.gis_data_quality_issues','DELETE')
  AND EXISTS(SELECT 1 FROM app.gis_data_quality_issues
    WHERE facility_id=$probe_facility_id AND location_history_id=$probe_location_id
      AND issue_code='D6_UPGRADE_BACKFILL_PROBE' AND status='OPEN');
SQL

probe_error=$(mktemp)
if PGPASSWORD="$MIGRATOR_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" \
  -U "$MIGRATOR_USERNAME" -d "$db" -c "
    UPDATE app.work_orders
    SET facility_point_snapshot=public.ST_SetSRID(public.ST_MakePoint(0,0),4326)
    WHERE id=$snapshot_probe_work_order_id
  " >/dev/null 2>"$probe_error"; then
  rm -f "$probe_error"
  echo "FAIL: V20 allowed an immutable work-order spatial snapshot to be rewritten." >&2
  exit 1
fi
if ! grep -q "Work-order spatial snapshots are immutable" "$probe_error"; then
  cat "$probe_error" >&2
  rm -f "$probe_error"
  echo "FAIL: snapshot update was rejected for an unexpected reason." >&2
  exit 1
fi
rm -f "$probe_error"

echo 'D6 V19-to-V20 populated upgrade passed: prior work-order, facility, repair, acceptance, event, notification and coordinate histories are unchanged; spatial snapshots, quality ledger, GIS permission and runtime read-only boundary are installed.'
