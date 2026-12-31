package com.webcoursetask.platform.users;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RoleCode;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api/users")
public class UserManagementController {
    private final UserManagementService users;

    public UserManagementController(UserManagementService users) {
        this.users = users;
    }

    public record Profile(@NotBlank @Size(max=80) String displayName,
        @Size(max=128) String currentPassword,@Size(min=12,max=128) String newPassword,@Size(max=6) String code) {}

    @ResponseStatus(HttpStatus.NO_CONTENT)
    @PostMapping("/me/profile")
    public void profile(Authentication auth,@Valid @RequestBody Profile body,jakarta.servlet.http.HttpServletRequest request) {
        users.editSelf((AppUserPrincipal)auth.getPrincipal(),body.displayName(),body.currentPassword(),body.newPassword(),request.getRemoteAddr(),body.code());
        if(body.newPassword()!=null && request.getSession(false)!=null)request.getSession(false).invalidate();
    }

    @GetMapping
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public UserManagementService.UserPage list(
            Authentication authentication,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "20") int size,
            @RequestParam(required = false) Long regionId,
            @RequestParam(required=false) RoleCode role
    ) {
        return users.listUsers((AppUserPrincipal) authentication.getPrincipal(), page, size, regionId, role);
    }

    @PostMapping
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> create(Authentication authentication, @Valid @RequestBody CreateUserBody body) {
        var created = users.createUser((AppUserPrincipal) authentication.getPrincipal(),
                new UserManagementService.CreateUserRequest(body.username(), body.email(), body.phone(),
                        body.displayName(), body.password(), body.roleCode(), body.regionIds(), body.permissionCodes()));
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data", created));
    }

    @GetMapping("/{id}/service-areas")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public List<Long> areas(Authentication auth,@PathVariable long id){
        return users.technicianAreas((AppUserPrincipal)auth.getPrincipal(),id);
    }
    @PatchMapping("/{id}/service-areas")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Map<String,Boolean> updateAreas(Authentication auth,@PathVariable long id,
        @RequestHeader("If-Match") String version,@RequestBody List<Long> ids){
        users.setTechnicianAreas((AppUserPrincipal)auth.getPrincipal(),id,version,ids);
        return Map.of("updated",true);
    }

    @PatchMapping("/{id}")
    public ResponseEntity<?> update(
            Authentication authentication,
            @PathVariable long id,
            @RequestHeader(value = "If-Match", required = false) String ifMatch,
            @Valid @RequestBody UpdateUserBody body
    ) {
        var updated = users.updateUser((AppUserPrincipal) authentication.getPrincipal(), id, ifMatch,
                new UserManagementService.UpdateUserRequest(body.displayName(), body.email(), body.phone()));
        return ResponseEntity.ok().header(HttpHeaders.ETAG, "\"" + updated.rowVersion() + "\"")
                .body(Map.of("data", updated));
    }

    @PostMapping("/{id}/status-changes")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> changeStatus(Authentication authentication, @PathVariable long id,
            @Valid @RequestBody ChangeStatusBody body) {
        var updated = users.changeStatus((AppUserPrincipal) authentication.getPrincipal(), id,
                new UserManagementService.ChangeUserStatusRequest(body.status(), body.reason(), body.confirmed()));
        return ResponseEntity.ok(Map.of("data", updated));
    }

    @PostMapping("/{id}/role-changes")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> changeRole(Authentication authentication, @PathVariable long id,
            @Valid @RequestBody ChangeRoleBody body) {
        var updated = users.changeRole((AppUserPrincipal) authentication.getPrincipal(), id,
                new UserManagementService.ChangeRoleRequest(body.newRoleCode(), body.reason(), body.confirmed(),
                        body.regionIds(), body.permissionCodes()));
        return ResponseEntity.ok(Map.of("data", updated));
    }

    public record CreateUserBody(
            @NotBlank @Size(min = 3, max = 80) String username,
            @Email @Size(max = 254) String email,
            @Size(max = 32) String phone,
            @NotBlank @Size(max = 80) String displayName,
            @NotBlank @Size(min = 12, max = 128) String password,
            @NotNull RoleCode roleCode,
            List<Long> regionIds,
            List<String> permissionCodes
    ) {}

    public record UpdateUserBody(
            @Size(max = 80) String displayName,
            @Email @Size(max = 254) String email,
            @Size(max = 32) String phone
    ) {}

    public record ChangeStatusBody(
            @NotBlank String status,
            @NotBlank @Size(max = 1000) String reason,
            boolean confirmed
    ) {}

    public record ChangeRoleBody(
            @NotNull RoleCode newRoleCode,
            @NotBlank @Size(max = 1000) String reason,
            boolean confirmed,
            List<Long> regionIds,
            List<String> permissionCodes
    ) {}
}
