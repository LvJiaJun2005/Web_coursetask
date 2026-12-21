#!/usr/bin/env bash
# Run only against the disposable CI database and local backend.
set -Eeuo pipefail
: "${D1_SECURITY_CI:?Run only in an isolated CI environment}"
[[ "$D1_SECURITY_CI" == "1" && "$DB_NAME" == "campus_ops_db" && "${DB_HOST:-localhost}" == "localhost" ]]
: "${BOOTSTRAP_ADMIN_USERNAME:?}" "${BOOTSTRAP_ADMIN_PASSWORD:?}" "${PGPASSWORD:?}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base="${BACKEND_BASE_URL:-http://localhost:8080}"
fixture_password='D1TestOnly-2026-Strong!'
count=0
request() {
    local actor="$1" method="$2" path="$3" expected="$4" body="${5:-}" version="${6:-}"
    local jar="$work/$actor.cookies" token status
    touch "$jar"
    local -a args=(-sS --max-time 30 -X "$method" -b "$jar" -c "$jar" -o "$work/response.json" -w '%{http_code}')
    if [[ "$method" != GET ]]; then
        token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
        args+=(-H "X-XSRF-TOKEN: $token")
    fi
    if [[ -n "$body" ]]; then args+=(-H 'Content-Type: application/json' --data "$body"); fi
    if [[ -n "$version" ]]; then args+=(-H "If-Match: \"$version\""); fi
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
a=$(sql "INSERT INTO app.regions(region_code,region_name,parent_id) SELECT 'D15_A','Security A',id FROM app.regions WHERE region_code='CAMPUS_ROOT' RETURNING id")
b=$(sql "INSERT INTO app.regions(region_code,region_name,parent_id) SELECT 'D15_B','Security B',id FROM app.regions WHERE region_code='CAMPUS_ROOT' RETURNING id")
sub=$(sql "INSERT INTO app.regions(region_code,region_name,parent_id) VALUES ('D15_CHILD','Security A child',$a) RETURNING id")
login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
root_id=$(jq -er '.userId' "$work/response.json")
codes='["USER_READ","USER_CREATE","USER_UPDATE_MANAGED","USER_STATUS_MANAGE","USER_ROLE_MANAGE","REGION_GRANT_READ","REGION_GRANT_CREATE","REGION_GRANT_REVOKE"]'
create root d15-regional BUSINESS_ADMIN "[$a]" "$codes"; regional=$(uid)
create root d15-descendant BUSINESS_ADMIN "[$b]" '["REGION_GRANT_READ"]'; descendant=$(uid)
create root d15-writeonly BUSINESS_ADMIN "[$a]" '["USER_UPDATE_MANAGED"]'; writeonly=$(uid)
create root d15-grantonly BUSINESS_ADMIN "[$a]" '["REGION_GRANT_CREATE","REGION_GRANT_REVOKE","USER_READ"]'; grantonly=$(uid)
create root d15-campus CAMPUS_USER '[]' '[]'; campus=$(uid)
create root d15-tech-a TECHNICIAN "[$a]" '[]'; tech_a=$(uid)
create root d15-tech-b TECHNICIAN "[$b]" '[]'; tech_b=$(uid)
create root d15-tech-ab TECHNICIAN "[$a,$b]" '[]'; tech_ab=$(uid)
create root d15-acceptor ACCEPTOR "[$sub]" '[]'; acceptor=$(uid)
grant root "$regional" "$b" '["REGION_GRANT_READ","AUDIT_READ_SCOPED"]' 201
request root GET /api/admin/region-grants 200
parent=$(jq -er --argjson u "$regional" --argjson a "$a" '.[] | select(.granteeAdminUserId==$u and .regionId==$a and .effective==true) | .id' "$work/response.json")
bootstrap_grant=$(jq -er --argjson u "$root_id" '.[]|select(.granteeAdminUserId==$u and .regionId==null)|.id' "$work/response.json")
request root POST "/api/admin/region-grants/$bootstrap_grant/revocations" 404 '{"reason":"must not revoke bootstrap"}'
request root GET '/api/users?page=1&size=100' 200
check --argjson id "$tech_b" '.items[] | select(.id==$id) | .email=="d15-tech-b@example.invalid" and (has("passwordHash")|not) and (has("credentialVersion")|not)'
login regional d15-regional "$fixture_password"
request regional GET '/api/users?page=1&size=100' 200
check --argjson a "$tech_a" --argjson b "$tech_b" --argjson ab "$tech_ab" --argjson sub "$acceptor" \
  '([.items[].id]|index($a)!=null and index($b)==null and index($ab)!=null and index($sub)!=null) and ([.items[]|select(.id==$a or .id==$ab or .id==$sub)|.email==null and .phone==null and (has("passwordHash")|not)]|all)'
request regional GET "/api/users?regionId=$b" 404
request regional GET "/api/users?regionId=$sub" 200
check --argjson id "$acceptor" '.items|any(.id==$id)'
request regional PATCH "/api/users/$tech_a" 200 '{"displayName":"managed in A"}' 0
check '.data.displayName=="managed in A" and .data.email==null and .data.rowVersion==1'
request regional PATCH "/api/users/$tech_a" 403 '{"email":"not-allowed@example.invalid"}' 1
request regional PATCH "/api/users/$tech_b" 404 '{"displayName":"denied"}' 0
request regional PATCH "/api/users/$tech_ab" 404 '{"displayName":"denied"}' 0
request regional POST "/api/users/$tech_ab/status-changes" 404 '{"status":"DISABLED","reason":"cross region","confirmed":true}'
request regional POST "/api/users/$tech_ab/role-changes" 404 "$(jq -nc --argjson a "$a" '{newRoleCode:"ACCEPTOR",regionIds:[$a],reason:"cross region",confirmed:true}')"
request regional POST "/api/users/$root_id/status-changes" 404 '{"status":"DISABLED","reason":"bootstrap","confirmed":true}'
create regional d15-local-created TECHNICIAN "[$sub]" '[]'
check '.data.roleCode=="TECHNICIAN" and .data.email==null'
local_created=$(uid)
login localstaff d15-local-created "$fixture_password"
request regional POST "/api/users/$local_created/role-changes" 200 "$(jq -nc --argjson sub "$sub" '{newRoleCode:"ACCEPTOR",regionIds:[$sub],reason:"allowed scoped role replacement",confirmed:true}')"
check '.data.roleCode=="ACCEPTOR" and .data.email==null'
request localstaff GET /api/auth/session 200
check '.authenticated==false'
login localstaff d15-local-created "$fixture_password"
request regional POST "/api/users/$local_created/status-changes" 200 '{"status":"DISABLED","reason":"allowed scoped disable","confirmed":true}'
request localstaff GET /api/auth/session 200
check '.authenticated==false'
request regional POST "/api/users/$local_created/status-changes" 200 '{"status":"ACTIVE","reason":"allowed scoped enable","confirmed":true}'
create regional d15-denied-created TECHNICIAN "[$b]" '[]' 404
create regional d15-denied-admin BUSINESS_ADMIN "[$a]" '["AUDIT_READ_SCOPED"]' 403
grant regional "$descendant" "$b" '["USER_READ"]' 404
grant regional "$descendant" "$a" '["AUDIT_READ_SCOPED"]' 403
grant regional "$descendant" "$a" '["*"]' 400
grant regional "$descendant" "$a" '[]' 400
grant regional "$descendant" "$a" '["USER_READ"]' 201
derived=$(uid)
check '.data.effective==true'
request regional POST "/api/admin/region-grants/$parent/revocations" 404 '{"reason":"cannot revoke source issued by root"}'
login descendant d15-descendant "$fixture_password"
request descendant GET "/api/users?regionId=$a" 200
check --argjson id "$tech_a" '.items|any(.id==$id)'
request descendant PATCH "/api/users/$tech_a" 403 '{"displayName":"read-only"}' 1
request root POST "/api/admin/region-grants/$parent/revocations" 200 '{"reason":"D1-5 revoke exact source"}'
check '.data.revokedAt!=null and .data.revocationReason=="D1-5 revoke exact source" and .data.reason=="Initial account authorization"'
request descendant GET "/api/users?regionId=$a" 403
request regional GET "/api/users?regionId=$a" 403
request root GET /api/admin/region-grants 200
check --argjson id "$derived" '.[]|select(.id==$id)|.effective==false'
grant root "$regional" "$a" "$codes" 201
request descendant GET "/api/users?regionId=$a" 403
# A replacement source does not resurrect an old derived grant.
request regional GET "/api/users?regionId=$a" 200
request regional POST "/api/admin/region-grants/$derived/revocations" 200 '{"reason":"close inactive old delegation"}'
grant regional "$descendant" "$a" '["USER_READ"]' 201
request descendant GET "/api/users?regionId=$a" 200
# A finite source cannot create an indefinite or longer-lived child.
create root d15-timed BUSINESS_ADMIN "[$a]" '["REGION_GRANT_READ"]'; timed=$(uid)
until_parent=$(date -u -d '+60 minutes' +%Y-%m-%dT%H:%M:%SZ)
until_child=$(date -u -d '+30 minutes' +%Y-%m-%dT%H:%M:%SZ)
until_long=$(date -u -d '+120 minutes' +%Y-%m-%dT%H:%M:%SZ)
grant root "$timed" "$b" '["REGION_GRANT_CREATE","USER_READ"]' 201 "$until_parent"
login timed d15-timed "$fixture_password"
grant timed "$descendant" "$b" '["USER_READ"]' 403
grant timed "$descendant" "$b" '["USER_READ"]' 403 "$until_long"
grant timed "$descendant" "$b" '["USER_READ"]' 201 "$until_child"
# Mutation-only rights must not reveal response fields.
login writeonly d15-writeonly "$fixture_password"
request writeonly GET /api/users 403
request writeonly PATCH "/api/users/$tech_a" 200 '{"displayName":"write only"}' 1
check '.data.id!=null and .data.rowVersion==2 and .data.username==null and .data.displayName==null and .data.roleCode==null and .data.email==null'
login grantonly d15-grantonly "$fixture_password"
request grantonly GET /api/admin/region-grants 403
grant grantonly "$descendant" "$sub" '["USER_READ"]' 201
check '.data|keys==["id"]'
grantonly_id=$(uid)
request grantonly POST "/api/admin/region-grants/$grantonly_id/revocations" 200 '{"reason":"mutation only"}'
check '.data|keys==["id"]'
# Four roles: only own profile, no role/status/credential mass assignment.
for item in "campus:d15-campus:$campus:CAMPUS_USER:0" "tech:d15-tech-a:$tech_a:TECHNICIAN:2" "acceptor:d15-acceptor:$acceptor:ACCEPTOR:0"; do
    IFS=: read -r actor username id role version <<< "$item"
    login "$actor" "$username" "$fixture_password"
    request "$actor" GET /api/users 403
    request "$actor" GET /api/admin/region-grants 403
    request "$actor" PATCH "/api/users/$tech_b" 403 '{"displayName":"not mine"}' 0
    request "$actor" PATCH "/api/users/$id" 200 "$(jq -nc --arg d "$username self" '{displayName:$d,roleCode:"BUSINESS_ADMIN",status:"DISABLED",credentialVersion:999,regionScope:[999],ownerId:999}')" "$version"
    check --arg role "$role" '.data.roleCode==$role and .data.status=="ACTIVE" and .data.email!=null and (has("passwordHash")|not) and (.data|has("credentialVersion")|not)'
    request "$actor" GET /api/auth/session 200
    check --arg role "$role" '.authenticated==true and .roleCode==$role'
    request "$actor" POST /api/auth/logout 204
    request "$actor" GET /api/auth/session 200
    check '.authenticated==false'
done
request root GET '/api/users?page=1&size=101' 400
request root GET '/api/users?page=2147483647&size=20' 400
request root GET '/api/users?page=1&size=100' 200
check --argjson id "$tech_ab" '.items[]|select(.id==$id)|.status=="ACTIVE" and .roleCode=="TECHNICIAN" and .displayName=="d15-tech-ab"'
# No denied account creation survived its transaction.
[[ "$(sql "SELECT count(*) FROM app.users WHERE username IN ('d15-denied-created','d15-denied-admin')")" == 0 ]]
request root POST /api/auth/logout 204
printf 'D1-5 isolated object/field authorization: %s HTTP status checks passed; JSON and database assertions passed.\n' "$count"
