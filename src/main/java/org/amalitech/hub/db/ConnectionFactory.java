package org.amalitech.hub.db;

import java.sql.Connection;
import java.sql.SQLException;

/** Opens connections to the hub database. The caller owns, and must close, each connection. */
@FunctionalInterface
public interface ConnectionFactory {

    Connection open() throws SQLException;
}
