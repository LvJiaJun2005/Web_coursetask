<script setup lang="ts">
import { ref } from 'vue'
import { useRouter } from 'vue-router'
import { useAuth } from '../auth'
import { homes } from '../router'
const auth = useAuth()
const router = useRouter()
const username = ref('')
const password = ref('')
async function submit() {
  if (auth.busy) return
  try {
    await auth.login(username.value.trim(), password.value)
    if (auth.session.roleCode) await router.replace(homes[auth.session.roleCode])
  } catch { /* store shows error */ }
  finally { password.value = '' }
}
async function retry() {
  await auth.restore()
  if (auth.session.roleCode && auth.authenticated) await router.replace(homes[auth.session.roleCode])
}
</script>
<template>
  <section class="panel login">
    <span class="eyebrow">统一身份认证</span>
    <h1>欢迎登录</h1>
    <p class="muted">请使用平台分配的账号。登录后由服务器判断业务角色及授权范围。</p>
    <button v-if="auth.unavailable" class="secondary" @click="retry">重试恢复会话</button>
    <form @submit.prevent="submit">
      <label>账号<input v-model="username" autocomplete="username" required maxlength="80"></label>
      <label>密码<input v-model="password" type="password" autocomplete="current-password" required minlength="8" maxlength="128"></label>
      <button :disabled="auth.busy || !username.trim() || !password" type="submit">{{ auth.busy ? '正在登录…' : '登录' }}</button>
    </form>
  </section>
</template>
