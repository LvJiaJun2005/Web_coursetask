#!/usr/bin/env bash
# Verify a populated V11 database upgrades to V12 without retroactively changing work-order rules.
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

[[ "$(query -c "SELECT to_regclass('app.user_notifications') IS NOT NULL")" == "t" ]]
[[ "$(query -c "SELECT to_regclass('app.technician_qualifications') IS NOT NULL")" == "f" ]]

snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.regions r"
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.fault_reports r"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY report_id)) FROM app.fault_report_state s"
  query -c "SELECT md5(string_agg((to_jsonb(w)-'qualification_requirement_set_id')::text,'|' ORDER BY id)) FROM app.work_orders w"
  query -c "SELECT md5(string_agg(row_to_json(a)::text,'|' ORDER BY id)) FROM app.work_order_assignments a"
  query -c "SELECT md5(string_agg(row_to_json(n)::text,'|' ORDER BY id)) FROM app.user_notifications n"
  query -c "SELECT md5(string_agg(row_to_json(e)::text,'|' ORDER BY id)) FROM app.work_order_events e"
}
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=12
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.technician_qualifications') IS NOT NULL
 AND to_regclass('app.technician_qualification_records') IS NOT NULL
 AND to_regclass('app.technician_qualification_reviews') IS NOT NULL
 AND to_regclass('app.fault_category_qualification_sets') IS NOT NULL
 AND to_regclass('app.fault_category_qualification_requirements') IS NOT NULL
 AND (SELECT count(*) FROM app.technician_qualifications)=0
 AND (SELECT count(*) FROM app.technician_qualification_records)=0
 AND (SELECT count(*) FROM app.fault_category_qualification_sets)=0
 AND NOT EXISTS(SELECT 1 FROM app.work_orders WHERE qualification_requirement_set_id IS NOT NULL)
 AND has_column_privilege('app_runtime','app.work_orders','qualification_requirement_set_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_orders','qualification_requirement_set_id','UPDATE')
 AND has_column_privilege('app_runtime','app.technician_qualification_records','evidence_description','INSERT')
 AND NOT has_column_privilege('app_runtime','app.technician_qualification_records','status','INSERT')
 AND has_column_privilege('app_runtime','app.technician_qualification_records','status','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.technician_qualification_reviews','DELETE');
SQL

echo 'D4 V11-to-V12 populated upgrade passed: existing users, regions, facilities, reports, work orders, dispatch history and notifications are unchanged; pre-existing work orders retain a null qualification-rule snapshot.'
D1_SECURITY_CI=1 bash scripts/tests/d4-v13-upgrade.sh
