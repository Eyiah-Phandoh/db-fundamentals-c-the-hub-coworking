package org.amalitech.hub.member;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Types;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

import org.amalitech.hub.exception.RecordNotFoundException;
import org.amalitech.hub.exception.SqlExceptionTranslator;

/**
 * {@link MemberDao} over plain JDBC.
 *
 * <p>Works on a connection it is given and never commits, rolls back or closes it: the
 * {@link org.amalitech.hub.db.TransactionRunner} that owns the connection does that. Every value
 * is sent as a {@code ?} parameter of a {@link PreparedStatement}; no SQL is built from input.
 * Statements and result sets are closed by try-with-resources.
 */
public final class JdbcMemberDao implements MemberDao {

    private static final String COLUMNS = """
            member_id, first_name, last_name, email, company_id,
            bills_to_company, status, joined_on, left_on""";

    private static final String INSERT_SQL = """
            INSERT INTO hub.member (first_name, last_name, email, company_id,
                                    bills_to_company, joined_on, left_on)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            RETURNING member_id""";

    private static final String FIND_BY_ID_SQL =
            "SELECT " + COLUMNS + " FROM hub.member WHERE member_id = ?";

    // lower(email) = lower(?) is answered by the unique index member_email_lower_uk.
    private static final String FIND_BY_EMAIL_SQL =
            "SELECT " + COLUMNS + " FROM hub.member WHERE lower(email) = lower(?)";

    private static final String FIND_ALL_SQL =
            "SELECT " + COLUMNS + " FROM hub.member ORDER BY member_id";

    private static final String UPDATE_SQL = """
            UPDATE hub.member
               SET first_name = ?, last_name = ?, email = ?, company_id = ?,
                   bills_to_company = ?, joined_on = ?, left_on = ?
             WHERE member_id = ?""";

    private static final String MARK_LEFT_SQL = """
            UPDATE hub.member
               SET left_on = ?
             WHERE member_id = ?
            RETURNING\s""" + COLUMNS;

    private static final String DELETE_SQL = "DELETE FROM hub.member WHERE member_id = ?";

    private final Connection connection;
    private final SqlExceptionTranslator translator;

    public JdbcMemberDao(Connection connection) {
        this(connection, new SqlExceptionTranslator());
    }

    public JdbcMemberDao(Connection connection, SqlExceptionTranslator translator) {
        this.connection = Objects.requireNonNull(connection, "connection");
        this.translator = Objects.requireNonNull(translator, "translator");
    }

    @Override
    public Member create(Member member) {
        Objects.requireNonNull(member, "member");
        if (member.id() != null) {
            throw new IllegalArgumentException("a new member must not have an id yet: " + member.id());
        }
        try (PreparedStatement statement = connection.prepareStatement(INSERT_SQL)) {
            bindColumns(statement, member);
            try (ResultSet keys = statement.executeQuery()) {
                keys.next();
                return member.withId(keys.getInt("member_id"));
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    @Override
    public Optional<Member> findById(int id) {
        return findOne(FIND_BY_ID_SQL, statement -> statement.setInt(1, id));
    }

    @Override
    public Optional<Member> findByEmail(String email) {
        Objects.requireNonNull(email, "email");
        return findOne(FIND_BY_EMAIL_SQL, statement -> statement.setString(1, email.strip()));
    }

    @Override
    public List<Member> findAll() {
        try (PreparedStatement statement = connection.prepareStatement(FIND_ALL_SQL);
             ResultSet rows = statement.executeQuery()) {
            List<Member> members = new ArrayList<>();
            while (rows.next()) {
                members.add(map(rows));
            }
            return List.copyOf(members);
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    @Override
    public Member update(Member member) {
        Objects.requireNonNull(member, "member");
        if (member.id() == null) {
            throw new IllegalArgumentException("only a saved member (with an id) can be updated");
        }
        try (PreparedStatement statement = connection.prepareStatement(UPDATE_SQL)) {
            bindColumns(statement, member);
            statement.setInt(8, member.id());
            if (statement.executeUpdate() == 0) {
                throw new RecordNotFoundException("Member", member.id());
            }
            return member;
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    @Override
    public Member markLeft(int id, LocalDate leftOn) {
        Objects.requireNonNull(leftOn, "leftOn");
        try (PreparedStatement statement = connection.prepareStatement(MARK_LEFT_SQL)) {
            statement.setObject(1, leftOn);
            statement.setInt(2, id);
            try (ResultSet rows = statement.executeQuery()) {
                if (!rows.next()) {
                    throw new RecordNotFoundException("Member", id);
                }
                return map(rows);
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    @Override
    public void delete(int id) {
        try (PreparedStatement statement = connection.prepareStatement(DELETE_SQL)) {
            statement.setInt(1, id);
            if (statement.executeUpdate() == 0) {
                throw new RecordNotFoundException("Member", id);
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    // --- helpers ------------------------------------------------------------------------------

    @FunctionalInterface
    private interface Binder {
        void bind(PreparedStatement statement) throws SQLException;
    }

    private Optional<Member> findOne(String sql, Binder binder) {
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            binder.bind(statement);
            try (ResultSet rows = statement.executeQuery()) {
                return rows.next() ? Optional.of(map(rows)) : Optional.empty();
            }
        } catch (SQLException e) {
            throw translator.translate(e);
        }
    }

    /**
     * Binds the seven writable data columns to parameters 1 to 7. {@code status} is not among
     * them: the database derives it from {@code left_on} (A-29).
     */
    private static void bindColumns(PreparedStatement statement, Member member) throws SQLException {
        statement.setString(1, member.firstName());
        statement.setString(2, member.lastName());
        statement.setString(3, member.email());
        if (member.companyId() == null) {
            statement.setNull(4, Types.INTEGER);
        } else {
            statement.setInt(4, member.companyId());
        }
        statement.setBoolean(5, member.billsToCompany());
        statement.setObject(6, member.joinedOn());
        statement.setObject(7, member.leftOn(), Types.DATE);
    }

    private static Member map(ResultSet row) throws SQLException {
        return new Member(
                row.getInt("member_id"),
                row.getString("first_name"),
                row.getString("last_name"),
                row.getString("email"),
                row.getObject("company_id", Integer.class),
                row.getBoolean("bills_to_company"),
                MemberStatus.valueOf(row.getString("status")),
                row.getObject("joined_on", LocalDate.class),
                row.getObject("left_on", LocalDate.class));
    }
}
