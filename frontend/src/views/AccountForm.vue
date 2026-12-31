<script setup lang="ts">
import {mark} from '../fieldErrors'
import PasswordField from "./PasswordField.vue"
import {ref,onMounted,nextTick} from 'vue'
import {request,ApiError,errorMessage} from '../api'
import {useAuth} from '../auth'
const props=defineProps<{signup?:boolean}>()
const emit=defineEmits<{back:[value:string]}>()
const auth=useAuth()
const accountForm=ref<HTMLFormElement>()
const editing=ref(false),verifying=ref(false)
function cancel(){
 editing.value=verifying.value=false
 account.value=pass.value=code.value=msg.value=''
}
const account=ref(''),name=ref(''),pass=ref(''),repeat=ref(''),code=ref(''),msg=ref(''),done=ref(false),busy=ref(false)
const info=ref<{account:string,history:{action_code:string,outcome:string,occurred_at:string}[]}>()
onMounted(async()=>{if(!props.signup)try{info.value=await request('/account')}catch(e){msg.value=errorMessage(e)}})
async function save(event:SubmitEvent){
 const el=event.currentTarget as HTMLFormElement
 msg.value=''
 if(!props.signup&&!verifying.value){verifying.value=true;return}
 if(props.signup&&new TextEncoder().encode(pass.value).length>72)return mark(el,'[data-pass]','密码最多 72 字节，请缩短密码。')
 if(props.signup&&pass.value!==repeat.value)return mark(el,'[data-repeat]','两次输入的密码不一致，请核对。')
 busy.value=true
 try{
 await request(props.signup?'/auth/register':'/account/rename','POST',{account:account.value,name:name.value,password:pass.value,code:code.value})
 pass.value=repeat.value=code.value='';done.value=true
 if(!props.signup)location.replace('/login')
 }catch(e){
 const status=e instanceof ApiError?e.status:0
 if(status===409){
   if(!props.signup)verifying.value=false
   await nextTick()
   const form=accountForm.value
   if(form)mark(form,'[data-account]','该账号已被使用，请换一个。')
   return
 }
 if(status===403&&props.signup)return mark(el,'[data-code]','推荐码无效或注册已暂停，请联系管理员。')
 msg.value=status===409?'该账号已被使用':status===403?(props.signup?'推荐码无效或注册暂停':'请核对密码和动态码'):errorMessage(e)
 }finally{busy.value=false}
}
</script>
<template>
<div v-if="done"><h2>{{signup?'注册成功':'账号已更新'}}</h2><p>登录账号　{{account}}</p><button @click="emit('back',account)">前往登录</button></div>
<template v-else>
<h1 v-if="signup">注册账号</h1>
<div v-else><p>用户 ID　{{auth.session.userId}}　　登录账号　<strong>{{info?.account}}</strong></p>
<details><summary>最近登录记录</summary><p v-for="h in info?.history" :key="h.occurred_at">{{new Date(h.occurred_at).toLocaleString()}}　{{h.action_code==='AUTH_LOGIN'?'登录':'退出'}} · {{h.outcome==='SUCCESS'?'成功':'未通过'}}</p></details></div>
<button v-if="!signup&&!editing" class="secondary start-rename" @click="editing=true">修改登录账号</button>
<form ref="accountForm" v-if="signup||editing" :key="String(verifying)" autocomplete="off" class="editor" @submit.prevent="save">
<p v-if="verifying">新登录账号　<strong>{{account}}</strong></p>
<label v-else>{{signup?'登录账号':'新登录账号'}}<input data-account data-guide-field="account" v-model="account" data-1p-ignore data-lpignore="true" autocapitalize="none" pattern="[A-Za-z0-9_]{4,20}" maxlength="20" required autocomplete="off" placeholder="4～20 位英文字母、数字或下划线"></label>
<label v-if="signup">用户名<input v-model.trim="name" required minlength="2" maxlength="30"></label>
<PasswordField v-if="signup||verifying" :allow-reveal="signup" data-pass data-guide-field="pass" v-model="pass" required :minlength="signup?12:8" autocomplete="new-password">{{signup?'密码（至少 12 位，最多 72 字节）':'当前密码'}}</PasswordField>
<PasswordField :allow-reveal="signup" v-if="signup" data-repeat v-model="repeat" required autocomplete="new-password">确认密码</PasswordField>
<label v-if="signup||verifying&&auth.session.roleCode==='BUSINESS_ADMIN'">{{signup?'管理员提供的推荐码':'管理员动态码'}}<input data-code data-guide-field="code" v-model.trim="code" required autocomplete="off"></label>
<p v-if="!signup">修改后所有设备需要使用新账号重新登录。</p>
<p v-if="msg" role="alert">{{msg}}</p><div class="button-row"><button v-if="!signup" type="button" class="secondary" :disabled="busy" @click="cancel">取消</button>
<button :disabled="busy">{{signup?'注册账号':verifying?'确认修改':'下一步'}}</button></div>
</form>
<button v-if="signup" class="secondary switch-auth" @click="emit('back','')">返回登录</button>
</template>
</template>
<style scoped>summary{cursor:pointer;color:#28655e;padding:10px 0;font-weight:600}</style>