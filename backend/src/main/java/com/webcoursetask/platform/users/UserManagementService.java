package com.webcoursetask.platform.users;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.util.StringUtils;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

@Service
public class UserManagementService {
    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService regions;
    private final PasswordEncoder passwordEncoder;

    private static final String USER_COLUMNS =
        "u.id,u.username,u.display_name,u.email,u.phone,u.role_code,u.status,u.created_at,u.updated_at,u.row_version";

    public UserManagementService(JdbcTemplate jdbc,RegionAuthorizationService regions,PasswordEncoder passwordEncoder) {
        this.jdbc=jdbc; this.regions=regions; this.passwordEncoder=passwordEncoder;
    }

    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public UserPage listUsers(AppUserPrincipal actor,int page,int size,Long regionId,RoleCode role) {
        validatePage(page,size);
        regions.assertCurrentActor(actor);
        requireAdminPermission(actor,"USER_READ");
        boolean campus=regions.hasCampusPermission(actor.id(),"USER_READ");
        List<Long> scope=campus ? List.of() : regions.accessibleRegionIds(actor.id(),"USER_READ");
        if (regionId!=null && (!regions.isValidRegion(regionId)
            || (!campus && !scope.contains(regionId)))) throw new UserScopeDeniedException();
        if (!campus && scope.isEmpty()) return new UserPage(List.of(),0,page,size);
        List<Object> args=new ArrayList<>();
        String predicate=campus ? "TRUE" : scopedUserPredicate(scope,args);
        if (regionId!=null) {
            predicate+=" AND "+scopedUserPredicate(List.of(regionId),args);
        }
        if(role!=null){predicate+=" AND u.role_code=?";args.add(role.name());}
        String from=" FROM app.users u WHERE "+predicate;
        Long total=jdbc.queryForObject("SELECT count(*)"+from,Long.class,args.toArray());
        List<Object> queryArgs=new ArrayList<>(args);
        queryArgs.add(size); queryArgs.add((long)(page-1)*size);
        List<UserView> items=jdbc.query("SELECT "+USER_COLUMNS+from+" ORDER BY u.id LIMIT ? OFFSET ?",
            (rs,row)->mapUser(rs),queryArgs.toArray()).stream()
            .map(u->projectVisibleUser(actor,u,campus)).toList();
        return new UserPage(items,total==null?0:total,page,size);
    }

    // This is a READ predicate only. A matching membership does not authorize
    // mutations to an identity whose other memberships fall outside the actor's scope.
    private String scopedUserPredicate(List<Long> scope,List<Object> args) {
        String p=String.join(",",Collections.nCopies(scope.size(),"?"));
        args.addAll(scope); args.addAll(scope);
        return "(EXISTS(SELECT 1 FROM app.user_region_memberships m WHERE m.user_id=u.id AND m.region_id IN ("+p+"))"
            +" OR EXISTS(SELECT 1 FROM app.effective_region_permissions g WHERE g.user_id=u.id AND g.region_id IN ("+p+")))";
    }

    @Transactional
    public UserView createUser(AppUserPrincipal actor,CreateUserRequest request) {
        beginWrite(actor);
        requireAdminPermission(actor,"USER_CREATE");
        validateCreateRequest(request);
        Set<Long> scope=validateRoleScope(actor,request.roleCode(),request.regionIds(),"USER_CREATE",request.permissionCodes());
        Long id=jdbc.queryForObject("""
            INSERT INTO app.users(username,email,phone,display_name,password_hash,role_code,status,created_by)
            VALUES (?,?,?,?,?,?,'ACTIVE',?) RETURNING id
            """,Long.class,request.username().trim(),blankToNull(request.email()),blankToNull(request.phone()),
            request.displayName().trim(),passwordEncoder.encode(request.password()),request.roleCode().name(),actor.id());
        assignRoleScope(actor,id,request.roleCode(),scope,request.permissionCodes(),"Initial account authorization");
        audit(actor.id(),"USER_CREATE",id,"SUCCESS",request.roleCode().name());
        return projectMutation(actor,findUser(id));
    }

    @Transactional
    public UserView updateUser(AppUserPrincipal actor,long targetId,String ifMatch,UpdateUserRequest request) {
        beginWrite(actor);
        boolean self=actor.id()==targetId;
        if (self) {
            if (!hasRolePermission(actor.roleCode(),"USER_UPDATE_SELF")) throw new UserAccessDeniedException();
        } else {
            requireManagedUser(actor,targetId,"USER_UPDATE_MANAGED");
        }
        if (!StringUtils.hasText(ifMatch)) throw new PreconditionRequiredException();
        long expected=parseVersion(ifMatch);
        if (request==null || (!StringUtils.hasText(request.displayName()) && request.email()==null && request.phone()==null))
            throw new IllegalArgumentException("At least one editable field must be provided.");
        // Contact data are not a region-level account management entitlement.
        if (!self && !regions.hasCampusPermission(actor.id(),"USER_UPDATE_MANAGED")
            && (request.email()!=null || request.phone()!=null)) throw new UserAccessDeniedException();
        var oldName=findUser(targetId).displayName();
        int changed=jdbc.update("""
            UPDATE app.users SET display_name=COALESCE(?,display_name),email=COALESCE(?,email),
              phone=COALESCE(?,phone),updated_at=CURRENT_TIMESTAMP,row_version=row_version+1
            WHERE id=? AND row_version=?
            """,blankToNull(request.displayName()),blankToNull(request.email()),blankToNull(request.phone()),targetId,expected);
        if (changed==0) throw new UserVersionConflictException();
        audit(actor.id(),"USER_PROFILE_UPDATE",targetId,"SUCCESS",(self?"本人修改":"管理员修改")+" · 原姓名 "+oldName+(request.email()!=null?" · 提交邮箱字段":"")+(request.phone()!=null?" · 提交电话字段":""));
        return projectMutation(actor,findUser(targetId));
    }

    @Transactional
    public UserView changeStatus(AppUserPrincipal actor,long targetId,ChangeUserStatusRequest request) {
        beginWrite(actor);
        requireManagedUser(actor,targetId,"USER_STATUS_MANAGE");
        if (actor.id()==targetId || regions.isBootstrapAdmin(targetId)) throw new UserScopeDeniedException();
        if (request==null || !request.confirmed() || !StringUtils.hasText(request.reason())
            || !StringUtils.hasText(request.status()) || !Set.of("ACTIVE","DISABLED").contains(request.status()))
            throw new IllegalArgumentException("A valid status, reason and explicit confirmation are required.");
        String previous=jdbc.queryForObject("select status from app.users where id=? for update",String.class,targetId);
        int changed=jdbc.update("""
            UPDATE app.users SET status=?,credential_version=credential_version+1,
              updated_at=CURRENT_TIMESTAMP,row_version=row_version+1 WHERE id=?
            """,request.status(),targetId);
        if (changed==0) throw new UserScopeDeniedException();
        audit(actor.id(),"USER_STATUS_CHANGE",targetId,"SUCCESS",previous+" → "+request.status()+" · "+request.reason());
        return projectMutation(actor,findUser(targetId));
    }

    @Transactional
    public UserView changeRole(AppUserPrincipal actor,long targetId,ChangeRoleRequest request) {
        beginWrite(actor);
        UserView before=requireManagedUser(actor,targetId,"USER_ROLE_MANAGE");
        if (actor.id()==targetId || regions.isBootstrapAdmin(targetId)) throw new UserScopeDeniedException();
        if (request==null || !request.confirmed() || request.newRoleCode()==null || !StringUtils.hasText(request.reason()))
            throw new IllegalArgumentException("A new role, reason and explicit confirmation are required.");
        if (!"ACTIVE".equals(before.status())) throw new IllegalArgumentException("Enable the account before changing its role.");
        if (before.roleCode().equals(request.newRoleCode().name()))
            throw new IllegalArgumentException("The account already has this role.");
        Set<Long> scope=validateRoleScope(actor,request.newRoleCode(),request.regionIds(),"USER_ROLE_MANAGE",request.permissionCodes());
        jdbc.update("""
            UPDATE app.users SET role_code=?,credential_version=credential_version+1,
              updated_at=CURRENT_TIMESTAMP,row_version=row_version+1 WHERE id=?
            """,request.newRoleCode().name(),targetId);
        jdbc.update("""
            INSERT INTO app.user_role_history(user_id,old_role_code,new_role_code,changed_by,reason)
            VALUES (?,?,?,?,?)
            """,targetId,before.roleCode(),request.newRoleCode().name(),actor.id(),request.reason().trim());
        // A role replacement ends the old identity authority, including outstanding
        // delegations. Parent binding ensures downstream grants cannot revive.
        jdbc.update("""
            UPDATE app.region_grants SET revoked_at=CURRENT_TIMESTAMP,revoked_by=?,
              revocation_reason='Account role replaced'
            WHERE (grantee_admin_user_id=? OR grantor_admin_user_id=?)
              AND revoked_at IS NULL AND NOT is_bootstrap_grant
            """,actor.id(),targetId,targetId);
        jdbc.update("DELETE FROM app.user_region_memberships WHERE user_id=?",targetId);
        if(request.newRoleCode()!=RoleCode.BUSINESS_ADMIN)jdbc.update("DELETE FROM app.admin_totp WHERE user_id=?",targetId);
        assignRoleScope(actor,targetId,request.newRoleCode(),scope,request.permissionCodes(),"Controlled role replacement");
        audit(actor.id(),"USER_ROLE_CHANGE",targetId,"SUCCESS",before.roleCode()+"->"+request.newRoleCode()+" · "+request.reason().trim());
        return projectMutation(actor,findUser(targetId));
    }

    @Transactional(readOnly=true)
    public List<Long> technicianAreas(AppUserPrincipal actor,long id) {
        if(!Set.of("TECHNICIAN","ACCEPTOR").contains(requireManagedUser(actor,id,"USER_ROLE_MANAGE").roleCode()))
            throw new UserScopeDeniedException();
        return jdbc.queryForList("SELECT region_id FROM app.user_region_memberships WHERE user_id=? AND membership_type='SERVICE_AREA' ORDER BY region_id",Long.class,id);
    }

    @Transactional
    public void setTechnicianAreas(AppUserPrincipal actor,long id,String match,List<Long> ids) {
        beginWrite(actor);
        var old=technicianAreas(actor,id);
        var role=RoleCode.valueOf(requireManagedUser(actor,id,"USER_ROLE_MANAGE").roleCode());
        var selected=validateRoleScope(actor,role,ids,"USER_ROLE_MANAGE",List.of());
        if(!StringUtils.hasText(match))throw new PreconditionRequiredException();
        if(!selected.containsAll(old)&&Boolean.TRUE.equals(jdbc.queryForObject("""
            SELECT EXISTS(SELECT 1 FROM app.work_orders w
              LEFT JOIN app.work_order_acceptance_current c ON c.work_order_id=w.id AND c.status='ACTIVE'
              LEFT JOIN app.work_order_acceptance_assignments a ON a.id=c.assignment_id
              WHERE ? IN (w.current_technician_user_id,a.acceptor_user_id)
              AND w.status NOT IN ('CLOSED','CANCELLED','TERMINATED'))
            """,Boolean.class,id)))throw new IllegalArgumentException("请先交接未结工单，再缩小服务区域。");
        if(jdbc.update("UPDATE app.users SET row_version=row_version+1,updated_at=now() WHERE id=? AND row_version=?",id,parseVersion(match))!=1)
            throw new UserVersionConflictException();
        for(long area:old)if(!selected.contains(area))
            jdbc.update("DELETE FROM app.user_region_memberships WHERE user_id=? AND region_id=? AND membership_type='SERVICE_AREA'",id,area);
        selected.removeAll(old);
        assignRoleScope(actor,id,role,selected,List.of(),"调整服务区域");
        audit(actor.id(),"USER_PROFILE_UPDATE",id,"SUCCESS","SERVICE_AREA "+old+" -> "+ids);
    }

    @Transactional
    public void editSelf(AppUserPrincipal actor, String name, String current, String replacement,String ip,String code) {
        beginWrite(actor);
        boolean change=replacement!=null;
        if(change) {
            if(attempts.isBlocked(actor.username(),ip)||replacement.getBytes(java.nio.charset.StandardCharsets.UTF_8).length>72||replacement.isBlank())throw new IllegalArgumentException("Password policy");

            String hash=jdbc.queryForObject("SELECT password_hash FROM app.users WHERE id=? FOR UPDATE",String.class,actor.id());
            if(current==null || !passwordEncoder.matches(current,hash) || replacement.equals(current)||!factors.verify(actor.id(),code)){
                attempts.recordFailure(actor.username(),ip);
                throw new IllegalArgumentException("请核对当前密码并使用不同的新密码。");
            }
        }
        int count=jdbc.update("""
            UPDATE app.users SET display_name=?, password_hash=coalesce(?,password_hash),
            credential_version=credential_version+?,row_version=row_version+1,updated_at=now()
            WHERE id=? AND credential_version=? AND status='ACTIVE'
            """,name.strip(),change?passwordEncoder.encode(replacement):null,change?1:0,actor.id(),actor.credentialVersion());
        if(count!=1)throw new UserVersionConflictException();
        if(change)jdbc.update("DELETE FROM app.remember_devices WHERE user_id=?",actor.id());
        audit(actor.id(),"USER_PROFILE_UPDATE",actor.id(),"SUCCESS",change?"SELF_PASSWORD_CHANGE":"SELF_NAME");
    }

    @org.springframework.beans.factory.annotation.Autowired private com.webcoursetask.platform.auth.LoginAttemptService attempts;
    @org.springframework.beans.factory.annotation.Autowired private com.webcoursetask.platform.auth.FactorController factors;
    private void beginWrite(AppUserPrincipal actor) {
        regions.lockIdentityWrites();
        regions.assertCurrentActor(actor);
    }

    private void requireAdminPermission(AppUserPrincipal actor,String permission) {
        if (actor.roleCode()!=RoleCode.BUSINESS_ADMIN || !regions.hasPermission(actor.id(),permission))
            throw new UserAccessDeniedException();
    }

    private UserView requireManagedUser(AppUserPrincipal actor,long targetId,String permission) {
        requireAdminPermission(actor,permission);
        UserView target=findUser(targetId);
        if (regions.hasCampusPermission(actor.id(),permission)) return target;
        // Role/status and identity data are account-wide, not regional. Regional
        // managers must cover every membership; peer admins and campus-wide users
        // require campus authority for managed changes.
        if (!Set.of("TECHNICIAN","ACCEPTOR").contains(target.roleCode())) throw new UserScopeDeniedException();
        List<Long> memberships=jdbc.query("SELECT DISTINCT region_id FROM app.user_region_memberships WHERE user_id=?",
            (rs,row)->rs.getLong(1),targetId);
        List<Long> scope=regions.accessibleRegionIds(actor.id(),permission);
        if (memberships.isEmpty() || !scope.containsAll(memberships)) throw new UserScopeDeniedException();
        return target;
    }

    private Set<Long> validateRoleScope(AppUserPrincipal actor,RoleCode role,List<Long> regionIds,String permission,List<String> codes) {
        if (regionIds!=null && regionIds.size()>100) throw new IllegalArgumentException("Too many regions.");
        Set<Long> selected=regionIds==null?Set.of():new LinkedHashSet<>(regionIds);
        if (role!=RoleCode.BUSINESS_ADMIN && codes!=null && !codes.isEmpty())
            throw new IllegalArgumentException("Only business administrators receive delegated permission codes.");
        if (role==RoleCode.CAMPUS_USER) {
            if (!regions.hasCampusPermission(actor.id(),permission) || !selected.isEmpty()) throw new UserScopeDeniedException();
        } else {
            if (selected.isEmpty()) throw new IllegalArgumentException("At least one region is required.");
            for (Long id:selected) if (id==null || !regions.canAccessRegion(actor.id(),id,permission))
                throw new UserScopeDeniedException();
        }
        return selected;
    }

    private void assignRoleScope(AppUserPrincipal actor,long targetId,RoleCode role,Set<Long> scope,List<String> codes,String reason) {
        if (role==RoleCode.BUSINESS_ADMIN) {
            for (Long id:scope) regions.createAccountGrant(actor.id(),targetId,id,codes,reason);
        } else if (role==RoleCode.TECHNICIAN || role==RoleCode.ACCEPTOR) {
            for (Long id:scope) jdbc.update("""
                INSERT INTO app.user_region_memberships(user_id,region_id,membership_type,created_by)
                VALUES (?,?,'SERVICE_AREA',?)
                """,targetId,id,actor.id());
        }
    }

    private boolean hasRolePermission(RoleCode role,String permission) {
        return Boolean.TRUE.equals(jdbc.query("""
            SELECT EXISTS(SELECT 1 FROM app.role_permissions WHERE role_code=? AND permission_code=?)
            """,rs->rs.next()&&rs.getBoolean(1),role.name(),permission));
    }

    private UserView findUser(long id) {
        return jdbc.query("SELECT "+USER_COLUMNS+" FROM app.users u WHERE u.id=?",
            rs->{if(!rs.next())throw new UserScopeDeniedException();return mapUser(rs);},id);
    }

    private UserView mapUser(java.sql.ResultSet rs) throws java.sql.SQLException {
        return new UserView(rs.getLong("id"),rs.getString("username"),rs.getString("display_name"),
            rs.getString("email"),rs.getString("phone"),rs.getString("role_code"),rs.getString("status"),
            rs.getTimestamp("created_at").toInstant(),rs.getTimestamp("updated_at").toInstant(),rs.getLong("row_version"));
    }

    private UserView projectVisibleUser(AppUserPrincipal actor,UserView user,boolean campusRead) {
        if (actor.id()==user.id() || campusRead) return user;
        return new UserView(user.id(),user.username(),user.displayName(),null,null,user.roleCode(),user.status(),
            user.createdAt(),user.updatedAt(),user.rowVersion());
    }

    private UserView projectMutation(AppUserPrincipal actor,UserView user) {
        boolean campusRead=regions.hasCampusPermission(actor.id(),"USER_READ");
        if (actor.id()==user.id() || campusRead) return user;
        if (regions.hasPermission(actor.id(),"USER_READ")) {
            List<Long> scope=regions.accessibleRegionIds(actor.id(),"USER_READ");
            if (!scope.isEmpty()) {
                List<Object> args=new ArrayList<>();
                args.add(user.id());
                String predicate=scopedUserPredicate(scope,args);
                Boolean allowed=jdbc.query("SELECT EXISTS(SELECT 1 FROM app.users u WHERE u.id=? AND "+predicate+")",
                    rs->rs.next()&&rs.getBoolean(1),args.toArray());
                if (Boolean.TRUE.equals(allowed)) return projectVisibleUser(actor,user,false);
            }
        }
        // A successful write is not an implicit grant of USER_READ.
        return new UserView(user.id(),null,null,null,null,null,null,null,null,user.rowVersion());
    }

    private void audit(long actor,String action,long target,String outcome,String details) {
        jdbc.update("""
            INSERT INTO app.audit_events(actor_user_id,action_code,resource_type,resource_id,outcome,details)
            VALUES (?,?,'USER',?,?,jsonb_build_object('details',?) || (select jsonb_build_object('targetAccount',username,'targetName',display_name,'status',status) from app.users where id=?) || ?::jsonb)
            """,actor,action,Long.toString(target),outcome,details,target, com.webcoursetask.platform.auth.AuthAuditService.context());
    }

    private long parseVersion(String value) {
        try { long version=Long.parseLong(value.replace("\"","").replace("W/","").trim());
            if (version<0) throw new NumberFormatException(); return version;
        } catch (NumberFormatException ex) { throw new IllegalArgumentException("If-Match must contain the numeric row version."); }
    }
    private String blankToNull(String value) {return StringUtils.hasText(value)?value.trim():null;}
    private void validatePage(int page,int size) {
        if (page<1 || page>10000 || size<1 || size>100) throw new IllegalArgumentException("Invalid pagination values.");
    }
    private void validateCreateRequest(CreateUserRequest r) {
        if (r==null || !StringUtils.hasText(r.username()) || !r.username().matches("[A-Za-z0-9_]{4,20}")
            || !StringUtils.hasText(r.displayName()) || r.displayName().trim().length()>80 || r.password()==null
            || r.password().length()<12 || r.password().isBlank() || r.password().getBytes(java.nio.charset.StandardCharsets.UTF_8).length>72 || r.roleCode()==null)
            throw new IllegalArgumentException("Username, display name, role and a 12-128 character password are required.");
    }

    public record CreateUserRequest(String username,String email,String phone,String displayName,String password,RoleCode roleCode,List<Long> regionIds,List<String> permissionCodes) {}
    public record UpdateUserRequest(String displayName,String email,String phone) {}
    public record ChangeUserStatusRequest(String status,String reason,boolean confirmed) {}
    public record ChangeRoleRequest(RoleCode newRoleCode,String reason,boolean confirmed,List<Long> regionIds,List<String> permissionCodes) {}
    public record UserView(long id,String username,String displayName,String email,String phone,String roleCode,String status,Instant createdAt,Instant updatedAt,long rowVersion) {}
    public record UserPage(List<UserView> items,long total,int page,int size) {}
    public static class UserAccessDeniedException extends RuntimeException {}
    public static class UserScopeDeniedException extends RuntimeException {}
    public static class UserNotFoundException extends RuntimeException {}
    public static class UserVersionConflictException extends RuntimeException {}
    public static class PreconditionRequiredException extends RuntimeException {}
}
