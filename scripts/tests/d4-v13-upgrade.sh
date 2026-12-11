#!/usr/bin/env bash
# Verify a populated V12 database upgrades to V13 without rewriting business or qualification history.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D1_SECURITY_CI:-}" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
: "${MIGRATOR_USERNAME:?}" "${MIGRATOR_PASSWORD:?}"
db=d15_upgrade_ci
export PGPASSWORD="$DB_PASSWORD"
export MIGRATION_DB_URL="jdbc:postgresql://localhost:$DB_PORT/$db?currentSchema=app"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" "$@"; }
migrator_query() {
  PGPASSWORD="$MIGRATOR_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U "$MIGRATOR_USERNAME" -d "$db" "$@"
}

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
 AND to_regclass('app.work_order_repair_submissions') IS NOT NULL
 AND (SELECT count(*) FROM app.work_order_repair_rounds)=0
 AND (SELECT count(*) FROM app.work_order_repair_records)=0
 AND (SELECT count(*) FROM app.work_order_repair_attachments)=0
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
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','storage_key','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','status','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_attachments','DELETE')
 AND has_column_privilege('app_runtime','app.work_order_repair_submissions','diagnosis','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_submissions','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_submissions','DELETE');
SQL

echo 'D4 V12-to-V13 populated upgrade passed: existing users, reports, work orders, dispatch, notifications and qualification snapshots remain unchanged; repair-round schema and least-privilege grants verified.'

# Seed one valid-FK legacy V13 attachment with triggers bypassed by the migration owner.
# This models a repair image already stored before V14 introduced evidence_type.
migrator_query <<'SQL'
BEGIN;
ALTER TABLE app.work_order_repair_rounds DISABLE TRIGGER USER;
ALTER TABLE app.work_order_repair_attachments DISABLE TRIGGER USER;
WITH chosen AS (
  SELECT a.work_order_id,a.id AS assignment_id,a.assigned_to AS technician_user_id
  FROM app.work_order_assignments a
  WHERE a.assigned_to IS NOT NULL
  ORDER BY a.id DESC
  LIMIT 1
), new_round AS (
  INSERT INTO app.work_order_repair_rounds(
    work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest
  )
  SELECT work_order_id,1,assignment_id,technician_user_id,
    'v14-backfill-round-001',repeat('a',64)
  FROM chosen
  RETURNING id,work_order_id,technician_user_id
)
INSERT INTO app.work_order_repair_attachments(
  work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
  media_type,byte_size,sha256,width,height,status,idempotency_key,request_digest
)
SELECT work_order_id,id,technician_user_id,gen_random_uuid(),'legacy-v13.png',
  'image/png',64,repeat('b',64),1,1,'AVAILABLE',
  'v14-backfill-attachment-001',repeat('c',64)
FROM new_round;
ALTER TABLE app.work_order_repair_attachments ENABLE TRIGGER USER;
ALTER TABLE app.work_order_repair_rounds ENABLE TRIGGER USER;
COMMIT;
SQL
[[ "$(query -c "SELECT count(*) FROM app.work_order_repair_attachments")" == "1" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_order_repair_attachments WHERE original_file_name='legacy-v13.png' AND status='AVAILABLE'")" == "1" ]]
D1_SECURITY_CI=1 bash scripts/tests/d4-v14-upgrade.sh
