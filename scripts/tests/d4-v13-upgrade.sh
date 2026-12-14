#!/usr/bin/env bash
# Verify a populated V12 database upgrades to V13 without rewriting business or qualification history.
set -Eeuo pipefail
shopt -s inherit_errexit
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
  query -c "SELECT md5(string_agg(row_to_json(q)::text,'|' ORDER BY set_id,qualification_id)) FROM app.fault_category_qualification_requirements q"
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

# Seed a complete, FK-valid legacy V13 work-order/dispatch/repair chain before V14.
# Business triggers are bypassed only by the migration owner because this is historical migration data,
# not a runtime workflow test. CHECK and FOREIGN KEY constraints remain active.
migrator_query <<'SQL'
BEGIN;
ALTER TABLE app.work_orders DISABLE TRIGGER USER;
ALTER TABLE app.work_order_assignments DISABLE TRIGGER USER;
ALTER TABLE app.work_order_repair_rounds DISABLE TRIGGER USER;
ALTER TABLE app.work_order_repair_attachments DISABLE TRIGGER USER;
DO $d4_v14_backfill$
DECLARE
  admin_id BIGINT;
  technician_id BIGINT;
  facility_id BIGINT;
  facility_no VARCHAR(40);
  facility_name VARCHAR(120);
  region_id BIGINT;
  region_name VARCHAR(120);
  facility_category_id BIGINT;
  facility_category_name VARCHAR(120);
  fault_category_id BIGINT;
  global_version_id BIGINT;
  work_order_id BIGINT;
  assignment_id BIGINT;
  round_id BIGINT;
BEGIN
  SELECT id INTO STRICT admin_id FROM app.users WHERE username='upgrade-root';
  INSERT INTO app.users(username,display_name,password_hash,role_code,status)
  VALUES('upgrade-technician-v14','Upgrade Technician V14','migration-fixture-not-for-login','TECHNICIAN','ACTIVE')
  ON CONFLICT DO NOTHING;
  SELECT id INTO STRICT technician_id FROM app.users WHERE username='upgrade-technician-v14';

  SELECT f.id,f.facility_no,f.name,f.region_id,r.region_name,f.category_id,fc.name
  INTO STRICT facility_id,facility_no,facility_name,region_id,region_name,facility_category_id,facility_category_name
  FROM app.facilities f
  JOIN app.regions r ON r.id=f.region_id
  JOIN app.facility_categories fc ON fc.id=f.category_id
  WHERE f.name='V5 isolated facility'
  ORDER BY f.id LIMIT 1;

  SELECT c.id,v.id INTO STRICT fault_category_id,global_version_id
  FROM app.fault_categories c
  JOIN app.fault_category_versions v ON v.category_id=c.id
  WHERE c.code='V8_UPGRADE_GLOBAL_ROOT' AND v.version=1;

  INSERT INTO app.work_orders(
    work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,
    region_id_snapshot,region_name_snapshot,facility_category_id,facility_category_name_snapshot,
    fault_category_id,global_category_version_id,region_category_version_id,event_description,
    priority,status,created_by,current_technician_user_id,current_acceptance_user_id
  ) VALUES(
    'WO-20260101-00000001',facility_id,facility_no,facility_name,
    region_id,region_name,facility_category_id,facility_category_name,
    fault_category_id,global_version_id,NULL,'V14 legacy repair evidence backfill fixture',
    'NORMAL','IN_PROGRESS',admin_id,technician_id,admin_id
  ) RETURNING id INTO work_order_id;

  INSERT INTO app.work_order_assignments(
    work_order_id,assignment_no,assignment_mode,assigned_by,assigned_to,assigned_at,response_deadline,
    status,note,responded_by,responded_at,response_reason,response_idempotency_key,response_digest,
    resolved_by,resolved_at,resolution_reason,idempotency_key,request_digest
  ) VALUES(
    work_order_id,1,'NORMAL',admin_id,technician_id,clock_timestamp()-interval '1 minute',NULL,
    'ACCEPTED','V14 legacy repair backfill accepted assignment',technician_id,clock_timestamp(),NULL,
    'v14-backfill-response-001',repeat('e',64),NULL,NULL,NULL,
    'v14-backfill-assignment-001',repeat('d',64)
  ) RETURNING id INTO assignment_id;

  INSERT INTO app.work_order_repair_rounds(
    work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest
  ) VALUES(
    work_order_id,1,assignment_id,technician_id,'v14-backfill-round-001',repeat('a',64)
  ) RETURNING id INTO round_id;

  INSERT INTO app.work_order_repair_attachments(
    work_order_id,repair_round_id,uploader_user_id,storage_key,original_file_name,
    media_type,byte_size,sha256,width,height,status,idempotency_key,request_digest
  ) VALUES(
    work_order_id,round_id,technician_id,gen_random_uuid(),'legacy-v13.png',
    'image/png',64,repeat('b',64),1,1,'AVAILABLE',
    'v14-backfill-attachment-001',repeat('c',64)
  );
END $d4_v14_backfill$;
ALTER TABLE app.work_order_repair_attachments ENABLE TRIGGER USER;
ALTER TABLE app.work_order_repair_rounds ENABLE TRIGGER USER;
ALTER TABLE app.work_order_assignments ENABLE TRIGGER USER;
ALTER TABLE app.work_orders ENABLE TRIGGER USER;
COMMIT;
SQL
[[ "$(query -c "SELECT count(*) FROM app.work_orders WHERE work_order_no='WO-20260101-00000001'")" == "1" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_order_assignments WHERE idempotency_key='v14-backfill-assignment-001' AND status='ACCEPTED'")" == "1" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_order_repair_rounds WHERE idempotency_key='v14-backfill-round-001' AND status='IN_PROGRESS'")" == "1" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_order_repair_attachments WHERE original_file_name='legacy-v13.png' AND status='AVAILABLE'")" == "1" ]]
D1_SECURITY_CI=1 bash scripts/tests/d4-v14-upgrade.sh
