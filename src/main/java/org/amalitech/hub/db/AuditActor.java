package org.amalitech.hub.db;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/**
 * Names who is making the changes in the current transaction, for the audit trail
 * (sql/02_audit.sql). The database refuses audited changes without a valid actor: a staff display
 * name or {@code system:<job>}.
 */
public final class AuditActor {

    // is_local = true: the setting ends with the transaction, so it can never leak to the
    // next user of the same connection.
    private static final String SET_ACTOR_SQL = "SELECT set_config('app.user', ?, true)";

    private AuditActor() {
    }

    /** Sets the actor for the connection's current transaction. Auto-commit must be off. */
    public static void apply(Connection connection, String actor) throws SQLException {
        if (actor == null || actor.isBlank()) {
            throw new IllegalArgumentException("actor must name a staff member or system:<job>");
        }
        if (connection.getAutoCommit()) {
            throw new IllegalStateException("the actor is transaction-scoped: turn auto-commit off first");
        }
        try (PreparedStatement statement = connection.prepareStatement(SET_ACTOR_SQL)) {
            statement.setString(1, actor.strip());
            statement.execute();
        }
    }
}
