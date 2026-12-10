package com.webcoursetask.platform.common.api;

import com.webcoursetask.platform.auth.RegionAuthorizationService;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

import java.util.Map;

@RestControllerAdvice
public class ApiExceptionHandler {
    @ExceptionHandler(RegionAuthorizationService.RegionScopeDeniedException.class)
    public ResponseEntity<Map<String, Object>> regionScopeDenied() {
        return response(HttpStatus.NOT_FOUND, "REGION_SCOPE_DENIED", "The requested resource is unavailable.");
    }

    @ExceptionHandler(RegionAuthorizationService.RegionNotFoundException.class)
    public ResponseEntity<Map<String, Object>> regionNotFound() {
        return response(HttpStatus.NOT_FOUND, "RESOURCE_NOT_FOUND", "The requested resource was not found.");
    }

    @ExceptionHandler(RegionAuthorizationService.RegionAccessDeniedException.class)
    public ResponseEntity<Map<String, Object>> accessDenied(RegionAuthorizationService.RegionAccessDeniedException ex) {
        return response(HttpStatus.FORBIDDEN, "ACCESS_DENIED", "The requested action is not permitted.");
    }

    @ExceptionHandler(RegionAuthorizationService.RegionGrantConflictException.class)
    public ResponseEntity<Map<String, Object>> grantConflict() {
        return response(HttpStatus.CONFLICT, "STATE_CONFLICT", "The grant is already active or has been revoked.");
    }

    @ExceptionHandler(IllegalArgumentException.class)
    public ResponseEntity<Map<String, Object>> invalidArgument() {
        return response(HttpStatus.BAD_REQUEST, "VALIDATION_FAILED", "The request contains invalid values.");
    }

    private ResponseEntity<Map<String, Object>> response(HttpStatus status, String code, String message) {
        return ResponseEntity.status(status).body(Map.of(
                "error", Map.of("code", code, "message", message)
        ));
    }
}
