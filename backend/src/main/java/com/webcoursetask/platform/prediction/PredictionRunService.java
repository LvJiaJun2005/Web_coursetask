package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.core.task.TaskExecutor;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.TransactionDefinition;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;

import java.security.MessageDigest;
import java.sql.Date;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.DayOfWeek;
import java.time.Instant;
import java.time.LocalDate;
import java.time.YearMonth;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.time.temporal.TemporalAdjusters;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

@Service
public class PredictionRunService {
    private static final Logger log = LoggerFactory.getLogger(PredictionRunService.class);
    private static final int FACILITY_ID_BATCH_SIZE = 400;

    private final JdbcTemplate jdbc;
    private final ObjectMapper json;
    private final RegionAuthorizationService authorization;
    private final PredictionRuleValidator ruleValidator;
    private final FacilityRiskScorer scorer;
    private final RegionForecastCalculator regionForecastCalculator;
    private final FaultAlertService faultAlerts;
    private final TransactionTemplate transactions;
    private final TaskExecutor predictionExecutor;
    private final ZoneId zone;

    public PredictionRunService(JdbcTemplate jdbc, ObjectMapper json,
        RegionAuthorizationService authorization, PredictionRuleValidator ruleValidator,
        FacilityRiskScorer scorer, RegionForecastCalculator regionForecastCalculator,
        FaultAlertService faultAlerts, PlatformTransactionManager transactionManager,
        @Qualifier("predictionTaskExecutor") TaskExecutor predictionExecutor,
        @Value("\u0024{gis.time-zone:Asia/Shanghai}") String timeZone) {
        this.jdbc = jdbc;
        this.json = json;
        this.authorization = authorization;
        this.ruleValidator = ruleValidator;
        this.scorer = scorer;
        this.regionForecastCalculator = regionForecastCalculator;
        this.faultAlerts = faultAlerts;
        this.transactions = new TransactionTemplate(transactionManager);
        this.transactions.setIsolationLevel(TransactionDefinition.ISOLATION_REPEATABLE_READ);
        this.predictionExecutor = predictionExecutor;
        this.zone = ZoneId.of(timeZone);
    }

    public Map<String,Object> create(AppUserPrincipal actor, String idempotencyKey, CreateRunRequest body) {
        Reservation reservation;
        try {
            reservation = transactions.execute(status -> reserve(actor, idempotencyKey, body));
        } catch (DuplicateKeyException ex) {
            throw new RunConflictException();
        }
        if (reservation == null) throw new IllegalStateException("Prediction run reservation returned no result.");
        if (reservation.created()) {
            try {
                predictionExecutor.execute(() -> executeAsync(reservation.context()));
            } catch (RuntimeException ex) {
                markFailed(reservation.id(), ex);
            }
        }
        return detail(actor, reservation.id());
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public List<Map<String,Object>> list(AppUserPrincipal actor, int limit) {
        requireReader(actor);
        if (limit < 1 || limit > 100) throw new IllegalArgumentException("Prediction run limit must be between 1 and 100.");
        List<Long> regions = readableRegions(actor);
        if (regions.isEmpty()) return List.of();
        String array = "ARRAY[" + placeholders(regions.size()) + "]::bigint[]";
        List<Object> args = new ArrayList<>(regions);
        args.add(limit);
        return jdbc.query("""
            SELECT id,run_no AS "runNo",run_type AS "runType",run_source AS "runSource",
              scope_type AS "scopeType",scope_region_id AS "scopeRegionId",
              array_to_json(scope_region_ids)::text AS "scopeRegionIdsJson",
              scope_facility_category_id AS "scopeFacilityCategoryId",
              data_cutoff_at AS "dataCutoffAt",period_type AS "periodType",
              rule_version_id AS "ruleVersionId",is_simulation AS "isSimulation",status,
              total_sample_count AS "totalSampleCount",processed_count AS "processedCount",
              excluded_count AS "excludedCount",elapsed_ms AS "elapsedMs",error_summary AS "errorSummary",
              created_at AS "createdAt",started_at AS "startedAt",finished_at AS "finishedAt"
            FROM app.prediction_runs
            WHERE scope_region_ids <@ %s
            ORDER BY created_at DESC,id DESC LIMIT ?
            """.formatted(array), (rs,rowNum) -> mapRun(rs), args.toArray());
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public Map<String,Object> facilityDetails(AppUserPrincipal actor, long facilityId, int limit) {
        requireReader(actor);
        if (limit < 1 || limit > 100) throw new IllegalArgumentException("Facility prediction history limit must be between 1 and 100.");
        List<Long> regions = readableRegions(actor);
        if (regions.isEmpty()) throw new RunNotFoundException();
        String array = "ARRAY[" + placeholders(regions.size()) + "]::bigint[]";
        List<Object> facilityArgs = new ArrayList<>();
        facilityArgs.add(facilityId);
        facilityArgs.addAll(regions);
        Map<String,Object> facility = jdbc.query("""
            SELECT f.id,h.region_id AS "regionId",h.snapshot->>'facilityNo' AS "facilityNo",
              h.snapshot->>'name' AS name,(h.snapshot->>'categoryId')::bigint AS "categoryId",
              h.snapshot->>'status' AS status
            FROM app.facilities f
            JOIN LATERAL (
              SELECT fh.region_id,fh.snapshot,fh.version
              FROM app.facility_history fh
              WHERE fh.facility_id=f.id AND fh.recorded_at<=clock_timestamp()
              ORDER BY fh.version DESC LIMIT 1
            ) h ON TRUE
            WHERE f.id=? AND h.region_id IN (%s)
            """.formatted(array), rs -> {
                if (!rs.next()) throw new RunNotFoundException();
                Map<String,Object> value = new LinkedHashMap<>();
                value.put("facilityId",rs.getLong("id"));
                value.put("regionId",rs.getLong("regionId"));
                value.put("facilityNo",rs.getString("facilityNo"));
                value.put("name",rs.getString("name"));
                value.put("facilityCategoryId",rs.getLong("categoryId"));
                value.put("status",rs.getString("status"));
                return value;
            }, facilityArgs.toArray());
        List<Object> snapshotArgs = new ArrayList<>();
        snapshotArgs.add(facilityId);
        snapshotArgs.addAll(regions);
        snapshotArgs.add(limit);
        List<Map<String,Object>> history = jdbc.query("""
            SELECT id,snapshot_type AS "snapshotType",target_facility_id AS "facilityId",
              target_region_id AS "regionId",facility_category_id AS "facilityCategoryId",
              period_type AS "periodType",period_start AS "periodStart",period_end AS "periodEnd",
              data_cutoff_at AS "dataCutoffAt",sample_count AS "sampleCount",observation_days AS "observationDays",
              features::text AS features,feature_scores::text AS "featureScores",
              weights::text AS weights,missing_features AS "missingFeatures",
              risk_score AS "riskScore",risk_level AS "riskLevel",
              data_quality_status AS "dataQualityStatus",forecast_value AS "forecastValue",
              previous_period_value AS "previousPeriodValue",mae,baseline_mae AS "baselineMae",
              actual_periods::text AS "actualPeriodsJson",forecast_details::text AS "forecastDetailsJson",
              rule_version_id AS "ruleVersionId",is_simulation AS "isSimulation",created_at AS "createdAt"
            FROM app.prediction_snapshots
            WHERE snapshot_type='FACILITY_RISK' AND target_facility_id=?
              AND target_region_id IN (%s)
            ORDER BY data_cutoff_at DESC,id DESC LIMIT ?
            """.formatted(placeholders(regions.size())), (rs,rowNum) -> mapSnapshot(rs), snapshotArgs.toArray());
        facility.put("riskHistory",history);
        facility.put("latestRisk",history.isEmpty() ? null : history.getFirst());
        return facility;
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public Map<String,Object> detail(AppUserPrincipal actor, long runId) {
        requireReader(actor);
        Map<String,Object> result = visibleRun(actor, runId);
        String snapshotType = "FACILITY_RISK".equals(result.get("runType")) ? "FACILITY_RISK" : "REGION_FORECAST";
        Long count = jdbc.queryForObject("""
            SELECT count(*) FROM app.prediction_snapshots
            WHERE run_id=? AND snapshot_type=?
            """, Long.class, runId, snapshotType);
        Map<String,Long> levels = new LinkedHashMap<>();
        jdbc.query("""
            SELECT risk_level,count(*) AS total FROM app.prediction_snapshots
            WHERE run_id=? AND snapshot_type=?
            GROUP BY risk_level ORDER BY risk_level
            """, rs -> {
                while (rs.next()) levels.put(rs.getString("risk_level"), rs.getLong("total"));
                return null;
            }, runId, snapshotType);
        result.put("snapshotCount", count == null ? 0L : count);
        result.put("riskLevelCounts", levels);
        return result;
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public List<Map<String,Object>> snapshots(AppUserPrincipal actor, long runId, String riskLevel, int limit) {
        requireReader(actor);
        Map<String,Object> run = visibleRun(actor, runId);
        String snapshotType = "FACILITY_RISK".equals(run.get("runType")) ? "FACILITY_RISK" : "REGION_FORECAST";
        if (limit < 1 || limit > 200) throw new IllegalArgumentException("Snapshot limit must be between 1 and 200.");
        String selected = riskLevel == null || riskLevel.isBlank() ? null : riskLevel.trim().toUpperCase(Locale.ROOT);
        if (selected != null && !List.of("OBSERVING","LOW","MEDIUM","HIGH","CRITICAL").contains(selected))
            throw new IllegalArgumentException("Invalid facility risk level.");
        String sql = """
            SELECT id,snapshot_type AS "snapshotType",target_facility_id AS "facilityId",
              target_region_id AS "regionId",facility_category_id AS "facilityCategoryId",
              period_type AS "periodType",period_start AS "periodStart",period_end AS "periodEnd",
              data_cutoff_at AS "dataCutoffAt",sample_count AS "sampleCount",observation_days AS "observationDays",
              features::text AS features,feature_scores::text AS "featureScores",
              weights::text AS weights,missing_features AS "missingFeatures",
              risk_score AS "riskScore",risk_level AS "riskLevel",
              data_quality_status AS "dataQualityStatus",forecast_value AS "forecastValue",
              previous_period_value AS "previousPeriodValue",mae,baseline_mae AS "baselineMae",
              actual_periods::text AS "actualPeriodsJson",forecast_details::text AS "forecastDetailsJson",
              rule_version_id AS "ruleVersionId",is_simulation AS "isSimulation",created_at AS "createdAt"
            FROM app.prediction_snapshots
            WHERE run_id=? AND snapshot_type=?
            """ + (selected == null ? "" : " AND risk_level=?") +
            " ORDER BY risk_score DESC NULLS LAST,target_region_id,target_facility_id,id LIMIT ?";
        List<Object> args = new ArrayList<>();
        args.add(runId);
        args.add(snapshotType);
        if (selected != null) args.add(selected);
        args.add(limit);
        return jdbc.query(sql, (rs,rowNum) -> mapSnapshot(rs), args.toArray());
    }

    private Reservation reserve(AppUserPrincipal actor, String rawKey, CreateRunRequest body) {
        requireRunner(actor);
        String key = clientKey(rawKey);
        if (body == null) throw new IllegalArgumentException("A prediction run request is required.");
        String runType = upper(body.runType(), List.of("FACILITY_RISK","REGION_FORECAST"), "run type");
        String scopeType = upper(body.scopeType(), List.of("ALL","REGION","FACILITY_CATEGORY"), "scope type");
        boolean simulation = Boolean.TRUE.equals(body.simulation());
        List<Long> regions = runRegions(actor);
        if (regions.isEmpty()) throw new RegionAuthorizationService.RegionScopeDeniedException();

        Long scopeRegionId = null;
        Long categoryId = null;
        if ("ALL".equals(scopeType)) {
            if (body.regionId() != null || body.facilityCategoryId() != null)
                throw new IllegalArgumentException("ALL scope does not accept a region or facility category.");
        } else if ("REGION".equals(scopeType)) {
            if (body.regionId() == null || body.facilityCategoryId() != null)
                throw new IllegalArgumentException("REGION scope requires only regionId.");
            scopeRegionId = body.regionId();
            if (!regions.contains(scopeRegionId)) throw new RegionAuthorizationService.RegionScopeDeniedException();
            List<Object> regionArgs = new ArrayList<>();
            regionArgs.add(scopeRegionId);
            regionArgs.addAll(regions);
            regions = jdbc.queryForList("""
                SELECT region_id FROM app.active_region_ancestry
                WHERE ancestor_id=? AND region_id IN (%s) ORDER BY region_id
                """.formatted(placeholders(regions.size())), Long.class, regionArgs.toArray());
            if (regions.isEmpty()) throw new RegionAuthorizationService.RegionScopeDeniedException();
        } else {
            if (body.facilityCategoryId() == null || body.regionId() != null)
                throw new IllegalArgumentException("FACILITY_CATEGORY scope requires only facilityCategoryId.");
            categoryId = body.facilityCategoryId();
            Boolean active = jdbc.query("""
                SELECT EXISTS(SELECT 1 FROM app.facility_categories WHERE id=? AND status='ACTIVE')
                """, rs -> rs.next() && rs.getBoolean(1), categoryId);
            if (!Boolean.TRUE.equals(active)) throw new RunNotFoundException();
        }

        boolean explicitCutoff = body.dataCutoffAt() != null && !body.dataCutoffAt().isBlank();
        Instant cutoff = explicitCutoff ? parseInstant(body.dataCutoffAt()) : databaseNow();
        if (cutoff.isAfter(databaseNow())) throw new IllegalArgumentException("A prediction cutoff cannot be in the future.");

        Map<String,Object> requestFingerprint = new LinkedHashMap<>();
        requestFingerprint.put("runType", runType);
        requestFingerprint.put("scopeType", scopeType);
        requestFingerprint.put("scopeRegionId", scopeRegionId);
        requestFingerprint.put("scopeRegionIds", regions);
        requestFingerprint.put("facilityCategoryId", categoryId);
        requestFingerprint.put("explicitDataCutoffAt", explicitCutoff ? cutoff.toString() : null);
        requestFingerprint.put("simulation", simulation);
        String requestDigest = fingerprint(requestFingerprint);
        String deduplicationKey = "PREDICTION_RUN:" + actor.id() + ":" + key;

        lockIdempotency(deduplicationKey);
        ExistingRun existing = jdbc.query("""
            SELECT id,request_digest FROM app.prediction_runs WHERE deduplication_key=?
            """, rs -> rs.next() ? new ExistingRun(rs.getLong("id"), rs.getString("request_digest")) : null,
            deduplicationKey);
        if (existing != null) {
            if (!requestDigest.equals(existing.requestDigest())) throw new RunConflictException();
            return new Reservation(existing.id(), false, null);
        }

        ActiveRule activeRule = activeRule();
        ruleValidator.validate(activeRule.config());
        String periodType = activeRule.config().path("featureSettings").path("T").path("periodType").asText("MONTH");
        if (regions.size() > 1000) throw new IllegalArgumentException("Prediction scope exceeds the 1000-region limit.");
        String scopeFingerprint = scopeType + "|" + scopeRegionId + "|" + regions + "|" + categoryId;
        String activeScopeKey = runType + ":" + fingerprint(scopeFingerprint);
        Long sequence = jdbc.queryForObject("SELECT nextval('app.prediction_run_number_seq')", Long.class);
        String runNo = "PR-" + DateTimeFormatter.ofPattern("yyyyMMdd").format(cutoff.atZone(zone))
            + "-" + String.format(Locale.ROOT, "%08d", sequence);

        String sql = """
            INSERT INTO app.prediction_runs(
              run_no,run_type,run_source,scope_type,scope_region_id,scope_region_ids,
              scope_facility_category_id,data_cutoff_at,period_type,rule_version_id,requested_by,
              idempotency_key,request_digest,deduplication_key,active_scope_key,is_simulation
            )
            VALUES(?,?,'MANUAL',?,?,ARRAY[%s]::bigint[],?,?,?,?,?,?,?,?,?,?)
            RETURNING id
            """.formatted(placeholders(regions.size()));
        List<Object> args = new ArrayList<>();
        args.add(runNo);
        args.add(runType);
        args.add(scopeType);
        args.add(scopeRegionId);
        args.addAll(regions);
        args.add(categoryId);
        args.add(Timestamp.from(cutoff));
        args.add(periodType);
        args.add(activeRule.id());
        args.add(actor.id());
        args.add(key);
        args.add(requestDigest);
        args.add(deduplicationKey);
        args.add(activeScopeKey);
        args.add(simulation);
        Long id = jdbc.queryForObject(sql, Long.class, args.toArray());
        RunContext context = new RunContext(id, runNo, runType, actor.id(), regions, categoryId,
            cutoff, periodType, activeRule.id(), activeRule.config(), simulation);
        return new Reservation(id, true, context);
    }

    private void executeAsync(RunContext context) {
        try {
            transactions.execute(status -> {
                if ("FACILITY_RISK".equals(context.runType())) executeFacilityRisk(context);
                else if ("REGION_FORECAST".equals(context.runType())) executeRegionForecast(context);
                else throw new IllegalArgumentException("Unsupported prediction run type.");
                return null;
            });
        } catch (RuntimeException ex) {
            try {
                markFailed(context.id(), ex);
            } catch (RuntimeException markingFailure) {
                log.error("Could not persist failed prediction run {}", context.id(), markingFailure);
            }
        }
    }

    private void executeFacilityRisk(RunContext context) {
        long started = System.nanoTime();
        int changed = jdbc.update("""
            UPDATE app.prediction_runs SET status='RUNNING',started_at=clock_timestamp()
            WHERE id=? AND status='QUEUED'
            """, context.id());
        if (changed != 1) throw new RunConflictException();

        List<FacilityRow> candidates = loadFacilities(context);
        List<FacilityRow> eligible = candidates.stream()
            .filter(f -> "ACTIVE".equals(f.status()))
            .filter(f -> context.simulation() || !f.demo())
            .toList();
        Instant eventStart = scorer.earliestRequiredEventStart(context.ruleConfig(), context.cutoff());
        Map<Long,List<FacilityRiskScorer.WorkOrderEvent>> events = loadEvents(
            eligible.stream().map(FacilityRow::id).toList(), eventStart, context.cutoff(), context.simulation());
        Map<Long,FacilityRiskScorer.RepairMetrics> repairs = loadRepairMetrics(
            eligible.stream().map(FacilityRow::id).toList(),
            scorer.repairWindowStart(context.ruleConfig(), context.cutoff()), context.cutoff(), context.simulation());

        for (FacilityRow facility : eligible) {
            FacilityRiskScorer.FacilityProfile profile = new FacilityRiskScorer.FacilityProfile(
                facility.id(), facility.regionId(), facility.categoryId(), facility.categoryCode(),
                facility.installedOn(), facility.createdAt());
            FacilityRiskScorer.Result result = scorer.score(profile,
                events.getOrDefault(facility.id(), List.of()),
                repairs.getOrDefault(facility.id(), new FacilityRiskScorer.RepairMetrics(0,0,0)),
                context.ruleConfig(), context.cutoff());
            insertSnapshot(context, facility, result);
        }

        long elapsed = Math.max(0L, (System.nanoTime() - started) / 1_000_000L);
        int excluded = candidates.size() - eligible.size();
        jdbc.update("""
            UPDATE app.prediction_runs
            SET status='SUCCEEDED',finished_at=clock_timestamp(),elapsed_ms=?,
              total_sample_count=?,processed_count=?,excluded_count=?,error_summary=NULL
            WHERE id=? AND status='RUNNING'
            """, elapsed, candidates.size(), eligible.size(), excluded, context.id());
        audit(context.actorId(), context.id(), "PREDICTION_RUN_FACILITY_RISK", Map.of(
            "runNo", context.runNo(), "runType", "FACILITY_RISK",
            "totalFacilities", candidates.size(), "processedFacilities", eligible.size(),
            "excludedFacilities", excluded, "isSimulation", context.simulation(),
            "ruleVersionId", context.ruleVersionId()));
        if (!context.simulation()) {
            faultAlerts.refreshFacilityAlerts(context.id(), context.regionIds(), context.categoryId(),
                context.ruleVersionId(), context.ruleConfig());
        }
    }

    private void executeRegionForecast(RunContext context) {
        long started = System.nanoTime();
        int changed = jdbc.update("""
            UPDATE app.prediction_runs SET status='RUNNING',started_at=clock_timestamp()
            WHERE id=? AND status='QUEUED'
            """, context.id());
        if (changed != 1) throw new RunConflictException();

        LocalDate targetStart = currentPeriodStart(context.cutoff(), context.periodType());
        LocalDate targetEnd = shiftPeriod(targetStart, context.periodType(), 1);
        int historyPeriods = context.ruleConfig().path("forecast").path("historyPeriods").asInt(3);
        int historyCount = Math.max(historyPeriods + 3, 6);
        Map<Long,List<RegionForecastCalculator.PeriodData>> history =
            loadRegionPeriods(context, targetStart, historyCount);
        JsonNode forecastConfig = context.ruleConfig().path("forecast");

        int processed = 0;
        for (Long regionId : context.regionIds()) {
            List<RegionForecastCalculator.PeriodData> periods = history.getOrDefault(regionId, List.of());
            RegionForecastCalculator.Result result = regionForecastCalculator.calculate(
                periods, context.periodType(), targetStart, targetEnd, forecastConfig);
            insertRegionSnapshot(context, regionId, result);
            processed++;
        }

        long elapsed = Math.max(0L, (System.nanoTime() - started) / 1_000_000L);
        jdbc.update("""
            UPDATE app.prediction_runs
            SET status='SUCCEEDED',finished_at=clock_timestamp(),elapsed_ms=?,
              total_sample_count=?,processed_count=?,excluded_count=0,error_summary=NULL
            WHERE id=? AND status='RUNNING'
            """, elapsed, context.regionIds().size(), processed, context.id());
        audit(context.actorId(), context.id(), "PREDICTION_RUN_REGION_FORECAST", Map.of(
            "runNo", context.runNo(), "runType", "REGION_FORECAST",
            "totalRegions", context.regionIds().size(), "processedRegions", processed,
            "periodType", context.periodType(), "isSimulation", context.simulation(),
            "ruleVersionId", context.ruleVersionId()));
        if (!context.simulation()) {
            faultAlerts.refreshRegionAlerts(context.id(), context.regionIds(), context.categoryId(),
                context.ruleVersionId());
        }
    }

    private Map<Long,List<RegionForecastCalculator.PeriodData>> loadRegionPeriods(
        RunContext context, LocalDate targetStart, int historyCount) {
        Map<Long,List<RegionForecastCalculator.PeriodData>> result = new LinkedHashMap<>();
        for (Long regionId : context.regionIds()) result.put(regionId, new ArrayList<>());
        for (int offset = historyCount; offset >= 1; offset--) {
            LocalDate periodStart = shiftPeriod(targetStart, context.periodType(), -offset);
            LocalDate periodEnd = shiftPeriod(periodStart, context.periodType(), 1);
            Timestamp start = Timestamp.from(periodStart.atStartOfDay(zone).toInstant());
            Timestamp end = Timestamp.from(periodEnd.atStartOfDay(zone).toInstant());

            String eventSql = """
                SELECT region_id_snapshot,count(*) AS total
                FROM app.work_orders
                WHERE region_id_snapshot IN (%s) AND created_at>=? AND created_at<?
                  AND status<>'CANCELLED' %s %s
                GROUP BY region_id_snapshot
                """.formatted(placeholders(context.regionIds().size()),
                    context.simulation() ? "" : "AND is_demo=FALSE",
                    context.categoryId() == null ? "" : "AND facility_category_id=?");
            List<Object> eventArgs = new ArrayList<>(context.regionIds());
            eventArgs.add(start);
            eventArgs.add(end);
            if (context.categoryId() != null) eventArgs.add(context.categoryId());
            Map<Long,Long> events = new LinkedHashMap<>();
            jdbc.query(eventSql, rs -> {
                while (rs.next()) events.put(rs.getLong("region_id_snapshot"), rs.getLong("total"));
                return null;
            }, eventArgs.toArray());

            String facilitySql = """
                SELECT h.region_id,
                  count(*) AS active_count,
                  count(*) FILTER(WHERE l.verification='VERIFIED' AND l.point IS NOT NULL
                    AND l.region_id=h.region_id) AS verified_count
                FROM app.facilities f
                JOIN LATERAL (
                  SELECT fh.region_id,fh.snapshot
                  FROM app.facility_history fh
                  WHERE fh.facility_id=f.id AND fh.recorded_at<?
                  ORDER BY fh.version DESC LIMIT 1
                ) h ON TRUE
                LEFT JOIN LATERAL (
                  SELECT lh.region_id,lh.verification,lh.point
                  FROM app.facility_location_history lh
                  WHERE lh.facility_id=f.id AND lh.recorded_at<?
                  ORDER BY lh.recorded_at DESC,lh.id DESC LIMIT 1
                ) l ON TRUE
                WHERE h.region_id IN (%s) AND f.created_at<?
                  AND h.snapshot->>'status'='ACTIVE' %s %s
                GROUP BY h.region_id
                """.formatted(placeholders(context.regionIds().size()),
                    context.simulation() ? "" : "AND f.is_demo=FALSE",
                    context.categoryId() == null ? "" : "AND (h.snapshot->>'categoryId')::bigint=?");
            List<Object> facilityArgs = new ArrayList<>();
            facilityArgs.add(end);
            facilityArgs.add(end);
            facilityArgs.addAll(context.regionIds());
            facilityArgs.add(end);
            if (context.categoryId() != null) facilityArgs.add(context.categoryId());
            Map<Long,FacilityCounts> facilities = new LinkedHashMap<>();
            jdbc.query(facilitySql, rs -> {
                while (rs.next()) facilities.put(rs.getLong("region_id"),
                    new FacilityCounts(rs.getLong("active_count"),rs.getLong("verified_count")));
                return null;
            }, facilityArgs.toArray());

            for (Long regionId : context.regionIds()) {
                FacilityCounts counts = facilities.getOrDefault(regionId, new FacilityCounts(0,0));
                result.get(regionId).add(new RegionForecastCalculator.PeriodData(
                    periodStart, periodEnd, events.getOrDefault(regionId,0L),
                    counts.active(), counts.verified()));
            }
        }
        Map<Long,List<RegionForecastCalculator.PeriodData>> immutable = new LinkedHashMap<>();
        result.forEach((regionId,periods) -> immutable.put(regionId,List.copyOf(periods)));
        return immutable;
    }

    private LocalDate currentPeriodStart(Instant cutoff, String periodType) {
        LocalDate date = cutoff.atZone(zone).toLocalDate();
        return "WEEK".equals(periodType)
            ? date.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
            : YearMonth.from(date).atDay(1);
    }

    private LocalDate shiftPeriod(LocalDate start, String periodType, int amount) {
        return "WEEK".equals(periodType) ? start.plusWeeks(amount) : start.plusMonths(amount);
    }

    private void insertRegionSnapshot(RunContext context, long regionId, RegionForecastCalculator.Result result) {
        String missingArray = result.missingFeatures().isEmpty()
            ? "ARRAY[]::text[]" : "ARRAY[" + placeholders(result.missingFeatures().size()) + "]::text[]";
        String sql = """
            INSERT INTO app.prediction_snapshots(
              run_id,snapshot_type,target_region_id,facility_category_id,period_type,period_start,period_end,
              data_cutoff_at,sample_count,observation_days,features,feature_scores,weights,missing_features,
              risk_score,risk_level,data_quality_status,forecast_value,previous_period_value,mae,baseline_mae,
              actual_periods,forecast_details,rule_version_id,is_simulation
            )
            VALUES(?, 'REGION_FORECAST', ?, ?, ?, ?, ?, ?, ?, ?, ?::jsonb, '{}'::jsonb, '{}'::jsonb,
              %s, NULL, 'OBSERVING', ?, ?, ?, ?, ?, ?::jsonb, ?::jsonb, ?, ?)
            """.formatted(missingArray);
        List<Object> args = new ArrayList<>();
        args.add(context.id());
        args.add(regionId);
        args.add(context.categoryId());
        args.add(result.periodType());
        args.add(Date.valueOf(result.periodStart()));
        args.add(Date.valueOf(result.periodEnd()));
        args.add(Timestamp.from(context.cutoff()));
        args.add(Math.toIntExact(Math.min(Integer.MAX_VALUE,result.sampleCount())));
        args.add(result.observationDays());
        args.add(serialize(result.features()));
        args.addAll(result.missingFeatures());
        args.add(result.dataQualityStatus());
        args.add(result.forecastValue());
        args.add(result.previousPeriodValue());
        args.add(result.mae());
        args.add(result.baselineMae());
        args.add(serialize(result.actualPeriods()));
        args.add(serialize(result.forecastDetails()));
        args.add(context.ruleVersionId());
        args.add(context.simulation());
        jdbc.update(sql,args.toArray());
    }

    private List<FacilityRow> loadFacilities(RunContext context) {
        String sql = """
            SELECT f.id,h.region_id AS "regionId",
              (h.snapshot->>'categoryId')::bigint AS "categoryId",
              fc.code AS "categoryCode",
              NULLIF(h.snapshot->>'installedOn','')::date AS "installedOn",
              f.created_at AS "createdAt",h.snapshot->>'status' AS status,
              f.is_demo AS demo
            FROM app.facilities f
            JOIN LATERAL (
              SELECT fh.region_id,fh.snapshot,fh.recorded_at,fh.version
              FROM app.facility_history fh
              WHERE fh.facility_id=f.id AND fh.recorded_at<=?
              ORDER BY fh.version DESC LIMIT 1
            ) h ON TRUE
            JOIN app.facility_categories fc ON fc.id=(h.snapshot->>'categoryId')::bigint
            WHERE f.created_at<=? AND h.region_id IN (%s)
            """.formatted(placeholders(context.regionIds().size()));
        List<Object> args = new ArrayList<>();
        args.add(Timestamp.from(context.cutoff()));
        args.add(Timestamp.from(context.cutoff()));
        args.addAll(context.regionIds());
        if (context.categoryId() != null) {
            sql += " AND (h.snapshot->>'categoryId')::bigint=?";
            args.add(context.categoryId());
        }
        sql += " ORDER BY f.id";
        return jdbc.query(sql, (rs,row) -> mapFacility(rs), args.toArray());
    }

    private FacilityRow mapFacility(ResultSet rs) throws SQLException {
        Date installed = rs.getDate("installedOn");
        return new FacilityRow(rs.getLong("id"),rs.getLong("regionId"),rs.getLong("categoryId"),
            rs.getString("categoryCode"),installed == null ? null : installed.toLocalDate(),
            rs.getTimestamp("createdAt").toInstant(),rs.getString("status"),rs.getBoolean("demo"));
    }

    private Map<Long,List<FacilityRiskScorer.WorkOrderEvent>> loadEvents(
        List<Long> facilityIds, Instant start, Instant cutoff, boolean simulation) {
        Map<Long,List<FacilityRiskScorer.WorkOrderEvent>> result = new LinkedHashMap<>();
        for (List<Long> batch : batches(facilityIds)) {
            String sql = """
                SELECT facility_id,fault_category_id,created_at
                FROM app.work_orders
                WHERE facility_id IN (%s) AND created_at>=? AND created_at<?
                  AND status<>'CANCELLED' %s
                ORDER BY facility_id,created_at,id
                """.formatted(placeholders(batch.size()), simulation ? "" : "AND is_demo=FALSE");
            List<Object> args = new ArrayList<>(batch);
            args.add(Timestamp.from(start));
            args.add(Timestamp.from(cutoff));
            List<EventRow> rows = jdbc.query(sql, (rs,row) -> new EventRow(rs.getLong("facility_id"),
                new FacilityRiskScorer.WorkOrderEvent(rs.getTimestamp("created_at").toInstant(),
                    rs.getLong("fault_category_id"))), args.toArray());
            for (EventRow row : rows) result.computeIfAbsent(row.facilityId(), ignored -> new ArrayList<>()).add(row.event());
        }
        return result;
    }

    private Map<Long,FacilityRiskScorer.RepairMetrics> loadRepairMetrics(
        List<Long> facilityIds, Instant start, Instant cutoff, boolean simulation) {
        Map<Long,FacilityRiskScorer.RepairMetrics> result = new LinkedHashMap<>();
        for (List<Long> batch : batches(facilityIds)) {
            String sql = """
                SELECT w.facility_id,
                  count(DISTINCT CASE WHEN d.decision IN ('ACCEPT','REJECT') THEN rr.id END) AS "totalRounds",
                  count(DISTINCT CASE WHEN d.decision='REJECT' THEN rr.id END) AS "rejectedRounds",
                  count(DISTINCT CASE WHEN d.decision='REJECT' AND rr.status='REWORK_REQUIRED' THEN rr.id END) AS "reworkRounds"
                FROM app.work_orders w
                JOIN app.work_order_repair_rounds rr ON rr.work_order_id=w.id
                LEFT JOIN app.work_order_acceptance_decisions d
                  ON d.repair_round_id=rr.id AND d.decided_at<?
                WHERE w.facility_id IN (%s) AND w.created_at<?
                  AND rr.started_at>=? AND rr.started_at<?
                  AND rr.status<>'CANCELLED' AND w.status<>'CANCELLED' %s
                GROUP BY w.facility_id
                """.formatted(placeholders(batch.size()), simulation ? "" : "AND w.is_demo=FALSE");
            // Bind in SQL placeholder order: decision cutoff, facility IDs, work-order cutoff,
            // repair-round window start, repair-round window end.
            List<Object> args = new ArrayList<>();
            args.add(Timestamp.from(cutoff));
            args.addAll(batch);
            args.add(Timestamp.from(cutoff));
            args.add(Timestamp.from(start));
            args.add(Timestamp.from(cutoff));
            jdbc.query(sql, rs -> {
                while (rs.next()) result.put(rs.getLong("facility_id"),
                    new FacilityRiskScorer.RepairMetrics(rs.getLong("totalRounds"),
                        rs.getLong("rejectedRounds"),rs.getLong("reworkRounds")));
                return null;
            }, args.toArray());
        }
        return result;
    }

    private void insertSnapshot(RunContext context, FacilityRow facility, FacilityRiskScorer.Result result) {
        String missingArray = result.missingFeatures().isEmpty()
            ? "ARRAY[]::text[]" : "ARRAY[" + placeholders(result.missingFeatures().size()) + "]::text[]";
        String sql = """
            INSERT INTO app.prediction_snapshots(
              run_id,snapshot_type,target_facility_id,target_region_id,facility_category_id,
              period_type,period_start,period_end,data_cutoff_at,sample_count,observation_days,
              features,feature_scores,weights,missing_features,risk_score,risk_level,data_quality_status,
              rule_version_id,is_simulation
            )
            VALUES(?, 'FACILITY_RISK', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?::jsonb, ?::jsonb, ?::jsonb,
              %s, ?, ?, ?, ?, ?)
            """.formatted(missingArray);
        List<Object> args = new ArrayList<>();
        args.add(context.id());
        args.add(facility.id());
        args.add(facility.regionId());
        args.add(facility.categoryId());
        args.add(result.periodType());
        args.add(Date.valueOf(result.periodStart()));
        args.add(Date.valueOf(result.periodEnd()));
        args.add(Timestamp.from(context.cutoff()));
        args.add(Math.toIntExact(Math.min(Integer.MAX_VALUE, result.sampleCount())));
        args.add(result.observationDays());
        args.add(serialize(result.features()));
        args.add(serialize(result.featureScores()));
        args.add(serialize(result.appliedWeights()));
        args.addAll(result.missingFeatures());
        args.add(result.riskScore());
        args.add(result.riskLevel());
        args.add(result.dataQualityStatus());
        args.add(context.ruleVersionId());
        args.add(context.simulation());
        jdbc.update(sql, args.toArray());
    }

    private void markFailed(long runId, RuntimeException exception) {
        Throwable rootCause = exception;
        while (rootCause.getCause() != null && rootCause.getCause() != rootCause) rootCause = rootCause.getCause();
        String summary = rootCause.getClass().getSimpleName() + ": "
            + (rootCause.getMessage() == null ? exception.getClass().getSimpleName() : rootCause.getMessage());
        summary = summary.replaceAll("[\\r\\n\\t]+", " ").trim();
        if (summary.length() > 1900) summary = summary.substring(0, 1900);
        String failure = summary;
        transactions.execute(status -> {
            jdbc.update("""
                UPDATE app.prediction_runs
                SET status='RUNNING',started_at=COALESCE(started_at,clock_timestamp())
                WHERE id=? AND status='QUEUED'
                """, runId);
            jdbc.update("""
                UPDATE app.prediction_runs
                SET status='FAILED',finished_at=clock_timestamp(),elapsed_ms=COALESCE(elapsed_ms,0),
                    error_summary=?
                WHERE id=? AND status='RUNNING'
                """, failure, runId);
            return null;
        });
    }

    private ActiveRule activeRule() {
        return jdbc.query("""
            SELECT v.id,v.rule_config::text AS config
            FROM app.prediction_rule_activations a
            JOIN app.prediction_rule_versions v ON v.id=a.rule_version_id
            WHERE a.deactivated_at IS NULL
            """, rs -> {
                if (!rs.next()) throw new PredictionRuleService.RuleNotFoundException();
                try {
                    return new ActiveRule(rs.getLong("id"), json.readTree(rs.getString("config")));
                } catch (Exception ex) {
                    throw new IllegalStateException("The active prediction rule cannot be parsed.", ex);
                }
            });
    }

    private Map<String,Object> visibleRun(AppUserPrincipal actor, long runId) {
        List<Long> regions = readableRegions(actor);
        if (regions.isEmpty()) throw new RunNotFoundException();
        String array = "ARRAY[" + placeholders(regions.size()) + "]::bigint[]";
        List<Object> args = new ArrayList<>();
        args.add(runId);
        args.addAll(regions);
        return jdbc.query("""
            SELECT id,run_no AS "runNo",run_type AS "runType",run_source AS "runSource",
              scope_type AS "scopeType",scope_region_id AS "scopeRegionId",
              array_to_json(scope_region_ids)::text AS "scopeRegionIdsJson",
              scope_facility_category_id AS "scopeFacilityCategoryId",
              data_cutoff_at AS "dataCutoffAt",period_type AS "periodType",
              rule_version_id AS "ruleVersionId",is_simulation AS "isSimulation",status,
              total_sample_count AS "totalSampleCount",processed_count AS "processedCount",
              excluded_count AS "excludedCount",elapsed_ms AS "elapsedMs",error_summary AS "errorSummary",
              created_at AS "createdAt",started_at AS "startedAt",finished_at AS "finishedAt"
            FROM app.prediction_runs WHERE id=? AND scope_region_ids <@ %s
            """.formatted(array), rs -> {
                if (!rs.next()) throw new RunNotFoundException();
                return mapRun(rs);
            }, args.toArray());
    }

    private Map<String,Object> mapRun(ResultSet rs) throws SQLException {
        Map<String,Object> item = new LinkedHashMap<>();
        item.put("id",rs.getLong("id"));
        item.put("runNo",rs.getString("runNo"));
        item.put("runType",rs.getString("runType"));
        item.put("runSource",rs.getString("runSource"));
        item.put("scopeType",rs.getString("scopeType"));
        item.put("scopeRegionId",rs.getObject("scopeRegionId"));
        item.put("scopeRegionIds",readJson(rs.getString("scopeRegionIdsJson")));
        item.put("scopeFacilityCategoryId",rs.getObject("scopeFacilityCategoryId"));
        item.put("dataCutoffAt",instant(rs.getTimestamp("dataCutoffAt")));
        item.put("periodType",rs.getString("periodType"));
        item.put("ruleVersionId",rs.getLong("ruleVersionId"));
        item.put("isSimulation",rs.getBoolean("isSimulation"));
        item.put("status",rs.getString("status"));
        item.put("totalSampleCount",rs.getInt("totalSampleCount"));
        item.put("processedCount",rs.getInt("processedCount"));
        item.put("excludedCount",rs.getInt("excludedCount"));
        item.put("elapsedMs",rs.getObject("elapsedMs"));
        item.put("errorSummary",rs.getString("errorSummary"));
        item.put("createdAt",instant(rs.getTimestamp("createdAt")));
        item.put("startedAt",instant(rs.getTimestamp("startedAt")));
        item.put("finishedAt",instant(rs.getTimestamp("finishedAt")));
        return item;
    }

    private Map<String,Object> mapSnapshot(ResultSet rs) throws SQLException {
        Map<String,Object> item = new LinkedHashMap<>();
        item.put("id",rs.getLong("id"));
        item.put("snapshotType",rs.getString("snapshotType"));
        Object facilityId = rs.getObject("facilityId");
        Object regionId = rs.getObject("regionId");
        Object categoryId = rs.getObject("facilityCategoryId");
        item.put("facilityId",facilityId == null ? null : ((Number)facilityId).longValue());
        item.put("regionId",regionId == null ? null : ((Number)regionId).longValue());
        item.put("facilityCategoryId",categoryId == null ? null : ((Number)categoryId).longValue());
        item.put("periodType",rs.getString("periodType"));
        item.put("periodStart",rs.getDate("periodStart").toLocalDate().toString());
        item.put("periodEnd",rs.getDate("periodEnd").toLocalDate().toString());
        item.put("dataCutoffAt",instant(rs.getTimestamp("dataCutoffAt")));
        item.put("sampleCount",rs.getInt("sampleCount"));
        item.put("observationDays",rs.getInt("observationDays"));
        item.put("features",readJson(rs.getString("features")));
        item.put("featureScores",readJson(rs.getString("featureScores")));
        item.put("weights",readJson(rs.getString("weights")));
        java.sql.Array missing = rs.getArray("missingFeatures");
        item.put("missingFeatures",missing == null ? List.of() : List.of((String[])missing.getArray()));
        item.put("riskScore",rs.getBigDecimal("riskScore"));
        item.put("riskLevel",rs.getString("riskLevel"));
        item.put("dataQualityStatus",rs.getString("dataQualityStatus"));
        item.put("forecastValue",rs.getBigDecimal("forecastValue"));
        item.put("previousPeriodValue",rs.getBigDecimal("previousPeriodValue"));
        item.put("mae",rs.getBigDecimal("mae"));
        item.put("baselineMae",rs.getBigDecimal("baselineMae"));
        item.put("actualPeriods",readJson(rs.getString("actualPeriodsJson")));
        item.put("forecastDetails",readJson(rs.getString("forecastDetailsJson")));
        item.put("ruleVersionId",rs.getLong("ruleVersionId"));
        item.put("isSimulation",rs.getBoolean("isSimulation"));
        item.put("createdAt",instant(rs.getTimestamp("createdAt")));
        return item;
    }

    private Object readJson(String value) {
        try {
            return json.readValue(value, new TypeReference<Object>() {});
        } catch (Exception ex) {
            throw new IllegalStateException("Prediction history JSON could not be read.", ex);
        }
    }

    private void requireRunner(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN
            || !authorization.hasPermission(actor.id(), "PREDICTION_RUN")
            || !authorization.hasPermission(actor.id(), "PREDICTION_READ")) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Prediction run permission required.");
        }
    }

    private void requireReader(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN
            || !authorization.hasPermission(actor.id(), "PREDICTION_READ")) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Prediction read permission required.");
        }
    }

    private List<Long> runRegions(AppUserPrincipal actor) {
        List<Long> run = authorization.accessibleRegionIds(actor.id(), "PREDICTION_RUN");
        List<Long> read = authorization.accessibleRegionIds(actor.id(), "PREDICTION_READ");
        List<Long> result = new ArrayList<>(run);
        result.retainAll(read);
        return result.stream().sorted().toList();
    }

    private List<Long> readableRegions(AppUserPrincipal actor) {
        return authorization.accessibleRegionIds(actor.id(), "PREDICTION_READ");
    }

    private Instant databaseNow() {
        Timestamp now = jdbc.queryForObject("SELECT clock_timestamp()", Timestamp.class);
        return now.toInstant();
    }

    private Instant parseInstant(String value) {
        try {
            return Instant.parse(value.trim());
        } catch (Exception ex) {
            throw new IllegalArgumentException("dataCutoffAt must be an ISO-8601 instant.");
        }
    }

    private String upper(String value, List<String> allowed, String label) {
        String selected = value == null ? "" : value.trim().toUpperCase(Locale.ROOT);
        if (!allowed.contains(selected)) throw new IllegalArgumentException("Invalid prediction " + label + ".");
        return selected;
    }

    private String clientKey(String value) {
        if (value == null || !value.matches("[A-Za-z0-9._:-]{8,80}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private void lockIdempotency(String scope) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))", rs -> null, scope);
    }

    private void audit(long actorId, long runId, String actionCode, Map<String,Object> details) {
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES(?, ?, 'PREDICTION_RUN', ?, 'SUCCESS', ?::jsonb)
            """, actorId, actionCode, Long.toString(runId), serialize(details));
    }

    private String serialize(Object value) {
        try {
            return json.writeValueAsString(value);
        } catch (Exception ex) {
            throw new IllegalStateException("Prediction data could not be serialized.", ex);
        }
    }

    private String fingerprint(Object value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(
                value instanceof String text ? text.getBytes(java.nio.charset.StandardCharsets.UTF_8) : json.writeValueAsBytes(value)));
        } catch (Exception ex) {
            throw new IllegalStateException("Prediction request could not be fingerprinted.", ex);
        }
    }

    private String placeholders(int size) {
        if (size < 1) throw new IllegalArgumentException("At least one authorized region or facility is required.");
        return String.join(",", java.util.Collections.nCopies(size, "?"));
    }

    private List<List<Long>> batches(List<Long> values) {
        List<List<Long>> result = new ArrayList<>();
        for (int start = 0; start < values.size(); start += FACILITY_ID_BATCH_SIZE) {
            result.add(values.subList(start, Math.min(values.size(), start + FACILITY_ID_BATCH_SIZE)));
        }
        return result;
    }

    private String instant(Timestamp value) {
        return value == null ? null : value.toInstant().toString();
    }

    public record CreateRunRequest(String runType, String scopeType, Long regionId,
                                   Long facilityCategoryId, String dataCutoffAt, Boolean simulation) {}
    private record Reservation(long id, boolean created, RunContext context) {}
    private record ExistingRun(long id, String requestDigest) {}
    private record ActiveRule(long id, JsonNode config) {}
    private record RunContext(long id, String runNo, String runType, long actorId, List<Long> regionIds,
                              Long categoryId, Instant cutoff, String periodType,
                              long ruleVersionId, JsonNode ruleConfig, boolean simulation) {}
    private record FacilityRow(long id, long regionId, long categoryId, String categoryCode,
                               java.time.LocalDate installedOn, Instant createdAt, String status, boolean demo) {}
    private record EventRow(long facilityId, FacilityRiskScorer.WorkOrderEvent event) {}
    private record FacilityCounts(long active, long verified) {}

    public static class RunNotFoundException extends RuntimeException {}
    public static class RunConflictException extends RuntimeException {}
}
