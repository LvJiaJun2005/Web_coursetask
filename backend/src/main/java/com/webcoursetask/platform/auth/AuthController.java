package com.webcoursetask.platform.auth;

import com.webcoursetask.platform.security.AccountPrincipal;
import com.webcoursetask.platform.security.LoginRateLimiter;
import com.webcoursetask.platform.security.SessionVersionFilter;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.servlet.http.HttpSession;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.authentication.AuthenticationManager;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.AuthenticationException;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.context.SecurityContext;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.web.context.SecurityContextRepository;
import org.springframework.security.web.authentication.session.SessionAuthenticationStrategy;
import org.springframework.security.web.csrf.CookieCsrfTokenRepository;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.time.Duration;
import java.time.Instant;
import java.util.Map;

@RestController
@RequestMapping("/api/auth")
public class AuthController {

    private final AuthenticationManager authenticationManager;
    private final SessionAuthenticationStrategy sessionAuthenticationStrategy;
    private final SecurityContextRepository securityContextRepository;
    private final CookieCsrfTokenRepository csrfTokenRepository;
    private final LoginRateLimiter loginRateLimiter;
    private final Duration absoluteTimeout;
    private final org.springframework.jdbc.core.JdbcTemplate jdbcTemplate;

    public AuthController(
            AuthenticationManager authenticationManager,
            SessionAuthenticationStrategy sessionAuthenticationStrategy,
            SecurityContextRepository securityContextRepository,
            CookieCsrfTokenRepository csrfTokenRepository,
            LoginRateLimiter loginRateLimiter,
            org.springframework.jdbc.core.JdbcTemplate jdbcTemplate,
            @Value("${app.security.session.absolute-timeout:8h}") Duration absoluteTimeout
    ) {
        this.authenticationManager = authenticationManager;
        this.sessionAuthenticationStrategy = sessionAuthenticationStrategy;
        this.securityContextRepository = securityContextRepository;
        this.csrfTokenRepository = csrfTokenRepository;
        this.loginRateLimiter = loginRateLimiter;
        this.jdbcTemplate = jdbcTemplate;
        this.absoluteTimeout = absoluteTimeout;
    }

    @PostMapping("/login")
    public ResponseEntity<?> login(
            @Valid @RequestBody LoginRequest body,
            HttpServletRequest request,
            HttpServletResponse response
    ) {
        String clientIp = request.getRemoteAddr();
        if (loginRateLimiter.isBlocked(body.username(), clientIp)) {
            return ResponseEntity.status(HttpStatus.TOO_MANY_REQUESTS)
                    .body(error("RATE_LIMITED", "登录尝试过于频繁，请稍后重试。"));
        }

        try {
            Authentication authentication = authenticationManager.authenticate(
                    UsernamePasswordAuthenticationToken.unauthenticated(body.username(), body.password())
            );
            AccountPrincipal principal = (AccountPrincipal) authentication.getPrincipal();

            sessionAuthenticationStrategy.onAuthentication(authentication, request, response);
            HttpSession session = request.getSession(true);
            Instant authenticatedAt = Instant.now();
            session.setAttribute(SessionVersionFilter.AUTHENTICATED_AT, authenticatedAt);

            SecurityContext context = SecurityContextHolder.createEmptyContext();
            context.setAuthentication(authentication);
            SecurityContextHolder.setContext(context);
            securityContextRepository.saveContext(context, request, response);

            jdbcTemplate.update(
                    "UPDATE app.sys_user SET last_login_at = CURRENT_TIMESTAMP, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
                    principal.userId()
            );

            // A login changes the session identity; the browser must obtain a fresh CSRF token.
            csrfTokenRepository.saveToken(null, request, response);
            loginRateLimiter.recordSuccess(body.username());

            return ResponseEntity.ok(new SessionView(
                    true,
                    principal.userId(),
                    principal.displayName(),
                    principal.roleCode(),
                    null,
                    authenticatedAt.plus(absoluteTimeout)
            ));
        } catch (AuthenticationException exception) {
            loginRateLimiter.recordFailure(body.username(), clientIp);
            return ResponseEntity.status(HttpStatus.UNAUTHORIZED)
                    .body(error("AUTHENTICATION_FAILED", "账号或密码错误。"));
        }
    }

    @GetMapping("/session")
    public SessionView session(
            @AuthenticationPrincipal AccountPrincipal principal,
            HttpServletRequest request,
            CsrfToken csrfToken
    ) {
        String token = csrfToken.getToken();
        if (principal == null) {
            return new SessionView(false, null, null, null, token, null);
        }

        HttpSession session = request.getSession(false);
        Object authenticatedAtValue = session == null
                ? null
                : session.getAttribute(SessionVersionFilter.AUTHENTICATED_AT);
        Instant expiresAt = authenticatedAtValue instanceof Instant authenticatedAt
                ? authenticatedAt.plus(absoluteTimeout)
                : null;

        return new SessionView(
                true,
                principal.userId(),
                principal.displayName(),
                principal.roleCode(),
                token,
                expiresAt
        );
    }

    private Map<String, Object> error(String code, String message) {
        return Map.of("error", Map.of("code", code, "message", message));
    }

    public record LoginRequest(
            @NotBlank @Size(max = 80) String username,
            @NotBlank @Size(min = 8, max = 128) String password
    ) {}

    public record SessionView(
            boolean authenticated,
            Long userId,
            String displayName,
            String roleCode,
            String csrfToken,
            Instant expiresAt
    ) {}
}
