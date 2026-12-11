#!/usr/bin/env bash
# Verify a populated V12 database upgrades to V13 without changing D0-D4-2 business history.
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

[[ "$(query -c "SELECT to_regclass('app.work_order_repair_rounds') IS NOT NULL")" == "f" ]]
snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.regions r"
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.fault_reports r"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY report_id)) FROM app.fault_report_state s"
  query -c "SELECT md5(string_agg(row_to_json(w)::text,'|' ORDER BY id)) FROM app.work_orders w"
  query -c "SELECT md5(string_agg(row_to_json(a)::text,'|' ORDER BY id)) FROM app.work_order_assignments a"
  query -c "SELECT md5(string_agg(row_to_json(n)::text,'|' ORDER BY id)) FROM app.user_notifications n"
  query -c "SELECT md5(string_agg(row_to_json(q)::text,'|' ORDER BY id)) FROM app.technician_qualifications q"
  query -c "SELECT md5(string_agg(row_to_json(q)::text,'|' ORDER BY id)) FROM app.technician_qualification_records q"
  query -c "SELECT md5(string_agg(row_to_json(q)::text,'|' ORDER BY id)) FROM app.technician_qualification_reviews q"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY id)) FROM app.fault_category_qualification_sets s"
  query -c "SELECT md5(string_agg(row_to_json(q)::text,'|' ORDER BY id)) FROM app.fault_category_qualification_requirements q"
  query -c "SELECT md5(string_agg(row_to_json(e)::text,'|' ORDER BY id)) FROM app.work_order_events e"
}
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=13
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.work_order_repair_rounds') IS NOT NULL
 AND to_regclass('app.work_order_repair_records') IS NOT NULL
 AND to_regclass('app.work_order_repair_attachments') IS NOT NULL
 AND to_regclass('app.work_order_repair_safety_items') IS NOT NULL
 AND to_regclass('app.work_order_repair_safety_assessments') IS NOT NULL
 AND to_regclass('app.work_order_repair_submissions') IS NOT NULL
 AND to_regclass('app.work_order_repair_safety_items') IS NOT NULL
 AND to_regclass('app.work_order_repair_safety_assessments') IS NOT NULL
 AND EXISTS(SELECT 1 FROM information_schema.columns
   WHERE table_schema='app' AND table_name='work_order_repair_attachments'
     AND column_name='evidence_type')
 AND (SELECT count(*) FROM app.work_order_repair_rounds)=0
 AND (SELECT count(*) FROM app.work_order_repair_records)=0
 AND (SELECT count(*) FROM app.work_order_repair_attachments)=0
 AND (SELECT count(*) FROM app.work_order_repair_safety_assessments)=0
 AND (SELECT count(*) FROM app.work_order_repair_safety_items WHERE active)=4
 AND (SELECT count(*) FROM app.work_order_repair_submissions)=0
 AND EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='TECHNICIAN_REPAIR_EXECUTE')
 AND EXISTS(SELECT 1 FROM app.role_permissions
   WHERE role_code='TECHNICIAN' AND permission_code='TECHNICIAN_REPAIR_EXECUTE')
 AND has_column_privilege('app_runtime','app.work_order_repair_rounds','work_order_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_rounds','status','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_repair_rounds','status','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_rounds','DELETE')
 AND has_column_privilege('app_runtime','app.work_order_repair_records','content','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_records','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_records','DELETE')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','storage_key','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','UPDATE')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','status','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_attachments','DELETE')
 AND has_table_privilege('app_runtime','app.work_order_repair_safety_items','SELECT')
 AND has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','SELECT')
 AND has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','checks','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','assessment_status','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','DELETE')
 AND has_column_privilege('app_runtime','app.work_order_repair_submissions','diagnosis','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_submissions','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_submissions','DELETE')
 AND has_column_privilege('app_runtime','app.work_orders','status','UPDATE')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_orders'::regclass AND tgname='work_order_update_guard');
SQL

echo 'D4 V12-to-V14 populated upgrade passed: users, facilities, reports, work orders, dispatch, notifications and qualification snapshots remain unchanged; repair rounds, timeline, safety checklist, purpose-bound evidence and least-privilege grants verified.'
