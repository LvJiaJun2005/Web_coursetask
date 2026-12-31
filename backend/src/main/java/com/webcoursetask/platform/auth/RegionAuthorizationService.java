package com.webcoursetask.platform.auth;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import java.sql.Array;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

@Service
public class RegionAuthorizationService {
    private final JdbcTemplate jdbc;
    public RegionAuthorizationService(JdbcTemplate jdbc) { this.jdbc = jdbc; }

    private boolean exists(String sql, Object... args) {
        return Boolean.TRUE.equals(jdbc.query(sql, rs -> rs.next() && rs.getBoolean(1), args));
    }

    // Serializes identity/authorization mutations, including revocation and account changes.
    // Call inside the same transaction before checking the actor and object.
    public void lockIdentityWrites() { jdbc.execute("SELECT pg_advisory_xact_lock(2026121101)"); }

    public void assertCurrentActor(AppUserPrincipal actor) {
        if (!exists("""
            SELECT EXISTS(SELECT 1 FROM app.users
            WHERE id=? AND status='ACTIVE' AND role_code=? AND credential_version=?)
            """, actor.id(), actor.roleCode().name(), actor.credentialVersion())) {
            throw new RegionAccessDeniedException("The account authority has changed.");
        }
    }

    public boolean hasPermission(long userId, String permission) {
        return exists("""
            SELECT EXISTS(SELECT 1 FROM app.effective_region_permissions
            WHERE user_id=? AND permission_code=?)
            """, userId, permission);
    }

    public boolean hasCampusPermission(long userId, String permission) {
        return exists("""
            SELECT EXISTS(SELECT 1 FROM app.effective_region_permissions
            WHERE user_id=? AND permission_code=? AND region_id IS NULL)
            """, userId, permission);
    }

    public boolean canAccessRegion(long userId, long regionId, String permission) {
        return exists("""
            SELECT EXISTS(
              SELECT 1 FROM app.effective_region_permissions p
              JOIN app.active_region_ancestry r ON p.region_id IS NULL OR p.region_id=r.ancestor_id
              WHERE p.user_id=? AND p.permission_code=? AND r.region_id=?
            )
            """, userId, permission, regionId);
    }

    public List<Long> accessibleRegionIds(long userId, String permission) {
        return jdbc.query("""
            SELECT DISTINCT r.region_id FROM app.effective_region_permissions p
            JOIN app.active_region_ancestry r ON p.region_id IS NULL OR p.region_id=r.ancestor_id
            WHERE p.user_id=? AND p.permission_code=? ORDER BY r.region_id
            """, (rs, row) -> rs.getLong(1), userId, permission);
    }

    public boolean isBootstrapAdmin(long userId) {
        return exists("""
            SELECT EXISTS(SELECT 1 FROM app.region_grants
            WHERE grantee_admin_user_id=? AND is_bootstrap_grant AND scope_type='CAMPUS')
            """, userId);
    }

    public boolean isValidRegion(long regionId) {
        return exists("SELECT EXISTS(SELECT 1 FROM app.active_region_ancestry WHERE region_id=?)", regionId);
    }

    private static final String GRANT_SELECT = """
        SELECT g.id,g.grantor_admin_user_id,g.grantee_admin_user_id,g.region_id,
          r.region_code,r.region_name,g.permission_codes,g.valid_from,g.valid_to,
          g.revoked_at,g.reason,g.created_at,g.revocation_reason,
          EXISTS(SELECT 1 FROM app.effective_region_permissions p WHERE p.grant_id=g.id) AS effective
        FROM app.region_grants g LEFT JOIN app.regions r ON r.id=g.region_id
        """;

    public List<RegionGrantView> listVisibleGrants(long userId) {
        if (!hasPermission(userId,"REGION_GRANT_READ")) throw new RegionAccessDeniedException("Read permission required.");
        return jdbc.query(GRANT_SELECT + """
            WHERE EXISTS(SELECT 1 FROM app.effective_region_permissions p
               WHERE p.user_id=? AND p.permission_code='REGION_GRANT_READ'
               AND (p.region_id IS NULL OR EXISTS(
                 SELECT 1 FROM app.active_region_ancestry a
                 WHERE a.region_id=g.region_id AND a.ancestor_id=p.region_id)))
            ORDER BY g.created_at DESC,g.id DESC
            """, this::mapGrant, userId);
    }

    public boolean canReadGrant(long actorId, RegionGrantView grant) {
        return hasCampusPermission(actorId,"REGION_GRANT_READ")
            || (grant.regionId()!=null && canAccessRegion(actorId,grant.regionId(),"REGION_GRANT_READ"));
    }

    // Mutation-only authority does not imply access to a grant's historical fields.
    public Object mutationResponse(long actorId, RegionGrantView grant) {
        return canReadGrant(actorId,grant) ? grant : new GrantMutationView(grant.id());
    }

    @Transactional
    public RegionGrantView createGrant(AppUserPrincipal actor,long granteeAdminId,long regionId,Instant validFrom,
                                       Instant validTo,List<String> permissions,String reason) {
        lockIdentityWrites();
        assertCurrentActor(actor);
        return insertGrant(actor.id(),granteeAdminId,regionId,validFrom,validTo,permissions,reason);
    }

    // Shared by account creation/role replacement, in their surrounding transaction.
    public void createAccountGrant(long grantorId,long granteeId,long regionId,List<String> permissions,String reason) {
        Timestamp transactionTime=jdbc.queryForObject("SELECT CURRENT_TIMESTAMP",Timestamp.class);
        insertGrant(grantorId,granteeId,regionId,transactionTime.toInstant(),null,permissions,reason);
    }

    private RegionGrantView insertGrant(long grantorId,long granteeId,long regionId,Instant from,
                                        Instant to,List<String> requested,String reason) {
        if (!hasPermission(grantorId,"REGION_GRANT_CREATE"))
            throw new RegionAccessDeniedException("Grant creation permission required.");
        if (!canAccessRegion(grantorId,regionId,"REGION_GRANT_CREATE") || !isValidRegion(regionId))
            throw new RegionScopeDeniedException();
        if (grantorId==granteeId || isBootstrapAdmin(granteeId) || !exists("""
            SELECT EXISTS(SELECT 1 FROM app.users
            WHERE id=? AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
            """,granteeId)) throw new RegionAccessDeniedException("Invalid grant recipient.");
        if (from==null || (to!=null && (!to.isAfter(from) || !to.isAfter(Instant.now()))))
            throw new IllegalArgumentException("Invalid validity interval.");
        if (requested==null || requested.isEmpty() || requested.size()>80 || requested.stream().anyMatch(p -> p==null || p.isBlank() || p.equals("*")))
            throw new IllegalArgumentException("Explicit permission codes are required.");
        if (reason==null || reason.isBlank() || reason.trim().length()>1000)
            throw new IllegalArgumentException("A grant reason is required.");
        Set<String> selected=new LinkedHashSet<>(requested);
        String[] codes=selected.toArray(String[]::new);
        // All delegated permissions and delegation authority must come from a single
        // effective source grant covering this region and the requested validity.
        List<Long> parents=jdbc.query("""
            SELECT p.grant_id FROM app.effective_region_permissions p
            WHERE p.user_id=? AND p.delegable AND p.permission_code=ANY(?::text[])
              AND p.effective_from<=? AND (p.effective_until IS NULL OR
                  (?::timestamptz IS NOT NULL AND p.effective_until>=?::timestamptz))
              AND (p.region_id IS NULL OR EXISTS(
                SELECT 1 FROM app.active_region_ancestry a
                WHERE a.region_id=? AND a.ancestor_id=p.region_id))
            GROUP BY p.grant_id HAVING count(DISTINCT p.permission_code)=?
            ORDER BY p.grant_id LIMIT 1
            """,(rs,row)->rs.getLong(1),grantorId,codes,Timestamp.from(from),
                to==null?null:Timestamp.from(to),to==null?null:Timestamp.from(to),regionId,selected.size());
        if (parents.isEmpty()) throw new RegionAccessDeniedException("No single effective source covers the requested delegation.");
        if (exists("""
            SELECT EXISTS(SELECT 1 FROM app.region_grants
            WHERE grantor_admin_user_id=? AND grantee_admin_user_id=? AND region_id=? AND revoked_at IS NULL
              AND parent_grant_id IS NOT NULL
              AND (valid_to IS NULL OR valid_to>?)
              AND (?::timestamptz IS NULL OR valid_from<?::timestamptz))
            """,grantorId,granteeId,regionId,Timestamp.from(from),
                to==null?null:Timestamp.from(to),to==null?null:Timestamp.from(to))) throw new RegionGrantConflictException();
        Long id=jdbc.queryForObject("""
            INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,
              valid_from,valid_to,reason,scope_type,parent_grant_id)
            VALUES(?,?,?,?,?,?,?,'REGION',?) RETURNING id
            """,Long.class,grantorId,granteeId,regionId,codes,Timestamp.from(from),
                to==null?null:Timestamp.from(to),reason.trim(),parents.getFirst());
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES(?,'REGION_GRANT_CREATE','REGION_GRANT',?,'SUCCESS',
              jsonb_build_object('granteeAdminUserId',?,'regionId',?,'permissionCount',?,'parentGrantId',?,'reason',?,'permissions',?::text,'validFrom',?::text,'validUntil',?::text) || ?::jsonb)
            """,grantorId,id.toString(),granteeId,regionId,codes.length,parents.getFirst(),reason.trim(),String.join("、",codes),from.toString(),to==null?null:to.toString(), com.webcoursetask.platform.auth.AuthAuditService.context());
        return findGrant(id);
    }

    @Transactional
    public RegionGrantView revokeGrant(AppUserPrincipal actor,long grantId,String reason) {
        lockIdentityWrites();
        assertCurrentActor(actor);
        if (!hasPermission(actor.id(),"REGION_GRANT_REVOKE"))
            throw new RegionAccessDeniedException("Revocation permission required.");
        RegionGrantView grant=findGrant(grantId);
        // Bootstrap authority cannot be revoked via a business API. A regional
        // administrator may revoke only their own grants, within their current scope.
        boolean campus=hasCampusPermission(actor.id(),"REGION_GRANT_REVOKE");
        if (grant.regionId()==null || (!campus && (grant.grantorAdminUserId()!=actor.id()
            || !canAccessRegion(actor.id(),grant.regionId(),"REGION_GRANT_REVOKE"))))
            throw new RegionScopeDeniedException();
        if (grant.revokedAt()!=null) throw new RegionGrantConflictException();
        if (reason==null || reason.isBlank() || reason.trim().length()>1000)
            throw new IllegalArgumentException("A revocation reason is required.");
        jdbc.update("""
            UPDATE app.region_grants SET revoked_at=CURRENT_TIMESTAMP,revoked_by=?,revocation_reason=?
            WHERE id=? AND revoked_at IS NULL
            """,actor.id(),reason.trim(),grantId);
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES(?,'REGION_GRANT_REVOKE','REGION_GRANT',?,'SUCCESS',
              jsonb_build_object('granteeAdminUserId',?,'regionId',?,'reason',?) || ?::jsonb)
            """,actor.id(),Long.toString(grantId),grant.granteeAdminUserId(),grant.regionId(),reason.trim(), com.webcoursetask.platform.auth.AuthAuditService.context());
        return findGrant(grantId);
    }

    private RegionGrantView findGrant(long id) {
        return jdbc.query(GRANT_SELECT+" WHERE g.id=?",rs->{
            if (!rs.next()) throw new RegionScopeDeniedException();
            return mapGrant(rs,0);
        },id);
    }

    private RegionGrantView mapGrant(ResultSet rs,int row) throws SQLException {
        Array array=rs.getArray("permission_codes");
        List<String> permissions=new ArrayList<>();
        if (array!=null) for (Object value:(Object[])array.getArray()) permissions.add(value.toString());
        return new RegionGrantView(rs.getLong("id"),rs.getLong("grantor_admin_user_id"),
            rs.getLong("grantee_admin_user_id"),rs.getObject("region_id")==null?null:rs.getLong("region_id"),
            rs.getString("region_code"),rs.getString("region_name"),List.copyOf(permissions),
            rs.getTimestamp("valid_from").toInstant(),
            rs.getTimestamp("valid_to")==null?null:rs.getTimestamp("valid_to").toInstant(),
            rs.getTimestamp("revoked_at")==null?null:rs.getTimestamp("revoked_at").toInstant(),
            rs.getString("reason"),rs.getTimestamp("created_at").toInstant(),
            rs.getString("revocation_reason"),rs.getBoolean("effective"));
    }

    public record RegionGrantView(long id,long grantorAdminUserId,long granteeAdminUserId,Long regionId,
        String regionCode,String regionName,List<String> permissionCodes,Instant validFrom,Instant validTo,
        Instant revokedAt,String reason,Instant createdAt,String revocationReason,boolean effective) {}
    public record GrantMutationView(long id) {}
    public static class RegionAccessDeniedException extends RuntimeException { public RegionAccessDeniedException(String m){super(m);} }
    public static class RegionScopeDeniedException extends RuntimeException {}
    public static class RegionNotFoundException extends RuntimeException {}
    public static class RegionGrantConflictException extends RuntimeException {}

    public List<java.util.Map<String,Object>> choices(long actor) {
        if (!hasPermission(actor,"REGION_GRANT_READ")) throw new RegionAccessDeniedException("Grant read required");
        return jdbc.queryForList("""
            SELECT DISTINCT d.permission_code AS code,d.description AS label,p.grant_id AS "sourceId",
              a.region_id AS "regionId",p.effective_until AS "validTo"
            FROM app.permissions d
            JOIN app.role_permissions rp ON rp.permission_code=d.permission_code AND rp.role_code='BUSINESS_ADMIN'
            LEFT JOIN app.effective_region_permissions p ON p.permission_code=d.permission_code AND p.user_id=? AND p.delegable
            LEFT JOIN app.active_region_ancestry a ON (p.region_id IS NULL OR p.region_id=a.ancestor_id)
              AND p.grant_id IS NOT NULL AND EXISTS (
                SELECT 1 FROM app.effective_region_permissions g JOIN app.active_region_ancestry ar
                ON g.region_id IS NULL OR g.region_id=ar.ancestor_id
                WHERE g.user_id=? AND g.permission_code='REGION_GRANT_CREATE' AND ar.region_id=a.region_id)
            ORDER BY 1
            """,actor,actor);
    }
}
