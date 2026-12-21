#!/usr/bin/env bash
# D4-1 database invariants and least-privilege checks for dispatch attempts.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D4_DISPATCH_CI:-}" == 1 ]]
[[ "${DB_NAME:-}" == campus_ops_db && "${DB_HOST:-localhost}" == localhost ]]
: "${DB_PASSWORD:?}"
export PGPASSWORD="$DB_PASSWORD"
query() {
  psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" "$@"
}

query <<'SQL' | grep -qx t
SELECT to_regclass('app.work_order_assignments') IS NOT NULL
 AND EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='WORK_ORDER_DISPATCH')
 AND EXISTS(SELECT 1 FROM app.role_permissions
   WHERE role_code='BUSINESS_ADMIN' AND permission_code='WORK_ORDER_DISPATCH')
 AND EXISTS(SELECT 1 FROM app.role_permissions
   WHERE role_code='TECHNICIAN' AND permission_code='REPAIR_CURRENT_ASSIGNMENT')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_work_order_assignment_active')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='uq_work_order_assignment_response_key')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_assignments'::regclass AND tgname='work_order_assignment_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_assignments'::regclass AND tgname='work_order_assignment_update_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_order_assignments'::regclass AND tgname='work_order_assignment_event_required')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.work_orders'::regclass AND tgname='work_order_update_guard')
 AND (SELECT is_nullable='YES' FROM information_schema.columns
   WHERE table_schema='app' AND table_name='work_order_events' AND column_name='actor_id')
 AND EXISTS(SELECT 1 FROM pg_constraint
   WHERE conrelid='app.work_order_events'::regclass AND contype='c'
     AND pg_get_constraintdef(oid) LIKE '%ASSIGNMENT_CREATED%');
SQL

query <<'SQL' | grep -qx t
SELECT has_table_privilege('app_runtime','app.work_order_assignments','SELECT')
 AND NOT has_table_privilege('app_runtime','app.work_order_assignments','INSERT')
 AND NOT has_table_privilege('app_runtime','app.work_order_assignments','UPDATE')
 AND has_column_privilege('app_runtime','app.work_order_assignments','assigned_to','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_assignments','assignment_mode','INSERT')
 AND NOT has_column_privilege('app_runtime','app.work_order_assignments','status','INSERT')
 AND has_column_privilege('app_runtime','app.work_order_assignments','status','UPDATE')
 AND has_column_privilege('app_runtime','app.work_order_assignments','responded_at','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.work_order_assignments','assigned_to','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_order_assignments','DELETE')
 AND has_sequence_privilege('app_runtime','app.work_order_assignments_id_seq','USAGE')
 AND has_column_privilege('app_runtime','app.work_orders','status','UPDATE')
 AND has_column_privilege('app_runtime','app.work_orders','current_technician_user_id','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.work_orders','UPDATE')
 AND has_column_privilege('app_runtime','app.work_order_events','actor_id','INSERT');
SQL

query <<'SQL' | grep -qx t
SELECT to_regclass('app.user_notifications') IS NOT NULL
 AND EXISTS(SELECT 1 FROM app.permissions WHERE permission_code='NOTIFICATION_READ')
 AND NOT EXISTS(SELECT 1 FROM app.roles r
   WHERE r.role_code IN ('CAMPUS_USER','BUSINESS_ADMIN','TECHNICIAN','ACCEPTOR')
     AND NOT EXISTS(SELECT 1 FROM app.role_permissions p
       WHERE p.role_code=r.role_code AND p.permission_code='NOTIFICATION_READ'))
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='ix_user_notifications_unread')
 AND EXISTS(SELECT 1 FROM pg_indexes
   WHERE schemaname='app' AND indexname='ix_work_order_assignments_expiry_scan')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.user_notifications'::regclass AND tgname='user_notification_insert_guard')
 AND EXISTS(SELECT 1 FROM pg_trigger
   WHERE tgrelid='app.user_notifications'::regclass AND tgname='user_notification_update_guard');
SQL

query <<'SQL' | grep -qx t
SELECT has_table_privilege('app_runtime','app.user_notifications','SELECT')
 AND NOT has_table_privilege('app_runtime','app.user_notifications','INSERT')
 AND NOT has_table_privilege('app_runtime','app.user_notifications','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.user_notifications','DELETE')
 AND has_column_privilege('app_runtime','app.user_notifications','recipient_user_id','INSERT')
 AND has_column_privilege('app_runtime','app.user_notifications','message','INSERT')
 AND NOT has_column_privilege('app_runtime','app.user_notifications','read_at','INSERT')
 AND has_column_privilege('app_runtime','app.user_notifications','read_at','UPDATE')
 AND NOT has_column_privilege('app_runtime','app.user_notifications','title','UPDATE')
 AND has_sequence_privilege('app_runtime','app.user_notifications_id_seq','USAGE');
SQL

echo 'D4 dispatch and notification schema passed: single-active-assignment, immutable history, scoped notifications and narrow runtime privileges verified.'
