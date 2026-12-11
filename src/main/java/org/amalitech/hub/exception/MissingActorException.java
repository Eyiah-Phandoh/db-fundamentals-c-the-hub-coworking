package org.amalitech.hub.exception;

/** An audited change was attempted without a valid actor in app.user (SQLSTATE 42501 from hub.current_actor()). */
public class MissingActorException extends DataAccessException {

    private static final long serialVersionUID = 1L;

    public MissingActorException(String message, Throwable cause, String sqlState, String constraint) {
        super(message, cause, sqlState, constraint);
    }
}
