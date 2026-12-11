package org.amalitech.hub.exception;

/** Another member already uses this email, compared case-insensitively (member_email_lower_uk, SQLSTATE 23505). */
public class DuplicateEmailException extends DataAccessException {

    private static final long serialVersionUID = 1L;

    public DuplicateEmailException(String message, Throwable cause, String sqlState, String constraint) {
        super(message, cause, sqlState, constraint);
    }
}
