package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Service
public class PredictionRuleService {
    private final JdbcTemplate jdbc;
    private final ObjectMapper json;
    private final RegionAuthorizationService authorization;
    private final PredictionRuleValidator validator;

    public PredictionRuleService(JdbcTemplate jdbc, ObjectMapper json,
        RegionAuthorizationService authorization, PredictionRuleValidator validator) {
        this.jdbc = jdbc;
        this.json = json;
        this.authorization = authorization;
        this.validator = validator;
    }

    @Transactional(readOnly = true)
    public Map<String,Object> list(AppUserPrincipal actor, int page, int size) {
        requireReader(actor);
        if (page < 1 || page > 1_000_000 || size < 1 || size > 100)
            throw new IllegalArgumentException("Prediction rule page and size are invalid.");
        long offset = ((long) page - 1L) * size;
        Long total = jdbc.queryForObject("SELECT count(*) FROM app.prediction_rule_versions", Long.class);
        List<Map<String,Object>> items = jdbc.query("""
            SELECT v.id,v.version_no AS "versionNo",v.name,v.description,v.rule_config::text AS "ruleConfig",
              v.created_by AS "createdBy",creator.display_name AS "createdByName",v.reason,
              v.created_at AS "createdAt",
              EXISTS(SELECT 1 FROM app.prediction_rule_activations a
                WHERE a.rule_version_id=v.id AND a.deactivated_at IS NULL) AS active,
              (SELECT a.activated_at FROM app.prediction_rule_activations a
                WHERE a.rule_version_id=v.id ORDER BY a.activated_at DESC,a.id DESC LIMIT 1) AS "activatedAt"
            FROM app.prediction_rule_versions v
            LEFT JOIN app.users creator ON creator.id=v.created_by
            ORDER BY v.version_no DESC
            LIMIT ? OFFSET ?
            """, this::mapRule, size, offset);
        return Map.of("items", items, "total", total == null ? 0L : total,
            "page", page, "size", size);
    }

    @Transactional
    public Map<String, Object> create(AppUserPrincipal actor, CreateRuleRequest body) {
        requireCampusManager(actor);
        if (body == null) throw new IllegalArgumentException("A rule version body is required.");
        String name = required(body.name(), 120);
        String description = optional(body.description(), 1000);
        String reason = required(body.reason(), 1000);
        validator.validate(body.ruleConfig());
        String config;
        try {
            config = json.writeValueAsString(body.ruleConfig());
        } catch (Exception ex) {
            throw new IllegalArgumentException("The prediction rule configuration is invalid.");
        }
        Long versionNo = jdbc.queryForObject("SELECT nextval('app.prediction_rule_version_seq')", Long.class);
        Long id = jdbc.queryForObject("""
            INSERT INTO app.prediction_rule_versions(version_no,name,description,rule_config,created_by,reason)
            VALUES(?,?,?,?::jsonb,?,?) RETURNING id
            """, Long.class, versionNo, name, description, config, actor.id(), reason);
        Map<String, Object> details = new LinkedHashMap<>();
        details.put("versionNo", versionNo);
        details.put("name", name);
        details.put("reason", reason);
        audit(actor.id(), "PREDICTION_RULE_VERSION_CREATE", id, details);
        return find(id);
    }

    @Transactional
    public Map<String, Object> activate(AppUserPrincipal actor, long versionId, ActivateRuleRequest body) {
        requireCampusManager(actor);
        if (body == null || !body.confirmed()) throw new RulePreconditionException();
        String reason = required(body.reason(), 1000);
        jdbc.execute("SELECT pg_advisory_xact_lock(2026121502)");
        find(versionId);
        Long activeId = activeVersionId();
        if (body.expectedActiveVersionId() == null || !body.expectedActiveVersionId().equals(activeId)) {
            throw new RuleConflictException();
        }
        if (activeId != null && activeId.longValue() == versionId) throw new RuleConflictException();
        jdbc.update("""
            UPDATE app.prediction_rule_activations
            SET deactivated_by=?,deactivated_at=clock_timestamp(),deactivation_reason=?
            WHERE deactivated_at IS NULL
            """, actor.id(), reason);
        jdbc.update("""
            INSERT INTO app.prediction_rule_activations(rule_version_id,activated_by,reason)
            VALUES(?,?,?)
            """, versionId, actor.id(), reason);
        Map<String, Object> details = new LinkedHashMap<>();
        details.put("previousVersionId", activeId);
        details.put("newVersionId", versionId);
        details.put("reason", reason);
        audit(actor.id(), "PREDICTION_RULE_VERSION_ACTIVATE", versionId, details);
        return find(versionId);
    }

    @Transactional(readOnly = true)
    public Map<String, Object> active(AppUserPrincipal actor) {
        requireReader(actor);
        Long id = activeVersionId();
        if (id == null) throw new RuleNotFoundException();
        return find(id);
    }

    private Long activeVersionId() {
        return jdbc.query("""
            SELECT rule_version_id FROM app.prediction_rule_activations
            WHERE deactivated_at IS NULL
            """, rs -> rs.next() ? rs.getLong(1) : null);
    }

    private Map<String, Object> find(long id) {
        return jdbc.query("""
            SELECT v.id,v.version_no AS "versionNo",v.name,v.description,v.rule_config::text AS "ruleConfig",
              v.created_by AS "createdBy",creator.display_name AS "createdByName",v.reason,
              v.created_at AS "createdAt",
              EXISTS(SELECT 1 FROM app.prediction_rule_activations a
                WHERE a.rule_version_id=v.id AND a.deactivated_at IS NULL) AS active,
              (SELECT a.activated_at FROM app.prediction_rule_activations a
                WHERE a.rule_version_id=v.id ORDER BY a.activated_at DESC,a.id DESC LIMIT 1) AS "activatedAt"
            FROM app.prediction_rule_versions v
            LEFT JOIN app.users creator ON creator.id=v.created_by
            WHERE v.id=?
            """, rs -> {
                if (!rs.next()) throw new RuleNotFoundException();
                return mapRule(rs, 0);
            }, id);
    }

    private Map<String, Object> mapRule(ResultSet rs, int row) throws SQLException {
        Map<String, Object> item = new LinkedHashMap<>();
        item.put("id", rs.getLong("id"));
        item.put("versionNo", rs.getLong("versionNo"));
        item.put("name", rs.getString("name"));
        item.put("description", rs.getString("description"));
        try {
            item.put("ruleConfig", json.readTree(rs.getString("ruleConfig")));
        } catch (Exception ex) {
            throw new IllegalStateException("Unable to read prediction rule configuration.", ex);
        }
        item.put("createdBy", rs.getObject("createdBy"));
        item.put("createdByName", rs.getString("createdByName"));
        item.put("reason", rs.getString("reason"));
        item.put("createdAt", rs.getTimestamp("createdAt").toInstant().toString());
        item.put("active", rs.getBoolean("active"));
        var activated = rs.getTimestamp("activatedAt");
        item.put("activatedAt", activated == null ? null : activated.toInstant().toString());
        return item;
    }

    private void requireReader(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() == null || !authorization.hasPermission(actor.id(), "PREDICTION_READ")) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Prediction read permission required.");
        }
    }

    private void requireCampusManager(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() == null || !authorization.hasCampusPermission(actor.id(), "PREDICTION_RULE_MANAGE")) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Campus-wide prediction rule management permission required.");
        }
    }

    private void audit(long actorId, String action, long versionId, Map<String, Object> details) {
        try {
            jdbc.update("""
                INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
                VALUES(?,?,'PREDICTION_RULE_VERSION',?,'SUCCESS',?::jsonb || ?::jsonb)
                """, actorId, action, Long.toString(versionId), json.writeValueAsString(details), com.webcoursetask.platform.auth.AuthAuditService.context());
        } catch (Exception ex) {
            throw new IllegalStateException("Unable to write prediction rule audit.", ex);
        }
    }

    private String required(String value, int max) {
        if (value == null || value.isBlank() || value.trim().length() > max
            || value.chars().anyMatch(Character::isISOControl)) {
            throw new IllegalArgumentException("Required text is invalid.");
        }
        return value.trim();
    }

    private String optional(String value, int max) {
        return value == null || value.isBlank() ? null : required(value, max);
    }

    public record CreateRuleRequest(String name, String description, com.fasterxml.jackson.databind.JsonNode ruleConfig, String reason) {}
    public record ActivateRuleRequest(Long expectedActiveVersionId, String reason, boolean confirmed) {}

    public static class RuleNotFoundException extends RuntimeException {}
    public static class RuleConflictException extends RuntimeException {}
    public static class RulePreconditionException extends RuntimeException {}
}
