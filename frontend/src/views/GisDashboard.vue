<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { errorMessage, gis, type GisFeature, type GisGeometry, type GisHeatmapData, type GisHeatmapRegion, type GisMapData } from '../api'
import { useAuth } from '../auth'

type Coordinate = [number, number]
type Extent = { minX: number; minY: number; maxX: number; maxY: number }
type MapShape = { key: string; path: string; className: string; properties: Record<string, unknown> }
type MapPoint = { key: string; x: number; y: number; className: string; properties: Record<string, unknown> }

const auth = useAuth()
const period = ref('30d')
const metric = ref('EVENT_COUNT')
const facilityCategoryId = ref('')
const faultCategoryId = ref('')
const workOrderStatus = ref('')
const facilityStatus = ref('')
const busy = ref(false)
const error = ref('')
const notice = ref('')
const mapData = ref<GisMapData | null>(null)
const heatmapData = ref<GisHeatmapData | null>(null)
const selected = ref<Record<string, unknown> | null>(null)
const canHeatmap = computed(() => ['BUSINESS_ADMIN', 'CAMPUS_USER'].includes(auth.session.roleCode ?? ''))
const isAdmin = computed(() => auth.session.roleCode === 'BUSINESS_ADMIN')

function walkCoordinates(value: unknown, output: Coordinate[]) {
  if (!Array.isArray(value)) return
  if (value.length >= 2 && typeof value[0] === 'number' && typeof value[1] === 'number') {
    output.push([value[0], value[1]])
    return
  }
  for (const child of value) walkCoordinates(child, output)
}
function geometryCoordinates(geometry: GisGeometry | null): Coordinate[] {
  const output: Coordinate[] = []
  if (geometry) walkCoordinates(geometry.coordinates, output)
  return output
}
const allFeatures = computed(() => {
  const collections = mapData.value
    ? [mapData.value.boundaries, mapData.value.facilities, mapData.value.workOrders, mapData.value.dataQualityIssues]
    : []
  const base = collections.flatMap(collection => collection.features)
  const heat = (heatmapData.value?.regions ?? []).map(region => ({
    type: 'Feature' as const, id: region.regionId, geometry: region.geometry,
    properties: region as unknown as Record<string, unknown>,
  }))
  return [...base, ...heat]
})
const extent = computed<Extent>(() => {
  const coordinates = allFeatures.value.flatMap(feature => geometryCoordinates(feature.geometry))
  if (!coordinates.length) return { minX: 0, minY: 0, maxX: 1, maxY: 1 }
  const xs = coordinates.map(point => point[0]), ys = coordinates.map(point => point[1])
  let minX = Math.min(...xs), maxX = Math.max(...xs)
  let minY = Math.min(...ys), maxY = Math.max(...ys)
  if (maxX - minX < 0.00001) { minX -= 0.0005; maxX += 0.0005 }
  if (maxY - minY < 0.00001) { minY -= 0.0005; maxY += 0.0005 }
  const padX = (maxX - minX) * 0.06, padY = (maxY - minY) * 0.06
  return { minX: minX - padX, minY: minY - padY, maxX: maxX + padX, maxY: maxY + padY }
})
function project(point: Coordinate): Coordinate {
  const e = extent.value
  const x = 30 + (point[0] - e.minX) / (e.maxX - e.minX) * 840
  const y = 510 - (point[1] - e.minY) / (e.maxY - e.minY) * 480
  return [x, y]
}
function polygonPath(geometry: GisGeometry | null): string {
  if (!geometry || !['Polygon', 'MultiPolygon'].includes(geometry.type)) return ''
  const polygons = geometry.type === 'Polygon'
    ? [geometry.coordinates as number[][][]]
    : geometry.coordinates as number[][][][]
  return polygons.flatMap(polygon => polygon.map(ring => {
    const points = ring.map(position => project([position[0], position[1]]))
    if (!points.length) return ''
    return points.map((point, index) => (index ? 'L' : 'M') + point[0].toFixed(2) + ' ' + point[1].toFixed(2)).join(' ') + ' Z'
  })).filter(Boolean).join(' ')
}
function properties(feature: GisFeature): Record<string, unknown> {
  return feature.properties ?? {}
}
const mapShapes = computed<MapShape[]>(() => {
  const shapes: MapShape[] = []
  if (heatmapData.value) {
    for (const region of heatmapData.value.regions) {
      const path = polygonPath(region.geometry)
      if (path) shapes.push({
        key: 'heat-' + region.regionId, path, className: 'heat-' + region.heatLevel.toLowerCase(),
        properties: region as unknown as Record<string, unknown>,
      })
    }
  }
  if (mapData.value) {
    for (const feature of mapData.value.boundaries.features) {
      const path = polygonPath(feature.geometry)
      if (path) shapes.push({
        key: 'boundary-' + String(feature.id), path, className: 'region-boundary',
        properties: properties(feature),
      })
    }
  }
  return shapes
})
function pointFor(feature: GisFeature, key: string, className: string): MapPoint | null {
  if (feature.geometry?.type !== 'Point') return null
  const coords = feature.geometry.coordinates
  if (!Array.isArray(coords) || typeof coords[0] !== 'number' || typeof coords[1] !== 'number') return null
  const [x, y] = project([coords[0], coords[1]])
  return { key, x, y, className, properties: properties(feature) }
}
const mapPoints = computed<MapPoint[]>(() => {
  if (!mapData.value) return []
  const points: MapPoint[] = []
  for (const feature of mapData.value.facilities.features) {
    const point = pointFor(feature, 'facility-' + String(feature.id), 'facility-point')
    if (point) points.push(point)
  }
  for (const feature of mapData.value.workOrders.features) {
    const point = pointFor(feature, 'work-order-' + String(feature.id), 'work-order-point')
    if (point) points.push(point)
  }
  for (const feature of mapData.value.dataQualityIssues.features) {
    const point = pointFor(feature, 'quality-' + String(feature.id), 'quality-point')
    if (point) points.push(point)
  }
  return points
})
const hasMapFeatures = computed(() => mapShapes.value.length > 0 || mapPoints.value.length > 0)
const trendBars = computed(() => {
  const rows = heatmapData.value?.trend ?? []
  const max = Math.max(1, ...rows.map(row => row.eventCount ?? 0))
  return rows.map((row, index) => ({
    key: row.bucket,
    label: String(row.bucket).slice(5, 10),
    value: row.eventCount,
    height: row.eventCount === null ? 3 : Math.max(4, row.eventCount / max * 150),
    index,
  }))
})
const categoryBars = computed(() => {
  const rows = heatmapData.value?.faultCategoryDistribution ?? []
  const max = Math.max(1, ...rows.map(row => row.eventCount))
  return rows.map(row => ({ ...row, width: Math.max(2, row.eventCount / max * 100) }))
})
function valueText(value: unknown): string {
  if (value === null || value === undefined || value === '') return '—'
  if (typeof value === 'object') return JSON.stringify(value) ?? String(value)
  return String(value)
}
function selectProperties(value: Record<string, unknown>) {
  selected.value = value
}
function selectRegion(region: GisHeatmapRegion) {
  selected.value = region as unknown as Record<string, unknown>
}
async function load() {
  if (busy.value) return
  busy.value = true
  error.value = ''
  notice.value = ''
  selected.value = null
  try {
    const mapParams = new URLSearchParams()
    if (facilityCategoryId.value.trim()) mapParams.set('facilityCategoryId', facilityCategoryId.value.trim())
    if (faultCategoryId.value.trim()) mapParams.set('faultCategoryId', faultCategoryId.value.trim())
    if (workOrderStatus.value) mapParams.set('workOrderStatus', workOrderStatus.value)
    if (isAdmin.value && facilityStatus.value) mapParams.set('facilityStatus', facilityStatus.value)
    const mapResult = await gis.map(mapParams)
    mapData.value = mapResult.data
    if (canHeatmap.value) {
      const heatParams = new URLSearchParams({ period: period.value, metric: metric.value })
      if (facilityCategoryId.value.trim()) heatParams.set('facilityCategoryId', facilityCategoryId.value.trim())
      if (faultCategoryId.value.trim()) heatParams.set('faultCategoryId', faultCategoryId.value.trim())
      if (workOrderStatus.value) heatParams.set('workOrderStatus', workOrderStatus.value)
      try {
        heatmapData.value = (await gis.heatmap(heatParams)).data
      } catch (cause) {
        heatmapData.value = null
        notice.value = '地图已加载，但区域统计暂不可用：' + errorMessage(cause)
      }
    } else {
      heatmapData.value = null
    }
  } catch (cause) {
    error.value = errorMessage(cause)
    mapData.value = null
    heatmapData.value = null
  } finally {
    busy.value = false
  }
}
onMounted(() => { void load() })
</script>

<template>
  <section class="gis-page">
    <section class="panel gis-intro">
      <div>
        <span class="eyebrow">D6 · GIS 空间分析</span>
        <h1>GIS 地图与区域热力分析</h1>
        <p class="muted">服务端按角色、区域授权和对象权限裁剪空间数据；只展示已发布的区域边界和真实设施坐标。</p>
      </div>
      <button :disabled="busy" @click="load">{{ busy ? '正在加载…' : '刷新空间数据' }}</button>
    </section>

    <p v-if="error" class="error" role="alert">{{ error }}</p>
    <p v-if="notice" class="notice" role="status">{{ notice }}</p>

    <section class="panel gis-filters">
      <label v-if="canHeatmap">统计周期
        <select v-model="period">
          <option value="7d">近 7 天</option>
          <option value="30d">近 30 天</option>
          <option value="90d">近 90 天</option>
        </select>
      </label>
      <label v-if="canHeatmap">热力指标
        <select v-model="metric">
          <option value="EVENT_COUNT">故障事件总量</option>
          <option value="EVENT_RATE_PER_100">每百台设施故障率</option>
          <option value="OPEN_WORK_ORDERS">未完成工单数</option>
        </select>
      </label>
      <label>设施分类 ID
        <input v-model="facilityCategoryId" inputmode="numeric" placeholder="全部分类">
      </label>
      <label>故障分类 ID
        <input v-model="faultCategoryId" inputmode="numeric" placeholder="全部分类">
      </label>
      <label>工单状态
        <select v-model="workOrderStatus">
          <option value="">默认状态</option>
          <option value="PENDING_DISPATCH">待派单</option>
          <option value="DISPATCHED">已派单</option>
          <option value="IN_PROGRESS">维修中</option>
          <option value="PENDING_ACCEPTANCE">待验收</option>
          <option value="REWORKING">返修中</option>
          <option value="CLOSED">已结单</option>
          <option value="CANCELLED">已取消</option>
          <option value="TERMINATED">特殊终止</option>
        </select>
      </label>
      <label v-if="isAdmin">设施状态
        <select v-model="facilityStatus">
          <option value="">全部状态</option>
          <option value="ACTIVE">在用</option>
          <option value="DISABLED">停用</option>
          <option value="RETIRED">退役</option>
        </select>
      </label>
      <button :disabled="busy" @click="load">应用筛选</button>
    </section>

    <section v-if="mapData" class="gis-summary">
      <article><span>可见区域边界</span><strong>{{ mapData.summary.boundaryCount }}</strong></article>
      <article><span>可见设施</span><strong>{{ mapData.summary.facilityCount }}</strong></article>
      <article v-if="isAdmin"><span>坐标已核验</span><strong>{{ mapData.summary.verifiedFacilityCount ?? 0 }}</strong></article>
      <article><span>可见工单</span><strong>{{ mapData.summary.workOrderCount }}</strong></article>
      <article v-if="isAdmin"><span>待处理坐标问题</span><strong>{{ mapData.summary.openDataQualityIssueCount }}</strong></article>
    </section>

    <section class="gis-layout">
      <section class="panel gis-map-panel">
        <div class="section-head"><div><h2>校园空间分布</h2><p class="muted">区域边界 / 热力 / 设施 / 工单 / 坐标质量</p></div></div>
        <div class="gis-map" role="img" aria-label="校园 GIS 矢量地图">
          <svg v-if="hasMapFeatures" viewBox="0 0 900 540" preserveAspectRatio="xMidYMid meet">
            <path v-for="shape in mapShapes" :key="shape.key" :d="shape.path" :class="shape.className"
              fill-rule="evenodd" tabindex="0" @click="selectProperties(shape.properties)"
              @keydown.enter="selectProperties(shape.properties)" />
            <circle v-for="point in mapPoints" :key="point.key" :cx="point.x" :cy="point.y"
              :r="point.className === 'quality-point' ? 9 : point.className === 'work-order-point' ? 7 : 6"
              :class="point.className" tabindex="0" @click="selectProperties(point.properties)"
              @keydown.enter="selectProperties(point.properties)" />
          </svg>
          <div v-else class="map-empty">当前没有可绘制的空间要素。</div>
        </div>
        <div class="map-legend">
          <span><i class="legend-facility"></i>设施</span>
          <span><i class="legend-work-order"></i>工单</span>
          <span v-if="isAdmin"><i class="legend-quality"></i>坐标质量问题</span>
          <span><i class="legend-boundary"></i>区域边界</span>
        </div>
        <p class="muted gis-map-note">本地图不调用第三方地图瓦片服务。未配置边界或坐标未核验时，不会使用虚构位置填充地图。</p>
      </section>
      <aside class="panel gis-selection">
        <h2>空间要素详情</h2>
        <p v-if="!selected" class="muted">点击地图中的区域、设施或工单查看详情。</p>
        <dl v-else>
          <template v-for="(value, key) in selected" :key="key">
            <dt>{{ key }}</dt><dd>{{ valueText(value) }}</dd>
          </template>
        </dl>
        <div v-if="isAdmin && mapData?.dataQualityIssues.features.length" class="quality-list">
          <h3>坐标质量问题</h3>
          <button v-for="(issue, index) in mapData.dataQualityIssues.features.slice(0, 8)" :key="issue.id ?? index"
            class="quality-item" @click="selectProperties(issue.properties)">
            {{ issue.properties.facilityName }} · {{ issue.properties.issueCode }}
          </button>
        </div>
      </aside>
    </section>

    <template v-if="canHeatmap && heatmapData">
      <section class="panel">
        <div class="section-head"><div><h2>区域热力统计</h2><p class="muted">{{ heatmapData.notice }}</p></div></div>
        <div class="heat-summary">
          <div><span>{{ heatmapData.summary.metricLabel }}</span><strong>{{ heatmapData.summary.totalMetricValue ?? '小样本已抑制' }}</strong></div>
          <div><span>被抑制区域</span><strong>{{ heatmapData.summary.suppressedRegionCount }}</strong></div>
          <div v-if="isAdmin"><span>坐标有效率</span><strong>{{ heatmapData.summary.coordinateCoveragePercent ?? '—' }}%</strong></div>
          <div><span>统计口径</span><strong>{{ heatmapData.summary.unit }}</strong></div>
        </div>
        <div class="gis-charts">
          <div><h3>故障事件趋势</h3>
            <div class="trend-chart">
              <div v-for="bar in trendBars" :key="bar.key" class="trend-column" :title="bar.label + '：' + valueText(bar.value)">
                <span class="trend-value">{{ bar.value ?? '抑制' }}</span>
                <div class="trend-bar" :style="{ height: bar.height + 'px' }"></div>
                <small>{{ bar.label }}</small>
              </div>
            </div>
          </div>
          <div><h3>故障分类分布</h3>
            <div class="category-chart">
              <div v-for="bar in categoryBars" :key="bar.categoryName" class="category-row">
                <span>{{ bar.categoryName }}</span>
                <div class="category-track"><i :style="{ width: bar.width + '%' }"></i></div>
                <strong>{{ bar.eventCount }}</strong>
              </div>
              <p v-if="!categoryBars.length" class="muted">当前周期暂无满足展示条件的分类数据。</p>
            </div>
          </div>
        </div>
        <h3>区域排行</h3>
        <div class="table-wrap"><table>
          <thead><tr><th>区域</th><th>故障事件</th><th>每百台故障率</th><th>未完成工单</th><th v-if="isAdmin">坐标有效率</th><th>热力等级</th></tr></thead>
          <tbody>
            <tr v-for="region in heatmapData.regions" :key="region.regionId" tabindex="0"
              @click="selectRegion(region)"
              @keydown.enter="selectRegion(region)">
              <td>{{ region.regionName }}</td>
              <td>{{ region.eventCount ?? '样本量较少' }}</td>
              <td>{{ region.eventRatePer100Facilities === null ? '—' : region.eventRatePer100Facilities.toFixed(2) }}</td>
              <td>{{ region.openWorkOrderCount ?? '—' }}</td>
              <td v-if="isAdmin">{{ region.coordinateCoveragePercent == null ? '—' : region.coordinateCoveragePercent + '%' }}</td>
              <td>{{ region.heatLevel }}</td>
            </tr>
          </tbody>
        </table></div>
      </section>
    </template>
  </section>
</template>

<style scoped>
.gis-page{display:grid;gap:16px}
.gis-intro{display:flex;align-items:center;justify-content:space-between;gap:18px}
.gis-intro h1{margin:5px 0}
.gis-filters{display:flex;align-items:end;gap:12px;flex-wrap:wrap}
.gis-filters label{display:grid;gap:5px;min-width:145px;color:#475569;font-size:13px}
.gis-filters input,.gis-filters select{min-height:36px;border:1px solid #cbd5e1;border-radius:7px;padding:6px 9px;background:#fff}
.gis-summary,.heat-summary{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:10px}
.gis-summary article,.heat-summary>div{background:#fff;border:1px solid #e2e8f0;border-radius:10px;padding:13px;display:grid;gap:6px}
.gis-summary span,.heat-summary span{font-size:12px;color:#64748b}
.gis-summary strong,.heat-summary strong{font-size:22px;color:#0f172a}
.gis-layout{display:grid;grid-template-columns:minmax(0,1fr) 300px;gap:16px;align-items:start}
.gis-map-panel{min-width:0}
.gis-map{height:540px;border-radius:10px;border:1px solid #cbd5e1;background-color:#f8fafc;background-image:linear-gradient(#e2e8f0 1px,transparent 1px),linear-gradient(90deg,#e2e8f0 1px,transparent 1px);background-size:32px 32px;overflow:hidden}
.gis-map svg{width:100%;height:100%;display:block}
.map-empty{height:100%;display:grid;place-items:center;color:#64748b;text-align:center;padding:20px}
.region-boundary{fill:#cbd5e1;fill-opacity:.12;stroke:#64748b;stroke-width:2;cursor:pointer}
.heat-low{fill:#dbeafe;fill-opacity:.8;stroke:#64748b;stroke-width:1}
.heat-guarded{fill:#bfdbfe;fill-opacity:.8;stroke:#64748b;stroke-width:1}
.heat-elevated{fill:#93c5fd;fill-opacity:.8;stroke:#475569;stroke-width:1}
.heat-high{fill:#60a5fa;fill-opacity:.8;stroke:#334155;stroke-width:1}
.heat-critical{fill:#2563eb;fill-opacity:.8;stroke:#1e3a8a;stroke-width:1}
.heat-suppressed,.heat-no_data{fill:#e5e7eb;fill-opacity:.8;stroke:#64748b;stroke-width:1;stroke-dasharray:4 3}
.facility-point{fill:#60a5fa;stroke:#1d4ed8;stroke-width:2;cursor:pointer}
.work-order-point{fill:#fb923c;stroke:#9a3412;stroke-width:2;cursor:pointer}
.quality-point{fill:#ef4444;stroke:#991b1b;stroke-width:2;cursor:pointer}
.map-legend{display:flex;gap:15px;flex-wrap:wrap;margin-top:12px;color:#475569;font-size:12px}
.map-legend span{display:flex;align-items:center;gap:6px}
.map-legend i{width:10px;height:10px;border-radius:50%;display:inline-block}
.legend-facility{background:#60a5fa}.legend-work-order{background:#fb923c}.legend-quality{background:#ef4444}
.legend-boundary{background:#cbd5e1;border:1px solid #64748b}
.gis-map-note{font-size:12px;margin-top:10px}
.gis-selection{min-height:180px;overflow-wrap:anywhere}
.gis-selection dl{display:grid;grid-template-columns:105px minmax(0,1fr);gap:8px;font-size:13px}
.gis-selection dt{color:#64748b}.gis-selection dd{margin:0;color:#0f172a}
.quality-list{border-top:1px solid #e2e8f0;margin-top:16px;padding-top:12px;display:grid;gap:7px}
.quality-item{text-align:left;background:#fff;border:1px solid #fecaca;color:#991b1b;padding:8px;border-radius:7px}
.gis-charts{display:grid;grid-template-columns:1fr 1fr;gap:18px;margin:12px 0 20px}
.gis-charts h3{font-size:14px}
.trend-chart{height:230px;display:flex;align-items:end;gap:5px;overflow-x:auto;border-bottom:1px solid #cbd5e1;padding:12px 5px 0}
.trend-column{height:100%;min-width:28px;display:flex;flex-direction:column;align-items:center;justify-content:end;gap:4px}
.trend-value{font-size:10px;color:#64748b;white-space:nowrap}
.trend-bar{width:16px;max-height:150px;background:#60a5fa;border-radius:4px 4px 0 0}
.trend-column small{font-size:10px;color:#64748b}
.category-chart{display:grid;gap:12px;padding:12px 0}
.category-row{display:grid;grid-template-columns:95px minmax(0,1fr) 30px;align-items:center;gap:8px;font-size:12px}
.category-row>span{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.category-track{height:10px;border-radius:6px;background:#e2e8f0;overflow:hidden}
.category-track i{height:100%;display:block;background:#60a5fa;border-radius:6px}
.category-row strong{text-align:right}
@media(max-width:900px){.gis-layout{grid-template-columns:1fr}.gis-selection{min-height:0}.gis-charts{grid-template-columns:1fr}}
@media(max-width:600px){.gis-intro{align-items:flex-start;flex-direction:column}.gis-map{height:420px}}
</style>
