-- Row locks on immutable category-version tables require UPDATE privilege in
-- PostgreSQL. Use a shared transaction-level advisory lock for requirement-set
-- publication and work-order snapshot creation so app_runtime remains read-only.
CREATE OR REPLACE FUNCTION app.validate_fault_category_qualification_set_insert()
RETURNS trigger LANGUAGE plpgsql AS $qualification_set_insert$
DECLARE
 category_status VARCHAR(16);
 category_current_version BIGINT;
 next_version BIGINT;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended(
   'fault-category-qualification-requirements:'||NEW.global_category_version_id::text,0));
 SELECT c.status,c.current_version INTO category_status,category_current_version
 FROM app.fault_category_versions v
 JOIN app.fault_categories c ON c.id=v.category_id
 WHERE v.id=NEW.global_category_version_id;
 SELECT COALESCE(max(version_no),0)+1 INTO next_version
 FROM app.fault_category_qualification_sets
 WHERE global_category_version_id=NEW.global_category_version_id;
 IF category_status<>'ACTIVE' OR category_current_version IS NULL
    OR NOT EXISTS(SELECT 1 FROM app.fault_category_versions v
      WHERE v.id=NEW.global_category_version_id AND v.version=category_current_version AND v.status='ACTIVE')
    OR NEW.status<>'CURRENT' OR NEW.version_no<>next_version
    OR NEW.retired_by IS NOT NULL OR NEW.retired_at IS NOT NULL OR NEW.retirement_reason IS NOT NULL
    OR NOT EXISTS(
      SELECT 1 FROM app.users u
      JOIN app.effective_region_permissions p ON p.user_id=u.id
      WHERE u.id=NEW.created_by AND u.role_code='BUSINESS_ADMIN' AND u.status='ACTIVE'
        AND p.permission_code='FAULT_CATEGORY_MANAGE' AND p.region_id IS NULL
    ) THEN
   RAISE EXCEPTION 'Qualification requirement sets must be published against the current active global category version by a campus administrator';
 END IF;
 RETURN NEW;
END $qualification_set_insert$;

CREATE OR REPLACE FUNCTION app.validate_work_order_qualification_snapshot()
RETURNS trigger LANGUAGE plpgsql AS $work_order_qualification_snapshot$
DECLARE
 current_set_id BIGINT;
BEGIN
 IF TG_OP='UPDATE' THEN
   IF NEW.qualification_requirement_set_id IS DISTINCT FROM OLD.qualification_requirement_set_id THEN
     RAISE EXCEPTION 'Work-order qualification requirement snapshot is immutable';
   END IF;
   RETURN NEW;
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(
   'fault-category-qualification-requirements:'||NEW.global_category_version_id::text,0));
 PERFORM 1 FROM app.fault_category_versions
 WHERE id=NEW.global_category_version_id;
 SELECT id INTO current_set_id
 FROM app.fault_category_qualification_sets
 WHERE global_category_version_id=NEW.global_category_version_id AND status='CURRENT';
 IF NEW.qualification_requirement_set_id IS DISTINCT FROM current_set_id THEN
   RAISE EXCEPTION 'New work orders must snapshot the current qualification requirement set';
 END IF;
 RETURN NEW;
END $work_order_qualification_snapshot$;
