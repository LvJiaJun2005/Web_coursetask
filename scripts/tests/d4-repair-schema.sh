#!/usr/bin/env bash
# D4-3 repair-round, append-only timeline, evidence and submission invariants.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D4_REPAIR_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${DB_PASSWORD:?}"
export PGPASSWORD="$DB_PASSWORD"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" "$@"; }

# Print named failures before the strict assertions below; this keeps CI logs actionable.

checks_schema="$(query <<'SQL'
WITH checks(name, ok) AS (VALUES
    ('rounds_table', to_regclass('app.work_order_repair_rounds') IS NOT NULL),
    ('records_table', to_regclass('app.work_order_repair_records') IS NOT NULL),
    ('attachments_table', to_regclass('app.work_order_repair_attachments') IS NOT NULL),
    ('safety_items_table', to_regclass('app.work_order_repair_safety_items') IS NOT NULL),
    ('safety_assessments_table', to_regclass('app.work_order_repair_safety_assessments') IS NOT NULL),
    ('submissions_table', to_regclass('app.work_order_repair_submissions') IS NOT NULL),
    ('active_safety_items_four', (SELECT count(*) FROM app.work_order_repair_safety_items WHERE active)=4),
    ('repair_execute_permission', EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='TECHNICIAN_REPAIR_EXECUTE')),
    ('technician_role_permission', EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code='TECHNICIAN' AND permission_code='TECHNICIAN_REPAIR_EXECUTE')),
    ('notification_code_constraint', EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='app.user_notifications'::regclass AND conname='ck_user_notifications_notification_code' AND pg_get_constraintdef(oid) LIKE '%REPAIR_SUBMITTED%' AND pg_get_constraintdef(oid) LIKE '%ASSIGNMENT_CREATED%' AND pg_get_constraintdef(oid) LIKE '%DISPATCH_FAILURE_THRESHOLD%' AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_TERMINATION_REQUESTED%' AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_TERMINATION_DECIDED%' AND pg_get_constraintdef(oid) LIKE '%ACCEPTANCE_ASSIGNED%' AND pg_get_constraintdef(oid) LIKE '%ACCEPTANCE_COMPLETED%' AND pg_get_constraintdef(oid) LIKE '%WORK_ORDER_REWORK_REQUIRED%')),
    ('attachment_evidence_type_column', EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='app' AND table_name='work_order_repair_attachments' AND column_name='evidence_type')),
    ('active_round_unique_index', EXISTS(SELECT 1 FROM pg_indexes WHERE schemaname='app' AND indexname='uq_work_order_repair_round_active')),
    ('round_number_unique_index', EXISTS(SELECT 1 FROM pg_indexes WHERE schemaname='app' AND indexname='uq_work_order_repair_round_no')),
    ('arrival_unique_index', EXISTS(SELECT 1 FROM pg_indexes WHERE schemaname='app' AND indexname='uq_work_order_repair_arrival')),
    ('evidence_type_check_constraint', EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='app.work_order_repair_attachments'::regclass AND conname='ck_work_order_repair_attachment_evidence_type')),
    ('round_insert_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_rounds'::regclass AND tgname='work_order_repair_round_insert_guard')),
    ('round_update_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_rounds'::regclass AND tgname='work_order_repair_round_update_guard')),
    ('record_insert_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_records'::regclass AND tgname='work_order_repair_record_insert_guard')),
    ('record_update_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_records'::regclass AND tgname='work_order_repair_record_update_guard')),
    ('attachment_insert_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_attachments'::regclass AND tgname='work_order_repair_attachment_insert_guard')),
    ('attachment_update_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_attachments'::regclass AND tgname='work_order_repair_attachment_update_guard')),
    ('safety_insert_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_safety_assessments'::regclass AND tgname='work_order_repair_safety_assessment_insert_guard')),
    ('safety_update_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_safety_assessments'::regclass AND tgname='work_order_repair_safety_assessment_update_guard')),
    ('submission_insert_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_order_repair_submissions'::regclass AND tgname='work_order_repair_submission_insert_guard')),
    ('work_order_update_trigger', EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='app.work_orders'::regclass AND tgname='work_order_update_guard')),
    ('work_order_update_round_variable', position('v_repair_round_id BIGINT;' IN pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0),
    ('work_order_update_qualified_round', position('s.repair_round_id=v_repair_round_id' IN pg_get_functiondef('app.validate_work_order_update()'::regprocedure))>0),
    ('work_order_update_no_ambiguous_round', position('s.repair_round_id=repair_round_id' IN pg_get_functiondef('app.validate_work_order_update()'::regprocedure))=0),
    ('safety_requires_arrival', position('Arrival must be confirmed before the safety assessment' IN pg_get_functiondef('app.validate_work_order_repair_safety_assessment_insert()'::regprocedure))>0),
    ('safety_json_type_before_length', position('jsonb_typeof(NEW.checks)' IN pg_get_functiondef('app.validate_work_order_repair_safety_assessment_insert()'::regprocedure)) < position('jsonb_array_length(NEW.checks)' IN pg_get_functiondef('app.validate_work_order_repair_safety_assessment_insert()'::regprocedure))),
    ('attachment_insert_lock_before_safety_check', position('FOR UPDATE' IN pg_get_functiondef('app.validate_work_order_repair_attachment_insert()'::regprocedure)) < position('A cleared safety assessment is required before uploading repair-result evidence' IN pg_get_functiondef('app.validate_work_order_repair_attachment_insert()'::regprocedure))),
    ('attachment_update_has_lock', position('FOR UPDATE' IN pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))>0),
    ('attachment_update_tech_check_after_lock', position('current_technician_user_id' IN pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure)) > position('FOR UPDATE' IN pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))),
    ('attachment_update_publish_check_after_lock', position('A cleared safety assessment is required before publishing repair-result evidence' IN pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure)) > position('FOR UPDATE' IN pg_get_functiondef('app.protect_work_order_repair_attachment()'::regprocedure))),
    ('submission_requires_arrival', position('ARRIVAL_CONFIRMED' IN pg_get_functiondef('app.validate_work_order_repair_submission_insert()'::regprocedure))>0)
)
SELECT COALESCE(string_agg(name, ', ' ORDER BY name), 'none') FROM checks WHERE NOT ok;
SQL
)"
echo "D4-3 schema failing checks: ${checks_schema}"

checks_privilege="$(query <<'SQL'
WITH checks(name, ok) AS (VALUES
    ('rounds_select', has_table_privilege('app_runtime','app.work_order_repair_rounds','SELECT')),
    ('rounds_no_delete', NOT has_table_privilege('app_runtime','app.work_order_repair_rounds','DELETE')),
    ('rounds_insert_work_order', has_column_privilege('app_runtime','app.work_order_repair_rounds','work_order_id','INSERT')),
    ('rounds_no_insert_status', NOT has_column_privilege('app_runtime','app.work_order_repair_rounds','status','INSERT')),
    ('rounds_update_status', has_column_privilege('app_runtime','app.work_order_repair_rounds','status','UPDATE')),
    ('rounds_no_update_technician', NOT has_column_privilege('app_runtime','app.work_order_repair_rounds','technician_user_id','UPDATE')),
    ('records_select', has_table_privilege('app_runtime','app.work_order_repair_records','SELECT')),
    ('records_insert_content', has_column_privilege('app_runtime','app.work_order_repair_records','content','INSERT')),
    ('records_no_insert_created_at', NOT has_column_privilege('app_runtime','app.work_order_repair_records','created_at','INSERT')),
    ('records_no_update', NOT has_table_privilege('app_runtime','app.work_order_repair_records','UPDATE')),
    ('attachments_select', has_table_privilege('app_runtime','app.work_order_repair_attachments','SELECT')),
    ('attachments_insert_evidence_type', has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','INSERT')),
    ('attachments_no_update_evidence_type', NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','evidence_type','UPDATE')),
    ('attachments_insert_storage_key', has_column_privilege('app_runtime','app.work_order_repair_attachments','storage_key','INSERT')),
    ('attachments_update_status', has_column_privilege('app_runtime','app.work_order_repair_attachments','status','UPDATE')),
    ('attachments_no_insert_status', NOT has_column_privilege('app_runtime','app.work_order_repair_attachments','status','INSERT')),
    ('safety_items_select', has_table_privilege('app_runtime','app.work_order_repair_safety_items','SELECT')),
    ('safety_assessments_select', has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','SELECT')),
    ('safety_assessments_insert_checks', has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','checks','INSERT')),
    ('safety_assessments_no_insert_status', NOT has_column_privilege('app_runtime','app.work_order_repair_safety_assessments','assessment_status','INSERT')),
    ('safety_assessments_no_update', NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','UPDATE')),
    ('safety_assessments_no_delete', NOT has_table_privilege('app_runtime','app.work_order_repair_safety_assessments','DELETE')),
    ('submissions_select', has_table_privilege('app_runtime','app.work_order_repair_submissions','SELECT')),
    ('submissions_insert_diagnosis', has_column_privilege('app_runtime','app.work_order_repair_submissions','diagnosis','INSERT')),
    ('submissions_insert_submitted_at', has_column_privilege('app_runtime','app.work_order_repair_submissions','submitted_at','INSERT')),
    ('submissions_no_insert_created_at', NOT has_column_privilege('app_runtime','app.work_order_repair_submissions','created_at','INSERT')),
    ('submissions_no_update', NOT has_table_privilege('app_runtime','app.work_order_repair_submissions','UPDATE')),
    ('work_orders_update_status', has_column_privilege('app_runtime','app.work_orders','status','UPDATE'))
)
SELECT COALESCE(string_agg(name, ', ' ORDER BY name), 'none') FROM checks WHERE NOT ok;
SQL
)"
echo "D4-3 privilege failing checks: ${checks_privilege}"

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
