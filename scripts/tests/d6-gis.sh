#!/usr/bin/env bash
# D6 GIS integration: role-scoped vector map, PostGIS nearby search, public heatmap suppression,
# current-coordinate quality issues and immutable work-order spatial snapshots.
set -Eeuo pipefail
[[ "$GITHUB_ACTIONS" == true && "$D6_GIS_CI" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_NAME" == campus_ops_db && "$DB_HOST" == localhost ]]
: "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD" "$DB_PASSWORD"
work=$(mktemp -d)
cleanup_d6_gis() {
  local status=$?
  trap - EXIT
  if [[ "$status" -ne 0 && -f /tmp/backend.log ]]; then
    echo "=== Backend log tail after D6 GIS integration failure ===" >&2
    tail -n 260 /tmp/backend.log >&2
  fi
  rm -rf "$work"
  exit "$status"
}
trap cleanup_d6_gis EXIT
base="http://localhost:8080"
if [[ -v BACKEND_BASE_URL ]]; then base="$BACKEND_BASE_URL"; fi
fixture_password='D2TestOnly-2026-Strong!'
count=0

request() {
  local actor="$1" method="$2" path="$3" expected="$4"
  local body="" version="" key="" jar token status
  if [[ "$#" -ge 5 ]]; then body="$5"; fi
  if [[ "$#" -ge 6 ]]; then version="$6"; fi
  if [[ "$#" -ge 7 ]]; then key="$7"; fi
  jar="$work/$actor.cookies"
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
    if [[ -f /tmp/backend.log ]]; then tail -n 220 /tmp/backend.log >&2; fi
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
region_a=$(sql "SELECT id FROM app.regions WHERE region_code='D2_A'")
region_a1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_A1'")
region_b1=$(sql "SELECT id FROM app.regions WHERE region_code='D2_B1'")
category_id=$(sql "SELECT category_id FROM app.facilities WHERE name='D2 replacement light' AND status='ACTIVE' ORDER BY id DESC LIMIT 1")
regional_leaf_version=$(sql "SELECT v.id FROM app.region_fault_category_versions v JOIN app.region_fault_categories c ON c.id=v.category_id WHERE c.code='D23_REGION_LEAF' AND c.region_id=$region_a1 AND v.version=c.current_version")
public_facility_id=$(sql "SELECT id FROM app.facilities WHERE name='D2 replacement light' AND status='ACTIVE' ORDER BY id DESC LIMIT 1")
public_facility_no=$(sql "SELECT facility_no FROM app.facilities WHERE id=$public_facility_id")
private_facility_id=$(sql "SELECT id FROM app.facilities WHERE name='D2 private light' AND status='ACTIVE' ORDER BY id DESC LIMIT 1")
[[ -n "$region_a" && -n "$region_a1" && -n "$region_b1" && -n "$category_id" && -n "$regional_leaf_version" && -n "$public_facility_id" && -n "$private_facility_id" ]]

empty_region_body=$(jq -nc --argjson p "$region_a" \
  '{code:"D6_EMPTY",name:"D6 empty heatmap fixture",parentId:$p,reason:"D6 public small-sample suppression integration fixture"}')
request root POST /api/regions 201 "$empty_region_body" "" d6-empty-region-001
empty_region=$(uid)

acceptor_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d6-gis-acceptor",displayName:"D6 GIS Acceptor",password:$p,roleCode:"ACCEPTOR",
    regionIds:[$r],permissionCodes:[],email:"d6-gis-acceptor@example.invalid"}')
request root POST /api/users 201 "$acceptor_body"
acceptor_id=$(uid)

observed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
facility_body=$(jq -nc --arg name "D6 GIS snapshot facility" --argjson c "$category_id" \
  --argjson r "$region_a1" --arg now "$observed" \
  '{name:$name,categoryId:$c,regionId:$r,locationText:"D6 synthetic A1 site",installedOn:"2026-01-01",
    responsibleDepartment:"D6 CI",internalNote:"D6-PRIVATE-MARKER",publicVisible:true,reason:"D6 GIS integration fixture",
    location:{longitude:120.6,latitude:30.6,source:"D6 synthetic CI fixture",collectedAt:$now,
      accuracyNote:"Synthetic integration coordinate; not a real campus location",verified:true}}')
request root POST /api/facilities 201 "$facility_body" "" d6-facility-create-001
facility_id=$(uid)

login campus d2-public-CAMPUS_USER "$fixture_password"
report_body=$(jq -nc --argjson f "$facility_id" --argjson rv "$regional_leaf_version" --arg observed "$observed" \
  '{facilityId:$f,regionId:null,facilityCategoryId:null,globalCategoryVersionId:null,regionCategoryVersionId:$rv,
    observedAt:$observed,locationText:null,componentText:"D6 spatial snapshot fixture",
    description:"D6 integration: separately reviewed fault event for immutable GIS snapshot testing"}')
request campus POST /api/fault-reports 201 "$report_body" "" d6-report-create-001
report_id=$(uid)
request root POST "/api/fault-reports/$report_id/reviews" 200 \
  '{"decision":"BEGIN_REVIEW","reason":"D6 integration: review as a distinct fault event."}' 0 d6-report-review-001
request root GET "/api/fault-reports/$report_id/duplicate-candidates" 200
candidate_ids=$(jq -c '[.data[].workOrderId]' "$work/response.json")
work_order_body=$(jq -nc --argjson r "$report_id" --argjson a "$acceptor_id" --argjson c "$candidate_ids" \
  '{reportId:$r,priority:"NORMAL",acceptanceUserId:$a,reason:"D6 fixture is a separately verified event; reviewed existing candidates.",reviewedCandidateIds:$c}')
request root POST /api/work-orders 201 "$work_order_body" 1 d6-work-order-create-001
work_order_id=$(uid)

snapshot_before=$(sql "SELECT coordinate_verification_snapshot||'|'||
  round(public.ST_X(facility_point_snapshot)::numeric,1)::text||'|'||
  round(public.ST_Y(facility_point_snapshot)::numeric,1)::text
  FROM app.work_orders WHERE id=$work_order_id")
if [[ "$snapshot_before" != "VERIFIED|120.6|30.6" ]]; then
  echo "FAIL: new work order did not capture the expected verified WGS84 point: $snapshot_before" >&2
  exit 1
fi
snapshot_location_id=$(sql "SELECT facility_location_history_id FROM app.work_orders WHERE id=$work_order_id")
snapshot_boundary_id=$(sql "SELECT region_boundary_version_id FROM app.work_orders WHERE id=$work_order_id")
snapshot_boundary_version=$(sql "SELECT version FROM app.region_boundary_versions WHERE id=$snapshot_boundary_id")
snapshot_created_epoch=$(sql "SELECT floor(extract(epoch FROM created_at))::bigint FROM app.work_orders WHERE id=$work_order_id")
[[ -n "$snapshot_location_id" && -n "$snapshot_boundary_id" && -n "$snapshot_boundary_version" ]]

# G12: publish a new region boundary after this work order was created.
# Historical heatmap queries must keep the old polygon and old event assignment.
sleep 2
boundary_body=$(jq -nc '{
  geometry:{type:"Polygon",coordinates:[[[120.55,30.55],[120.65,30.55],[120.65,30.65],[120.55,30.65],[120.55,30.55]]]},
  source:"D6 synthetic CI boundary version",
  reason:"G12 verifies historical heatmaps retain the boundary effective when the work order was created.",
  confirmed:true
}')
request root POST "/api/regions/$region_a1/boundary-versions" 201 "$boundary_body" "" d6-boundary-version-002
new_boundary_id=$(uid)
[[ "$new_boundary_id" != "$snapshot_boundary_id" ]]
new_boundary_version=$(sql "SELECT version FROM app.region_boundary_versions WHERE id=$new_boundary_id")
boundary_effective_epoch=$(sql "SELECT floor(extract(epoch FROM effective_from))::bigint FROM app.region_boundary_versions WHERE id=$new_boundary_id")
historical_from=$(date -u -d "@$((snapshot_created_epoch - 60))" +%Y-%m-%dT%H:%M:%SZ)
historical_to=$(date -u -d "@$((boundary_effective_epoch - 1))" +%Y-%m-%dT%H:%M:%SZ)
[[ "$snapshot_created_epoch" -lt "$boundary_effective_epoch" ]]
request root GET "/api/gis/heatmap?from=$historical_from&to=$historical_to&metric=EVENT_COUNT" 200
check --argjson r "$region_a1" --argjson b "$snapshot_boundary_id" --argjson v "$snapshot_boundary_version" \
  'any(.data.regions[];.regionId==$r and .boundaryVersionId==$b and .boundaryVersion==$v and .eventCount>=1 and .geometry!=null)'
check --argjson r "$region_a1" --argjson b "$new_boundary_id" \
  'any(.data.regions[];.regionId==$r and .boundaryVersionId==$b and .currentBoundaryVersion==true and (.eventCount==0 or .eventCount==null))'
[[ "$(sql "SELECT region_boundary_version_id FROM app.work_orders WHERE id=$work_order_id")" == "$snapshot_boundary_id" ]]

current_from=$(date -u -d "@$boundary_effective_epoch" +%Y-%m-%dT%H:%M:%SZ)
sleep 1
current_to=$(date -u +%Y-%m-%dT%H:%M:%SZ)
request root GET "/api/gis/heatmap?from=$current_from&to=$current_to&metric=EVENT_COUNT" 200
check --argjson r "$region_a1" --argjson b "$new_boundary_id" --argjson v "$new_boundary_version" \
  'any(.data.regions[];.regionId==$r and .boundaryVersionId==$b and .boundaryVersion==$v and .currentBoundaryVersion==true)'
[[ "$(sql "SELECT region_boundary_version_id FROM app.work_orders WHERE id=$work_order_id")" == "$snapshot_boundary_id" ]]

facility_version=$(sql "SELECT row_version FROM app.facilities WHERE id=$facility_id")
moved_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
move_body=$(jq -nc --argjson r "$region_a1" --arg time "$moved_at" \
  '{regionId:$r,locationText:"D6 synthetic point moved outside its assigned leaf region",
    location:{longitude:121.5,latitude:31.5,source:"D6 synthetic CI fixture",collectedAt:$time,
      accuracyNote:"Synthetic integration coordinate; not a real campus location",verified:false},
    reason:"D6 verifies later facility location changes never rewrite historical work-order coordinates."}')
request root POST "/api/facilities/$facility_id/location-records" 201 "$move_body" "$facility_version" d6-location-change-001

snapshot_after=$(sql "SELECT coordinate_verification_snapshot||'|'||
  round(public.ST_X(facility_point_snapshot)::numeric,1)::text||'|'||
  round(public.ST_Y(facility_point_snapshot)::numeric,1)::text||'|'||facility_location_history_id
  FROM app.work_orders WHERE id=$work_order_id")
[[ "$snapshot_after" == "VERIFIED|120.6|30.6|$snapshot_location_id" ]]
[[ "$(sql "SELECT region_boundary_version_id FROM app.work_orders WHERE id=$work_order_id")" == "$snapshot_boundary_id" ]]
[[ "$(sql "SELECT quality_issue FROM app.facility_location_history WHERE facility_id=$facility_id ORDER BY id DESC LIMIT 1")" == "OUTSIDE_OR_ON_REGION_BOUNDARY" ]]
[[ "$(sql "SELECT count(*) FROM app.gis_data_quality_issues WHERE facility_id=$facility_id AND status='OPEN' AND issue_code='OUTSIDE_OR_ON_REGION_BOUNDARY'")" -ge 1 ]]

request root GET /api/gis/map 200
request root GET /api/gis/map-data 200
check '.data.roleCode=="BUSINESS_ADMIN"'
request root GET "/api/gis/map?regionId=$region_a1" 200
check --argjson f "$facility_id" 'any(.data.facilities.features[];.id==$f)'
check --argjson o "$work_order_id" 'any(.data.workOrders.features[];.id==$o)'
check --argjson r "$region_a1" 'all(.data.facilities.features[];.properties.regionId==$r)'
check --argjson r "$region_a1" 'all(.data.workOrders.features[];.properties.regionId==$r)'
request root GET /api/gis/map 200
request root GET "/api/gis/regions/$region_a1/statistics?period=30d&metric=EVENT_COUNT" 200
check --argjson r "$region_a1" 'any(.data.regions[];.regionId==$r)'
# Restore the map response after the region-statistics request before asserting map features.
request root GET /api/gis/map 200
check --argjson f "$facility_id" \
  'any(.data.facilities.features[];.id==$f and .properties.verification=="UNVERIFIED" and .geometry.coordinates[0]==121.5 and .geometry.coordinates[1]==31.5)'
check '(.data.summary|has("verifiedFacilityCount")) and (.data.summary|has("unverifiedFacilityCount")) and (.data.summary|has("openDataQualityIssueCount"))'
check --argjson o "$work_order_id" \
  'any(.data.workOrders.features[];.id==$o and .properties.verification=="VERIFIED" and .geometry.coordinates[0]==120.6 and .geometry.coordinates[1]==30.6)'
check --argjson f "$facility_id" \
  'any(.data.dataQualityIssues.features[];.properties.facilityId==$f and .properties.issueCode=="OUTSIDE_OR_ON_REGION_BOUNDARY")'

request campus GET /api/gis/map 200
check --argjson f "$facility_id" \
  'any(.data.facilities.features[];.id==$f and (.properties|has("verification")|not) and .geometry==null)'
check '(.data.summary|has("unverifiedFacilityCount")|not) and (.data.summary|has("openDataQualityIssueCount")|not)'
check '(.data.summary|has("verifiedFacilityCount")|not) and (.data.summary|has("unverifiedFacilityCount")|not) and (.data.summary|has("openDataQualityIssueCount")|not)'
check --argjson p "$private_facility_id" 'all(.data.facilities.features[];.id!=$p)'
check '(.data.workOrders.features|length)==0 and (.data.dataQualityIssues.features|length)==0'
check 'all(.data.facilities.features[]; (has("internalNote")|not) and (has("qualityIssue")|not) and (has("longitude")|not) and (has("latitude")|not))'

# The technician sees only current active assignments, even when a closed order retains the historical technician pointer.
technician_password='D4TestOnly-2026-Strong!'
tech_id=$(sql "SELECT id FROM app.users WHERE username='d4-qualification-tech' AND role_code='TECHNICIAN' AND status='ACTIVE'")
closed_tech_orders=$(sql "SELECT count(*) FROM app.work_orders WHERE current_technician_user_id=$tech_id AND region_id_snapshot=$region_a1 AND status='CLOSED'")
[[ -n "$tech_id" && "$closed_tech_orders" -ge 1 ]]
tech_assignment_body=$(jq -nc --argjson t "$tech_id" '{technicianUserId:$t,assignmentMode:"NORMAL",note:"D6 GIS active-assignment map scope test",reason:null,responseDeadline:null}')
tech_order_version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$work_order_id")
request root POST "/api/work-orders/$work_order_id/assignments" 201 "$tech_assignment_body" "$tech_order_version" d6-gis-tech-dispatch-001
tech_assignment_id=$(uid)
login technician d4-qualification-tech "$technician_password"
request technician POST "/api/work-orders/$work_order_id/assignments/$tech_assignment_id/response" 200 '{"decision":"ACCEPT","reason":null}' "" d6-gis-tech-accept-001
request technician GET /api/gis/map 200
check --argjson o "$work_order_id" 'any(.data.workOrders.features[];.id==$o and .properties.status=="DISPATCHED")'
check 'all(.data.workOrders.features[]; (.properties|has("verification")|not))'
check 'all(.data.facilities.features[]; (.properties|has("verification")|not))'
check '(.data.summary|has("verifiedFacilityCount")|not) and (.data.summary|has("unverifiedFacilityCount")|not) and (.data.summary|has("openDataQualityIssueCount")|not)'
request technician GET '/api/gis/map?workOrderStatus=CLOSED' 200
check 'all(.data.workOrders.features[];.properties.status!="CLOSED")'
request root GET /api/gis/map 200

# An active acceptance assignment is not enough: the work order must have reached PENDING_ACCEPTANCE.
login acceptor d6-gis-acceptor "$fixture_password"
request acceptor GET /api/gis/map 200
check '.data.roleCode=="ACCEPTOR"'
check '(.data.workOrders.features|length)==0 and (.data.facilities.features|length)==0'
request acceptor GET '/api/gis/heatmap?period=30d' 403

request campus GET '/api/gis/heatmap?period=30d&metric=EVENT_COUNT' 200
check '(.data.summary|has("coordinateCoveragePercent")|not) and all(.data.regions[]; (has("coordinateCoveragePercent")|not) and (has("coordinateVerifiedCount")|not) and (has("coordinateFacilityCount")|not))'
check --argjson r "$empty_region" \
  'any(.data.regions[];.regionId==$r and .suppressed==true and .eventCount==null and .value==null)'
check '.data.summary.totalMetricValue==null and .data.summary.suppressedRegionCount>=1'
check 'all(.data.regions[]; .eventCount==null or .eventCount>=3)'
check 'all(.data.regions[]; .affectedFacilityCount==null or .affectedFacilityCount>=3)'
check 'all(.data.regions[]; .openWorkOrderCount==null or .openWorkOrderCount>=3)'
check '.data.summary.totalOpenWorkOrderCount==null or .data.summary.totalOpenWorkOrderCount>=3'
check 'all(.data.trend[]; .eventCount==null or .eventCount>=3)'
check 'all(.data.faultCategoryDistribution[]; .eventCount>=3)'
check '.data.summary.totalEventCount==null or ([.data.regions[]|select(.eventCount!=null)|.eventCount]|add//0)==.data.summary.totalEventCount'
check '.data.summary.totalEventCount==null or ([.data.faultCategoryDistribution[].eventCount]|add//0)==.data.summary.totalEventCount'
check '.data.summary.totalEventCount==null or ([.data.trend[]|select(.eventCount!=null)|.eventCount]|add//0)==.data.summary.totalEventCount'
request campus GET "/api/gis/heatmap?regionId=$region_a1&period=30d&metric=EVENT_COUNT" 200
check '.data.summary.totalEventCount==null or ([.data.regions[]|select(.eventCount!=null)|.eventCount]|add//0)==.data.summary.totalEventCount'
check '.data.summary.totalEventCount==null or ([.data.faultCategoryDistribution[].eventCount]|add//0)==.data.summary.totalEventCount'
check '.data.summary.totalEventCount==null or ([.data.trend[]|select(.eventCount!=null)|.eventCount]|add//0)==.data.summary.totalEventCount'

request root GET '/api/gis/heatmap?period=30d&metric=EVENT_COUNT' 200
check '.data.summary|has("coordinateCoveragePercent")'
check 'all(.data.regions[]; has("coordinateCoveragePercent") and has("coordinateVerifiedCount") and has("coordinateFacilityCount"))'
check --argjson r "$region_a1" 'any(.data.regions[];.regionId==$r and .eventCount>=1)'
request root GET '/api/gis/heatmap?period=30d&metric=EVENT_RATE_PER_100' 200
check --argjson r "$region_a1" 'any(.data.regions[];.regionId==$r and .eventRatePer100Facilities>0)'
request root GET '/api/gis/heatmap?period=30d&metric=OPEN_WORK_ORDERS' 200
check --argjson r "$region_a1" 'any(.data.regions[];.regionId==$r and .openWorkOrderCount>=1)'
check '.data.summary.totalMetricValue>=1'

# The D2 replacement fixture was verified against the previous boundary version.
# G12 intentionally publishes a new polygon that no longer contains that old point,
# so nearby search must not return it. Create a fresh verified point inside the current
# boundary to test the 300m PostGIS query without weakening boundary-version checks.
nearby_observed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
nearby_body=$(jq -nc --arg name "D6 nearby current-boundary facility" --argjson c "$category_id" \
  --argjson r "$region_a1" --arg now "$nearby_observed" \
  '{name:$name,categoryId:$c,regionId:$r,locationText:"D6 current-boundary nearby fixture",installedOn:"2026-01-01",
    responsibleDepartment:"D6 CI",internalNote:"D6-NEARBY-PRIVATE-MARKER",publicVisible:true,reason:"D6 nearby search uses a current-boundary verified fixture",
    location:{longitude:120.6,latitude:30.6,source:"D6 synthetic CI fixture",collectedAt:$now,
      accuracyNote:"Synthetic integration coordinate; not a real campus location",verified:true}}')
request root POST /api/facilities 201 "$nearby_body" "" d6-nearby-facility-create-001
nearby_facility_id=$(uid)
nearby_facility_no=$(sql "SELECT facility_no FROM app.facilities WHERE id=$nearby_facility_id")

# The stale D2 point must not be returned even when searching at its old coordinate.
request root GET '/api/gis/nearby?longitude=120.5&latitude=30.5&radiusMeters=300' 200
check --arg no "$public_facility_no" 'all(.data[];.facilityNo!=$no)'

request root GET '/api/gis/nearby?longitude=120.6&latitude=30.6&radiusMeters=300' 200
check --arg no "$nearby_facility_no" 'any(.data[];.facilityNo==$no and .distanceMeters>=0 and .distanceMeters<=300)'
request campus GET '/api/gis/nearby?longitude=120.6&latitude=30.6&radiusMeters=300' 403

scoped_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d6-regional-admin",displayName:"D6 Scoped GIS Administrator",password:$p,roleCode:"BUSINESS_ADMIN",
    regionIds:[$r],permissionCodes:["REGION_READ","FACILITY_READ","WORK_ORDER_READ_SCOPED","GIS_READ"],
    email:"d6-regional-admin@example.invalid"}')
request root POST /api/users 201 "$scoped_body"
login scoped d6-regional-admin "$fixture_password"
request scoped GET /api/gis/map 200
check --argjson r "$region_a1" 'all(.data.facilities.features[];.properties.regionId==$r)'
check --argjson r "$region_a1" 'all(.data.workOrders.features[];.properties.regionId==$r)'
request scoped GET "/api/gis/map?regionId=$region_b1" 404
request scoped GET "/api/gis/regions/$region_b1/statistics?period=30d" 404
request scoped GET /api/gis/data-quality 200
check --argjson r "$region_a1" 'all(.data[];.regionId==$r)'
partial_scope_body=$(jq -nc --arg p "$fixture_password" --argjson r "$region_a1" \
  '{username:"d6-facility-only-admin",displayName:"D6 Facility-only GIS Administrator",password:$p,roleCode:"BUSINESS_ADMIN",
    regionIds:[$r],permissionCodes:["REGION_READ","FACILITY_READ","GIS_READ"],
    email:"d6-facility-only-admin@example.invalid"}')
request root POST /api/users 201 "$partial_scope_body"
login partial d6-facility-only-admin "$fixture_password"
request partial GET "/api/gis/map?regionId=$region_a1" 200
check --argjson r "$region_a1" 'any(.data.facilities.features[];.properties.regionId==$r)'
check '(.data.boundaries.features|length)>0 and (.data.workOrders.features|length)==0'

request root GET '/api/gis/map?minLongitude=200&minLatitude=30&maxLongitude=201&maxLatitude=31' 400
request root GET '/api/gis/heatmap?from=2024-01-01T00:00:00Z&to=2026-12-14T00:00:00Z' 400
request anonymous GET /api/gis/map 401

[[ "$(sql "SELECT has_table_privilege(current_user,'app.gis_data_quality_issues','SELECT')")" == "t" ]]
[[ "$(sql "SELECT has_table_privilege(current_user,'app.gis_data_quality_issues','INSERT')")" == "f" ]]
[[ "$(sql "SELECT has_table_privilege(current_user,'app.gis_data_quality_issues','UPDATE')")" == "f" ]]
[[ "$(sql "SELECT has_table_privilege(current_user,'app.gis_data_quality_issues','DELETE')")" == "f" ]]

printf 'D6 GIS integration passed: %s HTTP checks; scoped GeoJSON, PostGIS nearby search, public small-sample suppression, coordinate quality ledger and immutable work-order spatial snapshots verified.\n' "$count"
