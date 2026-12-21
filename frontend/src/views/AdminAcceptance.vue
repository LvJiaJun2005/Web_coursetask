<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { acceptance, workOrders } from '../api'
import type { AcceptanceAssignee, AcceptanceAssignment, AcceptanceDecision, TerminationRequest, WorkOrderDetail } from '../api'
import { useAuth } from '../auth'

const auth=useAuth()
const orders=ref<{id:number;workOrderNo:string;facilityName:string;status:string;regionName:string;rowVersion:number}[]>([])
import {useRoute} from 'vue-router'
const selectedId=ref<number|null>(Number(useRoute().query.order)||null)
const detail=ref<WorkOrderDetail|null>(null)
const eligible=ref<AcceptanceAssignee[]>([])
const assignments=ref<AcceptanceAssignment[]>([])
const decisions=ref<AcceptanceDecision[]>([])
const terminations=ref<TerminationRequest[]>([])
const selectedAcceptorId=ref<number|null>(null)
const assignmentReason=ref('')
const terminationReason=ref('')
const terminationEvidence=ref('')
const decisionReason=ref('')
const loading=ref(false)
const saving=ref(false)
const error=ref('')
const notice=ref('')
const pendingIdempotency=ref<Record<string,string>>({})
function commandSlot(scope:string,payload:unknown){return `${scope}:${JSON.stringify(payload)}`}
function commandKey(scope:string,payload:unknown){
  const slot=commandSlot(scope,payload)
  const existing=pendingIdempotency.value[slot]
  if(existing)return existing
  const key=crypto.randomUUID()
  pendingIdempotency.value={...pendingIdempotency.value,[slot]:key}
  return key
}
function clearCommandKey(scope:string,payload:unknown){
  const next={...pendingIdempotency.value}
  delete next[commandSlot(scope,payload)]
  pendingIdempotency.value=next
}

const canRequestTermination=computed(()=>!!detail.value
  &&['PENDING_DISPATCH','DISPATCHED','PENDING_ACCEPTANCE','REWORKING'].includes(detail.value.status))
const canChangeAssignee=computed(()=>!!detail.value
  &&!['CLOSED','CANCELLED','TERMINATED'].includes(detail.value.status)
  &&assignments.value.some(item=>['ACTIVE','INACTIVE'].includes(item.status)))
const statusNames:Record<string,string>={
  PENDING_DISPATCH:'待派单',DISPATCHED:'已派单',IN_PROGRESS:'维修中',
  PENDING_ACCEPTANCE:'待验收',REWORKING:'返修中',CLOSED:'已关闭',
  CANCELLED:'已取消',TERMINATED:'已终止'
}

function message(e:unknown){return e instanceof Error?e.message:'操作失败，请刷新后重试。'}

async function allOrders(){
  const rows:import('../api').WorkOrderPage['items']=[]
  for(let page=1;;page++){
    const {data}=await workOrders.list(new URLSearchParams({page:String(page),size:'100'}))
    rows.push(...data.items)
    if(!data.items.length||rows.length>=data.total)return rows
  }
}
async function loadOrders(){
  loading.value=true;error.value=''
  try{
    orders.value=(await allOrders()).map(item=>({
      id:item.id,workOrderNo:item.workOrderNo,facilityName:item.facilityName,
      status:item.status,regionName:item.regionName,rowVersion:item.rowVersion
    }))
    const next=selectedId.value&&orders.value.some(item=>item.id===selectedId.value)
      ?selectedId.value:(orders.value[0]?.id??null)
    selectedId.value=next
    if(next)await loadOrder(next)
    else clearOrder()
  }catch(e){error.value=message(e)}
  finally{loading.value=false}
}

function clearOrder(){
  detail.value=null;eligible.value=[];assignments.value=[];decisions.value=[];terminations.value=[]
}

async function loadOrder(id:number){
  error.value=''
  try{
    const [d,a,users,history,requests]=await Promise.all([
      workOrders.detail(id),acceptance.assignments(id),acceptance.eligibleAcceptors(id),
      acceptance.decisions(id),acceptance.terminations(id)
    ])
    if(selectedId.value!==id)return
    detail.value=d.data;assignments.value=a.data;eligible.value=users.data.filter(user=>!a.data.some(x=>x.status==="ACTIVE"&&x.acceptorUserId===user.id))
    decisions.value=history.data;terminations.value=requests.data
    selectedAcceptorId.value=eligible.value[0]?.id??null
    assignmentReason.value='根据工单区域与人员资质调整验收责任。'
    terminationReason.value='';terminationEvidence.value='';decisionReason.value=''
  }catch(e){error.value=message(e);clearOrder()}
}

async function selectOrder(id:number){selectedId.value=id;await loadOrder(id)}

async function changeAssignee(){
  if(!detail.value||!selectedId.value||!selectedAcceptorId.value||!assignmentReason.value.trim())return
  saving.value=true;error.value='';notice.value=''
  try{
    const body={acceptanceUserId:selectedAcceptorId.value,reason:assignmentReason.value.trim()}
    const scope=`acceptance-assignee:${selectedId.value}`
    const payload=[selectedId.value,detail.value.rowVersion,body]
    const key=commandKey(scope,payload)
    await acceptance.changeAssignee(selectedId.value,body,detail.value.rowVersion,key)
    clearCommandKey(scope,payload)
    notice.value='验收人员已变更，原指派历史已保留。'
    await loadOrder(selectedId.value)
    await loadOrdersWithoutSelection()
  }catch(e){error.value=message(e)}
  finally{saving.value=false}
}

async function loadOrdersWithoutSelection(){
  orders.value=(await allOrders()).map(item=>({
    id:item.id,workOrderNo:item.workOrderNo,facilityName:item.facilityName,
    status:item.status,regionName:item.regionName,rowVersion:item.rowVersion
  }))
}

async function requestTermination(){
  if(!detail.value||!selectedId.value||!terminationReason.value.trim()||!terminationEvidence.value.trim())return
  saving.value=true;error.value='';notice.value=''
  try{
    const body={reason:terminationReason.value.trim(),evidenceDescription:terminationEvidence.value.trim()}
    const scope=`termination-request:${selectedId.value}`
    const payload=[selectedId.value,detail.value.rowVersion,body]
    const key=commandKey(scope,payload)
    await acceptance.requestTermination(selectedId.value,detail.value.rowVersion,body,key)
    clearCommandKey(scope,payload)
    notice.value='特殊终止申请已提交，必须由另一名授权管理员审批。'
    await loadOrder(selectedId.value)
  }catch(e){error.value=message(e)}
  finally{saving.value=false}
}

async function decideTermination(item:TerminationRequest,decision:'APPROVE'|'REJECT'){
  if(!detail.value||!decisionReason.value.trim())return
  saving.value=true;error.value='';notice.value=''
  try{
    const currentVersion=detail.value.rowVersion
    const body={decision,reason:decisionReason.value.trim()}
    const scope=`termination-decision:${item.id}`
    const payload=[item.id,currentVersion,body]
    const key=commandKey(scope,payload)
    await acceptance.decideTermination(item.id,currentVersion,body,key)
    clearCommandKey(scope,payload)
    notice.value=decision==='APPROVE'?'特殊终止已批准，工单已终止。':'特殊终止申请已拒绝。'
    await loadOrder(item.workOrderId)
    await loadOrdersWithoutSelection()
  }catch(e){error.value=message(e)}
  finally{saving.value=false}
}

onMounted(()=>loadOrders())
const selectedState=ref('')
const queryText=ref('')
</script>

<template>
  <section class="admin-acceptance-page">
    <div class="section-head">
      <div>
        <span class="eyebrow">管理员工作台</span>
        <h1>验收指派与特殊终止管理</h1>
        
      </div>
      <button class="secondary" :disabled="loading" @click="loadOrders()">刷新工单</button>
    </div>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <p v-if="error" class="error" role="alert">{{error}}</p>

    <div class="admin-layout">
      <aside class="panel order-list">
        <div class="middle-search"><h2>工单列表</h2><input v-model.trim="queryText" placeholder="搜索工单、设施或校区"><select v-model="selectedState"><option value="">全部工单状态</option><option v-for="(text,key) in statusNames" :key="key" :value="key">{{text}}</option></select></div>
        <button v-for="item in orders.filter(x=>(!selectedState||x.status===selectedState)&&[x.workOrderNo,x.facilityName,x.regionName].join().toLowerCase().includes(queryText.toLowerCase()))" :key="item.id" class="order-item"
          :class="{selected:selectedId===item.id}" @click="selectOrder(item.id)">
          <strong>{{item.workOrderNo}}</strong>
          <span>{{item.facilityName}} · {{item.regionName}}</span>
          <small class="tag" :data-state="item.status">{{statusNames[item.status]}}</small>
        </button>
        <p v-if="!orders.length&&!loading" class="muted">当前授权范围内没有工单。</p>
      </aside>

      <main v-if="detail" :key="detail.id" class="panel order-detail">
        <div class="section-head">
          <div>
            <span class="eyebrow">{{detail.regionName}}</span>
            <h2>{{detail.workOrderNo}}</h2>
          </div>
          <span class="tag" :data-state="detail.status">{{statusNames[detail.status]||detail.status}}</span>
        </div>
        <p class="muted">{{detail.facilityName}} · {{detail.facilityNo}} · 当前版本 {{detail.rowVersion}}</p>

        <section class="editor">
          <h3>验收派单</h3>
          <p v-if="canChangeAssignee" class="muted">{{detail.status==='PENDING_ACCEPTANCE'?'维修已完成，改派后新负责人可立即验收。':'维修人员提交结果后，系统自动派发验收任务。'}}</p>
          <div v-if="assignments.length" class="history-list">
            <div v-for="item in assignments" :key="item.id" class="history-row">
              <strong>{{item.acceptorName}}</strong><span>第 {{item.assignmentNo}} 次指派 · {{({ACTIVE:'当前负责',INACTIVE:'已失效',RESOLVED:'已完成',REPLACED:'已转交',CANCELLED:'已取消',PENDING:'待处理',APPROVED:'已批准',REJECTED:'已驳回'} as Record<string,string>)[item.status]||'已记录'}}</span>
              <small>{{item.reason}}</small>
            </div>
          </div>
          <form v-if="canChangeAssignee" @submit.prevent="changeAssignee">
            <p v-if="!eligible.length">当前服务区域暂无其他可选验收人员。</p><label>新验收人员
              <select v-model.number="selectedAcceptorId" required>
                <option v-for="user in eligible" :key="user.id" :value="user.id">{{user.displayName}}（#{{user.id}}）</option>
              </select>
            </label>
            <label>变更原因<textarea v-model="assignmentReason" maxlength="1000" required /></label>
            <button :disabled="saving||!canChangeAssignee||!eligible.length||!assignmentReason.trim()">{{detail.status==='PENDING_ACCEPTANCE'?'改派验收任务':'预先指定验收人'}}</button>
          </form>
          <p v-if="!eligible.length" class="muted">当前区域没有符合条件的验收人员；已参与该工单维修的人员会自动排除。</p>
        </section>

        <section class="editor">
          <h3>验收决定历史</h3>
          <div v-for="item in decisions" :key="item.id" class="history-row">
            <strong>第 {{item.roundNo}} 轮：{{item.decision==='ACCEPT'?'验收通过':'验收不通过'}}</strong>
            <span>{{item.acceptorName}} · {{new Date(item.decidedAt).toLocaleString()}}</span>
            <small>{{item.opinion}}</small>
            <small v-if="item.rejectionReason">返修原因：{{item.rejectionReason}}</small>
          </div>
          <p v-if="!decisions.length" class="muted">暂无验收决定。</p>
        </section>

        <section class="editor">
          <h3>特殊终止申请</h3>
          <p v-if="detail.status==='IN_PROGRESS'" class="error">工单正在维修中。当前规则不允许直接申请终止，必须先定义并实现安全中止流程。</p>
          <form v-else-if="canRequestTermination" @submit.prevent="requestTermination">
            <label>申请原因<textarea v-model="terminationReason" maxlength="1000" required /></label>
            <label>证据说明<textarea v-model="terminationEvidence" maxlength="2000" required /></label>
            <button :disabled="saving||!terminationReason.trim()||!terminationEvidence.trim()">提交特殊终止申请</button>
          </form>
          <p v-else class="muted">当前工单状态不支持特殊终止申请。</p>
          <div v-for="item in terminations" :key="item.id" class="termination-card">
            <div class="section-head">
              <strong>申请 #{{item.id}} · {{({ACTIVE:'当前负责',INACTIVE:'已失效',RESOLVED:'已完成',REPLACED:'已转交',CANCELLED:'已取消',PENDING:'待处理',APPROVED:'已批准',REJECTED:'已驳回'} as Record<string,string>)[item.status]||'已记录'}}</strong>
              <small>{{item.requesterName}} · {{new Date(item.requestedAt).toLocaleString()}}</small>
            </div>
            <p>{{item.reason}}</p><small>证据说明：{{item.evidenceDescription}}</small>
            <small>申请时工单状态：{{statusNames[item.requestedStatus]||item.requestedStatus}}
              · 版本 {{item.requestedWorkOrderRowVersion}}</small>
            <p v-if="item.decisionReason" class="muted">审批意见：{{item.decisionReason}}</p>
            <small v-if="item.decidedWorkOrderStatus!==null">
              审批时工单状态：{{statusNames[item.decidedWorkOrderStatus]||item.decidedWorkOrderStatus}}
              · 版本 {{item.decidedWorkOrderRowVersion}}
            </small>
            <div v-if="item.status==='PENDING'&&Number(item.requestedBy)!==Number(auth.session.userId)" class="decision-form">
              <label>审批意见<textarea v-model="decisionReason" maxlength="1000" placeholder="填写批准或拒绝理由" /></label>
              <div class="actions">
                <button :disabled="saving||!decisionReason.trim()" @click="decideTermination(item,'APPROVE')">批准终止</button>
                <button class="secondary danger" :disabled="saving||!decisionReason.trim()" @click="decideTermination(item,'REJECT')">拒绝申请</button>
              </div>
            </div>
            <p v-else-if="item.status==='PENDING'" class="muted">申请人不能审批自己的申请，等待另一名授权管理员处理。</p>
          </div>
          <p v-if="!terminations.length" class="muted">暂无特殊终止申请。</p>
        </section>
      </main>
      <main v-else class="panel empty-detail"><h2>选择一张工单</h2></main>
    </div>
  </section>
</template>

<style scoped>
.admin-acceptance-page{display:grid;gap:18px}.admin-layout{display:grid;grid-template-columns:minmax(250px,320px) minmax(0,1fr);gap:18px;align-items:start}
.order-list{display:grid;gap:9px}.order-item{display:grid;gap:5px;text-align:left;color:#18324b;background:#f8fbfe;border:1px solid #dbe5ef}
.order-item.selected{border-color:#205a96;background:#edf5fd}.order-item span,.order-item small{color:#61758a;font-size:12px}
.order-detail{display:grid;gap:16px}.status-pill{background:#edf3f9;border-radius:20px;padding:5px 10px;font-size:12px}
.editor{display:grid;gap:12px;margin:0}.editor h3{margin:0}.history-list{display:grid;gap:8px}
.history-row,.termination-card{display:grid;gap:5px;padding:12px;border:1px solid #e0e8f0;border-radius:8px}
.history-row span,.history-row small,.termination-card small{color:#61758a}.decision-form{display:grid;gap:10px;margin-top:10px}
.actions{display:flex;gap:8px;flex-wrap:wrap}.danger{color:#a84444;border-color:#a84444;background:#fff}
.empty-detail{min-height:240px;display:grid;place-items:center}
@media(max-width:850px){.admin-layout{grid-template-columns:1fr}}
.admin-acceptance-page{height:100%;display:flex;flex-direction:column;min-height:0}
.admin-layout{flex:1;min-height:0;align-items:stretch}
.admin-layout>.panel{overflow-y:auto;overscroll-behavior:contain;min-height:0;align-content:start;scrollbar-gutter:stable}
.order-item .tag{justify-self:start;color:#11624e}
.admin-layout [data-state=PENDING_DISPATCH]{background:#fff0cc;color:#925000}
.admin-layout [data-state=DISPATCHED]{background:#deecff;color:#184f9d}
.admin-layout [data-state=REWORKING],.admin-layout [data-state=TERMINATED]{background:#ffe3e6;color:#992135}
.admin-layout [data-state=PENDING_ACCEPTANCE]{background:#efe5ff;color:#6a37aa}
</style>
