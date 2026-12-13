#!/usr/bin/env bash
# End-to-end D2-3 category/report API tests; run only after the isolated CI backend is ready.
set -Eeuo pipefail
echo "D2-3/D2-4 API preflight: GITHUB_ACTIONS=${GITHUB_ACTIONS:-unset}, D2_REPORTS_CI=${D2_REPORTS_CI:-unset}, DB_NAME=${DB_NAME:-unset}, DB_HOST=${DB_HOST:-unset}"
[[ "${GITHUB_ACTIONS:-}" == true && "${D2_REPORTS_CI:-}" == 1 ]]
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
  local -a args=(-sS --max-time 30 -X "$method" -b "$jar" -c "$jar" -o "$work/response.json" -w '%{http_code}')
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
    printf 'FAIL JSON assertion: %s; response=%s\\n' "$*" "$(cat "$work/response.json")" >&2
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
echo 'D2 report suite: bootstrap administrator authenticated.'
region_a1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_A1'")
region_b1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_B1'")
[[ -n "$region_a1" && -n "$region_b1" ]]
facility_id=$(sql "SELECT id FROM app.facilities WHERE name='D2 replacement light' AND status='ACTIVE' AND public_visible=true LIMIT 1")
facility_category=$(sql "SELECT category_id FROM app.facilities WHERE id=$facility_id")
[[ -n "$facility_id" && -n "$facility_category" ]]

# Global taxonomy: stable root/child identities and immutable version publication.
global_root_body='{"code":"D23_FAULT_ROOT","name":"D2-3 global root","root":true,"severityReference":"GENERAL","reason":"D2-3 CI global root"}'
request root POST /api/admin/fault-categories/global 201 "$global_root_body" "" d23-global-root
global_root=$(uid)
request root POST /api/admin/fault-categories/global 201 "$global_root_body" "" d23-global-root
[[ "$(uid)" == "$global_root" ]]
request root POST /api/admin/fault-categories/global 409 '{"code":"D23_FAULT_ROOT","name":"changed payload","parentId":null,"reason":"different request"}' "" d23-global-root

request root POST "/api/admin/fault-categories/global/$global_root/versions" 200 \
  '{"name":"D2-3 global root v2","severityReference":"HIGH","status":"ACTIVE","reason":"Publish global root v2"}' 0 d23-global-root-v2
request root POST "/api/admin/fault-categories/global/$global_root/versions" 409 \
  '{"name":"stale version","severityReference":"HIGH","status":"ACTIVE","reason":"stale"}' 0 d23-global-root-stale
global_root_version=$(sql "SELECT v.id FROM app.fault_category_versions v JOIN app.fault_categories c ON c.id=v.category_id WHERE c.id=$global_root AND v.version=c.current_version")

global_child_body=$(jq -nc --argjson p "$global_root" '{code:"D23_FAULT_CHILD",name:"D2-3 global child",root:false,parentId:$p,severityReference:"LOCAL",reason:"D2-3 CI global child"}')
request root POST /api/admin/fault-categories/global 201 "$global_child_body" "" d23-global-child
global_child=$(uid)
global_child_version=$(sql "SELECT v.id FROM app.fault_category_versions v JOIN app.fault_categories c ON c.id=v.category_id WHERE c.id=$global_child AND v.version=c.current_version")

# Three regional levels. Multiple regional identities intentionally share the same global mapping.
regional_root_body=$(jq -nc --argjson g "$global_root_version" '{code:"D23_REGION_ROOT",name:"D2-3 regional root",root:true,globalCategoryVersionId:$g,reason:"Regional root"}')
request root POST "/api/admin/regions/$region_a1/fault-categories" 201 "$regional_root_body" "" d23-region-root
regional_root=$(uid)
request root POST "/api/admin/regions/$region_a1/fault-categories" 201 "$regional_root_body" "" d23-region-root
[[ "$(uid)" == "$regional_root" ]]
regional_child_body=$(jq -nc --argjson p "$regional_root" --argjson g "$global_child_version" '{code:"D23_REGION_CHILD",name:"D2-3 regional child",root:false,parentId:$p,globalCategoryVersionId:$g,reason:"Regional child"}')
request root POST "/api/admin/regions/$region_a1/fault-categories" 201 "$regional_child_body" "" d23-region-child
regional_child=$(uid)
regional_leaf_body=$(jq -nc --argjson p "$regional_child" --argjson g "$global_root_version" '{code:"D23_REGION_LEAF",name:"D2-3 regional leaf",root:false,parentId:$p,globalCategoryVersionId:$g,reason:"Regional leaf"}')
request root POST "/api/admin/regions/$region_a1/fault-categories" 201 "$regional_leaf_body" "" d23-region-leaf
regional_leaf=$(uid)
regional_leaf_version=$(sql "SELECT v.id FROM app.region_fault_category_versions v JOIN app.region_fault_categories c ON c.id=v.category_id WHERE c.id=$regional_leaf AND v.version=c.current_version")
regional_root_two_body=$(jq -nc --argjson g "$global_root_version" '{code:"D23_REGION_ROOT_TWO",name:"D2-3 second regional root",root:true,globalCategoryVersionId:$g,reason:"Second root maps to same global"}')
request root POST "/api/admin/regions/$region_a1/fault-categories" 201 "$regional_root_two_body" "" d23-region-root-two
request root GET "/api/admin/regions/$region_a1/fault-categories" 200
check --argjson leaf "$regional_leaf" 'any(.data[];.id==$leaf and .level==3)'
request root GET "/api/fault-categories?regionId=$region_a1" 200
check '(.data|length)>=4'
check '([.data[].level]|index(3))!=null and (all(.data[];has("reason")|not))'
request root GET /api/report-options/regions 200
check --argjson a1 "$region_a1" 'any(.data[];.id==$a1)'

observed="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
# Regional configuration prevents a client from silently falling back to the global taxonomy.
global_fallback_a=$(jq -nc --argjson g "$global_child_version" --argjson r "$region_a1" --argjson fc "$facility_category" --arg observed "$observed" \
  '{facilityId:null,regionId:$r,facilityCategoryId:$fc,globalCategoryVersionId:$g,regionCategoryVersionId:null,observedAt:$observed,locationText:"A1 test site",description:"Global fallback must be rejected when regional taxonomy exists"}')
login campus d2-public-CAMPUS_USER "$fixture_password"
request campus POST /api/fault-reports 409 "$global_fallback_a" "" d23-fallback-denied

# Report with no facility: region/type/location are explicit; reporter and status are server-derived.
report_body=$(jq -nc --argjson r "$region_a1" --argjson fc "$facility_category" --argjson rv "$regional_leaf_version" --arg observed "$observed" \
  '{facilityId:null,regionId:$r,facilityCategoryId:$fc,globalCategoryVersionId:null,regionCategoryVersionId:$rv,observedAt:$observed,locationText:"A1 north entrance",componentText:"Lamp post 12",description:"D2-3 integration report requiring facility verification"}')
request campus POST /api/fault-reports 201 "$report_body" "" d23-report-create-001
report_id=$(uid)
report_no=$(jq -er '.data.reportNo' "$work/response.json")
request campus POST /api/fault-reports 201 "$report_body" "" d23-report-create-001
[[ "$(uid)" == "$report_id" && "$(jq -er '.data.reportNo' "$work/response.json")" == "$report_no" ]]
changed_report=$(jq -c '.description="changed body"' <<<"$report_body")
request campus POST /api/fault-reports 409 "$changed_report" "" d23-report-create-001
request campus GET '/api/fault-reports?page=1&size=20&regionId='"$region_a1" 200
check --argjson id "$report_id" 'any(.data.items[];.id==$id and .status=="PENDING_FACILITY_VERIFICATION")'
request campus GET "/api/fault-reports/$report_id" 200
check '.data.status=="PENDING_FACILITY_VERIFICATION" and .data.originalFacilityId==null and (has("data") and (.data|has("reporterDisplayName")|not))'

# Supplements are append-only and idempotent; a changed body cannot reuse the key.
request campus POST "/api/fault-reports/$report_id/supplements" 201 '{"content":"补充位置：入口东侧第三盏灯。"}' "" d23-supplement-001
supplement_id=$(uid)
request campus POST "/api/fault-reports/$report_id/supplements" 201 '{"content":"补充位置：入口东侧第三盏灯。"}' "" d23-supplement-001
[[ "$(uid)" == "$supplement_id" ]]
request campus POST "/api/fault-reports/$report_id/supplements" 409 '{"content":"different content"}' "" d23-supplement-001

# D2-4: upload is content-sniffed, normalized, private and idempotent.
echo 'D2-4: starting image validation, upload and download API checks.'
python3 scripts/tests/make-fault-image-fixtures.py "$work/images"
campus_jar="$work/campus.cookies"
campus_csrf=$(awk '$6=="XSRF-TOKEN"{print $7}' "$campus_jar" | tail -1)
upload_file() {
  local filename="$1" file="$2" expected="$3" key="$4" status
  status=$(curl -sS --max-time 30 -b "$campus_jar" -c "$campus_jar" \
    -H "X-XSRF-TOKEN: $campus_csrf" -H "Idempotency-Key: $key" \
    -F "file=@$file;filename=$filename;type=text/html" \
    -o "$work/response.json" -w '%{http_code}' \
    "$base/api/fault-reports/$report_id/attachments")
  if [[ "$status" != "$expected" ]]; then
    printf 'FAIL attachment upload %s: expected %s, received %s; response=%s\n' "$filename" "$expected" "$status" "$(cat "$work/response.json")" >&2
    if [[ -f /tmp/backend.log ]]; then tail -n 180 /tmp/backend.log >&2; fi
    exit 1
  fi
  count=$((count+1))
}
upload_file evidence.png "$work/images/evidence.png" 201 d24-attachment-001
attachment_id=$(uid)
check '.data.fileName=="evidence.png" and .data.mediaType=="image/png" and .data.width==1 and .data.height==1'
upload_file evidence.png "$work/images/evidence.png" 201 d24-attachment-001
[[ "$(uid)" == "$attachment_id" ]]
upload_file other.png "$work/images/other.png" 409 d24-attachment-001
upload_file fake.png "$work/images/fake.png" 422 d24-fake-image-001
upload_file mismatch.jpg "$work/images/mismatch.jpg" 422 d24-extension-mismatch
upload_file svg.png "$work/images/svg.png" 422 d24-svg-rejected
truncate -s $((10*1024*1024+1)) "$work/images/oversized.png"
upload_file oversized.png "$work/images/oversized.png" 413 d24-oversized-001
upload_file polyglot.png "$work/images/polyglot.png" 201 d24-polyglot-001
upload_file other.png "$work/images/other.png" 201 d24-quota-003
upload_file other.png "$work/images/other.png" 201 d24-quota-004
upload_file other.png "$work/images/other.png" 201 d24-quota-005
upload_file other.png "$work/images/other.png" 409 d24-quota-006
request campus GET "/api/fault-reports/$report_id/attachments" 200
check --argjson id "$attachment_id" '(.data|length)==5 and any(.data[];.id==$id and .fileName=="evidence.png" and .mediaType=="image/png") and all(.data[];(has("sha256")|not) and (has("storageKey")|not))'
download_status=$(curl -sS --max-time 30 -b "$campus_jar" -D "$work/download.headers" \
  -o "$work/download.png" -w '%{http_code}' \
  "$base/api/fault-reports/$report_id/attachments/$attachment_id/content")
[[ "$download_status" == 200 ]]
grep -qi '^Content-Type: image/png' "$work/download.headers"
grep -qi '^Content-Disposition: attachment;' "$work/download.headers"
grep -qi '^X-Content-Type-Options: nosniff' "$work/download.headers"
grep -qi '^Cache-Control: no-store' "$work/download.headers"
! grep -a -q '<script>' "$work/download.png"
count=$((count+1))

# A selected public facility derives its region and facility category from the server.
facility_report_body=$(jq -nc --argjson f "$facility_id" --argjson rv "$regional_leaf_version" --arg observed "$observed" \
  '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,observedAt:$observed,locationText:null,description:"D2-3 report against a selected public facility"}')
request campus POST /api/fault-reports 201 "$facility_report_body" "" d23-report-facility-001
facility_report_id=$(uid)
request campus POST /api/fault-reports 404 \
  "$(jq -nc --argjson f "$(sql "SELECT id FROM app.facilities WHERE name='D2 private light' AND status='ACTIVE' LIMIT 1")" --argjson rv "$regional_leaf_version" --arg observed "$observed" '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,observedAt:$observed,description:"private facility must not be reportable"}')" \
  "" d23-private-facility

# A region without regional taxonomy can use a current global category version.
global_report_body=$(jq -nc --argjson r "$region_b1" --argjson fc "$facility_category" --argjson gv "$global_child_version" --arg observed "$observed" \
  '{facilityId:null,regionId:$r,facilityCategoryId:$fc,globalCategoryVersionId:$gv,regionCategoryVersionId:null,observedAt:$observed,locationText:"B1 west gate",description:"Global fallback is allowed when no regional taxonomy exists"}')
request campus POST /api/fault-reports 201 "$global_report_body" "" d23-report-global-001
global_report_id=$(uid)

# Another campus user can neither read nor supplement the reporter's private report.
outsider_body=$(jq -nc --arg p "$fixture_password" '{username:"d2-report-outsider",displayName:"D2 Report Outsider",password:$p,roleCode:"CAMPUS_USER",regionIds:[],permissionCodes:[],email:"d2-report-outsider@example.invalid"}')
request root POST /api/users 201 "$outsider_body"
login outsider d2-report-outsider "$fixture_password"
request outsider GET "/api/fault-reports/$report_id" 404
request outsider GET "/api/fault-reports/$report_id/attachments" 404
outsider_download=$(curl -sS --max-time 30 -b "$work/outsider.cookies" -o "$work/outsider-download.json" -w '%{http_code}' "$base/api/fault-reports/$report_id/attachments/$attachment_id/content")
[[ "$outsider_download" == 404 ]]
request outsider POST "/api/fault-reports/$report_id/supplements" 404 '{"content":"not mine"}' "" d23-outsider-supplement
request outsider GET /api/fault-reports 200
check '.data.total==0'

# A regional business administrator receives only explicitly delegated report/category permissions.
regional_admin_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d2-report-regional",displayName:"D2 Report Regional Admin",password:$p,roleCode:"BUSINESS_ADMIN",regionIds:[$r],permissionCodes:["FAULT_REPORT_READ","FAULT_REPORT_REVIEW","FAULT_CATEGORY_MANAGE"],email:"d2-report-regional@example.invalid"}')
request root POST /api/users 201 "$regional_admin_body"
login regional d2-report-regional "$fixture_password"
request regional GET "/api/fault-reports/$report_id/attachments" 200
check --argjson id "$attachment_id" 'any(.data[];.id==$id)'
regional_download=$(curl -sS --max-time 30 -b "$work/regional.cookies" -o "$work/regional-download.png" -w '%{http_code}' "$base/api/fault-reports/$report_id/attachments/$attachment_id/content")
[[ "$regional_download" == 200 ]]
request regional GET "/api/fault-reports/$global_report_id/attachments" 404
request regional GET "/api/fault-reports?regionId=$region_a1" 200
check '.data.total>=2'
request regional GET "/api/fault-reports?regionId=$region_b1" 404
request regional GET "/api/fault-reports/$global_report_id" 404
request regional POST "/api/fault-reports/$global_report_id/reviews" 404 '{"decision":"REJECT","reason":"cross-region review must fail","publicRejectReason":"not allowed"}' 0 d23-cross-region-review
request regional GET "/api/admin/regions/$region_a1/fault-categories" 200
request regional GET /api/admin/fault-categories/global 403

# Regional administrator can begin review only inside A1; root administrator completes facility verification and rejection.
request root POST "/api/fault-reports/$report_id/reviews" 200 \
  '{"decision":"VERIFY_FACILITY","reason":"Same-region public facility verified","internalNote":"PRIVATE-VERIFY-NOTE","verifiedFacilityId":'"$facility_id"'}' 0 d23-review-verify-001
verify_review_id=$(uid)
request root POST "/api/fault-reports/$report_id/reviews" 200 \
  '{"decision":"VERIFY_FACILITY","reason":"Same-region public facility verified","internalNote":"PRIVATE-VERIFY-NOTE","verifiedFacilityId":'"$facility_id"'}' 0 d23-review-verify-001
[[ "$(uid)" == "$verify_review_id" ]]
request regional POST "/api/fault-reports/$report_id/reviews" 200 \
  '{"decision":"BEGIN_REVIEW","reason":"Regional administrator begins review"}' 1 d23-review-begin-001
begin_review_id=$(uid)
request root POST "/api/fault-reports/$report_id/reviews" 200 \
  '{"decision":"REJECT","reason":"Evidence is insufficient","internalNote":"PRIVATE-REVIEW-SECRET","publicRejectReason":"请补充更清晰的故障位置与现场信息。"}' 2 d23-review-reject-001
request campus GET "/api/fault-reports/$report_id" 200
check '.data.status=="REJECTED" and any(.data.reviews[];.publicRejectReason=="请补充更清晰的故障位置与现场信息。")'
if jq -e '..|strings|select(test("PRIVATE-REVIEW-SECRET|PRIVATE-VERIFY-NOTE"))' "$work/response.json" >/dev/null; then
  echo "FAIL: internal review notes leaked to the campus user." >&2; exit 1
fi
request root GET "/api/fault-reports/$report_id" 200
check 'any(.data.reviews[];.internalNote=="PRIVATE-REVIEW-SECRET")'
request campus POST "/api/fault-reports/$report_id/supplements" 409 '{"content":"cannot supplement after rejection"}' "" d23-supplement-after-reject
upload_file after-reject.png "$work/images/evidence.png" 409 d24-attachment-after-reject

# Version preconditions, technician isolation and public projection.
request root POST "/api/fault-reports/$report_id/reviews" 428 '{"decision":"REJECT","reason":"missing version","publicRejectReason":"no"}' "" d23-review-no-version
request root POST "/api/fault-reports/$report_id/reviews" 409 '{"decision":"REJECT","reason":"stale version","publicRejectReason":"stale"}' 0 d23-review-stale
login technician d2-public-TECHNICIAN "$fixture_password"
request technician GET /api/fault-reports 403
request technician GET "/api/fault-reports/$report_id" 403
request technician GET "/api/fault-reports/$report_id/attachments" 403
technician_download=$(curl -sS --max-time 30 -b "$work/technician.cookies" -o "$work/technician-download.json" -w '%{http_code}' "$base/api/fault-reports/$report_id/attachments/$attachment_id/content")
[[ "$technician_download" == 403 ]]
request technician POST /api/fault-reports 403 "$report_body" "" d23-technician-create
request technician POST "/api/fault-reports/$report_id/reviews" 403 '{"decision":"REJECT","reason":"not allowed","publicRejectReason":"not allowed"}' 3 d23-technician-review

printf 'D2-3/D2-4 integration: %s HTTP status checks passed; category versioning, mapping, idempotency, private reports, scoped admin review and public/internal DTO projection verified.\n' "$count"

# Real browser-to-backend flow against the same ephemeral PostGIS + Spring Boot instance.
export D2_REPORT_USER=d2-public-CAMPUS_USER
export D2_REPORT_PASSWORD="$fixture_password"
export D2_REPORT_REGION_ID="$region_a1"
export D2_REPORT_FACILITY_ID="$facility_id"
export D2_REPORT_FACILITY_CATEGORY_ID="$facility_category"
export D2_REPORT_CATEGORY_VERSION_ID="$regional_leaf_version"
export D2_REPORT_BROWSER_DESCRIPTION="D2-3 browser report fixture $(date -u +%s)"
cd frontend
npx playwright test tests/fault-reports.integration.spec.ts
D3_WORK_ORDERS_CI=1 bash ../scripts/tests/d3-work-orders.sh
