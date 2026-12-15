<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import * as L from 'leaflet'
import type * as GeoJSON from 'geojson'
import * as echarts from 'echarts/core'
import type { ECharts } from 'echarts/core'
import { BarChart, LineChart } from 'echarts/charts'
import { GridComponent, TooltipComponent } from 'echarts/components'
import { CanvasRenderer } from 'echarts/renderers'
import 'leaflet/dist/leaflet.css'
import {
  errorMessage,
  gis,
  type GisFeature,
  type GisGeometry,
  type GisHeatmapData,
  type GisHeatmapRegion,
  type GisMapData,
} from '../api'
import { useAuth } from '../auth'

echarts.use([BarChart, LineChart, GridComponent, TooltipComponent, CanvasRenderer])

type LayerKey = 'boundaries' | 'heatmap' | 'facilities' | 'workOrders' | 'quality'
type MapListItem = {
  key: string
  kind: string
  title: string
  subtitle: string
  feature: GisFeature
}

const auth = useAuth()
const period = ref('30d')
const metric = ref('EVENT_COUNT')
const regionId = ref('')
const fromDate = ref('')
const toDate = ref('')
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
const mapElement = ref<HTMLDivElement | null>(null)
const trendElement = ref<HTMLDivElement | null>(null)
const categoryElement = ref<HTMLDivElement | null>(null)
const layerVisibility = ref<Record<LayerKey, boolean>>({
  boundaries: true,
  heatmap: false,
  facilities: true,
  workOrders: false,
  quality: false,
})

const canHeatmap = computed(() => ['BUSINESS_ADMIN', 'CAMPUS_USER'].includes(auth.session.roleCode ?? ''))
const isAdmin = computed(() => auth.session.roleCode === 'BUSINESS_ADMIN')
const featureList = computed<MapListItem[]>(() => {
  if (!mapData.value) return []
  const facilities = mapData.value.facilities.features.map(feature => ({
    key: 'facility-' + String(feature.id),
    kind: '设施',
    title: String(feature.properties?.name ?? feature.properties?.facilityNo ?? '未命名设施'),
    subtitle: String(feature.properties?.regionName ?? '') + ' · ' + String(feature.properties?.categoryName ?? ''),
    feature,
  }))
  const orders = mapData.value.workOrders.features.map(feature => ({
    key: 'work-order-' + String(feature.id),
    kind: '工单',
    title: String(feature.properties?.workOrderNo ?? '未命名工单'),
    subtitle: String(feature.properties?.status ?? '') + ' · ' + String(feature.properties?.priority ?? ''),
    feature,
  }))
  return [...facilities, ...orders].slice(0, 100)
})
const hasMapFeatures = computed(() => {
  if (!mapData.value) return false
  const collections = [
    mapData.value.boundaries,
    mapData.value.facilities,
    mapData.value.workOrders,
    mapData.value.dataQualityIssues,
  ]
  return collections.some(collection => collection.features.some(feature => feature.geometry !== null))
    || Boolean(heatmapData.value?.regions.some(region => region.geometry))
})

let map: L.Map | null = null
let trendChart: ECharts | null = null
let categoryChart: ECharts | null = null
let resizeObserver: ResizeObserver | null = null
const layerGroups: Partial<Record<LayerKey, L.LayerGroup>> = {}

const heatColors: Record<string, string> = {
  LOW: '#dbeafe',
  GUARDED: '#bfdbfe',
  ELEVATED: '#93c5fd',
  HIGH: '#60a5fa',
  CRITICAL: '#2563eb',
  SUPPRESSED: '#e5e7eb',
  NO_DATA: '#e5e7eb',
}
const orderColors: Record<string, string> = {
  PENDING_DISPATCH: '#f59e0b',
  DISPATCHED: '#3b82f6',
  IN_PROGRESS: '#0d9488',
  PENDING_ACCEPTANCE: '#8b5cf6',
  REWORKING: '#ea580c',
  CLOSED: '#64748b',
  TERMINATED: '#475569',
}

function valueText(value: unknown): string {
  if (value === null || value === undefined || value === '') return '—'
  if (typeof value === 'object') return JSON.stringify(value) ?? String(value)
  return String(value)
}

function featureProperties(feature: GeoJSON.Feature): Record<string, unknown> {
  const properties = (feature.properties ?? {}) as Record<string, unknown>
  return feature.id === undefined ? properties : { ...properties, featureId: feature.id }
}

function selectProperties(value: Record<string, unknown>) {
  selected.value = value
}

function onFeatureClick(feature: GeoJSON.Feature) {
  selectProperties(featureProperties(feature))
}

function ensureMap() {
  if (map || !mapElement.value) return
  map = L.map(mapElement.value, {
    zoomControl: true,
    attributionControl: false,
    preferCanvas: true,
    minZoom: 2,
    maxZoom: 19,
  }).setView([0, 0], 2)
  L.control.scale({ metric: true, imperial: false, position: 'bottomleft' }).addTo(map)
  const keys: LayerKey[] = ['boundaries', 'heatmap', 'facilities', 'workOrders', 'quality']
  for (const key of keys) layerGroups[key] = L.layerGroup()
  applyLayerVisibility()
}

function applyLayerVisibility() {
  if (!map) return
  for (const key of Object.keys(layerVisibility.value) as LayerKey[]) {
    const group = layerGroups[key]
    if (!group) continue
    if (layerVisibility.value[key] && !map.hasLayer(group)) group.addTo(map)
    if (!layerVisibility.value[key] && map.hasLayer(group)) map.removeLayer(group)
  }
}

function addGeoJson(
  key: LayerKey,
  data: GeoJSON.GeoJsonObject,
  options: L.GeoJSONOptions,
) {
  const group = layerGroups[key]
  if (!group) return
  L.geoJSON(data, options).addTo(group)
}

function addFeatureCollection(
  key: LayerKey,
  collection: GisMapData['boundaries'],
  color: string,
  fillColor: string,
) {
  addGeoJson(key, collection as unknown as GeoJSON.GeoJsonObject, {
    style: () => ({
      color,
      weight: 2,
      fillColor,
      fillOpacity: 0.08,
    }),
    pointToLayer: (_feature, latlng) => L.circleMarker(latlng, {
      radius: 6,
      color,
      fillColor,
      fillOpacity: 0.85,
      weight: 1.5,
    }),
    onEachFeature: (feature, layer) => {
      layer.on('click', () => onFeatureClick(feature))
    },
  })
}

function addHeatmapLayer() {
  if (!heatmapData.value) return
  const features: GeoJSON.Feature[] = heatmapData.value.regions
    .filter(region => region.geometry !== null)
    .map(region => ({
      type: 'Feature',
      id: `${region.regionId}:${region.boundaryVersionId ?? 'none'}`,
      geometry: region.geometry as unknown as GeoJSON.Geometry,
      properties: region as unknown as GeoJSON.GeoJsonProperties,
    }))
  const collection: GeoJSON.FeatureCollection = { type: 'FeatureCollection', features }
  addGeoJson('heatmap', collection, {
    style: feature => {
      const properties = (feature?.properties ?? {}) as Record<string, unknown>
      const level = String(properties.heatLevel ?? 'NO_DATA').toUpperCase()
      return {
        color: '#475569',
        weight: properties.currentBoundaryVersion === true ? 2 : 1.5,
        fillColor: heatColors[level] ?? heatColors.NO_DATA,
        fillOpacity: properties.currentBoundaryVersion === true ? 0.68 : 0.42,
        dashArray: properties.currentBoundaryVersion === true ? undefined : '6 4',
      }
    },
    onEachFeature: (feature, layer) => {
      layer.on('click', () => onFeatureClick(feature))
    },
  })
}

function addPointCollection(
  key: LayerKey,
  collection: GisMapData['facilities'],
  colorFor: (properties: Record<string, unknown>) => string,
) {
  addGeoJson(key, collection as unknown as GeoJSON.GeoJsonObject, {
    pointToLayer: (feature, latlng) => {
      const properties = (feature.properties ?? {}) as Record<string, unknown>
      const color = colorFor(properties)
      return L.circleMarker(latlng, {
        radius: key === 'quality' ? 8 : key === 'workOrders' ? 7 : 6,
        color,
        fillColor: color,
        fillOpacity: 0.9,
        weight: 2,
      })
    },
    onEachFeature: (feature, layer) => {
      layer.on('click', () => onFeatureClick(feature))
    },
  })
}

function fitVisibleBounds() {
  if (!map) return
  const bounds = L.latLngBounds([])
  for (const key of Object.keys(layerVisibility.value) as LayerKey[]) {
    if (!layerVisibility.value[key]) continue
    layerGroups[key]?.eachLayer(layer => {
      const spatialLayer = layer as L.Layer & {
        getBounds?: () => L.LatLngBounds
        getLatLng?: () => L.LatLng
      }
      if (spatialLayer.getBounds) {
        const candidate = spatialLayer.getBounds()
        if (candidate.isValid()) bounds.extend(candidate)
      } else if (spatialLayer.getLatLng) {
        bounds.extend(spatialLayer.getLatLng())
      }
    })
  }
  if (bounds.isValid()) {
    const southWest = bounds.getSouthWest()
    const northEast = bounds.getNorthEast()
    if (southWest.equals(northEast)) map.setView(bounds.getCenter(), 17, { animate: false })
    else map.fitBounds(bounds.pad(0.1), { maxZoom: 18, animate: false })
  }
}

function renderMap() {
  ensureMap()
  if (!map || !mapData.value) return
  for (const group of Object.values(layerGroups)) group?.clearLayers()

  addFeatureCollection('boundaries', mapData.value.boundaries, '#64748b', '#cbd5e1')
  addHeatmapLayer()
  addPointCollection('facilities', mapData.value.facilities, properties => {
    if (properties.status === 'RETIRED') return '#94a3b8'
    if (properties.status === 'DISABLED') return '#f59e0b'
    return '#2563eb'
  })
  addPointCollection('workOrders', mapData.value.workOrders, properties => {
    const status = String(properties.status ?? '')
    return orderColors[status] ?? '#f97316'
  })
  addPointCollection('quality', mapData.value.dataQualityIssues, () => '#dc2626')

  applyLayerVisibility()
  fitVisibleBounds()
  map.invalidateSize()
}

function fitGeometry(geometry: GisGeometry | null) {
  if (!map || !geometry) return
  if (geometry.type === 'Point' && Array.isArray(geometry.coordinates)) {
    const coordinates = geometry.coordinates as number[]
    if (typeof coordinates[0] === 'number' && typeof coordinates[1] === 'number') {
      map.setView([coordinates[1], coordinates[0]], 18)
      return
    }
  }
  const feature: GeoJSON.Feature = {
    type: 'Feature',
    geometry: geometry as unknown as GeoJSON.Geometry,
    properties: {},
  }
  const bounds = L.geoJSON(feature).getBounds()
  if (bounds.isValid()) map.fitBounds(bounds.pad(0.2), { maxZoom: 18 })
}

function selectRegion(region: GisHeatmapRegion) {
  selected.value = region as unknown as Record<string, unknown>
  fitGeometry(region.geometry)
}

function focusFeature(item: MapListItem) {
  selected.value = {
    ...item.feature.properties,
    featureId: item.feature.id,
  }
  fitGeometry(item.feature.geometry)
}

function selectedTimeRange(): { from: string; to: string } {
  if (period.value === 'custom') {
    if (!fromDate.value || !toDate.value) {
      throw new Error('自定义统计周期必须填写开始日期和结束日期（结束日期不含）。')
    }
    const from = new Date(fromDate.value + 'T00:00:00+08:00')
    const to = new Date(toDate.value + 'T00:00:00+08:00')
    if (!Number.isFinite(from.getTime()) || !Number.isFinite(to.getTime()) || from >= to) {
      throw new Error('自定义统计周期无效，请检查日期范围。')
    }
    if (to.getTime() - from.getTime() > 366 * 24 * 60 * 60 * 1000) {
      throw new Error('自定义统计周期不能超过 366 天。')
    }
    return { from: from.toISOString(), to: to.toISOString() }
  }
  const days = period.value === '7d' ? 7 : period.value === '90d' ? 90 : 30
  const to = new Date()
  const from = new Date(to.getTime() - days * 24 * 60 * 60 * 1000)
  return { from: from.toISOString(), to: to.toISOString() }
}

async function load() {
  if (busy.value) return
  busy.value = true
  error.value = ''
  notice.value = ''
  selected.value = null
  try {
    const range = selectedTimeRange()
    const selectedRegionId = regionId.value.trim()
    if (selectedRegionId && (!/^[1-9]\d*$/.test(selectedRegionId) || !Number.isSafeInteger(Number(selectedRegionId)))) {
      throw new Error('区域 ID 必须为正整数。')
    }
    const mapParams = new URLSearchParams()
    if (selectedRegionId) mapParams.set('regionId', selectedRegionId)
    if (facilityCategoryId.value.trim()) mapParams.set('facilityCategoryId', facilityCategoryId.value.trim())
    if (faultCategoryId.value.trim()) mapParams.set('faultCategoryId', faultCategoryId.value.trim())
    if (workOrderStatus.value) mapParams.set('workOrderStatus', workOrderStatus.value)
    if (isAdmin.value && facilityStatus.value) mapParams.set('facilityStatus', facilityStatus.value)
    mapParams.set('from', range.from)
    mapParams.set('to', range.to)
    const mapResult = await gis.map(mapParams)
    mapData.value = mapResult.data

    if (canHeatmap.value) {
      const heatParams = new URLSearchParams({ period: period.value === 'custom' ? '30d' : period.value, metric: metric.value })
      if (selectedRegionId) heatParams.set('regionId', selectedRegionId)
      if (facilityCategoryId.value.trim()) heatParams.set('facilityCategoryId', facilityCategoryId.value.trim())
      if (faultCategoryId.value.trim()) heatParams.set('faultCategoryId', faultCategoryId.value.trim())
      if (workOrderStatus.value) heatParams.set('workOrderStatus', workOrderStatus.value)
      heatParams.set('from', range.from)
      heatParams.set('to', range.to)
      try {
        heatmapData.value = (await gis.heatmap(heatParams)).data
      } catch (cause) {
        heatmapData.value = null
        notice.value = '地图已加载，但区域统计暂不可用：' + errorMessage(cause)
      }
    } else {
      heatmapData.value = null
      layerVisibility.value.heatmap = false
    }
  } catch (cause) {
    error.value = errorMessage(cause)
    mapData.value = null
    heatmapData.value = null
  } finally {
    busy.value = false
    await nextTick()
    renderMap()
    renderCharts()
  }
}

function renderCharts() {
  if (!canHeatmap.value || !heatmapData.value) {
    trendChart?.clear()
    categoryChart?.clear()
    return
  }
  if (trendElement.value && !trendChart) trendChart = echarts.init(trendElement.value)
  if (categoryElement.value && !categoryChart) categoryChart = echarts.init(categoryElement.value)

  const trend = heatmapData.value.trend
  trendChart?.setOption({
    animationDuration: 250,
    tooltip: { trigger: 'axis' },
    grid: { left: 42, right: 18, top: 22, bottom: 48, containLabel: true },
    xAxis: {
      type: 'category',
      data: trend.map(row => String(row.bucket).slice(5, 10)),
      axisLabel: { color: '#64748b', rotate: 25 },
      boundaryGap: false,
    },
    yAxis: { type: 'value', min: 0, minInterval: 1, axisLabel: { color: '#64748b' } },
    series: [{
      name: '故障事件',
      type: 'line',
      smooth: true,
      connectNulls: false,
      showSymbol: true,
      symbolSize: 7,
      data: trend.map(row => row.eventCount),
      lineStyle: { width: 3, color: '#2563eb' },
      itemStyle: { color: '#2563eb' },
      areaStyle: { opacity: 0.1, color: '#60a5fa' },
    }],
  }, true)

  const categories = heatmapData.value.faultCategoryDistribution
  if (resizeObserver && trendElement.value) resizeObserver.observe(trendElement.value)
  if (resizeObserver && categoryElement.value) resizeObserver.observe(categoryElement.value)

  categoryChart?.setOption({
    animationDuration: 250,
    tooltip: { trigger: 'axis', axisPointer: { type: 'shadow' } },
    grid: { left: 12, right: 36, top: 12, bottom: 20, containLabel: true },
    xAxis: { type: 'value', min: 0, minInterval: 1, axisLabel: { color: '#64748b' } },
    yAxis: {
      type: 'category',
      inverse: true,
      data: categories.map(row => row.categoryName),
      axisLabel: { color: '#475569', width: 110, overflow: 'truncate' },
    },
    series: [{
      name: '故障事件',
      type: 'bar',
      data: categories.map(row => row.eventCount),
      barMaxWidth: 22,
      itemStyle: { color: '#3b82f6', borderRadius: [0, 5, 5, 0] },
      label: { show: true, position: 'right', color: '#334155' },
    }],
  }, true)
}

watch(layerVisibility, () => applyLayerVisibility(), { deep: true })

onMounted(async () => {
  await nextTick()
  ensureMap()
  resizeObserver = new ResizeObserver(() => {
    map?.invalidateSize()
    trendChart?.resize()
    categoryChart?.resize()
  })
  if (mapElement.value) resizeObserver.observe(mapElement.value)
  if (trendElement.value) resizeObserver.observe(trendElement.value)
  if (categoryElement.value) resizeObserver.observe(categoryElement.value)
  void load()
})

onBeforeUnmount(() => {
  resizeObserver?.disconnect()
  trendChart?.dispose()
  categoryChart?.dispose()
  map?.remove()
  trendChart = null
  categoryChart = null
  map = null
})
</script>

<template>
  <section class="gis-page">
    <section class="panel gis-intro">
      <div>
        <span class="eyebrow">D6 · GIS 空间分析</span>
        <h1>GIS 地图与区域热力分析</h1>
        <p class="muted">服务端按角色、区域授权和对象权限裁剪空间数据；地图采用 Leaflet 本地矢量图层，不依赖第三方在线地图瓦片。</p>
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
          <option value="custom">自定义</option>
        </select>
      </label>
      <label v-if="canHeatmap && period === 'custom'">开始日期
        <input v-model="fromDate" type="date">
      </label>
      <label v-if="canHeatmap && period === 'custom'">结束日期（不含）
        <input v-model="toDate" type="date">
      </label>
      <label v-if="canHeatmap">热力指标
        <select v-model="metric">
          <option value="EVENT_COUNT">故障事件总量</option>
          <option value="EVENT_RATE_PER_100">每百台设施故障率</option>
          <option value="OPEN_WORK_ORDERS">未完成工单数</option>
        </select>
      </label>
      <label>区域 ID
        <input v-model="regionId" inputmode="numeric" maxlength="19" placeholder="全部授权区域">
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
      <article v-if="isAdmin"><span>待处理坐标问题</span><strong>{{ mapData.summary.openDataQualityIssueCount ?? 0 }}</strong></article>
    </section>

    <section class="gis-layout">
      <section class="panel gis-map-panel">
        <div class="section-head">
          <div><h2>校园空间分布</h2><p class="muted">Leaflet · GeoJSON · WGS84</p></div>
          <button type="button" class="secondary-button" @click="fitVisibleBounds">定位当前图层</button>
        </div>
        <div class="map-layer-controls" aria-label="地图图层控制">
          <label><input v-model="layerVisibility.boundaries" type="checkbox"> 区域边界</label>
          <label v-if="canHeatmap"><input v-model="layerVisibility.heatmap" type="checkbox"> 区域热力</label>
          <label><input v-model="layerVisibility.facilities" type="checkbox"> 设施点位</label>
          <label v-if="mapData?.workOrders.features.length"><input v-model="layerVisibility.workOrders" type="checkbox"> 未结单工单</label>
          <label v-if="isAdmin && mapData?.dataQualityIssues.features.length"><input v-model="layerVisibility.quality" type="checkbox"> 坐标质量问题</label>
          <label class="layer-pending" title="等待 D7 风险预测数据接入"><input type="checkbox" disabled> 风险设施（待接入）</label>
          <label class="layer-pending" title="等待 D7 预警数据接入"><input type="checkbox" disabled> 预警对象（待接入）</label>
        </div>
        <div class="map-container">
          <div ref="mapElement" class="gis-map" role="region" aria-label="Leaflet 校园 GIS 地图"></div>
          <div v-if="!hasMapFeatures" class="map-empty" role="status">当前没有可绘制的空间要素。导入并发布经核验的校园边界或设施坐标后，地图将自动显示。</div>
        </div>
        <div class="map-legend">
          <span><i class="legend-facility"></i>设施</span>
          <span><i class="legend-work-order"></i>工单</span>
          <span v-if="isAdmin"><i class="legend-quality"></i>坐标质量问题</span>
          <span><i class="legend-boundary"></i>区域边界</span>
          <span><i class="legend-heat"></i>区域热力</span>
        </div>
        <p class="muted gis-map-note">地图仅使用本地 GeoJSON 和 Leaflet 矢量图层，不请求第三方在线地图瓦片；示意边界必须明确标注为课程演示数据。</p>
      </section>
      <aside class="panel gis-selection">
        <h2>空间要素详情</h2>
        <p v-if="!selected" class="muted">点击地图要素或下方列表查看详情。</p>
        <dl v-else>
          <template v-for="(value, key) in selected" :key="key">
            <dt>{{ key }}</dt><dd>{{ valueText(value) }}</dd>
          </template>
        </dl>
        <div class="feature-list">
          <h3>地图与列表联动</h3>
          <p v-if="!featureList.length" class="muted">当前授权范围内暂无设施或工单列表。</p>
          <button v-for="item in featureList" :key="item.key" class="feature-list-item" @click="focusFeature(item)">
            <span class="feature-kind">{{ item.kind }}</span>
            <strong>{{ item.title }}</strong>
            <small>{{ item.subtitle }}</small>
          </button>
        </div>
        <div v-if="isAdmin && mapData?.dataQualityIssues.features.length" class="quality-list">
          <h3>坐标质量问题</h3>
          <button v-for="(issue, index) in mapData.dataQualityIssues.features.slice(0, 8)" :key="issue.id ?? index"
            class="quality-item" @click="selectProperties({ ...issue.properties, featureId: issue.id })">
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
          <div><h3>故障事件趋势</h3><div ref="trendElement" class="echart-canvas" role="img" aria-label="故障事件趋势图"></div>
            <p v-if="!heatmapData.trend.length" class="muted chart-empty">当前周期暂无趋势数据。</p>
          </div>
          <div><h3>故障分类分布</h3><div ref="categoryElement" class="echart-canvas" role="img" aria-label="故障分类分布图"></div>
            <p v-if="!heatmapData.faultCategoryDistribution.length" class="muted chart-empty">当前周期暂无满足展示条件的分类数据。</p>
          </div>
        </div>
        <h3>区域排行</h3>
        <div class="table-wrap"><table>
          <thead><tr><th>区域 / 边界版本</th><th>故障事件</th><th>每百台故障率</th><th>未完成工单</th><th v-if="isAdmin">坐标有效率</th><th>热力等级</th></tr></thead>
          <tbody>
            <tr v-for="region in heatmapData.regions" :key="`${region.regionId}:${region.boundaryVersionId ?? 'none'}`" tabindex="0"
              @click="selectRegion(region)" @keydown.enter="selectRegion(region)">
              <td>
                <strong>{{ region.regionName }}</strong>
                <small>{{ region.boundaryVersion === null ? '未记录边界版本' : '边界 V' + region.boundaryVersion }}
                  · {{ region.currentBoundaryVersion ? (region.boundaryVersionId === null ? '当前无边界' : '当前版本') : '历史版本' }}</small>
              </td>
              <td>{{ region.eventCount === null ? (region.eventCountSuppressed ? '样本量较少' : '—') : region.eventCount }}</td>
              <td>{{ region.eventRatePer100Facilities === null ? '—' : region.eventRatePer100Facilities.toFixed(2) }}</td>
              <td>{{ region.openWorkOrderCount === null ? (region.openWorkOrderCountSuppressed ? '样本量较少' : '—') : region.openWorkOrderCount }}</td>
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
.gis-layout{display:grid;grid-template-columns:minmax(0,1fr) 320px;gap:16px;align-items:start}
.gis-map-panel{min-width:0}
.map-layer-controls{display:flex;flex-wrap:wrap;gap:8px 16px;padding:10px 0;color:#475569;font-size:12px}
.map-layer-controls label{display:flex;align-items:center;gap:5px;cursor:pointer}
.map-layer-controls input{accent-color:#2563eb}
.map-layer-controls .layer-pending{color:#94a3b8;cursor:not-allowed}
.map-container{position:relative}
.gis-map{height:540px;border-radius:10px;border:1px solid #cbd5e1;background-color:#f8fafc;background-image:linear-gradient(#e2e8f0 1px,transparent 1px),linear-gradient(90deg,#e2e8f0 1px,transparent 1px);background-size:32px 32px;overflow:hidden;z-index:0}
.gis-map .leaflet-container{width:100%;height:100%;background:transparent}
.map-empty{position:absolute;inset:0;z-index:500;display:grid;place-items:center;text-align:center;color:#64748b;pointer-events:none;padding:24px;background:rgba(248,250,252,.38)}
.map-legend{display:flex;gap:15px;flex-wrap:wrap;margin-top:12px;color:#475569;font-size:12px}
.map-legend span{display:flex;align-items:center;gap:6px}
.map-legend i{width:10px;height:10px;border-radius:50%;display:inline-block}
.legend-facility{background:#2563eb}.legend-work-order{background:#f59e0b}.legend-quality{background:#dc2626}
.legend-boundary{background:#cbd5e1;border:1px solid #64748b}.legend-heat{background:#60a5fa}
.gis-map-note{font-size:12px;margin-top:10px}
.gis-selection{min-height:180px;overflow-wrap:anywhere;max-height:680px;overflow-y:auto}
.gis-selection dl{display:grid;grid-template-columns:105px minmax(0,1fr);gap:8px;font-size:13px}
.gis-selection dt{color:#64748b}.gis-selection dd{margin:0;color:#0f172a}
.feature-list,.quality-list{border-top:1px solid #e2e8f0;margin-top:16px;padding-top:12px;display:grid;gap:7px}
.feature-list h3,.quality-list h3{font-size:14px}
.feature-list-item{display:grid;grid-template-columns:38px minmax(0,1fr);gap:2px 8px;text-align:left;background:#fff;border:1px solid #e2e8f0;border-radius:7px;padding:8px}
.feature-list-item strong{font-size:12px;overflow:hidden;text-overflow:ellipsis}
.feature-list-item small{grid-column:2;color:#64748b;font-size:11px}
.feature-kind{grid-row:span 2;color:#2563eb;font-size:11px}
.quality-item{text-align:left;background:#fff;border:1px solid #fecaca;color:#991b1b;padding:8px;border-radius:7px}
.gis-charts{display:grid;grid-template-columns:1fr 1fr;gap:18px;margin:12px 0 20px}
.gis-charts h3{font-size:14px}
.echart-canvas{width:100%;height:260px;min-width:0}
.chart-empty{margin-top:-10px;font-size:12px}
.secondary-button{background:#fff;border:1px solid #cbd5e1;border-radius:7px;padding:7px 10px;color:#334155}
@media(max-width:900px){.gis-layout{grid-template-columns:1fr}.gis-selection{min-height:0;max-height:none}.gis-charts{grid-template-columns:1fr}}
@media(max-width:600px){.gis-intro{align-items:flex-start;flex-direction:column}.gis-map{height:420px}}
</style>
