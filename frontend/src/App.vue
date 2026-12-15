<script setup lang="ts">
import { watch } from 'vue'
import { useRouter } from 'vue-router'
import { useAuth } from './auth'
import { homes } from './router'
import { roleNames } from './api'
const auth = useAuth()
const router = useRouter()
watch(() => auth.authenticated, (active) => {
  if (!active && router.currentRoute.value.path !== '/login') void router.replace('/login')
})
async function signOut() {
  try { await auth.logout(); await router.replace('/login') } catch { /* visible in notice */ }
}
</script>

<template>
  <div class="shell">
    <header class="header">
      <div class="brand"><div class="mark">校</div><div><strong>智慧校园公共设施协同治理平台</strong><small>Campus Facility Operations</small></div></div>
      <div v-if="auth.authenticated && auth.session.roleCode" class="identity">
        <span>{{ auth.session.displayName }} · {{ roleNames[auth.session.roleCode] }}</span>
        <button class="secondary" :disabled="auth.busy" @click="signOut">退出登录</button>
      </div>
    </header>
    <nav v-if="auth.authenticated && auth.session.roleCode" class="nav" aria-label="主导航">
      <RouterLink :to="homes[auth.session.roleCode]">工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'CAMPUS_USER'" to="/user/notifications">消息中心</RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'CAMPUS_USER'" to="/campus/gis">校园地图</RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'ACCEPTOR'" to="/acceptor/notifications">消息中心</RouterLink>
      <RouterLink v-if="auth.session.roleCode === 'ACCEPTOR'" to="/acceptor/gis">验收地图</RouterLink>
      <template v-if="auth.session.roleCode === 'TECHNICIAN'">
        <RouterLink to="/technician/assignments">我的派单</RouterLink>
        <RouterLink to="/technician/repairs">维修执行</RouterLink>
        <RouterLink to="/technician/qualifications">技能与资质</RouterLink>
        <RouterLink to="/technician/notifications">消息中心</RouterLink>
        <RouterLink to="/technician/gis">任务地图</RouterLink>
      </template>
      <template v-if="auth.session.roleCode === 'BUSINESS_ADMIN'">
        <RouterLink to="/admin/notifications">消息中心</RouterLink>
        <RouterLink to="/admin/users">用户管理</RouterLink>
        <RouterLink to="/admin/grants">区域授权</RouterLink>
        <RouterLink to="/admin/regions">区域与分类</RouterLink>
        <RouterLink to="/admin/gis">GIS 地图</RouterLink>
        <RouterLink to="/admin/facilities">设施档案</RouterLink>
        <RouterLink to="/admin/facilities/imports">批量导入</RouterLink>
        <RouterLink to="/admin/fault-categories">故障分类</RouterLink>
        <RouterLink to="/admin/fault-reports">故障报告</RouterLink>
        <RouterLink to="/admin/work-orders">工单管理</RouterLink>
        <RouterLink to="/admin/predictions">预测中心</RouterLink>
        <RouterLink to="/admin/alerts">故障预警</RouterLink>
        <RouterLink to="/admin/technician-qualifications">技能与资质</RouterLink>
      </template>
      <RouterLink :to="auth.session.roleCode==='CAMPUS_USER'?'/user/facilities':homes[auth.session.roleCode]+'/public-facilities'">公开设施</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='CAMPUS_USER'" to="/user/reports">故障上报</RouterLink>
    </nav>
    <main class="main">
      <p v-if="!auth.ready" role="status">正在恢复服务器会话…</p>
      <template v-else>
        <p v-if="auth.notice" class="notice" role="status">{{ auth.notice }}</p>
        <RouterView :key="auth.session.userId + ':' + auth.session.roleCode" />
      </template>
    </main>
    <footer>智慧校园 · 服务端会话 · 后端权限校验</footer>
  </div>
</template>
