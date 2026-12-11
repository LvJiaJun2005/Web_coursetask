#!/usr/bin/env bash
# Verify a populated V9 database upgrades to V10 without rewriting existing business data.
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

[[ "$(query -c "SELECT to_regclass('app.work_orders') IS NOT NULL")" == "t" ]]
[[ "$(query -c "SELECT to_regclass('app.work_order_assignments') IS NOT NULL")" == "f" ]]

snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.regions r"
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.fault_reports r"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY report_id)) FROM app.fault_report_state s"
  query -c "SELECT md5(string_agg(row_to_json(w)::text,'|' ORDER BY id)) FROM app.work_orders w"
  query -c "SELECT md5(string_agg(row_to_json(l)::text,'|' ORDER BY id)) FROM app.work_order_report_links l"
  query -c "SELECT md5(string_agg(row_to_json(e)::text,'|' ORDER BY id)) FROM app.work_order_events e"
}
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=10
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.work_order_assignments') IS NOT NULL
 AND (SELECT count(*) FROM app.work_order_assignments)=0
 AND has_table_privilege('app_runtime','app.work_order_assignments','SELECT')
 AND NOT has_table_privilege('app_runtime','app.work_order_assignments','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_assignments','assigned_to','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_assignments','status','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_assignments','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_order_assignments','assigned_to','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_assignments','DELETE')
 AND has_column_privilege('app_runtime','app.work_orders','status','UPDATE')
 AND has_column_privilege('app_runtime','app.work_orders','current_technician_user_id','UPDATE')
 AND EXISTS(SELECT 1 FROM app.role_permissions
   WHERE role_code='BUSINESS_ADMIN' AND permission_code='WORK_ORDER_DISPATCH')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_work_order_assignment_active');
SQL

echo 'D4 V9-to-V10 populated upgrade passed: existing users, regions, facilities, reports, work orders and event history are unchanged; dispatch schema and runtime privileges verified.'
D1_SECURITY_CI=1 bash scripts/tests/d4-v11-upgrade.sh
