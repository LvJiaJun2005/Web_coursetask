<script setup lang="ts">
import {ref,watch,useId} from 'vue'
defineOptions({inheritAttrs:false})
const props=defineProps<{allowReveal?:boolean;login?:boolean}>()
const password=defineModel<string>({required:true})
const shown=ref(false)
const manual=ref('')
function autofilled(el:HTMLInputElement){
 return el.matches(':is(:autofill, :-webkit-autofill)')
}
let manualEdit=false
function beforeEdit(e:Event){
 const el=e.target as HTMLInputElement
 manualEdit=e.isTrusted && (!el.value||el.value===manual.value) && !autofilled(el)
}
function track(e:Event){
 if(props.login)return
 const deliberate=manualEdit && e.isTrusted
 manualEdit=false
 const el=e.target as HTMLInputElement
 const kind=(e as InputEvent).inputType
 if(!deliberate||!kind||kind==='insertReplacementText'||autofilled(el)){
   shown.value=false
   manual.value=''
   el.value='';password.value=''
 }else manual.value=el.value
}
function toggle(){
 const el=document.getElementById(id) as HTMLInputElement
 if(props.login){
   // Read the native field too: credential managers may fill without an input event.
   password.value=el.value
   shown.value=!shown.value
   return
 }
 shown.value=!shown.value && !!manual.value && el.value===manual.value && !autofilled(el)
}
const id=useId()
watch(password,v=>{if(!v||(!props.login&&v!==manual.value)){shown.value=false;manual.value=''}})
</script>
<template>
<div class="password-field">
  <label :for="id"><slot/></label>
  <div class="secret">
    <input :id="id" v-bind="$attrs" v-model="password" @beforeinput="beforeEdit" @input="track" :data-1p-ignore="props.login?undefined:'true'" :data-lpignore="props.login?undefined:'true'"  :type="props.allowReveal&&shown?'text':'password'" autocapitalize="none" spellcheck="false" @keydown.esc="shown=false">
    <button v-if="props.allowReveal" type="button" class="reveal" :aria-label="shown?'隐藏密码':'显示密码'" :title="shown?'隐藏密码':'显示密码'" :aria-controls="id" @mousedown.prevent @click="toggle" :aria-pressed="shown" :disabled="!props.login&&(!password||manual!==password)">
      <svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
        <path d="M2 12Q12 -3 22 12Q12 27 2 12Z"/><circle cx="12" cy="12" r="3"/><path v-if="shown" d="M3 3L21 21"/>
      </svg>
    </button>
  </div>
</div>
</template>
<style scoped>
.password-field{display:grid;gap:6px;min-width:0}
.password-field label{margin:0}
.secret{position:relative}
.secret input{width:100%;margin:0;padding-right:48px}
.secret input::-ms-reveal{display:none}
.secret button.reveal{position:absolute;right:5px;top:50%;transform:translateY(-50%);display:grid;place-items:center;background:transparent;color:#486874;border:0;padding:0;margin:0;width:34px;min-height:32px;height:32px}
.secret button.reveal:hover{background:#e4f3ef;color:var(--jade)}
</style>
