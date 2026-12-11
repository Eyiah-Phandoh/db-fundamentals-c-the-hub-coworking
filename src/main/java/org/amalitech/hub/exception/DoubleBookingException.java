package org.amalitech.hub.exception;

/** The resource is already booked for part of the requested time (booking_no_double_booking, SQLSTATE 23P01). */
public class DoubleBookingException extends DataAccessException {

    private static final long serialVersionUID = 1L;

    public DoubleBookingException(String message, Throwable cause, String sqlState, String constraint) {
        super(message, cause, sqlState, constraint);
    }
}
