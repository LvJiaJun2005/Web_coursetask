<script setup lang="ts">
import ServiceAreas from './ServiceAreas.vue'
import {mark} from '../fieldErrors'
import PageHeading from "./PageHeading.vue"
import PasswordField from "./PasswordField.vue"
import AccountForm from "./AccountForm.vue"
import {onMounted,ref} from 'vue'
import {useRouter} from 'vue-router'
import {api,roleNames,errorMessage} from '../api'
import {useAuth} from '../auth'
import FactorSetup from './FactorSetup.vue'
const code=ref('')
const enabled=ref(false),changing=ref(false)
function clearPasswords(){
 code.value=current.value=password.value=confirm.value=''
}
const auth=useAuth(),router=useRouter()
const name=ref(auth.session.displayName??''),current=ref(''),password=ref(''),confirm=ref('')
const busy=ref(false),message=ref('')
onMounted(async()=>{await auth.restore();if(auth.session.roleCode==='BUSINESS_ADMIN')enabled.value=(await api.security()).enabled;name.value=auth.session.displayName??''})
async function save(event:SubmitEvent){
  const el=event.currentTarget as HTMLFormElement
  message.value=''
  if(!changing.value&&!name.value.trim())return mark(el,'[autocomplete=name]','请填写姓名。')
  if(changing.value&&new TextEncoder().encode(password.value).length>72)return mark(el,'[data-new]','密码最多 72 字节，请缩短密码。')
  if(changing.value&&(!current.value||!password.value||password.value!==confirm.value))return mark(el,'[data-confirm]','两次输入的新密码不一致。')
  busy.value=true
  try{
    await api.editProfile({displayName:name.value.trim(),...(password.value?{code:code.value,currentPassword:current.value,newPassword:password.value}:{})})
    if(password.value){clearPasswords();await auth.restore();await router.replace('/login')}
    else{await auth.restore();message.value='姓名已更新'}
  }catch(e){message.value=errorMessage(e)+' 请核对姓名和当前密码。'}
  finally{busy.value=false}
}
</script>
<template>
  <section v-if="auth.session.roleCode" class="panel account-profile">
    <span class="eyebrow">{{roleNames[auth.session.roleCode]}}</span><PageHeading>个人中心</PageHeading>
    <ServiceAreas v-if="auth.session.roleCode==='TECHNICIAN'||auth.session.roleCode==='ACCEPTOR'"/>
    <div class="profile-layout"><aside><AccountForm v-if="!changing" /><p v-else>设置新密码后，其他设备也需要重新登录。</p></aside>
    <form autocomplete="off" class="editor" @submit.prevent="save">
      <label v-if="!changing">姓名<input v-model="name" required maxlength="80" autocomplete="name"></label>
      <template v-if="changing"><h2>修改密码</h2><small>修改后请重新登录。</small>
      <PasswordField v-model="current" required autocomplete="off">当前密码</PasswordField>
      <label v-if="enabled">验证器动态码<input v-model="code" required pattern="[0-9]{6}" title="请输入 6 位数字动态码。"></label>
      <PasswordField data-new v-model="password" required minlength="12" maxlength="128" autocomplete="new-password">新密码（至少 12 位，最多 72 字节）</PasswordField>
      <PasswordField data-confirm v-model="confirm" :required="!!password" autocomplete="new-password">确认新密码</PasswordField>
      </template><p v-if="message" role="status">{{message}}</p>
      <div class="button-row"><button type="button" class="secondary" :disabled="busy" @click="clearPasswords();message='';changing=!changing;name=auth.session.displayName??''">{{changing?'取消':'修改密码'}}</button>
      <button :disabled="busy">{{changing?'保存新密码':'保存姓名'}}</button></div>
    </form>
    </div><FactorSetup v-if="auth.session.roleCode==='BUSINESS_ADMIN'" :enabled="enabled"/>
  </section>
</template>
