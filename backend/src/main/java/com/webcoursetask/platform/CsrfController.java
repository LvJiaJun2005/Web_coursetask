package com.webcoursetask.platform;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

@RestController
public class CsrfController {

    @GetMapping("/api/auth/csrf")
    public Map<String, Boolean> csrf(CsrfToken token, HttpServletRequest request) {
        // Create an anonymous session so successful login can rotate its ID.
        request.getSession(true).setAttribute("CSRF_INITIALIZED", Boolean.TRUE);
        token.getToken();
        return Map.of("data", true);
    }
}
