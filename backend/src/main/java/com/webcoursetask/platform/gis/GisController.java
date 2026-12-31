package com.webcoursetask.platform.gis;

import com.webcoursetask.platform.auth.AppUserPrincipal;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

@RestController
@RequestMapping("/api/gis")
@PreAuthorize("isAuthenticated()")
public class GisController {
    private final GisService gis;

    public GisController(GisService gis) {
        this.gis = gis;
    }

    @GetMapping({"/map", "/map-data"})
    public Map<String,Object> map(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(required=false) Long regionId,
        @RequestParam(required=false) Long facilityCategoryId,
        @RequestParam(required=false) String facilityStatus,
        @RequestParam(required=false) Long faultCategoryId,
        @RequestParam(required=false) String workOrderStatus,
        @RequestParam(required=false) String from,
        @RequestParam(required=false) String to,
        @RequestParam(required=false) Double minLongitude,
        @RequestParam(required=false) Double minLatitude,
        @RequestParam(required=false) Double maxLongitude,
        @RequestParam(required=false) Double maxLatitude) {
        var filter = new GisService.MapFilter(regionId,facilityCategoryId,facilityStatus,
            faultCategoryId,workOrderStatus,from,to,minLongitude,minLatitude,maxLongitude,maxLatitude);
        return Map.of("data",gis.map(actor,filter));
    }

    @GetMapping("/heatmap")
    public Map<String,Object> heatmap(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(required=false) Long regionId,
        @RequestParam(required=false) Long facilityCategoryId,
        @RequestParam(required=false) Long faultCategoryId,
        @RequestParam(required=false) String workOrderStatus,
        @RequestParam(defaultValue="30d") String period,
        @RequestParam(required=false) String from,
        @RequestParam(required=false) String to,
        @RequestParam(defaultValue="MONTHLY_PER_100") String metric) {
        var filter = new GisService.HeatmapFilter(regionId,facilityCategoryId,faultCategoryId,
            workOrderStatus,period,from,to,metric);
        return Map.of("data",gis.heatmap(actor,filter));
    }

    @GetMapping("/regions/{regionId}/statistics")
    public Map<String,Object> regionStatistics(@AuthenticationPrincipal AppUserPrincipal actor,
        @PathVariable Long regionId,
        @RequestParam(required=false) Long facilityCategoryId,
        @RequestParam(required=false) Long faultCategoryId,
        @RequestParam(required=false) String workOrderStatus,
        @RequestParam(defaultValue="30d") String period,
        @RequestParam(required=false) String from,
        @RequestParam(required=false) String to,
        @RequestParam(defaultValue="MONTHLY_PER_100") String metric) {
        var filter = new GisService.HeatmapFilter(regionId,facilityCategoryId,faultCategoryId,
            workOrderStatus,period,from,to,metric);
        return Map.of("data",gis.heatmap(actor,filter));
    }

    @GetMapping("/report-nearby")
    public Map<String,Object> reportNearby(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam double longitude,@RequestParam double latitude) {
        return Map.of("data",gis.reportNearby(actor,longitude,latitude));
    }

    @GetMapping("/nearby")
    public Map<String,Object> nearby(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam double longitude,
        @RequestParam double latitude,
        @RequestParam(defaultValue="3000") int radiusMeters) {
        return Map.of("data",gis.nearby(actor,longitude,latitude,radiusMeters));
    }

    @GetMapping("/data-quality")
    public Map<String,Object> dataQuality(@AuthenticationPrincipal AppUserPrincipal actor,
        @RequestParam(required=false) Long regionId) {
        return Map.of("data",gis.dataQuality(actor,regionId));
    }
}
