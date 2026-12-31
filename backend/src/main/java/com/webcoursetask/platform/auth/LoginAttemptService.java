package com.webcoursetask.platform.auth;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Instant;
import java.util.HexFormat;

@Service
public class LoginAttemptService {
    private static final int MAX_FAILURES = 5;
    private final JdbcTemplate jdbcTemplate;

    public LoginAttemptService(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public boolean isBlocked(String login, String remoteAddress) {
        Instant now = Instant.now();
        return isKeyBlocked(hash("ACCOUNT:" + normalize(login)), now)
                || isKeyBlocked(hash("IP:" + safeIp(remoteAddress)), now);
    }

    @org.springframework.transaction.annotation.Transactional(propagation=org.springframework.transaction.annotation.Propagation.REQUIRES_NEW)
    public void recordFailure(String login, String remoteAddress) {
        record(hash("ACCOUNT:" + normalize(login)),MAX_FAILURES);
        record(hash("IP:" + safeIp(remoteAddress)),60);
    }

    public void recordSuccess(String login, String remoteAddress) {
        jdbcTemplate.update("DELETE FROM app.auth_login_attempts WHERE key_hash=?",
                hash("ACCOUNT:" + normalize(login)));
    }

    private boolean isKeyBlocked(String keyHash, Instant now) {
        Boolean blocked = jdbcTemplate.query(
                "SELECT locked_until > ? AS blocked FROM app.auth_login_attempts WHERE key_hash = ?",
                rs -> rs.next() && rs.getBoolean("blocked"),
                java.sql.Timestamp.from(now), keyHash
        );
        return Boolean.TRUE.equals(blocked);
    }

    private void record(String keyHash,int threshold) {
        jdbcTemplate.update("""
                INSERT INTO app.auth_login_attempts(key_hash, failure_count, window_started_at, locked_until, updated_at)
                VALUES (?, 1, CURRENT_TIMESTAMP, NULL, CURRENT_TIMESTAMP)
                ON CONFLICT (key_hash) DO UPDATE SET
                    failure_count = CASE
                        WHEN app.auth_login_attempts.window_started_at < CURRENT_TIMESTAMP - INTERVAL '15 minutes'
                        THEN 1 ELSE app.auth_login_attempts.failure_count + 1 END,
                    window_started_at = CASE
                        WHEN app.auth_login_attempts.window_started_at < CURRENT_TIMESTAMP - INTERVAL '15 minutes'
                        THEN CURRENT_TIMESTAMP ELSE app.auth_login_attempts.window_started_at END,
                    locked_until = CASE
                        WHEN (CASE
                            WHEN app.auth_login_attempts.window_started_at < CURRENT_TIMESTAMP - INTERVAL '15 minutes'
                            THEN 1 ELSE app.auth_login_attempts.failure_count + 1 END) >= ?
                        THEN CURRENT_TIMESTAMP + INTERVAL '15 minutes'
                        ELSE app.auth_login_attempts.locked_until END,
                    updated_at = CURRENT_TIMESTAMP
                """, keyHash, threshold);
    }

    private static String normalize(String value) {
        return value == null ? "" : value.trim().toLowerCase(java.util.Locale.ROOT);
    }

    private static String safeIp(String value) {
        return value == null || value.isBlank() ? "unknown" : value.trim();
    }

    private static String hash(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException ex) {
            throw new IllegalStateException("SHA-256 is unavailable", ex);
        }
    }
}
