<script setup lang="ts">
import {canOpen} from "../router"
import PageHeading from "./PageHeading.vue"
import AttachmentPreview from "./AttachmentPreview.vue"
import Pager from "./Pager.vue"
import RecordSearch from "./RecordSearch.vue"
import {useRoute} from 'vue-router'
import {inject,type Ref} from 'vue'
const core=inject<Ref<boolean>>('core')
const sent=ref<number>()
const route=useRoute()
import DetailDialog from "./DetailDialog.vue"
import { onMounted, ref } from 'vue'
import { ApiError, catalog, errorMessage, repairs, workOrders, type DispatchCandidateResult, type RegionEntry,
  type RepairAttachment, type RepairRound, type WorkOrderAssignment, type WorkOrderCandidate,
  type WorkOrderDetail, type WorkOrderPage } from '../api'

const regions=ref<RegionEntry[]>([])
const items=ref<WorkOrderPage['items']>([])
const page=ref(1),total=ref(0)
const filterRegion=ref(''),filterStatus=ref(route.query.status==='TODO_DISPATCH'?'TODO_DISPATCH':route.query.status==='PENDING_DISPATCH'?'PENDING_DISPATCH':''),filterPriority=ref(''),query=ref(typeof route.query.order==='string'?route.query.order:'')
const tab=ref("工单详情")
const detail=ref<WorkOrderDetail|null>(null)
const busy=ref(false),error=ref(''),notice=ref('')
const nextPriority=ref('NORMAL'),priorityReason=ref('')
const correctionCandidates=ref<Record<number,WorkOrderCandidate[]>>({})
const correctionTargets=ref<Record<number,string>>({})
const correctionReasons=ref<Record<number,string>>({})
const correctionBusy=ref<number|null>(null)
const correctionKeys=ref<Record<number,{signature:string;key:string}>>({})
const dispatchSummary=ref<DispatchCandidateResult|null>(null)
const dispatchHistory=ref<WorkOrderAssignment[]>([])
const repairRounds=ref<RepairRound[]>([])
const repairEvidence=ref<Record<number,RepairAttachment[]>>({})
const repairError=ref('')
function recommended(){
 return dispatchSummary.value?.candidates.find(c=>c.qualificationAssessment!=='MISSING'&&!(detail.value?.status==='DISPATCHED'&&detail.value.technicianUserId===c.id))?.id
}
const selectedTechnician=ref('')
const assignmentMode=ref<'NORMAL'|'FORCED'>('NORMAL')
const showMissing=ref(false)
const assignmentNote=ref('')
const assignmentReason=ref('')
const dispatchBusy=ref(false),dispatchError=ref('')
let assignmentKey='',assignmentSignature=''
const assignmentStatusNames:Record<string,string>={
  PENDING_RESPONSE:'等待维修人员确认',ACCEPTED:'已接收',DECLINED:'已拒绝',
  EXPIRED:'已超时',REVOKED:'已撤销'
}
let priorityKey='',prioritySignature=''

const statusNames:Record<string,string>={
  PENDING_DISPATCH:'待派发',DISPATCHED:'已派发',IN_PROGRESS:'维修中',
  PENDING_ACCEPTANCE:'待验收',REWORKING:'返修中',CLOSED:'已结单',
  CANCELLED:'已取消',TERMINATED:'已终止'
}
function priorityName(value:string){return value==='URGENT'?'紧急':value==='HIGH'?'较高':'普通'}
function qualificationName(value:string,matched:number,required:number){
  if(value==='MATCHED')return '必需资质匹配'
  if(value==='MISSING')return '缺少必需资质 '+matched+'/'+required
  if(value==='NOT_REQUIRED')return '无必需资质要求'
  return '未配置资质要求'
}
function date(value:string|null|undefined){return value?new Date(value).toLocaleString('zh-CN',{hour12:false}):'—'}
function localError(e:unknown){return e instanceof Error&&!(e instanceof ApiError)&&!(e instanceof TypeError)?e.message:errorMessage(e)}
import {useFilters} from '../draft'
const rememberFilters=useFilters('WorkOrders',[filterRegion,filterPriority,filterStatus],!!Object.keys(route.query).length)
async function loadList(next=page.value,force=false){
  if(busy.value&&!force)return
  busy.value=true;error.value=''
  try{
    const params=new URLSearchParams({page:String(next),size:'20'})
    if(filterRegion.value)params.set('regionId',filterRegion.value)
    if(filterStatus.value)params.set('status',filterStatus.value)
    if(filterPriority.value)params.set('priority',filterPriority.value)
    if(query.value.trim())params.set('q',query.value.trim())
    const result=await workOrders.list(params)
    rememberFilters()
    items.value=result.data.items;total.value=result.data.total;page.value=result.data.page
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}
async function loadDispatch(id:number){
  dispatchSummary.value=null;dispatchHistory.value=[];dispatchError.value=''
  try{
    const [candidates,history]=await Promise.all([
      workOrders.dispatchCandidates(id),workOrders.assignments(id)
    ])
    dispatchSummary.value=candidates.data
    dispatchHistory.value=history.data.items
  }catch(e){dispatchError.value=localError(e)}
}
const repairRecordNames:Record<string,string>={TASK_ACCEPTED:'确认接收派单',STARTED:'开始维修',ARRIVAL_CONFIRMED:'到场确认',INSPECTION:'现场检查',MEASURE:'测量记录',NOTE:'维修备注',CORRECTION:'记录更正'}
async function loadRepairRounds(id:number){
  repairRounds.value=[];repairEvidence.value={};repairError.value=''
  try{
    const result=await repairs.rounds(id)
    repairRounds.value=result.data.items
    const evidence=await Promise.all(repairRounds.value.map(async round=>
      [round.id,(await repairs.attachments(round.id)).data] as const))
    repairEvidence.value=Object.fromEntries(evidence)
  }catch(e){repairError.value=localError(e)}
}
async function openDetail(id:number){
  detail.value=null;correctionCandidates.value={};correctionTargets.value={};correctionReasons.value={}
  dispatchSummary.value=null;dispatchHistory.value=[];dispatchError.value=''
  try{
    const result=await workOrders.detail(id)
    detail.value=result.data
    nextPriority.value=result.data.priority
    priorityReason.value=''
    correctionBusy.value=null
    const activeLinks=result.data.reportLinks.filter(x=>x.linkStatus==='ACTIVE')
    const loaded=await Promise.all(activeLinks.map(async link=>{
      try{return [link.linkId,(await workOrders.candidates(link.reportId)).data] as const}
      catch{return [link.linkId,[]] as const}
    }))
    correctionCandidates.value=Object.fromEntries(loaded)
    await loadRepairRounds(id)
    if(['PENDING_DISPATCH','DISPATCHED','REWORKING'].includes(result.data.status)){
      selectedTechnician.value=''
      assignmentMode.value='NORMAL'
      assignmentNote.value=''
      assignmentReason.value=''
      await loadDispatch(id)
    }
  }catch(e){error.value=localError(e)}
}
async function changePriority(){
  if(!detail.value||busy.value)return
  if(nextPriority.value===detail.value.priority){error.value='请选择不同的优先级。';return}
  if(!priorityReason.value.trim()){error.value='请填写调整原因。';return}
  const body={newPriority:nextPriority.value,reason:priorityReason.value.trim()}
  const signature=JSON.stringify({id:detail.value.id,version:detail.value.rowVersion,body})
  if(signature!==prioritySignature){prioritySignature=signature;priorityKey=crypto.randomUUID()}
  busy.value=true;error.value='';notice.value=''
  try{
    await workOrders.changePriority(detail.value.id,body,detail.value.rowVersion,priorityKey)
    priorityKey='';prioritySignature=''
    notice.value='工单优先级已调整，变更历史已追加。'
    await openDetail(detail.value.id);await loadList(page.value,true)
  }catch(e){error.value=localError(e);if(e instanceof ApiError&&[409,428].includes(e.status))await openDetail(detail.value.id)}
  finally{busy.value=false}
}
async function correctAssociation(link:WorkOrderDetail['reportLinks'][number]){
  if(!detail.value||correctionBusy.value!==null)return
  const target=Number(correctionTargets.value[link.linkId])
  const reason=correctionReasons.value[link.linkId]?.trim()||''
  if(!target){error.value='请选择新的目标工单。';return}
  if(!reason){error.value='请填写关联纠正原因。';return}
  const body={targetWorkOrderId:target,reason}
  const signature=JSON.stringify({linkId:link.linkId,version:link.reportRowVersion,body})
  if(!correctionKeys.value[link.linkId]||correctionKeys.value[link.linkId].signature!==signature){
    correctionKeys.value[link.linkId]={signature,key:crypto.randomUUID()}
  }
  correctionBusy.value=link.linkId;error.value='';notice.value=''
  try{
    await workOrders.correctLink(link.linkId,body,link.reportRowVersion,correctionKeys.value[link.linkId].key)
    delete correctionKeys.value[link.linkId]
    notice.value='报告关联已纠正：原关联已失效，新关联已追加，历史记录完整保留。'
    await openDetail(detail.value.id);await loadList(page.value)
  }catch(e){error.value=localError(e);if(e instanceof ApiError&&[409,428].includes(e.status))await openDetail(detail.value.id)}
  finally{correctionBusy.value=null}
}
async function createAssignment(){
  if(!detail.value||dispatchBusy.value)return
  const technicianUserId=Number(selectedTechnician.value)
  if(!technicianUserId){dispatchError.value='请选择维修人员。';return}
  const reason=assignmentReason.value.trim()
  if(['DISPATCHED','REWORKING'].includes(detail.value.status)&&!reason){
    dispatchError.value=detail.value.status==='REWORKING'?'返修重新派单时必须填写原因。':'更换当前维修人员时必须填写原因。'
    return
  }
  const body={technicianUserId,assignmentMode:assignmentMode.value,
    note:assignmentNote.value.trim()||null,reason:reason||null,responseDeadline:null}
  const signature=JSON.stringify({workOrderId:detail.value.id,rowVersion:detail.value.rowVersion,body})
  if(signature!==assignmentSignature){assignmentSignature=signature;assignmentKey=crypto.randomUUID()}
  dispatchBusy.value=true;dispatchError.value='';error.value='';notice.value=''
  try{
    await workOrders.createAssignment(detail.value.id,body,detail.value.rowVersion,assignmentKey)
    sent.value=detail.value.id
    assignmentKey='';assignmentSignature=''
    notice.value=assignmentMode.value==='FORCED'
      ?'强制派单已创建，维修人员需要在 15 分钟内确认收到。'
      :'普通派单已创建，等待维修人员接收或拒绝。'
    await openDetail(detail.value.id)
    await loadList(page.value,true)
  }catch(e){
    dispatchError.value=localError(e)
    if(e instanceof ApiError&&[409,428].includes(e.status))await openDetail(detail.value.id)
  }finally{dispatchBusy.value=false}
}
onMounted(async()=>{
  try{regions.value=await catalog.regions()}catch(e){error.value=localError(e)}
  await loadList(1)
  if(route.query.order){
    const linked=items.value.find(item=>item.workOrderNo===route.query.order)
    if(linked)await openDetail(linked.id)
    else if(!error.value)error.value='未找到对应工单，请核对工单编号或管理范围。'
    return
  }
  const target=Number(route.query.dispatch)
  if(Number.isSafeInteger(target)&&target>0){
    await openDetail(target)
    if(detail.value){
      query.value=detail.value.workOrderNo
      if(detail.value.status==='PENDING_DISPATCH')tab.value='派单管理'
      await loadList(1)
    }
  }
})
function describeEvent(code:string,raw:unknown){
  const labels:Record<string,string>={WORK_ORDER_CREATED:'创建了工单',REPORT_LINKED:'关联了故障报告',ASSIGNMENT_CREATED:'派发了维修任务',ASSIGNMENT_ACCEPTED:'接收了维修任务',ASSIGNMENT_DECLINED:'拒绝了派单',ASSIGNMENT_EXPIRED:'记录了派单超时',ASSIGNMENT_REVOKED:'撤回了原派单',REPAIR_ROUND_STARTED:'开始维修',ARRIVAL_CONFIRMED:'已到达现场',REPAIR_SUBMITTED:'提交维修结果并申请验收',WORK_ORDER_ACCEPTED:'验收通过，工单已关闭',WORK_ORDER_REWORK_REQUIRED:'验收未通过，已退回返修',WORK_ORDER_TERMINATION_REQUESTED:'申请终止工单',WORK_ORDER_TERMINATION_APPROVED:'批准终止工单',WORK_ORDER_TERMINATION_REJECTED:'驳回终止申请',PRIORITY_CHANGED:'调整了优先级',REPORT_LINK_CORRECTED:'更正了报告关联',ACCEPTANCE_ASSIGNEE_CHANGED:'指派了验收人员'}
  const text=labels[code] || '更新了工单'
  try {
    const value=typeof raw==='string'?JSON.parse(raw):raw as Record<string,unknown>
    const d=typeof value?.value==='string'?JSON.parse(value.value):value
    if(code==='REPORT_LINKED'&&d?.linkType==='INITIAL')return '将报告 '+d.reportId+' 记为本工单的建单来源。'
    const priority:Record<string,string>={NORMAL:'普通',HIGH:'较高',URGENT:'紧急'}
    const level=priority[d?.newPriority||d?.priority]
    return text+(d?.reportId?'（报告编号 '+d.reportId+'）':'')+(level?'，优先级为'+level:'')+(d?.reason?'，原因是'+d.reason:'')+'。'
  } catch { return text+'。' }
}
</script>

<template>
<section class="panel">
  <div class="section-head">
    <div><span class="eyebrow">工单与派单</span><PageHeading>工单管理</PageHeading>
      
    </div>
    <button class="secondary" :disabled="busy" @click="loadList(1)">刷新</button>
  </div>
  <p v-if="error" class="error" role="alert">{{error}}</p>
  <p v-if="notice" class="notice" role="status">{{notice}}</p>
  <form class="filters order-filters" @submit.prevent="loadList(1)">
    <label>授权区域<select v-model="filterRegion"><option value="">全部授权区域</option>
      <option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
    <label>工单状态<select v-model="filterStatus"><option  value="TODO_DISPATCH">待派单与返修</option><option value="">全部状态</option>
      <option v-for="(name,status) in statusNames" :key="status" :value="status">{{name}}</option></select></label>
    <label>优先级<select v-model="filterPriority"><option value="">全部优先级</option>
      <option value="NORMAL">普通</option><option value="HIGH">较高</option><option value="URGENT">紧急</option></select></label>
    <label>工单编号 / 设施编号 / 描述<input data-guide-field="query" v-model="query" maxlength="120"></label>
    <button :disabled="busy">查询</button>
  <button type="button" class="secondary" @click="filterPriority=filterRegion=filterStatus=query='';loadList(1)">重置筛选</button></form>
  <div class="table-wrap"><table><thead><tr><th>工单编号</th><th>设施与区域</th><th>故障类别</th><th>优先级</th><th>报告数</th><th>创建时间</th><th>状态</th><th>操作</th></tr></thead>
    <tbody><tr v-for="row in items" :key="row.id">
      <td><strong>{{row.workOrderNo}}</strong></td><td>{{row.facilityNo}} · {{row.facilityName}}<br><small>{{row.regionName}}</small></td>
      <td>{{row.faultCategoryName}}</td><td><span class="tag" :data-tone="row.priority">{{priorityName(row.priority)}}</span></td>
      <td>{{row.linkedReportCount}}</td><td>{{date(row.createdAt)}}</td><td><span class="tag" :data-state="row.status">{{statusNames[row.status]||row.status}}</span></td>
      <td><button class="secondary" @click="tab='工单详情';openDetail(row.id)">查看详情</button></td>
    </tr><tr v-if="!items.length"><td colspan="8">{{busy?'正在加载…':'暂无工单记录'}}</td></tr></tbody></table></div>
  <Pager :page="page" :total="total" :busy="busy" @change="loadList" />

  <DetailDialog v-if="detail" @close="detail=null">
  <section class="editor report-detail">
    <p v-if="error" role="alert" class="error">{{error}}</p>
    <div class="section-head"><div><h2>{{detail.workOrderNo}} · {{statusNames[detail.status]||detail.status}}</h2>
      <p class="muted">创建时间：{{date(detail.createdAt)}} · 当前版本：{{detail.rowVersion}}</p></div>
      <div class="order-actions">
        <RouterLink class="next-review" v-if="sent===detail.id && canOpen('/admin/fault-reports')" to="/admin/fault-reports?status=TODO">继续审核待办</RouterLink>
        <RouterLink v-if="core" :to="{path:'/admin/audit',query:{object:'WORK_ORDER',target:String(detail.id)}}">操作日志</RouterLink>
      <button class="secondary" @click="detail=null">关闭详情</button></div></div>
    <div class="tabstrip">
      <button v-for="name in ['工单详情','优先级调整','关联报告',...(['PENDING_DISPATCH','DISPATCHED','REWORKING'].includes(detail.status)?['派单管理']:[]),...(repairRounds.length||['IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING'].includes(detail.status)?['维修过程']:[]),'事件记录']" :key="name" class="tab" :class="{active:tab===name}" @click="tab=name">{{name}}</button>
    </div>
    <dl v-show="tab==='工单详情'" class="report-facts">
      <dt>设施</dt><dd>{{detail.facilityNo}} · {{detail.facilityName}}</dd>
      <dt>区域</dt><dd>{{detail.regionName}}</dd>
      <dt>设施类型</dt><dd>{{detail.facilityCategoryName}}</dd>
      <dt>故障类别</dt><dd>{{detail.faultCategoryName}}</dd>
      <dt>故障事件描述</dt><dd>{{detail.eventDescription}}</dd>
      <dt>优先级</dt><dd>{{priorityName(detail.priority)}}</dd>
      <dt>创建管理员</dt><dd>{{detail.createdByName}}</dd>
      <dt>当前维修责任人</dt><dd>{{detail.technicianName||'尚未派单'}}</dd>
      <dt>当前验收责任人</dt><dd>{{detail.acceptanceName||(detail.status==='PENDING_ACCEPTANCE'?'待指派':'未指派')}} <RouterLink v-if="detail.status==='PENDING_ACCEPTANCE'&&canOpen('/admin/acceptance')" :to="{path:'/admin/acceptance',query:{order:detail.id}}">{{detail.acceptanceName?'查看验收任务':'指派验收人员'}}</RouterLink></dd>
    </dl>

    <section v-show="tab==='优先级调整'" class="editor-inner">
      <h3>优先级调整</h3>
      
      <form @submit.prevent="changePriority">
        <label>新优先级<select data-guide-field="nextPriority" v-model="nextPriority"><option value="NORMAL">普通</option><option value="HIGH">较高</option><option value="URGENT">紧急</option></select></label>
        <label>调整原因<textarea data-guide-field="priorityReason" v-model="priorityReason" required maxlength="1000"></textarea></label>
        <button :disabled="busy||nextPriority===detail.priority">保存优先级调整</button>
      </form>
      <RecordSearch><ul class="report-timeline"><li v-for="h in detail.priorityHistory" :key="h.id">
        <time>{{date(h.createdAt)}}</time><strong>{{priorityName(h.oldPriority)}} → {{priorityName(h.newPriority)}}</strong>
        <p>{{h.reason}}</p><small>{{h.actorName}}</small>
      </li><li v-if="!detail.priorityHistory.length">暂无优先级调整记录</li></ul></RecordSearch>
    </section>

    <section v-show="tab==='派单管理'" v-if="['PENDING_DISPATCH','DISPATCHED','REWORKING'].includes(detail.status)" class="editor-inner">
      <h3>派单与维修人员确认</h3>
      <p class="muted">普通派单失败达到 3 次时只提醒管理员考虑强制派单；系统不会自动替管理员作出指派决定。</p>
      <p v-if="dispatchError" class="error" role="alert">{{dispatchError}}</p>
      <p v-if="dispatchSummary?.forceDispatchRecommended" class="notice" role="status">
        普通派单已失败 {{dispatchSummary.normalFailureCount}} 次，建议管理员评估是否采用强制派单。
      </p>
      <section v-if="dispatchSummary" class="dispatch-skills">
        <p><b>必需资质</b>{{dispatchSummary.requirements.filter(r=>r.level==='REQUIRED').map(r=>r.name).join('、')||'无'}}</p>
        <p v-if="dispatchSummary.requirements.some(r=>r.level==='PREFERRED')"><b>优先资质</b>{{dispatchSummary.requirements.filter(r=>r.level==='PREFERRED').map(r=>r.name).join('、')}}</p>
      </section>
      <form data-tip="dispatch" @submit.prevent="createAssignment">
        <label class="toggle-missing"><input type="checkbox" v-model="showMissing">显示缺少必需资质的人员</label>
        <div class="table-wrap"><table><thead><tr><th>维修人员</th><th>有效资质</th><th>匹配情况</th><th>活动工单</th><th>操作</th></tr></thead>
          <tbody><tr v-for="c in dispatchSummary?.candidates.filter(c=>showMissing||c.qualificationAssessment!=='MISSING')" :key="c.id" :class="{picked:selectedTechnician===String(c.id)}">
            <td>{{c.displayName}} <b v-if="c.id===recommended()" class="pick-tag">推荐</b></td><td>{{c.qualifications||'暂无'}}</td>
            <td :class="{error:c.missing}">{{c.missing?'缺少 '+c.missing:qualificationName(c.qualificationAssessment,c.matchedRequiredQualificationCount,c.requiredQualificationCount)}}<small v-if="c.preferredQualificationCount"> · 优先 {{c.matchedPreferredQualificationCount}}/{{c.preferredQualificationCount}}</small></td>
            <td>{{c.activeTaskCount}}</td><td><button type="button" :class="{secondary:selectedTechnician!==String(c.id)}" :disabled="c.qualificationAssessment==='MISSING'||(detail.status==='DISPATCHED'&&c.id===detail.technicianUserId)" @click="selectedTechnician=String(c.id)">{{selectedTechnician===String(c.id)?'已选择':detail.status==='DISPATCHED'&&c.id===detail.technicianUserId?'当前负责':'选择'}}</button></td></tr></tbody>
        </table></div>
        <p v-if="!selectedTechnician" class="muted">{{recommended()?'请选择一名维修人员后派单。':'暂无合适人选，请核对服务区域和必需资质。'}}</p>
        <label>派单方式
          <select data-guide-field="assignmentMode" v-model="assignmentMode">
            <option value="NORMAL">普通派单（等待接收或拒绝）</option>
            <option value="FORCED">强制派单（15 分钟内确认收到）</option>
          </select>
        </label>
        <p v-if="assignmentMode==='FORCED'" class="muted">强制派单默认确认时限为 15 分钟；超时不会自动视为接单。</p>
        <label>派单备注（可选）<textarea data-guide-field="assignmentNote" v-model="assignmentNote" maxlength="1000"></textarea></label>
        <label v-if="['DISPATCHED','REWORKING'].includes(detail.status)">{{detail.status==='REWORKING'?'返修重新派单原因':'更换当前维修人员的原因'}}
          <textarea data-guide-field="assignmentReason" v-model="assignmentReason" maxlength="1000" required :placeholder="detail.status==='REWORKING'?'说明本轮返修的派单依据，可重新指派原维修人员。':'说明原维修人员无法继续承担任务的原因。'"></textarea>
        </label>
        <button :disabled="dispatchBusy||!selectedTechnician||!dispatchSummary?.candidates.length">
          {{detail.status==='REWORKING'?'创建返修派单':detail.status==='DISPATCHED'?'撤销当前派单并重新指派':'创建派单'}}
        </button>
        <button type="button" class="secondary" :disabled="dispatchBusy" @click="loadDispatch(detail.id)">刷新派单信息</button>
      </form>
      <h3 class="dispatch-heading">派单尝试历史 <small>共 {{dispatchHistory.length}} 次</small></h3>
      <RecordSearch><ul class="dispatch-log">
        <li v-for="assignment in dispatchHistory" :key="assignment.id" class="history-card">
          <div class="dispatch-title">
            <strong>第 {{assignment.assignmentNo}} 次 · {{assignment.assignmentMode==='FORCED'?'强制派单':'普通派单'}}</strong>
            <span class="tag" :data-result="assignment.status">{{assignmentStatusNames[assignment.status]||assignment.status}}</span>
          </div>
          <dl>
            <div><dt>维修人员</dt><dd>{{assignment.assignedToName}}</dd></div>
            <div><dt>派单人</dt><dd>{{assignment.assignedByName}}</dd></div>
            <div><dt>派单时间</dt><dd>{{date(assignment.assignedAt)}}</dd></div>
            <div v-if="assignment.responseDeadline"><dt>确认截止</dt><dd>{{date(assignment.responseDeadline)}}</dd></div>
          </dl>
          <p v-if="assignment.responseReason">拒绝原因：{{assignment.responseReason}}</p>
          <p v-if="assignment.resolutionReason">结束原因：{{assignment.resolutionReason}}</p>
          <p v-if="assignment.note">备注：{{assignment.note}}</p>
        </li>
        <li v-if="!dispatchHistory.length">暂无派单记录。</li>
      </ul></RecordSearch>
    </section>

    <section v-show="tab==='维修过程'" v-if="repairRounds.length||['IN_PROGRESS','PENDING_ACCEPTANCE','REWORKING'].includes(detail.status)" class="editor-inner">
      <h3>维修过程与结果</h3>
      <p v-if="repairError" class="error" role="alert">{{repairError}}</p>
      <article v-for="round in repairRounds" :key="round.id" class="repair-round-admin">
        <div class="section-head"><strong>第 {{round.roundNo}} 轮维修 · {{round.status==='IN_PROGRESS'?'维修中':round.status==='SUBMITTED'?'待验收':round.status}}</strong>
          <span class="muted">开始：{{date(round.startedAt)}}{{round.submittedAt?' · 提交：'+date(round.submittedAt):''}}</span></div>
        <div v-if="round.safetyAssessment" class="editor-inner">
          <strong>作业安全检查：{{round.safetyAssessment.assessmentStatus==='CLEARED'?'已通过':'未通过'}}</strong>
          <small class="muted">第 {{round.safetyAssessment.assessmentNo}} 次 · {{date(round.safetyAssessment.checkedAt)}}</small>
          <ul><li v-for="check in round.safetyAssessment.checks" :key="check.itemCode">
            {{check.label}} · {{check.outcome==='PASS'?'符合':check.outcome==='FAIL'?'未通过':'不适用'}}
            <span v-if="check.explanation"> · {{check.explanation}}</span>
          </li></ul>
        </div>
        <RecordSearch><ul class="report-timeline">
          <li v-for="record in round.records" :key="record.id">
            <time>{{date(record.createdAt)}}</time><strong>{{repairRecordNames[record.recordType]||record.recordType}}</strong>
            <p>{{record.content}}</p>
            <small v-if="record.correctsRecordId">更正记录 #{{record.correctsRecordId}} · {{record.correctionReason}}</small>
            <small v-if="record.metadata?.arrivalMethod">到场方式：{{record.metadata.arrivalMethod==='MANUAL'?'手动确认':'定位辅助'}}</small>
          </li>
        </ul></RecordSearch>
        <div v-if="repairEvidence[round.id]?.length" class="evidence-list">
          <strong>维修图片证据</strong>
          <ul><li v-for="item in repairEvidence[round.id]" :key="item.id">
            {{item.evidenceType==='ARRIVAL'?'到场现场照片':'维修后照片'}}：{{item.fileName}} · {{Math.round(item.byteSize/1024)}} KiB
            <AttachmentPreview :file="item" :round-id="round.id" />
          </li></ul>
        </div>
        <div v-if="round.submission" class="submission-detail">
          <strong>维修结果</strong>
          <p>故障诊断：{{round.submission.diagnosis}}</p>
          <p>处理措施：{{round.submission.actionTaken}}</p>
          <p>结果说明：{{round.submission.resultSummary}}</p>
          <small>提交时间：{{date(round.submission.submittedAt)}}</small>
        </div>
      </article>
      <p v-if="!repairRounds.length&&!repairError" class="muted">暂无维修轮次。</p>
    </section>

    <section v-show="tab==='关联报告'" class="editor-inner">
      <h3>来源报告与追加记录</h3>
      <p class="muted">同一工单可关联多份报告；每份报告同一时点最多有一条有效关联。纠正时先使原关联失效，再追加新关联。</p>
      <div v-for="link in detail.reportLinks" :key="link.linkId" class="editor-inner">
        <div class="section-head"><strong>{{link.reportNo}} · {{link.linkStatus==='ACTIVE'?'当前有效':'历史已失效'}}</strong>
          <span>{{link.linkType==='INITIAL'?'建单来源':link.linkType==='ADDITIONAL'?'追加关联':'纠正后关联'}}</span></div>
        <p>{{link.description}}</p>
        <p class="muted">上报人：{{link.reporterName}} · 上报时间：{{date(link.submittedAt)}} · 关联人：{{link.linkedByName}}</p>
        <p>关联原因：{{link.linkReason}}</p>
        <p v-if="link.revokedAt">失效时间：{{date(link.revokedAt)}} · 纠正原因：{{link.revokeReason}}</p>
        <form v-if="link.linkStatus==='ACTIVE'" @submit.prevent="correctAssociation(link)">
          <h4>纠正此报告的关联</h4>
          <label>新的目标工单<select v-model="correctionTargets[link.linkId]">
            <option value="">请选择另一张同设施、同故障类别的活动工单</option>
            <option v-for="candidate in correctionCandidates[link.linkId]||[]" :key="candidate.workOrderId" :value="String(candidate.workOrderId)">
              {{candidate.workOrderNo}} · {{statusNames[candidate.status]||candidate.status}} · {{candidate.eventDescription}}
            </option>
          </select></label>
          <label>纠正原因<textarea v-model="correctionReasons[link.linkId]" maxlength="1000" placeholder="说明原关联错误以及正确目标工单。"></textarea></label>
          <button :disabled="busy||correctionBusy!==null||!(correctionCandidates[link.linkId]||[]).length">确认纠正关联</button>
          <p v-if="!(correctionCandidates[link.linkId]||[]).length" class="muted">当前没有其他符合条件的活动工单，不能执行关联纠正。</p>
        </form>
      </div>
      <p v-if="!detail.reportLinks.length">暂无关联报告。</p>
    </section>

    <section v-show="tab==='关联报告'" class="editor-inner">
      <h3>关联纠正历史</h3>
      <RecordSearch><ul class="report-timeline"><li v-for="c in detail.linkCorrections" :key="c.id">
        <time>{{date(c.createdAt)}}</time><strong>{{c.reportNo}}：{{c.sourceWorkOrderNo}} → {{c.targetWorkOrderNo}}</strong>
        <p>{{c.reason}}</p><small>{{c.actorName}}</small>
      </li><li v-if="!detail.linkCorrections.length">暂无关联纠正记录。</li></ul></RecordSearch>
    </section>

    <section v-show="tab==='事件记录'" class="editor-inner">
      <h3>工单事件记录</h3>
      <RecordSearch><ul class="report-timeline"><li v-for="e in detail.events" :key="e.id">
        <time>{{date(e.createdAt)}}</time><span>{{e.actorName || "系统"}}{{describeEvent(e.eventCode,e.details)}}</span>
      </li><li v-if="!detail.events.length">暂无事件记录。</li></ul></RecordSearch>
    </section>
  </section>
</DetailDialog>
</section>
</template>

<style scoped>
.filters.order-filters{grid-template-columns:repeat(3,minmax(0,1fr)) minmax(13em,1.45fr) auto auto}
.order-filters label,.order-filters button{white-space:nowrap}
.order-filters select,.order-filters input{min-width:0;width:100%}
.dispatch-heading,.dispatch-title{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}
.dispatch-heading small,.dispatch-log dt{color:#587282;font-weight:400;font-size:13px}
.dispatch-log{list-style:none;margin:12px 0;padding:0;display:grid;gap:12px}
.dispatch-log .history-card{border:1px solid #d7e5e4;border-radius:12px;padding:16px;background:#f8fbfb}
.dispatch-title{padding-bottom:12px;border-bottom:1px solid #dce8e7}
.dispatch-log dl{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(165px,100%),1fr));gap:14px;margin:14px 0 0}
.dispatch-log dd{margin:5px 0 0;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}
.dispatch-log p{margin:12px 0 0;overflow-wrap:anywhere}
.tag[data-result=PENDING_RESPONSE]{background:#fff0cb;color:#855007}
.tag[data-result=DECLINED]{background:#ffe2dc;color:#932117}
.tag[data-result=EXPIRED]{background:#ede8ff;color:#593b99}
.tag[data-result=REVOKED]{background:#e4eaef;color:#475569}
.tag[data-result=ACCEPTED]{background:#def4e9;color:#156246}
.dispatch-skills{background:#f2f8f6;border-radius:10px;padding:16px;margin:16px 0}.dispatch-skills b{margin-right:18px}.dispatch-skills p{margin:0 0 12px}.dispatch-skills summary{color:#086e65;cursor:pointer;font-weight:600}.dispatch-skills table{margin-top:14px}

.order-actions{display:flex;align-items:center;gap:14px;margin-left:auto}
.order-actions a,.order-actions button{display:inline-flex;align-items:center;justify-content:center;height:40px;box-sizing:border-box;padding:0 18px;border:1px solid #b9cec9;border-radius:8px;background:white;color:#265f57;font:inherit;font-weight:600;text-decoration:none;margin:0;white-space:nowrap}
.order-actions a:hover,.order-actions button:hover{background:#edf6f3}
.order-actions a.next-review{background:#326c63;color:white;border-color:#326c63}
.order-actions a.next-review:hover{background:#23574f}
</style>

<style scoped>
.picked{background:#ecf8f3}.pick-tag{color:#206859;background:#d9f2e6;border-radius:6px;padding:4px 7px}.toggle-missing{display:flex;align-items:center;gap:9px}.toggle-missing input{width:16px;height:16px}
</style>