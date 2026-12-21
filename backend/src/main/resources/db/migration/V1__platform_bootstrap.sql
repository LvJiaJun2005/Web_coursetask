CREATE TABLE app.platform_metadata (
 metadata_key VARCHAR(80) PRIMARY KEY,
 metadata_value VARCHAR(255) NOT NULL,
 updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
INSERT INTO app.platform_metadata(metadata_key,metadata_value)
VALUES ('platform_schema_baseline','D0') ON CONFLICT DO NOTHING;