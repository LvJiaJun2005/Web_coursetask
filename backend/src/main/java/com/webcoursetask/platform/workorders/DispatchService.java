package com.webcoursetask.platform.workorders;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.security.MessageDigest;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Service
public class DispatchService {
    private static final Duration FORCED_RESPONSE_WINDOW = Duration.ofMinutes(15);

    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final ObjectMapper json;
    private final com.webcoursetask.platform.notifications.NotificationService notifications;

    public DispatchService(JdbcTemplate jdbc, RegionAuthorizationService authorization, ObjectMapper json,
        com.webcoursetask.platform.notifications.NotificationService notifications) {
        this.jdbc = jdbc;
        this.authorization = authorization;
        this.json = json;
        this.notifications = notifications;
    }

    public record CreateAssignmentRequest(
        Long technicianUserId,
        String assignmentMode,
        Instant responseDeadline,
        String note,
        String reason
    ) {}

    public record AssignmentResponseRequest(String decision, String reason) {}

    private record DispatchOrder(
        long id, String workOrderNo, long regionId, String status,
        Long technicianUserId, Long qualificationRequirementSetId, long rowVersion
    ) {}

    private record AssignmentRow(
        long id, long workOrderId, int assignmentNo, String assignmentMode,
        long assignedBy, long assignedTo, Instant responseDeadline, String status,
        Long respondedBy, String responseIdempotencyKey, String responseDigest,
        String requestDigest
    ) {}

    private record ExistingRequest(long id, long workOrderId, String digest, String status) {}

    @Transactional(readOnly = true)
    public Map<String, Object> dispatchCandidates(AppUserPrincipal actor, long workOrderId) {
        authorizeAdministrator(actor);
        DispatchOrder order = order(workOrderId, false);
        requireRegion(actor, order.regionId(), "WORK_ORDER_READ_SCOPED");
        requireRegion(actor, order.regionId(), "WORK_ORDER_DISPATCH");

        long normalFailures = normalFailureCount(workOrderId);
        List<Map<String, Object>> candidates = jdbc.queryForList("""
            SELECT u.id,
              u.username,
              u.display_name AS "displayName",
               (SELECT string_agg(DISTINCT t.name,'、' ORDER BY t.name) FROM app.technician_qualification_records q
                JOIN app.technician_qualifications t ON t.id=q.qualification_id
                JOIN app.active_region_ancestry a ON a.region_id=? AND a.ancestor_id=q.region_id
                WHERE q.technician_user_id=u.id AND q.status='VERIFIED' AND q.valid_from<=CURRENT_DATE
                  AND (q.valid_until IS NULL OR q.valid_until>=CURRENT_DATE)) AS "qualifications",
              (SELECT string_agg(t.name,'、' ORDER BY t.name)
               FROM app.fault_category_qualification_requirements r
               JOIN app.technician_qualifications t ON t.id=r.qualification_id
               WHERE r.set_id=? AND r.requirement_level='REQUIRED' AND NOT EXISTS(
                 SELECT 1 FROM app.technician_qualification_records q JOIN app.active_region_ancestry a
                 ON a.region_id=? AND a.ancestor_id=q.region_id
                 WHERE q.technician_user_id=u.id AND q.qualification_id=r.qualification_id
                   AND q.status='VERIFIED' AND q.valid_from<=CURRENT_DATE
                   AND (q.valid_until IS NULL OR q.valid_until>=CURRENT_DATE))) AS "missing",
              u.status,
              (SELECT count(*) FROM app.work_orders active_order
               WHERE active_order.current_technician_user_id=u.id
                 AND active_order.status IN ('DISPATCHED','IN_PROGRESS','REWORKING')) AS "activeTaskCount",
              CASE WHEN ?::bigint IS NULL THEN 'NOT_CONFIGURED'
                WHEN qualification.required_count=0 THEN 'NOT_REQUIRED'
                WHEN qualification.matched_required_count=qualification.required_count THEN 'MATCHED'
                ELSE 'MISSING' END AS "qualificationAssessment",
              qualification.required_count AS "requiredQualificationCount",
              qualification.matched_required_count AS "matchedRequiredQualificationCount",
              qualification.preferred_count AS "preferredQualificationCount",
              qualification.matched_preferred_count AS "matchedPreferredQualificationCount"
            FROM app.users u
            CROSS JOIN LATERAL(
              SELECT
                count(*) FILTER(WHERE r.requirement_level='REQUIRED') AS required_count,
                count(*) FILTER(WHERE r.requirement_level='REQUIRED' AND EXISTS(
                  SELECT 1 FROM app.technician_qualification_records q
                  JOIN app.active_region_ancestry a
                    ON a.region_id=? AND a.ancestor_id=q.region_id
                  WHERE q.technician_user_id=u.id AND q.qualification_id=r.qualification_id
                    AND q.status='VERIFIED' AND q.valid_from<=CURRENT_DATE
                    AND (q.valid_until IS NULL OR q.valid_until>=CURRENT_DATE)
                )) AS matched_required_count,
                count(*) FILTER(WHERE r.requirement_level='PREFERRED') AS preferred_count,
                count(*) FILTER(WHERE r.requirement_level='PREFERRED' AND EXISTS(
                  SELECT 1 FROM app.technician_qualification_records q
                  JOIN app.active_region_ancestry a
                    ON a.region_id=? AND a.ancestor_id=q.region_id
                  WHERE q.technician_user_id=u.id AND q.qualification_id=r.qualification_id
                    AND q.status='VERIFIED' AND q.valid_from<=CURRENT_DATE
                    AND (q.valid_until IS NULL OR q.valid_until>=CURRENT_DATE)
                )) AS matched_preferred_count
              FROM app.fault_category_qualification_requirements r
              WHERE r.set_id=?
            ) qualification
            WHERE u.role_code='TECHNICIAN' AND u.status='ACTIVE'
              AND EXISTS(
                SELECT 1 FROM app.user_region_memberships m
                JOIN app.active_region_ancestry a
                  ON a.region_id=? AND a.ancestor_id=m.region_id
                WHERE m.user_id=u.id AND m.membership_type='SERVICE_AREA'
              )
            ORDER BY (qualification.matched_required_count=qualification.required_count) DESC,
              "activeTaskCount",qualification.matched_preferred_count DESC,u.display_name,u.id
            """, order.regionId(),order.qualificationRequirementSetId(),order.regionId(),
            order.qualificationRequirementSetId(),order.regionId(),order.regionId(),
            order.qualificationRequirementSetId(),order.regionId());

        Map<String, Object> result = new LinkedHashMap<>();
        result.put("workOrderId", order.id());
        result.put("workOrderNo", order.workOrderNo());
        result.put("status", order.status());
        result.put("normalFailureCount", normalFailures);
        result.put("forceDispatchRecommended", normalFailures >= 3);
        result.put("qualificationAssessmentConfigured", order.qualificationRequirementSetId()!=null);
        result.put("qualificationRequirementSetId",order.qualificationRequirementSetId());
        result.put("requirements",jdbc.queryForList("""
            SELECT t.name,r.requirement_level AS level FROM app.fault_category_qualification_requirements r
            JOIN app.technician_qualifications t ON t.id=r.qualification_id
            WHERE r.set_id=? ORDER BY t.name
            """,order.qualificationRequirementSetId()));
        result.put("candidates", candidates);
        return result;
    }

    @Transactional(readOnly = true)
    public Map<String, Object> assignments(AppUserPrincipal actor, long workOrderId) {
        authorizeAdministrator(actor);
        DispatchOrder order = order(workOrderId, false);
        requireRegion(actor, order.regionId(), "WORK_ORDER_READ_SCOPED");
        requireRegion(actor, order.regionId(), "WORK_ORDER_DISPATCH");

        List<Map<String, Object>> items = jdbc.queryForList("""
            SELECT a.id,a.assignment_no AS "assignmentNo",a.assignment_mode AS "assignmentMode",
              a.status,a.assigned_at AS "assignedAt",a.response_deadline AS "responseDeadline",
              a.responded_at AS "respondedAt",a.response_reason AS "responseReason",
              a.resolved_at AS "resolvedAt",a.resolution_reason AS "resolutionReason",a.note,
              dispatcher.display_name AS "assignedByName",
              technician.display_name AS "assignedToName"
            FROM app.work_order_assignments a
            JOIN app.users dispatcher ON dispatcher.id=a.assigned_by
            JOIN app.users technician ON technician.id=a.assigned_to
            WHERE a.work_order_id=?
            ORDER BY a.assignment_no DESC
            """, workOrderId);

        long failures = normalFailureCount(workOrderId);
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("workOrderId", workOrderId);
        result.put("normalFailureCount", failures);
        result.put("forceDispatchRecommended", failures >= 3);
        result.put("items", items);
        return result;
    }

    @Transactional(readOnly = true)
    public List<Map<String, Object>> myAssignments(AppUserPrincipal actor) {
        authorizeTechnician(actor);
        return jdbc.queryForList("""
            SELECT a.id AS "assignmentId",a.work_order_id AS "workOrderId",
              a.assignment_no AS "assignmentNo",a.assignment_mode AS "assignmentMode",
              a.status AS "assignmentStatus",a.assigned_at AS "assignedAt",
              a.response_deadline AS "responseDeadline",a.note,
              w.work_order_no AS "workOrderNo",w.status AS "workOrderStatus",w.row_version AS "workOrderRowVersion",
              w.priority,w.event_description AS "eventDescription",
              (SELECT d.rejection_reason FROM app.work_order_acceptance_decisions d
               WHERE d.work_order_id=w.id AND d.rejection_reason IS NOT NULL ORDER BY d.id DESC LIMIT 1) AS "reworkReason",
              w.facility_no_snapshot AS "facilityNo",w.facility_name_snapshot AS "facilityName",
              w.region_name_snapshot AS "regionName"
            FROM app.work_order_assignments a
            JOIN app.work_orders w ON w.id=a.work_order_id
            WHERE a.assigned_to=? AND a.status IN ('PENDING_RESPONSE','ACCEPTED')
              AND w.current_technician_user_id=? AND w.status='DISPATCHED'
              AND EXISTS(
                SELECT 1 FROM app.user_region_memberships m
                JOIN app.active_region_ancestry r
                  ON r.region_id=w.region_id_snapshot AND r.ancestor_id=m.region_id
                WHERE m.user_id=? AND m.membership_type='SERVICE_AREA'
              )
            ORDER BY CASE a.status WHEN 'PENDING_RESPONSE' THEN 0 ELSE 1 END,
              CASE w.priority WHEN 'URGENT' THEN 0 WHEN 'HIGH' THEN 1 ELSE 2 END,
              a.assigned_at DESC,a.id DESC
            """, actor.id(), actor.id(), actor.id());
    }

    @Transactional
    public Map<String, Object> createAssignment(
        AppUserPrincipal actor, long workOrderId, String ifMatch,
        String idempotencyKey, CreateAssignmentRequest body
    ) {
        authorization.lockIdentityWrites();
        authorizeAdministrator(actor);
        if (body == null || body.technicianUserId() == null || body.technicianUserId() <= 0)
            throw new IllegalArgumentException("A technician must be selected.");

        String key = clientKey(idempotencyKey);
        String mode = assignmentMode(body.assignmentMode());
        String note = optional(body.note(), 1000);
        String reason = optional(body.reason(), 1000);
        long expectedVersion = version(ifMatch);
        // Fingerprint the client request, not the server-generated deadline.
        // A new digest version distinguishes explicit deadlines from implicit defaults.
        Instant requestedDeadline = body.responseDeadline();
        String digest = fingerprint(List.of("assignment-create-v2", workOrderId,
            expectedVersion, body.technicianUserId(), mode,
            requestedDeadline == null ? "" : requestedDeadline.toString(),
            note == null ? "" : note, reason == null ? "" : reason));

        lockIdempotency("work-order-assignment-create:" + actor.id() + ":" + key);
        ExistingRequest previous = findCreateByKey(actor.id(), key);
        if (previous != null) {
            if (previous.workOrderId() != workOrderId) throw new DispatchConflictException();
            DispatchOrder priorOrder = order(workOrderId, false);
            requireRegion(actor, priorOrder.regionId(), "WORK_ORDER_READ_SCOPED");
            requireRegion(actor, priorOrder.regionId(), "WORK_ORDER_DISPATCH");
            if (!previous.digest().equals(digest)) {
                // Legacy rows used the effective deadline in the digest. Reconstruct it
                // from the stored assignment only for an omitted forced deadline.
                Instant legacyDeadline = requestedDeadline;
                if ("FORCED".equals(mode) && legacyDeadline == null)
                    legacyDeadline = assignment(previous.id(), false).responseDeadline();
                String legacyDigest = fingerprint(List.of(workOrderId, expectedVersion,
                    body.technicianUserId(), mode,
                    legacyDeadline == null ? "" : legacyDeadline.toString(),
                    note == null ? "" : note, reason == null ? "" : reason));
                if (!previous.digest().equals(legacyDigest)) throw new DispatchConflictException();
            }
            return assignmentResult(previous.id(), priorOrder.rowVersion(), normalFailureCount(workOrderId));
        }

        DispatchOrder current = order(workOrderId, true);
        requireRegion(actor, current.regionId(), "WORK_ORDER_READ_SCOPED");
        requireRegion(actor, current.regionId(), "WORK_ORDER_DISPATCH");
        if (current.rowVersion() != expectedVersion
            || !List.of("PENDING_DISPATCH", "DISPATCHED", "REWORKING").contains(current.status()))
            throw new DispatchConflictException();
        requireTechnicianInRegion(body.technicianUserId(), current.regionId());
        requireTechnicianQualifications(body.technicianUserId(),current.regionId(),
            current.qualificationRequirementSetId());

        // Only new assignments need a future deadline. A legitimate replay can arrive
        // after the original deadline, including after the scheduler expires the task.
        Instant dbNow = databaseNow();
        Instant deadline = requestedDeadline;
        if ("FORCED".equals(mode) && deadline == null) deadline = dbNow.plus(FORCED_RESPONSE_WINDOW);
        if (deadline != null && !deadline.isAfter(dbNow))
            throw new IllegalArgumentException("The response deadline must be in the future.");

        AssignmentRow active = activeAssignment(workOrderId, true);
        if ("PENDING_DISPATCH".equals(current.status())) {
            if (active != null || current.technicianUserId() != null) throw new DispatchConflictException();
        } else if ("REWORKING".equals(current.status())) {
            // A rejected repair keeps its previous accepted assignment as history. Close that
            // assignment through the ordinary D4 revocation path before creating the next round.
            if (active == null || current.technicianUserId() == null
                || active.assignedTo() != current.technicianUserId()) throw new DispatchConflictException();
            if (reason == null)
                throw new IllegalArgumentException("A reason is required when dispatching a rework round.");
            jdbc.update("""
                UPDATE app.work_order_assignments
                SET status='REVOKED',resolved_by=?,resolved_at=?,resolution_reason=?
                WHERE id=? AND status IN ('PENDING_RESPONSE','ACCEPTED')
                """, actor.id(), Timestamp.from(dbNow), reason, active.id());
            event(workOrderId, "ASSIGNMENT_REVOKED", actor.id(), Map.of(
                "assignmentId", active.id(), "reason", reason, "reworkDispatch", true));
            audit(actor.id(), "WORK_ORDER_ASSIGNMENT_REVOKE", active.id(),
                Map.of("workOrderId", workOrderId, "reason", reason, "reworkDispatch", true));
        } else {
            if (active == null || current.technicianUserId() == null
                || active.assignedTo() != current.technicianUserId()) throw new DispatchConflictException();
            if (active.assignedTo() == body.technicianUserId())
                throw new DispatchBusinessRuleException("The selected technician is already the current assignee.");
            if (reason == null)
                throw new IllegalArgumentException("A reason is required when replacing an existing assignment.");
            jdbc.update("""
                UPDATE app.work_order_assignments
                SET status='REVOKED',resolved_by=?,resolved_at=?,resolution_reason=?
                WHERE id=? AND status IN ('PENDING_RESPONSE','ACCEPTED')
                """, actor.id(), Timestamp.from(dbNow), reason, active.id());
            event(workOrderId, "ASSIGNMENT_REVOKED", actor.id(), Map.of(
                "assignmentId", active.id(), "reason", reason, "replacementPending", true));
            audit(actor.id(), "WORK_ORDER_ASSIGNMENT_REVOKE", active.id(),
                Map.of("workOrderId", workOrderId, "reason", reason));
        }

        Integer nextNumber = jdbc.queryForObject("""
            SELECT COALESCE(max(assignment_no),0)+1
            FROM app.work_order_assignments WHERE work_order_id=?
            """, Integer.class, workOrderId);
        Long assignmentId = jdbc.queryForObject("""
            INSERT INTO app.work_order_assignments(
              work_order_id,assignment_no,assignment_mode,assigned_by,assigned_to,
              response_deadline,note,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?,?) RETURNING id
            """, Long.class, workOrderId, nextNumber, mode, actor.id(), body.technicianUserId(),
            deadline == null ? null : Timestamp.from(deadline), note, key, digest);

        Map<String, Object> eventDetails = new LinkedHashMap<>();
        eventDetails.put("assignmentId", assignmentId);
        eventDetails.put("assignmentNo", nextNumber);
        eventDetails.put("assignmentMode", mode);
        eventDetails.put("assignedToUserId", body.technicianUserId());
        eventDetails.put("responseDeadline", deadline == null ? null : deadline.toString());
        if (reason != null) eventDetails.put("reason", reason);
        if (note != null) eventDetails.put("note", note);
        event(workOrderId, "ASSIGNMENT_CREATED", actor.id(), eventDetails);

        int changed = jdbc.update("""
            UPDATE app.work_orders
            SET status='DISPATCHED',current_technician_user_id=?,
              row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND row_version=?
            """, body.technicianUserId(), workOrderId, expectedVersion);
        if (changed != 1) throw new DispatchConflictException();

        audit(actor.id(), "WORK_ORDER_ASSIGNMENT_CREATE", assignmentId, Map.of(
            "workOrderId", workOrderId, "assignmentMode", mode,
            "assignedToUserId", body.technicianUserId(), "reason", java.util.Objects.toString(reason,""),
            "fromStatus",current.status(),"toStatus","DISPATCHED","responseDeadline", deadline == null ? "" : deadline.toString()));
        notifications.notifyAssignmentCreated(body.technicianUserId(), assignmentId, current.workOrderNo(),
            mode, deadline == null ? null : deadline.toString());
        return assignmentResult(assignmentId, expectedVersion + 1, normalFailureCount(workOrderId));
    }

    @Transactional
    public Map<String, Object> respond(
        AppUserPrincipal actor, long expectedWorkOrderId, long assignmentId,
        String idempotencyKey, AssignmentResponseRequest body
    ) {
        authorization.lockIdentityWrites();
        authorizeTechnician(actor);
        if (body == null) throw new IllegalArgumentException("A response decision is required.");

        String decision = body.decision() == null ? "" : body.decision().trim().toUpperCase();
        if (!List.of("ACCEPT", "DECLINE").contains(decision))
            throw new IllegalArgumentException("Decision must be ACCEPT or DECLINE.");
        String reason = optional(body.reason(), 1000);
        if ("DECLINE".equals(decision) && reason == null)
            throw new IllegalArgumentException("A refusal reason is required.");

        String key = clientKey(idempotencyKey);
        String digest = fingerprint(List.of(assignmentId, decision, reason == null ? "" : reason));
        lockIdempotency("work-order-assignment-response:" + actor.id() + ":" + key);
        ExistingRequest previous = findResponseByKey(actor.id(), key);
        if (previous != null) {
            if (previous.id() != assignmentId || !previous.digest().equals(digest))
                throw new DispatchConflictException();
            if (previous.workOrderId() != expectedWorkOrderId) throw new DispatchNotFoundException();
            DispatchOrder previousOrder = order(previous.workOrderId(), false);
            requireAssignedTechnicianInRegion(actor.id(), previousOrder.regionId());
            return assignmentResult(assignmentId, null, normalFailureCount(previous.workOrderId()));
        }

        long workOrderId = assignmentWorkOrderId(assignmentId);
        if (workOrderId != expectedWorkOrderId) throw new DispatchNotFoundException();
        DispatchOrder order = order(workOrderId, true);
        AssignmentRow assignment = assignment(assignmentId, true);
        if (assignment.assignedTo() != actor.id()) throw new DispatchConflictException();
        // Authorization must also be rechecked for historical and expired assignments.
        // A previously assigned technician loses access when their service-area membership ends.
        requireAssignedTechnicianInRegion(actor.id(), order.regionId());
        if ("EXPIRED".equals(assignment.status())) {
            Map<String, Object> expired = assignmentResult(assignmentId, order.rowVersion(),
                normalFailureCount(workOrderId));
            expired.put("status", "EXPIRED");
            return expired;
        }
        if (order.technicianUserId() == null || order.technicianUserId() != actor.id()
            || !"DISPATCHED".equals(order.status()) || !"PENDING_RESPONSE".equals(assignment.status()))
            throw new DispatchConflictException();

        Instant dbNow = databaseNow();
        if (assignment.responseDeadline() != null && !dbNow.isBefore(assignment.responseDeadline())) {
            String timeoutReason = "The technician response deadline elapsed before a response was received.";
            jdbc.update("""
                UPDATE app.work_order_assignments
                SET status='EXPIRED',resolved_at=?,resolution_reason=?
                WHERE id=? AND status='PENDING_RESPONSE'
                """, Timestamp.from(dbNow), timeoutReason, assignmentId);
            event(workOrderId, "ASSIGNMENT_EXPIRED", null, Map.of(
                "assignmentId", assignmentId, "reason", timeoutReason, "actorType", "SYSTEM"));
            int changed = jdbc.update("""
                UPDATE app.work_orders SET status='PENDING_DISPATCH',current_technician_user_id=NULL,
                  row_version=row_version+1,updated_at=clock_timestamp()
                WHERE id=? AND row_version=?
                """, workOrderId, order.rowVersion());
            if (changed != 1) throw new DispatchConflictException();
            auditSystem("WORK_ORDER_ASSIGNMENT_EXPIRE", assignmentId,
                Map.of("workOrderId", workOrderId, "reason", timeoutReason));
            String expiryMessage = "工单 " + order.workOrderNo() + " 的派单确认已超时，工单已退回待派发。";
            notifications.notifyAssignmentOutcome(workOrderId, assignmentId, assignment.assignedBy(),
                order.regionId(), "ASSIGNMENT_EXPIRED", "维修派单已超时", expiryMessage);
            notifications.notifyUser(assignment.assignedTo(),"ASSIGNMENT_EXPIRED","派单确认已超时",
                "工单 " + order.workOrderNo() + " 的确认期限已过，本次派单已结束。请留意后续派单。",
                "WORK_ORDER_ASSIGNMENT",assignmentId,"assignment:"+assignmentId+":expired:technician");
            long failuresAfterExpiry = normalFailureCount(workOrderId);
            if ("NORMAL".equals(assignment.assignmentMode()) && failuresAfterExpiry >= 3)
                notifications.notifyFailureThreshold(workOrderId, order.regionId(), order.workOrderNo(), failuresAfterExpiry);
            Map<String, Object> expired = assignmentResult(assignmentId, order.rowVersion() + 1,
                failuresAfterExpiry);
            expired.put("status", "EXPIRED");
            return expired;
        }

        if ("ACCEPT".equals(decision)) {
            jdbc.update("""
                UPDATE app.work_order_assignments
                SET status='ACCEPTED',responded_by=?,responded_at=?,
                  response_idempotency_key=?,response_digest=?
                WHERE id=? AND status='PENDING_RESPONSE'
                """, actor.id(), Timestamp.from(dbNow), key, digest, assignmentId);
            event(workOrderId, "ASSIGNMENT_ACCEPTED", actor.id(), Map.of(
                "assignmentId", assignmentId, "decision", decision));
            audit(actor.id(), "WORK_ORDER_ASSIGNMENT_ACCEPT", assignmentId,
                Map.of("workOrderId", workOrderId));
            notifications.notifyAssignmentOutcome(workOrderId, assignmentId, assignment.assignedBy(),
                order.regionId(), "ASSIGNMENT_ACCEPTED", "维修人员已接收派单",
                "工单 " + order.workOrderNo() + " 已由维修人员确认接收。");
        } else {
            jdbc.update("""
                UPDATE app.work_order_assignments
                SET status='DECLINED',responded_by=?,responded_at=?,response_reason=?,
                  response_idempotency_key=?,response_digest=?,
                  resolved_by=?,resolved_at=?,resolution_reason=?
                WHERE id=? AND status='PENDING_RESPONSE'
                """, actor.id(), Timestamp.from(dbNow), reason, key, digest,
                actor.id(), Timestamp.from(dbNow), reason, assignmentId);
            event(workOrderId, "ASSIGNMENT_DECLINED", actor.id(), Map.of(
                "assignmentId", assignmentId, "decision", decision, "reason", reason));
            int changed = jdbc.update("""
                UPDATE app.work_orders SET status='PENDING_DISPATCH',current_technician_user_id=NULL,
                  row_version=row_version+1,updated_at=clock_timestamp()
                WHERE id=? AND row_version=?
                """, workOrderId, order.rowVersion());
            if (changed != 1) throw new DispatchConflictException();
            audit(actor.id(), "WORK_ORDER_ASSIGNMENT_DECLINE", assignmentId,
                Map.of("workOrderId", workOrderId, "reason", reason));
            notifications.notifyAssignmentOutcome(workOrderId, assignmentId, assignment.assignedBy(),
                order.regionId(), "ASSIGNMENT_DECLINED", "维修人员拒绝了派单",
                "工单 " + order.workOrderNo() + " 的派单已被拒绝。原因：" + reason);
            long failuresAfterDecline = normalFailureCount(workOrderId);
            if ("NORMAL".equals(assignment.assignmentMode()) && failuresAfterDecline >= 3)
                notifications.notifyFailureThreshold(workOrderId, order.regionId(), order.workOrderNo(), failuresAfterDecline);
        }
        return assignmentResult(assignmentId, "DECLINE".equals(decision) ? order.rowVersion() + 1 : order.rowVersion(),
            normalFailureCount(workOrderId));
    }

    private void authorizeAdministrator(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN || !authorization.hasPermission(actor.id(), "WORK_ORDER_DISPATCH"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Work-order dispatch permission required.");
    }

    private void authorizeTechnician(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() != RoleCode.TECHNICIAN || !hasRolePermission("TECHNICIAN", "REPAIR_CURRENT_ASSIGNMENT"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Technician assignment permission required.");
    }

    private boolean hasRolePermission(String role, String permission) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)
            """, rs -> rs.next() && rs.getBoolean(1), role, permission));
    }

    private void requireRegion(AppUserPrincipal actor, long regionId, String permission) {
        if (!authorization.canAccessRegion(actor.id(), regionId, permission))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private boolean technicianInRegion(long technicianId, long regionId) {
        Boolean valid = jdbc.query("""
            SELECT EXISTS(
              SELECT 1 FROM app.users u
              JOIN app.user_region_memberships m
                ON m.user_id=u.id AND m.membership_type='SERVICE_AREA'
              JOIN app.active_region_ancestry a
                ON a.region_id=? AND a.ancestor_id=m.region_id
              WHERE u.id=? AND u.role_code='TECHNICIAN' AND u.status='ACTIVE'
            )
            """, rs -> rs.next() && rs.getBoolean(1), regionId, technicianId);
        return Boolean.TRUE.equals(valid);
    }

    // Candidate validation is a business-rule failure; an existing assignment whose
    // service-area access has since been revoked is a stale state and must conflict.
    private void requireTechnicianInRegion(long technicianId, long regionId) {
        if (!technicianInRegion(technicianId, regionId)) throw new DispatchBusinessRuleException(
            "The selected account is not an active technician for this work-order region.");
    }

    private void requireAssignedTechnicianInRegion(long technicianId, long regionId) {
        if (!technicianInRegion(technicianId, regionId)) throw new DispatchConflictException();
    }

    private void requireTechnicianQualifications(long technicianId,long regionId,Long requirementSetId) {
        if(requirementSetId==null)return;
        Boolean missing=jdbc.query("""
            SELECT EXISTS(
              SELECT 1 FROM app.fault_category_qualification_requirements r
              WHERE r.set_id=? AND r.requirement_level='REQUIRED'
                AND NOT EXISTS(
                  SELECT 1 FROM app.technician_qualification_records q
                  JOIN app.active_region_ancestry a
                    ON a.region_id=? AND a.ancestor_id=q.region_id
                  WHERE q.technician_user_id=? AND q.qualification_id=r.qualification_id
                    AND q.status='VERIFIED' AND q.valid_from<=CURRENT_DATE
                    AND (q.valid_until IS NULL OR q.valid_until>=CURRENT_DATE)
                )
            )
            """,rs->rs.next()&&rs.getBoolean(1),requirementSetId,regionId,technicianId);
        if(Boolean.TRUE.equals(missing))throw new DispatchBusinessRuleException(
            "The selected technician does not hold every currently valid required qualification for this work order.");
    }

    private DispatchOrder order(long id, boolean lock) {
        String sql = """
            SELECT id,work_order_no,region_id_snapshot,status,current_technician_user_id,
              qualification_requirement_set_id,row_version
            FROM app.work_orders WHERE id=?
            """ + (lock ? " FOR UPDATE" : "");
        return jdbc.query(sql, rs -> {
            if (!rs.next()) throw new DispatchNotFoundException();
            long technician = rs.getLong(5);
            Long technicianId = rs.wasNull() ? null : technician;
            long set = rs.getLong(6);
            Long setId = rs.wasNull() ? null : set;
            return new DispatchOrder(rs.getLong(1),rs.getString(2),rs.getLong(3),
                rs.getString(4),technicianId,setId,rs.getLong(7));
        }, id);
    }

    private AssignmentRow activeAssignment(long workOrderId, boolean lock) {
        String sql = """
            SELECT id,work_order_id,assignment_no,assignment_mode,assigned_by,assigned_to,
              response_deadline,status,responded_by,response_idempotency_key,response_digest,request_digest
            FROM app.work_order_assignments
            WHERE work_order_id=? AND status IN ('PENDING_RESPONSE','ACCEPTED')
            ORDER BY assignment_no DESC LIMIT 1
            """ + (lock ? " FOR UPDATE" : "");
        return jdbc.query(sql, rs -> rs.next() ? mapAssignment(rs) : null, workOrderId);
    }

    private AssignmentRow assignment(long id, boolean lock) {
        String sql = """
            SELECT id,work_order_id,assignment_no,assignment_mode,assigned_by,assigned_to,
              response_deadline,status,responded_by,response_idempotency_key,response_digest,request_digest
            FROM app.work_order_assignments WHERE id=?
            """ + (lock ? " FOR UPDATE" : "");
        return jdbc.query(sql, rs -> {
            if (!rs.next()) throw new DispatchNotFoundException();
            return mapAssignment(rs);
        }, id);
    }

    private AssignmentRow mapAssignment(java.sql.ResultSet rs) throws java.sql.SQLException {
        Timestamp deadline = rs.getTimestamp(7);
        long responder = rs.getLong(9);
        Long respondedBy = rs.wasNull() ? null : responder;
        return new AssignmentRow(rs.getLong(1),rs.getLong(2),rs.getInt(3),rs.getString(4),
            rs.getLong(5),rs.getLong(6),deadline == null ? null : deadline.toInstant(),
            rs.getString(8),respondedBy,rs.getString(10),rs.getString(11),rs.getString(12));
    }

    private long assignmentWorkOrderId(long assignmentId) {
        Long id = jdbc.query("""
            SELECT work_order_id FROM app.work_order_assignments WHERE id=?
            """, rs -> rs.next() ? rs.getLong(1) : null, assignmentId);
        if (id == null) throw new DispatchNotFoundException();
        return id;
    }

    private ExistingRequest findCreateByKey(long actorId, String key) {
        return jdbc.query("""
            SELECT id,work_order_id,request_digest,status FROM app.work_order_assignments
            WHERE assigned_by=? AND idempotency_key=?
            """, rs -> rs.next() ? new ExistingRequest(rs.getLong(1),rs.getLong(2),rs.getString(3),rs.getString(4)) : null,
            actorId, key);
    }

    private ExistingRequest findResponseByKey(long actorId, String key) {
        return jdbc.query("""
            SELECT id,work_order_id,response_digest,status FROM app.work_order_assignments
            WHERE responded_by=? AND response_idempotency_key=?
            """, rs -> rs.next() ? new ExistingRequest(rs.getLong(1),rs.getLong(2),rs.getString(3),rs.getString(4)) : null,
            actorId, key);
    }

    private Map<String, Object> assignmentResult(long assignmentId, Long rowVersion, long failures) {
        Map<String, Object> result = jdbc.query("""
            SELECT a.id,a.work_order_id,a.assignment_no,a.assignment_mode,a.status,
              a.assigned_to,a.response_deadline,a.responded_at,a.response_reason,
              w.work_order_no,w.status AS work_order_status
            FROM app.work_order_assignments a
            JOIN app.work_orders w ON w.id=a.work_order_id
            WHERE a.id=?
            """, rs -> {
                if (!rs.next()) throw new DispatchNotFoundException();
                Map<String, Object> value = new LinkedHashMap<>();
                value.put("id",rs.getLong(1));
                value.put("workOrderId",rs.getLong(2));
                value.put("assignmentNo",rs.getInt(3));
                value.put("assignmentMode",rs.getString(4));
                value.put("status",rs.getString(5));
                value.put("technicianUserId",rs.getLong(6));
                Timestamp deadline = rs.getTimestamp(7);
                Timestamp responded = rs.getTimestamp(8);
                value.put("responseDeadline",deadline == null ? null : deadline.toInstant().toString());
                value.put("respondedAt",responded == null ? null : responded.toInstant().toString());
                value.put("responseReason",rs.getString(9));
                value.put("workOrderNo",rs.getString(10));
                value.put("workOrderStatus",rs.getString(11));
                return value;
            }, assignmentId);
        result.put("normalFailureCount",failures);
        result.put("forceDispatchRecommended",failures>=3);
        if (rowVersion != null) result.put("rowVersion",rowVersion);
        return result;
    }

    private long normalFailureCount(long workOrderId) {
        Long count = jdbc.queryForObject("""
            SELECT count(*) FROM app.work_order_assignments
            WHERE work_order_id=? AND assignment_mode='NORMAL'
              AND status IN ('DECLINED','EXPIRED')
            """, Long.class, workOrderId);
        return count == null ? 0 : count;
    }

    private Instant databaseNow() {
        Timestamp now = jdbc.queryForObject("SELECT clock_timestamp()", Timestamp.class);
        return now.toInstant();
    }

    private void lockIdempotency(String scope) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))", rs -> null, scope);
    }

    private void event(long workOrderId, String code, Long actorId, Map<String, Object> details) {
        jdbc.update("""
            INSERT INTO app.work_order_events(work_order_id,event_code,actor_id,details)
            VALUES (?,?,?,?::jsonb)
            """, workOrderId, code, actorId, serialize(details));
    }

    private void audit(long actorId, String action, long resourceId, Map<String, Object> details) {
        auditNullable(actorId, action, resourceId, details);
    }

    private void auditSystem(String action, long resourceId, Map<String, Object> details) {
        auditNullable(null, action, resourceId, details);
    }

    private void auditNullable(Long actorId, String action, long resourceId, Map<String, Object> details) {
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,?,'WORK_ORDER_ASSIGNMENT',?,'SUCCESS',?::jsonb || ?::jsonb)
            """, actorId, action, Long.toString(resourceId), serialize(details), com.webcoursetask.platform.auth.AuthAuditService.context());
    }

    private String assignmentMode(String value) {
        String mode = value == null ? "" : value.trim().toUpperCase();
        if (!List.of("NORMAL","FORCED").contains(mode))
            throw new IllegalArgumentException("Assignment mode must be NORMAL or FORCED.");
        return mode;
    }

    private String clientKey(String value) {
        if (value == null || !value.matches("[A-Za-z0-9._:-]{8,64}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private long version(String value) {
        if (value == null || value.isBlank()) throw new DispatchPreconditionException();
        if (!value.matches("\\\"[0-9]{1,18}\\\""))
            throw new IllegalArgumentException("A strong numeric If-Match is required.");
        return Long.parseLong(value.substring(1,value.length()-1));
    }

    private String required(String value, int max) {
        if (value == null || value.isBlank() || value.trim().length()>max
            || value.chars().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("Required text is invalid.");
        return value.trim();
    }

    private String optional(String value, int max) {
        return value == null || value.isBlank() ? null : required(value,max);
    }

    private String fingerprint(Object value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(json.writeValueAsBytes(value)));
        } catch (Exception ex) {
            throw new IllegalStateException("Unable to fingerprint dispatch request.",ex);
        }
    }

    private String serialize(Object value) {
        try { return json.writeValueAsString(value); }
        catch (Exception ex) { throw new IllegalArgumentException("Unable to serialize dispatch history."); }
    }

    public static class DispatchNotFoundException extends RuntimeException {}
    public static class DispatchPreconditionException extends RuntimeException {}
    public static class DispatchConflictException extends RuntimeException {}
    public static class DispatchBusinessRuleException extends RuntimeException {
        public DispatchBusinessRuleException(String message) { super(message); }
    }
}
