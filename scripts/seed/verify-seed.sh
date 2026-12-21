#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(docker compose port db 5432) = 127.0.0.1:55433 ]]
docker compose exec -T db psql -X -v ON_ERROR_STOP=1 -U postgres -d campus_ops_db <<'SQL'
BEGIN READ ONLY;
SET search_path=app,public;
SELECT id AS area FROM regions WHERE region_code='D8_USST' \gset
SELECT role_code,count(*) FROM users WHERE username LIKE 'd8usst%' GROUP BY 1;
SELECT verification,count(*),count(distinct point::text) unique_points FROM facility_location_history WHERE region_id=:area GROUP BY 1;
SELECT status,count(*) FROM work_orders WHERE region_id_snapshot=:area GROUP BY 1;
SELECT r.status,count(*) FROM work_order_repair_rounds r JOIN work_orders w ON w.id=r.work_order_id WHERE w.region_id_snapshot=:area GROUP BY 1;
SELECT d.decision,count(*) FROM work_order_acceptance_decisions d JOIN work_orders w ON w.id=d.work_order_id WHERE w.region_id_snapshot=:area GROUP BY 1;
SELECT 1 / ((count(*)=CASE WHEN EXISTS(SELECT 1 FROM fault_report_idempotency WHERE idempotency_key='d8-event-1000') THEN 140 ELSE 60 END AND count(f.id)=count(*) AND count(v.id)=count(*) AND count(u.id)=count(*))::int) AS associations_ok
FROM work_orders w LEFT JOIN facilities f ON f.id=w.facility_id AND f.region_id=w.region_id_snapshot
LEFT JOIN fault_category_versions v ON v.id=w.global_category_version_id
LEFT JOIN users u ON u.id=w.current_acceptance_user_id AND u.role_code='ACCEPTOR'
WHERE w.region_id_snapshot=:area AND EXISTS (
 SELECT 1 FROM work_order_report_links l JOIN fault_report_idempotency k ON k.report_id=l.report_id
 WHERE l.work_order_id=w.id AND l.link_type='INITIAL' AND k.idempotency_key ~ '^d8-event-([0-9]|[1-5][0-9]|10[0-7][0-9])$'
);
COMMIT;
SQL
