-- Local D8 display and analytical dates. Never rewrite audit history.
BEGIN;
SET LOCAL search_path=app,public;
DO $$ BEGIN
 IF current_database()<>'campus_ops_db' OR NOT EXISTS(SELECT 1 FROM regions WHERE region_code='D8_USST') THEN RAISE EXCEPTION 'Local demo missing'; END IF;
END $$;
INSERT INTO demo_calendar
SELECT 'facility',id, created_at - (140+id%100)*interval '1 day'
FROM facilities WHERE internal_note ~ '^USST-(D8|SOUTH|FUXING|BASIC)-[0-9]+$' AND created_by=(select id from users where username='campus-admin')
ON CONFLICT DO NOTHING;
INSERT INTO demo_calendar
SELECT 'order',w.id,w.created_at - (CASE WHEN EXISTS (SELECT 1 FROM work_order_report_links a JOIN fault_report_idempotency k ON k.report_id=a.report_id WHERE a.work_order_id=w.id AND k.idempotency_key ~ '^d8-event-1[0-9]{3}$') THEN 1+(w.id*17)%90 WHEN w.status='CLOSED' THEN 30+(w.id*17)%103 ELSE (w.id*13)%28 END)*interval '1 day' - (w.id%9)*interval '1 hour'
FROM work_orders w JOIN demo_calendar d ON d.kind='facility' AND d.object_id=w.facility_id
WHERE w.event_description LIKE 'D8 上海理工大学本地模拟数据%' AND EXISTS(SELECT 1 FROM work_order_report_links l WHERE l.work_order_id=w.id AND l.link_reason='D8 上海理工大学本地模拟数据')
ON CONFLICT DO NOTHING;
INSERT INTO demo_calendar
SELECT 'report',f.report_id,coalesce(d.effective_at - interval '2 hours',r.observed_at + interval '3 minutes')
FROM fault_report_idempotency f JOIN fault_reports r ON r.id=f.report_id
LEFT JOIN work_order_report_links l ON l.report_id=r.id AND l.status='ACTIVE'
LEFT JOIN demo_calendar d ON d.kind='order' AND d.object_id=l.work_order_id
WHERE f.idempotency_key ~ '^d8-event-[0-9]+(-extra)?$' AND f.actor_id IN(SELECT id FROM users WHERE username LIKE 'd8usst%')
ON CONFLICT DO NOTHING;
SELECT kind,count(*),count(distinct effective_at::date) FROM demo_calendar GROUP BY kind;
COMMIT;
