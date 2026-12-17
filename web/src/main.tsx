import { useCallback, useEffect, useState, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { BrowserRouter, Link, Navigate, NavLink, Route, Routes, useLocation, useNavigate, useParams } from 'react-router'
import { useTranslation } from 'react-i18next'
import { ApiError, request, type Meta, type Profile } from './api'
import { activity, balances, vouchers } from './fixtures'
import { telegramHost, useHost } from './host'
import { selectLocale, storedLocale, translationsReady, type Locale } from './i18n'
import './styles.css'

const navigation = [
  { path: '/', label: 'home', icon: '⌂' },
  { path: '/vouchers', label: 'vouchers', icon: '◇' },
  { path: '/activity', label: 'activity', icon: '≡' },
  { path: '/profile', label: 'profile', icon: '◎' },
] as const

function Ltr({ children }: { children: ReactNode }) {
  return <bdi dir="ltr" className="numeric">{children}</bdi>
}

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
    navigate(location.pathname.startsWith('/activity/') ? '/activity' : '/')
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
      if (profile && !localStorage.getItem('fwd.locale')) await i18n.changeLanguage(profile.locale)
      if (!signal?.aborted) setState({ status: 'ready', meta, profile })
    } catch {
      if (!signal?.aborted) setState({ status: 'error' })
    }
  }, [i18n])

  useEffect(() => {
    const controller = new AbortController()
    void load(controller.signal)
    return () => controller.abort()
  }, [load])

  async function signIn(channel: 'web' | 'telegram') {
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
      navigate('/', { replace: true })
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
            </div> : <p className="notice">{t('fixturesOff')}</p>}
          </section>}
          {profile && <Routes>
            <Route index element={<Home />} />
            <Route path="vouchers" element={<><PageHeading title={t('vouchers')} /><VoucherList detailed /></>} />
            <Route path="activity" element={<Activity />} />
            <Route path="activity/:ref" element={<Receipt />} />
            <Route path="profile" element={<ProfilePage profile={profile} signOut={signOut} busy={busy} />} />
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

function PageHeading({ title }: { title: string }) {
  const { t } = useTranslation()
  return <div className="page-heading"><h1>{title}</h1><p>{t('synthetic')}</p></div>
}

function Home() {
  const { t } = useTranslation()
  const [hidden, setHidden] = useState(true)
  return <>
    <PageHeading title={t('home')} />
    <section aria-labelledby="balances">
      <div className="section-heading"><h2 id="balances">{t('balances')}</h2>
        <button className="text-button" aria-pressed={!hidden} onClick={() => setHidden(!hidden)}>{t(hidden ? 'show' : 'hide')}</button>
      </div>
      <div className="balance-grid">
        {balances.map(({ currency, title, available, reserved }) => <article className="balance" key={currency}>
          <div className="section-heading"><h3>{t(title)}</h3><Ltr>{currency}</Ltr></div>
          <dl><div><dt>{t('available')}</dt><dd className="money">{hidden ? t('masked') : <Ltr>{available}</Ltr>}</dd></div>
            <div><dt>{t('reserved')}</dt><dd>{hidden ? t('masked') : <Ltr>{reserved}</Ltr>}</dd></div></dl>
        </article>)}
      </div>
    </section>
    <section className="panel" aria-labelledby="actions">
      <h2 id="actions">{t('actions')}</h2>
      <div className="quick-actions">{(['send', 'receive', 'issue', 'redeem'] as const).map((action) =>
        <button key={action} disabled aria-describedby="unavailable">{t(action)}</button>)}</div>
      <p id="unavailable" className="notice">{t('unavailable')}</p>
    </section>
    <div className="lists-grid">
      <section><div className="section-heading"><h2>{t('recentVouchers')}</h2><Link to="/vouchers">{t('viewAll')}</Link></div><VoucherList /></section>
      <section><div className="section-heading"><h2>{t('recentActivity')}</h2><Link to="/activity">{t('viewAll')}</Link></div><ActivityList entries={activity} /></section>
    </div>
  </>
}

function VoucherList({ detailed = false }: { detailed?: boolean }) {
  const { t } = useTranslation()
  return <ul className="record-list">
    {vouchers.map((voucher) => <li key={voucher.code} className="record">
      <div className="section-heading"><strong><Ltr>{voucher.amount}</Ltr></strong><span className="status">{t('active')}</span></div>
      <p><Ltr>{voucher.code}</Ltr></p>
      <p>{t('expiry')} <Ltr>{voucher.expiry}</Ltr></p>
      {detailed && <p>{t('owned')} · {t('unlocked')}</p>}
    </li>)}
  </ul>
}

function ActivityList({ entries }: { entries: readonly (typeof activity)[number][] }) {
  const { t } = useTranslation()
  if (!entries.length) return <p className="panel" role="status">{t('empty')}</p>
  return <ul className="record-list">{entries.map((record) => <li key={record.ref}>
    <Link className="record record-link" to={'/activity/' + record.ref}>
      <div className="section-heading"><strong>{t(record.title)}</strong><Ltr>{record.amount}</Ltr></div>
      <p><Ltr>{record.ref}</Ltr></p>
      <p>{t('completed')}</p>
    </Link>
  </li>)}</ul>
}

function Activity() {
  const { t } = useTranslation()
  const [search, setSearch] = useState('')
  return <>
    <PageHeading title={t('activity')} />
    <label className="search">{t('search')}<input dir="ltr" type="search" value={search} onChange={(e) => setSearch(e.target.value)} /></label>
    <ActivityList entries={activity.filter((row) => row.ref.includes(search.trim().toUpperCase()))} />
  </>
}

function Receipt() {
  const { t } = useTranslation()
  const { ref } = useParams()
  const receipt = activity.find((entry) => entry.ref === ref)
  if (!receipt) return <><PageHeading title={t('unknownRoute')} /><Link to="/activity">{t('activity')}</Link></>
  return <>
    <PageHeading title={t('receipt')} />
    <article className="panel">
      <h2>{t(receipt.title)}</h2>
      <dl className="details">
        <div><dt>{t('reference')}</dt><dd><Ltr>{receipt.ref}</Ltr></dd></div>
        <div><dt>{t('amount')}</dt><dd><Ltr>{receipt.amount}</Ltr></dd></div>
        <div><dt>{t('fee')}</dt><dd><Ltr>{receipt.fee}</Ltr></dd></div>
        <div><dt>{t('date')}</dt><dd><Ltr>{receipt.date}</Ltr></dd></div>
        <div><dt>{t('state')}</dt><dd>{t('completed')}</dd></div>
      </dl>
      <Link to="/activity">{t('activity')}</Link>
    </article>
  </>
}

function ProfilePage({ profile, signOut, busy }: { profile: Profile; signOut: () => Promise<void>; busy: boolean }) {
  const { t, i18n } = useTranslation()
  return <>
    <PageHeading title={t('profile')} />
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
