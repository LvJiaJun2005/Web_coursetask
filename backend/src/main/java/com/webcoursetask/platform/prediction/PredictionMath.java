package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public final class PredictionMath {
    private PredictionMath() {}

    public static double bandScore(long value, JsonNode bands) {
        if (value < 0 || bands == null || !bands.isArray() || bands.isEmpty())
            throw new IllegalArgumentException("Score bands are invalid.");
        for (JsonNode band : bands) {
            long max = band.path("max").asLong(Long.MAX_VALUE);
            if (value <= max) return boundedScore(band.path("score").asDouble(Double.NaN));
        }
        return boundedScore(bands.get(bands.size()-1).path("score").asDouble(Double.NaN));
    }

    public static Double weightedScore(Map<String,Double> scores, Map<String,Double> weights, int minimumValidFeatures) {
        if (minimumValidFeatures < 1) throw new IllegalArgumentException("Minimum feature count is invalid.");
        double numerator = 0d, denominator = 0d;
        int valid = 0;
        for (Map.Entry<String,Double> entry : scores.entrySet()) {
            Double score = entry.getValue();
            Double weight = weights.get(entry.getKey());
            if (score == null || weight == null) continue;
            numerator += boundedScore(score) * weight;
            denominator += weight;
            valid++;
        }
        if (valid < minimumValidFeatures || denominator <= 0d) return null;
        return round(numerator / denominator);
    }

    public static String riskLevel(Double score, JsonNode thresholds) {
        if (score == null) return "OBSERVING";
        double medium = thresholds.path("MEDIUM").asDouble(40d);
        double high = thresholds.path("HIGH").asDouble(60d);
        double critical = thresholds.path("CRITICAL").asDouble(80d);
        if (!(0d <= medium && medium < high && high < critical && critical <= 100d))
            throw new IllegalArgumentException("Risk thresholds are invalid.");
        if (score >= critical) return "CRITICAL";
        if (score >= high) return "HIGH";
        if (score >= medium) return "MEDIUM";
        return "LOW";
    }

    public static Double repairQualityScore(long rejectedRounds, long totalRounds,
        long reworkRounds, double rejectionRatioWeight, double reworkCountWeight, JsonNode reworkBands) {
        if (totalRounds <= 0 || rejectedRounds < 0 || rejectedRounds > totalRounds || reworkRounds < 0)
            return null;
        if (Math.abs(rejectionRatioWeight + reworkCountWeight - 1d) > 0.000001d)
            throw new IllegalArgumentException("Repair-quality weights must sum to one.");
        double rejectionScore = rejectedRounds * 100d / totalRounds;
        double reworkScore = bandScore(reworkRounds,reworkBands);
        return round(rejectionScore * rejectionRatioWeight + reworkScore * reworkCountWeight);
    }

    public static Double trendScore(long latest, double baseline, JsonNode growthBands, long zeroBaselineMinDelta) {
        if (latest < 0 || baseline < 0 || zeroBaselineMinDelta < 1) return null;
        if (baseline == 0d) return latest < zeroBaselineMinDelta ? 0d : bandScore(latest,growthBands);
        double growth = Math.max(0d,(latest-baseline) * 100d / baseline);
        return bandScore((long)Math.ceil(growth),growthBands);
    }

    public static Forecast forecast(List<Double> actuals, int historyPeriods) {
        if (historyPeriods < 1) throw new IllegalArgumentException("History period count is invalid.");
        if (actuals == null || actuals.size() < historyPeriods) return new Forecast(null,null,null,0);
        for (Double value : actuals) if (value == null || value < 0d || !Double.isFinite(value))
            throw new IllegalArgumentException("Forecast actuals must be finite and non-negative.");
        int start = actuals.size()-historyPeriods;
        double forecast = actuals.subList(start,actuals.size()).stream().mapToDouble(Double::doubleValue).average().orElse(0d);
        if (actuals.size() <= historyPeriods) return new Forecast(round(forecast),null,null,0);
        double absoluteError = 0d, baselineError = 0d;
        int samples = 0;
        for (int i=historyPeriods;i<actuals.size();i++) {
            double predicted = actuals.subList(i-historyPeriods,i).stream().mapToDouble(Double::doubleValue).average().orElse(0d);
            double previous = actuals.get(i-1);
            absoluteError += Math.abs(actuals.get(i)-predicted);
            baselineError += Math.abs(actuals.get(i)-previous);
            samples++;
        }
        return new Forecast(round(forecast),round(absoluteError/samples),round(baselineError/samples),samples);
    }

    public static boolean trendAnomaly(List<Long> previousPeriods, long current, double multiplier,
        long minimumEvents, long zeroStdDevMinDelta) {
        if (previousPeriods == null || previousPeriods.size() < 3 || current < minimumEvents
            || multiplier < 0d || zeroStdDevMinDelta < 1) return false;
        double mean = previousPeriods.stream().mapToDouble(Long::doubleValue).average().orElse(0d);
        double variance = previousPeriods.stream().mapToDouble(v -> Math.pow(v-mean,2d)).average().orElse(0d);
        double deviation = Math.sqrt(variance);
        if (deviation == 0d) return current >= mean + zeroStdDevMinDelta;
        return current > mean + multiplier * deviation;
    }

    public static double round(double value) {
        return Math.round(value*100d)/100d;
    }

    private static double boundedScore(double score) {
        if (!Double.isFinite(score) || score < 0d || score > 100d)
            throw new IllegalArgumentException("Feature score must be between 0 and 100.");
        return score;
    }

    public record Forecast(Double forecastValue, Double mae, Double baselineMae, int backtestSamples) {}
}
