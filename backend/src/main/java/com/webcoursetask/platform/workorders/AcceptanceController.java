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
public class AcceptanceController {
    private final AcceptanceService acceptance;

    public AcceptanceController(AcceptanceService acceptance) {
        this.acceptance=acceptance;
    }

    @GetMapping("/my-acceptance-history")
    @PreAuthorize("hasRole('ACCEPTOR')")
    public Object personalHistory(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",acceptance.personalHistory(actor));
    }

    @GetMapping("/acceptor/work-orders")
    @PreAuthorize("hasRole('ACCEPTOR')")
    public Object pending(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",acceptance.pending(actor),"waiting",acceptance.waiting(actor));
    }

    @GetMapping("/work-orders/{workOrderId}/acceptance")
    @PreAuthorize("hasAnyRole('ACCEPTOR','BUSINESS_ADMIN')")
    public Object detail(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long workOrderId) {
        return Map.of("data",acceptance.detail(actor,workOrderId));
    }

    @PostMapping("/work-orders/{workOrderId}/acceptance-decisions")
    @PreAuthorize("hasRole('ACCEPTOR')")
    public ResponseEntity<?> decide(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody AcceptanceService.DecisionRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",acceptance.decide(actor,workOrderId,version,key,body)));
    }

    @GetMapping("/work-orders/{workOrderId}/acceptance-eligible-users")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object eligibleAcceptors(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId) {
        return Map.of("data",acceptance.eligibleAcceptors(actor,workOrderId));
    }

    @GetMapping("/work-orders/{workOrderId}/acceptance-assignments")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object assignmentHistory(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId) {
        return Map.of("data",acceptance.assignmentHistory(actor,workOrderId));
    }

    @PostMapping("/work-orders/{workOrderId}/acceptance-assignments")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> changeAssignee(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody AcceptanceService.AssignAcceptorRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",acceptance.changeAssignee(actor,workOrderId,version,key,body)));
    }

    @GetMapping("/work-orders/{workOrderId}/acceptance-decisions")
    @PreAuthorize("hasAnyRole('ACCEPTOR','BUSINESS_ADMIN')")
    public Object decisionHistory(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId) {
        return Map.of("data",acceptance.decisionHistory(actor,workOrderId));
    }

    @PostMapping("/work-orders/{workOrderId}/termination-requests")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> requestTermination(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody AcceptanceService.TerminationRequestBody body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",acceptance.requestTermination(actor,workOrderId,version,key,body)));
    }

    @GetMapping("/work-orders/{workOrderId}/termination-requests")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object terminationHistory(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long workOrderId) {
        return Map.of("data",acceptance.terminationHistory(actor,workOrderId));
    }

    @PostMapping("/work-order-termination-requests/{requestId}/decisions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> decideTermination(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long requestId,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody AcceptanceService.TerminationDecisionRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",acceptance.decideTermination(actor,requestId,version,key,body)));
    }
}
