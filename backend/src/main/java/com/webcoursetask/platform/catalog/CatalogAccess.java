package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.Map;

@Component
public class CatalogAccess {
    final JdbcTemplate jdbc;
    final RegionAuthorizationService authorization;
    final ObjectMapper json;

    public CatalogAccess(JdbcTemplate jdbc,RegionAuthorizationService authorization,ObjectMapper json) {
        this.jdbc=jdbc;this.authorization=authorization;this.json=json;
    }

    void read(AppUserPrincipal actor,String permission) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.BUSINESS_ADMIN || !authorization.hasPermission(actor.id(),permission))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Catalog permission required.");
    }

    void write(AppUserPrincipal actor,String permission) {
        authorization.lockIdentityWrites();
        read(actor,permission);
    }

    void region(AppUserPrincipal actor,long region,String permission) {
        if(!authorization.canAccessRegion(actor.id(),region,permission))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
    }

    void campus(AppUserPrincipal actor,String permission) {
        if(!authorization.hasCampusPermission(actor.id(),permission))
            throw new RegionAuthorizationService.RegionAccessDeniedException("Campus-wide permission required.");
    }

    void audit(AppUserPrincipal actor,String action,String type,long id,String reason) {
        jdbc.update("""
          INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
          VALUES (?,?,?,?,'SUCCESS',jsonb_build_object('reason',?) || ?::jsonb || coalesce(
           case ?::text
            when 'FACILITY' then (select jsonb_build_object('facility',facility_no||' · '||name,'status',status,'regionId',region_id,'location',location_text) ||
               coalesce((select jsonb_build_object('oldName',snapshot->>'name','oldLocation',snapshot->>'locationText','oldStatus',snapshot->>'status','oldRegion',snapshot->>'regionId')
                 from app.facility_history where facility_id=f.id and version<f.row_version order by version desc limit 1),'{}'::jsonb)
               from app.facilities f where f.id=?)
            when 'REGION' then (select jsonb_build_object('area',region_name,'code',region_code,'status',status) from app.regions where id=?)
            when 'FACILITY_CATEGORY' then (select jsonb_build_object('category',name,'code',code,'status',status) from app.facility_categories where id=?)
            when 'FAULT_CATEGORY' then (select jsonb_build_object('category',name,'versionNo',version,'status',status) from app.fault_category_versions where category_id=? order by version desc limit 1)
            when 'REGION_FAULT_CATEGORY' then (select jsonb_build_object('code',code,'regionId',region_id,'versionNo',current_version) from app.region_fault_categories where id=?)
           end,'{}'::jsonb))
          """,actor.id(),action,type,Long.toString(id),reason, com.webcoursetask.platform.auth.AuthAuditService.context(),type,id,id,id,id,id);
    }

    boolean exists(String sql,Object... args) {
        return Boolean.TRUE.equals(jdbc.query(sql,rs->rs.next()&&rs.getBoolean(1),args));
    }

    static String required(String text,int max) {
        if(text==null||text.isBlank()||text.trim().length()>max||text.chars().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("Required text is invalid.");
        return text.trim();
    }

    static String optional(String text,int max) {
        return text==null||text.isBlank()?null:required(text,max);
    }

    static String code(String value) {
        if(value==null||!value.matches("[A-Z][A-Z0-9_]{1,63}")) throw new IllegalArgumentException("Invalid catalog code.");
        return value;
    }

    static long version(String value) {
        if(value==null||value.isBlank()) throw new CatalogPreconditionException();
        if(!value.matches("\"[0-9]{1,18}\"")) throw new IllegalArgumentException("A strong numeric If-Match is required.");
        return Long.parseLong(value.substring(1,value.length()-1));
    }

    static void compare(long current,String expected) {
        if(current!=version(expected)) throw new CatalogConflictException();
    }

    static void confirm(boolean confirmed) {
        if(!confirmed) throw new IllegalArgumentException("Explicit confirmation required.");
    }

    String serialize(Object body) {
        try{return json.writeValueAsString(body);}catch(Exception ex){throw new IllegalArgumentException("Invalid payload.");}
    }

    String fingerprint(Object payload) {
        try{return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(serialize(payload).getBytes(StandardCharsets.UTF_8)));}
        catch(java.security.NoSuchAlgorithmException ex){throw new IllegalStateException(ex);}
    }

    Long replay(AppUserPrincipal actor,String action,String key,String fingerprint) {
        if(key==null||!key.matches("[A-Za-z0-9._:-]{8,80}")) throw new IllegalArgumentException("Idempotency-Key required.");
        return jdbc.query("""
          SELECT resource_id,fingerprint FROM app.catalog_idempotency
          WHERE actor_id=? AND action=? AND request_key=?
          """,rs->{
            if(!rs.next())return null;
            if(!rs.getString("fingerprint").equals(fingerprint))throw new CatalogConflictException();
            return rs.getLong("resource_id");
          },actor.id(),action,key);
    }

    void remember(AppUserPrincipal actor,String action,String key,String fingerprint,long id) {
        jdbc.update("INSERT INTO app.catalog_idempotency(actor_id,action,request_key,fingerprint,resource_id) VALUES (?,?,?,?,?)",
            actor.id(),action,key,fingerprint,id);
    }

    Map<String,Long> receipt(long id){return Map.of("id",id);}

    public static class CatalogConflictException extends RuntimeException {}
    public static class CatalogPreconditionException extends RuntimeException {}
    public static class CatalogNotFoundException extends RuntimeException {}
}
