package org.amalitech.hub;

import java.sql.Array;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

import org.amalitech.hub.booking.Booking;
import org.amalitech.hub.booking.BookingDao;
import org.amalitech.hub.booking.JdbcBookingDao;
import org.amalitech.hub.booking.TimeSlot;
import org.amalitech.hub.config.DatabaseConfig;
import org.amalitech.hub.db.DriverManagerConnectionFactory;
import org.amalitech.hub.db.TransactionRunner;
import org.amalitech.hub.db.TransactionWork;
import org.amalitech.hub.exception.BusinessRuleException;
import org.amalitech.hub.exception.DataAccessException;
import org.amalitech.hub.exception.DoubleBookingException;
import org.amalitech.hub.exception.DuplicateEmailException;
import org.amalitech.hub.exception.ReferencedRecordException;
import org.amalitech.hub.member.JdbcMemberDao;
import org.amalitech.hub.member.Member;
import org.amalitech.hub.member.MemberDao;

/**
 * A walkthrough of the data-access layer against the seeded hub_coworking database.
 *
 * <p>Each step is its own committed transaction, run by {@link TransactionRunner} as the staff
 * member "Manager", so every booking change appears in the audit log under that name. At the end
 * the demo removes everything it created, so it can be run again; the audit log keeps the record.
 *
 * <p>Run from the repository root, after {@code sql/build.sql}:
 * <pre>mvn compile exec:java</pre>
 */
public final class HubDemo {

    private static final String ACTOR = "Manager";
    private static final String DEMO_EMAIL = "ama.demo@hub.example";
    private static final LocalDate PLAN_FROM = LocalDate.of(2025, 3, 1);
    private static final LocalDateTime MARCH_4 = LocalDateTime.of(2025, 3, 4, 0, 0);
    private static final LocalDate LEFT_ON = LocalDate.of(2025, 3, 31);

    private final TransactionRunner transactions;
    private final List<Integer> demoBookingIds = new ArrayList<>();
    private int section;

    private HubDemo(TransactionRunner transactions) {
        this.transactions = transactions;
    }

    public static void main(String[] args) {
        DatabaseConfig config;
        try {
            config = DatabaseConfig.load();
        } catch (IllegalStateException e) {
            System.err.println(e.getMessage());
            System.err.println("Copy db.example.properties to db.local.properties and set the password.");
            System.exit(1);
            return;
        }
        System.out.println("The Hub Coworking: data-access demo (" + config.url() + ", acting as " + ACTOR + ")");
        try {
            new HubDemo(new TransactionRunner(new DriverManagerConnectionFactory(config))).run();
        } catch (DataAccessException e) {
            System.err.println("Demo stopped by a database error: " + describe(e));
            System.err.println("Is PostgreSQL running, and has sql/build.sql been run?");
            System.exit(1);
        }
    }

    private void run() {
        removeLeftoversOfAnEarlierRun();
        listMembers();
        Member ama = createMemberWithPlan();
        refuseDuplicateEmail();
        Booking booking = bookRoomA(ama);
        refuseDoubleBookings(ama);
        reschedule(booking);
        deletionRule(ama);
        cleanUpAndShowAuditTrail(ama);
        System.out.println();
        System.out.println("Demo complete.");
    }

    // --- the steps ----------------------------------------------------------------------------

    private void removeLeftoversOfAnEarlierRun() {
        heading("Tidy up anything left by an earlier, interrupted run");
        int removed = inTransaction(connection -> {
            MemberDao members = new JdbcMemberDao(connection);
            Optional<Member> leftover = members.findByEmail(DEMO_EMAIL);
            if (leftover.isEmpty()) {
                return 0;
            }
            removeMember(connection, leftover.get());
            return 1;
        });
        say(removed == 0 ? "Nothing to tidy." : "Removed the demo member from an earlier run.");
    }

    private void listMembers() {
        heading("Members in the hub (MemberDao.findAll)");
        List<Member> all = inTransaction(connection -> new JdbcMemberDao(connection).findAll());
        for (Member member : all) {
            say(String.format("#%-3d %-14s %-26s %s", member.id(), member.displayName(), member.email(), member.status()));
        }
    }

    private Member createMemberWithPlan() {
        heading("Create a member and give her a FLEX plan, in one transaction");
        Member ama = inTransaction(connection -> {
            Member saved = new JdbcMemberDao(connection).create(
                    Member.newMember("Ama", "Mensah", DEMO_EMAIL, null, false, PLAN_FROM));
            startPlan(connection, saved.id(), "FLEX", PLAN_FROM);  // setup: plans have no DAO in this lab
            return saved;
        });
        say("Created #" + ama.id() + " " + ama.displayName() + " <" + ama.email() + ">, FLEX from " + PLAN_FROM);

        String lookup = "AMA.Demo@HUB.example";
        Member found = inTransaction(connection -> new JdbcMemberDao(connection).findByEmail(lookup)).orElseThrow();
        say("findByEmail(\"" + lookup + "\") found #" + found.id() + " " + found.displayName() + " (case ignored)");
        return ama;
    }

    private void refuseDuplicateEmail() {
        heading("A second member with the same email, in another case");
        expectRefusal(DuplicateEmailException.class, connection -> new JdbcMemberDao(connection).create(
                Member.newMember("Ama", "Copy", "AMA.Demo@Hub.Example", null, false, PLAN_FROM)));
    }

    private Booking bookRoomA(Member ama) {
        heading("Ama books Room A, 11:00-13:00 on 4 March 2025");
        Booking booking = inTransaction(connection -> new JdbcBookingDao(connection).create(
                Booking.newBooking(ama.id(), resourceId(connection, "Room A"), TimeSlot.of(MARCH_4.withHour(11), 2))));
        demoBookingIds.add(booking.id());
        say("Booked #" + booking.id() + " " + booking.slot());
        printSchedule("Room A");
        return booking;
    }

    private void refuseDoubleBookings(Member ama) {
        heading("Nobody can book Room A while Ama has it");
        int nii = inTransaction(connection ->
                new JdbcMemberDao(connection).findByEmail("nii@armahdigital.com").orElseThrow().id());

        say("Nii tries the same slot, 11:00-13:00:");
        expectRefusal(DoubleBookingException.class, connection -> new JdbcBookingDao(connection).create(
                Booking.newBooking(nii, resourceId(connection, "Room A"), TimeSlot.of(MARCH_4.withHour(11), 2))));

        say("Nii tries 12:00-14:00, which overlaps by one hour:");
        expectRefusal(DoubleBookingException.class, connection -> new JdbcBookingDao(connection).create(
                Booking.newBooking(nii, resourceId(connection, "Room A"), TimeSlot.of(MARCH_4.withHour(12), 2))));

        say("Ama books 13:00-14:00, which touches hers but does not overlap:");
        Booking touching = inTransaction(connection -> new JdbcBookingDao(connection).create(
                Booking.newBooking(ama.id(), resourceId(connection, "Room A"), TimeSlot.of(MARCH_4.withHour(13), 1))));
        demoBookingIds.add(touching.id());
        say("ACCEPTED: booked #" + touching.id() + " " + touching.slot());
        printSchedule("Room A");
    }

    private void reschedule(Booking booking) {
        heading("Ama moves booking #" + booking.id() + " to Room B, 14:00-15:00");
        Booking moved = inTransaction(connection -> new JdbcBookingDao(connection).reschedule(
                booking.id(), resourceId(connection, "Room B"), TimeSlot.of(MARCH_4.withHour(14), 1)));
        say("Now #" + moved.id() + " " + moved.slot() + " in Room B");
        printSchedule("Room A");
        printSchedule("Room B");
    }

    private void deletionRule(Member ama) {
        heading("Members with history cannot be deleted; they leave instead");
        say("Delete Ama, who has bookings and a plan:");
        expectRefusal(ReferencedRecordException.class, connection -> {
            new JdbcMemberDao(connection).delete(ama.id());
            return null;
        });
        Member left = inTransaction(connection -> new JdbcMemberDao(connection).markLeft(ama.id(), LEFT_ON));
        say("markLeft: #" + left.id() + " is now " + left.status() + " (first day gone: " + left.leftOn()
                + "), history kept, plan period closed on that date");
        say("Book Room A for Ama on her first day gone:");
        expectRefusal(BusinessRuleException.class, connection -> new JdbcBookingDao(connection).create(
                Booking.newBooking(ama.id(), resourceId(connection, "Room A"),
                        TimeSlot.of(LEFT_ON.atTime(10, 0), 1))));
    }

    private void cleanUpAndShowAuditTrail(Member ama) {
        heading("Clean up the demo, then show the audit trail of its bookings");
        inTransaction(connection -> {
            removeMember(connection, ama);
            return null;
        });
        say("Cancelled the demo bookings and removed Ama, so the demo can run again.");
        say("The audit log is append-only, so it keeps the full story:");
        inTransaction(connection -> {
            printAuditTrail(connection);
            return null;
        });
    }

    // --- helpers ------------------------------------------------------------------------------

    private <T> T inTransaction(TransactionWork<T> work) {
        return transactions.inTransaction(ACTOR, work);
    }

    /** Runs work that the database must refuse, and shows the refusal. */
    private void expectRefusal(Class<? extends DataAccessException> expected, TransactionWork<?> work) {
        try {
            inTransaction(work);
        } catch (DataAccessException e) {
            if (!expected.isInstance(e)) {
                throw e;
            }
            say("REFUSED: " + describe(e));
            return;
        }
        throw new IllegalStateException("expected " + expected.getSimpleName() + ", but the change was accepted");
    }

    /** Cancels the member's bookings, ends their plan history, then deletes them. */
    private static void removeMember(Connection connection, Member member) throws SQLException {
        BookingDao bookings = new JdbcBookingDao(connection);
        for (Booking booking : bookings.findByMember(member.id())) {
            bookings.delete(booking.id());
        }
        try (PreparedStatement statement = connection.prepareStatement(
                "DELETE FROM hub.member_plan WHERE member_id = ?")) {
            statement.setInt(1, member.id());
            statement.executeUpdate();
        }
        new JdbcMemberDao(connection).delete(member.id());
    }

    private static void startPlan(Connection connection, int memberId, String planCode, LocalDate from) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement("""
                INSERT INTO hub.member_plan (member_id, plan_id, valid_during, recorded_by_staff_id)
                SELECT ?, p.plan_id, daterange(?, NULL), s.staff_id
                FROM hub.plan p, hub.staff s
                WHERE p.code = ? AND s.display_name = ?""")) {
            statement.setInt(1, memberId);
            statement.setObject(2, from);
            statement.setString(3, planCode);
            statement.setString(4, ACTOR);
            if (statement.executeUpdate() != 1) {
                throw new IllegalStateException("plan " + planCode + " or staff " + ACTOR + " not found");
            }
        }
    }

    private static int resourceId(Connection connection, String name) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT resource_id FROM hub.resource WHERE name = ?")) {
            statement.setString(1, name);
            try (ResultSet rows = statement.executeQuery()) {
                if (!rows.next()) {
                    throw new IllegalStateException("resource not found: " + name);
                }
                return rows.getInt(1);
            }
        }
    }

    private void printSchedule(String resource) {
        List<Booking> schedule = inTransaction(connection -> new JdbcBookingDao(connection)
                .findByResource(resourceId(connection, resource), TimeSlot.of(MARCH_4, 24)));
        StringBuilder line = new StringBuilder(resource + " on 4 March:");
        if (schedule.isEmpty()) {
            line.append(" free all day");
        }
        for (Booking booking : schedule) {
            line.append(String.format(" %02d:00-%02d:00 (#%d)",
                    booking.slot().start().getHour(), booking.slot().end().getHour(), booking.id()));
        }
        say(line.toString());
    }

    private void printAuditTrail(Connection connection) throws SQLException {
        Array ids = connection.createArrayOf("text",
                demoBookingIds.stream().map(String::valueOf).toArray());
        try (PreparedStatement statement = connection.prepareStatement("""
                SELECT row_pk, action, changed_by,
                       old_row ->> 'booked_during' AS before, new_row ->> 'booked_during' AS after
                FROM hub.audit_log
                WHERE table_name = 'booking' AND row_pk = ANY (?)
                ORDER BY audit_id""")) {
            statement.setArray(1, ids);
            try (ResultSet rows = statement.executeQuery()) {
                while (rows.next()) {
                    say(String.format("booking #%-3s %-6s by %-8s %s -> %s",
                            rows.getString("row_pk"), rows.getString("action"), rows.getString("changed_by"),
                            orDash(rows.getString("before")), orDash(rows.getString("after"))));
                }
            }
        } finally {
            ids.free();
        }
    }

    private static String orDash(String value) {
        return value == null ? "-" : value;
    }

    private static String describe(DataAccessException e) {
        String rule = e.constraint() == null ? "" : " (" + e.constraint() + ")";
        return e.getClass().getSimpleName() + rule + ": " + e.getMessage().lines().findFirst().orElse("");
    }

    private void heading(String title) {
        System.out.println();
        System.out.println(section + ". " + title);
        section++;
    }

    private static void say(String line) {
        System.out.println("   " + line);
    }
}
