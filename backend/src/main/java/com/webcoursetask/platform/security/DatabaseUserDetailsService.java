package com.webcoursetask.platform.security;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.core.userdetails.UserDetailsService;
import org.springframework.security.core.userdetails.UsernameNotFoundException;
import org.springframework.stereotype.Service;

import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

@Service
public class DatabaseUserDetailsService implements UserDetailsService {

    private final JdbcTemplate jdbcTemplate;

    public DatabaseUserDetailsService(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    @Override
    public AccountPrincipal loadUserByUsername(String username) throws UsernameNotFoundException {
        List<AccountPrincipal> accounts = jdbcTemplate.query("""
                SELECT u.id, u.username, u.password_hash, u.display_name,
                       r.role_code, u.session_version, u.status, u.locked_until
                FROM app.sys_user u
                JOIN app.sys_role r ON r.id = u.role_id
                WHERE LOWER(u.username) = LOWER(?)
                """, this::mapAccount, username);

        if (accounts.isEmpty()) {
            throw new UsernameNotFoundException("Account not found");
        }

        AccountPrincipal account = accounts.getFirst();
        List<SimpleGrantedAuthority> authorities = new ArrayList<>();
        authorities.add(new SimpleGrantedAuthority("ROLE_" + account.roleCode()));

        List<String> permissionCodes = jdbcTemplate.query("""
                SELECT p.permission_code
                FROM app.sys_role_permission rp
                JOIN app.sys_permission p ON p.id = rp.permission_id
                JOIN app.sys_role r ON r.id = rp.role_id
                WHERE r.role_code = ?
                """, (rs, rowNum) -> rs.getString(1), account.roleCode());
        permissionCodes.forEach(code -> authorities.add(new SimpleGrantedAuthority(code)));

        return new AccountPrincipal(
                account.userId(),
                account.username(),
                account.passwordHash(),
                account.displayName(),
                account.roleCode(),
                account.sessionVersion(),
                account.accountStatus(),
                account.lockedUntil(),
                authorities
        );
    }

    private AccountPrincipal mapAccount(ResultSet rs, int rowNum) throws SQLException {
        java.sql.Timestamp locked = rs.getTimestamp("locked_until");
        Instant lockedUntil = locked == null ? null : locked.toInstant();
        return new AccountPrincipal(
                rs.getLong("id"),
                rs.getString("username"),
                rs.getString("password_hash"),
                rs.getString("display_name"),
                rs.getString("role_code"),
                rs.getLong("session_version"),
                rs.getString("status"),
                lockedUntil,
                List.of()
        );
    }
}
