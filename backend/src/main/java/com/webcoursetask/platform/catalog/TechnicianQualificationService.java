package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static com.webcoursetask.platform.catalog.CatalogAccess.*;

@Service
public class TechnicianQualificationService {
    private final JdbcTemplate jdbc;
    private final CatalogAccess access;
    private final RegionAuthorizationService authorization;

    public TechnicianQualificationService(JdbcTemplate jdbc, CatalogAccess access,
        RegionAuthorizationService authorization) {
        this.jdbc = jdbc;
        this.access = access;
        this.authorization = authorization;
    }

    public record CreateQualification(String code, String type, String name, String description,
        boolean requiresExpiry) {}
    public record DisableQualification(String reason, boolean confirmed) {}
    public record SubmitQualification(Long qualificationId, Long regionId, String credentialNumber,
        LocalDate validFrom, LocalDate validUntil, String evidenceDescription) {}
    public record ReviewQualification(String decision, String reason) {}
    public record RequirementItem(Long qualificationId, String requirementLevel) {}
    public record ReplaceRequirements(String reason, List<RequirementItem> requirements) {}

    @Transactional(readOnly = true)
    public List<Map<String,Object>> catalog(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        boolean technician = actor.roleCode() == RoleCode.TECHNICIAN
            && hasRolePermission("TECHNICIAN", "TECHNICIAN_QUALIFICATION_SUBMIT");
        boolean administrator = actor.roleCode() == RoleCode.BUSINESS_ADMIN
            && (authorization.hasPermission(actor.id(), "TECHNICIAN_QUALIFICATION_REVIEW")
                || authorization.hasCampusPermission(actor.id(), "FAULT_CATEGORY_MANAGE"));
        if (!technician && !administrator) throw new RegionAuthorizationService.RegionAccessDeniedException(
            "Technician qualification catalog access required.");
        String predicate = technician ? "WHERE status='ACTIVE'" : "";
        return jdbc.queryForList("""
            SELECT id,qualification_code AS "code",qualification_type AS "type",name,description,
              requires_expiry AS "requiresExpiry",status,row_version AS "rowVersion"
            FROM app.technician_qualifications
            """ + predicate + " ORDER BY qualification_type,name,id");
    }

    @Transactional
    public Map<String,Long> createCatalog(AppUserPrincipal actor, String idempotencyKey, CreateQualification body) {
        access.write(actor, "FAULT_CATEGORY_MANAGE");
        access.campus(actor, "FAULT_CATEGORY_MANAGE");
        if (body == null) throw new IllegalArgumentException("Qualification details are required.");
        String code = CatalogAccess.code(body.code());
        String type = body.type() == null ? "" : body.type().trim().toUpperCase();
        if (!List.of("SKILL","CERTIFICATE").contains(type))
            throw new IllegalArgumentException("Qualification type must be SKILL or CERTIFICATE.");
        String name = CatalogAccess.required(body.name(), 120);
        String description = CatalogAccess.optional(body.description(), 500);
        String key = requiredKey(idempotencyKey);
        String fingerprint = access.fingerprint(List.of(code,type,name,description == null ? "" : description,body.requiresExpiry()));
        Long replay = access.replay(actor, "TECHNICIAN_QUALIFICATION_CREATE", key, fingerprint);
        if (replay != null) return access.receipt(replay);
        Long id = jdbc.queryForObject("""
            INSERT INTO app.technician_qualifications(
              qualification_code,qualification_type,name,description,requires_expiry,
              created_by,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?) RETURNING id
            """, Long.class, code,type,name,description,body.requiresExpiry(),actor.id(),key,fingerprint);
        access.audit(actor,"TECHNICIAN_QUALIFICATION_CREATE","TECHNICIAN_QUALIFICATION",id,name);
        access.remember(actor,"TECHNICIAN_QUALIFICATION_CREATE",key,fingerprint,id);
        return access.receipt(id);
    }

    @Transactional
    public Map<String,Object> disableCatalog(AppUserPrincipal actor, long qualificationId,
        String ifMatch, String idempotencyKey, DisableQualification body) {
        access.write(actor, "FAULT_CATEGORY_MANAGE");
        access.campus(actor, "FAULT_CATEGORY_MANAGE");
        if (body == null || !body.confirmed())
            throw new IllegalArgumentException("Explicit confirmation is required to disable a qualification.");
        String reason = CatalogAccess.required(body.reason(), 1000);
        long expected = CatalogAccess.version(ifMatch);
        String key = requiredKey(idempotencyKey);
        String fingerprint = access.fingerprint(List.of(qualificationId,expected,reason));
        Long replay = access.replay(actor,"TECHNICIAN_QUALIFICATION_DISABLE",key,fingerprint);
        if (replay != null) return qualification(replay);
        Map<String,Object> current = qualification(qualificationId);
        if (!"ACTIVE".equals(current.get("status")) || ((Number)current.get("rowVersion")).longValue()!=expected)
            throw new CatalogConflictException();
        if (access.exists("""
            SELECT EXISTS(
              SELECT 1 FROM app.fault_category_qualification_requirements r
              JOIN app.fault_category_qualification_sets s ON s.id=r.set_id AND s.status='CURRENT'
              WHERE r.qualification_id=?
            )
            """,qualificationId)) throw new CatalogConflictException();
        int changed = jdbc.update("""
            UPDATE app.technician_qualifications
            SET status='DISABLED',row_version=row_version+1,updated_by=?,updated_at=clock_timestamp(),change_reason=?
            WHERE id=? AND status='ACTIVE' AND row_version=?
            """,actor.id(),reason,qualificationId,expected);
        if (changed != 1) throw new CatalogConflictException();
        access.audit(actor,"TECHNICIAN_QUALIFICATION_DISABLE","TECHNICIAN_QUALIFICATION",qualificationId,reason);
        access.remember(actor,"TECHNICIAN_QUALIFICATION_DISABLE",key,fingerprint,qualificationId);
        return qualification(qualificationId);
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> records(AppUserPrincipal actor, long technicianId) {
        authorization.assertCurrentActor(actor);
        String scopePredicate = "";
        List<Object> args = new ArrayList<>();
        args.add(technicianId);
        if (actor.roleCode() == RoleCode.TECHNICIAN) {
            if (actor.id() != technicianId || !hasRolePermission("TECHNICIAN","TECHNICIAN_QUALIFICATION_SUBMIT"))
                throw new RegionAuthorizationService.RegionScopeDeniedException();
        } else if (actor.roleCode() == RoleCode.BUSINESS_ADMIN
            && authorization.hasPermission(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW")) {
            if (!authorization.hasCampusPermission(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW")
                || !authorization.hasCampusPermission(actor.id(),"WORK_ORDER_READ_SCOPED")) {
                List<Long> reviewRegions = authorization.accessibleRegionIds(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW");
                List<Long> readRegions = authorization.accessibleRegionIds(actor.id(),"WORK_ORDER_READ_SCOPED");
                Set<Long> regions = new LinkedHashSet<>(reviewRegions);
                regions.retainAll(readRegions);
                if (regions.isEmpty()) return List.of();
                scopePredicate = " AND r.region_id IN (" + String.join(",", java.util.Collections.nCopies(regions.size(),"?")) + ")";
                args.addAll(regions);
            }
        } else {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Qualification records are not visible to this account.");
        }
        return recordQuery("WHERE r.technician_user_id=?" + scopePredicate + " ORDER BY r.submitted_at DESC,r.id DESC",args);
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> pendingRecords(AppUserPrincipal actor, Long regionId) {
        authorizeReviewer(actor);
        String predicate = "WHERE r.status='PENDING'";
        List<Object> args = new ArrayList<>();
        if (regionId != null) {
            requireReviewRegion(actor,regionId);
            predicate += " AND r.region_id=?";
            args.add(regionId);
        } else if (!authorization.hasCampusPermission(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW")
            || !authorization.hasCampusPermission(actor.id(),"WORK_ORDER_READ_SCOPED")) {
            List<Long> reviewRegions = authorization.accessibleRegionIds(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW");
            List<Long> readRegions = authorization.accessibleRegionIds(actor.id(),"WORK_ORDER_READ_SCOPED");
            Set<Long> regions = new LinkedHashSet<>(reviewRegions);
            regions.retainAll(readRegions);
            if (regions.isEmpty()) return List.of();
            predicate += " AND r.region_id IN (" + String.join(",",java.util.Collections.nCopies(regions.size(),"?")) + ")";
            args.addAll(regions);
        }
        return recordQuery(predicate + " ORDER BY r.submitted_at,r.id",args);
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> serviceRegions(AppUserPrincipal actor,long technicianId) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.TECHNICIAN || actor.id()!=technicianId
            || !hasRolePermission("TECHNICIAN","TECHNICIAN_QUALIFICATION_SUBMIT"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        return jdbc.queryForList("""
            SELECT r.id,r.region_code AS "code",r.region_name AS "name"
            FROM app.user_region_memberships m
            JOIN app.regions r ON r.id=m.region_id AND r.status='ACTIVE'
            WHERE m.user_id=? AND m.membership_type='SERVICE_AREA'
            ORDER BY r.region_name,r.id
            """,technicianId);
    }

    @Transactional
    public Map<String,Object> submit(AppUserPrincipal actor, String idempotencyKey, SubmitQualification body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        if (actor.roleCode()!=RoleCode.TECHNICIAN || !hasRolePermission("TECHNICIAN","TECHNICIAN_QUALIFICATION_SUBMIT"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Technician qualification submission required.");
        if (body==null || body.qualificationId()==null || body.regionId()==null)
            throw new IllegalArgumentException("A qualification and service region are required.");
        long qualificationId=body.qualificationId();
        long regionId=body.regionId();
        Map<String,Object> qualification=qualification(qualificationId);
        if (!"ACTIVE".equals(qualification.get("status")))
            throw new CatalogNotFoundException();
        if (!Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.user_region_memberships m
              JOIN app.regions r ON r.id=m.region_id AND r.status='ACTIVE'
              WHERE m.user_id=? AND m.region_id=? AND m.membership_type='SERVICE_AREA')
            """,rs->rs.next()&&rs.getBoolean(1),actor.id(),regionId)))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        LocalDate validFrom=body.validFrom()==null?LocalDate.now(ZoneOffset.UTC):body.validFrom();
        LocalDate validUntil=body.validUntil();
        if (validUntil!=null && !validUntil.isAfter(validFrom))
            throw new IllegalArgumentException("The expiry date must be later than the valid-from date.");
        if (Boolean.TRUE.equals(qualification.get("requiresExpiry")) && validUntil==null)
            throw new IllegalArgumentException("This qualification requires an expiry date.");
        String credential=CatalogAccess.optional(body.credentialNumber(),120);
        String evidence=CatalogAccess.required(body.evidenceDescription(),1000);
        String key=requiredKey(idempotencyKey);
        String fingerprint=access.fingerprint(List.of(qualificationId,regionId,credential==null?"":credential,
            validFrom.toString(),validUntil==null?"":validUntil.toString(),evidence));
        Long previous=jdbc.query("""
            SELECT id,request_digest FROM app.technician_qualification_records
            WHERE technician_user_id=? AND idempotency_key=?
            """,rs->{
                if(!rs.next())return null;
                if(!fingerprint.equals(rs.getString(2)))throw new CatalogConflictException();
                return rs.getLong(1);
            },actor.id(),key);
        if(previous!=null)return record(previous);
        Long id=jdbc.queryForObject("""
            INSERT INTO app.technician_qualification_records(
              technician_user_id,qualification_id,region_id,credential_number,valid_from,valid_until,
              evidence_description,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,actor.id(),qualificationId,regionId,credential,validFrom,validUntil,evidence,key,fingerprint);
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,'TECHNICIAN_QUALIFICATION_SUBMIT','TECHNICIAN_QUALIFICATION_RECORD',?,'SUCCESS',
              jsonb_build_object('qualificationId',?,'regionId',?) || ?::jsonb)
            """,actor.id(),Long.toString(id),qualificationId,regionId, com.webcoursetask.platform.auth.AuthAuditService.context());
        return record(id);
    }

    @Transactional
    public Map<String,Object> review(AppUserPrincipal actor, long recordId, String ifMatch,
        String idempotencyKey, ReviewQualification body) {
        authorization.lockIdentityWrites();
        authorizeReviewer(actor);
        if(body==null)throw new IllegalArgumentException("A review decision is required.");
        String decision=body.decision()==null?"":body.decision().trim().toUpperCase();
        if(!List.of("APPROVE","REJECT","REVOKE").contains(decision))
            throw new IllegalArgumentException("Decision must be APPROVE, REJECT or REVOKE.");
        String reason=CatalogAccess.required(body.reason(),1000);
        String key=requiredKey(idempotencyKey);
        Map<String,Object> current=record(recordId);
        long regionId=((Number)current.get("regionId")).longValue();
        requireReviewRegion(actor,regionId);
        long expected=CatalogAccess.version(ifMatch);
        String fingerprint=access.fingerprint(List.of(recordId,expected,decision,reason));
        Map<String,Object> previous=jdbc.query("""
            SELECT record_id,request_digest FROM app.technician_qualification_reviews
            WHERE actor_id=? AND idempotency_key=?
            """,rs->{
                if(!rs.next())return null;
                if(rs.getLong(1)!=recordId||!fingerprint.equals(rs.getString(2)))throw new CatalogConflictException();
                return Map.of("recordId",rs.getLong(1));
            },actor.id(),key);
        if(previous!=null)return record(recordId);
        if(((Number)current.get("rowVersion")).longValue()!=expected)throw new CatalogConflictException();
        String status=String.valueOf(current.get("status"));
        if((List.of("APPROVE","REJECT").contains(decision)&&!"PENDING".equals(status))
            ||("REVOKE".equals(decision)&&!"VERIFIED".equals(status)))
            throw new CatalogConflictException();
        Object validUntilValue=current.get("validUntil");
        LocalDate validUntil=validUntilValue instanceof java.sql.Date date?date.toLocalDate()
            :validUntilValue instanceof LocalDate date?date:null;
        if("APPROVE".equals(decision)&&validUntil!=null&&validUntil.isBefore(LocalDate.now(ZoneOffset.UTC)))
            throw new IllegalArgumentException("An expired credential cannot be approved.");
        jdbc.update("""
            INSERT INTO app.technician_qualification_reviews(record_id,decision,actor_id,reason,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?)
            """,recordId,decision,actor.id(),reason,key,fingerprint);
        String newStatus=switch(decision){case "APPROVE"->"VERIFIED";case "REJECT"->"REJECTED";default->"REVOKED";};
        int changed=jdbc.update("""
            UPDATE app.technician_qualification_records
            SET status=?,row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND row_version=? AND status=?
            """,newStatus,recordId,expected,status);
        if(changed!=1)throw new CatalogConflictException();
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,'TECHNICIAN_QUALIFICATION_REVIEW','TECHNICIAN_QUALIFICATION_RECORD',?,'SUCCESS',
              jsonb_build_object('decision',?,'reason',?) || ?::jsonb)
            """,actor.id(),Long.toString(recordId),decision,reason, com.webcoursetask.platform.auth.AuthAuditService.context());
        return record(recordId);
    }

    @Transactional(readOnly = true)
    public Map<String,Object> requirements(AppUserPrincipal actor,long globalCategoryVersionId) {
        access.read(actor,"FAULT_CATEGORY_MANAGE");
        access.campus(actor,"FAULT_CATEGORY_MANAGE");
        Map<String,Object> category=jdbc.query("""
            SELECT v.id,v.category_id,c.code,v.version,v.status,c.current_version,c.status AS category_status
            FROM app.fault_category_versions v
            JOIN app.fault_categories c ON c.id=v.category_id
            WHERE v.id=?
            """,rs->{
                if(!rs.next())throw new CatalogNotFoundException();
                Map<String,Object> value=new LinkedHashMap<>();
                value.put("globalCategoryVersionId",rs.getLong(1));
                value.put("categoryId",rs.getLong(2));
                value.put("categoryCode",rs.getString(3));
                value.put("categoryVersion",rs.getLong(4));
                value.put("categoryVersionStatus",rs.getString(5));
                value.put("currentCategoryVersion",rs.getLong(6));
                value.put("categoryStatus",rs.getString(7));
                return value;
            },globalCategoryVersionId);
        Map<String,Object> currentSet=jdbc.query("""
            SELECT id,version_no,reason,created_at FROM app.fault_category_qualification_sets
            WHERE global_category_version_id=? AND status='CURRENT'
            """,rs->{
                if(!rs.next())return null;
                return Map.of("id",rs.getLong(1),"version",rs.getLong(2),"reason",rs.getString(3),
                    "createdAt",rs.getTimestamp(4).toInstant().toString());
            },globalCategoryVersionId);
        long setId=currentSet==null?0L:((Number)currentSet.get("id")).longValue();
        List<Map<String,Object>> items=setId==0?List.of():jdbc.queryForList("""
            SELECT r.qualification_id AS "qualificationId",q.qualification_code AS "qualificationCode",
              q.name,q.qualification_type AS "qualificationType",r.requirement_level AS "requirementLevel",
              q.requires_expiry AS "requiresExpiry"
            FROM app.fault_category_qualification_requirements r
            JOIN app.technician_qualifications q ON q.id=r.qualification_id
            WHERE r.set_id=? ORDER BY r.requirement_level,q.name,q.id
            """,setId);
        category.put("setId",currentSet==null?null:currentSet.get("id"));
        category.put("setVersion",currentSet==null?0L:currentSet.get("version"));
        category.put("setReason",currentSet==null?null:currentSet.get("reason"));
        category.put("requirements",items);
        return category;
    }

    @Transactional
    public Map<String,Object> replaceRequirements(AppUserPrincipal actor,long globalCategoryVersionId,
        String ifMatch,String idempotencyKey,ReplaceRequirements body) {
        access.write(actor,"FAULT_CATEGORY_MANAGE");
        access.campus(actor,"FAULT_CATEGORY_MANAGE");
        if(body==null||body.requirements()==null||body.requirements().size()>50)
            throw new IllegalArgumentException("A requirement list of at most 50 items is required.");
        String reason=CatalogAccess.required(body.reason(),1000);
        List<RequirementItem> items=new ArrayList<>(body.requirements());
        Set<Long> ids=new LinkedHashSet<>();
        for(RequirementItem item:items){
            if(item==null||item.qualificationId()==null||item.qualificationId()<=0
                ||!List.of("REQUIRED","PREFERRED").contains(item.requirementLevel()))
                throw new IllegalArgumentException("Each requirement needs a qualification and a valid level.");
            if(!ids.add(item.qualificationId()))throw new IllegalArgumentException("Duplicate qualification requirements are not allowed.");
        }
        String key=requiredKey(idempotencyKey);
        String fingerprint=access.fingerprint(List.of(globalCategoryVersionId,reason,items));
        Long replay=access.replay(actor,"FAULT_CATEGORY_QUALIFICATION_REQUIREMENTS",key,fingerprint);
        if(replay!=null)return requirementSet(replay);
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))",rs->null,
            "fault-category-qualification-requirements:"+globalCategoryVersionId);
        Long categoryExists=jdbc.query("""
            SELECT v.id FROM app.fault_category_versions v
            JOIN app.fault_categories c ON c.id=v.category_id
            WHERE v.id=? AND v.version=c.current_version AND v.status='ACTIVE' AND c.status='ACTIVE'
            """,rs->rs.next()?rs.getLong(1):null,globalCategoryVersionId);
        if(categoryExists==null)throw new CatalogNotFoundException();
        Map<String,Object> current=jdbc.query("""
            SELECT id,version_no FROM app.fault_category_qualification_sets
            WHERE global_category_version_id=? AND status='CURRENT'
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"version",rs.getLong(2)):null,globalCategoryVersionId);
        long currentVersion=current==null?0L:((Number)current.get("version")).longValue();
        CatalogAccess.compare(currentVersion,ifMatch);
        for(RequirementItem item:items){
            if(!Boolean.TRUE.equals(jdbc.query("""
                SELECT EXISTS(SELECT 1 FROM app.technician_qualifications
                  WHERE id=? AND status='ACTIVE')
                """,rs->rs.next()&&rs.getBoolean(1),item.qualificationId())))
                throw new CatalogNotFoundException();
        }
        if(current!=null){
            int retired=jdbc.update("""
                UPDATE app.fault_category_qualification_sets
                SET status='RETIRED',retired_by=?,retired_at=clock_timestamp(),retirement_reason=?
                WHERE id=? AND status='CURRENT'
                """,actor.id(),reason,current.get("id"));
            if(retired!=1)throw new CatalogConflictException();
        }
        long nextVersion=currentVersion+1;
        Long setId=jdbc.queryForObject("""
            INSERT INTO app.fault_category_qualification_sets(
              global_category_version_id,version_no,reason,created_by,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?) RETURNING id
            """,Long.class,globalCategoryVersionId,nextVersion,reason,actor.id(),key,fingerprint);
        for(RequirementItem item:items){
            jdbc.update("""
                INSERT INTO app.fault_category_qualification_requirements(set_id,qualification_id,requirement_level,created_by)
                VALUES (?,?,?,?)
                """,setId,item.qualificationId(),item.requirementLevel(),actor.id());
        }
        access.audit(actor,"FAULT_CATEGORY_QUALIFICATION_REQUIREMENTS_PUBLISH","FAULT_CATEGORY_VERSION",
            globalCategoryVersionId,reason);
        access.remember(actor,"FAULT_CATEGORY_QUALIFICATION_REQUIREMENTS",key,fingerprint,setId);
        return requirementSet(setId);
    }

    private Map<String,Object> requirementSet(long setId) {
        Map<String,Object> result=jdbc.query("""
            SELECT s.id,s.global_category_version_id AS "globalCategoryVersionId",
              s.version_no AS "setVersion",s.status,s.reason,s.created_at AS "createdAt",
              v.category_id AS "categoryId",c.code AS "categoryCode",v.version AS "categoryVersion"
            FROM app.fault_category_qualification_sets s
            JOIN app.fault_category_versions v ON v.id=s.global_category_version_id
            JOIN app.fault_categories c ON c.id=v.category_id
            WHERE s.id=?
            """,rs->{
                if(!rs.next())throw new CatalogNotFoundException();
                Map<String,Object> value=new LinkedHashMap<>();
                value.put("setId",rs.getLong(1));value.put("globalCategoryVersionId",rs.getLong(2));
                value.put("setVersion",rs.getLong(3));value.put("status",rs.getString(4));
                value.put("reason",rs.getString(5));value.put("createdAt",rs.getTimestamp(6).toInstant().toString());
                value.put("categoryId",rs.getLong(7));value.put("categoryCode",rs.getString(8));
                value.put("categoryVersion",rs.getLong(9));
                return value;
            },setId);
        result.put("requirements",jdbc.queryForList("""
            SELECT r.qualification_id AS "qualificationId",q.qualification_code AS "qualificationCode",
              q.name,q.qualification_type AS "qualificationType",r.requirement_level AS "requirementLevel",
              q.requires_expiry AS "requiresExpiry"
            FROM app.fault_category_qualification_requirements r
            JOIN app.technician_qualifications q ON q.id=r.qualification_id
            WHERE r.set_id=? ORDER BY r.requirement_level,q.name,q.id
            """,setId));
        return result;
    }

    private List<Map<String,Object>> recordQuery(String where,List<Object> args) {
        return jdbc.queryForList("""
            SELECT r.id,r.technician_user_id AS "technicianUserId",u.username AS "technicianUsername",
              u.display_name AS "technicianName",r.qualification_id AS "qualificationId",
              q.qualification_code AS "qualificationCode",q.name AS "qualificationName",
              q.qualification_type AS "qualificationType",r.region_id AS "regionId",reg.region_name AS "regionName",
              r.credential_number AS "credentialNumber",r.valid_from AS "validFrom",r.valid_until AS "validUntil",
              r.evidence_description AS "evidenceDescription",r.status,r.row_version AS "rowVersion",
              r.submitted_at AS "submittedAt",latest.decision AS "lastDecision",
              latest.reason AS "lastReviewReason",latest.created_at AS "lastReviewedAt"
            FROM app.technician_qualification_records r
            JOIN app.users u ON u.id=r.technician_user_id
            JOIN app.technician_qualifications q ON q.id=r.qualification_id
            JOIN app.regions reg ON reg.id=r.region_id
            LEFT JOIN LATERAL(
              SELECT decision,reason,created_at FROM app.technician_qualification_reviews
              WHERE record_id=r.id ORDER BY created_at DESC,id DESC LIMIT 1
            ) latest ON TRUE
            """ + " " + where,args.toArray());
    }

    private Map<String,Object> record(long id) {
        List<Map<String,Object>> found=recordQuery("WHERE r.id=?",List.of(id));
        if(found.isEmpty())throw new CatalogNotFoundException();
        return found.getFirst();
    }

    private Map<String,Object> qualification(long id) {
        return jdbc.query("""
            SELECT id,qualification_code AS code,qualification_type AS type,name,description,
              requires_expiry AS "requiresExpiry",status,row_version AS "rowVersion"
            FROM app.technician_qualifications WHERE id=?
            """,rs->{
                if(!rs.next())throw new CatalogNotFoundException();
                Map<String,Object> value=new LinkedHashMap<>();
                value.put("id",rs.getLong("id"));value.put("code",rs.getString("code"));
                value.put("type",rs.getString("type"));value.put("name",rs.getString("name"));
                value.put("description",rs.getString("description"));value.put("requiresExpiry",rs.getBoolean("requiresExpiry"));
                value.put("status",rs.getString("status"));value.put("rowVersion",rs.getLong("rowVersion"));
                return value;
            },id);
    }

    private void authorizeReviewer(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN
            ||!authorization.hasPermission(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Technician qualification review permission required.");
    }

    private void requireReviewRegion(AppUserPrincipal actor,long regionId) {
        if(!authorization.canAccessRegion(actor.id(),regionId,"TECHNICIAN_QUALIFICATION_REVIEW")
            ||!authorization.canAccessRegion(actor.id(),regionId,"WORK_ORDER_READ_SCOPED"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private boolean hasRolePermission(String role,String permission) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)
            """,rs->rs.next()&&rs.getBoolean(1),role,permission));
    }

    private static String requiredKey(String key) {
        if(key==null||!key.matches("[A-Za-z0-9._:-]{8,80}"))
            throw new IllegalArgumentException("Idempotency-Key required.");
        return key;
    }
}
