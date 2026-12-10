package com.webcoursetask.platform.common.api;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import java.time.Instant;
import java.util.Map;
@RestControllerAdvice
public class ApiExceptionHandler {
 @ExceptionHandler(RegionAuthorizationService.RegionScopeDeniedException.class)
 public ResponseEntity<ApiErrorResponse> regionScopeDenied(){return ResponseEntity.status(HttpStatus.NOT_FOUND).body(error("REGION_SCOPE_DENIED","The requested resource is unavailable."));}
 @ExceptionHandler(RegionAuthorizationService.RegionNotFoundException.class)
 public ResponseEntity<ApiErrorResponse> regionNotFound(){return ResponseEntity.status(HttpStatus.NOT_FOUND).body(error("RESOURCE_NOT_FOUND","The requested resource was not found."));}
 @ExceptionHandler(RegionAuthorizationService.RegionAccessDeniedException.class)
 public ResponseEntity<ApiErrorResponse> accessDenied(RegionAuthorizationService.RegionAccessDeniedException ex){return ResponseEntity.status(HttpStatus.FORBIDDEN).body(error("ACCESS_DENIED","The requested action is not permitted."));}
 @ExceptionHandler(RegionAuthorizationService.RegionGrantConflictException.class)
 public ResponseEntity<ApiErrorResponse> grantConflict(){return ResponseEntity.status(HttpStatus.CONFLICT).body(error("STATE_CONFLICT","The grant is already active or has been revoked."));}
 @ExceptionHandler(IllegalArgumentException.class)
 public ResponseEntity<ApiErrorResponse> invalidArgument(){return ResponseEntity.badRequest().body(error("VALIDATION_FAILED","The request contains invalid values."));}
 private ApiErrorResponse error(String code,String message){return new ApiErrorResponse(new ApiErrorResponse.ErrorDetail(code,message,Map.of()),null,Instant.now());}
}
