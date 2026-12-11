package org.amalitech.hub.member;

import java.time.LocalDate;
import java.util.List;
import java.util.Optional;

/**
 * Create, read, update and delete members. Failures are reported as unchecked
 * {@link org.amalitech.hub.exception.DataAccessException}s.
 */
public interface MemberDao {

    /**
     * Saves a new member.
     *
     * @return the member with its generated id
     * @throws org.amalitech.hub.exception.DuplicateEmailException if another member has the email, in any case
     */
    Member create(Member member);

    Optional<Member> findById(int id);

    /** Finds a member by email, ignoring case. */
    Optional<Member> findByEmail(String email);

    /** Every member, ordered by id. */
    List<Member> findAll();

    /**
     * Replaces every column of an existing member.
     *
     * @throws org.amalitech.hub.exception.RecordNotFoundException if no member has that id
     */
    Member update(Member member);

    /**
     * Records that a member left the hub, keeping all their history. This is the normal way to
     * remove a member.
     *
     * @throws org.amalitech.hub.exception.RecordNotFoundException if no member has that id
     */
    Member markLeft(int id, LocalDate leftOn);

    /**
     * Permanently deletes a member and their notes. Only possible for a member with no bookings,
     * plans or invoices; otherwise use {@link #markLeft}.
     *
     * @throws org.amalitech.hub.exception.ReferencedRecordException if the member has history
     * @throws org.amalitech.hub.exception.RecordNotFoundException if no member has that id
     */
    void delete(int id);
}
