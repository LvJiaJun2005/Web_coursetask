-- D2-4: private, normalized image evidence attached to fault reports.
-- V1-V7 remain immutable. Raw uploads are never stored or served directly.
CREATE TABLE app.fault_report_attachments (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id BIGINT NOT NULL REFERENCES app.fault_reports(id),
 uploader_user_id BIGINT NOT NULL REFERENCES app.users(id),
 storage_key UUID NOT NULL UNIQUE,
 original_file_name VARCHAR(140) NOT NULL CHECK(original_file_name !~ '[[:cntrl:]]' AND position('/' in original_file_name)=0 AND position(chr(92) in original_file_name)=0),
 media_type VARCHAR(32) NOT NULL CHECK(media_type IN ('image/jpeg','image/png')),

 byte_size INTEGER NOT NULL CHECK(byte_size BETWEEN 1 AND 10485760),
 sha256 CHAR(64) NOT NULL CHECK(sha256 ~ '^[0-9a-f]{64}$'),
 width INTEGER NOT NULL CHECK(width BETWEEN 1 AND 8000),
 height INTEGER NOT NULL CHECK(height BETWEEN 1 AND 8000),
 status VARCHAR(20) NOT NULL DEFAULT 'PENDING_STORAGE'
   CHECK(status IN ('PENDING_STORAGE','AVAILABLE')),
 idempotency_key VARCHAR(80) NOT NULL
   CHECK(idempotency_key ~ '^[A-Za-z0-9._:-]{8,80}$'),
 request_digest CHAR(64) NOT NULL CHECK(request_digest ~ '^[0-9a-f]{64}$'),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 UNIQUE(uploader_user_id,idempotency_key),
 CHECK(width::BIGINT*height::BIGINT<=20000000),
 CHECK((media_type='image/png' AND right(lower(original_file_name),4)='.png') OR
       (media_type='image/jpeg' AND (right(lower(original_file_name),4)='.jpg' OR right(lower(original_file_name),5)='.jpeg')))
);
CREATE INDEX ix_fault_report_attachments_history
 ON app.fault_report_attachments(report_id,created_at,id);
CREATE INDEX ix_fault_report_attachments_uploader
 ON app.fault_report_attachments(uploader_user_id,created_at DESC);

-- Enforce ownership, open-report state, and per-report quotas even if application
-- validation is bypassed. Locking the report state serializes concurrent uploads.
CREATE FUNCTION app.validate_fault_report_attachment_insert() RETURNS trigger
LANGUAGE plpgsql AS $attachment_insert$
DECLARE report_owner BIGINT; report_status VARCHAR(32); existing_count INTEGER; existing_bytes BIGINT; recent_count INTEGER;
BEGIN
 IF NEW.status<>'PENDING_STORAGE' THEN
   RAISE EXCEPTION 'New attachments must begin in PENDING_STORAGE';
 END IF;
 SELECT r.reporter_user_id,s.status INTO report_owner,report_status
 FROM app.fault_reports r JOIN app.fault_report_state s ON s.report_id=r.id
 WHERE r.id=NEW.report_id FOR UPDATE OF s;
 IF report_owner IS NULL OR report_owner<>NEW.uploader_user_id OR report_status='REJECTED' THEN
   RAISE EXCEPTION 'Attachments must belong to the reporting user and an open report';
 END IF;
 SELECT count(*),COALESCE(sum(byte_size),0) INTO existing_count,existing_bytes
 FROM app.fault_report_attachments WHERE report_id=NEW.report_id;
 IF existing_count>=5 OR existing_bytes+NEW.byte_size>26214400 THEN
   RAISE EXCEPTION 'Fault report attachment quota exceeded';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('fault-report-attachment-rate:'||NEW.uploader_user_id::text,0));
 SELECT count(*) INTO recent_count FROM app.fault_report_attachments
 WHERE uploader_user_id=NEW.uploader_user_id
   AND created_at>=CURRENT_TIMESTAMP-interval '1 hour';
 IF recent_count>=20 THEN
   RAISE EXCEPTION 'Fault report attachment rate limit exceeded';
 END IF;
 RETURN NEW;
END $attachment_insert$;
CREATE TRIGGER fault_report_attachment_insert_guard
 BEFORE INSERT ON app.fault_report_attachments
 FOR EACH ROW EXECUTE FUNCTION app.validate_fault_report_attachment_insert();

-- The only permitted update is the one-way publication of a staged private file.
CREATE FUNCTION app.protect_fault_report_attachment() RETURNS trigger
LANGUAGE plpgsql AS $attachment_guard$
BEGIN
 IF TG_OP='DELETE' THEN
   RAISE EXCEPTION 'Fault report attachments are append-only';
 END IF;
 IF NEW.id IS DISTINCT FROM OLD.id
    OR NEW.report_id IS DISTINCT FROM OLD.report_id
    OR NEW.uploader_user_id IS DISTINCT FROM OLD.uploader_user_id
    OR NEW.storage_key IS DISTINCT FROM OLD.storage_key
    OR NEW.original_file_name IS DISTINCT FROM OLD.original_file_name
    OR NEW.media_type IS DISTINCT FROM OLD.media_type
    OR NEW.byte_size IS DISTINCT FROM OLD.byte_size
    OR NEW.sha256 IS DISTINCT FROM OLD.sha256
    OR NEW.width IS DISTINCT FROM OLD.width
    OR NEW.height IS DISTINCT FROM OLD.height
    OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
    OR NEW.request_digest IS DISTINCT FROM OLD.request_digest
    OR NEW.created_at IS DISTINCT FROM OLD.created_at
    OR OLD.status<>'PENDING_STORAGE' OR NEW.status<>'AVAILABLE' THEN
   RAISE EXCEPTION 'Only PENDING_STORAGE to AVAILABLE is permitted for an attachment';
 END IF;
 RETURN NEW;
END $attachment_guard$;
CREATE TRIGGER fault_report_attachment_update_guard
 BEFORE UPDATE ON app.fault_report_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_fault_report_attachment();
CREATE TRIGGER fault_report_attachment_delete_guard
 BEFORE DELETE ON app.fault_report_attachments
 FOR EACH ROW EXECUTE FUNCTION app.protect_fault_report_attachment();

-- Runtime can append and read attachment metadata, but cannot rewrite or delete it.
REVOKE INSERT,UPDATE,DELETE ON app.fault_report_attachments FROM app_runtime;
GRANT SELECT ON app.fault_report_attachments TO app_runtime;
GRANT INSERT (report_id,uploader_user_id,storage_key,original_file_name,media_type,byte_size,sha256,width,height,idempotency_key,request_digest)
 ON app.fault_report_attachments TO app_runtime;
GRANT UPDATE(status) ON app.fault_report_attachments TO app_runtime;
GRANT USAGE,SELECT ON SEQUENCE app.fault_report_attachments_id_seq TO app_runtime;
