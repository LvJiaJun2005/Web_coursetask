#!/usr/bin/env bash
# Verify a populated V7 database upgrades to V8 without rewriting reports or catalog history.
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

[[ "$(query -c "SELECT to_regclass('app.fault_report_attachments') IS NOT NULL")" == "f" ]]

# Commit a populated V7 report before applying V8.
query <<'SQL'
DO $$
DECLARE
 actor BIGINT;
 region BIGINT;
 category BIGINT;
 version_id BIGINT;
 report_id BIGINT;
BEGIN
 SELECT id INTO STRICT actor FROM app.users WHERE username='upgrade-root';
 SELECT id INTO STRICT region FROM app.regions WHERE region_code='UPGRADE_REGION';
 INSERT INTO app.fault_categories(code,level) VALUES('V8_UPGRADE_GLOBAL_ROOT',1)
 RETURNING id INTO category;
 INSERT INTO app.fault_category_versions(category_id,version,name,status,reason,actor_id)
 VALUES(category,1,'V8 upgrade global root','ACTIVE','V7 to V8 populated upgrade fixture',actor)
 RETURNING id INTO version_id;
 INSERT INTO app.fault_reports(reporter_user_id,observed_at,original_region_id,facility_category_id,
   original_global_category_version_id,location_text,description)
 VALUES(actor,CURRENT_TIMESTAMP,region,
   (SELECT id FROM app.facility_categories WHERE code='LIGHTING' LIMIT 1),
   version_id,'V8 upgrade fixture location','V7 populated report preserved by V8')
 RETURNING id INTO report_id;
 INSERT INTO app.fault_report_state(report_id,status)
 VALUES(report_id,'PENDING_FACILITY_VERIFICATION');
END $$;
SQL

snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.regions r"
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_history h"
  query -c "SELECT md5(string_agg(row_to_json(b)::text,'|' ORDER BY id)) FROM app.facility_import_batches b"
  query -c "SELECT md5(string_agg(row_to_json(c)::text,'|' ORDER BY id)) FROM app.fault_categories c"
  query -c "SELECT md5(string_agg(row_to_json(v)::text,'|' ORDER BY id)) FROM app.fault_category_versions v"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.fault_reports r"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY report_id)) FROM app.fault_report_state s"
}
[[ "$(query -c 'SELECT count(*) FROM app.fault_reports') " == "1 " ]]
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=8
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.fault_report_attachments') IS NOT NULL
 AND (SELECT count(*) FROM app.fault_report_attachments)=0
 AND has_table_privilege('app_runtime','app.fault_report_attachments','SELECT')
 AND NOT has_table_privilege('app_runtime','app.fault_report_attachments','INSERT')
 AND has_column_privilege('app_runtime','app.fault_report_attachments','report_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.fault_report_attachments','status','INSERT')
 AND NOT has_table_privilege('app_runtime','app.fault_report_attachments','DELETE')
 AND NOT has_column_privilege('app_runtime','app.fault_report_attachments','original_file_name','UPDATE')
 AND has_column_privilege('app_runtime','app.fault_report_attachments','status','UPDATE')
 AND (SELECT count(*) FROM app.fault_reports)=1;
SQL

# Exercise the append-only metadata guard and one-way publication state using the runtime role.
query <<'SQL'
BEGIN;
DO $$
DECLARE actor BIGINT; report_id BIGINT; attachment_id BIGINT;
BEGIN
 SELECT id INTO STRICT actor FROM app.users WHERE username='upgrade-root';
 SELECT id INTO STRICT report_id FROM app.fault_reports WHERE description='V7 populated report preserved by V8';
 INSERT INTO app.fault_report_attachments(report_id,uploader_user_id,storage_key,original_file_name,
   media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 VALUES(report_id,actor,gen_random_uuid(),'upgrade-evidence.png','image/png',64,repeat('a',64),1,1,
   'v8-upgrade-attach-01',repeat('b',64))
 RETURNING id INTO attachment_id;
 UPDATE app.fault_report_attachments SET status='AVAILABLE' WHERE id=attachment_id;
 BEGIN
   UPDATE app.fault_report_attachments SET original_file_name='rewritten.png' WHERE id=attachment_id;
   RAISE EXCEPTION 'Attachment metadata rewrite was accepted';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='Attachment metadata rewrite was accepted' THEN RAISE; END IF;
 END;
END $$;
ROLLBACK;
SQL

echo 'D2-4 V7-to-V8 populated upgrade passed: users, grants, regions, facilities, import history, taxonomy and existing report snapshots preserved; private attachment table and append-only runtime privileges verified.'
D1_SECURITY_CI=1 bash scripts/tests/d3-v9-upgrade.sh
