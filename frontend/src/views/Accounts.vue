<script setup lang="ts">
import {useDraft,bindDraft} from '../draft'
import {useRoute} from 'vue-router'
import PageHeading from "./PageHeading.vue"
import PasswordField from "./PasswordField.vue"
import {computed,ref,onMounted} from 'vue'
import {request,errorMessage,roleNames,type Role} from '../api'
import DetailDialog from './DetailDialog.vue'
import {useAuth} from '../auth'
interface Row{id:number;username:string;display_name:string;requested:Role;reason:string;opinion:string;decision:string;ids:string;revision:number;created_at:string}
const props=defineProps<{mode:string}>()
const admin=useAuth().session.roleCode==='BUSINESS_ADMIN'
const invite=ref<{version:number;enabled:boolean;invite:string;total:number}>()
const areas=ref<{id:number;region_name:string}[]>([]),rows=ref<Row[]>([]),selected=ref<Row>()
const role=ref<Role>('TECHNICIAN'),ids=ref<number[]>([]),reason=ref(''),query=ref(''),state=ref(useRoute().query.todo?'待审批':''),message=ref(''),busy=ref(false),password=ref(''),code=ref(''),show=ref(false)
const newReason=useDraft('role-request')
if(!admin)reason.value=newReason.value
import {watch} from 'vue'
watch(reason,v=>{if(!admin&&!selected.value)newReason.value=v},{flush:'sync'})
const filtered=computed(()=>rows.value.filter(r=>(!state.value||state.value===r.decision)&&[r.username,r.display_name,roleNames[r.requested],r.reason].join(' ').toLowerCase().includes(query.value.toLowerCase())))
function select(r?:Row){selected.value=r;ids.value=r?r.ids.split(',').map(Number):[];reason.value=admin?'':r?r.reason:newReason.value}
async function load(){
 try{
 if(props.mode==='invite')invite.value=await request('/admin/invite')
 else{const d=await request<{rows:Row[],areas:typeof areas.value}>('/role-requests');areas.value=d.areas;rows.value=d.rows}
 }catch(e){message.value=errorMessage(e)}
}
onMounted(load)
async function save(decision:string){
 if(busy.value)return
 const r=selected.value
 if(invite.value&&!confirm(decision==='rotate'?'原推荐码将失效，生成新码后会开启注册。确认继续？':'确认变更注册状态？'))return
 if(decision==='已通过'&&!confirm('确认变更岗位、配置所选区域并撤销原登录会话？'))return
 busy.value=true
 try{
 await request(invite.value?'/admin/invite/'+decision:'/role-requests'+(r?'/'+r.id:''),'POST',invite.value?{password:password.value,code:code.value}:{role:role.value,areas:ids.value,reason:reason.value,decision,revision:r?.revision??0})
 if(!r&&!admin)newReason.value=''
 password.value=code.value='';show.value=false;select();message.value='已保存';await load()
 }catch(e){message.value=errorMessage(e)+' 请检查申请状态、区域或验证信息。'}
 finally{busy.value=false}
}
</script>
<template>
<section class="panel role-center">
<PageHeading>{{mode==='invite'?'注册与推荐码':admin?'角色申请审批':'角色申请'}}</PageHeading>
<p v-if="message&&!selected" class="notice" role="status">{{message}}</p>
<div v-if="invite" class="invite-layout"><section class="invite-overview">
<h2>注册{{invite.enabled?'已开放':'已暂停'}} · V{{invite.version}}</h2>
<p>累计注册 {{invite.total}} 人　<RouterLink to="/admin/audit?action=REGISTER">查看注册记录</RouterLink></p>
<div v-if="invite.invite" class="invite-code"><strong>{{show?invite.invite.match(/.{4}/g)?.join('-'):'••••-••••-••••-'+invite.invite.slice(-4)}}</strong>
<button class="secondary" @click="show=!show">{{show?'隐藏':'显示'}}</button></div>
<p class="muted">推荐码可重复使用。重新生成后旧码失效，已注册账号不受影响。</p>
</section><section class="invite-controls"><h2>安全验证</h2>
<PasswordField autocomplete="off" data-guide-field="password" v-model="password">管理员密码</PasswordField>
<label>六位动态码<input data-guide-field="code" v-model.trim="code" maxlength="6"></label>
<div class="button-row"><button :disabled="busy||!password||code.length!==6" @click="save('rotate')">{{invite.version?'重新生成':'生成推荐码'}}</button>
<button v-if="invite.version" class="secondary" :disabled="busy||!password||code.length!==6" @click="save(invite.enabled?'pause':'resume')">{{invite.enabled?'暂停':'恢复'}}注册</button></div></section>
</div>
<template v-if="mode!=='invite'">
<form v-if="!admin&&!rows.some(r=>['待审批','待补充','审核中'].includes(r.decision))" class="editor application" @submit.prevent="save('')">
<label>申请岗位<select data-guide-field="role" v-model="role"><option v-for="k in (['TECHNICIAN','ACCEPTOR','BUSINESS_ADMIN'] as Role[])" :key="k" :value="k">{{roleNames[k]}}</option></select></label>
<div class="area-options"><label v-for="a in areas" :key="a.id"><input type="checkbox" v-model="ids" :value="a.id">{{a.region_name}}</label></div>
<textarea required maxlength="1000" v-model.trim="reason" placeholder="请说明所属单位、申请原因及相关经历"></textarea>
<small v-if="!ids.length||!reason">{{!ids.length?'请至少选择一个申请校区':'请填写申请原因'}}</small><button :disabled="busy||!ids.length||!reason">提交申请</button>
</form>
<div class="request-filters"><input data-guide-field="query" v-model.trim="query" placeholder="搜索姓名、账号、岗位或原因"><select data-guide-field="state" v-model="state"><option value="">全部状态</option><option v-for="s in ['待审批','审核中','待补充','已撤回','已通过','已驳回']" :key="s">{{s}}</option></select><button @click="load">刷新</button></div>
<table><thead><tr><th>申请人</th><th>岗位</th><th>申请校区</th><th>申请时间</th><th>状态</th><th>操作</th></tr></thead>
<tbody><tr v-for="r in filtered" :key="r.id"><td>{{r.display_name}} · {{r.username}}</td><td>{{roleNames[r.requested]}}</td><td>{{areas.filter(a=>r.ids.split(',').includes(String(a.id))).map(a=>a.region_name).join('、')||'—'}}</td><td>{{new Date(r.created_at).toLocaleString()}}</td><td><mark :class="r.decision">{{r.decision}}</mark></td><td><button class="secondary" @click="message='';select(r)">查看详情</button></td></tr></tbody></table>
<p v-if="!filtered.length">没有匹配的申请</p>
<DetailDialog v-if="selected" @close="select()"><section class="review-body">
<h2>{{selected.display_name}} · {{roleNames[selected.requested]}}</h2>
<p>{{selected.reason}}</p><p>审批意见　{{selected.opinion||'暂无'}}</p>
<label class="region-choice" v-for="a in areas" :key="a.id"><input type="checkbox" v-model="ids" :disabled="!admin||selected.decision==='已通过'||selected.decision==='已驳回'||selected.decision==='已撤回'" :value="a.id">{{a.region_name}}</label>
<template v-if="admin&&['待审批','审核中'].includes(selected.decision)">
<p v-if="selected.requested==='BUSINESS_ADMIN'">通过后授予所选校区的报告审核、工单创建与派发、验收管理及设施、地图、预测和预警查看权限。</p>
<textarea v-model.trim="reason" placeholder="填写审批意见" maxlength="1000"></textarea>
<div class="review-actions"><button v-for="s in ['审核中','待补充','已驳回','已通过']" :key="s" :class="{secondary:s!=='已通过'}" :disabled="busy||!reason||(s==='已通过'&&!ids.length)" @click="save(s)">{{s==='已通过'?'确认通过':s==='已驳回'?'驳回':s==='审核中'?'开始审核':'要求补充'}}</button></div>
</template>
<template v-if="!admin&&selected.decision==='待补充'"><textarea v-model.trim="reason" maxlength="1000"></textarea><button :disabled="busy||!reason" @click="save('待审批')">重新提交</button></template>
<button v-if="!admin&&['待审批','待补充'].includes(selected.decision)" @click="save('已撤回')">撤回申请</button>
<p>{{message}}</p><button class="secondary review-close" @click="select()">关闭</button></section></DetailDialog>
</template></section></template>
<style scoped>
.editor{padding:22px;max-width:720px}input[type=checkbox]{width:auto;margin-right:9px}mark{padding:4px 9px;background:#fff2cb;border-radius:7px}.已通过{background:#d4f5e6}.已驳回{background:#ffe0de}.审核中{background:#ddedff}.已撤回{background:#eee}.待补充{background:#ffd8b6}
</style>