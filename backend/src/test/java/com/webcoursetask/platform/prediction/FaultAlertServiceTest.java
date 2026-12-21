package com.webcoursetask.platform.prediction;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.notifications.NotificationService;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.ResultSetExtractor;
import org.springframework.jdbc.core.RowMapper;

import java.sql.ResultSet;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.contains;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class FaultAlertServiceTest {
    @Test
    void createsRegionTrendAndHighRateAlertsFromQualifyingForecastSnapshot() throws Exception {
        JdbcTemplate jdbc = mock(JdbcTemplate.class);
        NotificationService notifications = mock(NotificationService.class);
        ObjectMapper json = new ObjectMapper();
        FaultAlertService service = new FaultAlertService(jdbc, json,
            mock(RegionAuthorizationService.class), notifications);

        doAnswer(invocation -> {
            String sql = invocation.getArgument(0);
            if (sql.contains("app.prediction_snapshots")) {
                @SuppressWarnings("unchecked")
                RowMapper<Object> mapper = (RowMapper<Object>) invocation.getArgument(1);
                ResultSet rs = mock(ResultSet.class);
                when(rs.getLong("id")).thenReturn(900L);
                when(rs.getLong("target_region_id")).thenReturn(101L);
                when(rs.getObject("facility_category_id")).thenReturn(null);
                when(rs.getString("data_quality_status")).thenReturn("SUFFICIENT");
                when(rs.getString("details_json")).thenReturn(
                    "{\"trendAnomaly\":true,\"regionHighRate\":true,\"rateDeltaPer100\":500}");
                return List.of(mapper.mapRow(rs, 0));
            }
            return List.of();
        }).when(jdbc).query(anyString(), any(RowMapper.class), any(Object[].class));
        doAnswer(invocation -> null).when(jdbc)
            .query(anyString(), any(ResultSetExtractor.class), any(Object[].class));
        when(jdbc.queryForObject(contains("INSERT INTO app.fault_alerts"),
            eq(Long.class), any(Object[].class))).thenReturn(1001L, 1002L);
        when(jdbc.update(anyString(), any(Object[].class))).thenReturn(1);

        service.refreshRegionAlerts(77L, List.of(101L), null, 3L);

        org.mockito.ArgumentCaptor<Object[]> insertArguments =
            org.mockito.ArgumentCaptor.forClass(Object[].class);
        verify(jdbc, times(2)).queryForObject(contains("INSERT INTO app.fault_alerts"),
            eq(Long.class), insertArguments.capture());
        Set<String> alertTypes = insertArguments.getAllValues().stream()
            .map(arguments -> (String) arguments[6])
            .collect(Collectors.toSet());
        assertEquals(Set.of("REGION_TREND_ANOMALY", "REGION_HIGH_RATE"), alertTypes);

        for (Object[] arguments : insertArguments.getAllValues()) {
            JsonNode details = json.readTree((String) arguments[9]);
            assertTrue(details.path("forecastDetails").path("trendAnomaly").asBoolean());
            assertTrue(details.path("forecastDetails").path("regionHighRate").asBoolean());
        }
        verify(notifications, times(2)).notifyAlertAdmins(eq(101L), eq("FAULT_ALERT_CREATED"),
            anyString(), anyString(), anyLong(), anyString());
    }
}
