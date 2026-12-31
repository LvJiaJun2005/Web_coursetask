<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import {useRoute} from 'vue-router'
const todo=ref(!!useRoute().query.todo)
const number=String(useRoute().query.number??'')
import { onMounted, ref } from 'vue'
import { ApiError, errorMessage, workOrders, type TechnicianAssignment } from '../api'

const items=ref<TechnicianAssignment[]>([])
const busy=ref(false)
const busyId=ref<number|null>(null)
const error=ref('')
const notice=ref('')
const reasons=ref<Record<number,string>>({})
const responseKeys=ref<Record<number,{signature:string;key:string}>>({})

function date(value:string|null|undefined){return value?new Date(value).toLocaleString():'—'}
function priorityName(value:string){return value==='URGENT'?'紧急':value==='HIGH'?'较高':'普通'}
function localError(e:unknown){return errorMessage(e)}

async function load(){
  if(busy.value)return
  busy.value=true;error.value=''
  try{
    const result=await workOrders.myAssignments()
    items.value=result.data
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
}

async function respond(item:TechnicianAssignment,decision:'ACCEPT'|'DECLINE'){
  if(busyId.value!==null)return
  const reason=reasons.value[item.assignmentId]?.trim()||''
  if(decision==='DECLINE'&&!reason){error.value='拒绝派单前必须填写原因。';return}
  const body={decision,reason:decision==='DECLINE'?reason:null}
  const signature=JSON.stringify({assignmentId:item.assignmentId,body})
  if(!responseKeys.value[item.assignmentId]||responseKeys.value[item.assignmentId].signature!==signature){
    responseKeys.value[item.assignmentId]={signature,key:crypto.randomUUID()}
  }
  busyId.value=item.assignmentId;error.value='';notice.value=''
  try{
    await workOrders.respond(item.workOrderId,item.assignmentId,body,responseKeys.value[item.assignmentId].key)
    delete responseKeys.value[item.assignmentId]
    notice.value=decision==='ACCEPT'
      ?'已接单，可直接进入维修工作台。'
      :'已拒绝派单，工单已退回管理员待派发队列。'
    await load()
  }catch(e){
    error.value=localError(e)
    if(e instanceof ApiError&&e.status===409)await load()
  }finally{busyId.value=null}
}

onMounted(load)
const query=ref(number)
</script>

<template>
  <section class="panel">
    <div class="section-head">
      <div>
        <span class="eyebrow">维修人员工作台</span>
        <PageHeading>我的派单</PageHeading>
        
      </div>
      <button class="secondary" :disabled="busy" @click="load">刷新</button>
    </div>
    <p v-if="error" class="error" role="alert">{{error}}</p>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <p v-if="busy&&!items.length" class="muted">正在加载派单…</p>
    <div v-if="!busy&&!items.length" class="empty">当前没有分配给你的有效派单。</div>
    <input type="search" data-guide-field="query" v-model.trim="query" placeholder="搜索工单、设施、校区或故障">
    <label><input type="checkbox" v-model="todo"> 只看待接单</label><article v-for="item in items.filter(x=>(!todo||x.assignmentStatus==='PENDING_RESPONSE')&&[x.workOrderNo,x.facilityNo,x.facilityName,x.regionName,x.eventDescription].join().toLowerCase().includes(query.toLowerCase()))" :key="item.assignmentId" class="assignment-card">
      <div class="section-head">
        <div>
          <span class="eyebrow">{{item.assignmentMode==='FORCED'?'强制派单':'普通派单'}} · 第 {{item.assignmentNo}} 次</span>
          <h2>{{item.workOrderNo}}</h2>
        </div>
        <span class="status-pill" :class="item.assignmentStatus==='PENDING_RESPONSE'?'pending':'accepted'">
          {{item.assignmentStatus==='PENDING_RESPONSE'?'等待确认':'已接收'}}
        </span>
      </div>
      <div class="assignment-grid">
        <div><small>设施</small><strong>{{item.facilityName}}（{{item.facilityNo}}）</strong></div>
        <div><small>区域</small><strong>{{item.regionName}}</strong></div>
        <div><small>优先级</small><strong>{{priorityName(item.priority)}}</strong></div>
        <div><small>派单时间</small><strong>{{date(item.assignedAt)}}</strong></div>
        <div><small>确认截止时间</small><strong>{{item.responseDeadline?date(item.responseDeadline):'未设置'}}</strong></div>
        <div><small>工单状态</small><strong>{{item.workOrderStatus==='DISPATCHED'?'已派发':item.workOrderStatus}}</strong></div>
      </div>
      <p class="description">{{item.eventDescription}}</p>
      <p v-if="item.note" class="muted">管理员备注：{{item.note}}</p>
      <template v-if="item.assignmentStatus==='PENDING_RESPONSE'">
        <label>拒绝原因（选择拒绝时必填）
          <textarea data-guide-field="reasons" v-model="reasons[item.assignmentId]" maxlength="1000" placeholder="如当前技能不匹配、设备/人员条件不足或无法按时到场，请说明原因。"></textarea>
        </label>
        <div class="actions">
          <button :disabled="busyId!==null" data-tip="accept" @click="respond(item,'ACCEPT')">
            {{busyId===item.assignmentId?'正在提交…':'确认接收'}}
          </button>
          <button class="secondary" :disabled="busyId!==null" @click="respond(item,'DECLINE')">拒绝派单</button>
        </div>
      </template>
      <p v-else class="notice">已接单　<RouterLink class="repair-entry" :to="{path:'/technician/repairs',query:{workOrderId:item.workOrderId}}">进入维修工作台</RouterLink></p>
    </article>
  </section>
</template>

<style scoped>
.assignment-card{border:1px solid var(--border,#d7dee8);border-radius:14px;padding:18px;margin-top:16px;background:var(--surface,#fff)}
.assignment-card h2{font-size:1.15rem;margin:4px 0}
.assignment-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:12px;margin:16px 0}
.assignment-grid div{display:flex;flex-direction:column;gap:4px}
.assignment-grid small{color:var(--muted,#667085)}
.assignment-grid strong{font-weight:600}
.description{white-space:pre-wrap;line-height:1.6}
.status-pill{border-radius:999px;padding:5px 10px;font-size:.82rem;white-space:nowrap}
.status-pill.pending{background:#fff3cd;color:#7a4b00}
.status-pill.accepted{background:#e8f5ed;color:#17633b}
.actions{display:flex;gap:10px;margin-top:12px;flex-wrap:wrap}
.empty{padding:28px 8px;color:var(--muted,#667085);text-align:center}
@media(max-width:600px){.assignment-card{padding:13px}.section-head{align-items:flex-start}}
.repair-entry{display:inline-block;background:var(--jade);color:white;text-decoration:none;padding:9px 18px;border-radius:8px;margin-left:12px}
</style>
