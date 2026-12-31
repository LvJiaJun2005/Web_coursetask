package com.webcoursetask.platform.auth;

import org.springframework.web.bind.annotation.*;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.http.*;
import jakarta.servlet.http.HttpServletRequest;
import java.util.*;

@RestController
@RequestMapping("/api/security")
public class FactorController {
 private final JdbcTemplate db;
 private final Totp otp;
 private final RegionAuthorizationService regions;
 private final PasswordEncoder encoder;
 private final LoginAttemptService attempts;
 public FactorController(JdbcTemplate db,Totp otp,RegionAuthorizationService regions,PasswordEncoder encoder,LoginAttemptService attempts){
  this.db=db;this.otp=otp;this.regions=regions;this.encoder=encoder;this.attempts=attempts;
 }
 boolean enabled(long id){
  return Boolean.TRUE.equals(db.queryForObject("select exists(select from app.admin_totp where user_id=?)",Boolean.class,id));
 }
 boolean core(AppUserPrincipal p){
  return p.roleCode()==RoleCode.BUSINESS_ADMIN && regions.isBootstrapAdmin(p.id());
 }
 @GetMapping
 public Map<String,Boolean> status(@AuthenticationPrincipal AppUserPrincipal p){
  return Map.of("enabled",enabled(p.id()),"core",core(p));
 }
 private long now(){return java.time.Instant.now().getEpochSecond();}
 @Transactional
 public boolean verify(long id,String code){
  var keys=db.queryForList("select secret_cipher from app.admin_totp where user_id=?",byte[].class,id);
  if(keys.isEmpty())return true;
  long step=Totp.match(otp.crypt(id,keys.get(0),false),code,now());
  return step>=0 && db.update("update app.admin_totp set last_step=? where user_id=? and last_step<? and secret_cipher=?",step,id,step,keys.get(0))==1;
 }
 public record Command(String password,String code,String replacement,long target){}
 private record Pending(long id,long version,long expiry,byte[] seed,String backup){}
 @PostMapping("/{action}")
 @Transactional
 public ResponseEntity<?> change(@AuthenticationPrincipal AppUserPrincipal p,@PathVariable String action,@RequestBody Command body,HttpServletRequest req){
  if(p.roleCode()!=RoleCode.BUSINESS_ADMIN)return ResponseEntity.status(403).build();
  String ip=req.getRemoteAddr();
  if(attempts.isBlocked(p.username(),ip))return ResponseEntity.status(429).build();
  boolean reset=Set.of("password","factor").contains(action);
  long id=reset?body.target():p.id();
  if(reset&&(!core(p)||id==p.id()||regions.isBootstrapAdmin(id)))return ResponseEntity.status(403).build();
  if(body.password()==null||!encoder.matches(body.password(),db.queryForObject("select password_hash from app.users where id=?",String.class,p.id())))return failed(p,ip);
  regions.lockIdentityWrites();
  regions.assertCurrentActor(p);
  var session=req.getSession();
  if(action.equals("start")&&!enabled(id)){
   byte[] seed=otp.randomBytes(20);
   String backup=Totp.base32(otp.randomBytes(20));
   session.setAttribute("pendingOtp",new Pending(id,p.credentialVersion(),now()+300,seed,backup));
   return ResponseEntity.ok(Map.of("secret",Totp.base32(seed),"account",p.username(),"backup",backup));
  }
  String recovery="";
  if(action.equals("bind")&&!enabled(id)){
   if(!(session.getAttribute("pendingOtp") instanceof Pending q)||q.id()!=id||q.version()!=p.credentialVersion()||q.expiry()<now())return ResponseEntity.badRequest().build();
   long step=Totp.match(q.seed(),body.code(),now());
   if(step<0)return failed(p,ip);
   recovery=q.backup();
   db.update("insert into app.admin_totp(user_id,secret_cipher,last_step,recovery_hash) values(?,?,?,?)",id,otp.crypt(id,q.seed(),true),step,Totp.hash(recovery));
   session.removeAttribute("pendingOtp");
  }else if(reset){
   if(!enabled(p.id())||!verify(p.id(),body.code()))return failed(p,ip);
   if(action.equals("factor")){
    if(db.update("delete from app.admin_totp t using app.users u where u.id=t.user_id and u.role_code='BUSINESS_ADMIN' and t.user_id=?",id)!=1)return ResponseEntity.badRequest().build();
   }else{
    String pwd=body.replacement();
    if(pwd==null||pwd.isBlank()||pwd.length()<12||pwd.getBytes(java.nio.charset.StandardCharsets.UTF_8).length>72)return ResponseEntity.badRequest().build();
    if(db.update("update app.users set password_hash=? where id=?",encoder.encode(pwd),id)!=1)return ResponseEntity.badRequest().build();
   }
  }else return ResponseEntity.badRequest().build();
  invalidate(id);
  audit(p.id(),id,action);
  return ResponseEntity.ok(Map.of("done",true));
 }
 private void audit(long actor,long id,String action){
  db.update("insert into app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details) values(?,?,'USER',?,'SUCCESS',?::jsonb)",actor,"SECURITY_"+action.toUpperCase(Locale.ROOT),Long.toString(id), com.webcoursetask.platform.auth.AuthAuditService.context());
 }
 private void invalidate(long id){
  db.update("update app.users set credential_version=credential_version+1,row_version=row_version+1,updated_at=now() where id=?",id);
  db.update("delete from app.remember_devices where user_id=?",id);
 }
 @Transactional
 public boolean recover(AppUserPrincipal p,String code){
  regions.lockIdentityWrites();
  regions.assertCurrentActor(p);
  if(db.update("delete from app.admin_totp where user_id=? and recovery_hash=?",p.id(),Totp.hash(code))!=1)return false;
  invalidate(p.id());
  audit(p.id(),p.id(),"recover");
  return true;
 }
 private ResponseEntity<?> failed(AppUserPrincipal p,String ip){
  attempts.recordFailure(p.username(),ip);
  return ResponseEntity.status(403).build();
 }
}
