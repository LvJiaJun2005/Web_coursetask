#!/usr/bin/env bash
# Continue only the separate CI upgrade database created by d1-v4-upgrade.sh.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D1_SECURITY_CI:-}" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
db=d15_upgrade_ci
export PGPASSWORD="$DB_PASSWORD"
export MIGRATION_DB_URL="jdbc:postgresql://localhost:$DB_PORT/$db?currentSchema=app"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" "$@"; }
query <<'SQL'
WITH fixture AS (
 INSERT INTO app.facilities(name,category_id,category_version_id,region_id,location_text,responsible_department,created_by)
 SELECT 'V5 isolated facility',c.id,v.id,r.id,'Synthetic upgrade site','CI',u.id
 FROM app.facility_categories c JOIN app.facility_category_versions v ON v.category_id=c.id AND v.version=c.row_version,
 app.regions r,app.users u WHERE c.code='LIGHTING' AND r.region_code='UPGRADE_REGION' AND u.username='upgrade-root'
 RETURNING id,facility_no,region_id,created_by
)
INSERT INTO app.facility_history(facility_id,version,region_id,action,snapshot,reason,actor_id)
SELECT id,0,region_id,'CREATE',jsonb_build_object('facilityNo',facility_no),'V5 synthetic fixture',created_by FROM fixture;
INSERT INTO app.facility_region_history(facility_id,region_id,actor_id,reason)
SELECT id,region_id,created_by,'V5 synthetic fixture' FROM app.facilities WHERE name='V5 isolated facility';
INSERT INTO app.facility_location_history(facility_id,region_id,verification,quality_issue,source,reason,actor_id)
SELECT id,region_id,'MISSING','COORDINATE_MISSING','NOT_COLLECTED','V5 synthetic fixture',created_by
FROM app.facilities WHERE name='V5 isolated facility';
SQL
snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_history h"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_region_history h"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_location_history h"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.region_catalog_history h"
}
[[ "$(query -c 'SELECT count(*) FROM app.facilities')" == 1 ]]
before=$(snapshot)
mvn -B -pl backend flyway:migrate -Dflyway.target=6
[[ "$(snapshot)" == "$before" ]]
query <<'SQL' | grep -qx t
SELECT (SELECT count(*) FROM app.facilities)=1
 AND (SELECT count(*) FROM app.facility_history)=1
 AND (SELECT count(*) FROM app.facility_import_batches)=0
 AND EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username='upgrade-root' AND p.permission_code='FACILITY_IMPORT')
 AND NOT EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username='upgrade-direct' AND p.permission_code='FACILITY_IMPORT');
SQL
echo 'D2-2 V5-to-V6 populated upgrade passed: existing facility identity, location and archive history, grants and regional baseline preserved; no automatic regional import permission.'
