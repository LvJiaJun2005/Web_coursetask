package com.webcoursetask.platform.workorders;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.webcoursetask.platform.reports.FaultReportImageSanitizer;
import com.webcoursetask.platform.reports.PrivateAttachmentStorage;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;
import org.springframework.web.multipart.MultipartFile;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Instant;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.UUID;

@Service
public class RepairAttachmentService {
    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final FaultReportImageSanitizer sanitizer;
    private final PrivateAttachmentStorage storage;
    private final ObjectMapper json;

    public RepairAttachmentService(JdbcTemplate jdbc,RegionAuthorizationService authorization,
        FaultReportImageSanitizer sanitizer,PrivateAttachmentStorage storage,ObjectMapper json) {
        this.jdbc=jdbc;this.authorization=authorization;this.sanitizer=sanitizer;this.storage=storage;this.json=json;
    }

    public record AttachmentView(long id,long repairRoundId,String evidenceType,String fileName,String mediaType,
        int byteSize,int width,int height,Instant createdAt) {}

    /**
     * Upload and publish within one database transaction. If promotion fails, the
     * metadata insert rolls back and the registered storage callback removes staging data.
     */
    @Transactional
    public AttachmentView uploadAndPublish(AppUserPrincipal actor,long roundId,String evidenceType,
        String idempotencyKey,MultipartFile file) {
        long id=upload(actor,roundId,evidenceType,idempotencyKey,file);
        return publish(actor,roundId,id);
    }
    public record AttachmentContent(String fileName,String mediaType,byte[] bytes) {}
    private record Existing(long id,long roundId,String digest) {}
    private record Stored(long id,long workOrderId,long roundId,long uploaderId,String evidenceType,UUID storageKey,
        String fileName,String mediaType,int byteSize,String sha256,int width,int height,String status,Instant createdAt) {}
    private record RoundOwner(long workOrderId,long regionId,long technicianId,String roundStatus,String workOrderStatus,long currentTechnicianId) {}

    private long upload(AppUserPrincipal actor,long roundId,String evidenceType,String idempotencyKey,MultipartFile file) {
        authorization.assertCurrentActor(actor);requireTechnician(actor);
        String purpose=upper(evidenceType);
        String key=validKey(idempotencyKey);
        // Reject non-owners and inactive rounds before spending CPU on image decoding.
        // This is only a preflight: ownership and workflow state are checked again under row locks below.
        assertCurrentTechnicianRound(actor,roundId,false);
        if("REPAIR_RESULT".equals(purpose)&&!hasClearedSafetyAssessment(roundId))
            throw new RepairBusinessRuleException("A cleared safety assessment is required before uploading repair-result evidence.");
        if(file==null||file.isEmpty()||file.getSize()>FaultReportImageSanitizer.MAX_INPUT_BYTES)
            throw new FaultReportImageSanitizer.AttachmentRejectedException("图片为空或超过 10 MiB。");
        byte[] input=readBounded(file);
        FaultReportImageSanitizer.SanitizedImage image=sanitizer.sanitize(input,file.getOriginalFilename());
        String digest=sha256(roundId+"|"+purpose+"|"+image.sha256()+"|"+image.fileName());
        authorization.lockIdentityWrites();authorization.assertCurrentActor(actor);requireTechnician(actor);
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))",rs->null,
            "repair-attachment:"+actor.id()+":"+key);
        // Revalidate current ownership and workflow state under locks before idempotent replay.
        // An old uploader must not use a completed/reassigned round to retrieve a prior receipt.
        RoundOwner owner=assertCurrentTechnicianRound(actor,roundId,true);
        if("REPAIR_RESULT".equals(purpose)&&!hasClearedSafetyAssessment(roundId))
            throw new RepairBusinessRuleException("A cleared safety assessment is required before uploading repair-result evidence.");
        Existing previous=jdbc.query("""
            SELECT id,repair_round_id,request_digest FROM app.work_order_repair_attachments
            WHERE uploader_user_id=? AND idempotency_key=? FOR UPDATE
            """,rs->rs.next()?new Existing(rs.getLong(1),rs.getLong(2),rs.getString(3)):null,actor.id(),key);
        if(previous!=null){
            if(previous.roundId()!=roundId||!previous.digest().equals(digest))throw new RepairAttachmentConflictException();
            return previous.id();
        }
        Long count=jdbc.queryForObject("SELECT count(*) FROM app.work_order_repair_attachments WHERE repair_round_id=?",
            Long.class,roundId);
        Long bytes=jdbc.queryForObject("SELECT COALESCE(sum(byte_size),0) FROM app.work_order_repair_attachments WHERE repair_round_id=?",
            Long.class,roundId);
        if((count!=null&&count>=5)||(bytes!=null&&bytes+image.bytes().length>26214400))
            throw new RepairAttachmentQuotaException();
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))",rs->null,
            "repair-attachment-rate:"+actor.id());
        Long recent=jdbc.queryForObject("""
            SELECT count(*) FROM app.work_order_repair_attachments
            WHERE uploader_user_id=? AND created_at>=CURRENT_TIMESTAMP-interval '1 hour'
            """,Long.class,actor.id());
        if(recent!=null&&recent>=20)throw new RepairAttachmentRateLimitException();
        UUID storageKey=UUID.randomUUID();
        storage.stage(storageKey,image.bytes());
        registerAfterCompletion(()->{},()->storage.deleteStage(storageKey));
        Long id=jdbc.queryForObject("""
            INSERT INTO app.work_order_repair_attachments(work_order_id,repair_round_id,uploader_user_id,evidence_type,
              storage_key,original_file_name,media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,owner.workOrderId(),roundId,actor.id(),purpose,storageKey,image.fileName(),image.mediaType(),
            image.bytes().length,image.sha256(),image.width(),image.height(),key,digest);
        audit(actor.id(),"WORK_ORDER_REPAIR_ATTACHMENT_UPLOAD",id,
            Map.of("workOrderId",owner.workOrderId(),"repairRoundId",roundId,"evidenceType",purpose,
                "mediaType",image.mediaType(),"byteSize",image.bytes().length));
        return id;
    }

    private AttachmentView publish(AppUserPrincipal actor,long roundId,long attachmentId) {
        authorization.lockIdentityWrites();authorization.assertCurrentActor(actor);requireTechnician(actor);
        Stored attachment=stored(roundId,attachmentId,actor.id(),true);
        if("AVAILABLE".equals(attachment.status())){
            storage.deleteStage(attachment.storageKey());return view(attachment);
        }
        RoundOwner owner=roundOwner(roundId,true);
        if(owner.technicianId()!=actor.id()||owner.currentTechnicianId()!=actor.id()
            ||!"IN_PROGRESS".equals(owner.roundStatus())||!"IN_PROGRESS".equals(owner.workOrderStatus()))
            throw new RepairAttachmentNotFoundException();
        if(!coversRegion(actor.id(),owner.regionId()))throw new RegionAuthorizationService.RegionScopeDeniedException();
        if("REPAIR_RESULT".equals(attachment.evidenceType())&&!hasClearedSafetyAssessment(roundId))
            throw new RepairBusinessRuleException("A cleared safety assessment is required before publishing repair-result evidence.");
        String extension=extension(attachment.mediaType());
        boolean created=storage.promote(attachment.storageKey(),extension,attachment.sha256());
        registerAfterCompletion(()->storage.deleteStage(attachment.storageKey()),
            created?()->storage.deletePublished(attachment.storageKey(),extension):null);
        int changed=jdbc.update("""
            UPDATE app.work_order_repair_attachments SET status='AVAILABLE'
            WHERE id=? AND repair_round_id=? AND uploader_user_id=? AND status='PENDING_STORAGE'
            """,attachmentId,roundId,actor.id());
        if(changed!=1)throw new RepairAttachmentConflictException();
        audit(actor.id(),"WORK_ORDER_REPAIR_ATTACHMENT_PUBLISH",attachmentId,
            Map.of("workOrderId",attachment.workOrderId(),"repairRoundId",roundId));
        return view(new Stored(attachment.id(),attachment.workOrderId(),attachment.roundId(),attachment.uploaderId(),
            attachment.evidenceType(),attachment.storageKey(),attachment.fileName(),attachment.mediaType(),
            attachment.byteSize(),attachment.sha256(),attachment.width(),attachment.height(),"AVAILABLE",attachment.createdAt()));
    }

    @Transactional(readOnly=true)
    public List<AttachmentView> list(AppUserPrincipal actor,long roundId) {
        RoundOwner owner=roundOwner(roundId,false);authorizeRead(actor,owner);
        return jdbc.query("""
            SELECT id,work_order_id,repair_round_id,uploader_user_id,evidence_type,storage_key,original_file_name,
              media_type,byte_size,sha256,width,height,status,created_at
            FROM app.work_order_repair_attachments
            WHERE repair_round_id=? AND status='AVAILABLE'
            ORDER BY created_at,id
            """,(rs,row)->view(map(rs)),roundId);
    }

    @Transactional
    public AttachmentContent download(AppUserPrincipal actor,long roundId,long attachmentId) {
        RoundOwner owner=roundOwner(roundId,false);authorizeRead(actor,owner);
        Stored attachment=stored(roundId,attachmentId,null,false);
        if(!"AVAILABLE".equals(attachment.status()))throw new RepairAttachmentNotFoundException();
        byte[] bytes=storage.read(attachment.storageKey(),extension(attachment.mediaType()),attachment.sha256());
        audit(actor.id(),"WORK_ORDER_REPAIR_ATTACHMENT_DOWNLOAD",attachmentId,
            Map.of("workOrderId",owner.workOrderId(),"repairRoundId",roundId));
        return new AttachmentContent(attachment.fileName(),attachment.mediaType(),bytes);
    }

    private void authorizeRead(AppUserPrincipal actor,RoundOwner owner) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()==RoleCode.TECHNICIAN){
            requireTechnician(actor);
            if(owner.technicianId()!=actor.id()||!coversRegion(actor.id(),owner.regionId()))
                throw new RepairAttachmentNotFoundException();
            return;
        }
        if(actor.roleCode()==RoleCode.ACCEPTOR){
            Boolean hasAcceptanceRolePermission=jdbc.query("""
                SELECT EXISTS(SELECT 1 FROM app.role_permissions
                  WHERE role_code='ACCEPTOR' AND permission_code='ACCEPTANCE_CURRENT_ASSIGNMENT')
                """,rs->rs.next()&&rs.getBoolean(1));
            if(!Boolean.TRUE.equals(hasAcceptanceRolePermission)||!coversRegion(actor.id(),owner.regionId()))
                throw new RepairAttachmentNotFoundException();
            Boolean assigned=jdbc.query("""
                SELECT EXISTS(
                  SELECT 1 FROM app.work_order_acceptance_current c
                  JOIN app.work_order_acceptance_assignments a
                    ON a.work_order_id=c.work_order_id AND a.id=c.assignment_id
                  JOIN app.work_orders w ON w.id=c.work_order_id
                  WHERE c.work_order_id=? AND a.acceptor_user_id=? AND c.status='ACTIVE'
                    AND w.status='PENDING_ACCEPTANCE')
                """,rs->rs.next()&&rs.getBoolean(1),owner.workOrderId(),actor.id());
            if(!Boolean.TRUE.equals(assigned))throw new RepairAttachmentNotFoundException();
            return;
        }
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN
            ||!authorization.canAccessRegion(actor.id(),owner.regionId(),"WORK_ORDER_READ_SCOPED"))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    private RoundOwner assertCurrentTechnicianRound(AppUserPrincipal actor,long roundId,boolean lock) {
        RoundOwner owner=roundOwner(roundId,lock);
        if(owner.technicianId()!=actor.id()||owner.currentTechnicianId()!=actor.id()
            ||!"IN_PROGRESS".equals(owner.roundStatus())||!"IN_PROGRESS".equals(owner.workOrderStatus()))
            throw new RepairAttachmentNotFoundException();
        if(!coversRegion(actor.id(),owner.regionId()))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        return owner;
    }

    private RoundOwner roundOwner(long roundId,boolean lock) {
        String sql="""
            SELECT r.work_order_id,w.region_id_snapshot,r.technician_user_id,r.status,
              w.status,w.current_technician_user_id
            FROM app.work_order_repair_rounds r JOIN app.work_orders w ON w.id=r.work_order_id
            WHERE r.id=?
            """+(lock?" FOR UPDATE OF w,r":"");
        return jdbc.query(sql,rs->{
            if(!rs.next())throw new RepairAttachmentNotFoundException();
            return new RoundOwner(rs.getLong(1),rs.getLong(2),rs.getLong(3),rs.getString(4),
                rs.getString(5),rs.getLong(6));
        },roundId);
    }

    private Stored stored(long roundId,long attachmentId,Long uploaderId,boolean lock) {
        String sql="""
            SELECT id,work_order_id,repair_round_id,uploader_user_id,evidence_type,storage_key,original_file_name,
              media_type,byte_size,sha256,width,height,status,created_at
            FROM app.work_order_repair_attachments WHERE repair_round_id=? AND id=?
            """+(uploaderId==null?"":" AND uploader_user_id=?")+(lock?" FOR UPDATE":"");
        Object[] args=uploaderId==null?new Object[]{roundId,attachmentId}:new Object[]{roundId,attachmentId,uploaderId};
        return jdbc.query(sql,rs->{if(!rs.next())throw new RepairAttachmentNotFoundException();return map(rs);},args);
    }

    private Stored map(ResultSet rs)throws SQLException {
        return new Stored(rs.getLong("id"),rs.getLong("work_order_id"),rs.getLong("repair_round_id"),
            rs.getLong("uploader_user_id"),rs.getString("evidence_type"),rs.getObject("storage_key",UUID.class),
            rs.getString("original_file_name"),rs.getString("media_type"),rs.getInt("byte_size"),
            rs.getString("sha256"),rs.getInt("width"),
            rs.getInt("height"),rs.getString("status"),rs.getTimestamp("created_at").toInstant());
    }

    private AttachmentView view(Stored attachment) {
        return new AttachmentView(attachment.id(),attachment.roundId(),attachment.evidenceType(),attachment.fileName(),
            attachment.mediaType(),attachment.byteSize(),attachment.width(),attachment.height(),attachment.createdAt());
    }

    private void requireTechnician(AppUserPrincipal actor) {
        if(actor.roleCode()!=RoleCode.TECHNICIAN||!Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions
             WHERE role_code='TECHNICIAN' AND permission_code='TECHNICIAN_REPAIR_EXECUTE')
            """,rs->rs.next()&&rs.getBoolean(1))))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Technician repair permission required.");
    }

    private boolean coversRegion(long userId,long regionId) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.user_region_memberships m
              JOIN app.active_region_ancestry a ON a.ancestor_id=m.region_id
              WHERE m.user_id=? AND m.membership_type='SERVICE_AREA' AND a.region_id=?)
            """,rs->rs.next()&&rs.getBoolean(1),userId,regionId));
    }

    private void audit(long actorId,String action,long resourceId,Map<String,Object> details) {
        try{
            jdbc.update("""
                INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
                VALUES (?,?,'WORK_ORDER_REPAIR_ATTACHMENT',?,'SUCCESS',?::jsonb || ?::jsonb)
                """,actorId,action,Long.toString(resourceId),json.writeValueAsString(details), com.webcoursetask.platform.auth.AuthAuditService.context());
        }catch(Exception ex){throw new IllegalStateException("Could not record repair evidence audit event.",ex);}
    }

    private byte[] readBounded(MultipartFile file) {
        try(InputStream input=file.getInputStream()){
            byte[] bytes=input.readNBytes(FaultReportImageSanitizer.MAX_INPUT_BYTES+1);
            if(bytes.length>FaultReportImageSanitizer.MAX_INPUT_BYTES)
                throw new FaultReportImageSanitizer.AttachmentRejectedException("图片超过 10 MiB。");
            return bytes;
        }catch(IOException ex){throw new FaultReportImageSanitizer.AttachmentRejectedException("无法读取上传图片。");}
    }

    private String validKey(String key) {
        if(key==null||!key.matches("[A-Za-z0-9._:-]{8,64}"))throw new IllegalArgumentException("A valid Idempotency-Key is required.");
        return key;
    }
    private boolean hasClearedSafetyAssessment(long roundId) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.work_order_repair_safety_assessments s
              WHERE s.repair_round_id=? AND s.assessment_status='CLEARED'
                AND s.assessment_no=(SELECT max(latest.assessment_no)
                  FROM app.work_order_repair_safety_assessments latest WHERE latest.repair_round_id=?))
            """,rs->rs.next()&&rs.getBoolean(1),roundId,roundId));
    }
    private String upper(String value) {
        if(value==null)throw new IllegalArgumentException("Evidence type is required.");
        String normalized=value.trim().toUpperCase(java.util.Locale.ROOT);
        if(!java.util.Set.of("ARRIVAL","REPAIR_RESULT").contains(normalized))
            throw new IllegalArgumentException("Invalid repair evidence type.");
        return normalized;
    }
    private String extension(String mediaType){return "image/jpeg".equals(mediaType)?".jpg":".png";}
    private String sha256(String value) {
        try{return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8)));}
        catch(NoSuchAlgorithmException ex){throw new IllegalStateException(ex);}
    }
    private void registerAfterCompletion(Runnable committed,Runnable rolledBack) {
        if(!TransactionSynchronizationManager.isSynchronizationActive())
            throw new IllegalStateException("Repair evidence storage requires an active transaction.");
        TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization(){
            @Override public void afterCompletion(int status){
                if(status==STATUS_COMMITTED)committed.run();
                else if(rolledBack!=null)rolledBack.run();
            }
        });
    }

    public static class RepairBusinessRuleException extends RuntimeException {
        public RepairBusinessRuleException(String message){super(message);}
    }
    public static class RepairAttachmentConflictException extends RuntimeException {}
    public static class RepairAttachmentNotFoundException extends RuntimeException {}
    public static class RepairAttachmentQuotaException extends RuntimeException {}
    public static class RepairAttachmentRateLimitException extends RuntimeException {}
}
