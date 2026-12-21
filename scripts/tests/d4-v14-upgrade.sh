#!/usr/bin/env bash
# Verify a populated V13 database upgrades to V14 without rewriting existing repair or business history.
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

[[ "$(query -c "SELECT to_regclass('app.work_order_repair_rounds') IS NOT NULL")" == "t" ]]
[[ "$(query -c "SELECT to_regclass('app.work_order_repair_safety_items') IS NOT NULL")" == "f" ]]
[[ "$(query -c "SELECT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='app' AND table_name='work_order_repair_attachments' AND column_name='evidence_type')")" == "f" ]]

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
  query -c "SELECT md5(string_agg((to_jsonb(a)-'evidence_type')::text,'|' ORDER BY id)) FROM app.work_order_repair_attachments a"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.work_order_repair_rounds r"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.work_order_repair_records r"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY id)) FROM app.work_order_repair_submissions s"
  query -c "SELECT md5(string_agg(row_to_json(e)::text,'|' ORDER BY id)) FROM app.work_order_events e"
}
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=14
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.work_order_repair_safety_items') IS NOT NULL
 AND to_regclass('app.work_order_repair_safety_assessments') IS NOT NULL
 AND EXISTS(SELECT 1 FROM information_schema.columns
   WHERE table_schema='app' AND table_name='work_order_repair_attachments' AND column_name='evidence_type')
 AND (SELECT count(*) FROM app.work_order_repair_safety_items WHERE active)=4
 AND (SELECT count(*) FROM app.work_order_repair_safety_assessments)=0
 AND (SELECT count(*) FROM app.work_order_repair_attachments WHERE evidence_type='REPAIR_RESULT')=1
 AND EXISTS(SELECT 1 FROM app.work_order_repair_attachments
   WHERE original_file_name='legacy-v13.png' AND status='AVAILABLE' AND evidence_type='REPAIR_RESULT')
 AND NOT EXISTS(SELECT 1 FROM app.work_order_repair_attachments WHERE evidence_type IS DISTINCT FROM 'REPAIR_RESULT')
 AND EXISTS(SELECT 1 FROM pg_constraint
   WHERE conrelid='app.work_order_repair_attachments'::regclass
     AND conname='ck_work_order_repair_attachment_evidence_type')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_attachments'::regclass
     AND tgname='work_order_repair_attachment_update_guard' AND tgenabled='O')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_safety_assessments'::regclass
     AND tgname='work_order_repair_safety_assessment_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_safety_assessments'::regclass
     AND tgname='work_order_repair_safety_assessment_update_guard')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','UPDATE')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','status','INSERT')
 AND has_table_privilege('app_runtime','app.work_order_repair_safety_items','SELECT')
 AND has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','SELECT')
 AND has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','checks','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','assessment_status','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','DELETE');
SQL

echo 'D4 V13-to-V14 populated upgrade passed: prior business and repair history is unchanged; arrival/result evidence classification, safety checklist, immutable assessment triggers and least-privilege grants verified.'
D1_SECURITY_CI=1 bash scripts/tests/d4-v15-upgrade.sh
