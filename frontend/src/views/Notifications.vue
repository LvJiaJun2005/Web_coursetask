<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import Pager from "./Pager.vue"
import { computed,onMounted,onBeforeUnmount,ref } from 'vue'
import { errorMessage, notifications, type NotificationItem } from '../api'

import {useAuth} from '../auth'
const auth=useAuth()
const categories=computed(()=>({
 CAMPUS_USER:['全部','故障上报','处理结果'],
 TECHNICIAN:['全部','派单与维修','验收与返修'],
 ACCEPTOR:['全部','验收任务','验收与返修'],
 BUSINESS_ADMIN:['全部','故障上报','派单与维修','验收与返修','风险预警']
})[auth.session.roleCode!]??['全部'])
const items=ref<NotificationItem[]>([])
const query=ref('')
const filter=ref('全部')
const page=ref(1),total=ref(0),loaded=ref(false)
const visible=items
const unreadCount=ref(0)
import {useRoute} from 'vue-router'
const unreadOnly=ref(useRoute().query.unread==='1')
const busy=ref(false)
const readingId=ref<number|null>(null)
const error=ref('')
const notice=ref('')

const codeNames:Record<string,string>={
  FAULT_REPORT_CREATED:'故障上报', REPAIR_SUBMITTED:'维修已提交', ACCEPTANCE_ASSIGNED:'验收指派', ACCEPTANCE_COMPLETED:'验收完成', WORK_ORDER_REWORK_REQUIRED:'返修通知',
  ASSIGNMENT_CREATED:'收到新派单',
  ASSIGNMENT_ACCEPTED:'维修人员已接收',
  ASSIGNMENT_DECLINED:'派单被拒绝',
  ASSIGNMENT_EXPIRED:'派单确认超时',
  DISPATCH_FAILURE_THRESHOLD:'连续派单失败提醒',
  FAULT_ALERT_CREATED:'新增故障预警',
  FAULT_ALERT_ESCALATED:'故障预警等级升级',
  FAULT_ALERT_REVIEW_REQUIRED:'故障预警需要人工复核'
}
function date(value:string){return new Date(value).toLocaleString()}

let revision=0
let timer:number|undefined
function search(){
  clearTimeout(timer)
  ++revision
  page.value=1
  timer=window.setTimeout(load,250)
}
onBeforeUnmount(()=>{clearTimeout(timer);revision++})
function count(n:number){
  unreadCount.value=Math.max(0,n)
  window.dispatchEvent(new CustomEvent('campus-unread',{detail:unreadCount.value}))
}
async function load(){
  clearTimeout(timer)
  const id=++revision
  busy.value=true;error.value=''
  try{
    const {data}=await notifications.list(unreadOnly.value,page.value,20,query.value,filter.value==='全部'?'':filter.value)
    if(id!==revision)return
    total.value=data.total
    if(!data.items.length&&page.value>1){
      page.value=Math.max(1,Math.ceil(data.total/20))
      await load()
      return
    }
    items.value=data.items
    loaded.value=true
    count(data.unreadCount)
  }catch(e){if(id===revision)error.value=errorMessage(e)}
  finally{if(id===revision)busy.value=false}
}

import {useRouter} from 'vue-router'
import {canOpen} from '../router'
const router=useRouter()
function destination(item:NotificationItem){
  const role=auth.session.roleCode
  const id=item.resourceId
  const number=item.message.match(/WO-\d+-\d+/)?.[0]??''
  const order=item.orderId??(item.resourceType==='WORK_ORDER'?id:undefined)
  if(role==='CAMPUS_USER')return '/user/reports?report='+(item.reportId??(item.resourceType==='FAULT_REPORT'?id:''))
  if(role==='ACCEPTOR')return item.notificationCode==='ACCEPTANCE_COMPLETED'?'/acceptor/history?number='+number:'/acceptor/work-orders?order='+order
  if(role==='TECHNICIAN')return item.resourceType==='WORK_ORDER_ASSIGNMENT'?'/technician/assignments?number='+number:'/technician/history?number='+number
  if(item.resourceType==='FAULT_ALERT')return '/admin/alerts?alertId='+id
  if(item.resourceType==='FAULT_REPORT')return '/admin/fault-reports?report='+id
  if(item.notificationCode==='REPAIR_SUBMITTED'&&canOpen('/admin/acceptance'))return '/admin/acceptance?order='+order
  return '/admin/work-orders?dispatch='+(order??'')
}
async function jump(item:NotificationItem){
  if(!item.readAt){await markRead(item);if(error.value)return}
  await router.push(destination(item))
}
async function markRead(item:NotificationItem){
  if(item.readAt||readingId.value!==null)return
  readingId.value=item.id;error.value='';notice.value=''
  try{
    const result=await notifications.markRead(item.id)
    item.readAt=result.data.readAt
    count(unreadCount.value-1)
    notice.value='已标记为已读。'
    if(unreadOnly.value||busy.value)await load()
  }catch(e){error.value=errorMessage(e)}
  finally{readingId.value=null}
}

onMounted(load)
</script>

<template>
  <section class="panel">
    <div class="section-head">
      <div>

        <PageHeading>消息中心</PageHeading>
        
      </div>
      <div class="toolbar"><input type="search" v-model.trim="query" placeholder="搜索消息或对象编号" @input="search"><select v-model="filter" @change="page=1;load()" aria-label="消息分类"><option v-for="label in categories" :key="label">{{label}}</option></select>
        <label class="filter-label"><input v-model="unreadOnly" type="checkbox"  :disabled="busy" @change="page=1;load()"> 仅看未读</label>
        <button class="secondary" :disabled="busy" @click="load">刷新</button>
      </div>
    </div>
    <div v-if="loaded" class="summary">未读消息 <strong>{{unreadCount}}</strong>　筛选结果 {{total}} 条
    <button class="secondary" :disabled="busy" v-if="query||filter!=='全部'||unreadOnly" @click="query='';filter='全部';page=1;unreadOnly=false;load()">重置筛选</button></div>
    <p v-if="error" class="error" role="alert">{{error}}</p>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <p v-if="busy&&!visible.length" class="muted">正在加载消息…</p>
    <p v-if="loaded&&!busy&&!visible.length" class="empty">暂无{{unreadOnly?'未读':''}}消息。</p>
    <article v-for="item in visible" :key="item.id" class="notification-card" :class="{unread:!item.readAt}">
      <div class="section-head">
        <div>
          <span class="eyebrow">{{codeNames[item.notificationCode]||(item.resourceType==='FAULT_ALERT'?'故障预警':'工单通知')}} · {{item.categoryCode==='WORK_ORDER_PROGRESS'?'工单进度':'系统消息'}}</span>
          <h2>{{item.title}}</h2>
        </div>
        <span v-if="!item.readAt" class="unread-pill">未读</span>
        <span v-else class="read-label">已读</span>
      </div>
      <p>{{item.message}}</p>
      <footer>
        <time>{{date(item.createdAt)}}</time>
        <span v-if="item.resourceType==='FAULT_ALERT'">故障预警 #{{item.resourceId}}</span><span v-else>{{item.resourceType==='FAULT_REPORT'?'故障报告':item.resourceType==='WORK_ORDER'?'工单':'派单记录'}} #{{item.resourceId}}</span>
        <div class="message-actions">
        <button v-if="!item.readAt" class="secondary" :disabled="readingId!==null" @click="markRead(item)">
          {{readingId===item.id?'提交中…':'标记已读'}}
        </button>
        <button v-if="canOpen(destination(item).split('?')[0])" :disabled="busy||readingId!==null" @click="jump(item)">跳转查看</button>
        </div>
      </footer>
    </article>
    <Pager :page="page" :total="total" :busy="busy" @change="page=$event;load()" />
  </section>
</template>

<style scoped>
.toolbar{display:grid;grid-template-columns:280px 160px auto auto;gap:14px;align-items:center}.summary button{margin-left:16px}.toolbar input[type=checkbox]{width:auto}
.filter-label{display:flex;align-items:center;gap:7px;white-space:nowrap}
.summary{padding:10px 0;color:var(--muted,#667085)}
.notification-card{border:1px solid var(--border,#d7dee8);border-radius:12px;padding:16px;margin-top:12px;background:var(--surface,#fff)}
.notification-card.unread{border-left:4px solid #3478c9}
.notification-card h2{font-size:1.05rem;margin:4px 0}
.notification-card p{line-height:1.6;white-space:pre-wrap}
.notification-card footer{padding-inline:0;display:flex;gap:14px;align-items:center;flex-wrap:wrap;color:var(--muted,#667085);font-size:.85rem}
.notification-card .message-actions{display:flex;gap:6px;align-items:center;justify-content:flex-end;margin-left:auto;flex-wrap:wrap} .message-actions button{margin:0;white-space:nowrap}
.unread-pill{background:#eaf2ff;color:#1859a8;border-radius:999px;padding:4px 9px;font-size:.8rem}
.read-label{color:var(--muted,#667085);font-size:.85rem}
.empty{padding:28px;text-align:center;color:var(--muted,#667085)}
</style>
