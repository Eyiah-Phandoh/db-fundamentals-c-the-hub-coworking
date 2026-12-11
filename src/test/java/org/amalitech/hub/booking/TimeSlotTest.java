package org.amalitech.hub.booking;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.LocalDateTime;

import org.junit.jupiter.api.Test;

/** The same rules as booking_whole_hours_ck, and the same overlap test as the && operator. */
class TimeSlotTest {

    private static final LocalDateTime ELEVEN = LocalDateTime.of(2025, 3, 4, 11, 0);

    @Test
    void aSlotOfWholeHoursKnowsItsLength() {
        assertEquals(2, TimeSlot.of(ELEVEN, 2).hours());
        assertEquals(ELEVEN.plusHours(2), TimeSlot.of(ELEVEN, 2).end());
    }

    @Test
    void timesOffTheHourAreRefused() {
        assertThrows(IllegalArgumentException.class, () -> new TimeSlot(ELEVEN.plusMinutes(30), ELEVEN.plusHours(1)));
        assertThrows(IllegalArgumentException.class, () -> new TimeSlot(ELEVEN, ELEVEN.plusMinutes(90)));
        assertThrows(IllegalArgumentException.class, () -> new TimeSlot(ELEVEN.plusSeconds(1), ELEVEN.plusHours(1)));
    }

    @Test
    void theEndMustBeAfterTheStart() {
        assertThrows(IllegalArgumentException.class, () -> new TimeSlot(ELEVEN, ELEVEN));
        assertThrows(IllegalArgumentException.class, () -> new TimeSlot(ELEVEN, ELEVEN.minusHours(1)));
        assertThrows(IllegalArgumentException.class, () -> TimeSlot.of(ELEVEN, 0));
    }

    @Test
    void overlappingSlotsAreDetected() {
        TimeSlot elevenToOne = TimeSlot.of(ELEVEN, 2);

        assertTrue(elevenToOne.overlaps(TimeSlot.of(ELEVEN, 1)), "same start");
        assertTrue(elevenToOne.overlaps(TimeSlot.of(ELEVEN.plusHours(1), 2)), "partial overlap");
        assertTrue(elevenToOne.overlaps(TimeSlot.of(ELEVEN.minusHours(1), 4)), "contained");
    }

    @Test
    void backToBackSlotsDoNotOverlap() {
        TimeSlot elevenToTwelve = TimeSlot.of(ELEVEN, 1);
        TimeSlot twelveToOne = TimeSlot.of(ELEVEN.plusHours(1), 1);

        assertFalse(elevenToTwelve.overlaps(twelveToOne));
        assertFalse(twelveToOne.overlaps(elevenToTwelve));
    }
}
