package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.time.LocalDate;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;

class FacilityRiskScorerTest {
    private final ObjectMapper json = new ObjectMapper();
    private final FacilityRiskScorer scorer = new FacilityRiskScorer("Asia/Shanghai");
    private final Instant cutoff = Instant.parse("2026-12-15T04:00:00Z");

    private JsonNode rule() throws Exception {
        return json.readTree("""
            {
              "featureWeights":{"F":0.30,"R":0.25,"W":0.20,"T":0.15,"A":0.10},
              "minimumValidFeatures":4,
              "minimumObservationDays":90,
              "riskThresholds":{"MEDIUM":40,"HIGH":60,"CRITICAL":80},
              "featureSettings":{
                "F":{"windowDays":90,"scoreBands":[
                  {"max":0,"score":0},{"max":1,"score":20},{"max":2,"score":40},
                  {"max":3,"score":60},{"max":4,"score":80},{"max":999999,"score":100}]},
                "R":{"windowDays":30,"scoreBands":[
                  {"max":0,"score":0},{"max":1,"score":50},{"max":999999,"score":100}]},
                "W":{"windowDays":90,"rejectionRatioWeight":0.70,"reworkCountWeight":0.30,
                  "reworkScoreBands":[{"max":0,"score":0},{"max":1,"score":50},{"max":999999,"score":100}]},
                "T":{"periodType":"MONTH","historyPeriods":3,"zeroBaselineMinDelta":2,
                  "growthBands":[{"max":0,"score":0},{"max":25,"score":25},{"max":50,"score":50},
                    {"max":100,"score":75},{"max":999999,"score":100}]},
                "A":{"ageWeight":0.70,"categoryRiskWeight":0.30,
                  "categoryProfiles":{"LIGHTING":{"referenceLifeYears":10,"categoryRiskScore":20}}}
              },
              "forecast":{"historyPeriods":3,"trendStdDevMultiplier":2,"minimumTrendEvents":3,
                "zeroStdDevMinDelta":2,"minimumRateDeltaPer100":2}
            }
            """);
    }

    private FacilityRiskScorer.FacilityProfile matureFacility() {
        return new FacilityRiskScorer.FacilityProfile(11, 2, 3, "LIGHTING",
            LocalDate.parse("2024-01-01"), Instant.parse("2025-01-01T00:00:00Z"));
    }

    private List<FacilityRiskScorer.WorkOrderEvent> events() {
        return List.of(
            event("2026-08-05T00:00:00Z", 1),
            event("2026-09-05T00:00:00Z", 1),
            event("2026-10-05T00:00:00Z", 2),
            event("2026-11-05T00:00:00Z", 1),
            event("2026-11-20T00:00:00Z", 1),
            event("2026-11-25T00:00:00Z", 1)
        );
    }

    private FacilityRiskScorer.WorkOrderEvent event(String at, long categoryId) {
        return new FacilityRiskScorer.WorkOrderEvent(Instant.parse(at), categoryId);
    }

    @Test
    void createsExplainableRiskFromAllFiveValidFeatures() throws Exception {
        var result = scorer.score(matureFacility(), events(),
            new FacilityRiskScorer.RepairMetrics(2, 1, 1), rule(), cutoff);

        assertEquals(4, result.sampleCount());
        assertEquals(80d, result.featureScores().get("F"));
        assertEquals(100d, result.featureScores().get("R"));
        assertEquals(50d, result.featureScores().get("W"));
        assertEquals(100d, result.featureScores().get("T"));
        assertEquals(26.68d, result.featureScores().get("A"), 0.05d);
        assertEquals(76.67d, result.riskScore(), 0.02d);
        assertEquals("HIGH", result.riskLevel());
        assertEquals("SUFFICIENT", result.dataQualityStatus());
        assertTrue(result.missingFeatures().isEmpty());
        assertEquals(5, result.appliedWeights().size());
        assertEquals(1d, result.appliedWeights().values().stream().mapToDouble(Double::doubleValue).sum(), 0.001d);
        assertEquals("MONTH", result.periodType());
        Map<?,?> trendDetails = (Map<?,?>)result.features().get("T");
        assertEquals(4, ((List<?>)trendDetails.get("completePeriods")).size());
        assertEquals(Boolean.FALSE, result.features().get("scoreIsProbability"));
    }

    @Test
    void differentFaultCategoriesDoNotAccumulateIntoOneRepeatedCategoryCount() throws Exception {
        List<FacilityRiskScorer.WorkOrderEvent> distinctCategories = List.of(
            event("2026-11-20T00:00:00Z", 1),
            event("2026-11-25T00:00:00Z", 2)
        );
        var result = scorer.score(matureFacility(), distinctCategories,
            new FacilityRiskScorer.RepairMetrics(2, 1, 1), rule(), cutoff);
        assertEquals(50d, result.featureScores().get("R"));
        Map<?,?> repeatDetails = (Map<?,?>)result.features().get("R");
        assertEquals(1L, repeatDetails.get("sameFacilitySameFaultCategoryNewWorkOrderCount"));
    }

    @Test
    void countsIndependentSameFacilitySameFaultCategoryWorkOrdersInRepeatWindow() throws Exception {
        // Each event represents one distinct work order; multiple reports on one order are not extra events.
        List<FacilityRiskScorer.WorkOrderEvent> events = List.of(
            event("2026-11-20T00:00:00Z", 1),
            event("2026-11-25T00:00:00Z", 1),
            event("2026-11-26T00:00:00Z", 2)
        );
        var result = scorer.score(matureFacility(), events,
            new FacilityRiskScorer.RepairMetrics(0, 0, 0), rule(), cutoff);

        Map<?,?> repeat = (Map<?,?>)result.features().get("R");
        Map<?,?> counts = (Map<?,?>)repeat.get("faultCategoryEventCounts");
        assertEquals(2L, counts.get(1L));
        assertEquals(1L, counts.get(2L));
        assertEquals(2L, repeat.get("sameFacilitySameFaultCategoryNewWorkOrderCount"));
        assertEquals(100d, result.featureScores().get("R"));
    }

    @Test
    void renormalizesFourAvailableFeaturesInsteadOfTreatingMissingCategoryProfileAsZero() throws Exception {
        JsonNode config = rule();
        ((com.fasterxml.jackson.databind.node.ObjectNode)config.path("featureSettings").path("A"))
            .putObject("categoryProfiles");
        var result = scorer.score(matureFacility(), events(),
            new FacilityRiskScorer.RepairMetrics(2, 1, 1), config, cutoff);

        assertNotNull(result.riskScore());
        assertEquals("SUFFICIENT", result.dataQualityStatus());
        assertEquals(List.of("A"), result.missingFeatures());
        assertEquals(4, result.appliedWeights().size());
        assertEquals(1d, result.appliedWeights().values().stream().mapToDouble(Double::doubleValue).sum(), 0.001d);
    }

    @Test
    void insufficientValidFeaturesProduceObservingNotZeroRisk() throws Exception {
        JsonNode config = rule();
        ((com.fasterxml.jackson.databind.node.ObjectNode)config.path("featureSettings").path("A"))
            .putObject("categoryProfiles");
        var result = scorer.score(matureFacility(), events(),
            new FacilityRiskScorer.RepairMetrics(0, 0, 0), config, cutoff);

        assertNull(result.riskScore());
        assertEquals("OBSERVING", result.riskLevel());
        assertEquals("INSUFFICIENT", result.dataQualityStatus());
        assertTrue(result.missingFeatures().containsAll(List.of("W", "A")));
        assertEquals(3, result.featureScores().size());
    }

    @Test
    void observationPeriodBelowNinetyDaysAlwaysRemainsObserving() throws Exception {
        var newFacility = new FacilityRiskScorer.FacilityProfile(12, 2, 3, "LIGHTING",
            LocalDate.parse("2024-01-01"), Instant.parse("2026-12-01T00:00:00Z"));
        var result = scorer.score(newFacility, events(),
            new FacilityRiskScorer.RepairMetrics(3, 1, 1), rule(), cutoff);

        assertEquals(14, result.observationDays());
        assertNull(result.riskScore());
        assertEquals("OBSERVING", result.riskLevel());
        assertEquals("INSUFFICIENT", result.dataQualityStatus());
        assertTrue(result.features().containsKey("observationPeriodSufficient"));
    }

    @Test
    void eventWindowStartsBeforeTheEarliestCompleteTrendPeriod() throws Exception {
        Instant start = scorer.earliestRequiredEventStart(rule(), cutoff);
        assertEquals(Instant.parse("2026-07-31T16:00:00Z"), start);
        assertEquals(Instant.parse("2026-09-16T04:00:00Z"),
            cutoff.minus(90, java.time.temporal.ChronoUnit.DAYS));
    }

    @Test
    void lowFrequencyHistoryRemainsLowRiskWhenObservationIsMature() throws Exception {
        var result = scorer.score(matureFacility(),
            List.of(event("2026-11-20T00:00:00Z", 1)),
            new FacilityRiskScorer.RepairMetrics(0, 0, 0), rule(), cutoff);

        Map<?,?> frequency = (Map<?,?>)result.features().get("F");
        Map<?,?> repeat = (Map<?,?>)result.features().get("R");
        assertEquals(1L, frequency.get("faultWorkOrderCount"));
        assertEquals(1L, repeat.get("sameFacilitySameFaultCategoryNewWorkOrderCount"));
        assertNotNull(result.riskScore());
        assertTrue(result.riskScore() < 40d);
        assertEquals("LOW", result.riskLevel());
        assertEquals("SUFFICIENT", result.dataQualityStatus());
    }

    @Test
    void repeatedRepairRejectionsRaiseRepairQualityRiskWithoutInflatingFaultFrequency() throws Exception {
        List<FacilityRiskScorer.WorkOrderEvent> oneWorkOrder = List.of(
            event("2026-11-20T00:00:00Z", 1));
        var healthy = scorer.score(matureFacility(), oneWorkOrder,
            new FacilityRiskScorer.RepairMetrics(3, 0, 0), rule(), cutoff);
        var repeatedFailures = scorer.score(matureFacility(), oneWorkOrder,
            new FacilityRiskScorer.RepairMetrics(3, 2, 2), rule(), cutoff);

        Map<?,?> frequency = (Map<?,?>)repeatedFailures.features().get("F");
        Map<?,?> repeat = (Map<?,?>)repeatedFailures.features().get("R");
        Map<?,?> repair = (Map<?,?>)repeatedFailures.features().get("W");
        assertEquals(1L, frequency.get("faultWorkOrderCount"));
        assertEquals(1L, repeat.get("sameFacilitySameFaultCategoryNewWorkOrderCount"));
        assertEquals(3L, repair.get("totalReviewedRepairRounds"));
        assertEquals(2L, repair.get("rejectedRepairRounds"));
        assertEquals(2L, repair.get("reworkRequiredRounds"));
        assertTrue(repeatedFailures.featureScores().get("W") > healthy.featureScores().get("W"));
        assertTrue(repeatedFailures.riskScore() > healthy.riskScore());
    }

    @Test
    void noHistoricalWorkOrdersAndShortObservationPeriodRemainObserving() throws Exception {
        var newFacility = new FacilityRiskScorer.FacilityProfile(13, 2, 3, "LIGHTING",
            LocalDate.parse("2024-01-01"), cutoff.minus(14, java.time.temporal.ChronoUnit.DAYS));
        var result = scorer.score(newFacility, List.of(),
            new FacilityRiskScorer.RepairMetrics(0, 0, 0), rule(), cutoff);

        Map<?,?> frequency = (Map<?,?>)result.features().get("F");
        Map<?,?> repeat = (Map<?,?>)result.features().get("R");
        assertEquals(0L, frequency.get("faultWorkOrderCount"));
        assertEquals(0L, repeat.get("sameFacilitySameFaultCategoryNewWorkOrderCount"));
        assertNull(result.riskScore());
        assertEquals("OBSERVING", result.riskLevel());
        assertEquals("INSUFFICIENT", result.dataQualityStatus());
        assertTrue(result.missingFeatures().containsAll(List.of("F", "R", "W", "T")));
    }

    @Test
    void eventsAtOrAfterHistoricalCutoffNeverEnterPredictionFeatures() throws Exception {
        List<FacilityRiskScorer.WorkOrderEvent> eventsAtBoundary = List.of(
            event("2026-12-10T00:00:00Z", 1),
            event("2026-12-15T04:00:00Z", 1),
            event("2026-12-16T00:00:00Z", 1)
        );
        var result = scorer.score(matureFacility(), eventsAtBoundary,
            new FacilityRiskScorer.RepairMetrics(0, 0, 0), rule(), cutoff);

        Map<?,?> frequency = (Map<?,?>)result.features().get("F");
        Map<?,?> repeat = (Map<?,?>)result.features().get("R");
        Map<?,?> counts = (Map<?,?>)repeat.get("faultCategoryEventCounts");
        assertEquals(1L, frequency.get("faultWorkOrderCount"));
        assertEquals(1L, repeat.get("sameFacilitySameFaultCategoryNewWorkOrderCount"));
        assertEquals(1L, counts.get(1L));
    }

}
