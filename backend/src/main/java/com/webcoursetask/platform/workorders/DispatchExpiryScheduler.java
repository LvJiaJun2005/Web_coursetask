package com.webcoursetask.platform.workorders;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.notifications.NotificationService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

import java.sql.Timestamp;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Component
public class DispatchExpiryScheduler {
    private final JdbcTemplate jdbc;
    private final ObjectMapper json;
    private final NotificationService notifications;

    public DispatchExpiryScheduler(JdbcTemplate jdbc, ObjectMapper json, NotificationService notifications) {
        this.jdbc = jdbc;
        this.json = json;
        this.notifications = notifications;
    }

    private record DueAssignment(
        long workOrderId, long regionId, long rowVersion, String workOrderNo,
        long assignmentId, long dispatcherId, long technicianId, String assignmentMode,
        Instant responseDeadline
    ) {}

    @Scheduled(fixedDelayString = "${platform.dispatch.expiry-scan-ms:5000}")
    @Transactional
    public void expireDueAssignments() {
        List<DueAssignment> due = jdbc.query("""
            SELECT w.id,w.region_id_snapshot,w.row_version,w.work_order_no,
              a.id,a.assigned_by,a.assigned_to,a.assignment_mode,a.response_deadline
            FROM app.work_orders w
            JOIN app.work_order_assignments a ON a.work_order_id=w.id
            WHERE w.status='DISPATCHED' AND a.status='PENDING_RESPONSE'
              AND a.response_deadline IS NOT NULL AND a.response_deadline<=clock_timestamp()
            ORDER BY a.response_deadline,a.id
            LIMIT 50
            FOR UPDATE OF w SKIP LOCKED
            """, (rs, row) -> new DueAssignment(
                rs.getLong(1),rs.getLong(2),rs.getLong(3),rs.getString(4),
                rs.getLong(5),rs.getLong(6),rs.getLong(7),rs.getString(8),
                rs.getTimestamp(9).toInstant()
            ));

        for (DueAssignment item : due) expire(item);
    }

    private void expire(DueAssignment item) {
        Instant now = databaseNow();
        if (now.isBefore(item.responseDeadline())) return;
        String reason = "The technician did not respond before the dispatch deadline.";
        int expired = jdbc.update("""
            UPDATE app.work_order_assignments
            SET status='EXPIRED',resolved_at=?,resolution_reason=?
            WHERE id=? AND status='PENDING_RESPONSE' AND response_deadline<=?
            """, Timestamp.from(now),reason,item.assignmentId(),Timestamp.from(now));
        if (expired != 1) return;

        Map<String, Object> details = new LinkedHashMap<>();
        details.put("assignmentId",item.assignmentId());
        details.put("reason",reason);
        details.put("actorType","SYSTEM");
        jdbc.update("""
            INSERT INTO app.work_order_events(work_order_id,event_code,actor_id,details)
            VALUES (?,'ASSIGNMENT_EXPIRED',NULL,?::jsonb)
            """,item.workOrderId(),serialize(details));

        int changed = jdbc.update("""
            UPDATE app.work_orders
            SET status='PENDING_DISPATCH',current_technician_user_id=NULL,
              row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND status='DISPATCHED' AND current_technician_user_id=?
              AND row_version=?
            """,item.workOrderId(),item.technicianId(),item.rowVersion());
        if (changed != 1) throw new IllegalStateException("Expired dispatch no longer matches its locked work order.");

        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (NULL,'WORK_ORDER_ASSIGNMENT_EXPIRE','WORK_ORDER_ASSIGNMENT',?,'SUCCESS',?::jsonb || ?::jsonb)
            """,Long.toString(item.assignmentId()),serialize(Map.of(
                "workOrderId",item.workOrderId(),"reason",reason,"actorType","SYSTEM")), com.webcoursetask.platform.auth.AuthAuditService.context());

        notifications.notifyAssignmentOutcome(item.workOrderId(),item.assignmentId(),item.dispatcherId(),
            item.regionId(),"ASSIGNMENT_EXPIRED","维修派单已超时",
            "工单 " + item.workOrderNo() + " 的派单确认已超时，工单已退回待派发。");
        notifications.notifyUser(item.technicianId(),"ASSIGNMENT_EXPIRED","派单确认已超时",
            "工单 " + item.workOrderNo() + " 的确认期限已过，本次派单已结束。",
            "WORK_ORDER_ASSIGNMENT",item.assignmentId(),"assignment:"+item.assignmentId()+":expired:technician");

        if ("NORMAL".equals(item.assignmentMode())) {
            Long failures = jdbc.queryForObject("""
                SELECT count(*) FROM app.work_order_assignments
                WHERE work_order_id=? AND assignment_mode='NORMAL' AND status IN ('DECLINED','EXPIRED')
                """,Long.class,item.workOrderId());
            long count = failures == null ? 0 : failures;
            if (count >= 3)
                notifications.notifyFailureThreshold(item.workOrderId(),item.regionId(),item.workOrderNo(),count);
        }
    }

    private Instant databaseNow() {
        return jdbc.queryForObject("SELECT clock_timestamp()",Timestamp.class).toInstant();
    }

    private String serialize(Object value) {
        try { return json.writeValueAsString(value); }
        catch (Exception ex) { throw new IllegalArgumentException("Unable to serialize dispatch expiry event."); }
    }
}
