package com.webcoursetask.platform.authorization;

import org.junit.jupiter.api.Test;

import java.util.Set;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class ObjectAccessPolicyTest {

    private final ObjectAccessPolicy policy = new ObjectAccessPolicy();

    @Test
    void campusUserCanReadOnlyOwnReport() {
        assertTrue(policy.canReadFaultReport("CAMPUS_USER", 10, 10, 3, false, false, Set.of()));
        assertFalse(policy.canReadFaultReport("CAMPUS_USER", 10, 11, 3, false, false, Set.of()));
    }

    @Test
    void businessAdminMustHaveRegionScope() {
        assertTrue(policy.canReadFaultReport("BUSINESS_ADMIN", 1, 99, 3, false, false, Set.of(3L)));
        assertFalse(policy.canReadFaultReport("BUSINESS_ADMIN", 1, 99, 4, false, false, Set.of(3L)));
    }

    @Test
    void technicianAndAcceptorNeedTheirCurrentAssignments() {
        assertFalse(policy.canReadFaultReport("TECHNICIAN", 2, 9, 3, false, false, Set.of()));
        assertTrue(policy.canReadFaultReport("TECHNICIAN", 2, 9, 3, true, false, Set.of()));
        assertFalse(policy.canReadFaultReport("ACCEPTOR", 3, 9, 3, false, false, Set.of()));
        assertTrue(policy.canReadFaultReport("ACCEPTOR", 3, 9, 3, false, true, Set.of()));
    }

    @Test
    void acceptorCannotReviewARoundTheyRepaired() {
        assertTrue(policy.canSubmitAcceptance("ACCEPTOR", true, false));
        assertFalse(policy.canSubmitAcceptance("ACCEPTOR", true, true));
        assertFalse(policy.canSubmitAcceptance("TECHNICIAN", true, false));
    }

    @Test
    void attachmentRequiresParentObjectAccess() {
        assertTrue(policy.canDownloadAttachment(true));
        assertFalse(policy.canDownloadAttachment(false));
    }
}
