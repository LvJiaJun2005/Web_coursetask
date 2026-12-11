package com.webcoursetask.platform.workorders;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api")
public class WorkOrderController {
    private final WorkOrderService workOrders;

    public WorkOrderController(WorkOrderService workOrders) {
        this.workOrders = workOrders;
    }

    @GetMapping("/fault-reports/{reportId}/duplicate-candidates")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object duplicateCandidates(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long reportId) {
        return Map.of("data", workOrders.duplicateCandidates(actor, reportId));
    }

    @GetMapping("/work-order-assignees")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object availableAcceptors(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam long regionId) {
        return Map.of("data", workOrders.availableAcceptors(actor, regionId));
    }

    @GetMapping("/work-orders")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(required=false) Long regionId,
        @RequestParam(required=false) String status,
        @RequestParam(required=false) String priority,
        @RequestParam(required=false) String q,
        @RequestParam(defaultValue="1") int page,
        @RequestParam(defaultValue="20") int size) {
        return Map.of("data", workOrders.list(actor, regionId, status, priority, q, page, size));
    }

    @GetMapping("/work-orders/{id}")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object detail(@AuthenticationPrincipal AppUserPrincipal actor, @PathVariable long id) {
        return Map.of("data", workOrders.detail(actor, id));
    }

    @PostMapping("/work-orders")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> create(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody WorkOrderService.CreateWorkOrder body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data", workOrders.create(actor, version, key, body)));
    }

    @PostMapping("/work-orders/{id}/report-links")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> linkExisting(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody WorkOrderService.LinkReport body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data", workOrders.linkExisting(actor, id, version, key, body)));
    }

    @PostMapping("/work-order-report-links/{id}/corrections")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> correctLink(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody WorkOrderService.CorrectLink body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data", workOrders.correctLink(actor, id, version, key, body)));
    }

    @PostMapping("/work-orders/{id}/priority-changes")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> changePriority(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody WorkOrderService.ChangePriority body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data", workOrders.changePriority(actor, id, version, key, body)));
    }
}
