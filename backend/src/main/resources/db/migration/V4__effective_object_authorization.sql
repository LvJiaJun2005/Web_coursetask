-- D1-5: bind new delegated grants to their actual source; preserve historical rows.
ALTER TABLE app.region_grants
    ADD COLUMN parent_grant_id BIGINT REFERENCES app.region_grants(id),
    ADD COLUMN revoked_by BIGINT REFERENCES app.users(id),
    ADD COLUMN revocation_reason VARCHAR(1000),
    ADD CONSTRAINT ck_region_grants_parent_not_self CHECK (parent_grant_id IS NULL OR parent_grant_id <> id);
CREATE INDEX ix_region_grants_parent ON app.region_grants(parent_grant_id);

CREATE VIEW app.active_region_ancestry AS
WITH RECURSIVE tree(id, ancestors) AS (
    SELECT id, ARRAY[id]::bigint[]
    FROM app.regions WHERE parent_id IS NULL AND status='ACTIVE'
    UNION ALL
    SELECT r.id, t.ancestors || r.id
    FROM app.regions r JOIN tree t ON r.parent_id=t.id
    WHERE r.status='ACTIVE' AND NOT (r.id=ANY(t.ancestors))
)
SELECT id AS region_id, unnest(ancestors) AS ancestor_id FROM tree;

-- V3 had no parent reference. Only bind direct, unambiguous bootstrap descendants.
-- Other pre-existing grants remain as historical records, but cannot confer authority
-- without an explicit regrant/review. Never guess a nested historical grant's source.
WITH candidates AS (
    SELECT c.id AS child_id, min(p.id) AS parent_id
    FROM app.region_grants c JOIN app.region_grants p
      ON p.grantee_admin_user_id=c.grantor_admin_user_id
     AND p.grantor_admin_user_id=p.grantee_admin_user_id
     AND p.is_bootstrap_grant AND p.scope_type='CAMPUS'
     AND p.valid_from<=c.valid_from
     AND (p.valid_to IS NULL OR (c.valid_to IS NOT NULL AND p.valid_to>=c.valid_to))
     AND ('*'=ANY(p.permission_codes) OR
          (c.permission_codes<@p.permission_codes AND 'REGION_GRANT_CREATE'=ANY(p.permission_codes)))
    WHERE c.scope_type='REGION' AND NOT c.is_bootstrap_grant
    GROUP BY c.id HAVING count(*)=1
)
UPDATE app.region_grants c SET parent_grant_id=p.parent_id
FROM candidates p WHERE c.id=p.child_id;

-- Each row represents one permission on one rooted grant path.
-- A child cannot outlive, exceed, or become independent from its exact source.
CREATE VIEW app.effective_region_permissions AS
WITH RECURSIVE live_grants AS (
    SELECT g.* FROM app.region_grants g
    JOIN app.users a ON a.id=g.grantor_admin_user_id AND a.role_code='BUSINESS_ADMIN' AND a.status='ACTIVE'
    JOIN app.users b ON b.id=g.grantee_admin_user_id AND b.role_code='BUSINESS_ADMIN' AND b.status='ACTIVE'
    WHERE g.revoked_at IS NULL AND g.valid_from<=CURRENT_TIMESTAMP
      AND (g.valid_to IS NULL OR g.valid_to>CURRENT_TIMESTAMP)
      AND (g.scope_type='CAMPUS' OR EXISTS(
          SELECT 1 FROM app.active_region_ancestry r WHERE r.region_id=g.region_id))
), effective(grant_id, user_id, region_id, permission_code, delegable, effective_from, effective_until) AS (
    SELECT g.id,g.grantee_admin_user_id,g.region_id,p.permission_code,
           ('*'=ANY(g.permission_codes) OR 'REGION_GRANT_CREATE'=ANY(g.permission_codes)),
           g.valid_from,g.valid_to
    FROM live_grants g JOIN app.role_permissions p ON p.role_code='BUSINESS_ADMIN'
      AND ('*'=ANY(g.permission_codes) OR p.permission_code=ANY(g.permission_codes))
    WHERE g.scope_type='CAMPUS' AND g.is_bootstrap_grant
      AND g.parent_grant_id IS NULL AND g.grantor_admin_user_id=g.grantee_admin_user_id
    UNION
    SELECT g.id,g.grantee_admin_user_id,g.region_id,e.permission_code,
           ('REGION_GRANT_CREATE'=ANY(g.permission_codes)),
           GREATEST(e.effective_from,g.valid_from),LEAST(e.effective_until,g.valid_to)
    FROM effective e JOIN live_grants g
      ON g.parent_grant_id=e.grant_id AND g.grantor_admin_user_id=e.user_id
    WHERE e.delegable AND g.scope_type='REGION' AND NOT g.is_bootstrap_grant
      AND g.grantee_admin_user_id<>g.grantor_admin_user_id
      AND e.permission_code=ANY(g.permission_codes)
      AND (e.region_id IS NULL OR EXISTS(
          SELECT 1 FROM app.active_region_ancestry r
          WHERE r.region_id=g.region_id AND r.ancestor_id=e.region_id))
)
SELECT DISTINCT grant_id,user_id,region_id,permission_code,delegable,effective_from,effective_until FROM effective;

GRANT SELECT ON app.active_region_ancestry,app.effective_region_permissions TO app_runtime;
