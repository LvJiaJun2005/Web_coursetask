#!/usr/bin/env bash
# Verify a populated V14 database upgrades to V15 without rewriting business history.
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

snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.fault_reports r"
  query -c "SELECT md5(string_agg(row_to_json(w)::text,'|' ORDER BY id)) FROM app.work_orders w"
  query -c "SELECT md5(string_agg(row_to_json(a)::text,'|' ORDER BY id)) FROM app.work_order_assignments a"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.work_order_repair_rounds r"
  query -c "SELECT md5(string_agg(row_to_json(a)::text,'|' ORDER BY id)) FROM app.work_order_repair_attachments a"
}
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=15
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT has_table_privilege('app_runtime','app.fault_category_versions','SELECT')
 AND has_table_privilege('app_runtime','app.region_fault_category_versions','SELECT')
 AND NOT has_table_privilege('app_runtime','app.fault_category_versions','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.fault_category_versions','DELETE')
 AND NOT has_table_privilege('app_runtime','app.region_fault_category_versions','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.region_fault_category_versions','DELETE');
SQL

echo 'D4 V14-to-V15 populated upgrade passed: business and repair history is unchanged; explicit read-only runtime access to immutable category versions verified.'
D1_SECURITY_CI=1 bash scripts/tests/d4-v16-upgrade.sh
