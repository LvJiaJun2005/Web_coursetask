package com.webcoursetask.platform.reports;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;
import org.springframework.web.multipart.MultipartFile;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;

@Service
public class FaultReportAttachmentService {
    private static final int MAX_ATTACHMENTS_PER_REPORT = 5;
    private static final long MAX_REPORT_BYTES = 25L * 1024 * 1024;
    private static final int MAX_UPLOADS_PER_HOUR = 20;

    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final FaultReportImageSanitizer sanitizer;
    private final PrivateAttachmentStorage storage;
    private final ObjectMapper json;

    public FaultReportAttachmentService(JdbcTemplate jdbc, RegionAuthorizationService authorization,
                                        FaultReportImageSanitizer sanitizer, PrivateAttachmentStorage storage,
                                        ObjectMapper json) {
        this.jdbc = jdbc;
        this.authorization = authorization;
        this.sanitizer = sanitizer;
        this.storage = storage;
        this.json = json;
    }

    public record AttachmentView(long id, String fileName, String mediaType, int byteSize,
                                 int width, int height, Instant createdAt) {}
    public record AttachmentContent(String fileName, String mediaType, byte[] bytes) {}
    private record Existing(long id, long reportId, String digest) {}
    private record Stored(long id, long reportId, long uploaderId, UUID storageKey,
                          String fileName, String mediaType, int byteSize, String sha256,
                          int width, int height, String status, Instant createdAt) {}
    private record ReportOwner(long reporterId, String status) {}

    @Transactional
    public long upload(AppUserPrincipal actor, long reportId, String idempotencyKey, MultipartFile file) {
        authorization.assertCurrentActor(actor);
        requireCampusUser(actor);
        String key = validKey(idempotencyKey);
        if (file == null || file.isEmpty() || file.getSize() > FaultReportImageSanitizer.MAX_INPUT_BYTES) {
            throw new FaultReportImageSanitizer.AttachmentRejectedException("图片为空或超过 10 MiB。");
        }
        byte[] input = readBounded(file);
        FaultReportImageSanitizer.SanitizedImage image =
            sanitizer.sanitize(input, file.getOriginalFilename());
        String digest = sha256(reportId + "|" + image.sha256() + "|" + image.fileName());

        // Re-check account authority under the shared identity lock after image decoding,
        // so expensive image processing does not block unrelated authorization changes.
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requireCampusUser(actor);
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?,0))", rs -> null,
            "fault-report-attachment:" + actor.id() + ":" + key);
        Existing previous = jdbc.query("""
            SELECT id,report_id,request_digest FROM app.fault_report_attachments
            WHERE uploader_user_id=? AND idempotency_key=? FOR UPDATE
            """, rs -> rs.next() ? new Existing(rs.getLong("id"), rs.getLong("report_id"),
            rs.getString("request_digest")) : null, actor.id(), key);
        if (previous != null) {
            if (previous.reportId() != reportId || !previous.digest().equals(digest)) {
                throw new AttachmentConflictException();
            }
            return previous.id();
        }

        ReportOwner owner = reportForUpload(reportId);
        if (owner.reporterId() != actor.id()) throw new AttachmentNotFoundException();
        if ("REJECTED".equals(owner.status())) throw new AttachmentConflictException();

        Long count = jdbc.queryForObject(
            "SELECT count(*) FROM app.fault_report_attachments WHERE report_id=?", Long.class, reportId);
        Long totalBytes = jdbc.queryForObject(
            "SELECT COALESCE(sum(byte_size),0) FROM app.fault_report_attachments WHERE report_id=?",
            Long.class, reportId);
        if (count != null && count >= MAX_ATTACHMENTS_PER_REPORT
            || totalBytes != null && totalBytes + image.bytes().length > MAX_REPORT_BYTES) {
            throw new AttachmentQuotaException();
        }
        Long recent = jdbc.queryForObject("""
            SELECT count(*) FROM app.fault_report_attachments
            WHERE uploader_user_id=? AND created_at>=CURRENT_TIMESTAMP-interval '1 hour'
            """, Long.class, actor.id());
        if (recent != null && recent >= MAX_UPLOADS_PER_HOUR) throw new AttachmentRateLimitException();

        UUID storageKey = UUID.randomUUID();
        storage.stage(storageKey, image.bytes());
        registerAfterCompletion(() -> { }, () -> storage.deleteStage(storageKey));
        Long id = jdbc.queryForObject("""
            INSERT INTO app.fault_report_attachments(report_id,uploader_user_id,storage_key,
              original_file_name,media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
            VALUES (?,?,?,?,?,?,?,?,?,?,?) RETURNING id
            """, Long.class, reportId, actor.id(), storageKey, image.fileName(), image.mediaType(),
            image.bytes().length, image.sha256(), image.width(), image.height(), key, digest);
        audit(actor.id(), "FAULT_REPORT_ATTACHMENT_UPLOAD", reportId,
            Map.of("attachmentId", id, "mediaType", image.mediaType(), "byteSize", image.bytes().length));
        return id;
    }

    /** Finalize after the metadata transaction commits; retrying the same key safely resumes this step. */
    @Transactional
    public AttachmentView publish(AppUserPrincipal actor, long reportId, long attachmentId) {
        authorization.lockIdentityWrites();
        authorization.assertCurrentActor(actor);
        requireCampusUser(actor);
        Stored attachment = stored(reportId, attachmentId, actor.id(), true);
        if ("AVAILABLE".equals(attachment.status())) {
            storage.deleteStage(attachment.storageKey());
            return view(attachment);
        }
        String extension = extension(attachment.mediaType());
        boolean created = storage.promote(attachment.storageKey(), extension, attachment.sha256());
        registerAfterCompletion(() -> storage.deleteStage(attachment.storageKey()),
            created ? () -> storage.deletePublished(attachment.storageKey(), extension) : null);
        int changed = jdbc.update("""
            UPDATE app.fault_report_attachments SET status='AVAILABLE'
            WHERE id=? AND report_id=? AND uploader_user_id=? AND status='PENDING_STORAGE'
            """, attachmentId, reportId, actor.id());
        if (changed != 1) throw new AttachmentConflictException();
        audit(actor.id(), "FAULT_REPORT_ATTACHMENT_PUBLISH", reportId,
            Map.of("attachmentId", attachmentId));
        return view(new Stored(attachment.id(), attachment.reportId(), attachment.uploaderId(),
            attachment.storageKey(), attachment.fileName(), attachment.mediaType(), attachment.byteSize(),
            attachment.sha256(), attachment.width(), attachment.height(), "AVAILABLE", attachment.createdAt()));
    }

    @Transactional(readOnly = true)
    public List<AttachmentView> list(AppUserPrincipal actor, long reportId) {
        authorizeReportRead(actor, reportId);
        return jdbc.query("""
            SELECT id,report_id,uploader_user_id,storage_key,original_file_name,media_type,byte_size,
              sha256,width,height,status,created_at
            FROM app.fault_report_attachments
            WHERE report_id=? AND status='AVAILABLE'
            ORDER BY created_at,id
            """, (rs, row) -> view(map(rs)), reportId);
    }

    @Transactional
    public AttachmentContent download(AppUserPrincipal actor, long reportId, long attachmentId) {
        authorizeReportRead(actor, reportId);
        Stored attachment = stored(reportId, attachmentId, null, false);
        if (!"AVAILABLE".equals(attachment.status())) throw new AttachmentNotFoundException();
        byte[] bytes = storage.read(attachment.storageKey(), extension(attachment.mediaType()), attachment.sha256());
        audit(actor.id(), "FAULT_REPORT_ATTACHMENT_DOWNLOAD", reportId,
            Map.of("attachmentId", attachmentId));
        return new AttachmentContent(attachment.fileName(), attachment.mediaType(), bytes);
    }

    private void authorizeReportRead(AppUserPrincipal actor, long reportId) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() == RoleCode.CAMPUS_USER) {
            if (!rolePermission("CAMPUS_USER", "FAULT_REPORT_READ_OWN")) {
                throw new RegionAuthorizationService.RegionAccessDeniedException("Own report read permission required.");
            }
            boolean own = exists("""
                SELECT EXISTS(SELECT 1 FROM app.fault_reports WHERE id=? AND reporter_user_id=?)
                """, reportId, actor.id());
            if (!own) throw new AttachmentNotFoundException();
            return;
        }
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Report attachment access is not available for this role.");
        }
        boolean hasRead = authorization.hasPermission(actor.id(), "FAULT_REPORT_READ")
            || authorization.hasPermission(actor.id(), "FAULT_REPORT_REVIEW");
        if (!hasRead) throw new RegionAuthorizationService.RegionAccessDeniedException("Report read permission required.");
        boolean visible = exists("""
            SELECT EXISTS(
              SELECT 1 FROM app.fault_reports r JOIN app.fault_report_state s ON s.report_id=r.id
              WHERE r.id=?
                AND EXISTS(SELECT 1 FROM app.effective_region_permissions p
                  JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
                  WHERE p.user_id=? AND p.permission_code IN ('FAULT_REPORT_READ','FAULT_REPORT_REVIEW')
                    AND a.region_id=r.original_region_id)
                AND EXISTS(SELECT 1 FROM app.effective_region_permissions p
                  JOIN app.active_region_ancestry a ON p.region_id IS NULL OR p.region_id=a.ancestor_id
                  WHERE p.user_id=? AND p.permission_code IN ('FAULT_REPORT_READ','FAULT_REPORT_REVIEW')
                    AND a.region_id=COALESCE(s.verified_region_id,r.original_region_id))
            )
            """, reportId, actor.id(), actor.id());
        if (!visible) throw new AttachmentNotFoundException();
    }

    private ReportOwner reportForUpload(long reportId) {
        ReportOwner owner = jdbc.query("""
            SELECT r.reporter_user_id,s.status FROM app.fault_reports r
            JOIN app.fault_report_state s ON s.report_id=r.id WHERE r.id=? FOR UPDATE OF s
            """, rs -> rs.next() ? new ReportOwner(rs.getLong("reporter_user_id"), rs.getString("status")) : null,
            reportId);
        if (owner == null) throw new AttachmentNotFoundException();
        return owner;
    }

    private Stored stored(long reportId, long attachmentId, Long uploaderId, boolean lock) {
        String sql = """
            SELECT id,report_id,uploader_user_id,storage_key,original_file_name,media_type,byte_size,
              sha256,width,height,status,created_at
            FROM app.fault_report_attachments WHERE report_id=? AND id=?
            """ + (uploaderId == null ? "" : " AND uploader_user_id=?") + (lock ? " FOR UPDATE" : "");
        Object[] args = uploaderId == null ? new Object[]{reportId, attachmentId}
            : new Object[]{reportId, attachmentId, uploaderId};
        return jdbc.query(sql, rs -> {
            if (!rs.next()) throw new AttachmentNotFoundException();
            return map(rs);
        }, args);
    }

    private Stored map(ResultSet rs) throws SQLException {
        return new Stored(rs.getLong("id"), rs.getLong("report_id"), rs.getLong("uploader_user_id"),
            rs.getObject("storage_key", UUID.class), rs.getString("original_file_name"),
            rs.getString("media_type"), rs.getInt("byte_size"), rs.getString("sha256"),
            rs.getInt("width"), rs.getInt("height"), rs.getString("status"),
            rs.getTimestamp("created_at").toInstant());
    }

    private AttachmentView view(Stored attachment) {
        return new AttachmentView(attachment.id(), attachment.fileName(), attachment.mediaType(),
            attachment.byteSize(), attachment.width(), attachment.height(), attachment.createdAt());
    }

    private void requireCampusUser(AppUserPrincipal actor) {
        if (actor.roleCode() != RoleCode.CAMPUS_USER
            || !rolePermission("CAMPUS_USER", "FAULT_REPORT_CREATE")
            || !rolePermission("CAMPUS_USER", "FAULT_REPORT_READ_OWN")) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Only a campus user may upload report evidence.");
        }
    }

    private boolean rolePermission(String role, String permission) {
        return exists("SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)",
            role, permission);
    }

    private boolean exists(String sql, Object... args) {
        return Boolean.TRUE.equals(jdbc.query(sql, rs -> rs.next() && rs.getBoolean(1), args));
    }

    private void audit(long actorId, String action, long reportId, Map<String, Object> details) {
        try {
            jdbc.update("""
                INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
                VALUES (?,?,'FAULT_REPORT',?,'SUCCESS',?::jsonb || ?::jsonb)
                """, actorId, action, Long.toString(reportId), json.writeValueAsString(details), com.webcoursetask.platform.auth.AuthAuditService.context());
        } catch (Exception e) {
            throw new IllegalStateException("Could not record attachment audit event.", e);
        }
    }

    private byte[] readBounded(MultipartFile file) {
        try (InputStream input = file.getInputStream()) {
            byte[] bytes = input.readNBytes(FaultReportImageSanitizer.MAX_INPUT_BYTES + 1);
            if (bytes.length > FaultReportImageSanitizer.MAX_INPUT_BYTES) {
                throw new FaultReportImageSanitizer.AttachmentRejectedException("图片超过 10 MiB。");
            }
            return bytes;
        } catch (IOException e) {
            throw new FaultReportImageSanitizer.AttachmentRejectedException("无法读取上传图片。");
        }
    }

    private String validKey(String key) {
        if (key == null || !key.matches("[A-Za-z0-9._:-]{8,80}")) {
            throw new IllegalArgumentException("Idempotency-Key required.");
        }
        return key;
    }

    private String extension(String mediaType) {
        return "image/jpeg".equals(mediaType) ? ".jpg" : ".png";
    }

    private String sha256(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                .digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    private void registerAfterCompletion(Runnable committed, Runnable rolledBack) {
        if (!TransactionSynchronizationManager.isSynchronizationActive()) {
            throw new IllegalStateException("Attachment storage requires an active transaction.");
        }
        TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
            @Override public void afterCompletion(int status) {
                if (status == STATUS_COMMITTED) committed.run();
                else if (rolledBack != null) rolledBack.run();
            }
        });
    }

    public static class AttachmentConflictException extends RuntimeException {}
    public static class AttachmentNotFoundException extends RuntimeException {}
    public static class AttachmentQuotaException extends RuntimeException {}
    public static class AttachmentRateLimitException extends RuntimeException {}
}
