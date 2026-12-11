package org.amalitech.hub.member;

/**
 * Mirrors the generated column member.status, which the database derives from left_on (A-29).
 * A member who has LEFT keeps their history (A-15).
 */
public enum MemberStatus {
    ACTIVE,
    LEFT
}
