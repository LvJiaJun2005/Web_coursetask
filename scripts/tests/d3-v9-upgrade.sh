#!/usr/bin/env bash
# Verify a populated V8 database upgrades to V9 without rewriting reports or attachment history.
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

[[ "$(query -c "SELECT to_regclass('app.fault_report_attachments') IS NOT NULL")" == "t" ]]
[[ "$(query -c "SELECT to_regclass('app.work_orders') IS NOT NULL")" == "f" ]]

snapshot() {
  query -c "SELECT md5(string_agg(row_to_json(u)::text,'|' ORDER BY id)) FROM app.users u"
  query -c "SELECT md5(string_agg(row_to_json(g)::text,'|' ORDER BY id)) FROM app.region_grants g"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.regions r"
  query -c "SELECT md5(string_agg(row_to_json(f)::text,'|' ORDER BY id)) FROM app.facilities f"
  query -c "SELECT md5(string_agg(row_to_json(h)::text,'|' ORDER BY id)) FROM app.facility_history h"
  query -c "SELECT md5(string_agg(row_to_json(b)::text,'|' ORDER BY id)) FROM app.facility_import_batches b"
  query -c "SELECT md5(string_agg(row_to_json(c)::text,'|' ORDER BY id)) FROM app.fault_categories c"
  query -c "SELECT md5(string_agg(row_to_json(v)::text,'|' ORDER BY id)) FROM app.fault_category_versions v"
  query -c "SELECT md5(string_agg(row_to_json(v)::text,'|' ORDER BY id)) FROM app.region_fault_category_versions v"
  query -c "SELECT md5(string_agg(row_to_json(r)::text,'|' ORDER BY id)) FROM app.fault_reports r"
  query -c "SELECT md5(string_agg(row_to_json(s)::text,'|' ORDER BY report_id)) FROM app.fault_report_state s"
  query -c "SELECT md5(string_agg(row_to_json(a)::text,'|' ORDER BY id)) FROM app.fault_report_attachments a"
}
before="$(snapshot)"
mvn -B -pl backend flyway:migrate -Dflyway.target=9
[[ "$(snapshot)" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT to_regclass('app.work_orders') IS NOT NULL
 AND to_regclass('app.work_order_report_links') IS NOT NULL
 AND to_regclass('app.work_order_link_corrections') IS NOT NULL
 AND to_regclass('app.work_order_priority_changes') IS NOT NULL
 AND to_regclass('app.work_order_events') IS NOT NULL
 AND (SELECT count(*) FROM app.work_orders)=0
 AND (SELECT count(*) FROM app.work_order_report_links)=0
 AND (SELECT count(*) FROM app.work_order_link_corrections)=0
 AND (SELECT count(*) FROM app.work_order_priority_changes)=0
 AND (SELECT count(*) FROM app.work_order_events)=0
 AND has_table_privilege('app_runtime','app.work_orders','SELECT')
 AND NOT has_table_privilege('app_runtime','app.work_orders','INSERT')
 AND has_column_privilege('app_runtime','app.work_orders','work_order_no','INSERT')
 AND has_column_privilege('app_runtime','app.work_orders','facility_no_snapshot','INSERT')
 AND has_column_privilege('app_runtime','app.work_orders','facility_name_snapshot','INSERT')
 AND has_column_privilege('app_runtime','app.work_orders','region_name_snapshot','INSERT')
 AND has_column_privilege('app_runtime','app.work_orders','facility_category_name_snapshot','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_orders','status','INSERT')
 AND has_column_privilege('app_runtime','app.work_orders','priority','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_orders','status','UPDATE')
 AND has_table_privilege('app_runtime','app.work_order_report_links','SELECT')
 AND NOT has_table_privilege('app_runtime','app.work_order_report_links','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_report_links','work_order_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_report_links','status','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_report_links','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_order_report_links','link_reason','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_report_links','DELETE')
 AND has_table_privilege('app_runtime','app.work_order_link_corrections','SELECT')
 AND has_column_privilege('app_runtime','app.work_order_link_corrections','report_id','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_link_corrections','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_link_corrections','DELETE')
 AND has_column_privilege('app_runtime','app.work_order_priority_changes','work_order_id','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_priority_changes','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_priority_changes','DELETE')
 AND has_column_privilege('app_runtime','app.work_order_events','work_order_id','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_events','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_events','DELETE')
 AND has_sequence_privilege('app_runtime','app.work_order_number_seq','USAGE');
SQL

query <<'SQL' | grep -qx t
SELECT EXISTS(
  SELECT 1 FROM pg_constraint
  WHERE conrelid='app.fault_report_state'::regclass AND contype='c'
    AND pg_get_constraintdef(oid) LIKE '%LINKED_TO_WORK_ORDER%'
) AND EXISTS(
  SELECT 1 FROM pg_constraint
  WHERE conrelid='app.fault_report_reviews'::regclass AND contype='c'
    AND pg_get_constraintdef(oid) LIKE '%CREATE_WORK_ORDER%'
) AND EXISTS(
  SELECT 1 FROM pg_indexes
  WHERE schemaname='app' AND indexname='uq_work_order_report_active'
) AND EXISTS(
  SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_orders'::regclass AND tgname='work_order_requires_initial_report'
) AND EXISTS(
  SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_report_links'::regclass AND tgname='work_order_link_requires_correction'
) AND EXISTS(
  SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_report_links'::regclass AND tgname='work_order_link_requires_report_state'
);
SQL

# A report cannot be marked linked without an active association, even by direct runtime SQL.
query <<'SQL'
DO $$
DECLARE v_report_id BIGINT;
BEGIN
 SELECT id INTO STRICT v_report_id FROM app.fault_reports
 WHERE description='V7 populated report preserved by V8';
 BEGIN
   UPDATE app.fault_report_state SET status='LINKED_TO_WORK_ORDER',row_version=row_version+1
   WHERE report_id=v_report_id;
   RAISE EXCEPTION 'A report without an active work-order link was marked linked';
 EXCEPTION WHEN OTHERS THEN
   IF SQLERRM='A report without an active work-order link was marked linked' THEN RAISE; END IF;
 END;
END $$;
SQL

echo 'D3 V8-to-V9 populated upgrade passed: report and attachment history unchanged; work-order tables, link constraints, priority audit and column-level runtime privileges verified.'
D1_SECURITY_CI=1 bash scripts/tests/d4-v10-upgrade.sh
