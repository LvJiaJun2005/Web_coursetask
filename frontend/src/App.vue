<script setup lang="ts">
import { watch,ref,onUnmounted } from 'vue'
import { useRouter } from 'vue-router'
import { useAuth } from './auth'
import { homes,canOpen } from './router'
import { roleNames,notifications } from './api'
const auth = useAuth()
const router = useRouter()
const unread=ref(0)
function updateCount(event:Event){unread.value=(event as CustomEvent<number>).detail}
window.addEventListener('campus-unread',updateCount)
watch(()=>auth.session?.userId,(id,_,cleanup)=>{
  unread.value=0
  if(!id)return
  let active=true
  async function refresh(){
    if(document.hidden)return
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
async function signOut() {
  try { await auth.logout(); await router.replace('/login') } catch { /* visible in notice */ }
}
</script>

<template>
  <div class="shell" :class="{ signed: auth.authenticated }">
    <header class="header">
      <div class="brand"><div class="mark">校</div><div><strong>智慧校园公共设施协同治理平台</strong><small>Campus Facility Operations</small></div></div>
      <div v-if="auth.authenticated && auth.session.roleCode" class="identity">
        <span><RouterLink :to="homes[auth.session.roleCode]+'/profile'" title="个人中心">{{ auth.session.displayName }}</RouterLink> · {{ roleNames[auth.session.roleCode] }}</span>
        <button class="secondary" :disabled="auth.busy" @click="signOut">退出登录</button>
      </div>
    </header>
    <nav v-if="auth.authenticated && auth.session.roleCode" class="nav" aria-label="主导航">
      <RouterLink :to="homes[auth.session.roleCode]">工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'CAMPUS_USER'" to="/user/notifications">消息中心 <span v-if="unread" class="nav-count">{{unread>99?"99+":unread}}</span></RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'ACCEPTOR'" to="/acceptor/notifications">消息中心 <span v-if="unread" class="nav-count">{{unread>99?"99+":unread}}</span></RouterLink>
        <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'"  to="/technician/notifications">消息中心 <span v-if="unread" class="nav-count">{{unread>99?"99+":unread}}</span></RouterLink>
        <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'"  to="/admin/notifications">消息中心 <span v-if="unread" class="nav-count">{{unread>99?"99+":unread}}</span></RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'CAMPUS_USER'" to="/campus/gis">校园地图</RouterLink>
      <template v-if="auth.session.roleCode==='ACCEPTOR'">
        <RouterLink to="/acceptor/work-orders">验收确认</RouterLink>
        <RouterLink to="/acceptor/history">验收历史</RouterLink>
      </template>
      <RouterLink v-if="auth.session.roleCode === 'ACCEPTOR'" to="/acceptor/gis">验收地图</RouterLink>
      <template v-if="auth.session.roleCode === 'TECHNICIAN'">
        <RouterLink to="/technician/assignments">我的派单</RouterLink>
        <RouterLink to="/technician/history">维修历史</RouterLink>
        <RouterLink to="/technician/repairs">维修执行</RouterLink>
        <RouterLink to="/technician/qualifications">技能与资质</RouterLink>
        <RouterLink to="/technician/gis">任务地图</RouterLink>
      </template>
      <template v-if="auth.session.roleCode === 'BUSINESS_ADMIN'">
<details v-if="['/admin/fault-reports','/admin/work-orders','/admin/acceptance'].some(canOpen)" :open="['/admin/fault-reports','/admin/work-orders','/admin/acceptance'].includes(router.currentRoute.value.path)"><summary>工单与验收</summary>
        <RouterLink v-if="canOpen('/admin/fault-reports')" to="/admin/fault-reports">故障报告</RouterLink>
        <RouterLink v-if="canOpen('/admin/work-orders')" to="/admin/work-orders">工单管理</RouterLink>
        <RouterLink v-if="canOpen('/admin/acceptance')" to="/admin/acceptance">验收管理</RouterLink>
</details>
<details v-if="['/admin/regions','/admin/gis','/admin/facilities','/admin/facilities/imports','/admin/fault-categories'].some(canOpen)" :open="['/admin/regions','/admin/gis','/admin/facilities','/admin/facilities/imports','/admin/fault-categories'].includes(router.currentRoute.value.path)"><summary>设施与地图</summary>
        <RouterLink v-if="canOpen('/admin/regions')" to="/admin/regions">区域与分类</RouterLink>
        <RouterLink v-if="canOpen('/admin/gis')" to="/admin/gis">GIS 地图</RouterLink>
        <RouterLink v-if="canOpen('/admin/facilities')" to="/admin/facilities">设施档案</RouterLink>
        <RouterLink v-if="canOpen('/admin/facilities/imports')" to="/admin/facilities/imports">批量导入</RouterLink>
        <RouterLink v-if="canOpen('/admin/fault-categories')" to="/admin/fault-categories">故障分类</RouterLink>
</details>
<details v-if="['/admin/predictions','/admin/alerts'].some(canOpen)" :open="['/admin/predictions','/admin/alerts'].includes(router.currentRoute.value.path)"><summary>预测与预警</summary>
        <RouterLink v-if="canOpen('/admin/predictions')" to="/admin/predictions">预测中心</RouterLink>
        <RouterLink v-if="canOpen('/admin/alerts')" to="/admin/alerts">故障预警</RouterLink>
</details>
<details v-if="['/admin/users','/admin/grants','/admin/technician-qualifications'].some(canOpen)" :open="['/admin/users','/admin/grants','/admin/technician-qualifications'].includes(router.currentRoute.value.path)"><summary>人员与授权</summary>
        <RouterLink v-if="canOpen('/admin/users')" to="/admin/users">用户管理</RouterLink>
        <RouterLink v-if="canOpen('/admin/grants')" to="/admin/grants">区域授权</RouterLink>
        <RouterLink v-if="canOpen('/admin/technician-qualifications')" to="/admin/technician-qualifications">技能与资质</RouterLink>
</details>
      </template>
      <RouterLink :to="auth.session.roleCode==='CAMPUS_USER'?'/user/facilities':homes[auth.session.roleCode]+'/public-facilities'">公开设施</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='CAMPUS_USER'" to="/user/reports">故障上报</RouterLink>
    </nav>
    <main class="main">
      <p v-if="!auth.ready" role="status">正在恢复服务器会话…</p>
      <template v-else>
        <p v-if="auth.notice" class="notice" role="status">{{ auth.notice }}</p>
        <RouterView v-if="auth.authenticated || router.currentRoute.value.meta.public" :key="auth.session.userId + ':' + auth.session.roleCode" />
      </template>
    </main>
    <footer class="site-footer">
      <div class="footer-brand">
        <svg aria-hidden="true" width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round">
          <path d="M2 9 12 3l10 6H2Zm1 11h18M5 17h14M6 11v6m4-6v6m4-6v6m4-6v6"/>
        </svg>
        <strong>上海理工大学</strong><span>校园设施服务</span>
      </div>
      <a href="https://beian.miit.gov.cn/" target="_blank" rel="noopener noreferrer">沪ICP备2026059707号-1 <span aria-hidden="true">↗</span></a>
    </footer>
  </div>
</template>

<style scoped>
.nav-count{background:#ffe2dc;color:#982f20;border-radius:20px;padding:1px 7px;font-size:12px;margin-left:auto}
.site-footer{display:flex;align-items:center;justify-content:center;flex-wrap:wrap;gap:10px clamp(32px,5vw,76px);padding:14px 24px;background:#f8fbfa;color:#526e74;border-top:1px solid #d8e5e2;width:100%}
.footer-brand{display:flex;align-items:center;gap:14px}
.footer-brand svg,.footer-brand strong{color:#285f5b}
.footer-brand strong{font-size:13px}
.footer-brand span{border-left:1px solid #bfcfce;padding-left:14px}
.site-footer a:hover{color:#175e56;text-decoration:underline}
</style>
