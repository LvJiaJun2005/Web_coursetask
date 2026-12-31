<script setup lang="ts">
import {ref,computed,onMounted} from 'vue'
import {request,ApiError,errorMessage} from '../api'
type Area={id:number;name:string;selected:boolean;locked:boolean}
type Scope={version:number;areas:Area[]}
const scope=ref<Scope>(),selected=ref<number[]>([]),busy=ref(false),error=ref(''),message=ref('')
const changed=computed(()=>scope.value?.areas.some(a=>a.selected!==selected.value.includes(a.id)))
function reset(){
 selected.value=scope.value?.areas.filter(a=>a.selected).map(a=>a.id)??[]
 message.value=error.value=''
}
async function sync(save=false){
 if(busy.value)return
 busy.value=true
 message.value=error.value=''
 try{
  scope.value=await request<Scope>('/me/service-areas',save?'PATCH':'GET',save?{version:scope.value?.version,ids:selected.value}:undefined)
  reset()
  if(save)message.value='服务区域已更新，新的派单范围已生效。'
 }catch(e){
  error.value=e instanceof ApiError&&e.status===409?'服务区域或任务已变化，请刷新后重新选择。':errorMessage(e)
 }finally{busy.value=false}
}
onMounted(()=>sync())
</script>
<template>
<section class="areas">
 <header><h2>我的服务区域</h2><span v-if="scope">已选 {{selected.length}} 个校区</span></header>
 <div class="area-grid">
  <label v-for="a in scope?.areas" :key="a.id" :class="{chosen:selected.includes(a.id)}">
   <input v-model="selected" type="checkbox" :value="a.id" :disabled="busy||(a.selected&&a.locked)" @change="message=''">
   <span>{{a.name}}<small v-if="a.selected&&a.locked">有未结任务，交接后可移除</small></span>
  </label>
 </div>
 <footer>
  <span v-if="error" role="alert" class="error">{{error}}</span>
  <span v-else role="status">{{message||(busy?'正在处理…':!selected.length?'请至少选择一个服务区域。':'保存后立即生效，无需审批。')}}</span>
  <button v-if="error" class="secondary" @click="sync()">刷新区域</button>
  <button v-if="changed" class="secondary" :disabled="busy" @click="reset">取消修改</button>
  <button :disabled="busy||!changed||!selected.length" @click="sync(true)">保存服务区域</button>
 </footer>
</section>
</template>
<style scoped>
.areas{border:1px solid #d8e5e2;border-radius:14px;padding:22px;margin:20px 0}
header,footer{display:flex;align-items:center;gap:14px}
h2{font-size:19px;margin:0}
header span,footer span{font-size:14px;color:#526878}
footer span{margin-right:auto}
.area-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:14px;margin:18px 0}
.area-grid label{display:flex;align-items:center;gap:10px;padding:16px 12px;border:1px solid #d7e1e9;border-radius:10px;cursor:pointer}
.area-grid .chosen{background:#edf7f3;border-color:#73afa1;color:#225f55}
input[type=checkbox]{width:18px;height:18px;flex:none;margin:0;accent-color:#326c63}
small{display:block;margin-top:6px;color:#607485;font-weight:400}
footer button{margin:0;width:auto}
</style>
