package org.amalitech.hub.booking;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

import org.amalitech.hub.exception.RecordNotFoundException;
import org.amalitech.hub.exception.SqlExceptionTranslator;

/**
 * {@link BookingDao} over plain JDBC.
 *
 * <p>The tsrange column never crosses into Java as text: a {@link TimeSlot} is sent as two
 * timestamp parameters to {@code tsrange(?, ?, '[)')} and read back with {@code lower()} and
 * {@code upper()}. Double bookings are not checked here: the exclusion constraint
 * booking_no_double_booking is the single guard, and its error is translated to
 * {@link org.amalitech.hub.exception.DoubleBookingException}. A check-then-insert in Java could
 * race with another booking; the constraint cannot.
 *
 * <p>Like {@link org.amalitech.hub.member.JdbcMemberDao}, it uses the connection it is given,
 * never commits or closes it, and binds every value as a {@code ?} parameter.
 */
public final class JdbcBookingDao implements BookingDao {

    private static final String SLOT = "tsrange(?::timestamp, ?::timestamp, '[)')";

    private static final String COLUMNS = """
            booking_id, member_id, resource_id,
            lower(booked_during) AS slot_start, upper(booked_during) AS slot_end, created_at""";

    private static final String INSERT_SQL =
            "INSERT INTO hub.booking (member_id, resource_id, booked_during) VALUES (?, ?, " + SLOT + ")"
                    + " RETURNING booking_id, created_at";

    private static final String FIND_BY_ID_SQL =
            "SELECT " + COLUMNS + " FROM hub.booking WHERE booking_id = ?";

    private static final String FIND_ALL_SQL =
            "SELECT " + COLUMNS + " FROM hub.booking ORDER BY lower(booked_during), booking_id";

    private static final String FIND_BY_MEMBER_SQL =
            "SELECT " + COLUMNS + " FROM hub.booking WHERE member_id = ? ORDER BY lower(booked_during), booking_id";

    // && is answered by the GiST index behind booking_no_double_booking (resource_id, booked_during).
    private static final String FIND_BY_RESOURCE_SQL =
            "SELECT " + COLUMNS + " FROM hub.booking WHERE resource_id = ? AND booked_during && " + SLOT
                    + " ORDER BY lower(booked_during), booking_id";

    private static final String RESCHEDULE_SQL =
            "UPDATE hub.booking SET resource_id = ?, booked_during = " + SLOT + " WHERE booking_id = ?"
                    + " RETURNING " + COLUMNS;

    private static final String DELETE_SQL = "DELETE FROM hub.booking WHERE booking_id = ?";

    private final Connection connection;
    private final SqlExceptionTranslator translator;

    public JdbcBookingDao(Connection connection) {
        this(connection, new SqlExceptionTranslator());
    }

    public JdbcBookingDao(Connection connection, SqlExceptionTranslator translator) {
        this.connection = Objects.requireNonNull(connection, "connection");
        this.translator = Objects.requireNonNull(translator, "translator");
    }

    @Override
    public Booking create(Booking booking) {
        Objects.requireNonNull(booking, "booking");
        if (booking.id() != null) {
            throw new IllegalArgumentException("a new booking must not have an id yet: " + booking.id());
        }
        try (PreparedStatement statement = connection.prepareStatement(INSERT_SQL)) {
            statement.setInt(1, booking.memberId());
            statement.setInt(2, booking.resourceId());
            bindSlot(statement, 3, booking.slot());
            try (ResultSet keys = statement.executeQuery()) {
                keys.next();
                return new Booking(keys.getInt("booking_id"), booking.memberId(), booking.resourceId(),
                        booking.slot(), keys.getObject("created_at", LocalDateTime.class));
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    @Override
    public Optional<Booking> findById(int id) {
        List<Booking> found = query(FIND_BY_ID_SQL, statement -> statement.setInt(1, id));
        return found.stream().findFirst();
    }

    @Override
    public List<Booking> findAll() {
        return query(FIND_ALL_SQL, statement -> { });
    }

    @Override
    public List<Booking> findByMember(int memberId) {
        return query(FIND_BY_MEMBER_SQL, statement -> statement.setInt(1, memberId));
    }

    @Override
    public List<Booking> findByResource(int resourceId, TimeSlot window) {
        Objects.requireNonNull(window, "window");
        if (window.hours() > MAX_RESOURCE_WINDOW_DAYS * 24L) {
            throw new IllegalArgumentException("a schedule window may be at most " + MAX_RESOURCE_WINDOW_DAYS
                    + " days; this one is " + window.hours() + " hours");
        }
        return query(FIND_BY_RESOURCE_SQL, statement -> {
            statement.setInt(1, resourceId);
            bindSlot(statement, 2, window);
        });
    }

    @Override
    public Booking reschedule(int id, int resourceId, TimeSlot slot) {
        Objects.requireNonNull(slot, "slot");
        try (PreparedStatement statement = connection.prepareStatement(RESCHEDULE_SQL)) {
            statement.setInt(1, resourceId);
            bindSlot(statement, 2, slot);
            statement.setInt(4, id);
            try (ResultSet rows = statement.executeQuery()) {
                if (!rows.next()) {
                    throw new RecordNotFoundException("Booking", id);
                }
                return map(rows);
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    @Override
    public void delete(int id) {
        try (PreparedStatement statement = connection.prepareStatement(DELETE_SQL)) {
            statement.setInt(1, id);
            if (statement.executeUpdate() == 0) {
                throw new RecordNotFoundException("Booking", id);
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    // --- helpers ------------------------------------------------------------------------------

    @FunctionalInterface
    private interface Binder {
        void bind(PreparedStatement statement) throws SQLException;
    }

    private List<Booking> query(String sql, Binder binder) {
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            binder.bind(statement);
            try (ResultSet rows = statement.executeQuery()) {
                List<Booking> bookings = new ArrayList<>();
                while (rows.next()) {
                    bookings.add(map(rows));
                }
                return List.copyOf(bookings);
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    /** Binds a slot's start and end to two consecutive parameters, from {@code index}. */
    private static void bindSlot(PreparedStatement statement, int index, TimeSlot slot) throws SQLException {
        statement.setObject(index, slot.start());
        statement.setObject(index + 1, slot.end());
    }

    private static Booking map(ResultSet row) throws SQLException {
        return new Booking(
                row.getInt("booking_id"),
                row.getInt("member_id"),
                row.getInt("resource_id"),
                new TimeSlot(row.getObject("slot_start", LocalDateTime.class),
                        row.getObject("slot_end", LocalDateTime.class)),
                row.getObject("created_at", LocalDateTime.class));
    }
}
