-- D2-2: isolated Excel staging, validated snapshots, and immutable result links.
INSERT INTO app.permissions(permission_code,description)
VALUES('FACILITY_IMPORT','Stage, validate and commit facility import batches');
INSERT INTO app.role_permissions(role_code,permission_code) VALUES('BUSINESS_ADMIN','FACILITY_IMPORT');

CREATE TABLE app.facility_import_batches (
 id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 file_digest CHAR(64) NOT NULL,
 row_count INTEGER NOT NULL CHECK(row_count BETWEEN 1 AND 500),
 status VARCHAR(16) NOT NULL DEFAULT 'UPLOADED' CHECK(status IN ('UPLOADED','INVALID','READY','COMMITTED')),
 validation_revision BIGINT NOT NULL DEFAULT 0,
 error_count INTEGER NOT NULL DEFAULT 0 CHECK(error_count>=0),
 warning_count INTEGER NOT NULL DEFAULT 0 CHECK(warning_count>=0),
 success_count INTEGER NOT NULL DEFAULT 0 CHECK(success_count BETWEEN 0 AND row_count),
 created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 validated_at TIMESTAMPTZ,
 committed_at TIMESTAMPTZ,
 commit_reason VARCHAR(1000),
 UNIQUE(actor_id,file_digest),
 CHECK ((status='COMMITTED')=(committed_at IS NOT NULL)),
 CHECK ((status='COMMITTED' AND success_count=row_count AND error_count=0 AND commit_reason IS NOT NULL)
    OR (status<>'COMMITTED' AND success_count=0 AND commit_reason IS NULL))
);
CREATE INDEX ix_import_batches_actor ON app.facility_import_batches(actor_id,id DESC);
CREATE TABLE app.facility_import_rows (
 batch_id BIGINT NOT NULL REFERENCES app.facility_import_batches(id),
 row_number INTEGER NOT NULL CHECK(row_number BETWEEN 2 AND 501),
 supplied JSONB NOT NULL CHECK(jsonb_typeof(supplied)='object'),
 PRIMARY KEY(batch_id,row_number)
);
CREATE TABLE app.facility_import_validations (
 batch_id BIGINT NOT NULL REFERENCES app.facility_import_batches(id),
 revision BIGINT NOT NULL CHECK(revision>0),
 validation_digest CHAR(64) NOT NULL,
 report JSONB NOT NULL,
 scope_ids JSONB NOT NULL CHECK(jsonb_typeof(scope_ids)='array'),
 error_count INTEGER NOT NULL CHECK(error_count>=0),
 warning_count INTEGER NOT NULL CHECK(warning_count>=0),
 actor_id BIGINT NOT NULL REFERENCES app.users(id),
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(batch_id,revision)
);
CREATE TABLE app.facility_import_results (
 batch_id BIGINT NOT NULL,
 row_number INTEGER NOT NULL,
 facility_id BIGINT NOT NULL UNIQUE REFERENCES app.facilities(id),
 region_id BIGINT NOT NULL REFERENCES app.regions(id),
 recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
 PRIMARY KEY(batch_id,row_number),
 FOREIGN KEY(batch_id,row_number) REFERENCES app.facility_import_rows(batch_id,row_number)
);
REVOKE DELETE ON app.facility_import_batches FROM app_runtime;
REVOKE UPDATE,DELETE ON app.facility_import_rows,app.facility_import_validations,app.facility_import_results FROM app_runtime;
