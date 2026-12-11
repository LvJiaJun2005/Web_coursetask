package com.webcoursetask.platform.reports;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.CacheControl;
import org.springframework.http.ContentDisposition;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;

import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api/fault-reports/{reportId}/attachments")
public class FaultReportAttachmentController {
    private final FaultReportAttachmentService attachments;

    public FaultReportAttachmentController(FaultReportAttachmentService attachments) {
        this.attachments = attachments;
    }

    @PostMapping(consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    @PreAuthorize("hasRole('CAMPUS_USER')")
    public ResponseEntity<?> upload(@AuthenticationPrincipal AppUserPrincipal actor,
                                    @PathVariable long reportId,
                                    @RequestPart("file") MultipartFile file,
                                    @RequestHeader(value = "Idempotency-Key", required = false) String key) {
        long id = attachments.upload(actor, reportId, key, file);
        FaultReportAttachmentService.AttachmentView published = attachments.publish(actor, reportId, id);
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data", published));
    }

    @GetMapping
    @PreAuthorize("isAuthenticated()")
    public Map<String, List<FaultReportAttachmentService.AttachmentView>> list(
            @AuthenticationPrincipal AppUserPrincipal actor, @PathVariable long reportId) {
        return Map.of("data", attachments.list(actor, reportId));
    }

    @GetMapping("/{attachmentId}/content")
    @PreAuthorize("isAuthenticated()")
    public ResponseEntity<byte[]> download(@AuthenticationPrincipal AppUserPrincipal actor,
                                           @PathVariable long reportId,
                                           @PathVariable long attachmentId) {
        FaultReportAttachmentService.AttachmentContent content = attachments.download(actor, reportId, attachmentId);
        HttpHeaders headers = new HttpHeaders();
        headers.setContentType(MediaType.parseMediaType(content.mediaType()));
        headers.setContentLength(content.bytes().length);
        headers.setContentDisposition(ContentDisposition.attachment()
            .filename(content.fileName(), StandardCharsets.UTF_8).build());
        headers.setCacheControl(CacheControl.noStore());
        headers.add("X-Content-Type-Options", "nosniff");
        headers.add("Content-Security-Policy", "sandbox");
        headers.add("Referrer-Policy", "no-referrer");
        headers.add("X-Frame-Options", "DENY");
        headers.add("Cross-Origin-Resource-Policy", "same-origin");
        return new ResponseEntity<>(content.bytes(), headers, HttpStatus.OK);
    }
}
