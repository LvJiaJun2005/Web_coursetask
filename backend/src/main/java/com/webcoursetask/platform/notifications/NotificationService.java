package com.webcoursetask.platform.notifications;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.sql.Timestamp;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Service
public class NotificationService {
    private static final Logger LOG=LoggerFactory.getLogger(NotificationService.class);
    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;

    public NotificationService(JdbcTemplate jdbc, RegionAuthorizationService authorization) {
        this.jdbc = jdbc;
        this.authorization = authorization;
    }

    public void notifyUser(long recipientId, String code, String title, String message,
        String resourceType, long resourceId, String deduplicationKey) {
        Boolean active = jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.users WHERE id=? AND status='ACTIVE')
            """, rs -> rs.next() && rs.getBoolean(1), recipientId);
        if (!Boolean.TRUE.equals(active)) return;
        jdbc.update("""
            INSERT INTO app.user_notifications(
              recipient_user_id,category_code,notification_code,title,message,
              resource_type,resource_id,deduplication_key
            ) VALUES (?,'WORK_ORDER_PROGRESS',?,?,?,?,?,?)
            ON CONFLICT(recipient_user_id,deduplication_key) DO NOTHING
            """, recipientId, code, title, message, resourceType, resourceId, deduplicationKey);
    }

    public void notifySystemUser(long recipientId, String code, String title, String message,
        long alertId, String deduplicationKey) {
        Boolean active = jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.users WHERE id=? AND status='ACTIVE')
            """, rs -> rs.next() && rs.getBoolean(1), recipientId);
        if (!Boolean.TRUE.equals(active)) return;
        jdbc.update("""
            INSERT INTO app.user_notifications(
              recipient_user_id,category_code,notification_code,title,message,
              resource_type,resource_id,deduplication_key
            ) VALUES (?,'SYSTEM',?,?,?,'FAULT_ALERT',?,?)
            ON CONFLICT(recipient_user_id,deduplication_key) DO NOTHING
            """, recipientId, code, title, message, alertId, deduplicationKey);
    }

    public void notifyAlertAdmins(long regionId, String code, String title, String message,
        long alertId, String deduplicationPrefix) {
        List<Long> recipients = jdbc.query("""
            SELECT DISTINCT p.user_id
            FROM app.effective_region_permissions p
            JOIN app.active_region_ancestry a
              ON p.region_id IS NULL OR p.region_id=a.ancestor_id
            JOIN app.users u ON u.id=p.user_id AND u.status='ACTIVE'
            WHERE p.permission_code='ALERT_READ' AND a.region_id=?
            ORDER BY p.user_id
            """, (rs, row) -> rs.getLong(1), regionId);
        for (Long recipient : recipients) {
            notifySystemUser(recipient, code, title, message, alertId,
                deduplicationPrefix + ":admin:" + recipient);
        }
    }

    public void notifyAssignmentCreated(long technicianId, long assignmentId, String workOrderNo,
        String assignmentMode, String responseDeadline) {
        String mode = "FORCED".equals(assignmentMode) ? "强制派单" : "普通派单";
        String deadline = responseDeadline == null ? "未设置截止时间" : "请在 " + responseDeadline + " 前确认";
        notifyUser(technicianId, "ASSIGNMENT_CREATED", "收到新的维修派单",
            "工单 " + workOrderNo + " 已指派给你（" + mode + "）。" + deadline + "。请及时接收或拒绝。",
            "WORK_ORDER_ASSIGNMENT", assignmentId, "assignment:" + assignmentId + ":created");
    }

    public void notifyAssignmentOutcome(long workOrderId, long assignmentId, long dispatcherId,
        long regionId, String code, String title, String message) {
        Boolean dispatcherAlreadyInAdminScope = jdbc.query("""
            SELECT EXISTS(
              SELECT 1 FROM app.effective_region_permissions p
              JOIN app.active_region_ancestry a
                ON p.region_id IS NULL OR p.region_id=a.ancestor_id
              WHERE p.user_id=? AND p.permission_code='WORK_ORDER_DISPATCH' AND a.region_id=?
            )
            """, rs -> rs.next() && rs.getBoolean(1), dispatcherId, regionId);
        if (!Boolean.TRUE.equals(dispatcherAlreadyInAdminScope))
            notifyUser(dispatcherId, code, title, message, "WORK_ORDER_ASSIGNMENT",
                assignmentId, "assignment:" + assignmentId + ":" + code + ":dispatcher");
        notifyDispatchAdmins(regionId, code, title, message, "WORK_ORDER_ASSIGNMENT",
            assignmentId, "assignment:" + assignmentId + ":" + code);
    }

    public void notifyFailureThreshold(long workOrderId, long regionId, String workOrderNo, long failures) {
        String title = "普通派单连续失败，需要管理员关注";
        String message = "工单 " + workOrderNo + " 的普通派单已失败 " + failures
            + " 次。请评估是否采用强制派单；系统不会自动强制指派。";
        notifyDispatchAdmins(regionId, "DISPATCH_FAILURE_THRESHOLD", title, message,
            "WORK_ORDER", workOrderId, "work-order:" + workOrderId + ":normal-failure-threshold:3");
    }

    public void notifyDispatchAdmins(long regionId, String code, String title, String message,
        String resourceType, long resourceId, String deduplicationPrefix) {
        boolean traceD5="WORK_ORDER_REWORK_REQUIRED".equals(code)||"ACCEPTANCE_COMPLETED".equals(code);
        long started=System.nanoTime();
        if(traceD5)LOG.info("D5_TIMING service=NotificationService stage=dispatch-start regionId={} code={}",regionId,code);
        List<Long> recipients = jdbc.query("""
            SELECT DISTINCT p.user_id
            FROM app.effective_region_permissions p
            JOIN app.active_region_ancestry a
              ON p.region_id IS NULL OR p.region_id=a.ancestor_id
            JOIN app.users u ON u.id=p.user_id AND u.status='ACTIVE'
            WHERE p.permission_code='WORK_ORDER_DISPATCH' AND a.region_id=?
            ORDER BY p.user_id
            """, (rs, row) -> rs.getLong(1), regionId);
        if(traceD5)LOG.info("D5_TIMING service=NotificationService stage=dispatch-recipients regionId={} count={} elapsedMs={}",regionId,recipients.size(),(System.nanoTime()-started)/1_000_000L);
        for (Long recipient : recipients) {
            long recipientStarted=System.nanoTime();
            notifyUser(recipient, code, title, message, resourceType, resourceId,
                deduplicationPrefix + ":admin:" + recipient);
            if(traceD5)LOG.info("D5_TIMING service=NotificationService stage=dispatch-recipient regionId={} recipientId={} elapsedMs={}",regionId,recipient,(System.nanoTime()-recipientStarted)/1_000_000L);
        }
        if(traceD5)LOG.info("D5_TIMING service=NotificationService stage=dispatch-complete regionId={} elapsedMs={}",regionId,(System.nanoTime()-started)/1_000_000L);
    }

    @Transactional(readOnly = true)
    public Map<String, Object> list(AppUserPrincipal actor, boolean unreadOnly, int page, int size) {
        return list(actor, unreadOnly, page, size, "", "");
    }

    @Transactional(readOnly=true)
    public Map<String, Object> list(AppUserPrincipal actor, boolean unreadOnly, int page, int size, String search, String category) {
        authorizeReader(actor);
        if (page < 1 || page > 1000000 || size < 1 || size > 100) throw new IllegalArgumentException("Invalid notification page.");
        int offset = (page - 1) * size;
        StringBuilder filter = new StringBuilder(" WHERE n.recipient_user_id=? ");
        var args = new java.util.ArrayList<Object>();
        args.add(actor.id());
        if (unreadOnly) filter.append(" AND n.read_at IS NULL ");
        if (!search.isBlank()) {
            filter.append(" AND strpos(lower(concat_ws(' ',n.title,n.message,n.resource_id)),lower(?))>0 ");
            args.add(search.strip());
        }
        if (!category.isBlank()) {
            filter.append("""
                AND CASE
                  WHEN n.notification_code='FAULT_REPORT_CREATED' THEN '故障上报'
                  WHEN ?='CAMPUS_USER' THEN '处理结果'
                  WHEN ?='ACCEPTOR' AND n.notification_code IN ('ACCEPTANCE_ASSIGNED','REPAIR_SUBMITTED') THEN '验收任务'
                  WHEN n.notification_code LIKE 'FAULT_ALERT%' THEN '风险预警'
                  WHEN n.notification_code ~ 'ACCEPTANCE|REWORK|TERMINATION' THEN '验收与返修'
                  ELSE '派单与维修' END = ?
                """);
            args.add(actor.roleCode().name());
            args.add(actor.roleCode().name());
            args.add(category);
        }
        Long total = jdbc.queryForObject("SELECT count(*) FROM app.user_notifications n"+filter, Long.class, args.toArray());
        args.add(size);
        args.add(offset);
        List<Map<String, Object>> items = jdbc.query("""
            SELECT id,category_code,notification_code,title,message,resource_type,resource_id,created_at,read_at,
              CASE WHEN n.resource_type='WORK_ORDER_ASSIGNMENT' THEN
                (SELECT work_order_id FROM app.work_order_assignments WHERE id=n.resource_id)
                WHEN n.resource_type='WORK_ORDER' THEN n.resource_id END AS target_order,
              CASE WHEN n.resource_type='WORK_ORDER' THEN
                (SELECT min(r.id) FROM app.work_order_report_links l JOIN app.fault_reports r ON r.id=l.report_id
                 WHERE l.work_order_id=n.resource_id AND l.status='ACTIVE' AND r.reporter_user_id=n.recipient_user_id)
              END AS own_report
            FROM app.user_notifications n
            """ + filter + " ORDER BY created_at DESC,id DESC LIMIT ? OFFSET ?", (rs, row) -> {
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("id", rs.getLong("id"));
                item.put("categoryCode", rs.getString("category_code"));
                item.put("notificationCode", rs.getString("notification_code"));
                item.put("title", rs.getString("title"));
                item.put("message", rs.getString("message"));
                item.put("resourceType", rs.getString("resource_type"));
                item.put("orderId",rs.getObject("target_order"));
                item.put("reportId",rs.getObject("own_report"));
                item.put("resourceId", rs.getLong("resource_id"));
                Timestamp created = rs.getTimestamp("created_at");
                Timestamp read = rs.getTimestamp("read_at");
                item.put("createdAt", created.toInstant().toString());
                item.put("readAt", read == null ? null : read.toInstant().toString());
                return item;
            }, args.toArray());
        Long unread = jdbc.queryForObject("""
            SELECT count(*) FROM app.user_notifications
            WHERE recipient_user_id=? AND read_at IS NULL
            """, Long.class, actor.id());
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("items", items);
        result.put("total", total);
        result.put("unreadCount", unread == null ? 0 : unread);
        result.put("page", page);
        result.put("size", size);
        return result;
    }

    @Transactional
    public Map<String, Object> markRead(AppUserPrincipal actor, long notificationId) {
        authorizeReader(actor);
        int changed = jdbc.update("""
            UPDATE app.user_notifications SET read_at=clock_timestamp()
            WHERE id=? AND recipient_user_id=? AND read_at IS NULL
            """, notificationId, actor.id());
        Map<String, Object> item = jdbc.query("""
            SELECT id,category_code,notification_code,title,message,resource_type,resource_id,created_at,read_at
            FROM app.user_notifications WHERE id=? AND recipient_user_id=?
            """, rs -> {
                if (!rs.next()) throw new NotificationNotFoundException();
                Map<String, Object> value = new LinkedHashMap<>();
                value.put("id", rs.getLong("id"));
                value.put("categoryCode", rs.getString("category_code"));
                value.put("notificationCode", rs.getString("notification_code"));
                value.put("title", rs.getString("title"));
                value.put("message", rs.getString("message"));
                value.put("resourceType", rs.getString("resource_type"));
                value.put("resourceId", rs.getLong("resource_id"));
                value.put("createdAt", rs.getTimestamp("created_at").toInstant().toString());
                Timestamp read = rs.getTimestamp("read_at");
                value.put("readAt", read == null ? null : read.toInstant().toString());
                return value;
            }, notificationId, actor.id());
        item.put("changed", changed == 1);
        return item;
    }

    private void authorizeReader(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (!Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions
             WHERE role_code=? AND permission_code='NOTIFICATION_READ')
            """, rs -> rs.next() && rs.getBoolean(1), actor.roleCode().name()))) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Notification read permission required.");
        }
    }

    public static class NotificationNotFoundException extends RuntimeException {}
}
