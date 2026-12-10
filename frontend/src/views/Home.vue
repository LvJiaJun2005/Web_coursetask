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
    <p class="muted">D1-4 仅提供身份与管理入口，报修、维修、验收等业务尚未开放。菜单不代表实际授权，所有操作以服务器判断为准。</p>
  </section>
</template>
