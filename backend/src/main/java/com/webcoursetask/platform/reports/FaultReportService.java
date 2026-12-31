package com.webcoursetask.platform.reports;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.webcoursetask.platform.catalog.CatalogAccess;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Service
public class FaultReportService {
    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final ObjectMapper json;

    public FaultReportService(JdbcTemplate jdbc, RegionAuthorizationService authorization, ObjectMapper json) {
        this.jdbc = jdbc;
        this.authorization = authorization;
        this.json = json;
    }

    public record CreateReport(Long facilityId, Long regionId, Long facilityCategoryId,
        Long globalCategoryVersionId, Long regionCategoryVersionId, Instant observedAt,
        String locationText, String componentText, String description) {}
    public record Supplement(String content) {}
    public record Review(String decision, String reason, String internalNote,
        String publicRejectReason, Long verifiedFacilityId) {}
    public record Page(List<Map<String,Object>> items, long total, int page, int size) {}
    private record CategorySelection(long globalVersionId, Long regionVersionId) {}
    private record FacilitySnapshot(long id, long regionId, long categoryId, String locationText) {}
    private record State(long reportId, long reporterId, long originalRegionId, Long originalFacilityId,
        Long facilityCategoryId, Long globalCategoryVersionId, Long regionCategoryVersionId,
        String status, long rowVersion, Long verifiedRegionId, Long verifiedFacilityId, Long verifiedRegionCategoryVersionId) {}
    private record Idempotent(long id, long reportId, String digest, String status, Long rowVersion) {}

    private static final String SUMMARY_COLUMNS = """
        r.id,r.report_no AS "reportNo",app.business_time('report',r.id,r.submitted_at) AS "submittedAt",least(r.observed_at,app.business_time('report',r.id,r.submitted_at)-interval '5 minutes') AS "observedAt",
        r.original_region_id AS "originalRegionId",rg.region_name AS "originalRegionName",
        r.original_facility_id AS "originalFacilityId",ofac.facility_no AS "originalFacilityNo",
        ofac.name AS "originalFacilityName",s.verified_facility_id AS "verifiedFacilityId",
        vfac.facility_no AS "verifiedFacilityNo",vfac.name AS "verifiedFacilityName",
        r.facility_category_id AS "facilityCategoryId",fc.name AS "facilityCategoryName",
        r.original_global_category_version_id AS "globalCategoryVersionId",gv.name AS "globalCategoryName",gv.severity_reference AS "severityReference",
        r.original_region_category_version_id AS "regionCategoryVersionId",rv.name AS "regionCategoryName",
        r.location_text AS "locationText",r.component_text AS "componentText",r.description,
        (SELECT l.link_type FROM app.work_order_report_links l WHERE l.report_id=r.id AND l.status='ACTIVE' LIMIT 1) AS "linkType",
        s.status,s.row_version AS "rowVersion",s.verified_region_id AS "verifiedRegionId",
        s.verified_region_category_version_id AS "verifiedRegionCategoryVersionId"
        """;
    private static final String SUMMARY_FROM = """
        FROM app.fault_reports r
        JOIN app.fault_report_state s ON s.report_id=r.id
        JOIN app.regions rg ON rg.id=r.original_region_id
        LEFT JOIN app.facilities ofac ON ofac.id=r.original_facility_id
        LEFT JOIN app.facilities vfac ON vfac.id=s.verified_facility_id
        LEFT JOIN app.facility_categories fc ON fc.id=r.facility_category_id
        JOIN app.fault_category_versions gv ON gv.id=r.original_global_category_version_id
        LEFT JOIN app.region_fault_category_versions rv ON rv.id=r.original_region_category_version_id
        """;

    @Transactional(isolation = Isolation.READ_COMMITTED)
    public Map<String,Object> create(AppUserPrincipal actor, String idempotencyKey, CreateReport body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requireCampusPermission(actor, "FAULT_REPORT_CREATE");
        if (body == null) throw new IllegalArgumentException("A report payload is required.");
        String key = key(idempotencyKey);
        String digest = fingerprint(body);
        lockIdempotency("fault-report-create:" + actor.id() + ":" + key);
        Idempotent previous = findCreateIdempotency(actor.id(), key);
        if (previous != null) {
            if (!previous.digest().equals(digest)) throw new CatalogAccess.CatalogConflictException();
            return receipt(previous.reportId());
        }

        if (body.observedAt() == null || body.observedAt().isAfter(Instant.now().plusSeconds(300)))
            throw new IllegalArgumentException("A valid observation time is required.");
        String description = required(body.description(), 3000);
        String component = optional(body.componentText(), 120);

        long regionId;
        Long facilityId;
        Long facilityCategoryId;
        String locationText;
        if (body.facilityId() != null) {
            if (body.regionId() != null || body.facilityCategoryId() != null)
                throw new IllegalArgumentException("Region and facility category are derived from the selected facility.");
            FacilitySnapshot facility = publicFacility(body.facilityId());
            regionId = facility.regionId();
            requirePublicLeafRegion(regionId);
            facilityId = facility.id();
            facilityCategoryId = facility.categoryId();
            locationText = facility.locationText();
        } else {
            if (body.regionId() == null || body.facilityCategoryId() == null)
                throw new IllegalArgumentException("Choose a public leaf region and facility category when no facility is available.");
            regionId = body.regionId();
            facilityId = null;
            facilityCategoryId = body.facilityCategoryId();
            requirePublicLeafRegion(regionId);
            requireActiveFacilityCategory(facilityCategoryId);
            locationText = required(body.locationText(), 300);
        }

        CategorySelection category = category(regionId, body.globalCategoryVersionId(), body.regionCategoryVersionId());
        String status = facilityId == null ? "PENDING_FACILITY_VERIFICATION" : "PENDING_REVIEW";
        Long reportId = jdbc.queryForObject("""
            INSERT INTO app.fault_reports(reporter_user_id,observed_at,original_region_id,original_facility_id,
              facility_category_id,original_global_category_version_id,original_region_category_version_id,
              location_text,component_text,description)
            VALUES(?,?,?,?,?,?,?,?,?,?) RETURNING id
            """, Long.class, actor.id(), Timestamp.from(body.observedAt()), regionId, facilityId,
            facilityCategoryId, category.globalVersionId(), category.regionVersionId(),
            locationText, component, description);
        jdbc.update("INSERT INTO app.fault_report_state(report_id,status) VALUES (?,?)", reportId, status);
        jdbc.update("""
            INSERT INTO app.fault_report_idempotency(actor_id,idempotency_key,request_digest,report_id)
            VALUES (?,?,?,?)
            """, actor.id(), key, digest, reportId);
        audit(actor.id(), "FAULT_REPORT_CREATE", reportId, Map.of("status", status, "regionId", regionId));
        jdbc.update("""
            INSERT INTO app.user_notifications(recipient_user_id,category_code,notification_code,title,message,resource_type,resource_id,deduplication_key)
            SELECT DISTINCT p.user_id,'SYSTEM','FAULT_REPORT_CREATED','收到新的故障报告','请前往故障报告审核查看新上报的故障。','FAULT_REPORT',?,?
            FROM app.effective_region_permissions p
            JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
            JOIN app.users u ON u.id=p.user_id AND u.status='ACTIVE' AND u.role_code='BUSINESS_ADMIN'
            WHERE a.region_id=? AND p.permission_code='FAULT_REPORT_REVIEW'
            ON CONFLICT(recipient_user_id,deduplication_key) DO NOTHING
            """,reportId,"report-created:"+reportId,regionId);
        jdbc.update("""
            INSERT INTO app.user_notifications(recipient_user_id,category_code,notification_code,title,message,resource_type,resource_id,deduplication_key)
            VALUES (?,'SYSTEM','FAULT_REPORT_CREATED','故障上报成功',?,'FAULT_REPORT',?,?)
            ON CONFLICT(recipient_user_id,deduplication_key) DO NOTHING
            """, actor.id(),"已收到你的故障报告 RPT-"+reportId+"，请在我的报告中查看处理进度。",reportId,"report-received:"+reportId);
        return receipt(reportId);
    }

    @Transactional(readOnly=true, isolation=Isolation.REPEATABLE_READ)
    public List<Long> related(AppUserPrincipal actor,long facilityId) {
        authorization.assertCurrentActor(actor);
        requireCampusPermission(actor, "FAULT_REPORT_READ_OWN");
        return jdbc.queryForList("""
            SELECT r.id FROM app.fault_reports r JOIN app.fault_report_state s ON s.report_id=r.id
            WHERE r.reporter_user_id=? AND coalesce(s.verified_facility_id,r.original_facility_id)=?
              AND (s.status IN ('PENDING_REVIEW','UNDER_REVIEW','PENDING_FACILITY_VERIFICATION') OR EXISTS(
                SELECT FROM app.work_order_report_links l JOIN app.work_orders w ON w.id=l.work_order_id
                WHERE l.report_id=r.id AND l.status='ACTIVE' AND w.status NOT IN ('CANCELLED','CLOSED','TERMINATED')))
            ORDER BY r.id DESC LIMIT 1
            """,Long.class,actor.id(),facilityId);
    }

    @Transactional(readOnly=true, isolation=Isolation.REPEATABLE_READ)
    public Page list(AppUserPrincipal actor, Long regionId, String status, String q, int page, int size) {
        authorization.assertCurrentActor(actor);
        if (page < 1 || page > 10000 || size < 1 || size > 100) throw new IllegalArgumentException("Invalid pagination.");
        StringBuilder where = new StringBuilder(" WHERE 1=1 ");
        List<Object> args = new ArrayList<>();
        if (actor.roleCode() == RoleCode.CAMPUS_USER) {
            requireCampusPermission(actor, "FAULT_REPORT_READ_OWN");
            where.append(" AND r.reporter_user_id=?");
            args.add(actor.id());
        } else if (actor.roleCode() == RoleCode.BUSINESS_ADMIN) {
            requireAdminRead(actor);
            where.append(adminScopePredicate());
            args.add(actor.id()); args.add(actor.id());
        } else {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Report access is not available for this role.");
        }
        if (regionId != null) {
            if (actor.roleCode() == RoleCode.BUSINESS_ADMIN && !canAdminReadRegion(actor, regionId))
                throw new RegionAuthorizationService.RegionScopeDeniedException();
            where.append(" AND EXISTS(SELECT 1 FROM app.active_region_ancestry a WHERE a.region_id=r.original_region_id AND a.ancestor_id=?)");
            args.add(regionId);
        }
        if ("TODO".equals(status) && actor.roleCode()==RoleCode.BUSINESS_ADMIN) {
            where.append(" AND s.status IN ('PENDING_REVIEW','UNDER_REVIEW','PENDING_FACILITY_VERIFICATION') AND r.original_region_id IN (SELECT a.region_id FROM app.effective_region_permissions p JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id WHERE p.user_id=? AND p.permission_code= 'FAULT_REPORT_REVIEW') AND coalesce(s.verified_region_id,r.original_region_id) IN (SELECT a.region_id FROM app.effective_region_permissions p JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id WHERE p.user_id=? AND p.permission_code= 'FAULT_REPORT_REVIEW')");
            args.add(actor.id()); args.add(actor.id());
        } else if ("INDEPENDENT".equals(status)||"ADDITIONAL".equals(status)){
            where.append(" AND s.status='LINKED_TO_WORK_ORDER' AND EXISTS (SELECT 1 FROM app.work_order_report_links l WHERE l.report_id=r.id AND l.status='ACTIVE' AND (l.link_type='INITIAL')=?)");
            args.add("INDEPENDENT".equals(status));
        } else if (status != null && !status.isBlank()) {
            if (!List.of("PENDING_FACILITY_VERIFICATION","PENDING_REVIEW","UNDER_REVIEW","LINKED_TO_WORK_ORDER","REJECTED").contains(status))
                throw new IllegalArgumentException("Invalid report status.");
            where.append(" AND s.status=?");
            args.add(status);
        }
        if (q != null && !q.isBlank()) {
            String search = required(q, 120);
            where.append(" AND (strpos(lower(r.report_no),lower(?))>0 OR strpos(lower(r.description),lower(?))>0)");
            args.add(search); args.add(search);
        }
        String predicate = where.toString();
        Long total = jdbc.queryForObject("SELECT count(*) " + SUMMARY_FROM + predicate, Long.class, args.toArray());
        args.add(size); args.add((long)(page - 1) * size);
        List<Map<String,Object>> items = jdbc.queryForList("SELECT " + SUMMARY_COLUMNS + SUMMARY_FROM + predicate
            + " ORDER BY app.business_time('report',r.id,r.submitted_at) DESC,r.id DESC LIMIT ? OFFSET ?", args.toArray());
        return new Page(items, total == null ? 0 : total, page, size);
    }

    @Transactional(readOnly=true, isolation=Isolation.REPEATABLE_READ)
    public Map<String,Object> detail(AppUserPrincipal actor, long reportId) {
        authorization.assertCurrentActor(actor);
        boolean admin = actor.roleCode() == RoleCode.BUSINESS_ADMIN;
        if (!admin && actor.roleCode() != RoleCode.CAMPUS_USER)
            throw new RegionAuthorizationService.RegionAccessDeniedException("Report access is not available for this role.");
        if (admin) requireAdminRead(actor); else requireCampusPermission(actor, "FAULT_REPORT_READ_OWN");

        List<Map<String,Object>> rows;
        if (admin) {
            rows = jdbc.queryForList("SELECT " + SUMMARY_COLUMNS + ",u.display_name AS \"reporterDisplayName\" "
                + SUMMARY_FROM + " JOIN app.users u ON u.id=r.reporter_user_id WHERE r.id=? "
                + adminScopePredicate(), reportId, actor.id(), actor.id());
        } else {
            rows = jdbc.queryForList("SELECT " + SUMMARY_COLUMNS + SUMMARY_FROM
                + " WHERE r.id=? AND r.reporter_user_id=?", reportId, actor.id());
        }
        if (rows.isEmpty()) throw new CatalogAccess.CatalogNotFoundException();
        Map<String,Object> result = new LinkedHashMap<>(rows.getFirst());
        List<Map<String,Object>> supplements;
        if (admin) {
            supplements = jdbc.queryForList("""
                SELECT s.id,s.content,s.created_at AS "createdAt",u.display_name AS "actorDisplayName"
                FROM app.fault_report_supplements s JOIN app.users u ON u.id=s.actor_id
                WHERE s.report_id=? ORDER BY s.created_at,s.id
                """, reportId);
        } else {
            supplements = jdbc.queryForList("""
                SELECT id,content,created_at AS "createdAt"
                FROM app.fault_report_supplements WHERE report_id=? AND actor_id=?
                ORDER BY created_at,id
                """, reportId, actor.id());
        }
        List<Map<String,Object>> reviews = admin
            ? jdbc.queryForList("""
                SELECT h.id,h.decision,h.old_status AS "oldStatus",h.new_status AS "newStatus",
                  h.reason,h.internal_note AS "internalNote",h.public_reject_reason AS "publicRejectReason",
                  h.before_values AS "beforeValues",h.after_values AS "afterValues",
                  h.created_at AS "createdAt",u.display_name AS "actorDisplayName"
                FROM app.fault_report_reviews h JOIN app.users u ON u.id=h.actor_id
                WHERE h.report_id=? ORDER BY h.created_at,h.id
                """, reportId)
            : jdbc.queryForList("""
                SELECT id,decision,new_status AS "newStatus",
                  public_reject_reason AS "publicRejectReason",created_at AS "createdAt"
                FROM app.fault_report_reviews WHERE report_id=? ORDER BY created_at,id
                """, reportId);
        result.put("supplements", supplements);
        result.put("reviews", reviews);
        Map<String,Object> linkedWorkOrder = jdbc.query("""
            SELECT w.id,w.work_order_no AS "workOrderNo",w.status,w.priority,w.created_at AS "createdAt"
            FROM app.work_order_report_links l JOIN app.work_orders w ON w.id=l.work_order_id
            WHERE l.report_id=? AND l.status='ACTIVE'
            """, rs -> {
                if (!rs.next()) return null;
                Map<String,Object> workOrder = new LinkedHashMap<>();
                workOrder.put("id",rs.getLong("id"));
                workOrder.put("workOrderNo",rs.getString("workOrderNo"));
                workOrder.put("status",rs.getString("status"));
                workOrder.put("priority",rs.getString("priority"));
                workOrder.put("createdAt",rs.getTimestamp("createdAt").toInstant());
                return workOrder;
            }, reportId);
        result.put("workOrder", linkedWorkOrder);
        return result;
    }

    @Transactional
    public Map<String,Object> supplement(AppUserPrincipal actor, long reportId, String idempotencyKey, Supplement body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requireCampusPermission(actor, "FAULT_REPORT_READ_OWN");
        if (body == null) throw new IllegalArgumentException("A supplement payload is required.");
        String key = key(idempotencyKey);
        String content = required(body.content(), 2000);
        String digest = fingerprint(List.of(reportId, content));
        lockIdempotency("fault-report-supplement:" + actor.id() + ":" + key);
        Idempotent previous = findSupplementIdempotency(actor.id(), key);
        if (previous != null) {
            if (previous.reportId() != reportId || !previous.digest().equals(digest))
                throw new CatalogAccess.CatalogConflictException();
            return Map.of("id", previous.id());
        }
        State state = state(reportId, true);
        if (state.reporterId() != actor.id()) throw new CatalogAccess.CatalogNotFoundException();
        if (!List.of("PENDING_FACILITY_VERIFICATION","PENDING_REVIEW","UNDER_REVIEW").contains(state.status()))
            throw new CatalogAccess.CatalogConflictException();
        Long id = jdbc.queryForObject("""
            INSERT INTO app.fault_report_supplements(report_id,actor_id,content,idempotency_key,request_digest)
            VALUES (?,?,?,?,?) RETURNING id
            """, Long.class, reportId, actor.id(), content, key, digest);
        audit(actor.id(), "FAULT_REPORT_SUPPLEMENT", reportId, Map.of("supplementId", id));
        return Map.of("id", id);
    }

    @Transactional
    public Map<String,Object> review(AppUserPrincipal actor, long reportId, String ifMatch,
        String idempotencyKey, Review body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requireAdminPermission(actor, "FAULT_REPORT_REVIEW");
        if (body == null) throw new IllegalArgumentException("A review payload is required.");
        String key = key(idempotencyKey);
        String digest = fingerprint(List.of(reportId, ifMatch == null ? "" : ifMatch, body));
        lockIdempotency("fault-report-review:" + actor.id() + ":" + key);
        Idempotent previous = findReviewIdempotency(actor.id(), key);
        if (previous != null) {
            if (previous.reportId() != reportId || !previous.digest().equals(digest))
                throw new CatalogAccess.CatalogConflictException();
            State priorState = state(reportId, false);
            requireAdminScope(actor, priorState.originalRegionId(), priorState.verifiedRegionId());
            return Map.of("id", previous.id(), "status", previous.status(), "rowVersion", previous.rowVersion());
        }

        State current = state(reportId, true);
        requireAdminScope(actor, current.originalRegionId(), current.verifiedRegionId());
        long expected = parseIfMatch(ifMatch);
        if (current.rowVersion() != expected) throw new CatalogAccess.CatalogConflictException();
        String decision = body.decision();
        String reason = required(body.reason(), 1000);
        String internalNote = optional(body.internalNote(), 2000);
        String publicReason = optional(body.publicRejectReason(), 1000);
        String nextStatus;
        Long verifiedFacility = current.verifiedFacilityId();
        Long verifiedRegion = current.verifiedRegionId();
        Long verifiedCategory = current.verifiedRegionCategoryVersionId();
        switch (decision == null ? "" : decision) {
            case "BEGIN_REVIEW" -> {
                if (!"PENDING_REVIEW".equals(current.status()) || body.verifiedFacilityId() != null || publicReason != null)
                    throw new CatalogAccess.CatalogConflictException();
                nextStatus = "UNDER_REVIEW";
            }
            case "VERIFY_FACILITY" -> {
                if (!"PENDING_FACILITY_VERIFICATION".equals(current.status()) || body.verifiedFacilityId() == null || publicReason != null)
                    throw new CatalogAccess.CatalogConflictException();
                verifyFacility(body.verifiedFacilityId(), current);
                verifiedFacility = body.verifiedFacilityId();
                verifiedRegion = current.originalRegionId();
                verifiedCategory = current.regionCategoryVersionId();
                nextStatus = "PENDING_REVIEW";
            }
            case "REJECT" -> {
                if ("REJECTED".equals(current.status()) || publicReason == null || body.verifiedFacilityId() != null)
                    throw new CatalogAccess.CatalogConflictException();
                nextStatus = "REJECTED";
            }
            default -> throw new IllegalArgumentException("Invalid review decision.");
        }
        Map<String,Object> before = stateSnapshot(current);
        Map<String,Object> after = new LinkedHashMap<>();
        after.put("status", nextStatus);
        after.put("verifiedFacilityId", verifiedFacility);
        after.put("verifiedRegionId", verifiedRegion);
        after.put("verifiedRegionCategoryVersionId", verifiedCategory);
        after.put("rowVersion", current.rowVersion() + 1);
        int updated = jdbc.update("""
            UPDATE app.fault_report_state SET status=?,verified_facility_id=?,verified_region_id=?,
              verified_region_category_version_id=?,row_version=row_version+1,updated_at=CURRENT_TIMESTAMP
            WHERE report_id=? AND row_version=?
            """, nextStatus, verifiedFacility, verifiedRegion, verifiedCategory, reportId, current.rowVersion());
        if (updated != 1) throw new CatalogAccess.CatalogConflictException();
        Long reviewId = jdbc.queryForObject("""
            INSERT INTO app.fault_report_reviews(report_id,actor_id,decision,old_status,new_status,reason,
              internal_note,public_reject_reason,before_values,after_values,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?,?,?,?::jsonb,?::jsonb,?,?) RETURNING id
            """, Long.class, reportId, actor.id(), decision, current.status(), nextStatus, reason,
            internalNote, publicReason, serialize(before), serialize(after), key, digest);
        audit(actor.id(), "FAULT_REPORT_REVIEW", reportId, Map.of("decision", decision, "newStatus", nextStatus,"fromStatus",current.status(),"reviewId",reviewId,"reason",java.util.Objects.toString(reason,""),"verifiedFacilityId",java.util.Objects.toString(verifiedFacility,""),"rejectReason",java.util.Objects.toString(publicReason,"")));
        return Map.of("id", reviewId, "status", nextStatus, "rowVersion", current.rowVersion() + 1);
    }

    private void requireCampusPermission(AppUserPrincipal actor, String permission) {
        if (actor.roleCode() != RoleCode.CAMPUS_USER || !rolePermission(actor.roleCode(), permission))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Campus user permission required.");
    }

    private void requireAdminPermission(AppUserPrincipal actor, String permission) {
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN || !authorization.hasPermission(actor.id(), permission))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Business administrator permission required.");
    }

    private void requireAdminRead(AppUserPrincipal actor) {
        if (!authorization.hasPermission(actor.id(), "FAULT_REPORT_READ")
            && !authorization.hasPermission(actor.id(), "FAULT_REPORT_REVIEW"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Report read permission required.");
    }

    private boolean canAdminReadRegion(AppUserPrincipal actor, long regionId) {
        return authorization.canAccessRegion(actor.id(), regionId, "FAULT_REPORT_READ")
            || authorization.canAccessRegion(actor.id(), regionId, "FAULT_REPORT_REVIEW");
    }

    private void requireAdminScope(AppUserPrincipal actor, long originalRegion, Long verifiedRegion) {
        long currentRegion = verifiedRegion == null ? originalRegion : verifiedRegion;
        boolean original = authorization.canAccessRegion(actor.id(), originalRegion, "FAULT_REPORT_REVIEW");
        boolean current = authorization.canAccessRegion(actor.id(), currentRegion, "FAULT_REPORT_REVIEW");
        if (!original || !current) throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private String adminScopePredicate() {
        return """
            AND EXISTS(SELECT 1 FROM app.effective_region_permissions p
              JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
              WHERE p.user_id=? AND p.permission_code IN ('FAULT_REPORT_READ','FAULT_REPORT_REVIEW')
                AND a.region_id=r.original_region_id)
            AND EXISTS(SELECT 1 FROM app.effective_region_permissions p
              JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
              WHERE p.user_id=? AND p.permission_code IN ('FAULT_REPORT_READ','FAULT_REPORT_REVIEW')
                AND a.region_id=COALESCE(s.verified_region_id,r.original_region_id))
            """;
    }

    private boolean rolePermission(RoleCode role, String permission) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)
            """, rs -> rs.next() && rs.getBoolean(1), role.name(), permission));
    }

    private FacilitySnapshot publicFacility(long facilityId) {
        return jdbc.query("""
            SELECT f.id,f.region_id,f.category_id,f.location_text
            FROM app.facilities f JOIN app.facility_categories fc ON fc.id=f.category_id AND fc.status='ACTIVE'
            WHERE f.id=? AND f.status='ACTIVE' AND f.public_visible
              AND EXISTS(SELECT 1 FROM app.active_region_ancestry a WHERE a.region_id=f.region_id)
            """, rs -> {
                if (!rs.next()) throw new CatalogAccess.CatalogNotFoundException();
                return new FacilitySnapshot(rs.getLong(1), rs.getLong(2), rs.getLong(3), rs.getString(4));
            }, facilityId);
    }

    private void requirePublicLeafRegion(long regionId) {
        if (!Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.regions r
              JOIN app.active_region_ancestry a ON a.region_id=r.id
              WHERE r.id=?
                AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=r.id AND child.status='ACTIVE'))
            """, rs -> rs.next() && rs.getBoolean(1), regionId)))
            throw new CatalogAccess.CatalogNotFoundException();
    }

    private void requireActiveFacilityCategory(long categoryId) {
        if (!Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.facility_categories WHERE id=? AND status='ACTIVE')
            """, rs -> rs.next() && rs.getBoolean(1), categoryId)))
            throw new CatalogAccess.CatalogNotFoundException();
    }

    private CategorySelection category(long regionId, Long globalVersionId, Long regionalVersionId) {
        if ((globalVersionId == null) == (regionalVersionId == null))
            throw new IllegalArgumentException("Choose exactly one regional or global fault category version.");
        boolean regionalConfigured = Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.region_fault_categories WHERE region_id=? AND status='ACTIVE')
            """, rs -> rs.next() && rs.getBoolean(1), regionId));
        if (regionalVersionId != null) {
            if (!regionalConfigured) throw new CatalogAccess.CatalogConflictException();
            return jdbc.query("""
                SELECT v.global_category_version_id
                FROM app.region_fault_category_versions v
                JOIN app.region_fault_categories c ON c.id=v.category_id
                JOIN app.fault_category_versions gv ON gv.id=v.global_category_version_id
                JOIN app.fault_categories gc ON gc.id=gv.category_id
                WHERE v.id=? AND c.region_id=? AND c.status='ACTIVE' AND v.status='ACTIVE'
                  AND gv.status='ACTIVE' AND gc.status='ACTIVE'
                  AND v.version=c.current_version
                  AND NOT EXISTS(SELECT 1 FROM app.region_fault_categories child
                    WHERE child.parent_id=c.id AND child.status='ACTIVE')
                """, rs -> {
                    if (!rs.next()) throw new CatalogAccess.CatalogConflictException();
                    return new CategorySelection(rs.getLong(1), regionalVersionId);
                }, regionalVersionId, regionId);
        }
        if (regionalConfigured) throw new CatalogAccess.CatalogConflictException();
        Long activeGlobal = jdbc.query("""
            SELECT v.id FROM app.fault_category_versions v
            JOIN app.fault_categories c ON c.id=v.category_id
            WHERE v.id=? AND v.version=c.current_version AND v.status='ACTIVE'
              AND c.status='ACTIVE' AND c.level IN (1,2)
              AND NOT EXISTS(SELECT 1 FROM app.fault_categories child
                WHERE child.parent_id=c.id AND child.status='ACTIVE')
            """, rs -> rs.next() ? rs.getLong(1) : null, globalVersionId);
        if (activeGlobal == null) throw new CatalogAccess.CatalogConflictException();
        return new CategorySelection(activeGlobal, null);
    }

    private State state(long reportId, boolean lock) {
        String sql = """
            SELECT r.id,r.reporter_user_id,r.original_region_id,r.original_facility_id,r.facility_category_id,
              r.original_global_category_version_id,r.original_region_category_version_id,s.status,s.row_version,
              s.verified_region_id,s.verified_facility_id,s.verified_region_category_version_id
            FROM app.fault_reports r JOIN app.fault_report_state s ON s.report_id=r.id
            WHERE r.id=?
            """ + (lock ? " FOR UPDATE OF s" : "");
        return jdbc.query(sql, rs -> {
            if (!rs.next()) throw new CatalogAccess.CatalogNotFoundException();
            return new State(rs.getLong(1),rs.getLong(2),rs.getLong(3),
                (Long)rs.getObject(4),(Long)rs.getObject(5),(Long)rs.getObject(6),
                (Long)rs.getObject(7),rs.getString(8),rs.getLong(9),
                (Long)rs.getObject(10),(Long)rs.getObject(11),(Long)rs.getObject(12));
        }, reportId);
    }

    private void verifyFacility(long facilityId, State report) {
        Boolean valid = jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.facilities f
              JOIN app.facility_categories fc ON fc.id=f.category_id AND fc.status='ACTIVE'
              WHERE f.id=? AND f.region_id=? AND f.category_id=? AND f.status='ACTIVE' AND f.public_visible
                AND EXISTS(SELECT 1 FROM app.active_region_ancestry a WHERE a.region_id=f.region_id)
                AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=f.region_id AND child.status='ACTIVE'))
            """, rs -> rs.next() && rs.getBoolean(1), facilityId, report.originalRegionId(), report.facilityCategoryId());
        if (!Boolean.TRUE.equals(valid)) throw new CatalogAccess.CatalogNotFoundException();
    }

    private Map<String,Object> stateSnapshot(State state) {
        Map<String,Object> map = new LinkedHashMap<>();
        map.put("status", state.status());
        map.put("verifiedFacilityId", state.verifiedFacilityId());
        map.put("verifiedRegionId", state.verifiedRegionId());
        map.put("verifiedRegionCategoryVersionId", state.verifiedRegionCategoryVersionId());
        map.put("rowVersion", state.rowVersion());
        return map;
    }

    private Idempotent findCreateIdempotency(long actorId, String key) {
        return jdbc.query("""
            SELECT report_id,request_digest FROM app.fault_report_idempotency
            WHERE actor_id=? AND idempotency_key=?
            """, rs -> rs.next() ? new Idempotent(0,rs.getLong(1),rs.getString(2),null,null) : null, actorId, key);
    }

    private Idempotent findSupplementIdempotency(long actorId, String key) {
        return jdbc.query("""
            SELECT id,report_id,request_digest FROM app.fault_report_supplements
            WHERE actor_id=? AND idempotency_key=?
            """, rs -> rs.next() ? new Idempotent(rs.getLong(1),rs.getLong(2),rs.getString(3),null,null) : null, actorId, key);
    }

    private Idempotent findReviewIdempotency(long actorId, String key) {
        return jdbc.query("""
            SELECT id,report_id,request_digest,new_status,(after_values->>'rowVersion')::bigint
            FROM app.fault_report_reviews WHERE actor_id=? AND idempotency_key=?
            """, rs -> rs.next() ? new Idempotent(rs.getLong(1),rs.getLong(2),rs.getString(3),
                rs.getString(4),rs.getLong(5)) : null, actorId, key);
    }

    private void lockIdempotency(String scope) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))", rs -> {
            if (rs.next()) rs.getObject(1);
            return null;
        }, scope);
    }

    private Map<String,Object> receipt(long reportId) {
        return jdbc.query("""
            SELECT id,report_no AS "reportNo",status,row_version AS "rowVersion"
            FROM app.fault_reports r JOIN app.fault_report_state s ON s.report_id=r.id
            WHERE r.id=?
            """, rs -> {
                if (!rs.next()) throw new CatalogAccess.CatalogNotFoundException();
                Map<String,Object> value = new LinkedHashMap<>();
                value.put("id", rs.getLong("id"));
                value.put("reportNo", rs.getString("reportNo"));
                return value;
            }, reportId);
    }

    private long parseIfMatch(String value) {
        if (value == null || value.isBlank()) throw new CatalogAccess.CatalogPreconditionException();
        if (!value.matches("\"[0-9]{1,18}\"")) throw new IllegalArgumentException("A strong numeric If-Match is required.");
        return Long.parseLong(value.substring(1, value.length()-1));
    }

    private String key(String value) {
        if (value == null || !value.matches("[A-Za-z0-9._:-]{8,80}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private String required(String value, int max) {
        if (value == null || value.isBlank() || value.trim().length() > max
            || value.chars().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("Required text is invalid.");
        return value.trim();
    }

    private String optional(String value, int max) {
        return value == null || value.isBlank() ? null : required(value, max);
    }

    private String fingerprint(Object value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                .digest(json.writeValueAsBytes(value)));
        } catch (Exception ex) {
            throw new IllegalStateException("Unable to fingerprint request.", ex);
        }
    }

    private String serialize(Object value) {
        try { return json.writeValueAsString(value); }
        catch (JsonProcessingException ex) { throw new IllegalArgumentException("Unable to serialize audit snapshot."); }
    }

    private void audit(long actorId, String action, long reportId, Map<String,Object> details) {
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,?,'FAULT_REPORT',?,'SUCCESS',?::jsonb || ?::jsonb)
            """, actorId, action, Long.toString(reportId), serialize(details), com.webcoursetask.platform.auth.AuthAuditService.context());
    }
}
