package com.webcoursetask.platform.auth;

import jakarta.servlet.http.*;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;
import org.springframework.web.method.HandlerMethod;
import org.springframework.web.servlet.*;
import org.springframework.web.servlet.config.annotation.*;
import java.util.Map;

@Component
public class FailedWriteAudit implements WebMvcConfigurer, HandlerInterceptor {
    private final JdbcTemplate db;
    public FailedWriteAudit(JdbcTemplate db) { this.db = db; }
    @Override public void addInterceptors(InterceptorRegistry registry) {
        registry.addInterceptor(this).addPathPatterns("/api/**");
    }
    @Override public void afterCompletion(HttpServletRequest request, HttpServletResponse response,
                                          Object handler, Exception error) {
        if (!(handler instanceof HandlerMethod method) || !java.util.Set.of("POST","PUT","PATCH","DELETE").contains(request.getMethod())) return;
        int status = error == null ? response.getStatus() : 500;
        var auth = SecurityContextHolder.getContext().getAuthentication();
        if (status < 400 || auth == null || !(auth.getPrincipal() instanceof AppUserPrincipal user)
                || method.getBeanType()==AuthController.class) return;
        String group = switch (method.getBeanType().getPackageName().substring(method.getBeanType().getPackageName().lastIndexOf('.')+1)) {
            case "workorders" -> "WORK_ORDER";
            case "reports" -> "FAULT_REPORT";
            case "prediction" -> "PREDICTION";
            case "catalog" -> method.getBeanType().getSimpleName().contains("Qualification")?"TECHNICIAN":"FACILITY";
            case "auth" -> method.getBeanType()==FactorController.class?"SECURITY":"USER";
            case "users","qualifications" -> "USER";
            default -> null;
        };
        if (group==null) return;
        var ids = new com.fasterxml.jackson.databind.ObjectMapper().createObjectNode();
        if (request.getAttribute(HandlerMapping.URI_TEMPLATE_VARIABLES_ATTRIBUTE) instanceof Map<?,?> params)
            for (String key : java.util.List.of("workOrderId","reportId","regionId","assignmentId","userId","facilityId","id"))
                if (params.get(key) instanceof String value && value.matches("[0-9]{1,18}")) ids.put(key,value);
        ids.put("httpStatus",status);
        db.update("""
          insert into app.audit_events(actor_user_id,action_code,resource_type,outcome,details)
          values(?,?,'WRITE_REQUEST',?,?::jsonb || ?::jsonb)
          """, user.id(),group+"_WRITE_FAILED",status==403?"DENIED":"FAILURE",ids.toString(),AuthAuditService.context());
    }
}
