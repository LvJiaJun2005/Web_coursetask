<script setup lang="ts">
import { useAuth } from '../auth'
import { roleNames } from '../api'
const auth = useAuth()
</script>
<template>
  <section class="panel">
    <span class="eyebrow">智慧校园公共设施协同治理平台</span>
    <h1>你好，{{ auth.session.displayName }}</h1>
    <p>当前角色：{{ auth.session.roleCode ? roleNames[auth.session.roleCode] : '未知' }}</p>
    <p>账号 ID：{{ auth.session.userId }}</p>
    <button class="secondary" @click="auth.restore()">检查当前会话</button>
    <div class="home-links">
      <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'" to="/technician/assignments">查看我的派单</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'" to="/technician/repairs">进入维修工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='ACCEPTOR'" to="/acceptor/work-orders">进入专业验收工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'" to="/admin/work-orders">工单管理</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'" to="/admin/predictions">预测中心</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'" to="/admin/alerts">故障预警处置</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'" to="/admin/acceptance">验收与特殊终止管理</RouterLink>
    </div>
    <p class="muted">D4–D6 已提供派单、资质核验、维修轮次、专业验收和 GIS 能力；D7 提供预测中心、规则版本管理、故障预警与人工复核闭环。所有操作以服务端对象级权限和数据库状态机校验为准。</p>
  </section>
</template>
<style scoped>
.home-links{display:flex;gap:12px;flex-wrap:wrap;margin:20px 0}
.home-links a{color:#205a96;text-decoration:none;border:1px solid #cbd9e7;border-radius:8px;padding:9px 12px;background:#f7faff}
.home-links a:hover{background:#edf5fd}
</style>
