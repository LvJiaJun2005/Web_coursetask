package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.webcoursetask.platform.notifications.NotificationService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

@Service
public class FaultAlertService {
    private static final List<String> OPEN_STATUSES = List.of(
        "PENDING_CONFIRMATION", "CONFIRMED", "PROCESSING");
    private static final String ALERT_SELECT = """
        SELECT a.id,a.alert_no AS "alertNo",a.deduplication_key AS "deduplicationKey",
          a.target_type AS "targetType",a.target_id AS "targetId",
          a.target_region_id AS "targetRegionId",r.region_name AS "targetRegionName",
          a.facility_category_id AS "facilityCategoryId",a.fault_category_id AS "faultCategoryId",
          a.alert_type AS "alertType",a.status,a.risk_score AS "riskScore",a.risk_level AS "riskLevel",
          a.trigger_details::text AS "triggerDetails",a.rule_version_id AS "ruleVersionId",
          a.latest_snapshot_id AS "latestSnapshotId",a.last_prediction_run_id AS "lastPredictionRunId",
          a.previous_alert_id AS "previousAlertId",a.first_triggered_at AS "firstTriggeredAt",
          a.last_triggered_at AS "lastTriggeredAt",a.occurrence_count AS "occurrenceCount",
          a.consecutive_below_threshold_runs AS "consecutiveBelowThresholdRuns",
          a.resolved_at AS "resolvedAt",a.ignored_at AS "ignoredAt",
          a.created_at AS "createdAt",a.updated_at AS "updatedAt"
        FROM app.fault_alerts a
        JOIN app.regions r ON r.id=a.target_region_id
        """;

    private final JdbcTemplate jdbc;
    private final ObjectMapper json;
    private final RegionAuthorizationService authorization;
    private final NotificationService notifications;

    public FaultAlertService(JdbcTemplate jdbc, ObjectMapper json,
        RegionAuthorizationService authorization, NotificationService notifications) {
        this.jdbc = jdbc;
        this.json = json;
        this.authorization = authorization;
        this.notifications = notifications;
    }

    @Transactional
    public void refreshFacilityAlerts(long runId, List<Long> regionIds, Long categoryId,
                                      long ruleVersionId, JsonNode ruleConfig) {
        if (regionIds == null || regionIds.isEmpty()) return;
        List<FacilitySnapshot> snapshots = jdbc.query("""
            SELECT id,target_facility_id,target_region_id,facility_category_id,
              risk_score,risk_level,data_quality_status,features::text AS features_json,
              feature_scores::text AS scores_json,weights::text AS weights_json,
              missing_features,rule_version_id
            FROM app.prediction_snapshots
            WHERE run_id=? AND snapshot_type='FACILITY_RISK' AND is_simulation=FALSE
            ORDER BY target_facility_id,id
            """, (rs, row) -> mapFacilitySnapshot(rs), runId);

        List<OpenAlert> openAlerts = findOpenAlerts("FACILITY", regionIds, categoryId);
        Map<Long,List<OpenAlert>> openByFacility = groupByTarget(openAlerts);
        Set<String> triggered = new LinkedHashSet<>();
        Set<String> evaluated = new LinkedHashSet<>();
        for (FacilitySnapshot snapshot : snapshots) {
            if (snapshot.riskScore() != null && "SUFFICIENT".equals(snapshot.dataQualityStatus())) {
                String highRiskKey = "FACILITY:" + snapshot.facilityId() + ":FACILITY_HIGH_RISK";
                evaluated.add(highRiskKey);
                if ("HIGH".equals(snapshot.riskLevel()) || "CRITICAL".equals(snapshot.riskLevel())) {
                    ObjectNode details = json.createObjectNode();
                    details.put("source", "FACILITY_RISK");
                    details.put("snapshotId", snapshot.id());
                    details.put("scoreIsProbability", false);
                    details.set("features", snapshot.features());
                    details.set("featureScores", snapshot.featureScores());
                    details.set("weights", snapshot.weights());
                    details.set("missingFeatures", json.valueToTree(snapshot.missingFeatures()));
                    Candidate candidate = new Candidate(highRiskKey,
                        "FACILITY", snapshot.facilityId(), snapshot.regionId(), snapshot.categoryId(), null,
                        "FACILITY_HIGH_RISK", snapshot.riskScore(), snapshot.riskLevel(), details,
                        snapshot.id(), runId, ruleVersionId);
                    triggered.add(candidate.deduplicationKey());
                    upsert(candidate);
                }
            }

            JsonNode counts = snapshot.features().path("R").path("faultCategoryEventCounts");
            JsonNode repeatScore = snapshot.featureScores().path("R");
            if (!repeatScore.isNumber()) continue;
            for (OpenAlert open : openByFacility.getOrDefault(snapshot.facilityId(), List.of())) {
                if ("FACILITY_REPEAT_FAULT".equals(open.alertType())) evaluated.add(open.deduplicationKey());
            }
            if (!counts.isObject()) continue;
            Iterator<Map.Entry<String, JsonNode>> fields = counts.fields();
            while (fields.hasNext()) {
                Map.Entry<String, JsonNode> entry = fields.next();
                long eventCount = entry.getValue().asLong(0);
                if (eventCount < 2) continue;
                long faultCategoryId;
                try {
                    faultCategoryId = Long.parseLong(entry.getKey());
                } catch (NumberFormatException ignored) {
                    continue;
                }
                BigDecimal score = BigDecimal.valueOf(repeatScore.asDouble());
                String level = riskLevel(score.doubleValue(), ruleConfig);
                ObjectNode details = json.createObjectNode();
                details.put("source", "FACILITY_RISK");
                details.put("snapshotId", snapshot.id());
                details.put("faultCategoryId", faultCategoryId);
                details.put("sameFacilitySameFaultCategoryNewWorkOrderCount", eventCount);
                details.put("windowDays", snapshot.features().path("R").path("windowDays").asInt());
                details.put("featureScore", score);
                details.put("scoreIsProbability", false);
                details.set("feature", snapshot.features().path("R"));
                String key = "FACILITY:" + snapshot.facilityId()
                    + ":FACILITY_REPEAT_FAULT:" + faultCategoryId;
                Candidate candidate = new Candidate(key, "FACILITY", snapshot.facilityId(),
                    snapshot.regionId(), snapshot.categoryId(), faultCategoryId,
                    "FACILITY_REPEAT_FAULT", score, level, details,
                    snapshot.id(), runId, ruleVersionId);
                evaluated.add(key);
                triggered.add(key);
                upsert(candidate);
            }
        }
        recordBelowThreshold(openAlerts, evaluated, triggered, runId);
    }

    @Transactional
    public void refreshRegionAlerts(long runId, List<Long> regionIds, Long categoryId,
                                    long ruleVersionId) {
        if (regionIds == null || regionIds.isEmpty()) return;
        List<RegionSnapshot> snapshots = jdbc.query("""
            SELECT id,target_region_id,facility_category_id,data_quality_status,
              forecast_details::text AS details_json
            FROM app.prediction_snapshots
            WHERE run_id=? AND snapshot_type='REGION_FORECAST' AND is_simulation=FALSE
            ORDER BY target_region_id,id
            """, (rs, row) -> new RegionSnapshot(rs.getLong("id"), rs.getLong("target_region_id"),
                nullableLong(rs, "facility_category_id"), rs.getString("data_quality_status"),
                readTree(rs.getString("details_json"))), runId);

        List<OpenAlert> openAlerts = findOpenAlerts("REGION", regionIds, categoryId);
        Set<String> triggered = new LinkedHashSet<>();
        Set<String> evaluated = new LinkedHashSet<>();
        for (RegionSnapshot snapshot : snapshots) {
            if (!"SUFFICIENT".equals(snapshot.dataQualityStatus())) continue;
            boolean trend = snapshot.details().path("trendAnomaly").asBoolean(false);
            boolean highRate = snapshot.details().path("regionHighRate").asBoolean(false);
            Candidate trendCandidate = regionCandidate(snapshot, runId, ruleVersionId,
                "REGION_TREND_ANOMALY", "HIGH");
            Candidate rateCandidate = regionCandidate(snapshot, runId, ruleVersionId,
                "REGION_HIGH_RATE", "MEDIUM");
            evaluated.add(trendCandidate.deduplicationKey());
            evaluated.add(rateCandidate.deduplicationKey());
            if (trend) {
                triggered.add(trendCandidate.deduplicationKey());
                upsert(trendCandidate);
            }
            if (highRate) {
                triggered.add(rateCandidate.deduplicationKey());
                upsert(rateCandidate);
            }
        }
        recordBelowThreshold(openAlerts, evaluated, triggered, runId);
    }

    private Candidate regionCandidate(RegionSnapshot snapshot, long runId, long ruleVersionId,
                                      String alertType, String level) {
        String categoryPart = snapshot.categoryId() == null ? "" : ":CATEGORY:" + snapshot.categoryId();
        String key = "REGION:" + snapshot.regionId() + ":" + alertType + categoryPart;
        ObjectNode details = json.createObjectNode();
        details.put("source", "REGION_FORECAST");
        details.put("snapshotId", snapshot.id());
        details.put("regionId", snapshot.regionId());
        details.put("scoreIsProbability", false);
        details.set("forecastDetails", snapshot.details());
        return new Candidate(key, "REGION", snapshot.regionId(), snapshot.regionId(),
            snapshot.categoryId(), null, alertType, null, level, details,
            snapshot.id(), runId, ruleVersionId);
    }

    private void upsert(Candidate candidate) {
        lock("FAULT_ALERT:" + candidate.deduplicationKey());
        ExistingAlert existing = jdbc.query("""
            SELECT id,status,risk_level FROM app.fault_alerts
            WHERE deduplication_key=? AND status IN ('PENDING_CONFIRMATION','CONFIRMED','PROCESSING')
            FOR UPDATE
            """, rs -> rs.next()
                ? new ExistingAlert(rs.getLong("id"), rs.getString("status"), rs.getString("risk_level"))
                : null, candidate.deduplicationKey());

        if (existing != null) {
            boolean escalated = severity(candidate.riskLevel()) > severity(existing.riskLevel());
            insertAlertSnapshot(existing.id(), candidate);
            appendSystemAction(existing.id(), "SYSTEM_REFRESH", existing.status(), existing.status(),
                "A newer qualifying prediction snapshot refreshed this open alert.",
                "predictionRunId=" + candidate.runId());
            if (escalated) {
                appendSystemAction(existing.id(), "ESCALATE", existing.status(), existing.status(),
                    "The latest prediction increased the alert severity.",
                    existing.riskLevel() + " -> " + candidate.riskLevel());
            }
            jdbc.update("""
                UPDATE app.fault_alerts
                SET risk_score=?,risk_level=?,trigger_details=?::jsonb,latest_snapshot_id=?,
                  last_prediction_run_id=?,last_triggered_at=clock_timestamp(),
                  occurrence_count=occurrence_count+1,consecutive_below_threshold_runs=0,
                  updated_at=clock_timestamp()
                WHERE id=?
                """, candidate.riskScore(), candidate.riskLevel(), serialize(candidate.details()),
                candidate.snapshotId(), candidate.runId(), existing.id());
            if (escalated) {
                notifications.notifyAlertAdmins(candidate.regionId(), "FAULT_ALERT_ESCALATED",
                    "设施故障预警等级升级",
                    "预警 #" + existing.id() + " 的风险等级由 " + existing.riskLevel()
                        + " 升级为 " + candidate.riskLevel() + "，请查看最新预测依据。",
                    existing.id(), "fault-alert:" + existing.id() + ":escalated:" + candidate.runId());
            }
            return;
        }

        Long previousId = jdbc.query("""
            SELECT id FROM app.fault_alerts
            WHERE deduplication_key=? AND status IN ('RESOLVED','IGNORED')
            ORDER BY id DESC LIMIT 1
            """, rs -> rs.next() ? rs.getLong(1) : null, candidate.deduplicationKey());
        Long alertId = jdbc.queryForObject("""
            INSERT INTO app.fault_alerts(
              alert_no,deduplication_key,target_type,target_id,target_region_id,
              facility_category_id,fault_category_id,alert_type,status,risk_score,risk_level,
              trigger_details,rule_version_id,latest_snapshot_id,last_prediction_run_id,previous_alert_id
            )
            VALUES(
              'FA-' || to_char(clock_timestamp(),'YYYYMMDD') || '-'
                || lpad(nextval('app.fault_alert_number_seq')::text,8,'0'),
              ?,?,?,?,?,?,?, 'PENDING_CONFIRMATION',?,?,?::jsonb,?,?,?,?
            )
            RETURNING id
            """, Long.class, candidate.deduplicationKey(), candidate.targetType(), candidate.targetId(),
            candidate.regionId(), candidate.facilityCategoryId(), candidate.faultCategoryId(),
            candidate.alertType(), candidate.riskScore(), candidate.riskLevel(),
            serialize(candidate.details()), candidate.ruleVersionId(), candidate.snapshotId(),
            candidate.runId(), previousId);
        insertAlertSnapshot(alertId, candidate);
        appendSystemAction(alertId, "SYSTEM_TRIGGERED", null, "PENDING_CONFIRMATION",
            "A prediction run met the configured fault-alert trigger condition.",
            "predictionRunId=" + candidate.runId());
        notifications.notifyAlertAdmins(candidate.regionId(), "FAULT_ALERT_CREATED",
            "新增设施故障预警",
            "系统根据预测批次生成 " + candidate.alertType() + " 预警，目标编号 "
                + candidate.targetId() + "，当前等级 " + candidate.riskLevel() + "。请核实后处置。",
            alertId, "fault-alert:" + alertId + ":created");
    }

    private List<OpenAlert> findOpenAlerts(String targetType, List<Long> regionIds, Long categoryId) {
        if (regionIds == null || regionIds.isEmpty()) return List.of();
        String targetFilter = "FACILITY".equals(targetType)
            ? "target_type='FACILITY' AND alert_type IN ('FACILITY_HIGH_RISK','FACILITY_REPEAT_FAULT')"
            : "target_type='REGION' AND alert_type IN ('REGION_TREND_ANOMALY','REGION_HIGH_RATE')";
        List<Object> args = new ArrayList<>(regionIds);
        String categoryFilter = categoryId == null ? "" : " AND facility_category_id=?";
        if (categoryId != null) args.add(categoryId);
        return jdbc.query("""
            SELECT id,deduplication_key,status,consecutive_below_threshold_runs,
              target_region_id,target_id,alert_type
            FROM app.fault_alerts
            WHERE %s AND status IN ('PENDING_CONFIRMATION','CONFIRMED','PROCESSING')
              AND target_region_id IN (%s)%s
            ORDER BY id
            FOR UPDATE
            """.formatted(targetFilter, placeholders(regionIds.size()), categoryFilter),
            (rs, row) -> new OpenAlert(rs.getLong("id"), rs.getString("deduplication_key"),
                rs.getString("status"), rs.getInt("consecutive_below_threshold_runs"),
                rs.getLong("target_region_id"), rs.getLong("target_id"), rs.getString("alert_type")),
            args.toArray());
    }

    private Map<Long,List<OpenAlert>> groupByTarget(List<OpenAlert> alerts) {
        Map<Long,List<OpenAlert>> grouped = new LinkedHashMap<>();
        for (OpenAlert alert : alerts)
            grouped.computeIfAbsent(alert.targetId(), ignored -> new ArrayList<>()).add(alert);
        return grouped;
    }

    private void recordBelowThreshold(List<OpenAlert> open, Set<String> evaluated,
                                      Set<String> triggered, long runId) {
        for (OpenAlert alert : open) {
            if (!evaluated.contains(alert.deduplicationKey()) || triggered.contains(alert.deduplicationKey())) continue;
            int belowCount = alert.belowThresholdRuns() + 1;
            appendSystemAction(alert.id(), "SYSTEM_REFRESH", alert.status(), alert.status(),
                "A newer prediction run did not meet this alert's trigger threshold.",
                "predictionRunId=" + runId + "; consecutiveBelowThresholdRuns=" + belowCount);
            jdbc.update("""
                UPDATE app.fault_alerts
                SET consecutive_below_threshold_runs=?,updated_at=clock_timestamp()
                WHERE id=?
                """, belowCount, alert.id());
            if (belowCount == 2) {
                appendSystemAction(alert.id(), "RESOLUTION_REVIEW_REQUIRED", alert.status(), alert.status(),
                    "The alert remained below its trigger threshold for two consecutive prediction runs; manual review is required.",
                    "predictionRunId=" + runId);
                notifications.notifyAlertAdmins(alert.regionId(), "FAULT_ALERT_REVIEW_REQUIRED",
                    "故障预警需要人工复核",
                    "预警 #" + alert.id() + " 已连续两次预测低于触发阈值。系统不会自动关闭预警，请管理员核实后决定是否解除。",
                    alert.id(), "fault-alert:" + alert.id() + ":review-required");
            }
        }
    }

    private void insertAlertSnapshot(long alertId, Candidate candidate) {
        jdbc.update("""
            INSERT INTO app.fault_alert_snapshots(
              alert_id,run_id,prediction_snapshot_id,risk_score,risk_level,trigger_details
            ) VALUES(?,?,?,?,?,?::jsonb)
            """, alertId, candidate.runId(), candidate.snapshotId(), candidate.riskScore(),
            candidate.riskLevel(), serialize(candidate.details()));
    }

    private void appendSystemAction(long alertId, String actionType, String fromStatus,
                                    String toStatus, String reason, String note) {
        jdbc.update("""
            INSERT INTO app.fault_alert_actions(
              alert_id,action_type,from_status,to_status,reason,action_note
            ) VALUES(?,?,?,?,?,?)
            """, alertId, actionType, fromStatus, toStatus, reason, note);
    }

    @Transactional(readOnly = true)
    public Map<String, Object> list(AppUserPrincipal actor, String status, String targetType,
                                    String alertType, Long regionId, int page, int size) {
        requireReader(actor);
        if (page < 1 || page > 1000000 || size < 1 || size > 100)
            throw new IllegalArgumentException("Invalid fault-alert page.");
        String selectedStatus = optionalUpper(status,
            List.of("TODO","PENDING_CONFIRMATION","CONFIRMED","PROCESSING","RESOLVED","IGNORED"), "alert status");
        String selectedTarget = optionalUpper(targetType, List.of("FACILITY","REGION"), "alert target type");
        String selectedType = optionalUpper(alertType, List.of(
            "FACILITY_HIGH_RISK","FACILITY_REPEAT_FAULT","REGION_TREND_ANOMALY","REGION_HIGH_RATE"),
            "alert type");
        List<Long> regions = readableRegions(actor);
        if (regionId != null) {
            if (!regions.contains(regionId)) throw new RegionAuthorizationService.RegionScopeDeniedException();
            List<Object> scopeArgs = new ArrayList<>();
            scopeArgs.add(regionId);
            scopeArgs.addAll(regions);
            regions = jdbc.queryForList("""
                SELECT region_id FROM app.active_region_ancestry
                WHERE ancestor_id=? AND region_id IN (%s) ORDER BY region_id
                """.formatted(placeholders(regions.size())), Long.class, scopeArgs.toArray());
        }
        Map<String,Object> result = new LinkedHashMap<>();
        if (regions.isEmpty()) {
            result.put("items", List.of());
            result.put("total", 0);
            result.put("page", page);
            result.put("size", size);
            return result;
        }
        StringBuilder where = new StringBuilder("a.target_region_id IN (")
            .append(placeholders(regions.size())).append(")");
        List<Object> args = new ArrayList<>(regions);
        if ("TODO".equals(selectedStatus)) where.append(" AND a.status IN ('PENDING_CONFIRMATION','CONFIRMED','PROCESSING')");
        else if (selectedStatus != null) { where.append(" AND a.status=?"); args.add(selectedStatus); }
        if (selectedTarget != null) { where.append(" AND a.target_type=?"); args.add(selectedTarget); }
        if (selectedType != null) { where.append(" AND a.alert_type=?"); args.add(selectedType); }
        Long total = jdbc.queryForObject("SELECT count(*) FROM app.fault_alerts a WHERE " + where,
            Long.class, args.toArray());
        args.add(size);
        args.add((page - 1) * size);
        List<Map<String,Object>> items = jdbc.query(ALERT_SELECT + " WHERE " + where
            + " ORDER BY a.created_at DESC,a.id DESC LIMIT ? OFFSET ?",
            (rs, row) -> mapAlert(rs), args.toArray());
        result.put("items", items);
        result.put("total", total == null ? 0 : total);
        result.put("page", page);
        result.put("size", size);
        return result;
    }

    @Transactional(readOnly = true)
    public Map<String,Object> detail(AppUserPrincipal actor, long alertId) {
        requireReader(actor);
        return findVisibleAlert(actor, alertId, "ALERT_READ");
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> actions(AppUserPrincipal actor, long alertId) {
        requireReader(actor);
        findVisibleAlert(actor, alertId, "ALERT_READ");
        return jdbc.query("""
            SELECT a.id,a.action_type AS "actionType",a.from_status AS "fromStatus",
              a.to_status AS "toStatus",a.reason,a.action_note AS "actionNote",
              a.actor_id AS "actorId",u.display_name AS "actorName",a.created_at AS "createdAt"
            FROM app.fault_alert_actions a
            LEFT JOIN app.users u ON u.id=a.actor_id
            WHERE a.alert_id=? ORDER BY a.created_at,a.id
            """, (rs, row) -> {
                Map<String,Object> item = new LinkedHashMap<>();
                item.put("id", rs.getLong("id"));
                item.put("actionType", rs.getString("actionType"));
                item.put("fromStatus", rs.getString("fromStatus"));
                item.put("toStatus", rs.getString("toStatus"));
                item.put("reason", rs.getString("reason"));
                item.put("actionNote", rs.getString("actionNote"));
                item.put("actorId", rs.getObject("actorId"));
                item.put("actorName", rs.getString("actorName"));
                item.put("createdAt", instant(rs.getTimestamp("createdAt")));
                return item;
            }, alertId);
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> snapshots(AppUserPrincipal actor, long alertId) {
        requireReader(actor);
        findVisibleAlert(actor, alertId, "ALERT_READ");
        return jdbc.query("""
            SELECT id,run_id AS "runId",prediction_snapshot_id AS "predictionSnapshotId",
              risk_score AS "riskScore",risk_level AS "riskLevel",
              trigger_details::text AS "triggerDetails",snapshot_at AS "snapshotAt"
            FROM app.fault_alert_snapshots
            WHERE alert_id=? ORDER BY snapshot_at,id
            """, (rs, row) -> {
                Map<String,Object> item = new LinkedHashMap<>();
                item.put("id", rs.getLong("id"));
                item.put("runId", rs.getLong("runId"));
                item.put("predictionSnapshotId", rs.getObject("predictionSnapshotId"));
                item.put("riskScore", rs.getBigDecimal("riskScore"));
                item.put("riskLevel", rs.getString("riskLevel"));
                item.put("triggerDetails", readJson(rs.getString("triggerDetails")));
                item.put("snapshotAt", instant(rs.getTimestamp("snapshotAt")));
                return item;
            }, alertId);
    }

    @Transactional
    public ActionResult act(AppUserPrincipal actor, long alertId, String rawKey, ActionRequest body) {
        requireManager(actor);
        String key = clientKey(rawKey);
        if (body == null) throw new IllegalArgumentException("A fault-alert action body is required.");
        String actionType = requiredUpper(body.actionType(), List.of(
            "CONFIRM","START_PROCESSING","RESOLVE","IGNORE","ESCALATE","COMMENT"), "alert action");
        String reason = required(body.reason(), 2000);
        String note = optional(body.note(), 3000);
        Map<String,Object> fingerprint = new LinkedHashMap<>();
        fingerprint.put("alertId", alertId);
        fingerprint.put("actionType", actionType);
        fingerprint.put("reason", reason);
        fingerprint.put("note", note);
        String digest = fingerprint(fingerprint);

        authorization.assertCurrentActor(actor);
        lock("FAULT_ALERT_ACTION:" + actor.id() + ":" + key);
        ExistingAction previous = jdbc.query("""
            SELECT id,alert_id,request_digest FROM app.fault_alert_actions
            WHERE actor_id=? AND idempotency_key=?
            """, rs -> rs.next()
                ? new ExistingAction(rs.getLong("id"), rs.getLong("alert_id"),
                    rs.getString("request_digest").trim())
                : null, actor.id(), key);
        if (previous != null && (previous.alertId() != alertId || !digest.equals(previous.digest())))
            throw new AlertConflictException();

        AlertState current = jdbc.query("""
            SELECT id,target_region_id,status,risk_level
            FROM app.fault_alerts WHERE id=? FOR UPDATE
            """, rs -> rs.next() ? new AlertState(rs.getLong("id"), rs.getLong("target_region_id"),
                rs.getString("status"), rs.getString("risk_level")) : null, alertId);
        if (current == null) throw new AlertNotFoundException();
        if (!authorization.canAccessRegion(actor.id(), current.regionId(), "ALERT_MANAGE"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        if (previous != null) return new ActionResult(findAction(alertId, previous.id()), false);

        String nextStatus = switch (actionType) {
            case "CONFIRM" -> requireState(current.status(), "PENDING_CONFIRMATION", "CONFIRMED");
            case "START_PROCESSING" -> requireState(current.status(), "CONFIRMED", "PROCESSING");
            case "RESOLVE" -> {
                if (!List.of("CONFIRMED","PROCESSING").contains(current.status()))
                    throw new AlertConflictException();
                yield "RESOLVED";
            }
            case "IGNORE" -> requireState(current.status(), "PENDING_CONFIRMATION", "IGNORED");
            case "ESCALATE" -> {
                if (!OPEN_STATUSES.contains(current.status())) throw new AlertConflictException();
                yield current.status();
            }
            case "COMMENT" -> current.status();
            default -> throw new IllegalArgumentException("Unsupported fault-alert action.");
        };

        Long actionId = jdbc.queryForObject("""
            INSERT INTO app.fault_alert_actions(
              alert_id,action_type,from_status,to_status,reason,action_note,
              actor_id,idempotency_key,request_digest
            ) VALUES(?,?,?,?,?,?,?,?,?) RETURNING id
            """, Long.class, alertId, actionType, current.status(), nextStatus, reason, note,
            actor.id(), key, digest);
        if (!current.status().equals(nextStatus)) {
            jdbc.update("""
                UPDATE app.fault_alerts
                SET status=?,resolved_at=CASE WHEN ?='RESOLVED' THEN clock_timestamp() ELSE NULL END,
                  ignored_at=CASE WHEN ?='IGNORED' THEN clock_timestamp() ELSE NULL END,
                  updated_at=clock_timestamp()
                WHERE id=?
                """, nextStatus, nextStatus, nextStatus, alertId);
        } else {
            jdbc.update("UPDATE app.fault_alerts SET updated_at=clock_timestamp() WHERE id=?", alertId);
        }
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES(?,?,'FAULT_ALERT',?,'SUCCESS',?::jsonb || ?::jsonb)
            """, actor.id(), "FAULT_ALERT_" + actionType, Long.toString(alertId),
            serialize(Map.of("fromStatus", current.status(), "toStatus", nextStatus,
                "reason", reason, "actionId", actionId,"regionId",current.regionId(),"risk",current.riskLevel(),"note",java.util.Objects.toString(note,""))), com.webcoursetask.platform.auth.AuthAuditService.context());
        if ("ESCALATE".equals(actionType)) {
            notifications.notifyAlertAdmins(current.regionId(), "FAULT_ALERT_ESCALATED",
                "故障预警已人工升级",
                "管理员已升级预警 #" + alertId + "。处置原因：" + reason,
                alertId, "fault-alert:" + alertId + ":manual-escalation:" + actionId);
        }
        return new ActionResult(findAction(alertId, actionId), true);
    }

    private Map<String,Object> findAction(long alertId, long actionId) {
        return jdbc.query("""
            SELECT a.id,a.action_type AS "actionType",a.from_status AS "fromStatus",
              a.to_status AS "toStatus",a.reason,a.action_note AS "actionNote",
              a.actor_id AS "actorId",u.display_name AS "actorName",a.created_at AS "createdAt"
            FROM app.fault_alert_actions a
            LEFT JOIN app.users u ON u.id=a.actor_id
            WHERE a.alert_id=? AND a.id=?
            """, rs -> {
                if (!rs.next()) throw new IllegalStateException("Created fault-alert action could not be reloaded.");
                Map<String,Object> item = new LinkedHashMap<>();
                item.put("id", rs.getLong("id"));
                item.put("actionType", rs.getString("actionType"));
                item.put("fromStatus", rs.getString("fromStatus"));
                item.put("toStatus", rs.getString("toStatus"));
                item.put("reason", rs.getString("reason"));
                item.put("actionNote", rs.getString("actionNote"));
                item.put("actorId", rs.getObject("actorId"));
                item.put("actorName", rs.getString("actorName"));
                item.put("createdAt", instant(rs.getTimestamp("createdAt")));
                return item;
            }, alertId, actionId);
    }

    private Map<String,Object> findVisibleAlert(AppUserPrincipal actor, long alertId, String permission) {
        if (!authorization.hasPermission(actor.id(), permission))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Fault-alert read permission required.");
        Long regionId = jdbc.query("""
            SELECT target_region_id FROM app.fault_alerts WHERE id=?
            """, rs -> rs.next() ? rs.getLong(1) : null, alertId);
        if (regionId == null || !authorization.canAccessRegion(actor.id(), regionId, permission))
            throw new AlertNotFoundException();
        return jdbc.query(ALERT_SELECT + " WHERE a.id=?", rs -> {
            if (!rs.next()) throw new AlertNotFoundException();
            return mapAlert(rs);
        }, alertId);
    }

    private Map<String,Object> mapAlert(ResultSet rs) throws SQLException {
        Map<String,Object> item = new LinkedHashMap<>();
        item.put("id", rs.getLong("id"));
        item.put("alertNo", rs.getString("alertNo"));
        item.put("deduplicationKey", rs.getString("deduplicationKey"));
        item.put("targetType", rs.getString("targetType"));
        item.put("targetId", rs.getLong("targetId"));
        item.put("targetRegionId", rs.getLong("targetRegionId"));
        item.put("targetRegionName", rs.getString("targetRegionName"));
        item.put("facilityCategoryId", nullableLong(rs, "facilityCategoryId"));
        item.put("faultCategoryId", nullableLong(rs, "faultCategoryId"));
        item.put("alertType", rs.getString("alertType"));
        item.put("status", rs.getString("status"));
        item.put("riskScore", rs.getBigDecimal("riskScore"));
        item.put("riskLevel", rs.getString("riskLevel"));
        item.put("triggerDetails", readJson(rs.getString("triggerDetails")));
        item.put("ruleVersionId", rs.getLong("ruleVersionId"));
        item.put("latestSnapshotId", nullableLong(rs, "latestSnapshotId"));
        item.put("lastPredictionRunId", rs.getLong("lastPredictionRunId"));
        item.put("previousAlertId", nullableLong(rs, "previousAlertId"));
        item.put("firstTriggeredAt", instant(rs.getTimestamp("firstTriggeredAt")));
        item.put("lastTriggeredAt", instant(rs.getTimestamp("lastTriggeredAt")));
        item.put("occurrenceCount", rs.getInt("occurrenceCount"));
        item.put("consecutiveBelowThresholdRuns", rs.getInt("consecutiveBelowThresholdRuns"));
        item.put("resolvedAt", instant(rs.getTimestamp("resolvedAt")));
        item.put("ignoredAt", instant(rs.getTimestamp("ignoredAt")));
        item.put("createdAt", instant(rs.getTimestamp("createdAt")));
        item.put("updatedAt", instant(rs.getTimestamp("updatedAt")));
        return item;
    }

    private FacilitySnapshot mapFacilitySnapshot(ResultSet rs) throws SQLException {
        java.sql.Array missing = rs.getArray("missing_features");
        List<String> missingFeatures = missing == null ? List.of() : List.of((String[]) missing.getArray());
        return new FacilitySnapshot(rs.getLong("id"), rs.getLong("target_facility_id"),
            rs.getLong("target_region_id"), nullableLong(rs, "facility_category_id"),
            rs.getBigDecimal("risk_score"), rs.getString("risk_level"),
            rs.getString("data_quality_status"), readTree(rs.getString("features_json")),
            readTree(rs.getString("scores_json")), readTree(rs.getString("weights_json")),
            missingFeatures, rs.getLong("rule_version_id"));
    }

    private JsonNode readTree(String value) {
        try {
            return json.readTree(value);
        } catch (Exception ex) {
            throw new IllegalStateException("Fault-alert source JSON could not be read.", ex);
        }
    }

    private Object readJson(String value) {
        try {
            return json.readValue(value, Object.class);
        } catch (Exception ex) {
            throw new IllegalStateException("Fault-alert history JSON could not be read.", ex);
        }
    }

    private String serialize(Object value) {
        try {
            return json.writeValueAsString(value);
        } catch (Exception ex) {
            throw new IllegalStateException("Fault-alert data could not be serialized.", ex);
        }
    }

    private String fingerprint(Object value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                .digest(json.writeValueAsBytes(value)));
        } catch (Exception ex) {
            throw new IllegalStateException("Fault-alert request could not be fingerprinted.", ex);
        }
    }

    private void lock(String key) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))", rs -> null, key);
    }

    private String clientKey(String value) {
        if (value == null || !value.matches("[A-Za-z0-9._:-]{8,80}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private String optionalUpper(String value, List<String> allowed, String label) {
        if (value == null || value.isBlank()) return null;
        String selected = value.trim().toUpperCase(Locale.ROOT);
        if (!allowed.contains(selected)) throw new IllegalArgumentException("Invalid " + label + ".");
        return selected;
    }

    private String requiredUpper(String value, List<String> allowed, String label) {
        if (value == null || value.isBlank()) throw new IllegalArgumentException("A " + label + " is required.");
        return optionalUpper(value, allowed, label);
    }

    private String required(String value, int max) {
        if (value == null || value.isBlank() || value.trim().length() > max
            || value.chars().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("Required fault-alert text is invalid.");
        return value.trim();
    }

    private String optional(String value, int max) {
        return value == null || value.isBlank() ? null : required(value, max);
    }

    private String requireState(String actual, String expected, String next) {
        if (!expected.equals(actual)) throw new AlertConflictException();
        return next;
    }

    private String riskLevel(double score, JsonNode config) {
        JsonNode thresholds = config.path("riskThresholds");
        double medium = thresholds.path("MEDIUM").asDouble(40);
        double high = thresholds.path("HIGH").asDouble(60);
        double critical = thresholds.path("CRITICAL").asDouble(80);
        if (score >= critical) return "CRITICAL";
        if (score >= high) return "HIGH";
        if (score >= medium) return "MEDIUM";
        return "LOW";
    }

    private int severity(String level) {
        return switch (level) {
            case "CRITICAL" -> 4;
            case "HIGH" -> 3;
            case "MEDIUM" -> 2;
            default -> 1;
        };
    }

    private List<Long> readableRegions(AppUserPrincipal actor) {
        return authorization.accessibleRegionIds(actor.id(), "ALERT_READ");
    }

    private void requireReader(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN || !authorization.hasPermission(actor.id(), "ALERT_READ"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Fault-alert read permission required.");
    }

    private void requireManager(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN
            || !authorization.hasPermission(actor.id(), "ALERT_MANAGE")
            || !authorization.hasPermission(actor.id(), "ALERT_READ"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Fault-alert read and management permissions are required.");
    }

    private static Long nullableLong(ResultSet rs, String column) throws SQLException {
        Object value = rs.getObject(column);
        return value == null ? null : ((Number) value).longValue();
    }

    private String instant(Timestamp value) {
        return value == null ? null : value.toInstant().toString();
    }

    private String placeholders(int size) {
        if (size < 1) throw new IllegalArgumentException("At least one authorized region is required.");
        return String.join(",", java.util.Collections.nCopies(size, "?"));
    }

    public record ActionRequest(String actionType, String reason, String note) {}
    private record FacilitySnapshot(long id, long facilityId, long regionId, Long categoryId,
        BigDecimal riskScore, String riskLevel, String dataQualityStatus, JsonNode features,
        JsonNode featureScores, JsonNode weights, List<String> missingFeatures, long ruleVersionId) {}
    private record RegionSnapshot(long id, long regionId, Long categoryId, String dataQualityStatus,
        JsonNode details) {}
    private record Candidate(String deduplicationKey, String targetType, long targetId, long regionId,
        Long facilityCategoryId, Long faultCategoryId, String alertType, BigDecimal riskScore,
        String riskLevel, JsonNode details, long snapshotId, long runId, long ruleVersionId) {}
    private record ExistingAlert(long id, String status, String riskLevel) {}
    private record OpenAlert(long id, String deduplicationKey, String status, int belowThresholdRuns,
        long regionId, long targetId, String alertType) {}
    public record ActionResult(Map<String,Object> action, boolean created) {}
    private record ExistingAction(long id, long alertId, String digest) {}
    private record AlertState(long id, long regionId, String status, String riskLevel) {}

    public static class AlertNotFoundException extends RuntimeException {}
    public static class AlertConflictException extends RuntimeException {}
}
