#!/usr/bin/env bash
# D3 API integration: duplicate candidates, manual association, correction and priority history.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D3_WORK_ORDERS_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${BOOTSTRAP_ADMIN_USERNAME:?}" "${BOOTSTRAP_ADMIN_PASSWORD:?}" "${DB_PASSWORD:?}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base="${BACKEND_BASE_URL:-http://localhost:8080}"
fixture_password='D2TestOnly-2026-Strong!'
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

login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
region_a1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_A1'")
region_b1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_B1'")
[[ -n "$region_a1" && -n "$region_b1" ]]
# Resolve a current public facility by region, not by a mutable display name.
facility_id=$(sql "SELECT id FROM app.facilities WHERE region_id=$region_a1 AND status='ACTIVE' AND public_visible=true ORDER BY id LIMIT 1")
if [[ -z "$facility_id" ]]; then
  echo "FAIL: no active public facility is available in D2_A1." >&2
  exit 1
fi
facility_category=$(sql "SELECT category_id FROM app.facilities WHERE id=$facility_id")
regional_leaf_version=$(sql "SELECT v.id FROM app.region_fault_category_versions v JOIN app.region_fault_categories c ON c.id=v.category_id WHERE c.code='D23_REGION_LEAF' AND c.region_id=$region_a1 AND v.version=c.current_version")
global_report_id=$(sql "SELECT r.id FROM app.fault_reports r WHERE r.description='Global fallback is allowed when no regional taxonomy exists' ORDER BY r.id DESC LIMIT 1")
[[ -n "$facility_category" && -n "$regional_leaf_version" && -n "$global_report_id" ]]

# Create one acceptance user in A1 and one delegated A1 administrator with D3 permissions.
acceptor_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d3-acceptor-a1",displayName:"D3 Acceptance A1",password:$p,roleCode:"ACCEPTOR",regionIds:[$r],permissionCodes:[],email:"d3-acceptor-a1@example.invalid"}')
request root POST /api/users 201 "$acceptor_body"
acceptor_id=$(uid)
regional_admin_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d3-regional-admin",displayName:"D3 Regional Admin",password:$p,roleCode:"BUSINESS_ADMIN",regionIds:[$r],permissionCodes:["FAULT_REPORT_READ","FAULT_REPORT_REVIEW","WORK_ORDER_READ_SCOPED","WORK_ORDER_CREATE","WORK_ORDER_LINK","WORK_ORDER_CORRECT","WORK_ORDER_PRIORITY_MANAGE"],email:"d3-regional-admin@example.invalid"}')
request root POST /api/users 201 "$regional_admin_body"
regional_admin_id=$(uid)

login campus d2-public-CAMPUS_USER "$fixture_password"
login regional d3-regional-admin "$fixture_password"

create_report() {
  local description="$1" key="$2" facility="${3:-$facility_id}" id
  local observed body
  observed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  body=$(jq -nc --argjson f "$facility" --argjson rv "$regional_leaf_version" --arg observed "$observed" --arg desc "$description" \
    '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,observedAt:$observed,locationText:null,componentText:"D3 test component",description:$desc}')
  request campus POST /api/fault-reports 201 "$body" "" "$key"
  id=$(uid)
  request root POST "/api/fault-reports/$id/reviews" 200 \
    '{"decision":"BEGIN_REVIEW","reason":"D3 integration: report is ready for manual work-order decision"}' 0 "d3-review-$key"
  printf '%s\n' "$id"
}

# A report with no active candidate can create a work order and its initial link atomically.
report_one=$(create_report "D3 first fault event at lamp post 12" d3-report-001)
request root GET "/api/fault-reports/$report_one/duplicate-candidates" 200
check '(.data|length)==0'
request root GET "/api/work-order-assignees?regionId=$region_a1" 200
check --argjson id "$acceptor_id" 'any(.data[];.id==$id)'
create_one=$(jq -nc --argjson r "$report_one" --argjson a "$acceptor_id" \
  '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,reason:"Confirmed as a distinct lighting fault event.",reviewedCandidateIds:[]}')
request root POST /api/work-orders 201 "$create_one" 1 d3-create-001
order_one=$(uid)
order_one_no=$(jq -er '.data.workOrderNo' "$work/response.json")
original_facility_name=$(sql "SELECT name FROM app.facilities WHERE id=$facility_id")
facility_no=$(sql "SELECT facility_no FROM app.facilities WHERE id=$facility_id")
request root GET "/api/work-orders/$order_one" 200
check --arg name "$original_facility_name" --arg no "$facility_no" '.data.facilityName==$name and .data.facilityNo==$no'
facility_version=$(sql "SELECT row_version FROM app.facilities WHERE id=$facility_id")
facility_edit=$(jq -nc --argjson c "$facility_category" \
  '{name:"D3 historical snapshot renamed",categoryId:$c,locationText:"D3 updated location",installedOn:"2026-01-01",responsibleDepartment:"D3 CI updated",internalNote:null,publicVisible:true,reason:"Verify that existing work-order display snapshots remain immutable."}')
request root PATCH "/api/facilities/$facility_id" 200 "$facility_edit" "$facility_version"
request root GET "/api/work-orders/$order_one" 200
check --arg name "$original_facility_name" '.data.facilityName==$name'
request root POST /api/work-orders 201 "$create_one" 1 d3-create-001
[[ "$(uid)" == "$order_one" ]]
request campus GET "/api/fault-reports/$report_one" 200
check --arg no "$order_one_no" '.data.status=="LINKED_TO_WORK_ORDER" and .data.workOrder.workOrderNo==$no'
request root GET "/api/fault-reports?status=LINKED_TO_WORK_ORDER&page=1&size=20" 200
check --argjson id "$report_one" 'any(.data.items[];.id==$id and .status=="LINKED_TO_WORK_ORDER")'

# A second report produces a candidate; the administrator explicitly links it to the existing order.
report_two=$(create_report "D3 second report for the same lamp post fault" d3-report-002)
request root GET "/api/fault-reports/$report_two/duplicate-candidates" 200
check --argjson id "$order_one" 'any(.data[];.workOrderId==$id)'
link_two=$(jq -nc --argjson r "$report_two" '{reportId:$r,reason:"Same lamp post and same failure; evidence confirms one continuing event."}')
request root POST "/api/work-orders/$order_one/report-links" 201 "$link_two" 1 d3-link-002
link_two_id=$(uid)
request root POST "/api/work-orders/$order_one/report-links" 201 "$link_two" 1 d3-link-002
[[ "$(uid)" == "$link_two_id" ]]
request campus GET "/api/fault-reports/$report_two" 200
check --arg no "$order_one_no" '.data.status=="LINKED_TO_WORK_ORDER" and .data.workOrder.workOrderNo==$no'
[[ "$(sql "SELECT count(*) FROM app.work_order_report_links WHERE work_order_id=$order_one AND status='ACTIVE'")" == 2 ]]

# A third report sees the candidate but the administrator explicitly confirms a separate component/event.
report_three=$(create_report "D3 independent fault on a different component of the same facility" d3-report-003)
request root GET "/api/fault-reports/$report_three/duplicate-candidates" 200
check --argjson id "$order_one" 'any(.data[];.workOrderId==$id)'
create_two=$(jq -nc --argjson r "$report_three" --argjson a "$acceptor_id" --argjson c "$order_one" \
  '{reportId:$r,priority:"HIGH",acceptanceUserId:$a,reason:"The failure is on a separate component and is a distinct real-world event.",reviewedCandidateIds:[$c]}')
request root POST /api/work-orders 201 "$create_two" 1 d3-create-003
order_two=$(uid)
order_two_no=$(jq -er '.data.workOrderNo' "$work/response.json")
[[ "$order_two" != "$order_one" && "$order_two_no" != "$order_one_no" ]]

# Priority changes require If-Match, idempotency and append-only history.
priority_body='{"newPriority":"HIGH","reason":"Impact now affects several nearby facilities."}'
request root POST "/api/work-orders/$order_one/priority-changes" 201 "$priority_body" 0 d3-priority-001
check '.data.oldPriority=="NORMAL" and .data.newPriority=="HIGH" and .data.rowVersion==1'
priority_id=$(uid)
request root POST "/api/work-orders/$order_one/priority-changes" 201 "$priority_body" 0 d3-priority-001
[[ "$(uid)" == "$priority_id" ]]
request root POST "/api/work-orders/$order_one/priority-changes" 409 \
  '{"newPriority":"URGENT","reason":"stale version must not overwrite"}' 0 d3-priority-stale
request root GET "/api/work-orders/$order_one" 200
check '.data.priority=="HIGH" and .data.rowVersion==1 and (.data.priorityHistory|length)==1'

# Correction keeps the old association as revoked history and appends a new active association.
source_link=$(sql "SELECT id FROM app.work_order_report_links WHERE report_id=$report_two AND status='ACTIVE'")
request root POST "/api/work-order-report-links/$source_link/corrections" 201 \
  "$(jq -nc --argjson target "$order_two" '{targetWorkOrderId:$target,reason:"The second report actually describes the separate component event."}')" \
  2 d3-correct-002
correction_id=$(uid)
[[ "$(sql "SELECT count(*) FROM app.work_order_link_corrections WHERE id=$correction_id AND report_id=$report_two AND source_work_order_id=$order_one AND target_work_order_id=$order_two")" == 1 ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_report_links WHERE report_id=$report_two AND status='REVOKED'")" == 1 ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_report_links WHERE report_id=$report_two AND work_order_id=$order_two AND status='ACTIVE' AND link_type='CORRECTION'")" == 1 ]]
request campus GET "/api/fault-reports/$report_two" 200
check --arg no "$order_two_no" '.data.status=="LINKED_TO_WORK_ORDER" and .data.workOrder.workOrderNo==$no'
request root GET "/api/work-orders/$order_one" 200
check 'any(.data.linkCorrections[];.reportId=='"$report_two"' and .targetWorkOrderId=='"$order_two"')'
request root GET "/api/work-orders/$order_two" 200
check 'any(.data.reportLinks[];.reportId=='"$report_two"' and .linkStatus=="ACTIVE" and .linkType=="CORRECTION")'

# Regional authorization applies to list, object and candidate endpoints; role boundaries remain server-side.
request regional GET "/api/work-orders?regionId=$region_a1" 200
check '(.data.items|length)>=2'
request regional GET "/api/work-orders?regionId=$region_b1" 404
request regional GET "/api/work-orders/$order_one" 200
request regional GET "/api/fault-reports/$global_report_id/duplicate-candidates" 404
request campus GET /api/work-orders 403

# A permission held in another region must not authorize creation in A1.
# This deliberately separates global hasPermission() from the required per-region grant.
split_admin_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d3-split-scope-admin",displayName:"D3 Split Scope Admin",password:$p,roleCode:"BUSINESS_ADMIN",regionIds:[$r],permissionCodes:["FAULT_REPORT_REVIEW","WORK_ORDER_READ_SCOPED"],email:"d3-split-scope-admin@example.invalid"}')
request root POST /api/users 201 "$split_admin_body"
split_admin_id=$(uid)
grant_valid_from=$(sql "SELECT to_char(min(effective_from) AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') FROM app.effective_region_permissions WHERE user_id=(SELECT id FROM app.users WHERE username='$BOOTSTRAP_ADMIN_USERNAME') AND permission_code='WORK_ORDER_CREATE' AND delegable")
[[ -n "$grant_valid_from" ]]
split_grant=$(jq -nc --argjson u "$split_admin_id" --argjson r "$region_b1" --arg from "$grant_valid_from" \
  '{businessAdminUserId:$u,regionId:$r,validFrom:$from,validTo:null,permissionCodes:["WORK_ORDER_CREATE"],reason:"D3 test: isolate work-order create permission to B1"}')
request root POST /api/admin/region-grants 201 "$split_grant"
split_report=$(create_report "D3 split-scope regional authorization guard" d3-report-split-scope)
login split d3-split-scope-admin "$fixture_password"
split_create=$(jq -nc --argjson r "$split_report" --argjson a "$acceptor_id" \
  '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,reason:"This must be denied because WORK_ORDER_CREATE is only granted in B1.",reviewedCandidateIds:[]}') 
request split POST /api/work-orders 404 "$split_create" 1 d3-split-scope
login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"

# Invalid acceptance scope cannot be used to create an A1 work order.
acceptor_b1_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_b1" \
  '{username:"d3-acceptor-b1",displayName:"D3 Acceptance B1",password:$p,roleCode:"ACCEPTOR",regionIds:[$r],permissionCodes:[],email:"d3-acceptor-b1@example.invalid"}')
request root POST /api/users 201 "$acceptor_b1_body"
acceptor_b1=$(uid)
report_four=$(create_report "D3 report to verify acceptance assignee region guard" d3-report-004)
bad_assignee=$(jq -nc --argjson r "$report_four" --argjson a "$acceptor_b1" \
  '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,reason:"This must fail because the assignee belongs to B1.",reviewedCandidateIds:[]}')
request root POST /api/work-orders 422 "$bad_assignee" 1 d3-bad-assignee

# A pair of concurrent new-event decisions starts on a separate facility with no active candidates.
# The facility/category advisory lock forces the second transaction to recheck candidates and return 409.
race_facility_body=$(jq -nc --argjson c "$facility_category" --argjson r "$region_a1" \
  '{name:"D3 concurrency test facility",categoryId:$c,regionId:$r,locationText:"D3 isolated concurrency fixture",installedOn:"2026-01-01",responsibleDepartment:"D3 CI",internalNote:null,publicVisible:true,location:null,reason:"Isolated D3 concurrent-create test fixture"}')
request root POST /api/facilities 201 "$race_facility_body" "" d3-race-facility
race_facility_id=$(uid)
report_five=$(create_report "D3 concurrency report A" d3-report-005 "$race_facility_id")
report_six=$(create_report "D3 concurrency report B" d3-report-006 "$race_facility_id")
request root GET "/api/fault-reports/$report_five/duplicate-candidates" 200
check '(.data|length)==0'
request root GET "/api/fault-reports/$report_six/duplicate-candidates" 200
check '(.data|length)==0'
root_jar="$work/root.cookies"
root_csrf=$(awk '$6=="XSRF-TOKEN"{print $7}' "$root_jar" | tail -1)
race_body_a=$(jq -nc --argjson r "$report_five" --argjson a "$acceptor_id" \
  '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,reason:"Concurrent independent event A",reviewedCandidateIds:[]}')
race_body_b=$(jq -nc --argjson r "$report_six" --argjson a "$acceptor_id" \
  '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,reason:"Concurrent independent event B",reviewedCandidateIds:[]}')
curl -sS --max-time 40 -b "$root_jar" -H "X-XSRF-TOKEN: $root_csrf" -H 'Content-Type: application/json' -H 'If-Match: "1"' -H 'Idempotency-Key: d3-race-create-a' --data "$race_body_a" -o "$work/race-a.json" -w '%{http_code}' "$base/api/work-orders" >"$work/race-a.status" &
pid_a=$!
curl -sS --max-time 40 -b "$root_jar" -H "X-XSRF-TOKEN: $root_csrf" -H 'Content-Type: application/json' -H 'If-Match: "1"' -H 'Idempotency-Key: d3-race-create-b' --data "$race_body_b" -o "$work/race-b.json" -w '%{http_code}' "$base/api/work-orders" >"$work/race-b.status" &
pid_b=$!
wait "$pid_a"; wait "$pid_b"
status_a=$(cat "$work/race-a.status"); status_b=$(cat "$work/race-b.status")
if ! { [[ "$status_a" == 201 && "$status_b" == 409 ]] || [[ "$status_a" == 409 && "$status_b" == 201 ]]; }; then
  echo "FAIL concurrent D3 creation: expected exactly one 201 and one 409, got $status_a / $status_b" >&2
  cat "$work/race-a.json" "$work/race-b.json" >&2
  if [[ -f /tmp/backend.log ]]; then tail -n 180 /tmp/backend.log >&2; fi
  exit 1
fi
count=$((count+2))
[[ "$(sql "SELECT count(*) FROM app.work_order_report_links WHERE report_id IN ($report_five,$report_six) AND status='ACTIVE'")" == 1 ]]

# Non-admin operational roles cannot use administrator work-order endpoints.
login technician d2-public-TECHNICIAN "$fixture_password"
request technician GET /api/work-orders 403
request technician GET "/api/fault-reports/$report_one/duplicate-candidates" 403

# Real browser acceptance of the new D3 admin UI, backed by the same isolated CI database.
browser_description="D3 browser acceptance: independent fault event on a separate component"
browser_report=$(create_report "$browser_description" d3-report-browser)
repo_root=$(git rev-parse --show-toplevel)
(
  cd "$repo_root/frontend"
  D3_BROWSER_DESCRIPTION="$browser_description" \
  D3_BROWSER_TARGET_WORK_ORDER_ID="$order_two" \
  D3_BROWSER_TARGET_WORK_ORDER_NO="$order_two_no" \
  npx playwright test tests/work-orders.integration.spec.ts
)

printf 'D3 integration passed: %s HTTP checks plus real-browser work-order decision, priority and correction coverage.\\n' "$count"
