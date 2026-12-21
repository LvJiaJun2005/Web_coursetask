package com.webcoursetask.platform.catalog;

import com.fasterxml.jackson.databind.JsonNode;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.dao.DataAccessException;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;
import java.util.List;
import java.util.Map;

import static com.webcoursetask.platform.catalog.CatalogAccess.*;

@Service
public class DirectoryService {
    private final CatalogAccess a;
    public DirectoryService(CatalogAccess a){this.a=a;}

    public record Region(long id,String code,String name,Long parentId,String status,long rowVersion,boolean leaf){}
    public record Category(long id,String code,String name,Long parentId,String status,long rowVersion,boolean leaf){}
    public record CreateRegion(String code,String name,long parentId,String reason){}
    public record Rename(String name,String reason){}
    public record CreateCategory(String code,String name,Long parentId,String reason){}
    public record EditCategory(String name,String status,String reason,boolean confirmed){}
    public record Boundary(JsonNode geometry,String source,String reason,boolean confirmed){}

    private static final String REGION_SQL="""
      SELECT r.id,r.region_code,r.region_name,r.parent_id,r.status,r.row_version,
        NOT EXISTS(SELECT 1 FROM app.regions c WHERE c.parent_id=r.id AND c.status='ACTIVE') AS leaf
      FROM app.regions r
      """;
    private static final String CATEGORY_SQL="""
      SELECT c.id,c.code,c.name,c.parent_id,c.status,c.row_version,
        NOT EXISTS(SELECT 1 FROM app.facility_categories child WHERE child.parent_id=c.id AND child.status='ACTIVE') AS leaf
      FROM app.facility_categories c
      """;
    private Region mapRegion(java.sql.ResultSet rs,int row)throws java.sql.SQLException{
        return new Region(rs.getLong(1),rs.getString(2),rs.getString(3),(Long)rs.getObject(4),rs.getString(5),rs.getLong(6),rs.getBoolean(7));
    }
    private Category mapCategory(java.sql.ResultSet rs,int row)throws java.sql.SQLException{
        return new Category(rs.getLong(1),rs.getString(2),rs.getString(3),(Long)rs.getObject(4),rs.getString(5),rs.getLong(6),rs.getBoolean(7));
    }
    private Region region(long id){
        return a.jdbc.query(REGION_SQL+" WHERE r.id=?",rs->{if(!rs.next())throw new CatalogNotFoundException();return mapRegion(rs,0);},id);
    }
    private Category category(long id){
        return a.jdbc.query(CATEGORY_SQL+" WHERE c.id=?",rs->{if(!rs.next())throw new CatalogNotFoundException();return mapCategory(rs,0);},id);
    }

    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public List<Region> regions(AppUserPrincipal actor){
        a.read(actor,"REGION_READ");
        var scope=a.authorization.accessibleRegionIds(actor.id(),"REGION_READ");
        var items=a.jdbc.query(REGION_SQL+" ORDER BY r.id",this::mapRegion);
        return items.stream().filter(r->scope.contains(r.id())).map(r->new Region(
            r.id(),r.code(),r.name(),scope.contains(r.parentId())?r.parentId():null,r.status(),r.rowVersion(),r.leaf())).toList();
    }

    @Transactional
    public Map<String,Long> createRegion(AppUserPrincipal actor,CreateRegion body,String key){
        a.write(actor,"REGION_MANAGE");a.region(actor,body.parentId(),"REGION_MANAGE");
        String reason=required(body.reason(),1000), fp=a.fingerprint(body);
        Long replay=a.replay(actor,"REGION_CREATE",key,fp);
        if(replay!=null){a.region(actor,replay,"REGION_MANAGE");return a.receipt(replay);}
        Region parent=region(body.parentId());
        if(!"ACTIVE".equals(parent.status()))throw new CatalogConflictException();
        // Campus root plus functional area plus management area, with a legacy shallow leaf allowed.
        Long depth=a.jdbc.queryForObject("SELECT count(*) FROM app.active_region_ancestry WHERE region_id=?",Long.class,parent.id());
        if(depth==null||depth>=3)throw new CatalogConflictException();
        if(a.exists("SELECT EXISTS(SELECT 1 FROM app.facilities WHERE region_id=? AND status<>'RETIRED')",parent.id()))
            throw new CatalogConflictException();
        Long id=a.jdbc.queryForObject("INSERT INTO app.regions(region_code,region_name,parent_id) VALUES(?,?,?) RETURNING id",
            Long.class,code(body.code()),required(body.name(),120),parent.id());
        snapshotRegion(actor,id,reason);a.audit(actor,"REGION_CREATE","REGION",id,reason);
        a.remember(actor,"REGION_CREATE",key,fp,id);return a.receipt(id);
    }

    @Transactional
    public Map<String,Long> renameRegion(AppUserPrincipal actor,long id,String expected,Rename body){
        a.write(actor,"REGION_MANAGE");a.region(actor,id,"REGION_MANAGE");
        Region r=region(id);compare(r.rowVersion(),expected);
        String reason=required(body.reason(),1000);
        a.jdbc.update("UPDATE app.regions SET region_name=?,row_version=row_version+1,updated_at=CURRENT_TIMESTAMP WHERE id=?",
            required(body.name(),120),id);
        snapshotRegion(actor,id,reason);a.audit(actor,"REGION_RENAME","REGION",id,reason);return a.receipt(id);
    }

    private void snapshotRegion(AppUserPrincipal actor,long id,String reason){
        Region r=region(id);
        a.jdbc.update("INSERT INTO app.region_catalog_history(region_id,version,snapshot,reason,actor_id) VALUES(?,?,?::jsonb,?,?)",
            id,r.rowVersion(),a.serialize(r),reason,actor.id());
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> regionHistory(AppUserPrincipal actor,long id){
        a.read(actor,"REGION_READ");a.region(actor,id,"REGION_READ");
        return a.jdbc.queryForList("""
            SELECT version,(CASE WHEN EXISTS(SELECT 1 FROM app.effective_region_permissions p
              JOIN app.active_region_ancestry ar ON p.region_id IS NULL OR p.region_id=ar.ancestor_id
              WHERE p.user_id=? AND p.permission_code='REGION_READ' AND ar.region_id=(h.snapshot->>'parentId')::bigint)
              THEN snapshot ELSE snapshot-'parentId' END)::text AS snapshot,reason,actor_id,recorded_at
            FROM app.region_catalog_history h WHERE region_id=? ORDER BY version DESC LIMIT 100
            """,actor.id(),id);
    }

    @Transactional
    public Map<String,Long> createBoundary(AppUserPrincipal actor,long id,String key,Boundary body){
        a.write(actor,"REGION_BOUNDARY_MANAGE");a.campus(actor,"REGION_BOUNDARY_MANAGE");a.region(actor,id,"REGION_BOUNDARY_MANAGE");
        confirm(body.confirmed());
        String source=required(body.source(),200),reason=required(body.reason(),1000);
        if(body.geometry()==null || !body.geometry().isObject() || body.geometry().has("crs") ||
            !List.of("Polygon","MultiPolygon").contains(body.geometry().path("type").asText()))
            throw new IllegalArgumentException("WGS84 Polygon or MultiPolygon required.");
        String geo=a.serialize(body.geometry());
        if(geo.length()>100000)throw new IllegalArgumentException("Boundary too large.");
        String fp=a.fingerprint(List.of(id,body));
        Long replay=a.replay(actor,"BOUNDARY_CREATE",key,fp);if(replay!=null)return a.receipt(replay);
        boolean valid;
        try{
            valid=a.exists("""
              WITH input AS (SELECT public.ST_SetSRID(public.ST_GeomFromGeoJSON(?),4326) g)
              SELECT public.ST_IsValid(g) AND NOT public.ST_IsEmpty(g) AND public.ST_NDims(g)=2
                AND public.ST_NPoints(g)<=5000 AND public.ST_XMin(g)>=-180 AND public.ST_XMax(g)<=180
                AND public.ST_YMin(g)>=-90 AND public.ST_YMax(g)<=90 AND public.ST_Area(g)>0 FROM input
              """,geo);
        }catch(DataAccessException ex){throw new IllegalArgumentException("Invalid geometry.");}
        if(!valid)throw new IllegalArgumentException("Invalid boundary geometry.");
        Long versionId=a.jdbc.queryForObject("""
          INSERT INTO app.region_boundary_versions(region_id,version,boundary,source,reason,actor_id)
          SELECT ?,COALESCE(max(version),0)+1,public.ST_Multi(public.ST_SetSRID(public.ST_GeomFromGeoJSON(?),4326)),?,?,?
          FROM app.region_boundary_versions WHERE region_id=? RETURNING id
          """,Long.class,id,geo,source,reason,actor.id(),id);
        a.remember(actor,"BOUNDARY_CREATE",key,fp,versionId);
        a.audit(actor,"REGION_BOUNDARY_CREATE","REGION",id,reason);return a.receipt(versionId);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> boundaries(AppUserPrincipal actor,long id){
        a.read(actor,"REGION_READ");a.region(actor,id,"REGION_READ");
        return a.jdbc.queryForList("""
          SELECT id,version,public.ST_AsGeoJSON(boundary) AS geometry,source,reason,actor_id,effective_from
          FROM app.region_boundary_versions WHERE region_id=? ORDER BY version DESC LIMIT 100
          """,id);
    }

    @Transactional(readOnly=true)
    public List<Category> categories(AppUserPrincipal actor,boolean management){
        a.authorization.assertCurrentActor(actor);
        if(management){a.read(actor,"FACILITY_CATEGORY_MANAGE");a.campus(actor,"FACILITY_CATEGORY_MANAGE");}
        return a.jdbc.query(CATEGORY_SQL+(management?"":" WHERE c.status='ACTIVE'")+" ORDER BY c.id",this::mapCategory);
    }

    @Transactional
    public Map<String,Long> createCategory(AppUserPrincipal actor,String key,CreateCategory body){
        a.write(actor,"FACILITY_CATEGORY_MANAGE");a.campus(actor,"FACILITY_CATEGORY_MANAGE");
        String reason=required(body.reason(),1000),fp=a.fingerprint(body);
        Long replay=a.replay(actor,"CATEGORY_CREATE",key,fp);if(replay!=null)return a.receipt(replay);
        if(body.parentId()!=null){
            Category p=category(body.parentId());
            if(!"ACTIVE".equals(p.status()))throw new CatalogConflictException();
            Long depth=a.jdbc.queryForObject("""
              WITH RECURSIVE parents AS(SELECT id,parent_id FROM app.facility_categories WHERE id=?
                UNION SELECT c.id,c.parent_id FROM app.facility_categories c JOIN parents p ON c.id=p.parent_id)
              SELECT count(*) FROM parents
              """,Long.class,p.id());
            if(depth==null||depth>=3)throw new CatalogConflictException();
        }
        Long id=a.jdbc.queryForObject("INSERT INTO app.facility_categories(code,name,parent_id) VALUES(?,?,?) RETURNING id",
            Long.class,code(body.code()),required(body.name(),120),body.parentId());
        snapshotCategory(actor,id,reason);a.remember(actor,"CATEGORY_CREATE",key,fp,id);
        a.audit(actor,"CATEGORY_CREATE","FACILITY_CATEGORY",id,reason);return a.receipt(id);
    }

    @Transactional
    public Map<String,Long> editCategory(AppUserPrincipal actor,long id,String expected,EditCategory body){
        a.write(actor,"FACILITY_CATEGORY_MANAGE");a.campus(actor,"FACILITY_CATEGORY_MANAGE");
        Category c=category(id);compare(c.rowVersion(),expected);confirm(body.confirmed());
        String status=body.status(),reason=required(body.reason(),1000);
        if(status==null||!List.of("ACTIVE","DISABLED").contains(status))throw new IllegalArgumentException("Invalid category status.");
        if("DISABLED".equals(status) && !c.leaf())throw new CatalogConflictException();
        if("ACTIVE".equals(status)&&c.parentId()!=null&&!"ACTIVE".equals(category(c.parentId()).status()))
            throw new CatalogConflictException();
        a.jdbc.update("UPDATE app.facility_categories SET name=?,status=?,row_version=row_version+1 WHERE id=?",
            required(body.name(),120),status,id);
        snapshotCategory(actor,id,reason);a.audit(actor,"CATEGORY_EDIT","FACILITY_CATEGORY",id,reason);return a.receipt(id);
    }

    private void snapshotCategory(AppUserPrincipal actor,long id,String reason){
        Category c=category(id);
        a.jdbc.update("INSERT INTO app.facility_category_versions(category_id,version,name,status,actor_id,reason) VALUES(?,?,?,?,?,?)",
            id,c.rowVersion(),c.name(),c.status(),actor.id(),reason);
    }
    @Transactional(readOnly=true)
    public List<Map<String,Object>> categoryHistory(AppUserPrincipal actor,long id){
        a.read(actor,"FACILITY_CATEGORY_MANAGE");a.campus(actor,"FACILITY_CATEGORY_MANAGE");category(id);
        return a.jdbc.queryForList("SELECT version,name,status,reason,actor_id,recorded_at FROM app.facility_category_versions WHERE category_id=? ORDER BY version DESC LIMIT 100",id);
    }
}
