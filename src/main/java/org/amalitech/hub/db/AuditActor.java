package org.amalitech.hub.db;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.util.regex.Pattern;

/**
 * Names who is making the changes in the current transaction, for the audit trail
 * (sql/02_audit.sql).
 *
 * <p><b>The database is the real check.</b> {@code hub.current_actor()} refuses every audited change
 * whose actor is not an existing staff display name or {@code system:<job>} (A-25), whichever
 * client makes it. This class only rejects values that could never pass that check, so the mistake
 * is reported before any SQL runs.
 *
 * <p><b>What no check here can do:</b> prove that the caller really <i>is</i> the staff member it
 * names. The application has no login, so a caller could name a different, real staff member.
 * Closing that gap needs authentication, such as per-staff logins or one database role per staff
 * member, which is outside this project's scope (DESIGN.md, "Known limits").
 */
public final class AuditActor {

    /** Longer than any staff display name or job name the hub uses. */
    static final int MAX_LENGTH = 100;

    private static final String SYSTEM_PREFIX = "system:";

    /** Same shape the database accepts: {@code system:} then a job name with no whitespace. */
    private static final Pattern SYSTEM_ACTOR = Pattern.compile("system:\\S+");

    // is_local = true: the setting ends with the transaction, so it can never leak to the
    // next user of the same connection.
    private static final String SET_ACTOR_SQL = "SELECT set_config('app.user', ?, true)";

    private AuditActor() {
    }

    /**
     * Sets the actor for the connection's current transaction. Auto-commit must be off.
     *
     * @throws IllegalArgumentException if the actor can never be valid (see {@link #requireWellFormed})
     */
    public static void apply(Connection connection, String actor) throws SQLException {
        String checked = requireWellFormed(actor);
        if (connection.getAutoCommit()) {
            throw new IllegalStateException("the actor is transaction-scoped: turn auto-commit off first");
        }
        try (PreparedStatement statement = connection.prepareStatement(SET_ACTOR_SQL)) {
            statement.setString(1, checked);
            statement.execute();
        }
    }

    /**
     * Returns the actor without surrounding spaces, or refuses it if it is blank, longer than
     * {@value #MAX_LENGTH} characters, contains a control character, or is a malformed
     * {@code system:} actor. Whether a staff name really exists is left to the database.
     */
    static String requireWellFormed(String actor) {
        if (actor == null || actor.isBlank()) {
            throw new IllegalArgumentException("actor must name a staff member or system:<job>");
        }
        String stripped = actor.strip();
        if (stripped.length() > MAX_LENGTH) {
            throw new IllegalArgumentException("actor is longer than " + MAX_LENGTH + " characters");
        }
        if (stripped.chars().anyMatch(Character::isISOControl)) {
            throw new IllegalArgumentException("actor must not contain control characters");
        }
        if (stripped.startsWith(SYSTEM_PREFIX) && !SYSTEM_ACTOR.matcher(stripped).matches()) {
            throw new IllegalArgumentException("a system actor must be system:<job>, with no spaces in the job name");
        }
        return stripped;
    }
}
