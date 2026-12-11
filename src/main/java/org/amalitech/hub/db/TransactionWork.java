package org.amalitech.hub.db;

import java.sql.Connection;
import java.sql.SQLException;

/** Work done inside one transaction, on the connection the {@link TransactionRunner} provides. */
@FunctionalInterface
public interface TransactionWork<T> {

    T execute(Connection connection) throws SQLException;
}
