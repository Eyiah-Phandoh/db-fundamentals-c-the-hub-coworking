package org.amalitech.hub.db;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Proxy;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;
import java.util.logging.Handler;
import java.util.logging.Level;
import java.util.logging.LogRecord;
import java.util.logging.Logger;
import java.util.logging.SimpleFormatter;

import org.amalitech.hub.exception.DataAccessException;
import org.amalitech.hub.exception.DuplicateEmailException;
import org.amalitech.hub.exception.MissingActorException;
import org.amalitech.hub.member.JdbcMemberDao;
import org.amalitech.hub.member.Member;
import org.junit.jupiter.api.Test;

/**
 * The runner's own behaviour against the real database. Only failing work is run through it, so
 * every transaction here ends in a rollback and nothing is committed.
 */
class TransactionRunnerIntegrationTest {

    private static final String EMAIL = "runner.rollback@test.example";

    private final ConnectionFactory connections = RolledBackDatabaseTest.connectionFactory();
    private final TransactionRunner transactions = new TransactionRunner(connections);

    private static Member newMember() {
        return Member.newMember("Runner", "Test", EMAIL, null, false, LocalDate.of(2025, 3, 3));
    }

    @Test
    void aFailureWhileNamingTheActorIsRolledBackAndTheWorkNeverRuns() {
        List<String> calls = new ArrayList<>();
        // A real connection whose actor statement fails, after auto-commit is already off.
        ConnectionFactory failingActorSetup = () -> {
            Connection real = connections.open();
            return (Connection) Proxy.newProxyInstance(Connection.class.getClassLoader(),
                    new Class<?>[] {Connection.class}, (proxy, method, args) -> {
                        String name = method.getName();
                        if (name.equals("rollback") || name.equals("close")) {
                            calls.add(name);
                        }
                        if (name.equals("prepareStatement") && ((String) args[0]).contains("set_config")) {
                            throw new SQLException("simulated failure while setting the actor", "08006");
                        }
                        try {
                            return method.invoke(real, args);
                        } catch (InvocationTargetException e) {
                            throw e.getCause();
                        }
                    });
        };
        boolean[] ran = {false};

        assertThrows(DataAccessException.class, () -> new TransactionRunner(failingActorSetup)
                .inTransaction("Manager", connection -> {
                    ran[0] = true;
                    return null;
                }));

        assertTrue(!ran[0], "the work never ran");
        assertEquals(List.of("rollback", "close"), calls, "rolled back, then closed");
    }

    @Test
    void aFailedRollbackIsLoggedAndAttachedWhileTheOriginalErrorStillPropagates() {
        // A real connection whose rollback fails, as it would if the connection broke mid-transaction.
        ConnectionFactory brokenRollback = () -> {
            Connection real = connections.open();
            return (Connection) Proxy.newProxyInstance(Connection.class.getClassLoader(),
                    new Class<?>[] {Connection.class}, (proxy, method, args) -> {
                        if (method.getName().equals("rollback")) {
                            real.rollback();   // keep the real database clean
                            throw new SQLException("simulated broken connection", "08003");
                        }
                        try {
                            return method.invoke(real, args);
                        } catch (InvocationTargetException e) {
                            throw e.getCause();
                        }
                    });
        };
        List<LogRecord> records = new ArrayList<>();
        Handler capture = new Handler() {
            @Override public void publish(LogRecord record) { records.add(record); }
            @Override public void flush() { }
            @Override public void close() { }
        };
        Logger log = Logger.getLogger(TransactionRunner.class.getName());
        log.addHandler(capture);
        IllegalStateException original = new IllegalStateException("work failed");
        try {
            IllegalStateException thrown = assertThrows(IllegalStateException.class,
                    () -> new TransactionRunner(brokenRollback).inTransaction("Manager", connection -> {
                        throw original;
                    }));

            assertSame(original, thrown, "the original error still reaches the caller");
            assertEquals(1, thrown.getSuppressed().length, "the rollback failure is attached");
            assertEquals("08003", ((SQLException) thrown.getSuppressed()[0]).getSQLState());
            assertEquals(1, records.size(), "one log line");
            assertEquals(Level.WARNING, records.get(0).getLevel());
            String line = new SimpleFormatter().formatMessage(records.get(0));
            assertTrue(line.contains("Rollback failed") && line.contains("08003"), line);
            assertTrue(!line.contains("simulated broken connection"), "no server text: " + line);
        } finally {
            log.removeHandler(capture);
        }
    }

    @Test
    void workThatThrowsIsRolledBackAndTheSameExceptionPropagates() throws SQLException {
        IllegalStateException failure = new IllegalStateException("the work failed after inserting");

        IllegalStateException thrown = assertThrows(IllegalStateException.class,
                () -> transactions.inTransaction("Manager", connection -> {
                    new JdbcMemberDao(connection).create(newMember());
                    throw failure;
                }));

        assertSame(failure, thrown);
        assertEquals(0, membersWithEmail(EMAIL), "the insert before the failure was rolled back");
    }

    @Test
    void aDatabaseErrorRollsBackEarlierWorkAndIsTranslated() throws SQLException {
        assertThrows(DuplicateEmailException.class, () -> transactions.inTransaction("Manager", connection -> {
            JdbcMemberDao members = new JdbcMemberDao(connection);
            members.create(newMember());
            return members.create(Member.newMember("Nii", "Copy", "nii@armahdigital.com", null, false,
                    LocalDate.of(2025, 3, 3)));
        }));

        assertEquals(0, membersWithEmail(EMAIL), "the first insert was rolled back with the second");
    }

    @Test
    void anUnknownActorIsRefusedByTheAuditTrailWhenAnAuditedRowChanges() throws SQLException {
        MissingActorException e = assertThrows(MissingActorException.class, () -> transactions.inTransaction("Somebody Unknown", connection -> {
            try (PreparedStatement insert = connection.prepareStatement("""
                    INSERT INTO hub.booking (member_id, resource_id, booked_during)
                    SELECT m.member_id, r.resource_id, tsrange(?::timestamp, ?::timestamp)
                    FROM hub.member m, hub.resource r
                    WHERE m.email = ? AND r.name = ?""")) {
                insert.setString(1, "2025-03-04 10:00");
                insert.setString(2, "2025-03-04 11:00");
                insert.setString(3, "nii@armahdigital.com");
                insert.setString(4, "Room A");
                return insert.executeUpdate();
            }
        }));
        // The server's message names the actor; the translated message must not repeat it.
        assertTrue(!e.getMessage().contains("Somebody Unknown"), e.getMessage());
    }

    @Test
    void aBlankActorIsRefusedBeforeAnyWorkRuns() {
        boolean[] ran = {false};

        assertThrows(IllegalArgumentException.class, () -> transactions.inTransaction(" ", connection -> {
            ran[0] = true;
            return null;
        }));

        assertTrue(!ran[0], "the work never ran");
    }

    @Test
    void theActorLastsOnlyForItsTransaction() throws SQLException {
        try (Connection connection = connections.open()) {
            connection.setAutoCommit(false);
            AuditActor.apply(connection, "Manager");
            assertEquals("Manager", setting(connection));
            connection.rollback();
            assertEquals("", setting(connection), "cleared when the transaction ended");
        }
    }

    private static String setting(Connection connection) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT coalesce(current_setting('app.user', true), '')");
             ResultSet rows = statement.executeQuery()) {
            rows.next();
            return rows.getString(1);
        }
    }

    private long membersWithEmail(String email) throws SQLException {
        try (Connection connection = connections.open();
             PreparedStatement statement = connection.prepareStatement(
                     "SELECT count(*) FROM hub.member WHERE lower(email) = lower(?)")) {
            statement.setString(1, email);
            try (ResultSet rows = statement.executeQuery()) {
                rows.next();
                return rows.getLong(1);
            }
        }
    }
}
