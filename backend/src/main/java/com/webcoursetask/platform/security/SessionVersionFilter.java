package com.webcoursetask.platform.security;

import com.webcoursetask.platform.ApiAuthenticationEntryPoint;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.servlet.http.HttpSession;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.authentication.CredentialsExpiredException;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;

@Component
public class SessionVersionFilter extends OncePerRequestFilter {

    public static final String AUTHENTICATED_AT = SessionVersionFilter.class.getName() + ".AUTHENTICATED_AT";

    private final JdbcTemplate jdbcTemplate;
    private final ApiAuthenticationEntryPoint authenticationEntryPoint;
    private final Duration absoluteTimeout;

    public SessionVersionFilter(
            JdbcTemplate jdbcTemplate,
            ApiAuthenticationEntryPoint authenticationEntryPoint,
            @Value("${app.security.session.absolute-timeout:8h}") Duration absoluteTimeout
    ) {
        this.jdbcTemplate = jdbcTemplate;
        this.authenticationEntryPoint = authenticationEntryPoint;
        this.absoluteTimeout = absoluteTimeout;
    }

    @Override
    protected void doFilterInternal(
            HttpServletRequest request,
            HttpServletResponse response,
            FilterChain filterChain
    ) throws ServletException, IOException {
        Authentication authentication = SecurityContextHolder.getContext().getAuthentication();
        if (authentication == null
                || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof AccountPrincipal principal)) {
            filterChain.doFilter(request, response);
            return;
        }

        HttpSession session = request.getSession(false);
        if (session == null) {
            reject(request, response, null);
            return;
        }

        Object authenticatedAtValue = session.getAttribute(AUTHENTICATED_AT);
        if (!(authenticatedAtValue instanceof Instant authenticatedAt)
                || authenticatedAt.plus(absoluteTimeout).isBefore(Instant.now())) {
            reject(request, response, session);
            return;
        }

        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
                "SELECT status, session_version FROM app.sys_user WHERE id = ?",
                principal.userId()
        );
        if (rows.isEmpty()) {
            reject(request, response, session);
            return;
        }

        Map<String, Object> account = rows.getFirst();
        String status = (String) account.get("status");
        long currentVersion = ((Number) account.get("session_version")).longValue();
        if (!"ACTIVE".equals(status) || currentVersion != principal.sessionVersion()) {
            reject(request, response, session);
            return;
        }

        filterChain.doFilter(request, response);
    }

    private void reject(
            HttpServletRequest request,
            HttpServletResponse response,
            HttpSession session
    ) throws IOException, ServletException {
        if (session != null) {
            try {
                session.invalidate();
            } catch (IllegalStateException ignored) {
                // The container may already have invalidated it.
            }
        }
        SecurityContextHolder.clearContext();
        authenticationEntryPoint.commence(
                request,
                response,
                new CredentialsExpiredException("Session is no longer valid")
        );
    }
}
