package com.webcoursetask.platform.auth;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;

public class SessionRevocationFilter extends OncePerRequestFilter {
    private final JdbcTemplate jdbcTemplate;

    public SessionRevocationFilter(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    @Override
    protected void doFilterInternal(
            HttpServletRequest request,
            HttpServletResponse response,
            FilterChain filterChain
    ) throws ServletException, IOException {
        Authentication authentication = SecurityContextHolder.getContext().getAuthentication();
        if (authentication != null && authentication.getPrincipal() instanceof AppUserPrincipal principal) {
            Boolean valid = jdbcTemplate.query(
                    "SELECT status = 'ACTIVE' AND credential_version = ? AND role_code = ? AS valid FROM app.users WHERE id = ?",
                    rs -> rs.next() && rs.getBoolean("valid"),
                    principal.credentialVersion(), principal.roleCode().name(), principal.id()
            );
            if (!Boolean.TRUE.equals(valid)) {
                SecurityContextHolder.clearContext();
                if (request.getSession(false) != null) {
                    request.getSession(false).invalidate();
                }
            }
        }
        filterChain.doFilter(request, response);
    }
}
