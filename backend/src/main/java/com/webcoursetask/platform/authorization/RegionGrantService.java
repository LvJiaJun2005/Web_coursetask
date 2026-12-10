package com.webcoursetask.platform.authorization;

import com.webcoursetask.platform.audit.AuditLogService;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.sql.Timestamp;
import java.time.Instant;
import java.util.List;
import java.util.Map;

@Service
public class RegionGrantService {

    private final JdbcTemplate jdbc;
    private final AuthorizationService authorizationService;
    private final AuditLogService auditLogService;

    public RegionGrantService(
            JdbcTemplate jdbc,
            AuthorizationService authorizationService,
            AuditLogService auditLogService
    ) {
        this.jdbc = jdbc;
        this.authorizationService = authorizationService;
        this.auditLogService = auditLogService;
    }

    public List<RegionGrantView> list(long actorUserId) {
        if (authorizationService.hasRootRegionScope(actorUserId)) {
            return jdbc.query("""
                    SELECT g.id, g.grantor_user_id, g.grantee_user_id, u.username AS grantee_username,
                           g.region_id, r.region_name, g.parent_grant_id, g.valid_from, g.valid_to,
                           g.reason, g.created_at, g.revoked_at, g.revoke_reason
                    FROM app.admin_region_grant g
                    JOIN app.sys_user u ON u.id = g.grantee_user_id
                    JOIN app.campus_region r ON r.id = g.region_id
                    ORDER BY g.created_at DESC, g.id DESC
                    """, this::mapGrant);
        }
        return jdbc.query("""
                SELECT g.id, g.grantor_user_id, g.grantee_user_id, u.username AS grantee_username,
                       g.region_id, r.region_name, g.parent_grant_id, g.valid_from, g.valid_to,
                       g.reason, g.created_at, g.revoked_at, g.revoke_reason
                FROM app.admin_region_grant g
                JOIN app.sys_user u ON u.id = g.grantee_user_id
                JOIN app.campus_region r ON r.id = g.region_id
                WHERE g.grantor_user_id = ?
                ORDER BY g.created_at DESC, g.id DESC
                """, this::mapGrant, actorUserId);
    }

    @Transactional
    public RegionGrantView create(
            long actorUserId,
            String actorRoleCode,
            CreateRegionGrantRequest body,
            HttpServletRequest request
    ) {
        requireBusinessAdmin(actorRoleCode);
        if (actorUserId == body.businessAdminUserId()) {
            throw new IllegalArgumentException("An administrator cannot grant a region to themselves");
        }
        String targetRole = jdbc.queryForObject("""
                SELECT r.role_code
                FROM app.sys_user u JOIN app.sys_role r ON r.id = u.role_id
                WHERE u.id = ? AND u.status = 'ACTIVE'
                """, String.class, body.businessAdminUserId());
        if (!"BUSINESS_ADMIN".equals(targetRole)) {
            throw new IllegalArgumentException("Region grants can only be assigned to active business administrators");
        }

        Instant validFrom = body.validFrom();
        Instant validTo = body.validTo();
        if (validFrom == null || validFrom.isBefore(Instant.now().minusSeconds(60))) {
            throw new IllegalArgumentException("validFrom must be now or a future time");
        }
        Long parentGrantId = authorizationService.findCoveringGrant(
                actorUserId, body.regionId(), validFrom, validTo);
        if (parentGrantId == null) {
            throw new AccessDeniedException("The requested region or validity period exceeds your grant chain");
        }

        Long grantId = jdbc.queryForObject("""
                INSERT INTO app.admin_region_grant (
                    grantor_user_id, grantee_user_id, region_id, parent_grant_id,
                    valid_from, valid_to, reason
                )
                VALUES (?, ?, ?, ?, ?, ?, ?)
                RETURNING id
                """, Long.class,
                actorUserId,
                body.businessAdminUserId(),
                body.regionId(),
                parentGrantId,
                Timestamp.from(validFrom),
                validTo == null ? null : Timestamp.from(validTo),
                body.reason().trim()
        );

        jdbc.update("""
                UPDATE app.sys_user
                SET session_version = session_version + 1, version = version + 1,
                    updated_at = CURRENT_TIMESTAMP
                WHERE id = ?
                """, body.businessAdminUserId());

        auditLogService.record(actorUserId, "REGION_GRANT_CREATED", "REGION_GRANT", grantId,
                body.reason(), null,
                Map.of("granteeUserId", body.businessAdminUserId(), "regionId", body.regionId(),
                        "parentGrantId", parentGrantId, "validFrom", validFrom.toString(),
                        "validTo", validTo == null ? "" : validTo.toString()),
                request);
        return findGrant(grantId);
    }

    @Transactional
    public RegionGrantView revoke(
            long actorUserId,
            String actorRoleCode,
            long grantId,
            String reason,
            HttpServletRequest request
    ) {
        requireBusinessAdmin(actorRoleCode);
        if (!authorizationService.canManageGrant(actorUserId, grantId)) {
            throw new AccessDeniedException("Grant is outside your authorization chain");
        }

        RegionGrantView before = findGrant(grantId);
        if (before.revokedAt() != null) {
            throw new IllegalStateException("Region grant has already been revoked");
        }

        jdbc.update("""
                UPDATE app.admin_region_grant
                SET revoked_at = CURRENT_TIMESTAMP, revoked_by_user_id = ?, revoke_reason = ?
                WHERE id = ? AND revoked_at IS NULL
                """, actorUserId, reason.trim(), grantId);

        jdbc.update("""
                WITH RECURSIVE descendants AS (
                    SELECT id, grantee_user_id
                    FROM app.admin_region_grant
                    WHERE id = ?
                    UNION ALL
                    SELECT child.id, child.grantee_user_id
                    FROM app.admin_region_grant child
                    JOIN descendants parent ON child.parent_grant_id = parent.id
                )
                UPDATE app.sys_user
                SET session_version = session_version + 1,
                    version = version + 1,
                    updated_at = CURRENT_TIMESTAMP
                WHERE id IN (SELECT DISTINCT grantee_user_id FROM descendants)
                """, grantId);

        auditLogService.record(actorUserId, "REGION_GRANT_REVOKED", "REGION_GRANT", grantId,
                reason, before, Map.of("revoked", true, "reason", reason), request);
        return findGrant(grantId);
    }

    private RegionGrantView findGrant(long grantId) {
        List<RegionGrantView> rows = jdbc.query("""
                SELECT g.id, g.grantor_user_id, g.grantee_user_id, u.username AS grantee_username,
                       g.region_id, r.region_name, g.parent_grant_id, g.valid_from, g.valid_to,
                       g.reason, g.created_at, g.revoked_at, g.revoke_reason
                FROM app.admin_region_grant g
                JOIN app.sys_user u ON u.id = g.grantee_user_id
                JOIN app.campus_region r ON r.id = g.region_id
                WHERE g.id = ?
                """, this::mapGrant, grantId);
        if (rows.isEmpty()) {
            throw new org.springframework.web.server.ResponseStatusException(
                    org.springframework.http.HttpStatus.NOT_FOUND, "Region grant not found");
        }
        return rows.getFirst();
    }

    private RegionGrantView mapGrant(java.sql.ResultSet rs, int rowNum) throws java.sql.SQLException {
        return new RegionGrantView(
                rs.getLong("id"),
                (Long) rs.getObject("grantor_user_id"),
                rs.getLong("grantee_user_id"),
                rs.getString("grantee_username"),
                rs.getLong("region_id"),
                rs.getString("region_name"),
                (Long) rs.getObject("parent_grant_id"),
                rs.getTimestamp("valid_from").toInstant(),
                rs.getTimestamp("valid_to") == null ? null : rs.getTimestamp("valid_to").toInstant(),
                rs.getString("reason"),
                rs.getTimestamp("created_at").toInstant(),
                rs.getTimestamp("revoked_at") == null ? null : rs.getTimestamp("revoked_at").toInstant(),
                rs.getString("revoke_reason")
        );
    }

    private void requireBusinessAdmin(String roleCode) {
        if (!"BUSINESS_ADMIN".equals(roleCode)) {
            throw new AccessDeniedException("Business administrator role required");
        }
    }

    public record CreateRegionGrantRequest(
            Long businessAdminUserId,
            Long regionId,
            Instant validFrom,
            Instant validTo,
            String reason
    ) {}

    public record RegionGrantView(
            long id,
            Long grantorUserId,
            long businessAdminUserId,
            String businessAdminUsername,
            long regionId,
            String regionName,
            Long parentGrantId,
            Instant validFrom,
            Instant validTo,
            String reason,
            Instant createdAt,
            Instant revokedAt,
            String revokeReason
    ) {}
}
