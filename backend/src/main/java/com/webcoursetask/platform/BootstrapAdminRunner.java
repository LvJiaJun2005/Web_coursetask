package com.webcoursetask.platform;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.sql.Timestamp;
import java.time.Instant;

@Component
public class BootstrapAdminRunner implements ApplicationRunner {

    private final JdbcTemplate jdbcTemplate;
    private final PasswordEncoder passwordEncoder;
    private final boolean enabled;
    private final String username;
    private final String password;
    private final String displayName;

    public BootstrapAdminRunner(
            JdbcTemplate jdbcTemplate,
            PasswordEncoder passwordEncoder,
            @Value("${app.bootstrap.enabled:false}") boolean enabled,
            @Value("${app.bootstrap.username:}") String username,
            @Value("${app.bootstrap.password:}") String password,
            @Value("${app.bootstrap.display-name:业务管理员}") String displayName
    ) {
        this.jdbcTemplate = jdbcTemplate;
        this.passwordEncoder = passwordEncoder;
        this.enabled = enabled;
        this.username = username;
        this.password = password;
        this.displayName = displayName;
    }

    @Override
    @Transactional
    public void run(ApplicationArguments args) {
        if (!enabled) {
            return;
        }
        if (username.isBlank() || password.length() < 12) {
            throw new IllegalStateException(
                    "Bootstrap admin is enabled; set BOOTSTRAP_ADMIN_USERNAME and a password of at least 12 characters."
            );
        }

        Integer existing = jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM app.sys_user WHERE LOWER(username) = LOWER(?)",
                Integer.class,
                username
        );
        if (existing != null && existing > 0) {
            String existingRole = jdbcTemplate.queryForObject("""
                    SELECT r.role_code
                    FROM app.sys_user u JOIN app.sys_role r ON r.id = u.role_id
                    WHERE LOWER(u.username) = LOWER(?)
                    """, String.class, username);
            if (!"BUSINESS_ADMIN".equals(existingRole)) {
                throw new IllegalStateException("Bootstrap username already belongs to a non-administrator account.");
            }
            return;
        }

        Long roleId = jdbcTemplate.queryForObject(
                "SELECT id FROM app.sys_role WHERE role_code = 'BUSINESS_ADMIN'",
                Long.class
        );
        Long rootRegionId = jdbcTemplate.queryForObject(
                "SELECT id FROM app.campus_region WHERE region_code = 'CAMPUS_ROOT'",
                Long.class
        );
        Long userId = jdbcTemplate.queryForObject("""
                INSERT INTO app.sys_user (
                    username, password_hash, display_name, role_id, home_region_id, status
                )
                VALUES (?, ?, ?, ?, ?, 'ACTIVE')
                RETURNING id
                """, Long.class,
                username.trim(),
                passwordEncoder.encode(password),
                displayName.trim(),
                roleId,
                rootRegionId
        );

        jdbcTemplate.update("""
                INSERT INTO app.admin_region_grant (
                    grantor_user_id, grantee_user_id, region_id, parent_grant_id,
                    valid_from, valid_to, reason
                )
                VALUES (NULL, ?, ?, NULL, ?, NULL, ?)
                """,
                userId,
                rootRegionId,
                Timestamp.from(Instant.now()),
                "One-time bootstrap root region grant"
        );

        jdbcTemplate.update("""
                INSERT INTO app.audit_log (
                    actor_user_id, action_code, target_type, target_id, result_code, reason, after_data
                )
                VALUES (NULL, 'BOOTSTRAP_BUSINESS_ADMIN_CREATED', 'USER', ?, 'SUCCESS', ?,
                        jsonb_build_object('username', ?, 'roleCode', 'BUSINESS_ADMIN'))
                """,
                userId,
                "Initial business administrator bootstrap",
                username.trim()
        );
    }
}
