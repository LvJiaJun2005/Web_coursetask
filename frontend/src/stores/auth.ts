import { defineStore } from 'pinia'
import { ref } from 'vue'
import {
  fetchSession,
  initializeCsrf,
  login,
  logout,
  type SessionView,
} from '../services/auth'

const anonymousSession: SessionView = {
  authenticated: false,
  userId: null,
  displayName: null,
  roleCode: null,
  csrfToken: null,
  expiresAt: null,
}

export const useAuthStore = defineStore('auth', () => {
  const session = ref<SessionView>({ ...anonymousSession })
  const loading = ref(false)
  const error = ref('')

  async function initialize() {
    loading.value = true
    try {
      session.value = await fetchSession()
    } catch {
      session.value = { ...anonymousSession }
      error.value = '暂时无法连接服务，请检查后端是否已启动。'
    } finally {
      loading.value = false
    }
  }

  async function signIn(username: string, password: string) {
    loading.value = true
    error.value = ''
    try {
      await initializeCsrf()
      await login({ username, password })
      session.value = await fetchSession()
      if (!session.value.authenticated) {
        throw new Error('Authentication did not establish a session.')
      }
    } catch (cause) {
      session.value = { ...anonymousSession }
      error.value = '登录失败，请检查账号密码或稍后重试。'
      throw cause
    } finally {
      loading.value = false
    }
  }

  async function signOut() {
    loading.value = true
    error.value = ''
    try {
      await logout()
      session.value = await fetchSession()
    } catch (cause) {
      error.value = '退出登录失败，请刷新页面后重试。'
      throw cause
    } finally {
      loading.value = false
    }
  }

  return { session, loading, error, initialize, signIn, signOut }
})
