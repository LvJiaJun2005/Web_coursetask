package com.webcoursetask.platform;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;
import java.util.Map;
@RestController
public class HealthController {
 private final JdbcTemplate jdbc;
 public HealthController(JdbcTemplate jdbc) { this.jdbc = jdbc; }
 @GetMapping("/api/health")
 public Map<String,Object> health() {
  String postgis = jdbc.queryForObject("select postgis_lib_version()", String.class);
  String schema = jdbc.queryForObject("select current_schema()", String.class);
  return Map.of("data", Map.of("application","UP","database","UP","postgisVersion",postgis,"currentSchema",schema));
 }
}