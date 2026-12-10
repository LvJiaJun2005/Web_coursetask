package com.webcoursetask.platform.auth;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import java.sql.Array;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

@Service
public class RegionAuthorizationService {
 private final JdbcTemplate jdbcTemplate;
 public RegionAuthorizationService(JdbcTemplate jdbcTemplate){this.jdbcTemplate=jdbcTemplate;}

 public boolean hasPermission(long userId,String permissionCode){
  Boolean allowed=jdbcTemplate.query("""
   SELECT EXISTS(SELECT 1 FROM app.region_grants g
    WHERE g.grantee_admin_user_id=? AND g.revoked_at IS NULL
     AND g.valid_from<=CURRENT_TIMESTAMP AND (g.valid_to IS NULL OR g.valid_to>CURRENT_TIMESTAMP)
     AND ('*'=ANY(g.permission_codes) OR ?=ANY(g.permission_codes)))
   """,rs->rs.next()&&rs.getBoolean(1),userId,permissionCode);
  return Boolean.TRUE.equals(allowed);
 }

 public boolean isCampusAdministrator(long userId){
  Boolean allowed=jdbcTemplate.query("""
   SELECT EXISTS(SELECT 1 FROM app.region_grants WHERE grantee_admin_user_id=?
    AND scope_type='CAMPUS' AND revoked_at IS NULL
    AND valid_from<=CURRENT_TIMESTAMP AND (valid_to IS NULL OR valid_to>CURRENT_TIMESTAMP))
   """,rs->rs.next()&&rs.getBoolean(1),userId);
  return Boolean.TRUE.equals(allowed);
 }

 public boolean canAccessRegion(long userId,long regionId){
  Boolean allowed=jdbcTemplate.query("""
   WITH RECURSIVE granted_regions(id) AS (
    SELECT region_id FROM app.region_grants WHERE grantee_admin_user_id=? AND scope_type='REGION'
     AND revoked_at IS NULL AND valid_from<=CURRENT_TIMESTAMP AND (valid_to IS NULL OR valid_to>CURRENT_TIMESTAMP)
    UNION
    SELECT child.id FROM app.regions child JOIN granted_regions parent ON child.parent_id=parent.id
     WHERE child.status='ACTIVE'
   )
   SELECT EXISTS(SELECT 1 FROM app.region_grants WHERE grantee_admin_user_id=? AND scope_type='CAMPUS'
      AND revoked_at IS NULL AND valid_from<=CURRENT_TIMESTAMP AND (valid_to IS NULL OR valid_to>CURRENT_TIMESTAMP)
    ) OR EXISTS(SELECT 1 FROM granted_regions WHERE id=?)
   """,rs->rs.next()&&rs.getBoolean(1),userId,userId,regionId);
  return Boolean.TRUE.equals(allowed);
 }


 public List<Long> accessibleRegionIds(long userId){
  if(isCampusAdministrator(userId)){
   return jdbcTemplate.query("SELECT id FROM app.regions WHERE status='ACTIVE' ORDER BY id",
    (rs,rowNum)->rs.getLong(1));
  }
  return jdbcTemplate.query("""
   WITH RECURSIVE scope_regions(id) AS (
    SELECT region_id FROM app.region_grants WHERE grantee_admin_user_id=? AND scope_type='REGION'
     AND revoked_at IS NULL AND valid_from<=CURRENT_TIMESTAMP
     AND (valid_to IS NULL OR valid_to>CURRENT_TIMESTAMP)
    UNION
    SELECT child.id FROM app.regions child JOIN scope_regions parent ON child.parent_id=parent.id
     WHERE child.status='ACTIVE'
   )
   SELECT id FROM scope_regions ORDER BY id
   """,(rs,rowNum)->rs.getLong(1),userId);
 }

 public Set<String> effectivePermissions(long userId){
  List<String> codes=jdbcTemplate.query("""
   SELECT DISTINCT unnest(g.permission_codes) AS permission_code FROM app.region_grants g
   WHERE g.grantee_admin_user_id=? AND g.revoked_at IS NULL
    AND g.valid_from<=CURRENT_TIMESTAMP AND (g.valid_to IS NULL OR g.valid_to>CURRENT_TIMESTAMP)
   """,(rs,rowNum)->rs.getString("permission_code"),userId);
  if(codes.contains("*")) return new LinkedHashSet<>(jdbcTemplate.query(
   "SELECT permission_code FROM app.permissions ORDER BY permission_code",(rs,rowNum)->rs.getString(1)));
  return new LinkedHashSet<>(codes);
 }

 public boolean isValidRegion(long regionId){
  Boolean exists=jdbcTemplate.query("SELECT EXISTS(SELECT 1 FROM app.regions WHERE id=? AND status='ACTIVE')",
   rs->rs.next()&&rs.getBoolean(1),regionId);
  return Boolean.TRUE.equals(exists);
 }

 public List<RegionGrantView> listVisibleGrants(long userId){
  return jdbcTemplate.query("""
   WITH RECURSIVE granted_regions(id) AS (
    SELECT region_id FROM app.region_grants WHERE grantee_admin_user_id=? AND scope_type='REGION'
     AND revoked_at IS NULL AND valid_from<=CURRENT_TIMESTAMP AND (valid_to IS NULL OR valid_to>CURRENT_TIMESTAMP)
    UNION
    SELECT child.id FROM app.regions child JOIN granted_regions parent ON child.parent_id=parent.id WHERE child.status='ACTIVE'
   )
   SELECT g.id,g.grantor_admin_user_id,g.grantee_admin_user_id,g.region_id,r.region_code,r.region_name,
    g.permission_codes,g.valid_from,g.valid_to,g.revoked_at,g.reason,g.created_at
   FROM app.region_grants g LEFT JOIN app.regions r ON r.id=g.region_id
   WHERE g.grantor_admin_user_id=?
    OR EXISTS(SELECT 1 FROM granted_regions WHERE id=g.region_id)
    OR EXISTS(SELECT 1 FROM app.region_grants campus WHERE campus.grantee_admin_user_id=?
      AND campus.scope_type='CAMPUS' AND campus.revoked_at IS NULL
      AND campus.valid_from<=CURRENT_TIMESTAMP AND (campus.valid_to IS NULL OR campus.valid_to>CURRENT_TIMESTAMP))
   ORDER BY g.created_at DESC
   """,this::mapGrant,userId,userId,userId);
 }

 @Transactional
 public RegionGrantView createGrant(long grantorId,long granteeAdminId,long regionId,Instant validFrom,
  Instant validTo,List<String> requestedPermissionCodes,String reason){
  if(!hasPermission(grantorId,"REGION_GRANT_CREATE"))
   throw new RegionAccessDeniedException("REGION_GRANT_CREATE permission is required.");
  if(!canAccessRegion(grantorId,regionId)) throw new RegionScopeDeniedException();
  if(!isValidRegion(regionId)) throw new RegionNotFoundException();
  Boolean targetIsAdmin=jdbcTemplate.query("""
   SELECT EXISTS(SELECT 1 FROM app.users WHERE id=? AND role_code='BUSINESS_ADMIN' AND status='ACTIVE')
   """,rs->rs.next()&&rs.getBoolean(1),granteeAdminId);
  if(!Boolean.TRUE.equals(targetIsAdmin)||grantorId==granteeAdminId)
   throw new RegionAccessDeniedException("Target must be another active business administrator.");
  if(validTo!=null&&!validTo.isAfter(validFrom)) throw new IllegalArgumentException("validTo must be later than validFrom.");
  Set<String> delegable=effectivePermissions(grantorId);
  Set<String> selected=requestedPermissionCodes==null||requestedPermissionCodes.isEmpty()
   ?delegable:new LinkedHashSet<>(requestedPermissionCodes);
  if(selected.isEmpty()||!delegable.containsAll(selected))
   throw new RegionAccessDeniedException("A grant cannot contain permissions the grantor does not possess.");
  Boolean overlap=jdbcTemplate.query("""
   SELECT EXISTS(SELECT 1 FROM app.region_grants
    WHERE grantor_admin_user_id=? AND grantee_admin_user_id=? AND region_id=? AND revoked_at IS NULL
     AND (valid_to IS NULL OR valid_to>?)
     AND (?::timestamptz IS NULL OR valid_from<?::timestamptz))
   """,rs->rs.next()&&rs.getBoolean(1),grantorId,granteeAdminId,regionId,
    Timestamp.from(validFrom),validTo==null?null:Timestamp.from(validTo),validTo==null?null:Timestamp.from(validTo));
  if(Boolean.TRUE.equals(overlap)) throw new RegionGrantConflictException();
  String[] permissions=selected.toArray(String[]::new);
  jdbcTemplate.update("""
   INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,valid_from,valid_to,reason,scope_type)
   VALUES(?,?,?,?,?,?,?,'REGION')
   """,grantorId,granteeAdminId,regionId,permissions,Timestamp.from(validFrom),
    validTo==null?null:Timestamp.from(validTo),reason.trim());
  Long id=jdbcTemplate.queryForObject("SELECT currval(pg_get_serial_sequence('app.region_grants','id'))",Long.class);
  jdbcTemplate.update("""
   INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
   VALUES(?,'REGION_GRANT_CREATE','REGION_GRANT',?,'SUCCESS',
    jsonb_build_object('granteeAdminUserId',?,'regionId',?,'permissionCount',?))
   """,grantorId,id.toString(),granteeAdminId,regionId,permissions.length);
  return findGrant(id);
 }

 @Transactional
 public RegionGrantView revokeGrant(long actorId,long grantId,String reason){
  if(!hasPermission(actorId,"REGION_GRANT_REVOKE"))
   throw new RegionAccessDeniedException("REGION_GRANT_REVOKE permission is required.");
  RegionGrantView grant=findGrant(grantId);
  if(grant.revokedAt()!=null) throw new RegionGrantConflictException();
  if(grant.grantorAdminUserId()!=actorId&&(grant.regionId()==null||!canAccessRegion(actorId,grant.regionId())))
   throw new RegionScopeDeniedException();
  jdbcTemplate.update("""
   UPDATE app.region_grants SET revoked_at=CURRENT_TIMESTAMP,reason=reason||E'\\nRevocation: '||?
   WHERE id=? AND revoked_at IS NULL
   """,reason.trim(),grantId);
  jdbcTemplate.update("""
   INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
   VALUES(?,'REGION_GRANT_REVOKE','REGION_GRANT',?,'SUCCESS',
    jsonb_build_object('granteeAdminUserId',?,'regionId',?,'reason',?))
   """,actorId,Long.toString(grantId),grant.granteeAdminUserId(),grant.regionId(),reason.trim());
  return findGrant(grantId);
 }

 private RegionGrantView findGrant(long id){
  return jdbcTemplate.query("""
   SELECT g.id,g.grantor_admin_user_id,g.grantee_admin_user_id,g.region_id,r.region_code,r.region_name,
    g.permission_codes,g.valid_from,g.valid_to,g.revoked_at,g.reason,g.created_at
   FROM app.region_grants g LEFT JOIN app.regions r ON r.id=g.region_id WHERE g.id=?
   """,rs->{if(!rs.next())throw new RegionNotFoundException();return mapGrant(rs,0);},id);
 }

 private RegionGrantView mapGrant(ResultSet rs,int rowNum)throws SQLException{
  Array array=rs.getArray("permission_codes");List<String> permissions=new ArrayList<>();
  if(array!=null) for(Object value:(Object[])array.getArray()) permissions.add(value.toString());
  return new RegionGrantView(rs.getLong("id"),rs.getLong("grantor_admin_user_id"),
   rs.getLong("grantee_admin_user_id"),rs.getObject("region_id")==null?null:rs.getLong("region_id"),
   rs.getString("region_code"),rs.getString("region_name"),permissions,
   rs.getTimestamp("valid_from").toInstant(),
   rs.getTimestamp("valid_to")==null?null:rs.getTimestamp("valid_to").toInstant(),
   rs.getTimestamp("revoked_at")==null?null:rs.getTimestamp("revoked_at").toInstant(),
   rs.getString("reason"),rs.getTimestamp("created_at").toInstant());
 }

 public record RegionGrantView(long id,long grantorAdminUserId,long granteeAdminUserId,Long regionId,
  String regionCode,String regionName,List<String> permissionCodes,Instant validFrom,Instant validTo,
  Instant revokedAt,String reason,Instant createdAt){}
 public static class RegionAccessDeniedException extends RuntimeException{public RegionAccessDeniedException(String m){super(m);}}
 public static class RegionScopeDeniedException extends RuntimeException{}
 public static class RegionNotFoundException extends RuntimeException{}
 public static class RegionGrantConflictException extends RuntimeException{}
}
