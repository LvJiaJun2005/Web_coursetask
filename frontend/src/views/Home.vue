<script setup lang="ts">
import {canOpen,homes} from "../router"
import { useAuth } from '../auth'
import { roleNames } from '../api'
import {inject, computed, type Ref, onActivated,onMounted,ref} from 'vue'
import {taskLinks} from '../tasks'
import {faultReports} from '../api'
const auth=useAuth()
const counts=inject<Ref<Record<string,number>>>('counts')!
const core=inject<Ref<boolean>>('core')!
const reports=ref<number>()
async function refresh(){
 if(auth.session.roleCode==='CAMPUS_USER')try{
 reports.value=(await faultReports.list(new URLSearchParams({page:'1',size:'1'}))).data.total
 }catch{reports.value=undefined}
}
onMounted(refresh)
onActivated(refresh)
const tasks=computed(()=>Object.entries(taskLinks)
 .filter(([key,t])=>key in counts.value && (key!=='requests'||core.value)&&canOpen(t.path.split('?')[0]))
 .map(([key,t])=>({...t,count:counts.value[key]})))
</script>
<template>
  <section class="panel workspace">
    <div class="welcome">
      <h1>你好，{{ auth.session.displayName }}</h1>
      <span v-if="auth.session.roleCode">{{roleNames[auth.session.roleCode]}}</span>
      <RouterLink v-if="reports!=null" to="/user/reports">我的报告 · {{reports}}</RouterLink>
    </div>
    <div class="home-links">
      <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'||auth.session.roleCode==='ACCEPTOR'" :to="homes[auth.session.roleCode]+'/profile'">我的服务区域</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/fault-reports')" to="/admin/fault-reports">审核故障报告</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='CAMPUS_USER'" to="/user/reports">上报故障与跟踪进度</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'" to="/technician/assignments">查看我的派单</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'" to="/technician/repairs">进入维修工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='ACCEPTOR'" to="/acceptor/work-orders">进入专业验收工作台</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/work-orders')" to="/admin/work-orders">工单管理</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/predictions')" to="/admin/predictions">预测中心</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/alerts')" to="/admin/alerts">故障预警处置</RouterLink>
      <RouterLink v-if="auth.session.roleCode==='BUSINESS_ADMIN'&&canOpen('/admin/acceptance')" to="/admin/acceptance">验收与特殊终止管理</RouterLink>
    </div>
    <RouterLink v-if="auth.session.roleCode!=='BUSINESS_ADMIN'||canOpen('/admin/gis')" class="campus-aerial" :to="auth.session.roleCode === 'CAMPUS_USER' ? '/campus/gis' : auth.session.roleCode === 'BUSINESS_ADMIN' ? '/admin/gis' : auth.session.roleCode === 'ACCEPTOR' ? '/acceptor/gis' : '/technician/gis'">
      <div class="campus-copy">
        <span>上海理工大学</span>
        <h2>校园地图</h2>
        <strong>查看校园设施 <svg width="18" height="18" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M2 10h15M11 4l6 6-6 6"/></svg></strong>
      </div>
    </RouterLink>
    <section v-if="tasks.length" class="todo"><h2>我的待办</h2>
      <div><RouterLink v-for="t in tasks" :key="t.path" :to="t.path">{{t.title}}<b>{{t.count}}</b></RouterLink></div>
    </section>
  </section>
</template>
<style scoped>
.shell .workspace{padding:28px}
.welcome,.home-links{display:flex;align-items:center;gap:16px;flex-wrap:wrap}
.todo{margin-top:28px}.todo>div{display:grid;grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:16px}.todo a{padding:18px;background:#f1f7f6;border-radius:12px;display:flex;align-items:center;justify-content:space-between;text-decoration:none;color:#234850}.todo a:hover{background:#ddf0ea}.todo b{font-size:24px;color:#27685e}
.welcome h1{margin:0;font-size:26px}
.welcome span{font-size:14px;color:#245f59;border-left:1px solid #b5d0cd;padding-left:16px}
.home-links{gap:14px;margin:24px 0 26px}
.home-links a{font-weight:500;text-decoration:none;border-radius:8px;padding:11px 18px}
.home-links a:hover{background:#e4f1ef}
.workspace .home-links a:first-child{background:var(--jade);color:white;border-color:var(--jade)}
.campus-aerial{position:relative;isolation:isolate;overflow:hidden;border-radius:15px;display:flex;align-items:center;background:#123942;color:white;text-decoration:none;min-height:clamp(335px,44vh,520px)}
.campus-aerial:before,.campus-aerial:after{content:'';position:absolute;z-index:-1}
.campus-aerial:before{inset:0;background:url('/campus-aerial-hd.png') center 53%/cover no-repeat}
.campus-aerial:after{inset:0;background:linear-gradient(94deg,#10353e 0%,#10353ede 18%,#10353e68 30%,#10353e00 46%,transparent)}
.campus-copy{padding:42px 5%}
.campus-copy span{font-size:16px;letter-spacing:.14em;font-weight:500;color:#d4eee8}
.campus-copy h2{font-size:clamp(34px,3vw,52px);color:white;letter-spacing:.04em;margin:10px 0 32px}
.campus-copy strong{display:inline-flex;align-items:center;gap:16px;padding:13px 20px;border-radius:8px;background:white;color:#114e4a}
.campus-aerial:hover strong{background:#dbf6ef}
</style>
