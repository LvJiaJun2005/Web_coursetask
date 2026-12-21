#!/usr/bin/env bash
# D4-2 technician qualification schema, immutable snapshots and least-privilege checks.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D4_QUALIFICATIONS_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${DB_PASSWORD:?}"
export PGPASSWORD="$DB_PASSWORD"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" "$@"; }

query <<'SQL' | grep -qx t
SELECT to_regclass('app.technician_qualifications') IS NOT NULL
 AND to_regclass('app.technician_qualification_records') IS NOT NULL
 AND to_regclass('app.technician_qualification_reviews') IS NOT NULL
 AND to_regclass('app.fault_category_qualification_sets') IS NOT NULL
 AND to_regclass('app.fault_category_qualification_requirements') IS NOT NULL
 AND EXISTS(SELECT 1 FROM information_schema.columns
   WHERE table_schema='app' AND table_name='work_orders'
     AND column_name='qualification_requirement_set_id')
 AND EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='TECHNICIAN_QUALIFICATION_SUBMIT')
 AND EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='TECHNICIAN_QUALIFICATION_REVIEW')
 AND EXISTS(SELECT 1 FROM app.role_permissions
   WHERE role_code='TECHNICIAN' AND permission_code='TECHNICIAN_QUALIFICATION_SUBMIT')
 AND EXISTS(SELECT 1 FROM app.role_permissions
   WHERE role_code='BUSINESS_ADMIN' AND permission_code='TECHNICIAN_QUALIFICATION_REVIEW')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_technician_qualification_active')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_fault_category_qualification_set_current')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.technician_qualification_records'::regclass
     AND tgname='technician_qualification_record_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.technician_qualification_records'::regclass
     AND tgname='technician_qualification_record_update_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.technician_qualification_reviews'::regclass
     AND tgname='technician_qualification_review_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.fault_category_qualification_requirements'::regclass
     AND tgname='fault_category_qualification_requirement_append_only')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_orders'::regclass
     AND tgname='work_order_qualification_snapshot_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_assignments'::regclass
     AND tgname='work_order_assignment_qualification_guard');
SQL

query <<'SQL' | grep -qx t
SELECT has_table_privilege('app_runtime','app.technician_qualifications','SELECT')
 AND has_table_privilege('app_runtime','app.fault_category_versions','SELECT')
 AND has_table_privilege('app_runtime','app.region_fault_category_versions','SELECT')
 AND NOT has_table_privilege('app_runtime','app.fault_category_versions','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.fault_category_versions','DELETE')
 AND NOT has_table_privilege('app_runtime','app.region_fault_category_versions','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.region_fault_category_versions','DELETE')
 AND NOT has_table_privilege('app_runtime','app.technician_qualifications','INSERT')
 AND NOT has_table_privilege('app_runtime','app.technician_qualifications','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.technician_qualifications','DELETE')
 AND has_column_privilege('app_runtime','app.technician_qualifications','qualification_code','INSERT')
 AND NOT has_column_privilege('app_runtime','app.technician_qualifications','status','INSERT')
 AND has_column_privilege('app_runtime','app.technician_qualifications','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.technician_qualifications','qualification_code','UPDATE')
 AND has_table_privilege('app_runtime','app.technician_qualification_records','SELECT')
 AND NOT has_table_privilege('app_runtime','app.technician_qualification_records','INSERT')
 AND NOT has_table_privilege('app_runtime','app.technician_qualification_records','DELETE')
 AND has_column_privilege('app_runtime','app.technician_qualification_records','evidence_description','INSERT')
 AND NOT has_column_privilege('app_runtime','app.technician_qualification_records','status','INSERT')
 AND has_column_privilege('app_runtime','app.technician_qualification_records','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.technician_qualification_records','technician_user_id','UPDATE')
 AND has_table_privilege('app_runtime','app.technician_qualification_reviews','SELECT')
 AND NOT has_table_privilege('app_runtime','app.technician_qualification_reviews','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.technician_qualification_reviews','DELETE')
 AND has_table_privilege('app_runtime','app.fault_category_qualification_sets','SELECT')
 AND NOT has_table_privilege('app_runtime','app.fault_category_qualification_sets','INSERT')
 AND has_column_privilege('app_runtime','app.fault_category_qualification_sets','global_category_version_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.fault_category_qualification_sets','status','INSERT')
 AND has_column_privilege('app_runtime','app.fault_category_qualification_sets','status','UPDATE')
 AND has_table_privilege('app_runtime','app.fault_category_qualification_requirements','SELECT')
 AND NOT has_table_privilege('app_runtime','app.fault_category_qualification_requirements','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.fault_category_qualification_requirements','DELETE')
 AND has_column_privilege('app_runtime','app.fault_category_qualification_requirements','set_id','INSERT')
 AND has_column_privilege('app_runtime','app.work_orders','qualification_requirement_set_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_orders','qualification_requirement_set_id','UPDATE');
SQL

echo 'D4-2 qualification schema passed: verified evidence, regional review authority, immutable requirement versions, work-order snapshots and column-level runtime privileges verified.'
