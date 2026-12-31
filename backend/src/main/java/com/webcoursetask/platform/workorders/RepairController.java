package com.webcoursetask.platform.workorders;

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
@RequestMapping("/api")
public class RepairController {
    private final RepairService repairs;
    private final RepairAttachmentService attachments;

    public RepairController(RepairService repairs,RepairAttachmentService attachments) {
        this.repairs=repairs;this.attachments=attachments;
    }

    @GetMapping("/my-repair-history")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public Object personalHistory(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",repairs.personalHistory(actor));
    }

    @GetMapping("/technician/repairs")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public Object myRepairs(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",repairs.myRepairs(actor));
    }

    @GetMapping("/work-orders/{workOrderId}/repair-rounds")
    @PreAuthorize("hasAnyRole('TECHNICIAN','BUSINESS_ADMIN','ACCEPTOR')")
    public Object listRounds(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long workOrderId) {
        return Map.of("data",repairs.listRounds(actor,workOrderId));
    }

    @PostMapping("/work-orders/{workOrderId}/repair-rounds/current/start")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> start(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long workOrderId,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",repairs.start(actor,workOrderId,version,key)));
    }

    @GetMapping("/repair-rounds/{roundId}/records")
    @PreAuthorize("hasAnyRole('TECHNICIAN','BUSINESS_ADMIN','ACCEPTOR')")
    public Object records(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long roundId) {
        return Map.of("data",repairs.records(actor,roundId));
    }

    @PostMapping("/repair-rounds/{roundId}/records")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> addRecord(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long roundId,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody RepairService.AddRecordRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",repairs.addRecord(actor,roundId,key,body)));
    }

    @GetMapping("/repair-rounds/{roundId}/safety-checklist")
    @PreAuthorize("hasAnyRole('TECHNICIAN','BUSINESS_ADMIN','ACCEPTOR')")
    public Object safetyChecklist(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long roundId) {
        return Map.of("data",repairs.safetyChecklist(actor,roundId));
    }

    @PostMapping("/repair-rounds/{roundId}/safety-assessments")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> submitSafetyAssessment(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long roundId,@RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody RepairService.SafetyAssessmentRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",repairs.submitSafetyAssessment(actor,roundId,key,body)));
    }

    @GetMapping("/repair-rounds/{roundId}/attachments")
    @PreAuthorize("hasAnyRole('TECHNICIAN','BUSINESS_ADMIN','ACCEPTOR')")
    public Object listAttachments(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long roundId) {
        List<RepairAttachmentService.AttachmentView> items=attachments.list(actor,roundId);
        return Map.of("data",items);
    }

    @PostMapping(value="/repair-rounds/{roundId}/attachments",consumes=MediaType.MULTIPART_FORM_DATA_VALUE)
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> uploadAttachment(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long roundId,@RequestParam("evidenceType") String evidenceType,
        @RequestPart("file") MultipartFile file,
        @RequestHeader(value="Idempotency-Key",required=false) String key) {
        RepairAttachmentService.AttachmentView published=
            attachments.uploadAndPublish(actor,roundId,evidenceType,key,file);
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data",published));
    }

    @GetMapping("/repair-rounds/{roundId}/attachments/{attachmentId}/content")
    @PreAuthorize("hasAnyRole('TECHNICIAN','BUSINESS_ADMIN','ACCEPTOR')")
    public ResponseEntity<byte[]> downloadAttachment(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long roundId,@PathVariable long attachmentId) {
        RepairAttachmentService.AttachmentContent content=attachments.download(actor,roundId,attachmentId);
        HttpHeaders headers=new HttpHeaders();
        headers.setContentType(MediaType.parseMediaType(content.mediaType()));
        headers.setContentLength(content.bytes().length);
        headers.setContentDisposition(ContentDisposition.attachment()
            .filename(content.fileName(),StandardCharsets.UTF_8).build());
        headers.setCacheControl(CacheControl.noStore());
        headers.add("X-Content-Type-Options","nosniff");
        headers.add("Content-Security-Policy","sandbox");
        headers.add("Referrer-Policy","no-referrer");
        headers.add("X-Frame-Options","DENY");
        headers.add("Cross-Origin-Resource-Policy","same-origin");
        return new ResponseEntity<>(content.bytes(),headers,HttpStatus.OK);
    }

    @PostMapping("/repair-rounds/{roundId}/submissions")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> submit(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long roundId,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody RepairService.SubmitRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",repairs.submit(actor,roundId,version,key,body)));
    }
}
