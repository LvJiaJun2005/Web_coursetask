#!/usr/bin/env bash
# Verify a populated V16 database upgrades to V17 and accepts repair-submission notifications.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D1_SECURITY_CI:-}" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
db=d15_upgrade_ci
export PGPASSWORD="$DB_PASSWORD"
export MIGRATION_DB_URL="jdbc:postgresql://localhost:$DB_PORT/$db?currentSchema=app"
query() { psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" "$@"; }

old_constraint="$(query -c "SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conrelid='app.user_notifications'::regclass AND conname='user_notifications_notification_code_check'")"
[[ "$old_constraint" == *"DISPATCH_FAILURE_THRESHOLD"* ]]
[[ "$old_constraint" != *"REPAIR_SUBMITTED"* ]]
before_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"

mvn -B -pl backend flyway:migrate -Dflyway.target=17

after_notifications="$(query -c "SELECT md5(COALESCE(string_agg(row_to_json(n)::text,'|' ORDER BY id),'')) FROM app.user_notifications n")"
[[ "$after_notifications" == "$before_notifications" ]]

query <<'SQL' | grep -qx t
SELECT EXISTS(
  SELECT 1 FROM pg_constraint
  WHERE conrelid='app.user_notifications'::regclass
    AND conname='ck_user_notifications_notification_code'
    AND pg_get_constraintdef(oid) LIKE '%REPAIR_SUBMITTED%'
    AND pg_get_constraintdef(oid) LIKE '%ASSIGNMENT_CREATED%'
    AND pg_get_constraintdef(oid) LIKE '%DISPATCH_FAILURE_THRESHOLD%'
) AND NOT EXISTS(
  SELECT 1 FROM pg_constraint
  WHERE conrelid='app.user_notifications'::regclass
    AND conname='user_notifications_notification_code_check'
) AND has_table_privilege('app_runtime','app.user_notifications','SELECT')
  AND has_column_privilege('app_runtime','app.user_notifications','notification_code','INSERT')
  AND NOT has_table_privilege('app_runtime','app.user_notifications','UPDATE')
  AND NOT has_table_privilege('app_runtime','app.user_notifications','DELETE');
SQL

# Exercise the new notification code under the actual runtime role; roll back the probe.
query <<'SQL' | grep -qx REPAIR_SUBMITTED
BEGIN;
INSERT INTO app.user_notifications(
 recipient_user_id,category_code,notification_code,title,message,
 resource_type,resource_id,deduplication_key
)
SELECT id,'WORK_ORDER_PROGRESS','REPAIR_SUBMITTED',
 'CI repair submission notification probe',
 'Verifies that the V17 notification allow-list accepts repair submission.',
 'WORK_ORDER',1,'d4-v17-notification-probe'
FROM app.users WHERE status='ACTIVE'
ORDER BY id LIMIT 1
RETURNING notification_code;
ROLLBACK;
SQL

actual_version="$(query -c "SELECT max(version::integer) FROM app.flyway_schema_history WHERE success")"
if [[ "$actual_version" != "17" ]]; then
  echo "Expected D4 populated-upgrade chain to stop at V17; found V${actual_version:-none}." >&2
  exit 1
fi

echo 'D4 V16-to-V17 populated upgrade passed: notification history is unchanged, existing notification codes remain valid, and app_runtime can insert REPAIR_SUBMITTED without gaining update/delete privileges.'
