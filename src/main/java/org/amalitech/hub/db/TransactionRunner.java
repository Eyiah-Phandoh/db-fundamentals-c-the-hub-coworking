package org.amalitech.hub.db;

import java.lang.System.Logger;
import java.lang.System.Logger.Level;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.Objects;

import org.amalitech.hub.exception.SqlExceptionTranslator;

/**
 * Runs a unit of work in one database transaction.
 *
 * <p>For each call: open a connection, turn auto-commit off, name the audit actor, run the work,
 * then commit; if naming the actor, the work or the commit fails, roll back and rethrow. The
 * connection is always closed. Every DAO used inside the work shares this connection, so their
 * changes succeed or fail together.
 *
 * <p>One edge case: if closing the connection fails <i>after</i> a successful commit, the caller
 * gets an exception although the work is committed.
 *
 * <pre>{@code
 * Member saved = transactions.inTransaction("Manager",
 *         connection -> new JdbcMemberDao(connection).create(member));
 * }</pre>
 */
public final class TransactionRunner {

    private static final Logger LOG = System.getLogger(TransactionRunner.class.getName());

    private final ConnectionFactory connections;
    private final SqlExceptionTranslator translator;

    public TransactionRunner(ConnectionFactory connections) {
        this(connections, new SqlExceptionTranslator());
    }

    public TransactionRunner(ConnectionFactory connections, SqlExceptionTranslator translator) {
        this.connections = Objects.requireNonNull(connections, "connections");
        this.translator = Objects.requireNonNull(translator, "translator");
    }

    /**
     * @param actor staff display name or {@code system:<job>}, recorded in the audit log
     * @throws org.amalitech.hub.exception.DataAccessException if the database refuses the work
     */
    public <T> T inTransaction(String actor, TransactionWork<T> work) {
        Objects.requireNonNull(work, "work");
        try (Connection connection = connections.open()) {
            // Deliberately outside the rollback block: if this fails, no transaction has started,
            // so there is nothing to roll back (and rollback() on an auto-commit connection would
            // itself throw). try-with-resources still closes the connection.
            connection.setAutoCommit(false);
            try {
                AuditActor.apply(connection, actor);
                T result = work.execute(connection);
                connection.commit();
                return result;
            } catch (SQLException e) {
                // Naming the actor, the work or the commit failed: roll back, then rethrow.
                rollback(connection, e);
                throw translator.translate(e);
            } catch (RuntimeException | Error e) {
                // Same, for unchecked failures (e.g. a malformed actor, a DAO's own exception).
                rollback(connection, e);
                throw e;
            }
        } catch (SQLException e) {
            // Opening the connection, turning auto-commit off, or closing it failed. A close
            // failure after a successful commit lands here too: the work IS committed, even
            // though the caller gets an exception.
            throw translator.translate(e);
        }
    }

    /**
     * Rolls back after {@code cause}. If the rollback itself fails, the connection is probably
     * broken: the failure is logged at WARNING (SQLSTATE and type only, never the server's text,
     * which can hold row values) and attached to {@code cause}, which the caller still receives.
     */
    private static void rollback(Connection connection, Throwable cause) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            LOG.log(Level.WARNING, "Rollback failed after {0}; the connection may be broken (SQLSTATE {1}, {2})",
                    cause.getClass().getSimpleName(), rollbackFailure.getSQLState(),
                    rollbackFailure.getClass().getSimpleName());
            cause.addSuppressed(rollbackFailure);
        }
    }
}
