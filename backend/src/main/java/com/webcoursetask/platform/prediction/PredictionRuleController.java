package com.webcoursetask.platform.prediction;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api/prediction-rule-versions")
public class PredictionRuleController {
    private final PredictionRuleService rules;

    public PredictionRuleController(PredictionRuleService rules) {
        this.rules = rules;
    }

    @GetMapping
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(defaultValue = "1") int page,
        @RequestParam(defaultValue = "20") int size) {
        return Map.of("data", rules.list(actor, page, size));
    }

    @GetMapping("/active")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object active(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data", rules.active(actor));
    }

    @PostMapping
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> create(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestBody PredictionRuleService.CreateRuleRequest body) {
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data", rules.create(actor, body)));
    }

    @PostMapping("/{versionId}/activations")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object activate(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable long versionId,
        @RequestBody PredictionRuleService.ActivateRuleRequest body) {
        return Map.of("data", rules.activate(actor, versionId, body));
    }
}
