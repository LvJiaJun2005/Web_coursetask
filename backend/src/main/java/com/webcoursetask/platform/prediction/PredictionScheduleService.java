package com.webcoursetask.platform.prediction;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.EventListener;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.scheduling.support.CronExpression;
import org.springframework.stereotype.Service;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import java.sql.Date;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.util.ArrayList;
import java.util.List;

@Service
@ConditionalOnProperty(prefix = "prediction.scheduler", name = "enabled", havingValue = "true", matchIfMissing = true)
public class PredictionScheduleService {
    private static final Logger log = LoggerFactory.getLogger(PredictionScheduleService.class);
    private static final String SCHEDULER_LOCK = "D7_PREDICTION_SCHEDULER_POLL";

    private final JdbcTemplate jdbc;
    private final PredictionRunService runs;
    private final TransactionTemplate transactions;
    private final Duration catchUpWindow;
    private final Duration staleRunTimeout;

    public PredictionScheduleService(JdbcTemplate jdbc, PredictionRunService runs,
        PlatformTransactionManager transactionManager,
        @Value("${prediction.scheduler.catch-up-window:PT24H}") Duration catchUpWindow,
        @Value("${prediction.scheduler.stale-run-timeout:PT15M}") Duration staleRunTimeout) {
        this.jdbc = jdbc;
        this.runs = runs;
        this.transactions = new TransactionTemplate(transactionManager);
        this.catchUpWindow = catchUpWindow;
        this.staleRunTimeout = staleRunTimeout;
    }

    @EventListener(ApplicationReadyEvent.class)
    public void onApplicationReady() {
        pollSafely();
    }

    @Scheduled(fixedDelayString = "${prediction.scheduler.poll-interval-ms:30000}")
    public void pollScheduledWork() {
        pollSafely();
    }

    void pollSafely() {
        try {
            runs.failStaleRunningRuns(staleRunTimeout);
            runs.recoverQueuedRuns();

            List<Long> launchIds = transactions.execute(status -> {
                Boolean acquired = jdbc.queryForObject(
                    "SELECT pg_try_advisory_xact_lock(hashtextextended(?,0))",
                    Boolean.class, SCHEDULER_LOCK);
                if (!Boolean.TRUE.equals(acquired)) return List.of();

                ensureDueExecutions();
                reconcileRunningExecutions();
                return dispatchDueExecutions();
            });
            if (launchIds != null) {
                launchIds.forEach(runs::submitQueuedRun);
            }
        } catch (RuntimeException ex) {
            log.error("D7 prediction scheduler poll failed; durable execution records remain available for the next poll.", ex);
        }
    }

    private void ensureDueExecutions() {
        List<ScheduleDefinition> schedules = jdbc.query("""
            SELECT schedule_code,cron_expression,time_zone,max_attempts,retry_delay_seconds
            FROM app.prediction_schedules
            WHERE enabled=TRUE
            ORDER BY schedule_code
            """, (rs, row) -> new ScheduleDefinition(
                rs.getString("schedule_code"),
                rs.getString("cron_expression"),
                rs.getString("time_zone"),
                rs.getInt("max_attempts"),
                rs.getInt("retry_delay_seconds")));

        Instant now = Instant.now();
        for (ScheduleDefinition schedule : schedules) {
            ZoneId zone;
            try {
                zone = ZoneId.of(schedule.timeZone());
            } catch (RuntimeException ex) {
                log.error("Prediction schedule {} has an invalid time zone: {}",
                    schedule.scheduleCode(), schedule.timeZone(), ex);
                continue;
            }
            ZonedDateTime localNow = now.atZone(zone);
            ZonedDateTime due;
            try {
                due = latestDueOccurrence(schedule.cronExpression(), zone, localNow, catchUpWindow);
            } catch (RuntimeException ex) {
                log.error("Prediction schedule {} has an invalid cron expression: {}",
                    schedule.scheduleCode(), schedule.cronExpression(), ex);
                continue;
            }
            if (due == null) continue;

            jdbc.update("""
                INSERT INTO app.prediction_schedule_executions(
                  schedule_code,scheduled_for,status,attempt_count,max_attempts,
                  retry_delay_seconds,next_attempt_at
                )
                VALUES(?,?,'PENDING',0,?,?,?)
                ON CONFLICT(schedule_code,scheduled_for) DO NOTHING
                """, schedule.scheduleCode(), Date.valueOf(due.toLocalDate()),
                schedule.maxAttempts(), schedule.retryDelaySeconds(),
                Timestamp.from(due.toInstant()));
        }
    }

    static ZonedDateTime latestDueOccurrence(
        String expression, ZoneId zone, ZonedDateTime now, Duration catchUpWindow) {
        CronExpression cron = CronExpression.parse(expression);
        ZonedDateTime lower = now.minus(catchUpWindow);
        ZonedDateTime currentOrNext = cron.next(now.minusSeconds(1));
        if (currentOrNext != null && !currentOrNext.isAfter(now)
            && !currentOrNext.isBefore(lower)) {
            return currentOrNext.withZoneSameInstant(zone);
        }
        ZonedDateTime candidate = cron.next(lower.minusSeconds(1));
        if (candidate == null || candidate.isAfter(now) || candidate.isBefore(lower)) {
            return null;
        }
        return candidate.withZoneSameInstant(zone);
    }

    private void reconcileRunningExecutions() {
        List<RunningExecution> running = jdbc.query("""
            SELECT e.id,e.attempt_count,e.max_attempts,e.retry_delay_seconds,
              r.status AS run_status,r.error_summary
            FROM app.prediction_schedule_executions e
            LEFT JOIN app.prediction_runs r ON r.id=e.current_run_id
            WHERE e.status='RUNNING'
            ORDER BY e.id
            """, (rs, row) -> new RunningExecution(
                rs.getLong("id"), rs.getInt("attempt_count"), rs.getInt("max_attempts"),
                rs.getInt("retry_delay_seconds"), rs.getString("run_status"),
                rs.getString("error_summary")));

        for (RunningExecution execution : running) {
            if ("SUCCEEDED".equals(execution.runStatus())) {
                jdbc.update("""
                    UPDATE app.prediction_schedule_executions
                    SET status='SUCCEEDED',next_attempt_at=NULL,last_error=NULL,
                        updated_at=clock_timestamp(),finished_at=clock_timestamp()
                    WHERE id=? AND status='RUNNING'
                    """, execution.id());
            } else if ("FAILED".equals(execution.runStatus()) || execution.runStatus() == null) {
                String reason = execution.errorSummary() == null
                    ? "Scheduled prediction run is missing or failed." : execution.errorSummary();
                if (execution.attemptCount() < execution.maxAttempts()) {
                    jdbc.update("""
                        UPDATE app.prediction_schedule_executions
                        SET status='PENDING',current_run_id=NULL,
                            next_attempt_at=clock_timestamp()+(retry_delay_seconds * interval '1 second'),
                            last_error=?,updated_at=clock_timestamp(),finished_at=NULL
                        WHERE id=? AND status='RUNNING'
                        """, shorten(reason), execution.id());
                } else {
                    jdbc.update("""
                        UPDATE app.prediction_schedule_executions
                        SET status='FAILED',next_attempt_at=NULL,last_error=?,
                            updated_at=clock_timestamp(),finished_at=clock_timestamp()
                        WHERE id=? AND status='RUNNING'
                        """, shorten(reason), execution.id());
                }
            }
        }
    }

    private List<Long> dispatchDueExecutions() {
        List<DueExecution> due = jdbc.query("""
            SELECT e.id,e.schedule_code,e.scheduled_for,e.attempt_count,e.max_attempts
            FROM app.prediction_schedule_executions e
            JOIN app.prediction_schedules s ON s.schedule_code=e.schedule_code AND s.enabled=TRUE
            WHERE e.status='PENDING' AND e.next_attempt_at<=clock_timestamp()
            ORDER BY e.next_attempt_at,e.id
            LIMIT 8
            FOR UPDATE OF e SKIP LOCKED
            """, (rs, row) -> new DueExecution(
                rs.getLong("id"), rs.getString("schedule_code"),
                rs.getDate("scheduled_for").toLocalDate(),
                rs.getInt("attempt_count"), rs.getInt("max_attempts")));

        List<Long> launchIds = new ArrayList<>();
        for (DueExecution execution : due) {
            int attemptNo = execution.attemptCount() + 1;
            try {
                long runId = runs.reserveScheduledRun(
                    execution.scheduleCode(), execution.scheduledFor(), attemptNo);
                jdbc.update("""
                    INSERT INTO app.prediction_schedule_attempts(execution_id,attempt_no,run_id)
                    VALUES(?,?,?)
                    """, execution.id(), attemptNo, runId);
                int changed = jdbc.update("""
                    UPDATE app.prediction_schedule_executions
                    SET status='RUNNING',attempt_count=?,current_run_id=?,
                        next_attempt_at=NULL,last_error=NULL,updated_at=clock_timestamp()
                    WHERE id=? AND status='PENDING'
                    """, attemptNo, runId, execution.id());
                if (changed != 1) throw new IllegalStateException("Scheduled execution claim was lost.");
                launchIds.add(runId);
            } catch (PredictionRunService.ActiveScopeBusyException ex) {
                jdbc.update("""
                    UPDATE app.prediction_schedule_executions
                    SET next_attempt_at=clock_timestamp()+interval '5 minutes',
                        last_error=?,updated_at=clock_timestamp()
                    WHERE id=? AND status='PENDING'
                    """, shorten(ex.getMessage()), execution.id());
            } catch (PredictionRunService.NoActiveRegionsException ex) {
                jdbc.update("""
                    UPDATE app.prediction_schedule_executions
                    SET status='SKIPPED',next_attempt_at=NULL,last_error=?,
                        updated_at=clock_timestamp(),finished_at=clock_timestamp()
                    WHERE id=? AND status='PENDING'
                    """, shorten(ex.getMessage()), execution.id());
            } catch (PredictionRuleService.RuleNotFoundException ex) {
                jdbc.update("""
                    UPDATE app.prediction_schedule_executions
                    SET status='FAILED',next_attempt_at=NULL,last_error=?,
                        updated_at=clock_timestamp(),finished_at=clock_timestamp()
                    WHERE id=? AND status='PENDING'
                    """, "No active prediction rule is configured.", execution.id());
            } catch (PredictionRuleValidator.InvalidRuleException ex) {
                jdbc.update("""
                    UPDATE app.prediction_schedule_executions
                    SET status='FAILED',next_attempt_at=NULL,last_error=?,
                        updated_at=clock_timestamp(),finished_at=clock_timestamp()
                    WHERE id=? AND status='PENDING'
                    """, shorten(ex.getMessage()), execution.id());
            }
            catch (IllegalArgumentException ex) {
                jdbc.update("""
                    UPDATE app.prediction_schedule_executions
                    SET status='FAILED',next_attempt_at=NULL,last_error=?,
                        updated_at=clock_timestamp(),finished_at=clock_timestamp()
                    WHERE id=? AND status='PENDING'
                    """, shorten(ex.getMessage()), execution.id());
            }
        }
        return launchIds;
    }

    private String shorten(String value) {
        String safe = value == null ? "Unknown scheduler error."
            : value.replaceAll("[\\r\\n\\t]+", " ").trim();
        return safe.length() > 1900 ? safe.substring(0, 1900) : safe;
    }

    private record ScheduleDefinition(
        String scheduleCode, String cronExpression, String timeZone,
        int maxAttempts, int retryDelaySeconds) {}

    private record RunningExecution(
        long id, int attemptCount, int maxAttempts, int retryDelaySeconds,
        String runStatus, String errorSummary) {}

    private record DueExecution(
        long id, String scheduleCode, java.time.LocalDate scheduledFor,
        int attemptCount, int maxAttempts) {}
}
