package com.webcoursetask.platform.authorization;

import java.util.Set;

public class FieldAccessPolicy {

    private static final Set<String> NEVER_EXPOSE = Set.of("attachment_storage_key");
    private static final Set<String> SERVER_MANAGED = Set.of("role", "status", "ownerId", "regionScope");

    public boolean canReadField(String roleCode, String fieldName, boolean isOwnResource) {
        return canReadField(roleCode, fieldName, isOwnResource, false, false, false);
    }

    public boolean canReadField(
            String roleCode,
            String fieldName,
            boolean isOwnResource,
            boolean hasSensitiveFieldPermission,
            boolean hasAuditPermission,
            boolean acceptanceSafeSegment
    ) {
        if (NEVER_EXPOSE.contains(fieldName) || SERVER_MANAGED.contains(fieldName)) {
            return false;
        }
        return switch (fieldName) {
            case "reporter_user_id", "reporter_name" -> "BUSINESS_ADMIN".equals(roleCode)
                    || ("CAMPUS_USER".equals(roleCode) && isOwnResource);
            case "reporter_phone" -> ("CAMPUS_USER".equals(roleCode) && isOwnResource)
                    || ("BUSINESS_ADMIN".equals(roleCode) && hasSensitiveFieldPermission);
            case "internal_admin_note", "risk_feature_values" -> "BUSINESS_ADMIN".equals(roleCode);
            case "repair_diagnosis" -> Set.of("CAMPUS_USER", "BUSINESS_ADMIN", "TECHNICIAN", "ACCEPTOR")
                    .contains(roleCode);
            case "repair_internal_note" -> "BUSINESS_ADMIN".equals(roleCode)
                    || "TECHNICIAN".equals(roleCode)
                    || ("ACCEPTOR".equals(roleCode) && acceptanceSafeSegment);
            case "attachment_download_url" -> Set.of("CAMPUS_USER", "BUSINESS_ADMIN", "TECHNICIAN", "ACCEPTOR")
                    .contains(roleCode);
            case "audit_before_after" -> ("BUSINESS_ADMIN".equals(roleCode) && hasAuditPermission)
                    || (Set.of("CAMPUS_USER", "TECHNICIAN", "ACCEPTOR").contains(roleCode) && isOwnResource);
            default -> false;
        };
    }

    public boolean isServerManagedField(String fieldName) {
        return SERVER_MANAGED.contains(fieldName);
    }
}
