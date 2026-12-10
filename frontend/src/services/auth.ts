import http from './http'

export interface SessionView {
  authenticated: boolean
  userId: number | null
  displayName: string | null
  roleCode: string | null
  csrfToken: string | null
  expiresAt: string | null
}

export interface LoginRequest {
  username: string
  password: string
}

export async function initializeCsrf(): Promise<void> {
  await http.get('/auth/csrf')
}

export async function fetchSession(): Promise<SessionView> {
  const response = await http.get<SessionView>('/auth/session')
  return response.data
}

export async function login(request: LoginRequest): Promise<void> {
  await http.post('/auth/login', request)
}

export async function logout(): Promise<void> {
  await http.post('/auth/logout')
}
