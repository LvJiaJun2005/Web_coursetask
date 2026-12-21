package com.webcoursetask.platform;

import com.webcoursetask.platform.auth.*;
import com.webcoursetask.platform.catalog.*;
import com.fasterxml.jackson.databind.*;
import java.nio.file.*;
import java.time.*;
import java.util.*;
import com.webcoursetask.platform.users.UserManagementService;
import com.webcoursetask.platform.qualifications.QualificationService;
import com.webcoursetask.platform.reports.FaultReportService;
import com.webcoursetask.platform.workorders.*;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import java.net.*;
import java.net.http.*;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.test.context.transaction.TestTransaction;

@SpringBootTest(properties={"prediction.scheduler.enabled=false","spring.datasource.url=jdbc:postgresql://127.0.0.1:55433/campus_ops_db?currentSchema=app"})
@EnabledIfEnvironmentVariable(named="D8_MODE",matches="preview|apply|retire-preview|retire")
@Transactional
class D8LocalSeed {
    @Autowired UserManagementService users;
    @Autowired QualificationService skills;
    @Autowired FaultReportService reports;
    @Autowired WorkOrderService orders;
    @Autowired DispatchService dispatch;
    @Autowired RepairService repair;
    @Autowired RepairAttachmentService images;
    @Autowired AcceptanceService acceptance;
    List<Long> assets=new ArrayList<>();
    long[] faultsLocal=new long[9], faultsGlobal=new long[9];
    long id(Map<String,Object> row){return ((Number)row.get("id")).longValue();}
    String version(Map<String,Object> row){return "\""+row.get("rowVersion")+"\"";}
    @Autowired DirectoryService directory;
    @Autowired FacilityService facilities;
    @Autowired FaultCategoryService faults;
    @Autowired AppUserDetailsService identities;
    @Autowired ObjectMapper json;
    @Autowired JdbcTemplate db;
    String reason="D8 上海理工大学本地模拟数据";
    Path seed=Path.of("../scripts/seed");
    @Test void populate() throws Exception {
        var cookies=json.readTree(Files.readString(Path.of(System.getenv("D8_SESSION"))));
        var req=HttpRequest.newBuilder(URI.create("http://127.0.0.1:8080/api/auth/session"))
            .header("Cookie","JSESSIONID="+cookies.required("JSESSIONID").asText()).timeout(Duration.ofSeconds(5)).build();
        var session=json.readTree(HttpClient.newBuilder().proxy(HttpClient.Builder.NO_PROXY).build()
            .send(req,HttpResponse.BodyHandlers.ofString()).body());
        var actor=(AppUserPrincipal)identities.loadUserByUsername("campus-admin");
        if(!session.path("authenticated").asBoolean()||actor.id()!=session.path("userId").asLong()
            ||!"BUSINESS_ADMIN".equals(session.path("roleCode").asText())) throw new SecurityException();
        db.execute("SELECT pg_advisory_xact_lock(881603)");
        if("sites".equals(System.getenv("D8_TASK"))){
            if(db.queryForObject("select count(*) from app.fault_report_idempotency where idempotency_key='d8-event-2000'",Integer.class)>0)return;
            int serial=2000;
            for(String site:List.of("SOUTH","BASIC","FUXING")){
                long area=db.queryForObject("select id from app.regions where region_code=?",Long.class,"D8_"+site);
                var bytes=new byte[24];new java.security.SecureRandom().nextBytes(bytes);
                var reviewer=users.createUser(actor,new UserManagementService.CreateUserRequest("d8site"+area,null,null,
                    db.queryForObject("select region_name from app.regions where id=?",String.class,area)+"验收员",
                    Base64.getUrlEncoder().withoutPadding().encodeToString(bytes),RoleCode.ACCEPTOR,List.of(area),List.of()));
                for(int n=0;n<8;n++){
                    long asset=db.queryForObject("select id from app.facilities where region_id=? and internal_note=?",Long.class,area,"USST-"+site+"-"+(n+1));
                    String code="D8_FAULT_"+new int[]{1,4,3,2,6,5,7,8}[n]+"_1_"+site;
                    long category=db.queryForObject("select v.id from app.region_fault_category_versions v join app.region_fault_categories c on c.id=v.category_id and c.current_version=v.version where c.region_id=? and c.code=?",Long.class,area,code);
                    var sender=(AppUserPrincipal)identities.loadUserByUsername("d8usst"+(101+n));
                    String key="d8-event-"+serial++;
                    String issue=new String[]{"夜间灯具不亮","路面破损","消防箱门损坏","排水管道渗漏","垃圾满溢","监控画面异常","座椅松动","指示牌异响"}[n];
                    var report=reports.create(sender,key,new FaultReportService.CreateReport(asset,null,null,null,category,Instant.now().minusSeconds(3600),null,null,reason+" · "+issue));
                    var review=reports.review(actor,id(report),"\""+db.queryForObject("select row_version from app.fault_report_state where report_id=?",Long.class,id(report))+"\"",key+"-review",new FaultReportService.Review("BEGIN_REVIEW",reason,null,null,null));
                    orders.create(actor,version(review),key+"-order",new WorkOrderService.CreateWorkOrder(id(report),"NORMAL",reviewer.id(),reason,List.of()));
                }
            }
            db.execute("SET CONSTRAINTS ALL IMMEDIATE");
            if("apply".equals(System.getenv("D8_MODE")))TestTransaction.flagForCommit();
            return;
        }
        if("history".equals(System.getenv("D8_TASK"))){
            long area=db.queryForObject("select id from app.regions where region_code='D8_USST'",Long.class);
            if(db.queryForObject("select count(*) from app.fault_report_idempotency where idempotency_key='d8-event-1000'",Integer.class)>0)return;
            assets.addAll(db.queryForList("select id from app.facilities where region_id=? and internal_note ~ '^USST-D8-[0-9]+$' order by internal_note",Long.class,area));
            if(assets.size()!=94)throw new IllegalStateException("Unexpected asset count");
            var members=new ArrayList<AppUserPrincipal>();
            for(int n=0;n<20;n++)members.add((AppUserPrincipal)identities.loadUserByUsername("d8usst"+(101+n)));
            int[] groups={1,4,3,2,6,5,7,8};
            for(int n=0;n<8;n++)faultsLocal[groups[n]]=db.queryForObject("""
                select r.original_region_category_version_id from app.fault_reports r
                join app.fault_report_idempotency k on k.report_id=r.id
                where k.idempotency_key=? and r.original_region_id=?
                """,Long.class,"d8-event-"+n,area);
            buildOrders(actor,area,members);
            db.execute("SET CONSTRAINTS ALL IMMEDIATE");
            if("apply".equals(System.getenv("D8_MODE")))TestTransaction.flagForCommit();
            return;
        }
        if("atlas".equals(System.getenv("D8_TASK"))){
            expand(actor);
            db.execute("SET CONSTRAINTS ALL IMMEDIATE");
            if("apply".equals(System.getenv("D8_MODE")))TestTransaction.flagForCommit();
            return;
        }
        if(System.getenv("D8_MODE").startsWith("retire")){
            var accounts=db.queryForList("""
                select u.id from app.users u join app.regions r on u.xmin=r.xmin
                where r.region_code='D8_USST' and u.username ~ '^d8usst1(0[1-9]|1[0-9]|2[0-2])$'
                and u.created_by=? and u.status='ACTIVE' for update of u,r
                """,Long.class,actor.id());
            var items=db.queryForList("""
                select f.id,f.row_version from app.facilities f join app.regions r on f.region_id=r.id and f.xmin=r.xmin
                where r.region_code='D8_USST' and f.status='ACTIVE' for update of f
                """);
            if(accounts.size()!=22||items.size()!=94)throw new IllegalStateException("Demo batch changed; refuse cleanup.");
            for(var item:items)facilities.status(actor,id(item),"\""+item.get("row_version")+"\"",new FacilityService.StatusChange("DISABLED",reason,true));
            for(long user:accounts)users.changeStatus(actor,user,new UserManagementService.ChangeUserStatusRequest("DISABLED",reason,true));
            db.execute("SET CONSTRAINTS ALL IMMEDIATE");
            if("retire".equals(System.getenv("D8_MODE")) && "D8_USST".equals(System.getenv("D8_CONFIRM")))TestTransaction.flagForCommit();
            return;
        }
        if(db.queryForObject("select count(*) from app.regions where region_code='D8_USST'",Integer.class)>0){
            if(db.queryForObject("select count(*) from app.users where username like 'd8usst%'",Integer.class)!=22)
                throw new IllegalStateException("D8 namespace conflict");
            return;
        }
        long root=db.queryForObject("select id from app.regions where region_code='CAMPUS_ROOT'",Long.class);
        long area=directory.createRegion(actor,new DirectoryService.CreateRegion("D8_USST","军工路北校区（演示区）",root,reason),"d8-usst-region").get("id");
        for(var f:json.readTree(seed.resolve("..").resolve("../frontend/public/usst.geojson").toFile()).get("features")){
            if(!"boundary".equals(f.at("/properties/kind").asText())) continue;
            for(long id:new long[]{root,area}){
                if(db.queryForObject("select count(*) from app.region_boundary_versions where region_id=? and reason<>?",Integer.class,id,reason)>0)
                    throw new IllegalStateException("Existing boundary");
                directory.createBoundary(actor,id,"d8-boundary-"+id,new DirectoryService.Boundary(f.get("geometry"),"© OpenStreetMap contributors ODbL relation/2411142",reason,true));
            }
        }
        var categories=new java.util.LinkedHashMap<String,Long>();
        var rows=json.readTree(seed.resolve("facilities.json").toFile());
        if(rows.size()!=94) throw new IllegalStateException();
        for(var f:rows){
            String name=f.get("category").asText();
            long category=categories.computeIfAbsent(name,n->{
                String code="D8_CAT_"+categories.size();
                return directory.createCategory(actor,"seed-"+code,new DirectoryService.CreateCategory(code,n,null,reason)).get("id");
            });
            String key=f.get("seedKey").asText();
            var point=new FacilityService.Location(f.get("longitude").asDouble(),f.get("latitude").asDouble(),
                f.get("source").asText(),Instant.parse("2026-12-15T00:00:00Z"),"已校验 OSM 模拟道路中点及双重边界，非实测",true);
            assets.add(facilities.create(actor,key,new FacilityService.Create(f.get("name").asText(),category,area,
                f.get("locationText").asText(),LocalDate.of(2018,1,1).plusDays(Integer.parseInt(key.substring(8))*23L),
                "校园后勤保障中心",key,true,point,reason)).get("id"));
        }
        String[] names={"电气故障,线路异常,开关失灵","照明故障,灯具不亮,照明闪烁","给排水故障,管道渗漏,排水堵塞","消防故障,设备损坏,标识缺失","道路损坏,路面破损,井盖松动","安防设备故障,画面异常,设备离线","环境卫生问题,垃圾满溢,设施污损","公共设施损坏,座椅松动,标牌破损","其他故障,异响,其他异常"};
        for(int i=0;i<names.length;i++){
            Long global=null,regional=null;
            int j=0;
            for(String label:names[i].split(",")){
                String code="D8_FAULT_"+i+"_"+j;
                long g=faults.createGlobal(actor,new FaultCategoryService.GlobalCreate(code,label,global,null,reason,j==0),"global-"+code).get("id");
                long v=db.queryForObject("select id from app.fault_category_versions where category_id=? and version=1",Long.class,g);
                long r=faults.createRegional(actor,area,new FaultCategoryService.RegionalCreate(code,label,regional,v,reason,j==0),"regional-"+code).get("id");
                if(j==1){
                    faultsGlobal[i]=v;
                    faultsLocal[i]=db.queryForObject("select id from app.region_fault_category_versions where category_id=? and version=1",Long.class,r);
                }
                if(j++==0){global=g;regional=r;}
            }
        }
        try(var book=new XSSFWorkbook()){
            var sheet=book.createSheet("D8 本地演示");
            var header=sheet.createRow(0);
            int h=0;
            for(String field:List.of("角色","姓名","登录账号","本地密码")){
                sheet.setColumnWidth(h, h==3?9800:5400);
                header.createCell(h++).setCellValue(field);
            }
            sheet.createFreezePane(0,1);
            var random=new java.security.SecureRandom();
            var people=new ArrayList<AppUserPrincipal>();
            String[] labels={"用户","维修人员","验收人员","业务管理员"};
            var roles=List.of(RoleCode.CAMPUS_USER,RoleCode.TECHNICIAN,RoleCode.ACCEPTOR,RoleCode.BUSINESS_ADMIN);
            for(int i=0;i<22;i++){
                int t=i<8?0:i<16?1:i<20?2:3;
                String name="d8usst"+(101+i);
                var bytes=new byte[18];random.nextBytes(bytes);
                String password=Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
                String display=labels[t]+(i-new int[]{0,8,16,20}[t]+1);
                users.createUser(actor,new UserManagementService.CreateUserRequest(name,null,null,display,password,roles.get(t),
                    t==0?List.of():List.of(area),t==3?List.of("REGION_READ","FACILITY_READ","GIS_READ","WORK_ORDER_READ_SCOPED",
                    "FAULT_REPORT_READ","FAULT_REPORT_REVIEW","WORK_ORDER_CREATE","WORK_ORDER_DISPATCH","WORK_ORDER_ACCEPTANCE_MANAGE","PREDICTION_READ","ALERT_READ"):List.of()));
                people.add((AppUserPrincipal)identities.loadUserByUsername(name));
                var row=sheet.createRow(i+1);
                int col=0;
                for(String value:List.of(labels[t],display,name,password))row.createCell(col++).setCellValue(value);
            }
            buildOrders(actor,area,people);
            db.execute("SET CONSTRAINTS ALL IMMEDIATE");
            if(db.queryForObject("select count(*) from app.facility_location_history where region_id=? and verification='VERIFIED'",Integer.class,area)!=94 ||
               db.queryForObject("select count(*) from app.work_orders where region_id_snapshot=?",Integer.class,area)!=60)
                throw new IllegalStateException("Unexpected demo totals");
            if("apply".equals(System.getenv("D8_MODE"))){
                var path=Path.of(System.getProperty("user.home"),"D8-USST-"+UUID.randomUUID()+".xlsx");
                Files.createFile(path,java.nio.file.attribute.PosixFilePermissions.asFileAttribute(java.nio.file.attribute.PosixFilePermissions.fromString("rw-------")));
                try(var stream=Files.newOutputStream(path)){book.write(stream);}
                TestTransaction.flagForCommit();
            }
        }
    }
    void expand(AppUserPrincipal actor)throws Exception{
        if(db.queryForObject("select count(*) from app.regions where region_code='D8_SOUTH'",Integer.class)>0)return;
        long root=db.queryForObject("select id from app.regions where region_code='CAMPUS_ROOT'",Long.class);
        if(db.queryForObject("select count(*) from app.region_boundary_versions",Integer.class)!=2)throw new IllegalStateException("Review existing boundaries");
        var shapes=new LinkedHashMap<String,JsonNode>();
        var maps=new HashMap<String,JsonNode>();
        for(String file:List.of("main","basic","fuxing")){
            var data=json.readTree(Path.of("../frontend/public/usst-"+file+".geojson").toFile()).get("features");
            for(var f:data)if("campus".equals(f.at("/properties/kind").asText())){
                var osm=f.at("/properties/osm").asText();
                shapes.put(osm,f.get("geometry"));maps.put(osm,data);
            }
        }
        if(shapes.size()!=4)throw new IllegalStateException();
        var combined=json.createObjectNode().put("type","MultiPolygon");
        var coords=combined.putArray("coordinates");
        for(var geo:shapes.values())coords.add(geo.get("coordinates"));
        directory.createBoundary(actor,root,"d8-full-boundary",new DirectoryService.Boundary(combined,"OpenStreetMap ODbL 上海理工大学四校区",reason,true));
        var original=db.queryForList("""
            select f.id,f.region_id,f.location_text,f.row_version,public.st_x(l.point) x,public.st_y(l.point) y
            from app.facilities f join app.facility_location_history l on l.facility_id=f.id
            where f.internal_note like 'USST-D8-%' and f.row_version=0
            """);
        if(original.size()!=94)throw new IllegalStateException("Review changed facilities");
        for(var f:original){
            var point=new FacilityService.Location((Double)f.get("x"),(Double)f.get("y"),"OSM 模拟道路点位",Instant.now(),"四校区边界复核，非实测",true);
            facilities.location(actor,id(f),"\"0\"","d8-check-"+id(f),new FacilityService.LocationChange((Long)f.get("region_id"),(String)f.get("location_text"),point,reason));
        }
        var categories=db.queryForList("select id,name from app.facility_categories where code like 'D8_CAT_%' order by code");
        var global=db.queryForList("""
            select c.id,c.code,c.parent_id,v.name,c.row_version,v.id as vid from app.fault_categories c join app.fault_category_versions v
            on v.category_id=c.id and v.version=c.current_version where c.code like 'D8_FAULT_%' order by c.level,c.code
            """);
        if(global.size()!=27||categories.size()!=8)throw new IllegalStateException("Missing seed taxonomy");
        for(var g:global){
            String code=(String)g.get("code");
            String severity=switch(code.charAt(9)){case '0','3'->"紧急";case '2','4','5'->"较高";default->"普通";};
            faults.publishGlobal(actor,id(g),"\""+g.get("row_version")+"\"","d8-severity-"+id(g),new FaultCategoryService.GlobalVersion((String)g.get("name"),severity,"ACTIVE",reason,true));
        }
        for(String[] site:new String[][]{{"relation/2410532","SOUTH","军工路南校区"},{"way/1570079633","BASIC","申江校区（基础学院）"},{"way/789786817","FUXING","复兴路校区"}}){
            long area=directory.createRegion(actor,new DirectoryService.CreateRegion("D8_"+site[1],site[2],root,reason),"d8-area-"+site[1]).get("id");
            var boundary=shapes.get(site[0]);
            directory.createBoundary(actor,area,"d8-border-"+site[1],new DirectoryService.Boundary(boundary,"OpenStreetMap ODbL "+site[0],reason,true));
            var parents=new HashMap<Long,Long>();
            for(var g:global){
                Long parent=parents.get(g.get("parent_id"));
                long v=db.queryForObject("select id from app.fault_category_versions where category_id=? order by version desc limit 1",Long.class,id(g));
                String code=g.get("code")+"_"+site[1];
                long cat=faults.createRegional(actor,area,new FaultCategoryService.RegionalCreate(code,(String)g.get("name"),parent,v,reason,parent==null),"seed-"+code).get("id");
                parents.put(id(g),cat);
            }
            var pts=db.queryForList("""
                with poly as (select public.st_geomfromgeojson(?::jsonb) g),
                candidates as (select f->'properties'->>'osm' osm, public.st_pointonsurface(public.st_geomfromgeojson(f->'geometry')) p
                  from jsonb_array_elements(?::jsonb) f where f->'properties'->>'kind' in ('building','housing'))
                select public.st_x(p) x,public.st_y(p) y,osm from candidates,poly where public.st_contains(g,p) order by osm limit 8
                """,boundary.toString(),maps.get(site[0]).toString());
            if(pts.size()!=8)throw new IllegalStateException("Insufficient locations");
            int i=0;
            for(var pt:pts){
                var cat=categories.get(i++);
                String key="USST-"+site[1]+"-"+i;
                var point=new FacilityService.Location((Double)pt.get("x"),(Double)pt.get("y"),"OSM "+pt.get("osm"),Instant.now(),"建筑参考点，模拟设施，非实测",true);
                facilities.create(actor,key,new FacilityService.Create(site[2]+cat.get("name"),id(cat),area,site[2]+"第"+i+"号建筑附近（模拟位置）",
                    LocalDate.of(2020,i,12),"校园后勤保障中心",key,true,point,reason));
            }
        }
    }
    void buildOrders(AppUserPrincipal actor,long area,List<AppUserPrincipal> people)throws Exception{
        int[] group={1,4,3,2,6,5,7,8};
        String[] specialty={"照明检修","道路养护","消防巡检","管道维修","环境保洁","安防检修","座椅修复","标识维护"};
        boolean history="history".equals(System.getenv("D8_TASK"));
        if(!history)for(int i=0;i<8;i++){
            String code="D8_SKILL_"+i;
            skills.createCatalog(actor,"catalog-"+code,new QualificationService.CreateCatalogRequest(code,"SKILL",specialty[i],reason,false));
            var claim=skills.submitOwn(people.get(8+i),"record-"+code,new QualificationService.SubmitRecordRequest(area,code,null,null,null,reason));
            skills.review(actor,id(claim),version(claim),"verify-"+code,new QualificationService.ReviewRequest("APPROVE",reason));
            skills.publishRequirementSet(actor,faultsGlobal[group[i]],"\"0\"","publish-"+code,new QualificationService.PublishRequirementSetRequest(reason,List.of(new QualificationService.RequirementInput(code,"REQUIRED"))));
        }
        String[] issue={"夜间灯具不亮","路面破损","消防箱门损坏","管道渗漏","垃圾满溢","监控画面异常","座椅松动","指示信息异常"};
        for(int n=0;n<(history?80:64);n++){
            int i=history?8+n%8:n;
            int t=i%8;
            String key="d8-event-"+(history?1000+n:i);
            var tech=people.get(8+t);
            var acceptor=people.get(16+i%4);
            long asset=assets.get(new int[]{0,15,30,42,54,64,74,84}[t]+(history?(n/8)%2:i/8));
            var report=reports.create(people.get((t+i/8)%8),key,new FaultReportService.CreateReport(asset,null,null,null,faultsLocal[group[t]],
                Instant.now().minusSeconds((64-i)*7200L),null,null,reason+" · "+issue[t]));
            if(i>=60)continue;
            var review=reports.review(actor,id(report),"\""+db.queryForObject("select row_version from app.fault_report_state where report_id=?",Long.class,id(report))+"\"",key+"-review",new FaultReportService.Review("BEGIN_REVIEW",reason,null,null,null));
            var order=orders.create(actor,version(review),key+"-order",new WorkOrderService.CreateWorkOrder(id(report),i%7==0?"URGENT":i%3==0?"HIGH":"NORMAL",acceptor.id(),reason,history?orders.duplicateCandidates(actor,id(report)).stream().map(c->((Number)c.get("workOrderId")).longValue()).sorted().toList():List.of()));
            if(i==55){
                var extra=reports.create(people.get(0),key+"-extra",new FaultReportService.CreateReport(asset,null,null,null,faultsLocal[group[t]],Instant.now(),null,null,"其他用户补充上报："+issue[t]));
                var reviewed=reports.review(actor,id(extra),"\""+db.queryForObject("select row_version from app.fault_report_state where report_id=?",Long.class,id(extra))+"\"",key+"-extra-review",new FaultReportService.Review("BEGIN_REVIEW",reason,null,null,null));
                orders.linkExisting(actor,id(order),version(reviewed),key+"-link",new WorkOrderService.LinkReport(id(extra),"同一地点同一故障，合并处理"));
            }
            if(i==59){
                var ticket=acceptance.requestTermination(actor,id(order),version(order),key+"-terminate",
                    new AcceptanceService.TerminationRequestBody("现场设施已纳入整体改造","模拟现场核查：施工围挡已封闭，转入改造项目"));
                acceptance.decideTermination(people.get(20),id(ticket),version(orders.detail(actor,id(order))),key+"-approve",
                    new AcceptanceService.TerminationDecisionRequest("APPROVE","已独立核查改造范围，批准终止"));
            }
            if(i>=50)continue;
            var assigned=dispatch.createAssignment(actor,id(order),version(order),key+"-dispatch",new DispatchService.CreateAssignmentRequest(tech.id(),"NORMAL",null,reason,null));
            if(i>=40)continue;
            dispatch.respond(tech,id(order),id(assigned),key+"-accept",new DispatchService.AssignmentResponseRequest("ACCEPT",null));
            if(i>=34)continue;
            for(int pass=0;pass<2;pass++){
                String ref=key+"-round-"+pass;
                if(pass==1){
                    var again=dispatch.createAssignment(actor,id(order),version(orders.detail(actor,id(order))),ref+"-dispatch",
                        new DispatchService.CreateAssignmentRequest(tech.id(),"NORMAL",null,"原维修人员返场复核","验收未通过"));
                    dispatch.respond(tech,id(order),id(again),ref+"-accept",new DispatchService.AssignmentResponseRequest("ACCEPT",null));
                }
                var round=repair.start(tech,id(order),version(orders.detail(actor,id(order))),ref+"-start");
                if(i>=29)break;
                long r=id(round);
                long arrival=evidence(tech,r,ref,"ARRIVAL");
                repair.addRecord(tech,r,ref+"-record",new RepairService.AddRecordRequest("ARRIVAL_CONFIRMED","已核对设施档案与现场位置","MANUAL","本地模拟到场，附演示凭证",arrival,null,null));
                var checks=List.of("AREA_CONTROL","PPE_CONFIRMED","HAZARD_CONTROL","SPECIAL_PERMIT").stream()
                    .map(c->new RepairService.SafetyCheckAnswer(c,"PASS",null)).toList();
                repair.submitSafetyAssessment(tech,r,ref+"-safety",new RepairService.SafetyAssessmentRequest(checks));
                evidence(tech,r,ref,"REPAIR_RESULT");
                repair.submit(tech,r,"\""+db.queryForObject("select row_version from app.work_order_repair_rounds where id=?",Long.class,r)+"\"",ref+"-submit",
                    new RepairService.SubmitRequest(issue[t],specialty[t]+(pass==0?"，完成故障处理":"，再次处理并复测"),"现场复查完成，申请验收"));
                if(i>=22)break;
                boolean reject=pass==0&&i<7;
                var tests=List.of("FAULT_RESOLVED","RESULT_EVIDENCE","SAFETY_COMPLIANCE","SITE_RESTORED").stream()
                    .map(c->reject&&c.equals("FAULT_RESOLVED")?new AcceptanceService.AcceptanceCheckItem(c,"FAIL","复测仍有异常"):
                        new AcceptanceService.AcceptanceCheckItem(c,"PASS",null)).toList();
                acceptance.decide(acceptor,id(order),version(orders.detail(actor,id(order))),ref+"-decision",
                    new AcceptanceService.DecisionRequest(reject?"REJECT":"ACCEPT",reject?"需返修":"复验通过，现场已恢复",reject?"复测仍有异常，请排查原因并返场处理":null,tests));
                if(!reject||i>=4)break;
            }
        }
    }
    long evidence(AppUserPrincipal tech,long round,String ref,String type)throws Exception{
        var img=new java.awt.image.BufferedImage(512,256,java.awt.image.BufferedImage.TYPE_INT_RGB);
        var g=img.createGraphics();
        try{
            g.setColor(new java.awt.Color(22,73,85));g.fillRect(0,0,512,256);
            g.setColor(java.awt.Color.WHITE);g.setFont(new java.awt.Font("SansSerif",1,20));
            g.drawString("USST / SIMULATED EVIDENCE",26,58);
            g.drawString(ref,26,122);
            g.drawString(type,26,182);
        }finally{g.dispose();}
        try(var bytes=new java.io.ByteArrayOutputStream()){
            javax.imageio.ImageIO.write(img,"png",bytes);
            var file=new org.springframework.mock.web.MockMultipartFile("file","demo.png","image/png",bytes.toByteArray());
            return images.uploadAndPublish(tech,round,type,ref+"-"+type,file).id();
        }
    }
}
