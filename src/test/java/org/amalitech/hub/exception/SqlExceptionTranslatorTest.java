package org.amalitech.hub.exception;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.sql.SQLException;

import org.junit.jupiter.api.Test;
import org.postgresql.util.PSQLException;
import org.postgresql.util.ServerErrorMessage;

/** The mapping from SQLSTATE and constraint name to exception type, without a database. */
class SqlExceptionTranslatorTest {

    private final SqlExceptionTranslator translator = new SqlExceptionTranslator();

    /** A server error as the driver builds it: NUL-separated fields, each led by its type code. */
    private static PSQLException serverError(String sqlState, String constraint, String where) {
        StringBuilder fields = new StringBuilder()
                .append("SERROR\0")
                .append("C").append(sqlState).append('\0')
                .append("Mtest error\0")
                .append("DKey (lower(email))=(secret.person@example.com) already exists.\0");
        if (constraint != null) {
            fields.append("n").append(constraint).append('\0');
        }
        if (where != null) {
            fields.append("W").append(where).append('\0');
        }
        return new PSQLException(new ServerErrorMessage(fields.toString()));
    }

    @Test
    void theDoubleBookingExclusionBecomesDoubleBookingException() {
        PSQLException e = serverError("23P01", "booking_no_double_booking", null);

        DataAccessException translated = translator.translate(e);

        assertInstanceOf(DoubleBookingException.class, translated);
        assertEquals("23P01", translated.sqlState());
        assertEquals("booking_no_double_booking", translated.constraint());
        assertSame(e, translated.getCause(), "the original exception is kept as the cause");
    }

    @Test
    void anotherExclusionConstraintIsABusinessRuleNotADoubleBooking() {
        DataAccessException translated = translator.translate(serverError("23P01", "member_plan_no_overlap", null));

        assertInstanceOf(BusinessRuleException.class, translated);
        assertEquals("member_plan_no_overlap", translated.constraint());
    }

    @Test
    void theCaseInsensitiveEmailIndexBecomesDuplicateEmailException() {
        assertInstanceOf(DuplicateEmailException.class,
                translator.translate(serverError("23505", "member_email_lower_uk", null)));
    }

    @Test
    void anotherUniqueConstraintIsABusinessRule() {
        assertInstanceOf(BusinessRuleException.class,
                translator.translate(serverError("23505", "invoice_member_month_uk", null)));
    }

    @Test
    void aRestrictedDeleteBecomesReferencedRecordException() {
        assertInstanceOf(ReferencedRecordException.class,
                translator.translate(serverError("23001", "booking_member_fk", null)));
    }

    @Test
    void checkConstraintsRuleTriggersAndMissingParentsAreBusinessRules() {
        assertEquals("member_bills_company_ck",
                assertInstanceOf(BusinessRuleException.class,
                        translator.translate(serverError("23514", "member_bills_company_ck", null))).constraint());
        assertEquals("booking_requires_plan",
                assertInstanceOf(BusinessRuleException.class,
                        translator.translate(serverError("23514", "booking_requires_plan", null))).constraint());
        assertInstanceOf(BusinessRuleException.class,
                translator.translate(serverError("23503", "member_company_fk", null)));
        assertInstanceOf(BusinessRuleException.class,
                translator.translate(serverError("23502", null, null)));
    }

    @Test
    void anActorErrorFromCurrentActorBecomesMissingActorException() {
        assertInstanceOf(MissingActorException.class, translator.translate(
                serverError("42501", null, "PL/pgSQL function hub.current_actor() line 7 at RAISE")));
    }

    @Test
    void otherPermissionErrorsStayGeneric() {
        DataAccessException translated = translator.translate(
                serverError("42501", null, "PL/pgSQL function hub.audit_log_refuse_change() line 3 at RAISE"));

        assertEquals(DataAccessException.class, translated.getClass());
    }

    @Test
    void messagesNeverRepeatTheServerTextButNameTheRule() {
        String[][] cases = {
                {"23P01", "booking_no_double_booking"}, {"23P01", "member_plan_no_overlap"},
                {"23505", "member_email_lower_uk"}, {"23505", "invoice_member_month_uk"},
                {"23001", "booking_member_fk"}, {"23503", "member_company_fk"},
                {"23514", "booking_member_left"}, {"23502", null}, {"42501", null}, {"XX000", null}};
        for (String[] c : cases) {
            String message = translator.translate(serverError(c[0], c[1], null)).getMessage();

            assertFalse(message.contains("secret.person"), "no row values: " + message);
            assertFalse(message.contains("test error"), "no server message: " + message);
            boolean hasOwnWording = "booking_no_double_booking".equals(c[1]) || "member_email_lower_uk".equals(c[1]);
            if (c[1] != null && !hasOwnWording) {
                assertTrue(message.contains(c[1]), "names the rule: " + message);
            }
        }
    }

    @Test
    void aPlainSqlExceptionIsTranslatedByStateAlone() {
        assertInstanceOf(ReferencedRecordException.class,
                translator.translate(new SQLException("restricted", "23001")));
        assertEquals(DataAccessException.class,
                translator.translate(new SQLException("connection refused", "08001")).getClass());
        assertEquals(DataAccessException.class,
                translator.translate(new SQLException("no state")).getClass());
    }
}
