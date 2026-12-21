<script setup lang="ts">
import {canOpen} from "../router"
import { useAuth } from '../auth'
import { roleNames } from '../api'
import {onMounted} from 'vue'
const auth = useAuth()
onMounted(()=>auth.restore())
</script>
<template>
  <section class="panel">
    <span class="eyebrow">智慧校园公共设施协同治理平台</span>
    <h1>你好，{{ auth.session.displayName }}</h1>
    <button class="secondary" style="float:right" @click="auth.restore()">检查当前会话</button>
    <p>当前角色：{{ auth.session.roleCode ? roleNames[auth.session.roleCode] : '未知' }}</p>


    <div class="home-links">
      <RouterLink v-if="auth.session.roleCode==='CAMPUS_USER'" to="/user/reports">上报故障与跟踪进度</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'" to="/technician/assignments">查看我的派单</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'" to="/technician/repairs">进入维修工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='ACCEPTOR'" to="/acceptor/work-orders">进入专业验收工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/work-orders')" to="/admin/work-orders">工单管理</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/predictions')" to="/admin/predictions">预测中心</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/alerts')" to="/admin/alerts">故障预警处置</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/acceptance')" to="/admin/acceptance">验收与特殊终止管理</RouterLink>
    </div>
    <RouterLink v-if="auth.session.roleCode!=='BUSINESS_ADMIN'||canOpen('/admin/gis')" class="atlas-link" :to="auth.session.roleCode === 'CAMPUS_USER' ? '/campus/gis' : auth.session.roleCode === 'BUSINESS_ADMIN' ? '/admin/gis' : auth.session.roleCode === 'ACCEPTOR' ? '/acceptor/gis' : '/technician/gis'">
      <div><small>上海理工大学</small><h2>校园地图</h2><p>军工路南北校区</p><strong>查看校园设施 →</strong></div>
    </RouterLink>
    <small><a href="https://www.openstreetmap.org/copyright">© OpenStreetMap contributors · ODbL</a></small>
  </section>
</template>
<style scoped>
.home-links{display:flex;gap:12px;flex-wrap:wrap;margin:20px 0}
.home-links a{color:#205a96;text-decoration:none;border:1px solid #cbd9e7;border-radius:8px;padding:9px 12px;background:#f7faff}
.home-links a:hover{background:#edf5fd}
</style>
