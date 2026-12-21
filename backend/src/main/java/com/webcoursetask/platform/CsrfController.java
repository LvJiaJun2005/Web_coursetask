package com.webcoursetask.platform;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;
import java.util.Map;
@RestController
public class CsrfController {
 @GetMapping("/api/auth/csrf")
 public Map<String,Boolean> csrf(CsrfToken token) { token.getToken(); return Map.of("data",true); }
}