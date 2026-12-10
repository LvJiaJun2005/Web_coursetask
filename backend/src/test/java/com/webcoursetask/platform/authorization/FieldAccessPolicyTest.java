package com.webcoursetask.platform.authorization;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class FieldAccessPolicyTest {

    private final FieldAccessPolicy policy = new FieldAccessPolicy();

    @Test
    void reporterPhoneIsMinimizedForBusinessAdminsAndHiddenFromStaff() {
        assertTrue(policy.canReadField("CAMPUS_USER", "reporter_phone", true));
        assertFalse(policy.canReadField("BUSINESS_ADMIN", "reporter_phone", false));
        assertTrue(policy.canReadField("BUSINESS_ADMIN", "reporter_phone", false, true, false, false));
        assertFalse(policy.canReadField("TECHNICIAN", "reporter_phone", false));
        assertFalse(policy.canReadField("ACCEPTOR", "reporter_phone", false));
    }

    @Test
    void storageKeyIsNeverExposedAndDownloadRequiresSeparateAuthorization() {
        assertFalse(policy.canReadField("BUSINESS_ADMIN", "attachment_storage_key", false));
        assertTrue(policy.canReadField("TECHNICIAN", "attachment_download_url", false));
    }

    @Test
    void clientCannotSetServerManagedFields() {
        assertTrue(policy.isServerManagedField("role"));
        assertTrue(policy.isServerManagedField("ownerId"));
        assertTrue(policy.isServerManagedField("regionScope"));
        assertFalse(policy.isServerManagedField("displayName"));
    }

    @Test
    void auditDetailsNeedExplicitAuditPermissionForBusinessAdmins() {
        assertFalse(policy.canReadField("BUSINESS_ADMIN", "audit_before_after", false));
        assertTrue(policy.canReadField("BUSINESS_ADMIN", "audit_before_after", false, false, true, false));
    }

    @Test
    void acceptanceStaffOnlySeeAcceptanceSafeInternalNoteSegments() {
        assertFalse(policy.canReadField("ACCEPTOR", "repair_internal_note", false));
        assertTrue(policy.canReadField("ACCEPTOR", "repair_internal_note", false, false, false, true));
    }
}
