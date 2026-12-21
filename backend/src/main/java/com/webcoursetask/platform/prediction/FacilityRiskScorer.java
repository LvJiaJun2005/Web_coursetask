package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import org.springframework.stereotype.Component;

import java.time.DayOfWeek;
import java.time.Instant;
import java.time.LocalDate;
import java.time.YearMonth;
import java.time.ZoneId;
import java.time.temporal.ChronoUnit;
import java.time.temporal.TemporalAdjusters;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;

@Component
public final class FacilityRiskScorer {
    private final ZoneId zone;

    public FacilityRiskScorer(@org.springframework.beans.factory.annotation.Value("\u0024{gis.time-zone:Asia/Shanghai}") String timeZone) {
        this.zone = ZoneId.of(timeZone);
    }

    public record FacilityProfile(long id, long regionId, long categoryId, String categoryCode,
                                  LocalDate installedOn, Instant createdAt) {}
    public record WorkOrderEvent(Instant createdAt, long faultCategoryId) {}
    public record RepairMetrics(long totalRounds, long rejectedRounds, long reworkRounds) {}
    public record PeriodCount(LocalDate periodStart, long eventCount) {}
    public record Result(Map<String,Object> features, Map<String,Double> featureScores,
                         Map<String,Double> appliedWeights, List<String> missingFeatures,
                         Double riskScore, String riskLevel, String dataQualityStatus,
                         int observationDays, long sampleCount, String periodType,
                         LocalDate periodStart, LocalDate periodEnd) {}

    public Instant earliestRequiredEventStart(JsonNode rule, Instant cutoff) {
        JsonNode settings = rule.path("featureSettings");
        int fDays = settings.path("F").path("windowDays").asInt(90);
        int rDays = settings.path("R").path("windowDays").asInt(30);
        int wDays = settings.path("W").path("windowDays").asInt(90);
        PeriodPlan trend = periodPlan(settings.path("T"), cutoff);
        Instant earliest = cutoff.minus(Math.max(fDays, Math.max(rDays, wDays)), ChronoUnit.DAYS);
        return trend.start().atStartOfDay(zone).toInstant().isBefore(earliest)
            ? trend.start().atStartOfDay(zone).toInstant() : earliest;
    }

    public Instant repairWindowStart(JsonNode rule, Instant cutoff) {
        int days = rule.path("featureSettings").path("W").path("windowDays").asInt(90);
        return cutoff.minus(days, ChronoUnit.DAYS);
    }

    public Result score(FacilityProfile facility, List<WorkOrderEvent> events,
                        RepairMetrics repairs, JsonNode rule, Instant cutoff) {
        JsonNode settings = rule.path("featureSettings");
        JsonNode weightsNode = rule.path("featureWeights");
        JsonNode f = settings.path("F");
        JsonNode r = settings.path("R");
        JsonNode w = settings.path("W");
        JsonNode t = settings.path("T");
        JsonNode a = settings.path("A");

        LocalDate cutoffDate = cutoff.atZone(zone).toLocalDate();
        int observationDays = (int)Math.max(0L,
            ChronoUnit.DAYS.between(facility.createdAt().atZone(zone).toLocalDate(), cutoffDate));
        int minimumObservationDays = rule.path("minimumObservationDays").asInt(90);

        Map<String,Double> configuredWeights = new LinkedHashMap<>();
        for (String feature : List.of("F","R","W","T","A")) {
            configuredWeights.put(feature, weightsNode.path(feature).asDouble());
        }

        Map<String,Object> features = new LinkedHashMap<>();
        Map<String,Double> scores = new LinkedHashMap<>();
        List<String> missing = new ArrayList<>();

        int fWindow = f.path("windowDays").asInt(90);
        Instant fStart = cutoff.minus(fWindow, ChronoUnit.DAYS);
        long faultCount = events.stream().filter(e -> inWindow(e.createdAt(), fStart, cutoff)).count();
        Map<String,Object> fDetails = new LinkedHashMap<>();
        fDetails.put("windowDays", fWindow);
        fDetails.put("validObservationDays", observationDays);
        fDetails.put("faultWorkOrderCount", faultCount);
        if (observationDays >= fWindow) {
            scores.put("F", PredictionMath.bandScore(faultCount, f.path("scoreBands")));
        } else {
            missing.add("F");
        }
        features.put("F", fDetails);

        int rWindow = r.path("windowDays").asInt(30);
        Instant rStart = cutoff.minus(rWindow, ChronoUnit.DAYS);
        Map<Long,Long> categoryCounts = new LinkedHashMap<>();
        events.stream().filter(e -> inWindow(e.createdAt(), rStart, cutoff))
            .forEach(e -> categoryCounts.merge(e.faultCategoryId(), 1L, Long::sum));
        long sameCategoryNewWorkOrderCount = categoryCounts.values().stream().mapToLong(Long::longValue).max().orElse(0L);
        Map<String,Object> rDetails = new LinkedHashMap<>();
        rDetails.put("windowDays", rWindow);
        rDetails.put("sameFacilitySameFaultCategoryNewWorkOrderCount", sameCategoryNewWorkOrderCount);
        rDetails.put("faultCategoryEventCounts", categoryCounts);
        if (observationDays >= rWindow) {
            scores.put("R", PredictionMath.bandScore(sameCategoryNewWorkOrderCount, r.path("scoreBands")));
        } else {
            missing.add("R");
        }
        features.put("R", rDetails);

        int wWindow = w.path("windowDays").asInt(90);
        Map<String,Object> wDetails = new LinkedHashMap<>();
        wDetails.put("windowDays", wWindow);
        wDetails.put("totalReviewedRepairRounds", repairs.totalRounds());
        wDetails.put("rejectedRepairRounds", repairs.rejectedRounds());
        wDetails.put("reworkRequiredRounds", repairs.reworkRounds());
        wDetails.put("rejectionRatio", repairs.totalRounds() == 0 ? null :
            PredictionMath.round(repairs.rejectedRounds() * 100d / repairs.totalRounds()));
        if (observationDays >= wWindow && repairs.totalRounds() > 0) {
            scores.put("W", PredictionMath.repairQualityScore(
                repairs.rejectedRounds(), repairs.totalRounds(), repairs.reworkRounds(),
                w.path("rejectionRatioWeight").asDouble(),
                w.path("reworkCountWeight").asDouble(),
                w.path("reworkScoreBands")));
        } else {
            missing.add("W");
        }
        features.put("W", wDetails);

        PeriodPlan trend = periodPlan(t, cutoff);
        int historyPeriods = t.path("historyPeriods").asInt(3);
        boolean trendObserved = !facility.createdAt().isAfter(trend.start().atStartOfDay(zone).toInstant());
        List<PeriodCount> periodCounts = countPeriods(events, trend, historyPeriods + 1);
        Map<String,Object> tDetails = new LinkedHashMap<>();
        tDetails.put("periodType", trend.periodType());
        tDetails.put("historyPeriods", historyPeriods);
        tDetails.put("completePeriods", periodCounts.stream().map(p -> Map.of(
            "periodStart", p.periodStart().toString(), "eventCount", p.eventCount())).toList());
        if (trendObserved && periodCounts.size() == historyPeriods + 1) {
            double baseline = periodCounts.subList(0, historyPeriods).stream()
                .mapToLong(PeriodCount::eventCount).average().orElse(0d);
            long latest = periodCounts.getLast().eventCount();
            tDetails.put("latestCompletePeriodCount", latest);
            tDetails.put("previousPeriodsAverage", PredictionMath.round(baseline));
            scores.put("T", PredictionMath.trendScore(latest, baseline,
                t.path("growthBands"), t.path("zeroBaselineMinDelta").asLong(2)));
        } else {
            tDetails.put("latestCompletePeriodCount", null);
            tDetails.put("previousPeriodsAverage", null);
            missing.add("T");
        }
        features.put("T", tDetails);

        JsonNode categoryProfile = a.path("categoryProfiles").path(facility.categoryCode());
        Map<String,Object> aDetails = new LinkedHashMap<>();
        aDetails.put("installedOn", facility.installedOn() == null ? null : facility.installedOn().toString());
        aDetails.put("categoryCode", facility.categoryCode());
        if (facility.installedOn() != null && !facility.installedOn().isAfter(cutoffDate)
            && categoryProfile.isObject()) {
            double referenceLifeYears = categoryProfile.path("referenceLifeYears").asDouble();
            double categoryRiskScore = categoryProfile.path("categoryRiskScore").asDouble();
            double ageYears = ChronoUnit.DAYS.between(facility.installedOn(), cutoffDate) / 365.2425d;
            double ageScore = Math.min(100d, ageYears / referenceLifeYears * 100d);
            double ageWeight = a.path("ageWeight").asDouble();
            double categoryWeight = a.path("categoryRiskWeight").asDouble();
            double categoryAgeScore = PredictionMath.round(ageScore * ageWeight + categoryRiskScore * categoryWeight);
            aDetails.put("ageYears", PredictionMath.round(ageYears));
            aDetails.put("referenceLifeYears", referenceLifeYears);
            aDetails.put("ageScore", PredictionMath.round(ageScore));
            aDetails.put("categoryRiskScore", categoryRiskScore);
            aDetails.put("ageWeight", ageWeight);
            aDetails.put("categoryRiskWeight", categoryWeight);
            scores.put("A", categoryAgeScore);
        } else {
            aDetails.put("missingReason", facility.installedOn() == null
                ? "INSTALLATION_DATE_MISSING"
                : facility.installedOn().isAfter(cutoffDate) ? "INSTALLATION_DATE_AFTER_CUTOFF"
                : "CATEGORY_LIFE_PROFILE_MISSING");
            missing.add("A");
        }
        features.put("A", aDetails);

        int minimumValidFeatures = rule.path("minimumValidFeatures").asInt(4);
        boolean observationSufficient = observationDays >= minimumObservationDays;
        Double riskScore = observationSufficient
            ? PredictionMath.weightedScore(scores, configuredWeights, minimumValidFeatures)
            : null;

        double validWeightTotal = scores.keySet().stream().mapToDouble(configuredWeights::get).sum();
        Map<String,Double> appliedWeights = new LinkedHashMap<>();
        if (validWeightTotal > 0d) {
            for (String feature : scores.keySet()) {
                appliedWeights.put(feature, PredictionMath.round(configuredWeights.get(feature) / validWeightTotal));
            }
        }
        features.put("observationDays", observationDays);
        features.put("minimumObservationDays", minimumObservationDays);
        features.put("observationPeriodSufficient", observationSufficient);
        features.put("validFeatureCount", scores.size());
        features.put("minimumValidFeatures", minimumValidFeatures);
        features.put("configuredWeights", configuredWeights);
        features.put("appliedWeights", appliedWeights);
        features.put("scoreIsProbability", false);

        String riskLevel = PredictionMath.riskLevel(riskScore, rule.path("riskThresholds"));
        String quality = riskScore == null ? "INSUFFICIENT" : "SUFFICIENT";
        int periodDays = Math.max(minimumObservationDays,
            Math.max(fWindow, Math.max(rWindow, wWindow)));
        LocalDate periodStart = cutoffDate.minusDays(periodDays);
        return new Result(features, scores, appliedWeights, List.copyOf(new LinkedHashSet<>(missing)),
            riskScore, riskLevel, quality, observationDays, faultCount, trend.periodType(),
            periodStart, cutoffDate);
    }

    private List<PeriodCount> countPeriods(List<WorkOrderEvent> events, PeriodPlan plan, int count) {
        Map<LocalDate,Long> counts = new LinkedHashMap<>();
        for (WorkOrderEvent event : events) {
            LocalDate eventDate = event.createdAt().atZone(zone).toLocalDate();
            LocalDate bucket = periodStart(eventDate, plan.periodType());
            if (!bucket.isBefore(plan.start()) && bucket.isBefore(plan.end())) {
                counts.merge(bucket, 1L, Long::sum);
            }
        }
        List<PeriodCount> result = new ArrayList<>();
        for (int i = 0; i < count; i++) {
            LocalDate start = shiftPeriod(plan.start(), plan.periodType(), i);
            result.add(new PeriodCount(start, counts.getOrDefault(start, 0L)));
        }
        return List.copyOf(result);
    }

    private PeriodPlan periodPlan(JsonNode settings, Instant cutoff) {
        String type = settings.path("periodType").asText("MONTH").trim().toUpperCase();
        if (!List.of("WEEK","MONTH").contains(type)) throw new IllegalArgumentException("Trend period type must be WEEK or MONTH.");
        int history = settings.path("historyPeriods").asInt(3);
        LocalDate cutoffDate = cutoff.atZone(zone).toLocalDate();
        LocalDate currentStart = periodStart(cutoffDate, type);
        LocalDate start = shiftPeriod(currentStart, type, -(history + 1));
        return new PeriodPlan(type, start, currentStart);
    }

    private LocalDate periodStart(LocalDate date, String type) {
        return "WEEK".equals(type)
            ? date.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
            : date.withDayOfMonth(1);
    }

    private LocalDate shiftPeriod(LocalDate date, String type, int amount) {
        return "WEEK".equals(type) ? date.plusWeeks(amount) : YearMonth.from(date).plusMonths(amount).atDay(1);
    }

    private boolean inWindow(Instant value, Instant start, Instant end) {
        return !value.isBefore(start) && value.isBefore(end);
    }

    private record PeriodPlan(String periodType, LocalDate start, LocalDate end) {}
}
