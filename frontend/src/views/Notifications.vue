<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { errorMessage, notifications, type NotificationItem } from '../api'

const items=ref<NotificationItem[]>([])
const unreadCount=ref(0)
const unreadOnly=ref(false)
const busy=ref(false)
const readingId=ref<number|null>(null)
const error=ref('')
const notice=ref('')

const codeNames:Record<string,string>={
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

async function load(){
  if(busy.value)return
  busy.value=true;error.value=''
  try{
    const result=await notifications.list(unreadOnly.value,1,50)
    items.value=result.data.items
    unreadCount.value=result.data.unreadCount
  }catch(e){error.value=errorMessage(e)}
  finally{busy.value=false}
}

async function markRead(item:NotificationItem){
  if(item.readAt||readingId.value!==null)return
  readingId.value=item.id;error.value='';notice.value=''
  try{
    await notifications.markRead(item.id)
    notice.value='已标记为已读。'
    await load()
  }catch(e){error.value=errorMessage(e)}
  finally{readingId.value=null}
}

onMounted(load)
</script>

<template>
  <section class="panel">
    <div class="section-head">
      <div>
        <span class="eyebrow">消息中心 · 工单进度</span>
        <h1>消息中心</h1>
        <p class="muted">查看派单、接收、拒绝和超时提醒。消息内容保留历史，已读状态不会覆盖原通知。</p>
      </div>
      <div class="toolbar">
        <label class="filter-label"><input v-model="unreadOnly" type="checkbox" @change="load"> 仅看未读</label>
        <button class="secondary" :disabled="busy" @click="load">刷新</button>
      </div>
    </div>
    <div class="summary">未读消息：<strong>{{unreadCount}}</strong></div>
    <p v-if="error" class="error" role="alert">{{error}}</p>
    <p v-if="notice" class="notice" role="status">{{notice}}</p>
    <p v-if="busy&&!items.length" class="muted">正在加载消息…</p>
    <p v-if="!busy&&!items.length" class="empty">暂无{{unreadOnly?'未读':''}}消息。</p>
    <article v-for="item in items" :key="item.id" class="notification-card" :class="{unread:!item.readAt}">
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
        <RouterLink v-if="item.resourceType==='FAULT_ALERT'" :to="{path:'/admin/alerts',query:{alertId:String(item.resourceId)}}">故障预警 #{{item.resourceId}}</RouterLink>
        <span v-else>{{item.resourceType==='WORK_ORDER'?'工单':'派单记录'}} #{{item.resourceId}}</span>
        <button v-if="!item.readAt" class="secondary" :disabled="readingId!==null" @click="markRead(item)">
          {{readingId===item.id?'提交中…':'标记已读'}}
        </button>
      </footer>
    </article>
  </section>
</template>

<style scoped>
.toolbar{display:flex;gap:12px;align-items:center;flex-wrap:wrap}
.filter-label{display:flex;align-items:center;gap:7px;white-space:nowrap}
.summary{padding:10px 0;color:var(--muted,#667085)}
.notification-card{border:1px solid var(--border,#d7dee8);border-radius:12px;padding:16px;margin-top:12px;background:var(--surface,#fff)}
.notification-card.unread{border-left:4px solid #3478c9}
.notification-card h2{font-size:1.05rem;margin:4px 0}
.notification-card p{line-height:1.6;white-space:pre-wrap}
.notification-card footer{display:flex;gap:14px;align-items:center;flex-wrap:wrap;color:var(--muted,#667085);font-size:.85rem}
.notification-card footer button{margin-left:auto}
.unread-pill{background:#eaf2ff;color:#1859a8;border-radius:999px;padding:4px 9px;font-size:.8rem}
.read-label{color:var(--muted,#667085);font-size:.85rem}
.empty{padding:28px;text-align:center;color:var(--muted,#667085)}
</style>
