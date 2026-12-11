package org.amalitech.hub.db;

import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Savepoint;

import org.amalitech.hub.config.DatabaseConfig;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;

/**
 * Base for integration tests against the seeded hub_coworking database (build it first with
 * sql/build.sql; settings come from db.local.properties or HUB_DB_* variables).
 *
 * <p>Each test gets one connection in an open transaction, with the audit actor set, and the
 * transaction is always ROLLED BACK afterwards. Nothing a test does is ever committed, audit rows
 * included. (Identity sequences still advance: PostgreSQL never rolls those back.)
 */
public abstract class RolledBackDatabaseTest {

    protected static final String TEST_ACTOR = "system:java-tests";

    protected Connection connection;

    protected static ConnectionFactory connectionFactory() {
        return new DriverManagerConnectionFactory(DatabaseConfig.load());
    }

    @BeforeEach
    void openTransaction() throws SQLException {
        connection = connectionFactory().open();
        connection.setAutoCommit(false);
        AuditActor.apply(connection, TEST_ACTOR);
    }

    @AfterEach
    void rollBackTransaction() throws SQLException {
        if (connection != null) {
            try {
                connection.rollback();
            } finally {
                connection.close();
            }
        }
    }

    /**
     * Runs something expected to fail and recovers the transaction afterwards. After an error,
     * PostgreSQL refuses further statements in the transaction until it is rolled back, so the
     * failing call runs after a savepoint that is then rolled back to.
     */
    protected <X extends Throwable> X failsThenContinue(Class<X> expected, ThrowingAction action) throws SQLException {
        Savepoint savepoint = connection.setSavepoint();
        try {
            action.run();
        } catch (Throwable thrown) {
            connection.rollback(savepoint);
            if (expected.isInstance(thrown)) {
                return expected.cast(thrown);
            }
            throw new AssertionError("expected " + expected.getSimpleName() + " but got " + thrown, thrown);
        }
        throw new AssertionError("expected " + expected.getSimpleName() + " but nothing was thrown");
    }

    @FunctionalInterface
    protected interface ThrowingAction {
        void run() throws Exception;
    }
}
