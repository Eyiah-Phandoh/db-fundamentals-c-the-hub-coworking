package org.amalitech.hub.member;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.time.LocalDate;

import org.junit.jupiter.api.Test;

/** The record refuses the same invalid states the member table's CHECK constraints refuse. */
class MemberTest {

    private static final LocalDate JOINED = LocalDate.of(2025, 3, 1);

    @Test
    void aNewMemberIsActiveWithNoIdAndANormalisedEmail() {
        Member member = Member.newMember(" Ama ", "Mensah", "  Ama.Mensah@Example.COM ", null, false, JOINED);

        assertNull(member.id());
        assertEquals("Ama", member.firstName());
        assertEquals("ama.mensah@example.com", member.email());
        assertEquals(MemberStatus.ACTIVE, member.status());
        assertEquals("Ama Mensah", member.displayName());
    }

    @Test
    void aMemberMayHaveNoLastName() {
        assertEquals("Efua", Member.newMember("Efua", null, "efua@x.org", null, false, JOINED).displayName());
    }

    @Test
    void blankNamesAndBadEmailsAreRefused() {
        assertThrows(IllegalArgumentException.class, () -> Member.newMember(" ", null, "a@b.co", null, false, JOINED));
        assertThrows(IllegalArgumentException.class, () -> Member.newMember("Ama", " ", "a@b.co", null, false, JOINED));
        assertThrows(IllegalArgumentException.class, () -> Member.newMember("Ama", null, "not-an-email", null, false, JOINED));
        assertThrows(IllegalArgumentException.class, () -> Member.newMember("Ama", null, "a b@c.co", null, false, JOINED));
    }

    @Test
    void billingToACompanyNeedsACompany() {
        assertThrows(IllegalArgumentException.class, () -> Member.newMember("Ama", null, "a@b.co", null, true, JOINED));
    }

    @Test
    void leftOnIsSetExactlyWhenStatusIsLeftAndNotBeforeJoining() {
        assertThrows(IllegalArgumentException.class, () -> new Member(1, "Ama", null, "a@b.co", null, false,
                MemberStatus.LEFT, JOINED, null));
        assertThrows(IllegalArgumentException.class, () -> new Member(1, "Ama", null, "a@b.co", null, false,
                MemberStatus.ACTIVE, JOINED, JOINED));
        assertThrows(IllegalArgumentException.class, () -> new Member(1, "Ama", null, "a@b.co", null, false,
                MemberStatus.LEFT, JOINED, JOINED.minusDays(1)));
    }
}
