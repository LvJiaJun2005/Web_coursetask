<script setup lang="ts">
import { useAuth } from '../auth'
import { roleNames } from '../api'
const auth = useAuth()
</script>
<template>
  <section class="panel">
    <span class="eyebrow">身份认证工作台</span>
    <h1>你好，{{ auth.session.displayName }}</h1>
    <p>当前角色：{{ auth.session.roleCode ? roleNames[auth.session.roleCode] : '未知' }}</p>
    <p>账号 ID：{{ auth.session.userId }}</p>
    <button class="secondary" @click="auth.restore()">检查当前会话</button>
    <RouterLink v-if="auth.session.roleCode==='TECHNICIAN'" to="/technician/assignments">查看我的派单</RouterLink>
    <p class="muted">当前已开放身份认证、设施目录、故障分类、故障报告、工单和派单基础流程。维修过程、公众验收等后续业务仍按阶段建设；所有操作以服务器权限判断为准。</p>
  </section>
</template>
