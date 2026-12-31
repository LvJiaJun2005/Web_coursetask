package com.webcoursetask.platform.notifications;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api/notifications")
public class NotificationController {
    private final NotificationService notifications;

    public NotificationController(NotificationService notifications) {
        this.notifications = notifications;
    }

    @GetMapping
    @PreAuthorize("isAuthenticated()")
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(defaultValue="false") boolean unreadOnly,
        @RequestParam(defaultValue="1") int page,
        @RequestParam(defaultValue="20") int size,
        @RequestParam(defaultValue="") String search,
        @RequestParam(defaultValue="") String category) {
        return Map.of("data", notifications.list(actor, unreadOnly, page, size, search, category));
    }

    @PostMapping("/{id}/read")
    @PreAuthorize("isAuthenticated()")
    public Object markRead(@AuthenticationPrincipal AppUserPrincipal actor, @PathVariable long id) {
        return Map.of("data", notifications.markRead(actor, id));
    }
}
