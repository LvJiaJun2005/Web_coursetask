package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import java.util.List;
import java.util.Map;
import static org.junit.jupiter.api.Assertions.*;

class PredictionMathTest {
    private final ObjectMapper json = new ObjectMapper();

    @Test void fiveFeatureWeightsAreAppliedAndFourValidFeaturesAreRenormalized() {
        Map<String,Double> weights=Map.of("F",.30,"R",.25,"W",.20,"T",.15,"A",.10);
        assertEquals(100d,PredictionMath.weightedScore(
            Map.of("F",100d,"R",100d,"W",100d,"T",100d,"A",100d),weights,4));
        assertEquals(100d,PredictionMath.weightedScore(
            Map.of("F",100d,"R",100d,"W",100d,"T",100d),weights,4));
        assertNull(PredictionMath.weightedScore(Map.of("F",100d,"R",100d,"W",100d),weights,4));
    }

    @Test void featureBandsAndRiskBandsAreMonotonic() throws Exception {
        var bands=json.readTree("[{\\"max\\":0,\\"score\\":0},{\\"max\\":1,\\"score\\":20},{\\"max\\":2,\\"score\\":40},{\\"max\\":3,\\"score\\":60},{\\"max\\":4,\\"score\\":80},{\\"max\\":999,\\"score\\":100}]");
        double previous=-1;
        for(long count=0;count<10;count++){
            double score=PredictionMath.bandScore(count,bands);
            assertTrue(score>=previous);
            previous=score;
        }
        var thresholds=json.readTree("{\\"MEDIUM\\":40,\\"HIGH\\":60,\\"CRITICAL\\":80}");
        assertEquals("LOW",PredictionMath.riskLevel(39.99,thresholds));
        assertEquals("MEDIUM",PredictionMath.riskLevel(40d,thresholds));
        assertEquals("HIGH",PredictionMath.riskLevel(60d,thresholds));
        assertEquals("CRITICAL",PredictionMath.riskLevel(80d,thresholds));
        assertEquals("OBSERVING",PredictionMath.riskLevel(null,thresholds));
    }

    @Test void repairQualityUsesRejectedRatioAndReworkBands() throws Exception {
        var bands=json.readTree("[{\\"max\\":0,\\"score\\":0},{\\"max\\":1,\\"score\\":50},{\\"max\\":99,\\"score\\":100}]");
        double oneRejected=PredictionMath.repairQualityScore(1,2,1,.7,.3,bands);
        double twoRejected=PredictionMath.repairQualityScore(2,2,2,.7,.3,bands);
        assertTrue(twoRejected>oneRejected);
        assertNull(PredictionMath.repairQualityScore(0,0,0,.7,.3,bands));
    }

    @Test void ma3ForecastAndBacktestExposeErrorAgainstPreviousPeriodBaseline() {
        var result=PredictionMath.forecast(List.of(1d,2d,3d,8d),3);
        assertEquals(13d/3d,result.forecastValue(),.001);
        assertEquals(6d,result.mae(),.001);
        assertEquals(5d,result.baselineMae(),.001);
        assertEquals(1,result.backtestSamples());
        assertNull(PredictionMath.forecast(List.of(1d,2d),3).forecastValue());
    }

    @Test void trendAnomalyUsesMeanPlusTwoStandardDeviationsAndZeroVarianceGuard() {
        assertTrue(PredictionMath.trendAnomaly(List.of(1L,2L,3L),8,2d,3,2));
        assertFalse(PredictionMath.trendAnomaly(List.of(1L,2L,3L),3,2d,3,2));
        assertTrue(PredictionMath.trendAnomaly(List.of(2L,2L,2L),4,2d,3,2));
        assertFalse(PredictionMath.trendAnomaly(List.of(2L,2L,2L),3,2d,3,2));
    }
}
