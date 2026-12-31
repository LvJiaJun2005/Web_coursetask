CREATE TABLE app.remember_devices (
 digest char(64) PRIMARY KEY, user_id bigint NOT NULL REFERENCES app.users(id),
 credential_version bigint NOT NULL, role_code text NOT NULL, expires_at timestamptz NOT NULL
);
CREATE INDEX remember_expiry ON app.remember_devices(expires_at);
GRANT SELECT,INSERT,DELETE ON app.remember_devices TO app_runtime;
