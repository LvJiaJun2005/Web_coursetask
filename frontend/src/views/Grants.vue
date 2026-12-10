<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { api, ApiError, errorMessage, parseIds, parsePermissions, type Grant } from '../api'
const grants = ref<Grant[]>([])
const busy = ref(false)
const error = ref('')
const success = ref('')
const create = ref(false)
const revokeTarget = ref<Grant | null>(null)
const revokeReason = ref('')
const confirmed = ref(false)
const form = ref({ userId: '', regionId: '', from: '', to: '', codes: '', reason: '' })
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
  try { grants.value = await api.grants() } catch (e) { error.value = localError(e) }
  finally { busy.value = false }
}
function openCreate() {
  revokeTarget.value = null; create.value = true; success.value = ''; error.value = ''; confirmed.value = false
  form.value = { userId: '', regionId: '', from: '', to: '', codes: '', reason: '' }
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
      const validFrom = f.from ? new Date(f.from).toISOString() : new Date().toISOString()
      const validTo = f.to ? new Date(f.to).toISOString() : null
      if (validTo && Date.parse(validTo) <= Date.parse(validFrom)) throw new Error('结束时间必须晚于开始时间。')
      if (!f.reason.trim()) throw new Error('请填写授权原因。')
      await api.grant({ businessAdminUserId: singleId(f.userId), regionId: singleId(f.regionId), validFrom, validTo, permissionCodes: parsePermissions(f.codes), reason: f.reason.trim() })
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
      <div><span class="eyebrow">账号与权限</span><h1>区域授权</h1><p class="muted">仅显示服务器返回的授权记录。有效期显示不代表实际业务权限。</p></div>
      <div class="actions"><button class="secondary" :disabled="busy" @click="load">刷新授权</button><button :disabled="busy" @click="openCreate">新增授权</button></div>
    </div>
    <p v-if="error" class="error" role="alert">{{ error }}</p>
    <p v-if="success" class="notice" role="status">{{ success }}</p>
    <div class="table-wrap">
      <table>
        <thead><tr><th>编号</th><th>授权者 → 接收者</th><th>区域</th><th>权限</th><th>有效期 / 状态</th><th>原因 / 操作</th></tr></thead>
        <tbody>
          <tr v-for="g in grants" :key="g.id">
            <td>{{ g.id }}</td><td>{{ g.grantorAdminUserId }} → {{ g.granteeAdminUserId }}</td>
            <td>{{ g.regionName || '全校范围' }} {{ g.regionId ?? '' }}</td>
            <td class="codes">{{ g.permissionCodes.join(', ') }}</td>
            <td>{{ date(g.validFrom) }} 至 {{ date(g.validTo) }}<br>{{ state(g) }}<span v-if="g.revokedAt"> · {{ date(g.revokedAt) }}</span></td>
            <td>{{ g.reason }}<template v-if="g.revocationReason"><br>撤销原因：{{ g.revocationReason }}</template><br><button class="secondary" :disabled="busy || !!g.revokedAt || g.regionId === null" @click="openRevoke(g)">撤销授权</button></td>
          </tr>
          <tr v-if="!grants.length"><td colspan="6">{{ busy ? '正在加载…' : '没有可显示记录' }}</td></tr>
        </tbody>
      </table>
    </div>
    <section v-if="create || revokeTarget" class="editor" aria-label="授权操作">
      <h2>{{ create ? '新增区域授权' : '撤销授权 #' + revokeTarget?.id }}</h2>
      <form @submit.prevent="submit">
        <template v-if="create">
          <label>接收管理员 ID<input v-model="form.userId" required inputmode="numeric"></label>
          <label>区域 ID<input v-model="form.regionId" required inputmode="numeric"></label>
          <label>生效时间（留空立即生效）<input v-model="form.from" type="datetime-local"></label>
          <label>失效时间（留空无指定截止）<input v-model="form.to" type="datetime-local"></label>
          <label>权限代码（逗号分隔）<textarea v-model="form.codes" required placeholder="例如 REGION_GRANT_READ" /></label>
          <label>授权原因<textarea v-model="form.reason" required maxlength="1000" /></label>
        </template>
        <label v-else>撤销原因<textarea v-model="revokeReason" required maxlength="1000" /></label>
        <p class="muted">请核对范围和权限；服务器负责最终授权判断。系统引导的全校授权暂不开放前端撤销。</p>
        <label class="check"><input v-model="confirmed" type="checkbox" required>我确认执行上述变更</label>
        <div class="actions"><button type="submit" :disabled="busy">提交授权操作</button><button type="button" class="secondary" :disabled="busy" @click="close">取消</button></div>
      </form>
    </section>
  </section>
</template>
