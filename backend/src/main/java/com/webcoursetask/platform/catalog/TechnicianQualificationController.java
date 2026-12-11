package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api")
public class TechnicianQualificationController {
    private final TechnicianQualificationService qualifications;

    public TechnicianQualificationController(TechnicianQualificationService qualifications) {
        this.qualifications = qualifications;
    }

    @GetMapping("/technician-qualifications")
    @PreAuthorize("isAuthenticated()")
    public Object catalog(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",qualifications.catalog(actor));
    }

    @PostMapping("/technician-qualifications")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createCatalog(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody TechnicianQualificationService.CreateQualification body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",qualifications.createCatalog(actor,key,body)));
    }

    @PostMapping("/technician-qualifications/{id}/status-changes")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object disableCatalog(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody TechnicianQualificationService.DisableQualification body) {
        return Map.of("data",qualifications.disableCatalog(actor,id,version,key,body));
    }

    @GetMapping("/technicians/{id}/qualifications")
    @PreAuthorize("isAuthenticated()")
    public Object records(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id) {
        return Map.of("data",qualifications.records(actor,id));
    }

    @GetMapping("/technicians/{id}/service-regions")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public Object serviceRegions(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id) {
        return Map.of("data",qualifications.serviceRegions(actor,id));
    }

    @PostMapping("/technicians/{id}/qualifications")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> submit(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long id,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody TechnicianQualificationService.SubmitQualification body) {
        if(id!=actor.id()) return ResponseEntity.notFound().build();
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",qualifications.submit(actor,key,body)));
    }

    @GetMapping("/technician-qualification-records/pending")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object pending(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(required=false) Long regionId) {
        return Map.of("data",qualifications.pendingRecords(actor,regionId));
    }

    @PostMapping("/technician-qualification-records/{id}/reviews")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object review(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody TechnicianQualificationService.ReviewQualification body) {
        return Map.of("data",qualifications.review(actor,id,version,key,body));
    }

    @GetMapping("/fault-category-versions/{id}/qualification-requirements")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object requirements(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id) {
        return Map.of("data",qualifications.requirements(actor,id));
    }

    @PutMapping("/fault-category-versions/{id}/qualification-requirements")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object replaceRequirements(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody TechnicianQualificationService.ReplaceRequirements body) {
        return Map.of("data",qualifications.replaceRequirements(actor,id,version,key,body));
    }
}
