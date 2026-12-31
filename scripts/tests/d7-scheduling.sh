#!/usr/bin/env bash
# End-to-end D7 scheduler test: daily runs, restart queue recovery and stale-run retry.
set -Eeuo pipefail
[[ "$GITHUB_ACTIONS" == true && "$D1_SECURITY_CI" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
: "$DB_PASSWORD" "$MIGRATOR_USERNAME" "$MIGRATOR_PASSWORD" "$DB_PORT"

export PGPASSWORD="$DB_PASSWORD"
query() {
  psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" "$@"
}
migrator() {
  PGPASSWORD="$MIGRATOR_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 \
    -h localhost -p "$DB_PORT" -U "$MIGRATOR_USERNAME" -d "$DB_NAME" "$@"
}

BACKEND_PID=""
RESTORE_SCHEDULES=0
stop_backend() {
  if [[ -n "$BACKEND_PID" ]]; then
    kill -- "-$BACKEND_PID" 2>/dev/null || true
    wait "$BACKEND_PID" 2>/dev/null || true
    BACKEND_PID=""
    sleep 2
  fi
}
cleanup() {
  stop_backend
  if [[ "$RESTORE_SCHEDULES" == 1 ]]; then
    migrator -c "
      UPDATE app.prediction_schedules
      SET cron_expression=CASE schedule_code
        WHEN 'FACILITY_RISK_DAILY' THEN '0 0 2 * * *'
        WHEN 'REGION_FORECAST_DAILY' THEN '0 15 2 * * *'
      END,
      time_zone='Asia/Shanghai',updated_at=clock_timestamp()
      WHERE schedule_code IN ('FACILITY_RISK_DAILY','REGION_FORECAST_DAILY');
    " >/dev/null || true
  fi
}
trap cleanup EXIT

# Use a frequent cron only inside this isolated CI database so the real scheduler
# can be exercised immediately. Restore the production daily schedules on exit.
migrator -c "
  UPDATE app.prediction_schedules
  SET cron_expression='0 * * * * *',time_zone='UTC',updated_at=clock_timestamp()
  WHERE schedule_code IN ('FACILITY_RISK_DAILY','REGION_FORECAST_DAILY');
"
RESTORE_SCHEDULES=1

start_backend() {
  export DB_USERNAME=app_runtime
  export DB_PASSWORD
  # This CI database is already populated by prior integration tests.
  export BOOTSTRAP_ADMIN_ENABLED=false
  SCHEDULER_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
  export SERVER_PORT="$SCHEDULER_PORT"
  export PREDICTION_SCHEDULER_ENABLED=true
  export PREDICTION_SCHEDULER_POLL_INTERVAL_MS=1000
  export PREDICTION_SCHEDULER_CATCH_UP_WINDOW=PT1M
  export PREDICTION_SCHEDULER_STALE_RUN_TIMEOUT=PT2M
  setsid mvn -B -pl backend spring-boot:run >/tmp/backend-d7-scheduler.log 2>&1 &
  BACKEND_PID=$!
  local ready=0
  for attempt in {1..60}; do
    if curl -fsS --connect-timeout 2 --max-time 5 \
      "http://localhost:${SCHEDULER_PORT}/api/health" >/tmp/d7-scheduler-health.json; then
      ready=1
      break
    fi
    sleep 1
  done
  if [[ "$ready" != 1 ]]; then
    cat /tmp/backend-d7-scheduler.log >&2
    echo "D7 scheduler backend did not become healthy." >&2
    exit 1
  fi
}

today="$(date -u +%F)"
echo "===== D7 daily scheduler execution: $today UTC ====="
start_backend

daily_successes=0
for attempt in $(seq 1 180); do
  daily_successes="$(query -c "
    SELECT count(*)
    FROM app.prediction_schedule_executions e
    JOIN app.prediction_runs r ON r.id=e.current_run_id
    WHERE e.scheduled_for=DATE '$today'
      AND e.schedule_code IN ('FACILITY_RISK_DAILY','REGION_FORECAST_DAILY')
      AND e.status='SUCCEEDED' AND r.status='SUCCEEDED'
  ")"
  [[ "$daily_successes" == 2 ]] && break
  sleep 1
done
[[ "$daily_successes" == 2 ]] || {
  echo "Expected both daily prediction schedules to succeed; found $daily_successes." >&2
  tail -n 180 /tmp/backend-d7-scheduler.log >&2
  query -c "SELECT schedule_code,scheduled_for,status,attempt_count,last_error,current_run_id FROM app.prediction_schedule_executions ORDER BY id" >&2
  exit 1
}

daily_invariants="$(query -c "
  SELECT count(*) FROM app.prediction_schedule_executions e
  JOIN app.prediction_runs r ON r.id=e.current_run_id
  JOIN app.prediction_schedule_attempts a ON a.execution_id=e.id AND a.run_id=r.id
  JOIN app.prediction_run_heartbeats h ON h.run_id=r.id
  WHERE e.scheduled_for=DATE '$today'
    AND e.status='SUCCEEDED' AND e.attempt_count=1
    AND r.status='SUCCEEDED' AND r.run_source='SCHEDULED' AND r.requested_by IS NULL
")"
[[ "$daily_invariants" == 2 ]] || {
  echo "Scheduled run source, system actor, attempt history or heartbeat assertion failed." >&2
  exit 1
}
echo "PASS: both daily schedules created one successful SCHEDULED batch with durable attempt and heartbeat records."

# Stop the application, then persist one stale RUNNING batch and one QUEUED batch.
# Restarting the app must recover the queued batch and retry the stale scheduled attempt.
stop_backend

fixture_output="$(query <<'SQL'
BEGIN;
INSERT INTO app.prediction_runs(
  run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
  scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
  idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation
)
SELECT 'PR-D7-QUEUED-RECOVERY-CI','REGION_FORECAST','MANUAL','ALL',NULL,
  ARRAY(SELECT DISTINCT a.region_id FROM app.active_region_ancestry a
    JOIN app.regions r ON r.id=a.region_id WHERE r.status='ACTIVE' ORDER BY a.region_id)::bigint[],
  NULL,clock_timestamp(),'MONTH',
  (SELECT rule_version_id FROM app.prediction_rule_activations WHERE deactivated_at IS NULL),
  (SELECT id FROM app.users WHERE role_code='BUSINESS_ADMIN' AND status='ACTIVE' ORDER BY id LIMIT 1),
  'D7-QUEUED-RECOVERY-CI-0001',repeat('c',64),
  'D7_QUEUED_RECOVERY_CI_DEDUP','D7_QUEUED_RECOVERY_CI_SCOPE',FALSE
RETURNING id AS queued_run_id \gset

INSERT INTO app.prediction_runs(
  run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
  scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
  idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation
)
SELECT 'PR-D7-STALE-RECOVERY-CI','REGION_FORECAST','SCHEDULED','ALL',NULL,
  ARRAY(SELECT DISTINCT a.region_id FROM app.active_region_ancestry a
    JOIN app.regions r ON r.id=a.region_id WHERE r.status='ACTIVE' ORDER BY a.region_id)::bigint[],
  NULL,clock_timestamp(),'MONTH',
  (SELECT rule_version_id FROM app.prediction_rule_activations WHERE deactivated_at IS NULL),
  NULL,'D7-STALE-RECOVERY-CI-0001',repeat('b',64),
  'PREDICTION_SCHEDULE:REGION_FORECAST_DAILY:2099-12-30:A1',
  'D7_STALE_RECOVERY_CI_SCOPE',FALSE
RETURNING id AS stale_run_id \gset

UPDATE app.prediction_runs
SET status='RUNNING',started_at=clock_timestamp()
WHERE id=:stale_run_id;
INSERT INTO app.prediction_run_heartbeats(run_id,heartbeat_at)
VALUES(:stale_run_id,clock_timestamp()-interval '1 hour');

INSERT INTO app.prediction_schedule_executions(
  schedule_code,scheduled_for,status,attempt_count,max_attempts,retry_delay_seconds,
  current_run_id,next_attempt_at
) VALUES('REGION_FORECAST_DAILY',DATE '2099-12-30','RUNNING',1,3,30,:stale_run_id,NULL)
RETURNING id AS stale_execution_id \gset

INSERT INTO app.prediction_schedule_attempts(execution_id,attempt_no,run_id)
VALUES(:stale_execution_id,1,:stale_run_id);
COMMIT;
SELECT :queued_run_id,:stale_run_id,:stale_execution_id;
SQL
)"
echo "Recovery fixtures: $fixture_output"

start_backend

recovery_ok=0
for attempt in $(seq 1 180); do
  queued_status="$(query -c "SELECT status FROM app.prediction_runs WHERE run_no='PR-D7-QUEUED-RECOVERY-CI'")"
  execution_state="$(query -c "SELECT status||':'||attempt_count FROM app.prediction_schedule_executions WHERE schedule_code='REGION_FORECAST_DAILY' AND scheduled_for=DATE '2099-12-30'")"
  if [[ "$queued_status" == "SUCCEEDED" && "$execution_state" == "SUCCEEDED:2" ]]; then
    recovery_ok=1
    break
  fi
  sleep 1
done
[[ "$recovery_ok" == 1 ]] || {
  echo "Queued-run recovery or stale-run retry did not complete." >&2
  tail -n 220 /tmp/backend-d7-scheduler.log >&2
  query -c "SELECT run_no,status,error_summary FROM app.prediction_runs WHERE run_no IN ('PR-D7-QUEUED-RECOVERY-CI','PR-D7-STALE-RECOVERY-CI') OR run_source='SCHEDULED' ORDER BY id DESC LIMIT 12" >&2
  query -c "SELECT schedule_code,scheduled_for,status,attempt_count,last_error,current_run_id FROM app.prediction_schedule_executions ORDER BY id DESC LIMIT 12" >&2
  exit 1
}

retry_history="$(query -c "
  SELECT count(*) FROM app.prediction_schedule_attempts a
  JOIN app.prediction_runs r ON r.id=a.run_id
  WHERE a.execution_id=(SELECT id FROM app.prediction_schedule_executions
    WHERE schedule_code='REGION_FORECAST_DAILY' AND scheduled_for=DATE '2099-12-30')
    AND ((a.attempt_no=1 AND r.status='FAILED')
      OR (a.attempt_no=2 AND r.status='SUCCEEDED'))
")"
[[ "$retry_history" == 2 ]] || {
  echo "Scheduled retry history did not preserve failed attempt and successful retry." >&2
  exit 1
}
stale_error="$(query -c "SELECT error_summary FROM app.prediction_runs WHERE run_no='PR-D7-STALE-RECOVERY-CI'")"
[[ "$stale_error" == *"heartbeat expired"* ]] || {
  echo "Stale run was not marked failed by heartbeat recovery: $stale_error" >&2
  exit 1
}

echo "PASS: application restart re-queued a QUEUED batch; stale RUNNING batch was failed after heartbeat expiry and retried as a second append-only attempt."
echo "D7 scheduler integration passed: daily facility/region schedules, scheduled source, bounded retry, heartbeat recovery, restart queue recovery and attempt history verified."
