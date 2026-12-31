package com.webcoursetask.platform.reports;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api/fault-reports")
public class FaultReportController {
    private final FaultReportService reports;

    public FaultReportController(FaultReportService reports) {
        this.reports = reports;
    }

    @GetMapping("/related")
    @PreAuthorize("hasRole('CAMPUS_USER')")
    public Map<String,Object> related(@AuthenticationPrincipal AppUserPrincipal actor,
            @RequestParam long facilityId) {
        return Map.of("data",reports.related(actor,facilityId));
    }

    @PostMapping
    @PreAuthorize("hasRole('CAMPUS_USER')")
    public ResponseEntity<?> create(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FaultReportService.CreateReport body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data", reports.create(actor, key, body)));
    }

    @GetMapping
    @PreAuthorize("isAuthenticated()")
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(required=false) Long regionId,
        @RequestParam(required=false) String status,
        @RequestParam(required=false) String q,
        @RequestParam(defaultValue="1") int page,
        @RequestParam(defaultValue="20") int size) {
        return Map.of("data", reports.list(actor, regionId, status, q, page, size));
    }

    @GetMapping("/{id}")
    @PreAuthorize("isAuthenticated()")
    public Object detail(@AuthenticationPrincipal AppUserPrincipal actor, @PathVariable long id) {
        return Map.of("data", reports.detail(actor, id));
    }

    @PostMapping("/{id}/supplements")
    @PreAuthorize("hasRole('CAMPUS_USER')")
    public ResponseEntity<?> supplement(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long id,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FaultReportService.Supplement body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data", reports.supplement(actor, id, key, body)));
    }

    @PostMapping("/{id}/reviews")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object review(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FaultReportService.Review body) {
        return Map.of("data", reports.review(actor, id, version, key, body));
    }
}
