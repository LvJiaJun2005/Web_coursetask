package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;

import java.time.LocalDate;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

class RegionForecastCalculatorTest {
    private final ObjectMapper json = new ObjectMapper();
    private final RegionForecastCalculator calculator = new RegionForecastCalculator();

    private JsonNode config() throws Exception {
        return json.readTree("""
            {
              "historyPeriods":3,
              "trendStdDevMultiplier":2,
              "minimumTrendEvents":3,
              "zeroStdDevMinDelta":2,
              "minimumRateDeltaPer100":2
            }
            """);
    }

    private List<RegionForecastCalculator.PeriodData> sixPeriods() {
        return List.of(
            period("2026-06-01",1,100,80),
            period("2026-07-01",2,100,80),
            period("2026-08-01",3,100,80),
            period("2026-09-01",4,100,80),
            period("2026-10-01",5,100,80),
            period("2026-11-01",6,100,80)
        );
    }

    private RegionForecastCalculator.PeriodData period(String start, long events, long active, long verified) {
        LocalDate periodStart = LocalDate.parse(start);
        return new RegionForecastCalculator.PeriodData(periodStart,periodStart.plusMonths(1),events,active,verified);
    }

    @Test
    void usesMa3AndComparesRollingMaeAgainstPreviousPeriodBaseline() throws Exception {
        var result = calculator.calculate(sixPeriods(),"MONTH",
            LocalDate.parse("2026-12-01"),LocalDate.parse("2027-01-01"),config());

        assertEquals(5d,result.forecastValue(),0.001d);
        assertEquals(6d,result.previousPeriodValue(),0.001d);
        assertEquals(2d,result.mae(),0.001d);
        assertEquals(1d,result.baselineMae(),0.001d);
        assertEquals(3,result.backtestSamples());
        assertEquals(21,result.sampleCount());
        assertEquals(183,result.observationDays());
        assertEquals(6d,result.unitFaultRatePer100(),0.001d);
        assertEquals(80d,result.dataCoverageRate(),0.001d);
        assertTrue(result.trendAnomaly());
        assertTrue(result.regionHighRate());
        assertEquals(2d,result.rateDeltaPer100(),0.001d);
        assertEquals("SUFFICIENT",result.dataQualityStatus());
        assertTrue(result.missingFeatures().isEmpty());
        assertEquals(6,result.actualPeriods().size());
    }

    @Test
    void threeCompletePeriodsProduceMa3WithoutInventingBacktestMetrics() throws Exception {
        var result = calculator.calculate(sixPeriods().subList(3,6),"MONTH",
            LocalDate.parse("2026-12-01"),LocalDate.parse("2027-01-01"),config());

        assertEquals(5d,result.forecastValue(),0.001d);
        assertNull(result.mae());
        assertNull(result.baselineMae());
        assertEquals(0,result.backtestSamples());
        assertFalse(result.trendAnomaly());
        assertEquals("SUFFICIENT",result.dataQualityStatus());
    }

    @Test
    void missingActiveFacilityHistoryPreventsForecastInsteadOfBecomingZero() throws Exception {
        List<RegionForecastCalculator.PeriodData> history = List.of(
            period("2026-06-01",1,100,80),
            period("2026-07-01",2,100,80),
            period("2026-08-01",3,100,80),
            period("2026-09-01",4,100,80),
            period("2026-10-01",5,100,80),
            period("2026-11-01",0,0,0)
        );
        var result = calculator.calculate(history,"MONTH",
            LocalDate.parse("2026-12-01"),LocalDate.parse("2027-01-01"),config());

        assertNull(result.forecastValue());
        assertEquals("INSUFFICIENT",result.dataQualityStatus());
        assertTrue(result.missingFeatures().contains("THREE_COMPLETE_PERIODS_REQUIRED"));
    }

    @Test
    void zeroEventPeriodIsValidWhenActiveFacilityAndCoverageDataExist() throws Exception {
        List<RegionForecastCalculator.PeriodData> history = List.of(
            period("2026-09-01",0,100,90),
            period("2026-10-01",0,100,90),
            period("2026-11-01",0,100,90)
        );
        var result = calculator.calculate(history,"MONTH",
            LocalDate.parse("2026-12-01"),LocalDate.parse("2027-01-01"),config());

        assertEquals(0d,result.forecastValue(),0.001d);
        assertEquals("SUFFICIENT",result.dataQualityStatus());
        assertEquals(0d,result.unitFaultRatePer100(),0.001d);
        assertEquals(90d,result.dataCoverageRate(),0.001d);
    }
}
