#!/usr/bin/env bash
# Read-only verification of the disposable import integration database.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D1_SECURITY_CI:-}" == 1 ]]
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$DB_NAME" <<'SQL' | grep -qx t
SELECT (SELECT count(*) FROM app.facility_import_batches)=5
 AND (SELECT count(*) FROM app.facility_import_batches WHERE status='COMMITTED')=3
 AND (SELECT count(*) FROM app.facility_import_results)=4
 AND (SELECT count(*) FROM app.facility_import_validations)=7
 AND (SELECT count(*) FROM app.facilities WHERE name IN ('D22 valid active','D22 valid disabled','D22 stale category','D22 browser facility'))=4
 AND NOT EXISTS(SELECT 1 FROM app.facilities WHERE name IN ('D22 blocked valid','D22 outside area','D22 invalid values','D22 revoked region'))
 AND (SELECT count(*) FROM app.facility_history h JOIN app.facility_import_results r ON h.facility_id=r.facility_id)=5
 AND (SELECT count(*) FROM app.facility_region_history h JOIN app.facility_import_results r ON h.facility_id=r.facility_id)=4
 AND (SELECT count(*) FROM app.facility_location_history h JOIN app.facility_import_results r ON h.facility_id=r.facility_id)=4
 AND (SELECT count(*) FROM app.audit_events WHERE resource_type='FACILITY_IMPORT' AND action_code='FACILITY_IMPORT_UPLOAD')=5
 AND (SELECT count(*) FROM app.audit_events WHERE resource_type='FACILITY_IMPORT' AND action_code='FACILITY_IMPORT_VALIDATE')=7
 AND (SELECT count(*) FROM app.audit_events WHERE resource_type='FACILITY_IMPORT' AND action_code='FACILITY_IMPORT_COMMIT')=3
 AND NOT has_table_privilege('app_runtime','app.facility_import_rows','UPDATE')
 AND NOT has_table_privilege('app_runtime','app.facility_import_validations','DELETE')
 AND NOT has_table_privilege('app_runtime','app.facility_import_results','UPDATE');
SQL
echo 'D2-2 isolated database assertions passed: 5 batches, 3 commits, 4 distinct facility results, 7 validation versions, facility histories and audit counts; append-only permissions verified.'
