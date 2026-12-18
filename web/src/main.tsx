import { SandboxCrypto } from './sandboxCrypto'
import { SandboxPayout, SandboxPayoutOperations } from './sandboxPayout'
import { ManualTreasury } from './manualTreasury'
import { useCallback, useEffect, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { BrowserRouter, Link, Navigate, NavLink, Route, Routes, useLocation, useNavigate } from 'react-router'
import { useTranslation } from 'react-i18next'
import i18nInstance from 'i18next'
import { ApiError, request, type Meta, type Profile } from './api'
import { CheckoutPage, MerchantPage, ProfileExtras } from './merchant'
import { RecentVouchers, VoucherPage, VoucherReceipt } from './vouchers'
import { Activity, Ltr, RecentActivity, Send, TransferReceipt, Wallet } from './finance'
import { telegramHost, useHost } from './host'
import { selectLocale, storedLocale, translationsReady, type Locale } from './i18n'
import './styles.css'

const navigation = [
  { path: '/', label: 'home', icon: '⌂' },
  { path: '/vouchers', label: 'vouchers', icon: '◇' },
  { path: '/activity', label: 'activity', icon: '≡' },
  { path: '/profile', label: 'profile', icon: '◎' },
] as const

type PageState =
  | { status: 'loading' | 'error' }
  | { status: 'ready'; meta: Meta; profile: Profile | null }

function App() {
  const { t, i18n } = useTranslation()
  const [state, setState] = useState<PageState>({ status: 'loading' })
  const [simulated, setSimulated] = useState(sessionStorage.getItem('fwd.host') === 'simulated')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState(false)
  const navigate = useNavigate()
  const location = useLocation()
  const backToParent = useCallback(() => {
    navigate(location.pathname.startsWith('/activity/') ? '/activity' : location.pathname.startsWith('/vouchers/') ? '/vouchers' : '/')
  }, [location.pathname, navigate])
  const back = state.status === 'ready' && state.profile && location.pathname !== '/' ? backToParent : undefined
  useHost(simulated, back)

  const load = useCallback(async (signal?: AbortSignal) => {
    setState({ status: 'loading' })
    try {
      const [meta, profile] = await Promise.all([
        request<Meta>('meta', { signal }),
        request<Profile>('me', { signal }).catch((err: unknown) => {
          if (err instanceof ApiError && err.status === 401) return null
          throw err
        }),
      ])
      if (signal?.aborted) return
      if (profile && !localStorage.getItem('fwd.locale')) await i18nInstance.changeLanguage(profile.locale)
      if (!signal?.aborted) setState({ status: 'ready', meta, profile })
    } catch {
      if (!signal?.aborted) setState({ status: 'error' })
    }
  }, [])

  useEffect(() => {
    const controller = new AbortController()
    void load(controller.signal)
    return () => controller.abort()
  }, [load])

  async function signIn(channel: 'web' | 'telegram' | 'recipient' | 'merchant' | 'observer') {
    if (state.status !== 'ready') return
    setBusy(true)
    setError(false)
    try {
      await request('sandbox/sign-in/' + channel, { method: 'POST' })
      const profile = await request<Profile>('me')
      const mock = channel === 'telegram' && !telegramHost
      if (mock) sessionStorage.setItem('fwd.host', 'simulated')
      else sessionStorage.removeItem('fwd.host')
      setSimulated(mock)
      setState({ status: 'ready', meta: state.meta, profile })
      navigate(channel === 'merchant' || channel === 'observer' ? '/merchant' : location.pathname.startsWith('/checkout/') ? location.pathname : '/', { replace: true })
    } catch {
      setError(true)
    } finally {
      setBusy(false)
    }
  }

  async function signOut() {
    if (state.status !== 'ready') return
    setBusy(true)
    setError(false)
    try {
      await request('session/logout', { method: 'POST' })
      sessionStorage.removeItem('fwd.host')
      setSimulated(false)
      setState({ status: 'ready', meta: state.meta, profile: null })
      navigate('/', { replace: true })
    } catch {
      setError(true)
    } finally {
      setBusy(false)
    }
  }

  async function changeLocale(locale: Locale) {
    await selectLocale(locale)
  }

  const profile = state.status === 'ready' ? state.profile : null
  return (
    <div className="shell">
      <header className="masthead">
        <Link className="brand" to="/" aria-label="FWD"><span aria-hidden="true">↗</span> FWD</Link>
        <div className="header-tools">
          <span className="sandbox">{t('sandbox')}</span>
          <label className="sr-only" htmlFor="language">{t('language')}</label>
          <select id="language" value={i18n.language} onChange={(e) => void changeLocale(e.target.value as Locale)}>
            <option value="en" lang="en">English</option>
            <option value="fa" lang="fa">فارسی</option>
          </select>
        </div>
      </header>
      {simulated && <div className="host-strip">
        <span>{t('simulated')}</span>
        {back && <button onClick={back}>{t('hostBack')}</button>}
      </div>}
      <div className={profile ? 'layout signed-in' : 'layout'}>
        <main id="main">
          {error && <p className="notice" role="alert">{t('error')}</p>}
          {state.status === 'loading' && <p role="status">{t('loading')}</p>}
          {state.status === 'error' && <div role="alert" className="panel">
            <p>{t('error')}</p><button className="secondary" onClick={() => void load()}>{t('retry')}</button>
          </div>}
          {state.status === 'ready' && !profile && <section className="entry panel">
            <p className="eyebrow">{t('signIn')}</p>
            <h1>{t('start')}</h1>
            <p>{t('intro')}</p>
            {state.meta.fixtureAuth ? <div className="entry-actions">
              <button className="primary" disabled={busy} onClick={() => void signIn(telegramHost ? 'telegram' : 'web')}>
                {busy ? t('loading') : t(telegramHost ? 'signIn' : 'web')}
              </button>
              {!telegramHost && <button className="secondary" disabled={busy} onClick={() => void signIn('telegram')}>{t('telegram')}</button>}
              <button className="secondary" disabled={busy} onClick={() => void signIn('recipient')}>{t('recipientDemo')}</button>
              <button className="secondary" disabled={busy} onClick={() => void signIn('merchant')}>{t('merchantSignIn')}</button>
              <button className="secondary" disabled={busy} onClick={() => void signIn('observer')}>{t('merchantReviewerSignIn')}</button>
            </div> : <p className="notice">{t('fixturesOff')}</p>}
          </section>}
          {profile && <Routes>
            <Route index element={<Home actor={profile.id} />} />
            <Route path="vouchers" element={<VoucherPage key={profile.id} actor={profile.id} />} />
            <Route path="vouchers/receipt/:ref" element={<VoucherReceipt />} />
            <Route path="activity" element={<Activity actor={profile.id} />} />
            <Route path="activity/:ref" element={<TransferReceipt />} />
            <Route path="checkout/:order" element={<CheckoutPage />} />
            <Route path="withdrawals" element={<SandboxPayout />} />
            <Route path="deposits" element={<><ManualTreasury /><SandboxCrypto /></>} />
            <Route path="treasury-operations" element={<><ManualTreasury operator /><SandboxPayoutOperations /></>} />
            <Route path="merchant" element={<MerchantPage />} />
            <Route path="send" element={<Send key={profile.id} actor={profile.id} />} />
            <Route path="profile" element={<><ProfilePage profile={profile} signOut={signOut} busy={busy} /><ProfileExtras /></>} />
            <Route path="*" element={<Navigate to="/" replace />} />
          </Routes>}
        </main>
        {profile && <nav aria-label={t('mainNav')}>
          {navigation.map(({ path, label, icon }) => <NavLink key={path} to={path} end={path === '/'}>
            <span className="nav-icon" aria-hidden="true">{icon}</span><span>{t(label)}</span>
          </NavLink>)}
        </nav>}
      </div>
    </div>
  )
}

function Home({ actor }: { actor: string }) {
  const { t } = useTranslation()
  return <>
    <div className="page-heading"><h1>{t('home')}</h1><p>{t('sandboxLedger')}</p></div>
    <Wallet />
    <Link className="secondary action-link" to="/withdrawals">{t('sandboxWithdrawal')}</Link>
    <Link className="secondary action-link" to="/deposits">{t('manualDeposit')}</Link>
    <section className="panel" aria-labelledby="actions">
      <h2 id="actions">{t('actions')}</h2>
      <div className="quick-actions"><Link className="primary action-link" to="/send">{t('send')}</Link>
        <Link className="secondary action-link" to="/vouchers">{t('vouchers')}</Link></div>
    </section>
    <div className="lists-grid">
      <section><div className="section-heading"><h2>{t('recentVouchers')}</h2><Link to="/vouchers">{t('viewAll')}</Link></div><RecentVouchers /></section>
      <section><div className="section-heading"><h2>{t('recentActivity')}</h2><Link to="/activity">{t('viewAll')}</Link></div><RecentActivity actor={actor} /></section>
    </div>
  </>
}

function ProfilePage({ profile, signOut, busy }: { profile: Profile; signOut: () => Promise<void>; busy: boolean }) {
  const { t, i18n } = useTranslation()
  return <>
    <div className="page-heading"><h1>{t('profile')}</h1><p>{t('sandboxLedger')}</p></div>
    <article className="panel">
      <dl className="details">
        <div><dt>{t('displayName')}</dt><dd><bdi>{profile.displayName}</bdi></dd></div>
        <div><dt>{t('username')}</dt><dd><Ltr>@{profile.username}</Ltr></dd></div>
        <div><dt>{t('accountId')}</dt><dd><Ltr>{profile.id}</Ltr></dd></div>
        <div><dt>{t('environment')}</dt><dd>{t('sandbox')}</dd></div>
        <div><dt>{t('language')}</dt><dd><select aria-label={t('language')} value={i18n.language} onChange={(e) => void selectLocale(e.target.value as Locale)}>
          <option value="en" lang="en">English</option><option value="fa" lang="fa">فارسی</option>
        </select></dd></div>
      </dl>
      <p>{t('linked')}</p>
      <button className="secondary" disabled={busy} onClick={() => void signOut()}>{t(busy ? 'loading' : 'signOut')}</button>
    </article>
  </>
}

void translationsReady.then(() => {
  if (storedLocale !== 'fa' && storedLocale !== 'en') localStorage.removeItem('fwd.locale')
  createRoot(document.getElementById('root')!).render(<BrowserRouter><App /></BrowserRouter>)
})
