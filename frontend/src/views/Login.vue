<script setup lang="ts">
import { ref } from 'vue'
import { useRouter } from 'vue-router'
import { useAuth } from '../auth'
import { homes } from '../router'
import FactorSetup from './FactorSetup.vue'
import { ApiError } from '../api'
const enrolling=ref(false)
const challenge=ref(false)
function restart(){
  enrolling.value=false
  challenge.value=false
  password.value=''
  code.value=''
  auth.notice=''
}
function bound(){
  restart()
  challenge.value=true
  auth.notice='验证器已绑定，请使用密码和下一组动态码登录。'
}
const auth = useAuth()
const router = useRouter()
const code=ref('')
const remember=ref(false)
const username = ref('')
const password = ref('')
async function submit() {
  if (auth.busy) return
  try {
    await auth.login(username.value.trim(), password.value,remember.value,code.value)
    if (auth.session.roleCode) await router.replace(homes[auth.session.roleCode])
  } catch (e) {
    if(e instanceof ApiError && e.code==='OTP_SETUP_REQUIRED'){
      enrolling.value=true
      auth.notice=''
    }else if(e instanceof ApiError && e.code==='OTP_REQUIRED'){
      challenge.value=true
    }else password.value=''
  } finally { code.value='';remember.value=false }

}
async function retry() {
  await auth.restore()
  if (auth.session.roleCode && auth.authenticated) await router.replace(homes[auth.session.roleCode])
}
</script>
<template>
  <section class="panel login">
    <span class="eyebrow">统一身份认证</span>
    <template v-if="enrolling">
      <p>管理员 {{ username }} 需要先绑定验证器才能进入工作台。</p>
      <FactorSetup :enabled="false" :account="username.trim()" :initial-password="password" @bound="bound"/>
      <button class="secondary" @click="restart">返回登录</button>
    </template>
    <template v-else>
    <h1>欢迎登录</h1>
    <p class="muted">使用校园设施服务账号登录。</p>
    <button v-if="auth.unavailable" class="secondary" @click="retry">重试恢复会话</button>
    <form @submit.prevent="submit">
      <label>账号<input v-model="username" @input="challenge=false" autocomplete="username" required maxlength="80"></label>
      <label>密码<input v-model="password" type="password" autocomplete="current-password" required minlength="8" maxlength="128"></label>
      <label v-if="challenge">管理员动态码<input required v-model.trim="code" autocomplete="one-time-code" maxlength="32" placeholder="6 位动态码或一次性恢复码"></label>
      <label v-if="!challenge" style="display:flex;align-items:center;gap:8px"><input v-model="remember" type="checkbox" style="width:auto">保持登录 30 天（管理员除外）</label>
      <button :disabled="auth.busy || !username.trim() || !password" type="submit">{{ auth.busy ? '正在登录…' : '登录' }}</button>
    </form>
    </template>
  </section>
</template>
