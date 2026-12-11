package org.amalitech.hub.member;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDate;
import java.util.List;

import org.amalitech.hub.db.RolledBackDatabaseTest;
import org.amalitech.hub.exception.BusinessRuleException;
import org.amalitech.hub.exception.DuplicateEmailException;
import org.amalitech.hub.exception.RecordNotFoundException;
import org.amalitech.hub.exception.ReferencedRecordException;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** JdbcMemberDao against the seeded database. Every test is rolled back. */
class MemberDaoIntegrationTest extends RolledBackDatabaseTest {

    private static final LocalDate JOINED = LocalDate.of(2025, 3, 3);

    private MemberDao members;

    @BeforeEach
    void createDao() {
        members = new JdbcMemberDao(connection);
    }

    private static Member ama() {
        return Member.newMember("Ama", "Mensah", "ama.mensah@test.example", null, false, JOINED);
    }

    // --- create and read ----------------------------------------------------------------------

    @Test
    void createAssignsAnIdAndTheMemberCanBeReadBackByIdAndByEmailInAnyCase() {
        Member saved = members.create(ama());

        assertNotNull(saved.id());
        assertEquals(saved, members.findById(saved.id()).orElseThrow());
        assertEquals(saved, members.findByEmail("  AMA.Mensah@TEST.example ").orElseThrow());
    }

    @Test
    void optionalFieldsRoundTrip() {
        int voltaLabs = companyId("Volta Labs");
        Member saved = members.create(Member.newMember("Efe", null, "efe@test.example", voltaLabs, true, JOINED));

        Member read = members.findById(saved.id()).orElseThrow();
        assertEquals(null, read.lastName());
        assertEquals(voltaLabs, read.companyId());
        assertTrue(read.billsToCompany());
        assertEquals(null, read.leftOn());
    }

    @Test
    void unknownIdsAndEmailsAreEmptyNotErrors() {
        assertTrue(members.findById(-1).isEmpty());
        assertTrue(members.findByEmail("nobody@test.example").isEmpty());
    }

    @Test
    void findAllReturnsTheSeededMembersInIdOrder() {
        List<Member> all = members.findAll();

        List<String> emails = all.stream().map(Member::email).toList();
        assertTrue(emails.containsAll(List.of(
                "bright@voltalabs.com", "efua@greenghana.org", "kojo.anane@example.com", "linda@owusuco.com",
                "naa.dedei@example.com", "nii@armahdigital.com", "tunde@bellologistics.com", "zainab@sahelfoods.com")),
                emails::toString);
        for (int i = 1; i < all.size(); i++) {
            assertTrue(all.get(i - 1).id() < all.get(i).id(), "ordered by id");
        }
    }

    @Test
    void theSeededMemberWithoutALastNameReadsBack() {
        Member efua = members.findByEmail("efua@greenghana.org").orElseThrow();

        assertEquals("Efua", efua.displayName());
        assertEquals(null, efua.companyId());
    }

    // --- update and leave ---------------------------------------------------------------------

    @Test
    void updateReplacesTheStoredValues() {
        Member saved = members.create(ama());
        int voltaLabs = companyId("Volta Labs");

        members.update(saved.withEmail("Ama.New@Test.Example").withCompany(voltaLabs, true));

        Member read = members.findById(saved.id()).orElseThrow();
        assertEquals("ama.new@test.example", read.email());
        assertEquals(voltaLabs, read.companyId());
        assertTrue(read.billsToCompany());
    }

    @Test
    void updatingAMemberThatDoesNotExistFails() {
        assertThrows(RecordNotFoundException.class, () -> members.update(ama().withId(-1)));
    }

    @Test
    void markLeftKeepsTheMemberAndRecordsTheDate() {
        Member saved = members.create(ama());

        Member left = members.markLeft(saved.id(), LocalDate.of(2025, 6, 30));

        assertEquals(MemberStatus.LEFT, left.status());
        assertEquals(LocalDate.of(2025, 6, 30), left.leftOn());
        assertEquals(left, members.findById(saved.id()).orElseThrow());
    }

    @Test
    void markLeftBeforeJoiningIsRefusedByTheDatabase() {
        Member saved = members.create(ama());

        BusinessRuleException e = assertThrows(BusinessRuleException.class,
                () -> members.markLeft(saved.id(), JOINED.minusDays(1)));
        assertEquals("member_left_after_join_ck", e.constraint());
    }

    @Test
    void markLeftForAMemberThatDoesNotExistFails() {
        assertThrows(RecordNotFoundException.class, () -> members.markLeft(-1, JOINED));
    }

    // --- delete -------------------------------------------------------------------------------

    @Test
    void deletingAMemberWithNoHistoryRemovesThemAndTheirNotes() throws SQLException {
        Member saved = members.create(ama());
        addNote(saved.id(), "Prefers the quiet room");

        members.delete(saved.id());

        assertTrue(members.findById(saved.id()).isEmpty());
        assertEquals(0, count("SELECT count(*) FROM hub.note WHERE member_id = ?", saved.id()),
                "notes cascade with the member");
    }

    @Test
    void deletingAMemberWithHistoryIsRefusedAndTheMemberIsKept() throws SQLException {
        Member nii = members.findByEmail("nii@armahdigital.com").orElseThrow();

        failsThenContinue(ReferencedRecordException.class, () -> members.delete(nii.id()));

        assertTrue(members.findById(nii.id()).isPresent());
        assertTrue(count("SELECT count(*) FROM hub.booking WHERE member_id = ?", nii.id()) > 0);
    }

    @Test
    void deletingAMemberThatDoesNotExistFails() {
        assertThrows(RecordNotFoundException.class, () -> members.delete(-1));
    }

    // --- rules the database enforces ----------------------------------------------------------

    @Test
    void anEmailAlreadyUsedInAnotherCaseIsRefused() {
        DuplicateEmailException e = assertThrows(DuplicateEmailException.class, () -> members.create(
                Member.newMember("Nii", "Again", "NII@ArmahDigital.com", null, false, JOINED)));

        assertEquals("member_email_lower_uk", e.constraint());
        // The server's detail line quotes the email; the message must not.
        assertFalse(e.getMessage().toLowerCase().contains("armahdigital"), e.getMessage());
    }

    @Test
    void aMemberCannotBelongToACompanyThatDoesNotExist() {
        BusinessRuleException e = assertThrows(BusinessRuleException.class, () -> members.create(
                Member.newMember("Ama", null, "ama@test.example", -1, false, JOINED)));

        assertEquals("member_company_fk", e.constraint());
    }

    @Test
    void aMemberBilledToACompanyWithoutOneIsRefusedBeforeReachingTheDatabase() {
        assertThrows(IllegalArgumentException.class,
                () -> Member.newMember("Ama", null, "ama@test.example", null, true, JOINED));
    }

    @Test
    void inputIsStoredAsDataNeverRunAsSql() throws SQLException {
        long before = count("SELECT count(*) FROM hub.member");
        String hostile = "Robert'); DROP TABLE hub.member;--";

        Member saved = members.create(Member.newMember(hostile, null, "bobby@test.example", null, false, JOINED));

        assertEquals(hostile, members.findById(saved.id()).orElseThrow().firstName(), "stored literally");
        assertEquals(before + 1, count("SELECT count(*) FROM hub.member"), "the table is intact");
        assertTrue(members.findByEmail("x' OR '1'='1@test.example").isEmpty(), "no injection through a lookup");
        assertFalse(members.findAll().isEmpty());
    }

    // --- helpers (test-only SQL, also parameterised) --------------------------------------------

    private int companyId(String name) {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT company_id FROM hub.company WHERE name = ?")) {
            statement.setString(1, name);
            try (ResultSet rows = statement.executeQuery()) {
                if (!rows.next()) {
                    throw new AssertionError("seeded company not found: " + name);
                }
                return rows.getInt(1);
            }
        } catch (SQLException e) {
            throw new AssertionError(e);
        }
    }

    private void addNote(int memberId, String text) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                INSERT INTO hub.note (member_id, body, written_by_staff_id)
                SELECT ?, jsonb_build_object('text', ?::text), staff_id FROM hub.staff ORDER BY staff_id LIMIT 1""")) {
            statement.setInt(1, memberId);
            statement.setString(2, text);
            assertEquals(1, statement.executeUpdate());
        }
    }

    private long count(String sql, Object... parameters) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            for (int i = 0; i < parameters.length; i++) {
                statement.setObject(i + 1, parameters[i]);
            }
            try (ResultSet rows = statement.executeQuery()) {
                rows.next();
                return rows.getLong(1);
            }
        }
    }
}
