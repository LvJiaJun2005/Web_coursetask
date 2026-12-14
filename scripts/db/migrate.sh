#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [[ ! -f "$ROOT/.env" ]]; then echo "Copy .env.example to .env first." >&2; exit 1; fi
set -a; source "$ROOT/.env"; set +a
: "${MIGRATOR_PASSWORD:?MIGRATOR_PASSWORD is required}"
export MIGRATOR_USERNAME="${MIGRATOR_USERNAME:-app_migrator}"
export MIGRATION_DB_URL="jdbc:postgresql://${MIGRATION_DB_HOST:-${DB_HOST:-localhost}}:${DB_PORT:-5432}/${DB_NAME:-campus_ops_db}?currentSchema=app"
cd "$ROOT"
mvn -B -pl backend flyway:migrate