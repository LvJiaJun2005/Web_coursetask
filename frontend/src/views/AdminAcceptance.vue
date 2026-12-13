<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { acceptance, workOrders } from '../api'
import type { AcceptanceAssignee, AcceptanceAssignment, AcceptanceDecision, TerminationRequest, WorkOrderDetail } from '../api'
import { useAuth } from '../auth'

const auth=useAuth()
const orders=ref<{id:number;workOrderNo:string;facilityName:string;status:string;regionName:string;rowVersion:number}[]>([])
const selectedId=ref<number|null>(null)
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

async function loadOrders(){
  loading.value=true;error.value=''
  try{
    const params=new URLSearchParams({page:'1',size:'100'})
    const result=await workOrders.list(params)
    orders.value=result.data.items.map(item=>({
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
    detail.value=d.data;assignments.value=a.data;eligible.value=users.data
    decisions.value=history.data;terminations.value=requests.data
    selectedAcceptorId.value=users.data[0]?.id??null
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
  const result=await workOrders.list(new URLSearchParams({page:'1',size:'100'}))
  orders.value=result.data.items.map(item=>({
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
</script>

<template>
  <section class="admin-acceptance-page">
    <div class="section-head">
      <div>
        <span class="eyebrow">D5 · 管理员工作台</span>
        <h1>验收指派与特殊终止管理</h1>
        <p class="muted">仅能管理当前区域授权范围内的工单。所有指派变更和终止审批均保留历史。</p>
      </div>
      <button class="secondary" :disabled="loading" @click="loadOrders()">刷新工单</button>
    </div>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <p v-if="error" class="error" role="alert">{{error}}</p>

    <div class="admin-layout">
      <aside class="panel order-list">
        <h2>工单列表</h2>
        <button v-for="item in orders" :key="item.id" class="order-item"
          :class="{selected:selectedId===item.id}" @click="selectOrder(item.id)">
          <strong>{{item.workOrderNo}}</strong>
          <span>{{item.facilityName}} · {{item.regionName}}</span>
          <small>{{statusNames[item.status]||item.status}}</small>
        </button>
        <p v-if="!orders.length&&!loading" class="muted">当前授权范围内没有工单。</p>
      </aside>

      <main v-if="detail" class="panel order-detail">
        <div class="section-head">
          <div>
            <span class="eyebrow">{{detail.regionName}}</span>
            <h2>{{detail.workOrderNo}}</h2>
          </div>
          <span class="status-pill">{{statusNames[detail.status]||detail.status}}</span>
        </div>
        <p class="muted">{{detail.facilityName}} · {{detail.facilityNo}} · 当前版本 {{detail.rowVersion}}</p>

        <section class="editor">
          <h3>验收人员变更</h3>
          <p class="muted">更换验收人员不会修改 D3 的原始 current_acceptance_user_id；当前责任以 D5 指派历史中的 ACTIVE 指针为准。</p>
          <div v-if="assignments.length" class="history-list">
            <div v-for="item in assignments" :key="item.id" class="history-row">
              <strong>{{item.acceptorName}}</strong><span>第 {{item.assignmentNo}} 次指派 · {{item.status}}</span>
              <small>{{item.reason}}</small>
            </div>
          </div>
          <form @submit.prevent="changeAssignee">
            <label>新验收人员
              <select v-model.number="selectedAcceptorId" required>
                <option v-for="user in eligible" :key="user.id" :value="user.id">{{user.displayName}}（#{{user.id}}）</option>
              </select>
            </label>
            <label>变更原因<textarea v-model="assignmentReason" maxlength="1000" required /></label>
            <button :disabled="saving||!canChangeAssignee||!eligible.length||!assignmentReason.trim()">保存验收人员变更</button>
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
          <p v-if="!decisions.length" class="muted">暂无 D5 验收决定。</p>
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
              <strong>申请 #{{item.id}} · {{item.status}}</strong>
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
</style>
