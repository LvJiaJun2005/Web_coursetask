package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class PredictionRuleValidatorTest {
    private final ObjectMapper json = new ObjectMapper();
    private final PredictionRuleValidator validator = new PredictionRuleValidator();

    private String baseline() {
        return """
            {
              "featureWeights":{"F":0.30,"R":0.25,"W":0.20,"T":0.15,"A":0.10},
              "minimumValidFeatures":4,
              "minimumObservationDays":90,
              "riskThresholds":{"MEDIUM":40,"HIGH":60,"CRITICAL":80},
              "featureSettings":{
                "F":{"windowDays":90,"scoreBands":[{"max":0,"score":0},{"max":1,"score":20},{"max":999999,"score":100}]},
                "R":{"windowDays":30,"scoreBands":[{"max":0,"score":0},{"max":1,"score":50},{"max":999999,"score":100}]},
                "W":{"windowDays":90,"rejectionRatioWeight":0.7,"reworkCountWeight":0.3,"reworkScoreBands":[{"max":0,"score":0},{"max":999999,"score":100}]},
                "T":{"periodType":"MONTH","historyPeriods":3,"growthBands":[{"max":0,"score":0},{"max":999999,"score":100}],"zeroBaselineMinDelta":2},
                "A":{"ageWeight":0.7,"categoryRiskWeight":0.3,"categoryProfiles":{}}
              },
              "forecast":{"historyPeriods":3,"trendStdDevMultiplier":2,"minimumTrendEvents":3,"zeroStdDevMinDelta":2,"minimumRateDeltaPer100":2}
            }
            """;
    }

    @Test void acceptsTheApprovedFiveFeatureBaselineAndEmptyCategoryProfiles() throws Exception {
        assertDoesNotThrow(() -> validator.validate(json.readTree(baseline())));
    }

    @Test void rejectsFeatureWeightsThatDoNotSumToOne() throws Exception {
        var config = json.readTree(baseline());
        ((com.fasterxml.jackson.databind.node.ObjectNode) config.get("featureWeights")).put("A", 0.20);
        assertThrows(PredictionRuleValidator.InvalidRuleException.class, () -> validator.validate(config));
    }

    @Test void rejectsRiskThresholdsThatAreNotStrictlyIncreasing() throws Exception {
        var config = json.readTree(baseline());
        ((com.fasterxml.jackson.databind.node.ObjectNode) config.get("riskThresholds")).put("HIGH", 40);
        assertThrows(PredictionRuleValidator.InvalidRuleException.class, () -> validator.validate(config));
    }

    @Test void rejectsNonMonotonicScoreBands() throws Exception {
        var config = json.readTree(baseline());
        ((com.fasterxml.jackson.databind.node.ArrayNode) config.path("featureSettings").path("F").path("scoreBands"))
            .set(2, json.readTree("{\"max\":999999,\"score\":10}"));
        assertThrows(PredictionRuleValidator.InvalidRuleException.class, () -> validator.validate(config));
    }

    @Test void rejectsInvalidCategoryReferenceLife() throws Exception {
        var config = json.readTree(baseline());
        ((com.fasterxml.jackson.databind.node.ObjectNode) config.path("featureSettings").path("A").path("categoryProfiles"))
            .set("LIGHTING", json.readTree("{\"referenceLifeYears\":0,\"categoryRiskScore\":40}"));
        assertThrows(PredictionRuleValidator.InvalidRuleException.class, () -> validator.validate(config));
    }
}
