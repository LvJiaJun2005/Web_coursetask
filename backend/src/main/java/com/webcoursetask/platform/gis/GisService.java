package com.webcoursetask.platform.gis;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.webcoursetask.platform.auth.AppUserPrincipal;
import com.webcoursetask.platform.auth.RegionAuthorizationService;
import com.webcoursetask.platform.auth.RoleCode;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;

import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

@Service
public class GisService {
    private static final List<Integer> EVENT_THRESHOLDS = List.of(1,3,5,10);
    private static final List<Double> MONTHLY = List.of(5d,15d,30d,50d);
    private static final List<Double> RATE_THRESHOLDS = List.of(1d,3d,5d,10d);

    private final JdbcTemplate jdbc;
    private final RegionAuthorizationService authorization;
    private final ObjectMapper json;
    private final String timeZone;

    public GisService(JdbcTemplate jdbc, RegionAuthorizationService authorization, ObjectMapper json,
                      @Value("\u0024{gis.time-zone:Asia/Shanghai}") String timeZone) {
        this.jdbc = jdbc;
        this.authorization = authorization;
        this.json = json;
        this.timeZone = timeZone;
    }

    public record MapFilter(Long regionId, Long facilityCategoryId, String facilityStatus,
                            Long faultCategoryId, String workOrderStatus, String from, String to,
                            Double minLongitude, Double minLatitude, Double maxLongitude, Double maxLatitude) {}
    public record HeatmapFilter(Long regionId, Long facilityCategoryId, Long faultCategoryId,
                                String workOrderStatus, String period, String from, String to, String metric) {}
    public record Window(Instant from, Instant to) {}
    private record Scope(List<Long> boundaryRegions, List<Long> facilityRegions, List<Long> orderRegions,
                         boolean publicUser, boolean administrator, boolean technician, boolean acceptor) {}
    private record EventStats(long events, long affectedFacilities) {}
    private record RegionVersionKey(long regionId, Long boundaryVersionId) {}
    private record CountPair(long verified, long total) {}

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public Map<String,Object> map(AppUserPrincipal actor, MapFilter filter) {
        authorization.assertCurrentActor(actor);
        validateBox(filter);
        Window window = window(filter.from(), filter.to(), "30d");
        Scope scope = scope(actor, filter.regionId());
        List<Map<String,Object>> boundaries = queryBoundaries(scope.boundaryRegions(), filter);
        List<Map<String,Object>> facilities = queryFacilities(actor, scope, filter);
        List<Map<String,Object>> orders = queryWorkOrders(actor, scope, filter, window);
        List<Map<String,Object>> quality = scope.administrator()
            ? queryQualityIssues(scope.facilityRegions(), null) : List.of();

        Map<String,Object> summary = new LinkedHashMap<>();
        summary.put("boundaryCount", boundaries.size());
        summary.put("facilityCount", facilities.size());
        if (scope.administrator()) {
            summary.put("verifiedFacilityCount",
                facilities.stream().filter(x -> "VERIFIED".equals(x.get("verification"))).count());
            summary.put("unverifiedFacilityCount",
                facilities.stream().filter(x -> "UNVERIFIED".equals(x.get("verification"))).count());
            summary.put("openDataQualityIssueCount", quality.size());
        }
        summary.put("workOrderCount", orders.size());

        Map<String,Object> result = new LinkedHashMap<>();
        result.put("generatedAt", Instant.now().toString());
        result.put("roleCode", actor.roleCode().name());
        result.put("filters", filterMap(filter, window));
        result.put("boundaries", featureCollection(boundaries));
        result.put("facilities", featureCollection(facilities));
        result.put("workOrders", featureCollection(orders));
        result.put("dataQualityIssues", featureCollection(quality));
        result.put("summary", summary);
        result.put("basemap", Map.of("mode","LOCAL_VECTOR","externalTiles",false,
            "notice","地图仅绘制已发布的校园区域边界和业务空间要素；未配置边界时不会伪造校园底图。"));
        return result;
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public Map<String,Object> heatmap(AppUserPrincipal actor, HeatmapFilter filter) {
        authorization.assertCurrentActor(actor);
        if (actor.roleCode() != RoleCode.BUSINESS_ADMIN && actor.roleCode() != RoleCode.CAMPUS_USER)
            throw new RegionAuthorizationService.RegionAccessDeniedException("Regional heatmap is not available for this role.");
        String metric = metric(filter.metric());
        Window window = window(filter.from(), filter.to(), filter.period());
        double monthlyFactor = (double) Duration.ofDays(30).toNanos()
            / Duration.between(window.from(),window.to()).toNanos();
        Scope scope = scope(actor, filter.regionId());

        // Event geometry is selected by the boundary version effective during the event period.
        // Open-work-order counts remain a query-time snapshot and use the current boundary version.
        List<Map<String,Object>> regionRows = queryHeatRegions(scope.boundaryRegions(), scope.orderRegions(), window, metric);
        Map<RegionVersionKey,EventStats> events = queryEventStats(scope.orderRegions(), filter, window, scope.publicUser());
        Map<Long,Long> eventTotalsByRegion = new LinkedHashMap<>();
        events.forEach((key,value) -> eventTotalsByRegion.merge(key.regionId(),value.events(),Long::sum));
        Map<Long,Long> denominators = queryFacilityDenominators(scope.facilityRegions(), window.to(),
            filter.facilityCategoryId(), scope.publicUser());
        Map<Long,Long> openCounts = queryOpenCounts(scope.orderRegions(), filter, scope.publicUser());
        Map<Long,CountPair> coverage = scope.administrator()
            ? queryCoordinateCoverage(scope.facilityRegions(), filter.facilityCategoryId(), false)
            : Map.of();

        List<Map<String,Object>> distribution = queryFaultDistribution(scope.orderRegions(), filter, window, scope.publicUser());
        List<Map<String,Object>> trend = queryTrend(scope.orderRegions(), filter, window, scope.publicUser());

        List<Map<String,Object>> regions = new ArrayList<>();
        long totalEvents = 0;
        long totalOpenWorkOrders = 0;
        long totalRateEvents = 0;
        long totalFacilityDenominator = 0;
        Set<Long> denominatorRegions = new LinkedHashSet<>();
        Set<Long> suppressedRegions = new LinkedHashSet<>();
        Set<Long> suppressedEventRegions = new LinkedHashSet<>();
        Set<Long> suppressedOpenWorkOrderRegions = new LinkedHashSet<>();

        for (Map<String,Object> raw : regionRows) {
            long id = number(raw.get("id"));
            Object rawBoundaryVersionId = raw.get("boundaryVersionId");
            Long boundaryVersionId = rawBoundaryVersionId == null
                ? null : ((Number)rawBoundaryVersionId).longValue();
            boolean currentBoundaryVersion = Boolean.TRUE.equals(raw.get("currentBoundaryVersion"));
            EventStats event = events.getOrDefault(new RegionVersionKey(id,boundaryVersionId),new EventStats(0,0));
            long regionEventTotal = eventTotalsByRegion.getOrDefault(id,0L);
            // Do not disclose a zero for one boundary version when the same region has events
            // under another version; the version row is retained as NO_DATA instead.
            boolean emptyVersionWithinActiveRegion = scope.publicUser() && event.events()==0 && regionEventTotal>0;
            long denominator = denominators.getOrDefault(id,0L);
            long open = currentBoundaryVersion ? openCounts.getOrDefault(id,0L) : 0L;
            CountPair pair = currentBoundaryVersion
                ? coverage.getOrDefault(id,new CountPair(0,0)) : new CountPair(0,0);
            boolean canReadOrders = scope.orderRegions().contains(id);
            boolean canReadFacilities = scope.facilityRegions().contains(id);
            double rate = denominator == 0 ? 0d : event.events() * 100d / denominator;
            double coverageRate = pair.total() == 0 ? 0d : pair.verified() * 100d / pair.total();

            boolean suppressEvents = scope.publicUser()
                && (emptyVersionWithinActiveRegion ? false : event.events()<3);
            boolean suppressAffectedFacilities = scope.publicUser()
                && (emptyVersionWithinActiveRegion ? false : event.affectedFacilities()<3);
            boolean suppressOpenWorkOrders = currentBoundaryVersion && scope.publicUser()
                && (regionEventTotal<3 || open<3);
            boolean suppressed = "OPEN_WORK_ORDERS".equals(metric)
                ? currentBoundaryVersion && suppressOpenWorkOrders : suppressEvents;
            if (suppressed) suppressedRegions.add(id);
            if (suppressEvents) suppressedEventRegions.add(id);
            if (currentBoundaryVersion && suppressOpenWorkOrders) suppressedOpenWorkOrderRegions.add(id);

            if (canReadOrders && !suppressEvents && !emptyVersionWithinActiveRegion)
                totalEvents += event.events();
            if (canReadOrders && currentBoundaryVersion && !suppressOpenWorkOrders)
                totalOpenWorkOrders += open;
            if (canReadOrders && canReadFacilities && !suppressEvents && !emptyVersionWithinActiveRegion) {
                totalRateEvents += event.events();
                if (denominatorRegions.add(id)) totalFacilityDenominator += denominator;
            }

            Map<String,Object> item = new LinkedHashMap<>();
            item.put("regionId",id);
            item.put("regionCode",raw.get("regionCode"));
            item.put("regionName",raw.get("regionName"));
            item.put("boundaryVersionId",boundaryVersionId);
            item.put("boundaryVersion",raw.get("boundaryVersion"));
            item.put("boundaryEffectiveFrom",raw.get("boundaryEffectiveFrom"));
            item.put("currentBoundaryVersion",currentBoundaryVersion);
            item.put("geometry",parseGeometry(raw.get("geometry")));
            item.put("eventCount",suppressEvents || !canReadOrders || emptyVersionWithinActiveRegion
                ? null : event.events());
            item.put("affectedFacilityCount",suppressAffectedFacilities || !canReadOrders || emptyVersionWithinActiveRegion
                ? null : event.affectedFacilities());
            item.put("inServiceFacilityCount",canReadFacilities ? denominator : null);
            item.put("eventRatePer100Facilities",suppressEvents || !canReadOrders || !canReadFacilities
                || denominator==0 || emptyVersionWithinActiveRegion ? null : round(rate));
            item.put("monthlyPer100", item.get("eventRatePer100Facilities")==null ? null : round(rate * monthlyFactor));
            item.put("openWorkOrderCount",currentBoundaryVersion && !suppressOpenWorkOrders && canReadOrders ? open : null);
            if (scope.administrator()) {
                item.put("coordinateCoveragePercent",currentBoundaryVersion && canReadFacilities ? round(coverageRate) : null);
                item.put("coordinateVerifiedCount",currentBoundaryVersion && canReadFacilities ? pair.verified() : null);
                item.put("coordinateFacilityCount",currentBoundaryVersion && canReadFacilities ? pair.total() : null);
            }
            item.put("suppressed",suppressed);
            item.put("eventCountSuppressed",suppressEvents);
            item.put("affectedFacilityCountSuppressed",suppressAffectedFacilities);
            item.put("openWorkOrderCountSuppressed",currentBoundaryVersion && suppressOpenWorkOrders);
            item.put("suppressionLabel",suppressed ? "样本量较少" : null);
            Object value = switch (metric) {
                case "MONTHLY_PER_100" -> item.get("monthlyPer100");
                case "EVENT_RATE_PER_100" -> suppressEvents || !canReadOrders || !canReadFacilities
                    || denominator==0 || emptyVersionWithinActiveRegion ? null : round(rate);
                case "OPEN_WORK_ORDERS" -> !currentBoundaryVersion || suppressOpenWorkOrders || !canReadOrders
                    ? null : open;
                default -> suppressEvents || !canReadOrders || emptyVersionWithinActiveRegion ? null : event.events();
            };
            item.put("value",value);
            item.put("heatLevel",("OPEN_WORK_ORDERS".equals(metric) && !currentBoundaryVersion)
                || emptyVersionWithinActiveRegion ? "NO_DATA" : suppressed ? "SUPPRESSED" : heatLevel(metric,value));
            regions.add(item);
        }

        Map<String,Object> summary = new LinkedHashMap<>();
        long visibleCategoryEvents = distribution.stream()
            .mapToLong(row -> number(row.get("eventCount"))).sum();
        boolean suppressedCategoryBuckets = scope.publicUser() && visibleCategoryEvents < totalEvents;
        boolean suppressedTrendBuckets = scope.publicUser() &&
            trend.stream().anyMatch(row -> row.get("eventCount") == null);
        boolean suppressEventSummary = scope.publicUser() &&
            (!suppressedEventRegions.isEmpty() || suppressedCategoryBuckets || suppressedTrendBuckets);
        boolean suppressMetricSummary = scope.publicUser() && (!suppressedRegions.isEmpty() ||
            (!"OPEN_WORK_ORDERS".equals(metric) && suppressEventSummary));
        boolean suppressOpenSummary = scope.publicUser() && !suppressedOpenWorkOrderRegions.isEmpty();
        Object aggregateRate = suppressEventSummary || totalFacilityDenominator==0 ? null :
            round(totalRateEvents*100d/totalFacilityDenominator);
        Object metricValue = suppressMetricSummary ? null : switch(metric) {
            case "MONTHLY_PER_100" -> aggregateRate == null ? null :
                round(totalRateEvents*100d/totalFacilityDenominator * monthlyFactor);
            case "EVENT_RATE_PER_100" -> aggregateRate;
            case "OPEN_WORK_ORDERS" -> totalOpenWorkOrders;
            default -> totalEvents;
        };
        summary.put("totalEventCount",suppressEventSummary ? null : totalEvents);
        summary.put("totalOpenWorkOrderCount",suppressOpenSummary ? null : totalOpenWorkOrders);
        summary.put("aggregateEventRatePer100Facilities",aggregateRate);
        summary.put("totalMetricValue",metricValue);
        summary.put("metricLabel",metricLabel(metric));
        summary.put("suppressedRegionCount",suppressedRegions.size());
        summary.put("suppressedEventRegionCount",suppressedEventRegions.size());
        summary.put("suppressedOpenWorkOrderRegionCount",suppressedOpenWorkOrderRegions.size());
        if (scope.administrator()) {
            summary.put("coordinateCoveragePercent",aggregateCoverage(coverage));
        }
        summary.put("metric",metric);
        summary.put("unit",metricUnit(metric));

        Map<String,Object> result = new LinkedHashMap<>();
        result.put("generatedAt",Instant.now().toString());
        result.put("period",Map.of("from",window.from().toString(),"to",window.to().toString(),
            "semantics","[from,to)","timeZone",timeZone));
        result.put("metric",metric);
        result.put("thresholds",metricThresholds(metric));
        if((scope.administrator() || scope.publicUser()) && !scope.orderRegions().isEmpty()){
            var q=new StringBuilder("""
                SELECT public.ST_X(w.facility_point_snapshot) AS lng,public.ST_Y(w.facility_point_snapshot) AS lat,
                    count(*) AS weight
                FROM app.work_orders w WHERE w.region_id_snapshot IN (%s)
                AND w.coordinate_verification_snapshot='VERIFIED' AND w.facility_point_snapshot IS NOT NULL
                AND w.status<>'CANCELLED' AND app.business_time('order',w.id,w.created_at)>=? AND app.business_time('order',w.id,w.created_at)<?
                """.formatted(placeholders(scope.orderRegions())));
            List<Object> values=new ArrayList<>(scope.orderRegions());
            values.add(Timestamp.from(window.from()));values.add(Timestamp.from(window.to()));
            appendHeatFilters(q,values,filter);
            if("OPEN_WORK_ORDERS".equals(metric))q.append(" AND w.status NOT IN ('CLOSED','TERMINATED')");
            if(scope.administrator()){
                result.put("density",jdbc.queryForList(q+" GROUP BY 1,2",values.toArray()));
            } else {
                String source="SELECT w.region_id_snapshot AS region,w.facility_id AS facility,public.ST_Transform(w.facility_point_snapshot,32651) AS pt "
                    +q.substring(q.indexOf("FROM app.work_orders"));
                String grid="""
                    WITH points AS (%s), cells AS (
                        SELECT region,public.ST_SnapToGrid(pt,150) AS center,count(*) AS n
                        FROM points GROUP BY 1,2 HAVING count(*)>=3 AND count(DISTINCT facility)>=3
                    ), visible AS (
                        SELECT * FROM cells
                        UNION ALL
                        SELECT region,public.ST_SnapToGrid(public.ST_Centroid(public.ST_Collect(pt)),100),count(*)
                        FROM points WHERE region NOT IN (SELECT region FROM cells)
                        GROUP BY region HAVING count(*)>=3 AND count(DISTINCT facility)>=3
                    )
                    SELECT public.ST_X(public.ST_Transform(center,4326)) AS lng,
                        public.ST_Y(public.ST_Transform(center,4326)) AS lat,
                        CASE WHEN n>=12 THEN 10 WHEN n>=7 THEN 6 WHEN n>=5 THEN 3 ELSE 1 END AS weight
                    FROM visible
                    """.formatted(source);
                result.put("density",jdbc.queryForList(grid,values.toArray()));
            }
        }
        result.put("regions",regions);
        result.put("faultCategoryDistribution",distribution);
        result.put("trend",trend);
        result.put("summary",summary);
        result.put("notice",scope.publicUser()
            ? "公众视图按区域边界版本分组统计，并对事件、受影响设施、未结工单、故障类别和趋势时间桶分别执行小样本抑制；存在被抑制的数据时，不返回可用于反推隐藏数量的事件总量及单位设施故障率。"
            : "故障事件按工单创建时的区域与边界版本快照统计；跨边界版本的历史事件分别绘制，返修轮次不重复计为故障事件。未结工单和坐标有效率为当前快照。");
        return result;
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public List<Map<String,Object>> reportNearby(AppUserPrincipal actor,double longitude,double latitude) {
        authorization.assertCurrentActor(actor);
        if(actor.roleCode()!=RoleCode.CAMPUS_USER)throw new RegionAuthorizationService.RegionAccessDeniedException("Campus user required");
        return nearest(actor,longitude,latitude,1000,true);
    }

    @Transactional(readOnly=true)
    public List<Map<String,Object>> nearby(AppUserPrincipal actor,double longitude,double latitude,int radiusMeters) {
        return nearest(actor,longitude,latitude,radiusMeters,false);
    }
    private List<Map<String,Object>> nearest(AppUserPrincipal actor,double longitude,double latitude,int radiusMeters,boolean reporting) {

        authorization.assertCurrentActor(actor);
        if (!Double.isFinite(longitude) || longitude < -180 || longitude > 180
            || !Double.isFinite(latitude) || latitude < -90 || latitude > 90
            || radiusMeters < 100 || radiusMeters > 10000)
            throw new IllegalArgumentException("WGS84 coordinates or radius are invalid.");
        List<Long> regions;
        String extra = "";
        List<Object> extraArgs = new ArrayList<>();
        if(reporting){
            regions=scope(actor,null).facilityRegions();
            extra=" AND f.public_visible AND NOT EXISTS(SELECT 1 FROM app.regions ch WHERE ch.parent_id=f.region_id AND ch.status='ACTIVE')";
        } else if (actor.roleCode() == RoleCode.BUSINESS_ADMIN) {
            requireAdminGis(actor);
            regions = intersection(authorization.accessibleRegionIds(actor.id(),"GIS_READ"),
                authorization.accessibleRegionIds(actor.id(),"FACILITY_READ"));
        } else if (actor.roleCode() == RoleCode.TECHNICIAN) {
            regions = assignedRegions(actor.id(),true);
            extra = " AND EXISTS(SELECT 1 FROM app.work_orders w WHERE w.facility_id=f.id " +
                "AND w.current_technician_user_id=? AND w.status IN ('DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING'))";
            extraArgs.add(actor.id());
        } else {
            throw new RegionAuthorizationService.RegionAccessDeniedException("Nearby facility search is not available for this role.");
        }
        if (regions.isEmpty()) return List.of();
        String sql = """
            SELECT f.id,f.facility_no AS "facilityNo",f.name,f.location_text AS "locationText",
              f.region_id AS "regionId",r.region_name AS "regionName",fc.name AS "categoryName",
              public.ST_X(l.point) AS longitude,public.ST_Y(l.point) AS latitude,
              round(public.ST_Distance(l.point::public.geography,
                public.ST_SetSRID(public.ST_MakePoint(?,?),4326)::public.geography)::numeric,1) AS "distanceMeters"
            FROM app.facilities f
            JOIN app.regions r ON r.id=f.region_id
            JOIN app.facility_categories fc ON fc.id=f.category_id
            JOIN LATERAL (SELECT h.* FROM app.facility_location_history h
              WHERE h.facility_id=f.id ORDER BY h.recorded_at DESC,h.id DESC LIMIT 1) l ON TRUE
            JOIN LATERAL (SELECT b.id,b.boundary FROM app.region_boundary_versions b
              WHERE b.region_id=f.region_id AND b.effective_from<=CURRENT_TIMESTAMP ORDER BY b.effective_from DESC,b.version DESC LIMIT 1) rb ON TRUE
            JOIN LATERAL (SELECT b.id,b.boundary FROM app.region_boundary_versions b
              JOIN app.regions root ON root.id=b.region_id AND root.parent_id IS NULL
              WHERE b.effective_from<=CURRENT_TIMESTAMP
              ORDER BY b.effective_from DESC,b.version DESC LIMIT 1) cb ON TRUE
            WHERE f.status='ACTIVE' AND l.verification='VERIFIED'
              AND l.region_boundary_id=rb.id AND l.campus_boundary_id=cb.id
              AND public.ST_Contains(rb.boundary,l.point) AND public.ST_Contains(cb.boundary,l.point)
              AND f.region_id IN (%s)
              AND public.ST_DWithin(l.point::public.geography,
                public.ST_SetSRID(public.ST_MakePoint(?,?),4326)::public.geography,?)
            """.formatted(placeholders(regions));
        List<Object> parameters = new ArrayList<>();
        parameters.add(longitude); parameters.add(latitude);
        parameters.addAll(regions);
        parameters.add(longitude); parameters.add(latitude); parameters.add(radiusMeters);
        parameters.addAll(extraArgs);
        if(reporting){
            sql=sql.replace("public.ST_Distance(l.point::public.geography,", "public.ST_Distance(public.ST_Transform(l.point,32651),")
                .replace("public.ST_SetSRID(public.ST_MakePoint(?,?),4326)::public.geography)::numeric,1)", "public.ST_Transform(public.ST_SetSRID(public.ST_MakePoint(?,?),4326),32651))::numeric,1)");
        }
        parameters.add(reporting?5:100);
        return jdbc.queryForList(sql + extra + " ORDER BY \"distanceMeters\",f.id LIMIT ?", parameters.toArray());
    }

    @Transactional(readOnly = true, isolation = Isolation.REPEATABLE_READ)
    public List<Map<String,Object>> dataQuality(AppUserPrincipal actor, Long regionId) {
        authorization.assertCurrentActor(actor);
        requireAdminGis(actor);
        List<Long> regions = intersection(authorization.accessibleRegionIds(actor.id(),"GIS_READ"),
            authorization.accessibleRegionIds(actor.id(),"FACILITY_READ"));
        regions = narrow(regions,regionId);
        if (regions.isEmpty()) return List.of();
        return queryQualityIssues(regions, null);
    }

    private Scope scope(AppUserPrincipal actor, Long regionFilter) {
        if (actor.roleCode() == RoleCode.BUSINESS_ADMIN) {
            requireAdminGis(actor);
            List<Long> gis = authorization.accessibleRegionIds(actor.id(),"GIS_READ");
            List<Long> boundaries = intersection(gis,authorization.accessibleRegionIds(actor.id(),"REGION_READ"));
            List<Long> facilities = intersection(gis,authorization.accessibleRegionIds(actor.id(),"FACILITY_READ"));
            List<Long> orders = intersection(gis,authorization.accessibleRegionIds(actor.id(),"WORK_ORDER_READ_SCOPED"));
            if (regionFilter!=null && !boundaries.contains(regionFilter)
                && !facilities.contains(regionFilter) && !orders.contains(regionFilter))
                throw new RegionAuthorizationService.RegionScopeDeniedException();
            return new Scope(narrowAvailable(boundaries,regionFilter),narrowAvailable(facilities,regionFilter),
                narrowAvailable(orders,regionFilter),false,true,false,false);
        }
        if (actor.roleCode() == RoleCode.CAMPUS_USER) {
            List<Long> active = jdbc.queryForList(
                "SELECT DISTINCT region_id FROM app.active_region_ancestry ORDER BY region_id",Long.class);
            return new Scope(narrow(active,regionFilter),narrow(active,regionFilter),narrow(active,regionFilter),
                true,false,false,false);
        }
        if (actor.roleCode() == RoleCode.TECHNICIAN) {
            List<Long> assigned = assignedRegions(actor.id(),true);
            return new Scope(narrow(assigned,regionFilter),narrow(assigned,regionFilter),narrow(assigned,regionFilter),
                false,false,true,false);
        }
        if (actor.roleCode() == RoleCode.ACCEPTOR) {
            List<Long> assigned = assignedRegions(actor.id(),false);
            return new Scope(narrow(assigned,regionFilter),narrow(assigned,regionFilter),narrow(assigned,regionFilter),
                false,false,false,true);
        }
        throw new RegionAuthorizationService.RegionAccessDeniedException("GIS access is not available for this role.");
    }

    private void requireAdminGis(AppUserPrincipal actor) {
        if (actor.roleCode()!=RoleCode.BUSINESS_ADMIN || !authorization.hasPermission(actor.id(),"GIS_READ"))
            throw new RegionAuthorizationService.RegionAccessDeniedException("GIS permission required.");
    }

    private List<Long> assignedRegions(long userId, boolean technician) {
        String sql;
        if (technician) {
            sql = """
                SELECT DISTINCT w.region_id_snapshot FROM app.work_orders w
                WHERE w.current_technician_user_id=? AND w.status IN
                  ('DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING')
                ORDER BY w.region_id_snapshot
                """;
        } else {
            sql = """
                SELECT DISTINCT w.region_id_snapshot FROM app.work_orders w
                JOIN app.work_order_acceptance_current c ON c.work_order_id=w.id AND c.status='ACTIVE'
                JOIN app.work_order_acceptance_assignments a ON a.id=c.assignment_id AND a.acceptor_user_id=?
                WHERE w.status='PENDING_ACCEPTANCE'
                ORDER BY w.region_id_snapshot
                """;
        }
        return jdbc.queryForList(sql,Long.class,userId);
    }

    private List<Long> narrow(List<Long> base, Long regionId) {
        if (regionId==null) return base;
        if (base.isEmpty() || !base.contains(regionId))
            throw new RegionAuthorizationService.RegionScopeDeniedException();
        List<Object> parameters = combine(regionId,base);
        return jdbc.queryForList(
            "SELECT a.region_id FROM app.active_region_ancestry a WHERE a.ancestor_id=? AND a.region_id IN ("+
                placeholders(base)+") ORDER BY a.region_id",Long.class,parameters.toArray());
    }

    private List<Long> narrowAvailable(List<Long> base,Long regionId) {
        if (regionId==null || base.contains(regionId)) return narrow(base,regionId);
        return List.of();
    }

    private List<Long> intersection(List<Long> left,List<Long> right) {
        Set<Long> selected = new LinkedHashSet<>(left);
        selected.retainAll(new LinkedHashSet<>(right));
        return selected.stream().sorted().toList();
    }

    private List<Map<String,Object>> queryBoundaries(List<Long> regions,MapFilter filter) {
        if (regions.isEmpty()) return List.of();
        String sql = """
            SELECT r.id,r.region_code AS "regionCode",r.region_name AS "regionName",
              r.parent_id AS "parentId",b.version AS "boundaryVersion",
              b.effective_from AS "effectiveFrom",public.ST_AsGeoJSON(b.boundary) AS geometry
            FROM app.regions r
            JOIN LATERAL (SELECT x.* FROM app.region_boundary_versions x
              WHERE x.region_id=r.id AND x.effective_from<=CURRENT_TIMESTAMP
              ORDER BY x.effective_from DESC,x.version DESC LIMIT 1) b ON TRUE
            WHERE r.status='ACTIVE' AND r.id IN (%s)
            """.formatted(placeholders(regions));
        List<Object> args = new ArrayList<>(regions);
        sql = appendBox(sql,args,"b.boundary",filter);
        return jdbc.queryForList(sql+" ORDER BY r.id",args.toArray());
    }

    private List<Map<String,Object>> queryFacilities(AppUserPrincipal actor,Scope scope,MapFilter filter) {
        if (scope.facilityRegions().isEmpty()) return List.of();
        String verified = "(l.verification='VERIFIED' AND l.region_boundary_id=rb.id " +
            "AND l.campus_boundary_id=cb.id AND public.ST_Contains(rb.boundary,l.point) " +
            "AND public.ST_Contains(cb.boundary,l.point))";
        boolean hideUnverifiedCoordinates = scope.publicUser() || scope.technician() || scope.acceptor();
        String geometry = hideUnverifiedCoordinates
            ? "CASE WHEN " + verified + " THEN l.point END"
            : "l.point";
        String verificationProjection = scope.administrator()
            ? "CASE WHEN l.point IS NULL THEN 'MISSING' WHEN " + verified +
                " THEN 'VERIFIED' ELSE 'UNVERIFIED' END AS verification,"
            : "";
        String sql = "SELECT f.id,f.facility_no AS \"facilityNo\",f.name,fc.name AS \"categoryName\"," +
            "r.id AS \"regionId\",r.region_name AS \"regionName\",f.location_text AS \"locationText\"," +
            "f.status," + verificationProjection +
            "public.ST_AsGeoJSON(" + geometry + ") AS geometry " +
            "FROM app.facilities f " +
            "JOIN app.regions r ON r.id=f.region_id " +
            "JOIN app.facility_categories fc ON fc.id=f.category_id " +
            "LEFT JOIN LATERAL (SELECT h.* FROM app.facility_location_history h " +
            "WHERE h.facility_id=f.id ORDER BY h.recorded_at DESC,h.id DESC LIMIT 1) l ON TRUE " +
            "LEFT JOIN LATERAL (SELECT b.id,b.boundary FROM app.region_boundary_versions b " +
            "WHERE b.region_id=f.region_id AND b.effective_from<=CURRENT_TIMESTAMP ORDER BY b.effective_from DESC,b.version DESC LIMIT 1) rb ON TRUE " +
            "LEFT JOIN LATERAL (SELECT b.id,b.boundary FROM app.region_boundary_versions b " +
            "JOIN app.regions root ON root.id=b.region_id AND root.parent_id IS NULL " +
            "WHERE b.effective_from<=CURRENT_TIMESTAMP ORDER BY b.effective_from DESC,b.version DESC LIMIT 1) cb ON TRUE " +
            "WHERE f.region_id IN (" + placeholders(scope.facilityRegions()) + ")";
        StringBuilder query = new StringBuilder(sql);
        List<Object> args = new ArrayList<>(scope.facilityRegions());
        if (scope.publicUser()) query.append(" AND f.public_visible=TRUE AND f.status='ACTIVE'");
        if (filter.facilityStatus()!=null && !filter.facilityStatus().isBlank()) {
            if (!scope.administrator() || !List.of("ACTIVE","DISABLED","RETIRED").contains(filter.facilityStatus()))
                throw new IllegalArgumentException("Invalid facility status filter.");
            query.append(" AND f.status=?"); args.add(filter.facilityStatus());
        }
        if (filter.facilityCategoryId()!=null) { query.append(" AND f.category_id=?"); args.add(filter.facilityCategoryId()); }
        if (scope.technician()) {
            query.append(" AND EXISTS(SELECT 1 FROM app.work_orders w WHERE w.facility_id=f.id AND w.current_technician_user_id=? " +
                "AND w.status IN ('DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING'))");
            args.add(actor.id());
        }
        if (scope.acceptor()) {
            query.append(" AND EXISTS(SELECT 1 FROM app.work_orders w JOIN app.work_order_acceptance_current c " +
                "ON c.work_order_id=w.id AND c.status='ACTIVE' JOIN app.work_order_acceptance_assignments a " +
                "ON a.id=c.assignment_id AND a.acceptor_user_id=? WHERE w.facility_id=f.id AND w.status='PENDING_ACCEPTANCE')");
            args.add(actor.id());
        }
        query = new StringBuilder(appendBox(query.toString(),args,geometry,filter));
        return jdbc.queryForList(query+" ORDER BY f.id LIMIT 1000",args.toArray());
    }

    private List<Map<String,Object>> queryWorkOrders(AppUserPrincipal actor,Scope scope,MapFilter filter,Window window) {
        if (scope.orderRegions().isEmpty()) return List.of();
        String verificationProjection = scope.administrator()
            ? ",w.coordinate_verification_snapshot AS verification" : "";
        StringBuilder sql = new StringBuilder("""
            SELECT w.id,w.work_order_no AS "workOrderNo",w.facility_id AS "facilityId",
              w.facility_no_snapshot AS "facilityNo",w.facility_name_snapshot AS "facilityName",
              w.region_id_snapshot AS "regionId",w.priority,w.status,app.business_time('order',w.id,w.created_at) AS "createdAt",
              fc.name AS "faultCategoryName"%s,
              public.ST_AsGeoJSON(CASE WHEN w.coordinate_verification_snapshot='VERIFIED' OR ? THEN
                w.facility_point_snapshot END) AS geometry
            FROM app.work_orders w
            JOIN app.fault_category_versions fc ON fc.id=w.global_category_version_id
            WHERE w.region_id_snapshot IN (%s) AND app.business_time('order',w.id,w.created_at)>=? AND app.business_time('order',w.id,w.created_at)<?
            """.formatted(verificationProjection, placeholders(scope.orderRegions())));
        List<Object> args = new ArrayList<>();
        args.add(scope.administrator());
        args.addAll(scope.orderRegions());
        args.add(Timestamp.from(window.from())); args.add(Timestamp.from(window.to()));
        if (filter.workOrderStatus()!=null && !filter.workOrderStatus().isBlank()) {
            validateOrderStatus(filter.workOrderStatus());
            sql.append(" AND w.status=?"); args.add(filter.workOrderStatus());
        } else {
            sql.append(" AND w.status IN ('PENDING_DISPATCH','DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING')");
        }
        if (filter.facilityCategoryId()!=null) { sql.append(" AND w.facility_category_id=?"); args.add(filter.facilityCategoryId()); }
        if (filter.faultCategoryId()!=null) { sql.append(" AND w.fault_category_id=?"); args.add(filter.faultCategoryId()); }
        if (scope.publicUser()) {
            sql.append("""
                AND EXISTS (SELECT 1 FROM app.work_order_report_links link
                    JOIN app.fault_reports report ON report.id=link.report_id
                    WHERE link.work_order_id=w.id AND link.status='ACTIVE' AND report.reporter_user_id=?)
                """);
            args.add(actor.id());
        }
        if (scope.technician()) {
            sql.append(" AND w.current_technician_user_id=? AND w.status IN " +
                "('DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING')");
            args.add(actor.id());
        }
        if (scope.acceptor()) {
            sql.append(" AND w.status='PENDING_ACCEPTANCE' AND EXISTS(SELECT 1 FROM app.work_order_acceptance_current c " +
                "JOIN app.work_order_acceptance_assignments a ON a.id=c.assignment_id " +
                "WHERE c.work_order_id=w.id AND c.status='ACTIVE' AND a.acceptor_user_id=?)");
            args.add(actor.id());
        }
        String spatialColumn = scope.administrator() ? "w.facility_point_snapshot" :
            "CASE WHEN w.coordinate_verification_snapshot='VERIFIED' THEN w.facility_point_snapshot END";
        sql = new StringBuilder(appendBox(sql.toString(),args,spatialColumn,filter));
        return jdbc.queryForList(sql+" ORDER BY app.business_time('order',w.id,w.created_at) DESC,w.id DESC LIMIT 1000",args.toArray());
    }

    private List<Map<String,Object>> queryQualityIssues(List<Long> regions,Long regionFilter) {
        if (regions.isEmpty()) return List.of();
        String sql = """
            SELECT q.id,q.facility_id AS "facilityId",f.facility_no AS "facilityNo",f.name AS "facilityName",
              q.region_id AS "regionId",r.region_name AS "regionName",q.location_history_id AS "locationHistoryId",
              q.issue_code AS "issueCode",q.severity,q.details::text AS details,q.detected_at AS "detectedAt",
              public.ST_AsGeoJSON(l.point) AS geometry
            FROM app.gis_data_quality_issues q
            JOIN app.facilities f ON f.id=q.facility_id
            JOIN app.regions r ON r.id=q.region_id
            LEFT JOIN app.facility_location_history l ON l.id=q.location_history_id
            WHERE q.status='OPEN' AND q.region_id IN (%s)
            """.formatted(placeholders(regions));
        List<Object> args = new ArrayList<>(regions);
        if (regionFilter!=null) { sql += " AND EXISTS(SELECT 1 FROM app.active_region_ancestry a WHERE a.region_id=q.region_id AND a.ancestor_id=?)"; args.add(regionFilter); }
        return jdbc.queryForList(sql+" ORDER BY q.detected_at DESC,q.id DESC LIMIT 200",args.toArray());
    }

    private List<Map<String,Object>> queryHeatRegions(List<Long> regions,List<Long> orderRegions,
        Window window,String metric) {
        if (regions.isEmpty()) return List.of();
        String sql = """
            WITH consolidated AS (
              SELECT b.region_id, max(b.id) FILTER(WHERE b.version=1) AS id,
                     public.ST_Union(b.boundary) AS boundary, min(b.effective_from) AS effective_from
              FROM app.region_boundary_versions b JOIN app.regions r ON r.id=b.region_id
              WHERE r.region_code IN ('D8_USST','D8_SOUTH') AND b.version IN (1,2)
                AND b.effective_from<=CURRENT_TIMESTAMP
              GROUP BY b.region_id HAVING count(*)=2
            ), boundaries AS (
              SELECT b.id,b.region_id,b.version,b.boundary,b.effective_from
              FROM app.region_boundary_versions b LEFT JOIN consolidated c ON c.region_id=b.region_id
              WHERE c.id IS NULL OR b.version NOT IN (1,2)
              UNION ALL SELECT id,region_id,1,boundary,effective_from FROM consolidated
            ), versioned AS (
              SELECT b.*,
                LEAD(b.effective_from) OVER(PARTITION BY b.region_id ORDER BY b.effective_from,b.version) AS effective_to
              FROM boundaries b WHERE b.region_id IN (%s)
            ),
            current_versions AS (
              SELECT DISTINCT ON(region_id) id,region_id
              FROM boundaries
              WHERE region_id IN (%s) AND effective_from<=CURRENT_TIMESTAMP
              ORDER BY region_id,effective_from DESC,version DESC
            )
            SELECT r.id,r.region_code AS "regionCode",r.region_name AS "regionName",
              v.id AS "boundaryVersionId",v.version AS "boundaryVersion",
              v.effective_from AS "boundaryEffectiveFrom",
              public.ST_AsGeoJSON(v.boundary) AS geometry,
              (v.id IS NOT DISTINCT FROM cv.id) AS "currentBoundaryVersion"
            FROM app.regions r
            LEFT JOIN current_versions cv ON cv.region_id=r.id
            LEFT JOIN versioned v ON v.region_id=r.id AND (
              (?='OPEN_WORK_ORDERS' AND v.id IS NOT DISTINCT FROM cv.id)
              OR (?<>'OPEN_WORK_ORDERS' AND (v.id IS NOT DISTINCT FROM cv.id OR
                (v.effective_from<? AND (v.effective_to IS NULL OR v.effective_to>?)) OR
                v.id IN (SELECT DISTINCT w.region_boundary_version_id FROM app.work_orders w
                  WHERE w.region_id_snapshot=r.id AND w.region_boundary_version_id IS NOT NULL
                    AND app.business_time('order',w.id,w.created_at)>=? AND app.business_time('order',w.id,w.created_at)<? AND w.status<>'CANCELLED')))
            )
            WHERE r.id IN (%s) AND r.status='ACTIVE'
              AND NOT EXISTS(SELECT 1 FROM app.regions c WHERE c.parent_id=r.id AND c.status='ACTIVE')
            ORDER BY r.id,v.effective_from,v.version
            """.formatted(placeholders(regions),placeholders(regions),placeholders(regions));
        List<Object> args = new ArrayList<>();
        args.addAll(regions);
        args.addAll(regions);
        args.add(metric);
        args.add(metric);
        args.add(Timestamp.from(window.to()));
        args.add(Timestamp.from(window.from()));
        args.add(Timestamp.from(window.from()));
        args.add(Timestamp.from(window.to()));
        args.addAll(regions);
        List<Map<String,Object>> rows = jdbc.queryForList(sql,args.toArray());
        if (orderRegions.isEmpty()) return rows;

        String unversionedSql = """
            SELECT DISTINCT r.id,r.region_code AS "regionCode",r.region_name AS "regionName",
              NULL::bigint AS "boundaryVersionId",NULL::bigint AS "boundaryVersion",
              NULL::timestamptz AS "boundaryEffectiveFrom",NULL::text AS geometry,
              FALSE AS "currentBoundaryVersion"
            FROM app.regions r
            JOIN app.work_orders w ON w.region_id_snapshot=r.id
            WHERE r.id IN (%s) AND r.status='ACTIVE'
              AND app.business_time('order',w.id,w.created_at)>=? AND app.business_time('order',w.id,w.created_at)<? AND w.status<>'CANCELLED'
              AND w.region_boundary_version_id IS NULL
            """.formatted(placeholders(orderRegions));
        List<Object> unversionedArgs = new ArrayList<>(orderRegions);
        unversionedArgs.add(Timestamp.from(window.from()));
        unversionedArgs.add(Timestamp.from(window.to()));
        Set<RegionVersionKey> existing = new LinkedHashSet<>();
        for (Map<String,Object> row : rows) {
            Object rawVersionId = row.get("boundaryVersionId");
            Long versionId = rawVersionId == null ? null : ((Number)rawVersionId).longValue();
            existing.add(new RegionVersionKey(number(row.get("id")),versionId));
        }
        for (Map<String,Object> row : jdbc.queryForList(unversionedSql,unversionedArgs.toArray())) {
            RegionVersionKey key = new RegionVersionKey(number(row.get("id")),null);
            if (existing.add(key)) rows.add(row);
        }
        return rows;
    }

    private Map<RegionVersionKey,EventStats> queryEventStats(List<Long> regions,HeatmapFilter filter,Window window,boolean publicView) {
        if (regions.isEmpty()) return Map.of();
        StringBuilder sql = new StringBuilder("""
            SELECT w.region_id_snapshot AS "regionId",coalesce(first_boundary.id,w.region_boundary_version_id) AS "boundaryVersionId",
              COUNT(DISTINCT w.id) AS events,COUNT(DISTINCT w.facility_id) AS "affectedFacilities"
            FROM app.work_orders w
            JOIN app.facilities f ON f.id=w.facility_id
            LEFT JOIN app.region_boundary_versions second_boundary ON second_boundary.id=w.region_boundary_version_id
              AND second_boundary.version=2 AND second_boundary.effective_from<=CURRENT_TIMESTAMP
            LEFT JOIN app.region_boundary_versions first_boundary ON first_boundary.region_id=second_boundary.region_id
              AND first_boundary.version=1 AND first_boundary.region_id IN
                (SELECT id FROM app.regions WHERE region_code IN ('D8_USST','D8_SOUTH'))
            WHERE w.region_id_snapshot IN (%s) AND app.business_time('order',w.id,w.created_at)>=? AND app.business_time('order',w.id,w.created_at)<?
              AND w.status<>'CANCELLED'
            """.formatted(placeholders(regions)));
        List<Object> args = new ArrayList<>(regions);
        args.add(Timestamp.from(window.from()));
        args.add(Timestamp.from(window.to()));
        if (publicView) sql.append(" AND f.public_visible=TRUE");
        appendHeatFilters(sql,args,filter);
        sql.append(" GROUP BY w.region_id_snapshot,coalesce(first_boundary.id,w.region_boundary_version_id)");
        Map<RegionVersionKey,EventStats> result = new LinkedHashMap<>();
        jdbc.query(sql.toString(),rs -> {
            while (rs.next()) {
                Object rawVersionId = rs.getObject("boundaryVersionId");
                Long boundaryVersionId = rawVersionId == null ? null : ((Number)rawVersionId).longValue();
                result.put(new RegionVersionKey(rs.getLong("regionId"),boundaryVersionId),
                    new EventStats(rs.getLong("events"),rs.getLong("affectedFacilities")));
            }
            return null;
        },args.toArray());
        return result;
    }

    private Map<Long,Long> queryFacilityDenominators(List<Long> regions,Instant end,Long categoryId,boolean publicView) {
        if (regions.isEmpty()) return Map.of();
        String sql = """
            SELECT (COALESCE(h.snapshot->>'regionId',f.region_id::text))::bigint AS "regionId",COUNT(*) AS total
            FROM app.facilities f
            LEFT JOIN LATERAL (SELECT x.snapshot FROM app.facility_history x
              WHERE x.facility_id=f.id AND x.recorded_at<? ORDER BY x.version DESC LIMIT 1) h ON TRUE
            WHERE f.created_at<? AND COALESCE(h.snapshot->>'status',f.status)='ACTIVE'
              AND (COALESCE(h.snapshot->>'regionId',f.region_id::text))::bigint IN (%s)
            """.formatted(placeholders(regions));
        List<Object> args = new ArrayList<>();
        args.add(Timestamp.from(end)); args.add(Timestamp.from(end)); args.addAll(regions);
        if (categoryId!=null) {
            sql += " AND (COALESCE(h.snapshot->>'categoryId',f.category_id::text))::bigint=?";
            args.add(categoryId);
        }
        if (publicView) sql += " AND COALESCE(h.snapshot->>'publicVisible',f.public_visible::text)='true'";
        sql += " GROUP BY (COALESCE(h.snapshot->>'regionId',f.region_id::text))::bigint";
        return longMap(sql,args);
    }

    private Map<Long,Long> queryOpenCounts(List<Long> regions,HeatmapFilter filter,boolean publicView) {
        if (regions.isEmpty()) return Map.of();
        StringBuilder sql = new StringBuilder("""
            SELECT w.region_id_snapshot AS "regionId",COUNT(*) AS total
            FROM app.work_orders w
            JOIN app.facilities f ON f.id=w.facility_id
            WHERE w.region_id_snapshot IN (%s)
              AND w.status IN ('PENDING_DISPATCH','DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING')
            """.formatted(placeholders(regions)));
        List<Object> args = new ArrayList<>(regions);
        if (publicView) sql.append(" AND f.public_visible=TRUE");
        if (filter.facilityCategoryId()!=null) { sql.append(" AND w.facility_category_id=?"); args.add(filter.facilityCategoryId()); }
        if (filter.faultCategoryId()!=null) { sql.append(" AND w.fault_category_id=?"); args.add(filter.faultCategoryId()); }
        if (filter.workOrderStatus()!=null && !filter.workOrderStatus().isBlank()) {
            validateOrderStatus(filter.workOrderStatus());
            sql.append(" AND w.status=?"); args.add(filter.workOrderStatus());
        }
        sql.append(" GROUP BY w.region_id_snapshot");
        return longMap(sql.toString(),args);
    }

    private Map<Long,CountPair> queryCoordinateCoverage(List<Long> regions,Long categoryId,boolean publicView) {
        if (regions.isEmpty()) return Map.of();
        String verified = "(l.point IS NOT NULL AND l.verification='VERIFIED' " +
            "AND l.region_boundary_id=rb.id AND l.campus_boundary_id=cb.id " +
            "AND public.ST_Contains(rb.boundary,l.point) AND public.ST_Contains(cb.boundary,l.point))";
        String sql = "SELECT f.region_id AS \"regionId\", COUNT(*) FILTER (WHERE " + verified +
            ") AS verified, COUNT(*) AS total " +
            "FROM app.facilities f " +
            "LEFT JOIN LATERAL (SELECT h.* FROM app.facility_location_history h " +
            "WHERE h.facility_id=f.id ORDER BY h.recorded_at DESC,h.id DESC LIMIT 1) l ON TRUE " +
            "LEFT JOIN LATERAL (SELECT b.id,b.boundary FROM app.region_boundary_versions b " +
            "WHERE b.region_id=f.region_id AND b.effective_from<=CURRENT_TIMESTAMP ORDER BY b.effective_from DESC,b.version DESC LIMIT 1) rb ON TRUE " +
            "LEFT JOIN LATERAL (SELECT b.id,b.boundary FROM app.region_boundary_versions b " +
            "JOIN app.regions root ON root.id=b.region_id AND root.parent_id IS NULL " +
            "WHERE b.effective_from<=CURRENT_TIMESTAMP ORDER BY b.effective_from DESC,b.version DESC LIMIT 1) cb ON TRUE " +
            "WHERE f.status='ACTIVE' AND f.region_id IN ("+placeholders(regions)+")";
        List<Object> args = new ArrayList<>(regions);
        if (categoryId!=null) { sql += " AND f.category_id=?"; args.add(categoryId); }
        if (publicView) sql += " AND f.public_visible=TRUE";
        sql += " GROUP BY f.region_id";
        Map<Long,CountPair> result = new LinkedHashMap<>();
        jdbc.query(sql,rs -> {
            while(rs.next()) result.put(rs.getLong("regionId"),new CountPair(rs.getLong("verified"),rs.getLong("total")));
            return null;
        },args.toArray());
        return result;
    }

    private List<Map<String,Object>> queryFaultDistribution(List<Long> regions,HeatmapFilter filter,Window window,boolean publicView) {
        if (regions.isEmpty()) return List.of();
        StringBuilder sql = new StringBuilder("""
            SELECT fc.name AS "categoryName",COUNT(DISTINCT w.id) AS "eventCount"
            FROM app.work_orders w
            JOIN app.facilities f ON f.id=w.facility_id
            JOIN app.fault_category_versions fc ON fc.id=w.global_category_version_id
            WHERE w.region_id_snapshot IN (%s) AND app.business_time('order',w.id,w.created_at)>=? AND app.business_time('order',w.id,w.created_at)<?
              AND w.status<>'CANCELLED'
            """.formatted(placeholders(regions)));
        List<Object> args = new ArrayList<>(regions);
        args.add(Timestamp.from(window.from())); args.add(Timestamp.from(window.to()));
        if (publicView) sql.append(" AND f.public_visible=TRUE");
        appendHeatFilters(sql,args,filter);
        sql.append(" GROUP BY fc.name ORDER BY \"eventCount\" DESC,fc.name");
        List<Map<String,Object>> rows = jdbc.queryForList(sql.toString(),args.toArray());
        if (!publicView) return rows;
        return rows.stream().filter(r -> number(r.get("eventCount"))>=3).toList();
    }

    private List<Map<String,Object>> queryTrend(List<Long> regions,HeatmapFilter filter,Window window,boolean publicView) {
        if (regions.isEmpty()) return List.of();
        StringBuilder sql = new StringBuilder("""
            SELECT date_trunc('day',app.business_time('order',w.id,w.created_at) AT TIME ZONE ?) AS bucket,
              COUNT(DISTINCT w.id) AS "eventCount"
            FROM app.work_orders w
            JOIN app.facilities f ON f.id=w.facility_id
            WHERE w.region_id_snapshot IN (%s) AND app.business_time('order',w.id,w.created_at)>=? AND app.business_time('order',w.id,w.created_at)<?
              AND w.status<>'CANCELLED'
            """.formatted(placeholders(regions)));
        List<Object> args = new ArrayList<>();
        args.add(timeZone); args.addAll(regions);
        args.add(Timestamp.from(window.from())); args.add(Timestamp.from(window.to()));
        if (publicView) sql.append(" AND f.public_visible=TRUE");
        appendHeatFilters(sql,args,filter);
        sql.append(" GROUP BY bucket ORDER BY bucket");
        List<Map<String,Object>> rows = jdbc.queryForList(sql.toString(),args.toArray());
        if (!publicView) return rows;
        return rows.stream().map(r -> {
            Map<String,Object> item = new LinkedHashMap<>(r);
            if (number(item.get("eventCount"))<3) item.put("eventCount",null);
            return item;
        }).toList();
    }

    private void appendHeatFilters(StringBuilder sql,List<Object> args,HeatmapFilter filter) {
        if (filter.facilityCategoryId()!=null) { sql.append(" AND w.facility_category_id=?"); args.add(filter.facilityCategoryId()); }
        if (filter.faultCategoryId()!=null) { sql.append(" AND w.fault_category_id=?"); args.add(filter.faultCategoryId()); }
        if (filter.workOrderStatus()!=null && !filter.workOrderStatus().isBlank()) {
            validateOrderStatus(filter.workOrderStatus());
            sql.append(" AND w.status=?"); args.add(filter.workOrderStatus());
        }
    }

    private void validateOrderStatus(String status) {
        if (!List.of("PENDING_DISPATCH","DISPATCHED","IN_PROGRESS","PENDING_ACCEPTANCE","REWORKING",
            "CLOSED","CANCELLED","TERMINATED").contains(status))
            throw new IllegalArgumentException("Invalid work-order status.");
    }

    private Map<Long,Long> longMap(String sql,List<Object> args) {
        Map<Long,Long> result = new LinkedHashMap<>();
        jdbc.query(sql,rs -> {
            while(rs.next()) result.put(rs.getLong("regionId"),rs.getLong("total"));
            return null;
        },args.toArray());
        return result;
    }

    private double aggregateCoverage(Map<Long,CountPair> coverage) {
        long verified=coverage.values().stream().mapToLong(CountPair::verified).sum();
        long total=coverage.values().stream().mapToLong(CountPair::total).sum();
        return total==0?0d:round(verified*100d/total);
    }

    private String metric(String value) {
        String metric = value==null||value.isBlank()?"MONTHLY_PER_100":value.trim().toUpperCase();
        if (!List.of("MONTHLY_PER_100","EVENT_COUNT","EVENT_RATE_PER_100","OPEN_WORK_ORDERS").contains(metric))
            throw new IllegalArgumentException("Invalid GIS heatmap metric.");
        return metric;
    }

    private List<? extends Number> metricThresholds(String metric) {
        if ("MONTHLY_PER_100".equals(metric)) return MONTHLY;
        return "EVENT_RATE_PER_100".equals(metric)?RATE_THRESHOLDS:EVENT_THRESHOLDS;
    }
    private String metricLabel(String metric) {
        return switch(metric) {
            case "EVENT_RATE_PER_100" -> "每百台故障次数";
            case "MONTHLY_PER_100" -> "月均每百台故障次数";
            case "OPEN_WORK_ORDERS" -> "当前未完成工单";
            default -> "故障事件总量";
        };
    }
    private String metricUnit(String metric) {
        return switch(metric) {
            case "EVENT_RATE_PER_100" -> "起/100 台在用设施";
            case "MONTHLY_PER_100" -> "次/百台·30天";
            case "OPEN_WORK_ORDERS" -> "张工单";
            default -> "起故障事件";
        };
    }
    private String heatLevel(String metric,Object raw) {
        if(raw==null)return "NO_DATA";
        double value=((Number)raw).doubleValue();
        List<? extends Number> thresholds=metricThresholds(metric);
        int level=0;
        for(Number threshold:thresholds) if(value>=threshold.doubleValue()) level++;
        return switch(level) { case 0 -> "LOW"; case 1 -> "GUARDED"; case 2 -> "ELEVATED"; case 3 -> "HIGH"; default -> "CRITICAL"; };
    }

    private Window window(String from,String to,String period) {
        Instant end=Instant.now(),start;
        if ((from==null||from.isBlank()) != (to==null||to.isBlank()))
            throw new IllegalArgumentException("Both from and to are required for a custom period.");
        try {
            if (from!=null&&!from.isBlank()) {
                start=Instant.parse(from); end=Instant.parse(to);
            } else {
                String selected=period==null||period.isBlank()?"30d":period.trim().toLowerCase();
                Duration duration=switch(selected) {
                    case "7d" -> Duration.ofDays(7);
                    case "30d" -> Duration.ofDays(30);
                    case "90d" -> Duration.ofDays(90);
                    default -> throw new IllegalArgumentException("Period must be 7d, 30d, 90d or a custom range.");
                };
                start=end.minus(duration);
            }
        } catch(DateTimeParseException ex) {
            throw new IllegalArgumentException("from and to must be ISO-8601 instants.");
        }
        if (!start.isBefore(end)||Duration.between(start,end).compareTo(Duration.ofDays(366))>0)
            throw new IllegalArgumentException("GIS time range must be positive and no longer than 366 days.");
        return new Window(start,end);
    }

    private void validateBox(MapFilter f) {
        boolean any=f.minLongitude()!=null||f.minLatitude()!=null||f.maxLongitude()!=null||f.maxLatitude()!=null;
        if (!any) return;
        if (f.minLongitude()==null||f.minLatitude()==null||f.maxLongitude()==null||f.maxLatitude()==null
            || !Double.isFinite(f.minLongitude())||!Double.isFinite(f.minLatitude())
            || !Double.isFinite(f.maxLongitude())||!Double.isFinite(f.maxLatitude())
            || f.minLongitude() < -180||f.maxLongitude()>180||f.minLatitude() < -90||f.maxLatitude()>90
            || f.minLongitude()>=f.maxLongitude()||f.minLatitude()>=f.maxLatitude())
            throw new IllegalArgumentException("Invalid WGS84 bounding box.");
    }

    private String appendBox(String sql,List<Object> args,String geometryColumn,MapFilter filter) {
        if (filter.minLongitude()==null) return sql;
        args.add(filter.minLongitude());args.add(filter.minLatitude());args.add(filter.maxLongitude());args.add(filter.maxLatitude());
        return sql+" AND "+geometryColumn+" IS NOT NULL AND public.ST_Intersects("+geometryColumn+
            ",public.ST_MakeEnvelope(?,?,?, ?,4326))";
    }

    private Map<String,Object> filterMap(MapFilter filter,Window window) {
        Map<String,Object> result=new LinkedHashMap<>();
        result.put("regionId",filter.regionId());result.put("facilityCategoryId",filter.facilityCategoryId());
        result.put("facilityStatus",filter.facilityStatus());result.put("faultCategoryId",filter.faultCategoryId());
        result.put("workOrderStatus",filter.workOrderStatus());result.put("from",window.from().toString());
        result.put("to",window.to().toString());
        return result;
    }

    private Map<String,Object> featureCollection(List<Map<String,Object>> rows) {
        List<Map<String,Object>> features=new ArrayList<>();
        for(Map<String,Object> row:rows) {
            Map<String,Object> properties=new LinkedHashMap<>(row);
            Object id=properties.remove("id");
            Object geometry=parseGeometry(properties.remove("geometry"));
            Map<String,Object> feature=new LinkedHashMap<>();
            feature.put("type","Feature");
            if(id!=null)feature.put("id",id);
            feature.put("geometry",geometry);
            feature.put("properties",properties);
            features.add(feature);
        }
        return Map.of("type","FeatureCollection","features",features);
    }

    private Object parseGeometry(Object raw) {
        if(raw==null)return null;
        try {
            JsonNode node=raw instanceof JsonNode j?j:json.readTree(raw.toString());
            return json.convertValue(node,Object.class);
        } catch(Exception ex) {
            throw new IllegalStateException("Stored GIS geometry could not be serialized.",ex);
        }
    }

    private String placeholders(List<Long> ids) {
        return String.join(",",java.util.Collections.nCopies(ids.size(),"?"));
    }
    private List<Object> combine(Long first,List<Long> rest) {
        List<Object> values=new ArrayList<>();values.add(first);values.addAll(rest);return values;
    }
    private long number(Object value) { return value==null?0:((Number)value).longValue(); }
    private double round(double value) { return Math.round(value*100d)/100d; }
}
