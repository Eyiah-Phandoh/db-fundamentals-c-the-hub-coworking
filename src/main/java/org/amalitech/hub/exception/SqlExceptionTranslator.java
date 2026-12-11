package org.amalitech.hub.exception;

import java.sql.SQLException;

import org.postgresql.util.PSQLException;
import org.postgresql.util.ServerErrorMessage;

/**
 * Turns a {@link SQLException} into the matching {@link DataAccessException}.
 *
 * <p>Decisions use the SQLSTATE and the constraint name the server reports, never the message
 * text, so they hold whatever language the server speaks. This is the only class that depends on
 * the PostgreSQL driver: it reads the constraint name from {@link PSQLException}.
 *
 * <p><b>Messages never carry the server's text.</b> A server message can include row values, e.g.
 * the email in "Key (lower(email))=(...) already exists". Each translated exception therefore gets
 * a fixed message for its kind of failure, naming only the rule that refused it. The original
 * {@link SQLException} stays attached as the cause, for logs that are allowed to see it.
 */
public class SqlExceptionTranslator {

    static final String EXCLUSION_VIOLATION = "23P01";
    static final String UNIQUE_VIOLATION = "23505";
    static final String RESTRICT_VIOLATION = "23001";
    static final String FOREIGN_KEY_VIOLATION = "23503";
    static final String CHECK_VIOLATION = "23514";
    static final String NOT_NULL_VIOLATION = "23502";
    static final String INSUFFICIENT_PRIVILEGE = "42501";

    static final String DOUBLE_BOOKING = "booking_no_double_booking";
    static final String MEMBER_EMAIL_UNIQUE = "member_email_lower_uk";
    static final String ACTOR_FUNCTION = "current_actor";

    public DataAccessException translate(SQLException e) {
        String state = e.getSQLState();
        String constraint = constraintOf(e);

        if (state == null) {
            return new DataAccessException("The database operation failed", e);
        }
        return switch (state) {
            case EXCLUSION_VIOLATION -> DOUBLE_BOOKING.equals(constraint)
                    ? new DoubleBookingException("The resource is already booked for part of that time", e, state, constraint)
                    : new BusinessRuleException(withRule("A business rule refused the change", constraint), e, state, constraint);
            case UNIQUE_VIOLATION -> MEMBER_EMAIL_UNIQUE.equals(constraint)
                    ? new DuplicateEmailException("Another member already uses that email", e, state, constraint)
                    : new BusinessRuleException(withRule("That value must be unique and is already in use", constraint), e, state, constraint);
            case RESTRICT_VIOLATION -> new ReferencedRecordException(
                    withRule("Other records still refer to this one, so it cannot be deleted", constraint), e, state, constraint);
            case FOREIGN_KEY_VIOLATION -> new BusinessRuleException(
                    withRule("The change refers to a record that does not exist", constraint), e, state, constraint);
            case CHECK_VIOLATION -> new BusinessRuleException(
                    withRule("A business rule refused the change", constraint), e, state, constraint);
            case NOT_NULL_VIOLATION -> new BusinessRuleException(
                    withRule("A required value is missing", constraint), e, state, constraint);
            case INSUFFICIENT_PRIVILEGE -> raisedByActorCheck(e)
                    ? new MissingActorException(
                            "The change was refused: no valid audit actor (a staff name or system:<job>) for this transaction",
                            e, state, constraint)
                    : new DataAccessException("The database refused the operation", e, state, constraint);
            default -> new DataAccessException("The database operation failed (SQLSTATE " + state + ")", e, state, constraint);
        };
    }

    /** The message, followed by the rule's name in brackets when the database named one. */
    private static String withRule(String message, String constraint) {
        return constraint == null ? message : message + " (" + constraint + ")";
    }

    /** The violated constraint's name, as the server reported it; null if none. */
    static String constraintOf(SQLException e) {
        ServerErrorMessage server = serverMessage(e);
        return server == null ? null : server.getConstraint();
    }

    /** True when the error was raised inside hub.current_actor() (the audit actor check). */
    private static boolean raisedByActorCheck(SQLException e) {
        ServerErrorMessage server = serverMessage(e);
        String where = server == null ? null : server.getWhere();
        return where != null && where.contains(ACTOR_FUNCTION);
    }

    private static ServerErrorMessage serverMessage(SQLException e) {
        return (e instanceof PSQLException psql) ? psql.getServerErrorMessage() : null;
    }
}
