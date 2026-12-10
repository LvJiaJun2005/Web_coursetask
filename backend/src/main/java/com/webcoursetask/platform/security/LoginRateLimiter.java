package com.webcoursetask.platform.security;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.time.Instant;
import java.util.HexFormat;
import java.util.Locale;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentMap;

@Component
public class LoginRateLimiter {

    private final int maxFailures;
    private final Duration window;
    private final ConcurrentMap<String, FailureWindow> windows = new ConcurrentHashMap<>();

    public LoginRateLimiter(
            @Value("${app.security.login.max-failures:5}") int maxFailures,
            @Value("${app.security.login.window:15m}") Duration window
    ) {
        this.maxFailures = maxFailures;
        this.window = window;
    }

    public boolean isBlocked(String username, String clientIp) {
        Instant now = Instant.now();
        return isBlocked(key("account", username), now) || isBlocked(key("ip", clientIp), now);
    }

    public void recordFailure(String username, String clientIp) {
        Instant now = Instant.now();
        increment(key("account", username), now);
        increment(key("ip", clientIp), now);
    }

    public void recordSuccess(String username) {
        windows.remove(key("account", username));
    }

    private boolean isBlocked(String key, Instant now) {
        FailureWindow current = windows.get(key);
        if (current == null) {
            return false;
        }
        if (current.windowStartedAt().plus(window).isBefore(now)) {
            windows.remove(key, current);
            return false;
        }
        return current.lockedUntil() != null && current.lockedUntil().isAfter(now);
    }

    private void increment(String key, Instant now) {
        windows.compute(key, (ignored, current) -> {
            FailureWindow base = current;
            if (base == null || base.windowStartedAt().plus(window).isBefore(now)) {
                base = new FailureWindow(now, 0, null);
            }
            int failures = base.failures() + 1;
            Instant lockedUntil = failures >= maxFailures ? now.plus(window) : null;
            return new FailureWindow(base.windowStartedAt(), failures, lockedUntil);
        });
    }

    private String key(String type, String value) {
        String normalized = value == null ? "" : value.trim().toLowerCase(Locale.ROOT);
        return type + ":" + sha256(normalized);
    }

    private String sha256(String value) {
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(StandardCharsets.UTF_8));
            return HexFormat.of().formatHex(digest);
        } catch (NoSuchAlgorithmException exception) {
            throw new IllegalStateException("SHA-256 is unavailable", exception);
        }
    }

    private record FailureWindow(Instant windowStartedAt, int failures, Instant lockedUntil) {}
}
