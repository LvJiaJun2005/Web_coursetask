package com.webcoursetask.platform.catalog;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;
import java.util.Map;

@RestController
@RequestMapping("/api")
public class CatalogController {
    private final DirectoryService directory;
    private final FacilityService facilities;
    public CatalogController(DirectoryService directory,FacilityService facilities){
        this.directory=directory;this.facilities=facilities;
    }
    private ResponseEntity<?> created(Object data){
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data",data));
    }
    private Map<String,Object> ok(Object data){return Map.of("data",data);}

    @GetMapping("/regions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object regions(@AuthenticationPrincipal AppUserPrincipal actor){return directory.regions(actor);}
    @PostMapping("/regions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createRegion(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="Idempotency-Key",required=false) String key,@RequestBody DirectoryService.CreateRegion body){
        return created(directory.createRegion(actor,body,key));
    }
    @PatchMapping("/regions/{id}")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object renameRegion(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,@RequestBody DirectoryService.Rename body){
        return ok(directory.renameRegion(actor,id,version,body));
    }
    @GetMapping("/regions/{id}/history")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object regionHistory(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id){
        return directory.regionHistory(actor,id);
    }
    @GetMapping("/regions/{id}/boundary-versions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object boundaries(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id){
        return directory.boundaries(actor,id);
    }
    @PostMapping("/regions/{id}/boundary-versions")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createBoundary(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="Idempotency-Key",required=false) String key,@RequestBody DirectoryService.Boundary body){
        return created(directory.createBoundary(actor,id,key,body));
    }
    @GetMapping("/facility-categories")
    public Object categories(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(defaultValue="false") boolean management){return directory.categories(actor,management);}
    @PostMapping("/facility-categories")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createCategory(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="Idempotency-Key",required=false) String key,@RequestBody DirectoryService.CreateCategory body){
        return created(directory.createCategory(actor,key,body));
    }
    @PatchMapping("/facility-categories/{id}")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object editCategory(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,@RequestBody DirectoryService.EditCategory body){
        return ok(directory.editCategory(actor,id,version,body));
    }
    @GetMapping("/facility-categories/{id}/history")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object categoryHistory(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id){
        return directory.categoryHistory(actor,id);
    }
    @GetMapping("/facilities")
    public Object list(@AuthenticationPrincipal AppUserPrincipal actor,@RequestParam(required=false) String view,
        @RequestParam(required=false) Long regionId,@RequestParam(required=false) Long categoryId,
        @RequestParam(required=false) String status,@RequestParam(required=false) String q,
        @RequestParam(defaultValue="1") int page,@RequestParam(defaultValue="20") int size){
        return facilities.list(actor,view,regionId,categoryId,status,q,page,size);
    }
    @GetMapping("/facilities/{id}")
    public Object detail(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,@RequestParam(required=false) String view){
        return facilities.detail(actor,id,view);
    }
    @PostMapping("/facilities")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> create(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="Idempotency-Key",required=false) String key,@RequestBody FacilityService.Create body){
        return created(facilities.create(actor,key,body));
    }
    @PatchMapping("/facilities/{id}")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object edit(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,@RequestBody FacilityService.Edit body){
        return ok(facilities.edit(actor,id,version,body));
    }
    @PostMapping("/facilities/{id}/location-records")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> location(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,@RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FacilityService.LocationChange body){return created(facilities.location(actor,id,version,key,body));}
    @PostMapping("/facilities/{id}/status-changes")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object status(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,@RequestBody FacilityService.StatusChange body){
        return ok(facilities.status(actor,id,version,body));
    }
    @PostMapping("/facilities/{id}/replacements")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> replace(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,@RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody FacilityService.Replacement body){return created(facilities.replace(actor,id,version,key,body));}
    @GetMapping("/facilities/{id}/history")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object history(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id){return facilities.history(actor,id);}
    @GetMapping("/facilities/{id}/location-history")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object locationHistory(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id){
        return facilities.locationHistory(actor,id);
    }
}
