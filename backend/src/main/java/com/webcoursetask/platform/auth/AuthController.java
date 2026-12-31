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

    @org.springframework.beans.factory.annotation.Autowired
    private org.springframework.jdbc.core.JdbcTemplate devices;

    @Value("${SESSION_COOKIE_SECURE:false}")
    private boolean secure;

    @org.springframework.beans.factory.annotation.Autowired private FactorController factors;
    private String digest(String token) {
        try {
            return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256")
                .digest(token.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
        } catch (java.security.NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }
    private String device(HttpServletRequest request) {
        var cookie=org.springframework.web.util.WebUtils.getCookie(request,"CAMPUS_DEVICE");
        return cookie==null?null:digest(cookie.getValue());
    }
    private void writeDevice(HttpServletRequest request,HttpServletResponse response,String token,long age) {
        response.addHeader("Set-Cookie",org.springframework.http.ResponseCookie.from("CAMPUS_DEVICE",token)
            .path("/api/auth").httpOnly(true).sameSite("Strict").secure(secure||request.isSecure()).maxAge(age).build().toString());
    }
    private void forget(HttpServletRequest request,HttpServletResponse response) {
        var current=device(request);
        if(current!=null){
            devices.update("DELETE FROM app.remember_devices WHERE digest=?",current);
            writeDevice(request,response,"",0);
        }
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
            request.setAttribute("auditMethod","登录频率受限");
            auditService.unsuccessfulLogin(body.username(), "DENIED", ip);
            return ResponseEntity.status(HttpStatus.TOO_MANY_REQUESTS)
                    .body(error("RATE_LIMITED", "Login temporarily unavailable. Try again later."));
        }

        boolean invalidFactor=false;
        try {
            Authentication authentication = authenticationManager.authenticate(
                    org.springframework.security.authentication.UsernamePasswordAuthenticationToken
                            .unauthenticated(body.username().trim(), body.password())
            );
            AppUserPrincipal user=(AppUserPrincipal)authentication.getPrincipal();
            boolean bound = factors.enabled(user.id());
            if (user.roleCode() == RoleCode.BUSINESS_ADMIN && !bound) {
                // Password alone never creates an authenticated administrator session.
                if (!"start".equals(body.enrollment()) && !"bind".equals(body.enrollment())) {
                    return ResponseEntity.status(409).body(error("OTP_SETUP_REQUIRED", "Enrollment required"));
                }
                if ("start".equals(body.enrollment()) && request.getSession(false) != null) {
                    request.changeSessionId();
                }
                return factors.change(user, body.enrollment(),
                        new FactorController.Command(body.password(), body.code(), null, 0), request);
            }
            if (body.enrollment() != null) {
                return ResponseEntity.status(409).body(error("OTP_SETUP_INVALID", "Restart login"));
            }
            if(bound){
                if(body.code()==null||body.code().isBlank())
                    return ResponseEntity.status(401).body(error("OTP_REQUIRED","Verification required"));
                if(body.code().length()==32 && factors.recover(user,body.code()))
                    return ResponseEntity.status(409).body(error("OTP_RECOVERED","Sign in again"));
                if(!factors.verify(user.id(),body.code())) {
                    invalidFactor=true;
                    throw new org.springframework.security.authentication.BadCredentialsException("Verification failed");
                }
            }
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
            forget(request,response);
            if(body.remember() && user.roleCode()!=RoleCode.BUSINESS_ADMIN && !bound){
                byte[] bytes=new byte[32];
                new java.security.SecureRandom().nextBytes(bytes);
                var value=java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
                devices.update("DELETE FROM app.remember_devices WHERE expires_at<=now()");
                devices.update("INSERT INTO app.remember_devices VALUES (?,?,?,?,now()+interval '30 days')",
                    digest(value),principal.id(),principal.credentialVersion(),principal.roleCode().name());
                writeDevice(request,response,value,2592000);
            }
            request.setAttribute("auditMethod",bound?"密码与动态验证码":"密码验证");
            auditService.record(principal.id(), "AUTH_LOGIN", "SUCCESS", ip);
            return ResponseEntity.ok(toSessionView(principal, true, csrfToken.getToken()));
        } catch (AuthenticationException ex) {
            loginAttemptService.recordFailure(body.username(), ip);
            request.setAttribute("auditMethod",invalidFactor?"动态验证未通过":"账号或密码验证未通过");
            auditService.unsuccessfulLogin(body.username(), "FAILURE", ip);
            return ResponseEntity.status(HttpStatus.UNAUTHORIZED)
                    .body(error(invalidFactor?"OTP_INVALID":"AUTHENTICATION_FAILED", "Invalid username or password."));
        }
    }

    @GetMapping("/api/auth/session")
    public SessionView session(Authentication authentication, CsrfToken csrfToken,HttpServletRequest request,HttpServletResponse response) {
        String hash=device(request);
        if(authentication==null && hash!=null){
            AppUserPrincipal user=devices.query("""
                SELECT u.id,u.username,u.display_name,u.role_code,u.status,u.credential_version
                FROM app.remember_devices d JOIN app.users u ON u.id=d.user_id
                WHERE u.role_code <> 'BUSINESS_ADMIN' AND NOT EXISTS(select from app.admin_totp where user_id=u.id) AND d.digest=? AND d.expires_at>now() AND u.status='ACTIVE'
                  AND u.credential_version=d.credential_version AND u.role_code=d.role_code
                """,rs->rs.next()?new AppUserPrincipal(rs.getLong(1),rs.getString(2),"",rs.getString(3),
                    RoleCode.valueOf(rs.getString(4)),rs.getString(5),rs.getLong(6)):null,hash);
            if(user!=null){
                if(request.getSession(false)!=null)request.changeSessionId();
                authentication=org.springframework.security.authentication.UsernamePasswordAuthenticationToken.authenticated(user,null,user.getAuthorities());
                var context=SecurityContextHolder.createEmptyContext();
                context.setAuthentication(authentication);
                SecurityContextHolder.setContext(context);
                securityContextRepository.saveContext(context,request,response);
                request.setAttribute("auditMethod","已记住的设备自动登录");
                auditService.record(user.id(),"AUTH_LOGIN","SUCCESS",request.getRemoteAddr());
            }else forget(request,response);
        }
        csrfToken.getToken();
        if (authentication == null || !authentication.isAuthenticated()
                || !(authentication.getPrincipal() instanceof AppUserPrincipal principal)) {
            return new SessionView(false, null, null, null, csrfToken.getToken(), null,java.util.List.of());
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
        forget(request,response);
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
                devices.queryForObject("SELECT display_name FROM app.users WHERE id=?",String.class,principal.id()),
                principal.roleCode().name(),
                csrfToken,
                Instant.now().plus(sessionTimeout),
                principal.roleCode()==RoleCode.BUSINESS_ADMIN ? devices.queryForList(
                    "SELECT DISTINCT permission_code FROM app.effective_region_permissions WHERE user_id=? ORDER BY 1",
                    String.class,principal.id()) : java.util.List.of()
        );
    }

    public record LoginRequest(
            @NotBlank @Size(max = 80) String username,
            @NotBlank @Size(min = 8, max = 128) String password, boolean remember, @Size(max=32) String code, String enrollment
    ) {}

    public record SessionView(
            boolean authenticated,
            Long userId,
            String displayName,
            String roleCode,
            String csrfToken,
            Instant expiresAt,java.util.List<String> permissions
    ) {}
}
