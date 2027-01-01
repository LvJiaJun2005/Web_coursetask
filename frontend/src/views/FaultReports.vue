<script setup lang="ts">
import {useDraft,bindDraft} from '../draft'
import {mark} from '../fieldErrors'
import PageHeading from "./PageHeading.vue"
import AttachmentPreview from "./AttachmentPreview.vue"
import Pager from "./Pager.vue"
import RecordSearch from "./RecordSearch.vue"
import DetailDialog from "./DetailDialog.vue"
import { computed, onMounted, ref, watch } from 'vue'
import { useAuth } from '../auth'
import { catalog, faultReports, errorMessage, ApiError, type Facility, type RegionEntry, type ReportRegion,
  type FaultCategoryOption, type FaultReportCreate, type FaultReportDetail, type FaultReportStatus, type FaultReportSummary,
  type FaultReportReview, type FaultReportAttachment, workOrders,
  type WorkOrderCandidate } from '../api'

import {useRoute,useRouter} from 'vue-router'
const statusNames:Record<string,string>={
  PENDING_DISPATCH:'待派发',DISPATCHED:'已派发',IN_PROGRESS:'维修中',
  PENDING_ACCEPTANCE:'待验收',REWORKING:'返修中',CLOSED:'已结单',
  CANCELLED:'已取消',TERMINATED:'已终止'
}
const router=useRouter()
const otherOrders=ref<import('../api').WorkOrderPage['items']>([])
async function compareDevice(report:import('../api').FaultReportDetail){
  const facility=report.verifiedFacilityId??report.originalFacilityId
  if(!facility)return
  const q=report.verifiedFacilityNo||report.originalFacilityNo||''
  const rows:import('../api').WorkOrderPage['items']=[]
  for(let page=1;;page++){
    const {data}=await workOrders.list(new URLSearchParams({q,page:String(page),size:'50'}))
    if(detail.value?.id!==report.id)return
    rows.push(...data.items.filter(x=>x.facilityId===facility&&['PENDING_DISPATCH','DISPATCHED','IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING'].includes(x.status)&&!duplicateCandidates.value.some(c=>c.workOrderId===x.id)))
    if(!data.items.length||page*data.size>=data.total)break
  }
  otherOrders.value=rows
}
const route=useRoute()
const assetType=ref('')
const allFaults=ref(false)
const matchingFacilities=computed(()=>facilities.value.filter(f=>f.categoryName===assetType.value&&(String(f.id)===form.value.facilityId||[f.name,f.facilityNo,f.locationText].join(" ").toLowerCase().includes(facilitySearch.value.toLowerCase()))))
const suggestions:Record<string,RegExp>={路灯:/照明|灯具|线路|开关/,路面:/路面|井盖/,消防设施:/设备损坏|标识|开关/,排水口:/管道|排水/,垃圾桶:/垃圾|污损/,安防设施:/画面|离线|线路/,休闲座椅:/座椅|污损/,指示牌:/标牌|标识|污损/}
const recommended=computed(()=>{
  const rule=suggestions[assetType.value]
  if(!rule||allFaults.value||form.value.facilityMode!=='facility')return leafCategories.value
  const matches=leafCategories.value.filter(c=>rule.test(c.name)||c.name==='其他异常')
  return matches.length?matches:leafCategories.value
})
const auth=useAuth()
const isAdmin=computed(()=>auth.session.roleCode==='BUSINESS_ADMIN')
const regions=ref<Array<RegionEntry|ReportRegion>>([])
const facilityCategories=ref<Array<{id:number;code:string;name:string;status?:string}>>([])
const categoryOptions=ref<FaultCategoryOption[]>([])
const facilities=ref<Facility[]>([])
const items=ref<FaultReportSummary[]>([])
const page=ref(1),total=ref(0),filterRegion=ref(''),filterStatus=ref(route.query.status==='TODO'?'TODO':route.query.status==='PENDING_REVIEW'?'PENDING_REVIEW':''),query=ref('')
const busy=ref(false),error=ref(''),notice=ref('')
const detail=ref<FaultReportDetail|null>(null)
const form=ref({regionId:'',facilityMode:'facility' as 'facility'|'location',facilityId:'',facilityCategoryId:'',
  categoryVersionId:'',observedAt:'',locationText:'',componentText:'',description:''})
import {request as fetchRelated} from '../api'
const savedReport=useDraft('saved-report')
function saveReport(){
 savedReport.value=JSON.stringify({...form.value,assetType:assetType.value})
 notice.value='草稿已暂存，可在本次登录中恢复。刷新或退出后清除，图片请重新选择。'
}
async function restoreReport(){
 if(!savedReport.value||busy.value)return
 const {assetType:type,...draft}=JSON.parse(savedReport.value)
 busy.value=true
 try{
   form.value.regionId=draft.regionId
   await nextTick()
   await loadRegionContext(draft.regionId)
   assetType.value=type
   facilitySearch.value=''
   allFaults.value=true
   Object.assign(form.value,draft)
   pendingPhoto.value=[];photoKey.value++
   notice.value='已恢复草稿，请核对信息并重新选择现场图片。'
 }catch(e){error.value=localError(e)}finally{busy.value=false}
}
import {nextTick} from 'vue'
const relatedId=ref<number>()
watch(()=>[form.value.facilityId,form.value.facilityMode],async([id,mode],_,cleanup)=>{
 relatedId.value=undefined
 if(isAdmin.value||!id||mode!=='facility')return
 let valid=true
 cleanup(()=>{valid=false})
 try{
 const result=await fetchRelated<{data:number[]}>('/fault-reports/related?facilityId='+encodeURIComponent(id))
 if(valid)relatedId.value=result.data[0]
 }catch{ /* A failed lookup must not prevent reporting. */ }
})
const facilitySearch=ref('')
const supplementText=useDraft('supplement',()=>detail.value?.id)
const reviewDecision=ref<'VERIFY_FACILITY'|'BEGIN_REVIEW'|'REJECT'>('BEGIN_REVIEW')
const reviewDefaults={
 BEGIN_REVIEW:'已收到故障报告，开始核查设施及故障情况。',
 VERIFY_FACILITY:'根据上报位置和设施类型，确认报告对应的设施。',
 REJECT:'本次报告退回处理，具体原因见面向上报人的驳回说明。'
}
const reasons=ref({...reviewDefaults})
const reviewReason=computed({get:()=>reasons.value[reviewDecision.value],set:(text:string)=>{reasons.value[reviewDecision.value]=text}})
const internalNote=ref(''),publicRejectReason=ref(''),verifiedFacilityId=ref('')
const reviewFacilities=ref<Facility[]>([])
const attachments=ref<FaultReportAttachment[]>([])
const pendingPhoto=ref<File[]>([])
const photoKey=ref(0)
import {toRef,onBeforeUnmount} from 'vue'
if(!isAdmin.value){
 const origin=String(route.query.facility||'manual')
 bindDraft(toRef(form.value,'description'),'report-description',()=>origin)
 bindDraft(toRef(form.value,'componentText'),'report-part',()=>origin)
}
const previews=ref<string[]>([])
function releasePhotos(){previews.value.forEach(url=>URL.revokeObjectURL(url))}
watch(pendingPhoto,files=>{releasePhotos();previews.value=files.map(f=>URL.createObjectURL(f))},{deep:true})
onBeforeUnmount(releasePhotos)
function choosePhoto(e:Event){
 const input=e.target as HTMLInputElement
 const files=Array.from(input.files||[])
 const accepted=pendingPhoto.value.slice()
 const bad:string[]=[]
 for(const file of files){
  if(!/\.(png|jpe?g)$/i.test(file.name)||!['image/jpeg','image/png'].includes(file.type)||!file.size||file.size>10*1024*1024)bad.push(file.name+' 格式或大小不符')
  else if(accepted.length>=5||accepted.reduce((sum,f)=>sum+f.size,0)+file.size>25*1024*1024)bad.push(file.name+' 超出上传限额')
  else accepted.push(file)
 }
 input.value=''
 pendingPhoto.value=accepted
 if(bad.length&&input.form)mark(input.form,'[type=file]',bad.join('，'))
}
const attachmentFile=ref<File|null>(null)
const duplicateCandidates=ref<WorkOrderCandidate[]>([])
const selectedExistingWorkOrder=ref('')
const linkReason=ref('')
const suggested=ref('NORMAL')
const createOrderPriority=ref('NORMAL')
const createOrderReason=ref('')
const candidateLoading=ref(false)
let createOrderKey='',createOrderSignature='',linkOrderKey='',linkOrderSignature=''
let attachmentKey='',attachmentSignature=''
let createKey='',createSignature='',supplementKey='',supplementSignature='',reviewKey='',reviewSignature='',contextToken=0

function reportState(r:{status:FaultReportStatus;linkType?:string|null}){
 return r.status==='LINKED_TO_WORK_ORDER'&&r.linkType?(r.linkType==='INITIAL'?'INDEPENDENT':'ADDITIONAL'):r.status
}
const labels:Record<string,string>={INDEPENDENT:'已独立创建',ADDITIONAL:'已关联'}
const statusText:Record<FaultReportStatus,string>={
  PENDING_FACILITY_VERIFICATION:'待核实设施',PENDING_REVIEW:'待审核',UNDER_REVIEW:'审核中',
  LINKED_TO_WORK_ORDER:'已建单或关联',REJECTED:'已驳回'
}
const isRegionalTaxonomy=computed(()=>categoryOptions.value.some(x=>x.globalCategoryVersionId!==undefined))
const leafCategories=computed(()=>{
  const parents=new Set(categoryOptions.value.map(x=>x.parentId).filter((x):x is number=>x!==null))
  return categoryOptions.value.filter(x=>!parents.has(x.id))
})
const selectedCategory=computed(()=>leafCategories.value.find(x=>String(x.categoryVersionId)===form.value.categoryVersionId))
const reviewChoices=computed(()=>{
  if(!detail.value||detail.value.status==='REJECTED')return []
  if(detail.value.status==='PENDING_FACILITY_VERIFICATION')return ['VERIFY_FACILITY','REJECT'] as const
  if(detail.value.status==='PENDING_REVIEW')return ['BEGIN_REVIEW','REJECT'] as const
  if(detail.value.status==='UNDER_REVIEW')return ['REJECT'] as const
  return []
})
function localError(e:unknown){return e instanceof Error&&!(e instanceof ApiError)&&!(e instanceof TypeError)?e.message:errorMessage(e)}
function date(value:string|null|undefined){return value?new Date(value).toLocaleString():'—'}
async function loadRegions(){
  if(isAdmin.value)regions.value=await catalog.regions()
  else regions.value=[...new Map((await faultReports.regions()).data.map(r=>[r.id,r])).values()]
}
async function loadRegionContext(region:string){
  const token=++contextToken
  categoryOptions.value=[];facilities.value=[]
  if(!region||isAdmin.value)return
  const params=new URLSearchParams({view:'public',regionId:region,page:'1',size:'100'})
  const [options,facilityPage,cats]=await Promise.all([
    faultReports.options(Number(region)),catalog.facilities(params),catalog.categories()
  ])
  if(token!==contextToken)return
  categoryOptions.value=options.data
  const assets=[...facilityPage.items]
  for(let n=2;assets.length<facilityPage.total && n<=Math.ceil(facilityPage.total/100);n++){
    params.set('page',String(n))
    assets.push(...(await catalog.facilities(params)).items)
  }
  if(token!==contextToken)return
  facilities.value=assets
  const chosen=assets.find(f=>String(f.id)===route.query.facility && region===route.query.region)
  if(chosen){assetType.value=chosen.categoryName;form.value.facilityId=String(chosen.id)}
  facilityCategories.value=cats
  if(!leafCategories.value.some(x=>String(x.categoryVersionId)===form.value.categoryVersionId))
    form.value.categoryVersionId=''
}
import {useFilters} from '../draft'
const rememberFilters=useFilters('FaultReports',[filterRegion,filterStatus],!!Object.keys(route.query).length)
async function loadList(next=page.value,force=false){
  if(busy.value&&!force)return
  busy.value=true;error.value='';items.value=[];total.value=0
  try{
    const params=new URLSearchParams({page:String(next),size:'20'})
    if(isAdmin.value&&filterRegion.value)params.set('regionId',filterRegion.value)
    if(filterStatus.value)params.set('status',filterStatus.value)
    if(query.value.trim())params.set('q',query.value.trim())
    const result=await faultReports.list(params)
    rememberFilters()
    items.value=result.data.items;total.value=result.data.total;page.value=result.data.page
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function init(){
  busy.value=true;error.value=''
  try{
    await loadRegions()
    if(!isAdmin.value){
      facilityCategories.value=await catalog.categories()
      if(!form.value.regionId&&regions.value.length)form.value.regionId=String(regions.value.find(r=>String(r.id)===route.query.region)?.id??regions.value[0].id)
      form.value.observedAt=new Date(Date.now()-new Date().getTimezoneOffset()*60000).toISOString().slice(0,16)
      if(form.value.regionId)await loadRegionContext(form.value.regionId)
    }
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
  await loadList(1)
}
async function createReport(event:SubmitEvent){
  const el=event.currentTarget as HTMLFormElement
  if(busy.value)return
  error.value='';notice.value=''
  const f=form.value
  const selected=selectedCategory.value
  const usingFacility=f.facilityMode==='facility'
  if(!f.regionId)return mark(el,'[data-field=regionId]','请选择上报区域。')
  if(!f.categoryVersionId||!selected)return mark(el,'[data-field=categoryVersionId]','请选择有效的故障分类末级节点。')
  if(usingFacility&&!f.facilityId)return mark(el,'[data-field=facilityId]','请选择公开设施，或切换为无法定位设施。')
  if(!usingFacility&&!f.facilityCategoryId)return mark(el,'[data-field=facilityCategoryId]','请选择设施类型。')
  if(!usingFacility&&!f.locationText.trim())return mark(el,'[data-field=locationText]','请填写文字位置。')
  if(!f.observedAt||Number.isNaN(Date.parse(f.observedAt)))return mark(el,'[data-field=observedAt]','请填写有效的发现时间。')
  if(!f.description.trim())return mark(el,'[data-field=description]','请填写故障描述。')
  const body:FaultReportCreate={
    facilityId:usingFacility?Number(f.facilityId):null,
    regionId:usingFacility?null:Number(f.regionId),
    facilityCategoryId:usingFacility?null:Number(f.facilityCategoryId),
    globalCategoryVersionId:isRegionalTaxonomy.value?null:selected.categoryVersionId,
    regionCategoryVersionId:isRegionalTaxonomy.value?selected.categoryVersionId:null,
    observedAt:new Date(f.observedAt).toISOString(),locationText:usingFacility?null:f.locationText.trim(),
    componentText:f.componentText.trim()||null,description:f.description.trim()
  }
  const signature=JSON.stringify(body)
  if(signature!==createSignature){createSignature=signature;createKey=crypto.randomUUID()}
  busy.value=true
  try{
    const result=await faultReports.create(body,createKey)
    createKey='';createSignature=''
    const failed:{file:File;key:string}[]=[]
    for(const file of pendingPhoto.value){
      const key=crypto.randomUUID()
      try{await faultReports.uploadAttachment(result.data.id,file,key)}
      catch{failed.push({file,key})}
    }
    relatedId.value=undefined;savedReport.value='';pendingPhoto.value=[];photoKey.value++
    notice.value='故障报告已提交：'+result.data.reportNo
    f.description='';f.componentText='';f.locationText=''
    await loadList(1,true);await openDetail(result.data.id)
    if(failed.length){
      const {file,key}=failed[0]
      attachmentKey=key
      attachmentSignature=JSON.stringify({reportId:result.data.id,name:file.name,size:file.size,lastModified:file.lastModified})
      attachmentFile.value=file
      error.value='以下图片上传失败，请在详情中补传：'+failed.map(x=>x.file.name).join('、')
    }
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function openDetail(id:number){
  error.value='';detail.value=null;attachments.value=[];attachmentFile.value=null
  otherOrders.value=[];duplicateCandidates.value=[];selectedExistingWorkOrder.value=''
  linkReason.value='';createOrderReason.value='';createOrderPriority.value='NORMAL'
  try{
    const [result,files]=await Promise.all([faultReports.detail(id),faultReports.attachments(id)])
    detail.value=result.data;attachments.value=files.data
    const severity=detail.value.severityReference?.trim()||''
    suggested.value=createOrderPriority.value=severity==='紧急'||severity==='严重'?'URGENT':severity==='较高'||severity==='高'?'HIGH':'NORMAL'
    reviewDecision.value=detail.value.status==='PENDING_FACILITY_VERIFICATION'?'VERIFY_FACILITY':detail.value.status==='UNDER_REVIEW'?'REJECT':'BEGIN_REVIEW'
    reasons.value={...reviewDefaults};internalNote.value='';publicRejectReason.value='';verifiedFacilityId.value=''
    reviewFacilities.value=[];reviewKey='';reviewSignature=''
    if(isAdmin.value&&detail.value.status==='UNDER_REVIEW'){
      candidateLoading.value=true
      const candidateResult=await workOrders.candidates(id)
      if(detail.value?.id!==id)return
      duplicateCandidates.value=candidateResult.data
      await compareDevice(detail.value)
      if(detail.value?.id!==id)return
      candidateLoading.value=false
    }
  }catch(e){candidateLoading.value=false;error.value=localError(e)}
}
async function addSupplement(){
  if(!detail.value||busy.value)return
  const content=supplementText.value.trim()
  if(!content){error.value='请填写补充说明。';return}
  const signature=JSON.stringify({reportId:detail.value.id,content})
  if(signature!==supplementSignature){supplementSignature=signature;supplementKey=crypto.randomUUID()}
  busy.value=true;error.value=''
  try{
    await faultReports.supplement(detail.value.id,content,supplementKey)
    supplementText.value='';supplementKey='';supplementSignature=''
    await openDetail(detail.value.id);notice.value='补充说明已追加，原报告内容未被覆盖。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function loadReviewFacilities(){
  reviewFacilities.value=[];verifiedFacilityId.value=''
  if(!detail.value||reviewDecision.value!=='VERIFY_FACILITY')return
  const params=new URLSearchParams({view:'public',regionId:String(detail.value.originalRegionId),
    categoryId:String(detail.value.facilityCategoryId),page:'1',size:'100'})
  try{reviewFacilities.value=(await catalog.facilities(params)).items}
  catch(e){error.value=localError(e)}
}
function selectAttachment(event:Event){
  const target=event.target as HTMLInputElement
  attachmentFile.value=target.files?.[0]??null
  target.value=''
}
function attachmentSize(bytes:number){
  return bytes<1024*1024?Math.ceil(bytes/1024)+' KB':(bytes/1024/1024).toFixed(1)+' MB'
}
async function uploadAttachment(){
  if(!detail.value||!attachmentFile.value||busy.value||isAdmin.value)return
  const d=detail.value,file=attachmentFile.value
  if(d.status==='REJECTED'){error.value='已驳回的报告不能再上传附件。';return}
  if(attachments.value.length>=5){error.value='每份报告最多上传 5 张图片。';return}
  if(file.size<=0||file.size>10*1024*1024){error.value='单张图片不能超过 10 MiB。';return}
  if(!/\.(jpe?g|png)$/i.test(file.name)){error.value='仅接受 .jpg、.jpeg 或 .png 图片。';return}
  const signature=JSON.stringify({reportId:d.id,name:file.name,size:file.size,lastModified:file.lastModified})
  if(signature!==attachmentSignature){attachmentSignature=signature;attachmentKey=crypto.randomUUID()}
  busy.value=true;error.value='';notice.value=''
  try{
    await faultReports.uploadAttachment(d.id,file,attachmentKey)
    attachmentKey='';attachmentSignature='';attachmentFile.value=null
    attachments.value=(await faultReports.attachments(d.id)).data
    notice.value='图片已完成内容校验、重新编码并安全保存。'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function createWorkOrderFromReport(){
  if(!detail.value||busy.value||!isAdmin.value)return
  if(!createOrderReason.value.trim()){error.value='请填写创建工单的判断依据。';return}
  const body={
    reportId:detail.value.id,priority:createOrderPriority.value,
    reason:createOrderReason.value.trim(),
    reviewedCandidateIds:duplicateCandidates.value.map(x=>x.workOrderId).sort((a,b)=>a-b)
  }
  const signature=JSON.stringify({version:detail.value.rowVersion,body})
  if(signature!==createOrderSignature){createOrderSignature=signature;createOrderKey=crypto.randomUUID()}
  busy.value=true;error.value='';notice.value=''
  try{
    const result=await workOrders.create(body,detail.value.rowVersion,createOrderKey)
    createOrderKey='';createOrderSignature=''
    await router.push({path:'/admin/work-orders',query:{dispatch:String(result.data.id)}})
  }catch(e){error.value=localError(e);if(e instanceof ApiError&&[409,428].includes(e.status))await openDetail(detail.value.id)}
  finally{busy.value=false}
}
async function linkReportToExisting(){
  if(!detail.value||busy.value||!selectedExistingWorkOrder.value)return
  if(!linkReason.value.trim()){error.value='请填写关联已有工单的原因。';return}
  const body={reportId:detail.value.id,reason:linkReason.value.trim()}
  const signature=JSON.stringify({workOrderId:selectedExistingWorkOrder.value,version:detail.value.rowVersion,body})
  if(signature!==linkOrderSignature){linkOrderSignature=signature;linkOrderKey=crypto.randomUUID()}
  busy.value=true;error.value='';notice.value=''
  try{
    await workOrders.linkExisting(Number(selectedExistingWorkOrder.value),body,detail.value.rowVersion,linkOrderKey)
    linkOrderKey='';linkOrderSignature=''
    notice.value='报告已关联至现有工单，关联记录已追加。'
    await openDetail(detail.value.id);await loadList(page.value,true)
  }catch(e){error.value=localError(e);if(e instanceof ApiError&&[409,428].includes(e.status))await openDetail(detail.value.id)}
  finally{busy.value=false}
}

async function submitReview(){
  if(!detail.value||busy.value)return
  const d=detail.value
  if(!reviewReason.value.trim()){error.value='请填写审核原因。';return}
  if(reviewDecision.value==='VERIFY_FACILITY'&&!verifiedFacilityId.value){error.value='请选择同区域、同设施类型的公开设施。';return}
  if(reviewDecision.value==='REJECT'&&!publicRejectReason.value.trim()){error.value='驳回时必须填写面向上报人的原因。';return}
  const body:FaultReportReview={
    decision:reviewDecision.value,reason:reviewReason.value.trim(),internalNote:internalNote.value.trim()||null,
    publicRejectReason:reviewDecision.value==='REJECT'?publicRejectReason.value.trim():null,
    verifiedFacilityId:reviewDecision.value==='VERIFY_FACILITY'?Number(verifiedFacilityId.value):null
  }
  const signature=JSON.stringify({id:d.id,version:d.rowVersion,body})
  if(signature!==reviewSignature){reviewSignature=signature;reviewKey=crypto.randomUUID()}
  busy.value=true;error.value='';notice.value=''
  try{
    await faultReports.review(d.id,d.rowVersion,body,reviewKey)
    reviewKey='';reviewSignature='';await openDetail(d.id);await loadList(page.value,true)
    notice.value='审核状态已更新，历史记录已追加。'
  }catch(e){error.value=localError(e);if(e instanceof ApiError&&[409,428].includes(e.status))await openDetail(d.id)}
  finally{busy.value=false}
}
watch(()=>form.value.regionId,(value)=>{if(!isAdmin.value){form.value.facilityId='';assetType.value='';form.value.categoryVersionId='';if(value)void loadRegionContext(value)}})
watch(reviewDecision,()=>{if(isAdmin.value&&detail.value)void loadReviewFacilities()})
onMounted(async()=>{await init();const id=Number(route.query.report);if(Number.isSafeInteger(id)&&id>0)await openDetail(id)})
</script>

<template>
<section class="panel">
  <div class="section-head"><div><span class="eyebrow">故障报告 · 闭环管理</span>
    <PageHeading>{{isAdmin?'故障报告审核':'故障上报与我的报告'}}</PageHeading>
    
  </div><button class="secondary" :disabled="busy" @click="loadList(1)">刷新列表</button></div>
  <p v-if="error" class="error" role="alert">{{error}}</p><p v-if="notice" class="notice" role="status">{{notice}}</p>

  <section v-if="!isAdmin" class="editor report-create">
    <h2>提交故障报告</h2><p class="muted">选择位置和设施　→　描述故障　→　提交后跟踪进度</p>
    <form @submit.prevent="createReport">
      <label>上报区域<select data-field="regionId" data-guide-field="form-regionId" v-model="form.regionId" required><option value="">请选择故障所在校区</option>
        <option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
      <fieldset><legend>设施定位方式</legend>
        <label class="check"><input type="radio" value="facility" v-model="form.facilityMode">选择系统公开设施</label>
        <label class="check"><input type="radio" value="location" v-model="form.facilityMode">暂时无法定位具体设施</label>
      </fieldset>
      <label v-if="form.facilityMode==='facility'">设施种类<select v-model="assetType" required @change="form.facilityId='';form.categoryVersionId='';allFaults=false"><option value="">请选择设施种类</option><option v-for="type in [...new Set(facilities.map(f=>f.categoryName))]" :key="type">{{type}}</option></select></label>
      <label v-if="form.facilityMode==='facility'">查找设施<input type="search" v-model.trim="facilitySearch" placeholder="按名称、位置或编号查找"></label>
      <label v-if="form.facilityMode==='facility'">公开设施<select data-field="facilityId" v-model="form.facilityId" required>
        <option value="">请选择当前区域内的公开设施</option>
        <option v-for="f in matchingFacilities" :key="f.id" :value="String(f.id)">{{f.facilityNo}} · {{f.name}} · {{f.locationText}}</option>
      </select></label>
      <template v-else>
        <label>设施类型<select data-field="facilityCategoryId" v-model="form.facilityCategoryId" required><option value="">请选择设施类型</option>
          <option v-for="c in facilityCategories.filter(x=>x.status!=='DISABLED')" :key="c.id" :value="String(c.id)">{{c.name}}</option></select></label>
        <label>文字位置<input data-field="locationText" v-model="form.locationText" required maxlength="300" placeholder="例如：图书馆东侧入口旁"></label>
      </template>
      <label v-if="assetType" class="check"><input type="checkbox" v-model="allFaults" @change="form.categoryVersionId=''">显示全部故障类型</label>
      <label>故障分类<select data-field="categoryVersionId" v-model="form.categoryVersionId" required>
        <option value="">请选择</option><option v-for="c in recommended" :key="c.categoryVersionId" :value="String(c.categoryVersionId)">{{c.name}}</option>
      </select></label>
      <p v-if="form.regionId&&!categoryOptions.length" class="muted">当前区域暂无可用故障分类，请联系区域管理员维护分类目录。</p>
      <p v-if="relatedId" class="rework-note">你已提交过这台设施的报修，仍在处理中。若是另一处故障，可继续上报。 <button type="button" class="secondary" @click="openDetail(relatedId)">查看原报告</button></p>
      <label>发现时间<input data-field="observedAt" v-model="form.observedAt" type="datetime-local" required></label>
      <label>故障部件（可选）<input v-model="form.componentText" maxlength="120" placeholder="例如：灯杆、开关、阀门"></label>
      <label>故障描述<textarea data-field="description" data-guide-field="form-description" v-model="form.description" required maxlength="3000" placeholder="请描述故障现象、影响范围和现场情况。"></textarea></label>
      <label>现场图片（可选）<input :key="photoKey" multiple type="file" accept=".jpg,.jpeg,.png" :disabled="busy" @change="choosePhoto"><small>最多 5 张 JPG 或 PNG，每张不超过 10 MiB，合计最多 25 MiB。</small></label>
      <div class="quick-terms" v-if="pendingPhoto.length">
        <figure v-for="(src,i) in previews" :key="src" style="margin:0"><img :src="src" alt="现场图片" style="width:120px;height:85px;object-fit:cover;border-radius:8px"><figcaption><button type="button" class="secondary" :disabled="busy" @click="pendingPhoto.splice(i,1)">移除第 {{i+1}} 张</button></figcaption></figure>
      </div>
      <small v-if="form.description">文字草稿已暂存至当前会话，退出或刷新后清除。</small>
      <div class="actions" style="display:flex;gap:14px"><button :disabled="busy">提交故障报告</button>
        <button type="button" class="secondary" :disabled="busy" @click="saveReport">暂存草稿</button>
        <button v-if="savedReport" type="button" class="secondary" :disabled="busy" @click="restoreReport">恢复草稿</button></div>
    </form>
  </section>

  <form class="filters report-filters" @submit.prevent="loadList(1)">
    <label v-if="isAdmin">授权区域<select v-model="filterRegion"><option value="">全部授权区域</option>
      <option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
    <label>处理状态<select data-guide-field="filterStatus" v-model="filterStatus"><option v-if="isAdmin" value="TODO">待审核与核实</option><option value="">全部状态</option>
      <option v-for="(name,status) in {...statusText,...labels}" :key="status" :value="status">{{name}}</option></select></label>
    <label>报告编号 / 描述<input data-guide-field="query" v-model="query" maxlength="120"></label>
    <button :disabled="busy">查询</button>
  <button type="button" class="secondary" @click="filterRegion=filterStatus=query='';loadList(1)">重置筛选</button></form>
  <div class="table-wrap"><table><thead><tr><th>报告编号 / 时间</th><th>区域 / 位置</th><th class="report-category">分类</th><th>报告内容</th><th>状态</th><th>操作</th></tr></thead>
    <tbody><tr v-for="r in items" :key="r.id"><td><strong>{{r.reportNo}}</strong><br><small>{{date(r.submittedAt)}}</small></td>
      <td>{{r.originalRegionName}}<br>{{r.locationText||r.originalFacilityName||'设施位置待核实'}}</td>
      <td>{{r.regionCategoryName||r.globalCategoryName}}<br><small>{{r.facilityCategoryName||'设施类型待核实'}}</small></td>
      <td>{{r.description}}</td><td><span class="tag" :data-state="reportState(r)">{{labels[reportState(r)]||statusText[r.status]}}</span></td>
      <td><button class="secondary" :disabled="busy" @click="openDetail(r.id)">查看详情</button></td>
    </tr><tr v-if="!items.length"><td colspan="6">{{busy?'正在加载…':'暂无报告记录'}}</td></tr></tbody></table></div>
  <Pager :page="page" :total="total" :busy="busy" @change="loadList" />

  <DetailDialog v-if="detail" @close="detail=null">
  <section class="editor report-detail">
    <p v-if="error" role="alert" class="error">{{error}}</p>
    <div class="section-head"><div><h2>{{detail.reportNo}} · {{labels[reportState(detail)]||statusText[detail.status]}}</h2><p class="muted">提交时间：{{date(detail.submittedAt)}} · 发现时间：{{date(detail.observedAt)}} · 版本：{{detail.rowVersion}}</p></div>
      <button class="secondary" @click="detail=null;attachments=[];attachmentFile=null">关闭详情</button></div>
    <dl class="report-facts">
      <dt>上报区域</dt><dd>{{detail.originalRegionName}}</dd>
      <dt>原始设施</dt><dd>{{detail.originalFacilityNo||detail.originalFacilityName||'尚未核实具体设施'}}</dd>
      <dt>核实设施</dt><dd>{{detail.verifiedFacilityNo||detail.verifiedFacilityName||'—'}}</dd>
      <dt>设施类型</dt><dd>{{detail.facilityCategoryName||'—'}}</dd>
      <dt>故障分类快照</dt><dd>{{detail.regionCategoryName||detail.globalCategoryName}}</dd>
      <dt>文字位置</dt><dd>{{detail.locationText||'—'}}</dd>
      <dt>部件</dt><dd>{{detail.componentText||'—'}}</dd>
      <dt>故障描述</dt><dd>{{detail.description}}</dd>
      <dt v-if="isAdmin">上报人</dt><dd v-if="isAdmin">{{detail.reporterDisplayName}}</dd>
    </dl>
    <section class="editor-inner attachment-section">
      <h3>现场图片证据（{{attachments.length}} / 5）</h3>
      
      <ul class="attachment-list">
        <li v-for="file in attachments" :key="file.id">
          <span><strong>{{file.fileName}}</strong><small>{{attachmentSize(file.byteSize)}} · {{file.width}} × {{file.height}} · {{date(file.createdAt)}}</small></span>
          <AttachmentPreview :file="file" :report-id="detail.id" />
        </li>
        <li v-if="!attachments.length" class="muted">暂无图片附件</li>
      </ul>
      <form v-if="!isAdmin&&detail.status!=='REJECTED'" class="attachment-upload" @submit.prevent="uploadAttachment">
        <label>选择现场图片<input :key="detail.id+':'+attachments.length" type="file" accept=".jpg,.jpeg,.png,image/jpeg,image/png" @change="selectAttachment"></label>
        <button :disabled="busy||!attachmentFile||attachments.length>=5">上传图片</button>
      </form>
    </section>
    <section v-if="!isAdmin&&['PENDING_FACILITY_VERIFICATION','PENDING_REVIEW','UNDER_REVIEW'].includes(detail.status)" class="editor-inner">
      <h3>追加补充说明</h3><form data-tip="addSupplement" @submit.prevent="addSupplement"><label>补充内容<textarea data-guide-field="supplementText" v-model="supplementText" maxlength="2000" required></textarea></label>
        <button :disabled="busy||!supplementText.trim()">追加说明</button></form>
    </section>
    <section v-if="isAdmin&&reviewChoices.length" class="editor-inner">
      <h3>审核操作</h3><form data-tip="review" @submit.prevent="submitReview">
        <label>审核动作<select data-guide-field="reviewDecision" v-model="reviewDecision"><option v-for="choice in reviewChoices" :key="choice" :value="choice">{{choice==='VERIFY_FACILITY'?'核实设施':choice==='BEGIN_REVIEW'?'开始审核':'驳回报告'}}</option></select></label>
        <label v-if="reviewDecision==='VERIFY_FACILITY'">同区域、同设施类型的公开设施<select data-guide-field="verifiedFacilityId" v-model="verifiedFacilityId" required>
          <option value="">请选择核实设施</option><option v-for="f in reviewFacilities" :key="f.id" :value="String(f.id)">{{f.facilityNo}} · {{f.name}} · {{f.locationText}}</option></select></label>
        <label>审核原因<textarea data-guide-field="reviewReason" v-model="reviewReason" required maxlength="1000"></textarea></label>
        <label>内部审核备注（仅管理员可见）<textarea data-guide-field="internalNote" v-model="internalNote" maxlength="2000"></textarea></label>
        <label v-if="reviewDecision==='REJECT'">面向上报人的驳回原因<textarea data-guide-field="publicRejectReason" v-model="publicRejectReason" required maxlength="1000"></textarea></label>
        
        <button :disabled="busy">提交审核操作</button>
      </form>
    </section>
    <section v-if="detail.workOrder" class="editor-inner">
      <h3>关联工单进度</h3>
      <ol v-if="!isAdmin && !['CANCELLED','TERMINATED'].includes(detail.workOrder.status)" class="report-steps">
        <li v-for="(step,i) in ['已提交','已受理','已派单',detail.workOrder.status==='REWORKING'?'返修中':'维修中','待验收','已完成']" :key="step" :class="{passed:i<=({PENDING_DISPATCH:1,DISPATCHED:2,IN_PROGRESS:3,REWORKING:3,PENDING_ACCEPTANCE:4,CLOSED:5} as Record<string,number>)[detail.workOrder.status]}">{{step}}</li>
      </ol>
      <p><strong>{{detail.workOrder.workOrderNo}}</strong> · {{statusNames[detail.workOrder.status]||"处理中"}} · 优先级：{{detail.workOrder.priority==='NORMAL'?'普通':detail.workOrder.priority==='HIGH'?'较高':'紧急'}}</p>
      <p class="muted">工单创建时间：{{date(detail.workOrder.createdAt)}}</p>
      <RouterLink :to="{path:'/admin/work-orders',query:{order:detail.workOrder.workOrderNo}}" class="linked-order" v-if="isAdmin">去工单管理 →</RouterLink>
    </section>
    <section v-if="isAdmin&&detail.status==='UNDER_REVIEW'" class="editor-inner">
      <h3>同一设施的未结工单</h3>
      
      <p v-if="candidateLoading" role="status">正在核对活动工单与验收人员…</p>
      <div class="table-wrap"><table><thead><tr><th>候选工单</th><th>当前状态</th><th>优先级</th><th>创建时间</th><th>关联报告数</th><th>事件描述</th></tr></thead>
        <tbody><tr v-for="candidate in duplicateCandidates" :key="candidate.workOrderId">
          <td><strong>{{candidate.workOrderNo}}</strong><br><small>{{candidate.facilityNo}} · {{candidate.facilityName}}</small></td>
          <td>{{statusNames[candidate.status]||"处理中"}}</td><td>{{candidate.priority==='NORMAL'?'普通':candidate.priority==='HIGH'?'较高':'紧急'}}</td>
          <td>{{date(candidate.createdAt)}}</td><td>{{candidate.linkedReportCount}}</td><td>{{candidate.eventDescription}}</td>
        </tr><tr v-for="item in otherOrders" :key="item.id"><td>{{item.workOrderNo}}<br><small>{{item.facilityName}}</small></td><td>{{statusNames[item.status]}}</td><td>{{item.priority==='NORMAL'?'普通':item.priority==='HIGH'?'较高':'紧急'}}</td><td>{{date(item.createdAt)}}</td><td>{{item.linkedReportCount}}</td><td>{{item.faultCategoryName}} · 仅供比对，暂不可关联</td></tr><tr v-if="!candidateLoading&&!duplicateCandidates.length&&!otherOrders.length"><td colspan="6">该设施暂无未结工单。</td></tr></tbody></table></div>
      <form data-tip="linkReportToExisting" @submit.prevent="linkReportToExisting">
        <h4>关联至已有工单</h4>
        <label>目标活动工单<select data-guide-field="selectedExistingWorkOrder" v-model="selectedExistingWorkOrder" required>
          <option value="">请选择经人工判断的同一故障事件</option>
          <option v-for="candidate in duplicateCandidates" :key="candidate.workOrderId" :value="String(candidate.workOrderId)">{{candidate.workOrderNo}} · {{candidate.eventDescription}}</option>
        </select></label>
        <label>关联原因<textarea data-guide-field="linkReason" v-model="linkReason" required maxlength="1000" placeholder="说明为什么确认属于同一现实故障事件。"></textarea></label>
        <button :disabled="busy||candidateLoading||!selectedExistingWorkOrder">确认关联已有工单</button>
      </form>
      <hr>
      <form data-tip="createWorkOrderFromReport" @submit.prevent="createWorkOrderFromReport">
        <h4>确认属于独立故障并创建新工单</h4>
        <label>工单优先级（严重程度参考 {{detail.severityReference||'未设置'}} · 建议 {{suggested==='URGENT'?'紧急':suggested==='HIGH'?'较高':'普通'}}，可调整）<select data-guide-field="createOrderPriority" v-model="createOrderPriority"><option value="NORMAL">普通</option><option value="HIGH">较高</option><option value="URGENT">紧急</option></select></label>
        <label>创建依据<textarea data-guide-field="createOrderReason" v-model="createOrderReason" required maxlength="1000" placeholder="如存在候选，请说明为什么属于独立故障而不是同一事件。"></textarea></label>
        
        <button :disabled="busy||candidateLoading">创建工单并选择维修人员</button>
      </form>
    </section>
    <h3>补充记录</h3><RecordSearch><ul class="report-timeline"><li v-for="s in detail.supplements" :key="s.id"><time>{{date(s.createdAt)}}</time><p>{{s.content}}</p><small v-if="isAdmin">{{s.actorDisplayName}}</small></li><li v-if="!detail.supplements.length">暂无补充记录</li></ul></RecordSearch>
    <h3>审核历史</h3><RecordSearch><ul class="report-timeline"><li v-for="h in detail.reviews" :key="h.id">
      <time>{{date(h.createdAt)}}</time><strong>{{(h.newStatus==='LINKED_TO_WORK_ORDER' && labels[reportState(detail)]) || statusText[h.newStatus as FaultReportStatus] || '审核状态更新'}}</strong><p v-if="isAdmin">{{h.reason}}</p><p v-if="h.publicRejectReason">驳回原因：{{h.publicRejectReason}}</p>
      <p v-if="isAdmin&&h.internalNote">内部备注：{{h.internalNote}}</p><small v-if="isAdmin">{{h.actorDisplayName}}</small>
    </li><li v-if="!detail.reviews.length">暂无审核记录</li></ul></RecordSearch>
  </section>
</DetailDialog>
</section>
</template>
<style scoped>
.report-category{width:14%;min-width:9em}
.linked-order{display:inline-flex;align-items:center;min-height:38px;padding:0 16px;border:1px solid #b9cec9;border-radius:8px;background:#fff;color:#265f57;text-decoration:none;font-weight:600}
.linked-order:hover{background:#edf6f3}

.report-create form{max-width:760px}.report-create fieldset{border:1px solid #ccdbea;border-radius:8px;padding:12px;display:flex;gap:20px;flex-wrap:wrap}.report-create legend{font-weight:600}.report-filters{margin:22px 0}.report-detail{max-width:none}.report-facts{display:grid;grid-template-columns:150px minmax(0,1fr);gap:8px 14px}.report-facts dt{font-weight:600;color:#526b82}.report-facts dd{margin:0;overflow-wrap:anywhere}.editor-inner{margin:22px 0;padding:16px;border:1px solid #d4e0eb;border-radius:8px;background:#fff}.editor-inner form{max-width:700px}.attachment-list{list-style:none;padding:0;margin:12px 0}.attachment-list li{display:flex;justify-content:space-between;align-items:center;gap:12px;padding:10px 0;border-bottom:1px solid #e2eaf2}.attachment-list small{display:block;color:#61758a;margin-top:4px}.attachment-upload{display:flex;align-items:flex-end;gap:12px;max-width:700px}.attachment-upload label{flex:1}.attachment-section{background:#f9fbfe}.report-timeline{padding-left:22px}.report-timeline li{padding:8px 0}.report-timeline time,.report-timeline small{display:block;color:#61758a;font-size:12px}.report-timeline p{margin:6px 0;white-space:pre-wrap}@media(max-width:600px){.attachment-list li,.attachment-upload{align-items:stretch;flex-direction:column}.report-facts{grid-template-columns:1fr;gap:4px}.report-facts dd{margin-bottom:10px}}
</style>

<style scoped>
.report-steps{display:flex;gap:6px;padding:0;list-style:none}.report-steps li{flex:1;text-align:center;border-top:4px solid #dbe3e4;padding-top:10px;color:#66777e}.report-steps .passed{border-color:#328373;color:#205b53;font-weight:600}
</style>