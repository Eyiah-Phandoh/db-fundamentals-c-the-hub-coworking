package org.amalitech.hub.exception;

/**
 * Base of every data-access failure. Unchecked: most callers cannot recover from a database
 * error, and those that can catch the specific subclass. The original {@link java.sql.SQLException}
 * is always kept as the cause.
 */
public class DataAccessException extends RuntimeException {

    private static final long serialVersionUID = 1L;

    private final String sqlState;
    private final String constraint;

    public DataAccessException(String message, Throwable cause) {
        this(message, cause, null, null);
    }

    public DataAccessException(String message, Throwable cause, String sqlState, String constraint) {
        super(message, cause);
        this.sqlState = sqlState;
        this.constraint = constraint;
    }

    /** The PostgreSQL SQLSTATE, or null when the failure did not come from the database. */
    public String sqlState() {
        return sqlState;
    }

    /** The violated constraint or business rule, or null when the database named none. */
    public String constraint() {
        return constraint;
    }
}
