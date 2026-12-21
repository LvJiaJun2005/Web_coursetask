#!/usr/bin/env bash
# Verify a populated V6 database upgrades to V7 without rewriting D1/D2 history.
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

# Add a real committed V6 import batch, including staged input, validation
# snapshot and result link, before applying V7.
query <<'SQL'
DO $$
DECLARE
 actor BIGINT;
 facility BIGINT;
 region BIGINT;
 batch BIGINT;
BEGIN
 SELECT id INTO STRICT actor FROM app.users WHERE username='upgrade-root';
 SELECT id,region_id INTO STRICT facility,region FROM app.facilities WHERE name='V5 isolated facility';
 INSERT INTO app.facility_import_batches(actor_id,file_digest,row_count,status,validation_revision,
   error_count,warning_count,success_count,committed_at,commit_reason)
 VALUES(actor,repeat('a',64),1,'COMMITTED',1,0,0,1,CURRENT_TIMESTAMP,'V6 to V7 upgrade fixture')
 RETURNING id INTO batch;
 INSERT INTO app.facility_import_rows(batch_id,row_number,supplied)
 VALUES(batch,2,'{"name":"V5 isolated facility","source":"upgrade-fixture"}'::jsonb);
 INSERT INTO app.facility_import_validations(batch_id,revision,validation_digest,report,scope_ids,
   error_count,warning_count,actor_id)
 VALUES(batch,1,repeat('b',64),'{"valid":true,"rows":1}'::jsonb,jsonb_build_array(region),0,0,actor);
 INSERT INTO app.facility_import_results(batch_id,row_number,facility_id,region_id)
 VALUES(batch,2,facility,region);
END $$;
SQL

snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.regions r"
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_history h"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_region_history h"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_location_history h"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.region_catalog_history h"
  query -c "SELECT md5(string_agg(row_to_json(b)::text,'|' ORDER BY id)) FROM app.facility_import_batches b"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY batch_id,row_number)) FROM app.facility_import_rows r"
  query -c "SELECT md5(string_agg(row_to_json(v)::text,'|' ORDER BY batch_id,revision)) FROM app.facility_import_validations v"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY batch_id,row_number)) FROM app.facility_import_results r"
}
[[ "$(query -c 'SELECT count(*) FROM app.facility_import_batches') " == "1 " ]]
[[ "$(query -c 'SELECT count(*) FROM app.facility_import_results') " == "1 " ]]
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=7
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.fault_categories') IS NOT NULL
 AND to_regclass('app.region_fault_category_versions') IS NOT NULL
 AND to_regclass('app.fault_reports') IS NOT NULL
 AND to_regclass('app.fault_report_idempotency') IS NOT NULL
 AND (SELECT count(*) FROM app.fault_report_idempotency)=0
 AND (SELECT count(*) FROM app.facility_import_batches)=1
 AND (SELECT count(*) FROM app.facility_import_rows)=1
 AND (SELECT count(*) FROM app.facility_import_validations)=1
 AND (SELECT count(*) FROM app.facility_import_results)=1
 AND NOT has_table_privilege('app_runtime','app.fault_reports','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.fault_reports','DELETE')
 AND NOT has_table_privilege('app_runtime','app.fault_report_idempotency','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.fault_report_idempotency','DELETE');
SQL

# Prove V7 can store a report snapshot on the upgraded, populated V6 database.
query <<'SQL'
BEGIN;
DO $$
DECLARE
 actor BIGINT;
 region BIGINT;
 global_root BIGINT;
 global_child BIGINT;
 global_root_version BIGINT;
 global_child_version BIGINT;
 regional_root BIGINT;
 regional_child BIGINT;
 regional_leaf BIGINT;
 regional_root_version BIGINT;
 regional_child_version BIGINT;
 regional_leaf_version BIGINT;
 report BIGINT;
BEGIN
 SELECT id INTO STRICT actor FROM app.users WHERE username='upgrade-root';
 SELECT id INTO STRICT region FROM app.regions WHERE region_code='UPGRADE_REGION';
 INSERT INTO app.fault_categories(code,level) VALUES('V7_UPGRADE_ROOT',1) RETURNING id INTO global_root;
 INSERT INTO app.fault_category_versions(category_id,version,name,status,reason,actor_id)
 VALUES(global_root,1,'V7 root','ACTIVE','V6 to V7 upgrade test',actor) RETURNING id INTO global_root_version;
 INSERT INTO app.fault_categories(code,level,parent_id) VALUES('V7_UPGRADE_CHILD',2,global_root) RETURNING id INTO global_child;
 INSERT INTO app.fault_category_versions(category_id,version,parent_category_version_id,name,status,reason,actor_id)
 VALUES(global_child,1,global_root_version,'V7 child','ACTIVE','V6 to V7 upgrade test',actor) RETURNING id INTO global_child_version;
 INSERT INTO app.region_fault_categories(region_id,code,level) VALUES(region,'V7_REGION_ROOT',1) RETURNING id INTO regional_root;
 INSERT INTO app.region_fault_category_versions(category_id,region_id,version,global_category_version_id,name,status,reason,actor_id)
 VALUES(regional_root,region,1,global_root_version,'V7 region root','ACTIVE','V6 to V7 upgrade test',actor) RETURNING id INTO regional_root_version;
 INSERT INTO app.region_fault_categories(region_id,code,level,parent_id) VALUES(region,'V7_REGION_CHILD',2,regional_root) RETURNING id INTO regional_child;
 INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,global_category_version_id,name,status,reason,actor_id)
 VALUES(regional_child,region,1,regional_root_version,global_child_version,'V7 region child','ACTIVE','V6 to V7 upgrade test',actor) RETURNING id INTO regional_child_version;
 INSERT INTO app.region_fault_categories(region_id,code,level,parent_id) VALUES(region,'V7_REGION_LEAF',3,regional_child) RETURNING id INTO regional_leaf;
 INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,global_category_version_id,name,status,reason,actor_id)
 VALUES(regional_leaf,region,1,regional_child_version,global_root_version,'V7 region leaf','ACTIVE','V6 to V7 upgrade test',actor) RETURNING id INTO regional_leaf_version;
 INSERT INTO app.fault_reports(reporter_user_id,observed_at,original_region_id,facility_category_id,
   original_global_category_version_id,original_region_category_version_id,location_text,description)
 VALUES(actor,CURRENT_TIMESTAMP,region,(SELECT id FROM app.facility_categories WHERE code='LIGHTING' LIMIT 1),
   global_root_version,regional_leaf_version,'Upgrade test location','V6 to V7 report fixture')
 RETURNING id INTO report;
 INSERT INTO app.fault_report_state(report_id,status) VALUES(report,'PENDING_FACILITY_VERIFICATION');
 INSERT INTO app.fault_report_idempotency(actor_id,idempotency_key,request_digest,report_id)
 VALUES(actor,'v7-upgrade-key-001',repeat('c',64),report);
 IF (SELECT count(*) FROM app.fault_reports WHERE id=report)<>1 THEN
   RAISE EXCEPTION 'V7 report snapshot did not persist';
 END IF;
END $$;
ROLLBACK;
SQL

echo 'D2-3 V6-to-V7 populated upgrade passed: existing users, grants, regions, facilities, facility history, committed import batch, rows, validation and results preserved; V7 taxonomy/report schema is usable and append-only.'
