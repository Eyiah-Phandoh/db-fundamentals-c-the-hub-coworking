package org.amalitech.hub.booking;

import java.time.Duration;
import java.time.LocalDateTime;
import java.time.temporal.ChronoUnit;
import java.util.Objects;

/**
 * A whole-hour period, half-open: it includes {@code start} and excludes {@code end}, so 11:00-12:00
 * and 12:00-13:00 touch but do not overlap. Mirrors the booked_during column and its
 * booking_whole_hours_ck rule (A-01). Times are local hub time, like the column.
 */
public record TimeSlot(LocalDateTime start, LocalDateTime end) {

    public TimeSlot {
        Objects.requireNonNull(start, "start");
        Objects.requireNonNull(end, "end");
        requireWholeHour(start, "start");
        requireWholeHour(end, "end");
        if (!end.isAfter(start)) {
            throw new IllegalArgumentException("end " + end + " must be after start " + start);
        }
    }

    /** The slot of {@code hours} whole hours beginning at {@code start}. */
    public static TimeSlot of(LocalDateTime start, int hours) {
        if (hours < 1) {
            throw new IllegalArgumentException("a slot lasts at least one hour: " + hours);
        }
        return new TimeSlot(start, start.plusHours(hours));
    }

    public long hours() {
        return Duration.between(start, end).toHours();
    }

    /** True when the two slots share at least one moment; touching slots do not overlap. */
    public boolean overlaps(TimeSlot other) {
        return start.isBefore(other.end) && other.start.isBefore(end);
    }

    @Override
    public String toString() {
        return "[" + start + ", " + end + ")";
    }

    private static void requireWholeHour(LocalDateTime time, String name) {
        if (!time.equals(time.truncatedTo(ChronoUnit.HOURS))) {
            throw new IllegalArgumentException(name + " must be on the hour: " + time);
        }
    }
}
