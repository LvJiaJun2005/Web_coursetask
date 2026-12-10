package com.webcoursetask.platform.authorization;

import com.webcoursetask.platform.security.AccountPrincipal;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.time.Instant;
import java.util.List;

@RestController
@RequestMapping("/api/admin/region-grants")
@PreAuthorize("hasRole('BUSINESS_ADMIN')")
public class RegionGrantController {

    private final RegionGrantService regionGrantService;

    public RegionGrantController(RegionGrantService regionGrantService) {
        this.regionGrantService = regionGrantService;
    }

    @GetMapping
    public List<RegionGrantService.RegionGrantView> list(
            @AuthenticationPrincipal AccountPrincipal principal
    ) {
        return regionGrantService.list(principal.userId());
    }

    @PostMapping
    public RegionGrantService.RegionGrantView create(
            @AuthenticationPrincipal AccountPrincipal principal,
            @Valid @RequestBody CreateGrantBody body,
            HttpServletRequest request
    ) {
        return regionGrantService.create(
                principal.userId(),
                principal.roleCode(),
                new RegionGrantService.CreateRegionGrantRequest(
                        body.businessAdminUserId(), body.regionId(), body.validFrom(), body.validTo(), body.reason()),
                request
        );
    }

    @PostMapping("/{id}/revocations")
    public RegionGrantService.RegionGrantView revoke(
            @AuthenticationPrincipal AccountPrincipal principal,
            @PathVariable long id,
            @Valid @RequestBody RevokeGrantBody body,
            HttpServletRequest request
    ) {
        return regionGrantService.revoke(
                principal.userId(), principal.roleCode(), id, body.reason(), request);
    }

    public record CreateGrantBody(
            @NotNull Long businessAdminUserId,
            @NotNull Long regionId,
            @NotNull Instant validFrom,
            Instant validTo,
            @NotBlank @Size(min = 1, max = 1000) String reason
    ) {}

    public record RevokeGrantBody(
            @NotBlank @Size(min = 1, max = 1000) String reason
    ) {}
}
