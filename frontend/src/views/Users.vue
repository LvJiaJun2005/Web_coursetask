<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { api, roles, roleNames, parseIds, parsePermissions, errorMessage, ApiError, type Role, type User } from '../api'
import { useAuth } from '../auth'
const auth = useAuth()
const items = ref<User[]>([])
const page = ref(1)
const total = ref(0)
const region = ref('')
const busy = ref(false)
const error = ref('')
const success = ref('')
const mode = ref<'create' | 'edit' | 'role' | 'status' | null>(null)
const selected = ref<User | null>(null)
const form = ref({ username: '', displayName: '', email: '', phone: '', password: '', roleCode: 'CAMPUS_USER' as Role, regions: '', permissions: '', reason: '', confirmed: false })
function localError(e: unknown) {
  return e instanceof Error && !(e instanceof ApiError) && !(e instanceof TypeError) ? e.message : errorMessage(e)
}
async function load(next = page.value) {
  if (busy.value) return
  busy.value = true; error.value = ''; items.value = []; total.value = 0
  try {
    const ids = parseIds(region.value)
    if (ids.length > 1) throw new Error('筛选仅支持一个区域 ID。')
    const data = await api.users(next, ids[0])
    items.value = data.items; total.value = data.total; page.value = data.page
  } catch (e) { error.value = localError(e) }
  finally { busy.value = false }
}
function open(kind: NonNullable<typeof mode.value>, user: User | null = null) {
  selected.value = user; mode.value = kind; error.value = ''; success.value = ''
  form.value = { username: user?.username || '', displayName: user?.displayName || '', email: user?.email || '', phone: user?.phone || '', password: '', roleCode: user?.roleCode || 'CAMPUS_USER', regions: '', permissions: '', reason: '', confirmed: false }
}
function close() { mode.value = null; selected.value = null; form.value.password = '' }
function scope() {
  const role = form.value.roleCode
  const regionIds = role === 'CAMPUS_USER' ? [] : parseIds(form.value.regions)
  if (role !== 'CAMPUS_USER' && !regionIds.length) throw new Error('请至少填写一个区域 ID。')
  return { regionIds, permissionCodes: role === 'BUSINESS_ADMIN' ? parsePermissions(form.value.permissions) : [] }
}
async function submit() {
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
  finally { busy.value = false; f.password = '' }
  if (done) { await load(1); success.value = '服务器已确认操作成功。' }
}
onMounted(() => load())
</script>
<template>
  <section class="panel">
    <div class="section-head">
      <div><span class="eyebrow">账号与权限</span><h1>用户管理</h1><p class="muted">查询服务器允许访问的用户；所有变更由后端校验。</p></div>
      <button :disabled="busy" @click="open('create')">创建用户</button>
    </div>
    <p v-if="error" class="error" role="alert">{{ error }}</p>
    <p v-if="success" class="notice" role="status">{{ success }}</p>
    <form class="filters" @submit.prevent="load(1)">
      <label>区域 ID 筛选<input v-model="region" placeholder="留空查询全部可见用户"></label>
      <button type="submit" :disabled="busy">查询</button>
    </form>
    <div class="table-wrap">
      <table>
        <thead><tr><th>ID / 账号</th><th>姓名</th><th>角色</th><th>状态</th><th>操作</th></tr></thead>
        <tbody>
          <tr v-for="u in items" :key="u.id">
            <td>{{ u.id }} / {{ u.username }}</td><td>{{ u.displayName }}</td><td>{{ roleNames[u.roleCode] }}</td>
            <td>{{ u.status === 'ACTIVE' ? '正常' : '停用' }}</td>
            <td class="actions">
              <button class="secondary" :disabled="busy" @click="open('edit', u)">编辑资料</button>
              <button class="secondary" :disabled="busy || u.id === auth.session.userId" @click="open('role', u)">角色变更</button>
              <button class="secondary" :disabled="busy || u.id === auth.session.userId" @click="open('status', u)">{{ u.status === 'ACTIVE' ? '停用' : '启用' }}</button>
            </td>
          </tr>
          <tr v-if="!items.length"><td colspan="5">{{ busy ? '正在加载…' : '没有可显示记录' }}</td></tr>
        </tbody>
      </table>
    </div>
    <div class="pagination"><button class="secondary" :disabled="busy || page <= 1" @click="load(page - 1)">上一页</button><span>第 {{ page }} 页 · 共 {{ total }} 条</span><button class="secondary" :disabled="busy || page * 20 >= total" @click="load(page + 1)">下一页</button></div>
    <section v-if="mode" class="editor" aria-label="用户操作">
      <h2>{{ mode === 'create' ? '创建用户' : mode === 'edit' ? '编辑资料' : mode === 'role' ? '替换角色' : '变更账号状态' }}{{ selected ? ' · ' + selected.username : '' }}</h2>
      <form @submit.prevent="submit">
        <template v-if="mode === 'create' || mode === 'edit'">
          <label v-if="mode === 'create'">新账号<input v-model="form.username" required minlength="3" maxlength="80" autocomplete="off"></label>
          <label>显示名称<input v-model="form.displayName" required maxlength="80"></label>
          <label>邮箱<input v-model="form.email" type="email" maxlength="254"></label>
          <label>手机号<input v-model="form.phone" maxlength="32"></label>
          <label v-if="mode === 'create'">初始密码<input v-model="form.password" type="password" required minlength="12" maxlength="128" autocomplete="new-password"></label>
          <p v-if="mode === 'edit'" class="muted">联系方式仅本人或有相应全校权限的管理员可查看、修改。留空表示不修改；不支持清空。</p>
        </template>
        <template v-if="mode === 'create' || mode === 'role'">
          <label>目标角色<select v-model="form.roleCode"><option v-for="r in roles" :key="r" :value="r">{{ roleNames[r] }}</option></select></label>
          <label v-if="form.roleCode !== 'CAMPUS_USER'">区域 ID（逗号分隔）<input v-model="form.regions" required placeholder="例如 1, 2"></label>
          <label v-if="form.roleCode === 'BUSINESS_ADMIN'">权限代码（逗号分隔）<textarea v-model="form.permissions" required placeholder="例如 USER_READ, REGION_GRANT_READ" /></label>
        </template>
        <template v-if="mode === 'role' || mode === 'status'">
          <p class="muted">{{ mode === 'role' ? '角色替换将使旧会话失效，并改变原区域关联。' : '状态变更将使该用户旧会话失效。' }}</p>
          <label>变更原因<textarea v-model="form.reason" required maxlength="1000" /></label>
          <label class="check"><input v-model="form.confirmed" type="checkbox" required>我确认执行上述变更</label>
        </template>
        <div class="actions"><button type="submit" :disabled="busy">提交操作</button><button type="button" class="secondary" :disabled="busy" @click="close">取消</button></div>
      </form>
    </section>
  </section>
</template>
