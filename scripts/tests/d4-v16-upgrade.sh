#!/usr/bin/env bash
# Verify a populated V15 database upgrades to the least-privilege advisory-lock implementation.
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

before="$(query -c "SELECT md5(string_agg(row_to_json(w)::text,'|' ORDER BY id)) FROM app.work_orders w")"
mvn -B -pl backend flyway:migrate -Dflyway.target=16
[[ "$(query -c "SELECT md5(string_agg(row_to_json(w)::text,'|' ORDER BY id)) FROM app.work_orders w")" == "$before" ]]

query <<'SQL' | grep -qx t
SELECT pg_get_functiondef('app.validate_fault_category_qualification_set_insert()'::regprocedure)
         LIKE '%pg_advisory_xact_lock%'
 AND pg_get_functiondef('app.validate_fault_category_qualification_set_insert()'::regprocedure)
         NOT LIKE '%FOR UPDATE%'
 AND pg_get_functiondef('app.validate_work_order_qualification_snapshot()'::regprocedure)
         LIKE '%pg_advisory_xact_lock%'
 AND pg_get_functiondef('app.validate_work_order_qualification_snapshot()'::regprocedure)
         NOT LIKE '%FOR SHARE%'
 AND has_table_privilege('app_runtime','app.fault_category_versions','SELECT')
 AND NOT has_table_privilege('app_runtime','app.fault_category_versions','UPDATE');
SQL

echo 'D4 V15-to-V16 populated upgrade passed: work-order history is unchanged; qualification snapshot concurrency uses advisory locks without immutable-table write privilege.'

D1_SECURITY_CI=1 bash scripts/tests/d4-v17-upgrade.sh
