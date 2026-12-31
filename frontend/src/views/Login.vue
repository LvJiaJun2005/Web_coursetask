<script setup lang="ts">
import {mark} from '../fieldErrors'
import PasswordField from "./PasswordField.vue"
import AccountForm from "./AccountForm.vue"
const signup=ref(false)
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
async function submit(event:SubmitEvent) {
  if (auth.busy) return
  // Some password managers update native inputs without dispatching an input event.
  const el=event.currentTarget as HTMLFormElement
  const fields=new FormData(el)
  username.value=String(fields.get('username')??'')
  password.value=String(fields.get('password')??'')
  try {
    await auth.login(username.value.trim(), password.value,remember.value,code.value)
    if (auth.session.roleCode) await router.replace(homes[auth.session.roleCode])
  } catch (e) {
    if(e instanceof ApiError && e.code==='OTP_SETUP_REQUIRED'){
      enrolling.value=true
      auth.notice=''
    }else if(e instanceof ApiError && e.code==='OTP_REQUIRED'){
      challenge.value=true
    }else if(e instanceof ApiError && e.status===401){
      auth.notice=''
      if(e.code==='OTP_INVALID')mark(el,'[autocomplete=one-time-code]','动态码无效，请核对后重试。')
      else{
        if(e.code==='AUTHENTICATION_FAILED'){password.value='';(el.elements.namedItem('password') as HTMLInputElement).value=''}
        mark(el,'[name=password]','账号或密码错误，请重新输入密码。')
      }
    }
  }

}
async function retry() {
  await auth.restore()
  if (auth.session.roleCode && auth.authenticated) await router.replace(homes[auth.session.roleCode])
}
</script>
<template>
  <div class="campus-login" :class="{signup}">
    <div class="campus-photo">
      <div class="campus-caption">
        <div class="campus-name">上海理工大学</div>
        <div class="campus-title">校园设施服务</div>
        <div class="campus-line">故障上报　 /　 维修协作　 /　 验收跟踪</div>
      </div>
    </div>
  <section class="panel login" :class="{registering:signup}">
    <span class="eyebrow">统一身份认证</span>
    <AccountForm v-if="signup" signup @back="v=>{restart();username=v;signup=false}"/><template v-else-if="enrolling">
      <p>管理员 {{ username }} 需要先绑定验证器才能进入工作台。</p>
      <FactorSetup :enabled="false" :account="username.trim()" :initial-password="password" @bound="bound"/>
      <button class="secondary" @click="restart">返回登录</button>
    </template>
    <template v-else>
    <h1>欢迎登录</h1>
    <p class="muted">登录后进入你的工作台。</p>
    <button v-if="auth.unavailable" class="secondary" @click="retry">重试恢复会话</button>
    <form @submit.prevent="submit">
      <label>账号<input v-model="username" @input="challenge=false;code=''" name="username" autocomplete="username" required maxlength="80"></label>
      <PasswordField login allow-reveal v-model="password" name="password" autocomplete="current-password" required minlength="8" maxlength="128">密码</PasswordField>
      <label v-if="challenge">管理员动态码<input required v-model.trim="code" autocomplete="one-time-code" maxlength="32" placeholder="6 位动态码或一次性恢复码"></label>
      <label v-if="!challenge" style="display:flex;align-items:center;gap:8px"><input v-model="remember" type="checkbox" style="width:auto">保持登录 30 天（管理员除外）</label>
      <button :disabled="auth.busy" type="submit">{{ auth.busy ? '正在登录…' : '登录' }}</button>
    </form>
    <button class="secondary switch-auth" @click="restart();signup=true">注册账号</button>
    </template>
  </section>
  </div>
</template>
