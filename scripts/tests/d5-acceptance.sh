#!/usr/bin/env bash
# D5: real API and browser acceptance, rework, reassignment and independent termination approval.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D5_ACCEPTANCE_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${BOOTSTRAP_ADMIN_USERNAME:?}" "${BOOTSTRAP_ADMIN_PASSWORD:?}" "${DB_PASSWORD:?}" "${MIGRATOR_USERNAME:?}" "${MIGRATOR_PASSWORD:?}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base="${BACKEND_BASE_URL:-http://localhost:8080}"
acceptor_password='D2TestOnly-2026-Strong!'
technician_password='D4TestOnly-2026-Strong!'
fixture_password='D5TestOnly-2026-Strong!'
count=0

request() {
  local actor="$1" method="$2" path="$3" expected="$4" body="${5:-}" version="${6:-}" key="${7:-}"
  local jar="$work/$actor.cookies" token status
  touch "$jar"
  local -a args=(-sS --max-time 45 -X "$method" -b "$jar" -c "$jar" -o "$work/response.json" -w '%{http_code}')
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
    if [[ -f /tmp/backend.log ]]; then tail -n 180 /tmp/backend.log >&2; fi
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
assert_sql() {
  local expected="$1" description="$2" query="$3" actual
  actual="$(sql "$query")"
  if [[ "$actual" != "$expected" ]]; then
    printf 'FAIL: %s; expected=%s, actual=%s\n' "$description" "$expected" "$actual" >&2
    exit 1
  fi
}
uid() { jq -er '.data.id' "$work/response.json"; }
upload_attachment() {
  local actor="$1" round_id="$2" file="$3" purpose="$4" key="$5"
  local jar="$work/$actor.cookies" token status
  token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
  status=$(curl -sS --max-time 45 -X POST -b "$jar" -c "$jar" \
    -H "X-XSRF-TOKEN: $token" -H "Idempotency-Key: $key" \
    -F "evidenceType=$purpose" -F "file=@$file;type=image/png" \
    -o "$work/response.json" -w '%{http_code}' "$base/api/repair-rounds/$round_id/attachments")
  if [[ "$status" != 201 ]]; then
    printf 'FAIL %s upload %s: expected 201, received %s; response=%s\n' "$actor" "$purpose" "$status" "$(cat "$work/response.json")" >&2
    if [[ -f /tmp/backend.log ]]; then tail -n 180 /tmp/backend.log >&2; fi
    exit 1
  fi
  count=$((count+1))
}

# D4-3 leaves one real submitted repair round for D5 to review.
order_id=$(sql "SELECT id FROM app.work_orders WHERE event_description='D4-2 electrical qualification required fixture two' AND status='PENDING_ACCEPTANCE' ORDER BY id DESC LIMIT 1")
[[ -n "$order_id" ]]
order_no=$(sql "SELECT work_order_no FROM app.work_orders WHERE id=$order_id")
region_id=$(sql "SELECT region_id_snapshot FROM app.work_orders WHERE id=$order_id")
original_acceptor_id=$(sql "SELECT current_acceptance_user_id FROM app.work_orders WHERE id=$order_id")
original_assignment_id=$(sql "SELECT assignment_id FROM app.work_order_acceptance_current WHERE work_order_id=$order_id AND status='ACTIVE'")
[[ -n "$order_no" && -n "$region_id" && -n "$original_acceptor_id" && -n "$original_assignment_id" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_current c JOIN app.work_order_acceptance_assignments a ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id WHERE c.work_order_id=$order_id AND c.status='ACTIVE' AND a.acceptor_user_id=$original_acceptor_id")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_assignments WHERE work_order_id=$order_id")" == "1" ]]
assert_sql t "app_runtime can read append-only acceptance assignment history" \
  "SELECT has_table_privilege(current_user,'app.work_order_acceptance_assignments','SELECT')"
assert_sql t "app_runtime has column-level INSERT on acceptance assignment history" \
  "SELECT has_any_column_privilege(current_user,'app.work_order_acceptance_assignments','INSERT')"
assert_sql t "app_runtime can insert all service-owned assignment columns" \
  "SELECT has_column_privilege(current_user,'app.work_order_acceptance_assignments','work_order_id','INSERT') AND has_column_privilege(current_user,'app.work_order_acceptance_assignments','assignment_no','INSERT') AND has_column_privilege(current_user,'app.work_order_acceptance_assignments','acceptor_user_id','INSERT') AND has_column_privilege(current_user,'app.work_order_acceptance_assignments','assigned_by','INSERT') AND has_column_privilege(current_user,'app.work_order_acceptance_assignments','reason','INSERT') AND has_column_privilege(current_user,'app.work_order_acceptance_assignments','supersedes_assignment_id','INSERT') AND has_column_privilege(current_user,'app.work_order_acceptance_assignments','idempotency_key','INSERT') AND has_column_privilege(current_user,'app.work_order_acceptance_assignments','request_digest','INSERT')"
assert_sql f "app_runtime does not have table-wide INSERT on acceptance assignment history" \
  "SELECT has_table_privilege(current_user,'app.work_order_acceptance_assignments','INSERT')"
assert_sql f "app_runtime cannot update append-only acceptance assignment history" \
  "SELECT has_table_privilege(current_user,'app.work_order_acceptance_assignments','UPDATE')"
assert_sql f "app_runtime cannot delete append-only acceptance assignment history" \
  "SELECT has_table_privilege(current_user,'app.work_order_acceptance_assignments','DELETE')"
assert_sql t "D5 rework assignment insertion is gated by the latest rejected round and same-transaction revocation event" \
  "SELECT position('order_status=''REWORKING''' IN pg_get_functiondef('app.validate_work_order_assignment_insert()'::regprocedure))>0 AND position('REWORK_REQUIRED' IN pg_get_functiondef('app.validate_work_order_assignment_insert()'::regprocedure))>0 AND position('reworkDispatch' IN pg_get_functiondef('app.validate_work_order_assignment_insert()'::regprocedure))>0"
assert_sql t "D5 rework revocation is limited to the prior accepted technician assignment" \
  "SELECT position('order_status=''REWORKING''' IN pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0 AND position('OLD.status=''ACCEPTED''' IN pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0 AND position('NEW.status=''REVOKED''' IN pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0 AND position('REWORK_REQUIRED' IN pg_get_functiondef('app.protect_work_order_assignment()'::regprocedure))>0"

login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
root_id=$(sql "SELECT id FROM app.users WHERE username='$BOOTSTRAP_ADMIN_USERNAME'")
# Keep a termination request pending while the first acceptance decision changes the work order.
stale_request_body='{"reason":"Review whether the submitted repair should be stopped.","evidenceDescription":"The facility owner submitted a decommissioning notice for independent review."}'
stale_request_version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
request root POST "/api/work-orders/$order_id/termination-requests" 201 "$stale_request_body" "$stale_request_version" d5-termination-stale-order-001
stale_request_id=$(uid)

# Exercise the real acceptance UI and reject the first repair round.
backend_log_marker=0
if [[ -f /tmp/backend.log ]]; then backend_log_marker=$(wc -l < /tmp/backend.log); fi
export D5_ACCEPTANCE_USERNAME=d3-acceptor-a1
export D5_ACCEPTANCE_PASSWORD="$acceptor_password"
export D5_ACCEPTANCE_BROWSER_WORK_ORDER_NO="$order_no"
cd frontend
if npx playwright test tests/acceptance.integration.spec.ts --grep 'assigned acceptor reviews evidence'; then
  :
else
  echo "D5 acceptance browser test failed; filtered backend exceptions follow." >&2
  if [[ -f /tmp/backend.log ]]; then
    tail -n +$((backend_log_marker+1)) /tmp/backend.log | grep -E 'D5_TIMING|ERROR|Exception|Caused by|SQLState|PSQLException|AcceptanceService' | tail -n 180 >&2 || true
  fi
  exit 1
fi
cd ..
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$order_id")" == "REWORKING" ]]
[[ "$(sql "SELECT status FROM app.work_order_repair_rounds WHERE work_order_id=$order_id ORDER BY round_no DESC LIMIT 1")" == "REWORK_REQUIRED" ]]
[[ "$(sql "SELECT decision FROM app.work_order_acceptance_decisions WHERE work_order_id=$order_id ORDER BY id DESC LIMIT 1")" == "REJECT" ]]

tech_id=$(sql "SELECT id FROM app.users WHERE username='d4-qualification-tech' AND role_code='TECHNICIAN' AND status='ACTIVE'")
[[ -n "$tech_id" ]]

# The database must reject a rework assignment if the previous accepted assignment
# is revoked without its same-transaction ASSIGNMENT_REVOKED event.
active_assignment_id=$(sql "SELECT id FROM app.work_order_assignments WHERE work_order_id=$order_id AND status='ACCEPTED' ORDER BY assignment_no DESC LIMIT 1")
[[ -n "$active_assignment_id" ]]
probe_error="$work/rework-dispatch-bypass.err"
if sql "BEGIN;
UPDATE app.work_order_assignments
SET status='REVOKED',resolved_by=$root_id,resolved_at=clock_timestamp(),resolution_reason='D5 negative guard probe'
WHERE id=$active_assignment_id;
INSERT INTO app.work_order_assignments(
 work_order_id,assignment_no,assignment_mode,assigned_by,assigned_to,idempotency_key,request_digest
) VALUES (
 $order_id,
 (SELECT COALESCE(max(assignment_no),0)+1 FROM app.work_order_assignments WHERE work_order_id=$order_id),
 'NORMAL',$root_id,$tech_id,'d5-rework-bypass-001',repeat('f',64)
);
ROLLBACK;" >/dev/null 2>"$probe_error"; then
  echo "FAIL: database accepted a rework assignment without the matching revocation event." >&2
  exit 1
fi
if ! grep -q "A rework dispatch requires the latest rejected repair round" "$probe_error"; then
  cat "$probe_error" >&2
  echo "FAIL: rework bypass was rejected for an unexpected reason." >&2
  exit 1
fi

# The eligible-user lookup is object- and region-scoped, and excludes a technician who repaired this order.
request root GET "/api/work-orders/$order_id/acceptance-eligible-users" 200
check --argjson t "$tech_id" 'all(.data[];.id!=$t)'
check --argjson a "$original_acceptor_id" 'all(.data[];.id!=$a)'

# Create a second regional acceptor and replace the original assignment with full history.
acceptor_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_id" \
  '{username:"d5-acceptor-second",displayName:"D5 Acceptance Second",password:$p,roleCode:"ACCEPTOR",regionIds:[$r],permissionCodes:[],email:"d5-acceptor-second@example.invalid"}')
request root POST /api/users 201 "$acceptor_body"
second_acceptor_id=$(uid)
version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
change_body=$(jq -nc --argjson a "$second_acceptor_id" \
  '{acceptanceUserId:$a,reason:"D5 integration: transfer the next acceptance round to a second qualified regional acceptor."}')
request root POST "/api/work-orders/$order_id/acceptance-assignments" 201 "$change_body" "$version" d5-assignee-change-001
new_assignment_id=$(uid)
request root POST "/api/work-orders/$order_id/acceptance-assignments" 201 "$change_body" "$version" d5-assignee-change-001
[[ "$(uid)" == "$new_assignment_id" ]]
request root POST "/api/work-orders/$order_id/acceptance-assignments" 409 \
  "$(jq -nc --argjson a "$original_acceptor_id" '{acceptanceUserId:$a,reason:"A different payload cannot reuse the same key."}')" \
  "$version" d5-assignee-change-001
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_assignments WHERE work_order_id=$order_id AND supersedes_assignment_id=$original_assignment_id")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_current c JOIN app.work_order_acceptance_assignments a ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id WHERE c.work_order_id=$order_id AND c.status='ACTIVE' AND a.acceptor_user_id=$second_acceptor_id")" == "1" ]]
[[ "$(sql "SELECT acceptance_version FROM app.work_orders WHERE id=$order_id")" == "1" ]]

# Cross-stage D3/D5 integration: work-order list and detail must expose the current
# acceptance pointer, not the immutable D3 original acceptance_user_id snapshot.
request root GET "/api/work-orders/$order_id" 200
check --argjson a "$second_acceptor_id" '.data.acceptanceUserId==$a and .data.acceptanceName=="D5 Acceptance Second"'
request root GET "/api/work-orders?regionId=$region_id&page=1&size=100" 200
check --argjson id "$order_id" --argjson a "$second_acceptor_id" 'any(.data.items[];.id==$id and .acceptanceUserId==$a)'

if sql "UPDATE app.work_order_acceptance_assignments SET reason='tampered' WHERE id=$original_assignment_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly modified append-only acceptance assignment history." >&2; exit 1
fi
if sql "DELETE FROM app.work_order_acceptance_assignments WHERE id=$original_assignment_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly deleted append-only acceptance assignment history." >&2; exit 1
fi
if sql "UPDATE app.work_order_acceptance_current SET status='RESOLVED',updated_by=$root_id,updated_at=clock_timestamp() WHERE work_order_id=$order_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly resolved an acceptance pointer without a matching ACCEPT decision." >&2; exit 1
fi

# The authorized administrator must be able to reuse D4 dispatch through the actual
# work-order UI, including selection of the original qualified technician.
export D5_REWORK_TECHNICIAN_ID="$tech_id"
cd frontend
npx playwright test tests/acceptance.integration.spec.ts --grep 'administrator redispatches rejected'
cd ..
dispatch_id=$(sql "SELECT id FROM app.work_order_assignments WHERE work_order_id=$order_id AND status='PENDING_RESPONSE' AND assigned_to=$tech_id")
[[ -n "$dispatch_id" ]]
[[ "$(sql "SELECT status FROM app.work_order_assignments WHERE id=$active_assignment_id")" == "REVOKED" ]]
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$order_id")" == "DISPATCHED" ]]
login technician d4-qualification-tech "$technician_password"
request technician POST "/api/work-orders/$order_id/assignments/$dispatch_id/response" 200 \
  '{"decision":"ACCEPT","reason":null}' "" d5-rework-response-001
version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
request technician POST "/api/work-orders/$order_id/repair-rounds/current/start" 201 '{}' "$version" d5-rework-start-001
round_id=$(uid)
[[ "$(sql "SELECT round_no FROM app.work_order_repair_rounds WHERE id=$round_id")" == "2" ]]

# A special termination request cannot bypass an active repair or its mandatory safety controls.
active_termination_body='{"reason":"Must be rejected while repair is active.","evidenceDescription":"No safe interruption evidence is defined for an active repair round."}'
active_termination_version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
request root POST "/api/work-orders/$order_id/termination-requests" 428 "$active_termination_body" "" d5-termination-active-missing-version
request root POST "/api/work-orders/$order_id/termination-requests" 422 "$active_termination_body" "$active_termination_version" d5-termination-active-001
check '.error.code=="BUSINESS_RULE_VIOLATION"'

python3 scripts/tests/make-fault-image-fixtures.py "$work"
upload_attachment technician "$round_id" "$work/evidence.png" ARRIVAL d5-rework-arrival-001
arrival_attachment_id=$(uid)
arrival_body=$(jq -nc --argjson id "$arrival_attachment_id" \
  '{recordType:"ARRIVAL_CONFIRMED",content:"D5 rework round: technician arrived and inspected the facility.",arrivalMethod:"MANUAL",arrivalExplanation:"现场照片已上传，已核对设施位置和设备外观。",arrivalEvidenceAttachmentId:$id}')
request technician POST "/api/repair-rounds/$round_id/records" 201 "$arrival_body" "" d5-rework-arrival-record-001

safety_body='{"checks":[{"itemCode":"AREA_CONTROL","outcome":"PASS"},{"itemCode":"PPE_CONFIRMED","outcome":"PASS"},{"itemCode":"HAZARD_CONTROL","outcome":"PASS"},{"itemCode":"SPECIAL_PERMIT","outcome":"PASS"}]}'
request technician POST "/api/repair-rounds/$round_id/safety-assessments" 201 "$safety_body" "" d5-rework-safety-001
check '.data.assessmentStatus=="CLEARED"'
upload_attachment technician "$round_id" "$work/evidence.png" REPAIR_RESULT d5-rework-result-001
result_body='{"diagnosis":"The original supply connector remained intermittently unstable.","actionTaken":"Replaced the connector, re-terminated the supply cable and performed repeated load tests.","resultSummary":"The equipment passed repeated operation tests and the site was restored."}'
round_version=$(sql "SELECT row_version FROM app.work_order_repair_rounds WHERE id=$round_id")
request technician POST "/api/repair-rounds/$round_id/submissions" 201 "$result_body" "$round_version" d5-rework-submit-001
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$order_id")" == "PENDING_ACCEPTANCE" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_rounds WHERE work_order_id=$order_id")" == "2" ]]
[[ "$(sql "SELECT status FROM app.work_order_repair_rounds WHERE id=$round_id")" == "SUBMITTED" ]]

# The superseded acceptor must lose access to the new round and its evidence; only the current pointer can read it.
login previous-acceptor d3-acceptor-a1 "$acceptor_password"
request previous-acceptor GET "/api/work-orders/$order_id/acceptance" 404
request previous-acceptor GET "/api/work-orders/$order_id/repair-rounds" 404
request previous-acceptor GET "/api/repair-rounds/$round_id/attachments" 404

# The new active acceptor can read the current task, repair timeline and evidence.
login second-acceptor d5-acceptor-second "$fixture_password"
request second-acceptor GET /api/acceptor/work-orders 200
check --argjson id "$order_id" 'any(.data[];.workOrderId==$id and .roundNo==2)'
request second-acceptor GET "/api/work-orders/$order_id/acceptance" 200
request second-acceptor GET "/api/work-orders/$order_id/repair-rounds" 200
request second-acceptor GET "/api/repair-rounds/$round_id/attachments" 200
version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
accept_body='{"decision":"ACCEPT","opinion":"复核维修后设备运行正常，证据与安全记录完整。","rejectionReason":null,"checks":[{"itemCode":"FAULT_RESOLVED","result":"PASS","note":null},{"itemCode":"RESULT_EVIDENCE","result":"PASS","note":null},{"itemCode":"SAFETY_COMPLIANCE","result":"PASS","note":null},{"itemCode":"SITE_RESTORED","result":"PASS","note":null}]}'
request second-acceptor POST "/api/work-orders/$order_id/acceptance-decisions" 201 "$accept_body" "$version" d5-accept-final-001
decision_id=$(uid)
request second-acceptor POST "/api/work-orders/$order_id/acceptance-decisions" 201 "$accept_body" "$version" d5-accept-final-001
[[ "$(uid)" == "$decision_id" ]]
request second-acceptor POST "/api/work-orders/$order_id/acceptance-decisions" 409 \
  '{"decision":"ACCEPT","opinion":"A different opinion cannot reuse the same key.","rejectionReason":null,"checks":[{"itemCode":"FAULT_RESOLVED","result":"PASS","note":null},{"itemCode":"RESULT_EVIDENCE","result":"PASS","note":null},{"itemCode":"SAFETY_COMPLIANCE","result":"PASS","note":null},{"itemCode":"SITE_RESTORED","result":"PASS","note":null}]}' \
  "$version" d5-accept-final-001
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$order_id")" == "CLOSED" ]]
[[ "$(sql "SELECT status FROM app.work_order_repair_rounds WHERE id=$round_id")" == "ACCEPTED" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_decisions WHERE work_order_id=$order_id")" == "2" ]]
if sql "UPDATE app.work_order_acceptance_decisions SET opinion='tampered' WHERE id=$decision_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly modified an immutable acceptance decision." >&2; exit 1
fi
if sql "DELETE FROM app.work_order_acceptance_decisions WHERE id=$decision_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly deleted an immutable acceptance decision." >&2; exit 1
fi

# A second regional administrator must approve a special termination request; self-approval is denied.
termination_order_id=$(sql "SELECT id FROM app.work_orders WHERE event_description='D4-2 electrical qualification required fixture one' AND status='DISPATCHED' ORDER BY id DESC LIMIT 1")
[[ -n "$termination_order_id" ]]
termination_version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$termination_order_id")
termination_body='{"reason":"Facility has been decommissioned and no further repair is required.","evidenceDescription":"The regional asset owner confirmed the facility has been removed from service; the decommissioning record is archived."}'
stale_termination_version=$((termination_version+1))
request root POST "/api/work-orders/$termination_order_id/termination-requests" 409 "$termination_body" "$stale_termination_version" d5-termination-stale-version
request root POST "/api/work-orders/$termination_order_id/termination-requests" 201 "$termination_body" "$termination_version" d5-termination-request-001
termination_request_id=$(uid)
request root POST "/api/work-orders/$termination_order_id/termination-requests" 201 "$termination_body" "$termination_version" d5-termination-request-001
[[ "$(uid)" == "$termination_request_id" ]]
request root POST "/api/work-orders/$termination_order_id/termination-requests" 409 \
  '{"reason":"Different payload cannot reuse the request key.","evidenceDescription":"Different evidence description."}' \
  "$termination_version" d5-termination-request-001
request root POST "/api/work-order-termination-requests/$termination_request_id/decisions" 422 \
  '{"decision":"APPROVE","reason":"Self approval must be denied."}' "$termination_version" d5-termination-self-001
check '.error.code=="BUSINESS_RULE_VIOLATION"'

# Change the work-order version after the request without changing its safe state.
# The existing D4 dispatch remains active and must be revoked atomically on approval.
priority_body='{"newPriority":"HIGH","reason":"D5 integration: raise priority while the termination request is awaiting independent review."}'
request root POST "/api/work-orders/$termination_order_id/priority-changes" 201 "$priority_body" "$termination_version" d5-termination-priority-001
termination_decision_version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$termination_order_id")

termination_admin_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_id" \
  '{username:"d5-termination-admin",displayName:"D5 Termination Reviewer",password:$p,roleCode:"BUSINESS_ADMIN",regionIds:[$r],permissionCodes:["WORK_ORDER_READ_SCOPED","WORK_ORDER_DISPATCH"],email:"d5-termination-admin@example.invalid"}')
request root POST /api/users 201 "$termination_admin_body"
login termination-admin d5-termination-admin "$fixture_password"
# A stale request on the now-closed rework order must still be rejectable by another administrator.
closed_order_version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
request termination-admin POST "/api/work-order-termination-requests/$stale_request_id/decisions" 201 \
  '{"decision":"REJECT","reason":"The work order completed its repair and acceptance lifecycle; the old termination request is stale."}' \
  "$closed_order_version" d5-termination-stale-reject-001
check '.data.status=="REJECTED"'
[[ "$(sql "SELECT requested_work_order_status FROM app.work_order_termination_requests WHERE id=$stale_request_id")" == "PENDING_ACCEPTANCE" ]]
[[ "$(sql "SELECT decided_work_order_status FROM app.work_order_termination_requests WHERE id=$stale_request_id")" == "CLOSED" ]]
[[ "$(sql "SELECT decided_work_order_row_version FROM app.work_order_termination_requests WHERE id=$stale_request_id")" == "$closed_order_version" ]]
# The original request version is stale after dispatch; a decision using it must conflict.
request termination-admin POST "/api/work-order-termination-requests/$termination_request_id/decisions" 409 \
  '{"decision":"APPROVE","reason":"Independent review confirmed the facility decommissioning evidence."}' \
  "$termination_version" d5-termination-approve-001
request termination-admin POST "/api/work-order-termination-requests/$termination_request_id/decisions" 201 \
  '{"decision":"APPROVE","reason":"Independent review confirmed the facility decommissioning evidence."}' \
  "$termination_decision_version" d5-termination-approve-001
check '.data.status=="APPROVED"'
[[ "$(sql "SELECT requested_work_order_status FROM app.work_order_termination_requests WHERE id=$termination_request_id")" == "DISPATCHED" ]]
[[ "$(sql "SELECT requested_work_order_row_version FROM app.work_order_termination_requests WHERE id=$termination_request_id")" == "$termination_version" ]]
[[ "$(sql "SELECT decided_work_order_status FROM app.work_order_termination_requests WHERE id=$termination_request_id")" == "DISPATCHED" ]]
[[ "$(sql "SELECT decided_work_order_row_version FROM app.work_order_termination_requests WHERE id=$termination_request_id")" == "$termination_decision_version" ]]
request termination-admin POST "/api/work-order-termination-requests/$termination_request_id/decisions" 201 \
  '{"decision":"APPROVE","reason":"Independent review confirmed the facility decommissioning evidence."}' \
  "$termination_decision_version" d5-termination-approve-001
check '.data.status=="APPROVED"'
request termination-admin POST "/api/work-order-termination-requests/$termination_request_id/decisions" 409 \
  '{"decision":"REJECT","reason":"A different decision cannot reuse the same key."}' \
  "$termination_decision_version" d5-termination-approve-001
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$termination_order_id")" == "TERMINATED" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_current WHERE work_order_id=$termination_order_id AND status='ACTIVE'")" == "0" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_current WHERE work_order_id=$termination_order_id AND status='CANCELLED'")" == "1" ]]

# Runtime privileges must preserve immutable decision history and the single-active-assignee invariant.
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_current WHERE work_order_id=$order_id AND status='ACTIVE'")" == "0" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_acceptance_current WHERE work_order_id=$order_id AND status='RESOLVED'")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_events WHERE work_order_id=$order_id AND event_code='WORK_ORDER_REWORK_REQUIRED'")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_events WHERE work_order_id=$order_id AND event_code='WORK_ORDER_ACCEPTED'")" == "1" ]]

printf 'D5 acceptance/rework integration passed: %s HTTP checks plus real-browser rejection and rework dispatch, append-only assignment/decision history, second-round repair, final acceptance, and independent special-termination approval.\n' "$count"
