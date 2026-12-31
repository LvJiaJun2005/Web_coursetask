package com.webcoursetask.platform.auth;

import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.time.Instant;
import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api/admin/region-grants")
@PreAuthorize("hasRole('BUSINESS_ADMIN')")
public class RegionGrantController {
    private final RegionAuthorizationService authorizationService;

    public RegionGrantController(RegionAuthorizationService authorizationService) {
        this.authorizationService = authorizationService;
    }

    @GetMapping
    public List<RegionAuthorizationService.RegionGrantView> list(Authentication authentication) {
        AppUserPrincipal principal = (AppUserPrincipal) authentication.getPrincipal();
        if (!authorizationService.hasPermission(principal.id(), "REGION_GRANT_READ")) {
            throw new RegionAuthorizationService.RegionAccessDeniedException("REGION_GRANT_READ permission is required.");
        }
        return authorizationService.listVisibleGrants(principal.id());
    }

    @GetMapping("/choices")
    public List<java.util.Map<String,Object>> choices(Authentication authentication) {
        return authorizationService.choices(((AppUserPrincipal)authentication.getPrincipal()).id());
    }

    @PostMapping
    public ResponseEntity<?> create(
            Authentication authentication,
            @Valid @RequestBody CreateRegionGrantRequest request
    ) {
        AppUserPrincipal principal = (AppUserPrincipal) authentication.getPrincipal();
        var grant = authorizationService.createGrant(
                principal,
                request.businessAdminUserId(),
                request.regionId(),
                request.validFrom(),
                request.validTo(),
                request.permissionCodes(),
                request.reason()
        );
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data", authorizationService.mutationResponse(principal.id(), grant)));
    }

    @PostMapping("/{id}/revocations")
    public ResponseEntity<?> revoke(
            Authentication authentication,
            @PathVariable long id,
            @Valid @RequestBody RevokeGrantRequest request
    ) {
        AppUserPrincipal principal = (AppUserPrincipal) authentication.getPrincipal();
        var grant = authorizationService.revokeGrant(principal, id, request.reason());
        return ResponseEntity.ok(Map.of("data", authorizationService.mutationResponse(principal.id(), grant)));
    }

    public record CreateRegionGrantRequest(
            @NotNull Long businessAdminUserId,
            @NotNull Long regionId,
            @NotNull Instant validFrom,
            Instant validTo,
            List<@NotBlank @Size(max = 80) String> permissionCodes,
            @NotBlank @Size(max = 1000) String reason
    ) {}

    public record RevokeGrantRequest(@NotBlank @Size(max = 1000) String reason) {}
}
