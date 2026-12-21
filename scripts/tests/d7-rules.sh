#!/usr/bin/env bash
# D7 rule-version API integration: validation, immutable drafts, campus activation and role boundaries.
set -Eeuo pipefail
[[ "$GITHUB_ACTIONS" == true && "$D7_RULES_CI" == 1 ]]
[[ "$DB_NAME" == campus_ops_db && "$DB_HOST" == localhost ]]
: "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD" "$DB_PASSWORD"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base="http://localhost:$BACKEND_PORT"
if printenv BACKEND_BASE_URL >/dev/null; then base="$BACKEND_BASE_URL"; fi
count=0
request() {
  local actor="$1" method="$2" path="$3" expected="$4" body=""
  if [[ "$#" -ge 5 ]]; then body="$5"; fi
  local jar="$work/$actor.cookies" token status
  touch "$jar"
  local -a args=(-sS --max-time 45 -X "$method" -b "$jar" -c "$jar" -o "$work/response.json" -w '%{http_code}')
  if [[ "$method" != GET ]]; then token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1); args+=(-H "X-XSRF-TOKEN: $token"); fi
  if [[ -n "$body" ]]; then args+=(-H 'Content-Type: application/json' --data "$body"); fi
  status=$(curl "${args[@]}" "$base$path")
  if [[ "$status" != "$expected" ]]; then
    printf 'FAIL %s %s %s: expected %s, received %s; response=%s\n' "$actor" "$method" "$path" "$expected" "$status" "$(cat "$work/response.json")" >&2
    if [[ -f /tmp/backend.log ]]; then tail -n 180 /tmp/backend.log >&2; fi
    exit 1
  fi
  count=$((count+1))
}
check() {
  if ! jq -e "$@" "$work/response.json" >/dev/null; then printf 'FAIL JSON assertion: %s; response=%s\n' "$*" "$(cat "$work/response.json")" >&2; exit 1; fi
}
login() {
  local actor="$1" username="$2" password="$3"
  request "$actor" GET /api/auth/csrf 200
  request "$actor" POST /api/auth/login 200 "$(jq -nc --arg u "$username" --arg p "$password" '{username:$u,password:$p}')"
  check '.authenticated==true'
}
uid() { jq -er '.data.id' "$work/response.json"; }

login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
request root GET "/api/prediction-rule-versions?page=1&size=20" 200
check '.data.items|length>=1'
check '.data.total>=1 and .data.page==1 and .data.size==20'
request root GET "/api/prediction-rule-versions?page=1&size=101" 400
request root GET /api/prediction-rule-versions/active 200
active_id=$(uid)
config=$(jq -c '.data.ruleConfig' "$work/response.json")
valid_body=$(jq -nc --arg name "D7 CI rule draft" --arg description "Rule-version API integration fixture" --arg reason "Verify immutable D7 rule-version creation and activation." --argjson config "$config" '{name:$name,description:$description,reason:$reason,ruleConfig:$config}')
request root POST /api/prediction-rule-versions 201 "$valid_body"
draft_id=$(uid)
check '.data.active==false'
check '.data.ruleConfig.featureWeights.F==0.30'
invalid_config=$(jq -c '.featureWeights.A = 0.20' <<<"$config")
invalid_body=$(jq -nc --arg name "D7 invalid rule" --arg reason "Must reject invalid weights." --argjson config "$invalid_config" '{name:$name,reason:$reason,ruleConfig:$config}')
request root POST /api/prediction-rule-versions 422 "$invalid_body"
unconfirmed_body=$(jq -nc --argjson active "$active_id" '{expectedActiveVersionId:$active,reason:"CI requires explicit second confirmation.",confirmed:false}')
request root POST "/api/prediction-rule-versions/$draft_id/activations" 428 "$unconfirmed_body"
activation_body=$(jq -nc --argjson active "$active_id" '{expectedActiveVersionId:$active,reason:"CI confirms the validated rule draft.",confirmed:true}')
request root POST "/api/prediction-rule-versions/$draft_id/activations" 200 "$activation_body"
check '.data.active==true'
request root GET /api/prediction-rule-versions/active 200
check --argjson id "$draft_id" '.data.id==$id'
second_body=$(jq -nc --arg name "D7 stale activation draft" --arg reason "Test optimistic rule activation." --argjson config "$config" '{name:$name,reason:$reason,ruleConfig:$config}')
request root POST /api/prediction-rule-versions 201 "$second_body"
second_draft_id=$(uid)
stale_body=$(jq -nc --argjson active "$active_id" '{expectedActiveVersionId:$active,reason:"Stale active version must conflict.",confirmed:true}')
request root POST "/api/prediction-rule-versions/$second_draft_id/activations" 409 "$stale_body"
request root GET /api/prediction-rule-versions/active 200
check --argjson id "$draft_id" '.data.id==$id'
login technician ci-technician 'BootstrapAdmin-2026-Strong!'
request technician GET "/api/prediction-rule-versions?page=1&size=20" 403
echo "D7 rule-version API integration passed: $count HTTP checks; campus activation, second confirmation, stale-version conflict and technician denial verified."
