<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import Pager from "./Pager.vue"
import HistoryTimeline from "./HistoryTimeline.vue"
import DetailDialog from "./DetailDialog.vue"
import { computed, onMounted, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { catalog, errorMessage, type Facility, type RegionEntry, type CategoryEntry } from '../api'
const route=useRoute(), management=computed(()=>route.meta.management===true)
const items=ref<Facility[]>([]), regions=ref<RegionEntry[]>([]), categories=ref<CategoryEntry[]>([])
const query=ref(''), regionFilter=ref(''), categoryFilter=ref(''), statusFilter=ref(''), page=ref(1),total=ref(0)
const error=ref(''), notice=ref(''), busy=ref(false), history=ref<unknown>(null)
const mode=ref<'create'|'edit'|'location'|'status'|'replace'|null>(null), selected=ref<Facility|null>(null)
const form=ref({name:'',categoryId:'',regionId:'',locationText:'',installedOn:'',department:'',note:'',publicVisible:false,
  longitude:'',latitude:'',source:'',collectedAt:'',accuracy:'',verified:false,status:'ACTIVE',reason:'',confirmed:false})
let key=''
const statusText:Record<string,string>={ACTIVE:'在用',DISABLED:'停用',RETIRED:'退役'}
const verifyText:Record<string,string>={VERIFIED:'已核实',UNVERIFIED:'待核实',MISSING:'待补录'}
import {useFilters} from '../draft'
const rememberFilters=useFilters('facilities',[regionFilter,categoryFilter,statusFilter],!!Object.keys(route.query).length)
async function load(p=1){
  error.value='';items.value=[];total.value=0
  try{
    const params=new URLSearchParams({view:management.value?'management':'public',page:String(p),size:'20'})
    if(query.value.trim())params.set('q',query.value.trim())
    if(regionFilter.value)params.set('regionId',regionFilter.value)
    if(categoryFilter.value)params.set('categoryId',categoryFilter.value)
    if(statusFilter.value&&management.value)params.set('status',statusFilter.value)
    const result=await catalog.facilities(params);rememberFilters();items.value=result.items;total.value=result.total;page.value=result.page
  }catch(e){error.value=errorMessage(e)}
}
async function init(){
  mode.value=null;history.value=null
  regions.value=[];try{categories.value=await catalog.categories()}catch(e){error.value=errorMessage(e)}
  if(management.value)try{regions.value=await catalog.regions()}catch{ /* list is separately authorized */ }
  await load()
  if(management.value && route.query.lat && route.query.lng){
    open('create')
    setPoint(Number(route.query.lng),Number(route.query.lat))
  }
}
function setPoint(lng:number,lat:number){
  if(!Number.isFinite(lat)||!Number.isFinite(lng))return
  Object.assign(form.value,{longitude:lng.toFixed(7),latitude:lat.toFixed(7),accuracy:'地图选点，待现场核验',verified:false,source:'校园地图选点',collectedAt:new Date(Date.now()-new Date().getTimezoneOffset()*60000).toISOString().slice(0,16)})
}
function open(kind:NonNullable<typeof mode.value>,item:Facility|null=null){
  mode.value=kind;selected.value=item;history.value=null;notice.value='';error.value='';key=crypto.randomUUID()
  form.value={name:item?.name??'',categoryId:item?String(item.categoryId):'',regionId:item?.regionId?String(item.regionId):'',
    locationText:item?.locationText??'',installedOn:item?.installedOn??'',department:item?.responsibleDepartment??'',note:item?.internalNote??'',
    publicVisible:item?.publicVisible??false,longitude:item?.longitude==null?'':String(item.longitude),latitude:item?.latitude==null?'':String(item.latitude),
    source:item?.source??'',collectedAt:'',accuracy:item?.accuracyNote??'',verified:false,
    status:item?.status==='ACTIVE'?'DISABLED':'ACTIVE',reason:'',confirmed:false}
}
function location(){
  const f=form.value,hasLon=String(f.longitude).trim()!=='',hasLat=String(f.latitude).trim()!==''
  if(hasLon!==hasLat)throw new Error('经纬度须同时填写或同时留空。')
  const longitude=hasLon?Number(f.longitude):null,latitude=hasLat?Number(f.latitude):null
  if(longitude!==null&&(!Number.isFinite(longitude)||Math.abs(longitude)>180||latitude===null||!Number.isFinite(latitude)||Math.abs(latitude)>90))throw new Error('经纬度不符合 WGS84 范围。')
  if(hasLon&&(!f.source.trim()||!f.collectedAt))throw new Error('填写坐标时须填写数据来源、采集时间。')
  return {longitude,latitude,source:f.source.trim()||'NOT_COLLECTED',collectedAt:f.collectedAt?new Date(f.collectedAt).toISOString():null,accuracyNote:f.accuracy||null,verified:f.verified}
}
function metadata(){
  const f=form.value
  return {name:f.name,categoryId:Number(f.categoryId),locationText:f.locationText,installedOn:f.installedOn||null,
    responsibleDepartment:f.department,internalNote:f.note||null,publicVisible:f.publicVisible,reason:f.reason}
}
async function submit(){
  if(busy.value)return
  busy.value=true;error.value='';notice.value=''
  const s=selected.value,f=form.value
  try{
    if(mode.value==='create')await catalog.facilityCreate({...metadata(),regionId:Number(f.regionId),location:location()},key)
    else if(s&&s.rowVersion!==undefined){
      if(mode.value==='edit')await catalog.facilityEdit(s.id,s.rowVersion,metadata())
      else if(mode.value==='location')await catalog.facilityLocation(s.id,s.rowVersion,{regionId:Number(f.regionId),locationText:f.locationText,location:location(),reason:f.reason},key)
      else if(mode.value==='status')await catalog.facilityStatus(s.id,s.rowVersion,{status:f.status,reason:f.reason,confirmed:f.confirmed})
      else if(mode.value==='replace')await catalog.facilityReplace(s.id,s.rowVersion,{facility:{...metadata(),regionId:Number(f.regionId),location:location()},reason:f.reason,confirmed:f.confirmed},key)
    }
    mode.value=null;await load();notice.value='服务器已保存设施档案操作。'
  }catch(e){error.value=e instanceof Error&&!(e instanceof TypeError)&&!('status' in e)?e.message:errorMessage(e)}
  finally{busy.value=false}
}
async function showHistory(item:Facility){
  error.value='';mode.value=null;history.value=null
  try{history.value=await catalog.facilityHistory(item.id)}catch(e){error.value=errorMessage(e)}
}
onMounted(init)
watch(management,init)
</script>
<template>
<section class="panel">
  <div class="section-head"><div><span class="eyebrow">公共设施</span><PageHeading>{{management?'设施档案':'公开设施查询'}}</PageHeading></div><button v-if="management" @click="open('create')">新增设施</button></div>
  <p v-if="error" role="alert" class="error">{{error}}</p><p v-if="notice" role="status" class="notice">{{notice}}</p>
  <form class="filters" @submit.prevent="load(1)"><label>名称或编号<input data-guide-field="query" v-model="query" maxlength="120"></label><label>设施分类<select v-model="categoryFilter"><option value="">全部</option><option v-for="c in categories" :key="c.id" :value="String(c.id)">{{c.name}}</option></select></label>
    <label v-if="management">区域<select v-model="regionFilter"><option value="">全部授权区域</option><option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
    <label v-if="management">生命周期<select v-model="statusFilter"><option value="">全部</option><option v-for="(name,code) in statusText" :key="code" :value="code">{{name}}</option></select></label><button>查询</button><button type="button" class="secondary" @click="categoryFilter=regionFilter=statusFilter=query='';load(1)">重置筛选</button></form>
  <div class="table-wrap"><table><thead><tr><th>编号 / 名称</th><th>分类 / 区域</th><th>位置</th><th>状态</th><th v-if="management">管理信息</th><th v-if="management">操作</th></tr></thead>
    <tbody><tr v-for="f in items" :key="f.id"><td><strong>{{f.facilityNo}}</strong><br>{{f.name}}</td><td>{{f.categoryName}}<br>{{f.regionName}}</td>
      <td>{{f.locationText}}<br><small>{{verifyText[f.verification]??f.verification}}</small><template v-if="f.longitude!==null&&f.latitude!==null"><br><small>{{f.longitude.toFixed(5)}}，{{f.latitude.toFixed(5)}}</small></template><template v-if="management&&f.qualityIssue"><br><small>{{f.qualityIssue}}</small></template></td>
      <td><span class="tag" :data-state="f.status">{{statusText[f.status]}}</span></td><td v-if="management">{{f.responsibleDepartment}}<br>{{f.publicVisible?'已公开':'未公开'}}<br>{{f.installedOn||'未填安装日期'}}</td>
      <td v-if="management" class="asset-actions"><details><summary>管理设施</summary><div><template v-if="f.status!=='RETIRED'"><button class="secondary" @click="open('edit',f)">编辑档案</button><button class="secondary" @click="open('location',f)">位置变更</button><button class="secondary" @click="open('status',f)">状态变更</button><button class="secondary" @click="open('replace',f)">更换设施</button></template><button class="secondary" @click="showHistory(f)">历史记录</button></div></details></td>
    </tr><tr v-if="!items.length"><td :colspan="management?6:4">没有可显示设施</td></tr></tbody></table></div>
  <Pager :page="page" :total="total" @change="load" />
  <DetailDialog v-if="management&&mode" @close="mode=null"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p><button type="button" class="secondary" @click="mode=null">关闭</button></section><section v-if="management&&mode" class="editor"><h2>{{{create:'新增设施',edit:'编辑档案',location:'位置变更',status:'状态变更',replace:'更换设施'}[mode]}}</h2>
    <form @submit.prevent="submit">
      <template v-if="mode==='create'||mode==='edit'||mode==='replace'">
        <label>设施名称<input data-guide-field="form-name" v-model="form.name" required maxlength="120"></label>
        <label>设施分类<select id="facility-category-input" aria-label="设施分类" data-guide-field="form-categoryId" v-model="form.categoryId" required><option value="">请选择</option><option v-if="selected&&!categories.some(c=>c.id===selected?.categoryId)" :value="String(selected.categoryId)">{{selected.categoryName}}（历史分类）</option><option v-for="c in categories" :key="c.id" :value="String(c.id)">{{c.name}}</option></select></label>
        <label>安装日期<input data-guide-field="form-installedOn" v-model="form.installedOn" type="date"></label><label>责任部门<input data-guide-field="form-department" v-model="form.department" required maxlength="120"></label>
        <label>内部备注<textarea v-model="form.note" maxlength="1000"></textarea></label><label class="check"><input type="checkbox" data-guide-field="form-publicVisible" v-model="form.publicVisible">允许公开设施信息</label>
      </template>
      <template v-if="mode!=='status'">
        <label v-if="mode!=='edit'">管理区域<select id="facility-region-input" aria-label="管理区域" data-guide-field="form-regionId" v-model="form.regionId" :disabled="mode==='replace'" required><option value="">请选择末级区域</option><option v-for="r in regions.filter(r=>r.leaf)" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
        <label>文字位置<input data-guide-field="form-locationText" v-model="form.locationText" required maxlength="300"></label>
      </template>
      <template v-if="mode==='create'||mode==='location'||mode==='replace'">
        <p class="muted">坐标可留空，保留待补录状态。核实须满足有效校园及所属区域边界。</p>
        <label>经度<input data-guide-field="form-longitude" v-model="form.longitude" type="number" min="-180" max="180" step="any"></label><label>纬度<input data-guide-field="form-latitude" v-model="form.latitude" type="number" min="-90" max="90" step="any"></label>
        <label>坐标来源<input data-guide-field="form-source" v-model="form.source" maxlength="200"></label><label>采集时间<input data-guide-field="form-collectedAt" v-model="form.collectedAt" type="datetime-local"></label><label>精度说明<input data-guide-field="form-accuracy" v-model="form.accuracy" maxlength="300"></label><label class="check"><input type="checkbox" data-guide-field="form-verified" v-model="form.verified">申请核实坐标</label>
      </template>
      <label v-if="mode==='status'">目标状态<select data-guide-field="form-status" v-model="form.status"><option v-if="selected?.status==='DISABLED'" value="ACTIVE">恢复在用</option><option v-if="selected?.status==='ACTIVE'" value="DISABLED">停用</option><option value="RETIRED">退役（不可恢复）</option></select></label>
      <label>变更原因<input data-guide-field="form-reason" v-model="form.reason" maxlength="1000" required></label>
      <label v-if="mode==='status'||mode==='replace'" class="check"><input type="checkbox" data-guide-field="form-confirmed" v-model="form.confirmed" required>我确认执行上述变更</label>
      <div class="actions"><button :disabled="busy">提交设施操作</button><button type="button" class="secondary" @click="mode=null">取消</button></div>
    </form>
  </section></DetailDialog>
  <DetailDialog v-if="management&&history!==null" @close="history=null"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p></section><section v-if="management&&history!==null" class="editor"><div class="section-head"><h2>设施历史（各类最近 100 条）</h2><button class="secondary" @click="history=null">关闭历史</button></div><HistoryTimeline :history="history" /></section></DetailDialog>
</section>
</template>
<style scoped>.catalog-history{white-space:pre-wrap;overflow-wrap:anywhere;max-height:500px;overflow:auto}</style>
