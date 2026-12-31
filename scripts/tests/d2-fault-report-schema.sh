#!/usr/bin/env bash
# D2-3 schema invariants; only execute against the disposable CI database.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D2_FAULT_REPORT_CI:-}" == 1 ]]
[[ "${DB_HOST:-localhost}" == localhost && "$DB_NAME" == campus_ops_db ]]
export PGPASSWORD="$DB_PASSWORD"
psql -X -q -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" <<'SQL'
BEGIN;
DO $$
DECLARE
 actor BIGINT;
 campus BIGINT;
 report_region BIGINT;
 global_root BIGINT;
 global_child BIGINT;
 global_root_version BIGINT;
 global_child_version BIGINT;
 disabled_global_version BIGINT;
 regional_root BIGINT;
 regional_child BIGINT;
 regional_leaf BIGINT;
 regional_root_version BIGINT;
 regional_child_version BIGINT;
 regional_leaf_version BIGINT;
 regional_root_two BIGINT;
 regional_root_two_version BIGINT;
 report_id BIGINT;
 attachment_id BIGINT;
BEGIN
 SELECT grantee_admin_user_id INTO actor FROM app.region_grants WHERE is_bootstrap_grant AND scope_type='CAMPUS';
 IF actor IS NULL THEN
   INSERT INTO app.users(username,display_name,password_hash,role_code,status)
   VALUES('d2-fault-schema-ci','D2-3 schema test actor','not-used-for-authentication','BUSINESS_ADMIN','ACTIVE')
   RETURNING id INTO actor;
 END IF;
 SELECT id INTO campus FROM app.regions WHERE region_code='CAMPUS_ROOT';
 IF campus IS NULL THEN
   INSERT INTO app.regions(region_code,region_name,parent_id,status)
   VALUES('CAMPUS_ROOT','D2-3 schema test campus',NULL,'ACTIVE')
   RETURNING id INTO campus;
 END IF;
 INSERT INTO app.regions(region_code,region_name,parent_id,status)
 VALUES('D23_REPORT_REGION','D2-3 report test region',campus,'ACTIVE') RETURNING id INTO report_region;

 INSERT INTO app.fault_categories(code,level,parent_id) VALUES('D23_SCHEMA_ROOT',1,NULL) RETURNING id INTO global_root;
 INSERT INTO app.fault_category_versions(category_id,version,parent_category_version_id,name,status,reason,actor_id)
 VALUES(global_root,1,NULL,'D23 root','ACTIVE','D2-3 schema test',actor) RETURNING id INTO global_root_version;

 INSERT INTO app.fault_categories(code,level,parent_id) VALUES('D23_SCHEMA_CHILD',2,global_root) RETURNING id INTO global_child;
 INSERT INTO app.fault_category_versions(category_id,version,parent_category_version_id,name,status,reason,actor_id)
 VALUES(global_child,1,global_root_version,'D23 child','ACTIVE','D2-3 schema test',actor) RETURNING id INTO global_child_version;

 INSERT INTO app.fault_category_versions(category_id,version,parent_category_version_id,name,status,reason,actor_id)
 VALUES(global_root,2,NULL,'D23 disabled root','DISABLED','D2-3 schema test',actor) RETURNING id INTO disabled_global_version;

 INSERT INTO app.region_fault_categories(region_id,code,level,parent_id)
 VALUES(report_region,'D23_SCHEMA_REGION_ROOT',1,NULL) RETURNING id INTO regional_root;
 INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
   global_category_version_id,name,status,reason,actor_id)
 VALUES(regional_root,report_region,1,NULL,global_root_version,'D23 regional root','ACTIVE','D2-3 schema test',actor)
 RETURNING id INTO regional_root_version;

 INSERT INTO app.region_fault_categories(region_id,code,level,parent_id)
 VALUES(report_region,'D23_SCHEMA_REGION_CHILD',2,regional_root) RETURNING id INTO regional_child;
 INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
   global_category_version_id,name,status,reason,actor_id)
 VALUES(regional_child,report_region,1,regional_root_version,global_child_version,'D23 regional child','ACTIVE','D2-3 schema test',actor)
 RETURNING id INTO regional_child_version;

 INSERT INTO app.region_fault_categories(region_id,code,level,parent_id)
 VALUES(report_region,'D23_SCHEMA_REGION_LEAF',3,regional_child) RETURNING id INTO regional_leaf;
 INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
   global_category_version_id,name,status,reason,actor_id)
 VALUES(regional_leaf,report_region,1,regional_child_version,global_root_version,'D23 regional leaf','ACTIVE','D2-3 schema test',actor)
 RETURNING id INTO regional_leaf_version;

 -- Many regional categories may map to the same global level-1/2 version.
 INSERT INTO app.region_fault_categories(region_id,code,level,parent_id)
 VALUES(report_region,'D23_SCHEMA_REGION_ROOT_2',1,NULL) RETURNING id INTO regional_root_two;
 INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
   global_category_version_id,name,status,reason,actor_id)
 VALUES(regional_root_two,report_region,1,NULL,global_root_version,'D23 regional root 2','ACTIVE','D2-3 schema test',actor)
 RETURNING id INTO regional_root_two_version;

 INSERT INTO app.fault_reports(reporter_user_id,observed_at,original_region_id,facility_category_id,
   original_global_category_version_id,original_region_category_version_id,location_text,description)
 VALUES(actor,CURRENT_TIMESTAMP,report_region,
   (SELECT id FROM app.facility_categories WHERE code='LIGHTING' LIMIT 1),
   global_root_version,regional_leaf_version,'D23 schema fixture location','D23 schema fixture report')
 RETURNING id INTO report_id;
 INSERT INTO app.fault_report_state(report_id,status) VALUES(report_id,'PENDING_FACILITY_VERIFICATION');

 BEGIN
   UPDATE app.fault_categories SET current_version=current_version+1,row_version=row_version+1 WHERE id=global_root;
   RAISE EXCEPTION 'A category pointer advanced without a matching new version';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='A category pointer advanced without a matching new version' THEN RAISE; END IF;
 END;

 BEGIN
   UPDATE app.fault_report_state SET status='UNDER_REVIEW',row_version=row_version+1 WHERE report_id=report_id;
   RAISE EXCEPTION 'An invalid report state transition was accepted';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='An invalid report state transition was accepted' THEN RAISE; END IF;
 END;

 BEGIN
   UPDATE app.fault_report_state SET status='REJECTED',row_version=row_version+1 WHERE report_id=report_id;
   SET CONSTRAINTS ALL IMMEDIATE;
   RAISE EXCEPTION 'A state transition without review history was accepted';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='A state transition without review history was accepted' THEN RAISE; END IF;
 END;
 SET CONSTRAINTS ALL DEFERRED;

 IF has_table_privilege('app_runtime','app.fault_reports','UPDATE')
    OR has_table_privilege('app_runtime','app.fault_reports','DELETE')
    OR has_table_privilege('app_runtime','app.fault_category_versions','UPDATE')
    OR has_table_privilege('app_runtime','app.region_fault_category_versions','DELETE')
    OR has_table_privilege('app_runtime','app.fault_report_reviews','UPDATE')
    OR has_table_privilege('app_runtime','app.fault_report_idempotency','UPDATE')
    OR has_table_privilege('app_runtime','app.fault_report_idempotency','DELETE') THEN
   RAISE EXCEPTION 'D2-3 append-only runtime privileges are not enforced';
 END IF;

 IF NOT has_table_privilege('app_runtime','app.fault_report_attachments','SELECT')
    OR has_table_privilege('app_runtime','app.fault_report_attachments','INSERT')
    OR NOT has_column_privilege('app_runtime','app.fault_report_attachments','report_id','INSERT')
    OR has_column_privilege('app_runtime','app.fault_report_attachments','status','INSERT')
    OR has_table_privilege('app_runtime','app.fault_report_attachments','DELETE')
    OR has_column_privilege('app_runtime','app.fault_report_attachments','original_file_name','UPDATE')
    OR NOT has_column_privilege('app_runtime','app.fault_report_attachments','status','UPDATE') THEN
   RAISE EXCEPTION 'D2-4 attachment metadata privileges are not restricted to one-way publication';
 END IF;

   BEGIN
     INSERT INTO app.fault_report_attachments(report_id,uploader_user_id,storage_key,original_file_name,
       media_type,byte_size,sha256,width,height,status,idempotency_key,request_digest)
     VALUES(report_id,actor,gen_random_uuid(),'forged-available.png','image/png',64,repeat('f',64),1,1,
       'AVAILABLE','d24-schema-forged-01',repeat('f',64));
     RAISE EXCEPTION 'Runtime was allowed to insert an AVAILABLE attachment';
   EXCEPTION WHEN insufficient_privilege THEN
     NULL;
   END;

   INSERT INTO app.fault_report_attachments(report_id,uploader_user_id,storage_key,original_file_name,
     media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
   VALUES(report_id,actor,gen_random_uuid(),'schema-evidence.png','image/png',64,repeat('d',64),1,1,
     'd24-schema-attach-01',repeat('e',64))
   RETURNING id INTO attachment_id;
   UPDATE app.fault_report_attachments SET status='AVAILABLE' WHERE id=attachment_id;
   BEGIN
     UPDATE app.fault_report_attachments SET original_file_name='rewritten.png' WHERE id=attachment_id;
     RAISE EXCEPTION 'Attachment metadata rewrite was accepted';
   EXCEPTION WHEN OTHERS THEN
     IF SQLERRM='Attachment metadata rewrite was accepted' THEN RAISE; END IF;
   END;

 BEGIN
   INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
     global_category_version_id,name,status,reason,actor_id)
   VALUES(regional_root_two,report_region,2,NULL,disabled_global_version,'invalid mapping','ACTIVE','must fail',actor);
   RAISE EXCEPTION 'A regional root with a non-level-1/2 mapping was accepted';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='A regional root with a non-level-1/2 mapping was accepted' THEN RAISE; END IF;
 END;

 BEGIN
   INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
     global_category_version_id,name,status,reason,actor_id)
   VALUES(regional_root_two,report_region,2,regional_root_version,global_root_version,'wrong parent','ACTIVE','must fail',actor);
   RAISE EXCEPTION 'A mismatched regional parent version was accepted';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='A mismatched regional parent version was accepted' THEN RAISE; END IF;
 END;
END $$;
ROLLBACK;
SQL
echo "D2-3/D2-4 schema assertions passed: taxonomy/report invariants, private attachment metadata, one-way publication and append-only privileges."
