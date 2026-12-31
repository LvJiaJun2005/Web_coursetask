<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import campusReference from "./campusReference.json"
import RecordSearch from "./RecordSearch.vue"
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import {useRouter,onBeforeRouteLeave} from 'vue-router'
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
  gis, reportNearby, predictionRuns, faultAlerts,
  type GisFeature,
  type GisGeometry,
  type GisHeatmapData,
  type GisHeatmapRegion,
  type GisMapData,
} from '../api'
import { useAuth } from '../auth'

echarts.use([BarChart, LineChart, GridComponent, TooltipComponent, CanvasRenderer])

type LayerKey = 'boundaries' | 'heatmap' | 'facilities' | 'workOrders' | 'quality' | 'risk' | 'alerts'
type MapListItem = {
  key: string
  kind: string
  title: string
  subtitle: string
  feature: GisFeature
}

const auth = useAuth()
const period = ref('30d')
const metric = ref('MONTHLY_PER_100')
import {catalog as optionsApi, faultReports as faultApi, type RegionEntry,type FaultCategoryOption} from '../api'
const areas=ref<{id:number;name:string}[]>([])
const kinds=ref<RegionEntry[]>([])
const faults=ref<FaultCategoryOption[]>([])
onMounted(async()=>{
 const [a,k,f]=await Promise.allSettled([optionsApi.regions(),optionsApi.categories(),faultApi.options()])
 if(a.status==='fulfilled')areas.value=a.value.filter(x=>x.status==='ACTIVE')
 if(k.status==='fulfilled')kinds.value=k.value.filter(x=>x.status==='ACTIVE')
 if(f.status==='fulfilled')faults.value=f.value.data
})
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
  workOrders: true,
  risk: false,
  alerts: false,
  quality: false,
})

const canHeatmap = computed(() => ['BUSINESS_ADMIN', 'CAMPUS_USER'].includes(auth.session.roleCode ?? ''))
const isAdmin = computed(() => auth.session.roleCode === 'BUSINESS_ADMIN')
const facilityQuery = ref('')
const facilityCategory = ref('')
const facilityKinds = computed(() => [...new Set((mapData.value?.facilities.features ?? [])
  .map(f => String(f.properties?.categoryName || '未分类')))].sort((a,b) => a.localeCompare(b,'zh-CN')))
const showMine=ref(false)
const featureList = computed<MapListItem[]>(() => {
  if (!mapData.value) return []
  if(showMine.value && auth.session.roleCode==='CAMPUS_USER'){
    return mapData.value.workOrders.features.map(feature=>({
      key:'order-'+feature.id,kind:'工单',title:String(feature.properties?.workOrderNo),
      subtitle:String(feature.properties?.facilityName)+' · '+translated('status',feature.properties?.status),feature
    }))
  }
  const facilities = mapData.value.facilities.features.map(feature => ({
    key: 'facility-' + String(feature.id),
    kind: '设施',
    title: String(feature.properties?.name ?? feature.properties?.facilityNo ?? '未命名设施'),
    subtitle: String(feature.properties?.regionName ?? '') + ' · ' + String(feature.properties?.categoryName ?? ''),
    feature,
  }))
  const query = facilityQuery.value.trim().toLowerCase()
  return facilities.filter(({title, subtitle, feature}) =>
    (!facilityCategory.value || String(feature.properties?.categoryName || '未分类') === facilityCategory.value)
    && [title, subtitle, feature.properties?.facilityNo].join(' ').toLowerCase().includes(query))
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

const heatLabels:Record<string,string> = {
  LOW:'低热度', GUARDED:'较低热度', ELEVATED:'中等热度', HIGH:'高热度', CRITICAL:'极高热度',
  SUPPRESSED:'样本不足', NO_DATA:'暂无数据'
}
const orderColors: Record<string, string> = {
  PENDING_DISPATCH: '#f59e0b',
  DISPATCHED: '#ffe31a',
  IN_PROGRESS: '#0d9488',
  PENDING_ACCEPTANCE: '#8b5cf6',
  REWORKING: '#ea580c',
  CLOSED: '#64748b',
  TERMINATED: '#475569',
}

const router=useRouter()
const collapsed=ref(false)
const activeKey=ref('')
const picking=ref(false)
let highlight:L.CircleMarker|undefined
let pickRequest=0
const zh:Record<string,string>={
  ACTIVE:'在用',DISABLED:'停用',RETIRED:'退役',VERIFIED:'已核验',UNVERIFIED:'待核验',MISSING:'待补录',
  PENDING_DISPATCH:'待派单',DISPATCHED:'已派单',IN_PROGRESS:'维修中',PENDING_ACCEPTANCE:'待验收',REWORKING:'返修中',
  CLOSED:'已关闭',TERMINATED:'已终止',NORMAL:'普通',HIGH:'较高',URGENT:'紧急',OBSERVING:'观察中（数据不足）',PENDING:'等待首次预测',LOW:'低',MEDIUM:'中',CRITICAL:'严重',
  PENDING_CONFIRMATION:'待确认',CONFIRMED:'已确认',PROCESSING:'处理中',FACILITY_REPEAT_FAULT:'重复故障',FACILITY_HIGH_RISK:'高风险设施',
}
const fields:Record<string,string>={facilityNo:'设施编号',name:'名称',facilityName:'设施',categoryName:'设施分类',regionName:'校区',locationText:'位置',status:'状态',verification:'坐标',workOrderNo:'工单编号',priority:'优先级',faultCategoryName:'故障',createdAt:'创建时间',riskLevel:'风险等级',riskScore:'风险分',observationDays:'观察天数',activeAlerts:'未结预警',alertNo:'预警编号',alertType:'预警类型',eventCount:'故障次数',openWorkOrderCount:'未结工单'}
function translated(k:string,v:unknown){
  const text=String(v??'—')
  if(k==='createdAt') return new Date(text).toLocaleString()
  return zh[text]??text
}
function showPoint(pos:L.LatLng,props:Record<string,unknown>){
  if(!map)return
  map.closePopup()
  highlight?.remove()
  highlight=L.circleMarker(pos,{radius:15,weight:4,color:'#cf1a49',fillOpacity:0.08,interactive:false}).addTo(map)
  const box=document.createElement('div')
  box.className='pin-details'
  for(const [k,title] of Object.entries(fields)){
    if(!(k in props))continue
    const key=document.createElement('b'),val=document.createElement('span')
    key.textContent=title;val.textContent=translated(k,props[k]);box.append(key,val)
  }
  if(auth.session.roleCode==='CAMPUS_USER'){
    const button=document.createElement('button')
    button.textContent='在这里报修'
    button.onclick=()=>void pick(pos)
    box.append(button)
  }
  L.popup({offset:[0,-16],minWidth:245,maxWidth:320}).setLatLng(pos).setContent(box).openOn(map)
}
async function pick(pos:L.LatLng){
  if(!map)return
  picking.value=false
  const seq=++pickRequest
  const box=document.createElement('div')
  box.className='nearby-list'
  const popup=L.popup({minWidth:275,maxWidth:350}).setLatLng(pos).setContent(box).openOn(map)
  if(isAdmin.value){
    const add=document.createElement('button')
    add.textContent='在此新增设施'
    add.onclick=()=>void router.push({path:'/admin/facilities',query:{lat:pos.lat.toFixed(7),lng:pos.lng.toFixed(7)}})
    box.append(add);popup.update();return
  }
  box.textContent='正在查找附近设施…'
  try{
    const list=(await reportNearby(pos.lng,pos.lat)).data
    if(seq!==pickRequest)return
    box.textContent=list.length?'选择附近设施报修':'一公里内没有可上报的设施'
    for(const f of list){
      const b=document.createElement('button')
      b.textContent=f.name+' · '+f.distanceMeters+' 米 · '+f.locationText
      b.onclick=()=>void router.push({path:'/user/reports',query:{facility:f.id,region:f.regionId}})
      box.append(b)
    }
  }catch(e){box.textContent=errorMessage(e)}
  popup.update()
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

const campus = ref('main')
const campusNotice = ref('')
const campusExtents = new Map<string,L.LatLngBounds>()
let atlas: L.LayerGroup | undefined
let campusControl: L.Control.Layers | undefined
let generation = 0
function frameCampus() {
  const campusBounds = campusExtents.get(campus.value)
  if (map && campusBounds?.isValid()) {
    map.invalidateSize()
    map.fitBounds(campusBounds, { padding: [32, 34], animate: false, maxZoom: 18 })
  }
}
async function loadCampus() {
  const target = map
  if (!target) return
  const request = ++generation
  campusControl?.remove()
  target.closePopup()
  atlas?.eachLayer(layer => layer.remove())
  atlas?.remove()
  campusExtents.clear()
  selected.value = null
  campusNotice.value = '正在加载校园地图…'
  try {
    const sites = await Promise.all(['main','basic','fuxing'].map(async site => {
      const response = await fetch('/usst-' + site + '.geojson',{cache:'no-cache'})
      if (!response.ok) throw new Error()
      const features: GeoJSON.Feature[] = (await response.json()).features
      return features.map(f => ({...f,properties:{...f.properties,site}}))
    }))
    if (request !== generation || target !== map) return
    const data: GeoJSON.FeatureCollection = {type:'FeatureCollection',features:[...sites.flat(),...campusReference as GeoJSON.Feature[]]}
    atlas = L.layerGroup()
    campusControl = L.control.layers().addTo(target)
    const labels: Record<string,string> = {reference:'校图补充建筑（示意）',campus:'校界',green:'绿地',water:'水域',sport:'运动场',road:'道路',path:'步道',building:'建筑',housing:'住宅及宿舍',gate:'入口与门禁'}

    const colors: Record<string,string> = {
      campus:'#d5efd9', green:'#90ce97', water:'#88cef1', sport:'#63c6ad',
      road:'#ffda8e', path:'#ffffff', building:'#f6aa78', housing:'#a594de', reference:'#f4ab79', gate:'#086b64',
    }
    for (const [kind, color] of Object.entries(colors)) {
      const overlay = L.geoJSON(data, {
        pane: 'campus',
        attribution: '<a href="https://www.openstreetmap.org/copyright">© OpenStreetMap contributors</a>',
        filter: f => f.properties.kind === kind && (kind !== 'gate' || f.properties.inside),
        style: f => {
          const inside = f?.properties.inside
          const line = kind === 'road' || kind === 'path'
          return {
            color: line ? color : kind === 'campus' ? '#187665' : '#ffffff',
            weight: kind === 'road' ? 4 : kind === 'path' || kind === 'campus' ? 2 : 1,
            fillColor: inside ? color : '#cbd6df', fillOpacity: kind==='reference'?0.76:inside ? 0.94 : 0.58,
            dashArray:kind==='reference'?'4 3':undefined,
            opacity: inside ? 1 : 0.56,
          }
        },
        pointToLayer: (_, point) => L.circleMarker(point, { pane:'campus', radius:4, color:'#fff', weight:2, fillColor:color, fillOpacity:1 }),
        onEachFeature(f, item) {
          if (kind === 'campus') {
            const site = f.properties.site
            const bounds = campusExtents.get(site) ?? L.latLngBounds([])
            campusExtents.set(site,bounds.extend((item as L.Polygon).getBounds()))
          }
          item.on('click',(e:L.LeafletMouseEvent)=>{
            if(picking.value)return
            const tip=document.createElement('strong')
            tip.textContent=kind==='reference'?f.properties.name+' · 位置依据校园示意图估算':f.properties.name||labels[kind]
            L.popup().setLatLng(e.latlng).setContent(tip).openOn(target)
          })
          if (!f.properties.name) return
          const label = document.createElement('span')
          label.textContent = f.properties.name
          item.bindTooltip(label, { permanent: kind === 'campus', direction:'center', className: kind === 'campus' ? 'site-name' : '' })
        },
      })
      if (overlay.getLayers().length) {
        atlas.addLayer(overlay)
        overlay.addTo(target)
        campusControl.addOverlay(overlay, labels[kind])
      }
    }
    if (!campusExtents.get(campus.value)?.isValid()) throw new Error()
    campusNotice.value = ''
    frameCampus()
  } catch {
    if (request === generation) campusNotice.value = '校园地图加载失败，请重新选择校区或刷新。'
  }
}

function ensureMap() {
  if (map || !mapElement.value) return
  map = L.map(mapElement.value, {
    zoomControl: true,
    attributionControl: true,
    preferCanvas: false,
    minZoom: 2,
    maxZoom: 19,
    zoomSnap: 0.1,
    fadeAnimation: false,
  }).setView([31.2950161, 121.5506739], 16)
  map.on('click',e=>{if(picking.value)void pick(e.latlng)})
  map.on('popupclose',()=>{highlight?.remove();activeKey.value=''})
  map.createPane('campus').style.zIndex = '250'
  initialCampus = loadCampus()
  L.control.scale({ metric: true, imperial: false, position: 'bottomleft' }).addTo(map)
  const keys: LayerKey[] = ['boundaries', 'heatmap', 'facilities', 'workOrders', 'quality', 'risk', 'alerts']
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
  for (const key of ['risk','alerts'] as const) {
    if (layerVisibility.value[key]) layerGroups[key]?.eachLayer(layer => (layer as L.GeoJSON).bringToFront())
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
      layer.on('click', (e:L.LeafletMouseEvent) => {
        if(picking.value){void pick(e.latlng);return}
        L.DomEvent.stopPropagation(e.originalEvent)
        onFeatureClick(feature)
        showPoint(e.latlng,featureProperties(feature))
      })
    },
  })
}

function addHeatmapLayer() {
  if (!heatmapData.value) return
  const counts=heatmapData.value.density
  if(counts){
    const density=counts.map(a=>counts.reduce((n,b)=>n+b.weight*Math.exp(-Math.pow(L.latLng(a.lat,a.lng).distanceTo([b.lat,b.lng])/75,2)),0))
    const peak=Math.max(1,...density)
    counts.forEach((a,i)=>{
      const ratio=peak>1?(density[i]-1)/(peak-1):0
      const color='hsl('+Math.round(218*(1-ratio))+' 90% '+(54-12*ratio)+'%)'
      for(const radius of [85,60,38,19]){
        L.circle([a.lat,a.lng],{radius,stroke:false,fillColor:color,fillOpacity:radius===85?0.09:0.19,interactive:false}).addTo(layerGroups.heatmap!)
      }
    })
    return
  }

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
      if(key==='workOrders' && properties.status==='DISPATCHED'){
        return L.marker(latlng,{bubblingMouseEvents:false,title:'已派单',icon:L.divIcon({
          className:'dispatch-pin',iconSize:[20,20],
          html:'<span style="display:block;width:14px;height:14px;margin:3px;transform:rotate(45deg);background:'+color+';border:2px solid #674b05;box-shadow:0 0 0 2px white"></span>'
        })})
      }
      return L.circleMarker(latlng, {
        bubblingMouseEvents:false,
        radius: key === 'quality' ? 8 : key === 'workOrders' ? 7 : 6,
        color:key==='workOrders'?'#fff':color,
        fillColor: color,
        fillOpacity: 0.9,
        weight: 2,
      })
    },
    onEachFeature: (feature, layer) => {
      layer.on('click', (e:L.LeafletMouseEvent) => {
        if(picking.value){void pick(e.latlng);return}
        L.DomEvent.stopPropagation(e.originalEvent)
        onFeatureClick(feature)
        showPoint(e.latlng,featureProperties(feature))
      })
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

const riskPoints = ref<GisFeature[]>([])
const alertPoints = ref<GisFeature[]>([])
const overlayMessage = ref('')
async function loadRisk(data: GisMapData) {
  riskPoints.value = []
  alertPoints.value = []
  overlayMessage.value = ''
  if (!isAdmin.value || !data.facilities.features.length) return
  const visible = new Map(data.facilities.features.filter(f => f.geometry).map(f => [Number(f.id), f]))
  try {
    if (auth.session.permissions?.includes('PREDICTION_READ')) {
      const points = (await predictionRuns.mapRisk()).data
      for (const item of points) {
        const f = visible.get(Number(item.facilityId))
        if (f) riskPoints.value.push({ ...f, properties: { ...f.properties, riskLevel: item.riskLevel, riskScore: item.riskScore, observationDays: item.observationDays } })
      }
    }
  } catch (cause) {
    overlayMessage.value = '风险图层暂不可用：' + errorMessage(cause)
  }
  if (!auth.session.permissions?.includes('ALERT_READ')) return
  try {
    const seen = new Map<number,string[]>()
    for (let page=1; ;page++) {
    const alerts = (await faultAlerts.list(new URLSearchParams({ page:String(page),size:'100',targetType:'FACILITY' }))).data
    for (const item of alerts.items) {
      const f = visible.get(item.targetId)
      if (!f || ['IGNORED','RESOLVED'].includes(item.status)) continue
      const entries = seen.get(item.targetId) ?? []
      entries.push([item.alertNo,translated('alertType',item.alertType),translated('status',item.status)].join(' · '))
      seen.set(item.targetId,entries)
    }
    if (!alerts.items.length || page*100 >= alerts.total) break
    }
    for (const [id, entries] of seen) {
      const f = visible.get(id)!
      alertPoints.value.push({...f,properties:{...f.properties,activeAlerts:entries.join('；')}})
    }
  } catch (cause) {
    overlayMessage.value += '预警图层暂不可用：' + errorMessage(cause)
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
  addPointCollection('risk', {type:'FeatureCollection', features:riskPoints.value}, props =>
    ({ OBSERVING:'#64748b', LOW:'#059669', MEDIUM:'#d97706', HIGH:'#dc2626', CRITICAL:'#831843' }[String(props.riskLevel)] ?? '#64748b'))
  addPointCollection('alerts', {type:'FeatureCollection', features:alertPoints.value}, () => '#d61f57')
  addPointCollection('quality', mapData.value.dataQualityIssues, () => '#dc2626')

  applyLayerVisibility()
  map.invalidateSize()
  frameCampus()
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
  const g=item.feature.geometry
  if(g?.type==='Point' && map){
    const [x,y]=g.coordinates as number[]
    map.setView([y,x],19,{animate:false})
    showPoint(L.latLng(y,x),item.feature.properties??{})
    activeKey.value=item.key
  }else fitGeometry(g)
}

function selectedTimeRange(): { from: string; to: string } {
  if (period.value === 'custom') {
    if (!fromDate.value || !toDate.value) {
      throw new Error('自定义统计周期必须填写开始日期和结束日期。')
    }
    const from = new Date(fromDate.value + 'T00:00:00+08:00')
    const to = new Date(Date.parse(toDate.value + 'T00:00:00+08:00')+86400000)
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
    await loadRisk(mapResult.data)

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

  const {trend,period}=heatmapData.value
  // SQL groups by local calendar day; absent groups have no events. Explicit nulls are suppressed.
  const fmt=new Intl.DateTimeFormat('sv-SE',{timeZone:period.timeZone,year:'numeric',month:'2-digit',day:'2-digit'})
  const day=(date:string)=>Date.parse(fmt.format(new Date(date))+'T00:00:00Z')
  const counts=new Map(trend.map(r=>[day(r.bucket),r.eventCount]))
  const labels:string[]=[],values:(number|null)[]=[]
  const last=day(new Date(Date.parse(period.to)-1).toISOString())
  if(trend.length)for(let d=day(period.from);d<=last;d+=86400000){
    labels.push(new Date(d).toISOString().slice(0,10))
    values.push(counts.has(d)?counts.get(d)!:0)
  }
  trendChart?.setOption({
    animationDuration: 250,
    tooltip: { trigger: 'axis',formatter:(params:unknown)=>{
      const i=(params as {dataIndex:number}[])[0]?.dataIndex
      return i===undefined?'':labels[i]+'<br>故障事件　'+(values[i]===null?'未公开':values[i]+' 起')
    } },
    grid: { left: 42, right: 18, top: 22, bottom: 48, containLabel: true },
    xAxis: {
      type: 'category',
      data: labels.map(date=>date.slice(5)),
      axisLabel: { color: '#64748b', rotate: 25 },
      boundaryGap: false,
    },
    yAxis: { type: 'value', min: 0, minInterval: 1, axisLabel: { color: '#64748b' } },
    series: [{
      type:'line',connectNulls:true,silent:true,showSymbol:false,z:1,
      lineStyle:{type:'dashed',width:2,color:'#5382bb'},data:values,
    },{
      name: '故障事件',
      type: 'line',
      smooth: false,
      connectNulls: false,
      showSymbol: true,
      symbolSize: values.length>60?3:6,
      data: values,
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

let initialCampus: Promise<void> | undefined
onBeforeRouteLeave(()=>{
  if(!map||history.state?.current!==router.currentRoute.value.fullPath)return
  const {lat,lng}=map.getCenter()
  history.replaceState({...history.state,atlas:{
    user:auth.session.userId,lat,lng,zoom:map.getZoom(),site:campus.value,
    query:facilityQuery.value,category:facilityCategory.value,collapsed:collapsed.value,
    layers:{...layerVisibility.value},scroll:window.scrollY
  }},'')
})
onMounted(async () => {
  const saved=history.state?.atlas
  const restore=saved && saved.user===auth.session.userId
  if(restore){
    campus.value=saved.site
    collapsed.value=saved.collapsed
    facilityQuery.value=saved.query
    facilityCategory.value=saved.category
    Object.assign(layerVisibility.value,saved.layers)
  }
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
  await Promise.all([initialCampus,load()])
  if(restore&&map){
    map.setView([saved.lat,saved.lng],saved.zoom,{animate:false})
    window.scrollTo(0,saved.scroll)
  }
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
        
        <PageHeading>GIS 地图与区域热力分析</PageHeading>
        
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
      <label v-if="canHeatmap && period === 'custom'">结束日期（含当天）
        <input v-model="toDate" type="date">
      </label>
      <label v-if="canHeatmap">热力指标
        <select v-model="metric">
          <option value="MONTHLY_PER_100">月均每百台故障次数</option>
          <option value="EVENT_COUNT">故障事件总量</option>
          <option value="EVENT_RATE_PER_100">周期内每百台故障次数</option>
          <option value="OPEN_WORK_ORDERS">未完成工单数</option>
        </select>
      </label>
      <label>区域<select v-model="regionId"><option value="">全部授权区域</option>
        <option v-for="r in areas.length?areas:heatmapData?.regions.map(r=>({id:r.regionId,name:r.regionName}))" :key="r.id" :value="String(r.id)">{{r.name}}</option>
      </select></label>
      <label v-if="kinds.length">设施分类<select v-model="facilityCategoryId"><option value="">全部分类</option><option v-for="c in kinds" :key="c.id" :value="String(c.id)">{{c.name}}</option></select></label>
      <label v-if="faults.length">故障分类<select v-model="faultCategoryId"><option value="">全部分类</option><option v-for="c in faults" :key="c.id" :value="String(c.id)">{{c.name}}</option></select></label>
      <label>工单状态
        <select v-model="workOrderStatus">
          <option value="">未完结工单</option>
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
      <button class="secondary" :disabled="busy" @click="regionId=facilityCategoryId=faultCategoryId=workOrderStatus=facilityStatus=facilityQuery=facilityCategory='';period='30d';metric='MONTHLY_PER_100';load()">重置筛选</button>
    </section>

    <section v-if="mapData" class="gis-summary">
      <article><span>可见区域边界</span><strong>{{ mapData.summary.boundaryCount }}</strong></article>
      <article><span>可见设施</span><strong>{{ mapData.summary.facilityCount }}</strong></article>
      <article v-if="isAdmin"><span>坐标已核验</span><strong>{{ mapData.summary.verifiedFacilityCount ?? 0 }}</strong></article>
      <article><span>可见工单</span><strong>{{ mapData.summary.workOrderCount }}</strong></article>
      <article v-if="isAdmin"><span>待处理坐标问题</span><strong>{{ mapData.summary.openDataQualityIssueCount ?? 0 }}</strong></article>
    </section>

    <section class="gis-layout" :class="{collapsed}">
      <section class="panel gis-map-panel">
        <div class="map-title-row">
          <h2>校园空间分布</h2>
          <button v-if="(isAdmin&&auth.session.permissions?.includes('FACILITY_CREATE'))||auth.session.roleCode==='CAMPUS_USER'" @click="picking=!picking">{{picking?'请点选地图位置（取消）':isAdmin?'选点新增设施':'地图报修'}}</button>
          <button class="secondary-button" :aria-expanded="!collapsed" @click="collapsed=!collapsed">{{collapsed?'展开列表':'收起列表'}}</button>
          </div>
        <div class="map-position" role="group" aria-label="校区定位">
          <label class="site-picker">校区
            <select v-model="campus" aria-label="选择校区" @change="campusExtents.size ? frameCampus() : loadCampus()">
              <option value="main">军工路 · 南北校区（516、334 号）</option>
              <option value="basic">申江校区（基础学院） · 军工路 1100 号</option>
              <option value="fuxing">复兴路校区 · 复兴中路 1195 号</option>
            </select>
          </label>
          <button type="button" class="secondary-button" @click="frameCampus">校区全景</button>
          <button type="button" class="secondary-button" @click="fitVisibleBounds" title="定位全部业务数据">定位全部点位</button>
        </div>
        <div class="map-layer-controls" aria-label="地图图层控制"><strong>图层</strong>
          <label><input v-model="layerVisibility.boundaries" type="checkbox"> 区域边界</label>
          <label v-if="canHeatmap"><input v-model="layerVisibility.heatmap" type="checkbox"> 区域热力</label>
          <label><input v-model="layerVisibility.facilities" type="checkbox"> 设施点位</label>
          <label v-if="mapData?.workOrders.features.length"><input v-model="layerVisibility.workOrders" type="checkbox"> {{auth.session.roleCode==='CAMPUS_USER'?'我的工单':'工单'}}（{{mapData.workOrders.features.length}}）</label>
          <label v-if="isAdmin && mapData?.dataQualityIssues.features.length"><input v-model="layerVisibility.quality" type="checkbox"> 坐标质量问题</label>
          <template v-if="isAdmin">
            <label><input v-model="layerVisibility.risk" type="checkbox" :disabled="!riskPoints.length" :aria-label="riskPoints.length ? '风险设施' : '风险设施（待接入）'">风险设施（{{ riskPoints.length }}）</label>
            <label><input v-model="layerVisibility.alerts" type="checkbox" :disabled="!alertPoints.length" :aria-label="alertPoints.length ? '预警对象' : '预警对象（待接入）'">预警对象（{{ alertPoints.length }}）</label>
          </template>
        </div>
        <p v-if="overlayMessage" class="muted">{{ overlayMessage }}</p>
        <p v-if="layerVisibility.risk" class="muted">每台在用设施取最近一次成功的正式预测。灰色表示等待首次预测或数据不足，绿、橙、红、深红依次表示低、中、高、严重风险。</p>
        <div class="map-container">
          <div ref="mapElement" class="gis-map" :class="{picking}" role="region" aria-label="Leaflet 校园 GIS 地图"></div>
          <div v-if="campusNotice" class="atlas-status" role="status">{{ campusNotice }}</div>
        </div>
        <div class="map-legend">
          <span><i style="background:#f6aa78"></i>建筑</span>
          <span><i style="background:#a594de"></i>住宅及宿舍</span>
          <span><i style="background:#63c6ad"></i>运动场</span>
          <span><i style="background:#ffda8e"></i>道路</span>
          <span><i style="background:#086b64"></i>入口</span>
        </div>
        <div class="map-legend dots">
          <span><i style="background:#2563eb"></i>设施</span>
          <template v-if="layerVisibility.workOrders && mapData?.workOrders.features.length">
            <strong>工单</strong><span v-for="(color,key) in orderColors" :key="key"><i :style="{background:color}" :class="{diamond:key==='DISPATCHED'}"></i>{{zh[key]}}</span>
          </template>
          <span v-if="layerVisibility.heatmap">{{ heatmapData?.density?.length ? '故障密度' : '当前范围内暂无可展示的密度数据' }} <template v-if="heatmapData?.density?.length">低 <em class="ramp"></em> 高</template></span>
        </div>
        <p v-if="!hasMapFeatures" class="muted map-empty">当前没有可绘制的空间要素。可切换校区浏览底图。</p>
        <p v-if="!hasMapFeatures" class="muted">地图仅使用本地 GeoJSON 和 Leaflet 矢量图层。</p>
      </section>
      <aside v-show="!collapsed" class="panel gis-selection">
        <div class="facility-toolbar">
          <button v-if="auth.session.roleCode==='CAMPUS_USER'" class="secondary" @click="showMine=!showMine;if(showMine)layerVisibility.workOrders=true">{{showMine?'返回设施列表':'我的工单（'+(mapData?.workOrders.features.length??0)+'）'}}</button>
          <div class="list-heading"><h3>{{showMine?'我的工单':'设施列表'}} · {{ featureList.length }} 项</h3>
          <button class="secondary" v-if="facilityQuery||facilityCategory" @click="facilityQuery='';facilityCategory=''">清除筛选</button></div>
          <input v-if="!showMine" v-model="facilityQuery" type="search" aria-label="搜索设施" placeholder="仅筛选列表 · 名称、编号或校区">
          <select v-if="!showMine" v-model="facilityCategory" aria-label="设施种类">
            <option value="">全部设施种类</option>
            <option v-for="kind in facilityKinds" :key="kind" :value="kind">{{ kind }}</option>
          </select>
        </div>
        <div class="facility-results">
        <div class="feature-list">

          <p v-if="!featureList.length" class="muted">{{showMine?'当前筛选范围内暂无与你上报的故障相关的工单。':'没有符合条件的设施。'}}</p>
          <button v-for="item in featureList" :key="item.key" class="feature-list-item" :class="{chosen:activeKey===item.key}" @click="focusFeature(item)">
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
        </div>
      </aside>
    </section>

    <template v-if="canHeatmap && heatmapData">
      <section class="panel">
        <div class="section-head"><div><h2>区域热力统计</h2><p v-if="heatmapData.metric === 'MONTHLY_PER_100'" class="muted">月均每百台故障次数 = 故障事件数 ÷ 在用设施数 × 100 × 30 ÷ 统计天数</p></div></div>
        <div class="heat-summary">
          <div><span>{{ heatmapData.summary.metricLabel }}</span><strong>{{ heatmapData.summary.totalMetricValue ?? '数据不足' }}</strong></div>
          <div><span>样本不足区域</span><strong>{{ heatmapData.summary.suppressedRegionCount }}</strong></div>
          <div v-if="isAdmin"><span>坐标有效率</span><strong>{{ heatmapData.summary.coordinateCoveragePercent ?? '—' }}%</strong></div>
          <div><span>统计口径</span><strong>{{ heatmapData.summary.unit }}</strong></div>
        </div>
        <div class="gis-charts">
          <div><h3>故障事件趋势</h3><div ref="trendElement" class="echart-canvas" role="img" aria-label="故障事件趋势图"></div>
            <p v-if="!heatmapData.trend.length" class="muted chart-empty">当前周期暂无趋势数据。</p>
            <p v-else-if="heatmapData.trend.every(r=>r.eventCount===null)" class="muted">本期没有可公开的单日故障数。</p>
            <p v-else-if="heatmapData.trend.some(r=>r.eventCount===null)" class="muted">虚线连接公开数据点，期间的单日数量未公开。</p>
          </div>
          <div><h3>故障分类分布</h3><div ref="categoryElement" class="echart-canvas" role="img" aria-label="故障分类分布图"></div>
            <p v-if="!heatmapData.faultCategoryDistribution.length" class="muted chart-empty">当前周期暂无满足展示条件的分类数据。</p>
          </div>
        </div>
        <h3>区域排行</h3>
        <div class="table-wrap"><RecordSearch><table>
          <thead><tr><th>区域 / 边界版本</th><th>故障事件</th><th>{{ heatmapData.metric === 'MONTHLY_PER_100' ? '月均每百台故障次数' : '周期内每百台故障次数' }}</th><th>未完成工单</th><th v-if="isAdmin">坐标有效率</th><th>热力等级</th></tr></thead>
          <tbody>
            <tr v-for="region in heatmapData.regions" :key="`${region.regionId}:${region.boundaryVersionId ?? 'none'}`" tabindex="0"
              @click="selectRegion(region)" @keydown.enter="selectRegion(region)">
              <td>
                <strong>{{ region.regionName }}</strong>
                <small>{{ region.boundaryVersion === null ? '未记录边界版本' : '边界 V' + region.boundaryVersion }}
                  · {{ region.currentBoundaryVersion ? (region.boundaryVersionId === null ? '当前无边界' : '当前版本') : '历史版本' }}</small>
              </td>
              <td>{{ region.eventCount === null ? (region.eventCountSuppressed ? '样本量较少' : '—') : region.eventCount }}</td>
              <td>{{ (heatmapData.metric === 'MONTHLY_PER_100' ? region.monthlyPer100 : region.eventRatePer100Facilities)?.toFixed(2) ?? '—' }}</td>
              <td>{{ region.openWorkOrderCount === null ? (region.openWorkOrderCountSuppressed ? '样本量较少' : '—') : region.openWorkOrderCount }}</td>
              <td v-if="isAdmin">{{ region.coordinateCoveragePercent == null ? '—' : region.coordinateCoveragePercent + '%' }}</td>
              <td><span class="heat-tag" :data-level="region.heatLevel">{{ heatLabels[region.heatLevel] ?? '暂无数据' }}</span></td>
            </tr>
          </tbody>
        </table></RecordSearch></div>
      </section>
    </template>
  </section>
</template>

<style scoped>
.heat-tag{display:inline-block;padding:4px 10px;border-radius:7px;white-space:nowrap;font-weight:600;background:#edf1f6;color:#475569}
.heat-tag[data-level=LOW]{background:#e1edff;color:#194f9e}
.heat-tag[data-level=GUARDED]{background:#d9f6ef;color:#11685e}
.heat-tag[data-level=ELEVATED]{background:#fff1c6;color:#805509}
.heat-tag[data-level=HIGH]{background:#ffe5ce;color:#a04310}
.heat-tag[data-level=CRITICAL]{background:#ffe1e6;color:#aa1436}
.gis-page{display:grid;grid-template-columns:minmax(0,1fr);gap:16px}
.gis-page>* , .gis-charts>*{min-width:0}.gis-page .section-head{display:flex;align-items:center;gap:8px;flex-wrap:wrap}.gis-page .table-wrap{overflow:auto}.gis-intro{display:flex;align-items:center;justify-content:space-between;gap:18px}
.gis-intro h1{margin:5px 0}
.gis-filters{display:flex;align-items:end;gap:12px;flex-wrap:wrap}
.gis-filters label{display:grid;gap:5px;min-width:145px;color:#475569;font-size:13px}
.gis-filters input,.gis-filters select{min-height:36px;border:1px solid #cbd5e1;border-radius:7px;padding:6px 9px;background:#fff}
.gis-summary,.heat-summary{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:10px}
.gis-summary article,.heat-summary>div{background:#fff;border:1px solid #e2e8f0;border-radius:10px;padding:13px;display:grid;gap:6px}
.gis-summary span,.heat-summary span{font-size:12px;color:#64748b}
.gis-summary strong,.heat-summary strong{font-size:22px;color:#0f172a}
.gis-layout{display:grid;grid-template-columns:minmax(0,1fr) 360px;gap:16px;align-items:stretch}
.gis-map-panel{min-width:0}
.map-layer-controls{display:flex;flex-wrap:wrap;gap:8px 16px;padding:10px 0;color:#475569;font-size:12px}
.map-layer-controls label{display:flex;align-items:center;gap:5px;cursor:pointer}
.map-layer-controls input{accent-color:#2563eb}
.map-layer-controls .layer-pending{color:#94a3b8;cursor:not-allowed}
.map-container{position:relative}
.site-picker{display:flex;align-items:center;gap:10px;font-weight:600;flex-wrap:wrap}
.site-picker select{border:1px solid #a6c9bf;border-radius:9px;background:#f2faf7;color:#115c50;padding:10px;max-width:100%}
.gis-map :deep(.site-name){color:#164d42;background:#fffffff0;border:0;border-radius:20px;font-weight:700;padding:5px 12px;box-shadow:0 2px 8px #153c3426}
.gis-map{height:clamp(540px,71vh,900px);border-radius:12px;background:#eef2f5;overflow:hidden;z-index:0}
.gis-map .leaflet-container{width:100%;height:100%;background:transparent}
.atlas-status{position:absolute;inset:0;z-index:500;display:grid;place-items:center;text-align:center;color:#64748b;pointer-events:none;padding:24px;background:rgba(248,250,252,.38)}
.map-legend{display:flex;gap:15px;flex-wrap:wrap;margin-top:12px;color:#475569;font-size:12px}
.map-legend span{display:flex;align-items:center;gap:6px}
.map-legend i{width:10px;height:10px;border-radius:50%;display:inline-block}
.legend-facility{background:#2563eb}.legend-work-order{background:#f59e0b}.legend-quality{background:#dc2626}
.legend-boundary{background:#cbd5e1;border:1px solid #64748b}.legend-heat{background:#60a5fa}
.gis-map-note{font-size:12px;margin-top:10px}
.gis-selection{min-height:0;contain:size;display:flex;flex-direction:column;overflow-wrap:anywhere}
.facility-toolbar{display:grid;gap:8px;padding-bottom:12px}
.facility-toolbar h3{margin:0}
.facility-results{overflow-y:auto;min-height:0;scrollbar-gutter:stable}
.gis-selection .feature-list{margin-top:0}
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
@media(max-width:900px){.gis-layout{grid-template-columns:minmax(0,1fr)}.gis-selection{min-height:0;max-height:none}.gis-charts{grid-template-columns:minmax(0,1fr)}}
@media(max-width:600px){.gis-intro{align-items:flex-start;flex-direction:column}.gis-map{height:420px}}
.gis-layout.collapsed{grid-template-columns:minmax(0,1fr)}
.gis-page .map-layer-controls label{display:inline-flex;flex:none;white-space:nowrap;align-items:center;border:1px solid #d6e4e5;border-radius:8px;padding:7px 10px}
.gis-page .map-layer-controls label:has(:checked){background:#e5f6f2;border-color:#a6dace}
.gis-page .map-layer-controls input{width:15px;height:15px;margin:0;accent-color:#08786b}
.gis-page .map-legend i{width:12px;height:12px;display:inline-block;border-radius:2px}
.gis-page .dots i{border-radius:50%}
.gis-page .feature-list-item{background:white;color:#123344}
.gis-page .feature-list-item.chosen{background:#fff2e6;border-color:#ec6b3b}
.gis-page .dots i.diamond{border-radius:0;transform:rotate(45deg);border:2px solid #674b05;margin-right:5px}
.ramp{width:110px;height:10px;border-radius:8px;background:linear-gradient(90deg,#2563eb,#0acba2,#ffd133,#d9122b)}
.gis-map :deep(.pin-details){display:grid;grid-template-columns:72px 1fr;gap:7px;font-size:13px}
.gis-map :deep(.pin-details > button){
  grid-column:1/-1;
  justify-self:center;
  min-width:144px;
  padding:10px 24px;
  margin-top:10px;
  white-space:nowrap;
  font-size:14px;
}
.gis-map :deep(.pin-details b){color:#597382}
.gis-map :deep(.nearby-list){display:grid;gap:8px}
.gis-map :deep(.nearby-list button){text-align:left;background:#e6f5f2;color:#0f534d}
.gis-map.picking,.gis-map.picking :deep(canvas){cursor:crosshair}
.list-heading{display:flex;align-items:center;justify-content:space-between;gap:12px;min-height:40px}.list-heading button{padding:6px 12px}

.map-title-row,.map-position,.gis-map-panel .site-picker{display:flex;align-items:center;gap:14px;flex-wrap:nowrap}
.map-title-row{margin-bottom:18px}
.map-title-row h2{margin:0 auto 0 0;font-size:19px;color:var(--ink)}
.map-title-row button,.map-position button,.map-position select{height:40px;margin:0;white-space:nowrap;padding:0 15px;border-radius:8px;font-size:14px}
.map-position{border-top:1px solid var(--line);padding-top:16px}
.map-position .site-picker{flex:1;min-width:0;margin:0;white-space:nowrap;font-size:14px}
.map-position select{flex:1;min-width:0;padding:0 10px}
.gis-map-panel .map-layer-controls{align-items:center;gap:10px 12px;padding:14px 0 18px 42px;position:relative}
.map-layer-controls strong{position:absolute;left:0;top:22px;color:var(--ink);font-size:14px}
.gis-map-panel .map-layer-controls label{margin:0;min-height:34px;font-size:13px}
</style>
