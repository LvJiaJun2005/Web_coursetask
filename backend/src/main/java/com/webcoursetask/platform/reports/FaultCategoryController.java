package com.webcoursetask.platform.reports;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.catalog.FaultCategoryService;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api")
public class FaultCategoryController {
    private final FaultCategoryService categories;
    public FaultCategoryController(FaultCategoryService categories) { this.categories=categories; }

    @GetMapping("/fault-categories")
    public Object options(@RequestParam(required=false) Long regionId) {
        return Map.of("data",categories.options(regionId));
    }

    @GetMapping("/report-options/regions")
    public Object reportRegions() {
        return Map.of("data",categories.reportRegions());
    }

    @GetMapping("/admin/fault-categories/global")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object managedGlobal(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",categories.managedGlobal(actor));
    }

    @PostMapping("/admin/fault-categories/global")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createGlobal(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FaultCategoryService.GlobalCreate body) {
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data",categories.createGlobal(actor,body,key)));
    }

    @PostMapping("/admin/fault-categories/global/{id}/versions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object publishGlobal(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FaultCategoryService.GlobalVersion body) {
        return Map.of("data",categories.publishGlobal(actor,id,version,key,body));
    }

    @GetMapping("/admin/regions/{regionId}/fault-categories")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object managedRegional(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long regionId) {
        return Map.of("data",categories.managedRegional(actor,regionId));
    }

    @PostMapping("/admin/regions/{regionId}/fault-categories")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createRegional(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long regionId,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FaultCategoryService.RegionalCreate body) {
        return ResponseEntity.status(HttpStatus.CREATED)
            .body(Map.of("data",categories.createRegional(actor,regionId,body,key)));
    }

    @PostMapping("/admin/regions/{regionId}/fault-categories/{id}/versions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object publishRegional(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long regionId,
        @PathVariable long id,@RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FaultCategoryService.RegionalVersion body) {
        return Map.of("data",categories.publishRegional(actor,regionId,id,version,key,body));
    }
}
