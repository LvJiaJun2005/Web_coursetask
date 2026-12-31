package com.webcoursetask.platform.qualifications;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.*;

import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api")
public class QualificationController {
    private final QualificationService qualifications;

    public QualificationController(QualificationService qualifications) {
        this.qualifications = qualifications;
    }

    public record CatalogBody(String code,String type,String name,String description,Boolean requiresExpiry) {}
    public record DisableBody(String reason,Boolean confirmed) {}
    public record SubmissionBody(Long qualificationId,Long regionId,String credentialNumber,
        String validFrom,String validUntil,String evidenceDescription) {}
    public record RequirementBody(Long qualificationId,String requirementLevel) {}
    public record RequirementSetBody(String reason,List<RequirementBody> requirements) {}

    @GetMapping("/technician-qualifications")
    @PreAuthorize("hasAnyRole('TECHNICIAN','BUSINESS_ADMIN')")
    public Object catalog(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",qualifications.catalog(actor));
    }

    @PostMapping("/technician-qualifications")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public ResponseEntity<?> createCatalog(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody CatalogBody body) {
        if(body==null)throw new IllegalArgumentException("Qualification catalog details are required.");
        var result=qualifications.createCatalog(actor,key,new QualificationService.CreateCatalogRequest(
            body.code(),body.type(),body.name(),body.description(),body.requiresExpiry()));
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data",result));
    }

    @PostMapping("/technician-qualifications/{id}/status-changes")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object disableCatalog(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long id,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody DisableBody body) {
        if(body==null||!Boolean.TRUE.equals(body.confirmed()))
            throw new IllegalArgumentException("Explicit confirmation is required to disable a qualification.");
        return Map.of("data",qualifications.disableCatalog(actor,id,version,key,body.reason()));
    }

    @GetMapping("/technicians/{technicianId}/service-regions")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public Object serviceRegions(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long technicianId) {
        return Map.of("data",qualifications.serviceRegions(actor,technicianId));
    }

    @GetMapping("/technicians/{technicianId}/qualifications")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public Object myRecords(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long technicianId) {
        if(actor.id()!=technicianId)throw new QualificationService.QualificationNotFoundException();
        return Map.of("data",qualifications.myRecords(actor));
    }

    @PostMapping("/technicians/{technicianId}/qualifications")
    @PreAuthorize("hasRole('TECHNICIAN')")
    public ResponseEntity<?> submit(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long technicianId,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody SubmissionBody body) {
        if(body==null)throw new IllegalArgumentException("Qualification evidence is required.");
        var result=qualifications.submitOwnById(actor,technicianId,key,body.qualificationId(),
            new QualificationService.SubmitRecordRequest(body.regionId(),null,body.credentialNumber(),
                body.validFrom(),body.validUntil(),body.evidenceDescription()));
        return ResponseEntity.status(HttpStatus.CREATED).body(Map.of("data",result));
    }

    @GetMapping("/technician-qualification-records/technicians")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object technicians(@AuthenticationPrincipal AppUserPrincipal actor){
        return Map.of("data",qualifications.technicians(actor));
    }

    @PostMapping("/technician-qualification-records/grants")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object grant(@AuthenticationPrincipal AppUserPrincipal actor,@RequestHeader("Idempotency-Key") String key,
        @RequestBody QualificationService.Grant body){
        return Map.of("data",qualifications.grant(actor,key,body));
    }

    @GetMapping("/technician-qualification-records/verified")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object verified(@AuthenticationPrincipal AppUserPrincipal actor){
        return Map.of("data",qualifications.verifiedDirectory(actor));
    }

    @GetMapping("/technician-qualification-records/pending")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object pendingReviews(@AuthenticationPrincipal AppUserPrincipal actor) {
        return Map.of("data",qualifications.reviewQueueAll(actor));
    }

    @PostMapping("/technician-qualification-records/{recordId}/reviews")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object review(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long recordId,
        @RequestHeader(value="If-Match",required=false) String version,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody QualificationService.ReviewRequest body) {
        return Map.of("data",qualifications.review(actor,recordId,version,key,body));
    }

    @GetMapping("/fault-category-versions/{versionId}/qualification-requirements")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object requirementSets(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long versionId) {
        return Map.of("data",qualifications.requirementSets(actor,versionId));
    }

    @PutMapping("/fault-category-versions/{versionId}/qualification-requirements")
    @PreAuthorize("hasRole('BUSINESS_ADMIN')")
    public Object publishRequirements(@AuthenticationPrincipal AppUserPrincipal actor,@PathVariable long versionId,
        @RequestHeader(value="If-Match",required=false) String currentVersion,
        @RequestHeader(value="Idempotency-Key",required=false) String key,
        @RequestBody RequirementSetBody body) {
        if(body==null)throw new IllegalArgumentException("Qualification requirement set is required.");
        List<QualificationService.RequirementInput> requirements=(body.requirements()==null?List.<RequirementBody>of():body.requirements())
            .stream().map(item->{
                if(item==null||item.qualificationId()==null)
                    throw new IllegalArgumentException("A qualification identifier is required.");
                return new QualificationService.RequirementInput(
                    qualifications.qualificationCodeById(item.qualificationId()),item.requirementLevel());
            }).toList();
        return Map.of("data",qualifications.publishRequirementSet(actor,versionId,currentVersion,key,
            new QualificationService.PublishRequirementSetRequest(body.reason(),requirements)));
    }
}
