#!/usr/bin/env bash
# Verify a populated V10 database upgrades to V11 without rewriting dispatch or business history.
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

[[ "$(query -c "SELECT to_regclass('app.work_order_assignments') IS NOT NULL")" == "t" ]]
[[ "$(query -c "SELECT to_regclass('app.user_notifications') IS NOT NULL")" == "f" ]]

snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.regions r"
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.fault_reports r"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY report_id)) FROM app.fault_report_state s"
  query -c "SELECT md5(string_agg(row_to_json(w)::text,'|' ORDER BY id)) FROM app.work_orders w"
  query -c "SELECT md5(string_agg(row_to_json(a)::text,'|' ORDER BY id)) FROM app.work_order_assignments a"
  query -c "SELECT md5(string_agg(row_to_json(e)::text,'|' ORDER BY id)) FROM app.work_order_events e"
}
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=11
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.user_notifications') IS NOT NULL
 AND (SELECT count(*) FROM app.user_notifications)=0
 AND EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='NOTIFICATION_READ')
 AND NOT EXISTS(SELECT 1 FROM app.roles r
   WHERE r.role_code IN ('CAMPUS_USER','BUSINESS_ADMIN','TECHNICIAN','ACCEPTOR')
     AND NOT EXISTS(SELECT 1 FROM app.role_permissions p
       WHERE p.role_code=r.role_code AND p.permission_code='NOTIFICATION_READ'))
 AND has_table_privilege('app_runtime','app.user_notifications','SELECT')
 AND NOT has_table_privilege('app_runtime','app.user_notifications','INSERT')
 AND NOT has_table_privilege('app_runtime','app.user_notifications','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.user_notifications','DELETE')
 AND has_column_privilege('app_runtime','app.user_notifications','recipient_user_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.user_notifications','read_at','INSERT')
 AND has_column_privilege('app_runtime','app.user_notifications','read_at','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.user_notifications','title','UPDATE');
SQL

echo 'D4 V10-to-V11 populated upgrade passed: existing dispatch and work-order history is unchanged; notification inbox and least-privilege grants verified.'
D1_SECURITY_CI=1 bash scripts/tests/d4-v12-upgrade.sh
