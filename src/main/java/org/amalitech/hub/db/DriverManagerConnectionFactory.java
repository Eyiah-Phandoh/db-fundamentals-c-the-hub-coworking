package org.amalitech.hub.db;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.util.Objects;

import org.amalitech.hub.config.DatabaseConfig;

/**
 * Opens a new physical connection per call through {@link DriverManager}. No pooling: the demo
 * and tests open few connections, and every connection is closed by its owner.
 */
public final class DriverManagerConnectionFactory implements ConnectionFactory {

    private final DatabaseConfig config;

    public DriverManagerConnectionFactory(DatabaseConfig config) {
        this.config = Objects.requireNonNull(config, "config");
    }

    @Override
    public Connection open() throws SQLException {
        return DriverManager.getConnection(config.url(), config.user(), config.password());
    }
}
