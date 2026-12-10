package com.webcoursetask.platform.users;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;

@Service
public class UserManagementService {
 private final JdbcTemplate jdbc; private final RegionAuthorizationService regions; private final PasswordEncoder passwordEncoder;
 public UserManagementService(JdbcTemplate jdbc,RegionAuthorizationService regions,PasswordEncoder passwordEncoder){
  this.jdbc=jdbc;this.regions=regions;this.passwordEncoder=passwordEncoder;
 }

 public UserPage listUsers(AppUserPrincipal actor,int page,int size,Long regionId){
  validatePage(page,size);
  if(!regions.hasPermission(actor.id(),"USER_READ"))throw new UserAccessDeniedException();
  boolean campus=regions.isCampusAdministrator(actor.id());
  if(regionId!=null&&!campus&&!regions.canAccessRegion(actor.id(),regionId))throw new UserScopeDeniedException();
  List<Long> scopeIds=campus?List.of():regions.accessibleRegionIds(actor.id());
  if(!campus&&scopeIds.isEmpty())return new UserPage(List.of(),0,page,size);
  String predicate=campus?"TRUE":scopedUserPredicate(scopeIds.size());
  String filter=regionId==null?"":" AND (EXISTS(SELECT 1 FROM app.user_region_memberships m WHERE m.user_id=u.id AND m.region_id=?) OR EXISTS(SELECT 1 FROM app.region_grants g WHERE g.grantee_admin_user_id=u.id AND g.region_id=? AND g.revoked_at IS NULL))";
  String from=" FROM app.users u WHERE "+predicate+filter;
  List<Object> args=new ArrayList<>();
  if(!campus){args.addAll(scopeIds);args.addAll(scopeIds);}
  if(regionId!=null){args.add(regionId);args.add(regionId);}
  Long total=jdbc.queryForObject("SELECT COUNT(*)"+from,Long.class,args.toArray());
  List<Object> queryArgs=new ArrayList<>(args);queryArgs.add(size);queryArgs.add((page-1)*size);
  List<UserView> items=jdbc.query("""
   SELECT u.id,u.username,u.display_name,u.email,u.phone,u.role_code,u.status,u.created_at,u.updated_at,u.row_version
   """+from+" ORDER BY u.id LIMIT ? OFFSET ?",(rs,row)->mapUser(rs),queryArgs.toArray());
  return new UserPage(items,total==null?0:total,page,size);
 }

 @Transactional
 public UserView createUser(AppUserPrincipal actor,CreateUserRequest request){
  if(!regions.hasPermission(actor.id(),"USER_CREATE"))throw new UserAccessDeniedException();
  validateCreateRequest(request);
  RoleCode role=request.roleCode();
  Set<Long> regionIds=request.regionIds()==null?Set.of():new LinkedHashSet<>(request.regionIds());
  if(role==RoleCode.CAMPUS_USER){
   if(!regions.isCampusAdministrator(actor.id())||!regionIds.isEmpty())throw new UserScopeDeniedException();
  }else{
   if(regionIds.isEmpty())throw new IllegalArgumentException("At least one region is required for this account role.");
   for(Long regionId:regionIds)if(regionId==null||!regions.canAccessRegion(actor.id(),regionId))throw new UserScopeDeniedException();
  }
  Long id=jdbc.queryForObject("""
   INSERT INTO app.users(username,email,phone,display_name,password_hash,role_code,status,created_by)
   VALUES (?,?,?,?,?,?,'ACTIVE',?) RETURNING id
   """,Long.class,request.username().trim(),blankToNull(request.email()),blankToNull(request.phone()),
   request.displayName().trim(),passwordEncoder.encode(request.password()),role.name(),actor.id());
  if(role==RoleCode.BUSINESS_ADMIN){
   String[] delegated=validatedDelegation(actor.id(),request.permissionCodes());
   for(Long regionId:regionIds)jdbc.update("""
    INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,valid_from,reason,scope_type)
    VALUES (?,?,?,?,CURRENT_TIMESTAMP,'Initial scope assigned during account creation','REGION')
    """,actor.id(),id,regionId,delegated);
  }else if(role==RoleCode.TECHNICIAN||role==RoleCode.ACCEPTOR){
   if(request.permissionCodes()!=null&&!request.permissionCodes().isEmpty())throw new IllegalArgumentException("Only business administrators receive delegated permission codes.");
   for(Long regionId:regionIds)jdbc.update("""
    INSERT INTO app.user_region_memberships(user_id,region_id,membership_type,created_by) VALUES (?,?,'SERVICE_AREA',?)
    """,id,regionId,actor.id());
  }
  audit(actor.id(),"USER_CREATE",id,"SUCCESS",role.name());
  return findUser(id);
 }

 @Transactional
 public UserView updateUser(AppUserPrincipal actor,long targetId,String ifMatch,UpdateUserRequest request){
  boolean self=actor.id()==targetId;
  if(self){if(!hasRolePermission(actor.roleCode(),"USER_UPDATE_SELF"))throw new UserAccessDeniedException();}
  else if(!regions.hasPermission(actor.id(),"USER_UPDATE_MANAGED")||!canManageUser(actor.id(),targetId))throw new UserScopeDeniedException();
  if(!StringUtils.hasText(ifMatch))throw new PreconditionRequiredException();
  long expected=parseVersion(ifMatch);
  if(request==null||(!StringUtils.hasText(request.displayName())&&request.email()==null&&request.phone()==null))
   throw new IllegalArgumentException("At least one editable field must be provided.");
  int changed=jdbc.update("""
   UPDATE app.users SET display_name=COALESCE(?,display_name),email=COALESCE(?,email),phone=COALESCE(?,phone),
    updated_at=CURRENT_TIMESTAMP,row_version=row_version+1 WHERE id=? AND row_version=?
   """,blankToNull(request.displayName()),blankToNull(request.email()),blankToNull(request.phone()),targetId,expected);
  if(changed==0)throw new UserVersionConflictException();
  audit(actor.id(),"USER_PROFILE_UPDATE",targetId,"SUCCESS",self?"SELF":"MANAGED");
  return findUser(targetId);
 }

 @Transactional
 public UserView changeStatus(AppUserPrincipal actor,long targetId,ChangeUserStatusRequest request){
  if(!regions.hasPermission(actor.id(),"USER_STATUS_MANAGE")||actor.id()==targetId||!canManageUser(actor.id(),targetId))
   throw new UserScopeDeniedException();
  if(request==null||!request.confirmed()||!StringUtils.hasText(request.reason())||!StringUtils.hasText(request.status())
    ||!Set.of("ACTIVE","DISABLED").contains(request.status()))
   throw new IllegalArgumentException("A valid status, reason and explicit confirmation are required.");
  int changed=jdbc.update("""
   UPDATE app.users SET status=?,credential_version=credential_version+1,updated_at=CURRENT_TIMESTAMP,row_version=row_version+1 WHERE id=?
   """,request.status(),targetId);
  if(changed==0)throw new UserNotFoundException();
  audit(actor.id(),"USER_STATUS_CHANGE",targetId,"SUCCESS",request.status()+":"+request.reason());
  return findUser(targetId);
 }

 @Transactional
 public UserView changeRole(AppUserPrincipal actor,long targetId,ChangeRoleRequest request){
  if(!regions.hasPermission(actor.id(),"USER_ROLE_MANAGE")||actor.id()==targetId||!canManageUser(actor.id(),targetId))
   throw new UserScopeDeniedException();
  if(request==null||!request.confirmed()||request.newRoleCode()==null||!StringUtils.hasText(request.reason()))
   throw new IllegalArgumentException("A new role, reason and explicit confirmation are required.");
  UserView before=findUser(targetId);
  if(before.roleCode().equals(request.newRoleCode().name()))throw new IllegalArgumentException("The account already has this role.");
  Set<Long> regionIds=request.regionIds()==null?Set.of():new LinkedHashSet<>(request.regionIds());
  if(request.newRoleCode()==RoleCode.CAMPUS_USER){
   if(!regions.isCampusAdministrator(actor.id())||!regionIds.isEmpty())throw new UserScopeDeniedException();
  }else{
   if(regionIds.isEmpty())throw new IllegalArgumentException("At least one region is required for the new role.");
   for(Long regionId:regionIds)if(regionId==null||!regions.canAccessRegion(actor.id(),regionId))throw new UserScopeDeniedException();
  }
  jdbc.update("UPDATE app.users SET role_code=?,credential_version=credential_version+1,updated_at=CURRENT_TIMESTAMP,row_version=row_version+1 WHERE id=?",request.newRoleCode().name(),targetId);
  jdbc.update("INSERT INTO app.user_role_history(user_id,old_role_code,new_role_code,changed_by,reason) VALUES (?,?,?,?,?)",
   targetId,before.roleCode(),request.newRoleCode().name(),actor.id(),request.reason().trim());
  jdbc.update("UPDATE app.region_grants SET revoked_at=CURRENT_TIMESTAMP WHERE grantee_admin_user_id=? AND revoked_at IS NULL",targetId);
  jdbc.update("DELETE FROM app.user_region_memberships WHERE user_id=?",targetId);
  if(request.newRoleCode()==RoleCode.BUSINESS_ADMIN){
   String[] delegated=validatedDelegation(actor.id(),request.permissionCodes());
   for(Long regionId:regionIds)jdbc.update("""
    INSERT INTO app.region_grants(grantor_admin_user_id,grantee_admin_user_id,region_id,permission_codes,valid_from,reason,scope_type)
    VALUES (?,?,?,?,CURRENT_TIMESTAMP,?,'REGION')
    """,actor.id(),targetId,regionId,delegated,"Controlled role replacement: "+request.reason().trim());
  }else if(request.newRoleCode()==RoleCode.TECHNICIAN||request.newRoleCode()==RoleCode.ACCEPTOR){
   if(request.permissionCodes()!=null&&!request.permissionCodes().isEmpty())throw new IllegalArgumentException("Only business administrators receive delegated permission codes.");
   for(Long regionId:regionIds)jdbc.update("""
    INSERT INTO app.user_region_memberships(user_id,region_id,membership_type,created_by) VALUES (?,?,'SERVICE_AREA',?)
    """,targetId,regionId,actor.id());
  }
  audit(actor.id(),"USER_ROLE_CHANGE",targetId,"SUCCESS",before.roleCode()+"->"+request.newRoleCode());
  return findUser(targetId);
 }

 public boolean canManageUser(long actorId,long targetId){
  if(regions.isCampusAdministrator(actorId))return true;
  List<Long> scopeIds=regions.accessibleRegionIds(actorId);if(scopeIds.isEmpty())return false;
  String p=placeholders(scopeIds.size());
  String sql=("SELECT EXISTS(SELECT 1 FROM app.user_region_memberships m WHERE m.user_id=? AND m.region_id IN ("+p+"))"+
   " OR EXISTS(SELECT 1 FROM app.region_grants g WHERE g.grantee_admin_user_id=? AND g.region_id IN ("+p+
   ") AND g.revoked_at IS NULL AND g.valid_from<=CURRENT_TIMESTAMP AND (g.valid_to IS NULL OR g.valid_to>CURRENT_TIMESTAMP))");
  List<Object> args=new ArrayList<>();args.add(targetId);args.addAll(scopeIds);args.add(targetId);args.addAll(scopeIds);
  Boolean allowed=jdbc.query(sql,rs->rs.next()&&rs.getBoolean(1),args.toArray());
  return Boolean.TRUE.equals(allowed);
 }

 private String[] validatedDelegation(long actorId,List<String> requested){
  Set<String> available=regions.effectivePermissions(actorId);
  Set<String> selected=requested==null||requested.isEmpty()?available:new LinkedHashSet<>(requested);
  if(selected.isEmpty()||!available.containsAll(selected))throw new UserAccessDeniedException();
  return selected.toArray(String[]::new);
 }
 private boolean hasRolePermission(RoleCode role,String permission){
  Boolean allowed=jdbc.query("SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)",
   rs->rs.next()&&rs.getBoolean(1),role.name(),permission);
  return Boolean.TRUE.equals(allowed);
 }
 private UserView findUser(long id){
  return jdbc.query("SELECT id,username,display_name,email,phone,role_code,status,created_at,updated_at,row_version FROM app.users WHERE id=?",
   rs->{if(!rs.next())throw new UserNotFoundException();return mapUser(rs);},id);
 }
 private UserView mapUser(java.sql.ResultSet rs)throws java.sql.SQLException{
  return new UserView(rs.getLong("id"),rs.getString("username"),rs.getString("display_name"),rs.getString("email"),
   rs.getString("phone"),rs.getString("role_code"),rs.getString("status"),rs.getTimestamp("created_at").toInstant(),
   rs.getTimestamp("updated_at").toInstant(),rs.getLong("row_version"));
 }
 private void audit(long actor,String action,long target,String outcome,String details){
  jdbc.update("INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details) VALUES (?,?,'USER',?,?,jsonb_build_object('details',?))",
   actor,action,Long.toString(target),outcome,details);
 }
 private String scopedUserPredicate(int n){
  String p=placeholders(n);
  return "(EXISTS(SELECT 1 FROM app.user_region_memberships m WHERE m.user_id=u.id AND m.region_id IN ("+p+"))"+
   " OR EXISTS(SELECT 1 FROM app.region_grants g WHERE g.grantee_admin_user_id=u.id AND g.region_id IN ("+p+
   ") AND g.revoked_at IS NULL AND g.valid_from<=CURRENT_TIMESTAMP AND (g.valid_to IS NULL OR g.valid_to>CURRENT_TIMESTAMP)))";
 }
 private String placeholders(int count){return java.util.Collections.nCopies(count,"?").stream().collect(Collectors.joining(","));}
 private long parseVersion(String value){
  try{return Long.parseLong(value.replace("\"","").replace("W/","").trim());}
  catch(NumberFormatException ex){throw new IllegalArgumentException("If-Match must contain the numeric row version.");}
 }
 private String blankToNull(String value){return StringUtils.hasText(value)?value.trim():null;}
 private void validatePage(int page,int size){if(page<1||size<1||size>100)throw new IllegalArgumentException("Invalid pagination values.");}
 private void validateCreateRequest(CreateUserRequest r){
  if(r==null||!StringUtils.hasText(r.username())||r.username().trim().length()<3||r.username().trim().length()>80
   ||!StringUtils.hasText(r.displayName())||r.displayName().trim().length()>80||r.password()==null
   ||r.password().length()<12||r.password().length()>128||r.roleCode()==null)
   throw new IllegalArgumentException("Username, display name, role and a 12-128 character password are required.");
 }

 public record CreateUserRequest(String username,String email,String phone,String displayName,String password,RoleCode roleCode,List<Long> regionIds,List<String> permissionCodes){}
 public record UpdateUserRequest(String displayName,String email,String phone){}
 public record ChangeUserStatusRequest(String status,String reason,boolean confirmed){}
 public record ChangeRoleRequest(RoleCode newRoleCode,String reason,boolean confirmed,List<Long> regionIds,List<String> permissionCodes){}
 public record UserView(long id,String username,String displayName,String email,String phone,String roleCode,String status,Instant createdAt,Instant updatedAt,long rowVersion){}
 public record UserPage(List<UserView> items,long total,int page,int size){}
 public static class UserAccessDeniedException extends RuntimeException{}
 public static class UserScopeDeniedException extends RuntimeException{}
 public static class UserNotFoundException extends RuntimeException{}
 public static class UserVersionConflictException extends RuntimeException{}
 public static class PreconditionRequiredException extends RuntimeException{}
}
