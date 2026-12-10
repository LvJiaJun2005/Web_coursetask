<template>
 <el-container class="shell">
  <el-header class="header"><div class="brand"><div class="mark">校</div><div><b>智慧校园公共设施协同治理平台</b><small>Campus Facility Operations</small></div></div><el-tag>D0 工程底座</el-tag></el-header>
  <el-main class="main">
   <el-card shadow="never">
    <el-tag type="success">工程初始化</el-tag><h1>系统运行状态</h1>
    <p>当前仅验证前后端工程底座，尚未实现真实登录、报修和工单业务。</p>
    <el-button type="primary" :loading="loading" @click="check">检查后端</el-button>
    <el-alert v-if="result" :title="result" type="success" :closable="false" class="alert"/>
    <el-alert v-if="error" :title="error" type="warning" :closable="false" class="alert"/>
   </el-card>
  </el-main>
  <el-footer class="footer">业务功能将按照已确认的增量开发计划逐步交付</el-footer>
 </el-container>
</template>
<script setup lang="ts">
import { ref } from 'vue'
import axios from 'axios'
const loading=ref(false), result=ref(''), error=ref('')
async function check(){
 loading.value=true; result.value=''; error.value=''
 try { const r=await axios.get('/api/health'); result.value=JSON.stringify(r.data.data) }
 catch { error.value='暂时无法连接后端。请先启动 PostGIS、执行 Flyway 迁移并运行 Spring Boot。' }
 finally { loading.value=false }
}
</script>