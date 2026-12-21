package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.stereotype.Component;

import java.time.Instant;
import java.time.LocalDate;
import java.time.OffsetDateTime;
import java.util.*;
import static com.webcoursetask.platform.catalog.FacilityImportWorkbook.HEADERS;

/** All database-derived checks use the same regional permissions as direct creation. */
@Component
public class FacilityImportValidator {
    private final CatalogAccess a;
    public FacilityImportValidator(CatalogAccess a){this.a=a;}

    public record Issue(String field,String code,String severity,String message){}
    public record RowPreview(int rowNumber,String name,String categoryCode,String regionCode,String locationText,
        String status,String publicVisible,List<String> suppliedValues,List<Issue> issues){}
    record RegionRef(long id,long version){}
    record CategoryRef(long id,long versionId){}
    record Prepared(int rowNumber,FacilityService.Create facility,String status,Long regionVersion,Long categoryVersion){}
    record Evaluation(List<RowPreview> rows,List<Prepared> prepared,List<Long> scope,int errors,int warnings,String digest){}
    private record Duplicate(long region,long category,String name,String location){}

    Evaluation evaluate(AppUserPrincipal actor,List<FacilityImportWorkbook.RawRow> source){
        List<RowPreview> rows=new ArrayList<>();List<Prepared> prepared=new ArrayList<>();
        Set<Long> scope=new TreeSet<>();Set<Duplicate> seen=new HashSet<>();
        int errors=0,warnings=0;
        for(var row:source){
            List<String> c=row.cells();List<Issue> issues=new ArrayList<>();
            String name=field(c,0,120,true,issues),categoryCode=field(c,1,64,true,issues),
                regionCode=field(c,2,64,true,issues),locationText=field(c,3,300,true,issues),
                department=field(c,5,120,true,issues),note=field(c,6,1000,false,issues);
            RegionRef region=null;CategoryRef category=null;
            if(categoryCode!=null){
                if(!categoryCode.matches("[A-Z][A-Z0-9_]{1,63}"))error(issues,1,"INVALID_CATEGORY","设施分类编码无效。");
                else{
                    category=a.jdbc.query("""
                        SELECT c.id,v.id FROM app.facility_categories c JOIN app.facility_category_versions v
                          ON v.category_id=c.id AND v.version=c.row_version WHERE c.code=? AND c.status='ACTIVE'
                        """,rs->rs.next()?new CategoryRef(rs.getLong(1),rs.getLong(2)):null,categoryCode);
                    if(category==null)error(issues,1,"INVALID_CATEGORY","设施分类不存在或已停用。");
                }
            }
            if(regionCode!=null){
                if(regionCode.matches("[A-Z][A-Z0-9_]{1,63}")){
                    region=a.jdbc.query("""
                      SELECT r.id,r.row_version FROM app.regions r WHERE r.region_code=? AND r.parent_id IS NOT NULL
                        AND EXISTS(SELECT 1 FROM app.active_region_ancestry ar WHERE ar.region_id=r.id)
                        AND NOT EXISTS(SELECT 1 FROM app.regions child WHERE child.parent_id=r.id AND child.status='ACTIVE')
                      """,rs->rs.next()?new RegionRef(rs.getLong(1),rs.getLong(2)):null,regionCode);
                    if(region!=null && !(a.authorization.canAccessRegion(actor.id(),region.id(),"FACILITY_IMPORT")
                        &&a.authorization.canAccessRegion(actor.id(),region.id(),"FACILITY_CREATE")
                        &&a.authorization.canAccessRegion(actor.id(),region.id(),"FACILITY_READ")))region=null;
                }
                if(region==null)error(issues,2,"REGION_UNAVAILABLE","区域不存在、不是有效末级区域或不在本次导入授权内。");
                else scope.add(region.id());
            }
            LocalDate installed=null;
            String installation=field(c,4,40,false,issues);
            if(installation!=null){
                try{
                    installed=LocalDate.parse(installation);
                    if(installed.isAfter(LocalDate.now()))throw new IllegalArgumentException();
                }catch(RuntimeException ex){error(issues,4,"INVALID_DATE","安装日期须为有效的 YYYY-MM-DD 且不晚于今天。");}
            }
            String visible=c.get(7).isBlank()?"NO":c.get(7);
            if(!Set.of("YES","NO").contains(visible))error(issues,7,"INVALID_PUBLIC_FLAG","公开状态只能为 YES 或 NO。");
            String status=c.get(8).isBlank()?"ACTIVE":c.get(8);
            if(!Set.of("ACTIVE","DISABLED").contains(status))error(issues,8,"INVALID_STATUS","新建设施只允许 ACTIVE 或 DISABLED。");
            if("DISABLED".equals(status)&&region!=null&&!a.authorization.canAccessRegion(actor.id(),region.id(),"FACILITY_STATUS_MANAGE"))
                error(issues,8,"STATUS_PERMISSION_REQUIRED","在此区域设置停用状态需要相应权限。");

            String lonText=field(c,9,40,false,issues),latText=field(c,10,40,false,issues);
            Double lon=decimal(lonText,9,180,issues),lat=decimal(latText,10,90,issues);
            boolean coords=lonText!=null||latText!=null;
            if((lonText==null)!=(latText==null))error(issues,9,"COORDINATE_PAIR","经纬度必须同时填写或同时留空。");
            String sourceText=field(c,11,200,coords,issues),collectedText=field(c,12,80,coords,issues),
                accuracy=field(c,13,300,false,issues);
            Instant collected=null;
            if(collectedText!=null){
                try{collected=OffsetDateTime.parse(collectedText).toInstant();
                    if(collected.isAfter(Instant.now().plusSeconds(60)))throw new IllegalArgumentException();}
                catch(RuntimeException ex){error(issues,12,"INVALID_COLLECTION_TIME","采集时间须含时区，例如 2026-01-01T08:00:00+08:00，且不能在未来。");}
            }
            if(!coords){
                if(sourceText!=null||collectedText!=null||accuracy!=null)
                    error(issues,11,"COORDINATE_METADATA_WITHOUT_POINT","没有坐标时请同时留空来源、采集时间与精度说明。");
                warning(issues,9,"COORDINATE_MISSING","坐标待补录，不能参与精确空间统计。");
            }else if(lon!=null&&lat!=null){
                warning(issues,9,"COORDINATE_UNVERIFIED","导入坐标不会自动核实，需后续按区域边界复核。");
            }
            if(region!=null&&category!=null&&name!=null&&locationText!=null){
                Duplicate key=new Duplicate(region.id(),category.id(),name.toLowerCase(Locale.ROOT),locationText.toLowerCase(Locale.ROOT));
                if(!seen.add(key))error(issues,0,"DUPLICATE_ROW","本批次已有相同名称、分类、区域及位置的设施。");
                if(a.exists("""
                    SELECT EXISTS(SELECT 1 FROM app.facilities WHERE region_id=? AND category_id=?
                        AND lower(name)=lower(?) AND lower(location_text)=lower(?))
                    """,region.id(),category.id(),name,locationText))
                    warning(issues,0,"POSSIBLE_EXISTING_FACILITY","授权区域中存在相似档案；导入只会新建，不会覆盖或更换旧设施。");
            }
            boolean bad=issues.stream().anyMatch(i->i.severity().equals("ERROR"));
            errors+=(int)issues.stream().filter(i->i.severity().equals("ERROR")).count();
            warnings+=(int)issues.stream().filter(i->i.severity().equals("WARNING")).count();
            rows.add(new RowPreview(row.rowNumber(),safe(c.get(0)),safe(c.get(1)),safe(c.get(2)),safe(c.get(3)),
                safe(status),safe(visible),c.stream().map(FacilityImportValidator::safe).toList(),List.copyOf(issues)));
            if(!bad){
                FacilityService.Location loc=coords?new FacilityService.Location(lon,lat,sourceText,collected,accuracy,false):null;
                var facility=new FacilityService.Create(name,category.id(),region.id(),locationText,installed,department,note,
                    "YES".equals(visible),loc,"Facility import");
                prepared.add(new Prepared(row.rowNumber(),facility,status,region.version(),category.versionId()));
            }
        }
        List<Long> scopes=List.copyOf(scope);
        // Include resolved identifiers/versions, normalized input, and warnings. A changed
        // category, region or duplicate finding requires a fresh preview and confirmation.
        String digest=a.fingerprint(List.of(rows,prepared,scopes));
        return new Evaluation(List.copyOf(rows),List.copyOf(prepared),scopes,errors,warnings,digest);
    }

    private static String safe(String s){
        if(s==null)return "";
        StringBuilder b=new StringBuilder();
        s.codePoints().limit(2000).filter(cp->!Character.isISOControl(cp)).forEach(b::appendCodePoint);
        return b.toString();
    }
    private String field(List<String> c,int n,int max,boolean required,List<Issue> issues){
        String v=c.get(n).trim();
        if(v.isBlank()){
            if(required)error(issues,n,"REQUIRED","此字段不能为空。");
            return null;
        }
        if(v.length()>max||v.chars().anyMatch(Character::isISOControl)){
            error(issues,n,"INVALID_TEXT","字段内容或长度不符合要求。");return null;
        }
        return v;
    }
    private Double decimal(String value,int n,double limit,List<Issue> issues){
        if(value==null)return null;
        try{
            if(!value.matches("[+-]?(?:\\d+(?:\\.\\d*)?|\\.\\d+)"))throw new IllegalArgumentException();
            double d=Double.parseDouble(value);
            if(!Double.isFinite(d)||Math.abs(d)>limit)throw new IllegalArgumentException();
            return d;
        }catch(RuntimeException ex){error(issues,n,"INVALID_COORDINATE","请输入有效范围内的 WGS84 十进制度坐标。");return null;}
    }
    private void error(List<Issue> list,int field,String code,String message){list.add(new Issue(HEADERS.get(field),code,"ERROR",message));}
    private void warning(List<Issue> list,int field,String code,String message){list.add(new Issue(HEADERS.get(field),code,"WARNING",message));}
}
