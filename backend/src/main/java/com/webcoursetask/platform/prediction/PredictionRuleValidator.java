package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import org.springframework.stereotype.Component;

import java.util.Iterator;
import java.util.List;
import java.util.Map;

@Component
public final class PredictionRuleValidator {
    private static final List<String> FEATURES = List.of("F", "R", "W", "T", "A");

    public void validate(JsonNode config) {
        object(config, "ruleConfig");
        JsonNode weights = object(config.get("featureWeights"), "featureWeights");
        double weightTotal = 0d;
        for (String feature : FEATURES) {
            double weight = number(weights.get(feature), "featureWeights." + feature, 0d, 1d);
            weightTotal += weight;
        }
        if (Math.abs(weightTotal - 1d) > 0.000001d) {
            throw invalid("Feature weights must sum to one.");
        }

        integer(config.get("minimumValidFeatures"), "minimumValidFeatures", 4, 5);
        integer(config.get("minimumObservationDays"), "minimumObservationDays", 1, 3650);

        JsonNode thresholds = object(config.get("riskThresholds"), "riskThresholds");
        double medium = number(thresholds.get("MEDIUM"), "riskThresholds.MEDIUM", 0d, 100d);
        double high = number(thresholds.get("HIGH"), "riskThresholds.HIGH", 0d, 100d);
        double critical = number(thresholds.get("CRITICAL"), "riskThresholds.CRITICAL", 0d, 100d);
        if (!(medium < high && high < critical)) {
            throw invalid("Risk thresholds must be strictly increasing.");
        }

        JsonNode settings = object(config.get("featureSettings"), "featureSettings");
        JsonNode f = object(settings.get("F"), "featureSettings.F");
        integer(f.get("windowDays"), "featureSettings.F.windowDays", 1, 3650);
        validateBands(f, "scoreBands", "featureSettings.F.scoreBands");

        JsonNode r = object(settings.get("R"), "featureSettings.R");
        integer(r.get("windowDays"), "featureSettings.R.windowDays", 1, 3650);
        validateBands(r, "scoreBands", "featureSettings.R.scoreBands");

        JsonNode w = object(settings.get("W"), "featureSettings.W");
        integer(w.get("windowDays"), "featureSettings.W.windowDays", 1, 3650);
        double rejectionWeight = number(w.get("rejectionRatioWeight"), "featureSettings.W.rejectionRatioWeight", 0d, 1d);
        double reworkWeight = number(w.get("reworkCountWeight"), "featureSettings.W.reworkCountWeight", 0d, 1d);
        if (Math.abs(rejectionWeight + reworkWeight - 1d) > 0.000001d) {
            throw invalid("Repair-quality feature weights must sum to one.");
        }
        validateBands(w, "reworkScoreBands", "featureSettings.W.reworkScoreBands");

        JsonNode t = object(settings.get("T"), "featureSettings.T");
        String periodType = text(t.get("periodType"), "featureSettings.T.periodType");
        if (!List.of("WEEK", "MONTH").contains(periodType)) {
            throw invalid("Trend periodType must be WEEK or MONTH.");
        }
        integer(t.get("historyPeriods"), "featureSettings.T.historyPeriods", 3, 24);
        integer(t.get("zeroBaselineMinDelta"), "featureSettings.T.zeroBaselineMinDelta", 1, 1000000);
        validateBands(t, "growthBands", "featureSettings.T.growthBands");

        JsonNode a = object(settings.get("A"), "featureSettings.A");
        double ageWeight = number(a.get("ageWeight"), "featureSettings.A.ageWeight", 0d, 1d);
        double categoryWeight = number(a.get("categoryRiskWeight"), "featureSettings.A.categoryRiskWeight", 0d, 1d);
        if (Math.abs(ageWeight + categoryWeight - 1d) > 0.000001d) {
            throw invalid("Age and category-risk weights must sum to one.");
        }
        JsonNode profiles = object(a.get("categoryProfiles"), "featureSettings.A.categoryProfiles");
        Iterator<Map.Entry<String, JsonNode>> profileIterator = profiles.fields();
        while (profileIterator.hasNext()) {
            Map.Entry<String, JsonNode> profile = profileIterator.next();
            if (profile.getKey().isBlank()) throw invalid("Category profile codes cannot be blank.");
            JsonNode value = object(profile.getValue(), "categoryProfiles." + profile.getKey());
            number(value.get("referenceLifeYears"), "categoryProfiles." + profile.getKey() + ".referenceLifeYears", 0.01d, 1000d);
            number(value.get("categoryRiskScore"), "categoryProfiles." + profile.getKey() + ".categoryRiskScore", 0d, 100d);
        }

        JsonNode forecast = object(config.get("forecast"), "forecast");
        integer(forecast.get("historyPeriods"), "forecast.historyPeriods", 3, 24);
        number(forecast.get("trendStdDevMultiplier"), "forecast.trendStdDevMultiplier", 0d, 10d);
        integer(forecast.get("minimumTrendEvents"), "forecast.minimumTrendEvents", 1, 1000000);
        integer(forecast.get("zeroStdDevMinDelta"), "forecast.zeroStdDevMinDelta", 1, 1000000);
        number(forecast.get("minimumRateDeltaPer100"), "forecast.minimumRateDeltaPer100", 0d, 100000d);
    }

    private void validateBands(JsonNode owner, String property, String label) {
        JsonNode bands = owner.get(property);
        if (bands == null || !bands.isArray() || bands.isEmpty()) {
            throw invalid(label + " must be a non-empty array.");
        }
        double previousMax = -1d;
        double previousScore = -1d;
        for (int i = 0; i < bands.size(); i++) {
            JsonNode band = object(bands.get(i), label + "[" + i + "]");
            double max = number(band.get("max"), label + "[" + i + "].max", 0d, 1.0e12d);
            double score = number(band.get("score"), label + "[" + i + "].score", 0d, 100d);
            if (max <= previousMax || score < previousScore) {
                throw invalid(label + " must have increasing maxima and non-decreasing scores.");
            }
            previousMax = max;
            previousScore = score;
        }
    }

    private JsonNode object(JsonNode value, String label) {
        if (value == null || !value.isObject()) throw invalid(label + " must be an object.");
        return value;
    }

    private String text(JsonNode value, String label) {
        if (value == null || !value.isTextual() || value.asText().isBlank()) {
            throw invalid(label + " must be a non-empty string.");
        }
        return value.asText().trim();
    }

    private int integer(JsonNode value, String label, int min, int max) {
        if (value == null || !value.isIntegralNumber()) throw invalid(label + " must be an integer.");
        int result = value.asInt();
        if (result < min || result > max) throw invalid(label + " is outside the allowed range.");
        return result;
    }

    private double number(JsonNode value, String label, double min, double max) {
        if (value == null || !value.isNumber()) throw invalid(label + " must be numeric.");
        double result = value.asDouble();
        if (!Double.isFinite(result) || result < min || result > max) {
            throw invalid(label + " is outside the allowed range.");
        }
        return result;
    }

    private InvalidRuleException invalid(String message) {
        return new InvalidRuleException(message);
    }

    public static class InvalidRuleException extends RuntimeException {
        public InvalidRuleException(String message) { super(message); }
    }
}
