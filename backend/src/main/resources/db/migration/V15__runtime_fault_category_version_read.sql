-- Runtime services resolve immutable category-version snapshots while reporting,
-- creating work orders, dispatching and managing qualification requirements.
-- Make the required read access explicit instead of relying on default privileges.
GRANT SELECT ON app.fault_category_versions TO app_runtime;
GRANT SELECT ON app.region_fault_category_versions TO app_runtime;

REVOKE UPDATE, DELETE ON app.fault_category_versions FROM app_runtime;
REVOKE UPDATE, DELETE ON app.region_fault_category_versions FROM app_runtime;
