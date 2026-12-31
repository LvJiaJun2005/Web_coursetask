-- Use a transactional counter across bootstrap, managed and self-service creation.
CREATE TABLE app.user_counter(singleton boolean PRIMARY KEY CHECK(singleton), last_id bigint NOT NULL);
INSERT INTO app.user_counter SELECT true,coalesce(max(id),0) FROM app.users;
CREATE FUNCTION app.allocate_user_id() RETURNS bigint LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path=pg_catalog AS $$
 UPDATE app.user_counter SET last_id=last_id+1 RETURNING last_id
$$;
REVOKE ALL ON FUNCTION app.allocate_user_id() FROM public;
GRANT EXECUTE ON FUNCTION app.allocate_user_id() TO app_runtime;
ALTER TABLE app.users ALTER COLUMN id DROP IDENTITY;
ALTER TABLE app.users ALTER COLUMN id SET DEFAULT app.allocate_user_id();

CREATE TABLE app.registration_settings (
 singleton boolean PRIMARY KEY CHECK(singleton), enabled boolean NOT NULL DEFAULT false,
 version integer NOT NULL DEFAULT 0, encrypted bytea, changed_at timestamptz DEFAULT now());
INSERT INTO app.registration_settings(singleton) VALUES(true);
CREATE TABLE app.role_requests (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, applicant bigint NOT NULL REFERENCES app.users,
 requested varchar(32) NOT NULL CHECK(requested IN ('BUSINESS_ADMIN','ACCEPTOR','TECHNICIAN')),
 areas bigint[] NOT NULL, reason text NOT NULL, decision text NOT NULL DEFAULT '待审批',
 opinion text, reviewer bigint REFERENCES app.users, created_at timestamptz DEFAULT now(), revision integer NOT NULL DEFAULT 0);
CREATE UNIQUE INDEX one_pending ON app.role_requests(applicant) WHERE decision IN ('待审批','审核中','待补充');
GRANT SELECT,UPDATE ON app.registration_settings TO app_runtime;
GRANT SELECT,INSERT,UPDATE ON app.role_requests TO app_runtime;
GRANT USAGE ON SEQUENCE app.role_requests_id_seq TO app_runtime;
ALTER TABLE app.audit_events ADD COLUMN actor_account text, ADD COLUMN actor_name text, ADD COLUMN actor_role text;
CREATE FUNCTION app.capture_actor() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.actor_user_id IS NOT NULL THEN
  SELECT username,display_name,role_code INTO NEW.actor_account,NEW.actor_name,NEW.actor_role FROM app.users WHERE id=NEW.actor_user_id;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER snapshot_actor BEFORE INSERT ON app.audit_events FOR EACH ROW EXECUTE FUNCTION app.capture_actor();
CREATE INDEX audit_recent ON app.audit_events(occurred_at DESC,id DESC);
CREATE INDEX audit_action ON app.audit_events(action_code,occurred_at DESC);
