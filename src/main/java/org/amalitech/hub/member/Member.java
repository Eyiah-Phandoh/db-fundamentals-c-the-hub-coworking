package org.amalitech.hub.member;

import java.time.LocalDate;
import java.util.Locale;
import java.util.Objects;
import java.util.regex.Pattern;

/**
 * A member of the hub (table hub.member).
 *
 * <p>Immutable. {@code id} is null until the member has been created; {@link MemberDao#create}
 * returns a copy carrying the generated id. The constructor checks the same rules as the table's
 * CHECK constraints, so an invalid member is refused before it reaches the database; the database
 * still enforces them for every other client.
 *
 * @param companyId      the member's company, or null for an independent member
 * @param billsToCompany true when the member's invoices go to their company (needs a company)
 * @param status         derived by the database from leftOn and never written by the DAO; the
 *                       constructor keeps the two consistent
 * @param leftOn         the first day the member is no longer a member; set exactly when status
 *                       is LEFT
 */
public record Member(
        Integer id,
        String firstName,
        String lastName,
        String email,
        Integer companyId,
        boolean billsToCompany,
        MemberStatus status,
        LocalDate joinedOn,
        LocalDate leftOn) {

    /** Same shape as member_email_format_ck: something@something.something, no spaces. */
    private static final Pattern EMAIL_FORMAT = Pattern.compile("[^@\\s]+@[^@\\s]+\\.[^@\\s]+");

    public Member {
        firstName = requireText(firstName, "firstName");
        lastName = lastName == null ? null : requireText(lastName, "lastName");
        email = normaliseEmail(email);
        Objects.requireNonNull(status, "status");
        Objects.requireNonNull(joinedOn, "joinedOn");
        if (billsToCompany && companyId == null) {
            throw new IllegalArgumentException("a member billed to a company needs a company");
        }
        if ((status == MemberStatus.LEFT) != (leftOn != null)) {
            throw new IllegalArgumentException("leftOn must be set exactly when status is LEFT");
        }
        if (leftOn != null && leftOn.isBefore(joinedOn)) {
            throw new IllegalArgumentException("leftOn cannot be before joinedOn");
        }
    }

    /** A new, active member who has not been saved yet. */
    public static Member newMember(String firstName, String lastName, String email,
                                   Integer companyId, boolean billsToCompany, LocalDate joinedOn) {
        return new Member(null, firstName, lastName, email, companyId, billsToCompany,
                MemberStatus.ACTIVE, joinedOn, null);
    }

    public Member withId(int newId) {
        return new Member(newId, firstName, lastName, email, companyId, billsToCompany, status, joinedOn, leftOn);
    }

    public Member withEmail(String newEmail) {
        return new Member(id, firstName, lastName, newEmail, companyId, billsToCompany, status, joinedOn, leftOn);
    }

    public Member withCompany(Integer newCompanyId, boolean newBillsToCompany) {
        return new Member(id, firstName, lastName, email, newCompanyId, newBillsToCompany, status, joinedOn, leftOn);
    }

    /** First and last name, or the first name alone when there is no last name (A-05). */
    public String displayName() {
        return lastName == null ? firstName : firstName + " " + lastName;
    }

    private static String requireText(String value, String field) {
        if (value == null || value.isBlank()) {
            throw new IllegalArgumentException(field + " must not be blank");
        }
        return value.strip();
    }

    /** Emails are stored trimmed and lower-cased, as the seed stores them, so lookups ignore case. */
    private static String normaliseEmail(String email) {
        String value = requireText(email, "email").toLowerCase(Locale.ROOT);
        if (!EMAIL_FORMAT.matcher(value).matches()) {
            throw new IllegalArgumentException("email is not a valid address: " + value);
        }
        return value;
    }
}
