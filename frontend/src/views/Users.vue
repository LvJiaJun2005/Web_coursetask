<script setup lang="ts">
import {mark} from '../fieldErrors'
import PageHeading from "./PageHeading.vue"
import {onDeactivated} from 'vue'
onDeactivated(()=>{own.value=otp.value=replacement.value=form.value.password='';target.value=null})
import PasswordField from "./PasswordField.vue"
import Pager from "./Pager.vue"
import DetailDialog from "./DetailDialog.vue"
import { onMounted, ref } from 'vue'
import { catalog,type RegionEntry,api, roles, roleNames, parseIds, parsePermissions, errorMessage, ApiError, type Role, type User } from '../api'
import { useAuth } from '../auth'
const roleFilter=ref<Role|''>('')
import {technicianQualifications as skillsApi} from '../api'
const person=ref<User|null>(null)
const overview=ref<string[]>([])
const busyPerson=ref(false)
async function inspect(u:User){
 person.value=u;overview.value=[];busyPerson.value=true
 try{
 if(['TECHNICIAN','ACCEPTOR'].includes(u.roleCode)){
 const ids=await api.areas(u.id)
 if(person.value?.id!==u.id)return
 overview.value.push('服务区域　'+(directory.value.filter(r=>ids.includes(r.id)).map(r=>r.name).join('、')||'未配置'))
 if(u.roleCode==='TECHNICIAN'&&auth.session.permissions?.includes('TECHNICIAN_QUALIFICATION_REVIEW')){
 const record=(await skillsApi.verified()).data.filter(x=>x.technicianUserId===u.id)
 if(person.value?.id!==u.id)return
 overview.value.push('有效资质　'+(record.map(x=>x.qualificationName+'（'+x.regionName+'）').join('、')||'暂无'))
 }
 }
 }catch{if(person.value?.id===u.id)overview.value.push('暂时无法读取服务信息。')}
 finally{if(person.value?.id===u.id)busyPerson.value=false}
}
const core=ref(false)
const target=ref<User|null>(null)
const reset=ref('')
const own=ref(''),otp=ref(''),replacement=ref(''),problem=ref('')
function showReset(u:User,action:string){
 target.value=u;reset.value=action
 own.value=otp.value=replacement.value=problem.value=''
}
async function applyReset(event:SubmitEvent){
 if(new TextEncoder().encode(replacement.value).length>72)return mark(event.currentTarget as HTMLFormElement,'[autocomplete=new-password]','密码最多 72 字节，请缩短密码。')
 if(!target.value)return
 busy.value=true
 try{
  await api.factor(reset.value,{target:target.value.id,password:own.value,code:otp.value,replacement:replacement.value})
  own.value=otp.value=replacement.value=''
  target.value=null
  await load()
  success.value='已重置并撤销该账号的登录会话。'
 }catch{problem.value='请确认已绑定验证器，核对密码、未使用的动态码和目标账号状态。'}
 finally{busy.value=false}
}
onMounted(()=>api.security().then(s=>core.value=s.core).catch(()=>core.value=false))
const auth = useAuth()
const tech=ref<User|null>(null)
const areas=ref<number[]>([])
import {captions} from '../permissions'
const templates:Record<string,string[]>={
 '只读查询':['REGION_READ','FACILITY_READ','GIS_READ','FAULT_REPORT_READ','WORK_ORDER_READ_SCOPED'],
 '设施维护':['REGION_READ','FACILITY_READ','GIS_READ','FACILITY_CREATE','FACILITY_UPDATE','FACILITY_LOCATION_MANAGE','FACILITY_STATUS_MANAGE'],
 '工单调度':['REGION_READ','FACILITY_READ','FAULT_REPORT_READ','FAULT_REPORT_REVIEW','WORK_ORDER_READ_SCOPED','WORK_ORDER_CREATE','WORK_ORDER_LINK','WORK_ORDER_DISPATCH','WORK_ORDER_ACCEPTANCE_MANAGE']
}
const directory=ref<RegionEntry[]>([])
onMounted(()=>catalog.regions().then(r=>directory.value=r).catch(()=>directory.value=[]))
async function showAreas(user:User){
  error.value=''
  try{
    const [list,ids]=await Promise.all([catalog.regions(),api.areas(user.id)])
    directory.value=list
    areas.value=ids
    tech.value=user
  }catch(e){error.value=localError(e)}
}
async function saveAreas(){
  if(!tech.value||busy.value)return
  busy.value=true
  try{
    await api.saveAreas(tech.value.id,tech.value.rowVersion,areas.value)
    tech.value=null
    success.value='服务区域已更新'
  }catch(e){error.value=localError(e)}
  finally{busy.value=false}
  if(!tech.value)await load()
}
const items = ref<User[]>([])
const page = ref(1)
const total = ref(0)
const region = ref('')
const busy = ref(false)
const error = ref('')
const success = ref('')
const mode = ref<'create' | 'edit' | 'role' | 'status' | null>(null)
const selected = ref<User | null>(null)
const form = ref({ username: '', displayName: '', email: '', phone: '', password: '', roleCode: 'CAMPUS_USER' as Role, regions: [] as number[], permissions: [] as string[], reason: '', confirmed: false })
function localError(e: unknown) {
  return e instanceof Error && !(e instanceof ApiError) && !(e instanceof TypeError) ? e.message : errorMessage(e)
}
async function load(next = page.value) {
  if (busy.value) return
  busy.value = true; error.value = ''; items.value = []; total.value = 0
  try {
    const ids = parseIds(region.value)
    if (ids.length > 1) throw new Error('筛选仅支持一个区域 ID。')
    const data = await api.users(next, ids[0],roleFilter.value)
    items.value = data.items; total.value = data.total; page.value = data.page
  } catch (e) { error.value = localError(e) }
  finally { busy.value = false }
}
function open(kind: NonNullable<typeof mode.value>, user: User | null = null) {
  selected.value = user; mode.value = kind; error.value = ''; success.value = ''
  form.value = { username: user?.username || '', displayName: user?.displayName || '', email: user?.email || '', phone: user?.phone || '', password: '', roleCode: user?.roleCode || 'CAMPUS_USER', regions: [] as number[], permissions: [] as string[], reason: '', confirmed: false }
}
function close() { mode.value = null; selected.value = null; form.value.password = '' }
function scope() {
  const role = form.value.roleCode
  const regionIds = role === 'CAMPUS_USER' ? [] : form.value.regions
  if (role !== 'CAMPUS_USER' && !regionIds.length) throw new Error('请至少选择一个负责区域。')
  if(role==='BUSINESS_ADMIN'&&!form.value.permissions.length)throw new Error("请至少选择一项权限。")
  return { regionIds, permissionCodes: role === 'BUSINESS_ADMIN' ? parsePermissions(form.value.permissions.join(",")) : [] }
}
async function submit(event:SubmitEvent){
 if(new TextEncoder().encode(form.value.password).length>72)return mark(event.currentTarget as HTMLFormElement,'[autocomplete=new-password]','密码最多 72 字节，请缩短密码。')
  if (busy.value) return
  busy.value = true; error.value = ''; success.value = ''
  const f = form.value
  let done = false
  try {
    if (mode.value === 'create') {
      await api.createUser({ username: f.username.trim(), displayName: f.displayName.trim(), email: f.email.trim() || null, phone: f.phone.trim() || null, password: f.password, roleCode: f.roleCode, ...scope() })
    } else if (selected.value && mode.value === 'edit') {
      const body = { displayName: f.displayName.trim(), email: f.email.trim() || null, phone: f.phone.trim() || null }
      await api.updateUser(selected.value.id, selected.value.rowVersion, body)
    } else if (selected.value && mode.value === 'role') {
      if (!f.confirmed || f.roleCode === selected.value.roleCode || !f.reason.trim()) throw new Error('请选择不同角色、填写原因并确认。')
      await api.role(selected.value.id, { newRoleCode: f.roleCode, reason: f.reason.trim(), confirmed: true, ...scope() })
    } else if (selected.value && mode.value === 'status') {
      if (!f.confirmed || !f.reason.trim()) throw new Error('请填写原因并确认。')
      await api.status(selected.value.id, { status: selected.value.status === 'ACTIVE' ? 'DISABLED' : 'ACTIVE', reason: f.reason.trim(), confirmed: true })
    } else return
    done = true; close()
  } catch (e) { error.value = localError(e) }
  finally { busy.value = false }
  if (done) { await load(1); success.value = '服务器已确认操作成功。' }
}
onMounted(() => load())
</script>
<template>
  <DetailDialog v-if="person" @close="person=null"><section class="editor"><h2>{{person.displayName}}</h2>
    <p>{{roleNames[person.roleCode]}} · {{person.username}} · {{person.status==='ACTIVE'?'正常':'停用'}}</p>
    <p v-for="line in overview" :key="line">{{line}}</p><p v-if="busyPerson">正在读取服务信息…</p>
    <div class="button-row"><RouterLink v-if="core" :to="{path:'/admin/audit',query:{who:String(person.id)}}">查看操作日志</RouterLink><button class="secondary" @click="person=null">关闭详情</button></div>
  </section></DetailDialog>
  <DetailDialog v-if="target" @close="target=null;own=otp=replacement=''">
    <form class="editor" @submit.prevent="applyReset">
      <h2>{{reset==='password'?'重置密码':'解除验证器绑定'}} · {{target.username}}</h2>
      <p>此操作将撤销目标账号所有登录会话。请先在个人中心绑定你的验证器。</p>
      <PasswordField v-if="reset==='password'" data-guide-field="replacement" v-model="replacement" required minlength="12" maxlength="72" autocomplete="new-password">目标账号新密码（至少 12 位，最多 72 字节）</PasswordField>
      <PasswordField data-guide-field="own" v-model="own" required autocomplete="off">你的管理员密码</PasswordField>
      <label>你的动态码<input data-guide-field="otp" v-model="otp" required pattern="[0-9]{6}"></label>
      <p role="alert">{{problem}}</p><div class="button-row"><button :disabled="busy">确认重置</button>
      <button type="button" class="secondary" @click="target=null;own=otp=replacement=''">取消</button></div>
    </form>
  </DetailDialog>
  <section class="panel managed-users">
    <div class="section-head">
      <div><span class="eyebrow">账号与权限</span><PageHeading>用户管理</PageHeading></div>
      <button :disabled="busy" @click="open('create')">创建用户</button>
    </div>
    <p v-if="error" class="error" role="alert">{{ error }}</p>
    <p v-if="success" class="notice" role="status">{{ success }}</p>
    <form class="filters" @submit.prevent="load(1)">
      <label>角色<select data-guide-field="roleFilter" v-model="roleFilter" :disabled="busy" @change="load(1)"><option value="">全部角色</option><option v-for="role in roles" :key="role" :value="role">{{roleNames[role]}}</option></select></label>
      <label v-if="directory.length">区域<select v-model="region" :disabled="busy" @change="load(1)"><option value="">全部区域</option><option v-for="r in directory" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>

      <button type="submit" :disabled="busy">查询</button>
    </form>
    <div class="table-wrap">
      <table>
        <thead><tr><th>ID / 账号</th><th>姓名</th><th>角色</th><th>状态</th><th>操作</th></tr></thead>
        <tbody>
          <tr v-for="u in items" :key="u.id">
            <td>{{ u.id }} / {{ u.username }}</td><td><button class="secondary" @click="inspect(u)" title="查看人员详情">{{ u.displayName }}</button></td><td>{{ roleNames[u.roleCode] }}</td>
            <td>{{ u.status === 'ACTIVE' ? '正常' : '停用' }}</td>
            <td><div class="user-buttons">
              <button class="secondary" :disabled="busy" @click="open('edit', u)">编辑资料</button>
              <template v-if="core&&u.id!==auth.session.userId">
                <button class="secondary" @click="showReset(u,'password')">重置密码</button>
                <button v-if="u.roleCode==='BUSINESS_ADMIN'" class="secondary" @click="showReset(u,'factor')">重置验证器</button>
              </template>
              <button v-if="['TECHNICIAN','ACCEPTOR'].includes(u.roleCode)" class="secondary" @click="showAreas(u)">服务区域</button>

              <button class="secondary" :disabled="busy || u.id === auth.session.userId" @click="open('role', u)">角色变更</button>
              <button class="secondary" :disabled="busy || u.id === auth.session.userId" @click="open('status', u)">{{ u.status === 'ACTIVE' ? '停用' : '启用' }}</button></div>
            </td>
          </tr>
          <tr v-if="!items.length"><td colspan="5">{{ busy ? '正在加载…' : '没有可显示记录' }}</td></tr>
        </tbody>
      </table>
    </div>
    <Pager :page="page" :total="total" :busy="busy" @change="load" />
    <DetailDialog v-if="tech" @close="tech=null">
      <section class="editor"><div class="section-head"><h2>{{tech.displayName}} · 服务区域</h2><button class="secondary" @click="tech=null">关闭</button></div>
      <p v-if="error" role="alert">{{error}}</p>
      <label v-for="r in directory" :key="r.id" class="check"><input v-model="areas" type="checkbox" :value="r.id">{{r.name}}</label>
      <button :disabled="busy||!areas.length" @click="saveAreas">保存服务区域</button></section>
    </DetailDialog>
    <DetailDialog v-if="mode" @close="close()"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p><button type="button" class="secondary" @click="close()">关闭</button></section><section v-if="mode" class="editor" aria-label="用户操作">
      <h2>{{ mode === 'create' ? '创建用户' : mode === 'edit' ? '编辑资料' : mode === 'role' ? '替换角色' : '变更账号状态' }}{{ selected ? ' · ' + selected.username : '' }}</h2>
      <form @submit.prevent="submit">
        <template v-if="mode === 'create' || mode === 'edit'">
          <label v-if="mode === 'create'">新账号<input data-guide-field="form-username" v-model="form.username" required pattern="[A-Za-z0-9_]{4,20}" maxlength="20" placeholder="4～20 位英文字母、数字或下划线" autocomplete="off"></label>
          <label>显示名称<input data-guide-field="form-displayName" v-model="form.displayName" required maxlength="80"></label>
          <label>邮箱<input data-guide-field="form-email" v-model="form.email" type="email" maxlength="254"></label>
          <label>手机号<input data-guide-field="form-phone" v-model="form.phone" maxlength="32"></label>
          <PasswordField v-if="mode === 'create'" data-guide-field="form-password" v-model="form.password" required minlength="12" maxlength="128" autocomplete="new-password">初始密码（至少 12 位，最多 72 字节）</PasswordField>
          <p v-if="mode === 'edit'" class="muted">联系方式仅本人或有相应全校权限的管理员可查看、修改。留空表示不修改；不支持清空。</p>
        </template>
        <template v-if="mode === 'create' || mode === 'role'">
          <label>目标角色<select data-guide-field="form-roleCode" v-model="form.roleCode"><option v-for="r in roles" :key="r" :value="r">{{ roleNames[r] }}</option></select></label>
          <fieldset v-if="form.roleCode !== 'CAMPUS_USER'"><legend>负责区域</legend>
            <div class="pick-grid"><label v-for="r in directory.filter(r=>r.status==='ACTIVE')" :key="r.id"><input type="checkbox" data-guide-field="form-regions" v-model="form.regions" :value="r.id">{{r.name}}</label></div>
            <small v-if="!form.regions.length">请至少选择一个区域</small>
          </fieldset>
          <fieldset v-if="form.roleCode==='BUSINESS_ADMIN'"><legend>操作权限</legend>
            <div class="button-row"><button type="button" class="secondary" v-for="(codes,title) in templates" :key="title" @click="form.permissions=codes.filter(c=>auth.session.permissions?.includes(c))">{{title}}</button></div>
            <div class="pick-grid"><label v-for="c in Object.keys(captions).filter(c=>auth.session.permissions?.includes(c))" :key="c"><input type="checkbox" data-guide-field="form-permissions" v-model="form.permissions" :value="c">{{captions[c]}}</label></div>
            <small>已选 {{form.permissions.length}} 项，保存前请核对授权范围。</small>
          </fieldset>
        </template>
        <template v-if="mode === 'role' || mode === 'status'">
          <p class="muted">{{ mode === 'role' ? '角色替换将使旧会话失效，并改变原区域关联。' : '状态变更将使该用户旧会话失效。' }}</p>
          <label>变更原因<textarea data-guide-field="form-reason" v-model="form.reason" required maxlength="1000" /></label>
          <label class="check"><input data-guide-field="form-confirmed" v-model="form.confirmed" type="checkbox" required>我确认执行上述变更</label>
        </template>
        <div class="actions"><button type="submit" :disabled="busy">提交操作</button><button type="button" class="secondary" :disabled="busy" @click="close">取消</button></div>
      </form>
    </section></DetailDialog>
  </section>
</template>

<style scoped>
.pick-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(155px,1fr));gap:12px;margin:14px 0}.pick-grid label{display:flex;align-items:center;gap:8px}.pick-grid input{width:16px;height:16px;accent-color:#316a62}
</style>