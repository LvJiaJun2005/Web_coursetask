import { defineStore } from 'pinia'
import { computed, ref } from 'vue'
import { api, roles, ApiError, errorMessage, setUnauthorizedHandler, type Session } from './api'
const empty = (): Session => ({ authenticated: false, userId: null, displayName: null, roleCode: null, expiresAt: null })
export const useAuth = defineStore('auth', () => {
  const session = ref<Session>(empty())
  const ready = ref(false)
  const busy = ref(false)
  const notice = ref('')
  const unavailable = ref(false)
  let generation = 0
  let pending: Promise<void> | null = null
  const authenticated = computed(() => session.value.authenticated && session.value.roleCode !== null)
  function invalidate(message = '登录状态已失效，请重新登录。') {
    generation++; session.value = empty(); notice.value = message
  }
  setUnauthorizedHandler(() => invalidate())
  function accept(s: Session) {
    if (s.authenticated && s.roleCode && roles.includes(s.roleCode) && s.userId !== null) {
      // Only display fields are kept in memory; CSRF and session cookies remain browser-managed.
      session.value = { authenticated: true, permissions:s.permissions??[], userId: s.userId, displayName: s.displayName, roleCode: s.roleCode, expiresAt: s.expiresAt }
    } else session.value = empty()
  }
  async function restore() {
    if (pending) return pending
    const started = generation
    pending = (async () => {
      try {
        const result = await api.session()
        if (started !== generation) return
        const wasAuthenticated = authenticated.value
        accept(result); unavailable.value = false
        if (wasAuthenticated && !authenticated.value) notice.value = '登录状态已失效，请重新登录。'
      } catch (e) {
        if (started !== generation) return
        if (e instanceof ApiError && e.status === 401) invalidate()
        else { unavailable.value = true; notice.value = errorMessage(e) }
      } finally { ready.value = true; pending = null }
    })()
    return pending
  }
  async function login(username: string, password: string,remember=false,code='' ) {
    if (busy.value) return
    busy.value = true; notice.value = ''; generation++
    try {
      await api.csrf()
      await api.login(username, password,remember,code)
      accept(await api.session())
      if (!authenticated.value) throw new ApiError(401, 'AUTHENTICATION_FAILED')
      unavailable.value = false
    } catch (e) { session.value = empty(); notice.value = errorMessage(e, true); throw e }
    finally { busy.value = false; ready.value = true }
  }
  async function logout() {
    if (busy.value) return
    busy.value = true; notice.value = ''
    try {
      await api.logout(); invalidate('已退出登录。')
    } catch (e) {
      if (e instanceof ApiError && e.status === 401) invalidate()
      else { notice.value = '退出未获服务器确认。' + errorMessage(e); throw e }
    } finally { busy.value = false }
  }
  return { session, ready, busy, notice, unavailable, authenticated, restore, login, logout }
})
