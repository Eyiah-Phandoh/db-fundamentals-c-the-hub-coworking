package org.amalitech.hub.db;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import org.junit.jupiter.api.Test;

/** The shape check that runs before any SQL. Whether a staff name exists is the database's job. */
class AuditActorTest {

    @Test
    void staffNamesAndSystemJobsPassAndAreStripped() {
        assertEquals("Manager", AuditActor.requireWellFormed("  Manager "));
        assertEquals("system:seed", AuditActor.requireWellFormed("system:seed"));
    }

    @Test
    void anActorThatCouldNeverBeValidIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> AuditActor.requireWellFormed(null));
        assertThrows(IllegalArgumentException.class, () -> AuditActor.requireWellFormed("   "));
        assertThrows(IllegalArgumentException.class, () -> AuditActor.requireWellFormed("x".repeat(AuditActor.MAX_LENGTH + 1)));
        assertThrows(IllegalArgumentException.class, () -> AuditActor.requireWellFormed("Man\nager"));
        assertThrows(IllegalArgumentException.class, () -> AuditActor.requireWellFormed("Manager\u0000x"));
        assertThrows(IllegalArgumentException.class, () -> AuditActor.requireWellFormed("system:"));
        assertThrows(IllegalArgumentException.class, () -> AuditActor.requireWellFormed("system:nightly job"));
    }

    @Test
    void aWellFormedNameIsLeftForTheDatabaseToCheck() {
        // Not a staff member, but well formed: only hub.current_actor() can know it is unknown.
        assertEquals("Somebody Unknown", AuditActor.requireWellFormed("Somebody Unknown"));
    }
}
