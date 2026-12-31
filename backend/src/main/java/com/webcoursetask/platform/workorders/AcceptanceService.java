package com.webcoursetask.platform.workorders;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.webcoursetask.platform.notifications.NotificationService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.security.MessageDigest;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Service
public class AcceptanceService {
    private static final Logger LOG=LoggerFactory.getLogger(AcceptanceService.class);
    private static void d5Timing(long started,String stage,long workOrderId) {
        LOG.info("D5_TIMING service=AcceptanceService stage={} workOrderId={} elapsedMs={}",stage,workOrderId,(System.nanoTime()-started)/1_000_000L);
    }
    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final NotificationService notifications;
    private final ObjectMapper json;

    public AcceptanceService(JdbcTemplate jdbc,RegionAuthorizationService authorization,
        NotificationService notifications,ObjectMapper json) {
        this.jdbc=jdbc;this.authorization=authorization;this.notifications=notifications;this.json=json;
    }

    public record AcceptanceCheckItem(String itemCode,String result,String note) {}
    public record DecisionRequest(String decision,String opinion,String rejectionReason,
        List<AcceptanceCheckItem> checks) {}
    public record AssignAcceptorRequest(Long acceptanceUserId,String reason) {}
    public record TerminationRequestBody(String reason,String evidenceDescription) {}
    public record TerminationDecisionRequest(String decision,String reason) {}

    private record WorkOrder(long id,String workOrderNo,long regionId,String status,long rowVersion,
        long technicianId,long originalAcceptorId) {}
    private record ActiveAssignment(long id,int assignmentNo,long acceptorId,long assignedBy,String status) {}
    private record LatestRound(long id,int roundNo,long technicianId,String status,long rowVersion) {}

    @Transactional(readOnly=true)
    public List<Map<String,Object>> personalHistory(AppUserPrincipal actor) {
        authorizeAcceptor(actor);
        return jdbc.queryForList("""
            SELECT h.id,w.work_order_no AS number,w.facility_name_snapshot AS facility,w.event_description AS description,w.facility_no_snapshot AS "facilityNo",h.rejection_reason AS "rejectionReason",h.repair_round_id AS "roundId",
                w.region_name_snapshot AS region,h.decided_at AS happened,h.opinion AS note,h.decision AS outcome
            FROM app.work_order_acceptance_decisions h JOIN app.work_orders w ON w.id=h.work_order_id
            WHERE h.acceptor_user_id=? AND EXISTS (
              SELECT 1 FROM app.user_region_memberships m JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
              WHERE m.user_id=? AND m.membership_type='SERVICE_AREA' AND a.region_id=w.region_id_snapshot)
            ORDER BY h.decided_at DESC,h.id DESC
            """, actor.id(),actor.id());
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> pending(AppUserPrincipal actor) {
        authorizeAcceptor(actor);
        return jdbc.query("""
            SELECT w.id AS "workOrderId",w.work_order_no AS "workOrderNo",
              w.facility_no_snapshot AS "facilityNo",w.facility_name_snapshot AS "facilityName",
              w.region_name_snapshot AS "regionName",w.priority,w.status,w.row_version AS "rowVersion",
              w.event_description AS "eventDescription",a.id AS "acceptanceAssignmentId",
              r.id AS "repairRoundId",r.round_no AS "roundNo",r.submitted_at AS "submittedAt",
              s.diagnosis,s.action_taken AS "actionTaken",s.result_summary AS "resultSummary",
              technician.display_name AS "technicianName"
            FROM app.work_orders w
            JOIN app.work_order_acceptance_current c
              ON c.work_order_id=w.id AND c.status='ACTIVE'
            JOIN app.work_order_acceptance_assignments a
              ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
                AND a.acceptor_user_id=?
            JOIN LATERAL (
              SELECT rr.* FROM app.work_order_repair_rounds rr
              WHERE rr.work_order_id=w.id ORDER BY rr.round_no DESC,rr.id DESC LIMIT 1
            ) r ON r.status='SUBMITTED'
            JOIN app.work_order_repair_submissions s ON s.repair_round_id=r.id
            JOIN app.users technician ON technician.id=r.technician_user_id
            WHERE w.status='PENDING_ACCEPTANCE'
              AND EXISTS(SELECT 1 FROM app.user_region_memberships m
                JOIN app.active_region_ancestry ar ON ar.ancestor_id=m.region_id
                WHERE m.user_id=? AND m.membership_type='SERVICE_AREA'
                  AND ar.region_id=w.region_id_snapshot)
            ORDER BY CASE w.priority WHEN 'URGENT' THEN 0 WHEN 'HIGH' THEN 1 ELSE 2 END,
              r.submitted_at,w.id
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("workOrderNo",rs.getString("workOrderNo"));
                item.put("facilityNo",rs.getString("facilityNo"));
                item.put("facilityName",rs.getString("facilityName"));
                item.put("regionName",rs.getString("regionName"));
                item.put("priority",rs.getString("priority"));
                item.put("status",rs.getString("status"));
                item.put("rowVersion",rs.getLong("rowVersion"));
                item.put("eventDescription",rs.getString("eventDescription"));
                item.put("acceptanceAssignmentId",rs.getLong("acceptanceAssignmentId"));
                item.put("repairRoundId",rs.getLong("repairRoundId"));
                item.put("roundNo",rs.getInt("roundNo"));
                item.put("submittedAt",rs.getTimestamp("submittedAt").toInstant().toString());
                item.put("diagnosis",rs.getString("diagnosis"));
                item.put("actionTaken",rs.getString("actionTaken"));
                item.put("resultSummary",rs.getString("resultSummary"));
                item.put("technicianName",rs.getString("technicianName"));
                return item;
            },actor.id(),actor.id());
    }

    @Transactional(readOnly=true)
    public Map<String,Object> detail(AppUserPrincipal actor,long workOrderId) {
        authorization.assertCurrentActor(actor);
        WorkOrder order=order(workOrderId,false);
        if(actor.roleCode()==RoleCode.ACCEPTOR) {
            authorizeAcceptor(actor);
            requireCurrentAcceptor(actor,order);
        } else {
            requireAdministrator(actor,order.regionId());
        }
        Map<String,Object> result=new LinkedHashMap<>();
        result.put("workOrderId",order.id());
        result.put("workOrderNo",order.workOrderNo());
        result.put("regionId",order.regionId());
        result.put("status",order.status());
        result.put("rowVersion",order.rowVersion());
        result.put("technicianId",order.technicianId()==0?null:order.technicianId());
        result.put("originalAcceptorId",order.originalAcceptorId());
        result.put("activeAssignment",activeAssignmentView(workOrderId));
        result.put("latestRound",latestRoundView(workOrderId));
        result.put("checkItems",checkItems());
        result.put("decisions",decisionHistoryInternal(workOrderId));
        return result;
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> assignmentHistory(AppUserPrincipal actor,long workOrderId) {
        WorkOrder order=order(workOrderId,false);
        requireAcceptanceManager(actor,order.regionId());
        return jdbc.query("""
            SELECT a.id,a.assignment_no AS "assignmentNo",a.acceptor_user_id AS "acceptorUserId",
              acceptor.display_name AS "acceptorName",a.assigned_by AS "assignedBy",
              assigner.display_name AS "assignedByName",a.assigned_at AS "assignedAt",
              a.reason,
              CASE WHEN c.assignment_id=a.id THEN c.status
                   WHEN replacement.id IS NOT NULL THEN 'REPLACED'
                   WHEN resolved.id IS NOT NULL THEN 'RESOLVED'
                   WHEN cancelled.id IS NOT NULL THEN 'CANCELLED'
                   ELSE 'INACTIVE' END AS status,
              COALESCE(
                CASE WHEN c.assignment_id=a.id AND c.status IN ('RESOLVED','CANCELLED')
                  THEN c.updated_by END,
                replacement.assigned_by,resolved.acceptor_user_id,cancelled.decided_by
              ) AS "endedBy",
              ender.display_name AS "endedByName",
              COALESCE(
                CASE WHEN c.assignment_id=a.id AND c.status IN ('RESOLVED','CANCELLED') THEN c.updated_at END,
                replacement.assigned_at,resolved.decided_at,cancelled.decided_at
              ) AS "endedAt",
              COALESCE(replacement.reason,resolved.opinion,cancelled.decision_reason) AS "endReason"
            FROM app.work_order_acceptance_assignments a
            JOIN app.users acceptor ON acceptor.id=a.acceptor_user_id
            JOIN app.users assigner ON assigner.id=a.assigned_by
            LEFT JOIN app.work_order_acceptance_current c ON c.work_order_id=a.work_order_id
            LEFT JOIN LATERAL (
              SELECT n.id,n.assigned_by,n.assigned_at,n.reason
              FROM app.work_order_acceptance_assignments n
              WHERE n.work_order_id=a.work_order_id AND n.supersedes_assignment_id=a.id
              ORDER BY n.assignment_no LIMIT 1
            ) replacement ON TRUE
            LEFT JOIN LATERAL (
              SELECT d.id,d.acceptor_user_id,d.decided_at,d.opinion
              FROM app.work_order_acceptance_decisions d
              WHERE d.acceptance_assignment_id=a.id AND d.decision='ACCEPT'
              ORDER BY d.id DESC LIMIT 1
            ) resolved ON TRUE
            LEFT JOIN LATERAL (
              SELECT t.id,t.decided_by,t.decided_at,t.decision_reason
              FROM app.work_order_termination_requests t
              JOIN app.work_order_events e ON e.work_order_id=t.work_order_id
              WHERE t.work_order_id=a.work_order_id AND t.status='APPROVED'
                AND e.event_code='WORK_ORDER_TERMINATION_APPROVED'
                AND e.details->>'acceptanceAssignmentId'=a.id::text
              ORDER BY t.decided_at DESC LIMIT 1
            ) cancelled ON TRUE
            LEFT JOIN app.users ender ON ender.id=COALESCE(
              CASE WHEN c.assignment_id=a.id AND c.status IN ('RESOLVED','CANCELLED')
                THEN c.updated_by END,
              replacement.assigned_by,resolved.acceptor_user_id,cancelled.decided_by)
            WHERE a.work_order_id=? ORDER BY a.assignment_no,a.id
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("assignmentNo",rs.getInt("assignmentNo"));
                item.put("acceptorUserId",rs.getLong("acceptorUserId"));item.put("acceptorName",rs.getString("acceptorName"));
                item.put("assignedBy",rs.getLong("assignedBy"));item.put("assignedByName",rs.getString("assignedByName"));
                item.put("assignedAt",rs.getTimestamp("assignedAt").toInstant().toString());
                item.put("reason",rs.getString("reason"));item.put("status",rs.getString("status"));
                item.put("endedBy",rs.getObject("endedBy"));item.put("endedByName",rs.getString("endedByName"));
                Timestamp ended=rs.getTimestamp("endedAt");item.put("endedAt",ended==null?null:ended.toInstant().toString());
                item.put("endReason",rs.getString("endReason"));return item;
            },workOrderId);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> decisionHistory(AppUserPrincipal actor,long workOrderId) {
        WorkOrder order=order(workOrderId,false);
        if(actor.roleCode()==RoleCode.ACCEPTOR) {
            authorizeAcceptor(actor);
            requireCurrentAcceptor(actor,order);
        } else requireAdministrator(actor,order.regionId());
        return decisionHistoryInternal(workOrderId);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> waiting(AppUserPrincipal actor) {
        authorizeAcceptor(actor);
        return jdbc.queryForList("""
            SELECT w.id AS "workOrderId",w.work_order_no AS "workOrderNo",w.status,
              w.facility_name_snapshot AS "facilityName",w.region_name_snapshot AS "regionName",
              w.event_description AS description
            FROM app.work_orders w
            JOIN app.work_order_acceptance_current c ON c.work_order_id=w.id AND c.status='ACTIVE'
            JOIN app.work_order_acceptance_assignments a ON a.id=c.assignment_id AND a.work_order_id=w.id
            WHERE a.acceptor_user_id=?
              AND w.status IN ('PENDING_DISPATCH','DISPATCHED','IN_PROGRESS','REWORKING')
              AND EXISTS(SELECT 1 FROM app.user_region_memberships m
                JOIN app.active_region_ancestry ar ON ar.ancestor_id=m.region_id
                WHERE m.user_id=? AND m.membership_type='SERVICE_AREA' AND ar.region_id=w.region_id_snapshot)
            ORDER BY a.id DESC
            """,actor.id(),actor.id());
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> eligibleAcceptors(AppUserPrincipal actor,long workOrderId) {
        WorkOrder order=order(workOrderId,false);
        requireAcceptanceManager(actor,order.regionId());
        if(!"PENDING_ACCEPTANCE".equals(order.status()))return List.of();
        return jdbc.query("""
            SELECT u.id,u.display_name AS "displayName",
              (SELECT count(*) FROM app.work_order_acceptance_current c
               JOIN app.work_order_acceptance_assignments a ON a.id=c.assignment_id
               JOIN app.work_orders w ON w.id=c.work_order_id
               WHERE c.status='ACTIVE' AND a.acceptor_user_id=u.id AND w.status='PENDING_ACCEPTANCE'
              ) AS "activeTaskCount"
            FROM app.users u
            WHERE u.role_code='ACCEPTOR' AND u.status='ACTIVE'
              AND EXISTS(SELECT 1 FROM app.user_region_memberships m
                JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
                WHERE m.user_id=u.id AND m.membership_type='SERVICE_AREA'
                  AND a.region_id=?)
              AND NOT EXISTS(SELECT 1 FROM app.work_order_repair_rounds r
                WHERE r.work_order_id=? AND r.technician_user_id=u.id)
              AND NOT EXISTS(SELECT 1 FROM app.work_order_acceptance_current c
                JOIN app.work_order_acceptance_assignments a
                  ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
                WHERE c.work_order_id=? AND c.status='ACTIVE' AND a.acceptor_user_id=u.id)
            ORDER BY "activeTaskCount",u.display_name,u.id
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("activeTaskCount",rs.getLong("activeTaskCount"));item.put("id",rs.getLong("id"));item.put("displayName",rs.getString("displayName"));return item;
            },order.regionId(),workOrderId,workOrderId);
    }

    @Transactional
    public Map<String,Object> changeAssignee(AppUserPrincipal actor,long workOrderId,String ifMatch,
        String idempotencyKey,AssignAcceptorRequest body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        if(body==null||body.acceptanceUserId()==null||body.acceptanceUserId()<=0)
            throw new IllegalArgumentException("An acceptance user must be selected.");
        String key=clientKey(idempotencyKey);
        long expected=version(ifMatch);
        String reason=required(body.reason(),1000);
        String digest=fingerprint(List.of(workOrderId,expected,body.acceptanceUserId(),reason));
        lockIdempotency("acceptance-assignee:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,work_order_id,request_digest FROM app.work_order_acceptance_assignments
            WHERE assigned_by=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"workOrderId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null) {
            if(((Number)previous.get("workOrderId")).longValue()!=workOrderId
                ||!digest.equals(previous.get("digest")))throw new AcceptanceConflictException();
            WorkOrder prior=order(workOrderId,false);requireAcceptanceManager(actor,prior.regionId());
            return assignmentDetail(((Number)previous.get("id")).longValue());
        }

        WorkOrder current=order(workOrderId,true);
        requireAcceptanceManager(actor,current.regionId());
        if(current.rowVersion()!=expected)throw new AcceptanceConflictException();
        if(!"PENDING_ACCEPTANCE".equals(current.status()))
            throw new AcceptanceBusinessRuleException("请在维修结果提交后指派验收人员。");
        if(!eligibleAcceptor(body.acceptanceUserId(),current.regionId(),workOrderId))
            throw new AcceptanceBusinessRuleException("The selected user must be an active regional acceptor who has never repaired this work order.");
        ActiveAssignment active=currentAssignment(workOrderId,true);
        if(active!=null&&!List.of("ACTIVE","INACTIVE").contains(active.status()))
            throw new AcceptanceConflictException();
        if(active!=null&&"ACTIVE".equals(active.status())&&active.acceptorId()==body.acceptanceUserId())
            throw new AcceptanceBusinessRuleException("The selected user is already the active acceptance assignee.");
        Integer next=jdbc.queryForObject("""
            SELECT COALESCE(max(assignment_no),0)+1
            FROM app.work_order_acceptance_assignments WHERE work_order_id=?
            """,Integer.class,workOrderId);
        Timestamp now=databaseNow();
        Map<String,Object> eventDetails=new LinkedHashMap<>();
        if(active!=null) eventDetails.put("previousAssignmentId",active.id());
        eventDetails.put("workOrderId",workOrderId);
        if(active!=null) eventDetails.put("previousAcceptorId",active.acceptorId());
        eventDetails.put("newAcceptorUserId",body.acceptanceUserId());
        eventDetails.put("assignmentNo",next);
        eventDetails.put("reason",reason);
        event(workOrderId,"ACCEPTANCE_ASSIGNEE_CHANGED",actor.id(),eventDetails);
        Long assignmentId=jdbc.queryForObject("""
            INSERT INTO app.work_order_acceptance_assignments(
              work_order_id,assignment_no,acceptor_user_id,assigned_by,reason,
              supersedes_assignment_id,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,workOrderId,next,body.acceptanceUserId(),actor.id(),reason,active==null?null:active.id(),key,digest);
        int pointerChanged=active==null?jdbc.update("""
            INSERT INTO app.work_order_acceptance_current(work_order_id,assignment_id,status,updated_by)
            VALUES (?,?,'ACTIVE',?)
            """,workOrderId,assignmentId,actor.id()):jdbc.update("""
            UPDATE app.work_order_acceptance_current
            SET assignment_id=?,status='ACTIVE',updated_by=?,updated_at=clock_timestamp()
            WHERE work_order_id=? AND assignment_id=? AND status IN ('ACTIVE','INACTIVE')
            """,assignmentId,actor.id(),workOrderId,active.id());
        if(pointerChanged!=1)throw new AcceptanceConflictException();
        int changed=jdbc.update("""
            UPDATE app.work_orders
            SET acceptance_version=acceptance_version+1,row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND row_version=? AND acceptance_version>=0
            """,workOrderId,expected);
        if(changed!=1)throw new AcceptanceConflictException();
        audit(actor.id(),"WORK_ORDER_ACCEPTANCE_ASSIGNEE_CHANGE",assignmentId,
            eventDetails);

        notifications.notifyUser(body.acceptanceUserId(),"ACCEPTANCE_ASSIGNED","请验收已维修的工单",
            "工单 "+current.workOrderNo()+" 已提交维修结果，请前往验收确认。","WORK_ORDER",workOrderId,
            "acceptance-assignment:"+assignmentId+":assigned");
        if(active!=null) notifications.notifyUser(active.acceptorId(),"ACCEPTANCE_ASSIGNED","工单验收责任已变更",
            "工单 "+current.workOrderNo()+" 的验收责任已转交给其他验收人员。","WORK_ORDER",workOrderId,
            "acceptance-assignment:"+assignmentId+":replaced:"+active.acceptorId());
        return assignmentDetail(assignmentId);
    }

    @Transactional
    public Map<String,Object> decide(AppUserPrincipal actor,long workOrderId,String ifMatch,
        String idempotencyKey,DecisionRequest body) {
        long timingStarted=System.nanoTime();
        d5Timing(timingStarted,"start",workOrderId);
        authorization.lockIdentityWrites();
        authorizeAcceptor(actor);
        d5Timing(timingStarted,"authorized",workOrderId);
        if(body==null)throw new IllegalArgumentException("An acceptance decision is required.");
        String decision=upper(body.decision(),List.of("ACCEPT","REJECT"),"acceptance decision");
        String opinion=required(body.opinion(),2000);
        String rejection=optional(body.rejectionReason(),1000);
        if("REJECT".equals(decision)&&rejection==null)
            throw new IllegalArgumentException("A rejection reason is required.");
        if("ACCEPT".equals(decision)&&rejection!=null)
            throw new IllegalArgumentException("A rejection reason is only valid for a rejected decision.");
        List<AcceptanceCheckItem> checks=validateChecks(body.checks(),decision);
        String key=clientKey(idempotencyKey);long expected=version(ifMatch);
        String digest=fingerprint(List.of(workOrderId,expected,decision,opinion,
            rejection==null?"":rejection,checks));
        lockIdempotency("acceptance-decision:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,work_order_id,request_digest FROM app.work_order_acceptance_decisions
            WHERE acceptor_user_id=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"workOrderId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null) {
            if(((Number)previous.get("workOrderId")).longValue()!=workOrderId
                ||!digest.equals(previous.get("digest")))throw new AcceptanceConflictException();
            WorkOrder prior=order(workOrderId,false);
            if(!coversRegion(actor.id(),prior.regionId()))throw new AcceptanceNotFoundException();
            return decisionDetail(((Number)previous.get("id")).longValue());
        }

        WorkOrder current=order(workOrderId,true);
        d5Timing(timingStarted,"work-order-locked",workOrderId);
        if(!coversRegion(actor.id(),current.regionId()))throw new AcceptanceNotFoundException();
        if(current.rowVersion()!=expected||!"PENDING_ACCEPTANCE".equals(current.status()))
            throw new AcceptanceConflictException();
        ActiveAssignment assignment=activeAssignment(workOrderId,true);
        d5Timing(timingStarted,"assignment-loaded",workOrderId);
        if(assignment==null||assignment.acceptorId()!=actor.id())throw new AcceptanceNotFoundException();
        LatestRound round=latestRound(workOrderId,true);
        d5Timing(timingStarted,"repair-round-loaded",workOrderId);
        if(round==null||!"SUBMITTED".equals(round.status()))
            throw new AcceptanceConflictException();
        if(round.technicianId()==actor.id())
            throw new AcceptanceBusinessRuleException("A technician cannot accept a work order they repaired.");
        String eventCode="ACCEPT".equals(decision)?"WORK_ORDER_ACCEPTED":"WORK_ORDER_REWORK_REQUIRED";
        Map<String,Object> details=new LinkedHashMap<>();
        details.put("repairRoundId",round.id());details.put("acceptanceAssignmentId",assignment.id());
        details.put("decision",decision);details.put("roundNo",round.roundNo());
        event(workOrderId,eventCode,actor.id(),details);
        d5Timing(timingStarted,"event-inserted",workOrderId);
        Long decisionId=jdbc.queryForObject("""
            INSERT INTO app.work_order_acceptance_decisions(
              work_order_id,repair_round_id,acceptance_assignment_id,acceptor_user_id,
              decision,opinion,rejection_reason,checks,work_order_row_version,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?::jsonb,?,?,?) RETURNING id
            """,Long.class,workOrderId,round.id(),assignment.id(),actor.id(),decision,opinion,rejection,
            serialize(checks),expected,key,digest);
        d5Timing(timingStarted,"decision-inserted",workOrderId);
        String roundStatus="ACCEPT".equals(decision)?"ACCEPTED":"REWORK_REQUIRED";
        int roundChanged=jdbc.update("""
            UPDATE app.work_order_repair_rounds SET status=?,row_version=row_version+1
            WHERE id=? AND status='SUBMITTED' AND row_version=?
            """,roundStatus,round.id(),round.rowVersion());
        if(roundChanged!=1)throw new AcceptanceConflictException();
        d5Timing(timingStarted,"repair-round-updated",workOrderId);
        if("ACCEPT".equals(decision)) {
            int resolved=jdbc.update("""
                UPDATE app.work_order_acceptance_current
                SET status='RESOLVED',updated_by=?,updated_at=clock_timestamp()
                WHERE work_order_id=? AND assignment_id=? AND status='ACTIVE'
                """,actor.id(),workOrderId,assignment.id());
            if(resolved!=1)throw new AcceptanceConflictException();
        }
        String orderStatus="ACCEPT".equals(decision)?"CLOSED":"REWORKING";
        int orderChanged=jdbc.update("""
            UPDATE app.work_orders SET status=?,row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND status='PENDING_ACCEPTANCE' AND row_version=?
            """,orderStatus,workOrderId,expected);
        if(orderChanged!=1)throw new AcceptanceConflictException();
        d5Timing(timingStarted,"work-order-updated",workOrderId);
        audit(actor.id(),"WORK_ORDER_ACCEPTANCE_DECISION",decisionId,
            Map.of("workOrderId",workOrderId,"repairRoundId",round.id(),"decision",decision));
        d5Timing(timingStarted,"audit-written",workOrderId);
        String title="ACCEPT".equals(decision)?"工单验收通过":"工单验收未通过，已进入返修";
        String message="工单 "+current.workOrderNo()+" 第 "+round.roundNo()+" 轮维修验收结果："+
            ("ACCEPT".equals(decision)?"通过。":"未通过。返修原因："+rejection);
        notifications.notifyUser(round.technicianId(),
            "ACCEPT".equals(decision)?"ACCEPTANCE_COMPLETED":"WORK_ORDER_REWORK_REQUIRED",
            title,message,"WORK_ORDER",workOrderId,"acceptance-decision:"+decisionId+":technician");
        d5Timing(timingStarted,"technician-notified",workOrderId);
        notifications.notifyDispatchAdmins(current.regionId(),
            "ACCEPT".equals(decision)?"ACCEPTANCE_COMPLETED":"WORK_ORDER_REWORK_REQUIRED",
            title,message,"WORK_ORDER",workOrderId,"acceptance-decision:"+decisionId);
        if ("ACCEPT".equals(decision)) {
            var reporters=jdbc.queryForList("""
                SELECT DISTINCT r.reporter_user_id
                FROM app.work_order_report_links l JOIN app.fault_reports r ON r.id=l.report_id
                WHERE l.work_order_id=? AND l.status='ACTIVE'
                """,Long.class,workOrderId);
            for (long reporter:reporters) {
                notifications.notifyUser(reporter,"ACCEPTANCE_COMPLETED","你上报的故障已处理",
                    "关联工单 "+current.workOrderNo()+" 已通过验收并结单。","WORK_ORDER",workOrderId,
                    "acceptance-decision:"+decisionId+":reporter:"+reporter);
            }
        }
        d5Timing(timingStarted,"dispatch-admins-notified",workOrderId);
        Map<String,Object> result=decisionDetail(decisionId);
        d5Timing(timingStarted,"decision-detail-loaded",workOrderId);
        return result;
    }

    @Transactional
    public Map<String,Object> requestTermination(AppUserPrincipal actor,long workOrderId,String ifMatch,
        String idempotencyKey,TerminationRequestBody body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        if(body==null)throw new IllegalArgumentException("Termination details are required.");
        String key=clientKey(idempotencyKey);
        long expected=version(ifMatch);
        String reason=required(body.reason(),1000);
        String evidence=required(body.evidenceDescription(),2000);
        String digest=fingerprint(List.of(workOrderId,expected,reason,evidence));
        lockIdempotency("work-order-termination-request:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,work_order_id,request_digest FROM app.work_order_termination_requests
            WHERE requested_by=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"workOrderId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null) {
            if(((Number)previous.get("workOrderId")).longValue()!=workOrderId
                ||!digest.equals(previous.get("digest")))throw new AcceptanceConflictException();
            WorkOrder prior=order(workOrderId,false);requireAdministrator(actor,prior.regionId());
            return terminationDetail(((Number)previous.get("id")).longValue());
        }
        WorkOrder current=order(workOrderId,true);
        requireAdministrator(actor,current.regionId());
        if(current.rowVersion()!=expected)throw new AcceptanceConflictException();
        if(!List.of("PENDING_DISPATCH","DISPATCHED","PENDING_ACCEPTANCE","REWORKING").contains(current.status()))
            throw new AcceptanceBusinessRuleException(
                "Special termination is unavailable while repair is in progress or after the work order is terminal.");
        if(Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.work_order_repair_rounds
              WHERE work_order_id=? AND status='IN_PROGRESS')
            """,rs->rs.next()&&rs.getBoolean(1),workOrderId)))
            throw new AcceptanceBusinessRuleException("An active repair round must be safely resolved before termination can be requested.");
        Long requestId=jdbc.queryForObject("""
            INSERT INTO app.work_order_termination_requests(
              work_order_id,requested_by,requested_work_order_status,requested_work_order_row_version,
              reason,evidence_description,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,workOrderId,actor.id(),current.status(),current.rowVersion(),reason,evidence,key,digest);
        event(workOrderId,"WORK_ORDER_TERMINATION_REQUESTED",actor.id(),
            Map.of("terminationRequestId",requestId,"reason",reason));
        audit(actor.id(),"WORK_ORDER_TERMINATION_REQUEST",requestId,
            Map.of("workOrderId",workOrderId,"reason",reason,"evidenceDescription",evidence));
        notifications.notifyDispatchAdmins(current.regionId(),"WORK_ORDER_TERMINATION_REQUESTED",
            "收到工单特殊终止申请","工单 "+current.workOrderNo()+" 收到特殊终止申请，请由另一名授权管理员审核。",
            "WORK_ORDER",workOrderId,"termination-request:"+requestId);
        return terminationDetail(requestId);
    }

    @Transactional
    public Map<String,Object> decideTermination(AppUserPrincipal actor,long requestId,String ifMatch,
        String idempotencyKey,TerminationDecisionRequest body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        if(body==null)throw new IllegalArgumentException("A termination decision is required.");
        String decision=upper(body.decision(),List.of("APPROVE","REJECT"),"termination decision");
        String reason=required(body.reason(),1000);
        String key=clientKey(idempotencyKey);long expected=version(ifMatch);
        String digest=fingerprint(List.of(requestId,expected,decision,reason));
        lockIdempotency("work-order-termination-decision:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,work_order_id,decision_request_digest FROM app.work_order_termination_requests
            WHERE decided_by=? AND decision_idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"workOrderId",rs.getLong(2),
                "digest",rs.getString(3)):null,actor.id(),key);
        if(previous!=null) {
            if(((Number)previous.get("id")).longValue()!=requestId
                ||!digest.equals(previous.get("digest")))throw new AcceptanceConflictException();
            long previousOrder=((Number)previous.get("workOrderId")).longValue();
            WorkOrder prior=order(previousOrder,false);requireAdministrator(actor,prior.regionId());
            return terminationDetail(requestId);
        }
        Long workOrderId=jdbc.query("""
            SELECT work_order_id FROM app.work_order_termination_requests WHERE id=?
            """,rs->rs.next()?rs.getLong(1):null,requestId);
        if(workOrderId==null)throw new AcceptanceNotFoundException();
        WorkOrder current=order(workOrderId,true);
        requireAdministrator(actor,current.regionId());
        Map<String,Object> request=jdbc.query("""
            SELECT requested_by,status
            FROM app.work_order_termination_requests WHERE id=? FOR UPDATE
            """,rs->{
                if(!rs.next())throw new AcceptanceNotFoundException();
                Map<String,Object> value=new LinkedHashMap<>();
                value.put("requestedBy",rs.getLong("requested_by"));
                value.put("status",rs.getString("status"));return value;
            },requestId);
        if(((Number)request.get("requestedBy")).longValue()==actor.id())
            throw new AcceptanceBusinessRuleException("The requester cannot approve or reject their own termination request.");
        if(!"PENDING".equals(request.get("status"))||current.rowVersion()!=expected)
            throw new AcceptanceConflictException();
        if("APPROVE".equals(decision)
            &&(!List.of("PENDING_DISPATCH","DISPATCHED","PENDING_ACCEPTANCE","REWORKING").contains(current.status())
              ||Boolean.TRUE.equals(jdbc.query("""
                SELECT EXISTS(SELECT 1 FROM app.work_order_repair_rounds
                  WHERE work_order_id=? AND status='IN_PROGRESS')
                """,rs->rs.next()&&rs.getBoolean(1),workOrderId))))
            throw new AcceptanceBusinessRuleException("The current work-order state is not safely terminable; the request may still be rejected.");

        Timestamp now=databaseNow();
        Map<String,Object> terminationEvent=new LinkedHashMap<>();
        terminationEvent.put("terminationRequestId",requestId);
        terminationEvent.put("decision",decision);
        terminationEvent.put("reason",reason);
        ActiveAssignment acceptance=activeAssignment(workOrderId,true);
        if("APPROVE".equals(decision)&&acceptance!=null)
            terminationEvent.put("acceptanceAssignmentId",acceptance.id());
        event(workOrderId,"APPROVE".equals(decision)
            ?"WORK_ORDER_TERMINATION_APPROVED":"WORK_ORDER_TERMINATION_REJECTED",actor.id(),terminationEvent);

        if("REJECT".equals(decision)) {
            jdbc.update("""
                UPDATE app.work_order_termination_requests
                SET status='REJECTED',decided_by=?,decided_at=?,decision_reason=?,
                  decision_idempotency_key=?,decision_request_digest=?,
                  decided_work_order_status=?,decided_work_order_row_version=?
                WHERE id=? AND status='PENDING'
                """,actor.id(),now,reason,key,digest,current.status(),current.rowVersion(),requestId);
            audit(actor.id(),"WORK_ORDER_TERMINATION_REJECT",requestId,
                Map.of("workOrderId",workOrderId,"reason",reason));
            notifications.notifyUser(((Number)request.get("requestedBy")).longValue(),
                "WORK_ORDER_TERMINATION_DECIDED","工单终止申请未获批准",
                "工单 "+current.workOrderNo()+" 的特殊终止申请已被拒绝。原因："+reason,
                "WORK_ORDER",workOrderId,"termination-request:"+requestId+":rejected");
            return terminationDetail(requestId);
        }

        Map<String,Object> dispatch=jdbc.query("""
            SELECT id,status FROM app.work_order_assignments
            WHERE work_order_id=? AND status IN ('PENDING_RESPONSE','ACCEPTED')
            ORDER BY assignment_no DESC LIMIT 1 FOR UPDATE
            """,rs->rs.next()?Map.of("id",rs.getLong("id"),"status",rs.getString("status")):null,workOrderId);
        if(dispatch!=null) {
            long dispatchId=((Number)dispatch.get("id")).longValue();
            event(workOrderId,"ASSIGNMENT_REVOKED",actor.id(),
                Map.of("assignmentId",dispatchId,"reason","工单特殊终止获批"));
            jdbc.update("""
                UPDATE app.work_order_assignments
                SET status='REVOKED',resolved_by=?,resolved_at=?,resolution_reason=?
                WHERE id=? AND status IN ('PENDING_RESPONSE','ACCEPTED')
                """,actor.id(),now,"工单特殊终止获批",dispatchId);
        }
        int requestChanged=jdbc.update("""
            UPDATE app.work_order_termination_requests
            SET status='APPROVED',decided_by=?,decided_at=?,decision_reason=?,
              decision_idempotency_key=?,decision_request_digest=?,
              decided_work_order_status=?,decided_work_order_row_version=?
            WHERE id=? AND status='PENDING'
            """,actor.id(),now,reason,key,digest,current.status(),current.rowVersion(),requestId);
        if(requestChanged!=1)throw new AcceptanceConflictException();
        if(acceptance!=null) {
            int cancelled=jdbc.update("""
                UPDATE app.work_order_acceptance_current
                SET status='CANCELLED',updated_by=?,updated_at=?
                WHERE work_order_id=? AND assignment_id=? AND status='ACTIVE'
                """,actor.id(),now,workOrderId,acceptance.id());
            if(cancelled!=1)throw new AcceptanceConflictException();
        }
        int changed=jdbc.update("""
            UPDATE app.work_orders
            SET status='TERMINATED',current_technician_user_id=NULL,
              row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND row_version=? AND status=?
            """,workOrderId,expected,current.status());
        if(changed!=1)throw new AcceptanceConflictException();
        audit(actor.id(),"WORK_ORDER_TERMINATION_APPROVE",requestId,
            Map.of("workOrderId",workOrderId,"reason",reason));
        notifications.notifyUser(((Number)request.get("requestedBy")).longValue(),
            "WORK_ORDER_TERMINATION_DECIDED","工单特殊终止申请已批准",
            "工单 "+current.workOrderNo()+" 已经批准特殊终止。",
            "WORK_ORDER",workOrderId,"termination-request:"+requestId+":approved");
        return terminationDetail(requestId);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> terminationHistory(AppUserPrincipal actor,long workOrderId) {
        WorkOrder order=order(workOrderId,false);requireAdministrator(actor,order.regionId());
        return jdbc.query("""
            SELECT t.id,t.requested_by AS "requestedBy",requester.display_name AS "requesterName",
              t.requested_at AS "requestedAt",t.requested_work_order_status AS "requestedStatus",
              t.requested_work_order_row_version AS "requestedWorkOrderRowVersion",
              t.reason,t.evidence_description AS "evidenceDescription",t.status,
              t.decided_by AS "decidedBy",decider.display_name AS "deciderName",
              t.decided_at AS "decidedAt",t.decision_reason AS "decisionReason",
              t.decided_work_order_status AS "decidedWorkOrderStatus",
              t.decided_work_order_row_version AS "decidedWorkOrderRowVersion"
            FROM app.work_order_termination_requests t
            JOIN app.users requester ON requester.id=t.requested_by
            LEFT JOIN app.users decider ON decider.id=t.decided_by
            WHERE t.work_order_id=? ORDER BY t.requested_at,t.id
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("requestedBy",rs.getLong("requestedBy"));
                item.put("requesterName",rs.getString("requesterName"));
                item.put("requestedAt",rs.getTimestamp("requestedAt").toInstant().toString());
                item.put("requestedStatus",rs.getString("requestedStatus"));
                item.put("requestedWorkOrderRowVersion",rs.getLong("requestedWorkOrderRowVersion"));
                item.put("reason",rs.getString("reason"));
                item.put("evidenceDescription",rs.getString("evidenceDescription"));item.put("status",rs.getString("status"));
                item.put("decidedBy",rs.getObject("decidedBy"));item.put("deciderName",rs.getString("deciderName"));
                Timestamp decided=rs.getTimestamp("decidedAt");item.put("decidedAt",decided==null?null:decided.toInstant().toString());
                item.put("decisionReason",rs.getString("decisionReason"));
                item.put("decidedWorkOrderStatus",rs.getString("decidedWorkOrderStatus"));
                item.put("decidedWorkOrderRowVersion",rs.getObject("decidedWorkOrderRowVersion"));return item;
            },workOrderId);
    }

    private List<Map<String,Object>> decisionHistoryInternal(long workOrderId) {
        return jdbc.query("""
            SELECT d.id,d.repair_round_id AS "repairRoundId",r.round_no AS "roundNo",
              d.acceptor_user_id AS "acceptorUserId",u.display_name AS "acceptorName",
              d.decision,d.opinion,d.rejection_reason AS "rejectionReason",d.checks,
              d.decided_at AS "decidedAt"
            FROM app.work_order_acceptance_decisions d
            JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
            JOIN app.users u ON u.id=d.acceptor_user_id
            WHERE d.work_order_id=? ORDER BY r.round_no,d.id
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("repairRoundId",rs.getLong("repairRoundId"));
                item.put("roundNo",rs.getInt("roundNo"));item.put("acceptorUserId",rs.getLong("acceptorUserId"));
                item.put("acceptorName",rs.getString("acceptorName"));item.put("decision",rs.getString("decision"));
                item.put("opinion",rs.getString("opinion"));item.put("rejectionReason",rs.getString("rejectionReason"));
                item.put("checks",readJson(rs.getString("checks")));item.put("decidedAt",rs.getTimestamp("decidedAt").toInstant().toString());
                return item;
            },workOrderId);
    }

    private Map<String,Object> activeAssignmentView(long workOrderId) {
        ActiveAssignment assignment=activeAssignment(workOrderId,false);
        return assignment==null?null:assignmentDetail(assignment.id());
    }

    private Map<String,Object> latestRoundView(long workOrderId) {
        LatestRound round=latestRound(workOrderId,false);
        if(round==null)return null;
        return jdbc.query("""
            SELECT r.id,r.round_no AS "roundNo",r.technician_user_id AS "technicianUserId",
              u.display_name AS "technicianName",r.status,r.row_version AS "rowVersion",
              r.started_at AS "startedAt",r.submitted_at AS "submittedAt",
              s.diagnosis,s.action_taken AS "actionTaken",s.result_summary AS "resultSummary"
            FROM app.work_order_repair_rounds r
            JOIN app.users u ON u.id=r.technician_user_id
            LEFT JOIN app.work_order_repair_submissions s ON s.repair_round_id=r.id
            WHERE r.id=?
            """,rs->{
                if(!rs.next())return null;
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("roundNo",rs.getInt("roundNo"));
                item.put("technicianUserId",rs.getLong("technicianUserId"));item.put("technicianName",rs.getString("technicianName"));
                item.put("status",rs.getString("status"));item.put("rowVersion",rs.getLong("rowVersion"));
                item.put("startedAt",rs.getTimestamp("startedAt").toInstant().toString());
                Timestamp submitted=rs.getTimestamp("submittedAt");item.put("submittedAt",submitted==null?null:submitted.toInstant().toString());
                item.put("diagnosis",rs.getString("diagnosis"));item.put("actionTaken",rs.getString("actionTaken"));
                item.put("resultSummary",rs.getString("resultSummary"));return item;
            },round.id());
    }

    private List<Map<String,Object>> checkItems() {
        return jdbc.query("""
            SELECT item_code AS "itemCode",label,is_critical AS critical,sort_order AS "sortOrder"
            FROM app.work_order_acceptance_check_items WHERE active ORDER BY sort_order
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("itemCode",rs.getString("itemCode"));item.put("label",rs.getString("label"));
                item.put("critical",rs.getBoolean("critical"));item.put("sortOrder",rs.getInt("sortOrder"));return item;
            });
    }

    private List<AcceptanceCheckItem> validateChecks(List<AcceptanceCheckItem> checks,String decision) {
        if(checks==null)throw new IllegalArgumentException("Every acceptance checklist item must be answered.");
        List<Map<String,Object>> items=checkItems();
        if(checks.size()!=items.size())throw new IllegalArgumentException("Every acceptance checklist item must be answered exactly once.");
        Map<String,Boolean> critical=new LinkedHashMap<>();
        for(Map<String,Object> item:items)critical.put((String)item.get("itemCode"),(Boolean)item.get("critical"));
        java.util.HashSet<String> seen=new java.util.HashSet<>();
        boolean failed=false;
        List<AcceptanceCheckItem> normalized=new ArrayList<>();
        for(AcceptanceCheckItem check:checks) {
            if(check==null)throw new IllegalArgumentException("Invalid acceptance checklist item.");
            String code=required(check.itemCode(),40);
            String result=upper(check.result(),List.of("PASS","FAIL","NOT_APPLICABLE"),"acceptance check result");
            String note=optional(check.note(),500);
            if(!critical.containsKey(code)||!seen.add(code))
                throw new IllegalArgumentException("Acceptance checklist items must be unique and active.");
            if(Boolean.TRUE.equals(critical.get(code))&&"NOT_APPLICABLE".equals(result))
                throw new IllegalArgumentException("A critical acceptance item cannot be marked not applicable.");
            if(List.of("FAIL","NOT_APPLICABLE").contains(result)&&note==null)
                throw new IllegalArgumentException("A failed or not-applicable acceptance item requires an explanation.");
            if("FAIL".equals(result))failed=true;
            normalized.add(new AcceptanceCheckItem(code,result,note));
        }
        if(seen.size()!=critical.size())throw new IllegalArgumentException("Every acceptance checklist item must be answered exactly once.");
        if("ACCEPT".equals(decision)&&failed)
            throw new AcceptanceBusinessRuleException("A failed acceptance check cannot be accepted.");
        if("REJECT".equals(decision)&&!failed)
            throw new AcceptanceBusinessRuleException("A rejected acceptance decision requires at least one failed check.");
        return List.copyOf(normalized);
    }

    private WorkOrder order(long id,boolean lock) {
        String sql="""
            SELECT id,work_order_no,region_id_snapshot,status,row_version,
              COALESCE(current_technician_user_id,0),current_acceptance_user_id
            FROM app.work_orders WHERE id=?
            """+(lock?" FOR UPDATE":"");
        return jdbc.query(sql,rs->{
            if(!rs.next())throw new AcceptanceNotFoundException();
            return new WorkOrder(rs.getLong(1),rs.getString(2),rs.getLong(3),rs.getString(4),
                rs.getLong(5),rs.getLong(6),rs.getLong(7));
        },id);
    }

    // Assignment history is append-only and has no runtime UPDATE privilege; serialize through the mutable current pointer only.
    private ActiveAssignment activeAssignment(long workOrderId,boolean lock) {
        String sql="""
            SELECT a.id,a.assignment_no,a.acceptor_user_id,a.assigned_by,c.status
            FROM app.work_order_acceptance_current c
            JOIN app.work_order_acceptance_assignments a
              ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
            WHERE c.work_order_id=? AND c.status='ACTIVE'
            """+(lock?" FOR UPDATE OF c":"");
        return jdbc.query(sql,rs->rs.next()?new ActiveAssignment(rs.getLong(1),rs.getInt(2),
            rs.getLong(3),rs.getLong(4),rs.getString(5)):null,workOrderId);
    }

    private ActiveAssignment currentAssignment(long workOrderId,boolean lock) {
        String sql="""
            SELECT a.id,a.assignment_no,a.acceptor_user_id,a.assigned_by,c.status
            FROM app.work_order_acceptance_current c
            JOIN app.work_order_acceptance_assignments a
              ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
            WHERE c.work_order_id=?
            """+(lock?" FOR UPDATE OF c":"");
        return jdbc.query(sql,rs->rs.next()?new ActiveAssignment(rs.getLong(1),rs.getInt(2),
            rs.getLong(3),rs.getLong(4),rs.getString(5)):null,workOrderId);
    }

    private LatestRound latestRound(long workOrderId,boolean lock) {
        String sql="""
            SELECT id,round_no,technician_user_id,status,row_version
            FROM app.work_order_repair_rounds WHERE work_order_id=?
            ORDER BY round_no DESC,id DESC LIMIT 1
            """+(lock?" FOR UPDATE":"");
        return jdbc.query(sql,rs->rs.next()?new LatestRound(rs.getLong(1),rs.getInt(2),
            rs.getLong(3),rs.getString(4),rs.getLong(5)):null,workOrderId);
    }

    private boolean eligibleAcceptor(long userId,long regionId,long workOrderId) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.users u
              WHERE u.id=? AND u.role_code='ACCEPTOR' AND u.status='ACTIVE')
             AND EXISTS(SELECT 1 FROM app.user_region_memberships m
              JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
              WHERE m.user_id=? AND m.membership_type='SERVICE_AREA' AND a.region_id=?)
             AND NOT EXISTS(SELECT 1 FROM app.work_order_repair_rounds
              WHERE work_order_id=? AND technician_user_id=?)
            """,rs->rs.next()&&rs.getBoolean(1),userId,userId,regionId,workOrderId,userId));
    }

    private void requireCurrentAcceptor(AppUserPrincipal actor,WorkOrder order) {
        if(!"PENDING_ACCEPTANCE".equals(order.status())
            ||!Boolean.TRUE.equals(jdbc.query("""
              SELECT EXISTS(
                SELECT 1 FROM app.work_order_acceptance_current c
                JOIN app.work_order_acceptance_assignments a
                  ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
                WHERE c.work_order_id=? AND c.status='ACTIVE' AND a.acceptor_user_id=?)
               AND EXISTS(SELECT 1 FROM app.user_region_memberships m
                JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
                WHERE m.user_id=? AND m.membership_type='SERVICE_AREA' AND a.region_id=?)
              """,rs->rs.next()&&rs.getBoolean(1),order.id(),actor.id(),actor.id(),order.regionId())))
            throw new AcceptanceNotFoundException();
    }

    private void authorizeAcceptor(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.ACCEPTOR||!rolePermission("ACCEPTOR","ACCEPTANCE_CURRENT_ASSIGNMENT"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Acceptance assignment permission required.");
    }

    private void requireAdministrator(AppUserPrincipal actor,long regionId) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN
            ||!authorization.canAccessRegion(actor.id(),regionId,"WORK_ORDER_READ_SCOPED")
            ||!authorization.canAccessRegion(actor.id(),regionId,"WORK_ORDER_DISPATCH"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private void requireAcceptanceManager(AppUserPrincipal actor,long regionId) {
        requireAdministrator(actor,regionId);
        if(!authorization.canAccessRegion(actor.id(),regionId,"WORK_ORDER_ACCEPTANCE_MANAGE"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private boolean coversRegion(long userId,long regionId) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.user_region_memberships m
              JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
              WHERE m.user_id=? AND m.membership_type='SERVICE_AREA' AND a.region_id=?)
            """,rs->rs.next()&&rs.getBoolean(1),userId,regionId));
    }

    private boolean rolePermission(String role,String permission) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions
              WHERE role_code=? AND permission_code=?)
            """,rs->rs.next()&&rs.getBoolean(1),role,permission));
    }

    private Map<String,Object> assignmentDetail(long id) {
        return jdbc.query("""
            SELECT a.id,a.work_order_id AS "workOrderId",a.assignment_no AS "assignmentNo",
              a.acceptor_user_id AS "acceptorUserId",u.display_name AS "acceptorName",
              a.assigned_by AS "assignedBy",a.assigned_at AS "assignedAt",a.reason,
              CASE WHEN c.assignment_id=a.id THEN c.status
                   WHEN EXISTS(SELECT 1 FROM app.work_order_acceptance_assignments n
                     WHERE n.work_order_id=a.work_order_id AND n.supersedes_assignment_id=a.id)
                     THEN 'REPLACED'
                   WHEN EXISTS(SELECT 1 FROM app.work_order_acceptance_decisions d
                     WHERE d.acceptance_assignment_id=a.id AND d.decision='ACCEPT')
                     THEN 'RESOLVED'
                   ELSE 'INACTIVE' END AS status,
              NULL::BIGINT AS "endedBy",NULL::timestamptz AS "endedAt",NULL::text AS "endReason"
            FROM app.work_order_acceptance_assignments a
            JOIN app.users u ON u.id=a.acceptor_user_id
            LEFT JOIN app.work_order_acceptance_current c ON c.work_order_id=a.work_order_id
            WHERE a.id=?
            """,rs->{
                if(!rs.next())throw new AcceptanceNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("assignmentNo",rs.getInt("assignmentNo"));item.put("acceptorUserId",rs.getLong("acceptorUserId"));
                item.put("acceptorName",rs.getString("acceptorName"));item.put("assignedBy",rs.getLong("assignedBy"));
                item.put("assignedAt",rs.getTimestamp("assignedAt").toInstant().toString());
                item.put("reason",rs.getString("reason"));item.put("status",rs.getString("status"));
                item.put("endedBy",rs.getObject("endedBy"));
                Timestamp ended=rs.getTimestamp("endedAt");item.put("endedAt",ended==null?null:ended.toInstant().toString());
                item.put("endReason",rs.getString("endReason"));return item;
            },id);
    }

    private Map<String,Object> decisionDetail(long id) {
        return jdbc.query("""
            SELECT d.id,d.work_order_id AS "workOrderId",d.repair_round_id AS "repairRoundId",
              r.round_no AS "roundNo",d.acceptance_assignment_id AS "acceptanceAssignmentId",
              d.acceptor_user_id AS "acceptorUserId",u.display_name AS "acceptorName",
              d.decision,d.opinion,d.rejection_reason AS "rejectionReason",d.checks,
              d.work_order_row_version AS "workOrderRowVersion",d.decided_at AS "decidedAt"
            FROM app.work_order_acceptance_decisions d
            JOIN app.work_order_repair_rounds r ON r.id=d.repair_round_id
            JOIN app.users u ON u.id=d.acceptor_user_id WHERE d.id=?
            """,rs->{
                if(!rs.next())throw new AcceptanceNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("repairRoundId",rs.getLong("repairRoundId"));item.put("roundNo",rs.getInt("roundNo"));
                item.put("acceptanceAssignmentId",rs.getLong("acceptanceAssignmentId"));
                item.put("acceptorUserId",rs.getLong("acceptorUserId"));item.put("acceptorName",rs.getString("acceptorName"));
                item.put("decision",rs.getString("decision"));item.put("opinion",rs.getString("opinion"));
                item.put("rejectionReason",rs.getString("rejectionReason"));item.put("checks",readJson(rs.getString("checks")));
                item.put("workOrderRowVersion",rs.getLong("workOrderRowVersion"));
                item.put("decidedAt",rs.getTimestamp("decidedAt").toInstant().toString());return item;
            },id);
    }

    private Map<String,Object> terminationDetail(long id) {
        return jdbc.query("""
            SELECT t.id,t.work_order_id AS "workOrderId",w.work_order_no AS "workOrderNo",
              t.requested_by AS "requestedBy",requester.display_name AS "requesterName",
              t.requested_at AS "requestedAt",t.requested_work_order_status AS "requestedStatus",
              t.requested_work_order_row_version AS "requestedWorkOrderRowVersion",
              t.reason,t.evidence_description AS "evidenceDescription",t.status,
              t.decided_by AS "decidedBy",decider.display_name AS "deciderName",
              t.decided_at AS "decidedAt",t.decision_reason AS "decisionReason",
              t.decided_work_order_status AS "decidedWorkOrderStatus",
              t.decided_work_order_row_version AS "decidedWorkOrderRowVersion"
            FROM app.work_order_termination_requests t
            JOIN app.work_orders w ON w.id=t.work_order_id
            JOIN app.users requester ON requester.id=t.requested_by
            LEFT JOIN app.users decider ON decider.id=t.decided_by
            WHERE t.id=?
            """,rs->{
                if(!rs.next())throw new AcceptanceNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("workOrderNo",rs.getString("workOrderNo"));item.put("requestedBy",rs.getLong("requestedBy"));
                item.put("requesterName",rs.getString("requesterName"));
                item.put("requestedAt",rs.getTimestamp("requestedAt").toInstant().toString());
                item.put("requestedStatus",rs.getString("requestedStatus"));
                item.put("requestedWorkOrderRowVersion",rs.getLong("requestedWorkOrderRowVersion"));
                item.put("reason",rs.getString("reason"));item.put("evidenceDescription",rs.getString("evidenceDescription"));
                item.put("status",rs.getString("status"));item.put("decidedBy",rs.getObject("decidedBy"));
                item.put("deciderName",rs.getString("deciderName"));
                Timestamp decided=rs.getTimestamp("decidedAt");item.put("decidedAt",decided==null?null:decided.toInstant().toString());
                item.put("decisionReason",rs.getString("decisionReason"));
                item.put("decidedWorkOrderStatus",rs.getString("decidedWorkOrderStatus"));
                item.put("decidedWorkOrderRowVersion",rs.getObject("decidedWorkOrderRowVersion"));return item;
            },id);
    }

    private Object readJson(String value) {
        try{return json.readValue(value,Object.class);}
        catch(Exception ex){throw new IllegalStateException("Unable to read acceptance JSON.",ex);}
    }

    private void event(long workOrderId,String code,long actorId,Map<String,Object> details) {
        jdbc.update("""
            INSERT INTO app.work_order_events(work_order_id,event_code,actor_id,details)
            VALUES (?,?,?,?::jsonb)
            """,workOrderId,code,actorId,serialize(details));
    }

    private void audit(long actorId,String action,long resourceId,Map<String,Object> details) {
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,?,'WORK_ORDER_ACCEPTANCE',?,'SUCCESS',?::jsonb || ?::jsonb)
            """,actorId,action,Long.toString(resourceId),serialize(details), com.webcoursetask.platform.auth.AuthAuditService.context());
    }

    private void lockIdempotency(String scope) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))",rs->null,scope);
    }

    private Timestamp databaseNow() {
        return jdbc.queryForObject("SELECT clock_timestamp()",Timestamp.class);
    }

    private String clientKey(String value) {
        if(value==null||!value.matches("[A-Za-z0-9._:-]{8,64}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private long version(String value) {
        if(value==null||value.isBlank())throw new AcceptancePreconditionException();
        if(!value.matches("\\\"[0-9]{1,18}\\\""))
            throw new IllegalArgumentException("A strong numeric If-Match is required.");
        return Long.parseLong(value.substring(1,value.length()-1));
    }

    private String upper(String value,List<String> allowed,String label) {
        String normalized=value==null?"":value.trim().toUpperCase();
        if(!allowed.contains(normalized))throw new IllegalArgumentException("Invalid "+label+".");
        return normalized;
    }

    private String required(String value,int max) {
        if(value==null||value.isBlank()||value.trim().length()>max
            ||value.chars().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("Required text is invalid.");
        return value.trim();
    }

    private String optional(String value,int max) {
        return value==null||value.isBlank()?null:required(value,max);
    }

    private String fingerprint(Object value) {
        try{return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(json.writeValueAsBytes(value)));}
        catch(Exception ex){throw new IllegalStateException("Unable to fingerprint acceptance request.",ex);}
    }

    private String serialize(Object value) {
        try{return json.writeValueAsString(value);}
        catch(Exception ex){throw new IllegalArgumentException("Unable to serialize acceptance history.");}
    }

    public static class AcceptanceNotFoundException extends RuntimeException {}
    public static class AcceptancePreconditionException extends RuntimeException {}
    public static class AcceptanceConflictException extends RuntimeException {}
    public static class AcceptanceBusinessRuleException extends RuntimeException {
        public AcceptanceBusinessRuleException(String message){super(message);}
    }
}
