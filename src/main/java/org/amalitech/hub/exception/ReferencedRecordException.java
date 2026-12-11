package org.amalitech.hub.exception;

/** The row cannot be deleted because other rows still refer to it, e.g. a member with bookings, plans or invoices (ON DELETE RESTRICT, SQLSTATE 23001). */
public class ReferencedRecordException extends DataAccessException {

    private static final long serialVersionUID = 1L;

    public ReferencedRecordException(String message, Throwable cause, String sqlState, String constraint) {
        super(message, cause, sqlState, constraint);
    }
}
