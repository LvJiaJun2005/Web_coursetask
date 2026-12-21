#!/usr/bin/env bash
# Run only against the disposable CI database and local backend.
set -Eeuo pipefail
: "${D2_CATALOG_CI:?Run only in an isolated CI environment}"
[[ "$D2_CATALOG_CI" == "1" && "$DB_NAME" == "campus_ops_db" && "${DB_HOST:-localhost}" == "localhost" ]]
: "${BOOTSTRAP_ADMIN_USERNAME:?}" "${BOOTSTRAP_ADMIN_PASSWORD:?}" "${PGPASSWORD:?}"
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
        printf 'FAIL %s %s %s: expected %s, received %s; code=%s\n' "$actor" "$method" "$path" "$expected" "$status" "$(jq -r '.error.code // .error // "unknown"' "$work/response.json" 2>/dev/null || true)" >&2
        exit 1
    fi
    count=$((count+1))
}
check() { jq -e "$@" "$work/response.json" >/dev/null; }
login() {
    request "$1" GET /api/auth/csrf 200
    request "$1" POST /api/auth/login 200 "$(jq -nc --arg u "$2" --arg p "$3" '{username:$u,password:$p}')"
    check '.authenticated == true and (.userId | type == "number") and (has("sessionId")|not) and (has("passwordHash")|not)'
}
sql() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" -c "$1"; }
create() {
    local actor="$1" username="$2" role="$3" regions="$4" codes="$5" expected="${6:-201}"
    request "$actor" POST /api/users "$expected" "$(jq -nc --arg u "$username" --arg p "$fixture_password" --arg role "$role" --argjson regions "$regions" --argjson codes "$codes" \
      '{username:$u,displayName:$u,password:$p,roleCode:$role,regionIds:$regions,permissionCodes:$codes,email:($u+"@example.invalid")}')"
}
grant() {
    local actor="$1" recipient="$2" region="$3" codes="$4" expected="$5" until="${6:-}"
    local now=$(date -u +%Y-%m-%dT%H:%M:%S.%NZ)
    request "$actor" POST /api/admin/region-grants "$expected" "$(jq -nc --argjson user "$recipient" --argjson region "$region" --arg from "$now" --arg until "$until" --argjson codes "$codes" \
      '{businessAdminUserId:$user,regionId:$region,permissionCodes:$codes,validFrom:$from,validTo:(if $until=="" then null else $until end),reason:"D1-5 isolated grant"}')"
}
uid() { jq -er '.data.id' "$work/response.json"; }

login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
root=$(sql "SELECT id FROM app.regions WHERE region_code='CAMPUS_ROOT'")
region() {
  local actor="$1" code="$2" name="$3" parent="$4" expected="$5"
  request "$actor" POST /api/regions "$expected" "$(jq -nc --arg c "$code" --arg n "$name" --argjson p "$parent" '{code:$c,name:$n,parentId:$p,reason:"CI region"}')" "" "region-$code"
}
region root D2_A 'Catalog A' "$root" 201; a=$(uid)
region root D2_B 'Catalog B' "$root" 201; b=$(uid)
region root D2_A1 'Catalog A1' "$a" 201; a1=$(uid)
region root D2_B1 'Catalog B1' "$b" 201; b1=$(uid)
region root D2_A_TOO_DEEP 'Too deep' "$a1" 409
request root PATCH "/api/regions/$a1" 200 '{"name":"Catalog A1 renamed","reason":"CI rename"}' 0
request root GET "/api/regions/$a1/history" 200
check 'length==2 and .[0].version==1'
request root POST /api/facility-categories 201 '{"code":"D2_FIXTURE","name":"CI catalog category","reason":"CI category"}' "" "category-d2"
cat=$(uid)
request root POST /api/facility-categories 201 "$(jq -nc --argjson c "$cat" '{code:"D2_FIXTURE_CHILD",name:"CI category leaf",parentId:$c,reason:"CI child"}')" "" "category-child-d2"
child=$(uid)
request root PATCH "/api/facility-categories/$child" 200 '{"name":"CI category renamed","status":"ACTIVE","reason":"CI version","confirmed":true}' 0
request root GET "/api/facility-categories/$child/history" 200
check 'length==2 and .[0].version==1'
request root PATCH "/api/facility-categories/$cat" 409 '{"name":"CI catalog category","status":"DISABLED","reason":"blocked active child","confirmed":true}' 0
boundary() {
  local id="$1" geom="$2" key="$3" expected="$4"
  request root POST "/api/regions/$id/boundary-versions" "$expected" "$(jq -nc --argjson g "$geom" '{geometry:$g,source:"CI synthetic geometry",reason:"CI boundary",confirmed:true}')" "" "$key"
}
campus_geo='{"type":"Polygon","coordinates":[[[120,30],[122,30],[122,32],[120,32],[120,30]]]}'
a_geo='{"type":"Polygon","coordinates":[[[120.1,30.1],[120.9,30.1],[120.9,30.9],[120.1,30.9],[120.1,30.1]]]}'
b_geo='{"type":"Polygon","coordinates":[[[121.1,31.1],[121.9,31.1],[121.9,31.9],[121.1,31.9],[121.1,31.1]]]}'
boundary "$root" "$campus_geo" boundary-root-d2 201
boundary "$a1" "$a_geo" boundary-a-d2 201
boundary "$b1" "$b_geo" boundary-b-d2 201
boundary "$a1" '{"type":"Polygon","coordinates":[[[120,30],[121,31],[120,31],[121,30],[120,30]]]}' invalid-boundary-d2 400
request root GET "/api/regions/$a1/boundary-versions" 200
check 'length==1'
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
body() {
 jq -nc --arg name "$1" --argjson r "$2" --argjson cat "$child" --argjson visible "$3" --argjson lon "$4" --argjson lat "$5" --arg time "$now" \
 '{name:$name,categoryId:$cat,regionId:$r,locationText:"CI synthetic site",installedOn:"2026-01-01",responsibleDepartment:"Internal CI Department",internalNote:"PRIVATE-CI-NOTE",publicVisible:$visible,reason:"CI facility creation",location:{longitude:$lon,latitude:$lat,source:"CI fixture",collectedAt:$time,accuracyNote:"synthetic",verified:($lon!=null)}}'
}
create_fac() { request "$1" POST /api/facilities "$4" "$2" "" "$3"; }
pub_body=$(body 'D2 public light' "$a1" true 120.5 30.5)
create_fac root "$pub_body" facility-public-d2 201; pub=$(uid)
create_fac root "$pub_body" facility-public-d2 201; [[ "$(uid)" == "$pub" ]]
create_fac root "$(body 'Changed payload' "$a1" true 120.5 30.5)" facility-public-d2 409
create_fac root "$(body 'D2 private light' "$b1" false 121.5 31.5)" facility-private-d2 201; private=$(uid)
create_fac root "$(body 'D2 missing location' "$a1" true null null)" facility-missing-d2 201; missing=$(uid)
create_fac root "$(body 'D2 wrong region' "$a1" true 121.5 31.5)" facility-wrong-d2 201; wrong=$(uid)
create_fac root "$(body 'D2 invalid point' "$a1" true 181 31)" facility-invalid-d2 400
create_fac root "$(body 'D2 nonleaf' "$a" false null null)" facility-nonleaf-d2 409
request root GET "/api/facilities/$pub" 200
check '.verification=="VERIFIED" and .longitude==120.5 and .internalNote=="PRIVATE-CI-NOTE" and .rowVersion==0'
old_no=$(jq -er '.facilityNo' "$work/response.json")
request root GET "/api/facilities/$wrong" 200
check '.verification=="UNVERIFIED" and .qualityIssue=="OUTSIDE_OR_ON_REGION_BOUNDARY"'
request root GET "/api/facilities/$missing" 200
check '.verification=="MISSING" and .longitude==null'
# Existing accounts from the earlier isolated D1-5 suite are reused only for role regression.
permissions='["REGION_READ","REGION_MANAGE","FACILITY_READ","FACILITY_CREATE","FACILITY_UPDATE","FACILITY_LOCATION_MANAGE","FACILITY_STATUS_MANAGE","FACILITY_REPLACE"]'
create root d2-regional BUSINESS_ADMIN "[$a]" "$permissions"; admin=$(uid)
login regional d2-regional "$fixture_password"
request regional GET /api/regions 200
check --argjson a "$a" --argjson a1 "$a1" --argjson b "$b" 'any(.[];.id==$a and .parentId==null) and any(.[];.id==$a1) and (any(.[];.id==$b)|not)'
request regional GET '/api/facilities?size=100' 200
check --argjson pub "$pub" --argjson private "$private" 'any(.items[];.id==$pub and .internalNote=="PRIVATE-CI-NOTE") and (any(.items[];.id==$private)|not)'
request regional GET "/api/facilities?regionId=$b" 404
request regional GET "/api/facilities/$private" 404
request regional GET "/api/facilities/$private/history" 404
request regional POST /api/facilities 404 "$(body 'D2 denied region' "$b1" false null null)" "" "wrong-region-key-d2"
request regional POST "/api/regions/$b1/boundary-versions" 403 '{"geometry":{},"source":"CI","reason":"denied","confirmed":true}' "" denied-boundary-d2
edit=$(jq -nc --argjson cat "$child" '{name:"D2 edited light",categoryId:$cat,locationText:"CI location",installedOn:"2026-01-01",responsibleDepartment:"Internal CI Department",internalNote:"PRIVATE-CI-NOTE",publicVisible:true,reason:"CI edit"}')
request regional PATCH "/api/facilities/$pub" 428 "$edit"
request regional PATCH "/api/facilities/$pub" 200 "$edit" 0
request regional PATCH "/api/facilities/$pub" 409 "$edit" 0
request regional PATCH "/api/facilities/$private" 404 "$edit" 0
move=$(jq -nc --argjson r "$b1" '{regionId:$r,locationText:"CI moved",reason:"CI move"}')
request regional POST "/api/facilities/$pub/location-records" 404 "$move" 1 move-denied-d2
request regional POST "/api/facilities/$pub/status-changes" 400 '{"status":"DISABLED","reason":"CI stop","confirmed":false}' 1
request regional POST "/api/facilities/$pub/status-changes" 200 '{"status":"DISABLED","reason":"CI stop","confirmed":true}' 1
request root GET "/api/facilities/$pub?view=public" 404
request regional POST "/api/facilities/$pub/status-changes" 200 '{"status":"ACTIVE","reason":"CI restore","confirmed":true}' 2
request root GET "/api/facilities/$pub" 200
check --arg no "$old_no" '.facilityNo==$no and .rowVersion==3'
# Public projection and direct requests across all three non-admin roles.
for role in CAMPUS_USER TECHNICIAN ACCEPTOR; do
  username="d2-public-$role"
  if [[ "$role" == CAMPUS_USER ]]; then scope='[]'; else scope="[$b1]"; fi
  create root "$username" "$role" "$scope" '[]'
  login "$role" "$username" "$fixture_password"
  request "$role" GET '/api/facilities?size=100' 200
  check --argjson pub "$pub" --argjson private "$private" 'any(.items[];.id==$pub and .longitude==120.5) and (any(.items[];.id==$private)|not) and all(.items[]; (has("internalNote")|not) and (has("responsibleDepartment")|not) and (has("rowVersion")|not) and (has("source")|not))'
  request "$role" GET "/api/facilities/$wrong" 200
  check '.longitude==null and .latitude==null and .verification=="UNVERIFIED"'
  request "$role" GET "/api/facilities/$private" 404
  request "$role" GET "/api/facilities/$pub?view=management" 403
  request "$role" GET "/api/facilities/$pub/history" 403
  request "$role" POST /api/facilities 403 "$pub_body" "" "forbidden-create-d2"
  request "$role" PATCH "/api/facilities/$pub" 403 "$edit" 3
done
# A new boundary version invalidates current verified coordinate until rechecked.
boundary "$a1" "$a_geo" boundary-a-v2-d2 201
request root GET "/api/facilities/$pub?view=public" 200
check '.verification=="UNVERIFIED" and .longitude==null'
loc=$(jq -nc --argjson r "$a1" --arg now "$now" '{regionId:$r,locationText:"CI verified again",reason:"CI recheck",location:{longitude:120.5,latitude:30.5,source:"CI fixture",collectedAt:$now,verified:true}}')
request regional POST "/api/facilities/$pub/location-records" 201 "$loc" 3 location-recheck-d2
record=$(uid)
request regional POST "/api/facilities/$pub/location-records" 201 "$loc" 3 location-recheck-d2
[[ "$(uid)" == "$record" ]]
request root GET "/api/facilities/$pub?view=public" 200
check '.verification=="VERIFIED" and .longitude==120.5'
request regional GET "/api/facilities/$pub/history" 200
check '.archive|length==5'
# Replace within authorized original area, retaining old number and historical location.
replacement=$(jq -nc --argjson f "$(body 'D2 replacement light' "$a1" true 120.5 30.5)" '{facility:$f,reason:"CI replace",confirmed:true}')
request regional POST "/api/facilities/$pub/replacements" 201 "$replacement" 4 replace-d2-key
new=$(uid)
request regional POST "/api/facilities/$pub/replacements" 201 "$replacement" 4 replace-d2-key
[[ "$(uid)" == "$new" && "$new" != "$pub" ]]
request regional GET "/api/facilities/$pub" 200
check --arg no "$old_no" '.facilityNo==$no and .status=="RETIRED"'
request regional GET "/api/facilities/$new" 200
check --arg no "$old_no" '.facilityNo!=$no and .status=="ACTIVE"'
request regional POST "/api/facilities/$pub/status-changes" 409 '{"status":"ACTIVE","reason":"never reopen retired","confirmed":true}' 5
request root GET "/api/facilities/$pub?view=public" 404
request regional GET "/api/facilities/$pub/history" 200
check --argjson id "$new" 'any(.replacements[];.newFacilityId==$id) and (.archive|length==6) and (.locations|length==2)'
# Move a different facility from A to B, and prevent the new/old regional actors reading full history.
request root POST "/api/facilities/$missing/location-records" 201 "$move" 0 move-root-d2
request regional GET "/api/facilities/$missing" 404
request root GET "/api/facilities/$missing/history" 200
check '.regions|length==2'
# Denied writes have no residue and identity/history are append-only under the runtime account.
[[ "$(sql "SELECT count(*) FROM app.facilities WHERE name IN ('D2 invalid point','D2 nonleaf')")" == 0 ]]
[[ "$(sql "SELECT count(*) FROM app.facilities WHERE facility_no='$old_no' AND status='RETIRED'")" == 1 ]]
[[ "$(sql "SELECT count(*) FROM app.facility_replacements WHERE old_facility_id=$pub AND new_facility_id=$new")" == 1 ]]
if sql "DELETE FROM app.facility_history WHERE facility_id=$pub" >/dev/null 2>&1; then exit 1; fi
if sql "UPDATE app.facilities SET facility_no='INVALID' WHERE id=$new" >/dev/null 2>&1; then exit 1; fi
printf 'D2-1 catalog regression: %s HTTP status checks passed; database and JSON assertions passed.\n' "$count"
