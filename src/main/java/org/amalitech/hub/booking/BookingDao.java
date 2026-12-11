package org.amalitech.hub.booking;

import java.util.List;
import java.util.Optional;

/**
 * Create, read, reschedule and cancel bookings. Every change is checked by the database (no
 * double booking, the member's plan must give access) and recorded in the audit log under the
 * transaction's actor. Failures are unchecked
 * {@link org.amalitech.hub.exception.DataAccessException}s.
 */
public interface BookingDao {

    /**
     * Saves a new booking.
     *
     * @return the booking with its generated id and creation time
     * @throws org.amalitech.hub.exception.DoubleBookingException if the resource is already booked for any part of the slot
     * @throws org.amalitech.hub.exception.BusinessRuleException if the member's plan on that day does not give access
     *         ({@code booking_requires_plan}, {@code booking_requires_feature}) or the member or resource does not exist
     */
    Booking create(Booking booking);

    Optional<Booking> findById(int id);

    /** Every booking, earliest first. */
    List<Booking> findAll();

    /** A member's bookings, earliest first. */
    List<Booking> findByMember(int memberId);

    /** A resource's bookings that overlap the window, earliest first: its schedule for that period. */
    List<Booking> findByResource(int resourceId, TimeSlot window);

    /**
     * Moves a booking to another slot and/or resource. The member stays the same. The new slot is
     * checked exactly as a new booking would be.
     *
     * @return the booking as stored after the move
     * @throws org.amalitech.hub.exception.DoubleBookingException if the new slot is taken
     * @throws org.amalitech.hub.exception.RecordNotFoundException if no booking has that id
     */
    Booking reschedule(int id, int resourceId, TimeSlot slot);

    /**
     * Cancels (deletes) a booking. The audit log keeps a copy of the deleted row.
     *
     * @throws org.amalitech.hub.exception.RecordNotFoundException if no booking has that id
     */
    void delete(int id);
}
