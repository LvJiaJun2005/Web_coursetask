package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;

import java.time.LocalDate;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

class RegionForecastCalculatorTest {
    private final RegionForecastCalculator calculator = new RegionForecastCalculator();
    private final ObjectMapper json = new ObjectMapper();

    @Test
    void calculatesMa3BacktestRatesAndTrendSignalsFromCompletePeriods() throws Exception {
        var history = List.of(
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-01-01"),LocalDate.parse("2026-02-01"),10,100,90),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-02-01"),LocalDate.parse("2026-03-01"),12,100,92),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-03-01"),LocalDate.parse("2026-04-01"),14,100,94),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-04-01"),LocalDate.parse("2026-05-01"),20,100,95)
        );
        var result = calculator.calculate(history,"MONTH",LocalDate.parse("2026-05-01"),
            LocalDate.parse("2026-06-01"),json.readTree("""
                {"historyPeriods":3,"trendStdDevMultiplier":2,"minimumTrendEvents":3,
                 "zeroStdDevMinDelta":2,"minimumRateDeltaPer100":2}
                """));
        assertEquals(15.33,result.forecastValue());
        assertEquals(20d,result.previousPeriodValue());
        assertEquals(8d,result.mae());
        assertEquals(6d,result.baselineMae());
        assertEquals(1,result.backtestSamples());
        assertEquals(20d,result.unitFaultRatePer100());
        assertEquals(95d,result.dataCoverageRate());
        assertTrue(result.trendAnomaly());
        assertTrue(result.regionHighRate());
        assertEquals("SUFFICIENT",result.dataQualityStatus());
    }

    @Test
    void doesNotForecastWhenLatestCompletePeriodHasNoActiveFacilities() throws Exception {
        var history = List.of(
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-01-01"),LocalDate.parse("2026-02-01"),10,100,90),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-02-01"),LocalDate.parse("2026-03-01"),12,100,92),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-03-01"),LocalDate.parse("2026-04-01"),14,100,94),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-04-01"),LocalDate.parse("2026-05-01"),20,0,0)
        );
        var result = calculator.calculate(history,"MONTH",LocalDate.parse("2026-05-01"),
            LocalDate.parse("2026-06-01"),json.readTree("{\"historyPeriods\":3}"));
        assertNull(result.forecastValue());
        assertEquals("INSUFFICIENT",result.dataQualityStatus());
        assertTrue(result.missingFeatures().contains("THREE_COMPLETE_PERIODS_REQUIRED"));
    }

    @Test
    void doesNotForecastWhenAnEarlierPeriodHasNoReconstructableRegionHistory() throws Exception {
        var history = List.of(
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-01-01"),LocalDate.parse("2026-02-01"),10,100,90),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-02-01"),LocalDate.parse("2026-03-01"),12,100,92),
            // A zero-facility period represents missing historical region attribution, not zero risk.
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-03-01"),LocalDate.parse("2026-04-01"),0,0,0),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-04-01"),LocalDate.parse("2026-05-01"),20,100,95)
        );
        var result = calculator.calculate(history, "MONTH", LocalDate.parse("2026-05-01"),
            LocalDate.parse("2026-06-01"), json.readTree("{\"historyPeriods\":3}"));

        assertNull(result.forecastValue());
        assertEquals("INSUFFICIENT", result.dataQualityStatus());
        assertTrue(result.missingFeatures().contains("THREE_COMPLETE_PERIODS_REQUIRED"));
        assertEquals(1, result.actualPeriods().size());
        assertEquals("2026-04-01", result.actualPeriods().getFirst().get("periodStart"));
    }

    @Test
    void rejectsNonContiguousOrMisalignedPeriods() throws Exception {
        var history = List.of(
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-01-01"),LocalDate.parse("2026-02-01"),1,10,9),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-03-01"),LocalDate.parse("2026-04-01"),2,10,9)
        );
        assertThrows(IllegalArgumentException.class,() -> calculator.calculate(history,"MONTH",
            LocalDate.parse("2026-04-01"),LocalDate.parse("2026-05-01"),json.createObjectNode().put("historyPeriods",3)));
        var invalidWeek = List.of(new RegionForecastCalculator.PeriodData(
            LocalDate.parse("2026-01-06"),LocalDate.parse("2026-01-13"),1,10,9));
        assertThrows(IllegalArgumentException.class,() -> calculator.calculate(invalidWeek,"WEEK",
            LocalDate.parse("2026-01-19"),LocalDate.parse("2026-01-26"),json.createObjectNode().put("historyPeriods",3)));
    }

    @Test
    void rollingBacktestUsesOnlyEarlierCompletePeriodsAndExcludesTheTargetPeriod() throws Exception {
        var history = List.of(
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-01-01"),LocalDate.parse("2026-02-01"),10,100,90),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-02-01"),LocalDate.parse("2026-03-01"),12,100,92),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-03-01"),LocalDate.parse("2026-04-01"),14,100,94),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-04-01"),LocalDate.parse("2026-05-01"),20,100,95),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-05-01"),LocalDate.parse("2026-06-01"),30,100,96)
        );
        var result = calculator.calculate(history, "MONTH", LocalDate.parse("2026-06-01"),
            LocalDate.parse("2026-07-01"), json.readTree("""
                {"historyPeriods":3,"trendStdDevMultiplier":2,"minimumTrendEvents":3,
                 "zeroStdDevMinDelta":2,"minimumRateDeltaPer100":2}
                """));

        assertEquals(21.33, result.forecastValue(), 0.01);
        assertEquals(11.33, result.mae(), 0.01);
        assertEquals(8d, result.baselineMae(), 0.01);
        assertEquals(2, result.backtestSamples());
        assertEquals(5, result.actualPeriods().size());
        assertEquals("2026-05-01", result.actualPeriods().getLast().get("periodStart"));
        assertTrue(result.actualPeriods().stream().allMatch(p ->
            LocalDate.parse((String)p.get("periodStart")).isBefore(LocalDate.parse("2026-06-01"))));
    }

    @Test
    void rejectsHistoricalPeriodsThatReachIntoTheForecastTarget() throws Exception {
        var history = List.of(
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-01-01"),LocalDate.parse("2026-02-01"),10,100,90),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-02-01"),LocalDate.parse("2026-03-01"),12,100,92),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-03-01"),LocalDate.parse("2026-04-01"),14,100,94),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-04-01"),LocalDate.parse("2026-05-01"),20,100,95),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-05-01"),LocalDate.parse("2026-06-01"),30,100,96),
            new RegionForecastCalculator.PeriodData(LocalDate.parse("2026-06-01"),LocalDate.parse("2026-07-01"),99,100,99)
        );
        assertThrows(IllegalArgumentException.class, () -> calculator.calculate(history, "MONTH",
            LocalDate.parse("2026-06-01"), LocalDate.parse("2026-07-01"),
            json.readTree("{\"historyPeriods\":3}")));
    }

}
