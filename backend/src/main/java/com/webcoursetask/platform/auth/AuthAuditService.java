package com.webcoursetask.platform.auth;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;

@Service
public class AuthAuditService {
    private static final com.fasterxml.jackson.databind.ObjectMapper JSON = new com.fasterxml.jackson.databind.ObjectMapper();

    public static String context() {
        if (!(org.springframework.web.context.request.RequestContextHolder.getRequestAttributes()
                instanceof org.springframework.web.context.request.ServletRequestAttributes attributes)) return "{}";
        var request = attributes.getRequest();
        var result = JSON.createObjectNode();
        if (request.getAttribute("auditTrace") == null)
            request.setAttribute("auditTrace", java.util.UUID.randomUUID().toString());
        result.put("requestId", request.getAttribute("auditTrace").toString());
        result.put("clientIp", request.getRemoteAddr());
        result.put("httpMethod", request.getMethod());
        Object pattern = request.getAttribute(org.springframework.web.servlet.HandlerMapping.BEST_MATCHING_PATTERN_ATTRIBUTE);
        if (pattern instanceof String path) result.put("requestPath", path);
        if (request.getAttribute("auditMethod") instanceof String method) result.put("loginMethod", method);
        String ua = String.valueOf(request.getHeader("User-Agent"));
        for (String name : java.util.List.of("Edg","Firefox","Chrome","Version")) {
            var version = java.util.regex.Pattern.compile(name + "/([0-9]{1,4})").matcher(ua);
            if (version.find() && (!name.equals("Version") || ua.contains("Safari/"))) {
                result.put("browser", switch(name) {
                    case "Edg" -> "微软浏览器";
                    case "Firefox" -> "火狐浏览器";
                    case "Chrome" -> "谷歌浏览器内核";
                    default -> "苹果浏览器";
                } + " " + version.group(1));
                break;
            }
        }
        for (String os : java.util.List.of("Windows","Android","iPhone","iPad","Macintosh","Linux"))
            if (ua.contains(os)) { result.put("os",os); break; }
        return result.toString();
    }
    private final JdbcTemplate jdbcTemplate;

    public AuthAuditService(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public void record(Long actorId, String action, String outcome, String ip) {
        jdbcTemplate.update("""
                INSERT INTO app.audit_events(actor_user_id, action_code, resource_type, outcome, ip_hash,details)
                VALUES (?, ?, 'AUTHENTICATION', ?, ?,?::jsonb)
                """, actorId, action, outcome, hash(ip), com.webcoursetask.platform.auth.AuthAuditService.context());
    }

    // Only retain an existing account reference. The submitted identifier could itself be sensitive.
    public void unsuccessfulLogin(String identifier, String outcome, String ip) {
        String login = identifier.strip();
        jdbcTemplate.update("""
            INSERT INTO app.audit_events(action_code,resource_type,outcome,ip_hash,details)
            VALUES ('AUTH_LOGIN','AUTHENTICATION',?,?,?::jsonb || coalesce((
                select jsonb_build_object('attemptedAccount',username,'attemptedId',id)
                from app.users where lower(username)=lower(?) or lower(email)=lower(?) or phone=?
                order by (lower(username)=lower(?)) desc,id limit 1
            ),'{}'::jsonb))
            """, outcome,hash(ip),context(),login,login,login,login);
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
