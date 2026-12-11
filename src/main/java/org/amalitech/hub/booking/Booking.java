package org.amalitech.hub.booking;

import java.time.LocalDateTime;
import java.util.Objects;

/**
 * A member's booking of one resource (a room or desk) for a time slot (table hub.booking).
 *
 * <p>Immutable. {@code id} and {@code createdAt} are null until the booking is saved; the database
 * assigns both.
 */
public record Booking(Integer id, int memberId, int resourceId, TimeSlot slot, LocalDateTime createdAt) {

    public Booking {
        Objects.requireNonNull(slot, "slot");
    }

    /** A booking that has not been saved yet. */
    public static Booking newBooking(int memberId, int resourceId, TimeSlot slot) {
        return new Booking(null, memberId, resourceId, slot, null);
    }
}
