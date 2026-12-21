package com.webcoursetask.platform.common.api;

import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.catalog.CatalogAccess;
import com.webcoursetask.platform.users.UserManagementService;
import org.springframework.dao.DuplicateKeyException;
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
    public ResponseEntity<Map<String, Object>> regionAccessDenied() {
        return response(HttpStatus.FORBIDDEN, "ACCESS_DENIED", "The requested action is not permitted.");
    }

    @ExceptionHandler(RegionAuthorizationService.RegionGrantConflictException.class)
    public ResponseEntity<Map<String, Object>> grantConflict() {
        return response(HttpStatus.CONFLICT, "STATE_CONFLICT", "The grant is already active or has been revoked.");
    }

    @ExceptionHandler(UserManagementService.UserScopeDeniedException.class)
    public ResponseEntity<Map<String, Object>> userScopeDenied() {
        return response(HttpStatus.NOT_FOUND, "RESOURCE_NOT_FOUND", "The requested user is unavailable.");
    }

    @ExceptionHandler(UserManagementService.UserNotFoundException.class)
    public ResponseEntity<Map<String, Object>> userNotFound() {
        return response(HttpStatus.NOT_FOUND, "RESOURCE_NOT_FOUND", "The requested user was not found.");
    }

    @ExceptionHandler(UserManagementService.UserAccessDeniedException.class)
    public ResponseEntity<Map<String, Object>> userAccessDenied() {
        return response(HttpStatus.FORBIDDEN, "ACCESS_DENIED", "The requested action is not permitted.");
    }

    @ExceptionHandler(UserManagementService.UserVersionConflictException.class)
    public ResponseEntity<Map<String, Object>> userVersionConflict() {
        return response(HttpStatus.CONFLICT, "VERSION_CONFLICT", "The user record has changed. Reload and retry.");
    }

    @ExceptionHandler(UserManagementService.PreconditionRequiredException.class)
    public ResponseEntity<Map<String, Object>> preconditionRequired() {
        return response(HttpStatus.PRECONDITION_REQUIRED, "PRECONDITION_REQUIRED", "If-Match is required.");
    }

    @ExceptionHandler(DuplicateKeyException.class)
    public ResponseEntity<Map<String, Object>> duplicateKey() {
        return response(HttpStatus.CONFLICT, "STATE_CONFLICT", "A username, email or phone number is already in use.");
    }

    @ExceptionHandler(CatalogAccess.CatalogNotFoundException.class)
    public ResponseEntity<Map<String,Object>> catalogNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested resource is unavailable.");
    }
    @ExceptionHandler(CatalogAccess.CatalogConflictException.class)
    public ResponseEntity<Map<String,Object>> catalogConflict() {
        return response(HttpStatus.CONFLICT,"STATE_CONFLICT","The resource state, version or request key conflicts.");
    }
    @ExceptionHandler(CatalogAccess.CatalogPreconditionException.class)
    public ResponseEntity<Map<String,Object>> catalogPrecondition() {
        return response(HttpStatus.PRECONDITION_REQUIRED,"PRECONDITION_REQUIRED","If-Match is required.");
    }

    @ExceptionHandler(com.webcoursetask.platform.workorders.WorkOrderService.WorkOrderNotFoundException.class)
    public ResponseEntity<Map<String,Object>> workOrderNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested work order or report is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.WorkOrderService.WorkOrderPreconditionException.class)
    public ResponseEntity<Map<String,Object>> workOrderPrecondition() {
        return response(HttpStatus.PRECONDITION_REQUIRED,"PRECONDITION_REQUIRED","If-Match is required.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.WorkOrderService.WorkOrderBusinessRuleException.class)
    public ResponseEntity<Map<String,Object>> workOrderBusinessRule() {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"BUSINESS_RULE_VIOLATION","The requested report or work order does not satisfy the linking rules.");
    }
    @ExceptionHandler(com.webcoursetask.platform.qualifications.QualificationService.QualificationNotFoundException.class)
    public ResponseEntity<Map<String,Object>> qualificationNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested qualification resource is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.qualifications.QualificationService.QualificationPreconditionException.class)
    public ResponseEntity<Map<String,Object>> qualificationPrecondition() {
        return response(HttpStatus.PRECONDITION_REQUIRED,"PRECONDITION_REQUIRED","If-Match is required.");
    }
    @ExceptionHandler(com.webcoursetask.platform.qualifications.QualificationService.QualificationConflictException.class)
    public ResponseEntity<Map<String,Object>> qualificationConflict() {
        return response(HttpStatus.CONFLICT,"VERSION_CONFLICT","The qualification record or requirement version has changed.");
    }
    @ExceptionHandler(com.webcoursetask.platform.qualifications.QualificationService.QualificationBusinessRuleException.class)
    public ResponseEntity<Map<String,Object>> qualificationBusinessRule(com.webcoursetask.platform.qualifications.QualificationService.QualificationBusinessRuleException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"BUSINESS_RULE_VIOLATION",e.getMessage());
    }

    @ExceptionHandler(com.webcoursetask.platform.notifications.NotificationService.NotificationNotFoundException.class)
    public ResponseEntity<Map<String,Object>> notificationNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested notification is unavailable.");
    }

    @ExceptionHandler(com.webcoursetask.platform.workorders.DispatchService.DispatchNotFoundException.class)
    public ResponseEntity<Map<String,Object>> dispatchNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested dispatch assignment is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.DispatchService.DispatchPreconditionException.class)
    public ResponseEntity<Map<String,Object>> dispatchPrecondition() {
        return response(HttpStatus.PRECONDITION_REQUIRED,"PRECONDITION_REQUIRED","If-Match is required.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.DispatchService.DispatchConflictException.class)
    public ResponseEntity<Map<String,Object>> dispatchConflict() {
        return response(HttpStatus.CONFLICT,"STATE_CONFLICT","The dispatch assignment or work-order version has changed. Reload and retry.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.DispatchService.DispatchBusinessRuleException.class)
    public ResponseEntity<Map<String,Object>> dispatchBusinessRule(com.webcoursetask.platform.workorders.DispatchService.DispatchBusinessRuleException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"BUSINESS_RULE_VIOLATION",e.getMessage());
    }

    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairService.RepairNotFoundException.class)
    public ResponseEntity<Map<String,Object>> repairNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested repair resource is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairService.RepairPreconditionException.class)
    public ResponseEntity<Map<String,Object>> repairPrecondition() {
        return response(HttpStatus.PRECONDITION_REQUIRED,"PRECONDITION_REQUIRED","If-Match is required.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairService.RepairConflictException.class)
    public ResponseEntity<Map<String,Object>> repairConflict() {
        return response(HttpStatus.CONFLICT,"STATE_CONFLICT","The repair round or work-order version has changed. Reload and retry.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairService.RepairBusinessRuleException.class)
    public ResponseEntity<Map<String,Object>> repairBusinessRule(com.webcoursetask.platform.workorders.RepairService.RepairBusinessRuleException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"BUSINESS_RULE_VIOLATION",e.getMessage());
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairAttachmentService.RepairBusinessRuleException.class)
    public ResponseEntity<Map<String,Object>> repairAttachmentBusinessRule(com.webcoursetask.platform.workorders.RepairAttachmentService.RepairBusinessRuleException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"BUSINESS_RULE_VIOLATION",e.getMessage());
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairAttachmentService.RepairAttachmentConflictException.class)
    public ResponseEntity<Map<String,Object>> repairAttachmentConflict() {
        return response(HttpStatus.CONFLICT,"REPAIR_ATTACHMENT_CONFLICT","The repair round or idempotent upload request has changed.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairAttachmentService.RepairAttachmentNotFoundException.class)
    public ResponseEntity<Map<String,Object>> repairAttachmentNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested repair evidence is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairAttachmentService.RepairAttachmentQuotaException.class)
    public ResponseEntity<Map<String,Object>> repairAttachmentQuota() {
        return response(HttpStatus.CONFLICT,"REPAIR_ATTACHMENT_QUOTA_EXCEEDED","The repair round has reached its evidence limit.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.RepairAttachmentService.RepairAttachmentRateLimitException.class)
    public ResponseEntity<Map<String,Object>> repairAttachmentRateLimited() {
        return response(HttpStatus.TOO_MANY_REQUESTS,"REPAIR_ATTACHMENT_RATE_LIMITED","Too many repair evidence uploads. Retry later.");
    }

    @ExceptionHandler(org.springframework.http.converter.HttpMessageNotReadableException.class)
    public ResponseEntity<Map<String,Object>> invalidJson() {
        return response(HttpStatus.BAD_REQUEST,"VALIDATION_FAILED","Invalid request body.");
    }

    @ExceptionHandler(com.webcoursetask.platform.reports.FaultReportImageSanitizer.AttachmentRejectedException.class)
    public ResponseEntity<Map<String,Object>> attachmentRejected(com.webcoursetask.platform.reports.FaultReportImageSanitizer.AttachmentRejectedException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"FILE_TYPE_NOT_ALLOWED",e.getMessage());
    }
    @ExceptionHandler(com.webcoursetask.platform.reports.FaultReportAttachmentService.AttachmentConflictException.class)
    public ResponseEntity<Map<String,Object>> attachmentConflict() {
        return response(HttpStatus.CONFLICT,"ATTACHMENT_CONFLICT","The report or idempotent upload request has changed.");
    }
    @ExceptionHandler(com.webcoursetask.platform.reports.FaultReportAttachmentService.AttachmentNotFoundException.class)
    public ResponseEntity<Map<String,Object>> attachmentNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested attachment is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.reports.FaultReportAttachmentService.AttachmentQuotaException.class)
    public ResponseEntity<Map<String,Object>> attachmentQuota() {
        return response(HttpStatus.CONFLICT,"ATTACHMENT_QUOTA_EXCEEDED","The report has reached its attachment limit.");
    }
    @ExceptionHandler(com.webcoursetask.platform.reports.FaultReportAttachmentService.AttachmentRateLimitException.class)
    public ResponseEntity<Map<String,Object>> attachmentRateLimited() {
        return response(HttpStatus.TOO_MANY_REQUESTS,"RATE_LIMITED","Too many attachment uploads. Retry later.");
    }
    @ExceptionHandler(com.webcoursetask.platform.reports.PrivateAttachmentStorage.StorageException.class)
    public ResponseEntity<Map<String,Object>> attachmentStorageUnavailable() {
        return response(HttpStatus.SERVICE_UNAVAILABLE,"ATTACHMENT_STORAGE_UNAVAILABLE","The private attachment is temporarily unavailable.");
    }

    @ExceptionHandler(com.webcoursetask.platform.catalog.FacilityImportWorkbook.WorkbookRejectedException.class)
    public ResponseEntity<Map<String,Object>> workbookRejected(com.webcoursetask.platform.catalog.FacilityImportWorkbook.WorkbookRejectedException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"FILE_TYPE_NOT_ALLOWED",e.getMessage());
    }

    @ExceptionHandler(com.webcoursetask.platform.catalog.FacilityImportService.ImportRateLimitException.class)
    public ResponseEntity<Map<String,Object>> importRateLimited() {
        return response(HttpStatus.TOO_MANY_REQUESTS,"RATE_LIMITED","Too many new import batches. Retry later.");
    }

    @ExceptionHandler(org.springframework.web.multipart.MaxUploadSizeExceededException.class)
    public ResponseEntity<Map<String,Object>> uploadTooLarge() {
        return response(HttpStatus.PAYLOAD_TOO_LARGE,"FILE_TOO_LARGE","The upload exceeds the allowed size.");
    }

    @ExceptionHandler(org.springframework.web.multipart.MultipartException.class)
    public ResponseEntity<Map<String,Object>> invalidMultipart() {
        return response(HttpStatus.BAD_REQUEST,"VALIDATION_FAILED","Invalid multipart request.");
    }

    @ExceptionHandler(com.webcoursetask.platform.workorders.AcceptanceService.AcceptanceNotFoundException.class)
    public ResponseEntity<Map<String,Object>> acceptanceNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested acceptance resource is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.AcceptanceService.AcceptancePreconditionException.class)
    public ResponseEntity<Map<String,Object>> acceptancePrecondition() {
        return response(HttpStatus.PRECONDITION_REQUIRED,"PRECONDITION_REQUIRED","If-Match is required.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.AcceptanceService.AcceptanceConflictException.class)
    public ResponseEntity<Map<String,Object>> acceptanceConflict() {
        return response(HttpStatus.CONFLICT,"STATE_CONFLICT","The acceptance assignment, decision or work-order version has changed.");
    }
    @ExceptionHandler(com.webcoursetask.platform.workorders.AcceptanceService.AcceptanceBusinessRuleException.class)
    public ResponseEntity<Map<String,Object>> acceptanceBusinessRule(
        com.webcoursetask.platform.workorders.AcceptanceService.AcceptanceBusinessRuleException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"BUSINESS_RULE_VIOLATION",e.getMessage());
    }

    @ExceptionHandler(com.webcoursetask.platform.prediction.PredictionRuleService.RuleNotFoundException.class)
    public ResponseEntity<Map<String,Object>> predictionRuleNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested prediction rule version is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.prediction.PredictionRuleService.RuleConflictException.class)
    public ResponseEntity<Map<String,Object>> predictionRuleConflict() {
        return response(HttpStatus.CONFLICT,"VERSION_CONFLICT","The active prediction rule changed. Reload and retry.");
    }
    @ExceptionHandler(com.webcoursetask.platform.prediction.PredictionRuleService.RulePreconditionException.class)
    public ResponseEntity<Map<String,Object>> predictionRulePrecondition() {
        return response(HttpStatus.PRECONDITION_REQUIRED,"PRECONDITION_REQUIRED","Explicit second confirmation and the expected active rule version are required.");
    }
    @ExceptionHandler(com.webcoursetask.platform.prediction.PredictionRunService.RunNotFoundException.class)
    public ResponseEntity<Map<String,Object>> predictionRunNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested prediction run is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.prediction.PredictionRunService.RunConflictException.class)
    public ResponseEntity<Map<String,Object>> predictionRunConflict() {
        return response(HttpStatus.CONFLICT,"STATE_CONFLICT","The prediction request key or active scope conflicts with an existing run.");
    }

    @ExceptionHandler(com.webcoursetask.platform.prediction.PredictionRuleValidator.InvalidRuleException.class)
    public ResponseEntity<Map<String,Object>> invalidPredictionRule(com.webcoursetask.platform.prediction.PredictionRuleValidator.InvalidRuleException e) {
        return response(HttpStatus.UNPROCESSABLE_ENTITY,"INVALID_PREDICTION_RULE",e.getMessage());
    }


    @ExceptionHandler(com.webcoursetask.platform.prediction.FaultAlertService.AlertNotFoundException.class)
    public ResponseEntity<Map<String,Object>> faultAlertNotFound() {
        return response(HttpStatus.NOT_FOUND,"RESOURCE_NOT_FOUND","The requested fault alert is unavailable.");
    }
    @ExceptionHandler(com.webcoursetask.platform.prediction.FaultAlertService.AlertConflictException.class)
    public ResponseEntity<Map<String,Object>> faultAlertConflict() {
        return response(HttpStatus.CONFLICT,"STATE_CONFLICT","The fault-alert state or idempotency key conflicts with the current record.");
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
