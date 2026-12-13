#!/usr/bin/env bash
# D4-3 API and real-browser integration: start, append-only timeline, private evidence and result submission.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D4_REPAIR_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${BOOTSTRAP_ADMIN_USERNAME:?}" "${BOOTSTRAP_ADMIN_PASSWORD:?}" "${DB_PASSWORD:?}" "${MIGRATOR_USERNAME:?}" "${MIGRATOR_PASSWORD:?}"
work=$(mktemp -d)
cleanup_d4_repair_test() {
  local status=$?
  trap - EXIT
  if [[ "$status" -ne 0 && -f /tmp/backend.log ]]; then
    echo "=== Backend log tail after D4-3 repair integration failure ===" >&2
    tail -n 300 /tmp/backend.log >&2
  fi
  rm -rf "$work"
  exit "$status"
}
trap cleanup_d4_repair_test EXIT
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
upload_attachment() {
  local actor="$1" round_id="$2" file="$3" purpose="$4" expected="$5" key="$6"
  local jar="$work/$actor.cookies" token status
  token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
  status=$(curl -sS --max-time 40 -X POST -b "$jar" -c "$jar" \
    -H "X-XSRF-TOKEN: $token" -H "Idempotency-Key: $key" \
    -F "evidenceType=$purpose" -F "file=@$file;type=image/png" \
    -o "$work/response.json" -w '%{http_code}' "$base/api/repair-rounds/$round_id/attachments")
  if [[ "$status" != "$expected" ]]; then
    printf 'FAIL %s multipart attachment: expected %s, received %s; response=%s\n' "$actor" "$expected" "$status" "$(cat "$work/response.json")" >&2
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

# Execute the same idempotent command concurrently using distinct authenticated browser sessions.
# Each invocation writes to its own response file; the shared request helper is intentionally not used.

sql() {
  PGPASSWORD="$DB_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" -c "$1"
}
# Use the migration owner for trigger-behavior tests. app_runtime intentionally
# lacks INSERT on safety assessments, so using it would only test GRANTs.
sql_migrator() {
  PGPASSWORD="$MIGRATOR_PASSWORD" psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U "$MIGRATOR_USERNAME" -d "$DB_NAME" -c "$1"
}
expect_migrator_rejection() {
  local expected_message="$1" statement="$2" output="$work/sql-trigger-rejection.log"
  if sql_migrator "$statement" >"$output" 2>&1; then
    printf 'FAIL: database accepted a statement that should be rejected by a trigger: %s\n' "$expected_message" >&2
    exit 1
  fi
  if ! grep -Fq "$expected_message" "$output"; then
    printf 'FAIL: expected trigger message "%s"; actual database output:\n' "$expected_message" >&2
    cat "$output" >&2
    exit 1
  fi
}

expect_runtime_rejection() {
  local expected_message="$1" statement="$2" output="$work/runtime-trigger-rejection.log"
  if sql "$statement" >"$output" 2>&1; then
    printf 'FAIL: app_runtime completed a statement that should be rejected by a trigger: %s\n' "$expected_message" >&2
    exit 1
  fi
  if ! grep -Fq "$expected_message" "$output"; then
    printf 'FAIL: expected runtime trigger message "%s"; actual database output:\n' "$expected_message" >&2
    cat "$output" >&2
    exit 1
  fi
}
[[ "$(sql_migrator "SELECT current_user")" == "$MIGRATOR_USERNAME" ]]
[[ "$(sql_migrator "SELECT has_table_privilege(current_user,'app.work_order_repair_records','INSERT') AND has_table_privilege(current_user,'app.work_order_repair_safety_assessments','INSERT') AND has_table_privilege(current_user,'app.work_order_repair_submissions','INSERT')")" == "t" ]]
uid() { jq -er '.data.id' "$work/response.json"; }

login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
order_id=$(sql "SELECT id FROM app.work_orders WHERE event_description='D4-2 electrical qualification required fixture two' AND status='PENDING_DISPATCH' ORDER BY id DESC LIMIT 1")
tech_id=$(sql "SELECT id FROM app.users WHERE username='d4-qualification-tech' AND role_code='TECHNICIAN' AND status='ACTIVE'")
region_id=$(sql "SELECT region_id_snapshot FROM app.work_orders WHERE id=$order_id")
[[ -n "$order_id" && -n "$tech_id" && -n "$region_id" ]]

# The new order snapshots the empty v2 requirement set; the technician is therefore eligible.
request root GET "/api/work-orders/$order_id/dispatch-candidates" 200
check --argjson id "$tech_id" 'any(.data.candidates[];.id==$id and .qualificationAssessment=="NOT_REQUIRED")'

# Create an ordinary dispatch and explicitly accept it before repair may start.
version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
assignment_body=$(jq -nc --argjson t "$tech_id" '{technicianUserId:$t,assignmentMode:"NORMAL",note:"D4-3 repair lifecycle integration",reason:null,responseDeadline:null}')
request root POST "/api/work-orders/$order_id/assignments" 201 "$assignment_body" "$version" d4-repair-assignment-001
assignment_id=$(uid)
start_version=$(sql "SELECT row_version FROM app.work_orders WHERE id=$order_id")
login technician d4-qualification-tech "$fixture_password"
request technician POST "/api/work-orders/$order_id/assignments/$assignment_id/response" 200 '{"decision":"ACCEPT","reason":null}' "" d4-repair-response-001
check '.data.status=="ACCEPTED"'

# Two independent authenticated sessions race the same start command and idempotency key.
login technician-race-a d4-qualification-tech "$fixture_password"
login technician-race-b d4-qualification-tech "$fixture_password"
parallel_start() {
  local actor="$1" output="$2" jar token status
  jar="$work/$actor.cookies"
  token=$(awk '$6=="XSRF-TOKEN"{print $7}' "$jar" | tail -1)
  status=$(curl -sS --max-time 40 -X POST -b "$jar" -c "$jar" \
    -H "X-XSRF-TOKEN: $token" -H "If-Match: \"$start_version\"" \
    -H "Idempotency-Key: d4-repair-start-race-001" \
    -o "$output" -w '%{http_code}' "$base/api/work-orders/$order_id/repair-rounds/current/start")
  printf '%s\n' "$status" > "$output.status"
  if [[ "$status" != "201" ]]; then
    printf 'FAIL concurrent start %s: expected 201, received %s; response=%s\n' "$actor" "$status" "$(cat "$output")" >&2
    return 1
  fi
}
parallel_start technician-race-a "$work/start-race-a.json" & race_a_pid=$!
parallel_start technician-race-b "$work/start-race-b.json" & race_b_pid=$!
race_status=0
wait "$race_a_pid" || race_status=1
wait "$race_b_pid" || race_status=1
if [[ "$race_status" != 0 && -f /tmp/backend.log ]]; then
  tail -n 180 /tmp/backend.log >&2
fi
[[ "$race_status" == 0 ]]
[[ "$(cat "$work/start-race-a.json.status")" == "201" && "$(cat "$work/start-race-b.json.status")" == "201" ]]
round_id=$(jq -er '.data.id' "$work/start-race-a.json")
[[ "$(jq -er '.data.id' "$work/start-race-b.json")" == "$round_id" ]]
jq -e '.data.roundNo==1 and .data.status=="IN_PROGRESS" and any(.data.records[];.recordType=="TASK_ACCEPTED") and any(.data.records[];.recordType=="STARTED")' "$work/start-race-a.json" >/dev/null
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_rounds WHERE work_order_id=$order_id AND technician_user_id=$tech_id AND idempotency_key='d4-repair-start-race-001'")" == "1" ]]

# A third replay from the original session must return the same round without creating another one.
request technician POST "/api/work-orders/$order_id/repair-rounds/current/start" 201 "" "$start_version" d4-repair-start-race-001
[[ "$(jq -er '.data.id' "$work/response.json")" == "$round_id" ]]

# An unrelated technician cannot inspect or upload to this round. A malformed image
# must be rejected by the ownership check before the image sanitizer is invoked.
login other d4-technician-one "$fixture_password"
request other GET "/api/work-orders/$order_id/repair-rounds" 404
printf 'not-a-real-image' > "$work/unauthorized-upload.png"
upload_attachment other "$round_id" "$work/unauthorized-upload.png" ARRIVAL 404 d4-repair-upload-unauthorized-001
login technician d4-qualification-tech "$fixture_password"
request technician POST "/api/repair-rounds/$round_id/records" 400   '{"recordType":"ARRIVAL_CONFIRMED","content":"现场到达","arrivalMethod":"MANUAL","arrivalExplanation":"已到场，但没有上传照片。"}' "" d4-repair-arrival-invalid
check '.error.code=="VALIDATION_FAILED"'
request technician POST "/api/repair-rounds/$round_id/records" 400 '{"recordType":"ARRIVAL_CONFIRMED","content":"GPS arrival without captured coordinates","arrivalMethod":"GPS"}' "" d4-repair-arrival-gps-unverified
check '.error.code=="VALIDATION_FAILED"'
# The database trigger independently rejects a direct, unverified GPS arrival claim.
expect_migrator_rejection "Manual arrival confirmation requires an available arrival photo and explanation" \
  "INSERT INTO app.work_order_repair_records(work_order_id,repair_round_id,record_type,content,metadata,actor_id,idempotency_key,request_digest) VALUES ($order_id,$round_id,'ARRIVAL_CONFIRMED','Unverified GPS arrival','{\"arrivalMethod\":\"GPS\"}'::jsonb,$tech_id,'d4-repair-gps-db-guard',repeat('a',64))"

# Safety assessment is forbidden until the technician has confirmed arrival.
valid_safety='{"checks":[{"itemCode":"AREA_CONTROL","outcome":"PASS"},{"itemCode":"PPE_CONFIRMED","outcome":"PASS"},{"itemCode":"HAZARD_CONTROL","outcome":"PASS"},{"itemCode":"SPECIAL_PERMIT","outcome":"NOT_APPLICABLE","explanation":"This routine repair does not involve special work requiring a permit."}]}'
request technician POST "/api/repair-rounds/$round_id/safety-assessments" 422 "$valid_safety" "" d4-repair-safety-before-arrival
check '.error.code=="BUSINESS_RULE_VIOLATION"'
expect_migrator_rejection "Arrival must be confirmed before the safety assessment" \
  "INSERT INTO app.work_order_repair_safety_assessments(work_order_id,repair_round_id,technician_user_id,assessment_no,checks,idempotency_key,request_digest) VALUES ($order_id,$round_id,$tech_id,1,'[{\"itemCode\":\"AREA_CONTROL\",\"outcome\":\"PASS\"},{\"itemCode\":\"PPE_CONFIRMED\",\"outcome\":\"PASS\"},{\"itemCode\":\"HAZARD_CONTROL\",\"outcome\":\"PASS\"},{\"itemCode\":\"SPECIAL_PERMIT\",\"outcome\":\"NOT_APPLICABLE\",\"explanation\":\"No special work.\"}]'::jsonb,'d4-repair-safety-db-no-arrival',repeat('b',64))"

# Repair submission is independently gated by arrival, safety clearance and result evidence.
prearrival_version=$(sql "SELECT row_version FROM app.work_order_repair_rounds WHERE id=$round_id")
prearrival_submit_body='{"diagnosis":"未到场时的诊断测试","actionTaken":"不得开始维修","resultSummary":"该请求必须被拒绝。"}'
request technician POST "/api/repair-rounds/$round_id/submissions" 422 "$prearrival_submit_body" "$prearrival_version" d4-repair-submit-before-arrival
check '.error.code=="BUSINESS_RULE_VIOLATION"'
expect_migrator_rejection "Repair submission requires arrival confirmation, a cleared safety assessment and available post-repair image evidence" \
  "INSERT INTO app.work_order_repair_submissions(work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,result_summary,submitted_at,idempotency_key,request_digest) VALUES ($order_id,$round_id,$tech_id,'未到场诊断','未执行措施','未到场结果',clock_timestamp(),'d4-repair-submit-no-arrival',repeat('c',64))"
png='iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGOs2HKHgYGBiYGBgYGBAQAYJgIMiYqd0gAAAABJRU5ErkJggg=='
printf '%s' "$png" | base64 -d > "$work/arrival-before.png"
upload_attachment technician "$round_id" "$work/arrival-before.png" ARRIVAL 201 d4-repair-arrival-photo-001
arrival_attachment_id=$(uid)
arrival_body=$(jq -nc --argjson id "$arrival_attachment_id" '{recordType:"ARRIVAL_CONFIRMED",content:"API integration: technician arrived and inspected the site.",arrivalMethod:"MANUAL",arrivalExplanation:"现场照片已上传，已到达设施位置并完成外观核对。",arrivalEvidenceAttachmentId:$id}')
request technician POST "/api/repair-rounds/$round_id/records" 201 "$arrival_body" "" d4-repair-arrival-valid
check '.data.recordType=="ARRIVAL_CONFIRMED"'
expect_migrator_rejection "Every active safety checklist item must be answered exactly once" \
  "INSERT INTO app.work_order_repair_safety_assessments(work_order_id,repair_round_id,technician_user_id,assessment_no,checks,idempotency_key,request_digest) VALUES ($order_id,$round_id,$tech_id,1,'[]'::jsonb,'d4-repair-safety-empty-array',repeat('f',64))"

# Every safety item is exposed, critical items cannot be skipped, and optional N/A needs a reason.
request technician GET "/api/repair-rounds/$round_id/safety-checklist" 200
check '.data.items|length==4'
invalid_safety='{"checks":[{"itemCode":"AREA_CONTROL","outcome":"NOT_APPLICABLE"},{"itemCode":"PPE_CONFIRMED","outcome":"PASS"},{"itemCode":"HAZARD_CONTROL","outcome":"PASS"},{"itemCode":"SPECIAL_PERMIT","outcome":"NOT_APPLICABLE","explanation":"No special work."}]}'
request technician POST "/api/repair-rounds/$round_id/safety-assessments" 400 "$invalid_safety" "" d4-repair-safety-invalid-critical
check '.error.code=="VALIDATION_FAILED"'
missing_reason_safety='{"checks":[{"itemCode":"AREA_CONTROL","outcome":"PASS"},{"itemCode":"PPE_CONFIRMED","outcome":"PASS"},{"itemCode":"HAZARD_CONTROL","outcome":"PASS"},{"itemCode":"SPECIAL_PERMIT","outcome":"NOT_APPLICABLE"}]}'
request technician POST "/api/repair-rounds/$round_id/safety-assessments" 400 "$missing_reason_safety" "" d4-repair-safety-missing-reason
check '.error.code=="VALIDATION_FAILED"'
blocked_safety='{"checks":[{"itemCode":"AREA_CONTROL","outcome":"FAIL","explanation":"Temporary barrier is missing."},{"itemCode":"PPE_CONFIRMED","outcome":"PASS"},{"itemCode":"HAZARD_CONTROL","outcome":"PASS"},{"itemCode":"SPECIAL_PERMIT","outcome":"NOT_APPLICABLE","explanation":"This routine repair does not involve special work requiring a permit."}]}'
request technician POST "/api/repair-rounds/$round_id/safety-assessments" 201 "$blocked_safety" "" d4-repair-safety-blocked
check '.data.assessmentStatus=="BLOCKED"'
request technician POST "/api/repair-rounds/$round_id/records" 422 '{"recordType":"NOTE","content":"This must be blocked until safety is cleared."}' "" d4-repair-note-blocked
check '.error.code=="BUSINESS_RULE_VIOLATION"'
request technician POST "/api/repair-rounds/$round_id/safety-assessments" 201 "$valid_safety" "" d4-repair-safety-valid
check '.data.assessmentStatus=="CLEARED"'

# Append a normal note twice with the same key; a different payload under that key must conflict.
note_body='{"recordType":"NOTE","content":"API integration: inspected the supply cable and confirmed the fault location."}'
request technician POST "/api/repair-rounds/$round_id/records" 201 "$note_body" "" d4-repair-note-001
note_id=$(uid)
request technician POST "/api/repair-rounds/$round_id/records" 201 "$note_body" "" d4-repair-note-001
[[ "$(uid)" == "$note_id" ]]
request technician POST "/api/repair-rounds/$round_id/records" 409   '{"recordType":"NOTE","content":"A different payload cannot reuse the same key."}' "" d4-repair-note-001

# Corrections are append-only and must reference an original record in the same round.
# This exercises the database trigger's CORRECTION branch, not only the service pre-check.
correction_body=$(jq -nc --argjson id "$note_id" '{recordType:"CORRECTION",content:"Correction: clarified the inspection finding after re-checking the cable connection.",correctsRecordId:$id,correctionReason:"The original note needed a more precise description after verification."}')
request technician POST "/api/repair-rounds/$round_id/records" 201 "$correction_body" "" d4-repair-correction-001
correction_id=$(uid)
check --argjson original "$note_id" '.data.recordType=="CORRECTION" and .data.correctsRecordId==$original and .data.correctionReason=="The original note needed a more precise description after verification."'
request technician POST "/api/repair-rounds/$round_id/records" 201 "$correction_body" "" d4-repair-correction-001
[[ "$(uid)" == "$correction_id" ]]

# Force the database to reject publication after the service has promoted the file.
# The transaction must roll back the metadata row and its afterCompletion callback must delete both files.
storage_root="${ATTACHMENT_STORAGE_ROOT:-./var/private-attachments}"
[[ "$storage_root" == /* ]] || storage_root="$PWD/$storage_root"
count_storage_files() {
  if [[ -d "$storage_root" ]]; then find "$storage_root" -type f -print | wc -l | tr -d '[:space:]'; else printf '0'; fi
}
storage_before=$(count_storage_files)
sql_migrator "DROP TRIGGER IF EXISTS zz_d4_test_reject_repair_attachment_publish ON app.work_order_repair_attachments;
DROP FUNCTION IF EXISTS app.d4_test_reject_repair_evidence_publish();
DROP SEQUENCE IF EXISTS app.d4_repair_publish_failure_probe;
CREATE SEQUENCE app.d4_repair_publish_failure_probe START 1;
GRANT USAGE,SELECT ON SEQUENCE app.d4_repair_publish_failure_probe TO app_runtime;
CREATE FUNCTION app.d4_test_reject_repair_evidence_publish() RETURNS trigger LANGUAGE plpgsql AS \$d4_test\$
BEGIN
 IF NEW.idempotency_key='d4-repair-force-rollback-001' THEN
   PERFORM nextval('app.d4_repair_publish_failure_probe');
   RAISE EXCEPTION 'D4 forced repair evidence publish failure';
 END IF;
 RETURN NEW;
END \$d4_test\$;
CREATE TRIGGER zz_d4_test_reject_repair_attachment_publish
BEFORE UPDATE OF status ON app.work_order_repair_attachments
FOR EACH ROW EXECUTE FUNCTION app.d4_test_reject_repair_evidence_publish();"
upload_attachment technician "$round_id" "$work/arrival-before.png" REPAIR_RESULT 500 d4-repair-force-rollback-001
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_attachments WHERE uploader_user_id=$tech_id AND idempotency_key='d4-repair-force-rollback-001'")" == "0" ]]
[[ "$(sql_migrator "SELECT is_called FROM app.d4_repair_publish_failure_probe")" == "t" ]]
storage_after=$(count_storage_files)
[[ "$storage_after" == "$storage_before" ]]
sql_migrator "DROP TRIGGER zz_d4_test_reject_repair_attachment_publish ON app.work_order_repair_attachments;
DROP FUNCTION app.d4_test_reject_repair_evidence_publish();
DROP SEQUENCE app.d4_repair_publish_failure_probe;"

# A result without an available post-repair image is rejected and leaves the round in progress.
request technician POST "/api/repair-rounds/$round_id/submissions" 422   '{"diagnosis":"Loose terminal","actionTaken":"Retightened the terminal","resultSummary":"The equipment works."}' 0 d4-repair-submit-no-evidence
check '.error.code=="BUSINESS_RULE_VIOLATION"'
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$order_id")" == "IN_PROGRESS" ]]

# Keep a pending evidence row to prove the database refuses publication after round completion.
pending_attachment_id=$(sql_migrator "INSERT INTO app.work_order_repair_attachments(work_order_id,repair_round_id,uploader_user_id,evidence_type,storage_key,original_file_name,media_type,byte_size,sha256,width,height,status,idempotency_key,request_digest) VALUES ($order_id,$round_id,$tech_id,'REPAIR_RESULT',gen_random_uuid(),'pending-guard.png','image/png',1,repeat('d',64),1,1,'PENDING_STORAGE','d4-repair-pending-guard',repeat('e',64)) RETURNING id")

# The UI now completes safety, timeline, safe image upload and result submission against the real backend.
export D4_REPAIR_TECHNICIAN_USERNAME=d4-qualification-tech
export D4_REPAIR_TECHNICIAN_PASSWORD="$fixture_password"
export D4_REPAIR_BROWSER_WORK_ORDER_ID="$order_id"
export D4_REPAIR_BROWSER_ROUND_ID="$round_id"
export D4_REPAIR_EVIDENCE_BASE64="$png"
cd frontend
npx playwright test tests/repair.integration.spec.ts
cd ..

# Verify the complete persisted workflow and that history cannot be rewritten or deleted.
[[ "$(sql "SELECT status FROM app.work_orders WHERE id=$order_id")" == "PENDING_ACCEPTANCE" ]]
[[ "$(sql "SELECT status FROM app.work_order_repair_rounds WHERE id=$round_id")" == "SUBMITTED" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_submissions WHERE repair_round_id=$round_id")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_attachments WHERE repair_round_id=$round_id AND status='AVAILABLE'")" -ge 2 ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_attachments WHERE repair_round_id=$round_id AND evidence_type='ARRIVAL' AND status='AVAILABLE'")" -ge 1 ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_attachments WHERE repair_round_id=$round_id AND evidence_type='REPAIR_RESULT' AND status='AVAILABLE'")" -ge 1 ]]
[[ "$(sql "SELECT assessment_status FROM app.work_order_repair_safety_assessments WHERE repair_round_id=$round_id ORDER BY assessment_no DESC LIMIT 1")" == "CLEARED" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_records WHERE repair_round_id=$round_id AND record_type='ARRIVAL_CONFIRMED'")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_repair_records WHERE repair_round_id=$round_id AND record_type='STARTED'")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.work_order_events WHERE work_order_id=$order_id AND event_code='REPAIR_SUBMITTED'")" == "1" ]]
acceptance_user_id=$(sql "SELECT current_acceptance_user_id FROM app.work_orders WHERE id=$order_id")
[[ "$(sql "SELECT count(*) FROM app.user_notifications WHERE recipient_user_id=$acceptance_user_id AND notification_code='REPAIR_SUBMITTED' AND resource_id=$order_id")" == "1" ]]
[[ "$(sql "SELECT count(*) FROM app.user_notifications WHERE notification_code='REPAIR_SUBMITTED' AND resource_type='WORK_ORDER' AND resource_id=$order_id")" -ge 2 ]]
# A pending object cannot be published after the repair round is submitted.
expect_runtime_rejection "Repair evidence can only be published by the current technician in an active repair round" \
  "UPDATE app.work_order_repair_attachments SET status='AVAILABLE' WHERE id=$pending_attachment_id"
# The original technician may replay their own record receipt after submission, subject to round read authorization.
request technician POST "/api/repair-rounds/$round_id/records" 201 "$note_body" "" d4-repair-note-001
[[ "$(uid)" == "$note_id" ]]
# A completed round cannot replay an earlier successful upload key to retrieve an attachment receipt.
upload_attachment technician "$round_id" "$work/arrival-before.png" ARRIVAL 404 d4-repair-arrival-photo-001
attachment_id=$(sql "SELECT id FROM app.work_order_repair_attachments WHERE repair_round_id=$round_id AND status='AVAILABLE' ORDER BY id LIMIT 1")
login other d4-technician-one "$fixture_password"
request other GET "/api/repair-rounds/$round_id/attachments/$attachment_id/content" 404
# A business administrator scoped only to a sibling region cannot list or download this round's evidence.
login root "$BOOTSTRAP_ADMIN_USERNAME" "$BOOTSTRAP_ADMIN_PASSWORD"
outside_region_id=$(sql "SELECT id FROM app.regions WHERE region_code='D2_B1'")
[[ -n "$outside_region_id" && "$outside_region_id" != "$region_id" ]]
outside_admin_body=$(jq -nc --arg p "$fixture_password" --argjson r "$outside_region_id" \
  '{username:"d4-outsider-admin",displayName:"D4 Outsider Admin",password:$p,roleCode:"BUSINESS_ADMIN",regionIds:[$r],permissionCodes:["WORK_ORDER_READ_SCOPED"],email:"d4-outsider-admin@example.invalid"}')
request root POST /api/users 201 "$outside_admin_body"
login outside-admin d4-outsider-admin "$fixture_password"
request outside-admin GET "/api/repair-rounds/$round_id/attachments" 404
check '.error.code=="REGION_SCOPE_DENIED"'
request outside-admin GET "/api/repair-rounds/$round_id/attachments/$attachment_id/content" 404
check '.error.code=="REGION_SCOPE_DENIED"'
record_id=$(sql "SELECT id FROM app.work_order_repair_records WHERE repair_round_id=$round_id AND record_type='NOTE' ORDER BY id LIMIT 1")
if sql "UPDATE app.work_order_repair_records SET content='tampered' WHERE id=$record_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly modified append-only repair records." >&2; exit 1
fi
if sql "DELETE FROM app.work_order_repair_records WHERE id=$record_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly deleted append-only repair records." >&2; exit 1
fi
if sql "DELETE FROM app.work_order_repair_attachments WHERE id=$attachment_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly deleted repair evidence." >&2; exit 1
fi
if sql "UPDATE app.work_order_repair_attachments SET status='PENDING_STORAGE' WHERE id=$attachment_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly reversed repair evidence publication." >&2; exit 1
fi
submission_id=$(sql "SELECT id FROM app.work_order_repair_submissions WHERE repair_round_id=$round_id")
if sql "UPDATE app.work_order_repair_submissions SET result_summary='tampered' WHERE id=$submission_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly modified repair submissions." >&2; exit 1
fi
if sql "DELETE FROM app.work_order_repair_submissions WHERE id=$submission_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly deleted repair submissions." >&2; exit 1
fi
safety_id=$(sql "SELECT id FROM app.work_order_repair_safety_assessments WHERE repair_round_id=$round_id ORDER BY assessment_no DESC LIMIT 1")
if sql "UPDATE app.work_order_repair_safety_assessments SET assessment_status='BLOCKED' WHERE id=$safety_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly modified append-only safety assessments." >&2; exit 1
fi
if sql "DELETE FROM app.work_order_repair_safety_assessments WHERE id=$safety_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly deleted safety assessments." >&2; exit 1
fi
if sql "UPDATE app.work_order_repair_rounds SET status='ACCEPTED',row_version=row_version+1 WHERE id=$round_id" >/dev/null 2>&1; then
  echo "FAIL: app_runtime unexpectedly performed a D5 acceptance transition." >&2; exit 1
fi

printf 'D4-3 repair integration passed: %s HTTP checks plus real-browser repair start, arrival photo, mandatory safety checklist, timeline, purpose-bound evidence, result submission and append-only database assertions.\n' "$count"

# D5 is intentionally stacked on D4: run its acceptance/rework lifecycle after the D4 repair fixture exists.
D5_ACCEPTANCE_CI=1 bash scripts/tests/d5-acceptance.sh
