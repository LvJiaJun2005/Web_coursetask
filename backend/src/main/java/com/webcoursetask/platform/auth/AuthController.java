package com.webcoursetask.platform.auth;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.authentication.AuthenticationManager;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.AuthenticationException;
import org.springframework.security.core.context.SecurityContext;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.web.context.SecurityContextRepository;
import org.springframework.security.web.authentication.logout.SecurityContextLogoutHandler;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;

import java.time.Duration;
import java.time.Instant;
import java.util.Map;

@RestController
public class AuthController {
    private final AuthenticationManager authenticationManager;
    private final SecurityContextRepository securityContextRepository;
    private final LoginAttemptService loginAttemptService;
    private final AuthAuditService auditService;
    private final Duration sessionTimeout;

    public AuthController(
            AuthenticationManager authenticationManager,
            SecurityContextRepository securityContextRepository,
            LoginAttemptService loginAttemptService,
            AuthAuditService auditService,
            @Value("${server.servlet.session.timeout:30m}") Duration sessionTimeout
    ) {
        this.authenticationManager = authenticationManager;
        this.securityContextRepository = securityContextRepository;
        this.loginAttemptService = loginAttemptService;
        this.auditService = auditService;
        this.sessionTimeout = sessionTimeout;
    }

    @PostMapping("/api/auth/login")
    public ResponseEntity<?> login(
            @Valid @RequestBody LoginRequest body,
            HttpServletRequest request,
            HttpServletResponse response,
            CsrfToken csrfToken
    ) {
        String ip = request.getRemoteAddr();
        if (loginAttemptService.isBlocked(body.username(), ip)) {
            auditService.record(null, "AUTH_LOGIN", "DENIED", ip);
            return ResponseEntity.status(HttpStatus.TOO_MANY_REQUESTS)
                    .body(error("RATE_LIMITED", "Login temporarily unavailable. Try again later."));
        }

        try {
            Authentication authentication = authenticationManager.authenticate(
                    org.springframework.security.authentication.UsernamePasswordAuthenticationToken
                            .unauthenticated(body.username().trim(), body.password())
            );
            loginAttemptService.recordSuccess(body.username(), ip);

            // Rotate the identifier after credentials are verified to prevent session fixation.
            if (request.getSession(false) == null) {
                request.getSession(true);
            } else {
                request.changeSessionId();
            }

            SecurityContext context = SecurityContextHolder.createEmptyContext();
            context.setAuthentication(authentication);
            SecurityContextHolder.setContext(context);
            securityContextRepository.saveContext(context, request, response);

            AppUserPrincipal principal = (AppUserPrincipal) authentication.getPrincipal();
            auditService.record(principal.id(), "AUTH_LOGIN", "SUCCESS", ip);
            return ResponseEntity.ok(toSessionView(principal, true, csrfToken.getToken()));
        } catch (AuthenticationException ex) {
            loginAttemptService.recordFailure(body.username(), ip);
            auditService.record(null, "AUTH_LOGIN", "FAILURE", ip);
            return ResponseEntity.status(HttpStatus.UNAUTHORIZED)
                    .body(error("AUTHENTICATION_FAILED", "Invalid username or password."));
        }
    }

    @GetMapping("/api/auth/session")
    public SessionView session(Authentication authentication, CsrfToken csrfToken) {
        csrfToken.getToken();
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof AppUserPrincipal principal)) {
            return new SessionView(false, null, null, null, csrfToken.getToken(), null);
        }
        return toSessionView(principal, true, csrfToken.getToken());
    }

    @PostMapping("/api/auth/logout")
    public ResponseEntity<Void> logout(
            Authentication authentication,
            HttpServletRequest request,
            HttpServletResponse response
    ) {
        Long actorId = authentication != null && authentication.getPrincipal() instanceof AppUserPrincipal principal
                ? principal.id() : null;
        new SecurityContextLogoutHandler().logout(request, response, authentication);
        auditService.record(actorId, "AUTH_LOGOUT", "SUCCESS", request.getRemoteAddr());
        return ResponseEntity.noContent().build();
    }

    private Map<String, Object> error(String code, String message) {
        return Map.of("error", Map.of("code", code, "message", message));
    }

    private SessionView toSessionView(AppUserPrincipal principal, boolean authenticated, String csrfToken) {
        return new SessionView(
                authenticated,
                principal.id(),
                principal.displayName(),
                principal.roleCode().name(),
                csrfToken,
                Instant.now().plus(sessionTimeout)
        );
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
