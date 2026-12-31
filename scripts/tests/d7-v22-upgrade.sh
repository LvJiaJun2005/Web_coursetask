#!/usr/bin/env bash
# Verify a populated V21 database upgrades to V22 with durable scheduling and worker recovery.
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
    echo "FAIL: V21-to-V22 upgrade changed $label (before=$expected after=$actual)." >&2
    exit 1
  fi
  echo "PASS: $label preserved."
}

before_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
[[ "$before_version" == "21" ]] || {
  echo "Expected populated upgrade database at V21 before D7 scheduling upgrade; found V$before_version." >&2
  exit 1
}
before_facilities="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(f)::text,'|' ORDER BY id),'')) FROM app.facilities f")"
before_orders="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(w)::text,'|' ORDER BY id),'')) FROM app.work_orders w")"
before_reports="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.fault_reports r")"
before_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
before_runs="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY r.id),'')) FROM app.prediction_runs r")"
before_snapshots="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(s)::text,'|' ORDER BY s.id),'')) FROM app.prediction_snapshots s")"
before_alerts="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY a.id),'')) FROM app.fault_alerts a")"

mvn -B -pl backend flyway:migrate -Dflyway.target=22

after_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
[[ "$after_version" == "22" ]]
assert_same "facilities" "$before_facilities" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(f)::text,'|' ORDER BY id),'')) FROM app.facilities f")"
assert_same "work_orders" "$before_orders" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(w)::text,'|' ORDER BY id),'')) FROM app.work_orders w")"
assert_same "fault_reports" "$before_reports" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY id),'')) FROM app.fault_reports r")"
assert_same "notifications" "$before_notifications" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
assert_same "prediction_runs" "$before_runs" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(r)::text,'|' ORDER BY r.id),'')) FROM app.prediction_runs r")"
assert_same "prediction_snapshots" "$before_snapshots" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(s)::text,'|' ORDER BY s.id),'')) FROM app.prediction_snapshots s")"
assert_same "fault_alerts" "$before_alerts" "$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(a)::text,'|' ORDER BY a.id),'')) FROM app.fault_alerts a")"

failed_checks="$(query <<'SQL'
WITH checks(name,ok) AS (
  VALUES
    ('version_and_schedule_seeds',
      (SELECT count(*)=2 FROM app.prediction_schedules)
      AND EXISTS(SELECT 1 FROM app.prediction_schedules
        WHERE schedule_code='FACILITY_RISK_DAILY' AND run_type='FACILITY_RISK'
          AND cron_expression='0 0 2 * * *' AND time_zone='Asia/Shanghai' AND enabled
          AND max_attempts=3 AND retry_delay_seconds=300)
      AND EXISTS(SELECT 1 FROM app.prediction_schedules
        WHERE schedule_code='REGION_FORECAST_DAILY' AND run_type='REGION_FORECAST'
          AND cron_expression='0 15 2 * * *' AND time_zone='Asia/Shanghai' AND enabled
          AND max_attempts=3 AND retry_delay_seconds=300)),
    ('tables_and_indexes',
      to_regclass('app.prediction_run_heartbeats') IS NOT NULL
      AND to_regclass('app.prediction_schedule_executions') IS NOT NULL
      AND to_regclass('app.prediction_schedule_attempts') IS NOT NULL
      AND to_regclass('app.ix_prediction_run_heartbeats_time') IS NOT NULL
      AND to_regclass('app.ix_prediction_schedule_due') IS NOT NULL
      AND to_regclass('app.ix_prediction_schedule_attempts_history') IS NOT NULL),
    ('attempt_immutability',
      EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.prediction_schedule_attempts'::regclass
        AND tgname='prediction_schedule_attempt_update_guard' AND NOT tgisinternal)),
    ('runtime_heartbeat_select',
      has_table_privilege('app_runtime','app.prediction_run_heartbeats','SELECT')),
    ('runtime_heartbeat_insert',
      has_column_privilege('app_runtime','app.prediction_run_heartbeats','run_id','INSERT')
      AND has_column_privilege('app_runtime','app.prediction_run_heartbeats','heartbeat_at','INSERT')),
    ('runtime_heartbeat_update_only_timestamp',
      has_column_privilege('app_runtime','app.prediction_run_heartbeats','heartbeat_at','UPDATE')
      AND NOT has_column_privilege('app_runtime','app.prediction_run_heartbeats','run_id','UPDATE')),
    ('runtime_heartbeat_no_delete',
      NOT has_table_privilege('app_runtime','app.prediction_run_heartbeats','DELETE')),
    ('runtime_schedule_permissions',
      has_table_privilege('app_runtime','app.prediction_schedules','SELECT')
      AND NOT has_table_privilege('app_runtime','app.prediction_schedules','INSERT')
      AND NOT has_table_privilege('app_runtime','app.prediction_schedules','UPDATE')
      AND has_table_privilege('app_runtime','app.prediction_schedule_executions','SELECT')
      AND has_column_privilege('app_runtime','app.prediction_schedule_executions','status','INSERT')
      AND has_column_privilege('app_runtime','app.prediction_schedule_executions','status','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.prediction_schedule_executions','DELETE')
      AND has_table_privilege('app_runtime','app.prediction_schedule_attempts','SELECT')
      AND has_column_privilege('app_runtime','app.prediction_schedule_attempts','run_id','INSERT')
      AND NOT has_table_privilege('app_runtime','app.prediction_schedule_attempts','UPDATE')
      AND NOT has_table_privilege('app_runtime','app.prediction_schedule_attempts','DELETE')),
    ('heartbeat_backfill',
      NOT EXISTS(SELECT 1 FROM app.prediction_runs r
        WHERE r.status='RUNNING' AND NOT EXISTS(
          SELECT 1 FROM app.prediction_run_heartbeats h WHERE h.run_id=r.id))),
    ('fresh_schedule_tables',
      (SELECT count(*)=0 FROM app.prediction_schedule_executions)
      AND (SELECT count(*)=0 FROM app.prediction_schedule_attempts))
)
SELECT COALESCE(string_agg(name,', ' ORDER BY name),'none')
FROM checks WHERE NOT ok;
SQL
)"
echo "D7 V21-to-V22 failing schema/permission groups: $failed_checks"
[[ "$failed_checks" == "none" ]] || {
  echo "FAIL: V22 scheduling schema or permission assertions did not pass." >&2
  exit 1
}

# Exercise the runtime write path end-to-end in a rolled-back transaction.
query <<'SQL' >/dev/null
BEGIN;
INSERT INTO app.prediction_schedule_executions(
  schedule_code,scheduled_for,status,attempt_count,max_attempts,
  retry_delay_seconds,next_attempt_at
) VALUES('FACILITY_RISK_DAILY',DATE '2099-12-31','PENDING',0,3,300,clock_timestamp())
RETURNING id AS execution_id \gset

INSERT INTO app.prediction_runs(
  run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
  scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
  idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation
)
SELECT 'PR-D7V22-UPGRADE-TEST','FACILITY_RISK','SCHEDULED','ALL',NULL,
  ARRAY[(SELECT id FROM app.regions WHERE status='ACTIVE' ORDER BY id LIMIT 1)]::bigint[],
  NULL,clock_timestamp(),'MONTH',
  (SELECT rule_version_id FROM app.prediction_rule_activations WHERE deactivated_at IS NULL),
  NULL,'D7V22-UPGRADE-TEST-A1',repeat('a',64),
  'PREDICTION_SCHEDULE:CI_V22_TEST:2099-12-31:A1',
  'D7V22-UPGRADE-TEST-SCOPE',FALSE
RETURNING id AS run_id \gset

INSERT INTO app.prediction_run_heartbeats(run_id,heartbeat_at)
VALUES(:run_id,clock_timestamp());
INSERT INTO app.prediction_schedule_attempts(execution_id,attempt_no,run_id)
VALUES(:execution_id,1,:run_id);
UPDATE app.prediction_schedule_executions
SET status='RUNNING',attempt_count=1,current_run_id=:run_id,
    next_attempt_at=NULL,updated_at=clock_timestamp()
WHERE id=:execution_id;
ROLLBACK;
SQL

echo 'D7 V21-to-V22 populated upgrade passed: schedule seeds, bounded retry metadata, append-only attempt history, runtime least-privilege writes and heartbeat recovery schema verified.'
