package com.webcoursetask.platform.auth;

import java.util.*;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;
import org.springframework.http.HttpStatus;

@RestController
public class AuditView {
 private final JdbcTemplate db;
 private final FactorController factors;
 public AuditView(JdbcTemplate db,FactorController factors){this.db=db;this.factors=factors;}
 @GetMapping("/api/admin/audit-events")
 public Map<String,Object> logs(@AuthenticationPrincipal AppUserPrincipal p,@RequestParam Map<String,String> filters,
   @RequestParam(defaultValue="1") int page,@RequestParam(defaultValue="15") int size){
  if(!factors.core(p))throw new ResponseStatusException(HttpStatus.FORBIDDEN);
  if(page<1||!List.of(15,30,50,100).contains(size))throw new ResponseStatusException(HttpStatus.BAD_REQUEST);
  var args=new ArrayList<Object>();
  String sql="""
   from app.audit_events e left join app.users u on u.id=e.actor_user_id
   cross join lateral (select case when e.resource_id ~ '^[0-9]{1,18}$' then e.resource_id::bigint end as rid) a
   left join app.fault_reports fr on fr.id=case
     when e.resource_type='FAULT_REPORT' or e.action_code in ('FAULT_REPORT_LINK_WORK_ORDER','WORK_ORDER_LINK_CORRECT') then a.rid
     when e.details->>'reportId' ~ '^[0-9]{1,18}$' then (e.details->>'reportId')::bigint end
   left join app.work_orders w on w.id=case
     when e.details->>'targetWorkOrderId' ~ '^[0-9]{1,18}$' then (e.details->>'targetWorkOrderId')::bigint
     when e.details->>'workOrderId' ~ '^[0-9]{1,18}$' then (e.details->>'workOrderId')::bigint
     when e.action_code='WORK_ORDER_ACCEPTANCE_ASSIGNEE_CHANGE' then (select b.work_order_id from app.work_order_acceptance_assignments b where b.id=a.rid)
     when e.resource_type='WORK_ORDER' and e.action_code<>'FAULT_REPORT_LINK_WORK_ORDER' then a.rid
     when fr.id is not null then (select l.work_order_id from app.work_order_report_links l where l.report_id=fr.id and l.status='ACTIVE' order by l.id desc limit 1) end
   left join app.work_orders prev on prev.id=case when e.details->>'sourceWorkOrderId' ~ '^[0-9]{1,18}$' then (e.details->>'sourceWorkOrderId')::bigint end
   where true
   """;
  var clauses=Map.ofEntries(
   Map.entry("who","(actor_user_id::text=? or concat_ws(' ',actor_account,actor_name,u.username,u.display_name,e.details->>'attemptedAccount',e.details->>'attemptedId') ilike '%'||?||'%' or actor_user_id in (select actor_user_id from app.audit_events where actor_account ilike ?))"),
   Map.entry("action","action_code=?"),Map.entry("object","resource_type=?"),
   Map.entry("ip","e.details->>'clientIp'=?"), Map.entry("trace","e.details->>'requestId'=?"),
   Map.entry("target","? in (resource_id,e.details->>'attemptedAccount',w.work_order_no,prev.work_order_no,fr.report_no,details->>'workOrderNo',details->>'runNo',details->>'reportNo')"),
   Map.entry("result","outcome=?"),Map.entry("role","actor_role=?"),
   Map.entry("start","occurred_at >= (?::date::timestamp at time zone 'Asia/Shanghai')"),
   Map.entry("end","occurred_at < ((?::date+1)::timestamp at time zone 'Asia/Shanghai')"),
   Map.entry("group","action_code ~ ?"),Map.entry("region","details->>'regionId'=?"));
  var groups=Map.of("登录认证","^(AUTH_|SECURITY_)","人员权限","^(USER_|REGION_GRANT|ROLE_|REGISTER|INVITE_|RENAME|TECHNICIAN_)","工单维修","^(WORK_ORDER|FAULT_REPORT_LINK_WORK_ORDER)","故障报告","^FAULT_REPORT(?!_LINK_WORK_ORDER)","预测预警","^(FAULT_ALERT|PREDICTION)","设施区域","^(REGION_(?!GRANT)|CATEGORY|FACILITY|FAULT_CATEGORY|REGION_FAULT_CATEGORY)");
  for(var clause:clauses.entrySet()){
    String key=clause.getKey(),value=filters.getOrDefault(key,"").strip();
    if(value.isEmpty())continue;
    sql+=" and "+clause.getValue();
    args.add(key.equals("group")?groups.getOrDefault(value,"^$"):value);
    if(key.equals("who")){args.add(value);args.add(value);}
  }
  long total=db.queryForObject("select count(*)"+sql,Long.class,args.toArray());
  args.add(size);args.add((page-1L)*size);
  var rows=db.queryForList("""
   select e.id,actor_user_id,actor_account,actor_name,actor_role,u.username,u.display_name,action_code,resource_type,resource_id,outcome,
    to_char(occurred_at at time zone 'Asia/Shanghai','YYYY/MM/DD HH24:MI:SS.MS') as happened,
    w.work_order_no as order_no,prev.work_order_no as previous_order,
    jsonb_strip_nulls(jsonb_build_object(
      'orderStatus',w.status,'orderPriority',w.priority,'orderFacility',w.facility_no_snapshot||' · '||w.facility_name_snapshot,
      'orderRegion',w.region_name_snapshot,'fault',w.event_description,
      'reportNo',fr.report_no,'description',fr.description,'location',fr.location_text,
      'reporter',(select display_name from app.users where id=fr.reporter_user_id),
      'reviewReason',(select reason from app.fault_report_reviews where report_id=fr.id and id::text=e.details->>'reviewId'),
      'supplement',(select content from app.fault_report_supplements where report_id=fr.id and id::text=e.details->>'supplementId'),
      'previousAcceptor',(select display_name from app.users where id::text=e.details->>'previousAcceptorId'),
      'person',(select display_name||' · '||username from app.users where id::text=coalesce(e.details->>'newAcceptorUserId',e.details->>'assignedToUserId',e.details->>'acceptorUserId',e.details->>'granteeAdminUserId',case when e.resource_type='USER' then e.resource_id end)),
      'area',(select region_name from app.regions where id::text=coalesce(e.details->>'regionId',fr.original_region_id::text,case when e.resource_type='REGION' then e.resource_id end))
    ) || coalesce(case
      when e.action_code='WORK_ORDER_REPAIR_RECORD_ADD' then (select jsonb_build_object('content',content,'correctionReason',correction_reason) from app.work_order_repair_records where id=a.rid and work_order_id=w.id)
      when e.action_code='WORK_ORDER_REPAIR_SUBMIT' then (select jsonb_build_object('diagnosis',diagnosis,'actionTaken',action_taken,'resultSummary',result_summary) from app.work_order_repair_submissions where id=a.rid and work_order_id=w.id)
      when e.action_code='WORK_ORDER_ACCEPTANCE_DECISION' then (select jsonb_build_object('opinion',opinion,'rejectReason',rejection_reason) from app.work_order_acceptance_decisions where id=a.rid and work_order_id=w.id)
      when e.resource_type='WORK_ORDER_ASSIGNMENT' then (select jsonb_build_object('technician',t.display_name,'assignmentNo',b.assignment_no,'note',b.note) from app.work_order_assignments b join app.users t on t.id=b.assigned_to where b.id=a.rid and b.work_order_id=w.id)
      when e.action_code='WORK_ORDER_ACCEPTANCE_ASSIGNEE_CHANGE' then (select jsonb_build_object('previousAcceptor',t.display_name,'previousAcceptorId',b.acceptor_user_id) from app.work_order_acceptance_assignments b join app.users t on t.id=b.acceptor_user_id where b.id::text=e.details->>'previousAssignmentId' and b.work_order_id=w.id)
      when e.resource_type='ROLE_REQUEST' then (select jsonb_build_object('applicant',t.display_name,'requested',b.requested,'application',b.reason,'opinion',b.opinion,'areas',(select string_agg(region_name,'、') from app.regions where id=any(b.areas))) from app.role_requests b join app.users t on t.id=b.applicant where b.id=a.rid)
      when e.action_code in ('TECHNICIAN_QUALIFICATION_APPROVE','TECHNICIAN_QUALIFICATION_REJECT','TECHNICIAN_QUALIFICATION_SUBMIT','TECHNICIAN_QUALIFICATION_REVIEW','TECHNICIAN_QUALIFICATION_REVOKE') then (select jsonb_build_object('technician',t.display_name,'qualification',q.name,'area',r.region_name,'validFrom',b.valid_from,'validUntil',b.valid_until) from app.technician_qualification_records b join app.users t on t.id=b.technician_user_id join app.technician_qualifications q on q.id=b.qualification_id left join app.regions r on r.id=b.region_id where b.id=a.rid)
      when e.resource_type='FACILITY' then (select jsonb_build_object('facility',b.facility_no||' · '||b.name,'location',b.location_text,'area',r.region_name,'status',b.status) from app.facilities b join app.regions r on r.id=b.region_id where b.id=a.rid)
      when e.resource_type='FACILITY_CATEGORY' then (select jsonb_build_object('category',name,'code',code) from app.facility_categories where id=a.rid)
      when e.resource_type='FAULT_CATEGORY' then (select jsonb_build_object('category',name,'versionNo',version) from app.fault_category_versions where category_id=a.rid order by version desc limit 1)
      when e.resource_type='REGION_FAULT_CATEGORY' then (select jsonb_build_object('code',code,'regionId',region_id,'versionNo',current_version) from app.region_fault_categories where id=a.rid)
      when e.resource_type='PREDICTION_RUN' then (select jsonb_build_object('scope',scope_type,'regionId',scope_region_id,'categoryId',scope_facility_category_id,'status',status,'elapsed',elapsed_ms,'samples',total_sample_count,'excluded',excluded_count,'cutoff',to_char(data_cutoff_at at time zone 'Asia/Shanghai','YYYY/MM/DD HH24:MI:SS')) from app.prediction_runs where id=a.rid)
      when e.resource_type='FAULT_ALERT' then (select jsonb_build_object('alertNo',alert_no,'risk',risk_level,'score',risk_score,'targetType',target_type,'targetId',target_id,'occurrences',occurrence_count,'status',status) from app.fault_alerts where id=a.rid)
    end,'{}'::jsonb))::text as related,
    (select jsonb_object_agg(key,value) from jsonb_each_text(e.details)
      where key in ('attemptedAccount','attemptedId','note','risk','opinion','requested','verifiedFacilityId','rejectReason','id','userId','facilityId','httpStatus','previousAcceptorId','oldName','targetAccount','targetName','oldLocation','oldRegion','oldStatus','permissions','validFrom','validUntil','facility','category','area','code','location','previousVersionId','newVersionId','requirementCount','clientIp','requestId','browser','os','loginMethod','httpMethod','requestPath','scope','details','newAcceptorUserId','oldPriority','newPriority','linkId','sourceLinkId','targetLinkId','status','fromStatus','toStatus','actionId','runType','periodType','excludedFacilities','isSimulation','parentGrantId','qualificationType','qualificationId','globalCategoryVersionId','assignmentNo','previousAssignmentId','repairRoundId','assignmentMode','responseDeadline','reworkDispatch','assessmentStatus','recordType','mediaType','evidenceType','evidenceDescription','summary','workOrderNo','reportNo','runNo','roundNo','regionId','workOrderId','assignedToUserId','reportId','acceptorUserId','ruleVersionId','priority','newStatus','decision','reason','evidenceCount','processedFacilities','processedRegions','attachmentId','assignmentId','byteSize','assessmentNo','permissionCount','reviewId','qualificationCode','versionNo','totalFacilities','totalRegions','name','supplementId','granteeAdminUserId'))::text as info
   """+sql+" order by occurred_at desc,e.id desc limit ? offset ?",args.toArray());
  return Map.of("rows",rows,"total",total,"groups",groups.keySet(),"actions",db.queryForList("select distinct action_code from app.audit_events order by 1",String.class),"objects",db.queryForList("select distinct resource_type from app.audit_events where resource_type is not null order by 1",String.class));
 }
}
