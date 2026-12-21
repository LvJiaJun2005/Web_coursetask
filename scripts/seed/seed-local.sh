#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export D8_SESSION="/run/user/$(id -u)/wisdom-campus-d8.session"
[[ -O "$D8_SESSION" && $(stat -c %a "$D8_SESSION") = 600 ]]
[[ $(docker compose port db 5432) = 127.0.0.1:55433 ]]
set -a
source .env
set +a
[[ $DB_HOST == 127.0.0.1 && $DB_PORT == 55433 && $DB_NAME == campus_ops_db ]]
export D8_MODE="${1:-preview}" BOOTSTRAP_ADMIN_ENABLED=false PREDICTION_SCHEDULER_ENABLED=false
[[ $D8_MODE == preview || $D8_MODE == apply || $D8_MODE == retire-preview || $D8_MODE == retire ]]
mvn -o -q -pl backend -Dtest=D8LocalSeed test
