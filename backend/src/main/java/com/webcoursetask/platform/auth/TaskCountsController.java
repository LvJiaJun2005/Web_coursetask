package com.webcoursetask.platform.auth;

import com.webcoursetask.platform.workorders.AcceptanceService;
import com.webcoursetask.platform.workorders.DispatchService;
import com.webcoursetask.platform.workorders.RepairService;
import java.util.Map;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class TaskCountsController {
    private final RegionAuthorizationService regions;
    private final JdbcTemplate db;
    private final AcceptanceService acceptance;
    private final RepairService repairs;
    private final DispatchService dispatch;

    public TaskCountsController(RegionAuthorizationService regions,JdbcTemplate db,AcceptanceService acceptance,
        RepairService repairs,DispatchService dispatch) {
        this.regions=regions;
        this.db=db;
        this.acceptance=acceptance;
        this.repairs=repairs;
        this.dispatch=dispatch;
    }

    @GetMapping("/api/task-counts")
    public Map<String,Object> counts(@AuthenticationPrincipal AppUserPrincipal actor) {
        regions.assertCurrentActor(actor);
        if(actor.roleCode()==RoleCode.ACCEPTOR)return Map.of("confirm",acceptance.pending(actor).size());
        if(actor.roleCode()==RoleCode.TECHNICIAN){
            var assigned=dispatch.myAssignments(actor);
            long waiting=assigned.stream().filter(a->"PENDING_RESPONSE".equals(a.get("assignmentStatus"))).count();
            long active=repairs.myRepairs(actor).stream().filter(r->"IN_PROGRESS".equals(r.get("workOrderStatus"))).count();
            return Map.of("assignments",waiting,"repairs",active+assigned.size()-waiting);
        }
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN)return Map.of();
        return db.queryForMap("""
            WITH scope AS (
              SELECT DISTINCT a.region_id,p.permission_code
              FROM app.effective_region_permissions p JOIN app.active_region_ancestry a
                ON p.region_id IS NULL OR p.region_id=a.ancestor_id
              WHERE p.user_id=?
            ), review_regions AS (
              SELECT region_id FROM scope WHERE permission_code='FAULT_REPORT_REVIEW'
            ), orders AS (
              SELECT w.id,w.status,w.region_id_snapshot AS region FROM app.work_orders w
              WHERE w.region_id_snapshot IN (SELECT region_id FROM scope WHERE permission_code='WORK_ORDER_READ_SCOPED')
            )
            SELECT
              (SELECT count(*) FROM app.fault_reports r JOIN app.fault_report_state s ON s.report_id=r.id
               WHERE s.status IN ('PENDING_REVIEW','UNDER_REVIEW','PENDING_FACILITY_VERIFICATION')
               AND r.original_region_id IN (SELECT region_id FROM review_regions)
               AND coalesce(s.verified_region_id,r.original_region_id) IN (SELECT region_id FROM review_regions)) AS reports,
              (SELECT count(*) FROM orders w WHERE w.status IN ('PENDING_DISPATCH','REWORKING')
               AND region IN (SELECT region_id FROM scope WHERE permission_code='WORK_ORDER_DISPATCH')) AS orders,
              (SELECT count(*) FROM orders w WHERE
                (w.status='PENDING_ACCEPTANCE' AND NOT EXISTS(SELECT FROM app.work_order_acceptance_current c
                  WHERE c.work_order_id=w.id AND c.status='ACTIVE')
                 AND region IN (SELECT region_id FROM scope WHERE permission_code='WORK_ORDER_ACCEPTANCE_MANAGE'))
                OR EXISTS(SELECT FROM app.work_order_termination_requests t WHERE t.work_order_id=w.id
                  AND t.status='PENDING' AND t.requested_by<>?
                  AND region IN (SELECT region_id FROM scope WHERE permission_code='WORK_ORDER_DISPATCH'))) AS acceptance,
              (SELECT count(*) FROM app.fault_alerts WHERE status IN ('PENDING_CONFIRMATION','CONFIRMED','PROCESSING')
               AND target_region_id IN (SELECT region_id FROM scope WHERE permission_code='ALERT_READ')) AS alerts,
              (SELECT count(*) FROM app.technician_qualification_records WHERE status='PENDING'
               AND region_id IN (SELECT region_id FROM scope WHERE permission_code='TECHNICIAN_QUALIFICATION_REVIEW')
               AND region_id IN (SELECT region_id FROM scope WHERE permission_code='WORK_ORDER_READ_SCOPED')) AS skills,
              (SELECT count(*) FROM app.role_requests WHERE ? AND decision='待审批') AS requests
            """,actor.id(),actor.id(),regions.isBootstrapAdmin(actor.id()));
    }
}
