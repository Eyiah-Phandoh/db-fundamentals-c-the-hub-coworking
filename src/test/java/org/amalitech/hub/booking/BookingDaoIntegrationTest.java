package org.amalitech.hub.booking;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.List;

import org.amalitech.hub.db.RolledBackDatabaseTest;
import org.amalitech.hub.exception.BusinessRuleException;
import org.amalitech.hub.exception.DoubleBookingException;
import org.amalitech.hub.exception.RecordNotFoundException;
import org.amalitech.hub.member.JdbcMemberDao;
import org.amalitech.hub.member.Member;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * JdbcBookingDao against the seeded database. Every test is rolled back. New bookings use March
 * 2025, after all the seeded (February) bookings; Nii and Linda hold RESIDENT plans that give
 * room and desk access from 2024-12-01 onwards.
 */
class BookingDaoIntegrationTest extends RolledBackDatabaseTest {

    private static final LocalDateTime MARCH_4_11AM = LocalDateTime.of(2025, 3, 4, 11, 0);

    private BookingDao bookings;
    private int nii;
    private int linda;
    private int roomA;
    private int roomB;

    @BeforeEach
    void setUp() throws SQLException {
        bookings = new JdbcBookingDao(connection);
        nii = id("SELECT member_id FROM hub.member WHERE email = ?", "nii@armahdigital.com");
        linda = id("SELECT member_id FROM hub.member WHERE email = ?", "linda@owusuco.com");
        roomA = id("SELECT resource_id FROM hub.resource WHERE name = ?", "Room A");
        roomB = id("SELECT resource_id FROM hub.resource WHERE name = ?", "Room B");
    }

    private Booking book(int memberId, int resourceId, LocalDateTime start, int hours) {
        return bookings.create(Booking.newBooking(memberId, resourceId, TimeSlot.of(start, hours)));
    }

    // --- create and read ----------------------------------------------------------------------

    @Test
    void createAssignsAnIdAndCreationTimeAndTheBookingReadsBack() {
        Booking saved = book(nii, roomA, MARCH_4_11AM, 2);

        assertNotNull(saved.id());
        assertNotNull(saved.createdAt());
        Booking read = bookings.findById(saved.id()).orElseThrow();
        assertEquals(saved, read);
        assertEquals(TimeSlot.of(MARCH_4_11AM, 2), read.slot(), "the tsrange round-trips as the same slot");
    }

    @Test
    void anUnknownIdIsEmpty() {
        assertTrue(bookings.findById(-1).isEmpty());
    }

    @Test
    void findByMemberListsTheMembersBookingsEarliestFirst() {
        Booking later = book(nii, roomB, MARCH_4_11AM.plusDays(1), 1);
        Booking earlier = book(nii, roomB, MARCH_4_11AM, 1);

        List<Booking> niis = bookings.findByMember(nii);

        assertTrue(niis.stream().allMatch(b -> b.memberId() == nii));
        assertTrue(niis.indexOf(earlier) < niis.indexOf(later), "earliest first");
        assertEquals(niis.size(), count("SELECT count(*) FROM hub.booking WHERE member_id = ?", nii));
    }

    @Test
    void findByResourceReturnsTheBookingsOverlappingTheWindow() {
        Booking inside = book(nii, roomA, MARCH_4_11AM, 1);
        Booking crossingTheEnd = book(linda, roomA, MARCH_4_11AM.plusHours(3), 2);
        book(linda, roomA, MARCH_4_11AM.plusHours(5), 1);   // starts when the window ends
        book(linda, roomB, MARCH_4_11AM, 1);                 // another room

        List<Booking> schedule = bookings.findByResource(roomA, new TimeSlot(MARCH_4_11AM, MARCH_4_11AM.plusHours(4)));

        assertEquals(List.of(inside, crossingTheEnd), schedule);
    }

    @Test
    void findByResourceSeesTheSeededFebruarySchedule() {
        TimeSlot february = new TimeSlot(LocalDateTime.of(2025, 2, 1, 0, 0), LocalDateTime.of(2025, 3, 1, 0, 0));

        long roomAHours = bookings.findByResource(roomA, february).stream().mapToLong(b -> b.slot().hours()).sum();

        assertEquals(6, roomAHours, "Room A's February hours, as in Q1");
    }

    @Test
    void findByResourceAcceptsAWholeMonthOfThirtyOneDays() {
        Booking inMarch = book(nii, roomA, MARCH_4_11AM, 1);
        TimeSlot march = new TimeSlot(LocalDateTime.of(2025, 3, 1, 0, 0), LocalDateTime.of(2025, 4, 1, 0, 0));

        assertEquals(List.of(inMarch), bookings.findByResource(roomA, march));
    }

    @Test
    void findByResourceRefusesAWindowLongerThanThirtyOneDaysBeforeQuerying() {
        TimeSlot thirtyTwoDays = TimeSlot.of(LocalDateTime.of(2025, 3, 1, 0, 0), 32 * 24);

        // IllegalArgumentException, not a DataAccessException: refused in Java, no SQL sent.
        assertThrows(IllegalArgumentException.class, () -> bookings.findByResource(roomA, thirtyTwoDays));
    }

    @Test
    void findAllIsOrderedByStart() {
        List<Booking> all = bookings.findAll();

        assertEquals(count("SELECT count(*) FROM hub.booking"), all.size());
        for (int i = 1; i < all.size(); i++) {
            assertTrue(!all.get(i).slot().start().isBefore(all.get(i - 1).slot().start()), "ordered by start");
        }
    }

    // --- reschedule and cancel ----------------------------------------------------------------

    @Test
    void rescheduleMovesTheSlotAndResourceButKeepsTheMember() {
        Booking saved = book(nii, roomA, MARCH_4_11AM, 1);

        Booking moved = bookings.reschedule(saved.id(), roomB, TimeSlot.of(MARCH_4_11AM.plusHours(2), 2));

        assertEquals(roomB, moved.resourceId());
        assertEquals(TimeSlot.of(MARCH_4_11AM.plusHours(2), 2), moved.slot());
        assertEquals(nii, moved.memberId());
        assertEquals(moved, bookings.findById(saved.id()).orElseThrow());
    }

    @Test
    void reschedulingABookingThatDoesNotExistFails() {
        assertThrows(RecordNotFoundException.class, () -> bookings.reschedule(-1, roomA, TimeSlot.of(MARCH_4_11AM, 1)));
    }

    @Test
    void deleteCancelsTheBooking() {
        Booking saved = book(nii, roomA, MARCH_4_11AM, 1);

        bookings.delete(saved.id());

        assertTrue(bookings.findById(saved.id()).isEmpty());
        assertThrows(RecordNotFoundException.class, () -> bookings.delete(saved.id()));
    }

    // --- no double booking --------------------------------------------------------------------

    @Test
    void theExactSameSlotCannotBeBookedTwice() throws SQLException {
        book(nii, roomA, MARCH_4_11AM, 1);

        DoubleBookingException e = failsThenContinue(DoubleBookingException.class,
                () -> book(linda, roomA, MARCH_4_11AM, 1));

        assertEquals("23P01", e.sqlState());
        assertEquals("booking_no_double_booking", e.constraint());
    }

    @Test
    void aPartialOverlapIsRefused() throws SQLException {
        book(nii, roomA, MARCH_4_11AM, 2);                                   // 11:00-13:00

        failsThenContinue(DoubleBookingException.class,
                () -> book(linda, roomA, MARCH_4_11AM.plusHours(1), 2));     // 12:00-14:00
        failsThenContinue(DoubleBookingException.class,
                () -> book(linda, roomA, MARCH_4_11AM.minusHours(1), 4));    // 10:00-14:00 contains it
    }

    @Test
    void reschedulingOntoATakenSlotIsRefusedAndTheBookingStaysPut() throws SQLException {
        book(nii, roomA, MARCH_4_11AM, 1);
        Booking lindas = book(linda, roomB, MARCH_4_11AM, 1);

        failsThenContinue(DoubleBookingException.class,
                () -> bookings.reschedule(lindas.id(), roomA, TimeSlot.of(MARCH_4_11AM, 1)));

        assertEquals(lindas, bookings.findById(lindas.id()).orElseThrow());
    }

    @Test
    void backToBackSlotsAndTheSameSlotInAnotherRoomAreAllowed() {
        book(nii, roomA, MARCH_4_11AM, 1);                          // 11:00-12:00

        book(linda, roomA, MARCH_4_11AM.plusHours(1), 1);           // 12:00-13:00, touching
        book(linda, roomA, MARCH_4_11AM.minusHours(1), 1);          // 10:00-11:00, touching
        book(linda, roomB, MARCH_4_11AM, 1);                        // same hour, other room

        assertEquals(3, bookings.findByResource(roomA, TimeSlot.of(MARCH_4_11AM.minusHours(1), 3)).size());
    }

    @Test
    void aRefusedDoubleBookingLeavesNoBookingAndNoAuditRow() throws SQLException {
        book(nii, roomA, MARCH_4_11AM, 1);
        long bookingsBefore = count("SELECT count(*) FROM hub.booking");
        long auditBefore = count("SELECT count(*) FROM hub.audit_log");

        failsThenContinue(DoubleBookingException.class, () -> book(linda, roomA, MARCH_4_11AM, 1));

        assertEquals(bookingsBefore, count("SELECT count(*) FROM hub.booking"));
        assertEquals(auditBefore, count("SELECT count(*) FROM hub.audit_log"));
    }

    // --- audit trail --------------------------------------------------------------------------

    @Test
    void createRescheduleAndDeleteEachLeaveOneAuditRowUnderTheActor() {
        Booking saved = book(nii, roomA, MARCH_4_11AM, 1);
        bookings.reschedule(saved.id(), roomA, TimeSlot.of(MARCH_4_11AM.plusHours(1), 1));
        bookings.delete(saved.id());

        String actions = text("""
                SELECT string_agg(action || ':' || changed_by, ',' ORDER BY audit_id)
                FROM hub.audit_log WHERE table_name = 'booking' AND row_pk = ?""", String.valueOf(saved.id()));

        assertEquals("INSERT:" + TEST_ACTOR + ",UPDATE:" + TEST_ACTOR + ",DELETE:" + TEST_ACTOR, actions);
    }

    // --- access rules (trigger booking_check_access) ------------------------------------------

    @Test
    void aMemberWithNoPlanOnTheDayCannotBook() {
        LocalDateTime beforeAnyPlan = LocalDateTime.of(2024, 11, 15, 10, 0);

        BusinessRuleException e = assertThrows(BusinessRuleException.class, () -> book(nii, roomA, beforeAnyPlan, 1));

        assertEquals("booking_requires_plan", e.constraint());
    }

    @Test
    void aPlanWithoutRoomAccessCannotBookARoom() throws SQLException {
        // Every seeded plan includes desk and room access, so make a plan with neither: like a
        // virtual-office plan. Created inside this test's transaction, so it is rolled back.
        int virtual = id("""
                INSERT INTO hub.plan (code, name) VALUES (?, 'Test Virtual Office') RETURNING plan_id""", "TEST_VIRTUAL");
        Member ama = new JdbcMemberDao(connection).create(
                Member.newMember("Ama", "Mensah", "ama.virtual@test.example", null, false, LocalDate.of(2025, 3, 1)));
        execute("""
                INSERT INTO hub.member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
                SELECT ?, ?, daterange('2025-03-01', NULL), staff_id FROM hub.staff ORDER BY staff_id LIMIT 1""",
                ama.id(), virtual);

        BusinessRuleException e = assertThrows(BusinessRuleException.class, () -> book(ama.id(), roomA, MARCH_4_11AM, 1));

        assertEquals("booking_requires_feature", e.constraint());
    }

    @Test
    void aMemberWhoHasLeftCannotBookAndTheirPlanEndsOnTheLeavingDate() throws SQLException {
        LocalDate leftOn = LocalDate.of(2025, 3, 10);
        Booking beforeLeaving = book(nii, roomA, MARCH_4_11AM, 1);

        new JdbcMemberDao(connection).markLeft(nii, leftOn);

        BusinessRuleException e = failsThenContinue(BusinessRuleException.class,
                () -> book(nii, roomA, leftOn.atTime(10, 0), 1));
        assertEquals("booking_member_left", e.constraint());
        assertEquals("[2024-12-01,2025-03-10)", text("""
                SELECT valid_during::text FROM hub.member_plan
                 WHERE member_id = ? ORDER BY lower(valid_during) DESC LIMIT 1""", nii));
        assertTrue(bookings.findById(beforeLeaving.id()).isPresent(), "history before leaving is kept");
    }

    @Test
    void aMemberOrResourceThatDoesNotExistIsRefused() throws SQLException {
        BusinessRuleException e = failsThenContinue(BusinessRuleException.class, () -> book(nii, -1, MARCH_4_11AM, 1));
        assertEquals("booking_resource_fk", e.constraint());
    }

    // --- helpers (test-only SQL, also parameterised) ------------------------------------------

    private int id(String sql, Object... parameters) {
        return (int) count(sql, parameters);
    }

    private long count(String sql, Object... parameters) {
        try (PreparedStatement statement = prepare(sql, parameters);
             ResultSet rows = statement.executeQuery()) {
            if (!rows.next()) {
                throw new AssertionError("no row for: " + sql);
            }
            return rows.getLong(1);
        } catch (SQLException e) {
            throw new AssertionError(e);
        }
    }

    private String text(String sql, Object... parameters) {
        try (PreparedStatement statement = prepare(sql, parameters);
             ResultSet rows = statement.executeQuery()) {
            rows.next();
            return rows.getString(1);
        } catch (SQLException e) {
            throw new AssertionError(e);
        }
    }

    private void execute(String sql, Object... parameters) throws SQLException {
        try (PreparedStatement statement = prepare(sql, parameters)) {
            assertEquals(1, statement.executeUpdate());
        }
    }

    private PreparedStatement prepare(String sql, Object... parameters) throws SQLException {
        PreparedStatement statement = connection.prepareStatement(sql);
        for (int i = 0; i < parameters.length; i++) {
            statement.setObject(i + 1, parameters[i]);
        }
        return statement;
    }
}
