<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { useAuth } from '../auth'
import { catalog, faultReports, errorMessage, ApiError, type Facility, type RegionEntry, type ReportRegion,
  type FaultCategoryOption, type FaultReportCreate, type FaultReportDetail, type FaultReportStatus, type FaultReportSummary,
  type FaultReportReview, type FaultReportAttachment } from '../api'

const auth=useAuth()
const isAdmin=computed(()=>auth.session.roleCode==='BUSINESS_ADMIN')
const regions=ref<Array<RegionEntry|ReportRegion>>([])
const facilityCategories=ref<Array<{id:number;code:string;name:string;status?:string}>>([])
const categoryOptions=ref<FaultCategoryOption[]>([])
const facilities=ref<Facility[]>([])
const items=ref<FaultReportSummary[]>([])
const page=ref(1),total=ref(0),filterRegion=ref(''),filterStatus=ref(''),query=ref('')
const busy=ref(false),error=ref(''),notice=ref('')
const detail=ref<FaultReportDetail|null>(null)
const form=ref({regionId:'',facilityMode:'facility' as 'facility'|'location',facilityId:'',facilityCategoryId:'',
  categoryVersionId:'',observedAt:'',locationText:'',componentText:'',description:''})
const supplementText=ref('')
const reviewDecision=ref<'VERIFY_FACILITY'|'BEGIN_REVIEW'|'REJECT'>('BEGIN_REVIEW')
const reviewReason=ref(''),internalNote=ref(''),publicRejectReason=ref(''),verifiedFacilityId=ref('')
const reviewFacilities=ref<Facility[]>([])
const attachments=ref<FaultReportAttachment[]>([])
const attachmentFile=ref<File|null>(null)
let attachmentKey='',attachmentSignature=''
let createKey='',createSignature='',supplementKey='',supplementSignature='',reviewKey='',reviewSignature='',contextToken=0

const statusText:Record<FaultReportStatus,string>={
  PENDING_FACILITY_VERIFICATION:'待核实设施',PENDING_REVIEW:'待审核',UNDER_REVIEW:'审核中',REJECTED:'已驳回'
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
  return ['REJECT'] as const
})
function localError(e:unknown){return e instanceof Error&&!(e instanceof ApiError)&&!(e instanceof TypeError)?e.message:errorMessage(e)}
function date(value:string|null|undefined){return value?new Date(value).toLocaleString():'—'}
async function loadRegions(){
  if(isAdmin.value)regions.value=await catalog.regions()
  else regions.value=(await faultReports.regions()).data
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
  facilities.value=facilityPage.items
  facilityCategories.value=cats
  if(!leafCategories.value.some(x=>String(x.categoryVersionId)===form.value.categoryVersionId))
    form.value.categoryVersionId=''
}
async function loadList(next=page.value,force=false){
  if(busy.value&&!force)return
  busy.value=true;error.value='';items.value=[];total.value=0
  try{
    const params=new URLSearchParams({page:String(next),size:'20'})
    if(isAdmin.value&&filterRegion.value)params.set('regionId',filterRegion.value)
    if(filterStatus.value)params.set('status',filterStatus.value)
    if(query.value.trim())params.set('q',query.value.trim())
    const result=await faultReports.list(params)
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
      if(!form.value.regionId&&regions.value.length)form.value.regionId=String(regions.value[0].id)
      form.value.observedAt=new Date(Date.now()-new Date().getTimezoneOffset()*60000).toISOString().slice(0,16)
      if(form.value.regionId)await loadRegionContext(form.value.regionId)
    }
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
  await loadList(1)
}
async function createReport(){
  if(busy.value)return
  error.value='';notice.value=''
  const f=form.value
  const selected=selectedCategory.value
  const usingFacility=f.facilityMode==='facility'
  if(!f.regionId){error.value='请选择上报区域。';return}
  if(!f.categoryVersionId||!selected){error.value='请选择有效的故障分类末级节点。';return}
  if(usingFacility&&!f.facilityId){error.value='请选择公开设施，或切换为无法定位设施。';return}
  if(!usingFacility&&!f.facilityCategoryId){error.value='请选择设施类型。';return}
  if(!usingFacility&&!f.locationText.trim()){error.value='请填写文字位置。';return}
  if(!f.observedAt||Number.isNaN(Date.parse(f.observedAt))){error.value='请填写有效的发现时间。';return}
  if(!f.description.trim()){error.value='请填写故障描述。';return}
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
    notice.value='故障报告已提交：'+result.data.reportNo
    f.description='';f.componentText='';f.locationText=''
    await loadList(1,true);await openDetail(result.data.id)
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function openDetail(id:number){
  error.value='';detail.value=null;attachments.value=[];attachmentFile.value=null
  try{
    const [result,files]=await Promise.all([faultReports.detail(id),faultReports.attachments(id)])
    detail.value=result.data;attachments.value=files.data
    reviewDecision.value=detail.value.status==='PENDING_FACILITY_VERIFICATION'?'VERIFY_FACILITY':detail.value.status==='UNDER_REVIEW'?'REJECT':'BEGIN_REVIEW'
    reviewReason.value='';internalNote.value='';publicRejectReason.value='';verifiedFacilityId.value=''
    reviewFacilities.value=[];reviewKey='';reviewSignature=''
  }catch(e){error.value=localError(e)}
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
async function downloadAttachment(file:FaultReportAttachment){
  if(!detail.value)return
  try{
    const blob=await faultReports.downloadAttachment(detail.value.id,file.id)
    const url=URL.createObjectURL(blob)
    const link=document.createElement('a')
    link.href=url;link.download=file.fileName;link.rel='noopener'
    document.body.append(link);link.click();link.remove()
    window.setTimeout(()=>URL.revokeObjectURL(url),1000)
  }catch(e){error.value=localError(e)}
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
watch(()=>form.value.regionId,(value)=>{if(!isAdmin.value){form.value.facilityId='';if(value)void loadRegionContext(value)}})
watch(reviewDecision,()=>{if(isAdmin.value&&detail.value)void loadReviewFacilities()})
onMounted(init)
</script>

<template>
<section class="panel">
  <div class="section-head"><div><span class="eyebrow">故障报告 · 闭环管理</span>
    <h1>{{isAdmin?'故障报告审核':'故障上报与我的报告'}}</h1>
    <p class="muted">{{isAdmin?'仅展示当前授权区域的报告；审核、核实与驳回均由服务器执行权限和版本校验。':'可以选择公开设施上报；无法定位设施时，可填写末级区域、设施类型和文字位置。'}}</p>
  </div><button class="secondary" :disabled="busy" @click="loadList(1)">刷新列表</button></div>
  <p v-if="error" class="error" role="alert">{{error}}</p><p v-if="notice" class="notice" role="status">{{notice}}</p>

  <section v-if="!isAdmin" class="editor report-create">
    <h2>提交故障报告</h2>
    <form @submit.prevent="createReport">
      <label>上报区域<select v-model="form.regionId" required><option value="">请选择末级区域</option>
        <option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}} · {{r.code}}</option></select></label>
      <fieldset><legend>设施定位方式</legend>
        <label class="check"><input type="radio" value="facility" v-model="form.facilityMode">选择系统公开设施</label>
        <label class="check"><input type="radio" value="location" v-model="form.facilityMode">暂时无法定位具体设施</label>
      </fieldset>
      <label v-if="form.facilityMode==='facility'">公开设施<select v-model="form.facilityId" required>
        <option value="">请选择当前区域内的公开设施</option>
        <option v-for="f in facilities" :key="f.id" :value="String(f.id)">{{f.facilityNo}} · {{f.name}} · {{f.locationText}}</option>
      </select></label>
      <template v-else>
        <label>设施类型<select v-model="form.facilityCategoryId" required><option value="">请选择设施类型</option>
          <option v-for="c in facilityCategories.filter(x=>x.status!=='DISABLED')" :key="c.id" :value="String(c.id)">{{c.name}} · {{c.code}}</option></select></label>
        <label>文字位置<input v-model="form.locationText" required maxlength="300" placeholder="例如：图书馆东侧入口旁"></label>
      </template>
      <label>故障分类（选择末级分类）<select v-model="form.categoryVersionId" required>
        <option value="">请选择</option><option v-for="c in leafCategories" :key="c.categoryVersionId" :value="String(c.categoryVersionId)">{{c.name}} · {{c.code}}</option>
      </select></label>
      <p v-if="form.regionId&&!categoryOptions.length" class="muted">当前区域暂无可用故障分类，请联系区域管理员维护分类目录。</p>
      <label>发现时间<input v-model="form.observedAt" type="datetime-local" required></label>
      <label>故障部件（可选）<input v-model="form.componentText" maxlength="120" placeholder="例如：灯杆、开关、阀门"></label>
      <label>故障描述<textarea v-model="form.description" required maxlength="3000" placeholder="请描述故障现象、影响范围和现场情况。"></textarea></label>
      <div class="actions"><button :disabled="busy||!categoryOptions.length">提交故障报告</button></div>
    </form>
  </section>

  <form class="filters report-filters" @submit.prevent="loadList(1)">
    <label v-if="isAdmin">授权区域<select v-model="filterRegion"><option value="">全部授权区域</option>
      <option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
    <label>处理状态<select v-model="filterStatus"><option value="">全部状态</option>
      <option v-for="(name,status) in statusText" :key="status" :value="status">{{name}}</option></select></label>
    <label>报告编号 / 描述<input v-model="query" maxlength="120"></label>
    <button :disabled="busy">查询</button>
  </form>
  <div class="table-wrap"><table><thead><tr><th>报告编号 / 时间</th><th>区域 / 位置</th><th>分类</th><th>报告内容</th><th>状态</th><th>操作</th></tr></thead>
    <tbody><tr v-for="r in items" :key="r.id"><td><strong>{{r.reportNo}}</strong><br><small>{{date(r.submittedAt)}}</small></td>
      <td>{{r.originalRegionName}}<br>{{r.locationText||r.originalFacilityName||'设施位置待核实'}}</td>
      <td>{{r.regionCategoryName||r.globalCategoryName}}<br><small>{{r.facilityCategoryName||'设施类型待核实'}}</small></td>
      <td>{{r.description}}</td><td>{{statusText[r.status]}}</td>
      <td><button class="secondary" :disabled="busy" @click="openDetail(r.id)">查看详情</button></td>
    </tr><tr v-if="!items.length"><td colspan="6">{{busy?'正在加载…':'暂无报告记录'}}</td></tr></tbody></table></div>
  <div class="pagination"><button class="secondary" :disabled="busy||page<=1" @click="loadList(page-1)">上一页</button><span>第 {{page}} 页 · 共 {{total}} 条</span><button class="secondary" :disabled="busy||page*20>=total" @click="loadList(page+1)">下一页</button></div>

  <section v-if="detail" class="editor report-detail">
    <div class="section-head"><div><h2>{{detail.reportNo}} · {{statusText[detail.status]}}</h2><p class="muted">提交时间：{{date(detail.submittedAt)}} · 发现时间：{{date(detail.observedAt)}} · 版本：{{detail.rowVersion}}</p></div>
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
      <p class="muted">仅允许 JPEG / PNG；服务端会验证真实内容并重新编码。附件不会公开直链，下载时重新检查报告权限。</p>
      <ul class="attachment-list">
        <li v-for="file in attachments" :key="file.id">
          <span><strong>{{file.fileName}}</strong><small>{{attachmentSize(file.byteSize)}} · {{file.width}} × {{file.height}} · {{date(file.createdAt)}}</small></span>
          <button type="button" class="secondary" @click="downloadAttachment(file)">下载图片</button>
        </li>
        <li v-if="!attachments.length" class="muted">暂无图片附件</li>
      </ul>
      <form v-if="!isAdmin&&detail.status!=='REJECTED'" class="attachment-upload" @submit.prevent="uploadAttachment">
        <label>选择现场图片<input :key="detail.id+':'+attachments.length" type="file" accept=".jpg,.jpeg,.png,image/jpeg,image/png" @change="selectAttachment"></label>
        <button :disabled="busy||!attachmentFile||attachments.length>=5">上传图片</button>
      </form>
    </section>
    <section v-if="!isAdmin&&detail.status!=='REJECTED'" class="editor-inner">
      <h3>追加补充说明</h3><form @submit.prevent="addSupplement"><label>补充内容<textarea v-model="supplementText" maxlength="2000" required></textarea></label>
        <button :disabled="busy||!supplementText.trim()">追加说明</button></form>
    </section>
    <section v-if="isAdmin&&reviewChoices.length" class="editor-inner">
      <h3>审核操作</h3><form @submit.prevent="submitReview">
        <label>审核动作<select v-model="reviewDecision"><option v-for="choice in reviewChoices" :key="choice" :value="choice">{{choice==='VERIFY_FACILITY'?'核实设施':choice==='BEGIN_REVIEW'?'开始审核':'驳回报告'}}</option></select></label>
        <label v-if="reviewDecision==='VERIFY_FACILITY'">同区域、同设施类型的公开设施<select v-model="verifiedFacilityId" required>
          <option value="">请选择核实设施</option><option v-for="f in reviewFacilities" :key="f.id" :value="String(f.id)">{{f.facilityNo}} · {{f.name}} · {{f.locationText}}</option></select></label>
        <label>审核原因<textarea v-model="reviewReason" required maxlength="1000"></textarea></label>
        <label>内部审核备注（仅管理员可见）<textarea v-model="internalNote" maxlength="2000"></textarea></label>
        <label v-if="reviewDecision==='REJECT'">面向上报人的驳回原因<textarea v-model="publicRejectReason" required maxlength="1000"></textarea></label>
        <p class="muted">提交时使用报告版本 {{detail.rowVersion}}。若其他管理员已更新，服务器将拒绝旧版本并要求刷新。</p>
        <button :disabled="busy">提交审核操作</button>
      </form>
    </section>
    <h3>补充记录</h3><ul class="report-timeline"><li v-for="s in detail.supplements" :key="s.id"><time>{{date(s.createdAt)}}</time><p>{{s.content}}</p><small v-if="isAdmin">{{s.actorDisplayName}}</small></li><li v-if="!detail.supplements.length">暂无补充记录</li></ul>
    <h3>审核历史</h3><ul class="report-timeline"><li v-for="h in detail.reviews" :key="h.id">
      <time>{{date(h.createdAt)}}</time><strong>{{h.newStatus}}</strong><p v-if="isAdmin">{{h.reason}}</p><p v-if="h.publicRejectReason">驳回原因：{{h.publicRejectReason}}</p>
      <p v-if="isAdmin&&h.internalNote">内部备注：{{h.internalNote}}</p><small v-if="isAdmin">{{h.actorDisplayName}}</small>
    </li><li v-if="!detail.reviews.length">暂无审核记录</li></ul>
  </section>
</section>
</template>
<style scoped>
.report-create form{max-width:760px}.report-create fieldset{border:1px solid #ccdbea;border-radius:8px;padding:12px;display:flex;gap:20px;flex-wrap:wrap}.report-create legend{font-weight:600}.report-filters{margin:22px 0}.report-detail{max-width:none}.report-facts{display:grid;grid-template-columns:150px minmax(0,1fr);gap:8px 14px}.report-facts dt{font-weight:600;color:#526b82}.report-facts dd{margin:0;overflow-wrap:anywhere}.editor-inner{margin:22px 0;padding:16px;border:1px solid #d4e0eb;border-radius:8px;background:#fff}.editor-inner form{max-width:700px}.attachment-list{list-style:none;padding:0;margin:12px 0}.attachment-list li{display:flex;justify-content:space-between;align-items:center;gap:12px;padding:10px 0;border-bottom:1px solid #e2eaf2}.attachment-list small{display:block;color:#61758a;margin-top:4px}.attachment-upload{display:flex;align-items:flex-end;gap:12px;max-width:700px}.attachment-upload label{flex:1}.attachment-section{background:#f9fbfe}.report-timeline{padding-left:22px}.report-timeline li{padding:8px 0}.report-timeline time,.report-timeline small{display:block;color:#61758a;font-size:12px}.report-timeline p{margin:6px 0;white-space:pre-wrap}@media(max-width:600px){.attachment-list li,.attachment-upload{align-items:stretch;flex-direction:column}.report-facts{grid-template-columns:1fr;gap:4px}.report-facts dd{margin-bottom:10px}}
</style>
