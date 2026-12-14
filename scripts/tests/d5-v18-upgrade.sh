#!/usr/bin/env bash
# Verify a populated V17 database upgrades through V18 and V19 without rewriting D3/D4 business history.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D1_SECURITY_CI:-}" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
db=d15_upgrade_ci
export PGPASSWORD="$DB_PASSWORD"
export MIGRATION_DB_URL="jdbc:postgresql://${MIGRATION_DB_HOST:-${DB_HOST:-localhost}}:$DB_PORT/$db?currentSchema=app"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" "$@"; }

actual_before_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
if [[ "$actual_before_version" != "17" ]]; then
  echo "Expected populated upgrade database at V17 before D5 upgrade; found V${actual_before_version:-none}." >&2
  exit 1
fi
before_orders="$(query -c "SELECT md5(COALESCE(string_agg(concat_ws('|',id,work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,region_id_snapshot,region_name_snapshot,facility_category_id,facility_category_name_snapshot,fault_category_id,global_category_version_id,COALESCE(region_category_version_id::text,''),event_description,priority,status,created_by,COALESCE(current_technician_user_id::text,''),current_acceptance_user_id,row_version,created_at::text,updated_at::text),'|' ORDER BY id),'')) FROM app.work_orders")"
before_events="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")"
before_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
before_orders_count="$(query -c "SELECT count(*) FROM app.work_orders")"

mvn -B -pl backend flyway:migrate -Dflyway.target=18

after_orders="$(query -c "SELECT md5(COALESCE(string_agg(concat_ws('|',id,work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,region_id_snapshot,region_name_snapshot,facility_category_id,facility_category_name_snapshot,fault_category_id,global_category_version_id,COALESCE(region_category_version_id::text,''),event_description,priority,status,created_by,COALESCE(current_technician_user_id::text,''),current_acceptance_user_id,row_version,created_at::text,updated_at::text),'|' ORDER BY id),'')) FROM app.work_orders")"
after_events="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")"
after_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
[[ "$after_orders" == "$before_orders" ]]
[[ "$after_events" == "$before_events" ]]
[[ "$after_notifications" == "$before_notifications" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_orders")" == "$before_orders_count" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_order_acceptance_assignments")" == "$before_orders_count" ]]

query <<'SQL' | grep -qx t
SELECT
  (SELECT count(*) FROM app.work_order_acceptance_check_items WHERE active)=4
  AND (SELECT count(*) FROM app.work_order_acceptance_current c
       JOIN app.work_order_acceptance_assignments a
         ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
       JOIN app.work_orders w ON w.id=c.work_order_id
       WHERE c.status='ACTIVE' AND w.status NOT IN ('CLOSED','CANCELLED','TERMINATED')
         AND EXISTS(SELECT 1 FROM app.users u
           WHERE u.id=a.acceptor_user_id AND u.role_code='ACCEPTOR' AND u.status='ACTIVE')
         AND EXISTS(SELECT 1 FROM app.user_region_memberships m
           JOIN app.active_region_ancestry ar ON ar.ancestor_id=m.region_id
           WHERE m.user_id=a.acceptor_user_id AND m.membership_type='SERVICE_AREA'
             AND ar.region_id=w.region_id_snapshot)
         AND NOT EXISTS(SELECT 1 FROM app.work_order_repair_rounds r
           WHERE r.work_order_id=w.id AND r.technician_user_id=a.acceptor_user_id)) =
      (SELECT count(*) FROM app.work_orders w
       WHERE w.status NOT IN ('CLOSED','CANCELLED','TERMINATED')
         AND EXISTS(SELECT 1 FROM app.users u
           WHERE u.id=w.current_acceptance_user_id AND u.role_code='ACCEPTOR' AND u.status='ACTIVE')
         AND EXISTS(SELECT 1 FROM app.user_region_memberships m
           JOIN app.active_region_ancestry ar ON ar.ancestor_id=m.region_id
           WHERE m.user_id=w.current_acceptance_user_id AND m.membership_type='SERVICE_AREA'
             AND ar.region_id=w.region_id_snapshot)
         AND NOT EXISTS(SELECT 1 FROM app.work_order_repair_rounds r
           WHERE r.work_order_id=w.id AND r.technician_user_id=w.current_acceptance_user_id))
  AND EXISTS(
    SELECT 1 FROM app.work_order_acceptance_current c
    JOIN app.work_order_acceptance_assignments a
      ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
    WHERE c.work_order_id=(SELECT id FROM app.work_orders WHERE work_order_no='WO-20260101-00000001')
      AND c.status='INACTIVE')
  AND to_regclass('app.uq_work_order_acceptance_assignment_superseded_once') IS NOT NULL
  AND to_regclass('app.uq_work_order_termination_pending') IS NOT NULL
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_orders'::regclass
    AND tgname='work_order_acceptance_assignment_bootstrap' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_acceptance_assignments'::regclass
    AND tgname='work_order_acceptance_assignment_update_guard' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_acceptance_current'::regclass
    AND tgname='work_order_acceptance_current_update_guard' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_rounds'::regclass
    AND tgname='work_order_repair_round_update_guard' AND NOT tgisinternal)
  AND EXISTS(SELECT 1 FROM app.role_permissions
    WHERE role_code='BUSINESS_ADMIN' AND permission_code='WORK_ORDER_ACCEPTANCE_MANAGE')
  AND has_table_privilege('app_runtime','app.work_order_acceptance_assignments','SELECT')
  AND has_column_privilege('app_runtime','app.work_order_acceptance_assignments','acceptor_user_id','INSERT')
  AND NOT has_table_privilege('app_runtime','app.work_order_acceptance_assignments','UPDATE')
  AND NOT has_table_privilege('app_runtime','app.work_order_acceptance_assignments','DELETE')
  AND has_table_privilege('app_runtime','app.work_order_acceptance_current','SELECT')
  AND has_column_privilege('app_runtime','app.work_order_acceptance_current','status','UPDATE')
  AND NOT has_table_privilege('app_runtime','app.work_order_acceptance_current','DELETE')
  AND has_table_privilege('app_runtime','app.work_order_acceptance_decisions','SELECT')
  AND has_column_privilege('app_runtime','app.work_order_acceptance_decisions','decision','INSERT')
  AND NOT has_table_privilege('app_runtime','app.work_order_acceptance_decisions','UPDATE')
  AND NOT has_table_privilege('app_runtime','app.work_order_acceptance_decisions','DELETE')
  AND has_table_privilege('app_runtime','app.work_order_termination_requests','SELECT')
  AND has_column_privilege('app_runtime','app.work_order_termination_requests','status','UPDATE')
  AND has_column_privilege('app_runtime','app.work_order_termination_requests','decided_work_order_status','UPDATE')
  AND has_column_privilege('app_runtime','app.work_order_termination_requests','decided_work_order_row_version','UPDATE')
  AND NOT has_table_privilege('app_runtime','app.work_order_termination_requests','DELETE')
  AND has_column_privilege('app_runtime','app.work_orders','acceptance_version','UPDATE')
  AND NOT has_column_privilege('app_runtime','app.work_orders','current_acceptance_user_id','UPDATE')
  AND EXISTS(SELECT 1 FROM pg_constraint
    WHERE conrelid='app.user_notifications'::regclass
      AND conname='ck_user_notifications_notification_code'
      AND pg_get_constraintdef(oid) LIKE '%REPAIR_SUBMITTED%'
      AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_REWORK_REQUIRED%')
  AND EXISTS(SELECT 1 FROM pg_constraint
    WHERE conrelid='app.work_order_events'::regclass
      AND conname='ck_work_order_events_event_code'
      AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_ACCEPTED%'
      AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_TERMINATION_APPROVED%')
   AND position('v_repair_round_id BIGINT;' IN
     pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0
   AND position('s.repair_round_id=v_repair_round_id' IN
     pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0
   AND position('s.repair_round_id=repair_round_id' IN
     pg_get_functiondef('app.validate_work_order_update()'::regprocedure))=0
   AND position('v_acceptance_assignment_id BIGINT;' IN
     pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0
   AND position('d.acceptance_assignment_id=v_acceptance_assignment_id' IN
     pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0
   AND position('d.acceptance_assignment_id=acceptance_assignment_id' IN
     pg_get_functiondef('app.validate_work_order_update()'::regprocedure))=0;
SQL

# V19 replaces only D4 dispatch trigger functions; business history must remain stable.
before_v19_orders="$(query -c "SELECT md5(COALESCE(string_agg(concat_ws('|',id,work_order_no,status,row_version,updated_at::text),'|' ORDER BY id),'')) FROM app.work_orders")"
before_v19_events="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")"
before_v19_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
before_v19_assignments="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY id),'')) FROM app.work_order_assignments a")"
before_v19_rounds="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.work_order_repair_rounds r")"
before_v19_decisions="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(d)::text,'|' ORDER BY id),'')) FROM app.work_order_acceptance_decisions d")"

mvn -B -pl backend flyway:migrate -Dflyway.target=19

actual_after_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
if [[ "$actual_after_version" != "19" ]]; then
  echo "Expected populated upgrade database at V19 after D5 upgrade; found V${actual_after_version:-none}." >&2
  exit 1
fi
after_v19_orders="$(query -c "SELECT md5(COALESCE(string_agg(concat_ws('|',id,work_order_no,status,row_version,updated_at::text),'|' ORDER BY id),'')) FROM app.work_orders")"
after_v19_events="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")"
after_v19_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
after_v19_assignments="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY id),'')) FROM app.work_order_assignments a")"
after_v19_rounds="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.work_order_repair_rounds r")"
after_v19_decisions="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(d)::text,'|' ORDER BY id),'')) FROM app.work_order_acceptance_decisions d")"
[[ "$after_v19_orders" == "$before_v19_orders" ]]
[[ "$after_v19_events" == "$before_v19_events" ]]
[[ "$after_v19_notifications" == "$before_v19_notifications" ]]
[[ "$after_v19_assignments" == "$before_v19_assignments" ]]
[[ "$after_v19_rounds" == "$before_v19_rounds" ]]
[[ "$after_v19_decisions" == "$before_v19_decisions" ]]

query <<'SQL' | grep -qx t
SELECT
 position('order_status=''REWORKING''' IN
   pg_get_functiondef('app.validate_work_order_assignment_insert()'::regprocedure))>0
 AND position('REWORK_REQUIRED' IN
   pg_get_functiondef('app.validate_work_order_assignment_insert()'::regprocedure))>0
 AND position('reworkDispatch' IN
   pg_get_functiondef('app.validate_work_order_assignment_insert()'::regprocedure))>0
 AND position('order_status=''REWORKING''' IN
   pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0
 AND position('OLD.status=''ACCEPTED''' IN
   pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0
 AND position('NEW.status=''REVOKED''' IN
   pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0
 AND position('REWORK_REQUIRED' IN
   pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0;
SQL

echo 'D5 V17-to-V19 populated upgrade passed: V18 acceptance bootstrap and V19 controlled rework-dispatch guards are installed; existing work-order, assignment, repair, acceptance, event and notification history is unchanged.'
