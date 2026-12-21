-- D4-3: allow the durable notification emitted when a repair round is submitted.
-- V1-V16 remain immutable; this forward-only migration extends the existing code allow-list.
ALTER TABLE app.user_notifications
 DROP CONSTRAINT user_notifications_notification_code_check;

ALTER TABLE app.user_notifications
 ADD CONSTRAINT ck_user_notifications_notification_code
 CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD','REPAIR_SUBMITTED'
  ));

COMMENT ON CONSTRAINT ck_user_notifications_notification_code
 ON app.user_notifications IS
 'Notification codes supported by dispatch and repair workflow events.';
