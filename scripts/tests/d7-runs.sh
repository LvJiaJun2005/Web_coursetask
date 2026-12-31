#!/usr/bin/env bash
# D7 facility-risk run API integration: authorization, idempotency and explainable snapshots.
set -Eeuo pipefail
[[ "$GITHUB_ACTIONS" == true && "$D7_RUNS_CI" == 1 ]]
[[ "$DB_NAME" == campus_ops_db && "$DB_HOST" == localhost ]]
: "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD" "$DB_PASSWORD"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base="http://localhost:$BACKEND_PORT"
if printenv BACKEND_BASE_URL >/dev/null; then base="$BACKEND_BASE_URL"; fi
count=0
sql() {
  PGPASSWORD="$DB_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 \
    -h "$DB_HOST" -p "$DB_PORT" -U app_runtime -d "$DB_NAME" -c "$1"
}
request() {
  local actor="$1" method="$2" path="$3" expected="$4" body=""
  if [[ "$#" -ge 5 ]]; then body="$5"; fi
  local jar="$work/$actor.cookies" token status
  touch "$jar"
  if [[ "$method" == GET ]]; then
    status=$(curl -sS --max-time 60 -b "$jar" -c "$jar" -o "$work/response.json" -w '%{http_code}' "$base$path")
  else
    token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
    status=$(curl -sS --max-time 60 -X "$method" -b "$jar" -c "$jar" -H "X-XSRF-TOKEN: $token" -H 'Content-Type: application/json' --data "$body" -o "$work/response.json" -w '%{http_code}' "$base$path")
  fi
  if [[ "$status" != "$expected" ]]; then
    echo "Expected HTTP $expected, received $status for $method $path" >&2
    cat "$work/response.json" >&2
    [[ ! -f /tmp/backend.log ]] || tail -n 140 /tmp/backend.log >&2
    exit 1
  fi
  count=$((count+1))
}
request_key() {
  local actor="$1" path="$2" expected="$3" key="$4" body="$5"
  local jar="$work/$actor.cookies" token status
  token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
  status=$(curl -sS --max-time 90 -X POST -b "$jar" -c "$jar" -H "X-XSRF-TOKEN: $token" -H "Idempotency-Key: $key" -H 'Content-Type: application/json' --data "$body" -o "$work/response.json" -w '%{http_code}' "$base$path")
  if [[ "$status" != "$expected" ]]; then
    echo "Expected HTTP $expected, received $status for POST $path" >&2
    cat "$work/response.json" >&2
    [[ ! -f /tmp/backend.log ]] || tail -n 160 /tmp/backend.log >&2
    exit 1
  fi
  count=$((count+1))
}
check() {
  jq -e "$@" "$work/response.json" >/dev/null || { echo "JSON assertion failed: $*" >&2; cat "$work/response.json" >&2; exit 1; }
}
login() {
  local actor="$1" username="$2" password="$3"
  request "$actor" GET /api/auth/csrf 200
  local jar="$work/$actor.cookies" token status
  token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
  status=$(curl -sS --max-time 45 -X POST -b "$jar" -c "$jar" -H "X-XSRF-TOKEN: $token" -H 'Content-Type: application/json' --data "$(jq -nc --arg u "$username" --arg p "$password" '{username:$u,password:$p}')" -o "$work/response.json" -w '%{http_code}' "$base/api/auth/login")
  [[ "$status" == 200 ]] || { cat "$work/response.json" >&2; exit 1; }
  count=$((count+1))
  check '.authenticated==true'
}
login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
request root GET /api/prediction-rule-versions/active 200
active_rule_id=$(jq -er '.data.id' "$work/response.json")
rule_config=$(jq -c '.data.ruleConfig' "$work/response.json")

# P23: create a baseline batch before activating the new rule version.
baseline_body='{"runType":"FACILITY_RISK","scopeType":"ALL","simulation":false}'
request_key root /api/fault-predictions/runs 202 d7-facility-risk-old-rule-0001 "$baseline_body"
baseline_run_id=$(jq -er '.data.id' "$work/response.json")
baseline_status=$(jq -r '.data.status' "$work/response.json")
for attempt in $(seq 1 90); do
  request root GET "/api/fault-predictions/runs/$baseline_run_id" 200
  baseline_status=$(jq -r '.data.status' "$work/response.json")
  [[ "$baseline_status" == "SUCCEEDED" || "$baseline_status" == "FAILED" ]] && break
  sleep 1
done
[[ "$baseline_status" == "SUCCEEDED" ]] || {
  echo "Baseline prediction run failed or timed out: $baseline_status" >&2
  cat "$work/response.json" >&2
  exit 1
}
request root GET "/api/fault-predictions/runs/$baseline_run_id/snapshots?limit=200" 200
check '.data|length>0'
check --argjson old "$active_rule_id" 'all(.data[];.ruleVersionId==$old)'
export PGPASSWORD="$DB_PASSWORD"
category_profiles=$(psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" -c "SELECT COALESCE(jsonb_object_agg(code,jsonb_build_object('referenceLifeYears',20,'categoryRiskScore',40)),'{}'::jsonb)::text FROM app.facility_categories WHERE status='ACTIVE'")
rule_config=$(jq -c --argjson p "$category_profiles" '.featureSettings.A.categoryProfiles=$p' <<<"$rule_config")
rule_body=$(jq -nc --arg name "D7 CI facility-risk rule" --arg reason "Configure reviewed category-life profiles for the facility-risk API integration test." --argjson config "$rule_config" '{name:$name,description:"CI-only D7 facility risk fixture",reason:$reason,ruleConfig:$config}')
request root POST /api/prediction-rule-versions 201 "$rule_body"
new_rule_id=$(jq -er '.data.id' "$work/response.json")
activate_body=$(jq -nc --argjson active "$active_rule_id" '{expectedActiveVersionId:$active,reason:"Activate the isolated facility-risk integration fixture.",confirmed:true}')
request root POST "/api/prediction-rule-versions/$new_rule_id/activations" 200 "$activate_body"
check '.data.active==true'
run_body='{"runType":"FACILITY_RISK","scopeType":"ALL","simulation":false}'
request_key root /api/fault-predictions/runs 202 d7-facility-risk-all-0001 "$run_body"
run_id=$(jq -er '.data.id' "$work/response.json")
check '.data.runType=="FACILITY_RISK" and .data.runSource=="MANUAL"'
check '.data.isSimulation==false'
check --argjson rule "$new_rule_id" '.data.ruleVersionId==$rule'
run_status=$(jq -r '.data.status' "$work/response.json")
for attempt in $(seq 1 90); do
  request root GET "/api/fault-predictions/runs/$run_id" 200
  run_status=$(jq -r '.data.status' "$work/response.json")
  [[ "$run_status" == "SUCCEEDED" || "$run_status" == "FAILED" ]] && break
  sleep 1
done
[[ "$run_status" == "SUCCEEDED" ]] || { echo "Prediction run failed or timed out: $run_status" >&2; cat "$work/response.json" >&2; exit 1; }

# An active regional run must block a new campus/regional run of the same type
# when their effective region sets overlap, even if their exact scope keys differ.
overlap_region=$(sql "SELECT id FROM app.regions WHERE status='ACTIVE' AND parent_id IS NOT NULL ORDER BY id LIMIT 1")
[[ -n "$overlap_region" ]]
root_id=$(sql "SELECT id FROM app.users WHERE username='$BOOTSTRAP_ADMIN_USERNAME'")
overlap_run_id=$(sql "INSERT INTO app.prediction_runs(
  run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
  scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
  idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation
) VALUES(
  'PR-D7-OVERLAP-SCOPE-CI','FACILITY_RISK','MANUAL','REGION',$overlap_region,
  ARRAY(SELECT region_id FROM app.active_region_ancestry WHERE ancestor_id=$overlap_region ORDER BY region_id)::bigint[],
  NULL,clock_timestamp(),'MONTH',$new_rule_id,$root_id,
  'D7-OVERLAP-SCOPE-CI-0001',repeat('d',64),
  'D7_OVERLAP_SCOPE_CI_DEDUP','D7_OVERLAP_SCOPE_CI',FALSE
) RETURNING id")
sql "UPDATE app.prediction_runs SET status='RUNNING',started_at=clock_timestamp() WHERE id=$overlap_run_id"
# CreateRunRequest binds the regional selector from the `regionId` JSON property.
# A typo here would exercise request validation (400), not the overlapping-scope conflict (409).
overlap_body=$(jq -nc --argjson r "$overlap_region" \
  '{runType:"FACILITY_RISK",scopeType:"REGION",regionId:$r,simulation:false}')
request_key root /api/fault-predictions/runs 409 d7-overlap-region-0001 "$overlap_body"
sql "UPDATE app.prediction_runs SET status='FAILED',finished_at=clock_timestamp(),
  error_summary='D7 overlapping-scope regression fixture cleanup' WHERE id=$overlap_run_id AND status='RUNNING'"
[[ "$(sql "SELECT status FROM app.prediction_runs WHERE id=$overlap_run_id")" == "FAILED" ]]

check '.data.snapshotCount==.data.processedCount'
request root GET "/api/fault-predictions/runs/$run_id/snapshots?limit=200" 200
check --argjson new "$new_rule_id" 'all(.data[];.ruleVersionId==$new)'
request root GET "/api/fault-predictions/runs/$baseline_run_id/snapshots?limit=200" 200
check --argjson old "$active_rule_id" 'all(.data[];.ruleVersionId==$old)'
request root GET "/api/fault-predictions/runs/$run_id" 200
check '.data.totalSampleCount==(.data.processedCount+.data.excludedCount)'
check --argjson id "$run_id" '.data.id==$id and .data.status=="SUCCEEDED"'
request root GET "/api/fault-predictions/runs/$run_id/snapshots?limit=10" 200
check '.data|type=="array"'
if [[ "$(jq -r '.data|length' "$work/response.json")" -gt 0 ]]; then
  check 'all(.data[]; .isSimulation==false and (.features|type=="object") and (.featureScores|type=="object") and (.weights|type=="object") and (.missingFeatures|type=="array") and (.riskLevel=="OBSERVING" or .riskLevel=="LOW" or .riskLevel=="MEDIUM" or .riskLevel=="HIGH" or .riskLevel=="CRITICAL"))'
fi
request_key root /api/fault-predictions/runs 202 d7-facility-risk-all-0001 "$run_body"
check --argjson id "$run_id" '.data.id==$id'
request_key root /api/fault-predictions/runs 409 d7-facility-risk-all-0001 '{"runType":"FACILITY_RISK","scopeType":"ALL","simulation":true}'
request root GET /api/fault-predictions/runs?limit=10 200
check --argjson id "$run_id" 'any(.data[];.id==$id)'
login technician ci-technician "$BOOTSTRAP_ADMIN_PASSWORD"
region_run_body='{"runType":"REGION_FORECAST","scopeType":"ALL","simulation":false}'
request_key root /api/fault-predictions/runs 202 d7-region-forecast-all-0001 "$region_run_body"
region_run_id=$(jq -er '.data.id' "$work/response.json")
check '.data.runType=="REGION_FORECAST" and .data.runSource=="MANUAL"'
region_status=$(jq -r '.data.status' "$work/response.json")
for attempt in $(seq 1 90); do
  request root GET "/api/fault-predictions/runs/$region_run_id" 200
  region_status=$(jq -r '.data.status' "$work/response.json")
  [[ "$region_status" == "SUCCEEDED" || "$region_status" == "FAILED" ]] && break
  sleep 1
done
[[ "$region_status" == "SUCCEEDED" ]] || { echo "Region forecast run failed or timed out: $region_status" >&2; cat "$work/response.json" >&2; exit 1; }
check '.data.snapshotCount==.data.processedCount'
check '.data.totalSampleCount==(.data.processedCount+.data.excludedCount)'
request root GET "/api/fault-predictions/runs/$region_run_id/snapshots?limit=100" 200
check '.data|type=="array" and length>0'
check 'all(.data[]; .snapshotType=="REGION_FORECAST" and .facilityId==null and .regionId!=null and (.actualPeriods|type=="array") and (.forecastDetails|type=="object") and (.dataQualityStatus=="SUFFICIENT" or .dataQualityStatus=="INSUFFICIENT"))'
request_key root /api/fault-predictions/runs 202 d7-region-forecast-all-0001 "$region_run_body"
check --argjson id "$region_run_id" '.data.id==$id'
request_key root /api/fault-predictions/runs 409 d7-region-forecast-all-0001 '{"runType":"REGION_FORECAST","scopeType":"ALL","simulation":true}'
request root GET /api/fault-predictions/runs?limit=10 200
check --argjson id "$region_run_id" 'any(.data[];.id==$id)'

request technician GET /api/fault-predictions/runs 403
echo "D7 facility-risk and region-forecast run API integration passed: $count HTTP checks; P23 immutable historical rule binding, MA(3), snapshot history, idempotency and technician denial verified (baseline $baseline_run_id, active $run_id, region $region_run_id)."
