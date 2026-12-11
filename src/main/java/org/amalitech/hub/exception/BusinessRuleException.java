package org.amalitech.hub.exception;

/** A business rule refused the change: a CHECK constraint, a rule trigger (e.g. booking_requires_plan), a missing referenced row or another conflict. {@link #constraint()} names the rule. */
public class BusinessRuleException extends DataAccessException {

    private static final long serialVersionUID = 1L;

    public BusinessRuleException(String message, Throwable cause, String sqlState, String constraint) {
        super(message, cause, sqlState, constraint);
    }
}
