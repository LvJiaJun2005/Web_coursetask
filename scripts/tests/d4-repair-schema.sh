#!/usr/bin/env bash
# D4-3 repair-round, append-only timeline, evidence and submission invariants.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D4_REPAIR_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${DB_PASSWORD:?}"
export PGPASSWORD="$DB_PASSWORD"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" "$@"; }

query <<'SQL' | grep -qx t
SELECT to_regclass('app.work_order_repair_rounds') IS NOT NULL
 AND to_regclass('app.work_order_repair_records') IS NOT NULL
 AND to_regclass('app.work_order_repair_attachments') IS NOT NULL
 AND to_regclass('app.work_order_repair_safety_items') IS NOT NULL
 AND to_regclass('app.work_order_repair_safety_assessments') IS NOT NULL
 AND to_regclass('app.work_order_repair_submissions') IS NOT NULL
 AND (SELECT count(*) FROM app.work_order_repair_safety_items WHERE active)=4
 AND EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='TECHNICIAN_REPAIR_EXECUTE')
 AND EXISTS(SELECT 1 FROM app.role_permissions
   WHERE role_code='TECHNICIAN' AND permission_code='TECHNICIAN_REPAIR_EXECUTE')
 AND EXISTS(SELECT 1 FROM pg_constraint
   WHERE conrelid='app.user_notifications'::regclass
     AND conname='ck_user_notifications_notification_code'
     AND pg_get_constraintdef(oid) LIKE '%REPAIR_SUBMITTED%'
     AND pg_get_constraintdef(oid) LIKE '%ASSIGNMENT_CREATED%'
     AND pg_get_constraintdef(oid) LIKE '%DISPATCH_FAILURE_THRESHOLD%')
 AND EXISTS(SELECT 1 FROM information_schema.columns
   WHERE table_schema='app' AND table_name='work_order_repair_attachments'
     AND column_name='evidence_type')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_work_order_repair_round_active')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_work_order_repair_round_no')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_work_order_repair_arrival')
 AND EXISTS(SELECT 1 FROM pg_constraint
   WHERE conrelid='app.work_order_repair_attachments'::regclass
     AND conname='ck_work_order_repair_attachment_evidence_type')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_rounds'::regclass
     AND tgname='work_order_repair_round_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_rounds'::regclass
     AND tgname='work_order_repair_round_update_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_records'::regclass
     AND tgname='work_order_repair_record_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_records'::regclass
     AND tgname='work_order_repair_record_update_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_attachments'::regclass
     AND tgname='work_order_repair_attachment_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_attachments'::regclass
     AND tgname='work_order_repair_attachment_update_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_safety_assessments'::regclass
     AND tgname='work_order_repair_safety_assessment_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_safety_assessments'::regclass
     AND tgname='work_order_repair_safety_assessment_update_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_repair_submissions'::regclass
     AND tgname='work_order_repair_submission_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_orders'::regclass
     AND tgname='work_order_update_guard')
 AND position('v_repair_round_id BIGINT;' IN
   pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0
 AND position('s.repair_round_id=v_repair_round_id' IN
   pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0
 AND position('s.repair_round_id=repair_round_id' IN
   pg_get_functiondef('app.validate_work_order_update()'::regprocedure))=0
 AND position('Arrival must be confirmed before the safety assessment'
   IN pg_get_functiondef('app.validate_work_order_repair_safety_assessment_insert()'::regprocedure))>0
 AND position('jsonb_typeof(NEW.checks)' IN
   pg_get_functiondef('app.validate_work_order_repair_safety_assessment_insert()'::regprocedure))
   < position('jsonb_array_length(NEW.checks)' IN
   pg_get_functiondef('app.validate_work_order_repair_safety_assessment_insert()'::regprocedure))
 AND position('FOR UPDATE' IN
   pg_get_functiondef('app.validate_work_order_repair_attachment_insert()'::regprocedure))
   < position('A cleared safety assessment is required before uploading repair-result evidence' IN
   pg_get_functiondef('app.validate_work_order_repair_attachment_insert()'::regprocedure))
 AND position('FOR UPDATE' IN
   pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))>0
 AND position('current_technician_user_id' IN
   pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))
   > position('FOR UPDATE' IN
   pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))
 AND position('A cleared safety assessment is required before publishing repair-result evidence' IN
   pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))
   > position('FOR UPDATE' IN
   pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))
 AND position('ARRIVAL_CONFIRMED'
   IN pg_get_functiondef('app.validate_work_order_repair_submission_insert()'::regprocedure))>0;
SQL

query <<'SQL' | grep -qx t
SELECT has_table_privilege('app_runtime','app.work_order_repair_rounds','SELECT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_rounds','DELETE')
 AND has_column_privilege('app_runtime','app.work_order_repair_rounds','work_order_id','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_rounds','status','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_repair_rounds','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_rounds','technician_user_id','UPDATE')
 AND has_table_privilege('app_runtime','app.work_order_repair_records','SELECT')
 AND has_column_privilege('app_runtime','app.work_order_repair_records','content','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_records','created_at','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_records','UPDATE')
 AND has_table_privilege('app_runtime','app.work_order_repair_attachments','SELECT')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','UPDATE')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','storage_key','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_repair_attachments','status','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','status','INSERT')
 AND has_table_privilege('app_runtime','app.work_order_repair_safety_items','SELECT')
 AND has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','SELECT')
 AND has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','checks','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','assessment_status','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','DELETE')
 AND has_table_privilege('app_runtime','app.work_order_repair_submissions','SELECT')
 AND has_column_privilege('app_runtime','app.work_order_repair_submissions','diagnosis','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_repair_submissions','submitted_at','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_repair_submissions','created_at','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_repair_submissions','UPDATE')
 AND has_column_privilege('app_runtime','app.work_orders','status','UPDATE');
SQL

echo 'D4-3 repair schema passed: repair rounds, append-only timeline, private evidence, required submission and least-privilege runtime grants verified.'
