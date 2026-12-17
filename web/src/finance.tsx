import { useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react'
import { Link, useNavigate, useParams } from 'react-router'
import { useTranslation } from 'react-i18next'
import { ApiError, request } from './api'

type Balance = { currency: 'USD' | 'EUR'; available: string; reserved: string }
type Party = { id: string; username: string; displayName: string }
type Terms = {
  recipient: Party
  currency: 'USD' | 'EUR'
  tier: 'standard' | 'vip'
  principal: string
  fee: string
  total: string
  net: string
  policyVersion: number
}
type Quote = Terms & { id: string; expiresAt: string }
type Receipt = Terms & { reference: string; sender: Party; occurredAt: string }
type Pending = { quote: Quote; key: string }

type Remote<T> =
  | { kind: 'loading' }
  | { kind: 'error'; status?: number }
  | { kind: 'ready'; data: T }

export function useRemote<T>(path: string) {
  const [loaded, setLoaded] = useState<{ path: string; result: Remote<T> }>()
  const [retry, setRetry] = useState(0)
  useEffect(() => {
    const controller = new AbortController()
    request<T>(path, { signal: controller.signal }).then(
      (data) => { if (!controller.signal.aborted) setLoaded({ path, result: { kind: 'ready', data } }) },
      (error: unknown) => {
        if (!controller.signal.aborted) setLoaded({ path, result: { kind: 'error', status: error instanceof ApiError ? error.status : undefined } })
      },
    )
    return () => controller.abort()
  }, [path, retry])
  const result: Remote<T> = loaded?.path === path ? loaded.result : { kind: 'loading' }
  return { result, retry: () => { setLoaded(undefined); setRetry((value) => value + 1) } }
}

export function RemoteContent<T>({ remote, children }: { remote: ReturnType<typeof useRemote<T>>; children: (data: T) => ReactNode }) {
  const { t } = useTranslation()
  if (remote.result.kind === 'loading') return <p role="status">{t('loading')}</p>
  if (remote.result.kind === 'error') {
    return <div className="panel"><p role="alert">{t(remote.result.status === 404 ? 'receiptMissing' : 'error')}</p>
      {remote.result.status !== 404 && <button className="text-button" onClick={remote.retry}>{t('retry')}</button>}
    </div>
  }
  return children(remote.result.data)
}

export function Ltr({ children }: { children: ReactNode }) {
  return <bdi dir="ltr" className="numeric">{children}</bdi>
}

export function Wallet() {
  const { t } = useTranslation()
  const [hidden, setHidden] = useState(true)
  const remote = useRemote<Balance[]>('wallet')
  return <section aria-labelledby="balances">
    <div className="section-heading"><h2 id="balances">{t('balances')}</h2>
      <button className="text-button" aria-pressed={!hidden} onClick={() => setHidden(!hidden)}>{t(hidden ? 'show' : 'hide')}</button>
    </div>
    <RemoteContent remote={remote}>{(balances) => balances.length ? <div className="balance-grid">
      {balances.map(({ currency, available, reserved }) => <article className="balance" key={currency}>
        <div className="section-heading"><h3>{t(currency === 'USD' ? 'usd' : 'eur')}</h3><Ltr>{currency}</Ltr></div>
        <dl><div><dt>{t('available')}</dt><dd className="money">{hidden ? t('masked') : <Ltr>{available}</Ltr>}</dd></div>
          <div><dt>{t('reserved')}</dt><dd>{hidden ? t('masked') : <Ltr>{reserved}</Ltr>}</dd></div></dl>
      </article>)}
    </div> : <p role="status">{t('empty')}</p>}</RemoteContent>
  </section>
}

function ActivityList({ actor, search = '', recent = false }: { actor: string; search?: string; recent?: boolean }) {
  const { t } = useTranslation()
  const remote = useRemote<Receipt[]>('activity?reference=' + encodeURIComponent(search))
  return <RemoteContent remote={remote}>{(items) => items.length ? <ul className="record-list">
    {(recent ? items.slice(0, 3) : items).map((item) => <li key={item.reference}>
      <Link className="record record-link" to={'/activity/' + item.reference}>
        <div className="section-heading"><strong>{t(item.sender.id === actor ? 'outgoing' : 'incoming')}</strong>
          <Ltr>{item.sender.id === actor ? item.total : item.net} {item.currency}</Ltr></div>
        <p><Ltr>{item.reference}</Ltr></p>
      </Link>
    </li>)}
  </ul> : <p className="panel" role="status">{t('empty')}</p>}</RemoteContent>
}

export function RecentActivity({ actor }: { actor: string }) {
  return <ActivityList actor={actor} recent />
}

export function Activity({ actor }: { actor: string }) {
  const { t } = useTranslation()
  const [search, setSearch] = useState('')
  const [filter, setFilter] = useState('')
  return <>
    <div className="page-heading"><h1>{t('activity')}</h1><p>{t('sandboxLedger')}</p></div>
    <form className="finance-form search" onSubmit={(event) => { event.preventDefault(); setFilter(search.trim()) }}>
      <label>{t('search')}<input dir="ltr" type="search" value={search} maxLength={24} onChange={(event) => {
        setSearch(event.target.value)
        if (!event.target.value) setFilter('')
      }} /></label>
      <button className="secondary" type="submit">{t('search')}</button>
    </form>
    <ActivityList actor={actor} search={filter} />
  </>
}

function PartyDetails({ party }: { party: Party }) {
  return <span className="party"><bdi>{party.displayName}</bdi><Ltr>@{party.username}</Ltr><Ltr>{party.id}</Ltr></span>
}

function TransferTerms({ terms }: { terms: Terms }) {
  const { t } = useTranslation()
  return <>
    <div><dt>{t('recipient')}</dt><dd><PartyDetails party={terms.recipient} /></dd></div>
    <div><dt>{t('amount')}</dt><dd><Ltr>{terms.principal} {terms.currency}</Ltr></dd></div>
    <div><dt>{t('fee')}</dt><dd><Ltr>{terms.fee} {terms.currency}</Ltr></dd></div>
    <div><dt>{t('gross')}</dt><dd><Ltr>{terms.total} {terms.currency}</Ltr></dd></div>
    <div><dt>{t('net')}</dt><dd><Ltr>{terms.net} {terms.currency}</Ltr></dd></div>
    <div><dt>{t('tier')}</dt><dd>{t(terms.tier)}</dd></div>
    <div><dt>{t('policyVersion')}</dt><dd><Ltr>{terms.policyVersion}</Ltr></dd></div>
  </>
}

export function TransferReceipt() {
  const { t } = useTranslation()
  const { ref } = useParams()
  const remote = useRemote<Receipt>('receipt?reference=' + encodeURIComponent(ref ?? ''))
  return <>
    <div className="page-heading"><h1>{t('receiptReal')}</h1><p>{t('sandboxLedger')}</p></div>
    <RemoteContent remote={remote}>{(receipt) => <article className="panel">
      <h2>{t('completedTransfer')}</h2>
      <dl className="details">
        <div><dt>{t('reference')}</dt><dd><Ltr>{receipt.reference}</Ltr></dd></div>
        <div><dt>{t('sender')}</dt><dd><PartyDetails party={receipt.sender} /></dd></div>
        <TransferTerms terms={receipt} />
        <div><dt>{t('date')}</dt><dd><Ltr>{receipt.occurredAt}</Ltr></dd></div>
      </dl>
      <Link to="/activity">{t('activity')}</Link>
    </article>}</RemoteContent>
  </>
}

function previousConfirmation(key: string): Pending | null {
  try {
    return JSON.parse(sessionStorage.getItem(key) ?? 'null') as Pending | null
  } catch {
    return null
  }
}

export function Send({ actor }: { actor: string }) {
  const { t } = useTranslation()
  const navigate = useNavigate()
  const storageKey = 'fwd.confirm.' + actor
  const [pending, setPending] = useState(() => previousConfirmation(storageKey))
  const [quote, setQuote] = useState<Quote | null>(() => previousConfirmation(storageKey)?.quote ?? null)
  const [recipientText, setRecipientText] = useState('')
  const [recipient, setRecipient] = useState<Party | null>(() => previousConfirmation(storageKey)?.quote.recipient ?? null)
  const [currency, setCurrency] = useState<'USD' | 'EUR'>(() => previousConfirmation(storageKey)?.quote.currency ?? 'USD')
  const [amount, setAmount] = useState(() => previousConfirmation(storageKey)?.quote.principal ?? '')
  const [busy, setBusy] = useState(false)
  const active = useRef(false)
  const [error, setError] = useState('')
  const [used, setUsed] = useState(false)

  async function step(action: () => Promise<void>) {
    if (active.current) return
    active.current = true
    setBusy(true)
    setError('')
    try { await action() } finally { active.current = false; setBusy(false) }
  }

  function resolve(event: FormEvent) {
    event.preventDefault()
    void step(async () => {
      try {
        setRecipient(await request<Party>('recipients/resolve?recipient=' + encodeURIComponent(recipientText)))
      } catch (failure) {
        setError(failure instanceof ApiError && failure.status === 404 ? 'recipientMissing'
          : failure instanceof ApiError && failure.status === 422 ? 'invalidTransfer' : 'error')
      }
    })
  }

  function preview(event: FormEvent) {
    event.preventDefault()
    if (!recipient) return
    void step(async () => {
      try {
        setQuote(await request<Quote>('transfers/preview', {
          method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ recipientId: recipient.id, currency, amount }),
        }))
      } catch (failure) {
        setError(failure instanceof ApiError && failure.status === 422 ? 'invalidTransfer' : 'error')
      }
    })
  }

  function confirm() {
    if (!quote || active.current) return
    void step(async () => {
      const attempt = pending ?? { quote, key: crypto.randomUUID() }
      sessionStorage.setItem(storageKey, JSON.stringify(attempt))
      setPending(attempt)
      try {
        const receipt = await request<Receipt>('transfers/confirm', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'Idempotency-Key': attempt.key },
          body: JSON.stringify({ previewId: attempt.quote.id }),
        })
        sessionStorage.removeItem(storageKey)
        navigate('/activity/' + receipt.reference, { replace: true })
      } catch (failure) {
        if (!(failure instanceof ApiError) || failure.status >= 500 || failure.status === 401) {
          setError('uncertain')
          return
        }
        sessionStorage.removeItem(storageKey)
        setPending(null)
        if (failure.code === 'stale_preview') {
          setQuote(null)
          setError('stalePreview')
        } else if (['preview_consumed', 'idempotency_conflict'].includes(failure.code)) {
          setQuote(null)
          setUsed(true)
          setError('transferUnavailable')
        } else {
          setError(failure.code === 'insufficient_funds' ? 'insufficientFunds' : 'invalidTransfer')
        }
      }
    })
  }

  return <>
    <div className="page-heading"><h1>{t('walletTransfer')}</h1><p>{t('sandboxLedger')}</p></div>
    {error && <p className="notice" role="alert">{t(error)}</p>}
    {used ? <Link to="/activity">{t('activity')}</Link> : quote ? <article className="panel">
      <h2>{t('reviewTransfer')}</h2>
      <dl className="details"><TransferTerms terms={quote} />
        <div><dt>{t('quoteExpiry')}</dt><dd><Ltr>{quote.expiresAt}</Ltr></dd></div>
      </dl>
      <div className="entry-actions">
        <button className="primary" disabled={busy} onClick={confirm}>{t(busy ? 'loading' : pending ? 'retryConfirm' : 'confirmTransfer')}</button>
        {!pending && <button className="secondary" disabled={busy} onClick={() => setQuote(null)}>{t('edit')}</button>}
      </div>
    </article> : !recipient ? <form className="panel finance-form" onSubmit={resolve}>
      <label>{t('recipientHint')}<input dir="ltr" value={recipientText} onChange={(event) => setRecipientText(event.target.value)} required maxLength={37} autoComplete="off" /></label>
      <button className="primary" disabled={busy}>{t(busy ? 'loading' : 'findRecipient')}</button>
    </form> : <form className="panel finance-form" onSubmit={preview}>
      <div><h2>{t('recipient')}</h2><PartyDetails party={recipient} /></div>
      <button type="button" className="text-button" disabled={busy} onClick={() => setRecipient(null)}>{t('findRecipient')}</button>
      <label>{t('currency')}<select dir="ltr" value={currency} onChange={(event) => setCurrency(event.target.value === 'EUR' ? 'EUR' : 'USD')}>
        <option>USD</option><option>EUR</option>
      </select></label>
      <label>{t('amount')}<input dir="ltr" inputMode="decimal" maxLength={20} value={amount} onChange={(event) => setAmount(event.target.value)} required /></label>
      <button className="primary" disabled={busy}>{t(busy ? 'loading' : 'reviewTransfer')}</button>
    </form>}
  </>
}
