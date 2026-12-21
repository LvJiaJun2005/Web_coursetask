ALTER TABLE app.user_notifications DROP CONSTRAINT ck_user_notifications_notification_code,
 DROP CONSTRAINT ck_user_notifications_resource_d7,
 ADD CONSTRAINT ck_notification_code CHECK (notification_code IN
 ('ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED','ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED','ACCEPTANCE_ASSIGNED','ACCEPTANCE_COMPLETED','WORK_ORDER_REWORK_REQUIRED','WORK_ORDER_TERMINATION_REQUESTED','WORK_ORDER_TERMINATION_DECIDED','FAULT_ALERT_CREATED','FAULT_ALERT_ESCALATED','FAULT_ALERT_REVIEW_REQUIRED','FAULT_REPORT_CREATED')),
 ADD CONSTRAINT ck_notification_resource CHECK (resource_type IN ('WORK_ORDER','WORK_ORDER_ASSIGNMENT','FAULT_ALERT','FAULT_REPORT')
 AND (resource_type='FAULT_REPORT')=(notification_code='FAULT_REPORT_CREATED'));

-- Only a local migrator may supply simulated business dates. Immutable audit timestamps stay intact.
CREATE TABLE app.demo_calendar (
 kind text NOT NULL CHECK(kind IN ('facility','report','order')),
 object_id bigint NOT NULL,
 effective_at timestamptz NOT NULL,
 PRIMARY KEY(kind,object_id)
);
GRANT SELECT ON app.demo_calendar TO app_runtime;
CREATE FUNCTION app.business_time(text,bigint,timestamptz) RETURNS timestamptz
LANGUAGE sql STABLE AS $$
 SELECT coalesce((SELECT effective_at FROM app.demo_calendar WHERE kind=$1 AND object_id=$2),$3)
$$;
