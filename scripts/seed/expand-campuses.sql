-- Local demo only. Run as a single transaction after pg_dump.
BEGIN;
SET LOCAL search_path=app,public;
DO $$
DECLARE
 src record; f facilities; w work_orders; rep bigint; link bigint; pos geometry;
 label text:='D8 四校区模拟扩充'; tag text; ts timestamptz;
BEGIN
 IF current_database()<>'campus_ops_db' OR (select count(*) from regions where region_code in ('D8_BASIC','D8_SOUTH','D8_FUXING'))<>3 THEN RAISE EXCEPTION 'Wrong demo database'; END IF;
 FOR src IN
  select a.*,b.id bid,c.id cid,b.boundary geom,c.boundary outergeom,k,
    row_number() over(partition by a.region_id,k order by a.id) idx
  from facilities a join regions r on r.id=a.region_id
  cross join lateral (select * from region_boundary_versions where region_id=a.region_id and effective_from<=now() order by version desc limit 1)b
  cross join lateral (select * from region_boundary_versions where region_id=r.parent_id and effective_from<=now() order by version desc limit 1)c
  cross join lateral generate_series(1,case r.region_code when 'D8_BASIC' then 4 when 'D8_SOUTH' then 3 else 2 end) k
  where a.internal_note ~ '^USST-(BASIC|SOUTH|FUXING)-[1-8]$'
 LOOP
  tag:='D8-EXP-'||src.id||'-'||src.k;
  IF EXISTS(select from facilities where internal_note=tag) THEN CONTINUE; END IF;
  select st_geometryn(st_generatepoints(st_intersection(src.geom,src.outergeom),1,(src.id*10+src.k)::int),1) into strict pos;
  IF pos IS NULL THEN RAISE EXCEPTION 'No point'; END IF;
  insert into facilities(name,category_id,category_version_id,region_id,location_text,installed_on,responsible_department,internal_note,public_visible,status,created_by,is_demo)
  values(src.name||' '||lpad((src.k+1)::text,2,'0'),src.category_id,src.category_version_id,src.region_id,
  '校园巡检点 '||src.k||'-'||src.idx||'（模拟位置）',src.installed_on,src.responsible_department,tag,true,'ACTIVE',src.created_by,true) returning * into f;
  insert into facility_region_history(facility_id,region_id,actor_id,reason) values(f.id,f.region_id,f.created_by,label);
  insert into facility_location_history(facility_id,region_id,point,verification,source,collected_at,accuracy_note,reason,actor_id,region_boundary_id,campus_boundary_id)
  values(f.id,f.region_id,pos,'VERIFIED',label,now(),'双边界内模拟点，非实测',label,f.created_by,src.bid,src.cid);
  insert into facility_history(facility_id,version,region_id,action,snapshot,reason,actor_id)
  select f.id,0,f.region_id,'CREATE',snapshot||jsonb_build_object('name',f.name,'facilityNo',f.facility_no,'locationText',f.location_text,'internalNote',tag),label,f.created_by
  from facility_history where facility_id=src.id and action='CREATE';
  insert into demo_calendar values('facility',f.id,now()-(150+f.id%120)*interval '1 day');
  IF src.k<>1 OR src.region_id=8 OR src.idx>(case when src.region_id=9 then 5 else 3 end) THEN CONTINUE; END IF;
  select * into strict w from work_orders where facility_id=src.id order by id limit 1;
  insert into fault_reports(reporter_user_id,observed_at,original_region_id,original_facility_id,facility_category_id,original_global_category_version_id,original_region_category_version_id,location_text,component_text,description)
  values((select id from users where username='d8usst101'),now()-interval '1 hour',f.region_id,f.id,f.category_id,w.global_category_version_id,w.region_category_version_id,f.location_text,f.name,label||' · '||split_part(w.event_description,' · ',2)) returning id into rep;
  insert into fault_report_state(report_id,status,row_version) values(rep,'PENDING_REVIEW',0);
  update fault_report_state set status='UNDER_REVIEW',row_version=1 where report_id=rep;
  insert into fault_report_reviews(report_id,actor_id,decision,old_status,new_status,reason,before_values,after_values,idempotency_key,request_digest)
  values(rep,f.created_by,'BEGIN_REVIEW','PENDING_REVIEW','UNDER_REVIEW',label,'{"status":"PENDING_REVIEW","rowVersion":0}','{"status":"UNDER_REVIEW","rowVersion":1}',tag||'-review',encode(sha256(convert_to(tag||'-review','UTF8')),'hex'));
  insert into work_orders(work_order_no,facility_id,facility_no_snapshot,facility_name_snapshot,region_id_snapshot,region_name_snapshot,facility_category_id,facility_category_name_snapshot,fault_category_id,global_category_version_id,region_category_version_id,event_description,priority,status,created_by,current_acceptance_user_id,qualification_requirement_set_id,is_demo)
  values('WO-'||to_char(now() at time zone 'Asia/Shanghai','YYYYMMDD')||'-'||lpad(nextval('work_order_number_seq')::text,8,'0'),f.id,f.facility_no,f.name,f.region_id,w.region_name_snapshot,f.category_id,w.facility_category_name_snapshot,w.fault_category_id,w.global_category_version_id,w.region_category_version_id,(select description from fault_reports where id=rep),w.priority,'PENDING_DISPATCH',f.created_by,w.current_acceptance_user_id,w.qualification_requirement_set_id,true) returning * into w;
  insert into work_order_report_links(work_order_id,report_id,link_type,linked_by,link_reason,idempotency_key,request_digest)
  values(w.id,rep,'INITIAL',f.created_by,label,tag||'-link',encode(sha256(convert_to(tag||'-link','UTF8')),'hex')) returning id into link;
  update fault_report_state set status='LINKED_TO_WORK_ORDER',row_version=2 where report_id=rep;
  insert into fault_report_reviews(report_id,actor_id,decision,old_status,new_status,reason,before_values,after_values,idempotency_key,request_digest)
  values(rep,f.created_by,'CREATE_WORK_ORDER','UNDER_REVIEW','LINKED_TO_WORK_ORDER',label,'{"status":"UNDER_REVIEW","rowVersion":1}',jsonb_build_object('status','LINKED_TO_WORK_ORDER','rowVersion',2,'workOrderId',w.id),tag||'-create',encode(sha256(convert_to(tag||'-create','UTF8')),'hex'));
  insert into work_order_events(work_order_id,event_code,actor_id,details) values(w.id,'WORK_ORDER_CREATED',f.created_by,jsonb_build_object('priority',w.priority,'reportId',rep,'workOrderNo',w.work_order_no,'initialLinkId',link,'acceptanceUserId',w.current_acceptance_user_id)),(w.id,'REPORT_LINKED',f.created_by,jsonb_build_object('linkType','INITIAL','reportId',rep));
  ts:=now()-(src.idx*4+src.region_id%3)*interval '1 day';
  insert into demo_calendar values('order',w.id,ts),('report',rep,ts-interval '1 hour');
 END LOOP;
END $$;
COMMIT;
