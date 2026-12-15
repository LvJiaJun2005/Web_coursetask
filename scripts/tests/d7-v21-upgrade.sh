#!/usr/bin/env bash
# Verify a populated V20 database upgrades to V21 without rewriting existing operational history.
set -Eeuo pipefail
[[ "$GITHUB_ACTIONS" == true && "$D1_SECURITY_CI" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
: "$DB_PASSWORD" "$MIGRATOR_USERNAME" "$MIGRATOR_PASSWORD"
db=d15_upgrade_ci
migration_host="$DB_HOST"
if [[ -v MIGRATION_DB_HOST ]]; then migration_host="$MIGRATION_DB_HOST"; fi
export PGPASSWORD="$DB_PASSWORD"
export MIGRATION_DB_URL="jdbc:postgresql://$migration_host:$DB_PORT/$db?currentSchema=app"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" "$@"; }
assert_same() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" != "$actual" ]]; then
    echo "FAIL: populated V20-to-V21 upgrade changed $label history (before=$expected after=$actual)." >&2
    exit 1
  fi
  echo "PASS: $label history preserved."
}

before_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
if [[ "$before_version" != "20" ]]; then
  echo "Expected populated upgrade database at V20 before D7 upgrade; found V$before_version." >&2
  exit 1
fi

before_facilities="$(query -c "SELECT md5(COALESCE(string_agg((to_jsonb(f)-'is_demo')::text,'|' ORDER BY id),'')) FROM app.facilities f")"
before_orders="$(query -c "SELECT md5(COALESCE(string_agg((to_jsonb(w)-'is_demo')::text,'|' ORDER BY id),'')) FROM app.work_orders w")"
before_reports="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.fault_reports r")"
before_events="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")"
before_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
before_assignments="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY id),'')) FROM app.work_order_assignments a")"
before_rounds="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.work_order_repair_rounds r")"
before_decisions="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(d)::text,'|' ORDER BY id),'')) FROM app.work_order_acceptance_decisions d")"
before_locations="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(l)::text,'|' ORDER BY id),'')) FROM app.facility_location_history l")"
before_quality="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(q)::text,'|' ORDER BY id),'')) FROM app.gis_data_quality_issues q")"
before_facility_count="$(query -c "SELECT count(*) FROM app.facilities")"
before_order_count="$(query -c "SELECT count(*) FROM app.work_orders")"
before_notification_count="$(query -c "SELECT count(*) FROM app.user_notifications")"

mvn -B -pl backend flyway:migrate -Dflyway.target=21

after_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
[[ "$after_version" == "21" ]]
assert_same "facilities" "$before_facilities" "$(query -c "SELECT md5(COALESCE(string_agg((to_jsonb(f)-'is_demo')::text,'|' ORDER BY id),'')) FROM app.facilities f")"
assert_same "work_orders" "$before_orders" "$(query -c "SELECT md5(COALESCE(string_agg((to_jsonb(w)-'is_demo')::text,'|' ORDER BY id),'')) FROM app.work_orders w")"
assert_same "fault_reports" "$before_reports" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.fault_reports r")"
assert_same "work_order_events" "$before_events" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(e)::text,'|' ORDER BY id),'')) FROM app.work_order_events e")"
assert_same "user_notifications" "$before_notifications" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
assert_same "work_order_assignments" "$before_assignments" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY id),'')) FROM app.work_order_assignments a")"
assert_same "work_order_repair_rounds" "$before_rounds" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.work_order_repair_rounds r")"
assert_same "work_order_acceptance_decisions" "$before_decisions" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(d)::text,'|' ORDER BY id),'')) FROM app.work_order_acceptance_decisions d")"
assert_same "facility_location_history" "$before_locations" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(l)::text,'|' ORDER BY id),'')) FROM app.facility_location_history l")"
assert_same "gis_data_quality_issues" "$before_quality" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(q)::text,'|' ORDER BY id),'')) FROM app.gis_data_quality_issues q")"
[[ "$(query -c "SELECT count(*) FROM app.facilities")" == "$before_facility_count" ]]
[[ "$(query -c "SELECT count(*) FROM app.work_orders")" == "$before_order_count" ]]
[[ "$(query -c "SELECT count(*) FROM app.user_notifications")" == "$before_notification_count" ]]

failed_checks="$(query <<'SQL'
WITH checks(name, ok) AS (
  VALUES
    ('demo_defaults', NOT EXISTS(SELECT 1 FROM app.facilities WHERE is_demo IS DISTINCT FROM FALSE)
      AND NOT EXISTS(SELECT 1 FROM app.work_orders WHERE is_demo IS DISTINCT FROM FALSE)
      AND (SELECT column_default='false' FROM information_schema.columns WHERE table_schema='app' AND table_name='facilities' AND column_name='is_demo')
      AND (SELECT column_default='false' FROM information_schema.columns WHERE table_schema='app' AND table_name='work_orders' AND column_name='is_demo')),
    ('tables_exist', to_regclass('app.prediction_rule_versions') IS NOT NULL
      AND to_regclass('app.prediction_rule_activations') IS NOT NULL
      AND to_regclass('app.prediction_runs') IS NOT NULL
      AND to_regclass('app.prediction_snapshots') IS NOT NULL
      AND to_regclass('app.fault_alerts') IS NOT NULL
      AND to_regclass('app.fault_alert_snapshots') IS NOT NULL
      AND to_regclass('app.fault_alert_actions') IS NOT NULL),
    ('baseline_rule', (SELECT count(*)=1 FROM app.prediction_rule_versions WHERE version_no=1)
      AND (SELECT count(*)=1 FROM app.prediction_rule_activations WHERE deactivated_at IS NULL)
      AND EXISTS(SELECT 1 FROM app.prediction_rule_versions v
        JOIN app.prediction_rule_activations a ON a.rule_version_id=v.id AND a.deactivated_at IS NULL
        WHERE v.version_no=1
          AND (v.rule_config->'featureWeights'->>'F')::numeric=0.30
          AND (v.rule_config->'featureWeights'->>'R')::numeric=0.25
          AND (v.rule_config->'featureWeights'->>'W')::numeric=0.20
          AND (v.rule_config->'featureWeights'->>'T')::numeric=0.15
          AND (v.rule_config->'featureWeights'->>'A')::numeric=0.10
          AND (v.rule_config->>'minimumValidFeatures')::integer=4)),
    ('business_admin_permissions', EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code='BUSINESS_ADMIN' AND permission_code='PREDICTION_READ')
      AND EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code='BUSINESS_ADMIN' AND permission_code='PREDICTION_RUN')
      AND EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code='BUSINESS_ADMIN' AND permission_code='PREDICTION_RULE_MANAGE')
      AND EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code='BUSINESS_ADMIN' AND permission_code='ALERT_READ')
      AND EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code='BUSINESS_ADMIN' AND permission_code='ALERT_MANAGE')),
    ('indexes_exist', to_regclass('app.uq_prediction_rule_one_active') IS NOT NULL
      AND to_regclass('app.uq_prediction_active_scope') IS NOT NULL
      AND to_regclass('app.uq_prediction_facility_snapshot_run') IS NOT NULL
      AND to_regclass('app.uq_prediction_region_snapshot_run') IS NOT NULL
      AND to_regclass('app.uq_fault_alert_open_dedup') IS NOT NULL
      AND to_regclass('app.uq_fault_alert_action_request') IS NOT NULL),
    ('triggers_exist', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.prediction_rule_versions'::regclass AND tgname='prediction_rule_version_update_guard' AND NOT tgisinternal)
      AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.prediction_rule_activations'::regclass AND tgname='prediction_rule_activation_update_guard' AND NOT tgisinternal)
      AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.prediction_runs'::regclass AND tgname='prediction_run_update_guard' AND NOT tgisinternal)
      AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.prediction_snapshots'::regclass AND tgname='prediction_snapshot_update_guard' AND NOT tgisinternal)
      AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.fault_alerts'::regclass AND tgname='fault_alert_update_guard' AND NOT tgisinternal)
      AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.fault_alert_snapshots'::regclass AND tgname='fault_alert_snapshot_update_guard' AND NOT tgisinternal)
      AND EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.fault_alert_actions'::regclass AND tgname='fault_alert_action_update_guard' AND NOT tgisinternal)),
    ('notification_codes', EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='app.user_notifications'::regclass
      AND conname='ck_user_notifications_notification_code'
      AND pg_get_constraintdef(oid) LIKE '%REPAIR_SUBMITTED%'
      AND pg_get_constraintdef(oid) LIKE '%ACCEPTANCE_ASSIGNED%'
      AND pg_get_constraintdef(oid) LIKE '%ACCEPTANCE_COMPLETED%'
      AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_REWORK_REQUIRED%'
      AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_TERMINATION_REQUESTED%'
      AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_TERMINATION_DECIDED%'
      AND pg_get_constraintdef(oid) LIKE '%FAULT_ALERT_CREATED%'
      AND pg_get_constraintdef(oid) LIKE '%FAULT_ALERT_ESCALATED%'
      AND pg_get_constraintdef(oid) LIKE '%FAULT_ALERT_REVIEW_REQUIRED%')),
    ('notification_category_and_resource', EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='app.user_notifications'::regclass
      AND conname='ck_user_notifications_category_d7' AND pg_get_constraintdef(oid) LIKE '%SYSTEM%' AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_PROGRESS%')
      AND EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='app.user_notifications'::regclass
      AND conname='ck_user_notifications_resource_d7' AND pg_get_constraintdef(oid) LIKE '%FAULT_ALERT%' AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_ASSIGNMENT%')),
    ('demo_flags_runtime_read_only', NOT has_column_privilege('app_runtime','app.facilities','is_demo','INSERT')
      AND NOT has_column_privilege('app_runtime','app.facilities','is_demo','UPDATE')
      AND NOT has_column_privilege('app_runtime','app.work_orders','is_demo','INSERT')
      AND NOT has_column_privilege('app_runtime','app.work_orders','is_demo','UPDATE')
      AND has_column_privilege('app_runtime','app.facilities','name','INSERT')
      AND has_column_privilege('app_runtime','app.facilities','created_by','INSERT')
      AND has_column_privilege('app_runtime','app.facilities','region_id','UPDATE')
      AND has_column_privilege('app_runtime','app.facilities','status','UPDATE')),
    ('rule_version_permissions', has_table_privilege('app_runtime','app.prediction_rule_versions','SELECT')
      AND NOT has_table_privilege('app_runtime','app.prediction_rule_versions','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.prediction_rule_versions','DELETE')
      AND has_column_privilege('app_runtime','app.prediction_rule_versions','name','INSERT')),
    ('rule_activation_permissions', has_table_privilege('app_runtime','app.prediction_rule_activations','SELECT')
      AND has_column_privilege('app_runtime','app.prediction_rule_activations','rule_version_id','INSERT')
      AND has_column_privilege('app_runtime','app.prediction_rule_activations','deactivated_at','UPDATE')
      AND NOT has_column_privilege('app_runtime','app.prediction_rule_activations','rule_version_id','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.prediction_rule_activations','DELETE')),
    ('prediction_run_permissions', has_table_privilege('app_runtime','app.prediction_runs','SELECT')
      AND has_column_privilege('app_runtime','app.prediction_runs','run_type','INSERT')
      AND has_column_privilege('app_runtime','app.prediction_runs','status','UPDATE')
      AND NOT has_column_privilege('app_runtime','app.prediction_runs','run_type','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.prediction_runs','DELETE')),
    ('prediction_snapshot_permissions', has_table_privilege('app_runtime','app.prediction_snapshots','SELECT')
      AND has_column_privilege('app_runtime','app.prediction_snapshots','features','INSERT')
      AND NOT has_table_privilege('app_runtime','app.prediction_snapshots','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.prediction_snapshots','DELETE')),
    ('fault_alert_permissions', has_table_privilege('app_runtime','app.fault_alerts','SELECT')
      AND has_column_privilege('app_runtime','app.fault_alerts','status','INSERT')
      AND has_column_privilege('app_runtime','app.fault_alerts','status','UPDATE')
      AND NOT has_column_privilege('app_runtime','app.fault_alerts','target_id','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.fault_alerts','DELETE')),
    ('fault_alert_snapshot_permissions', has_table_privilege('app_runtime','app.fault_alert_snapshots','SELECT')
      AND has_column_privilege('app_runtime','app.fault_alert_snapshots','risk_level','INSERT')
      AND NOT has_table_privilege('app_runtime','app.fault_alert_snapshots','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.fault_alert_snapshots','DELETE')),
    ('fault_alert_action_permissions', has_table_privilege('app_runtime','app.fault_alert_actions','SELECT')
      AND has_column_privilege('app_runtime','app.fault_alert_actions','action_type','INSERT')
      AND NOT has_table_privilege('app_runtime','app.fault_alert_actions','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.fault_alert_actions','DELETE')),
    ('new_output_tables_empty', (SELECT count(*)=0 FROM app.prediction_runs)
      AND (SELECT count(*)=0 FROM app.prediction_snapshots)
      AND (SELECT count(*)=0 FROM app.fault_alerts)
      AND (SELECT count(*)=0 FROM app.fault_alert_snapshots)
      AND (SELECT count(*)=0 FROM app.fault_alert_actions))
)
SELECT COALESCE(string_agg(name, ', ' ORDER BY name), 'none')
FROM checks WHERE NOT ok;
SQL
)"
echo "D7 V20-to-V21 failing schema/permission groups: $failed_checks"
if [[ "$failed_checks" != "none" ]]; then
  echo "FAIL: V21 schema, permission or baseline assertions did not pass." >&2
  exit 1
fi

recipient_id="$(query -c "SELECT id FROM app.users WHERE status='ACTIVE' ORDER BY id LIMIT 1")"
[[ -n "$recipient_id" ]]
query -c "
  BEGIN;
  INSERT INTO app.user_notifications(recipient_user_id,category_code,notification_code,title,message,resource_type,resource_id,deduplication_key)
  VALUES ($recipient_id,'WORK_ORDER_PROGRESS','REPAIR_SUBMITTED','D4 compatibility probe','D4 notification remains valid after V21.','WORK_ORDER',1,'d7-v21-upgrade:d4-repair');
  INSERT INTO app.user_notifications(recipient_user_id,category_code,notification_code,title,message,resource_type,resource_id,deduplication_key)
  VALUES ($recipient_id,'WORK_ORDER_PROGRESS','WORK_ORDER_TERMINATION_REQUESTED','D5 compatibility probe','D5 notification remains valid after V21.','WORK_ORDER',1,'d7-v21-upgrade:d5-term');
  INSERT INTO app.user_notifications(recipient_user_id,category_code,notification_code,title,message,resource_type,resource_id,deduplication_key)
  VALUES ($recipient_id,'SYSTEM','FAULT_ALERT_CREATED','D7 compatibility probe','D7 alert notification remains valid after V21.','FAULT_ALERT',1,'d7-v21-upgrade:d7-alert');
  ROLLBACK;
" >/dev/null

probe_error="$(mktemp)"
if PGPASSWORD="$MIGRATOR_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" \
  -U "$MIGRATOR_USERNAME" -d "$db" -c "UPDATE app.prediction_rule_versions SET description='must remain immutable' WHERE version_no=1" \
  >/dev/null 2>"$probe_error"; then
  rm -f "$probe_error"
  echo "FAIL: V21 allowed an immutable prediction rule version to be updated." >&2
  exit 1
fi
if ! grep -q "Prediction rule versions are immutable" "$probe_error"; then
  cat "$probe_error" >&2
  rm -f "$probe_error"
  echo "FAIL: rule-version update was rejected for an unexpected reason." >&2
  exit 1
fi
rm -f "$probe_error"

echo 'D7 V20-to-V21 populated upgrade passed: D4/D5 operational history and notifications are preserved; D7 rule, run, snapshot, alert schema, permissions and immutability guards are installed.'
