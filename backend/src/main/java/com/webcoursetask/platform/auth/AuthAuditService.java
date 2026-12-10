package com.webcoursetask.platform.auth;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;

@Service
public class AuthAuditService {
    private final JdbcTemplate jdbcTemplate;

    public AuthAuditService(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public void record(Long actorId, String action, String outcome, String ip) {
        jdbcTemplate.update("""
                INSERT INTO app.audit_events(actor_user_id, action_code, resource_type, outcome, ip_hash)
                VALUES (?, ?, 'AUTHENTICATION', ?, ?)
                """, actorId, action, outcome, hash(ip));
    }

    private String hash(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest((value == null ? "" : value).getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException ex) {
            throw new IllegalStateException(ex);
        }
    }
}
