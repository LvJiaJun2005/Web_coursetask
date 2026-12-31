#!/usr/bin/env bash
# Separate disposable database: verify upgrading existing V3 data to V4.
set -Eeuo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${D1_SECURITY_CI:-}" == 1 ]]
cd "$(dirname "$0")/../.."
set -a
source .env
set +a
[[ "$DB_HOST" == localhost && "$DB_NAME" == campus_ops_db ]]
db=d15_upgrade_ci
docker compose exec -T db psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -c "CREATE DATABASE $db"
docker compose exec -T db psql -X -v ON_ERROR_STOP=1 -U postgres -d "$db" <<'SQL'
CREATE EXTENSION IF NOT EXISTS postgis;
CREATE SCHEMA app AUTHORIZATION app_migrator;
GRANT USAGE ON SCHEMA app TO app_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app GRANT SELECT,INSERT,UPDATE,DELETE ON TABLES TO app_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE app_migrator IN SCHEMA app GRANT USAGE,SELECT ON SEQUENCES TO app_runtime;
SQL
export MIGRATION_DB_URL="jdbc:postgresql://localhost:$DB_PORT/$db?currentSchema=app"
mvn -B -pl backend flyway:migrate -Dflyway.target=3
export PGPASSWORD="$DB_PASSWORD"
psql -X -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" <<'SQL'
INSERT INTO app.users(username,display_name,password_hash,role_code,status)
SELECT name,name,'isolated-fixture-not-for-login','BUSINESS_ADMIN','ACTIVE'
FROM (VALUES ('upgrade-root'),('upgrade-direct'),('upgrade-nested'),('upgrade-expired')) v(name);
INSERT INTO app.regions(region_code,region_name,parent_id)
SELECT 'UPGRADE_REGION','Upgrade region',id FROM app.regions WHERE region_code='CAMPUS_ROOT';
INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,valid_from,reason,scope_type,is_bootstrap_grant)
SELECT id,id,NULL,ARRAY['*']::text[],CURRENT_TIMESTAMP-interval '10 days','legacy root','CAMPUS',TRUE
FROM app.users WHERE username='upgrade-root';
INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,valid_from,reason,scope_type)
SELECT a.id,b.id,r.id,ARRAY['USER_READ','REGION_GRANT_CREATE']::text[],CURRENT_TIMESTAMP-interval '5 days','legacy direct','REGION'
FROM app.users a,app.users b,app.regions r
WHERE a.username='upgrade-root' AND b.username='upgrade-direct' AND r.region_code='UPGRADE_REGION';
INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,valid_from,reason,scope_type)
SELECT a.id,b.id,r.id,ARRAY['USER_READ']::text[],CURRENT_TIMESTAMP-interval '3 days','legacy nested','REGION'
FROM app.users a,app.users b,app.regions r
WHERE a.username='upgrade-direct' AND b.username='upgrade-nested' AND r.region_code='UPGRADE_REGION';
INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,valid_from,valid_to,reason,scope_type)
SELECT a.id,b.id,r.id,ARRAY['USER_READ']::text[],CURRENT_TIMESTAMP-interval '4 days',CURRENT_TIMESTAMP-interval '1 day','legacy expired','REGION'
FROM app.users a,app.users b,app.regions r
WHERE a.username='upgrade-root' AND b.username='upgrade-expired' AND r.region_code='UPGRADE_REGION';
SQL
mvn -B -pl backend flyway:migrate -Dflyway.target=4
psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" <<'SQL' | grep -qx t
SELECT count(*)=4
 AND count(*) FILTER(WHERE g.reason='legacy root' AND g.parent_grant_id IS NULL)=1
 AND count(*) FILTER(WHERE g.reason='legacy direct' AND p.reason='legacy root')=1
 AND count(*) FILTER(WHERE g.reason='legacy expired' AND p.reason='legacy root')=1
 AND count(*) FILTER(WHERE g.reason='legacy nested' AND g.parent_grant_id IS NULL)=1
FROM app.region_grants g LEFT JOIN app.region_grants p ON p.id=g.parent_grant_id;
SQL
psql -X -qAt -v ON_ERROR_STOP=1 -h localhost -p "$DB_PORT" -U app_runtime -d "$db" <<'SQL' | grep -qx t
SELECT EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username='upgrade-direct' AND p.permission_code='USER_READ')
 AND NOT EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.users u ON u.id=p.user_id WHERE u.username IN ('upgrade-nested','upgrade-expired'));
SQL
echo 'D1-5 V3-to-V4 populated upgrade passed: direct source bound, ambiguous nested and expired records denied, all history retained.'
