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
public class DispatchController {
    private final DispatchService dispatch;

    public DispatchController(DispatchService dispatch) {
        this.dispatch = dispatch;
    }

    @GetMapping("/work-orders/{workOrderId}/dispatch-candidates")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object candidates(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId) {
        return Map.of("data", dispatch.dispatchCandidates(actor, workOrderId));
    }

    @GetMapping("/work-orders/{workOrderId}/assignments")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object assignments(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId) {
        return Map.of("data", dispatch.assignments(actor, workOrderId));
    }

    @PostMapping("/work-orders/{workOrderId}/assignments")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createAssignment(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId,
        @RequestHeader(value="If-Match", required=false) String version,
        @RequestHeader(value="Idempotency-Key", required=false) String key,
        @RequestBody DispatchService.CreateAssignmentRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data", dispatch.createAssignment(actor, workOrderId, version, key, body)));
    }

    @GetMapping("/technician/assignments")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public Object myAssignments(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data", dispatch.myAssignments(actor));
    }

    @PostMapping("/work-orders/{workOrderId}/assignments/{assignmentId}/response")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> respond(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId,
        @PathVariable long assignmentId,
        @RequestHeader(value="Idempotency-Key", required=false) String key,
        @RequestBody DispatchService.AssignmentResponseRequest body) {
        Map<String, Object> result = dispatch.respond(actor, assignmentId, key, body);
        if (!Long.valueOf(workOrderId).equals(result.get("workOrderId")))
            return ResponseEntity.notFound().build();
        if ("EXPIRED".equals(result.get("status")))
            return ResponseEntity.status(HttpStatus.CONFLICT).body(Map.of(
                "error", Map.of("code", "DISPATCH_RESPONSE_EXPIRED",
                    "message", "The response deadline elapsed; the assignment was marked expired and the work order returned to pending dispatch."),
                "data", result));
        return ResponseEntity.ok(Map.of("data", result));
    }
}
