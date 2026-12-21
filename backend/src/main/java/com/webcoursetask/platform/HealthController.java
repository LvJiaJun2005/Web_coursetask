package com.webcoursetask.platform;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

@RestController
public class HealthController {

    private final JdbcTemplate jdbc;

    public HealthController(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    @org.springframework.beans.factory.annotation.Autowired
    private org.springframework.core.env.Environment environment;

    @GetMapping("/api/health")
    public Map<String, Object> health() {
        // PostGIS is installed in the public schema; qualify it because the app search_path is app.
        String postgis = jdbc.queryForObject("SELECT public.postgis_lib_version()", String.class);
        String schema = jdbc.queryForObject("SELECT current_schema()", String.class);
        if(environment.matchesProfiles("prod")) return Map.of("data",Map.of("application","UP"));
        return Map.of(
                "data",
                Map.of(
                        "application", "UP",
                        "database", "UP",
                        "postgisVersion", postgis,
                        "currentSchema", schema
                )
        );
    }
}
