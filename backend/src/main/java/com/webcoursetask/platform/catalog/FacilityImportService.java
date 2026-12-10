package com.webcoursetask.platform.catalog;

import com.fasterxml.jackson.core.type.TypeReference;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.multipart.MultipartFile;

import java.io.IOException;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.*;
import static com.webcoursetask.platform.catalog.CatalogAccess.*;

@Service
public class FacilityImportService {
    private final CatalogAccess a;
    private final FacilityImportWorkbook workbook;
    private final FacilityImportValidator validator;
    private final FacilityService facilities;
    public FacilityImportService(CatalogAccess a,FacilityImportWorkbook workbook,FacilityImportValidator validator,FacilityService facilities){
        this.a=a;this.workbook=workbook;this.validator=validator;this.facilities=facilities;
    }

    public record Batch(long id,long actorId,String fileDigest,String status,int rowCount,long validationRevision,
        int errorCount,int warningCount,int successCount,Instant createdAt,Instant validatedAt,Instant committedAt,String commitReason){}
    public record Page(List<Batch> items,long total,int page,int size){}
    public record Detail(Batch batch,List<FacilityImportValidator.RowPreview> preview,
        List<Map<String,Object>> validationHistory,List<Map<String,Object>> results){}
    public record Commit(long validationRevision,boolean confirmed,boolean acceptWarnings,String reason){}
    private record Validation(String digest,String report,String scope){}
    public static class ImportRateLimitException extends RuntimeException {}

    @Transactional(readOnly=true)
    public byte[] template(AppUserPrincipal actor){
        a.read(actor,"FACILITY_IMPORT");return workbook.template();
    }

    @Transactional
    public Map<String,Long> upload(AppUserPrincipal actor,MultipartFile file,String key){
        // The original file is not stored or made available through a download endpoint.
        a.read(actor,"FACILITY_IMPORT");
        if(file==null||file.isEmpty()||file.getSize()>FacilityImportWorkbook.MAX_FILE_BYTES||
            file.getOriginalFilename()==null||!file.getOriginalFilename().toLowerCase(Locale.ROOT).endsWith(".xlsx"))
            throw new FacilityImportWorkbook.WorkbookRejectedException("只接受不超过 2 MiB 的标准 .xlsx 文件。");
        byte[] bytes;
        try{bytes=file.getBytes();}catch(IOException e){
            throw new FacilityImportWorkbook.WorkbookRejectedException("无法读取上传文件。");
        }
        String digest=sha(bytes);
        List<FacilityImportWorkbook.RawRow> rows=workbook.read(bytes);
        a.write(actor,"FACILITY_IMPORT");
        Long replay=a.replay(actor,"FACILITY_IMPORT_UPLOAD",key,digest);
        if(replay!=null){batch(actor,replay,false);return a.receipt(replay);}
        Long existing=a.jdbc.query("SELECT id FROM app.facility_import_batches WHERE actor_id=? AND file_digest=?",
            rs->rs.next()?rs.getLong(1):null,actor.id(),digest);
        if(existing!=null){
            a.remember(actor,"FACILITY_IMPORT_UPLOAD",key,digest,existing);return a.receipt(existing);
        }
        Long recent=a.jdbc.queryForObject("""
            SELECT count(*) FROM app.facility_import_batches WHERE actor_id=? AND created_at>=CURRENT_TIMESTAMP-interval '1 hour'
            """,Long.class,actor.id());
        if(recent!=null&&recent>=20)throw new ImportRateLimitException();
        Long id=a.jdbc.queryForObject("""
            INSERT INTO app.facility_import_batches(actor_id,file_digest,row_count) VALUES(?,?,?) RETURNING id
            """,Long.class,actor.id(),digest,rows.size());
        for(var row:rows)a.jdbc.update("""
            INSERT INTO app.facility_import_rows(batch_id,row_number,supplied) VALUES(?,?,?::jsonb)
            """,id,row.rowNumber(),a.serialize(row));
        a.audit(actor,"FACILITY_IMPORT_UPLOAD","FACILITY_IMPORT",id,"Staged "+rows.size()+" rows; original workbook not retained");
        a.remember(actor,"FACILITY_IMPORT_UPLOAD",key,digest,id);return a.receipt(id);
    }

    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public Page list(AppUserPrincipal actor,int page,int size){
        a.read(actor,"FACILITY_IMPORT");
        if(page<1||page>10000||size<1||size>100)throw new IllegalArgumentException("Invalid pagination.");
        Long total=a.jdbc.queryForObject("SELECT count(*) FROM app.facility_import_batches WHERE actor_id=?",Long.class,actor.id());
        var items=a.jdbc.query("""
            SELECT * FROM app.facility_import_batches WHERE actor_id=? ORDER BY id DESC LIMIT ? OFFSET ?
            """,this::map,actor.id(),size,(long)(page-1)*size);
        return new Page(items,total==null?0:total,page,size);
    }

    @Transactional(readOnly=true,isolation=Isolation.REPEATABLE_READ)
    public Detail detail(AppUserPrincipal actor,long id){
        a.read(actor,"FACILITY_IMPORT");return detailInternal(actor,batch(actor,id,false));
    }

    @Transactional
    public Detail validate(AppUserPrincipal actor,long id){
        a.write(actor,"FACILITY_IMPORT");Batch b=batch(actor,id,true);
        if("COMMITTED".equals(b.status()))throw new CatalogConflictException();
        var evaluation=evaluate(actor,b);
        long revision=b.validationRevision()+1;
        a.jdbc.update("""
            INSERT INTO app.facility_import_validations(batch_id,revision,validation_digest,report,scope_ids,error_count,warning_count,actor_id)
            VALUES (?,?,?,?::jsonb,?::jsonb,?,?,?)
            """,id,revision,evaluation.digest(),a.serialize(evaluation.rows()),a.serialize(evaluation.scope()),
            evaluation.errors(),evaluation.warnings(),actor.id());
        a.jdbc.update("""
            UPDATE app.facility_import_batches SET status=?,validation_revision=?,error_count=?,warning_count=?,validated_at=CURRENT_TIMESTAMP WHERE id=?
            """,evaluation.errors()==0?"READY":"INVALID",revision,evaluation.errors(),evaluation.warnings(),id);
        a.audit(actor,"FACILITY_IMPORT_VALIDATE","FACILITY_IMPORT",id,
            "Validation revision "+revision+"; errors="+evaluation.errors()+"; warnings="+evaluation.warnings());
        return detailInternal(actor,batch(actor,id,false));
    }

    @Transactional
    public Detail commit(AppUserPrincipal actor,long id,String key,Commit body){
        a.write(actor,"FACILITY_IMPORT");Batch b=batch(actor,id,true);
        if(body==null)throw new IllegalArgumentException("Confirmation required.");
        confirm(body.confirmed());String reason=required(body.reason(),900);
        String fp=a.fingerprint(List.of(id,body));
        Long replay=a.replay(actor,"FACILITY_IMPORT_COMMIT",key,fp);
        if(replay!=null){
            if(replay!=id||!"COMMITTED".equals(b.status()))throw new CatalogConflictException();
            return detailInternal(actor,b);
        }
        if(!"READY".equals(b.status())||b.errorCount()!=0||b.validationRevision()!=body.validationRevision())
            throw new CatalogConflictException();
        Validation previous=validation(b);
        if(previous==null)throw new CatalogConflictException();
        // Re-evaluate every row in the same transaction and while holding the D1-5
        // identity/catalog write lock. No earlier preview is sufficient authority.
        var now=evaluate(actor,b);
        if(now.errors()!=0||now.prepared().size()!=b.rowCount()||!now.digest().equals(previous.digest()))
            throw new CatalogConflictException();
        if(now.warnings()>0&&!body.acceptWarnings())throw new IllegalArgumentException("Warnings must be accepted explicitly.");
        String rowReason="Import batch #"+id+": "+reason;
        try{
            for(var row:now.prepared()){
                long facilityId=facilities.insertFromImport(actor,row.facility(),row.status(),rowReason);
                a.jdbc.update("""
                    INSERT INTO app.facility_import_results(batch_id,row_number,facility_id,region_id) VALUES(?,?,?,?)
                    """,id,row.rowNumber(),facilityId,row.facility().regionId());
            }
        }catch(org.springframework.dao.DataIntegrityViolationException e){
            // Return a generic conflict; propagating the runtime exception rolls back the entire batch.
            throw new CatalogConflictException();
        }
        a.jdbc.update("""
            UPDATE app.facility_import_batches SET status='COMMITTED',success_count=row_count,
                committed_at=CURRENT_TIMESTAMP,commit_reason=? WHERE id=?
            """,reason,id);
        a.audit(actor,"FACILITY_IMPORT_COMMIT","FACILITY_IMPORT",id,reason);
        a.remember(actor,"FACILITY_IMPORT_COMMIT",key,fp,id);
        return detailInternal(actor,batch(actor,id,false));
    }

    private FacilityImportValidator.Evaluation evaluate(AppUserPrincipal actor,Batch b){
        List<FacilityImportWorkbook.RawRow> rows=a.jdbc.query("""
            SELECT supplied::text FROM app.facility_import_rows WHERE batch_id=? ORDER BY row_number
            """,(rs,row)->readRow(rs.getString(1)),b.id());
        if(rows.size()!=b.rowCount())throw new CatalogConflictException();
        return validator.evaluate(actor,rows);
    }

    private Batch batch(AppUserPrincipal actor,long id,boolean lock){
        return a.jdbc.query("SELECT * FROM app.facility_import_batches WHERE id=? AND actor_id=?"+(lock?" FOR UPDATE":""),
            rs->{if(!rs.next())throw new CatalogNotFoundException();return map(rs,0);},id,actor.id());
    }
    private Batch map(ResultSet rs,int row)throws SQLException{
        return new Batch(rs.getLong("id"),rs.getLong("actor_id"),rs.getString("file_digest"),rs.getString("status"),
            rs.getInt("row_count"),rs.getLong("validation_revision"),rs.getInt("error_count"),rs.getInt("warning_count"),
            rs.getInt("success_count"),instant(rs,"created_at"),instant(rs,"validated_at"),instant(rs,"committed_at"),rs.getString("commit_reason"));
    }
    private Instant instant(ResultSet rs,String column)throws SQLException{
        Timestamp t=rs.getTimestamp(column);return t==null?null:t.toInstant();
    }

    private Validation validation(Batch b){
        if(b.validationRevision()==0)return null;
        return a.jdbc.query("""
            SELECT validation_digest,report::text,scope_ids::text FROM app.facility_import_validations WHERE batch_id=? AND revision=?
            """,rs->rs.next()?new Validation(rs.getString(1),rs.getString(2),rs.getString(3)):null,b.id(),b.validationRevision());
    }
    private Detail detailInternal(AppUserPrincipal actor,Batch b){
        Validation v=validation(b);
        // Batch summaries belong to the uploading account. Preview/history details
        // also require current authority over every previously resolved row region.
        List<FacilityImportValidator.RowPreview> preview=List.of();
        if(v!=null){
            for(long region:readScope(v.scope())){
                a.region(actor,region,"FACILITY_IMPORT");a.region(actor,region,"FACILITY_READ");
            }
            preview=readReport(v.report());
        }
        var validations=a.jdbc.queryForList("""
            SELECT revision,error_count AS "errorCount",warning_count AS "warningCount",recorded_at AS "recordedAt"
            FROM app.facility_import_validations WHERE batch_id=? ORDER BY revision DESC LIMIT 100
            """,b.id());
        // A facility may have moved since the batch was committed. Do not disclose a
        // result identifier or number if the actor lacks read access to its current region.
        var results=a.jdbc.queryForList("""
            SELECT x.row_number AS "rowNumber",f.id AS "facilityId",f.facility_no AS "facilityNo"
            FROM app.facility_import_results x JOIN app.facilities f ON f.id=x.facility_id
            WHERE x.batch_id=? AND EXISTS(
              SELECT 1 FROM app.effective_region_permissions p JOIN app.active_region_ancestry ar
              ON p.region_id IS NULL OR p.region_id=ar.ancestor_id
              WHERE p.user_id=? AND p.permission_code='FACILITY_READ' AND ar.region_id=f.region_id)
            ORDER BY x.row_number
            """,b.id(),actor.id());
        return new Detail(b,preview,validations,results);
    }

    private FacilityImportWorkbook.RawRow readRow(String json){
        try{return a.json.readValue(json,FacilityImportWorkbook.RawRow.class);}
        catch(Exception e){throw new IllegalStateException("Invalid staged row.",e);}
    }
    private List<Long> readScope(String json){
        try{return a.json.readValue(json,new TypeReference<List<Long>>(){});}
        catch(Exception e){throw new IllegalStateException("Invalid staged scope.",e);}
    }
    private List<FacilityImportValidator.RowPreview> readReport(String json){
        try{return a.json.readValue(json,new TypeReference<List<FacilityImportValidator.RowPreview>>(){});}
        catch(Exception e){throw new IllegalStateException("Invalid staged report.",e);}
    }
    private String sha(byte[] bytes){
        try{return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));}
        catch(NoSuchAlgorithmException e){throw new IllegalStateException(e);}
    }
}
