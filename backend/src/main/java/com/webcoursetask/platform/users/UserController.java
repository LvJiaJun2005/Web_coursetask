package com.webcoursetask.platform.users;

import com.webcoursetask.platform.security.AccountPrincipal;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PatchMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/users")
public class UserController {

    private final UserService userService;

    public UserController(UserService userService) {
        this.userService = userService;
    }

    @GetMapping
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public UserService.UserPage list(
            @AuthenticationPrincipal AccountPrincipal principal,
            @RequestParam(defaultValue = "0") int page,
            @RequestParam(defaultValue = "20") int size
    ) {
        return userService.listUsers(principal.userId(), page, size);
    }

    @PostMapping
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public UserService.UserView create(
            @AuthenticationPrincipal AccountPrincipal principal,
            @Valid @RequestBody CreateUserBody body,
            HttpServletRequest request
    ) {
        return userService.createUser(principal.userId(),
                new UserService.CreateUserRequest(
                        body.username(), body.password(), body.displayName(), body.roleCode(), body.homeRegionId()),
                request);
    }

    @PatchMapping("/{id}")
    public UserService.UserView update(
            @AuthenticationPrincipal AccountPrincipal principal,
            @PathVariable long id,
            @Valid @RequestBody UpdateUserBody body,
            HttpServletRequest request
    ) {
        return userService.updateUser(principal.userId(), principal.roleCode(), id,
                new UserService.UpdateUserRequest(body.displayName(), body.roleCode(), body.homeRegionId(), body.reason()),
                request);
    }

    @PostMapping("/{id}/status-changes")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public UserService.UserView changeStatus(
            @AuthenticationPrincipal AccountPrincipal principal,
            @PathVariable long id,
            @Valid @RequestBody ChangeStatusBody body,
            HttpServletRequest request
    ) {
        return userService.changeStatus(principal.userId(), principal.roleCode(), id,
                new UserService.ChangeUserStatusRequest(body.status(), body.reason()), request);
    }

    public record CreateUserBody(
            @NotBlank @Size(min = 1, max = 80) @Pattern(regexp = "^[A-Za-z0-9._@-]+$") String username,
            @NotBlank @Size(min = 8, max = 128) String password,
            @NotBlank @Size(min = 1, max = 80) String displayName,
            @NotBlank String roleCode,
            Long homeRegionId
    ) {}

    public record UpdateUserBody(
            @Size(min = 1, max = 80) String displayName,
            String roleCode,
            Long homeRegionId,
            @Size(max = 1000) String reason
    ) {}

    public record ChangeStatusBody(
            @NotBlank String status,
            @NotBlank @Size(min = 1, max = 1000) String reason
    ) {}
}
