-- D7: explainable facility risk scoring, regional MA(3) forecasts and auditable alerts.
-- V1-V20 remain immutable. Prediction outputs are versioned snapshots; business data is read-only.

INSERT INTO app.permissions(permission_code,description) VALUES
 ('PREDICTION_READ','Read prediction batches, risk snapshots and regional forecasts in granted regions'),
 ('PREDICTION_RUN','Run prediction calculations in granted regions'),
 ('PREDICTION_RULE_MANAGE','Create, simulate and activate campus-wide prediction rule versions'),
 ('ALERT_READ','Read fault alerts in granted regions'),
 ('ALERT_MANAGE','Confirm, process, resolve or ignore fault alerts in granted regions')
ON CONFLICT (permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
SELECT 'BUSINESS_ADMIN',permission_code FROM app.permissions
WHERE permission_code IN ('PREDICTION_READ','PREDICTION_RUN','PREDICTION_RULE_MANAGE','ALERT_READ','ALERT_MANAGE')
ON CONFLICT DO NOTHING;

ALTER TABLE app.facilities
  ADD COLUMN is_demo BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE app.work_orders
  ADD COLUMN is_demo BOOLEAN NOT NULL DEFAULT FALSE;

CREATE SEQUENCE app.prediction_rule_version_seq AS BIGINT START WITH 1 INCREMENT BY 1 NO CYCLE;
CREATE TABLE app.prediction_rule_versions (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  version_no BIGINT NOT NULL UNIQUE CHECK(version_no>0),
  name VARCHAR(120) NOT NULL CHECK(length(btrim(name))>0),
  description VARCHAR(1000),
  rule_config JSONB NOT NULL CHECK(jsonb_typeof(rule_config)='object'),
  created_by BIGINT REFERENCES app.users(id),
  reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ix_prediction_rule_versions_created
  ON app.prediction_rule_versions(created_at DESC,id DESC);

CREATE FUNCTION app.protect_prediction_rule_version() RETURNS trigger LANGUAGE plpgsql AS $prediction_rule_immutable$
BEGIN
  RAISE EXCEPTION 'Prediction rule versions are immutable; create a new version instead';
END $prediction_rule_immutable$;
CREATE TRIGGER prediction_rule_version_update_guard
  BEFORE UPDATE OR DELETE ON app.prediction_rule_versions
  FOR EACH ROW EXECUTE FUNCTION app.protect_prediction_rule_version();

CREATE TABLE app.prediction_rule_activations (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rule_version_id BIGINT NOT NULL REFERENCES app.prediction_rule_versions(id),
  activated_by BIGINT REFERENCES app.users(id),
  activated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  reason VARCHAR(1000) NOT NULL CHECK(length(btrim(reason))>0),
  deactivated_by BIGINT REFERENCES app.users(id),
  deactivated_at TIMESTAMPTZ,
  deactivation_reason VARCHAR(1000),
  CHECK((deactivated_by IS NULL AND deactivated_at IS NULL AND deactivation_reason IS NULL)
     OR (deactivated_by IS NOT NULL AND deactivated_at IS NOT NULL
         AND deactivation_reason IS NOT NULL AND length(btrim(deactivation_reason))>0)),
  UNIQUE(rule_version_id,id)
);
CREATE UNIQUE INDEX uq_prediction_rule_one_active
  ON app.prediction_rule_activations((TRUE)) WHERE deactivated_at IS NULL;
CREATE INDEX ix_prediction_rule_activation_history
  ON app.prediction_rule_activations(activated_at DESC,id DESC);

CREATE FUNCTION app.protect_prediction_rule_activation() RETURNS trigger LANGUAGE plpgsql AS $prediction_activation_guard$
BEGIN
  IF TG_OP='DELETE' THEN
    RAISE EXCEPTION 'Prediction rule activation history is retained';
  END IF;
  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.rule_version_id IS DISTINCT FROM OLD.rule_version_id
     OR NEW.activated_by IS DISTINCT FROM OLD.activated_by
     OR NEW.activated_at IS DISTINCT FROM OLD.activated_at
     OR NEW.reason IS DISTINCT FROM OLD.reason
     OR OLD.deactivated_at IS NOT NULL
     OR NEW.deactivated_by IS NULL OR NEW.deactivated_at IS NULL
     OR NEW.deactivation_reason IS NULL OR length(btrim(NEW.deactivation_reason))=0 THEN
    RAISE EXCEPTION 'An active rule activation may only be deactivated once with an audited reason';
  END IF;
  RETURN NEW;
END $prediction_activation_guard$;
CREATE TRIGGER prediction_rule_activation_update_guard
  BEFORE UPDATE OR DELETE ON app.prediction_rule_activations
  FOR EACH ROW EXECUTE FUNCTION app.protect_prediction_rule_activation();

-- The initial version deliberately has no category-life profiles. A campus administrator
-- must configure reviewed category reference lives before feature A can be calculated.
INSERT INTO app.prediction_rule_versions(version_no,name,description,rule_config,reason)
VALUES (
  nextval('app.prediction_rule_version_seq'),
  '课程版可解释基线 V1',
  'F/R/W/T/A 五项加权评分、三周期移动平均和小样本保护的初始基线。',
  '{
    "featureWeights":{"F":0.30,"R":0.25,"W":0.20,"T":0.15,"A":0.10},
    "minimumValidFeatures":4,
    "minimumObservationDays":90,
    "riskThresholds":{"MEDIUM":40,"HIGH":60,"CRITICAL":80},
    "featureSettings":{
      "F":{"windowDays":90,"scoreBands":[{"max":0,"score":0},{"max":1,"score":20},{"max":2,"score":40},{"max":3,"score":60},{"max":4,"score":80},{"max":999999,"score":100}]},
      "R":{"windowDays":30,"scoreBands":[{"max":0,"score":0},{"max":1,"score":50},{"max":999999,"score":100}]},
      "W":{"windowDays":90,"rejectionRatioWeight":0.70,"reworkCountWeight":0.30,"reworkScoreBands":[{"max":0,"score":0},{"max":1,"score":50},{"max":999999,"score":100}]},
      "T":{"periodType":"MONTH","historyPeriods":3,"growthBands":[{"max":0,"score":0},{"max":25,"score":25},{"max":50,"score":50},{"max":100,"score":75},{"max":999999,"score":100}],"zeroBaselineMinDelta":2},
      "A":{"ageWeight":0.70,"categoryRiskWeight":0.30,"categoryProfiles":{}}
    },
    "forecast":{"historyPeriods":3,"trendStdDevMultiplier":2,"minimumTrendEvents":3,"zeroStdDevMinDelta":2,"minimumRateDeltaPer100":2}
  }'::jsonb,
  'V21 system baseline; category service-life profiles require campus-admin review.'
);

INSERT INTO app.prediction_rule_activations(rule_version_id,activated_by,reason)
SELECT id,NULL,'V21 initial system rule activation; first reviewed configuration baseline.'
FROM app.prediction_rule_versions WHERE version_no=1;

CREATE SEQUENCE app.prediction_run_number_seq AS BIGINT START WITH 1 INCREMENT BY 1 NO CYCLE;
CREATE TABLE app.prediction_runs (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_no VARCHAR(40) NOT NULL UNIQUE,
  run_type VARCHAR(24) NOT NULL CHECK(run_type IN ('FACILITY_RISK','REGION_FORECAST','ALERT_REFRESH')),
  run_source VARCHAR(16) NOT NULL CHECK(run_source IN ('MANUAL','SCHEDULED')),
  scope_type VARCHAR(24) NOT NULL CHECK(scope_type IN ('ALL','REGION','FACILITY_CATEGORY')),
  scope_region_id BIGINT REFERENCES app.regions(id),
  scope_region_ids BIGINT[] NOT NULL CHECK(cardinality(scope_region_ids)>0 AND cardinality(scope_region_ids)<=1000),
  scope_facility_category_id BIGINT REFERENCES app.facility_categories(id),
  data_cutoff_at TIMESTAMPTZ NOT NULL,
  period_type VARCHAR(12) NOT NULL CHECK(period_type IN ('WEEK','MONTH')),
  rule_version_id BIGINT NOT NULL REFERENCES app.prediction_rule_versions(id),
  requested_by BIGINT REFERENCES app.users(id),
  idempotency_key VARCHAR(80) NOT NULL CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
  request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
  deduplication_key VARCHAR(180) NOT NULL UNIQUE,
  active_scope_key VARCHAR(180) NOT NULL,
  is_simulation BOOLEAN NOT NULL DEFAULT FALSE,
  status VARCHAR(16) NOT NULL DEFAULT 'QUEUED'
    CHECK(status IN ('QUEUED','RUNNING','SUCCEEDED','FAILED')),
  total_sample_count INTEGER NOT NULL DEFAULT 0 CHECK(total_sample_count>=0),
  processed_count INTEGER NOT NULL DEFAULT 0 CHECK(processed_count>=0),
  excluded_count INTEGER NOT NULL DEFAULT 0 CHECK(excluded_count>=0),
  elapsed_ms BIGINT CHECK(elapsed_ms IS NULL OR elapsed_ms>=0),
  error_summary VARCHAR(2000),
  started_at TIMESTAMPTZ,
  finished_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  CHECK((scope_type='ALL' AND scope_region_id IS NULL AND scope_facility_category_id IS NULL)
     OR (scope_type='REGION' AND scope_region_id IS NOT NULL AND scope_facility_category_id IS NULL)
     OR (scope_type='FACILITY_CATEGORY' AND scope_region_id IS NULL AND scope_facility_category_id IS NOT NULL)),
  CHECK((status='QUEUED' AND started_at IS NULL AND finished_at IS NULL)
     OR (status='RUNNING' AND started_at IS NOT NULL AND finished_at IS NULL)
     OR (status IN ('SUCCEEDED','FAILED') AND started_at IS NOT NULL AND finished_at IS NOT NULL))
);
CREATE INDEX ix_prediction_runs_scope_time
  ON app.prediction_runs(created_at DESC,id DESC);
CREATE INDEX ix_prediction_runs_region_gin
  ON app.prediction_runs USING gin(scope_region_ids);
CREATE UNIQUE INDEX uq_prediction_active_scope
  ON app.prediction_runs(active_scope_key)
  WHERE status IN ('QUEUED','RUNNING');

CREATE FUNCTION app.protect_prediction_run() RETURNS trigger LANGUAGE plpgsql AS $prediction_run_guard$
BEGIN
  IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Prediction run history is retained'; END IF;
  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.run_no IS DISTINCT FROM OLD.run_no
     OR NEW.run_type IS DISTINCT FROM OLD.run_type
     OR NEW.run_source IS DISTINCT FROM OLD.run_source
     OR NEW.scope_type IS DISTINCT FROM OLD.scope_type
     OR NEW.scope_region_id IS DISTINCT FROM OLD.scope_region_id
     OR NEW.scope_region_ids IS DISTINCT FROM OLD.scope_region_ids
     OR NEW.scope_facility_category_id IS DISTINCT FROM OLD.scope_facility_category_id
     OR NEW.data_cutoff_at IS DISTINCT FROM OLD.data_cutoff_at
     OR NEW.period_type IS DISTINCT FROM OLD.period_type
     OR NEW.rule_version_id IS DISTINCT FROM OLD.rule_version_id
     OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
     OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
     OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
     OR NEW.deduplication_key IS DISTINCT FROM OLD.deduplication_key
     OR NEW.active_scope_key IS DISTINCT FROM OLD.active_scope_key
     OR NEW.is_simulation IS DISTINCT FROM OLD.is_simulation
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Prediction run request and scope are immutable';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status AND NOT (
      (OLD.status='QUEUED' AND NEW.status='RUNNING')
      OR (OLD.status='RUNNING' AND NEW.status IN ('SUCCEEDED','FAILED'))
  ) THEN
    RAISE EXCEPTION 'Invalid prediction run state transition';
  END IF;
  IF NEW.processed_count<OLD.processed_count
     OR NEW.excluded_count<OLD.excluded_count
     OR NEW.total_sample_count<OLD.total_sample_count THEN
    RAISE EXCEPTION 'Prediction run counters cannot decrease';
  END IF;
  RETURN NEW;
END $prediction_run_guard$;
CREATE TRIGGER prediction_run_update_guard
  BEFORE UPDATE OR DELETE ON app.prediction_runs
  FOR EACH ROW EXECUTE FUNCTION app.protect_prediction_run();

CREATE TABLE app.prediction_snapshots (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_id BIGINT NOT NULL REFERENCES app.prediction_runs(id),
  snapshot_type VARCHAR(24) NOT NULL CHECK(snapshot_type IN ('FACILITY_RISK','REGION_FORECAST')),
  target_facility_id BIGINT REFERENCES app.facilities(id),
  target_region_id BIGINT REFERENCES app.regions(id),
  facility_category_id BIGINT REFERENCES app.facility_categories(id),
  period_type VARCHAR(12) NOT NULL CHECK(period_type IN ('WEEK','MONTH')),
  period_start DATE NOT NULL,
  period_end DATE NOT NULL,
  data_cutoff_at TIMESTAMPTZ NOT NULL,
  sample_count INTEGER NOT NULL DEFAULT 0 CHECK(sample_count>=0),
  observation_days INTEGER NOT NULL DEFAULT 0 CHECK(observation_days>=0),
  features JSONB NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(features)='object'),
  feature_scores JSONB NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(feature_scores)='object'),
  weights JSONB NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(weights)='object'),
  missing_features TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[],
  risk_score NUMERIC(6,2) CHECK(risk_score IS NULL OR risk_score BETWEEN 0 AND 100),
  risk_level VARCHAR(16) NOT NULL CHECK(risk_level IN ('OBSERVING','LOW','MEDIUM','HIGH','CRITICAL')),
  data_quality_status VARCHAR(16) NOT NULL CHECK(data_quality_status IN ('SUFFICIENT','INSUFFICIENT')),
  forecast_value NUMERIC(12,2) CHECK(forecast_value IS NULL OR forecast_value>=0),
  previous_period_value NUMERIC(12,2) CHECK(previous_period_value IS NULL OR previous_period_value>=0),
  mae NUMERIC(12,4) CHECK(mae IS NULL OR mae>=0),
  baseline_mae NUMERIC(12,4) CHECK(baseline_mae IS NULL OR baseline_mae>=0),
  actual_periods JSONB NOT NULL DEFAULT '[]'::jsonb CHECK(jsonb_typeof(actual_periods)='array'),
  forecast_details JSONB NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(forecast_details)='object'),
  rule_version_id BIGINT NOT NULL REFERENCES app.prediction_rule_versions(id),
  is_simulation BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  CHECK(period_end>period_start),
  CHECK((snapshot_type='FACILITY_RISK' AND target_facility_id IS NOT NULL AND target_region_id IS NOT NULL
          AND risk_level IS NOT NULL)
     OR (snapshot_type='REGION_FORECAST' AND target_facility_id IS NULL AND target_region_id IS NOT NULL)),
  CHECK((data_quality_status='INSUFFICIENT' AND risk_level='OBSERVING' AND risk_score IS NULL)
     OR snapshot_type='REGION_FORECAST'
     OR (data_quality_status='SUFFICIENT' AND risk_level<>'OBSERVING' AND risk_score IS NOT NULL))
);
CREATE UNIQUE INDEX uq_prediction_facility_snapshot_run
  ON app.prediction_snapshots(run_id,target_facility_id)
  WHERE snapshot_type='FACILITY_RISK';
CREATE UNIQUE INDEX uq_prediction_region_snapshot_run
  ON app.prediction_snapshots(run_id,target_region_id,COALESCE(facility_category_id,0),period_type)
  WHERE snapshot_type='REGION_FORECAST';
CREATE INDEX ix_prediction_facility_history
  ON app.prediction_snapshots(target_facility_id,created_at DESC,id DESC)
  WHERE snapshot_type='FACILITY_RISK';
CREATE INDEX ix_prediction_region_history
  ON app.prediction_snapshots(target_region_id,facility_category_id,period_start DESC,id DESC)
  WHERE snapshot_type='REGION_FORECAST';

CREATE FUNCTION app.protect_prediction_snapshot() RETURNS trigger LANGUAGE plpgsql AS $prediction_snapshot_guard$
BEGIN
  RAISE EXCEPTION 'Prediction snapshots are append-only';
END $prediction_snapshot_guard$;
CREATE TRIGGER prediction_snapshot_update_guard
  BEFORE UPDATE OR DELETE ON app.prediction_snapshots
  FOR EACH ROW EXECUTE FUNCTION app.protect_prediction_snapshot();

CREATE SEQUENCE app.fault_alert_number_seq AS BIGINT START WITH 1 INCREMENT BY 1 NO CYCLE;
CREATE TABLE app.fault_alerts (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  alert_no VARCHAR(40) NOT NULL UNIQUE,
  deduplication_key VARCHAR(180) NOT NULL,
  target_type VARCHAR(12) NOT NULL CHECK(target_type IN ('FACILITY','REGION')),
  target_id BIGINT NOT NULL CHECK(target_id>0),
  target_region_id BIGINT NOT NULL REFERENCES app.regions(id),
  facility_category_id BIGINT REFERENCES app.facility_categories(id),
  fault_category_id BIGINT REFERENCES app.fault_categories(id),
  alert_type VARCHAR(40) NOT NULL CHECK(alert_type IN ('FACILITY_HIGH_RISK','FACILITY_REPEAT_FAULT','REGION_TREND_ANOMALY','REGION_HIGH_RATE')),
  status VARCHAR(24) NOT NULL DEFAULT 'PENDING_CONFIRMATION'
    CHECK(status IN ('PENDING_CONFIRMATION','CONFIRMED','PROCESSING','RESOLVED','IGNORED')),
  risk_score NUMERIC(6,2) CHECK(risk_score IS NULL OR risk_score BETWEEN 0 AND 100),
  risk_level VARCHAR(16) NOT NULL CHECK(risk_level IN ('LOW','MEDIUM','HIGH','CRITICAL')),
  trigger_details JSONB NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(trigger_details)='object'),
  rule_version_id BIGINT NOT NULL REFERENCES app.prediction_rule_versions(id),
  latest_snapshot_id BIGINT REFERENCES app.prediction_snapshots(id),
  last_prediction_run_id BIGINT NOT NULL REFERENCES app.prediction_runs(id),
  previous_alert_id BIGINT REFERENCES app.fault_alerts(id),
  first_triggered_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  last_triggered_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  occurrence_count INTEGER NOT NULL DEFAULT 1 CHECK(occurrence_count>0),
  consecutive_below_threshold_runs INTEGER NOT NULL DEFAULT 0 CHECK(consecutive_below_threshold_runs>=0),
  resolved_at TIMESTAMPTZ,
  ignored_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  CHECK((target_type='FACILITY' AND fault_category_id IS NULL OR target_type='REGION')
     AND (status='RESOLVED' AND resolved_at IS NOT NULL AND ignored_at IS NULL
          OR status='IGNORED' AND ignored_at IS NOT NULL AND resolved_at IS NULL
          OR status NOT IN ('RESOLVED','IGNORED') AND resolved_at IS NULL AND ignored_at IS NULL))
);
CREATE UNIQUE INDEX uq_fault_alert_open_dedup
  ON app.fault_alerts(deduplication_key)
  WHERE status IN ('PENDING_CONFIRMATION','CONFIRMED','PROCESSING');
CREATE INDEX ix_fault_alert_region_status
  ON app.fault_alerts(target_region_id,status,last_triggered_at DESC,id DESC);
CREATE INDEX ix_fault_alert_facility
  ON app.fault_alerts(target_id,last_triggered_at DESC,id DESC)
  WHERE target_type='FACILITY';

CREATE TABLE app.fault_alert_snapshots (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  alert_id BIGINT NOT NULL REFERENCES app.fault_alerts(id),
  run_id BIGINT NOT NULL REFERENCES app.prediction_runs(id),
  prediction_snapshot_id BIGINT REFERENCES app.prediction_snapshots(id),
  risk_score NUMERIC(6,2) CHECK(risk_score IS NULL OR risk_score BETWEEN 0 AND 100),
  risk_level VARCHAR(16) NOT NULL CHECK(risk_level IN ('LOW','MEDIUM','HIGH','CRITICAL')),
  trigger_details JSONB NOT NULL CHECK(jsonb_typeof(trigger_details)='object'),
  snapshot_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ix_fault_alert_snapshots_history
  ON app.fault_alert_snapshots(alert_id,snapshot_at DESC,id DESC);

CREATE TABLE app.fault_alert_actions (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  alert_id BIGINT NOT NULL REFERENCES app.fault_alerts(id),
  action_type VARCHAR(32) NOT NULL CHECK(action_type IN (
    'SYSTEM_TRIGGERED','SYSTEM_REFRESH','RESOLUTION_REVIEW_REQUIRED',
    'CONFIRM','START_PROCESSING','RESOLVE','IGNORE','ESCALATE','COMMENT'
  )),
  from_status VARCHAR(24),
  to_status VARCHAR(24) NOT NULL CHECK(to_status IN ('PENDING_CONFIRMATION','CONFIRMED','PROCESSING','RESOLVED','IGNORED')),
  reason VARCHAR(2000) NOT NULL CHECK(length(btrim(reason))>0),
  action_note VARCHAR(3000),
  actor_id BIGINT REFERENCES app.users(id),
  idempotency_key VARCHAR(80),
  request_digest CHAR(64),
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  CHECK((actor_id IS NULL AND idempotency_key IS NULL AND request_digest IS NULL)
     OR (actor_id IS NOT NULL AND idempotency_key IS NOT NULL
         AND request_digest IS NOT NULL
         AND idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}
);
CREATE UNIQUE INDEX uq_fault_alert_action_request
  ON app.fault_alert_actions(actor_id,idempotency_key)
  WHERE actor_id IS NOT NULL;
CREATE INDEX ix_fault_alert_actions_history
  ON app.fault_alert_actions(alert_id,created_at,id);

CREATE FUNCTION app.protect_fault_alert_history() RETURNS trigger LANGUAGE plpgsql AS $fault_alert_history_guard$
BEGIN
  RAISE EXCEPTION 'Fault alert snapshots and actions are append-only';
END $fault_alert_history_guard$;
CREATE TRIGGER fault_alert_snapshot_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alert_snapshots
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert_history();
CREATE TRIGGER fault_alert_action_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alert_actions
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert_history();

CREATE FUNCTION app.protect_fault_alert() RETURNS trigger LANGUAGE plpgsql AS $fault_alert_guard$
BEGIN
  IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Fault alerts are retained as decision history'; END IF;
  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.alert_no IS DISTINCT FROM OLD.alert_no
     OR NEW.deduplication_key IS DISTINCT FROM OLD.deduplication_key
     OR NEW.target_type IS DISTINCT FROM OLD.target_type
     OR NEW.target_id IS DISTINCT FROM OLD.target_id
     OR NEW.target_region_id IS DISTINCT FROM OLD.target_region_id
     OR NEW.facility_category_id IS DISTINCT FROM OLD.facility_category_id
     OR NEW.fault_category_id IS DISTINCT FROM OLD.fault_category_id
     OR NEW.alert_type IS DISTINCT FROM OLD.alert_type
     OR NEW.rule_version_id IS DISTINCT FROM OLD.rule_version_id
     OR NEW.previous_alert_id IS DISTINCT FROM OLD.previous_alert_id
     OR NEW.first_triggered_at IS DISTINCT FROM OLD.first_triggered_at
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Fault alert identity and origin fields are immutable';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT (
      (OLD.status='PENDING_CONFIRMATION' AND NEW.status IN ('CONFIRMED','IGNORED'))
      OR (OLD.status='CONFIRMED' AND NEW.status IN ('PROCESSING','RESOLVED'))
      OR (OLD.status='PROCESSING' AND NEW.status='RESOLVED')
    ) OR NOT EXISTS(
      SELECT 1 FROM app.fault_alert_actions a
      WHERE a.alert_id=OLD.id AND a.from_status=OLD.status AND a.to_status=NEW.status
        AND length(btrim(a.reason))>0
    ) THEN
      RAISE EXCEPTION 'Invalid alert state transition or missing append-only action';
    END IF;
  END IF;
  IF NEW.updated_at<OLD.updated_at OR NEW.occurrence_count<OLD.occurrence_count
     OR NEW.consecutive_below_threshold_runs<0 THEN
    RAISE EXCEPTION 'Invalid alert refresh metadata';
  END IF;
  RETURN NEW;
END $fault_alert_guard$;
CREATE TRIGGER fault_alert_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alerts
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert();

-- D7 notifications are system-category inbox records linked to the alert, not to a work order.
DO $$
DECLARE c RECORD;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid='app.user_notifications'::regclass AND contype='c'
      AND (pg_get_constraintdef(oid) ILIKE '%category_code%'
        OR pg_get_constraintdef(oid) ILIKE '%notification_code%'
        OR pg_get_constraintdef(oid) ILIKE '%resource_type%')
  LOOP
    EXECUTE format('ALTER TABLE app.user_notifications DROP CONSTRAINT %I',c.conname);
  END LOOP;
END $$;
ALTER TABLE app.user_notifications
  ADD CONSTRAINT ck_user_notifications_category_d7
    CHECK(category_code IN ('WORK_ORDER_PROGRESS','SYSTEM')),
  ADD CONSTRAINT ck_user_notifications_code_d7
    CHECK(notification_code IN (
      'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
      'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD',
      'FAULT_ALERT_CREATED','FAULT_ALERT_ESCALATED','FAULT_ALERT_REVIEW_REQUIRED'
    )),
  ADD CONSTRAINT ck_user_notifications_resource_d7
    CHECK(resource_type IN ('WORK_ORDER','WORK_ORDER_ASSIGNMENT','FAULT_ALERT'));

-- Runtime receives only the minimum permissions needed by the prediction and alert services.
REVOKE INSERT,UPDATE,DELETE ON app.prediction_rule_versions FROM app_runtime;
GRANT SELECT,INSERT(version_no,name,description,rule_config,created_by,reason)
  ON app.prediction_rule_versions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_rule_version_seq,app.prediction_rule_versions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_rule_activations FROM app_runtime;
GRANT SELECT,INSERT(rule_version_id,activated_by,reason)
  ON app.prediction_rule_activations TO app_runtime;
GRANT UPDATE(deactivated_by,deactivated_at,deactivation_reason)
  ON app.prediction_rule_activations TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_rule_activations_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_runs FROM app_runtime;
GRANT SELECT,INSERT(run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
  scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
  idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation)
  ON app.prediction_runs TO app_runtime;
GRANT UPDATE(status,started_at,finished_at,total_sample_count,processed_count,excluded_count,elapsed_ms,error_summary)
  ON app.prediction_runs TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_run_number_seq,app.prediction_runs_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_snapshots FROM app_runtime;
GRANT SELECT,INSERT(run_id,snapshot_type,target_facility_id,target_region_id,facility_category_id,
  period_type,period_start,period_end,data_cutoff_at,sample_count,observation_days,features,
  feature_scores,weights,missing_features,risk_score,risk_level,data_quality_status,
  forecast_value,previous_period_value,mae,baseline_mae,actual_periods,forecast_details,
  rule_version_id,is_simulation)
  ON app.prediction_snapshots TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_snapshots_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alerts FROM app_runtime;
GRANT SELECT,INSERT(alert_no,deduplication_key,target_type,target_id,target_region_id,
  facility_category_id,fault_category_id,alert_type,status,risk_score,risk_level,
  trigger_details,rule_version_id,latest_snapshot_id,last_prediction_run_id,previous_alert_id,
  first_triggered_at,last_triggered_at,occurrence_count,consecutive_below_threshold_runs)
  ON app.fault_alerts TO app_runtime;
GRANT UPDATE(status,risk_score,risk_level,trigger_details,latest_snapshot_id,last_prediction_run_id,
  last_triggered_at,occurrence_count,consecutive_below_threshold_runs,resolved_at,ignored_at,updated_at)
  ON app.fault_alerts TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_number_seq,app.fault_alerts_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alert_snapshots FROM app_runtime;
GRANT SELECT,INSERT(alert_id,run_id,prediction_snapshot_id,risk_score,risk_level,trigger_details)
  ON app.fault_alert_snapshots TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_snapshots_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alert_actions FROM app_runtime;
GRANT SELECT,INSERT(alert_id,action_type,from_status,to_status,reason,action_note,actor_id,idempotency_key,request_digest)
  ON app.fault_alert_actions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_actions_id_seq TO app_runtime;

CREATE INDEX ix_work_orders_prediction_source
  ON app.work_orders(region_id_snapshot,created_at,facility_category_id,fault_category_id)
  WHERE status<>'CANCELLED';
CREATE INDEX ix_work_orders_prediction_facility
  ON app.work_orders(facility_id,created_at,fault_category_id)
  WHERE status<>'CANCELLED';
CREATE INDEX ix_repair_rounds_prediction
  ON app.work_order_repair_rounds(work_order_id,started_at,status);
CREATE INDEX ix_acceptance_decisions_prediction
  ON app.work_order_acceptance_decisions(work_order_id,decided_at,decision);

COMMENT ON TABLE app.prediction_rule_versions IS
  'Immutable versioned prediction configuration. Activation history is stored separately.';
COMMENT ON TABLE app.prediction_runs IS
  'Idempotent prediction batches with scope, cutoff, sample counts, algorithm/rule version and outcome.';
COMMENT ON TABLE app.prediction_snapshots IS
  'Append-only explainable facility risk and region forecast snapshots; scores are not probabilities.';
COMMENT ON TABLE app.fault_alerts IS
  'Auditable alert lifecycle; one open alert per deduplication key, never auto-closes on score decrease.';
COMMENT ON TABLE app.fault_alert_actions IS
  'Append-only human and system alert actions; human terminal actions require a reason.';

         AND request_digest ~ '^[0-9a-f]{64}
);
CREATE UNIQUE INDEX uq_fault_alert_action_request
  ON app.fault_alert_actions(actor_id,idempotency_key)
  WHERE actor_id IS NOT NULL;
CREATE INDEX ix_fault_alert_actions_history
  ON app.fault_alert_actions(alert_id,created_at,id);

CREATE FUNCTION app.protect_fault_alert_history() RETURNS trigger LANGUAGE plpgsql AS $fault_alert_history_guard$
BEGIN
  RAISE EXCEPTION 'Fault alert snapshots and actions are append-only';
END $fault_alert_history_guard$;
CREATE TRIGGER fault_alert_snapshot_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alert_snapshots
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert_history();
CREATE TRIGGER fault_alert_action_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alert_actions
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert_history();

CREATE FUNCTION app.protect_fault_alert() RETURNS trigger LANGUAGE plpgsql AS $fault_alert_guard$
BEGIN
  IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Fault alerts are retained as decision history'; END IF;
  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.alert_no IS DISTINCT FROM OLD.alert_no
     OR NEW.deduplication_key IS DISTINCT FROM OLD.deduplication_key
     OR NEW.target_type IS DISTINCT FROM OLD.target_type
     OR NEW.target_id IS DISTINCT FROM OLD.target_id
     OR NEW.target_region_id IS DISTINCT FROM OLD.target_region_id
     OR NEW.facility_category_id IS DISTINCT FROM OLD.facility_category_id
     OR NEW.fault_category_id IS DISTINCT FROM OLD.fault_category_id
     OR NEW.alert_type IS DISTINCT FROM OLD.alert_type
     OR NEW.rule_version_id IS DISTINCT FROM OLD.rule_version_id
     OR NEW.previous_alert_id IS DISTINCT FROM OLD.previous_alert_id
     OR NEW.first_triggered_at IS DISTINCT FROM OLD.first_triggered_at
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Fault alert identity and origin fields are immutable';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT (
      (OLD.status='PENDING_CONFIRMATION' AND NEW.status IN ('CONFIRMED','IGNORED'))
      OR (OLD.status='CONFIRMED' AND NEW.status IN ('PROCESSING','RESOLVED'))
      OR (OLD.status='PROCESSING' AND NEW.status='RESOLVED')
    ) OR NOT EXISTS(
      SELECT 1 FROM app.fault_alert_actions a
      WHERE a.alert_id=OLD.id AND a.from_status=OLD.status AND a.to_status=NEW.status
        AND length(btrim(a.reason))>0
    ) THEN
      RAISE EXCEPTION 'Invalid alert state transition or missing append-only action';
    END IF;
  END IF;
  IF NEW.updated_at<OLD.updated_at OR NEW.occurrence_count<OLD.occurrence_count
     OR NEW.consecutive_below_threshold_runs<0 THEN
    RAISE EXCEPTION 'Invalid alert refresh metadata';
  END IF;
  RETURN NEW;
END $fault_alert_guard$;
CREATE TRIGGER fault_alert_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alerts
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert();

-- D7 notifications are system-category inbox records linked to the alert, not to a work order.
DO $$
DECLARE c RECORD;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid='app.user_notifications'::regclass AND contype='c'
      AND (pg_get_constraintdef(oid) ILIKE '%category_code%'
        OR pg_get_constraintdef(oid) ILIKE '%notification_code%'
        OR pg_get_constraintdef(oid) ILIKE '%resource_type%')
  LOOP
    EXECUTE format('ALTER TABLE app.user_notifications DROP CONSTRAINT %I',c.conname);
  END LOOP;
END $$;
ALTER TABLE app.user_notifications
  ADD CONSTRAINT ck_user_notifications_category_d7
    CHECK(category_code IN ('WORK_ORDER_PROGRESS','SYSTEM')),
  ADD CONSTRAINT ck_user_notifications_code_d7
    CHECK(notification_code IN (
      'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
      'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD',
      'FAULT_ALERT_CREATED','FAULT_ALERT_ESCALATED','FAULT_ALERT_REVIEW_REQUIRED'
    )),
  ADD CONSTRAINT ck_user_notifications_resource_d7
    CHECK(resource_type IN ('WORK_ORDER','WORK_ORDER_ASSIGNMENT','FAULT_ALERT'));

-- Runtime receives only the minimum permissions needed by the prediction and alert services.
REVOKE INSERT,UPDATE,DELETE ON app.prediction_rule_versions FROM app_runtime;
GRANT SELECT,INSERT(version_no,name,description,rule_config,created_by,reason)
  ON app.prediction_rule_versions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_rule_version_seq,app.prediction_rule_versions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_rule_activations FROM app_runtime;
GRANT SELECT,INSERT(rule_version_id,activated_by,reason)
  ON app.prediction_rule_activations TO app_runtime;
GRANT UPDATE(deactivated_by,deactivated_at,deactivation_reason)
  ON app.prediction_rule_activations TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_rule_activations_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_runs FROM app_runtime;
GRANT SELECT,INSERT(run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
  scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
  idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation)
  ON app.prediction_runs TO app_runtime;
GRANT UPDATE(status,started_at,finished_at,total_sample_count,processed_count,excluded_count,elapsed_ms,error_summary)
  ON app.prediction_runs TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_run_number_seq,app.prediction_runs_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_snapshots FROM app_runtime;
GRANT SELECT,INSERT(run_id,snapshot_type,target_facility_id,target_region_id,facility_category_id,
  period_type,period_start,period_end,data_cutoff_at,sample_count,observation_days,features,
  feature_scores,weights,missing_features,risk_score,risk_level,data_quality_status,
  forecast_value,previous_period_value,mae,baseline_mae,actual_periods,forecast_details,
  rule_version_id,is_simulation)
  ON app.prediction_snapshots TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_snapshots_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alerts FROM app_runtime;
GRANT SELECT,INSERT(alert_no,deduplication_key,target_type,target_id,target_region_id,
  facility_category_id,fault_category_id,alert_type,status,risk_score,risk_level,
  trigger_details,rule_version_id,latest_snapshot_id,last_prediction_run_id,previous_alert_id,
  first_triggered_at,last_triggered_at,occurrence_count,consecutive_below_threshold_runs)
  ON app.fault_alerts TO app_runtime;
GRANT UPDATE(status,risk_score,risk_level,trigger_details,latest_snapshot_id,last_prediction_run_id,
  last_triggered_at,occurrence_count,consecutive_below_threshold_runs,resolved_at,ignored_at,updated_at)
  ON app.fault_alerts TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_number_seq,app.fault_alerts_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alert_snapshots FROM app_runtime;
GRANT SELECT,INSERT(alert_id,run_id,prediction_snapshot_id,risk_score,risk_level,trigger_details)
  ON app.fault_alert_snapshots TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_snapshots_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alert_actions FROM app_runtime;
GRANT SELECT,INSERT(alert_id,action_type,from_status,to_status,reason,action_note,actor_id,idempotency_key,request_digest)
  ON app.fault_alert_actions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_actions_id_seq TO app_runtime;

CREATE INDEX ix_work_orders_prediction_source
  ON app.work_orders(region_id_snapshot,created_at,facility_category_id,fault_category_id)
  WHERE status<>'CANCELLED';
CREATE INDEX ix_work_orders_prediction_facility
  ON app.work_orders(facility_id,created_at,fault_category_id)
  WHERE status<>'CANCELLED';
CREATE INDEX ix_repair_rounds_prediction
  ON app.work_order_repair_rounds(work_order_id,started_at,status);
CREATE INDEX ix_acceptance_decisions_prediction
  ON app.work_order_acceptance_decisions(work_order_id,decided_at,decision);

COMMENT ON TABLE app.prediction_rule_versions IS
  'Immutable versioned prediction configuration. Activation history is stored separately.';
COMMENT ON TABLE app.prediction_runs IS
  'Idempotent prediction batches with scope, cutoff, sample counts, algorithm/rule version and outcome.';
COMMENT ON TABLE app.prediction_snapshots IS
  'Append-only explainable facility risk and region forecast snapshots; scores are not probabilities.';
COMMENT ON TABLE app.fault_alerts IS
  'Auditable alert lifecycle; one open alert per deduplication key, never auto-closes on score decrease.';
COMMENT ON TABLE app.fault_alert_actions IS
  'Append-only human and system alert actions; human terminal actions require a reason.';
))
);
CREATE UNIQUE INDEX uq_fault_alert_action_request
  ON app.fault_alert_actions(actor_id,idempotency_key)
  WHERE actor_id IS NOT NULL;
CREATE INDEX ix_fault_alert_actions_history
  ON app.fault_alert_actions(alert_id,created_at,id);

CREATE FUNCTION app.protect_fault_alert_history() RETURNS trigger LANGUAGE plpgsql AS $fault_alert_history_guard$
BEGIN
  RAISE EXCEPTION 'Fault alert snapshots and actions are append-only';
END $fault_alert_history_guard$;
CREATE TRIGGER fault_alert_snapshot_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alert_snapshots
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert_history();
CREATE TRIGGER fault_alert_action_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alert_actions
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert_history();

CREATE FUNCTION app.protect_fault_alert() RETURNS trigger LANGUAGE plpgsql AS $fault_alert_guard$
BEGIN
  IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Fault alerts are retained as decision history'; END IF;
  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.alert_no IS DISTINCT FROM OLD.alert_no
     OR NEW.deduplication_key IS DISTINCT FROM OLD.deduplication_key
     OR NEW.target_type IS DISTINCT FROM OLD.target_type
     OR NEW.target_id IS DISTINCT FROM OLD.target_id
     OR NEW.target_region_id IS DISTINCT FROM OLD.target_region_id
     OR NEW.facility_category_id IS DISTINCT FROM OLD.facility_category_id
     OR NEW.fault_category_id IS DISTINCT FROM OLD.fault_category_id
     OR NEW.alert_type IS DISTINCT FROM OLD.alert_type
     OR NEW.rule_version_id IS DISTINCT FROM OLD.rule_version_id
     OR NEW.previous_alert_id IS DISTINCT FROM OLD.previous_alert_id
     OR NEW.first_triggered_at IS DISTINCT FROM OLD.first_triggered_at
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Fault alert identity and origin fields are immutable';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT (
      (OLD.status='PENDING_CONFIRMATION' AND NEW.status IN ('CONFIRMED','IGNORED'))
      OR (OLD.status='CONFIRMED' AND NEW.status IN ('PROCESSING','RESOLVED'))
      OR (OLD.status='PROCESSING' AND NEW.status='RESOLVED')
    ) OR NOT EXISTS(
      SELECT 1 FROM app.fault_alert_actions a
      WHERE a.alert_id=OLD.id AND a.from_status=OLD.status AND a.to_status=NEW.status
        AND length(btrim(a.reason))>0
    ) THEN
      RAISE EXCEPTION 'Invalid alert state transition or missing append-only action';
    END IF;
  END IF;
  IF NEW.updated_at<OLD.updated_at OR NEW.occurrence_count<OLD.occurrence_count
     OR NEW.consecutive_below_threshold_runs<0 THEN
    RAISE EXCEPTION 'Invalid alert refresh metadata';
  END IF;
  RETURN NEW;
END $fault_alert_guard$;
CREATE TRIGGER fault_alert_update_guard
  BEFORE UPDATE OR DELETE ON app.fault_alerts
  FOR EACH ROW EXECUTE FUNCTION app.protect_fault_alert();

-- D7 notifications are system-category inbox records linked to the alert, not to a work order.
DO $$
DECLARE c RECORD;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
    WHERE conrelid='app.user_notifications'::regclass AND contype='c'
      AND (pg_get_constraintdef(oid) ILIKE '%category_code%'
        OR pg_get_constraintdef(oid) ILIKE '%notification_code%'
        OR pg_get_constraintdef(oid) ILIKE '%resource_type%')
  LOOP
    EXECUTE format('ALTER TABLE app.user_notifications DROP CONSTRAINT %I',c.conname);
  END LOOP;
END $$;
ALTER TABLE app.user_notifications
  ADD CONSTRAINT ck_user_notifications_category_d7
    CHECK(category_code IN ('WORK_ORDER_PROGRESS','SYSTEM')),
  ADD CONSTRAINT ck_user_notifications_code_d7
    CHECK(notification_code IN (
      'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
      'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD',
      'FAULT_ALERT_CREATED','FAULT_ALERT_ESCALATED','FAULT_ALERT_REVIEW_REQUIRED'
    )),
  ADD CONSTRAINT ck_user_notifications_resource_d7
    CHECK(resource_type IN ('WORK_ORDER','WORK_ORDER_ASSIGNMENT','FAULT_ALERT'));

-- Runtime receives only the minimum permissions needed by the prediction and alert services.
REVOKE INSERT,UPDATE,DELETE ON app.prediction_rule_versions FROM app_runtime;
GRANT SELECT,INSERT(version_no,name,description,rule_config,created_by,reason)
  ON app.prediction_rule_versions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_rule_version_seq,app.prediction_rule_versions_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_rule_activations FROM app_runtime;
GRANT SELECT,INSERT(rule_version_id,activated_by,reason)
  ON app.prediction_rule_activations TO app_runtime;
GRANT UPDATE(deactivated_by,deactivated_at,deactivation_reason)
  ON app.prediction_rule_activations TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_rule_activations_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_runs FROM app_runtime;
GRANT SELECT,INSERT(run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
  scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
  idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation)
  ON app.prediction_runs TO app_runtime;
GRANT UPDATE(status,started_at,finished_at,total_sample_count,processed_count,excluded_count,elapsed_ms,error_summary)
  ON app.prediction_runs TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_run_number_seq,app.prediction_runs_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.prediction_snapshots FROM app_runtime;
GRANT SELECT,INSERT(run_id,snapshot_type,target_facility_id,target_region_id,facility_category_id,
  period_type,period_start,period_end,data_cutoff_at,sample_count,observation_days,features,
  feature_scores,weights,missing_features,risk_score,risk_level,data_quality_status,
  forecast_value,previous_period_value,mae,baseline_mae,actual_periods,forecast_details,
  rule_version_id,is_simulation)
  ON app.prediction_snapshots TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.prediction_snapshots_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alerts FROM app_runtime;
GRANT SELECT,INSERT(alert_no,deduplication_key,target_type,target_id,target_region_id,
  facility_category_id,fault_category_id,alert_type,status,risk_score,risk_level,
  trigger_details,rule_version_id,latest_snapshot_id,last_prediction_run_id,previous_alert_id,
  first_triggered_at,last_triggered_at,occurrence_count,consecutive_below_threshold_runs)
  ON app.fault_alerts TO app_runtime;
GRANT UPDATE(status,risk_score,risk_level,trigger_details,latest_snapshot_id,last_prediction_run_id,
  last_triggered_at,occurrence_count,consecutive_below_threshold_runs,resolved_at,ignored_at,updated_at)
  ON app.fault_alerts TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_number_seq,app.fault_alerts_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alert_snapshots FROM app_runtime;
GRANT SELECT,INSERT(alert_id,run_id,prediction_snapshot_id,risk_score,risk_level,trigger_details)
  ON app.fault_alert_snapshots TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_snapshots_id_seq TO app_runtime;

REVOKE INSERT,UPDATE,DELETE ON app.fault_alert_actions FROM app_runtime;
GRANT SELECT,INSERT(alert_id,action_type,from_status,to_status,reason,action_note,actor_id,idempotency_key,request_digest)
  ON app.fault_alert_actions TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_alert_actions_id_seq TO app_runtime;

CREATE INDEX ix_work_orders_prediction_source
  ON app.work_orders(region_id_snapshot,created_at,facility_category_id,fault_category_id)
  WHERE status<>'CANCELLED';
CREATE INDEX ix_work_orders_prediction_facility
  ON app.work_orders(facility_id,created_at,fault_category_id)
  WHERE status<>'CANCELLED';
CREATE INDEX ix_repair_rounds_prediction
  ON app.work_order_repair_rounds(work_order_id,started_at,status);
CREATE INDEX ix_acceptance_decisions_prediction
  ON app.work_order_acceptance_decisions(work_order_id,decided_at,decision);

COMMENT ON TABLE app.prediction_rule_versions IS
  'Immutable versioned prediction configuration. Activation history is stored separately.';
COMMENT ON TABLE app.prediction_runs IS
  'Idempotent prediction batches with scope, cutoff, sample counts, algorithm/rule version and outcome.';
COMMENT ON TABLE app.prediction_snapshots IS
  'Append-only explainable facility risk and region forecast snapshots; scores are not probabilities.';
COMMENT ON TABLE app.fault_alerts IS
  'Auditable alert lifecycle; one open alert per deduplication key, never auto-closes on score decrease.';
COMMENT ON TABLE app.fault_alert_actions IS
  'Append-only human and system alert actions; human terminal actions require a reason.';
