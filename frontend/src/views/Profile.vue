<script setup lang="ts">
import {onMounted,ref} from 'vue'
import {useRouter} from 'vue-router'
import {api,roleNames,errorMessage} from '../api'
import {useAuth} from '../auth'
import FactorSetup from './FactorSetup.vue'
const code=ref('')
const enabled=ref(false)
const auth=useAuth(),router=useRouter()
const name=ref(auth.session.displayName??''),current=ref(''),password=ref(''),confirm=ref('')
const busy=ref(false),message=ref('')
onMounted(async()=>{await auth.restore();if(auth.session.roleCode==='BUSINESS_ADMIN')enabled.value=(await api.security()).enabled;name.value=auth.session.displayName??''})
async function save(){
  if(password.value!==confirm.value){message.value='两次输入的新密码不一致';return}
  busy.value=true
  try{
    await api.editProfile({displayName:name.value.trim(),...(password.value?{code:code.value,currentPassword:current.value,newPassword:password.value}:{})})
    if(password.value){await auth.restore();await router.replace('/login')}
    else{await auth.restore();message.value='姓名已更新'}
  }catch(e){message.value=errorMessage(e)+' 请核对姓名和当前密码。'}
  finally{busy.value=false;current.value=password.value=confirm.value=''}
}
</script>
<template>
  <section v-if="auth.session.roleCode" class="panel">
    <span class="eyebrow">{{roleNames[auth.session.roleCode]}}</span><h1>个人中心</h1>
    <form class="editor" @submit.prevent="save">
      <label>姓名<input v-model="name" required maxlength="80" autocomplete="name"></label>
      <h2>修改密码</h2><small>无需修改时请留空。修改后请重新登录。</small>
      <label>当前密码<input v-model="current" type="password" :required="!!password" autocomplete="current-password"></label>
      <label v-if="enabled&&password">验证器动态码<input v-model="code" required pattern="[0-9]{6}"></label>
      <label>新密码（至少 12 位，最多 72 字节）<input v-model="password" type="password" :required="!!current" minlength="12" maxlength="128" autocomplete="new-password"></label>
      <label>确认新密码<input v-model="confirm" type="password" :required="!!password" autocomplete="new-password"></label>
      <p role="status">{{message}}</p><button :disabled="busy||!name.trim()">保存修改</button>
    </form>
    <FactorSetup v-if="auth.session.roleCode==='BUSINESS_ADMIN'" :enabled="enabled"/>
  </section>
</template>
