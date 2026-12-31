package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.catalog.CatalogAccess.CatalogConflictException;
import com.webcoursetask.platform.catalog.CatalogAccess.CatalogNotFoundException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.List;
import java.util.Map;

import static com.webcoursetask.platform.catalog.CatalogAccess.*;

@Service
public class FaultCategoryService {
    private final CatalogAccess access;
    private final JdbcTemplate jdbc;

    public FaultCategoryService(CatalogAccess access, JdbcTemplate jdbc) {
        this.access = access;
        this.jdbc = jdbc;
    }

    public record GlobalCreate(String code, String name, Long parentId, String severityReference, String reason, boolean root) {}
    public record GlobalVersion(String name, String severityReference, String status, String reason, boolean confirmed) {}
    public record RegionalCreate(String code, String name, Long parentId, long globalCategoryVersionId, String reason, boolean root) {}
    public record RegionalVersion(String name, long globalCategoryVersionId, String status, String reason, boolean confirmed) {}

    private record GlobalIdentity(long id, int level, Long parentId, long currentVersion, String status, long rowVersion) {}
    private record RegionalIdentity(long id, long regionId, int level, Long parentId, long currentVersion, String status, long rowVersion) {}

    private GlobalIdentity global(long id) {
        return jdbc.query("""
            SELECT id,level,parent_id,current_version,status,row_version
            FROM app.fault_categories WHERE id=?
            """, rs -> {
                if (!rs.next()) throw new CatalogNotFoundException();
                return new GlobalIdentity(rs.getLong(1),rs.getInt(2),(Long)rs.getObject(3),
                    rs.getLong(4),rs.getString(5),rs.getLong(6));
            }, id);
    }

    private RegionalIdentity regional(long regionId,long id) {
        return jdbc.query("""
            SELECT id,region_id,level,parent_id,current_version,status,row_version
            FROM app.region_fault_categories WHERE region_id=? AND id=?
            """, rs -> {
                if (!rs.next()) throw new CatalogNotFoundException();
                return new RegionalIdentity(rs.getLong(1),rs.getLong(2),rs.getInt(3),(Long)rs.getObject(4),
                    rs.getLong(5),rs.getString(6),rs.getLong(7));
            }, regionId,id);
    }

    private long globalParentVersion(Long parentId) {
        if (parentId == null) return 0;
        GlobalIdentity parent = global(parentId);
        if (parent.level()!=1 || !"ACTIVE".equals(parent.status())) throw new CatalogConflictException();
        return jdbc.queryForObject("""
            SELECT id FROM app.fault_category_versions
            WHERE category_id=? AND version=? AND status='ACTIVE'
            """,Long.class,parentId,parent.currentVersion());
    }

    private long regionalParentVersion(long regionId,Long parentId) {
        if (parentId == null) return 0;
        RegionalIdentity parent = regional(regionId,parentId);
        if (parent.level()<1 || parent.level()>=3 || !"ACTIVE".equals(parent.status())) throw new CatalogConflictException();
        return jdbc.queryForObject("""
            SELECT id FROM app.region_fault_category_versions
            WHERE category_id=? AND region_id=? AND version=? AND status='ACTIVE'
            """,Long.class,parentId,regionId,parent.currentVersion());
    }

    @Transactional
    public Map<String,Long> createGlobal(AppUserPrincipal actor, GlobalCreate body, String key) {
        access.write(actor,"FAULT_CATEGORY_MANAGE");
        access.campus(actor,"FAULT_CATEGORY_MANAGE");
        String fp=access.fingerprint(body); Long replay=access.replay(actor,"FAULT_CATEGORY_CREATE_GLOBAL",key,fp);
        if(replay!=null){global(replay);return access.receipt(replay);}
        String code=CatalogAccess.code(body.code());
        String name=CatalogAccess.required(body.name(),120);
        String reason=CatalogAccess.required(body.reason(),1000);
        Long parent;
        if(body.root()){
            if(body.parentId()!=null&&body.parentId()>0) throw new IllegalArgumentException("A root category cannot have a parent.");
            parent=null;
        }else{
            parent=body.parentId();
            if(parent==null||parent==0L) throw new IllegalArgumentException("A child category requires a parent.");
        }
        long parentVersion=globalParentVersion(parent);
        Long id;
        if(parent==null){
            id=jdbc.queryForObject("""
                INSERT INTO app.fault_categories(code,level) VALUES(?,1) RETURNING id
                """,Long.class,code);
            jdbc.update("""
                INSERT INTO app.fault_category_versions(category_id,version,name,severity_reference,status,reason,actor_id)
                VALUES(?,1,?,?,'ACTIVE',?,?)
                """,id,name,CatalogAccess.optional(body.severityReference(),40),reason,actor.id());
        }else{
            id=jdbc.queryForObject("""
                INSERT INTO app.fault_categories(code,level,parent_id) VALUES(?,2,?) RETURNING id
                """,Long.class,code,parent);
            jdbc.update("""
                INSERT INTO app.fault_category_versions(category_id,version,parent_category_version_id,name,
                  severity_reference,status,reason,actor_id)
                VALUES(?,1,?,?,?,'ACTIVE',?,?)
                """,id,parentVersion,name,CatalogAccess.optional(body.severityReference(),40),reason,actor.id());
        }
        access.audit(actor,"FAULT_CATEGORY_CREATE","FAULT_CATEGORY",id,reason);
        access.remember(actor,"FAULT_CATEGORY_CREATE_GLOBAL",key,fp,id);
        return access.receipt(id);
    }

    @Transactional
    public Map<String,Long> publishGlobal(AppUserPrincipal actor,long id,String ifMatch,String key,GlobalVersion body) {
        access.write(actor,"FAULT_CATEGORY_MANAGE");
        access.campus(actor,"FAULT_CATEGORY_MANAGE");
        String fp=access.fingerprint(List.of(id,ifMatch==null?"":ifMatch,body));
        Long replay=access.replay(actor,"FAULT_CATEGORY_PUBLISH_GLOBAL",key,fp);
        if(replay!=null){global(replay);return access.receipt(replay);}
        GlobalIdentity current=global(id);
        CatalogAccess.compare(current.rowVersion(),ifMatch);
        String status=body.status();
        if (status==null || !List.of("ACTIVE","DISABLED").contains(status)) throw new IllegalArgumentException("Invalid category status.");
        if ("DISABLED".equals(status) && !body.confirmed()) throw new IllegalArgumentException("Disabling a category requires explicit confirmation.");
        if ("DISABLED".equals(status) && jdbc.queryForObject("""
            SELECT EXISTS(SELECT 1 FROM app.fault_categories c WHERE c.parent_id=? AND c.status='ACTIVE')
            """,Boolean.class,id)) throw new CatalogConflictException();
        String reason=CatalogAccess.required(body.reason(),1000);
        long next=current.currentVersion()+1;
        if(current.parentId()!=null && !"ACTIVE".equals(global(current.parentId()).status())) throw new CatalogConflictException();
        Long parentVersion=current.parentId()==null?null:globalParentVersion(current.parentId());
        jdbc.update("""
            INSERT INTO app.fault_category_versions(category_id,version,parent_category_version_id,name,
              severity_reference,status,reason,actor_id)
            VALUES(?,?,?,?,?,?,?,?)
            """,id,next,parentVersion,CatalogAccess.required(body.name(),120),
            CatalogAccess.optional(body.severityReference(),40),status,reason,actor.id());
        jdbc.update("""
            UPDATE app.fault_categories SET current_version=?,status=?,row_version=row_version+1 WHERE id=?
            """,next,status,id);
        access.audit(actor,"FAULT_CATEGORY_VERSION_PUBLISH","FAULT_CATEGORY",id,reason);
        access.remember(actor,"FAULT_CATEGORY_PUBLISH_GLOBAL",key,fp,id);
        return access.receipt(id);
    }

    @Transactional
    public Map<String,Long> createRegional(AppUserPrincipal actor,long regionId,RegionalCreate body,String key) {
        access.write(actor,"FAULT_CATEGORY_MANAGE");
        access.region(actor,regionId,"FAULT_CATEGORY_MANAGE");
        if (!access.authorization.isValidRegion(regionId)) throw new CatalogNotFoundException();
        String fp=access.fingerprint(List.of(regionId,body)); Long replay=access.replay(actor,"FAULT_CATEGORY_CREATE_REGIONAL",key,fp);
        if(replay!=null){regional(regionId,replay);return access.receipt(replay);}
        String code=CatalogAccess.code(body.code());
        String name=CatalogAccess.required(body.name(),120);
        String reason=CatalogAccess.required(body.reason(),1000);
        Long parent;
        if(body.root()){
            if(body.parentId()!=null&&body.parentId()>0) throw new IllegalArgumentException("A regional root category cannot have a parent.");
            parent=null;
        }else{
            parent=body.parentId();
            if(parent==null||parent==0L) throw new IllegalArgumentException("A regional child category requires a parent.");
        }
        long parentVersion=regionalParentVersion(regionId,parent);
        int level=parent==null?1:regional(regionId,parent).level()+1;
        if (level>3) throw new CatalogConflictException();
        Long id;
        if(parent==null){
            id=jdbc.queryForObject("""
                INSERT INTO app.region_fault_categories(region_id,code,level) VALUES(?,?,1) RETURNING id
                """,Long.class,regionId,code);
            jdbc.update("""
                INSERT INTO app.region_fault_category_versions(category_id,region_id,version,
                  global_category_version_id,name,status,reason,actor_id)
                VALUES(?,?,1,?,?,'ACTIVE',?,?)
                """,id,regionId,body.globalCategoryVersionId(),name,reason,actor.id());
        }else{
            id=jdbc.queryForObject("""
                INSERT INTO app.region_fault_categories(region_id,code,level,parent_id) VALUES(?,?,?,?) RETURNING id
                """,Long.class,regionId,code,level,parent);
            jdbc.update("""
                INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
                  global_category_version_id,name,status,reason,actor_id)
                VALUES(?,?,1,?,?,?,'ACTIVE',?,?)
                """,id,regionId,parentVersion,body.globalCategoryVersionId(),name,reason,actor.id());
        }
        access.audit(actor,"REGION_FAULT_CATEGORY_CREATE","REGION_FAULT_CATEGORY",id,reason);
        access.remember(actor,"FAULT_CATEGORY_CREATE_REGIONAL",key,fp,id);
        return access.receipt(id);
    }

    @Transactional
    public Map<String,Long> publishRegional(AppUserPrincipal actor,long regionId,long id,String ifMatch,String key,RegionalVersion body) {
        access.write(actor,"FAULT_CATEGORY_MANAGE");
        access.region(actor,regionId,"FAULT_CATEGORY_MANAGE");
        String fp=access.fingerprint(List.of(regionId,id,ifMatch==null?"":ifMatch,body));
        Long replay=access.replay(actor,"FAULT_CATEGORY_PUBLISH_REGIONAL",key,fp);
        if(replay!=null){regional(regionId,replay);return access.receipt(replay);}
        RegionalIdentity current=regional(regionId,id);
        CatalogAccess.compare(current.rowVersion(),ifMatch);
        String status=body.status();
        if (status==null || !List.of("ACTIVE","DISABLED").contains(status)) throw new IllegalArgumentException("Invalid category status.");
        if ("DISABLED".equals(status) && !body.confirmed()) throw new IllegalArgumentException("Disabling a category requires explicit confirmation.");
        if ("DISABLED".equals(status) && jdbc.queryForObject("""
            SELECT EXISTS(SELECT 1 FROM app.region_fault_categories c
              WHERE c.parent_id=? AND c.status='ACTIVE')
            """,Boolean.class,id)) throw new CatalogConflictException();
        String reason=CatalogAccess.required(body.reason(),1000);
        long next=current.currentVersion()+1;
        if(current.parentId()!=null && !"ACTIVE".equals(regional(regionId,current.parentId()).status())) throw new CatalogConflictException();
        Long parentVersion=current.parentId()==null?null:regionalParentVersion(regionId,current.parentId());
        jdbc.update("""
            INSERT INTO app.region_fault_category_versions(category_id,region_id,version,parent_category_version_id,
              global_category_version_id,name,status,reason,actor_id)
            VALUES(?,?,?,?,?,?,?, ?,?)
            """,id,regionId,next,parentVersion,body.globalCategoryVersionId(),
            CatalogAccess.required(body.name(),120),status,reason,actor.id());
        jdbc.update("""
            UPDATE app.region_fault_categories SET current_version=?,status=?,row_version=row_version+1 WHERE id=?
            """,next,status,id);
        access.audit(actor,"REGION_FAULT_CATEGORY_VERSION_PUBLISH","REGION_FAULT_CATEGORY",id,reason);
        access.remember(actor,"FAULT_CATEGORY_PUBLISH_REGIONAL",key,fp,id);
        return access.receipt(id);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> options(Long regionId) {
        if (regionId != null) {
            if (!access.authorization.isValidRegion(regionId)) throw new CatalogNotFoundException();
            List<Map<String,Object>> regional=jdbc.queryForList("""
                SELECT c.id,c.code,c.level,c.parent_id AS "parentId",v.id AS "categoryVersionId",
                  v.version,v.name,v.global_category_version_id AS "globalCategoryVersionId",
                  gv.category_id AS "globalCategoryId",gc.code AS "globalCategoryCode",gv.name AS "globalCategoryName"
                FROM app.region_fault_categories c
                JOIN app.region_fault_category_versions v ON v.category_id=c.id AND v.version=c.current_version
                JOIN app.fault_category_versions gv ON gv.id=v.global_category_version_id
                JOIN app.fault_categories gc ON gc.id=gv.category_id
                WHERE c.region_id=? AND c.status='ACTIVE' AND v.status='ACTIVE'
                  AND gv.status='ACTIVE' AND gc.status='ACTIVE'
                ORDER BY c.level,c.id
                """,regionId);
            boolean configured=jdbc.queryForObject("""
                SELECT EXISTS(SELECT 1 FROM app.region_fault_categories WHERE region_id=? AND status='ACTIVE')
                """,Boolean.class,regionId);
            if (configured) return regional;
        }
        return jdbc.queryForList("""
            SELECT c.id,c.code,c.level,c.parent_id AS "parentId",v.id AS "categoryVersionId",
              v.version,v.name,v.severity_reference AS "severityReference"
            FROM app.fault_categories c
            JOIN app.fault_category_versions v ON v.category_id=c.id AND v.version=c.current_version
            WHERE c.status='ACTIVE' AND v.status='ACTIVE'
            ORDER BY c.level,c.id
            """);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> managedGlobal(AppUserPrincipal actor) {
        access.read(actor,"FAULT_CATEGORY_MANAGE");
        access.campus(actor,"FAULT_CATEGORY_MANAGE");
        return jdbc.queryForList("""
            SELECT c.id,c.code,c.level,c.parent_id AS "parentId",c.current_version AS "currentVersion",
              c.status,c.row_version AS "rowVersion",v.name,v.severity_reference AS "severityReference",v.reason
            FROM app.fault_categories c JOIN app.fault_category_versions v
              ON v.category_id=c.id AND v.version=c.current_version ORDER BY c.level,c.id
            """);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> managedRegional(AppUserPrincipal actor,long regionId) {
        access.read(actor,"FAULT_CATEGORY_MANAGE");
        access.region(actor,regionId,"FAULT_CATEGORY_MANAGE");
        return jdbc.queryForList("""
            SELECT c.id,c.region_id AS "regionId",c.code,c.level,c.parent_id AS "parentId",
              c.current_version AS "currentVersion",c.status,c.row_version AS "rowVersion",
              v.name,v.global_category_version_id AS "globalCategoryVersionId",v.reason
            FROM app.region_fault_categories c JOIN app.region_fault_category_versions v
              ON v.category_id=c.id AND v.version=c.current_version
            WHERE c.region_id=? ORDER BY c.level,c.id
            """,regionId);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> reportRegions() {
        return jdbc.queryForList("""
            SELECT DISTINCT r.id,r.region_code AS code,r.region_name AS name,r.parent_id AS "parentId"
            FROM app.regions r JOIN app.active_region_ancestry a ON a.region_id=r.id
            WHERE NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=r.id AND child.status='ACTIVE')
            ORDER BY r.id
            """);
    }
}
