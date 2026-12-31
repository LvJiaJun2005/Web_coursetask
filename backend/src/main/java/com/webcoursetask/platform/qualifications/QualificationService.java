package com.webcoursetask.platform.qualifications;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.webcoursetask.platform.workorders.DispatchService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.security.MessageDigest;
import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

@Service
public class QualificationService {
    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final ObjectMapper json;

    public QualificationService(JdbcTemplate jdbc, RegionAuthorizationService authorization, ObjectMapper json) {
        this.jdbc = jdbc;
        this.authorization = authorization;
        this.json = json;
    }

    public record CreateCatalogRequest(String qualificationCode, String qualificationType, String name,
        String description, Boolean requiresExpiry) {}
    public record SubmitRecordRequest(Long regionId, String qualificationCode, String credentialNumber,
        String validFrom, String validUntil, String evidenceDescription) {}
    public record Grant(long technicianId,long regionId,long qualificationId,String credentialNumber,String validUntil,String reason) {}

    @Transactional(readOnly=true)
    public List<Map<String,Object>> technicians(AppUserPrincipal actor){
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.BUSINESS_ADMIN);
        List<Long> regions=authorization.accessibleRegionIds(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW");
        if(regions.isEmpty())return List.of();
        return jdbc.queryForList("""
            SELECT u.id,u.display_name AS "name",r.id AS "regionId",r.region_name AS "regionName"
            FROM app.users u JOIN app.user_region_memberships m ON m.user_id=u.id
            JOIN app.regions r ON r.id=m.region_id
            WHERE u.role_code='TECHNICIAN' AND u.status='ACTIVE' AND m.membership_type='SERVICE_AREA'
              AND r.status='ACTIVE' AND r.id IN (""" + String.join(",",java.util.Collections.nCopies(regions.size(),"?"))
              + ") ORDER BY u.display_name,r.region_name",regions.toArray());
    }

    @Transactional
    public Map<String,Object> grant(AppUserPrincipal actor,String requestKey,Grant g){
        authorization.lockIdentityWrites();
        authorizeReviewer(actor,g.regionId());
        String reason=required(g.reason(),1000);
        String credential=optional(g.credentialNumber(),120);
        LocalDate until=g.validUntil()==null||g.validUntil().isBlank()?null:date(g.validUntil(),null);
        String key=fingerprint(List.of("grant",actor.id(),clientKey(requestKey)));
        String digest=fingerprint(java.util.Arrays.asList(g.technicianId(),g.regionId(),g.qualificationId(),credential,g.validUntil(),reason));
        Long previous=jdbc.query("SELECT id,request_digest FROM app.technician_qualification_records WHERE technician_user_id=? AND idempotency_key=?",
            rs->{if(!rs.next())return null;if(!digest.equals(rs.getString(2)))throw new QualificationConflictException();return rs.getLong(1);},g.technicianId(),key);
        if(previous!=null)return recordDetail(previous);
        if(!Boolean.TRUE.equals(jdbc.queryForObject("""
            SELECT EXISTS(SELECT 1 FROM app.users u JOIN app.user_region_memberships m ON m.user_id=u.id
              JOIN app.regions r ON r.id=m.region_id AND r.status='ACTIVE'
              JOIN app.technician_qualifications t ON t.id=? AND t.status='ACTIVE'
              WHERE u.id=? AND u.role_code='TECHNICIAN' AND u.status='ACTIVE' AND m.region_id=?
                AND m.membership_type='SERVICE_AREA' AND (NOT t.requires_expiry OR ?::date IS NOT NULL)
                AND (t.qualification_type<>'CERTIFICATE' OR ?::text IS NOT NULL)
                AND (?::date IS NULL OR ?::date>CURRENT_DATE))
            """,Boolean.class,g.qualificationId(),g.technicianId(),g.regionId(),until,credential,until,until)))
            throw new QualificationBusinessRuleException("请检查人员服务区域、资质、证书编号及有效期。");
        Long id=jdbc.query("""
            INSERT INTO app.technician_qualification_records(technician_user_id,qualification_id,region_id,
              credential_number,valid_from,valid_until,evidence_description,idempotency_key,request_digest)
            VALUES(?,?,?,?,CURRENT_DATE,?,?,?,?) ON CONFLICT DO NOTHING RETURNING id
            """,rs->rs.next()?rs.getLong(1):null,g.technicianId(),g.qualificationId(),g.regionId(),credential,until,reason,key,digest);
        if(id==null)throw new QualificationBusinessRuleException("该区域已存在相同资质或待审核申请。");
        return review(actor,id,"\"0\"",key,new ReviewRequest("APPROVE",reason));
    }

    public record ReviewRequest(String decision, String reason) {}
    public record RequirementInput(String qualificationCode, String requirementLevel) {}
    public record PublishRequirementSetRequest(String reason, List<RequirementInput> requirements) {}
    public record QualificationAssessment(String status, List<String> missingRequired,
        List<String> missingPreferred, boolean configured) {}

    private record RequirementRow(long qualificationId, String code, String name,
        String level, boolean satisfied) {}

    @Transactional(readOnly = true)
    public List<Map<String, Object>> catalog(AppUserPrincipal actor) {
        authorizeCatalogReader(actor);
        return jdbc.queryForList("""
            SELECT id,qualification_code AS "qualificationCode",qualification_type AS "qualificationType",
              name,description,requires_expiry AS "requiresExpiry",status,row_version AS "rowVersion"
            FROM app.technician_qualifications
            ORDER BY name,id
            """);
    }

    @Transactional
    public Map<String, Object> createCatalog(AppUserPrincipal actor, String idempotencyKey,
        CreateCatalogRequest body) {
        authorization.lockIdentityWrites();
        authorizeCampusCategoryManager(actor);
        if (body == null) throw new IllegalArgumentException("Qualification catalog details are required.");
        String key = clientKey(idempotencyKey);
        String code = code(body.qualificationCode());
        String type = upper(body.qualificationType(), List.of("SKILL","CERTIFICATE"), "qualification type");
        String name = required(body.name(),120);
        String description = optional(body.description(),500);
        boolean expiry = Boolean.TRUE.equals(body.requiresExpiry());
        if ("SKILL".equals(type) && expiry)
            throw new IllegalArgumentException("A skill tag cannot require a certificate expiry date.");
        String digest = fingerprint(List.of(code,type,name,description == null ? "" : description,expiry));
        lockIdempotency("qualification-catalog:"+actor.id()+":"+key);
        Map<String,Object> previous = jdbc.query("""
            SELECT id,request_digest FROM app.technician_qualifications
            WHERE created_by=? AND idempotency_key=?
            """, rs -> rs.next() ? Map.of("id",rs.getLong(1),"digest",rs.getString(2)) : null,
            actor.id(),key);
        if (previous != null) {
            if (!digest.equals(previous.get("digest"))) throw new QualificationConflictException();
            return catalogItem(((Number)previous.get("id")).longValue());
        }
        Long id = jdbc.queryForObject("""
            INSERT INTO app.technician_qualifications(
              qualification_code,qualification_type,name,description,requires_expiry,
              created_by,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,code,type,name,description,expiry,actor.id(),key,digest);
        audit(actor.id(),"TECHNICIAN_QUALIFICATION_CATALOG_CREATE",id,
            Map.of("qualificationCode",code,"qualificationType",type,"name",name));
        return catalogItem(id);
    }

    @Transactional
    public Map<String, Object> disableCatalog(AppUserPrincipal actor, long qualificationId,
        String ifMatch, String idempotencyKey, String reason) {
        authorization.lockIdentityWrites();
        authorizeCampusCategoryManager(actor);
        long expected = version(ifMatch);
        String key = clientKey(idempotencyKey);
        String changeReason = required(reason,1000);
        String digest = fingerprint(List.of(qualificationId,expected,changeReason));
        lockIdempotency("qualification-catalog-disable:"+actor.id()+":"+key);
        Map<String,Object> previous = jdbc.query("""
            SELECT details->>'requestDigest' FROM app.audit_events
            WHERE actor_user_id=? AND action_code='TECHNICIAN_QUALIFICATION_CATALOG_DISABLE'
              AND resource_id=? AND details->>'idempotencyKey'=? ORDER BY id DESC LIMIT 1
            """,rs->rs.next()?Map.of("digest",rs.getString(1)):null,actor.id(),Long.toString(qualificationId),key);
        if(previous!=null){
            if(!digest.equals(previous.get("digest")))throw new QualificationConflictException();
            return catalogItem(qualificationId);
        }
        Map<String,Object> current = catalogItem(qualificationId);
        if (((Number)current.get("rowVersion")).longValue()!=expected)
            throw new QualificationConflictException();
        int changed = jdbc.update("""
            UPDATE app.technician_qualifications
            SET status='DISABLED',row_version=row_version+1,updated_by=?,updated_at=clock_timestamp(),change_reason=?
            WHERE id=? AND status='ACTIVE' AND row_version=?
            """,actor.id(),changeReason,qualificationId,expected);
        if (changed!=1) throw new QualificationConflictException();
        audit(actor.id(),"TECHNICIAN_QUALIFICATION_CATALOG_DISABLE",qualificationId,
            Map.of("reason",changeReason,"idempotencyKey",key,"requestDigest",digest));
        return catalogItem(qualificationId);
    }

    @Transactional
    public Map<String, Object> submitOwn(AppUserPrincipal actor, String idempotencyKey,
        SubmitRecordRequest body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.TECHNICIAN);
        requireRolePermission(actor,"TECHNICIAN_QUALIFICATION_SUBMIT");
        if (body==null || body.regionId()==null) throw new IllegalArgumentException("A service region is required.");
        long regionId=body.regionId();
        if (!jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.user_region_memberships m
              JOIN app.regions r ON r.id=m.region_id AND r.status='ACTIVE'
              WHERE m.user_id=? AND m.region_id=? AND m.membership_type='SERVICE_AREA')
            """,rs->rs.next()&&rs.getBoolean(1),actor.id(),regionId))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        String key=clientKey(idempotencyKey);
        String qualificationCode=code(body.qualificationCode());
        Long qualificationId=activeQualificationId(qualificationCode);
        LocalDate validFrom=date(body.validFrom(),LocalDate.now());
        LocalDate validUntil=body.validUntil()==null||body.validUntil().isBlank()?null:date(body.validUntil(),null);
        String credential=optional(body.credentialNumber(),120);
        String evidence=required(body.evidenceDescription(),1000);
        Boolean expiryRequired=jdbc.query("""
            SELECT requires_expiry FROM app.technician_qualifications WHERE id=?
            """,rs->rs.next()?rs.getBoolean(1):null,qualificationId);
        if (Boolean.TRUE.equals(expiryRequired)&&validUntil==null)
            throw new IllegalArgumentException("This qualification requires an expiry date.");
        if (validUntil!=null&&!validUntil.isAfter(validFrom))
            throw new IllegalArgumentException("The expiry date must be later than the valid-from date.");
        String digest=fingerprint(List.of(regionId,qualificationCode,credential==null?"":credential,
            validFrom.toString(),validUntil==null?"":validUntil.toString(),evidence));
        lockIdempotency("technician-qualification:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,request_digest FROM app.technician_qualification_records
            WHERE technician_user_id=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"digest",rs.getString(2)):null,actor.id(),key);
        if(previous!=null){
            if(!digest.equals(previous.get("digest")))throw new QualificationConflictException();
            return recordDetail(((Number)previous.get("id")).longValue());
        }
        Long id=jdbc.queryForObject("""
            INSERT INTO app.technician_qualification_records(
              technician_user_id,qualification_id,region_id,credential_number,valid_from,valid_until,
              evidence_description,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,actor.id(),qualificationId,regionId,credential,validFrom,validUntil,evidence,key,digest);
        audit(actor.id(),"TECHNICIAN_QUALIFICATION_SUBMIT",id,
            Map.of("regionId",regionId,"qualificationCode",qualificationCode));
        return recordDetail(id);
    }

    public String qualificationCodeById(long qualificationId) {
        return jdbc.query("""
            SELECT qualification_code FROM app.technician_qualifications
            WHERE id=? AND status='ACTIVE'
            """,rs->{if(!rs.next())throw new QualificationNotFoundException();return rs.getString(1);},qualificationId);
    }

    @Transactional
    public Map<String,Object> submitOwnById(AppUserPrincipal actor,long technicianId,String idempotencyKey,
        Long qualificationId,SubmitRecordRequest body) {
        authorization.assertCurrentActor(actor);
        if(actor.id()!=technicianId)throw new QualificationNotFoundException();
        if(body==null)throw new IllegalArgumentException("Qualification evidence is required.");
        String code=qualificationCodeById(qualificationId==null?0:qualificationId);
        return submitOwn(actor,idempotencyKey,new SubmitRecordRequest(body.regionId(),code,
            body.credentialNumber(),body.validFrom(),body.validUntil(),body.evidenceDescription()));
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> serviceRegions(AppUserPrincipal actor,long technicianId) {
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.TECHNICIAN);
        requireRolePermission(actor,"TECHNICIAN_QUALIFICATION_SUBMIT");
        if(actor.id()!=technicianId)throw new QualificationNotFoundException();
        return jdbc.queryForList("""
            SELECT r.id,r.region_code AS "code",r.region_name AS "name"
            FROM app.user_region_memberships m
            JOIN app.regions r ON r.id=m.region_id AND r.status='ACTIVE'
            WHERE m.user_id=? AND m.membership_type='SERVICE_AREA'
            ORDER BY r.region_code,r.id
            """,actor.id());
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> myRecords(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.TECHNICIAN);
        requireRolePermission(actor,"TECHNICIAN_QUALIFICATION_SUBMIT");
        return jdbc.queryForList("""
            SELECT r.id,r.region_id AS "regionId",g.region_name AS "regionName",
              q.qualification_code AS "qualificationCode",q.name AS "qualificationName",
              q.qualification_type AS "qualificationType",r.credential_number AS "credentialNumber",
              r.valid_from AS "validFrom",r.valid_until AS "validUntil",
              r.evidence_description AS "evidenceDescription",r.status,r.row_version AS "rowVersion",
              r.submitted_at AS "submittedAt",r.updated_at AS "updatedAt",
              (SELECT review.decision FROM app.technician_qualification_reviews review
               WHERE review.record_id=r.id ORDER BY review.created_at DESC,review.id DESC LIMIT 1) AS "lastDecision"
            FROM app.technician_qualification_records r
            JOIN app.technician_qualifications q ON q.id=r.qualification_id
            JOIN app.regions g ON g.id=r.region_id
            WHERE r.technician_user_id=?
            ORDER BY r.submitted_at DESC,r.id DESC
            """,actor.id());
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> reviewQueue(AppUserPrincipal actor,long regionId,String status) {
        authorizeReviewer(actor,regionId);
        String filter=status==null||status.isBlank()?"PENDING":upper(status,
            List.of("PENDING","VERIFIED","REJECTED","REVOKED"),"qualification status");
        return jdbc.queryForList("""
            SELECT r.id,r.technician_user_id AS "technicianUserId",u.display_name AS "technicianName",
              r.region_id AS "regionId",g.region_name AS "regionName",
              q.qualification_code AS "qualificationCode",q.name AS "qualificationName",
              q.qualification_type AS "qualificationType",r.credential_number AS "credentialNumber",
              r.valid_from AS "validFrom",r.valid_until AS "validUntil",
              r.evidence_description AS "evidenceDescription",r.status,r.row_version AS "rowVersion",
              r.submitted_at AS "submittedAt"
            FROM app.technician_qualification_records r
            JOIN app.users u ON u.id=r.technician_user_id
            JOIN app.regions g ON g.id=r.region_id
            JOIN app.technician_qualifications q ON q.id=r.qualification_id
            WHERE r.region_id=? AND r.status=?
            ORDER BY r.submitted_at,r.id
            """,regionId,filter);
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> verifiedDirectory(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.BUSINESS_ADMIN);
        List<Long> regions=authorization.accessibleRegionIds(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW");
        if(regions.isEmpty())return List.of();
        return jdbc.queryForList("""
            SELECT q.id,q.row_version AS "rowVersion",q.region_id AS "regionId",q.qualification_id AS "qualificationId",u.display_name AS "technicianName",t.name AS "qualificationName",
              r.region_name AS "regionName",q.valid_until AS "validUntil",u.id AS "technicianUserId"
            FROM app.technician_qualification_records q
            JOIN app.users u ON u.id=q.technician_user_id
            JOIN app.technician_qualifications t ON t.id=q.qualification_id
            JOIN app.regions r ON r.id=q.region_id
            WHERE u.status='ACTIVE' AND u.role_code='TECHNICIAN' AND q.status='VERIFIED'
              AND q.valid_from<=CURRENT_DATE AND (q.valid_until IS NULL OR q.valid_until>=CURRENT_DATE)
              AND q.region_id IN (""" + String.join(",",java.util.Collections.nCopies(regions.size(),"?"))
              + ") ORDER BY u.display_name,r.region_name,t.name",regions.toArray());
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> reviewQueueAll(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.BUSINESS_ADMIN);
        List<Long> regions=authorization.accessibleRegionIds(actor.id(),"TECHNICIAN_QUALIFICATION_REVIEW");
        List<Map<String,Object>> result=new ArrayList<>();
        for(Long regionId:regions)result.addAll(reviewQueue(actor,regionId,"PENDING"));
        return result;
    }

    @Transactional
    public Map<String,Object> review(AppUserPrincipal actor,long recordId,String ifMatch,
        String idempotencyKey,ReviewRequest body) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.BUSINESS_ADMIN);
        if(body==null)throw new IllegalArgumentException("A review decision is required.");
        String decision=upper(body.decision(),List.of("APPROVE","REJECT","REVOKE"),"review decision");
        String reason=required(body.reason(),1000);
        String key=clientKey(idempotencyKey);
        long expected=version(ifMatch);
        Map<String,Object> current=recordDetail(recordId);
        authorizeReviewer(actor,((Number)current.get("regionId")).longValue());
        String digest=fingerprint(List.of(recordId,expected,decision,reason));
        lockIdempotency("qualification-review:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,record_id,request_digest FROM app.technician_qualification_reviews
            WHERE actor_id=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"recordId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null){
            if(((Number)previous.get("recordId")).longValue()!=recordId||!digest.equals(previous.get("digest")))
                throw new QualificationConflictException();
            return recordDetail(recordId);
        }
        if(((Number)current.get("rowVersion")).longValue()!=expected)throw new QualificationConflictException();
        String currentStatus=(String)current.get("status");
        if(("APPROVE".equals(decision)&&!"PENDING".equals(currentStatus))
            ||("REJECT".equals(decision)&&!"PENDING".equals(currentStatus))
            ||("REVOKE".equals(decision)&&!"VERIFIED".equals(currentStatus)))
            throw new QualificationBusinessRuleException("The qualification record is not in a reviewable state.");
        jdbc.update("""
            INSERT INTO app.technician_qualification_reviews(record_id,decision,actor_id,reason,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?)
            """,recordId,decision,actor.id(),reason,key,digest);
        String nextStatus=switch(decision){case "APPROVE"->"VERIFIED";case "REJECT"->"REJECTED";default->"REVOKED";};
        int changed=jdbc.update("""
            UPDATE app.technician_qualification_records
            SET status=?,row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND row_version=?
            """,nextStatus,recordId,expected);
        if(changed!=1)throw new QualificationConflictException();
        audit(actor.id(),"TECHNICIAN_QUALIFICATION_"+decision,recordId,Map.of("reason",reason));
        return recordDetail(recordId);
    }

    @Transactional(readOnly = true)
    public List<Map<String,Object>> requirementSets(AppUserPrincipal actor,long globalCategoryVersionId) {
        authorizeCampusCategoryManager(actor);
        return jdbc.query("""
            SELECT s.id,s.global_category_version_id AS "globalCategoryVersionId",
              s.version_no AS "versionNo",s.status,s.reason,s.created_at AS "createdAt",
              s.retired_at AS "retiredAt",
              COALESCE(jsonb_agg(jsonb_build_object(
                'qualificationId',q.id,'qualificationCode',q.qualification_code,
                'qualificationName',q.name,'requirementLevel',r.requirement_level
              ) ORDER BY q.name) FILTER(WHERE q.id IS NOT NULL),'[]'::jsonb)::text AS requirements
            FROM app.fault_category_qualification_sets s
            LEFT JOIN app.fault_category_qualification_requirements r ON r.set_id=s.id
            LEFT JOIN app.technician_qualifications q ON q.id=r.qualification_id
            WHERE s.global_category_version_id=?
            GROUP BY s.id
            ORDER BY s.version_no DESC
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));
                item.put("globalCategoryVersionId",rs.getLong("globalCategoryVersionId"));
                item.put("versionNo",rs.getLong("versionNo"));
                item.put("status",rs.getString("status"));
                item.put("reason",rs.getString("reason"));
                item.put("createdAt",rs.getTimestamp("createdAt").toInstant().toString());
                Timestamp retired=rs.getTimestamp("retiredAt");
                item.put("retiredAt",retired==null?null:retired.toInstant().toString());
                item.put("requirements",parseJsonArray(rs.getString("requirements")));
                return item;
            },globalCategoryVersionId);
    }

    @Transactional
    public Map<String,Object> publishRequirementSet(AppUserPrincipal actor,long globalCategoryVersionId,
        String ifMatch,String idempotencyKey,PublishRequirementSetRequest body) {
        authorization.lockIdentityWrites();
        authorizeCampusCategoryManager(actor);
        if(body==null)throw new IllegalArgumentException("A qualification requirement set is required.");
        String key=clientKey(idempotencyKey);
        String reason=required(body.reason(),1000);
        List<RequirementInput> inputs=body.requirements()==null?List.of():body.requirements();
        Set<String> seen=new HashSet<>();
        List<Map<String,String>> canonical=new ArrayList<>();
        for(RequirementInput input:inputs){
            if(input==null)throw new IllegalArgumentException("Qualification requirement entries cannot be empty.");
            String code=code(input.qualificationCode());
            String level=upper(input.requirementLevel(),List.of("REQUIRED","PREFERRED"),"requirement level");
            if(!seen.add(code))throw new IllegalArgumentException("A qualification may appear only once in a requirement set.");
            canonical.add(Map.of("qualificationCode",code,"requirementLevel",level));
        }
        String digest=fingerprint(List.of(globalCategoryVersionId,reason,canonical));
        lockIdempotency("qualification-requirement-set:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,global_category_version_id,request_digest FROM app.fault_category_qualification_sets
            WHERE created_by=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"versionId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null){
            if(((Number)previous.get("versionId")).longValue()!=globalCategoryVersionId
                ||!digest.equals(previous.get("digest")))throw new QualificationConflictException();
            return requirementSetDetail(((Number)previous.get("id")).longValue());
        }
        lockIdempotency("fault-category-qualification-requirements:"+globalCategoryVersionId);
        Map<String,Object> categoryVersion=jdbc.query("""
            SELECT c.status,c.current_version,v.version
            FROM app.fault_category_versions v JOIN app.fault_categories c ON c.id=v.category_id
            WHERE v.id=?
            """,rs->{
                if(!rs.next())throw new QualificationNotFoundException();
                return Map.of("status",rs.getString(1),"currentVersion",rs.getLong(2),"version",rs.getLong(3));
            },globalCategoryVersionId);
        if(!"ACTIVE".equals(categoryVersion.get("status"))
            ||((Number)categoryVersion.get("currentVersion")).longValue()!=((Number)categoryVersion.get("version")).longValue())
            throw new QualificationBusinessRuleException("Requirements can only be published for the current active global fault-category version.");
        Map<String,Object> current=jdbc.query("""
            SELECT id,version_no FROM app.fault_category_qualification_sets
            WHERE global_category_version_id=? AND status='CURRENT' FOR UPDATE
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"versionNo",rs.getLong(2)):null,globalCategoryVersionId);
        long currentVersion=current==null?0:((Number)current.get("versionNo")).longValue();
        if(version(ifMatch)!=currentVersion)throw new QualificationConflictException();
        if(current!=null){
            jdbc.update("""
                UPDATE app.fault_category_qualification_sets
                SET status='RETIRED',retired_by=?,retired_at=clock_timestamp(),retirement_reason=?
                WHERE id=? AND status='CURRENT'
                """,actor.id(),reason,((Number)current.get("id")).longValue());
        }
        Long nextVersion=jdbc.queryForObject("""
            SELECT COALESCE(max(version_no),0)+1 FROM app.fault_category_qualification_sets
            WHERE global_category_version_id=?
            """,Long.class,globalCategoryVersionId);
        Long setId=jdbc.queryForObject("""
            INSERT INTO app.fault_category_qualification_sets(
              global_category_version_id,version_no,reason,created_by,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?) RETURNING id
            """,Long.class,globalCategoryVersionId,nextVersion,reason,actor.id(),key,digest);
        for(Map<String,String> requirement:canonical){
            Long qualificationId=activeQualificationId(requirement.get("qualificationCode"));
            jdbc.update("""
                INSERT INTO app.fault_category_qualification_requirements(set_id,qualification_id,requirement_level,created_by)
                VALUES (?,?,?,?)
                """,setId,qualificationId,requirement.get("requirementLevel"),actor.id());
        }
        audit(actor.id(),"FAULT_CATEGORY_QUALIFICATION_SET_PUBLISH",setId,
            Map.of("globalCategoryVersionId",globalCategoryVersionId,"versionNo",nextVersion,
                "requirementCount",canonical.size(),"reason",reason));
        return requirementSetDetail(setId);
    }

    public QualificationAssessment assess(Long setId,long technicianId,long regionId) {
        if(setId==null)return new QualificationAssessment("NOT_CONFIGURED",List.of(),List.of(),false);
        List<RequirementRow> requirements=jdbc.query("""
            SELECT q.id,q.qualification_code,q.name,r.requirement_level,
              EXISTS(
                SELECT 1 FROM app.technician_qualification_records record
                WHERE record.technician_user_id=? AND record.region_id=?
                  AND record.qualification_id=q.id AND record.status='VERIFIED'
                  AND record.valid_from<=CURRENT_DATE
                  AND (record.valid_until IS NULL OR record.valid_until>=CURRENT_DATE)
              ) AS satisfied
            FROM app.fault_category_qualification_requirements r
            JOIN app.technician_qualifications q ON q.id=r.qualification_id
            WHERE r.set_id=?
            ORDER BY r.requirement_level,q.name
            """,(rs,row)->new RequirementRow(rs.getLong(1),rs.getString(2),rs.getString(3),
                rs.getString(4),rs.getBoolean(5)),technicianId,regionId,setId);
        List<String> missingRequired=new ArrayList<>();
        List<String> missingPreferred=new ArrayList<>();
        for(RequirementRow item:requirements){
            if(item.satisfied())continue;
            if("REQUIRED".equals(item.level()))missingRequired.add(item.name());
            else missingPreferred.add(item.name());
        }
        String status=!missingRequired.isEmpty()?"MISSING":requirements.isEmpty()?"NOT_REQUIRED":"MATCHED";
        return new QualificationAssessment(status,List.copyOf(missingRequired),
            List.copyOf(missingPreferred),true);
    }

    public void assertEligible(Long setId,long technicianId,long regionId) {
        QualificationAssessment assessment=assess(setId,technicianId,regionId);
        if(!assessment.missingRequired().isEmpty())
            throw new DispatchService.DispatchBusinessRuleException(
                "The selected technician lacks required qualifications: "+String.join("、",assessment.missingRequired()));
    }

    private void authorizeCatalogReader(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()==RoleCode.TECHNICIAN){
            requireRolePermission(actor,"TECHNICIAN_QUALIFICATION_SUBMIT");
            return;
        }
        authorizeCampusCategoryManager(actor);
    }

    private void authorizeCampusCategoryManager(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN
            ||!authorization.hasCampusPermission(actor.id(),"FAULT_CATEGORY_MANAGE"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Campus fault-category management authority is required.");
    }

    private void authorizeReviewer(AppUserPrincipal actor,long regionId) {
        authorization.assertCurrentActor(actor);
        requireRole(actor,RoleCode.BUSINESS_ADMIN);
        if(!authorization.canAccessRegion(actor.id(),regionId,"TECHNICIAN_QUALIFICATION_REVIEW")
            ||!authorization.canAccessRegion(actor.id(),regionId,"WORK_ORDER_READ_SCOPED"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private void requireRolePermission(AppUserPrincipal actor,String permission) {
        Boolean allowed=jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)
            """,rs->rs.next()&&rs.getBoolean(1),actor.roleCode().name(),permission);
        if(!Boolean.TRUE.equals(allowed))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Qualification permission required.");
    }

    private void requireRole(AppUserPrincipal actor,RoleCode role) {
        if(actor.roleCode()!=role)throw new RegionAuthorizationService.RegionAccessDeniedException("The account role is not permitted.");
    }

    private Long activeQualificationId(String code) {
        return jdbc.query("""
            SELECT id FROM app.technician_qualifications WHERE qualification_code=? AND status='ACTIVE'
            """,rs->{
                if(!rs.next())throw new QualificationNotFoundException();
                return rs.getLong(1);
            },code);
    }

    private Map<String,Object> catalogItem(long id) {
        return jdbc.query("""
            SELECT id,qualification_code AS "qualificationCode",qualification_type AS "qualificationType",
              name,description,requires_expiry AS "requiresExpiry",status,row_version AS "rowVersion"
            FROM app.technician_qualifications WHERE id=?
            """,rs->{
                if(!rs.next())throw new QualificationNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("qualificationCode",rs.getString("qualificationCode"));
                item.put("qualificationType",rs.getString("qualificationType"));item.put("name",rs.getString("name"));
                item.put("description",rs.getString("description"));item.put("requiresExpiry",rs.getBoolean("requiresExpiry"));
                item.put("status",rs.getString("status"));item.put("rowVersion",rs.getLong("rowVersion"));
                return item;
            },id);
    }

    private Map<String,Object> recordDetail(long id) {
        return jdbc.query("""
            SELECT r.id,r.technician_user_id AS "technicianUserId",r.region_id AS "regionId",
              g.region_name AS "regionName",q.qualification_code AS "qualificationCode",q.name AS "qualificationName",
              q.qualification_type AS "qualificationType",r.credential_number AS "credentialNumber",
              r.valid_from AS "validFrom",r.valid_until AS "validUntil",
              r.evidence_description AS "evidenceDescription",r.status,r.row_version AS "rowVersion",
              r.submitted_at AS "submittedAt",r.updated_at AS "updatedAt",
              (SELECT review.decision FROM app.technician_qualification_reviews review
               WHERE review.record_id=r.id ORDER BY review.created_at DESC,review.id DESC LIMIT 1) AS "lastDecision"
            FROM app.technician_qualification_records r
            JOIN app.regions g ON g.id=r.region_id
            JOIN app.technician_qualifications q ON q.id=r.qualification_id
            WHERE r.id=?
            """,rs->{
                if(!rs.next())throw new QualificationNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("technicianUserId",rs.getLong("technicianUserId"));
                item.put("regionId",rs.getLong("regionId"));item.put("regionName",rs.getString("regionName"));
                item.put("qualificationCode",rs.getString("qualificationCode"));item.put("qualificationName",rs.getString("qualificationName"));
                item.put("qualificationType",rs.getString("qualificationType"));item.put("credentialNumber",rs.getString("credentialNumber"));
                item.put("validFrom",rs.getDate("validFrom").toLocalDate().toString());
                item.put("validUntil",rs.getDate("validUntil")==null?null:rs.getDate("validUntil").toLocalDate().toString());
                item.put("evidenceDescription",rs.getString("evidenceDescription"));item.put("status",rs.getString("status"));
                item.put("rowVersion",rs.getLong("rowVersion"));
                item.put("submittedAt",rs.getTimestamp("submittedAt").toInstant().toString());
                item.put("updatedAt",rs.getTimestamp("updatedAt").toInstant().toString());
                item.put("lastDecision",rs.getString("lastDecision"));
                return item;
            },id);
    }

    private Map<String,Object> requirementSetDetail(long id) {
        return jdbc.query("""
            SELECT s.id,s.global_category_version_id AS "globalCategoryVersionId",
              s.version_no AS "versionNo",s.status,s.reason,s.created_at AS "createdAt",
              COALESCE(jsonb_agg(jsonb_build_object(
                'qualificationId',q.id,'qualificationCode',q.qualification_code,
                'qualificationName',q.name,'requirementLevel',r.requirement_level
              ) ORDER BY q.name) FILTER(WHERE q.id IS NOT NULL),'[]'::jsonb)::text AS requirements
            FROM app.fault_category_qualification_sets s
            LEFT JOIN app.fault_category_qualification_requirements r ON r.set_id=s.id
            LEFT JOIN app.technician_qualifications q ON q.id=r.qualification_id
            WHERE s.id=?
            GROUP BY s.id
            """,(rs)->{
                if(!rs.next())throw new QualificationNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("globalCategoryVersionId",rs.getLong("globalCategoryVersionId"));
                item.put("versionNo",rs.getLong("versionNo"));item.put("setId",rs.getLong("id"));
                item.put("setVersion",rs.getLong("versionNo"));item.put("status",rs.getString("status"));
                item.put("reason",rs.getString("reason"));item.put("createdAt",rs.getTimestamp("createdAt").toInstant().toString());
                item.put("requirements",parseJsonArray(rs.getString("requirements")));
                return item;
            },id);
    }

    private Object parseJsonArray(String value) {
        try { return json.readValue(value,Object.class); }
        catch(Exception ex){throw new IllegalStateException("Unable to read qualification requirements.",ex);}
    }

    private void audit(long actor,String action,long resource,Map<String,Object> details) {
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,?,'TECHNICIAN_QUALIFICATION',?,'SUCCESS',?::jsonb || ?::jsonb)
            """,actor,action,Long.toString(resource),serialize(details), com.webcoursetask.platform.auth.AuthAuditService.context());
    }

    private void lockIdempotency(String scope) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))",rs->null,scope);
    }

    private String code(String value) {
        if(value==null||!value.matches("[A-Z][A-Z0-9_]{1,63}"))
            throw new IllegalArgumentException("Qualification code must use uppercase letters, numbers and underscores.");
        return value;
    }

    private String upper(String value,List<String> allowed,String field) {
        String result=value==null?"":value.trim().toUpperCase();
        if(!allowed.contains(result))throw new IllegalArgumentException("Invalid "+field+".");
        return result;
    }

    private String clientKey(String value) {
        if(value==null||!value.matches("[A-Za-z0-9._:-]{8,80}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private long version(String value) {
        if(value==null||value.isBlank())throw new QualificationPreconditionException();
        if(!value.matches("\\\"[0-9]{1,18}\\\""))
            throw new IllegalArgumentException("A strong numeric If-Match is required.");
        return Long.parseLong(value.substring(1,value.length()-1));
    }

    private LocalDate date(String value,LocalDate fallback) {
        if(value==null||value.isBlank()){
            if(fallback!=null)return fallback;
            throw new IllegalArgumentException("A valid date is required.");
        }
        try{return LocalDate.parse(value);}
        catch(DateTimeParseException ex){throw new IllegalArgumentException("Dates must use ISO YYYY-MM-DD format.");}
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
        catch(Exception ex){throw new IllegalStateException("Unable to fingerprint qualification request.",ex);}
    }

    private String serialize(Object value) {
        try{return json.writeValueAsString(value);}
        catch(Exception ex){throw new IllegalArgumentException("Unable to serialize qualification history.");}
    }

    public static class QualificationNotFoundException extends RuntimeException {}
    public static class QualificationPreconditionException extends RuntimeException {}
    public static class QualificationConflictException extends RuntimeException {}
    public static class QualificationBusinessRuleException extends RuntimeException {
        public QualificationBusinessRuleException(String message){super(message);}
    }
}
