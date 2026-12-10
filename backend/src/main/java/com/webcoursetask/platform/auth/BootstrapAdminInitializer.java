package com.webcoursetask.platform.auth;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

@Component
public class BootstrapAdminInitializer implements ApplicationRunner {
    private final JdbcTemplate jdbcTemplate;
    private final PasswordEncoder passwordEncoder;
    private final boolean enabled;
    private final String username;
    private final String password;
    private final String displayName;

    public BootstrapAdminInitializer(
            JdbcTemplate jdbcTemplate,
            PasswordEncoder passwordEncoder,
            @Value("${bootstrap.admin.enabled:false}") boolean enabled,
            @Value("${bootstrap.admin.username:}") String username,
            @Value("${bootstrap.admin.password:}") String password,
            @Value("${bootstrap.admin.display-name:}") String displayName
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
        if (!enabled) return;
        if (!StringUtils.hasText(username) || !StringUtils.hasText(password) || !StringUtils.hasText(displayName)) {
            throw new IllegalStateException("Bootstrap admin is enabled but bootstrap.admin credentials are incomplete.");
        }
        if (password.length() < 12 || password.length() > 128) {
            throw new IllegalStateException("Bootstrap admin password must contain 12 to 128 characters.");
        }
        jdbcTemplate.execute("SELECT pg_advisory_xact_lock(2026121101)");
        Integer count = jdbcTemplate.queryForObject("SELECT COUNT(*) FROM app.users", Integer.class);
        if (count != null && count > 0) {
            throw new IllegalStateException("Bootstrap admin can only initialize an empty users table. Disable bootstrap.admin.enabled.");
        }
        jdbcTemplate.update("""
                INSERT INTO app.users(username, display_name, password_hash, role_code, status)
                VALUES (?, ?, ?, 'BUSINESS_ADMIN', 'ACTIVE')
                """, username.trim(), displayName.trim(), passwordEncoder.encode(password));
    }
}
