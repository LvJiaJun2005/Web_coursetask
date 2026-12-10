<template>
  <el-container class="shell">
    <el-header class="header">
      <div class="brand">
        <div class="mark">校</div>
        <div>
          <b>智慧校园公共设施协同治理平台</b>
          <small>Campus Facility Operations</small>
        </div>
      </div>
      <el-tag effect="plain" type="info">D1 账号与权限</el-tag>
    </el-header>

    <el-main class="main">
      <div v-if="auth.loading && !initialized" class="loading-state">
        <el-skeleton :rows="4" animated />
      </div>

      <template v-else-if="!auth.session.authenticated">
        <el-card class="login-card" shadow="never">
          <div class="login-heading">
            <el-tag type="success" effect="light">统一身份认证</el-tag>
            <h1>欢迎登录</h1>
            <p>请使用平台账号登录，系统将根据账号角色和授权范围提供相应功能。</p>
          </div>

          <el-alert
            v-if="auth.error || formError"
            :title="formError || auth.error"
            type="error"
            :closable="false"
            show-icon
            class="form-alert"
          />

          <el-form :model="form" label-position="top" @submit.prevent="submit">
            <el-form-item label="账号">
              <el-input
                v-model="form.username"
                size="large"
                autocomplete="username"
                placeholder="请输入账号"
                :disabled="auth.loading"
              />
            </el-form-item>
            <el-form-item label="密码">
              <el-input
                v-model="form.password"
                size="large"
                type="password"
                autocomplete="current-password"
                show-password
                placeholder="请输入密码"
                :disabled="auth.loading"
                @keyup.enter="submit"
              />
            </el-form-item>
            <el-button
              class="submit-button"
              type="primary"
              size="large"
              native-type="submit"
              :loading="auth.loading"
              :disabled="!form.username.trim() || !form.password"
            >
              登录
            </el-button>
          </el-form>
          <p class="login-footnote">登录状态由服务端 Session 管理；请勿在公共设备上保存密码。</p>
        </el-card>
      </template>

      <template v-else>
        <el-card shadow="never" class="welcome-card">
          <el-tag type="success">认证成功</el-tag>
          <h1>你好，{{ auth.session.displayName }}</h1>
          <p>当前账号已通过身份认证，后续业务操作将继续进行角色、区域、对象和字段权限校验。</p>
          <el-descriptions :column="1" border class="session-details">
            <el-descriptions-item label="用户 ID">{{ auth.session.userId }}</el-descriptions-item>
            <el-descriptions-item label="业务角色">{{ roleLabel }}</el-descriptions-item>
            <el-descriptions-item label="Session 绝对过期时间">
              {{ expiresAtLabel }}
            </el-descriptions-item>
          </el-descriptions>
          <el-button type="danger" plain :loading="auth.loading" @click="signOut">
            退出登录
          </el-button>
        </el-card>
      </template>
    </el-main>

    <el-footer class="footer">
      单账号单角色 · 服务端 Session · CSRF 防护 · 区域授权链
    </el-footer>
  </el-container>
</template>

<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { useAuthStore } from './stores/auth'

const auth = useAuthStore()
const initialized = ref(false)
const formError = ref('')
const form = reactive({ username: '', password: '' })

const roleNames: Record<string, string> = {
  CAMPUS_USER: '师生用户',
  BUSINESS_ADMIN: '业务管理员',
  TECHNICIAN: '维修人员',
  ACCEPTOR: '验收人员',
}

const roleLabel = computed(() =>
  auth.session.roleCode ? roleNames[auth.session.roleCode] || auth.session.roleCode : '—',
)

const expiresAtLabel = computed(() => {
  if (!auth.session.expiresAt) return '—'
  return new Date(auth.session.expiresAt).toLocaleString()
})

async function submit() {
  formError.value = ''
  try {
    await auth.signIn(form.username.trim(), form.password)
    form.password = ''
  } catch {
    formError.value = '账号或密码错误，或登录请求过于频繁。'
  }
}

async function signOut() {
  try {
    await auth.signOut()
  } catch {
    formError.value = '退出登录失败，请刷新页面后重试。'
  }
}

onMounted(async () => {
  await auth.initialize()
  initialized.value = true
})
</script>
