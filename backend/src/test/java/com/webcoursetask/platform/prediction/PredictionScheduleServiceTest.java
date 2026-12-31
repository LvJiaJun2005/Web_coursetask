package com.webcoursetask.platform.prediction;

import org.junit.jupiter.api.Test;
import java.time.Duration;
import java.time.ZoneId;
import java.time.ZonedDateTime;

import static org.junit.jupiter.api.Assertions.*;

class PredictionScheduleServiceTest {
    private static final ZoneId SHANGHAI = ZoneId.of("Asia/Shanghai");

    @Test
    void selectsTheLatestDailyOccurrenceAfterItsConfiguredTime() {
        ZonedDateTime now = ZonedDateTime.of(2026,12,15,3,0,0,0,SHANGHAI);
        ZonedDateTime due = PredictionScheduleService.latestDueOccurrence(
            "0 0 2 * * *",SHANGHAI,now,Duration.ofHours(24));

        assertEquals(ZonedDateTime.of(2026,12,15,2,0,0,0,SHANGHAI),due);
    }

    @Test
    void includesTheOccurrenceWhenThePollRunsAtTheExactCronInstant() {
        ZonedDateTime now = ZonedDateTime.of(2026,12,15,2,0,0,0,SHANGHAI);
        ZonedDateTime due = PredictionScheduleService.latestDueOccurrence(
            "0 0 2 * * *",SHANGHAI,now,Duration.ofHours(24));

        assertEquals(now,due);
    }

    @Test
    void catchesUpThePreviousDailyOccurrenceWhenTheCurrentOneIsNotDueYet() {
        ZonedDateTime now = ZonedDateTime.of(2026,12,15,1,0,0,0,SHANGHAI);
        ZonedDateTime due = PredictionScheduleService.latestDueOccurrence(
            "0 0 2 * * *",SHANGHAI,now,Duration.ofHours(24));

        assertEquals(ZonedDateTime.of(2026,12,14,2,0,0,0,SHANGHAI),due);
    }

    @Test
    void skipsAnOccurrenceOutsideTheConfiguredCatchUpWindow() {
        ZonedDateTime now = ZonedDateTime.of(2026,12,15,3,0,0,0,SHANGHAI);
        ZonedDateTime due = PredictionScheduleService.latestDueOccurrence(
            "0 0 2 * * *",SHANGHAI,now,Duration.ofMinutes(30));

        assertNull(due);
    }

    @Test
    void rejectsAnInvalidCronExpression() {
        ZonedDateTime now = ZonedDateTime.of(2026,12,15,3,0,0,0,SHANGHAI);
        assertThrows(IllegalArgumentException.class,() ->
            PredictionScheduleService.latestDueOccurrence(
                "not-a-cron",SHANGHAI,now,Duration.ofHours(24)));
    }
}
