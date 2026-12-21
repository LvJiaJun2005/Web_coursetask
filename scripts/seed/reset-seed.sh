#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bash scripts/seed/verify-seed.sh
read -r -p '停用本批 22 个账号和 94 个设施，保留工单和审计。输入 D8_USST 确认：' batch
[[ $batch == D8_USST ]] || exit 1
read -r -p '停用后不会自动重新启用。再次输入 DISABLE 确认：' action
[[ $action == DISABLE ]] || exit 1
D8_CONFIRM=D8_USST bash scripts/seed/seed-local.sh retire
