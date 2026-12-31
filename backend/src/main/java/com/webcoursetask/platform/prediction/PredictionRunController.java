package com.webcoursetask.platform.prediction;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api/fault-predictions")
public class PredictionRunController {
    private final PredictionRunService runs;

    public PredictionRunController(PredictionRunService runs) {
        this.runs = runs;
    }

    @PostMapping("/runs")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> create(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader("Idempotency-Key") String idempotencyKey,
        @RequestBody PredictionRunService.CreateRunRequest body) {
        return ResponseEntity.status(HttpStatus.ACCEPTED)
            .body(Map.of("data", runs.create(actor, idempotencyKey, body)));
    }

    @GetMapping("/runs")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(defaultValue = "50") int limit) {
        return Map.of("data", runs.list(actor, limit));
    }

    @GetMapping("/runs/{runId}")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object detail(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long runId) {
        return Map.of("data", runs.detail(actor, runId));
    }

    @GetMapping("/runs/{runId}/alert-previews")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object alertPreviews(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long runId) {
        return Map.of("data", runs.alertPreviews(actor, runId));
    }

    @GetMapping("/runs/{runId}/snapshots")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object snapshots(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long runId,
        @RequestParam(required = false) String riskLevel,
        @RequestParam(defaultValue = "100") int limit, @RequestParam(defaultValue = "0") int offset) {
        return Map.of("data", runs.snapshots(actor, runId, riskLevel, limit, offset));
    }

    @GetMapping("/map-risk")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object mapRisk(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data", runs.mapRisk(actor));
    }

    @GetMapping("/facilities/{facilityId}")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object facilityDetails(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long facilityId,
        @RequestParam(defaultValue = "20") int limit) {
        return Map.of("data", runs.facilityDetails(actor, facilityId, limit));
    }
}
