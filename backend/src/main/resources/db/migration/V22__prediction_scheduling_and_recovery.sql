-- D7 follow-up: durable daily scheduling, retry history and worker recovery.
-- V1-V22 are additive; existing prediction and alert history remains immutable.

CREATE TABLE app.prediction_run_heartbeats (
  run_id BIGINT PRIMARY KEY REFERENCES app.prediction_runs(id),
  heartbeat_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO app.prediction_run_heartbeats(run_id,heartbeat_at)
SELECT id,COALESCE(started_at,created_at)
FROM app.prediction_runs WHERE status='RUNNING'
ON CONFLICT(run_id) DO NOTHING;
REVOKE ALL PRIVILEGES ON TABLE app.prediction_run_heartbeats FROM PUBLIC,app_runtime;
GRANT SELECT,INSERT(run_id,heartbeat_at),UPDATE(heartbeat_at)
  ON app.prediction_run_heartbeats TO app_runtime;
CREATE INDEX ix_prediction_run_heartbeats_time
  ON app.prediction_run_heartbeats(heartbeat_at);

CREATE TABLE app.prediction_schedules (
  schedule_code VARCHAR(40) PRIMARY KEY,
  run_type VARCHAR(24) NOT NULL CHECK(run_type IN ('FACILITY_RISK','REGION_FORECAST')),
  cron_expression VARCHAR(120) NOT NULL,
  time_zone VARCHAR(80) NOT NULL,
  enabled BOOLEAN NOT NULL DEFAULT TRUE,
  max_attempts SMALLINT NOT NULL DEFAULT 3 CHECK(max_attempts BETWEEN 1 AND 5),
  retry_delay_seconds INTEGER NOT NULL DEFAULT 300 CHECK(retry_delay_seconds BETWEEN 30 AND 86400),
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO app.prediction_schedules(
  schedule_code,run_type,cron_expression,time_zone,enabled,max_attempts,retry_delay_seconds
) VALUES
  ('FACILITY_RISK_DAILY','FACILITY_RISK','0 0 2 * * *','Asia/Shanghai',TRUE,3,300),
  ('REGION_FORECAST_DAILY','REGION_FORECAST','0 15 2 * * *','Asia/Shanghai',TRUE,3,300)
ON CONFLICT(schedule_code) DO NOTHING;

CREATE TABLE app.prediction_schedule_executions (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  schedule_code VARCHAR(40) NOT NULL REFERENCES app.prediction_schedules(schedule_code),
  scheduled_for DATE NOT NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'PENDING'
    CHECK(status IN ('PENDING','RUNNING','SUCCEEDED','FAILED','SKIPPED')),
  attempt_count SMALLINT NOT NULL DEFAULT 0 CHECK(attempt_count>=0),
  max_attempts SMALLINT NOT NULL CHECK(max_attempts BETWEEN 1 AND 5),
  retry_delay_seconds INTEGER NOT NULL CHECK(retry_delay_seconds BETWEEN 30 AND 86400),
  current_run_id BIGINT REFERENCES app.prediction_runs(id),
  next_attempt_at TIMESTAMPTZ,
  last_error VARCHAR(2000),
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  finished_at TIMESTAMPTZ,
  UNIQUE(schedule_code,scheduled_for),
  CHECK(attempt_count<=max_attempts),
  CHECK(
    (status='PENDING' AND current_run_id IS NULL AND next_attempt_at IS NOT NULL AND finished_at IS NULL)
    OR (status='RUNNING' AND current_run_id IS NOT NULL AND next_attempt_at IS NULL AND finished_at IS NULL)
    OR (status='SUCCEEDED' AND current_run_id IS NOT NULL AND next_attempt_at IS NULL AND finished_at IS NOT NULL)
    OR (status='FAILED' AND next_attempt_at IS NULL AND finished_at IS NOT NULL)
    OR (status='SKIPPED' AND current_run_id IS NULL AND next_attempt_at IS NULL AND finished_at IS NOT NULL)
  )
);

CREATE INDEX ix_prediction_schedule_due
  ON app.prediction_schedule_executions(status,next_attempt_at,scheduled_for);

CREATE TABLE app.prediction_schedule_attempts (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  execution_id BIGINT NOT NULL REFERENCES app.prediction_schedule_executions(id),
  attempt_no SMALLINT NOT NULL CHECK(attempt_no BETWEEN 1 AND 5),
  run_id BIGINT NOT NULL UNIQUE REFERENCES app.prediction_runs(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  UNIQUE(execution_id,attempt_no)
);

CREATE INDEX ix_prediction_schedule_attempts_history
  ON app.prediction_schedule_attempts(execution_id,attempt_no);

CREATE FUNCTION app.protect_prediction_schedule_attempt() RETURNS trigger
LANGUAGE plpgsql AS $prediction_schedule_attempt_guard$
BEGIN
  RAISE EXCEPTION 'Prediction schedule attempt history is append-only';
END $prediction_schedule_attempt_guard$;

CREATE TRIGGER prediction_schedule_attempt_update_guard
  BEFORE UPDATE OR DELETE ON app.prediction_schedule_attempts
  FOR EACH ROW EXECUTE FUNCTION app.protect_prediction_schedule_attempt();

REVOKE INSERT,UPDATE,DELETE ON app.prediction_schedules FROM app_runtime;
GRANT SELECT ON app.prediction_schedules TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_schedule_executions FROM app_runtime;
GRANT SELECT,INSERT(schedule_code,scheduled_for,status,attempt_count,max_attempts,
  retry_delay_seconds,current_run_id,next_attempt_at,last_error,finished_at)
  ON app.prediction_schedule_executions TO app_runtime;
GRANT UPDATE(status,attempt_count,current_run_id,next_attempt_at,last_error,updated_at,finished_at)
  ON app.prediction_schedule_executions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_schedule_executions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_schedule_attempts FROM app_runtime;
GRANT SELECT,INSERT(execution_id,attempt_no,run_id) ON app.prediction_schedule_attempts TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_schedule_attempts_id_seq TO app_runtime;

COMMENT ON TABLE app.prediction_schedules IS
  'Campus-wide versioned daily prediction schedule definitions; runtime reads only.';
COMMENT ON TABLE app.prediction_schedule_executions IS
  'One durable execution record per schedule and local calendar date, with bounded retries.';
COMMENT ON TABLE app.prediction_schedule_attempts IS
  'Append-only links from each scheduled execution attempt to its immutable prediction run.';
COMMENT ON TABLE app.prediction_run_heartbeats IS
  'Worker liveness heartbeats committed independently of the prediction calculation transaction.';
