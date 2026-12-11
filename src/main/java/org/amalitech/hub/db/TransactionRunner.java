package org.amalitech.hub.db;

import java.sql.Connection;
import java.sql.SQLException;
import java.util.Objects;

import org.amalitech.hub.exception.SqlExceptionTranslator;

/**
 * Runs a unit of work in one database transaction.
 *
 * <p>For each call: open a connection, turn auto-commit off, name the audit actor, run the work,
 * then commit; on any failure roll back and rethrow. The connection is always closed. Every DAO
 * used inside the work shares this connection, so their changes succeed or fail together.
 *
 * <pre>{@code
 * Member saved = transactions.inTransaction("Manager",
 *         connection -> new JdbcMemberDao(connection).create(member));
 * }</pre>
 */
public final class TransactionRunner {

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
            connection.setAutoCommit(false);
            try {
                AuditActor.apply(connection, actor);
                T result = work.execute(connection);
                connection.commit();
                return result;
            } catch (SQLException e) {
                rollback(connection, e);
                throw translator.translate(e);
            } catch (RuntimeException | Error e) {
                rollback(connection, e);
                throw e;
            }
        } catch (SQLException e) {
            // Opening, configuring or closing the connection failed.
            throw translator.translate(e);
        }
    }

    private static void rollback(Connection connection, Throwable cause) {
        try {
            connection.rollback();
        } catch (SQLException rollbackFailure) {
            cause.addSuppressed(rollbackFailure);
        }
    }
}
