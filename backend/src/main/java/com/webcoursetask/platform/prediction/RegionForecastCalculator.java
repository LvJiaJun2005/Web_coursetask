package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import org.springframework.stereotype.Component;

import java.time.DayOfWeek;
import java.time.LocalDate;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@Component
public final class RegionForecastCalculator {
    public record PeriodData(LocalDate periodStart, LocalDate periodEnd, long eventCount,
                             long activeFacilityCount, long verifiedCoordinateCount) {}
    public record Result(Double forecastValue, Double previousPeriodValue, Double mae,
                         Double baselineMae, int backtestSamples, long sampleCount,
                         int observationDays, Double unitFaultRatePer100,
                         Double dataCoverageRate, boolean trendAnomaly,
                         boolean regionHighRate, Double rateDeltaPer100,
                         String dataQualityStatus, List<String> missingFeatures,
                         List<Map<String,Object>> actualPeriods,
                         Map<String,Object> features, Map<String,Object> forecastDetails,
                         LocalDate periodStart, LocalDate periodEnd, String periodType) {}

    public Result calculate(List<PeriodData> history, String periodType,
                            LocalDate targetPeriodStart, LocalDate targetPeriodEnd,
                            JsonNode forecastConfig) {
        String type = periodType == null ? "" : periodType.trim().toUpperCase();
        if (!List.of("WEEK","MONTH").contains(type))
            throw new IllegalArgumentException("Region forecast period type must be WEEK or MONTH.");
        if (targetPeriodStart == null || targetPeriodEnd == null || !targetPeriodEnd.isAfter(targetPeriodStart))
            throw new IllegalArgumentException("Region forecast target period is invalid.");
        int historyPeriods = forecastConfig.path("historyPeriods").asInt(3);
        if (historyPeriods < 3) throw new IllegalArgumentException("Region MA(3) requires at least three history periods.");

        List<PeriodData> ordered = history == null ? List.of() : history.stream()
            .sorted(java.util.Comparator.comparing(PeriodData::periodStart)).toList();
        validatePeriods(ordered, type);
        if (ordered.stream().anyMatch(period -> period.periodEnd().isAfter(targetPeriodStart)))
            throw new IllegalArgumentException(
                "Historical region forecast periods must end no later than the target period start.");

        List<PeriodData> suffix = trailingCompletePeriods(ordered);
        List<String> missing = new ArrayList<>();
        if (suffix.size() < historyPeriods) missing.add("THREE_COMPLETE_PERIODS_REQUIRED");

        List<Double> actuals = suffix.stream().map(p -> (double)p.eventCount()).toList();
        PredictionMath.Forecast forecast = suffix.size() >= historyPeriods
            ? PredictionMath.forecast(actuals, historyPeriods)
            : new PredictionMath.Forecast(null,null,null,0);

        PeriodData latest = suffix.isEmpty() ? null : suffix.getLast();
        Double previousPeriodValue = latest == null ? null : (double)latest.eventCount();
        Double unitRate = latest == null ? null :
            PredictionMath.round(latest.eventCount() * 100d / latest.activeFacilityCount());
        Double coverageRate = latest == null ? null :
            PredictionMath.round(latest.verifiedCoordinateCount() * 100d / latest.activeFacilityCount());

        boolean trendAnomaly = false;
        boolean regionHighRate = false;
        Double rateDelta = null;
        Double previousRateAverage = null;
        if (suffix.size() >= historyPeriods + 1) {
            List<Long> previousThree = suffix.subList(suffix.size()-4,suffix.size()-1)
                .stream().map(PeriodData::eventCount).toList();
            trendAnomaly = PredictionMath.trendAnomaly(previousThree, latest.eventCount(),
                forecastConfig.path("trendStdDevMultiplier").asDouble(2d),
                forecastConfig.path("minimumTrendEvents").asLong(3),
                forecastConfig.path("zeroStdDevMinDelta").asLong(2));
            double baselineRate = suffix.subList(suffix.size()-4,suffix.size()-1).stream()
                .mapToDouble(p -> p.eventCount() * 100d / p.activeFacilityCount()).average().orElse(0d);
            previousRateAverage = PredictionMath.round(baselineRate);
            rateDelta = PredictionMath.round(unitRate - baselineRate);
            regionHighRate = rateDelta >= forecastConfig.path("minimumRateDeltaPer100").asDouble(2d);
        }

        long sampleCount = suffix.stream().mapToLong(PeriodData::eventCount).sum();
        int observationDays = suffix.isEmpty() ? 0 :
            (int)Math.max(0L, ChronoUnit.DAYS.between(suffix.getFirst().periodStart(), targetPeriodStart));
        String quality = forecast.forecastValue() == null ? "INSUFFICIENT" : "SUFFICIENT";

        List<Map<String,Object>> actualPeriodDetails = new ArrayList<>();
        for (PeriodData period : suffix) {
            Map<String,Object> item = new LinkedHashMap<>();
            item.put("periodStart",period.periodStart().toString());
            item.put("periodEnd",period.periodEnd().toString());
            item.put("eventCount",period.eventCount());
            item.put("activeFacilityCount",period.activeFacilityCount());
            item.put("unitFaultRatePer100",PredictionMath.round(period.eventCount()*100d/period.activeFacilityCount()));
            item.put("verifiedCoordinateCount",period.verifiedCoordinateCount());
            item.put("dataCoverageRate",PredictionMath.round(period.verifiedCoordinateCount()*100d/period.activeFacilityCount()));
            actualPeriodDetails.add(item);
        }

        Map<String,Object> features = new LinkedHashMap<>();
        features.put("model","MA3");
        features.put("periodType",type);
        features.put("actualPeriods",actualPeriodDetails);
        features.put("activeFacilityCount",latest == null ? null : latest.activeFacilityCount());
        features.put("unitFaultRatePer100",unitRate);
        features.put("verifiedCoordinateCount",latest == null ? null : latest.verifiedCoordinateCount());
        features.put("dataCoverageRate",coverageRate);
        features.put("observationPeriodCount",suffix.size());

        Map<String,Object> details = new LinkedHashMap<>();
        details.put("model","MA3");
        details.put("historyPeriods",historyPeriods);
        details.put("forecastValue",forecast.forecastValue());
        details.put("previousPeriodValue",previousPeriodValue);
        details.put("mae",forecast.mae());
        details.put("baselineMae",forecast.baselineMae());
        details.put("backtestSamples",forecast.backtestSamples());
        details.put("unitFaultRatePer100",unitRate);
        details.put("dataCoverageRate",coverageRate);
        details.put("previousThreePeriodsAverageRate",previousRateAverage);
        details.put("rateDeltaPer100",rateDelta);
        details.put("trendAnomaly",trendAnomaly);
        details.put("regionHighRate",regionHighRate);

        return new Result(forecast.forecastValue(),previousPeriodValue,forecast.mae(),
            forecast.baselineMae(),forecast.backtestSamples(),sampleCount,observationDays,
            unitRate,coverageRate,trendAnomaly,regionHighRate,rateDelta,quality,List.copyOf(missing),
            List.copyOf(actualPeriodDetails),features,details,targetPeriodStart,targetPeriodEnd,type);
    }

    private List<PeriodData> trailingCompletePeriods(List<PeriodData> periods) {
        List<PeriodData> result = new ArrayList<>();
        for (int i=periods.size()-1;i>=0;i--) {
            PeriodData current = periods.get(i);
            if (current.activeFacilityCount() <= 0) break;
            result.add(0,current);
        }
        return List.copyOf(result);
    }

    private void validatePeriods(List<PeriodData> periods, String type) {
        PeriodData previous = null;
        for (PeriodData period : periods) {
            if (period.periodStart() == null || period.periodEnd() == null
                || !period.periodEnd().isAfter(period.periodStart())
                || period.eventCount() < 0 || period.activeFacilityCount() < 0
                || period.verifiedCoordinateCount() < 0
                || period.verifiedCoordinateCount() > period.activeFacilityCount()) {
                throw new IllegalArgumentException("Region forecast period data is invalid.");
            }
            LocalDate expectedEnd = "WEEK".equals(type)
                ? period.periodStart().plusWeeks(1) : period.periodStart().plusMonths(1);
            if (!expectedEnd.equals(period.periodEnd()))
                throw new IllegalArgumentException("Region forecast period boundaries are invalid.");
            if ("WEEK".equals(type) && period.periodStart().getDayOfWeek()!=DayOfWeek.MONDAY)
                throw new IllegalArgumentException("Weekly forecast periods must start on Monday.");
            if (previous != null) {
                LocalDate expected = "WEEK".equals(type)
                    ? previous.periodStart().plusWeeks(1) : previous.periodStart().plusMonths(1);
                if (!expected.equals(period.periodStart()) || !previous.periodEnd().equals(period.periodStart()))
                    throw new IllegalArgumentException("Region forecast periods must be contiguous and complete.");
            }
            previous = period;
        }
    }
}
