package com.webcoursetask.platform.authorization;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.stereotype.Service;

import java.time.Instant;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

@Service
public class AuthorizationService {

    private final JdbcTemplate jdbcTemplate;

    public AuthorizationService(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public Set<Long> effectiveRegionIds(long userId) {
        List<GrantRef> grants = jdbcTemplate.query("""
                SELECT id, region_id
                FROM app.admin_region_grant
                WHERE grantee_user_id = ?
                  AND revoked_at IS NULL
                  AND valid_from <= CURRENT_TIMESTAMP
                  AND (valid_to IS NULL OR valid_to > CURRENT_TIMESTAMP)
                """,
                (rs, rowNum) -> new GrantRef(rs.getLong("id"), rs.getLong("region_id")),
                userId
        );

        Set<Long> result = new LinkedHashSet<>();
        for (GrantRef grant : grants) {
            if (isGrantChainActive(grant.id())) {
                result.addAll(descendantRegionIds(grant.regionId()));
            }
        }
        return Set.copyOf(result);
    }

    public boolean hasRootRegionScope(long userId) {
        Long rootId = rootRegionId();
        return rootId != null && effectiveRegionIds(userId).contains(rootId);
    }

    public Long rootRegionId() {
        List<Long> ids = jdbcTemplate.query(
                "SELECT id FROM app.campus_region WHERE region_code = 'CAMPUS_ROOT'",
                (rs, rowNum) -> rs.getLong(1)
        );
        return ids.isEmpty() ? null : ids.getFirst();
    }

    public boolean hasRegionAccess(long userId, long regionId) {
        return effectiveRegionIds(userId).contains(regionId);
    }

    public void requireRegionAccess(long userId, long regionId) {
        if (!hasRegionAccess(userId, regionId)) {
            throw new AccessDeniedException("Region scope denied");
        }
    }

    public Long findCoveringGrant(long grantorUserId, long targetRegionId, Instant validFrom, Instant validTo) {
        List<GrantCandidate> candidates = jdbcTemplate.query("""
                SELECT g.id, g.region_id, g.valid_from, g.valid_to
                FROM app.admin_region_grant g
                WHERE g.grantee_user_id = ?
                  AND g.revoked_at IS NULL
                ORDER BY g.valid_from DESC
                """,
                (rs, rowNum) -> new GrantCandidate(
                        rs.getLong("id"),
                        rs.getLong("region_id"),
                        rs.getTimestamp("valid_from").toInstant(),
                        rs.getTimestamp("valid_to") == null ? null : rs.getTimestamp("valid_to").toInstant()
                ),
                grantorUserId
        );

        for (GrantCandidate candidate : candidates) {
            if (!isGrantChainActive(candidate.id())) {
                continue;
            }
            if (!isRegionWithinGrant(candidate.regionId(), targetRegionId)) {
                continue;
            }
            if (validFrom.isBefore(candidate.validFrom())) {
                continue;
            }
            if (candidate.validTo() != null
                    && (validTo == null || validTo.isAfter(candidate.validTo()))) {
                continue;
            }
            return candidate.id();
        }
        return null;
    }

    public boolean canManageGrant(long actorUserId, long grantId) {
        Boolean allowed = jdbcTemplate.queryForObject("""
                WITH RECURSIVE grant_chain AS (
                    SELECT id, parent_grant_id, grantor_user_id, grantee_user_id
                    FROM app.admin_region_grant
                    WHERE id = ?
                    UNION ALL
                    SELECT parent.id, parent.parent_grant_id, parent.grantor_user_id, parent.grantee_user_id
                    FROM app.admin_region_grant parent
                    JOIN grant_chain child ON child.parent_grant_id = parent.id
                )
                SELECT EXISTS (
                    SELECT 1
                    FROM grant_chain
                    WHERE grantor_user_id = ?
                       OR (id <> ? AND grantee_user_id = ?)
                )
                """, Boolean.class, grantId, actorUserId, grantId, actorUserId);
        return Boolean.TRUE.equals(allowed);
    }

    public boolean isGrantChainActive(long grantId) {
        Boolean active = jdbcTemplate.queryForObject("""
                WITH RECURSIVE grant_chain AS (
                    SELECT id, parent_grant_id, revoked_at, valid_from, valid_to
                    FROM app.admin_region_grant
                    WHERE id = ?
                    UNION ALL
                    SELECT parent.id, parent.parent_grant_id, parent.revoked_at, parent.valid_from, parent.valid_to
                    FROM app.admin_region_grant parent
                    JOIN grant_chain child ON child.parent_grant_id = parent.id
                )
                SELECT COALESCE(BOOL_AND(
                    revoked_at IS NULL
                    AND valid_from <= CURRENT_TIMESTAMP
                    AND (valid_to IS NULL OR valid_to > CURRENT_TIMESTAMP)
                ), FALSE)
                FROM grant_chain
                """, Boolean.class, grantId);
        return Boolean.TRUE.equals(active);
    }

    public Set<Long> descendantRegionIds(long regionId) {
        List<Long> ids = jdbcTemplate.query("""
                WITH RECURSIVE descendants AS (
                    SELECT id
                    FROM app.campus_region
                    WHERE id = ? AND status = 'ACTIVE'
                    UNION ALL
                    SELECT child.id
                    FROM app.campus_region child
                    JOIN descendants parent ON child.parent_id = parent.id
                    WHERE child.status = 'ACTIVE'
                )
                SELECT id FROM descendants
                """, (rs, rowNum) -> rs.getLong(1), regionId);
        return Set.copyOf(ids);
    }

    public boolean isRegionWithinGrant(long grantRegionId, long targetRegionId) {
        Boolean result = jdbcTemplate.queryForObject("""
                WITH RECURSIVE target_ancestors AS (
                    SELECT id, parent_id
                    FROM app.campus_region
                    WHERE id = ?
                    UNION ALL
                    SELECT parent.id, parent.parent_id
                    FROM app.campus_region parent
                    JOIN target_ancestors child ON child.parent_id = parent.id
                )
                SELECT EXISTS (SELECT 1 FROM target_ancestors WHERE id = ?)
                """, Boolean.class, targetRegionId, grantRegionId);
        return Boolean.TRUE.equals(result);
    }

    private record GrantRef(long id, long regionId) {}
    private record GrantCandidate(long id, long regionId, Instant validFrom, Instant validTo) {}
}
