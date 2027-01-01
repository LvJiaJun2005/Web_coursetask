<script setup lang="ts">
import PageHeading from "./PageHeading.vue"
import RecordSearch from "./RecordSearch.vue"
import DetailDialog from "./DetailDialog.vue"
import { computed, onMounted, ref, watch } from 'vue'
import { api, ApiError, errorMessage, parseIds, catalog, type RegionEntry, type Grant } from '../api'
const grants = ref<Grant[]>([])
const busy = ref(false)
const error = ref('')
const success = ref('')
const create = ref(false)
const revokeTarget = ref<Grant | null>(null)
const revokeReason = ref('')
const confirmed = ref(false)
const form = ref({ userId: '', regionId: '', from: '', to: '', codes: [] as string[], reason: '' })
const choices=ref<Awaited<ReturnType<typeof api.grantChoices>>>([])
const regions=ref<RegionEntry[]>([])
import {captions} from '../permissions'
const names=computed(()=>new Map(choices.value.map(x=>[x.code,captions[x.code]||x.label])))
const available=computed(()=>{
 const rows=choices.value.filter(x=>x.regionId===Number(form.value.regionId)&&x.sourceId!=null&&(!x.validTo||(form.value.to&&Date.parse(form.value.to)<=Date.parse(x.validTo))))
 return [...new Set(rows.map(x=>x.code))].map(code=>({code,enabled:rows.some(x=>x.code===code&&form.value.codes.every(c=>rows.some(y=>y.sourceId===x.sourceId&&y.code===c)))}))
})
watch(()=>[form.value.regionId,form.value.to],()=>{form.value.codes=[]})
function toggle(code:string){
 const list=form.value.codes
 if(list.includes(code))list.splice(list.indexOf(code),1)
 else list.push(code)
}
function localError(e: unknown) { return e instanceof Error && !(e instanceof ApiError) && !(e instanceof TypeError) ? e.message : errorMessage(e) }
function singleId(s: string) { const ids = parseIds(s); if (ids.length !== 1) throw new Error('请输入一个有效 ID。'); return ids[0] }
function state(g: Grant) {
  if (g.revokedAt) return '已撤销'
  if (Date.parse(g.validFrom) > Date.now()) return '未生效'
  if (g.validTo && Date.parse(g.validTo) <= Date.now()) return '已到期'
  return g.effective === false ? '权限链未生效' : '有效期内'
}
function date(s: string | null) { return s ? new Date(s).toLocaleString() : '—' }
async function load() {
  if (busy.value) return
  busy.value = true; error.value = ''; grants.value = []
  try { grants.value = await api.grants()
    choices.value=await api.grantChoices()
    regions.value=await catalog.regions() } catch (e) { error.value = localError(e) }
  finally { busy.value = false }
}
import {useAuth} from '../auth'
const account=useAuth()
const admins=ref<import('../api').User[]>([])
const adminSearch=ref('')
const haveDirectory=ref(false)
async function chooseAdmins(){
 adminSearch.value=''
 if(!account.session.permissions?.includes('USER_READ'))return
 const rows:import('../api').User[]=[]
 try{
  for(let page=1;;page++){
   const result=await api.users(page,undefined,'BUSINESS_ADMIN')
   rows.push(...result.items)
   if(!result.items.length||rows.length>=result.total)break
  }
  admins.value=rows.filter(u=>u.roleCode==='BUSINESS_ADMIN'&&u.status==='ACTIVE'&&u.id!==account.session.userId)
  haveDirectory.value=admins.value.length>0
 }catch{haveDirectory.value=false}
}
function openCreate() {
  void chooseAdmins()
  revokeTarget.value = null; create.value = true; success.value = ''; error.value = ''; confirmed.value = false
  form.value = { userId: '', regionId: '', from: '', to: '', codes: [] as string[], reason: '' }
}
function openRevoke(g: Grant) {
  create.value = false; revokeTarget.value = g; revokeReason.value = ''; confirmed.value = false; error.value = ''; success.value = ''
}
function close() { create.value = false; revokeTarget.value = null; confirmed.value = false }
async function submit() {
  if (busy.value) return
  busy.value = true; error.value = ''; success.value = ''
  let done = false
  try {
    if (!confirmed.value) throw new Error('请确认操作。')
    if (create.value) {
      const f = form.value
      if(!f.codes.length||!f.codes.every(c=>available.value.some(a=>a.enabled&&a.code===c)))throw new Error('请选择可授予的权限。')
      const validFrom = f.from ? new Date(f.from).toISOString() : new Date().toISOString()
      const validTo = f.to ? new Date(f.to).toISOString() : null
      if (validTo && Date.parse(validTo) <= Date.parse(validFrom)) throw new Error('结束时间必须晚于开始时间。')
      if (!f.reason.trim()) throw new Error('请填写授权原因。')
      await api.grant({ businessAdminUserId: singleId(f.userId), regionId: singleId(f.regionId), validFrom, validTo, permissionCodes: f.codes, reason: f.reason.trim() })
    } else if (revokeTarget.value) {
      if (!revokeReason.value.trim()) throw new Error('请填写撤销原因。')
      await api.revoke(revokeTarget.value.id, revokeReason.value.trim())
    } else return
    close(); done = true
  } catch (e) { error.value = localError(e) }
  finally { busy.value = false }
  if (done) { await load(); success.value = '服务器已确认操作成功。' }
}
onMounted(load)
</script>
<template>
  <section class="panel">
    <div class="section-head">
      <div><span class="eyebrow">账号与权限</span><PageHeading>区域授权</PageHeading></div>
      <div class="actions"><button class="secondary" :disabled="busy" @click="load">刷新授权</button><button :disabled="busy" @click="openCreate">新增授权</button></div>
    </div>
    <p v-if="error" class="error" role="alert">{{ error }}</p>
    <p v-if="success" class="notice" role="status">{{ success }}</p>
    <div class="table-wrap">
      <RecordSearch><table>
        <thead><tr><th>编号</th><th>授权者 → 接收者</th><th>区域</th><th>权限</th><th>有效期 / 状态</th><th>原因 / 操作</th></tr></thead>
        <tbody>
          <tr v-for="g in grants" :key="g.id">
            <td>{{ g.id }}</td><td>{{ g.grantorAdminUserId }} → {{ g.granteeAdminUserId }}</td>
            <td>{{ g.regionName || '全校范围' }} </td>
            <td class="codes"><div class="chips"><span v-for="code in g.permissionCodes" :key="code">{{names.get(code)||'未归类权限'}}</span></div></td>
            <td>{{ date(g.validFrom) }} 至 {{ date(g.validTo) }}<br><strong class="grant-state" :class="{revoked:!!g.revokedAt}">{{ state(g) }}</strong><span v-if="g.revokedAt"> · {{ date(g.revokedAt) }}</span></td>
            <td>{{ g.reason==='Initial account authorization'?'账号初始授权':g.regionId===null?'全校基础授权':g.reason }}<template v-if="g.revocationReason"><br>撤销原因：{{ g.revocationReason }}</template><br><button class="secondary" :disabled="busy || !!g.revokedAt || g.regionId === null" @click="openRevoke(g)">撤销授权</button></td>
          </tr>
          <tr v-if="!grants.length"><td colspan="6">{{ busy ? '正在加载…' : '没有可显示记录' }}</td></tr>
        </tbody>
      </table></RecordSearch>
    </div>
    <DetailDialog v-if="create || revokeTarget" @close="close()"><section class="section-head" style="padding:14px 22px"><p class="error" v-if="error">{{error}}</p><button type="button" class="secondary" @click="close()">关闭</button></section><section v-if="create || revokeTarget" class="editor" aria-label="授权操作">
      <h2>{{ create ? '新增区域授权' : '撤销授权 #' + revokeTarget?.id }}</h2>
      <form @submit.prevent="submit">
        <template v-if="create">
          <template v-if="haveDirectory">
          <label>查找管理员<input v-model.trim="adminSearch" type="search" placeholder="姓名或账号" @input="form.userId=''"></label>
          <label>接收管理员<select required v-model="form.userId"><option value="">请选择管理员</option><option v-for="u in admins.filter(u=>(u.displayName+u.username).toLowerCase().includes(adminSearch.toLowerCase()))" :key="u.id" :value="String(u.id)">{{u.displayName}} · {{u.username}}</option></select></label>
          </template>
          <label v-else>接收管理员编号<input v-model="form.userId" required inputmode="numeric"></label>
          <label>授权区域<select data-guide-area v-model="form.regionId" required><option value="">选择区域</option><option v-for="r in regions" :key="r.id" :value="String(r.id)">{{r.name}}</option></select></label>
          <label>生效时间（留空立即生效）<input data-start v-model="form.from" type="datetime-local"></label>
          <label>失效时间（留空无指定截止）<input data-end v-model="form.to" type="datetime-local"></label>
          <fieldset><legend>授予权限 · 已选 {{form.codes.length}} 项</legend>
          <div class="chips"><button v-for="a in available" :key="a.code" type="button" :aria-pressed="form.codes.includes(a.code)" :disabled="!a.enabled" @click="toggle(a.code)">{{form.codes.includes(a.code)?'✓ ':''}}{{names.get(a.code)}}</button></div>
          <p v-if="!available.length">{{form.regionId?'当前区域和有效期内没有可授予的权限':'请先选择授权区域'}}</p></fieldset>
          <label>授权原因<textarea v-model="form.reason" required maxlength="1000" /></label>
        </template>
        <label v-else>撤销原因<textarea v-model="revokeReason" required maxlength="1000" /></label>
        
        <label class="check"><input v-model="confirmed" type="checkbox" required>我确认执行上述变更</label>
        <div class="actions"><button type="submit" :disabled="busy">提交授权操作</button><button type="button" class="secondary" :disabled="busy" @click="close">取消</button></div>
      </form>
    </section></DetailDialog>
  </section>
</template>

<style scoped>
.grant-state.revoked{background:#fde7e9;border-color:#f5c8ce;color:#ae2536;white-space:nowrap}
.codes{width:35%}
.chips{display:flex;flex-wrap:wrap;gap:6px}
.chips span,.chips button,.grant-state{border:1px solid #cfe2dd;background:#eff7f5;color:#275d54;padding:4px 10px;border-radius:18px;font-size:13px;white-space:normal;line-height:1.5}
.chips button[aria-pressed=true]{background:#21675d;color:white;border-color:#21675d}
.editor form{max-width:none;display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:16px}
fieldset,.editor form>label:has(textarea),.check,.editor form>.actions{grid-column:1/-1}
fieldset{border:1px solid #dbe7e3;border-radius:12px;padding:16px}
legend{font-weight:600}
td{vertical-align:middle}
</style>
