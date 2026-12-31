#!/usr/bin/env bash
# Separate disposable database: verify upgrading existing V3 data to V4.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D1_SECURITY_CI:-}" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
db=d15_upgrade_ci
# The preceding D1 upgrade step created this separate database at V4.
export PGPASSWORD="$DB_PASSWORD"
export MIGRATION_DB_URL="jdbc:postgresql://localhost:$DB_PORT/$db?currentSchema=app"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" "$@"; }
snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg((to_jsonb(r)-'row_version')::text,'|' ORDER BY id)) FROM app.regions r"
}
[[ "$(query -c 'SELECT count(*) FROM app.region_grants')" == 4 ]]
before=$(snapshot)
mvn -B -pl backend flyway:migrate -Dflyway.target=5
[[ "$(snapshot)" == "$before" ]]
query <<'SQL' | grep -qx t
SELECT (SELECT count(*) FROM app.users)=4
 AND (SELECT count(*) FROM app.region_grants)=4
 AND (SELECT count(*) FROM app.region_catalog_history)=(SELECT count(*) FROM app.regions)
 AND NOT EXISTS(SELECT 1 FROM app.regions r WHERE NOT EXISTS(
    SELECT 1 FROM app.region_catalog_history h WHERE h.region_id=r.id AND h.version=0
      AND h.snapshot->>'code'=r.region_code AND h.snapshot->>'name'=r.region_name))
 AND (SELECT count(*) FROM app.facilities)=0
 AND EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username='upgrade-root' AND p.permission_code='FACILITY_CREATE')
 AND NOT EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username='upgrade-direct' AND p.permission_code='FACILITY_CREATE')
 AND EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username='upgrade-direct' AND p.permission_code='USER_READ')
 AND NOT EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username IN ('upgrade-nested','upgrade-expired'));
SQL
echo 'D2-1 V4-to-V5 populated upgrade passed: exact account, grant and region snapshots retained; historical region baseline and permission boundaries verified.'
