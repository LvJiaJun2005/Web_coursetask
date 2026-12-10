package com.webcoursetask.platform.authorization;

import java.util.Set;

public class ObjectAccessPolicy {

    public boolean canReadFaultReport(
            String roleCode,
            long currentUserId,
            long reporterUserId,
            long regionId,
            boolean hasCurrentRepairAssignment,
            boolean hasCurrentAcceptanceAssignment,
            Set<Long> effectiveRegionIds
    ) {
        return switch (roleCode) {
            case "CAMPUS_USER" -> currentUserId == reporterUserId;
            case "BUSINESS_ADMIN" -> effectiveRegionIds.contains(regionId);
            case "TECHNICIAN" -> hasCurrentRepairAssignment;
            case "ACCEPTOR" -> hasCurrentAcceptanceAssignment;
            default -> false;
        };
    }

    public boolean canReadWorkOrder(
            String roleCode,
            long regionId,
            boolean hasLinkedOwnReport,
            boolean hasCurrentRepairAssignment,
            boolean hasCurrentAcceptanceAssignment,
            Set<Long> effectiveRegionIds
    ) {
        return switch (roleCode) {
            case "CAMPUS_USER" -> hasLinkedOwnReport;
            case "BUSINESS_ADMIN" -> effectiveRegionIds.contains(regionId);
            case "TECHNICIAN" -> hasCurrentRepairAssignment;
            case "ACCEPTOR" -> hasCurrentAcceptanceAssignment;
            default -> false;
        };
    }

    public boolean canReadRepairRound(
            String roleCode,
            boolean isCurrentResponsibleTechnician,
            boolean belongsToCurrentAcceptanceTask
    ) {
        return switch (roleCode) {
            case "TECHNICIAN" -> isCurrentResponsibleTechnician;
            case "ACCEPTOR" -> belongsToCurrentAcceptanceTask;
            default -> false;
        };
    }

    public boolean canSubmitAcceptance(
            String roleCode,
            boolean isCurrentAssignedAcceptor,
            boolean participatedInRepairRound
    ) {
        return "ACCEPTOR".equals(roleCode)
                && isCurrentAssignedAcceptor
                && !participatedInRepairRound;
    }

    public boolean canDownloadAttachment(boolean parentBusinessObjectAccessible) {
        return parentBusinessObjectAccessible;
    }
}
