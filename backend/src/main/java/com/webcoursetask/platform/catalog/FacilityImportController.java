package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.*;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.multipart.MultipartFile;
import java.util.Map;

@RestController
@RequestMapping("/api/facility-imports")
@PreAuthorize("hasRole('BUSINESS_ADMIN')")
public class FacilityImportController {
    private static final MediaType XLSX=MediaType.parseMediaType("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet");
    private final FacilityImportService imports;
    public FacilityImportController(FacilityImportService imports){this.imports=imports;}

    @GetMapping("/template")
    public ResponseEntity<byte[]> template(@AuthenticationPrincipal AppUserPrincipal actor){
        byte[] bytes=imports.template(actor);
        return ResponseEntity.ok().contentType(XLSX)
            .header(HttpHeaders.CONTENT_DISPOSITION,"attachment; filename=facility-import-v1.xlsx")
            .header("X-Content-Type-Options","nosniff").cacheControl(CacheControl.noStore()).body(bytes);
    }
    @PostMapping(consumes=MediaType.MULTIPART_FORM_DATA_VALUE)
    public ResponseEntity<?> upload(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestPart("file") MultipartFile file,@RequestHeader(value="Idempotency-Key",required=false) String key){
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data",imports.upload(actor,file,key)));
    }
    @GetMapping
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(defaultValue="1") int page,@RequestParam(defaultValue="20") int size){return imports.list(actor,page,size);}
    @GetMapping("/{id}")
    public Object detail(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id){return imports.detail(actor,id);}
    @PostMapping("/{id}/validation")
    public Object validate(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id){return imports.validate(actor,id);}
    @PostMapping("/{id}/commit")
    public Object commit(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="Idempotency-Key",required=false) String key,@RequestBody FacilityImportService.Commit body){
        return imports.commit(actor,id,key,body);
    }
}
