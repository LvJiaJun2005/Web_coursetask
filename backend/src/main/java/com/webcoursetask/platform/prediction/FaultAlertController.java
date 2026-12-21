package com.webcoursetask.platform.prediction;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api/fault-alerts")
public class FaultAlertController {
    private final FaultAlertService alerts;

    public FaultAlertController(FaultAlertService alerts) {
        this.alerts = alerts;
    }

    @GetMapping
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(required = false) String status,
        @RequestParam(required = false) String targetType,
        @RequestParam(required = false) String alertType,
        @RequestParam(required = false) Long regionId,
        @RequestParam(defaultValue = "1") int page,
        @RequestParam(defaultValue = "20") int size) {
        return Map.of("data", alerts.list(actor, status, targetType, alertType, regionId, page, size));
    }

    @GetMapping("/{alertId}")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object detail(@AuthenticationPrincipal AppUserPrincipal actor, @PathVariable long alertId) {
        return Map.of("data", alerts.detail(actor, alertId));
    }

    @GetMapping("/{alertId}/actions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object actions(@AuthenticationPrincipal AppUserPrincipal actor, @PathVariable long alertId) {
        return Map.of("data", alerts.actions(actor, alertId));
    }

    @GetMapping("/{alertId}/snapshots")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object snapshots(@AuthenticationPrincipal AppUserPrincipal actor, @PathVariable long alertId) {
        return Map.of("data", alerts.snapshots(actor, alertId));
    }

    @PostMapping("/{alertId}/actions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> act(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long alertId,
        @RequestHeader("Idempotency-Key") String idempotencyKey,
        @RequestBody FaultAlertService.ActionRequest body) {
        FaultAlertService.ActionResult result = alerts.act(actor, alertId, idempotencyKey, body);
        return ResponseEntity.status(result.created() ? HttpStatus.CREATED : HttpStatus.OK)
            .body(Map.of("data", result.action()));
    }
}
