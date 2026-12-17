import { useEffect } from 'react'

type EventName = 'themeChanged' | 'viewportChanged' | 'safeAreaChanged' | 'contentSafeAreaChanged'
type Insets = { top?: number; right?: number; bottom?: number; left?: number }
type TelegramApp = {
  ready?: () => void
  colorScheme?: 'light' | 'dark'
  viewportStableHeight?: number
  safeAreaInset?: Insets
  contentSafeAreaInset?: Insets
  onEvent?: (event: EventName, callback: () => void) => void
  offEvent?: (event: EventName, callback: () => void) => void
  BackButton?: {
    show: () => void
    hide: () => void
    onClick: (callback: () => void) => void
    offClick: (callback: () => void) => void
  }
}

declare global {
  interface Window { Telegram?: { WebApp?: TelegramApp } }
}

export const telegramHost = window.Telegram?.WebApp

export function useHost(simulated: boolean, back?: () => void) {
  useEffect(() => {
    const root = document.documentElement
    if (!telegramHost && !simulated) return
    const events: EventName[] = ['themeChanged', 'viewportChanged', 'safeAreaChanged', 'contentSafeAreaChanged']
    const edges = ['top', 'right', 'bottom', 'left'] as const
    function sync() {
      root.dataset.hostTheme = telegramHost?.colorScheme ?? 'dark'
      const height = telegramHost?.viewportStableHeight
      if (height && Number.isFinite(height)) root.style.setProperty('--host-height', height + 'px')
      for (const edge of edges) {
        const screen = telegramHost?.safeAreaInset?.[edge] ?? 0
        const content = telegramHost?.contentSafeAreaInset?.[edge] ?? 0
        const mock = simulated && edge === 'bottom' ? 24 : simulated && edge === 'top' ? 12 : 0
        root.style.setProperty('--host-' + edge, Math.max(0, screen + content, mock) + 'px')
      }
    }
    telegramHost?.ready?.()
    sync()
    events.forEach((event) => telegramHost?.onEvent?.(event, sync))
    return () => {
      events.forEach((event) => telegramHost?.offEvent?.(event, sync))
      edges.forEach((edge) => root.style.removeProperty('--host-' + edge))
      root.style.removeProperty('--host-height')
      delete root.dataset.hostTheme
    }
  }, [simulated])

  useEffect(() => {
    const button = telegramHost?.BackButton
    if (!button || !back) return
    button.onClick(back)
    button.show()
    return () => {
      button.offClick(back)
      button.hide()
    }
  }, [back])
}
