CREATE TABLE app.admin_totp (
 user_id bigint PRIMARY KEY REFERENCES app.users(id),
 secret_cipher bytea NOT NULL,
 last_step bigint NOT NULL,
 recovery_hash bytea NOT NULL,
 enabled_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON app.admin_totp FROM PUBLIC;
GRANT SELECT, INSERT, UPDATE, DELETE ON app.admin_totp TO app_runtime;
