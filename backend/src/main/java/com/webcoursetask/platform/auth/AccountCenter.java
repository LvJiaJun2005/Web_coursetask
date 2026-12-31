package com.webcoursetask.platform.auth;

import com.webcoursetask.platform.users.UserManagementService;
import jakarta.servlet.http.HttpServletRequest;
import java.util.*;
import java.security.MessageDigest;
import java.nio.charset.StandardCharsets;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;
import static org.springframework.http.HttpStatus.*;

@RestController
@RequestMapping("/api")
public class AccountCenter {
 @ExceptionHandler(ResponseStatusException.class)
 public org.springframework.http.ResponseEntity<Void> reject(ResponseStatusException ex){return org.springframework.http.ResponseEntity.status(ex.getStatusCode()).build();}
 @ExceptionHandler(org.springframework.dao.DuplicateKeyException.class)
 public org.springframework.http.ResponseEntity<Void> duplicate(){return org.springframework.http.ResponseEntity.status(CONFLICT).build();}
 private final JdbcTemplate db;
 private final FactorController factor;
 private final LoginAttemptService attempts;
 private final RegionAuthorizationService regions;
 private final UserManagementService users;
 private final PasswordEncoder encoder;
 private final Totp cipher;
 public AccountCenter(JdbcTemplate db,FactorController factor,LoginAttemptService attempts,RegionAuthorizationService regions,UserManagementService users,PasswordEncoder encoder,Totp cipher){
  this.db=db;this.factor=factor;this.attempts=attempts;this.regions=regions;this.users=users;this.encoder=encoder;this.cipher=cipher;
 }
 private void require(boolean ok){if(!ok)throw new ResponseStatusException(BAD_REQUEST);}
 private void core(AppUserPrincipal p){regions.assertCurrentActor(p);if(!factor.core(p))throw new ResponseStatusException(FORBIDDEN);}
 private void audit(long id,String action,String type,long target,String message){
  db.update("insert into app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details) values(?,?,?,?,'SUCCESS',jsonb_build_object('summary',?::text) || ?::jsonb)",id,action,type,""+target,message, com.webcoursetask.platform.auth.AuthAuditService.context());
 }
 private void checkAccount(String account){
  require(account!=null&&account.matches("[a-zA-Z0-9_]{4,20}"));
  if(Boolean.TRUE.equals(db.queryForObject("select exists(select from app.users where lower(username)=lower(?) or phone=? or lower(email)=lower(?))",Boolean.class,account,account,account)))throw new ResponseStatusException(CONFLICT);
 }
 private void verify(AppUserPrincipal p,String password,String code,String ip){
  if(attempts.isBlocked(p.username(),ip))throw new ResponseStatusException(TOO_MANY_REQUESTS);
  String hash=db.queryForObject("select password_hash from app.users where id=? and credential_version=? for update",String.class,p.id(),p.credentialVersion());
  if(password==null||!encoder.matches(password,hash)||(p.roleCode()==RoleCode.BUSINESS_ADMIN&&(!factor.enabled(p.id())||!factor.verify(p.id(),code)))){
   attempts.recordFailure(p.username(),ip);
   throw new ResponseStatusException(FORBIDDEN);
  }
 }
 public record Credentials(String account,String name,String password,String code){}
 @PostMapping("/auth/register") @Transactional
 public Map<String,Object> register(@RequestBody Credentials c,HttpServletRequest req){
  String ip=req.getRemoteAddr(), key="invite:"+ip;
  if(attempts.isBlocked(key,ip))throw new ResponseStatusException(TOO_MANY_REQUESTS);
  require(c.name()!=null&&c.name().strip().length()>=2&&c.name().length()<=30&&c.password()!=null&&!c.password().isBlank()&&c.password().length()>=12&&c.password().getBytes(StandardCharsets.UTF_8).length<=72);
  var row=db.queryForMap("select * from app.registration_settings for share");
  String input=c.code()==null?"":c.code().strip().replace("-","").toUpperCase(Locale.ROOT);
  if(!Boolean.TRUE.equals(row.get("enabled"))||!MessageDigest.isEqual(input.getBytes(StandardCharsets.UTF_8),cipher.crypt(-1,(byte[])row.get("encrypted"),false))){
   attempts.recordFailure(key,ip);
   throw new ResponseStatusException(FORBIDDEN);
  }
  regions.lockIdentityWrites();
  checkAccount(c.account());
  long id=db.queryForObject("insert into app.users(username,display_name,password_hash,role_code) values(?,?,?,'CAMPUS_USER') returning id",Long.class,c.account(),c.name().strip(),encoder.encode(c.password()));
  audit(id,"REGISTER","USER",id,"使用推荐码版本 V"+row.get("version")+" 注册");
  return Map.of("id",id,"account",c.account());
 }
 @GetMapping("/account")
 public Map<String,Object> account(@AuthenticationPrincipal AppUserPrincipal p){
  return Map.of("account",p.username(),"core",factor.core(p),"history",db.queryForList("select occurred_at,action_code,outcome from app.audit_events where actor_user_id=? and resource_type='AUTHENTICATION' order by id desc limit 20",p.id()));
 }
 @PostMapping("/account/rename") @Transactional
 @ResponseStatus(NO_CONTENT) public void rename(@AuthenticationPrincipal AppUserPrincipal p,@RequestBody Credentials c,HttpServletRequest req){
  regions.lockIdentityWrites();
  verify(p,c.password(),c.code(),req.getRemoteAddr());
  checkAccount(c.account());
  audit(p.id(),"RENAME","USER",p.id(),p.username()+" → "+c.account());
  db.update("update app.users set username=?,credential_version=credential_version+1,row_version=row_version+1,updated_at=now() where id=?",c.account(),p.id());
  db.update("delete from app.remember_devices where user_id=?",p.id());
 }
 @GetMapping("/admin/invite")
 public Map<String,Object> invite(@AuthenticationPrincipal AppUserPrincipal p){
  core(p);
  var row=db.queryForMap("select version,enabled,encrypted,changed_at from app.registration_settings");
  byte[] value=(byte[])row.remove("encrypted");
  if(value!=null)row.put("invite",new String(cipher.crypt(-1,value,false),StandardCharsets.UTF_8));
  row.put("total",db.queryForObject("select count(*) from app.audit_events where action_code='REGISTER'",Long.class));
  return row;
 }
 @PostMapping("/admin/invite/{op}") @Transactional
 @ResponseStatus(NO_CONTENT) public void rotate(@AuthenticationPrincipal AppUserPrincipal p,@PathVariable String op,@RequestBody Credentials c,HttpServletRequest req){
  core(p);verify(p,c.password(),c.code(),req.getRemoteAddr());
  if(op.equals("rotate")){
   String alphabet="ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
   byte[] data=cipher.randomBytes(16);
   for(int i=0;i<data.length;i++)data[i]=(byte)alphabet.charAt(data[i]&31);
   db.update("update app.registration_settings set encrypted=?,version=version+1,enabled=true,changed_at=now()",cipher.crypt(-1,data,true));
  }else{
   require(Set.of("pause","resume").contains(op));
   require(db.update("update app.registration_settings set enabled=?,changed_at=now() where encrypted is not null",op.equals("resume"))==1);
  }
  audit(p.id(),"INVITE_"+op.toUpperCase(Locale.ROOT),"REGISTRATION",1,"推荐码版本 V"+db.queryForObject("select version from app.registration_settings",Integer.class));
 }
 @GetMapping("/role-requests")
 public Map<String,Object> list(@AuthenticationPrincipal AppUserPrincipal p){
  boolean all=factor.core(p);
  return Map.of("areas",db.queryForList("select id,region_name from app.regions where status='ACTIVE' and parent_id is not null order by id"),
   "rows",db.queryForList("select r.id,r.requested,r.reason,r.opinion,r.decision,r.revision,r.created_at,u.username,u.display_name,array_to_string(r.areas,',') as ids from app.role_requests r join app.users u on u.id=r.applicant where ? or applicant=? order by r.id desc",all,p.id()));
 }
 public record Application(String role,List<Long> areas,String reason,String decision,long revision){}
 private void validateAreas(List<Long> ids){
  require(ids!=null&&!ids.isEmpty()&&ids.size()<=100);
  for(Long id:ids)require(id!=null&&regions.isValidRegion(id)&&db.queryForObject("select exists(select from app.regions where id=? and parent_id is not null)",Boolean.class,id));
 }
 @PostMapping("/role-requests") @Transactional
 @ResponseStatus(NO_CONTENT) public void apply(@AuthenticationPrincipal AppUserPrincipal p,@RequestBody Application a){
  require(p.roleCode()==RoleCode.CAMPUS_USER&&List.of("TECHNICIAN","ACCEPTOR","BUSINESS_ADMIN").contains(a.role())&&a.reason()!=null&&!a.reason().isBlank()&&a.reason().length()<=1000);
  validateAreas(a.areas());
  long id=db.queryForObject("insert into app.role_requests(applicant,requested,areas,reason) values(?,?,?::bigint[],?) returning id",Long.class,p.id(),a.role(),a.areas().toString().replace('[','{').replace(']','}'),a.reason());
  audit(p.id(),"ROLE_APPLY","ROLE_REQUEST",id,"提交岗位申请");
 }
 @PostMapping("/role-requests/{id}") @Transactional
 @ResponseStatus(NO_CONTENT) public void decide(@AuthenticationPrincipal AppUserPrincipal p,@PathVariable long id,@RequestBody Application a){
  regions.lockIdentityWrites();
  var r=db.queryForMap("select * from app.role_requests where id=? for update",id);
  long who=(Long)r.get("applicant");
  String state=(String)r.get("decision"),next=a.decision();
  require(List.of("待审批","待补充","审核中").contains(state)&&a.revision()==(Integer)r.get("revision"));
  if(who==p.id()){
   require(p.roleCode()==RoleCode.CAMPUS_USER);
   if("待审批".equals(next)){
    require(state.equals("待补充")&&a.reason()!=null&&!a.reason().isBlank()&&a.reason().length()<=1000);
    db.update("update app.role_requests set reason=? where id=?",a.reason(),id);
   }else require("已撤回".equals(next)&&!state.equals("审核中"));
  }else{
   core(p);
   require(!state.equals("待补充")&&List.of("已通过","已驳回","待补充","审核中").contains(next)&&a.reason()!=null&&!a.reason().isBlank()&&a.reason().length()<=1000);
   if(next.equals("已通过")){
    validateAreas(a.areas());
    require(db.queryForObject("select role_code='CAMPUS_USER' from app.users where id=? for update",Boolean.class,who));
    var role=RoleCode.valueOf((String)r.get("requested"));
    var codes=role==RoleCode.BUSINESS_ADMIN?List.of("FACILITY_READ","REGION_READ","GIS_READ","FAULT_REPORT_READ","FAULT_REPORT_REVIEW","WORK_ORDER_CREATE","WORK_ORDER_DISPATCH","WORK_ORDER_READ_SCOPED","WORK_ORDER_ACCEPTANCE_MANAGE","PREDICTION_READ","ALERT_READ"):List.<String>of();
    users.changeRole(p,who,new UserManagementService.ChangeRoleRequest(role,a.reason(),true,a.areas(),codes));
    db.update("delete from app.remember_devices where user_id=?",who);
    db.update("update app.role_requests set areas=?::bigint[] where id=?",a.areas().toString().replace('[','{').replace(']','}'),id);
   }
   db.update("update app.role_requests set opinion=?,reviewer=? where id=?",a.reason(),p.id(),id);
  }
  db.update("update app.role_requests set decision=?,revision=revision+1 where id=?",next,id);
  audit(p.id(),"ROLE_DECIDE","ROLE_REQUEST",id,state+" → "+next+" · 用户 "+who+" · "+java.util.Objects.toString(a.reason(),""));
 }

 public record ServiceAreas(long version,List<Map<String,Object>> areas) {}
 public record AreaSelection(long version,Set<Long> ids) {}

 @GetMapping("/me/service-areas")
 @Transactional(readOnly=true,isolation=org.springframework.transaction.annotation.Isolation.REPEATABLE_READ)
 public ServiceAreas myAreas(@AuthenticationPrincipal AppUserPrincipal p){
  regions.assertCurrentActor(p);
  if(p.roleCode()!=RoleCode.TECHNICIAN && p.roleCode()!=RoleCode.ACCEPTOR)
   throw new ResponseStatusException(FORBIDDEN);
  long version=db.queryForObject("select row_version from app.users where id=?",Long.class,p.id());
  return new ServiceAreas(version,db.queryForList("""
   SELECT r.id,r.region_name AS name,m.user_id IS NOT NULL AS selected,
    EXISTS(SELECT FROM app.work_orders w
      JOIN app.active_region_ancestry ar ON ar.region_id=w.region_id_snapshot
      LEFT JOIN app.work_order_acceptance_current c ON c.work_order_id=w.id AND c.status='ACTIVE'
      LEFT JOIN app.work_order_acceptance_assignments a ON a.id=c.assignment_id
      WHERE ar.ancestor_id=r.id AND w.status NOT IN ('CLOSED','TERMINATED','CANCELLED')
        AND ? IN (w.current_technician_user_id,a.acceptor_user_id)) AS locked
   FROM app.regions r LEFT JOIN app.user_region_memberships m
    ON m.region_id=r.id AND m.user_id=? AND m.membership_type='SERVICE_AREA'
   WHERE r.status='ACTIVE' AND r.parent_id IS NOT NULL ORDER BY r.id
   """,p.id(),p.id()));
 }

 @PatchMapping("/me/service-areas")
 @Transactional
 public ServiceAreas saveMyAreas(@AuthenticationPrincipal AppUserPrincipal p,@RequestBody AreaSelection body){
  regions.lockIdentityWrites();
  var current=myAreas(p);
  var ids=body.ids();
  require(ids!=null && !ids.isEmpty() && ids.stream().noneMatch(Objects::isNull));
  if(current.version()!=body.version()) throw new ResponseStatusException(CONFLICT);
  Set<Long> valid=new HashSet<>(),old=new TreeSet<>();
  for(var area:current.areas()){
   long id=((Number)area.get("id")).longValue();
   valid.add(id);
   if(Boolean.TRUE.equals(area.get("selected"))){
    old.add(id);
    if(!ids.contains(id)&&Boolean.TRUE.equals(area.get("locked")))throw new ResponseStatusException(CONFLICT);
   }
  }
  require(valid.containsAll(ids));
  if(ids.equals(old))return current;
  if(db.update("UPDATE app.users SET row_version=row_version+1,updated_at=now() WHERE id=? AND row_version=?",p.id(),body.version())!=1)
   throw new ResponseStatusException(CONFLICT);
  for(long id:old)if(!ids.contains(id))
   db.update("DELETE FROM app.user_region_memberships WHERE user_id=? AND region_id=? AND membership_type='SERVICE_AREA'",p.id(),id);
  for(long id:ids)if(!old.contains(id))
   db.update("INSERT INTO app.user_region_memberships(user_id,region_id,membership_type,created_by) VALUES(?,?,'SERVICE_AREA',?)",p.id(),id,p.id());
  audit(p.id(),"USER_PROFILE_UPDATE","USER",p.id(),"自主调整服务区域 "+old+" → "+new TreeSet<>(ids));
  return myAreas(p);
 }
}
