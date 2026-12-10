package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RoleCode;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;

import java.time.Instant;
import java.time.LocalDate;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import static com.webcoursetask.platform.catalog.CatalogAccess.*;

@Service
public class FacilityService {
    private final CatalogAccess a;
    public FacilityService(CatalogAccess a){this.a=a;}

    public record Create(String name,long categoryId,long regionId,String locationText,LocalDate installedOn,
        String responsibleDepartment,String internalNote,boolean publicVisible,Location location,String reason){}
    public record Edit(String name,long categoryId,String locationText,LocalDate installedOn,
        String responsibleDepartment,String internalNote,boolean publicVisible,String reason){}
    public record Location(Double longitude,Double latitude,String source,Instant collectedAt,String accuracyNote,
        boolean verified){}
    public record LocationChange(long regionId,String locationText,Location location,String reason){}
    public record StatusChange(String status,String reason,boolean confirmed){}
    public record Replacement(Create facility,String reason,boolean confirmed){}
    public record Page(List<Map<String,Object>> items,long total,int page,int size){}
    private record Identity(long id,long regionId,String status,long version){}
    private record PointCheck(Long regionBoundaryId,Long campusBoundaryId,String issue){}

    private static final String FROM=" "+"""
        FROM app.facilities f JOIN app.regions r ON r.id=f.region_id
        JOIN app.facility_category_versions cv ON cv.id=f.category_version_id
        LEFT JOIN LATERAL (SELECT * FROM app.facility_location_history h WHERE h.facility_id=f.id ORDER BY h.id DESC LIMIT 1) l ON TRUE
        LEFT JOIN LATERAL (SELECT id FROM app.region_boundary_versions WHERE region_id=f.region_id ORDER BY version DESC LIMIT 1) rb ON TRUE
        LEFT JOIN LATERAL (SELECT b.id FROM app.region_boundary_versions b JOIN app.regions root ON root.id=b.region_id
                            WHERE root.parent_id IS NULL ORDER BY b.version DESC LIMIT 1) cb ON TRUE
        """;
    private static final String VERIFIED="""
        (l.verification='VERIFIED' AND l.region_boundary_id=rb.id AND l.campus_boundary_id=cb.id
         AND NOT EXISTS(SELECT 1 FROM app.regions other
          JOIN LATERAL (SELECT boundary FROM app.region_boundary_versions b WHERE b.region_id=other.id ORDER BY version DESC LIMIT 1) ob ON TRUE
          WHERE other.id<>f.region_id AND other.parent_id IS NOT NULL
           AND EXISTS(SELECT 1 FROM app.active_region_ancestry ar WHERE ar.region_id=other.id)
           AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=other.id AND child.status='ACTIVE')
           AND public.ST_Covers(ob.boundary,l.point)))
        """;

    private static final String PUBLIC_COLUMNS="""
        f.id,f.facility_no AS "facilityNo",f.name,f.category_id AS "categoryId",cv.name AS "categoryName",
        r.region_name AS "regionName",f.location_text AS "locationText",f.status,
        """;
    private static final String PUBLIC_POINT="CASE WHEN "+VERIFIED+" THEN public.ST_X(l.point) END AS longitude,"
        +"CASE WHEN "+VERIFIED+" THEN public.ST_Y(l.point) END AS latitude,"
        +"CASE WHEN "+VERIFIED+" THEN 'VERIFIED' WHEN l.point IS NULL THEN 'MISSING' ELSE 'UNVERIFIED' END AS verification";
    private static final String ADMIN_COLUMNS=PUBLIC_COLUMNS+"""
        f.region_id AS "regionId",f.category_version_id AS "categoryVersionId",
        f.installed_on AS "installedOn",f.responsible_department AS "responsibleDepartment",
        f.internal_note AS "internalNote",f.public_visible AS "publicVisible",f.row_version AS "rowVersion",
        public.ST_X(l.point) AS longitude,public.ST_Y(l.point) AS latitude,
        l.source,l.collected_at AS "collectedAt",l.accuracy_note AS "accuracyNote",
        """;
    private static final String ADMIN_POINT="CASE WHEN "+VERIFIED+" THEN 'VERIFIED' WHEN l.point IS NULL THEN 'MISSING' ELSE 'UNVERIFIED' END AS verification,"
        +"CASE WHEN l.verification='VERIFIED' AND NOT COALESCE("+VERIFIED+",FALSE) THEN 'BOUNDARY_CHANGED_OR_OVERLAP' ELSE l.quality_issue END AS \"qualityIssue\"";

    private boolean publicView(AppUserPrincipal actor,String view){
        a.authorization.assertCurrentActor(actor);
        if(view!=null&&!List.of("public","management").contains(view))throw new IllegalArgumentException("Invalid view.");
        if("management".equals(view)|| (view==null&&actor.roleCode()==RoleCode.BUSINESS_ADMIN)){
            a.read(actor,"FACILITY_READ");return false;
        }
        return true;
    }
    private String visiblePredicate(AppUserPrincipal actor,boolean pub,List<Object> args){
        if(pub)return "f.public_visible AND f.status='ACTIVE' AND EXISTS(SELECT 1 FROM app.active_region_ancestry ar WHERE ar.region_id=f.region_id)";
        args.add(actor.id());
        return """
            EXISTS(SELECT 1 FROM app.effective_region_permissions p JOIN app.active_region_ancestry ar
                ON p.region_id IS NULL OR p.region_id=ar.ancestor_id
                WHERE p.user_id=? AND p.permission_code='FACILITY_READ' AND ar.region_id=f.region_id)
            """;
    }

    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public Page list(AppUserPrincipal actor,String view,Long region,Long category,String status,String q,int page,int size){
        if(page<1||page>10000||size<1||size>100)throw new IllegalArgumentException("Invalid pagination.");
        boolean pub=publicView(actor,view);
        List<Object> args=new ArrayList<>();
        String predicate=visiblePredicate(actor,pub,args);
        if(region!=null){
            if(!pub)a.region(actor,region,"FACILITY_READ");
            predicate+=" AND EXISTS(SELECT 1 FROM app.active_region_ancestry ar WHERE ar.region_id=f.region_id AND ar.ancestor_id=?)";
            args.add(region);
        }
        if(category!=null){predicate+=" AND f.category_id=?";args.add(category);}
        if(status!=null&&!status.isBlank()){
            if(!List.of("ACTIVE","DISABLED","RETIRED").contains(status))throw new IllegalArgumentException("Invalid status.");
            predicate+=" AND f.status=?";args.add(status);
        }
        if(q!=null&&!q.isBlank()){
            String search=required(q,120);
            predicate+=" AND (strpos(lower(f.name),lower(?))>0 OR strpos(lower(f.facility_no),lower(?))>0)";
            args.add(search);args.add(search);
        }
        Long total=a.jdbc.queryForObject("SELECT count(*) "+FROM+" WHERE "+predicate,Long.class,args.toArray());
        args.add(size);args.add((long)(page-1)*size);
        return new Page(a.jdbc.queryForList("SELECT "+(pub?PUBLIC_COLUMNS+PUBLIC_POINT:ADMIN_COLUMNS+ADMIN_POINT)+FROM+
            " WHERE "+predicate+" ORDER BY f.id LIMIT ? OFFSET ?",args.toArray()),total==null?0:total,page,size);
    }

    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public Map<String,Object> detail(AppUserPrincipal actor,long id,String view){
        boolean pub=publicView(actor,view);List<Object> args=new ArrayList<>();
        args.add(id);String predicate=visiblePredicate(actor,pub,args);
        List<Map<String,Object>> data=a.jdbc.queryForList("SELECT "+(pub?PUBLIC_COLUMNS+PUBLIC_POINT:ADMIN_COLUMNS+ADMIN_POINT)+
            FROM+" WHERE f.id=? AND "+predicate,args.toArray());
        if(data.isEmpty())throw new CatalogNotFoundException();return data.getFirst();
    }

    private Identity identity(long id){
        return a.jdbc.query("SELECT id,region_id,status,row_version FROM app.facilities WHERE id=?",
            rs->{if(!rs.next())throw new CatalogNotFoundException();return new Identity(rs.getLong(1),rs.getLong(2),rs.getString(3),rs.getLong(4));},id);
    }
    private Identity scoped(AppUserPrincipal actor,long id,String permission){
        Identity i=identity(id);a.region(actor,i.regionId(),permission);return i;
    }
    private Identity mutable(AppUserPrincipal actor,long id,String permission,String version){
        Identity i=scoped(actor,id,permission);compare(i.version(),version);
        if("RETIRED".equals(i.status()))throw new CatalogConflictException();return i;
    }
    private void leaf(long region){
        if(!a.exists("""
            SELECT EXISTS(SELECT 1 FROM app.regions r JOIN app.active_region_ancestry ar ON ar.region_id=r.id
              WHERE r.id=? AND r.parent_id IS NOT NULL
              AND NOT EXISTS(SELECT 1 FROM app.regions c WHERE c.parent_id=r.id AND c.status='ACTIVE'))
            """,region))throw new CatalogConflictException();
    }
    private long categoryVersion(long category){
        Long result=a.jdbc.query("""
            SELECT v.id FROM app.facility_categories c JOIN app.facility_category_versions v
             ON v.category_id=c.id AND v.version=c.row_version
             WHERE c.id=? AND c.status='ACTIVE'
            """,rs->rs.next()?rs.getLong(1):null,category);
        if(result==null)throw new CatalogConflictException();return result;
    }
    private void date(LocalDate date){
        if(date!=null&&date.isAfter(LocalDate.now()))throw new IllegalArgumentException("Installation date cannot be in the future.");
    }

    @Transactional
    public Map<String,Long> create(AppUserPrincipal actor,String key,Create body){
        a.write(actor,"FACILITY_CREATE");a.region(actor,body.regionId(),"FACILITY_CREATE");
        String fp=a.fingerprint(body);Long replay=a.replay(actor,"FACILITY_CREATE",key,fp);
        if(replay!=null){scoped(actor,replay,"FACILITY_CREATE");return a.receipt(replay);}
        long id=insert(actor,body,required(body.reason(),1000));
        a.remember(actor,"FACILITY_CREATE",key,fp,id);return a.receipt(id);
    }
    // Only the import service calls this path, inside its atomic batch transaction.
    // Reuse the normal facility insert, numbering, snapshots and lifecycle rules.
    long insertFromImport(AppUserPrincipal actor,Create body,String status,String reason){
        if(!org.springframework.transaction.support.TransactionSynchronizationManager.isActualTransactionActive())
            throw new IllegalStateException("An active batch transaction is required.");
        a.write(actor,"FACILITY_CREATE");
        a.region(actor,body.regionId(),"FACILITY_IMPORT");
        a.region(actor,body.regionId(),"FACILITY_CREATE");
        a.region(actor,body.regionId(),"FACILITY_READ");
        if(!List.of("ACTIVE","DISABLED").contains(status))throw new IllegalArgumentException("Invalid import lifecycle.");
        if("DISABLED".equals(status))a.region(actor,body.regionId(),"FACILITY_STATUS_MANAGE");
        long id=insert(actor,body,required(reason,1000));
        if("DISABLED".equals(status))status(actor,id,"\"0\"",new StatusChange("DISABLED",reason,true));
        return id;
    }

    private long insert(AppUserPrincipal actor,Create body,String reason){
        leaf(body.regionId());date(body.installedOn());long version=categoryVersion(body.categoryId());
        Long id=a.jdbc.queryForObject("""
            INSERT INTO app.facilities(name,category_id,category_version_id,region_id,location_text,installed_on,
              responsible_department,internal_note,public_visible,created_by)
            VALUES (?,?,?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,required(body.name(),120),body.categoryId(),version,body.regionId(),required(body.locationText(),300),
            body.installedOn(),required(body.responsibleDepartment(),120),optional(body.internalNote(),1000),body.publicVisible(),actor.id());
        a.jdbc.update("INSERT INTO app.facility_region_history(facility_id,region_id,actor_id,reason) VALUES (?,?,?,?)",
            id,body.regionId(),actor.id(),reason);
        appendLocation(actor,id,body.regionId(),body.location(),reason,false);
        snapshot(actor,id,"CREATE",reason);return id;
    }

    @Transactional
    public Map<String,Long> edit(AppUserPrincipal actor,long id,String version,Edit body){
        a.write(actor,"FACILITY_UPDATE");mutable(actor,id,"FACILITY_UPDATE",version);date(body.installedOn());
        // Keep the archived category version when the category was not changed.
        Long currentCategory=a.jdbc.queryForObject("SELECT category_id FROM app.facilities WHERE id=?",Long.class,id);
        Long currentVersion=a.jdbc.queryForObject("SELECT category_version_id FROM app.facilities WHERE id=?",Long.class,id);
        long nextVersion=currentCategory==body.categoryId()?currentVersion:categoryVersion(body.categoryId());
        String reason=required(body.reason(),1000);
        a.jdbc.update("""
            UPDATE app.facilities SET name=?,category_id=?,category_version_id=?,location_text=?,installed_on=?,
             responsible_department=?,internal_note=?,public_visible=?,row_version=row_version+1,updated_at=CURRENT_TIMESTAMP WHERE id=?
            """,required(body.name(),120),body.categoryId(),nextVersion,required(body.locationText(),300),body.installedOn(),
            required(body.responsibleDepartment(),120),optional(body.internalNote(),1000),body.publicVisible(),id);
        snapshot(actor,id,"EDIT",reason);return a.receipt(id);
    }

    @Transactional
    public Map<String,Long> location(AppUserPrincipal actor,long id,String version,String key,LocationChange body){
        a.write(actor,"FACILITY_LOCATION_MANAGE");
        Identity current=scoped(actor,id,"FACILITY_LOCATION_MANAGE");a.region(actor,body.regionId(),"FACILITY_LOCATION_MANAGE");
        String fp=a.fingerprint(List.of(id,version==null?"":version,body));
        Long replay=a.replay(actor,"FACILITY_LOCATION",key,fp);if(replay!=null)return a.receipt(replay);
        mutable(actor,id,"FACILITY_LOCATION_MANAGE",version);leaf(body.regionId());
        String reason=required(body.reason(),1000);
        if(current.regionId()!=body.regionId()){
            a.jdbc.update("""
                INSERT INTO app.facility_region_history(facility_id,region_id,previous_region_id,actor_id,reason)
                VALUES(?,?,?,?,?)
                """,id,body.regionId(),current.regionId(),actor.id(),reason);
        }
        a.jdbc.update("""
            UPDATE app.facilities SET region_id=?,location_text=?,row_version=row_version+1,updated_at=CURRENT_TIMESTAMP WHERE id=?
            """,body.regionId(),required(body.locationText(),300),id);
        long record=appendLocation(actor,id,body.regionId(),body.location(),reason,true);
        snapshot(actor,id,"LOCATION",reason);a.remember(actor,"FACILITY_LOCATION",key,fp,record);return a.receipt(record);
    }

    private long appendLocation(AppUserPrincipal actor,long facility,long region,Location loc,String reason,boolean comparePrior){
        if(loc==null)loc=new Location(null,null,"NOT_COLLECTED",null,null,false);
        String source=required(loc.source(),200),accuracy=optional(loc.accuracyNote(),300);
        Double lon=loc.longitude(),lat=loc.latitude();
        if((lon==null)!=(lat==null))throw new IllegalArgumentException("Both coordinates or neither are required.");
        if(loc.collectedAt()!=null&&loc.collectedAt().isAfter(Instant.now().plusSeconds(60)))
            throw new IllegalArgumentException("Invalid collection time.");
        String verification="MISSING",issue="COORDINATE_MISSING";Long rb=null,cb=null;
        if(lon!=null){
            if(!Double.isFinite(lon)||!Double.isFinite(lat)||lon< -180||lon>180||lat< -90||lat>90)
                throw new IllegalArgumentException("Invalid WGS84 coordinates.");
            if(loc.collectedAt()==null)throw new IllegalArgumentException("Collection time required for coordinates.");
            PointCheck check=a.jdbc.queryForObject("""
              WITH p AS(SELECT public.ST_SetSRID(public.ST_MakePoint(?,?),4326) AS g),
              r AS(SELECT id,boundary FROM app.region_boundary_versions WHERE region_id=? ORDER BY version DESC LIMIT 1),
              c AS(SELECT b.id,b.boundary FROM app.region_boundary_versions b JOIN app.regions root ON root.id=b.region_id
                   WHERE root.parent_id IS NULL ORDER BY b.version DESC LIMIT 1)
              SELECT r.id AS rid,c.id AS cid,CASE WHEN r.id IS NULL OR c.id IS NULL THEN 'BOUNDARY_UNAVAILABLE'
                WHEN NOT public.ST_Contains(c.boundary,p.g) THEN 'OUTSIDE_OR_ON_CAMPUS_BOUNDARY'
                WHEN NOT public.ST_Contains(r.boundary,p.g) THEN 'OUTSIDE_OR_ON_REGION_BOUNDARY'
                WHEN EXISTS(SELECT 1 FROM app.regions other JOIN LATERAL
                    (SELECT boundary FROM app.region_boundary_versions b WHERE b.region_id=other.id ORDER BY version DESC LIMIT 1) ob ON TRUE
                    WHERE other.id<>? AND other.parent_id IS NOT NULL
                    AND EXISTS(SELECT 1 FROM app.active_region_ancestry ar WHERE ar.region_id=other.id)
                    AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=other.id AND child.status='ACTIVE')
                    AND public.ST_Covers(ob.boundary,p.g)) THEN 'OVERLAPPING_REGION_BOUNDARY' ELSE NULL END AS issue
              FROM p LEFT JOIN r ON TRUE LEFT JOIN c ON TRUE
              """,(rs,row)->new PointCheck((Long)rs.getObject("rid"),(Long)rs.getObject("cid"),rs.getString("issue")),lon,lat,region,region);
            rb=check.regionBoundaryId();cb=check.campusBoundaryId();issue=check.issue();verification="UNVERIFIED";
            if(issue==null&&comparePrior&&a.exists("""
                SELECT COALESCE((SELECT public.ST_DistanceSphere(point,public.ST_SetSRID(public.ST_MakePoint(?,?),4326))>100
                FROM app.facility_location_history WHERE facility_id=? ORDER BY id DESC LIMIT 1),FALSE)
                """,lon,lat,facility))issue="LARGE_COORDINATE_CHANGE";
            if(issue==null){if(loc.verified())verification="VERIFIED";else issue="AWAITING_VERIFICATION";}
        }else if(loc.verified())throw new IllegalArgumentException("Missing coordinates cannot be verified.");
        return a.jdbc.queryForObject("""
            INSERT INTO app.facility_location_history(facility_id,region_id,point,verification,quality_issue,source,
                collected_at,accuracy_note,reason,actor_id,region_boundary_id,campus_boundary_id)
            VALUES(?,?,CASE WHEN ?::double precision IS NULL THEN NULL ELSE public.ST_SetSRID(public.ST_MakePoint(?,?),4326) END,
                ?,?,?,?,?,?,?,?,?) RETURNING id
            """,Long.class,facility,region,lon,lon,lat,verification,issue,source,
            loc.collectedAt()==null?null:Timestamp.from(loc.collectedAt()),accuracy,reason,actor.id(),rb,cb);
    }

    @Transactional
    public Map<String,Long> status(AppUserPrincipal actor,long id,String version,StatusChange body){
        a.write(actor,"FACILITY_STATUS_MANAGE");Identity current=mutable(actor,id,"FACILITY_STATUS_MANAGE",version);
        confirm(body.confirmed());String reason=required(body.reason(),1000);
        if(body.status()==null||!List.of("ACTIVE","DISABLED","RETIRED").contains(body.status()))throw new IllegalArgumentException("Invalid status.");
        if(current.status().equals(body.status()))throw new CatalogConflictException();
        if("ACTIVE".equals(body.status()))leaf(current.regionId());
        a.jdbc.update("""
          UPDATE app.facilities SET status=?,row_version=row_version+1,updated_at=CURRENT_TIMESTAMP WHERE id=?
          """,body.status(),id);
        snapshot(actor,id,"STATUS",reason);return a.receipt(id);
    }

    @Transactional
    public Map<String,Long> replace(AppUserPrincipal actor,long id,String version,String key,Replacement body){
        a.write(actor,"FACILITY_REPLACE");Identity current=scoped(actor,id,"FACILITY_REPLACE");
        confirm(body.confirmed());
        if(body.facility()==null||body.facility().regionId()!=current.regionId())
            throw new IllegalArgumentException("Replacement is in the original region; move separately.");
        a.region(actor,current.regionId(),"FACILITY_CREATE");
        String fp=a.fingerprint(List.of(id,version==null?"":version,body));
        Long replay=a.replay(actor,"FACILITY_REPLACE",key,fp);
        if(replay!=null){scoped(actor,replay,"FACILITY_REPLACE");return a.receipt(replay);}
        mutable(actor,id,"FACILITY_REPLACE",version);
        String reason=required(body.reason(),1000);
        long next=insert(actor,body.facility(),reason);
        a.jdbc.update("UPDATE app.facilities SET status='RETIRED',row_version=row_version+1,updated_at=CURRENT_TIMESTAMP WHERE id=?",id);
        a.jdbc.update("INSERT INTO app.facility_replacements(old_facility_id,new_facility_id,actor_id,reason) VALUES(?,?,?,?)",id,next,actor.id(),reason);
        snapshot(actor,id,"REPLACED",reason);a.audit(actor,"FACILITY_REPLACEMENT","FACILITY",next,reason);
        a.remember(actor,"FACILITY_REPLACE",key,fp,next);return a.receipt(next);
    }

    private void snapshot(AppUserPrincipal actor,long id,String action,String reason){
        a.jdbc.update("""
          INSERT INTO app.facility_history(facility_id,version,region_id,action,snapshot,reason,actor_id)
          SELECT id,row_version,region_id,?,jsonb_build_object('facilityNo',facility_no,'name',name,'categoryId',category_id,
            'categoryVersionId',category_version_id,'regionId',region_id,'locationText',location_text,
            'installedOn',installed_on,'responsibleDepartment',responsible_department,'internalNote',internal_note,
            'publicVisible',public_visible,'status',status,'rowVersion',row_version),?,?
          FROM app.facilities WHERE id=?
          """,action,reason,actor.id(),id);
        a.audit(actor,"FACILITY_"+action,"FACILITY",id,reason);
    }
    private void historyAccess(AppUserPrincipal actor,long id){
        a.read(actor,"FACILITY_READ");scoped(actor,id,"FACILITY_READ");
        var scope=a.authorization.accessibleRegionIds(actor.id(),"FACILITY_READ");
        var previous=a.jdbc.query("SELECT DISTINCT region_id FROM app.facility_region_history WHERE facility_id=?",(rs,row)->rs.getLong(1),id);
        if(!scope.containsAll(previous))throw new CatalogNotFoundException();
    }
    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public Map<String,Object> history(AppUserPrincipal actor,long id){
        historyAccess(actor,id);
        var archive=a.jdbc.queryForList("""
            SELECT version,action,snapshot::text AS snapshot,reason,actor_id AS "actorId",recorded_at AS "recordedAt"
            FROM app.facility_history WHERE facility_id=? ORDER BY version DESC LIMIT 100
            """,id);
        var regions=a.jdbc.queryForList("""
            SELECT region_id AS "regionId",previous_region_id AS "previousRegionId",actor_id AS "actorId",reason,effective_from AS "effectiveFrom"
            FROM app.facility_region_history WHERE facility_id=? ORDER BY id DESC LIMIT 100
            """,id);
        var replacements=a.jdbc.queryForList("""
            SELECT x.old_facility_id AS "oldFacilityId",x.new_facility_id AS "newFacilityId",x.reason,x.recorded_at AS "recordedAt"
            FROM app.facility_replacements x JOIN app.facilities other ON other.id=CASE WHEN x.old_facility_id=? THEN x.new_facility_id ELSE x.old_facility_id END
            WHERE (x.old_facility_id=? OR x.new_facility_id=?) AND EXISTS(
              SELECT 1 FROM app.effective_region_permissions p JOIN app.active_region_ancestry ar ON p.region_id IS NULL OR p.region_id=ar.ancestor_id
              WHERE p.user_id=? AND p.permission_code='FACILITY_READ' AND ar.region_id=other.region_id)
            """,id,id,id,actor.id());
        return Map.of("archive",archive,"regions",regions,"replacements",replacements,"locations",locationHistory(actor,id));
    }
    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public List<Map<String,Object>> locationHistory(AppUserPrincipal actor,long id){
        historyAccess(actor,id);
        return a.jdbc.queryForList("""
            SELECT id,region_id AS "regionId",public.ST_X(point) AS longitude,public.ST_Y(point) AS latitude,
                verification,quality_issue AS "qualityIssue",source,collected_at AS "collectedAt",accuracy_note AS "accuracyNote",
                reason,actor_id AS "actorId",recorded_at AS "recordedAt",region_boundary_id AS "regionBoundaryId",
                campus_boundary_id AS "campusBoundaryId"
            FROM app.facility_location_history WHERE facility_id=? ORDER BY id DESC LIMIT 100
            """,id);
    }
}
