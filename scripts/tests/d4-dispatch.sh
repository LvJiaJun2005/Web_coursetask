#!/usr/bin/env bash
# D4-1 API integration: candidate scope, ordinary/forced dispatch, idempotency, refusal, reassignment and timeout.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D4_DISPATCH_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${BOOTSTRAP_ADMIN_USERNAME:?}" "${BOOTSTRAP_ADMIN_PASSWORD:?}" "${DB_PASSWORD:?}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base="${BACKEND_BASE_URL:-http://localhost:8080}"
fixture_password='D4TestOnly-2026-Strong!'
count=0

request() {
  local actor="$1" method="$2" path="$3" expected="$4" body="${5:-}" version="${6:-}" key="${7:-}"
  local jar="$work/$actor.cookies" token status
  touch "$jar"
  local -a args=(-sS --max-time 40 -X "$method" -b "$jar" -c "$jar" -o "$work/response.json" -w '%{http_code}')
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
uid() { jq -er '.data.id' "$work/response.json"; }
version_of() { sql "SELECT row_version FROM app.work_orders WHERE id=$1"; }

login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
region_a1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_A1'")
region_b1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_B1'")
order_id=$(sql "SELECT id FROM app.work_orders WHERE event_description='D3 independent fault on a different component of the same facility' AND status='PENDING_DISPATCH' ORDER BY id DESC LIMIT 1")
another_order_id=$(sql "SELECT id FROM app.work_orders WHERE id<>$order_id AND status='PENDING_DISPATCH' ORDER BY id DESC LIMIT 1")
[[ -n "$region_a1" && -n "$region_b1" && -n "$order_id" && -n "$another_order_id" ]]

# Create two real service-area technicians through the existing single-role user-management flow.
for suffix in one two; do
  body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" --arg s "$suffix" \
    '{username:("d4-technician-"+$s),displayName:("D4 Technician "+$s),password:$p,roleCode:"TECHNICIAN",regionIds:[$r],permissionCodes:[],email:("d4-technician-"+$s+"@example.invalid")}')
  request root POST /api/users 201 "$body"
  if [[ "$suffix" == one ]]; then tech_one=$(uid); else tech_two=$(uid); fi
done

# T44: candidate validation remains a 422 business-rule failure; only stale existing
# assignments whose service-area access was revoked use 409 conflict semantics.
outside_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_b1" \
  '{username:"d4-technician-outside",displayName:"D4 Technician Outside Scope",password:$p,roleCode:"TECHNICIAN",regionIds:[$r],permissionCodes:[],email:"d4-technician-outside@example.invalid"}')
request root POST /api/users 201 "$outside_body"
outside_technician_id=$(uid)
outside_assignment_count=$(sql "SELECT count(*) FROM app.work_order_assignments WHERE work_order_id=$order_id")
outside_version=$(version_of "$order_id")
outside_assignment_body=$(jq -nc --argjson t "$outside_technician_id" \
  '{technicianUserId:$t,assignmentMode:"NORMAL",note:"D4 invalid cross-region candidate",reason:null,responseDeadline:null}')
request root POST "/api/work-orders/$order_id/assignments" 422 "$outside_assignment_body" "$outside_version" d4-outside-region-candidate-001
check '.error.code=="BUSINESS_RULE_VIOLATION"'
[[ "$(sql "SELECT count(*) FROM app.work_order_assignments WHERE work_order_id=$order_id")" == "$outside_assignment_count" ]]

request root GET "/api/work-orders/$order_id/dispatch-candidates" 200
check --argjson id "$tech_one" 'any(.data.candidates[];.id==$id and .qualificationAssessment=="NOT_CONFIGURED")'
check '.data.normalFailureCount==0 and .data.forceDispatchRecommended==false'

create_assignment() {
  local technician="$1" mode="$2" key="$3" reason="${4:-}" deadline="${5:-}"
  local current_version body
  current_version=$(version_of "$order_id")
  body=$(jq -nc --argjson t "$technician" --arg mode "$mode" --arg reason "$reason" --arg deadline "$deadline" \
    '{technicianUserId:$t,assignmentMode:$mode,note:"D4-1 integration attempt",reason:($reason|if .=="" then null else . end),responseDeadline:($deadline|if .=="" then null else . end)}')
  request root POST "/api/work-orders/$order_id/assignments" 201 "$body" "$current_version" "$key"
  jq -er '.data.id' "$work/response.json"
}
respond() {
  local actor="$1" technician="$2" assignment="$3" decision="$4" reason="$5" key="$6" expected="$7"
  login "$actor" "$technician" "$fixture_password"
  local body
  body=$(jq -nc --arg d "$decision" --arg r "$reason" '{decision:$d,reason:($r|if .=="" then null else . end)}')
  request "$actor" POST "/api/work-orders/$order_id/assignments/$assignment/response" "$expected" "$body" "" "$key"
}

# T32: ordinary refusal is reasoned, retained and returns the order to pending dispatch.
v1=$(version_of "$order_id")
a1=$(create_assignment "$tech_one" NORMAL d4-assignment-001)
request root POST "/api/work-orders/$order_id/assignments" 201 \
  "$(jq -nc --argjson t "$tech_one" '{technicianUserId:$t,assignmentMode:"NORMAL",note:"D4-1 integration attempt",reason:null,responseDeadline:null}')" \
  "$v1" d4-assignment-001
[[ "$(uid)" == "$a1" ]]
login tech-one d4-technician-one "$fixture_password"
request tech-one GET /api/notifications 200
check --argjson id "$a1" 'any(.data.items[];.notificationCode=="ASSIGNMENT_CREATED" and .resourceId==$id)'
request tech-one POST "/api/work-orders/$order_id/assignments/$a1/response" 400 '{"decision":"DECLINE"}' "" d4-response-001-bad
request tech-one POST "/api/work-orders/$order_id/assignments/$a1/response" 200 \
  '{"decision":"DECLINE","reason":"The required electrical qualification is not available on this shift."}' "" d4-response-001
check '.data.status=="DECLINED" and .data.normalFailureCount==1'
request tech-one POST "/api/work-orders/$order_id/assignments/$a1/response" 200 \
  '{"decision":"DECLINE","reason":"The required electrical qualification is not available on this shift."}' "" d4-response-001
[[ "$(sql "SELECT status FROM app.work_order_assignments WHERE id=$a1")" == "DECLINED" ]]
[[ "$(sql "SELECT status||':'||COALESCE(current_technician_user_id::text,'null') FROM app.work_orders WHERE id=$order_id")" == "PENDING_DISPATCH:null" ]]
request root GET /api/notifications 200
check --argjson id "$a1" 'any(.data.items[];.notificationCode=="ASSIGNMENT_DECLINED" and .resourceId==$id)'

# T33: three ordinary failures trigger a recommendation, never an automatic forced dispatch.
for n in 2 3; do
  assignment=$(create_assignment "$tech_one" NORMAL "d4-assignment-00$n")
  request tech-one POST "/api/work-orders/$order_id/assignments/$assignment/response" 200 \
    "$(jq -nc --arg reason "Ordinary refusal number $n" '{decision:"DECLINE",reason:$reason}')" "" "d4-response-00$n"
done
request root GET "/api/work-orders/$order_id/dispatch-candidates" 200
check '.data.normalFailureCount==3 and .data.forceDispatchRecommended==true'
request root GET /api/notifications 200
check --argjson id "$order_id" 'any(.data.items[];.notificationCode=="DISPATCH_FAILURE_THRESHOLD" and .resourceType=="WORK_ORDER" and .resourceId==$id)'
threshold_notification_id=$(jq -er --argjson id "$order_id" '.data.items[]|select(.notificationCode=="DISPATCH_FAILURE_THRESHOLD" and .resourceId==$id)|.id' "$work/response.json" | head -1)
request root POST "/api/notifications/$threshold_notification_id/read" 200 '{}'
check '.data.readAt!=null and .data.changed==true'
request root GET "/api/notifications?unreadOnly=true" 200
check --argjson id "$threshold_notification_id" 'all(.data.items[];.id!=$id)'
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$order_id")" == "PENDING_DISPATCH" ]]

# T34: forced assignment defaults to a 15-minute acknowledgement window and can be accepted.
v4=$(version_of "$order_id")
a4=$(create_assignment "$tech_two" FORCED d4-assignment-004)
# A lost response must not regenerate the deadline or create another assignment.
forced_body=$(jq -nc --argjson t "$tech_two" '{technicianUserId:$t,assignmentMode:"FORCED",note:"D4-1 integration attempt",reason:null,responseDeadline:null}')
deadline_before=$(sql "SELECT response_deadline::text FROM app.work_order_assignments WHERE id=$a4")
request root POST "/api/work-orders/$order_id/assignments" 201 "$forced_body" "$v4" d4-assignment-004
[[ "$(uid)" == "$a4" ]]
[[ "$(sql "SELECT response_deadline::text FROM app.work_order_assignments WHERE id=$a4")" == "$deadline_before" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_assignments WHERE work_order_id=$order_id")" == 4 ]]
request root POST "/api/work-orders/$order_id/assignments" 409 "$(jq -c '.note="different content"' <<<"$forced_body")" "$v4" d4-assignment-004
[[ "$(sql "SELECT response_deadline>assigned_at+interval '14 minutes' AND response_deadline<=assigned_at+interval '16 minutes' FROM app.work_order_assignments WHERE id=$a4")" == "t" ]]
login tech-two d4-technician-two "$fixture_password"
request tech-two GET /api/technician/assignments 200
check 'any(.data[];.assignmentId=='"$a4"' and .assignmentStatus=="PENDING_RESPONSE")'
request tech-two POST "/api/work-orders/$order_id/assignments/$a4/response" 200 \
  '{"decision":"ACCEPT"}' "" d4-response-004
check '.data.status=="ACCEPTED" and .data.workOrderStatus=="DISPATCHED"'
[[ "$(sql "SELECT status FROM app.work_order_assignments WHERE id=$a4")" == "ACCEPTED" ]]
request root GET /api/notifications 200
check --argjson id "$a4" 'any(.data.items[];.notificationCode=="ASSIGNMENT_ACCEPTED" and .resourceId==$id)'

# T40: before repair starts, an administrator can replace the accepted assignee with a reason.
a5=$(create_assignment "$tech_one" NORMAL d4-assignment-005 \
  "The previously assigned technician is unavailable before work begins.")
[[ "$(sql "SELECT status FROM app.work_order_assignments WHERE id=$a4")" == "REVOKED" ]]
[[ "$(sql "SELECT current_technician_user_id FROM app.work_orders WHERE id=$order_id")" == "$tech_one" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_assignments WHERE work_order_id=$order_id")" == 5 ]]

# An unassigned technician cannot respond; a mismatched work-order path cannot mutate an assignment.
request tech-two POST "/api/work-orders/$order_id/assignments/$a5/response" 409 \
  '{"decision":"ACCEPT"}' "" d4-wrong-technician
request tech-one POST "/api/work-orders/$another_order_id/assignments/$a5/response" 404 \
  '{"decision":"ACCEPT"}' "" d4-wrong-work-order
[[ "$(sql "SELECT status FROM app.work_order_assignments WHERE id=$a5")" == "PENDING_RESPONSE" ]]

# T35: a forced response arriving after its deadline expires the attempt; it is never auto-accepted.
deadline=$(date -u -d '+8 seconds' +%Y-%m-%dT%H:%M:%SZ)
v6=$(version_of "$order_id")
a6=$(create_assignment "$tech_two" FORCED d4-assignment-006 "Reassignment for timeout-path integration test." "$deadline")
sleep 14
# Deadline validation applies to new requests, not an authorized replay of the old one.
expired_body=$(jq -nc --argjson t "$tech_two" --arg d "$deadline" '{technicianUserId:$t,assignmentMode:"FORCED",note:"D4-1 integration attempt",reason:"Reassignment for timeout-path integration test.",responseDeadline:$d}')
request root POST "/api/work-orders/$order_id/assignments" 201 "$expired_body" "$v6" d4-assignment-006
[[ "$(uid)" == "$a6" ]]
request root POST "/api/work-orders/$order_id/assignments" 409 "$(jq -c '.responseDeadline=null' <<<"$expired_body")" "$v6" d4-assignment-006
[[ "$(sql "SELECT status FROM app.work_order_assignments WHERE id=$a6")" == "EXPIRED" ]]
request root GET /api/notifications 200
check --argjson id "$a6" 'any(.data.items[];.notificationCode=="ASSIGNMENT_EXPIRED" and .resourceId==$id)'
request tech-two GET /api/notifications 200
check --argjson id "$a6" 'any(.data.items[];.notificationCode=="ASSIGNMENT_EXPIRED" and .resourceId==$id)'
request tech-two POST "/api/work-orders/$order_id/assignments/$a6/response" 409 \
  '{"decision":"ACCEPT"}' "" d4-response-006
check '.data.status=="EXPIRED" and .data.workOrderStatus=="PENDING_DISPATCH"'
[[ "$(sql "SELECT status FROM app.work_order_assignments WHERE id=$a6")" == "EXPIRED" ]]
[[ "$(sql "SELECT status||':'||COALESCE(current_technician_user_id::text,'null') FROM app.work_orders WHERE id=$order_id")" == "PENDING_DISPATCH:null" ]]
request root GET "/api/work-orders/$order_id/assignments" 200
check '.data.normalFailureCount==3 and .data.forceDispatchRecommended==true and (.data.items|length)==6'
[[ "$(sql "SELECT string_agg(assignment_no::text,',' ORDER BY assignment_no) FROM app.work_order_assignments WHERE work_order_id=$order_id")" == "1,2,3,4,5,6" ]]

# T43: replacing a technician's service area revokes access to historical response replays
# and expired assignments, even while the account remains an active technician.
# Remove only the service-area membership; keep the account active and TECHNICIAN.
# This isolates the region authorization check from role/session invalidation.
sql "DELETE FROM app.user_region_memberships WHERE user_id=$tech_two"
[[ "$(sql "SELECT count(*) FROM app.user_region_memberships WHERE user_id=$tech_two")" == "0" ]]
[[ "$(sql "SELECT role_code FROM app.users WHERE id=$tech_two AND status='ACTIVE'")" == "TECHNICIAN" ]]
request tech-two POST "/api/work-orders/$order_id/assignments/$a4/response" 409 \
  '{"decision":"ACCEPT"}' "" d4-response-004
check 'has("data")|not'
request tech-two POST "/api/work-orders/$order_id/assignments/$a6/response" 409 \
  '{"decision":"ACCEPT"}' "" d4-response-006
check 'has("data")|not'

# Runtime cannot rewrite the assignee, forge a response status or delete dispatch history.
if sql "UPDATE app.work_order_assignments SET assigned_to=$tech_one WHERE id=$a6" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly rewrote immutable assignment ownership." >&2; exit 1
fi
if sql "DELETE FROM app.work_order_assignments WHERE id=$a6" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly deleted dispatch history." >&2; exit 1
fi

# Real browser-to-backend verification uses the second untouched D3 work order.
export D4_BROWSER_WORK_ORDER_NO="$(sql "SELECT work_order_no FROM app.work_orders WHERE id=$another_order_id")"
export D4_BROWSER_TECHNICIAN_USERNAME=d4-technician-one
export D4_BROWSER_TECHNICIAN_PASSWORD="$fixture_password"
cd frontend
npx playwright test tests/dispatch.integration.spec.ts
cd ..

printf 'D4-1 integration passed: ordinary/forced dispatch, refusal, idempotency, reassignment, expiry, database ownership and real-browser workflows verified.\n'
