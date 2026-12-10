package com.webcoursetask.platform.audit;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

@Service
public class AuditLogService {

    private final JdbcTemplate jdbcTemplate;
    private final ObjectMapper objectMapper;

    public AuditLogService(JdbcTemplate jdbcTemplate, ObjectMapper objectMapper) {
        this.jdbcTemplate = jdbcTemplate;
        this.objectMapper = objectMapper;
    }

    public void record(
            Long actorUserId,
            String actionCode,
            String targetType,
            Long targetId,
            String reason,
            Object beforeData,
            Object afterData,
            HttpServletRequest request
    ) {
        jdbcTemplate.update("""
                INSERT INTO app.audit_log (
                    actor_user_id, action_code, target_type, target_id, result_code,
                    reason, before_data, after_data, client_ip, user_agent, request_id
                )
                VALUES (?, ?, ?, ?, 'SUCCESS', ?, ?::jsonb, ?::jsonb, ?::inet, ?, ?)
                """,
                actorUserId,
                actionCode,
                targetType,
                targetId,
                reason,
                toJson(beforeData),
                toJson(afterData),
                request == null ? null : request.getRemoteAddr(),
                request == null ? null : truncate(request.getHeader("User-Agent"), 500),
                request == null ? null : truncate(request.getHeader("X-Request-Id"), 80)
        );
    }

    private String toJson(Object value) {
        if (value == null) {
            return null;
        }
        try {
            return objectMapper.writeValueAsString(value);
        } catch (JsonProcessingException exception) {
            throw new IllegalStateException("Could not serialize audit payload", exception);
        }
    }

    private String truncate(String value, int maxLength) {
        return value == null || value.length() <= maxLength ? value : value.substring(0, maxLength);
    }
}
