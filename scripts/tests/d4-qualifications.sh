#!/usr/bin/env bash
# D4-2 API integration: credential submission/review, required qualification dispatch gate and immutable rule snapshots.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D4_QUALIFICATIONS_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${BOOTSTRAP_ADMIN_USERNAME:?}" "${BOOTSTRAP_ADMIN_PASSWORD:?}" "${DB_PASSWORD:?}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base="${BACKEND_BASE_URL:-http://localhost:8080}"
fixture_password='D4TestOnly-2026-Strong!'
d2_fixture_password='D2TestOnly-2026-Strong!'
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
facility_id=$(sql "SELECT id FROM app.facilities WHERE region_id=$region_a1 AND status='ACTIVE' AND public_visible=true ORDER BY id LIMIT 1")
regional_leaf_version=$(sql "SELECT v.id FROM app.region_fault_category_versions v JOIN app.region_fault_categories c ON c.id=v.category_id WHERE c.code='D23_REGION_LEAF' AND c.region_id=$region_a1 AND v.version=c.current_version")
global_version=$(sql "SELECT global_category_version_id FROM app.region_fault_category_versions WHERE id=$regional_leaf_version")
acceptor_id=$(sql "SELECT id FROM app.users WHERE username='d3-acceptor-a1' AND role_code='ACCEPTOR' AND status='ACTIVE'")
[[ -n "$region_a1" && -n "$region_b1" && -n "$facility_id" && -n "$regional_leaf_version" && -n "$global_version" && -n "$acceptor_id" ]]

# Create a technician with only the A1 service area.
tech_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d4-qualification-tech",displayName:"D4 Qualification Technician",password:$p,roleCode:"TECHNICIAN",regionIds:[$r],permissionCodes:[],email:"d4-qualification-tech@example.invalid"}')
request root POST /api/users 201 "$tech_body"
tech_id=$(uid)

# Publish a certificate requirement against the current global fault-category version.
qualification_body='{"code":"D4_ELECTRICAL_CERT","type":"CERTIFICATE","name":"Electrical Safety Certificate","description":"Verified electrical safety qualification for electrical fault repair.","requiresExpiry":true}'
request root POST /api/technician-qualifications 201 "$qualification_body" "" d4-qualification-catalog-001
qualification_id=$(uid)
requirements_body=$(jq -nc --argjson q "$qualification_id" \
  '{reason:"D4-2 integration: electrical fault work requires a current electrical safety certificate.",requirements:[{qualificationId:$q,requirementLevel:"REQUIRED"}]}')
request root PUT "/api/fault-category-versions/$global_version/qualification-requirements" 200 "$requirements_body" 0 d4-qualification-set-001
set_one=$(jq -er '.data.setId' "$work/response.json")
check '.data.setVersion==1 and (.data.requirements|length)==1'

create_report_and_order() {
  local suffix="$1" description="$2" observed report_id candidates body
  observed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  body=$(jq -nc --argjson f "$facility_id" --argjson rv "$regional_leaf_version" --arg observed "$observed" --arg desc "$description" \
    '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,observedAt:$observed,locationText:null,componentText:"D4 qualification test",description:$desc}')
  request campus POST /api/fault-reports 201 "$body" "" "d4-qualification-report-$suffix"
  report_id=$(uid)
  request root POST "/api/fault-reports/$report_id/reviews" 200 \
    '{"decision":"BEGIN_REVIEW","reason":"D4-2 integration: report is ready for work-order creation."}' 0 "d4-qualification-review-$suffix"
  request root GET "/api/fault-reports/$report_id/duplicate-candidates" 200
  candidates=$(jq -c '[.data[].workOrderId]' "$work/response.json")
  body=$(jq -nc --argjson r "$report_id" --argjson a "$acceptor_id" --argjson c "$candidates" --arg suffix "$suffix" \
    '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,reason:("D4 qualification fixture "+$suffix+"; reviewed all duplicate candidates."),reviewedCandidateIds:$c}')
  request root POST /api/work-orders 201 "$body" 1 "d4-qualification-work-order-$suffix"
  created_order_id=$(uid)
}

login campus d2-public-CAMPUS_USER "$d2_fixture_password"
create_report_and_order one "D4-2 electrical qualification required fixture one"
order_one=$created_order_id
set_snapshot=$(jq -er '.data.qualificationRequirementSetId' "$work/response.json")
[[ "$set_snapshot" == "$set_one" ]]
request root GET "/api/work-orders/$order_one/dispatch-candidates" 200
check --argjson id "$tech_id" 'any(.data.candidates[];.id==$id and .qualificationAssessment=="MISSING" and .requiredQualificationCount==1 and .matchedRequiredQualificationCount==0)'
check '.data.qualificationAssessmentConfigured==true and .data.forceDispatchRecommended==false'

# The server must block dispatch while a required credential is missing.
assignment_body=$(jq -nc --argjson t "$tech_id" \
  '{technicianUserId:$t,assignmentMode:"NORMAL",note:"Qualification gate test",reason:null,responseDeadline:null}')
request root POST "/api/work-orders/$order_one/assignments" 422 "$assignment_body" 0 d4-qualification-blocked
check '.error.code=="BUSINESS_RULE_VIOLATION"'

# The technician can submit evidence only for their own assigned service region.
valid_from=$(date -u +%Y-%m-%d)
valid_until=$(date -u -d '+365 days' +%Y-%m-%d)
submission=$(jq -nc --argjson q "$qualification_id" --argjson r "$region_a1" --arg from "$valid_from" --arg until "$valid_until" \
  '{qualificationId:$q,regionId:$r,credentialNumber:"D4-CERT-2026-001",validFrom:$from,validUntil:$until,evidenceDescription:"Certificate checked during the D4 qualification integration fixture."}')
login technician d4-qualification-tech "$fixture_password"
request technician POST "/api/technicians/$tech_id/qualifications" 201 "$submission" "" d4-qualification-submit-001
record_id=$(uid)
check '.data.status=="PENDING" and .data.rowVersion==0'
request technician POST "/api/technicians/$tech_id/qualifications" 404 \
  "$(jq -nc --argjson q "$qualification_id" --argjson r "$region_b1" --arg from "$valid_from" --arg until "$valid_until" \
    '{qualificationId:$q,regionId:$r,credentialNumber:"D4-CERT-INVALID-SCOPE",validFrom:$from,validUntil:$until,evidenceDescription:"This region is outside the technician service area."}')" "" d4-qualification-invalid-region
request technician GET "/api/technicians/$tech_id/qualifications" 200
check 'any(.data[];.id=='"$record_id"' and .status=="PENDING")'

# A different technician cannot read another technician's qualification record.
login other d4-technician-one "$fixture_password"
request other GET "/api/technicians/$tech_id/qualifications" 404

# A regional reviewer needs both qualification-review and scoped work-order read authority.
# The bootstrap administrator has both campus permissions and can approve the evidence.
review_body='{"decision":"APPROVE","reason":"Certificate number and validity were verified for the A1 service area."}'
login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
request root POST "/api/technician-qualification-records/$record_id/reviews" 200 "$review_body" 0 d4-qualification-review-001
check '.data.status=="VERIFIED" and .data.rowVersion==1 and .data.lastDecision=="APPROVE"'
# Retrying the same review with its original If-Match and key is a true idempotent replay.
request root POST "/api/technician-qualification-records/$record_id/reviews" 200 "$review_body" 0 d4-qualification-review-001
check '.data.status=="VERIFIED" and .data.rowVersion==1'
request root GET /api/technician-qualification-records/pending 200
check 'all(.data[];.id!='"$record_id"')'

request root GET "/api/work-orders/$order_one/dispatch-candidates" 200
check --argjson id "$tech_id" 'any(.data.candidates[];.id==$id and .qualificationAssessment=="MATCHED" and .requiredQualificationCount==1 and .matchedRequiredQualificationCount==1)'
request root POST "/api/work-orders/$order_one/assignments" 201 "$assignment_body" 0 d4-qualification-dispatch-001
check '.data.status=="PENDING_RESPONSE" and .data.workOrderStatus=="DISPATCHED"'

# Publish a new empty requirement set. The already-created work order must retain set v1.
request root PUT "/api/fault-category-versions/$global_version/qualification-requirements" 200 \
  '{"reason":"D4-2 integration: the new policy no longer requires this certificate for future work orders.","requirements":[]}' \
  1 d4-qualification-set-002
set_two=$(jq -er '.data.setId' "$work/response.json")
check '.data.setVersion==2 and (.data.requirements|length)==0'
request root GET "/api/work-orders/$order_one" 200
check --argjson set "$set_one" '.data.qualificationRequirementSetId==$set'

# The catalog entry can be retired after the current requirement set stops using it.
request root POST "/api/technician-qualifications/$qualification_id/status-changes" 200 \
  '{"reason":"The new requirement set no longer uses this credential for future work orders.","confirmed":true}' \
  0 d4-qualification-disable-001
check '.data.status=="DISABLED" and .data.rowVersion==1'

# Historical work orders still evaluate their bound v1 rules and verified evidence.
request root GET "/api/work-orders/$order_one/dispatch-candidates" 200
check --argjson id "$tech_id" 'any(.data.candidates[];.id==$id and .qualificationAssessment=="MATCHED")'

# A work order created after publication snapshots v2 and has no mandatory qualification.
login campus d2-public-CAMPUS_USER "$d2_fixture_password"
create_report_and_order two "D4-2 electrical qualification required fixture two"
order_two=$created_order_id
request root GET "/api/work-orders/$order_two" 200
check --argjson set "$set_two" '.data.qualificationRequirementSetId==$set'
request root GET "/api/work-orders/$order_two/dispatch-candidates" 200
check --argjson id "$tech_id" 'any(.data.candidates[];.id==$id and .qualificationAssessment=="NOT_REQUIRED" and .requiredQualificationCount==0)'
check '.data.qualificationAssessmentConfigured==true'

# Exercise the complete qualification lifecycle through the actual administrator and technician UIs.
export D4_BROWSER_TECHNICIAN_USERNAME=d4-qualification-tech
export D4_BROWSER_TECHNICIAN_PASSWORD="$fixture_password"
export D4_BROWSER_REGION_ID="$region_a1"
cd frontend
npx playwright test tests/qualifications.integration.spec.ts
cd ..

printf 'D4-2 qualification integration passed: %s HTTP checks plus evidence submission/review, scope isolation, dispatch gating, immutable rule snapshots and catalog retirement.\n' "$count"
