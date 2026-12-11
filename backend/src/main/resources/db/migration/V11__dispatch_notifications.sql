-- D4-2: durable, deduplicated in-app notifications for dispatch and repair workflow.
INSERT INTO app.permissions(permission_code,description) VALUES
 ('NOTIFICATION_READ','Read notifications addressed to the current account')
ON CONFLICT (permission_code) DO NOTHING;

INSERT INTO app.role_permissions(role_code,permission_code)
SELECT role_code,'NOTIFICATION_READ'
FROM app.roles
WHERE role_code IN ('CAMPUS_USER','BUSINESS_ADMIN','TECHNICIAN','ACCEPTOR')
ON CONFLICT DO NOTHING;

CREATE TABLE app.user_notifications (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 recipient_user_id BIGINT NOT NULL REFERENCES app.users(id),
 category_code VARCHAR(32) NOT NULL CHECK(category_code IN ('WORK_ORDER_PROGRESS','SYSTEM')),
 notification_code VARCHAR(40) NOT NULL CHECK(notification_code IN (
   'ASSIGNMENT_CREATED','ASSIGNMENT_ACCEPTED','ASSIGNMENT_DECLINED',
   'ASSIGNMENT_EXPIRED','DISPATCH_FAILURE_THRESHOLD'
 )),
 title VARCHAR(120) NOT NULL CHECK(length(btrim(title))>0),
 message VARCHAR(1000) NOT NULL CHECK(length(btrim(message))>0),
 resource_type VARCHAR(40) NOT NULL CHECK(resource_type IN ('WORK_ORDER','WORK_ORDER_ASSIGNMENT')),
 resource_id BIGINT NOT NULL CHECK(resource_id>0),
 deduplication_key VARCHAR(160) NOT NULL
   CHECK(deduplication_key ~ '^[A-Za-z0-9:._-]{8,160}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
 read_at TIMESTAMPTZ,
 CONSTRAINT uq_user_notification_dedup UNIQUE(recipient_user_id,deduplication_key),
 CONSTRAINT ck_user_notification_read_time CHECK(read_at IS NULL OR read_at>=created_at)
);
CREATE INDEX ix_user_notifications_inbox
 ON app.user_notifications(recipient_user_id,created_at DESC,id DESC);
CREATE INDEX ix_user_notifications_unread
 ON app.user_notifications(recipient_user_id,created_at DESC,id DESC)
 WHERE read_at IS NULL;
CREATE INDEX ix_user_notifications_resource
 ON app.user_notifications(resource_type,resource_id,created_at DESC);
CREATE INDEX ix_work_order_assignments_expiry_scan
 ON app.work_order_assignments(response_deadline,work_order_id,id)
 WHERE status='PENDING_RESPONSE' AND response_deadline IS NOT NULL;

CREATE FUNCTION app.validate_user_notification_insert() RETURNS trigger LANGUAGE plpgsql AS $notification_insert$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM app.users u
   WHERE u.id=NEW.recipient_user_id AND u.status='ACTIVE') THEN
   RAISE EXCEPTION 'Notifications can only be delivered to active accounts';
 END IF;
 RETURN NEW;
END $notification_insert$;
CREATE TRIGGER user_notification_insert_guard
 BEFORE INSERT ON app.user_notifications
 FOR EACH ROW EXECUTE FUNCTION app.validate_user_notification_insert();

CREATE FUNCTION app.protect_user_notification() RETURNS trigger LANGUAGE plpgsql AS $notification_update$
BEGIN
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Notifications are retained as delivery history';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.recipient_user_id IS DISTINCT FROM OLD.recipient_user_id
    OR NEW.category_code IS DISTINCT FROM OLD.category_code
    OR NEW.notification_code IS DISTINCT FROM OLD.notification_code
    OR NEW.title IS DISTINCT FROM OLD.title
    OR NEW.message IS DISTINCT FROM OLD.message
    OR NEW.resource_type IS DISTINCT FROM OLD.resource_type
    OR NEW.resource_id IS DISTINCT FROM OLD.resource_id
    OR NEW.deduplication_key IS DISTINCT FROM OLD.deduplication_key
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.read_at IS NOT NULL
    OR NEW.read_at IS NULL
    OR NEW.read_at<CURRENT_TIMESTAMP THEN
   RAISE EXCEPTION 'Only an unread notification may transition once to read';
 END IF;
 RETURN NEW;
END $notification_update$;
CREATE TRIGGER user_notification_update_guard
 BEFORE UPDATE OR DELETE ON app.user_notifications
 FOR EACH ROW EXECUTE FUNCTION app.protect_user_notification();

REVOKE INSERT,UPDATE,DELETE ON app.user_notifications FROM app_runtime;
GRANT SELECT ON app.user_notifications TO app_runtime;
GRANT INSERT (recipient_user_id,category_code,notification_code,title,message,
 resource_type,resource_id,deduplication_key)
 ON app.user_notifications TO app_runtime;
GRANT UPDATE (read_at) ON app.user_notifications TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.user_notifications_id_seq TO app_runtime;

COMMENT ON TABLE app.user_notifications IS
 'Durable in-app notifications. Content is immutable; the recipient may mark an unread item read once.';
