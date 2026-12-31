package com.webcoursetask.platform.workorders;

import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.webcoursetask.platform.notifications.NotificationService;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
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
import java.util.Set;

@Service
public class RepairService {
    private static final Set<String> RECORD_TYPES=Set.of("ARRIVAL_CONFIRMED","INSPECTION","MEASURE","NOTE","CORRECTION");
    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final NotificationService notifications;
    private final ObjectMapper json;

    public RepairService(JdbcTemplate jdbc,RegionAuthorizationService authorization,
        NotificationService notifications,ObjectMapper json) {
        this.jdbc=jdbc;this.authorization=authorization;this.notifications=notifications;this.json=json;
    }

    public record AddRecordRequest(String recordType,String content,String arrivalMethod,
        String arrivalExplanation,Long arrivalEvidenceAttachmentId,Long correctsRecordId,String correctionReason) {}
    public record SafetyCheckAnswer(String itemCode,String outcome,String explanation) {}
    public record SafetyAssessmentRequest(List<SafetyCheckAnswer> checks) {}
    public record SubmitRequest(String diagnosis,String actionTaken,String resultSummary) {}
    private record OrderState(long id,long regionId,String status,long technicianId,long rowVersion) {}
    private record RoundState(long id,long workOrderId,long regionId,long technicianId,long assignmentId,
        int roundNo,String status,long rowVersion,Instant startedAt,Instant submittedAt) {}

    @Transactional(readOnly=true)
    public List<Map<String,Object>> personalHistory(AppUserPrincipal actor) {
        authorizeTechnician(actor);
        return jdbc.queryForList("""
            SELECT h.id,w.work_order_no AS number,w.facility_name_snapshot AS facility,w.event_description AS description,w.facility_no_snapshot AS "facilityNo",h.submitted_at AS "submittedAt",h.round_no AS "roundNo",
                w.region_name_snapshot AS region,h.started_at AS happened,h.round_no::text AS note,h.status AS outcome
            FROM app.work_order_repair_rounds h JOIN app.work_orders w ON w.id=h.work_order_id
            WHERE h.technician_user_id=? AND EXISTS (
              SELECT 1 FROM app.user_region_memberships m JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
              WHERE m.user_id=? AND m.membership_type='SERVICE_AREA' AND a.region_id=w.region_id_snapshot)
            ORDER BY h.started_at DESC,h.id DESC
            """, actor.id(),actor.id());
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> myRepairs(AppUserPrincipal actor) {
        authorizeTechnician(actor);
        return jdbc.query("""
            SELECT w.id AS "workOrderId",w.work_order_no AS "workOrderNo",w.status AS "workOrderStatus",
              w.row_version AS "workOrderRowVersion",w.priority,w.event_description AS "eventDescription",
              (SELECT d.rejection_reason FROM app.work_order_acceptance_decisions d
               WHERE d.work_order_id=w.id AND d.rejection_reason IS NOT NULL ORDER BY d.id DESC LIMIT 1) AS "reworkReason",
              w.facility_no_snapshot AS "facilityNo",w.facility_name_snapshot AS "facilityName",
              w.region_name_snapshot AS "regionName",
              r.id AS "repairRoundId",r.round_no AS "roundNo",r.status AS "roundStatus",
              r.row_version AS "roundRowVersion",r.started_at AS "startedAt",r.submitted_at AS "submittedAt"
            FROM app.work_orders w
            JOIN app.work_order_repair_rounds r ON r.work_order_id=w.id
            WHERE w.current_technician_user_id=?
              AND w.status IN ('IN_PROGRESS','PENDING_ACCEPTANCE')
              AND r.technician_user_id=? AND r.status IN ('IN_PROGRESS','SUBMITTED')
              AND EXISTS(SELECT 1 FROM app.user_region_memberships m
                JOIN app.active_region_ancestry a ON a.region_id=w.region_id_snapshot AND a.ancestor_id=m.region_id
                WHERE m.user_id=? AND m.membership_type='SERVICE_AREA')
            ORDER BY CASE w.priority WHEN 'URGENT' THEN 0 WHEN 'HIGH' THEN 1 ELSE 2 END,
              r.started_at DESC,r.id DESC
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("workOrderId",rs.getLong("workOrderId"));item.put("workOrderNo",rs.getString("workOrderNo"));
                item.put("workOrderStatus",rs.getString("workOrderStatus"));item.put("workOrderRowVersion",rs.getLong("workOrderRowVersion"));
                item.put("reworkReason",rs.getString("reworkReason"));item.put("priority",rs.getString("priority"));item.put("eventDescription",rs.getString("eventDescription"));
                item.put("facilityNo",rs.getString("facilityNo"));item.put("facilityName",rs.getString("facilityName"));
                item.put("regionName",rs.getString("regionName"));item.put("repairRoundId",rs.getLong("repairRoundId"));
                item.put("roundNo",rs.getInt("roundNo"));item.put("roundStatus",rs.getString("roundStatus"));
                item.put("roundRowVersion",rs.getLong("roundRowVersion"));
                item.put("startedAt",rs.getTimestamp("startedAt").toInstant().toString());
                Timestamp submitted=rs.getTimestamp("submittedAt");
                item.put("submittedAt",submitted==null?null:submitted.toInstant().toString());
                return item;
            },actor.id(),actor.id(),actor.id());
    }

    @Transactional(readOnly=true)
    public Map<String,Object> listRounds(AppUserPrincipal actor,long workOrderId) {
        authorization.assertCurrentActor(actor);
        OrderState order=order(workOrderId,false);
        authorizeRead(actor,order);
        String roundsSql="""
            SELECT id,work_order_id AS "workOrderId",round_no AS "roundNo",
              assignment_id AS "assignmentId",technician_user_id AS "technicianUserId",
              status,started_at AS "startedAt",submitted_at AS "submittedAt",row_version AS "rowVersion"
            FROM app.work_order_repair_rounds WHERE work_order_id=?
            """+(actor.roleCode()==RoleCode.TECHNICIAN?" AND technician_user_id=?":"")+" ORDER BY round_no,id";
        Object[] roundArgs=actor.roleCode()==RoleCode.TECHNICIAN
            ?new Object[]{workOrderId,actor.id()}:new Object[]{workOrderId};
        List<Map<String,Object>> items=jdbc.query(roundsSql,(rs,row)->{
            Map<String,Object> item=new LinkedHashMap<>();
            item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
            item.put("roundNo",rs.getInt("roundNo"));item.put("assignmentId",rs.getLong("assignmentId"));
            item.put("technicianUserId",rs.getLong("technicianUserId"));item.put("status",rs.getString("status"));
            item.put("startedAt",rs.getTimestamp("startedAt").toInstant().toString());
            Timestamp submitted=rs.getTimestamp("submittedAt");
            item.put("submittedAt",submitted==null?null:submitted.toInstant().toString());
            item.put("rowVersion",rs.getLong("rowVersion"));
            return item;
        },roundArgs);
        for(Map<String,Object> item:items){
            long roundId=((Number)item.get("id")).longValue();
            item.put("records",recordList(roundId));
            item.put("submission",submission(roundId));
            item.put("safetyAssessment",latestSafetyAssessment(roundId));
        }
        Map<String,Object> result=new LinkedHashMap<>();
        result.put("workOrderId",workOrderId);result.put("workOrderStatus",order.status());
        result.put("items",items);return result;
    }

    @Transactional
    public Map<String,Object> start(AppUserPrincipal actor,long workOrderId,String ifMatch,String idempotencyKey) {
        authorization.lockIdentityWrites();authorizeTechnician(actor);
        String key=clientKey(idempotencyKey);long expected=version(ifMatch);
        String digest=fingerprint(List.of(workOrderId,expected,"START_REPAIR"));
        lockIdempotency("repair-start:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,work_order_id,request_digest FROM app.work_order_repair_rounds
            WHERE technician_user_id=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"workOrderId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null){
            if(((Number)previous.get("workOrderId")).longValue()!=workOrderId||!digest.equals(previous.get("digest")))
                throw new RepairConflictException();
            long previousRoundId=((Number)previous.get("id")).longValue();
            RoundState previousRound=round(previousRoundId,false);
            authorizeRoundRead(actor,previousRound);
            if(previousRound.workOrderId()!=workOrderId)throw new RepairConflictException();
            return roundDetail(previousRoundId);
        }
        OrderState order=order(workOrderId,true);
        if(order.rowVersion()!=expected)throw new RepairConflictException();
        if(!"DISPATCHED".equals(order.status())||order.technicianId()!=actor.id())
            throw new RepairBusinessRuleException("Only the current dispatched technician can start repair.");
        Long assignmentId=jdbc.query("""
            SELECT id FROM app.work_order_assignments
            WHERE work_order_id=? AND assigned_to=? AND status='ACCEPTED'
            ORDER BY assignment_no DESC LIMIT 1 FOR UPDATE
            """,rs->rs.next()?rs.getLong(1):null,workOrderId,actor.id());
        if(assignmentId==null)throw new RepairBusinessRuleException("The current dispatch must be accepted before repair starts.");
        if(!coversRegion(actor.id(),order.regionId()))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        Integer next=jdbc.queryForObject("""
            SELECT COALESCE(max(round_no),0)+1 FROM app.work_order_repair_rounds WHERE work_order_id=?
            """,Integer.class,workOrderId);
        Long roundId=jdbc.queryForObject("""
            INSERT INTO app.work_order_repair_rounds(
              work_order_id,round_no,assignment_id,technician_user_id,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?) RETURNING id
            """,Long.class,workOrderId,next,assignmentId,actor.id(),key,digest);
        event(workOrderId,"REPAIR_ROUND_STARTED",actor.id(),Map.of(
            "repairRoundId",roundId,"assignmentId",assignmentId,"roundNo",next));
        int changed=jdbc.update("""
            UPDATE app.work_orders SET status='IN_PROGRESS',row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND status='DISPATCHED' AND current_technician_user_id=? AND row_version=?
            """,workOrderId,actor.id(),expected);
        if(changed!=1)throw new RepairConflictException();
        String acceptedRecordKey="accepted-"+sha256(key);
        jdbc.update("""
            INSERT INTO app.work_order_repair_records(
              work_order_id,repair_round_id,record_type,content,metadata,actor_id,idempotency_key,request_digest
            ) VALUES (?,?,'TASK_ACCEPTED','维修人员已确认接收本工单。','{}'::jsonb,?,?,?)
            """,workOrderId,roundId,actor.id(),acceptedRecordKey,
            fingerprint(List.of(roundId,"TASK_ACCEPTED",actor.id())));
        String startRecordKey="start-record-"+sha256(key);
        jdbc.update("""
            INSERT INTO app.work_order_repair_records(
              work_order_id,repair_round_id,record_type,content,metadata,actor_id,idempotency_key,request_digest
            ) VALUES (?,?,'STARTED','维修人员已开始本轮维修。','{}'::jsonb,?,?,?)
            """,workOrderId,roundId,actor.id(),startRecordKey,
            fingerprint(List.of(roundId,"STARTED",actor.id())));
        audit(actor.id(),"WORK_ORDER_REPAIR_START",roundId,Map.of(
            "workOrderId",workOrderId,"assignmentId",assignmentId,"roundNo",next));
        return roundDetail(roundId);
    }

    @Transactional
    public Map<String,Object> addRecord(AppUserPrincipal actor,long roundId,String idempotencyKey,AddRecordRequest body) {
        authorization.lockIdentityWrites();authorizeTechnician(actor);
        if(body==null)throw new IllegalArgumentException("A repair record is required.");
        String key=clientKey(idempotencyKey);
        String type=upper(body.recordType(),RECORD_TYPES,"record type");
        String content=required(body.content(),4000);
        Long corrects=body.correctsRecordId();
        Long arrivalEvidenceId=body.arrivalEvidenceAttachmentId();
        String correctionReason=optional(body.correctionReason(),1000);
        Map<String,Object> metadata=new LinkedHashMap<>();
        if("ARRIVAL_CONFIRMED".equals(type)){
            String method=upper(body.arrivalMethod(),Set.of("MANUAL"),"arrival method");
            metadata.put("arrivalMethod",method);
            if("MANUAL".equals(method)){
                metadata.put("arrivalExplanation",required(body.arrivalExplanation(),1000));
                if(arrivalEvidenceId==null)throw new IllegalArgumentException("手动到场确认必须先上传现场照片。");
                Boolean evidence=jdbc.query("""
                    SELECT EXISTS(SELECT 1 FROM app.work_order_repair_attachments
                     WHERE id=? AND repair_round_id=? AND uploader_user_id=?
                       AND evidence_type='ARRIVAL' AND status='AVAILABLE')
                    """,rs->rs.next()&&rs.getBoolean(1),arrivalEvidenceId,roundId,actor.id());
                if(!Boolean.TRUE.equals(evidence))throw new RepairBusinessRuleException("Upload an available arrival photo before confirming arrival.");
                metadata.put("arrivalEvidenceAttachmentId",arrivalEvidenceId);
            }else{
                if(arrivalEvidenceId!=null)throw new IllegalArgumentException("GPS arrival confirmation cannot reference a manual-arrival photo.");
                if(body.arrivalExplanation()!=null&&!body.arrivalExplanation().isBlank())
                    metadata.put("arrivalExplanation",optional(body.arrivalExplanation(),1000));
            }
        }else if(body.arrivalMethod()!=null||body.arrivalExplanation()!=null||arrivalEvidenceId!=null){
            throw new IllegalArgumentException("Arrival details are only valid for arrival confirmation records.");
        }
        if("CORRECTION".equals(type)){
            if(corrects==null)throw new IllegalArgumentException("A correction must reference an original record.");
            correctionReason=required(correctionReason,1000);
        }else if(corrects!=null||correctionReason!=null){
            throw new IllegalArgumentException("Correction fields are only valid for correction records.");
        }
        String digest=fingerprint(List.of(roundId,type,content,metadata,corrects==null?0:corrects,
            correctionReason==null?"":correctionReason));
        lockIdempotency("repair-record:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,repair_round_id,request_digest FROM app.work_order_repair_records
            WHERE actor_id=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"roundId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null){
            if(((Number)previous.get("roundId")).longValue()!=roundId||!digest.equals(previous.get("digest")))
                throw new RepairConflictException();
            RoundState previousRound=round(roundId,false);
            authorizeRoundRead(actor,previousRound);
            return recordDetail(((Number)previous.get("id")).longValue());
        }
        RoundState round=round(roundId,true);
        assertWritableRound(actor,round);
        if(!"ARRIVAL_CONFIRMED".equals(type)&&!hasClearedSafetyAssessment(roundId))
            throw new RepairBusinessRuleException("Complete and pass the safety checklist before adding repair work records.");
        if("ARRIVAL_CONFIRMED".equals(type)){
            Boolean alreadyArrived=jdbc.query("""
                SELECT EXISTS(SELECT 1 FROM app.work_order_repair_records
                  WHERE repair_round_id=? AND record_type='ARRIVAL_CONFIRMED')
                """,rs->rs.next()&&rs.getBoolean(1),roundId);
            if(Boolean.TRUE.equals(alreadyArrived))throw new RepairConflictException();
        }
        if("CORRECTION".equals(type)){
            Boolean originalExists=jdbc.query("""
                SELECT EXISTS(SELECT 1 FROM app.work_order_repair_records
                  WHERE id=? AND repair_round_id=?
                    AND record_type NOT IN ('CORRECTION','TASK_ACCEPTED','STARTED'))
                """,rs->rs.next()&&rs.getBoolean(1),corrects,roundId);
            if(!Boolean.TRUE.equals(originalExists))
                throw new RepairBusinessRuleException("The corrected record must be an original entry in this repair round.");
        }
        Long id=jdbc.queryForObject("""
            INSERT INTO app.work_order_repair_records(
              work_order_id,repair_round_id,record_type,content,metadata,corrects_record_id,
              correction_reason,actor_id,idempotency_key,request_digest
            ) VALUES (?,?,?, ?,?::jsonb,?,?,?,?,?) RETURNING id
            """,Long.class,round.workOrderId(),roundId,type,content,serialize(metadata),corrects,
            correctionReason,actor.id(),key,digest);
        event(round.workOrderId(),"ARRIVAL_CONFIRMED".equals(type)?"ARRIVAL_CONFIRMED":"REPAIR_RECORD_ADDED",
            actor.id(),Map.of("repairRoundId",roundId,"recordId",id,"recordType",type));
        audit(actor.id(),"WORK_ORDER_REPAIR_RECORD_ADD",id,Map.of(
            "workOrderId",round.workOrderId(),"repairRoundId",roundId,"recordType",type));
        return recordDetail(id);
    }

    @Transactional
    public Map<String,Object> submit(AppUserPrincipal actor,long roundId,String ifMatch,String idempotencyKey,SubmitRequest body) {
        authorization.lockIdentityWrites();authorizeTechnician(actor);
        if(body==null)throw new IllegalArgumentException("Repair result details are required.");
        String key=clientKey(idempotencyKey);long expected=version(ifMatch);
        String diagnosis=required(body.diagnosis(),2000);
        String action=required(body.actionTaken(),3000);
        String summary=required(body.resultSummary(),2000);
        String digest=fingerprint(List.of(roundId,expected,diagnosis,action,summary));
        lockIdempotency("repair-submit:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,repair_round_id,request_digest FROM app.work_order_repair_submissions
            WHERE technician_user_id=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"roundId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null){
            if(((Number)previous.get("roundId")).longValue()!=roundId||!digest.equals(previous.get("digest")))
                throw new RepairConflictException();
            RoundState previousRound=round(roundId,false);
            authorizeRoundRead(actor,previousRound);
            return submissionDetail(((Number)previous.get("id")).longValue());
        }
        RoundState round=round(roundId,true);assertWritableRound(actor,round);
        if(round.rowVersion()!=expected)throw new RepairConflictException();
        if(!hasArrivalConfirmation(roundId))
            throw new RepairBusinessRuleException("Confirm arrival before submitting repair results.");
        if(!hasClearedSafetyAssessment(roundId))
            throw new RepairBusinessRuleException("A cleared safety assessment is required before submitting repair results.");
        Long evidence=jdbc.queryForObject("""
            SELECT count(*) FROM app.work_order_repair_attachments
            WHERE repair_round_id=? AND uploader_user_id=? AND evidence_type='REPAIR_RESULT' AND status='AVAILABLE'
            """,Long.class,roundId,actor.id());
        if(evidence==null||evidence<1)
            throw new RepairBusinessRuleException("At least one available post-repair image is required before submission.");
        Timestamp submittedAt=jdbc.queryForObject("SELECT clock_timestamp()",Timestamp.class);
        Long submissionId=jdbc.queryForObject("""
            INSERT INTO app.work_order_repair_submissions(
              work_order_id,repair_round_id,technician_user_id,diagnosis,action_taken,result_summary,
              submitted_at,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,round.workOrderId(),roundId,actor.id(),diagnosis,action,summary,submittedAt,key,digest);
        event(round.workOrderId(),"REPAIR_SUBMITTED",actor.id(),Map.of(
            "repairRoundId",roundId,"submissionId",submissionId));
        int roundChanged=jdbc.update("""
            UPDATE app.work_order_repair_rounds SET status='SUBMITTED',submitted_at=?,row_version=row_version+1
            WHERE id=? AND status='IN_PROGRESS' AND row_version=?
            """,submittedAt,roundId,expected);
        if(roundChanged!=1)throw new RepairConflictException();
        OrderState order=order(round.workOrderId(),true);
        int orderChanged=jdbc.update("""
            UPDATE app.work_orders SET status='PENDING_ACCEPTANCE',row_version=row_version+1,updated_at=clock_timestamp()
            WHERE id=? AND status='IN_PROGRESS' AND current_technician_user_id=? AND row_version=?
            """,round.workOrderId(),actor.id(),order.rowVersion());
        if(orderChanged!=1)throw new RepairConflictException();
        Map<String,Object> acceptance=jdbc.query("""
            SELECT w.work_order_no AS "workOrderNo",a.acceptor_user_id AS "acceptanceUserId"
            FROM app.work_orders w
            LEFT JOIN app.work_order_acceptance_current c
              ON c.work_order_id=w.id AND c.status='ACTIVE'
            LEFT JOIN app.work_order_acceptance_assignments a
              ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
            WHERE w.id=? AND w.status='PENDING_ACCEPTANCE'
            """,rs->{
                if(!rs.next())throw new RepairNotFoundException();
                return Map.<String,Object>of("workOrderNo",rs.getString("workOrderNo"),
                    "acceptanceUserId",rs.getLong("acceptanceUserId"));
            },round.workOrderId());
        long acceptanceUserId=((Number)acceptance.get("acceptanceUserId")).longValue();
        String workOrderNo=(String)acceptance.get("workOrderNo");
        String message="工单 "+workOrderNo+" 第 "+round.roundNo()+" 轮维修已提交结果，请进入待验收流程。";
        if(acceptanceUserId>0) notifications.notifyUser(acceptanceUserId,"REPAIR_SUBMITTED","维修结果已提交，等待验收",
            message,"WORK_ORDER",round.workOrderId(),"repair-round:"+roundId+":submitted:acceptor");
        notifications.notifyDispatchAdmins(round.regionId(),"REPAIR_SUBMITTED",
            "工单维修结果已提交",acceptanceUserId>0?message:"工单 "+workOrderNo+" 已完成维修，请指派验收人员。","WORK_ORDER",round.workOrderId(),
            "repair-round:"+roundId+":submitted");
        audit(actor.id(),"WORK_ORDER_REPAIR_SUBMIT",submissionId,Map.of(
            "workOrderId",round.workOrderId(),"repairRoundId",roundId,"evidenceCount",evidence));
        return submissionDetail(submissionId);
    }

    @Transactional(readOnly=true)
    public Map<String,Object> safetyChecklist(AppUserPrincipal actor,long roundId) {
        RoundState round=round(roundId,false);authorizeRoundRead(actor,round);
        List<Map<String,Object>> items=jdbc.query("""
            SELECT item_code AS "itemCode",label,is_critical AS critical,sort_order AS "sortOrder"
            FROM app.work_order_repair_safety_items WHERE active ORDER BY sort_order
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("itemCode",rs.getString("itemCode"));item.put("label",rs.getString("label"));
                item.put("critical",rs.getBoolean("critical"));item.put("sortOrder",rs.getInt("sortOrder"));
                return item;
            });
        Map<String,Object> result=new LinkedHashMap<>();
        result.put("items",items);result.put("latestAssessment",latestSafetyAssessment(roundId));
        return result;
    }

    @Transactional
    public Map<String,Object> submitSafetyAssessment(AppUserPrincipal actor,long roundId,String idempotencyKey,
        SafetyAssessmentRequest body) {
        authorization.lockIdentityWrites();authorizeTechnician(actor);
        if(body==null||body.checks()==null)throw new IllegalArgumentException("A complete safety checklist is required.");
        String key=clientKey(idempotencyKey);
        List<Map<String,Object>> items=jdbc.query("""
            SELECT item_code AS "itemCode",label,is_critical AS critical
            FROM app.work_order_repair_safety_items WHERE active ORDER BY sort_order
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("itemCode",rs.getString("itemCode"));item.put("label",rs.getString("label"));
                item.put("critical",rs.getBoolean("critical"));return item;
            });
        if(body.checks().size()!=items.size())throw new IllegalArgumentException("Every safety checklist item must be answered exactly once.");
        Map<String,SafetyCheckAnswer> supplied=new LinkedHashMap<>();
        for(SafetyCheckAnswer answer:body.checks()){
            if(answer==null||answer.itemCode()==null||answer.itemCode().isBlank()
                ||supplied.putIfAbsent(answer.itemCode().trim(),answer)!=null)
                throw new IllegalArgumentException("Safety checklist item codes must be unique and valid.");
        }
        List<Map<String,Object>> normalized=new ArrayList<>();
        boolean blocked=false;
        for(Map<String,Object> item:items){
            String code=(String)item.get("itemCode");
            SafetyCheckAnswer answer=supplied.remove(code);
            if(answer==null)throw new IllegalArgumentException("A safety checklist item is missing: "+code);
            String outcome=upper(answer.outcome(),Set.of("PASS","FAIL","NOT_APPLICABLE"),"safety outcome");
            boolean critical=Boolean.TRUE.equals(item.get("critical"));
            String explanation=optional(answer.explanation(),1000);
            if(critical&&"NOT_APPLICABLE".equals(outcome))
                throw new IllegalArgumentException("Critical safety items cannot be marked not applicable.");
            if(("NOT_APPLICABLE".equals(outcome)||"FAIL".equals(outcome)))
                explanation=required(explanation,1000);
            Map<String,Object> check=new LinkedHashMap<>();
            check.put("itemCode",code);check.put("label",item.get("label"));check.put("critical",critical);
            check.put("outcome",outcome);check.put("explanation",explanation);
            normalized.add(check);
            blocked|="FAIL".equals(outcome);
        }
        if(!supplied.isEmpty())throw new IllegalArgumentException("The safety checklist contains an unknown item.");
        String digest=fingerprint(List.of(roundId,normalized));
        lockIdempotency("repair-safety:"+actor.id()+":"+key);
        Map<String,Object> previous=jdbc.query("""
            SELECT id,repair_round_id,request_digest FROM app.work_order_repair_safety_assessments
            WHERE technician_user_id=? AND idempotency_key=?
            """,rs->rs.next()?Map.of("id",rs.getLong(1),"roundId",rs.getLong(2),"digest",rs.getString(3)):null,
            actor.id(),key);
        if(previous!=null){
            if(((Number)previous.get("roundId")).longValue()!=roundId||!digest.equals(previous.get("digest")))
                throw new RepairConflictException();
            RoundState previousRound=round(roundId,false);
            authorizeRoundRead(actor,previousRound);
            return safetyAssessmentDetail(((Number)previous.get("id")).longValue());
        }
        RoundState round=round(roundId,true);assertWritableRound(actor,round);
        if(!hasArrivalConfirmation(roundId))
            throw new RepairBusinessRuleException("Confirm arrival with the required site evidence before completing the safety checklist.");
        Integer next=jdbc.queryForObject("""
            SELECT COALESCE(max(assessment_no),0)+1 FROM app.work_order_repair_safety_assessments
            WHERE repair_round_id=?
            """,Integer.class,roundId);
        Long id=jdbc.queryForObject("""
            INSERT INTO app.work_order_repair_safety_assessments(
              work_order_id,repair_round_id,technician_user_id,assessment_no,checks,idempotency_key,request_digest
            ) VALUES (?,?,?,?,?::jsonb,?,?) RETURNING id
            """,Long.class,round.workOrderId(),roundId,actor.id(),next,serialize(normalized),key,digest);
        audit(actor.id(),"WORK_ORDER_REPAIR_SAFETY_ASSESS",id,Map.of(
            "workOrderId",round.workOrderId(),"repairRoundId",roundId,
            "assessmentStatus",blocked?"BLOCKED":"CLEARED","assessmentNo",next));
        return safetyAssessmentDetail(id);
    }

    private Map<String,Object> latestSafetyAssessment(long roundId) {
        Long id=jdbc.query("""
            SELECT id FROM app.work_order_repair_safety_assessments
            WHERE repair_round_id=? ORDER BY assessment_no DESC LIMIT 1
            """,rs->rs.next()?rs.getLong(1):null,roundId);
        return id==null?null:safetyAssessmentDetail(id);
    }

    private Map<String,Object> safetyAssessmentDetail(long id) {
        return jdbc.query("""
            SELECT id,work_order_id AS "workOrderId",repair_round_id AS "repairRoundId",
              technician_user_id AS "technicianUserId",assessment_no AS "assessmentNo",
              assessment_status AS "assessmentStatus",checks::text AS checks,checked_at AS "checkedAt"
            FROM app.work_order_repair_safety_assessments WHERE id=?
            """,rs->{
                if(!rs.next())throw new RepairNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("repairRoundId",rs.getLong("repairRoundId"));item.put("technicianUserId",rs.getLong("technicianUserId"));
                item.put("assessmentNo",rs.getInt("assessmentNo"));item.put("assessmentStatus",rs.getString("assessmentStatus"));
                try{
                    item.put("checks",json.readValue(rs.getString("checks"),new TypeReference<List<Map<String,Object>>>(){}));
                }catch(Exception ex){throw new IllegalStateException("Unable to read safety assessment checks.",ex);}
                item.put("checkedAt",rs.getTimestamp("checkedAt").toInstant().toString());
                return item;
            },id);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> records(AppUserPrincipal actor,long roundId) {
        authorization.assertCurrentActor(actor);
        RoundState round=round(roundId,false);
        authorizeRoundRead(actor,round);
        return recordList(roundId);
    }

    private List<Map<String,Object>> recordList(long roundId) {
        return jdbc.query("""
            SELECT id,work_order_id AS "workOrderId",repair_round_id AS "repairRoundId",
              record_type AS "recordType",content,metadata::text AS metadata,
              corrects_record_id AS "correctsRecordId",correction_reason AS "correctionReason",
              actor_id AS "actorId",created_at AS "createdAt"
            FROM app.work_order_repair_records WHERE repair_round_id=?
            ORDER BY created_at,id
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("repairRoundId",rs.getLong("repairRoundId"));item.put("recordType",rs.getString("recordType"));
                item.put("content",rs.getString("content"));item.put("metadata",parseObject(rs.getString("metadata")));
                long corrects=rs.getLong("correctsRecordId");item.put("correctsRecordId",rs.wasNull()?null:corrects);
                item.put("correctionReason",rs.getString("correctionReason"));item.put("actorId",rs.getLong("actorId"));
                item.put("createdAt",rs.getTimestamp("createdAt").toInstant().toString());return item;
            },roundId);
    }

    private Map<String,Object> roundDetail(long roundId) {
        List<Map<String,Object>> rows=jdbc.query("""
            SELECT id,work_order_id AS "workOrderId",round_no AS "roundNo",assignment_id AS "assignmentId",
              technician_user_id AS "technicianUserId",status,started_at AS "startedAt",
              submitted_at AS "submittedAt",row_version AS "rowVersion"
            FROM app.work_order_repair_rounds WHERE id=?
            """,(rs,row)->{
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("roundNo",rs.getInt("roundNo"));item.put("assignmentId",rs.getLong("assignmentId"));
                item.put("technicianUserId",rs.getLong("technicianUserId"));item.put("status",rs.getString("status"));
                item.put("startedAt",rs.getTimestamp("startedAt").toInstant().toString());
                Timestamp submitted=rs.getTimestamp("submittedAt");
                item.put("submittedAt",submitted==null?null:submitted.toInstant().toString());
                item.put("rowVersion",rs.getLong("rowVersion"));
                return item;
            },roundId);
        if(rows.isEmpty())throw new RepairNotFoundException();
        Map<String,Object> item=rows.get(0);
        item.put("records",recordList(roundId));item.put("submission",submission(roundId));
        item.put("safetyAssessment",latestSafetyAssessment(roundId));
        return item;
    }

    private Map<String,Object> recordDetail(long id) {
        return jdbc.query("""
            SELECT id,work_order_id AS "workOrderId",repair_round_id AS "repairRoundId",
              record_type AS "recordType",content,metadata::text AS metadata,
              corrects_record_id AS "correctsRecordId",correction_reason AS "correctionReason",
              actor_id AS "actorId",created_at AS "createdAt"
            FROM app.work_order_repair_records WHERE id=?
            """,rs->{
                if(!rs.next())throw new RepairNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("repairRoundId",rs.getLong("repairRoundId"));item.put("recordType",rs.getString("recordType"));
                item.put("content",rs.getString("content"));item.put("metadata",parseObject(rs.getString("metadata")));
                long corrects=rs.getLong("correctsRecordId");item.put("correctsRecordId",rs.wasNull()?null:corrects);
                item.put("correctionReason",rs.getString("correctionReason"));item.put("actorId",rs.getLong("actorId"));
                item.put("createdAt",rs.getTimestamp("createdAt").toInstant().toString());return item;
            },id);
    }

    private Map<String,Object> submission(long roundId) {
        return jdbc.query("""
            SELECT id,diagnosis,action_taken AS "actionTaken",result_summary AS "resultSummary",
              submitted_at AS "submittedAt"
            FROM app.work_order_repair_submissions WHERE repair_round_id=?
            """,rs->{
                if(!rs.next())return null;
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("diagnosis",rs.getString("diagnosis"));
                item.put("actionTaken",rs.getString("actionTaken"));item.put("resultSummary",rs.getString("resultSummary"));
                item.put("submittedAt",rs.getTimestamp("submittedAt").toInstant().toString());return item;
            },roundId);
    }

    private Map<String,Object> submissionDetail(long id) {
        return jdbc.query("""
            SELECT id,work_order_id AS "workOrderId",repair_round_id AS "repairRoundId",
              diagnosis,action_taken AS "actionTaken",result_summary AS "resultSummary",submitted_at AS "submittedAt"
            FROM app.work_order_repair_submissions WHERE id=?
            """,rs->{
                if(!rs.next())throw new RepairNotFoundException();
                Map<String,Object> item=new LinkedHashMap<>();
                item.put("id",rs.getLong("id"));item.put("workOrderId",rs.getLong("workOrderId"));
                item.put("repairRoundId",rs.getLong("repairRoundId"));item.put("diagnosis",rs.getString("diagnosis"));
                item.put("actionTaken",rs.getString("actionTaken"));item.put("resultSummary",rs.getString("resultSummary"));
                item.put("submittedAt",rs.getTimestamp("submittedAt").toInstant().toString());return item;
            },id);
    }

    private OrderState order(long id,boolean lock) {
        String sql="SELECT id,region_id_snapshot,status,COALESCE(current_technician_user_id,0),row_version FROM app.work_orders WHERE id=?"
            +(lock?" FOR UPDATE":"");
        return jdbc.query(sql,rs->{
            if(!rs.next())throw new RepairNotFoundException();
            return new OrderState(rs.getLong(1),rs.getLong(2),rs.getString(3),rs.getLong(4),rs.getLong(5));
        },id);
    }

    private RoundState round(long id,boolean lock) {
        String sql="""
            SELECT r.id,r.work_order_id,w.region_id_snapshot,r.technician_user_id,r.assignment_id,
              r.round_no,r.status,r.row_version,r.started_at,r.submitted_at
            FROM app.work_order_repair_rounds r JOIN app.work_orders w ON w.id=r.work_order_id
            WHERE r.id=?
            """+(lock?" FOR UPDATE OF w,r":"");
        return jdbc.query(sql,rs->{
            if(!rs.next())throw new RepairNotFoundException();
            Timestamp submitted=rs.getTimestamp("submitted_at");
            return new RoundState(rs.getLong("id"),rs.getLong("work_order_id"),rs.getLong("region_id_snapshot"),
                rs.getLong("technician_user_id"),rs.getLong("assignment_id"),rs.getInt("round_no"),
                rs.getString("status"),rs.getLong("row_version"),rs.getTimestamp("started_at").toInstant(),
                submitted==null?null:submitted.toInstant());
        },id);
    }

    private void assertWritableRound(AppUserPrincipal actor,RoundState round) {
        if(round.technicianId()!=actor.id()||!"IN_PROGRESS".equals(round.status()))
            throw new RepairNotFoundException();
        OrderState order=order(round.workOrderId(),true);
        if(!"IN_PROGRESS".equals(order.status())||order.technicianId()!=actor.id()
            ||!coversRegion(actor.id(),order.regionId()))
            throw new RepairBusinessRuleException("The repair round is no longer assigned to this technician.");
        Boolean accepted=jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.work_order_assignments
             WHERE id=? AND work_order_id=? AND assigned_to=? AND status='ACCEPTED')
            """,rs->rs.next()&&rs.getBoolean(1),round.assignmentId(),round.workOrderId(),actor.id());
        if(!Boolean.TRUE.equals(accepted))throw new RepairBusinessRuleException("The accepted dispatch is no longer current.");
    }

    private void authorizeRead(AppUserPrincipal actor,OrderState order) {
        if(actor.roleCode()==RoleCode.TECHNICIAN){
            authorizeTechnician(actor);
            if(!coversRegion(actor.id(),order.regionId()))throw new RepairNotFoundException();
            Boolean own=jdbc.query("""
                SELECT EXISTS(SELECT 1 FROM app.work_order_repair_rounds
                 WHERE work_order_id=? AND technician_user_id=?)
                 OR EXISTS(SELECT 1 FROM app.work_order_assignments a
                   JOIN app.work_orders w ON w.id=a.work_order_id
                   WHERE a.work_order_id=? AND a.assigned_to=? AND a.status='ACCEPTED'
                     AND w.status='DISPATCHED' AND w.current_technician_user_id=?)
                """,rs->rs.next()&&rs.getBoolean(1),order.id(),actor.id(),order.id(),actor.id(),actor.id());
            if(!Boolean.TRUE.equals(own))throw new RepairNotFoundException();
            return;
        }
        if(actor.roleCode()==RoleCode.ACCEPTOR){
            authorizeAcceptorRead(actor,order.id(),order.regionId());
            return;
        }
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN
            ||!authorization.canAccessRegion(actor.id(),order.regionId(),"WORK_ORDER_READ_SCOPED"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private void authorizeRoundRead(AppUserPrincipal actor,RoundState round) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()==RoleCode.TECHNICIAN){
            authorizeTechnician(actor);
            if(round.technicianId()!=actor.id()||!coversRegion(actor.id(),round.regionId()))
                throw new RepairNotFoundException();
            return;
        }
        if(actor.roleCode()==RoleCode.ACCEPTOR){
            authorizeAcceptorRead(actor,round.workOrderId(),round.regionId());
            return;
        }
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN
            ||!authorization.canAccessRegion(actor.id(),round.regionId(),"WORK_ORDER_READ_SCOPED"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private void authorizeAcceptorRead(AppUserPrincipal actor,long workOrderId,long regionId) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.ACCEPTOR
            ||!rolePermission("ACCEPTOR","ACCEPTANCE_CURRENT_ASSIGNMENT")
            ||!coversRegion(actor.id(),regionId))
            throw new RepairNotFoundException();
        Boolean assigned=jdbc.query("""
            SELECT EXISTS(
              SELECT 1 FROM app.work_order_acceptance_current c
              JOIN app.work_order_acceptance_assignments a
                ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
              JOIN app.work_orders w ON w.id=c.work_order_id
              WHERE c.work_order_id=? AND a.acceptor_user_id=? AND c.status='ACTIVE'
                AND w.status='PENDING_ACCEPTANCE')
            """,rs->rs.next()&&rs.getBoolean(1),workOrderId,actor.id());
        if(!Boolean.TRUE.equals(assigned))throw new RepairNotFoundException();
    }

    private void authorizeTechnician(AppUserPrincipal actor) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.TECHNICIAN||!rolePermission("TECHNICIAN","TECHNICIAN_REPAIR_EXECUTE"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Technician repair permission required.");
    }

    private boolean hasArrivalConfirmation(long roundId) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.work_order_repair_records
              WHERE repair_round_id=? AND record_type='ARRIVAL_CONFIRMED')
            """,rs->rs.next()&&rs.getBoolean(1),roundId));
    }

    private boolean hasClearedSafetyAssessment(long roundId) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.work_order_repair_safety_assessments s
              WHERE s.repair_round_id=? AND s.assessment_status='CLEARED'
                AND s.assessment_no=(SELECT max(latest.assessment_no)
                  FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=?))
            """,rs->rs.next()&&rs.getBoolean(1),roundId,roundId));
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
            SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)
            """,rs->rs.next()&&rs.getBoolean(1),role,permission));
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
            VALUES (?,?,'WORK_ORDER_REPAIR',?,'SUCCESS',?::jsonb || ?::jsonb)
            """,actorId,action,Long.toString(resourceId),serialize(details), com.webcoursetask.platform.auth.AuthAuditService.context());
    }

    private void lockIdempotency(String scope) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))",rs->null,scope);
    }

    private String clientKey(String value) {
        if(value==null||!value.matches("[A-Za-z0-9._:-]{8,64}"))
            throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return value;
    }

    private long version(String value) {
        if(value==null||value.isBlank())throw new RepairPreconditionException();
        if(!value.matches("\\\"[0-9]{1,18}\\\""))
            throw new IllegalArgumentException("A strong numeric If-Match is required.");
        return Long.parseLong(value.substring(1,value.length()-1));
    }

    private String upper(String value,Set<String> allowed,String label) {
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
        catch(Exception ex){throw new IllegalStateException("Unable to fingerprint repair request.",ex);}
    }

    private String sha256(String value) {
        try{return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8)));}
        catch(Exception ex){throw new IllegalStateException(ex);}
    }

    private String serialize(Object value) {
        try{return json.writeValueAsString(value);}
        catch(Exception ex){throw new IllegalArgumentException("Unable to serialize repair history.",ex);}
    }

    private Map<String,Object> parseObject(String value) {
        try{return json.readValue(value,new TypeReference<Map<String,Object>>(){});}
        catch(Exception ex){throw new IllegalStateException("Unable to read repair record metadata.",ex);}
    }

    public static class RepairNotFoundException extends RuntimeException {}
    public static class RepairPreconditionException extends RuntimeException {}
    public static class RepairConflictException extends RuntimeException {}
    public static class RepairBusinessRuleException extends RuntimeException {
        public RepairBusinessRuleException(String message){super(message);}
    }
}
