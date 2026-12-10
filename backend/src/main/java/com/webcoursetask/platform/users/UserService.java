package com.webcoursetask.platform.users;

import com.webcoursetask.platform.audit.AuditLogService;
import com.webcoursetask.platform.authorization.AuthorizationService;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.jdbc.core.namedparam.MapSqlParameterSource;
import org.springframework.jdbc.core.namedparam.NamedParameterJdbcTemplate;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

import java.util.List;
import java.util.Map;
import java.util.Set;

@Service
public class UserService {

    private static final Set<String> ROLE_CODES =
            Set.of("CAMPUS_USER", "BUSINESS_ADMIN", "TECHNICIAN", "ACCEPTOR");

    private final NamedParameterJdbcTemplate namedJdbc;
    private final org.springframework.jdbc.core.JdbcTemplate jdbc;
    private final PasswordEncoder passwordEncoder;
    private final AuthorizationService authorizationService;
    private final AuditLogService auditLogService;

    public UserService(
            NamedParameterJdbcTemplate namedJdbc,
            org.springframework.jdbc.core.JdbcTemplate jdbc,
            PasswordEncoder passwordEncoder,
            AuthorizationService authorizationService,
            AuditLogService auditLogService
    ) {
        this.namedJdbc = namedJdbc;
        this.jdbc = jdbc;
        this.passwordEncoder = passwordEncoder;
        this.authorizationService = authorizationService;
        this.auditLogService = auditLogService;
    }

    public UserPage listUsers(long actorUserId, int page, int size) {
        validatePage(page, size);
        Set<Long> regionIds = authorizationService.effectiveRegionIds(actorUserId);
        if (regionIds.isEmpty()) {
            throw new AccessDeniedException("No active region scope");
        }

        boolean rootScope = authorizationService.hasRootRegionScope(actorUserId);
        MapSqlParameterSource params = new MapSqlParameterSource()
                .addValue("offset", page * size)
                .addValue("limit", size)
                .addValue("regionIds", regionIds);

        String scopeClause = rootScope ? "TRUE" : "u.home_region_id IN (:regionIds)";
        Long total = namedJdbc.queryForObject(
                "SELECT COUNT(*) FROM app.sys_user u WHERE " + scopeClause,
                params,
                Long.class
        );
        String selectSql = """
                SELECT u.id, u.username, u.display_name, r.role_code, u.status,
                       u.home_region_id, u.created_at, u.updated_at, u.version
                FROM app.sys_user u
                JOIN app.sys_role r ON r.id = u.role_id
                WHERE %s
                ORDER BY u.created_at DESC, u.id DESC
                OFFSET :offset LIMIT :limit
                """.formatted(scopeClause);
        List<UserView> users = namedJdbc.query(selectSql, params, (rs, rowNum) -> new UserView(
                rs.getLong("id"),
                rs.getString("username"),
                rs.getString("display_name"),
                rs.getString("role_code"),
                rs.getString("status"),
                (Long) rs.getObject("home_region_id"),
                rs.getTimestamp("created_at").toInstant(),
                rs.getTimestamp("updated_at").toInstant(),
                rs.getLong("version")
        ));

        return new UserPage(users, total == null ? 0 : total, page, size);
    }

    @Transactional
    public UserView createUser(long actorUserId, CreateUserRequest body, HttpServletRequest request) {
        String roleCode = normalizeRole(body.roleCode());
        if ("BUSINESS_ADMIN".equals(roleCode)) {
            if (!authorizationService.hasRootRegionScope(actorUserId)) {
                throw new AccessDeniedException("Only a campus-root administrator can create another business administrator");
            }
        } else {
            if (body.homeRegionId() == null) {
                throw new IllegalArgumentException("homeRegionId is required for non-administrator accounts");
            }
            authorizationService.requireRegionAccess(actorUserId, body.homeRegionId());
        }

        Long roleId = jdbc.queryForObject(
                "SELECT id FROM app.sys_role WHERE role_code = ?",
                Long.class,
                roleCode
        );
        Long userId = jdbc.queryForObject("""
                INSERT INTO app.sys_user (
                    username, password_hash, display_name, role_id, home_region_id,
                    status, created_by_user_id
                )
                VALUES (?, ?, ?, ?, ?, 'ACTIVE', ?)
                RETURNING id
                """, Long.class,
                body.username().trim(),
                passwordEncoder.encode(body.password()),
                body.displayName().trim(),
                roleId,
                body.homeRegionId(),
                actorUserId
        );

        auditLogService.record(actorUserId, "USER_CREATED", "USER", userId,
                "Create account", null,
                Map.of("username", body.username().trim(), "roleCode", roleCode,
                        "homeRegionId", body.homeRegionId() == null ? 0L : body.homeRegionId()),
                request);
        return getUser(userId);
    }

    @Transactional
    public UserView updateUser(
            long actorUserId,
            String actorRoleCode,
            long targetUserId,
            UpdateUserRequest body,
            HttpServletRequest request
    ) {
        Map<String, Object> before = findUserRow(targetUserId);
        String currentRole = (String) before.get("role_code");
        Long currentRegionId = (Long) before.get("home_region_id");
        boolean self = actorUserId == targetUserId;

        if (self) {
            if (body.roleCode() != null || body.homeRegionId() != null) {
                throw new AccessDeniedException("Users cannot change their own role or region");
            }
        } else {
            requireBusinessAdmin(actorRoleCode);
            requireManageUserScope(actorUserId, currentRole, currentRegionId);
        }

        String newRoleCode = body.roleCode() == null ? currentRole : normalizeRole(body.roleCode());
        Long newRegionId = body.homeRegionId() == null ? currentRegionId : body.homeRegionId();

        if (!self && "BUSINESS_ADMIN".equals(newRoleCode)
                && !authorizationService.hasRootRegionScope(actorUserId)) {
            throw new AccessDeniedException("Only a campus-root administrator can assign the business administrator role");
        }
        if (!self && !"BUSINESS_ADMIN".equals(newRoleCode)) {
            if (newRegionId == null) {
                throw new IllegalArgumentException("A non-administrator account must have a home region");
            }
            authorizationService.requireRegionAccess(actorUserId, newRegionId);
        }

        Long newRoleId = jdbc.queryForObject(
                "SELECT id FROM app.sys_role WHERE role_code = ?",
                Long.class,
                newRoleCode
        );
        Long oldRoleId = ((Number) before.get("role_id")).longValue();
        boolean roleChanged = !newRoleCode.equals(currentRole);
        boolean regionChanged = !java.util.Objects.equals(currentRegionId, newRegionId);

        jdbc.update("""
                UPDATE app.sys_user
                SET display_name = COALESCE(?, display_name),
                    role_id = ?,
                    home_region_id = ?,
                    session_version = session_version + ?,
                    version = version + 1,
                    updated_at = CURRENT_TIMESTAMP
                WHERE id = ?
                """,
                body.displayName() == null ? null : body.displayName().trim(),
                newRoleId,
                newRegionId,
                roleChanged || regionChanged ? 1 : 0,
                targetUserId
        );

        if (roleChanged) {
            jdbc.update("""
                    INSERT INTO app.sys_user_role_history (
                        user_id, old_role_id, new_role_id, changed_by_user_id, reason
                    ) VALUES (?, ?, ?, ?, ?)
                    """, targetUserId, oldRoleId, newRoleId, actorUserId,
                    body.reason() == null ? "Controlled role replacement" : body.reason());
        }

        Map<String, Object> after = findUserRow(targetUserId);
        auditLogService.record(actorUserId, roleChanged ? "USER_ROLE_CHANGED" : "USER_UPDATED",
                "USER", targetUserId, body.reason(), before, after, request);
        return getUser(targetUserId);
    }

    @Transactional
    public UserView changeStatus(
            long actorUserId,
            String actorRoleCode,
            long targetUserId,
            ChangeUserStatusRequest body,
            HttpServletRequest request
    ) {
        requireBusinessAdmin(actorRoleCode);
        if (actorUserId == targetUserId) {
            throw new AccessDeniedException("An administrator cannot disable their own account");
        }

        Map<String, Object> before = findUserRow(targetUserId);
        String roleCode = (String) before.get("role_code");
        Long regionId = (Long) before.get("home_region_id");
        requireManageUserScope(actorUserId, roleCode, regionId);

        String newStatus = body.status().toUpperCase(java.util.Locale.ROOT);
        if (!Set.of("ACTIVE", "DISABLED").contains(newStatus)) {
            throw new IllegalArgumentException("Unsupported account status");
        }
        String oldStatus = (String) before.get("status");
        if ("ACTIVE".equals(oldStatus) && "DISABLED".equals(newStatus)
                && "BUSINESS_ADMIN".equals(roleCode)
                && authorizationService.hasRootRegionScope(targetUserId)
                && countActiveRootAdmins() <= 1) {
            throw new IllegalStateException("The last active campus-root business administrator cannot be disabled");
        }

        jdbc.update("""
                UPDATE app.sys_user
                SET status = ?, session_version = session_version + 1,
                    version = version + 1, updated_at = CURRENT_TIMESTAMP
                WHERE id = ?
                """, newStatus, targetUserId);

        Map<String, Object> after = findUserRow(targetUserId);
        auditLogService.record(actorUserId, "USER_STATUS_CHANGED", "USER", targetUserId,
                body.reason(), before, after, request);
        return getUser(targetUserId);
    }

    public UserView getUser(long userId) {
        return toUserView(findUserRow(userId));
    }

    private Map<String, Object> findUserRow(long userId) {
        List<Map<String, Object>> rows = jdbc.queryForList("""
                SELECT u.id, u.username, u.display_name, u.role_id, r.role_code,
                       u.status, u.home_region_id, u.created_at, u.updated_at, u.version
                FROM app.sys_user u
                JOIN app.sys_role r ON r.id = u.role_id
                WHERE u.id = ?
                """, userId);
        if (rows.isEmpty()) {
            throw new org.springframework.web.server.ResponseStatusException(
                    org.springframework.http.HttpStatus.NOT_FOUND, "User not found");
        }
        return rows.getFirst();
    }

    private UserView toUserView(Map<String, Object> row) {
        return new UserView(
                ((Number) row.get("id")).longValue(),
                (String) row.get("username"),
                (String) row.get("display_name"),
                (String) row.get("role_code"),
                (String) row.get("status"),
                row.get("home_region_id") == null ? null : ((Number) row.get("home_region_id")).longValue(),
                ((java.sql.Timestamp) row.get("created_at")).toInstant(),
                ((java.sql.Timestamp) row.get("updated_at")).toInstant(),
                ((Number) row.get("version")).longValue()
        );
    }

    private void requireManageUserScope(long actorUserId, String targetRole, Long targetRegionId) {
        if (authorizationService.hasRootRegionScope(actorUserId)) {
            return;
        }
        if ("BUSINESS_ADMIN".equals(targetRole) || targetRegionId == null) {
            throw new AccessDeniedException("User is outside the administrator's account scope");
        }
        authorizationService.requireRegionAccess(actorUserId, targetRegionId);
    }

    private void requireBusinessAdmin(String roleCode) {
        if (!"BUSINESS_ADMIN".equals(roleCode)) {
            throw new AccessDeniedException("Business administrator role required");
        }
    }

    private String normalizeRole(String roleCode) {
        if (!StringUtils.hasText(roleCode)) {
            throw new IllegalArgumentException("roleCode is required");
        }
        String normalized = roleCode.trim().toUpperCase(java.util.Locale.ROOT);
        if (!ROLE_CODES.contains(normalized)) {
            throw new IllegalArgumentException("Unsupported roleCode");
        }
        return normalized;
    }

    private long countActiveRootAdmins() {
        return jdbc.queryForObject("""
                SELECT COUNT(DISTINCT u.id)
                FROM app.sys_user u
                JOIN app.sys_role r ON r.id = u.role_id
                JOIN app.admin_region_grant g ON g.grantee_user_id = u.id
                JOIN app.campus_region region ON region.id = g.region_id
                WHERE r.role_code = 'BUSINESS_ADMIN'
                  AND u.status = 'ACTIVE'
                  AND region.region_code = 'CAMPUS_ROOT'
                  AND g.grantor_user_id IS NULL
                  AND g.revoked_at IS NULL
                  AND g.valid_from <= CURRENT_TIMESTAMP
                  AND (g.valid_to IS NULL OR g.valid_to > CURRENT_TIMESTAMP)
                """, Long.class);
    }

    private void validatePage(int page, int size) {
        if (page < 0 || size < 1 || size > 100) {
            throw new IllegalArgumentException("page must be >= 0 and size must be between 1 and 100");
        }
    }

    public record CreateUserRequest(
            String username,
            String password,
            String displayName,
            String roleCode,
            Long homeRegionId
    ) {}

    public record UpdateUserRequest(
            String displayName,
            String roleCode,
            Long homeRegionId,
            String reason
    ) {}

    public record ChangeUserStatusRequest(String status, String reason) {}

    public record UserView(
            long userId,
            String username,
            String displayName,
            String roleCode,
            String status,
            Long homeRegionId,
            java.time.Instant createdAt,
            java.time.Instant updatedAt,
            long version
    ) {}

    public record UserPage(List<UserView> items, long total, int page, int size) {}
}
