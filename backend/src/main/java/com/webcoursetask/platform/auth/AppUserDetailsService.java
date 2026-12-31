package com.webcoursetask.platform.auth;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.userdetails.UserDetails;
import org.springframework.security.core.userdetails.UserDetailsService;
import org.springframework.security.core.userdetails.UsernameNotFoundException;
import org.springframework.stereotype.Service;

@Service
public class AppUserDetailsService implements UserDetailsService {
    private final JdbcTemplate jdbcTemplate;

    public AppUserDetailsService(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    @Override
    public UserDetails loadUserByUsername(String login) throws UsernameNotFoundException {
        return jdbcTemplate.query("""
                SELECT id, username, password_hash, display_name, role_code, status, credential_version
                FROM app.users
                WHERE lower(username) = lower(?)
                   OR lower(email) = lower(?)
                   OR phone = ?
                ORDER BY (lower(username)=lower(?)) DESC, id
                """,
                rs -> {
                    if (!rs.next()) {
                        throw new UsernameNotFoundException("Invalid credentials");
                    }
                    return new AppUserPrincipal(
                            rs.getLong("id"),
                            rs.getString("username"),
                            rs.getString("password_hash"),
                            rs.getString("display_name"),
                            RoleCode.valueOf(rs.getString("role_code")),
                            rs.getString("status"),
                            rs.getLong("credential_version")
                    );
                },
                login, login, login, login
        );
    }
}
