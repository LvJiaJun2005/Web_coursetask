<script setup lang="ts">
import PasswordField from "./PasswordField.vue"
import {ref,onMounted} from 'vue'
import QRCode from 'qrcode'
import {api} from '../api'
const props=defineProps<{enabled:boolean;account?:string;initialPassword?:string}>()
const emit=defineEmits<{bound:[]}>()
onMounted(()=>{
 if(props.account){ password.value=props.initialPassword ?? ''; void submit() }
})
const password=ref(''),code=ref(''),secret=ref(''),qr=ref(''),error=ref('')
const busy=ref(false),backup=ref(''),saved=ref(false)
async function submit(){
 busy.value=true;error.value=''
 try{
  const r=props.account
   ? await api.enroll(props.account,password.value,secret.value?'bind':'start',code.value)
   : await api.factor(secret.value?'bind':'start',{password:password.value,code:code.value})
  if(r.secret){
   backup.value=r.backup;secret.value=r.secret
   qr.value=await QRCode.toDataURL('otpauth://totp/WisdomCampus:'+encodeURIComponent(r.account)+'?issuer=WisdomCampus&secret='+r.secret)
  }else{
   if(props.account){emit('bound');return}
   window.location.replace('/login')
  }
 }catch{error.value='请检查密码或动态码。二维码 5 分钟内有效，过期后刷新重试。'}
 finally{busy.value=false}
}
</script>
<template>
 <section class="editor">
  <h2>管理员双重验证</h2>
  <p v-if="enabled">已启用验证器。动态码每 30 秒更新，使用后请等待下一组。此账号不使用长期登录。</p>
  <form v-else @submit.prevent="submit">
   <PasswordField v-if="!account" v-model="password" autocomplete="off" required>当前密码</PasswordField>
   <div v-if="secret"><p>用验证器扫描二维码或手动输入密钥。</p>
    <img :src="qr" alt="绑定验证器二维码"><p>{{secret}}</p>
    <p>请离线保存一次性恢复码。遗失验证器后，可配合密码解除绑定。</p>
    <code>{{backup}}</code>
    <label><input type="checkbox" v-model="saved" required>已保存恢复码，绑定后重新登录</label>
    <label>动态码<input v-model="code" required pattern="[0-9]{6}"></label></div>
   <p role="alert">{{error}}</p>
   <button :disabled="busy">{{secret?'确认绑定':'绑定验证器'}}</button>
  </form>
 </section>
</template>
