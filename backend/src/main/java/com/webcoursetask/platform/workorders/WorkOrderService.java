package com.webcoursetask.platform.workorders;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.webcoursetask.platform.catalog.CatalogAccess;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;

import java.security.MessageDigest;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Service
public class WorkOrderService {
    private static final List<String> ACTIVE_STATUSES =
        List.of("PENDING_DISPATCH","DISPATCHED","IN_PROGRESS","PENDING_ACCEPTANCE","REWORKING");
    private static final DateTimeFormatter NUMBER_DATE = DateTimeFormatter.BASIC_ISO_DATE;

    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final ObjectMapper json;

    public WorkOrderService(JdbcTemplate jdbc, RegionAuthorizationService authorization, ObjectMapper json) {
        this.jdbc = jdbc;
        this.authorization = authorization;
        this.json = json;
    }

    public record CreateWorkOrder(Long reportId, String priority, Long acceptanceUserId,
        String reason, List<Long> reviewedCandidateIds) {}
    public record LinkReport(Long reportId, String reason) {}
    public record CorrectLink(Long targetWorkOrderId, String reason) {}
    public record ChangePriority(String newPriority, String reason) {}
    public record Page(List<Map<String,Object>> items, long total, int page, int size) {}

    private record ReportState(long id, long reporterId, long regionId, Long facilityId,
        long facilityCategoryId, long globalVersionId, Long regionVersionId,
        String status, long rowVersion, Instant observedAt, String description) {}
    private record FacilitySnapshot(String facilityNo, String facilityName, String regionName,
        String facilityCategoryName) {}
    private record OrderState(long id, String workOrderNo, long facilityId, long regionId,
        long facilityCategoryId, long faultCategoryId, long globalVersionId, Long regionVersionId,
        String status, String priority, long rowVersion) {}
    private record LinkState(long id, long reportId, long workOrderId, String status) {}
    private record Existing(long id, long workOrderId, long reportId, String digest) {}

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public List<Map<String,Object>> duplicateCandidates(AppUserPrincipal actor, long reportId) {
        authorize(actor, "WORK_ORDER_READ_SCOPED");
        ReportState report = report(reportId, false);
        requireRegion(actor, report.regionId(), "WORK_ORDER_READ_SCOPED");
        requireRegion(actor, report.regionId(), "FAULT_REPORT_READ");
        if (!List.of("UNDER_REVIEW","LINKED_TO_WORK_ORDER").contains(report.status()))
            throw new CatalogAccess.CatalogConflictException();
        if (report.facilityId() == null) return List.of();
        List<Map<String,Object>> candidates = candidateRows(report);
        if ("LINKED_TO_WORK_ORDER".equals(report.status())) {
            Long currentOrderId = jdbc.query("""
                SELECT work_order_id FROM app.work_order_report_links
                WHERE report_id=? AND status='ACTIVE'
                """, rs -> rs.next() ? rs.getLong(1) : null, reportId);
            if (currentOrderId != null) candidates = candidates.stream()
                .filter(row -> ((Number)row.get("workOrderId")).longValue() != currentOrderId).toList();
        }
        return candidates;
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public List<Map<String,Object>> availableAcceptors(AppUserPrincipal actor, long regionId) {
        authorize(actor, "WORK_ORDER_CREATE");
        requireRegion(actor, regionId, "WORK_ORDER_CREATE");
        return jdbc.queryForList("""
            SELECT DISTINCT u.id,u.display_name AS "displayName"
            FROM app.users u
            JOIN app.user_region_memberships m ON m.user_id=u.id AND m.membership_type='SERVICE_AREA'
            JOIN app.active_region_ancestry a ON a.region_id=? AND a.ancestor_id=m.region_id
            WHERE u.role_code='ACCEPTOR' AND u.status='ACTIVE'
            ORDER BY u.display_name,u.id
            """, regionId);
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public Page list(AppUserPrincipal actor, Long regionId, String status, String priority, String q, int page, int size) {
        authorize(actor, "WORK_ORDER_READ_SCOPED");
        if (page < 1 || page > 10000 || size < 1 || size > 100) throw new IllegalArgumentException("Invalid pagination.");
        List<Long> scope = authorization.accessibleRegionIds(actor.id(), "WORK_ORDER_READ_SCOPED");
        boolean campus = authorization.hasCampusPermission(actor.id(), "WORK_ORDER_READ_SCOPED");
        if (regionId != null && !authorization.canAccessRegion(actor.id(), regionId, "WORK_ORDER_READ_SCOPED"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        if (!campus && scope.isEmpty()) return new Page(List.of(), 0, page, size);
        if (status != null && !status.isBlank() && !List.of(
            "PENDING_DISPATCH","DISPATCHED","IN_PROGRESS","PENDING_ACCEPTANCE","REWORKING","CLOSED","CANCELLED","TERMINATED","TERMINATION_SCOPE","HISTORY","TODO_DISPATCH","TODO_ACCEPT","UNASSIGNED"
        ).contains(status)) throw new IllegalArgumentException("Invalid work-order status.");
        if (priority != null && !priority.isBlank() && !List.of("NORMAL","HIGH","URGENT").contains(priority))
            throw new IllegalArgumentException("Invalid work-order priority.");

        StringBuilder where = new StringBuilder(" WHERE 1=1 ");
        List<Object> args = new ArrayList<>();
        if (!campus) appendIn(where, args, "w.region_id_snapshot", scope);
        if (regionId != null) { where.append(" AND w.region_id_snapshot=?"); args.add(regionId); }
        if ("TODO_DISPATCH".equals(status)) {
            where.append(" AND w.status IN ('PENDING_DISPATCH','REWORKING') AND w.region_id_snapshot IN (SELECT a.region_id FROM app.effective_region_permissions p JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id WHERE p.user_id=? AND p.permission_code= 'WORK_ORDER_DISPATCH')");
            args.add(actor.id());
        } else if ("TODO_ACCEPT".equals(status)||"UNASSIGNED".equals(status)) {
            where.append(" AND ((w.status='PENDING_ACCEPTANCE' AND NOT EXISTS(SELECT FROM app.work_order_acceptance_current c WHERE c.work_order_id=w.id AND c.status='ACTIVE') AND w.region_id_snapshot IN (SELECT a.region_id FROM app.effective_region_permissions p JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id WHERE p.user_id=? AND p.permission_code= 'WORK_ORDER_ACCEPTANCE_MANAGE'))");
            args.add(actor.id());
            if ("TODO_ACCEPT".equals(status)) {
                where.append(" OR (EXISTS(SELECT FROM app.work_order_termination_requests t WHERE t.work_order_id=w.id AND t.status='PENDING' AND t.requested_by<>?) AND w.region_id_snapshot IN (SELECT a.region_id FROM app.effective_region_permissions p JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id WHERE p.user_id=? AND p.permission_code= 'WORK_ORDER_DISPATCH'))");
                args.add(actor.id()); args.add(actor.id());
            }
            where.append(")");
        } else if ("TERMINATION_SCOPE".equals(status)) where.append(" AND w.status IN ('PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING')");
        else if ("HISTORY".equals(status)) where.append(" AND w.status IN ('CLOSED','CANCELLED','TERMINATED')");
        else if (status != null && !status.isBlank()) { where.append(" AND w.status=?"); args.add(status); }
        if (priority != null && !priority.isBlank()) { where.append(" AND w.priority=?"); args.add(priority); }
        if (q != null && !q.isBlank()) {
            String search = required(q, 120);
            where.append(" AND (strpos(lower(w.work_order_no),lower(?))>0 OR strpos(lower(w.event_description),lower(?))>0 OR strpos(lower(w.facility_no_snapshot),lower(?))>0 OR strpos(lower(w.facility_name_snapshot),lower(?))>0 OR strpos(lower(w.region_name_snapshot),lower(?))>0)");
            for(int i=0;i<5;i++) args.add(search);
        }
        String from = """
            FROM app.work_orders w
            JOIN app.fault_categories fc ON fc.id=w.fault_category_id
            JOIN app.fault_category_versions gv ON gv.id=w.global_category_version_id
            LEFT JOIN app.work_order_acceptance_current ac ON ac.work_order_id=w.id
            LEFT JOIN app.work_order_acceptance_assignments aa
              ON aa.work_order_id=ac.work_order_id AND aa.id=ac.assignment_id
            """ + where;
        Long total = jdbc.queryForObject("SELECT count(*) " + from, Long.class, args.toArray());
        List<Object> queryArgs = new ArrayList<>(args);
        queryArgs.add(size); queryArgs.add((long)(page - 1) * size);
        List<Map<String,Object>> items = jdbc.queryForList("""
            SELECT w.id,w.work_order_no AS "workOrderNo",w.facility_id AS "facilityId",
              w.facility_no_snapshot AS "facilityNo",w.facility_name_snapshot AS "facilityName",
              w.region_id_snapshot AS "regionId",w.region_name_snapshot AS "regionName",
              w.facility_category_id AS "facilityCategoryId",
              w.facility_category_name_snapshot AS "facilityCategoryName",
              w.fault_category_id AS "faultCategoryId",fc.code AS "faultCategoryCode",gv.name AS "faultCategoryName",
              w.priority,w.status,COALESCE(aa.acceptor_user_id,w.current_acceptance_user_id) AS "acceptanceUserId",
              (SELECT count(*) FROM app.work_order_report_links l WHERE l.work_order_id=w.id AND l.status='ACTIVE') AS "linkedReportCount",
              app.business_time('order',w.id,w.created_at) AS "createdAt",w.updated_at AS "updatedAt",w.row_version AS "rowVersion"
            """ + from + " ORDER BY " + ("PENDING_ACCEPTANCE".equals(status)?"(ac.status IS DISTINCT FROM 'ACTIVE') DESC,":"") + "app.business_time('order',w.id,w.created_at) DESC,w.id DESC LIMIT ? OFFSET ?", queryArgs.toArray());
        return new Page(items, total == null ? 0 : total, page, size);
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public Map<String,Object> detail(AppUserPrincipal actor, long workOrderId) {
        authorize(actor, "WORK_ORDER_READ_SCOPED");
        OrderState order = order(workOrderId, false);
        requireRegion(actor, order.regionId(), "WORK_ORDER_READ_SCOPED");
        Map<String,Object> result = jdbc.query("""
            SELECT w.id,w.work_order_no AS "workOrderNo",w.facility_id AS "facilityId",
              w.facility_no_snapshot AS "facilityNo",w.facility_name_snapshot AS "facilityName",
              w.region_id_snapshot AS "regionId",w.region_name_snapshot AS "regionName",
              w.facility_category_id AS "facilityCategoryId",
              w.facility_category_name_snapshot AS "facilityCategoryName",
              w.fault_category_id AS "faultCategoryId",fc.code AS "faultCategoryCode",
              gv.name AS "faultCategoryName",w.global_category_version_id AS "globalCategoryVersionId",
              w.region_category_version_id AS "regionCategoryVersionId",
              w.qualification_requirement_set_id AS "qualificationRequirementSetId",
              w.event_description AS "eventDescription",
              w.priority,w.status,w.created_by AS "createdBy",creator.display_name AS "createdByName",
              w.current_technician_user_id AS "technicianUserId",technician.display_name AS "technicianName",
              COALESCE(aa.acceptor_user_id,w.current_acceptance_user_id) AS "acceptanceUserId",acceptor.display_name AS "acceptanceName",
              app.business_time('order',w.id,w.created_at) AS "createdAt",w.updated_at AS "updatedAt",w.row_version AS "rowVersion"
            FROM app.work_orders w
            JOIN app.fault_categories fc ON fc.id=w.fault_category_id
            JOIN app.fault_category_versions gv ON gv.id=w.global_category_version_id
            JOIN app.users creator ON creator.id=w.created_by
            LEFT JOIN app.users technician ON technician.id=w.current_technician_user_id
            LEFT JOIN app.work_order_acceptance_current ac ON ac.work_order_id=w.id
            LEFT JOIN app.work_order_acceptance_assignments aa
              ON aa.work_order_id=ac.work_order_id AND aa.id=ac.assignment_id
            LEFT JOIN app.users acceptor
              ON acceptor.id=COALESCE(aa.acceptor_user_id,w.current_acceptance_user_id)
            WHERE w.id=?
            """, rs -> {
                if (!rs.next()) throw new WorkOrderNotFoundException();
                Map<String,Object> row = new LinkedHashMap<>();
                for (String key : List.of("id","workOrderNo","facilityId","facilityNo","facilityName","regionId",
                    "regionName","facilityCategoryId","facilityCategoryName","faultCategoryId","faultCategoryCode","faultCategoryName",
                    "globalCategoryVersionId","regionCategoryVersionId","qualificationRequirementSetId","eventDescription","priority","status",
                    "createdBy","createdByName","technicianUserId","technicianName","acceptanceUserId","acceptanceName",
                    "createdAt","updatedAt","rowVersion")) row.put(key, rs.getObject(key));
                return row;
            }, workOrderId);
        result.put("reportLinks", jdbc.queryForList("""
            SELECT l.id AS "linkId",l.report_id AS "reportId",r.report_no AS "reportNo",
              r.reporter_user_id AS "reporterUserId",u.display_name AS "reporterName",
              r.submitted_at AS "submittedAt",r.observed_at AS "observedAt",r.description,
              s.status AS "reportStatus",s.row_version AS "reportRowVersion",
              l.link_type AS "linkType",l.status AS "linkStatus",
              l.link_reason AS "linkReason",l.linked_at AS "linkedAt",linked.display_name AS "linkedByName",
              l.revoked_at AS "revokedAt",l.revoke_reason AS "revokeReason"
            FROM app.work_order_report_links l
            JOIN app.fault_reports r ON r.id=l.report_id
            JOIN app.fault_report_state s ON s.report_id=r.id
            JOIN app.users u ON u.id=r.reporter_user_id
            JOIN app.users linked ON linked.id=l.linked_by
            WHERE l.work_order_id=? ORDER BY l.created_at,l.id
            """, workOrderId));
        result.put("priorityHistory", jdbc.queryForList("""
            SELECT h.id,h.old_priority AS "oldPriority",h.new_priority AS "newPriority",
              h.reason,h.created_at AS "createdAt",u.display_name AS "actorName"
            FROM app.work_order_priority_changes h JOIN app.users u ON u.id=h.actor_id
            WHERE h.work_order_id=? ORDER BY h.created_at,h.id
            """, workOrderId));
        result.put("linkCorrections", jdbc.queryForList("""
            SELECT c.id,c.report_id AS "reportId",r.report_no AS "reportNo",
              c.source_work_order_id AS "sourceWorkOrderId",source.work_order_no AS "sourceWorkOrderNo",
              c.target_work_order_id AS "targetWorkOrderId",target.work_order_no AS "targetWorkOrderNo",
              c.reason,c.created_at AS "createdAt",u.display_name AS "actorName"
            FROM app.work_order_link_corrections c
            JOIN app.fault_reports r ON r.id=c.report_id
            JOIN app.work_orders source ON source.id=c.source_work_order_id
            JOIN app.work_orders target ON target.id=c.target_work_order_id
            JOIN app.users u ON u.id=c.actor_id
            WHERE c.source_work_order_id=? OR c.target_work_order_id=?
            ORDER BY c.created_at,c.id
            """, workOrderId, workOrderId));
        result.put("events", jdbc.queryForList("""
            SELECT e.id,e.event_code AS "eventCode",e.details,e.created_at AS "createdAt",
              COALESCE(u.display_name,'系统') AS "actorName"
            FROM app.work_order_events e LEFT JOIN app.users u ON u.id=e.actor_id
            WHERE e.work_order_id=? ORDER BY e.created_at,e.id
            """, workOrderId));
        return result;
    }

    private Long currentQualificationRequirementSet(long globalCategoryVersionId) {
        // Share the same transaction lock with requirement-set publication without
        // granting UPDATE on the immutable category-version table.
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))",rs->null,
            "fault-category-qualification-requirements:"+globalCategoryVersionId);
        jdbc.query("""
            SELECT id FROM app.fault_category_versions WHERE id=?
            """,rs->{if(!rs.next())throw new WorkOrderNotFoundException();return rs.getLong(1);},globalCategoryVersionId);
        return jdbc.query("""
            SELECT id FROM app.fault_category_qualification_sets
            WHERE global_category_version_id=? AND status='CURRENT'
            """,rs->rs.next()?rs.getLong(1):null,globalCategoryVersionId);
    }

    @Transactional
    public Map<String,Object> create(AppUserPrincipal actor, String ifMatch, String idempotencyKey, CreateWorkOrder body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requirePermission(actor, "WORK_ORDER_CREATE");
        requirePermission(actor, "FAULT_REPORT_REVIEW");
        if (body == null || body.reportId() == null || body.acceptanceUserId() != null)
            throw new IllegalArgumentException("请提供报告，维修完成后才能指派验收人员。");
        String key = clientKey(idempotencyKey);
        String reason = required(body.reason(), 1000);
        String priority = priority(body.priority());
        long expected = version(ifMatch);
        String storedKey = "D3C:" + key;
        String digest = fingerprint(List.of(body.reportId(), expected, priority, reason,
            canonicalIds(body.reviewedCandidateIds())));
        lockIdempotency("work-order-create:" + actor.id() + ":" + key);
        Existing previous = findLinkByKey(actor.id(), storedKey);
        if (previous != null) {
            if (previous.reportId() != body.reportId() || !previous.digest().equals(digest))
                throw new CatalogAccess.CatalogConflictException();
            OrderState prior = order(previous.workOrderId(), false);
            ReportState priorReport = report(body.reportId(), false);
            requireRegion(actor, prior.regionId(), "WORK_ORDER_READ_SCOPED");
            requireRegion(actor, prior.regionId(), "WORK_ORDER_CREATE");
            requireRegion(actor, priorReport.regionId(), "FAULT_REPORT_REVIEW");
            return detail(actor, prior.id());
        }

        ReportState report = report(body.reportId(), true);
        requireRegion(actor, report.regionId(), "WORK_ORDER_CREATE");
        requireRegion(actor, report.regionId(), "FAULT_REPORT_REVIEW");
        if (!"UNDER_REVIEW".equals(report.status()) || report.facilityId() == null)
            throw new WorkOrderBusinessRuleException();
        if (report.rowVersion() != expected) throw new CatalogAccess.CatalogConflictException();

        lockCandidateScope(report.facilityId(), report.regionId(), report.facilityCategoryId(),
            reportFaultCategory(report.globalVersionId()));
        List<Long> currentCandidates = candidateIds(report);
        if (!currentCandidates.equals(canonicalIds(body.reviewedCandidateIds())))
            throw new CatalogAccess.CatalogConflictException();

        long faultCategoryId = reportFaultCategory(report.globalVersionId());
        FacilitySnapshot facility = facilitySnapshot(report);
        Long qualificationSetId = currentQualificationRequirementSet(report.globalVersionId());
        String workOrderNo = nextWorkOrderNo();
        Long workOrderId = jdbc.queryForObject("""
            INSERT INTO app.work_orders(work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,
              region_id_snapshot,region_name_snapshot,facility_category_id,facility_category_name_snapshot,
              fault_category_id,global_category_version_id,region_category_version_id,
              qualification_requirement_set_id,event_description,priority,created_by,current_acceptance_user_id)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) RETURNING id
            """, Long.class, workOrderNo, report.facilityId(), facility.facilityNo(), facility.facilityName(),
            report.regionId(), facility.regionName(), report.facilityCategoryId(), facility.facilityCategoryName(),
            faultCategoryId, report.globalVersionId(), report.regionVersionId(), qualificationSetId,
            report.description(), priority, actor.id(), (Long)null);

        Long linkId = insertLink(workOrderId, report.id(), "INITIAL", actor.id(), reason, storedKey, digest);
        transitionReportToLinked(actor.id(), report, workOrderId, "CREATE_WORK_ORDER", reason, "D3R:" + key, digest);
        event(workOrderId, "WORK_ORDER_CREATED", actor.id(), Map.of(
            "workOrderNo", workOrderNo, "reportId", report.id(), "priority", priority,
            "initialLinkId", linkId));
        event(workOrderId, "REPORT_LINKED", actor.id(), Map.of("reportId", report.id(), "linkType", "INITIAL"));
        audit(actor.id(), "WORK_ORDER_CREATE", workOrderId, Map.of(
            "workOrderNo", workOrderNo, "reportId", report.id(), "priority", priority, "reason", reason));
        return detail(actor, workOrderId);
    }

    @Transactional
    public Map<String,Object> linkExisting(AppUserPrincipal actor, long workOrderId, String ifMatch,
        String idempotencyKey, LinkReport body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requirePermission(actor, "WORK_ORDER_LINK");
        requirePermission(actor, "FAULT_REPORT_REVIEW");
        if (body == null || body.reportId() == null) throw new IllegalArgumentException("A report is required.");
        String key = clientKey(idempotencyKey);
        String reason = required(body.reason(), 1000);
        long expected = version(ifMatch);
        String storedKey = "D3L:" + key;
        String digest = fingerprint(List.of(workOrderId, body.reportId(), expected, reason));
        lockIdempotency("work-order-link:" + actor.id() + ":" + key);
        Existing previous = findLinkByKey(actor.id(), storedKey);
        if (previous != null) {
            if (previous.reportId() != body.reportId() || previous.workOrderId() != workOrderId
                || !previous.digest().equals(digest)) throw new CatalogAccess.CatalogConflictException();
            OrderState prior = order(workOrderId, false);
            ReportState priorReport = report(body.reportId(), false);
            requireRegion(actor, prior.regionId(), "WORK_ORDER_READ_SCOPED");
            requireRegion(actor, prior.regionId(), "WORK_ORDER_LINK");
            requireRegion(actor, priorReport.regionId(), "FAULT_REPORT_REVIEW");
            return Map.of("id", previous.id(), "workOrderId", workOrderId, "reportId", body.reportId());
        }

        ReportState report = report(body.reportId(), true);
        requireRegion(actor, report.regionId(), "FAULT_REPORT_REVIEW");
        if (!"UNDER_REVIEW".equals(report.status()) || report.facilityId() == null)
            throw new WorkOrderBusinessRuleException();
        if (report.rowVersion() != expected) throw new CatalogAccess.CatalogConflictException();
        OrderState order = order(workOrderId, true);
        requireRegion(actor, order.regionId(), "WORK_ORDER_LINK");
        requireMatching(report, order);
        if (!ACTIVE_STATUSES.contains(order.status())) throw new CatalogAccess.CatalogConflictException();

        Long linkId = insertLink(workOrderId, report.id(), "ADDITIONAL", actor.id(), reason, storedKey, digest);
        transitionReportToLinked(actor.id(), report, workOrderId, "LINK_EXISTING", reason, "D3R:" + key, digest);
        event(workOrderId, "REPORT_LINKED", actor.id(), Map.of("reportId", report.id(), "linkType", "ADDITIONAL"));
        audit(actor.id(), "WORK_ORDER_REPORT_LINK", workOrderId, Map.of("reportId", report.id(), "linkId", linkId, "reason", reason));
        return Map.of("id", linkId, "workOrderId", workOrderId, "reportId", report.id());
    }

    @Transactional
    public Map<String,Object> correctLink(AppUserPrincipal actor, long sourceLinkId, String ifMatch,
        String idempotencyKey, CorrectLink body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requirePermission(actor, "WORK_ORDER_CORRECT");
        requirePermission(actor, "FAULT_REPORT_REVIEW");
        if (body == null || body.targetWorkOrderId() == null) throw new IllegalArgumentException("A target work order is required.");
        String key = clientKey(idempotencyKey);
        String reason = required(body.reason(), 1000);
        long expected = version(ifMatch);
        String storedKey = "D3X:" + key;
        String digest = fingerprint(List.of(sourceLinkId, body.targetWorkOrderId(), expected, reason));
        lockIdempotency("work-order-correction:" + actor.id() + ":" + key);
        Existing previous = findCorrectionByKey(actor.id(), storedKey);
        if (previous != null) {
            if (previous.reportId() != sourceLinkId || previous.workOrderId() != body.targetWorkOrderId()
                || !previous.digest().equals(digest)) throw new CatalogAccess.CatalogConflictException();
            ReportState priorReport = report(correctionReportId(previous.id()), false);
            requireRegion(actor, priorReport.regionId(), "FAULT_REPORT_REVIEW");
            requireRegion(actor, priorReport.regionId(), "WORK_ORDER_CORRECT");
            return Map.of("id", previous.id(), "sourceLinkId", sourceLinkId, "targetWorkOrderId", body.targetWorkOrderId());
        }

        LinkState source = jdbc.query("""
            SELECT l.id,l.report_id,l.work_order_id,l.status
            FROM app.work_order_report_links l WHERE l.id=? FOR UPDATE
            """, rs -> {
                if (!rs.next()) throw new WorkOrderNotFoundException();
                return new LinkState(rs.getLong(1), rs.getLong(2), rs.getLong(3), rs.getString(4));
            }, sourceLinkId);
        ReportState report = report(source.reportId(), true);
        requireRegion(actor, report.regionId(), "FAULT_REPORT_REVIEW");
        requireRegion(actor, report.regionId(), "WORK_ORDER_CORRECT");
        if (!"ACTIVE".equals(source.status())
            || !"LINKED_TO_WORK_ORDER".equals(report.status()) || report.rowVersion() != expected)
            throw new CatalogAccess.CatalogConflictException();
        OrderState oldOrder = order(source.workOrderId(), true);
        OrderState newOrder = order(body.targetWorkOrderId(), true);
        requireRegion(actor, oldOrder.regionId(), "WORK_ORDER_CORRECT");
        requireRegion(actor, newOrder.regionId(), "WORK_ORDER_CORRECT");
        if (oldOrder.id() == newOrder.id() || !ACTIVE_STATUSES.contains(newOrder.status()))
            throw new CatalogAccess.CatalogConflictException();
        requireMatching(report, newOrder);

        int revoked = jdbc.update("""
            UPDATE app.work_order_report_links
            SET status='REVOKED',revoked_by=?,revoked_at=clock_timestamp(),revoke_reason=?
            WHERE id=? AND status='ACTIVE'
            """, actor.id(), reason, sourceLinkId);
        if (revoked != 1) throw new CatalogAccess.CatalogConflictException();
        String replacementKey = "D3XT:" + key;
        Long targetLinkId = insertLink(newOrder.id(), report.id(), "CORRECTION", actor.id(), reason,
            replacementKey, digest);
        Long correctionId = jdbc.queryForObject("""
            INSERT INTO app.work_order_link_corrections(report_id,source_work_order_id,target_work_order_id,
              source_link_id,target_link_id,reason,actor_id,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?,?,?,?) RETURNING id
            """, Long.class, report.id(), oldOrder.id(), newOrder.id(), sourceLinkId, targetLinkId,
            reason, actor.id(), storedKey, digest);
        event(oldOrder.id(), "REPORT_LINK_CORRECTED", actor.id(), Map.of(
            "correctionId", correctionId, "reportId", report.id(), "targetWorkOrderId", newOrder.id()));
        event(newOrder.id(), "REPORT_LINK_CORRECTED", actor.id(), Map.of(
            "correctionId", correctionId, "reportId", report.id(), "sourceWorkOrderId", oldOrder.id()));
        audit(actor.id(), "WORK_ORDER_LINK_CORRECT", report.id(), Map.of(
            "sourceWorkOrderId", oldOrder.id(), "targetWorkOrderId", newOrder.id(),
            "sourceLinkId", sourceLinkId, "targetLinkId", targetLinkId, "reason", reason));
        return Map.of("id", correctionId, "reportId", report.id(), "sourceWorkOrderId", oldOrder.id(),
            "targetWorkOrderId", newOrder.id(), "sourceLinkId", sourceLinkId, "targetLinkId", targetLinkId);
    }

    @Transactional
    public Map<String,Object> changePriority(AppUserPrincipal actor, long workOrderId, String ifMatch,
        String idempotencyKey, ChangePriority body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requirePermission(actor, "WORK_ORDER_PRIORITY_MANAGE");
        if (body == null) throw new IllegalArgumentException("A priority payload is required.");
        String key = clientKey(idempotencyKey);
        String nextPriority = priority(body.newPriority());
        String reason = required(body.reason(), 1000);
        long expected = version(ifMatch);
        String storedKey = "D3P:" + key;
        String digest = fingerprint(List.of(workOrderId, expected, nextPriority, reason));
        lockIdempotency("work-order-priority:" + actor.id() + ":" + key);
        Existing previous = findPriorityByKey(actor.id(), storedKey);
        if (previous != null) {
            if (previous.workOrderId() != workOrderId || !previous.digest().equals(digest))
                throw new CatalogAccess.CatalogConflictException();
            OrderState prior = order(workOrderId, false);
            requireRegion(actor, prior.regionId(), "WORK_ORDER_READ_SCOPED");
            requireRegion(actor, prior.regionId(), "WORK_ORDER_PRIORITY_MANAGE");
            return Map.of("id", previous.id(), "workOrderId", workOrderId, "priority", nextPriority,
                "rowVersion", prior.rowVersion());
        }
        OrderState current = order(workOrderId, true);
        requireRegion(actor, current.regionId(), "WORK_ORDER_PRIORITY_MANAGE");
        if (current.rowVersion() != expected || !ACTIVE_STATUSES.contains(current.status())
            || current.priority().equals(nextPriority)) throw new CatalogAccess.CatalogConflictException();

        Long changeId = jdbc.queryForObject("""
            INSERT INTO app.work_order_priority_changes(work_order_id,old_priority,new_priority,reason,
              actor_id,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?,?) RETURNING id
            """, Long.class, workOrderId, current.priority(), nextPriority, reason, actor.id(), storedKey, digest);
        int updated = jdbc.update("""
            UPDATE app.work_orders SET priority=?,row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND row_version=?
            """, nextPriority, workOrderId, expected);
        if (updated != 1) throw new CatalogAccess.CatalogConflictException();
        event(workOrderId, "PRIORITY_CHANGED", actor.id(), Map.of(
            "changeId", changeId, "oldPriority", current.priority(), "newPriority", nextPriority, "reason", reason));
        audit(actor.id(), "WORK_ORDER_PRIORITY_CHANGE", workOrderId, Map.of(
            "oldPriority", current.priority(), "newPriority", nextPriority, "reason", reason));
        return Map.of("id", changeId, "workOrderId", workOrderId, "oldPriority", current.priority(),
            "newPriority", nextPriority, "rowVersion", expected + 1);
    }

    private ReportState report(long id, boolean lock) {
        String sql = """
            SELECT r.id,r.reporter_user_id,COALESCE(s.verified_region_id,r.original_region_id),
              COALESCE(s.verified_facility_id,r.original_facility_id),r.facility_category_id,
              r.original_global_category_version_id,
              COALESCE(s.verified_region_category_version_id,r.original_region_category_version_id),
              s.status,s.row_version,r.observed_at,r.description
            FROM app.fault_reports r JOIN app.fault_report_state s ON s.report_id=r.id
            WHERE r.id=?
            """ + (lock ? " FOR UPDATE OF s" : "");
        return jdbc.query(sql, rs -> {
            if (!rs.next()) throw new WorkOrderNotFoundException();
            return new ReportState(rs.getLong(1),rs.getLong(2),rs.getLong(3),
                (Long)rs.getObject(4),rs.getLong(5),rs.getLong(6),(Long)rs.getObject(7),
                rs.getString(8),rs.getLong(9),rs.getTimestamp(10).toInstant(),rs.getString(11));
        }, id);
    }

    private OrderState order(long id, boolean lock) {
        String sql = """
            SELECT id,work_order_no,facility_id,region_id_snapshot,facility_category_id,fault_category_id,
              global_category_version_id,region_category_version_id,status,priority,row_version
            FROM app.work_orders WHERE id=?
            """ + (lock ? " FOR UPDATE" : "");
        return jdbc.query(sql, rs -> {
            if (!rs.next()) throw new WorkOrderNotFoundException();
            return new OrderState(rs.getLong(1),rs.getString(2),rs.getLong(3),rs.getLong(4),rs.getLong(5),
                rs.getLong(6),rs.getLong(7),(Long)rs.getObject(8),rs.getString(9),rs.getString(10),rs.getLong(11));
        }, id);
    }

    private List<Map<String,Object>> candidateRows(ReportState report) {
        long categoryId = reportFaultCategory(report.globalVersionId());
        return jdbc.queryForList("""
            SELECT w.id AS "workOrderId",w.work_order_no AS "workOrderNo",w.status,w.priority,
              app.business_time('order',w.id,w.created_at) AS "createdAt",w.event_description AS "eventDescription",
              w.facility_no_snapshot AS "facilityNo",w.facility_name_snapshot AS "facilityName",
              (SELECT count(*) FROM app.work_order_report_links l WHERE l.work_order_id=w.id AND l.status='ACTIVE') AS "linkedReportCount",
              ABS(EXTRACT(EPOCH FROM (app.business_time('order',w.id,w.created_at)-?))) AS "timeDistanceSeconds"
            FROM app.work_orders w
            WHERE w.facility_id=? AND w.region_id_snapshot=? AND w.facility_category_id=? AND w.fault_category_id=?
              AND w.status IN ('PENDING_DISPATCH','DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING')
            ORDER BY ABS(EXTRACT(EPOCH FROM (app.business_time('order',w.id,w.created_at)-?))),app.business_time('order',w.id,w.created_at) DESC,w.id DESC
            """, Timestamp.from(report.observedAt()), report.facilityId(), report.regionId(),
            report.facilityCategoryId(), categoryId, Timestamp.from(report.observedAt()));
    }

    private List<Long> candidateIds(ReportState report) {
        return candidateRows(report).stream().map(row -> ((Number)row.get("workOrderId")).longValue()).sorted().toList();
    }

    private void lockIdempotency(String scope) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))", rs -> {
            if (rs.next()) rs.getObject(1);
            return null;
        }, scope);
    }

    private void lockCandidateScope(long facilityId, long regionId, long facilityCategoryId, long faultCategoryId) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))", rs -> null,
            "work-order-candidate:" + facilityId + ":" + regionId + ":" + facilityCategoryId + ":" + faultCategoryId);
    }

    private FacilitySnapshot facilitySnapshot(ReportState report) {
        return jdbc.query("""
            SELECT f.facility_no,f.name,r.region_name,fc.name
            FROM app.facilities f
            JOIN app.regions r ON r.id=?
            JOIN app.facility_categories fc ON fc.id=?
            WHERE f.id=?
            FOR SHARE OF f,r,fc
            """, rs -> {
                if (!rs.next()) throw new WorkOrderBusinessRuleException();
                return new FacilitySnapshot(rs.getString(1),rs.getString(2),rs.getString(3),rs.getString(4));
            }, report.regionId(), report.facilityCategoryId(), report.facilityId());
    }

    private long reportFaultCategory(long globalVersionId) {
        Long category = jdbc.queryForObject("SELECT category_id FROM app.fault_category_versions WHERE id=?",
            Long.class, globalVersionId);
        if (category == null) throw new WorkOrderBusinessRuleException();
        return category;
    }

    private void requireAcceptor(long userId, long regionId) {
        Boolean valid = jdbc.query("""
            SELECT EXISTS(
              SELECT 1 FROM app.users u
              JOIN app.user_region_memberships m ON m.user_id=u.id AND m.membership_type='SERVICE_AREA'
              JOIN app.active_region_ancestry a ON a.region_id=? AND a.ancestor_id=m.region_id
              WHERE u.id=? AND u.role_code='ACCEPTOR' AND u.status='ACTIVE'
            )
            """, rs -> rs.next() && rs.getBoolean(1), regionId, userId);
        if (!Boolean.TRUE.equals(valid)) throw new WorkOrderBusinessRuleException();
    }

    private void requireMatching(ReportState report, OrderState order) {
        if (report.facilityId() == null || report.facilityId() != order.facilityId()
            || report.regionId() != order.regionId() || report.facilityCategoryId() != order.facilityCategoryId()
            || reportFaultCategory(report.globalVersionId()) != order.faultCategoryId())
            throw new WorkOrderBusinessRuleException();
    }

    private Long insertLink(long orderId, long reportId, String type, long actorId,
        String reason, String key, String digest) {
        return jdbc.queryForObject("""
            INSERT INTO app.work_order_report_links(work_order_id,report_id,link_type,linked_by,
              link_reason,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?,?) RETURNING id
            """, Long.class, orderId, reportId, type, actorId, reason, key, digest);
    }

    private void transitionReportToLinked(long actorId, ReportState report, long workOrderId,
        String decision, String reason, String reviewKey, String digest) {
        Map<String,Object> before = Map.of("status", report.status(), "rowVersion", report.rowVersion());
        Map<String,Object> after = new LinkedHashMap<>();
        after.put("status", "LINKED_TO_WORK_ORDER");
        after.put("workOrderId", workOrderId);
        after.put("rowVersion", report.rowVersion() + 1);
        Long reviewId = jdbc.queryForObject("""
            INSERT INTO app.fault_report_reviews(report_id,actor_id,decision,old_status,new_status,reason,
              before_values,after_values,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?,?::jsonb,?::jsonb,?,?) RETURNING id
            """, Long.class, report.id(), actorId, decision, report.status(), "LINKED_TO_WORK_ORDER",
            reason, serialize(before), serialize(after), reviewKey, digest);
        int updated = jdbc.update("""
            UPDATE app.fault_report_state SET status='LINKED_TO_WORK_ORDER',
              row_version=row_version+1,updated_at=CURRENT_TIMESTAMP
            WHERE report_id=? AND row_version=? AND status='UNDER_REVIEW'
            """, report.id(), report.rowVersion());
        if (updated != 1) throw new CatalogAccess.CatalogConflictException();
        audit(actorId, "FAULT_REPORT_LINK_WORK_ORDER", report.id(), Map.of(
            "workOrderId", workOrderId, "reviewId", reviewId, "decision", decision));
    }

    private Existing findLinkByKey(long actorId, String key) {
        return jdbc.query("""
            SELECT id,work_order_id,report_id,request_digest FROM app.work_order_report_links
            WHERE linked_by=? AND idempotency_key=?
            """, rs -> rs.next() ? new Existing(rs.getLong(1),rs.getLong(2),rs.getLong(3),rs.getString(4)) : null,
            actorId, key);
    }

    private Existing findCorrectionByKey(long actorId, String key) {
        return jdbc.query("""
            SELECT id,target_work_order_id,source_link_id,request_digest FROM app.work_order_link_corrections
            WHERE actor_id=? AND idempotency_key=?
            """, rs -> rs.next() ? new Existing(rs.getLong(1),rs.getLong(2),rs.getLong(3),rs.getString(4)) : null,
            actorId, key);
    }

    private long correctionReportId(long correctionId) {
        Long reportId = jdbc.queryForObject("SELECT report_id FROM app.work_order_link_corrections WHERE id=?",
            Long.class, correctionId);
        if (reportId == null) throw new WorkOrderNotFoundException();
        return reportId;
    }

    private Existing findPriorityByKey(long actorId, String key) {
        return jdbc.query("""
            SELECT id,work_order_id,work_order_id,request_digest FROM app.work_order_priority_changes
            WHERE actor_id=? AND idempotency_key=?
            """, rs -> rs.next() ? new Existing(rs.getLong(1),rs.getLong(2),rs.getLong(3),rs.getString(4)) : null,
            actorId, key);
    }

    private String nextWorkOrderNo() {
        Long number = jdbc.queryForObject("SELECT nextval('app.work_order_number_seq')", Long.class);
        return "WO-" + LocalDate.now(ZoneOffset.UTC).format(NUMBER_DATE) + "-" + String.format("%08d", number);
    }

    private void event(long orderId, String code, long actorId, Map<String,Object> details) {
        jdbc.update("""
            INSERT INTO app.work_order_events(work_order_id,event_code,actor_id,details)
            VALUES (?,?,?,?::jsonb)
            """, orderId, code, actorId, serialize(details));
    }

    private void audit(long actorId, String action, long resourceId, Map<String,Object> details) {
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,?,'WORK_ORDER',?,'SUCCESS',?::jsonb || ?::jsonb)
            """, actorId, action, Long.toString(resourceId), serialize(details), com.webcoursetask.platform.auth.AuthAuditService.context());
    }

    private void authorize(AppUserPrincipal actor, String permission) {
        authorization.assertCurrentActor(actor);
        requirePermission(actor, permission);
    }

    private void requirePermission(AppUserPrincipal actor, String permission) {
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN || !authorization.hasPermission(actor.id(), permission))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Work-order permission required.");
    }

    private void requireRegion(AppUserPrincipal actor, long regionId, String permission) {
        if (!authorization.canAccessRegion(actor.id(), regionId, permission))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private void appendIn(StringBuilder where, List<Object> args, String column, List<Long> ids) {
        if (ids.isEmpty()) { where.append(" AND 1=0"); return; }
        where.append(" AND ").append(column).append(" IN (")
            .append(String.join(",", java.util.Collections.nCopies(ids.size(), "?"))).append(")");
        args.addAll(ids);
    }

    private List<Long> canonicalIds(List<Long> ids) {
        if (ids == null || ids.isEmpty()) return List.of();
        if (ids.stream().anyMatch(id -> id == null || id <= 0)) throw new IllegalArgumentException("Invalid candidate identifier.");
        return ids.stream().distinct().sorted().toList();
    }

    private String priority(String value) {
        if (value == null || !List.of("NORMAL","HIGH","URGENT").contains(value))
            throw new IllegalArgumentException("Invalid work-order priority.");
        return value;
    }

    private String clientKey(String value) {
        if (value == null || !value.matches("[A-Za-z0-9._:-]{8,64}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private long version(String value) {
        if (value == null || value.isBlank()) throw new WorkOrderPreconditionException();
        if (!value.matches("\\\"[0-9]{1,18}\\\""))
            throw new IllegalArgumentException("A strong numeric If-Match is required.");
        return Long.parseLong(value.substring(1,value.length()-1));
    }

    private String required(String value, int max) {
        if (value == null || value.isBlank() || value.trim().length() > max
            || value.chars().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("Required text is invalid.");
        return value.trim();
    }

    private String fingerprint(Object value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(json.writeValueAsBytes(value)));
        } catch (Exception ex) {
            throw new IllegalStateException("Unable to fingerprint work-order request.", ex);
        }
    }

    private String serialize(Object value) {
        try { return json.writeValueAsString(value); }
        catch (Exception ex) { throw new IllegalArgumentException("Unable to serialize work-order history."); }
    }

    public static class WorkOrderNotFoundException extends RuntimeException {}
    public static class WorkOrderPreconditionException extends RuntimeException {}
    public static class WorkOrderBusinessRuleException extends RuntimeException {}
}
