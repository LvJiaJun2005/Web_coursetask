#!/usr/bin/env bash
# D7 alert integration: generation, deduplication, notification, lifecycle and review reminders.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D7_ALERTS_CI:-}" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_NAME" == campus_ops_db && "$DB_HOST" == localhost ]]
: "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD" "$DB_PASSWORD" "$MIGRATOR_USERNAME" "$MIGRATOR_PASSWORD"
work=$(mktemp -d)
cleanup() {
  local status=$?
  trap - EXIT
  if [[ "$status" -ne 0 && -f /tmp/backend.log ]]; then
    echo "=== Backend log tail after D7 alert integration failure ===" >&2
    tail -n 240 /tmp/backend.log >&2
  fi
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT
base="${BACKEND_BASE_URL:-http://localhost:$BACKEND_PORT}"
count=0

request() {
  local actor="$1" method="$2" path="$3" expected="$4"
  local body="${5:-}" version="${6:-}" key="${7:-}"
  local jar="$work/$actor.cookies" token status
  touch "$jar"
  local -a args=(-sS --max-time 90 -X "$method" -b "$jar" -c "$jar" -o "$work/response.json" -w '%{http_code}')
  if [[ "$method" != GET ]]; then
    token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
    args+=(-H "X-XSRF-TOKEN: $token")
  fi
  if [[ -n "$body" ]]; then args+=(-H 'Content-Type: application/json' --data "$body"); fi
  if [[ -n "$version" ]]; then args+=(-H "If-Match: \"$version\""); fi
  if [[ -n "$key" ]]; then args+=(-H "Idempotency-Key: $key"); fi
  status=$(curl "${args[@]}" "$base$path")
  if [[ "$status" != "$expected" ]]; then
    printf 'FAIL %s %s %s: expected %s, received %s; response=%s\n' "$actor" "$method" "$path" "$expected" "$status" "$(cat "$work/response.json")" >&2
    exit 1
  fi
  count=$((count+1))
}
check() {
  if ! jq -e "$@" "$work/response.json" >/dev/null; then
    printf 'FAIL JSON assertion: %s; response=%s\n' "$*" "$(cat "$work/response.json")" >&2
    exit 1
  fi
}
login() {
  local actor="$1" username="$2" password="$3"
  request "$actor" GET /api/auth/csrf 200
  request "$actor" POST /api/auth/login 200 "$(jq -nc --arg u "$username" --arg p "$password" '{username:$u,password:$p}')"
  check '.authenticated==true'
}
sql() {
  PGPASSWORD="$DB_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" -c "$1"
}
sql_migrator() {
  PGPASSWORD="$MIGRATOR_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U "$MIGRATOR_USERNAME" -d "$DB_NAME" -c "$1"
}
run_prediction() {
  local key="$1" run_id run_status
  request root POST /api/fault-predictions/runs 202 \
    '{"runType":"FACILITY_RISK","scopeType":"ALL","simulation":false}' "" "$key"
  run_id=$(jq -er '.data.id' "$work/response.json")
  for attempt in $(seq 1 90); do
    request root GET "/api/fault-predictions/runs/$run_id" 200
    run_status=$(jq -r '.data.status' "$work/response.json")
    [[ "$run_status" == "SUCCEEDED" || "$run_status" == "FAILED" ]] && break
    sleep 1
  done
  [[ "$run_status" == "SUCCEEDED" ]] || {
    echo "D7 alert fixture prediction run failed or timed out: $run_status" >&2
    cat "$work/response.json" >&2
    exit 1
  }
  printf '%s\n' "$run_id"
}


run_simulation_prediction() {
  local key="$1" run_id run_status body
  body=$(jq -nc --argjson region "$region_id" \
    '{runType:"FACILITY_RISK",scopeType:"REGION",regionId:$region,simulation:true}')
  request root POST /api/fault-predictions/runs 202 "$body" "" "$key"
  run_id=$(jq -er '.data.id' "$work/response.json")
  for attempt in $(seq 1 90); do
    request root GET "/api/fault-predictions/runs/$run_id" 200
    run_status=$(jq -r '.data.status' "$work/response.json")
    [[ "$run_status" == "SUCCEEDED" || "$run_status" == "FAILED" ]] && break
    sleep 1
  done
  [[ "$run_status" == "SUCCEEDED" ]] || {
    echo "D7 simulation prediction run failed or timed out: $run_status" >&2
    cat "$work/response.json" >&2
    exit 1
  }
  printf '%s\n' "$run_id"
}


run_region_prediction() {
  local key="$1" run_id run_status
  request root POST /api/fault-predictions/runs 202 \
    '{"runType":"REGION_FORECAST","scopeType":"ALL","simulation":false}' "" "$key"
  run_id=$(jq -er '.data.id' "$work/response.json")
  for attempt in $(seq 1 90); do
    request root GET "/api/fault-predictions/runs/$run_id" 200
    run_status=$(jq -r '.data.status' "$work/response.json")
    [[ "$run_status" == "SUCCEEDED" || "$run_status" == "FAILED" ]] && break
    sleep 1
  done
  [[ "$run_status" == "SUCCEEDED" ]] || {
    echo "D7 region forecast fixture run failed or timed out: $run_status" >&2
    cat "$work/response.json" >&2
    exit 1
  }
  printf '%s\n' "$run_id"
}


login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
facility_id=$(sql "SELECT id FROM app.facilities WHERE name='D6 GIS snapshot facility' AND status='ACTIVE' ORDER BY id DESC LIMIT 1")
acceptor_id=$(sql "SELECT id FROM app.users WHERE username='d6-gis-acceptor' AND role_code='ACCEPTOR' AND status='ACTIVE'")
[[ -n "$facility_id" && -n "$acceptor_id" ]] || {
  echo "D7 alert test requires the D6 GIS facility and acceptance-user fixtures." >&2
  exit 1
}
region_id=$(sql "SELECT region_id FROM app.facilities WHERE id=$facility_id")
facility_category_id=$(sql "SELECT category_id FROM app.facilities WHERE id=$facility_id")
regional_leaf_version=$(sql "SELECT v.id FROM app.region_fault_category_versions v JOIN app.region_fault_categories c ON c.id=v.category_id WHERE c.code='D23_REGION_LEAF' AND c.region_id=$region_id AND v.version=c.current_version")
existing_work_order_id=$(sql "SELECT id FROM app.work_orders WHERE facility_id=$facility_id AND status<>'CANCELLED' AND is_demo=FALSE ORDER BY created_at,id LIMIT 1")
[[ -n "$region_id" && -n "$facility_category_id" && -n "$regional_leaf_version" && -n "$existing_work_order_id" ]] || {
  echo "D7 alert test could not resolve the D6 repeat-fault fixture baseline." >&2
  exit 1
}

# The facility has been in service for more than the minimum observation window.
# This changes only the isolated CI fixture's creation timestamp; business history remains append-only.
sql_migrator "UPDATE app.facilities SET created_at=clock_timestamp()-interval '180 days' WHERE id=$facility_id"

# Create a second, separately reviewed work order for the same facility and fault category.
# The duplicate candidate is explicitly reviewed as a distinct new event.
login campus d2-public-CAMPUS_USER 'D2TestOnly-2026-Strong!'
observed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
report_body=$(jq -nc --argjson f "$facility_id" --argjson rv "$regional_leaf_version" --arg observed "$observed" \
  '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,
    observedAt:$observed,locationText:null,componentText:"D7 repeat-fault fixture",
    description:"D7 CI: independently reviewed repeat fault at the same facility and category"}')
request campus POST /api/fault-reports 201 "$report_body" "" d7-repeat-report-0001
report_id=$(jq -er '.data.id' "$work/response.json")
request root POST "/api/fault-reports/$report_id/reviews" 200 \
  '{"decision":"BEGIN_REVIEW","reason":"D7 CI: review the new fault report before creating a distinct work order."}' 0 d7-repeat-review-0001
request root GET "/api/fault-reports/$report_id/duplicate-candidates" 200
candidate_ids=$(jq -c '[.data[].workOrderId]' "$work/response.json")
work_order_body=$(jq -nc --argjson r "$report_id" --argjson a "$acceptor_id" --argjson c "$candidate_ids" \
  '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,
    reason:"D7 CI: evidence and review confirm this is a distinct new fault event, not a duplicate report.",
    reviewedCandidateIds:$c}')
request root POST /api/work-orders 201 "$work_order_body" 1 d7-repeat-work-order-0001
repeat_work_order_id=$(jq -er '.data.id' "$work/response.json")
fault_category_id=$(sql "SELECT fault_category_id FROM app.work_orders WHERE id=$repeat_work_order_id")
[[ -n "$fault_category_id" ]]

# P14: two reports may be linked to one work order, but prediction frequency counts the work order once.
additional_observed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
additional_report_body=$(jq -nc --argjson f "$facility_id" --argjson rv "$regional_leaf_version" --arg observed "$additional_observed" \
  '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,
    observedAt:$observed,locationText:null,componentText:"D7 same-work-order multi-report fixture",
    description:"D7 CI: a second public report linked to one existing work order must not become another fault event."}')
request campus POST /api/fault-reports 201 "$additional_report_body" "" d7-additional-report-0001
additional_report_id=$(jq -er '.data.id' "$work/response.json")
request root POST "/api/fault-reports/$additional_report_id/reviews" 200 \
  '{"decision":"BEGIN_REVIEW","reason":"D7 CI: review a second report before associating it with the existing work order."}' 0 d7-additional-review-0001
additional_link_body=$(jq -nc --argjson r "$additional_report_id" \
  '{reportId:$r,reason:"D7 CI: associate the second report with the same work order."}')
request root POST "/api/work-orders/$repeat_work_order_id/report-links" 201 "$additional_link_body" 1 d7-additional-report-link-0001
[[ "$(sql "SELECT count(*) FROM app.work_order_report_links WHERE work_order_id=$repeat_work_order_id AND status='ACTIVE'")" == "2" ]]
expected_repeat_event_count=$(sql "SELECT count(*) FROM app.work_orders WHERE facility_id=$facility_id AND fault_category_id=$fault_category_id AND status<>'CANCELLED' AND is_demo=FALSE AND created_at>=clock_timestamp()-interval '30 days'")
[[ "$expected_repeat_event_count" -ge 2 ]]

# First prediction must create a deduplicated FACILITY_REPEAT_FAULT alert and SYSTEM notification.
first_run_id=$(run_prediction d7-alert-facility-risk-0001)
request root GET "/api/fault-predictions/runs/$first_run_id/snapshots?limit=200" 200
check --argjson f "$facility_id" --argjson c "$fault_category_id" --argjson expected "$expected_repeat_event_count" \
  'any(.data[]; .facilityId==$f and .features.R.faultCategoryEventCounts[($c|tostring)]==$expected)'
request root GET "/api/fault-alerts?status=PENDING_CONFIRMATION&targetType=FACILITY&alertType=FACILITY_REPEAT_FAULT&regionId=$region_id&page=1&size=100" 200
alert_id=$(jq -er --argjson f "$facility_id" --argjson c "$fault_category_id" \
  '.data.items[] | select(.targetId==$f and .faultCategoryId==$c) | .id' "$work/response.json" | head -n1)
[[ -n "$alert_id" ]]
request root GET "/api/fault-alerts/$alert_id" 200
check --argjson f "$facility_id" --argjson c "$fault_category_id" \
  '.data.targetType=="FACILITY" and .data.targetId==$f and .data.faultCategoryId==$c and .data.alertType=="FACILITY_REPEAT_FAULT" and .data.status=="PENDING_CONFIRMATION"'
request root GET "/api/fault-alerts/$alert_id/actions" 200
check 'any(.data[];.actionType=="SYSTEM_TRIGGERED" and .fromStatus==null and .toStatus=="PENDING_CONFIRMATION")'
request root GET "/api/fault-alerts/$alert_id/snapshots" 200
check '.data|length>=1'
check --argjson id "$first_run_id" '.data[-1].runId==$id'

# P25: simulation evaluates the same repeated-fault feature but produces only preview candidates.
# It must not persist a live alert or send a real notification.
simulation_run_id=$(run_simulation_prediction d7-alert-facility-risk-simulation-0001)
request root GET "/api/fault-predictions/runs/$simulation_run_id/alert-previews" 200
check '.data.isSimulation==true and .data.persisted==false and .data.notificationsSent==false and .data.truncated==false'
check --argjson f "$facility_id" --argjson c "$fault_category_id" \
  'any(.data.items[];.alertType=="FACILITY_REPEAT_FAULT" and .targetId==$f and .faultCategoryId==$c and .riskLevel=="CRITICAL" and .isSimulation==true and .persisted==false and .notificationsSent==false)'
[[ "$(sql "SELECT count(*) FROM app.fault_alerts WHERE last_prediction_run_id=$simulation_run_id")" == "0" ]]
request root GET /api/notifications?unreadOnly=false\&page=1\&size=100 200
check --argjson id "$alert_id" 'any(.data.items[];.categoryCode=="SYSTEM" and .notificationCode=="FAULT_ALERT_CREATED" and .resourceType=="FAULT_ALERT" and .resourceId==$id)'
[[ "$(sql "SELECT count(*) FROM app.user_notifications WHERE recipient_user_id=(SELECT id FROM app.users WHERE username='$BOOTSTRAP_ADMIN_USERNAME') AND resource_type='FAULT_ALERT' AND resource_id=$alert_id AND notification_code='FAULT_ALERT_CREATED'")" -ge 1 ]]

# P05/P19: a second qualifying batch refreshes the same open alert instead of creating a duplicate.
dedup_run_id=$(run_prediction d7-alert-facility-risk-dedup-0001)
request root GET "/api/fault-alerts/$alert_id" 200
check --argjson id "$dedup_run_id" '.data.status=="PENDING_CONFIRMATION" and .data.occurrenceCount==2 and .data.lastPredictionRunId==$id'
request root GET "/api/fault-alerts/$alert_id/actions" 200
check 'any(.data[];.actionType=="SYSTEM_REFRESH" and .toStatus=="PENDING_CONFIRMATION")'
request root GET "/api/fault-alerts/$alert_id/snapshots" 200
check '.data|length>=2'
check --argjson id "$dedup_run_id" '.data[-1].runId==$id'

# Confirm -> processing -> resolve. Replays are idempotent; a reused key with a changed body conflicts.
confirm_body='{"actionType":"CONFIRM","reason":"CI reviewed the prediction evidence and confirmed the repeat-fault alert.","note":"First human confirmation."}'
request root POST "/api/fault-alerts/$alert_id/actions" 201 "$confirm_body" "" d7-alert-confirm-0001
check '.data.actionType=="CONFIRM" and .data.fromStatus=="PENDING_CONFIRMATION" and .data.toStatus=="CONFIRMED"'
confirm_action_id=$(jq -er '.data.id' "$work/response.json")
request root POST "/api/fault-alerts/$alert_id/actions" 200 "$confirm_body" "" d7-alert-confirm-0001
check --argjson id "$confirm_action_id" '.data.id==$id and .data.actionType=="CONFIRM" and .data.toStatus=="CONFIRMED"'
request root POST "/api/fault-alerts/$alert_id/actions" 409 \
  '{"actionType":"CONFIRM","reason":"A different body must not reuse the original idempotency key."}' "" d7-alert-confirm-0001
request root POST "/api/fault-alerts/$alert_id/actions" 201 \
  '{"actionType":"START_PROCESSING","reason":"The confirmed alert is assigned for investigation."}' "" d7-alert-process-0001
check '.data.actionType=="START_PROCESSING" and .data.fromStatus=="CONFIRMED" and .data.toStatus=="PROCESSING"'
request root POST "/api/fault-alerts/$alert_id/actions" 201 \
  '{"actionType":"RESOLVE","reason":"The underlying repeat-fault condition was inspected and addressed."}' "" d7-alert-resolve-0001
check '.data.actionType=="RESOLVE" and .data.fromStatus=="PROCESSING" and .data.toStatus=="RESOLVED"'
request root GET "/api/fault-alerts/$alert_id/actions" 200
check 'any(.data[];.actionType=="CONFIRM") and any(.data[];.actionType=="START_PROCESSING") and any(.data[];.actionType=="RESOLVE")'
[[ "$(sql "SELECT count(*) FROM app.fault_alert_actions WHERE alert_id=$alert_id AND actor_id=(SELECT id FROM app.users WHERE username='$BOOTSTRAP_ADMIN_USERNAME') AND idempotency_key='d7-alert-confirm-0001'")" == "1" ]]

# P21: terminal history is immutable; failed actions do not append records or erase actor/time evidence.
terminal_action_count=$(sql "SELECT count(*) FROM app.fault_alert_actions WHERE alert_id=$alert_id")
request root POST "/api/fault-alerts/$alert_id/actions" 400 \
  '{"actionType":"COMMENT","reason":" "}' "" d7-alert-empty-reason-0001
request root POST "/api/fault-alerts/$alert_id/actions" 409 \
  '{"actionType":"RESOLVE","reason":"Attempt to overwrite a resolved terminal alert."}' "" d7-alert-terminal-replay-0001
request root GET "/api/fault-alerts/$alert_id/actions" 200
check 'any(.data[];.actionType=="RESOLVE" and .actorId!=null and .actorName!=null and .createdAt!=null)'
[[ "$(sql "SELECT count(*) FROM app.fault_alert_actions WHERE alert_id=$alert_id")" == "$terminal_action_count" ]]
request root GET "/api/fault-alerts/$alert_id" 200
check '.data.status=="RESOLVED" and .data.resolvedAt!=null'

# A later qualifying run creates a new alert linked to the resolved alert; it never reopens old history.
second_run_id=$(run_prediction d7-alert-facility-risk-0002)
request root GET "/api/fault-alerts?status=PENDING_CONFIRMATION&targetType=FACILITY&alertType=FACILITY_REPEAT_FAULT&regionId=$region_id&page=1&size=100" 200
second_alert_id=$(jq -er --argjson f "$facility_id" --argjson c "$fault_category_id" --argjson old "$alert_id" \
  '.data.items[] | select(.targetId==$f and .faultCategoryId==$c and .previousAlertId==$old) | .id' "$work/response.json" | head -n1)
[[ -n "$second_alert_id" && "$second_alert_id" != "$alert_id" ]]

# P22: confirm the new alert before its evidence falls below threshold.
request root POST "/api/fault-alerts/$second_alert_id/actions" 201 \
  '{"actionType":"CONFIRM","reason":"CI confirms the new alert and keeps it under active administrator review."}' "" d7-alert-confirm-second-0001
check '.data.actionType=="CONFIRM" and .data.fromStatus=="PENDING_CONFIRMATION" and .data.toStatus=="CONFIRMED"'

# Exclude the second synthetic event from production prediction. Two consecutive below-threshold
# runs create a review action and notification, but must not auto-close the open alert.
priority_actor_id=$(sql "SELECT id FROM app.users WHERE username='$BOOTSTRAP_ADMIN_USERNAME'")
sql_migrator "BEGIN;
  INSERT INTO app.work_order_priority_changes(
    work_order_id,old_priority,new_priority,reason,actor_id,idempotency_key,request_digest
  )
  SELECT id,priority,'HIGH','D7 CI fixture: mark the second repeat-fault event as demonstration data.',
    $priority_actor_id,'d7-ci-priority-change-0001',repeat('a',64)
  FROM app.work_orders WHERE id=$repeat_work_order_id;
  INSERT INTO app.work_order_events(work_order_id,event_code,actor_id,details)
  VALUES($repeat_work_order_id,'PRIORITY_CHANGED',$priority_actor_id,
    '{\"from\":\"NORMAL\",\"to\":\"HIGH\",\"reason\":\"D7 CI demonstration fixture\"}'::jsonb);
  UPDATE app.work_orders
  SET priority='HIGH',is_demo=TRUE,row_version=row_version+1,updated_at=clock_timestamp()
  WHERE id=$repeat_work_order_id;
COMMIT;"
third_run_id=$(run_prediction d7-alert-facility-risk-0003)
request root GET "/api/fault-alerts/$second_alert_id" 200
check '.data.status=="CONFIRMED" and .data.consecutiveBelowThresholdRuns==1'
fourth_run_id=$(run_prediction d7-alert-facility-risk-0004)
request root GET "/api/fault-alerts/$second_alert_id" 200
check '.data.status=="CONFIRMED" and .data.consecutiveBelowThresholdRuns==2'
request root GET "/api/fault-alerts/$second_alert_id/actions" 200
check 'any(.data[];.actionType=="RESOLUTION_REVIEW_REQUIRED" and .toStatus=="CONFIRMED")'
request root GET /api/notifications?unreadOnly=false\&page=1\&size=100 200
check --argjson id "$second_alert_id" 'any(.data.items[];.notificationCode=="FAULT_ALERT_REVIEW_REQUIRED" and .resourceType=="FAULT_ALERT" and .resourceId==$id)'
# The confirmed alert remains open for explicit administrator review; it is not auto-closed.
request root GET "/api/fault-alerts/$second_alert_id" 200
check '.data.status=="CONFIRMED" and .data.consecutiveBelowThresholdRuns==2'

# Non-administrator roles cannot read the alert workbench or mutate alert state.
login technician ci-technician "$BOOTSTRAP_ADMIN_PASSWORD"
request technician GET /api/fault-alerts 403
request technician POST "/api/fault-alerts/$second_alert_id/actions" 403 \
  '{"actionType":"COMMENT","reason":"A technician must not manage alerts."}' "" d7-alert-technician-0001



# P04/P10: create a historical 1/2/3/4 event trend in the disposable CI database.
# Reports, work orders, initial links and audit events are created through the real APIs;
# only created_at is backdated under a temporarily disabled immutable-update guard.
root_id=$(sql "SELECT id FROM app.users WHERE username='$BOOTSTRAP_ADMIN_USERNAME' AND role_code='BUSINESS_ADMIN' AND status='ACTIVE' ORDER BY id LIMIT 1")
target_start_sql="date_trunc('month',clock_timestamp() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai'"
sql_migrator "UPDATE app.facilities
  SET created_at=($target_start_sql)-interval '8 months'
  WHERE id=$facility_id;
INSERT INTO app.facility_history(
  facility_id,version,region_id,action,snapshot,reason,actor_id,recorded_at
)
SELECT f.id,
  COALESCE((SELECT max(h.version)+1 FROM app.facility_history h WHERE h.facility_id=f.id),0),
  f.region_id,'D7_CI_HISTORICAL_BASELINE',
  jsonb_build_object('status','ACTIVE','categoryId',f.category_id,'name',f.name),
  'D7 CI synthetic region forecast history; isolated disposable database.',
  $root_id,($target_start_sql)-interval '8 months'
FROM app.facilities f WHERE f.id=$facility_id;
INSERT INTO app.facility_location_history(
  facility_id,region_id,point,verification,quality_issue,source,collected_at,
  accuracy_note,reason,actor_id,recorded_at
)
SELECT f.id,f.region_id,NULL,'MISSING',NULL,'D7 synthetic historical forecast fixture',
  NULL,'No coordinate required for regional count prediction.',
  'D7 CI synthetic regional forecast history; isolated disposable database.',
  $root_id,($target_start_sql)-interval '8 months'
FROM app.facilities f WHERE f.id=$facility_id;"

region_fixture_work_order_ids=()
for event_no in $(seq 1 10); do
  printf -v event_label '%02d' "$event_no"
  fixture_observed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  fixture_report_body=$(jq -nc --argjson f "$facility_id" --argjson rv "$regional_leaf_version" \
    --arg observed "$fixture_observed" --arg n "$event_label" \
    '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,
      observedAt:$observed,locationText:null,componentText:("D7 regional trend event "+$n),
      description:("D7 CI historical regional trend fixture event "+$n)}')
  request campus POST /api/fault-reports 201 "$fixture_report_body" "" "d7-region-report-$event_label"
  fixture_report_id=$(jq -er '.data.id' "$work/response.json")
  request root POST "/api/fault-reports/$fixture_report_id/reviews" 200 \
    '{"decision":"BEGIN_REVIEW","reason":"D7 CI: review a synthetic historical regional trend report."}' 0 "d7-region-review-$event_label"
  request root GET "/api/fault-reports/$fixture_report_id/duplicate-candidates" 200
  fixture_candidate_ids=$(jq -c '[.data[].workOrderId]' "$work/response.json")
  fixture_work_order_body=$(jq -nc --argjson r "$fixture_report_id" --argjson a "$acceptor_id" \
    --argjson c "$fixture_candidate_ids" --arg n "$event_label" \
    '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,
      reason:("D7 CI: create distinct historical trend event "+$n+" after reviewing duplicate candidates."),
      reviewedCandidateIds:$c}')
  request root POST /api/work-orders 201 "$fixture_work_order_body" 1 "d7-region-work-order-$event_label"
  region_fixture_work_order_ids+=("$(jq -er '.data.id' "$work/response.json")")
done
[[ "${#region_fixture_work_order_ids[@]}" == "10" ]]

month_offsets=(4 3 3 2 2 2 1 1 1 1)
event_indexes=(0 0 1 0 1 2 0 1 2 3)
fixture_order_values=""
for index in "${!region_fixture_work_order_ids[@]}"; do
  [[ -n "$fixture_order_values" ]] && fixture_order_values+=","
  fixture_order_values+="(${region_fixture_work_order_ids[$index]},${month_offsets[$index]},${event_indexes[$index]})"
done
sql_migrator "BEGIN;
  ALTER TABLE app.work_orders DISABLE TRIGGER work_order_update_guard;
  WITH target AS (SELECT $target_start_sql AS target_start),
  fixture(id,month_offset,event_index) AS (VALUES $fixture_order_values)
  UPDATE app.work_orders w
  SET created_at=target.target_start-(fixture.month_offset*interval '1 month')
      +interval '5 days'+(fixture.event_index*interval '1 hour')
  FROM target,fixture
  WHERE w.id=fixture.id;
  ALTER TABLE app.work_orders ENABLE TRIGGER work_order_update_guard;
COMMIT;"
region_fixture_ids_csv=$(IFS=,; printf '%s' "${region_fixture_work_order_ids[*]}")
[[ "$(sql "SELECT count(*) FROM app.work_orders WHERE id IN ($region_fixture_ids_csv) AND status<>'CANCELLED' AND is_demo=FALSE")" == "10" ]]

region_run_id=$(run_region_prediction d7-region-forecast-trend-0001)
request root GET "/api/fault-predictions/runs/$region_run_id/snapshots?limit=200" 200
check --argjson r "$region_id" \
  'any(.data[];.snapshotType=="REGION_FORECAST" and .regionId==$r and .dataQualityStatus=="SUFFICIENT" and .forecastDetails.trendAnomaly==true and .forecastDetails.regionHighRate==true and .forecastDetails.mae!=null and .forecastDetails.baselineMae!=null)'
request root GET "/api/fault-alerts?status=PENDING_CONFIRMATION&targetType=REGION&alertType=REGION_TREND_ANOMALY&regionId=$region_id&page=1&size=100" 200
trend_alert_id=$(jq -er --argjson r "$region_id" '.data.items[] | select(.targetId==$r) | .id' "$work/response.json" | head -n1)
[[ -n "$trend_alert_id" ]]
request root GET "/api/fault-alerts/$trend_alert_id" 200
check --argjson r "$region_id" \
  '.data.targetType=="REGION" and .data.targetId==$r and .data.alertType=="REGION_TREND_ANOMALY" and .data.status=="PENDING_CONFIRMATION" and .data.riskLevel=="HIGH" and .data.riskScore==null and .data.triggerDetails.scoreIsProbability==false and .data.triggerDetails.forecastDetails.trendAnomaly==true'
request root GET "/api/fault-alerts?status=PENDING_CONFIRMATION&targetType=REGION&alertType=REGION_HIGH_RATE&regionId=$region_id&page=1&size=100" 200
rate_alert_id=$(jq -er --argjson r "$region_id" '.data.items[] | select(.targetId==$r) | .id' "$work/response.json" | head -n1)
[[ -n "$rate_alert_id" ]]
request root GET "/api/fault-alerts/$rate_alert_id" 200
check --argjson r "$region_id" \
  '.data.targetType=="REGION" and .data.targetId==$r and .data.alertType=="REGION_HIGH_RATE" and .data.riskLevel=="MEDIUM" and .data.riskScore==null and .data.triggerDetails.forecastDetails.regionHighRate==true'

echo "D7 fault-alert integration passed: $count HTTP checks; simulation isolation, facility alert deduplication/lifecycle, and P04/P10 region trend/high-rate alert persistence verified (runs $first_run_id, $simulation_run_id, $dedup_run_id, $second_run_id, $third_run_id, $fourth_run_id, $region_run_id)."
