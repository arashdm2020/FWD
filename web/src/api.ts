import type { Locale } from './i18n'

export type Profile = { id: string; username: string; displayName: string; locale: Locale }
export type Meta = { environment: 'sandbox'; brand: string; fixtureAuth: boolean }

export class ApiError extends Error {
  constructor(readonly status: number, readonly code: string) { super('HTTP ' + status) }
}

export async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch('/v1/' + path, { ...init, credentials: 'same-origin' })
  if (!response.ok) {
    const payload = await response.json().catch(() => null) as { error?: { code?: string } } | null
    throw new ApiError(response.status, payload?.error?.code ?? 'unavailable')
  }
  return response.status === 204 ? undefined as T : response.json()
}
