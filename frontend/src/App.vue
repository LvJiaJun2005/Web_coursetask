<script setup lang="ts">
import Coach from './views/Coach.vue'
import {clearDrafts} from "./draft"
import {provide} from 'vue'
import {taskLinks} from './tasks'
import CountBubble from "./views/CountBubble.vue"
import { watch,ref,onUnmounted } from 'vue'
import { useRouter } from 'vue-router'
import { useAuth } from './auth'
import { homes,canOpen } from './router'
import {request, api,roleNames,notifications } from './api'
const auth = useAuth()
watch(()=>[auth.session.userId,auth.session.roleCode].join(":"),clearDrafts,{flush:"sync"})
const router = useRouter()
const core=ref(false)
const unread=ref(0)
const counts=ref<Record<string,number>>({})
provide('counts',counts)
provide('core',core)
function count(...keys:string[]){
 return keys.reduce((n,k)=>n+(counts.value[k]||0),0)
}
watch(()=>[auth.session.userId,auth.session.roleCode] as const,([id,role],_,cleanup)=>{
 counts.value={}
 if(!id||!role||role==='CAMPUS_USER')return
 let valid=true,seq=0,timer:number|undefined
 async function refreshTasks(){
   if(document.hidden)return
   const index=++seq
   try{
     const data=await request<Record<string,number>>('/task-counts')
     if(valid&&index===seq)counts.value=data
   }catch{ /* Retry on the next refresh. */ }
 }
 function schedule(){window.clearTimeout(timer);timer=window.setTimeout(refreshTasks,250)}
 window.addEventListener('campus-tasks',schedule)
 document.addEventListener('visibilitychange',schedule)
 const poll=window.setInterval(refreshTasks,60000)
 void refreshTasks()
 cleanup(()=>{valid=false;window.clearInterval(poll);window.clearTimeout(timer);window.removeEventListener('campus-tasks',schedule);document.removeEventListener('visibilitychange',schedule)})
},{immediate:true})
function updateCount(event:Event){unread.value=(event as CustomEvent<number>).detail}
window.addEventListener('campus-unread',updateCount)
watch(()=>auth.session?.userId,(id,_,cleanup)=>{
  unread.value=0
  core.value=false
  if(!id)return
  let active=true
  if(auth.session.roleCode==='BUSINESS_ADMIN')void api.security().then(s=>{if(active)core.value=s.core}).catch(()=>{})
  async function refresh(){
    if(document.hidden||router.currentRoute.value.path.endsWith("/notifications"))return
    try{
      const result=await notifications.list(true,1,1)
      if(active)unread.value=result.data.unreadCount
    }catch{ /* 消息中心提供手动刷新 */ }
  }
  void refresh()
  const timer=setInterval(refresh,60000)
  cleanup(()=>{active=false;clearInterval(timer)})
},{immediate:true})
onUnmounted(()=>window.removeEventListener('campus-unread',updateCount))
watch(() => auth.authenticated, (active) => {
  if (!active && router.currentRoute.value.path !== '/login') void router.replace('/login')
})
import HistoryEntry from './HistoryEntry.vue'
import {entryKey} from './router'
function cached(path:string){
  return !['/login','/admin/invite'].includes(path)&&!path.endsWith('/profile')&&!path.endsWith('/gis')
}
async function signOut() {
  try { await auth.logout(); await router.replace('/login') } catch { /* visible in notice */ }
}
</script>
<style scoped>
.identity .guide-entry{display:inline-flex;align-items:center;gap:8px;color:#235e56;background:#edf7f4;border:1px solid #cae4dd;border-radius:24px;text-decoration:none;font-weight:600;padding:8px 16px;white-space:nowrap}
.guide-entry:before{content:"?";border:1.5px solid currentColor;border-radius:50%;width:17px;line-height:17px;text-align:center;font-size:13px}
.identity .guide-entry:hover{background:#dbefe9}
</style>

<template>
  <div class="shell" :class="{ signed: auth.authenticated }">
    <header class="header">
      <div class="brand"><div class="mark">校</div><div><strong>智慧校园公共设施协同治理平台</strong><small>Campus Facility Operations</small></div></div>
      <div v-if="auth.authenticated && auth.session.roleCode" class="identity">
        <RouterLink class="guide-entry" :to="homes[auth.session.roleCode]+'/guide'">使用指南</RouterLink>
        <span><RouterLink :to="homes[auth.session.roleCode]+'/profile'" title="个人中心">{{ auth.session.displayName }}</RouterLink> · {{ roleNames[auth.session.roleCode] }}</span>
        <button class="secondary" :disabled="auth.busy" @click="signOut">退出登录</button>
      </div>
    </header>
    <nav v-if="auth.authenticated && auth.session.roleCode" class="nav" aria-label="主导航">
      <RouterLink :to="homes[auth.session.roleCode]">工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'CAMPUS_USER'" to="/user/notifications">消息中心 <CountBubble @click.stop.prevent="router.push('/user/notifications?unread=1')" :value="unread"  /></RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'ACCEPTOR'" to="/acceptor/notifications">消息中心 <CountBubble @click.stop.prevent="router.push(homes[auth.session.roleCode]+'/notifications?unread=1')" :value="unread"  /></RouterLink>
        <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'"  to="/technician/notifications">消息中心 <CountBubble @click.stop.prevent="router.push(homes[auth.session.roleCode]+'/notifications?unread=1')" :value="unread"  /></RouterLink>
        <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'"  to="/admin/notifications">消息中心 <CountBubble @click.stop.prevent="router.push(homes[auth.session.roleCode]+'/notifications?unread=1')" :value="unread"  /></RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'CAMPUS_USER'" to="/campus/gis">校园地图</RouterLink>
      <template v-if="auth.session.roleCode==='ACCEPTOR'">
        <RouterLink to="/acceptor/work-orders">验收确认<CountBubble @click.stop.prevent="router.push(taskLinks.confirm.path)" :value="count('confirm')" /></RouterLink>
        <RouterLink to="/acceptor/history">验收历史</RouterLink>
      </template>
      <RouterLink v-if="auth.session.roleCode === 'ACCEPTOR'" to="/acceptor/gis">验收地图</RouterLink>
      <template v-if="auth.session.roleCode === 'TECHNICIAN'">
        <RouterLink to="/technician/assignments">我的派单<CountBubble @click.stop.prevent="router.push(taskLinks.assignments.path)" :value="count('assignments')" /></RouterLink>
        <RouterLink to="/technician/history">维修历史</RouterLink>
        <RouterLink to="/technician/repairs">维修执行<CountBubble @click.stop.prevent="router.push(taskLinks.repairs.path)" :value="count('repairs')" /></RouterLink>
        <RouterLink to="/technician/qualifications">技能与资质</RouterLink>
        <RouterLink to="/technician/gis">任务地图</RouterLink>
      </template>
      <template v-if="auth.session.roleCode === 'BUSINESS_ADMIN'">
<details v-if="['/admin/fault-reports','/admin/work-orders','/admin/acceptance'].some(canOpen)" :open="['/admin/fault-reports','/admin/work-orders','/admin/acceptance'].includes(router.currentRoute.value.path)"><summary>工单与验收<CountBubble :value="count('reports','orders','acceptance')" /></summary>
        <RouterLink v-if="canOpen('/admin/fault-reports')" to="/admin/fault-reports">故障报告<CountBubble @click.stop.prevent="router.push(taskLinks.reports.path)" :value="count('reports')" /></RouterLink>
        <RouterLink v-if="canOpen('/admin/work-orders')" to="/admin/work-orders">工单管理<CountBubble @click.stop.prevent="router.push(taskLinks.orders.path)" :value="count('orders')" /></RouterLink>
        <RouterLink v-if="canOpen('/admin/acceptance')" to="/admin/acceptance">验收管理<CountBubble @click.stop.prevent="router.push(taskLinks.acceptance.path)" :value="count('acceptance')" /></RouterLink>
</details>
<details v-if="['/admin/regions','/admin/gis','/admin/facilities','/admin/facilities/imports','/admin/fault-categories'].some(canOpen)" :open="['/admin/regions','/admin/gis','/admin/facilities','/admin/facilities/imports','/admin/fault-categories'].includes(router.currentRoute.value.path)"><summary>设施与地图</summary>
        <RouterLink v-if="canOpen('/admin/regions')" to="/admin/regions">区域与分类</RouterLink>
        <RouterLink v-if="canOpen('/admin/gis')" to="/admin/gis">GIS 地图</RouterLink>
        <RouterLink v-if="canOpen('/admin/facilities')" to="/admin/facilities">设施档案</RouterLink>
        <RouterLink v-if="canOpen('/admin/facilities/imports')" to="/admin/facilities/imports">批量导入</RouterLink>
        <RouterLink v-if="canOpen('/admin/fault-categories')" to="/admin/fault-categories">故障分类</RouterLink>
</details>
<details v-if="['/admin/predictions','/admin/alerts'].some(canOpen)" :open="['/admin/predictions','/admin/alerts'].includes(router.currentRoute.value.path)"><summary>预测与预警<CountBubble :value="count('alerts')" /></summary>
        <RouterLink v-if="canOpen('/admin/predictions')" to="/admin/predictions">预测中心</RouterLink>
        <RouterLink v-if="canOpen('/admin/alerts')" to="/admin/alerts">故障预警<CountBubble @click.stop.prevent="router.push(taskLinks.alerts.path)" :value="count('alerts')" /></RouterLink>
</details>
<details v-if="['/admin/users','/admin/grants','/admin/technician-qualifications'].some(canOpen)" :open="router.currentRoute.value.path.startsWith('/admin/technician-qualifications/')||['/admin/requests','/admin/invite','/admin/users','/admin/grants','/admin/technician-qualifications'].includes(router.currentRoute.value.path)"><summary>人员与授权<CountBubble :value="count('requests','skills')" /></summary>
        <RouterLink v-if="canOpen('/admin/users')" to="/admin/users">用户管理</RouterLink>
        <template v-if="core"><RouterLink to="/admin/invite">注册推荐码</RouterLink><RouterLink to="/admin/requests">角色审批<CountBubble @click.stop.prevent="router.push(taskLinks.requests.path)" :value="count('requests')" /></RouterLink></template>
        <RouterLink v-if="canOpen('/admin/grants')" to="/admin/grants">区域授权</RouterLink>
        <RouterLink v-if="canOpen('/admin/technician-qualifications')" to="/admin/technician-qualifications">技能与资质<CountBubble @click.stop.prevent="router.push(taskLinks.skills.path)" :value="count('skills')" /></RouterLink>
</details>
      <RouterLink v-if="core" to="/admin/audit">操作日志</RouterLink>
      </template>
      <RouterLink v-if="auth.session.roleCode!=='BUSINESS_ADMIN'" :to="auth.session.roleCode==='CAMPUS_USER'?'/user/facilities':homes[auth.session.roleCode]+'/public-facilities'">公开设施</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='CAMPUS_USER'" to="/user/reports">故障上报</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='CAMPUS_USER'" to="/user/requests">角色申请</RouterLink>
    </nav>
    <Coach v-if="auth.authenticated"/>
    <main class="main">
      <p v-if="!auth.ready" role="status">正在恢复服务器会话…</p>
      <template v-else>
        <p v-if="auth.notice" class="notice" role="status">{{ auth.notice }}</p>
        <RouterView v-if="auth.authenticated || router.currentRoute.value.meta.public" v-slot="{Component,route}">
          <KeepAlive :key="[auth.session.userId,auth.session.roleCode,...(auth.session.permissions??[]).slice().sort()].join(':')" :max="24">
            <HistoryEntry v-if="cached(route.path)" :key="entryKey" :route="route">
              <component :is="Component"/>
            </HistoryEntry>
          </KeepAlive>
          <component v-if="!cached(route.path)" :is="Component" :key="entryKey"/>
        </RouterView>
      </template>
    </main>
    <footer class="site-footer">
      <div class="footer-brand">
        <svg aria-hidden="true" width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round">
          <path d="M2 9 12 3l10 6H2Zm1 11h18M5 17h14M6 11v6m4-6v6m4-6v6m4-6v6"/>
        </svg>
        <strong>上海理工大学</strong><span>校园设施服务</span>
      </div>
      <a href="https://beian.miit.gov.cn/" target="_blank" rel="noopener noreferrer">沪ICP备2026059707号-1</a>
    </footer>
  </div>
</template>

<style scoped>
.signed .nav :is(summary,a){position:relative}
.signed .nav :is(summary,a):has(.nav-count){padding-right:44px;min-height:46px}
.signed .nav .nav-count{position:absolute;right:10px;top:50%;transform:translateY(-50%)}
.site-footer{display:flex;align-items:center;justify-content:center;flex-wrap:wrap;gap:10px clamp(32px,5vw,76px);padding:14px 24px;background:#f8fbfa;color:#526e74;border-top:1px solid #d8e5e2;width:100%}
.footer-brand{display:flex;align-items:center;gap:14px}
.footer-brand svg,.footer-brand strong{color:#285f5b}
.footer-brand strong{font-size:13px}
.footer-brand span{border-left:1px solid #bfcfce;padding-left:14px}
.site-footer a:hover{color:#175e56;text-decoration:underline}
</style>
