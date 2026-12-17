import { useEffect, useRef, useState, type FormEvent } from 'react'
import { Link, useParams } from 'react-router'
import { useTranslation } from 'react-i18next'
import { ApiError, request } from './api'
import { Ltr, RemoteContent, useRemote } from './finance'

type Voucher = {
  id: string; amount: string; currency: string; kind: string; state: string
  masked: string; expiresAt: string; depth: number; transfers: number
  locked: boolean; restricted: boolean; offered: boolean; refundPending: boolean
}
type Party = { id: string; username: string; displayName: string }
type Inbox = {
  id: string; voucherId?: string; category: string; status: string; direction: string
  party?: Party; deadline?: string; net?: string; currency?: string
}
type Quote = {
  id: string; recipient: Party; currency: string; value: string; fee: string; savings: string
  walletDebit: string; net: string; source: 'code' | 'wallet'; walletAvailable: boolean
  voucherExpiry: string; expiresAt: string; claimId?: string
}
type Result = {
  reference: string; voucherId: string; relatedId?: string; children?: string[]
  status: string; fee?: string; net?: string; savings?: string; source?: string
}
type History = Result & { action: string; at: string }
type Notice = { voucherId: string; kind: string; dueAt: string }
type VIP = {
  tier: string
  grants: { source: string; startsAt: string; endsAt: string; revokedAt?: string }[]
  plans: { months: number; enabled: boolean; sandboxPriceUsd?: string }[]
}
type Command = { action: string; voucherId?: string; relatedId?: string; currency?: string; amount?: string; kind?: string; days?: number; weights?: number[]; code?: string }

const labels: Record<string, string> = {
  active: 'active', split: 'splitVoucher', transferred: 'transferred', redeemed: 'redeemed',
  cancelled: 'cancelled', expired: 'expired', unclaimed: 'unclaimed', refunded: 'refunded',
  offered: 'offered', open: 'offered', accepted: 'accepted', declined: 'declined',
  pending: 'pendingOwner', pending_owner: 'pendingOwner', authorized: 'authorized', closed: 'closed',
  pending_review: 'pendingReview', frozen: 'freezeVoucher', unfrozen: 'unfreezeVoucher',
  issue: 'issue', claim: 'claimVoucher', send: 'send', offer: 'offerVoucher', accept: 'acceptOffer',
  decline: 'declineOffer', cancel: 'cancelVoucher', cancel_offer: 'cancelOffer',
  decline_claim: 'declineClaim', redeem: 'redeem', freeze: 'freezeVoucher', unfreeze: 'unfreezeVoucher',
  refund: 'requestRefund', expires_72h: 'expires72', expires_24h: 'expires24',
  refund_48h: 'refund48', refund_6h: 'refund6',
}
const errors: Record<string, string> = {
  stale_preview: 'stalePreview', insufficient_funds: 'insufficientFunds',
  voucher_disposed: 'voucherAlreadyUsed', voucher_window_closed: 'voucherWindow',
  voucher_restricted: 'voucherRestricted', voucher_step_up_required: 'stepUp',
  voucher_rate_limited: 'voucherRate', voucher_limit: 'voucherLimit', invalid_voucher: 'invalidVoucher',
  idempotency_conflict: 'voucherConflict', not_found: 'voucherUnavailable',
}
function post<T>(path: string, input: object, key?: string) {
  return request<T>('vouchers/' + path, {
    method: 'POST',
    headers: key ? { 'Content-Type': 'application/json', 'Idempotency-Key': key } : { 'Content-Type': 'application/json' },
    body: JSON.stringify(input),
  })
}

function VoucherSummary({ voucher }: { voucher: Voucher }) {
  const { t } = useTranslation()
  return <>
    <div className="section-heading"><strong><Ltr>{voucher.amount} {voucher.currency}</Ltr></strong>
      <span className="status">{t(labels[voucher.state] ?? voucher.state)}</span></div>
    <p><Ltr>{voucher.masked}</Ltr> · {t(voucher.kind)}</p>
    <p>{t('expiry')} <Ltr>{voucher.expiresAt}</Ltr></p>
    {(voucher.locked || voucher.restricted || voucher.offered) && <p>
      {voucher.locked && t('ownerLocked') + ' · '}
      {voucher.restricted && t('voucherRestricted') + ' · '}
      {voucher.offered && t('offered')}
    </p>}
  </>
}

export function RecentVouchers() {
  const { t } = useTranslation()
  const remote = useRemote<Voucher[]>('vouchers')
  return <RemoteContent remote={remote}>{(items) => items.length === 0 ? <p>{t('empty')}</p>
    : <ul className="record-list">{items.slice(0, 3).map((v) => <li className="record" key={v.id}><VoucherSummary voucher={v} /></li>)}</ul>
  }</RemoteContent>
}

export function VIPPanel() {
  const { t } = useTranslation()
  const remote = useRemote<VIP>('vip')
  return <section className="panel"><h2>{t('vipMembership')}</h2>
    <RemoteContent remote={remote}>{(status) => <>
      <p>{t('tier')} · {t(status.tier)}</p>
      <ul>{status.grants.map((grant) => <li key={grant.source + grant.startsAt + grant.endsAt}>
        {t('vipSource_' + grant.source)} · {t('expiry')} <Ltr>{grant.endsAt}</Ltr>
        {grant.revokedAt && <> · {t('revoked')}</>}
      </li>)}</ul>
      <ul>{status.plans.filter((plan) => plan.enabled).map((plan) => <li key={plan.months}>
        {t('planMonths', { count: plan.months })} · {plan.sandboxPriceUsd ? <Ltr>{plan.sandboxPriceUsd} USD</Ltr> : t('planUnavailable')}
      </li>)}</ul>
    </>}</RemoteContent>
  </section>
}

function ResultFields({ result }: { result: Result }) {
  const { t } = useTranslation()
  return <dl className="details">
    <div><dt>{t('reference')}</dt><dd><Ltr>{result.reference}</Ltr></dd></div>
    <div><dt>{t('state')}</dt><dd>{t(labels[result.status] ?? result.status)}</dd></div>
    {result.fee && <div><dt>{t('fee')}</dt><dd><Ltr>{result.fee}</Ltr></dd></div>}
    {result.net && <div><dt>{t('net')}</dt><dd><Ltr>{result.net}</Ltr></dd></div>}
    {result.savings && <div><dt>{t('savings')}</dt><dd><Ltr>{result.savings}</Ltr></dd></div>}
    {result.children && <div><dt>{t('splitVoucher')}</dt><dd><Ltr>{result.children.length}</Ltr></dd></div>}
  </dl>
}

export function VoucherReceipt() {
  const { t } = useTranslation()
  const { ref } = useParams()
  const remote = useRemote<History[]>('vouchers/history?reference=' + encodeURIComponent(ref ?? ''))
  return <><div className="page-heading"><h1>{t('voucherReceipt')}</h1><p>{t('sandboxLedger')}</p></div>
    <RemoteContent remote={remote}>{(rows) => rows[0] ? <article className="panel">
      <h2>{t(labels[rows[0].action] ?? rows[0].action)}</h2>
      <ResultFields result={rows[0]} />
      <p><Ltr>{rows[0].at}</Ltr></p>
      <Link to="/vouchers">{t('vouchers')}</Link>
    </article> : <p>{t('empty')}</p>}</RemoteContent>
  </>
}

type Editor = { mode: 'split' | 'transfer'; voucher: Voucher; claim?: Inbox }
type Confirmation = { voucher: Voucher; action: 'reveal' | 'unfreeze' | 'cancel' | 'redeem' | 'refund' }

export function VoucherPage({ actor }: { actor: string }) {
  const { t } = useTranslation()
  const vouchers = useRemote<Voucher[]>('vouchers')
  const inbox = useRemote<Inbox[]>('vouchers/inbox')
  const history = useRemote<History[]>('vouchers/history')
  const notices = useRemote<Notice[]>('vouchers/notices')
  const [tab, setTab] = useState<'owned' | 'inbox' | 'history'>('owned')
  const [amount, setAmount] = useState('')
  const [currency, setCurrency] = useState('USD')
  const [kind, setKind] = useState('standard')
  const [days, setDays] = useState('30')
  const [external, setExternal] = useState('')
  const [editor, setEditor] = useState<Editor | null>(null)
  const [confirmation, setConfirmation] = useState<Confirmation | null>(null)
  const [recipient, setRecipient] = useState('')
  const [weights, setWeights] = useState('70,30')
  const [source, setSource] = useState<'code' | 'wallet'>('code')
  const [walletUnavailable, setWalletUnavailable] = useState(false)
  const [quote, setQuote] = useState<Quote | null>(null)
  const [revealed, setRevealed] = useState<{ id: string; code: string } | null>(null)
  const [result, setResult] = useState<Result | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const active = useRef(false)
  const secretIntent = useRef<{ input: string; key: string } | undefined>(undefined)
  const keyPrefix = 'fwd.voucher.' + actor + '.'
  const [pending, setPending] = useState<Command | null>(() => {
    try { return JSON.parse(sessionStorage.getItem(keyPrefix + 'pending') ?? 'null') as Command | null }
    catch { return null }
  })

  useEffect(() => {
    if (!revealed) return
    const timeout = window.setTimeout(() => setRevealed(null), 60_000)
    return () => window.clearTimeout(timeout)
  }, [revealed])

  async function run(task: () => Promise<void>) {
    if (active.current) return
    active.current = true
    setBusy(true)
    setError('')
    try { await task() }
    catch (failure) { setError(failure instanceof ApiError ? errors[failure.code] ?? 'error' : 'error') }
    finally { active.current = false; setBusy(false) }
  }

  function refresh() {
    vouchers.retry(); inbox.retry(); history.retry(); notices.retry()
  }

  async function command(input: Command) {
    const canonical = JSON.stringify(input)
    let key: string
    if (input.code) {
      if (secretIntent.current?.input !== canonical) secretIntent.current = { input: canonical, key: crypto.randomUUID() }
      key = secretIntent.current.key
    } else {
      const storage = keyPrefix + canonical
      key = sessionStorage.getItem(storage) ?? crypto.randomUUID()
      sessionStorage.setItem(storage, key)
      sessionStorage.setItem(keyPrefix + 'pending', canonical)
      setPending(input)
    }
    let receipt: Result
    try { receipt = await post<Result>('command', input, key) }
    catch (failure) {
      if (failure instanceof ApiError && failure.status < 500 && failure.status !== 401 && failure.status !== 429) {
        if (!input.code) {
          sessionStorage.removeItem(keyPrefix + canonical)
          sessionStorage.removeItem(keyPrefix + 'pending')
          setPending(null)
        }
        if (failure.code === 'stale_preview') setQuote(null)
      }
      throw failure
    }
    if (!input.code) {
      sessionStorage.removeItem(keyPrefix + canonical)
      sessionStorage.removeItem(keyPrefix + 'pending')
      setPending(null)
    } else {
      secretIntent.current = undefined
    }
    setResult(receipt)
    setConfirmation(null)
    setEditor(null)
    setQuote(null)
    setRevealed(null)
    refresh()
  }

  function move(action: string, voucherId?: string, relatedId?: string) {
    void run(() => command({ action, voucherId, relatedId }))
  }

  function viewEditor(voucher: Voucher, mode: Editor['mode'], claim?: Inbox) {
    setEditor({ voucher, mode, claim })
    setConfirmation(null)
    setRevealed(null)
    setQuote(null)
    setRecipient('')
    setSource('code')
    setWalletUnavailable(false)
  }

  async function preview(chosenSource: 'code' | 'wallet') {
    if (!editor) return
    const fresh = await post<Quote>('preview', {
      voucherId: editor.voucher.id, source: chosenSource,
      ...(editor.claim ? { claimId: editor.claim.id } : { recipient }),
    })
    setWalletUnavailable(!fresh.walletAvailable)
    setQuote(fresh)
  }

  function submitIssue(event: FormEvent) {
    event.preventDefault()
    void run(async () => {
      await command({ action: 'issue', amount, currency, kind, days: kind === 'vip' ? Number(days) : 30 })
      setAmount('')
    })
  }

  function commitConfirmation() {
    if (!confirmation) return
    const { action, voucher } = confirmation
    void run(async () => {
      if (action === 'reveal' || action === 'unfreeze') {
        await post('step-up', { confirmed: true })
      }
      if (action === 'reveal') {
        const secret = await post<{ code: string }>('reveal', { voucherId: voucher.id })
        setRevealed({ id: voucher.id, code: secret.code })
        setConfirmation(null)
        return
      }
      await command({ action, voucherId: voucher.id })
    })
  }

  return <>
    <div className="page-heading"><h1>{t('vouchers')}</h1><p>{t('sandboxLedger')}</p></div>
    <div className="quick-actions" aria-label={t('vouchers')}>
      {(['owned', 'inbox', 'history'] as const).map((name) => <button key={name} className="secondary" aria-pressed={tab === name}
        onClick={() => { setTab(name); setRevealed(null); setEditor(null); setQuote(null); setConfirmation(null) }}>{t('voucherTab_' + name)}</button>)}
    </div>
    {result && <p className="panel" role="status">{t(labels[result.status] ?? result.status)} · <Link to={'/vouchers/receipt/' + result.reference}><Ltr>{result.reference}</Ltr></Link></p>}
    {error && <p className="notice" role="alert">{t(error)}</p>}
    {pending && !busy && <div className="panel"><p>{t('uncertain')}</p>
      <button className="primary" onClick={() => void run(() => command(pending))}>{t('retryConfirm')}</button>
    </div>}
    {confirmation && <article className="panel">
      <h2>{t(confirmation.action === 'reveal' ? 'revealVoucher' : labels[confirmation.action])}</h2>
      <VoucherSummary voucher={confirmation.voucher} />
      {(confirmation.action === 'reveal' || confirmation.action === 'unfreeze') && <p>{t('stepUp')}</p>}
      <div className="entry-actions"><button className="primary" disabled={busy || !!pending} onClick={commitConfirmation}>{t('confirmVoucherAction')}</button>
        <button className="secondary" disabled={busy} onClick={() => setConfirmation(null)}>{t('closeVoucherEditor')}</button></div>
    </article>}
    {editor && <article className="panel">
      <h2>{t(editor.mode === 'split' ? 'splitVoucher' : 'sendVoucher')}</h2>
      <VoucherSummary voucher={editor.voucher} />
      {editor.mode === 'split' ? <form className="finance-form" onSubmit={(event) => {
        event.preventDefault()
        void run(() => command({ action: 'split', voucherId: editor.voucher.id, weights: weights.split(',').map((weight) => Number(weight.trim())) }))
      }}>
        <label>{t('splitWeights')}<input dir="ltr" value={weights} onChange={(event) => setWeights(event.target.value)} maxLength={75} required /></label>
        <button className="primary" disabled={busy || !!pending}>{t('splitVoucher')}</button>
      </form> : <>
        <form className="finance-form" onSubmit={(event) => { event.preventDefault(); void run(() => preview(source)) }}>
          {editor.claim?.party ? <p>{t('recipient')} · <Ltr>@{editor.claim.party.username}</Ltr></p>
            : <label>{t('recipientHint')}<input dir="ltr" value={recipient} onChange={(event) => { setRecipient(event.target.value); setQuote(null) }} maxLength={37} required /></label>}
          <label>{t('feeSource')}<select value={source} onChange={(event) => { setSource(event.target.value === 'wallet' ? 'wallet' : 'code'); setQuote(null) }}>
            <option value="code">{t('feeCode')}</option><option value="wallet" disabled={walletUnavailable}>{t('feeWallet')}</option>
          </select></label>
          <button className="secondary" disabled={busy || !!pending}>{t('reviewTransfer')}</button>
        </form>
        {quote && <>
          <dl className="details">
            <div><dt>{t('recipient')}</dt><dd><bdi>{quote.recipient.displayName}</bdi> <Ltr>@{quote.recipient.username}</Ltr><br /><Ltr>{quote.recipient.id}</Ltr></dd></div>
            {([['amount', quote.value], ['fee', quote.fee], ['savings', quote.savings], ['walletDebit', quote.walletDebit], ['net', quote.net]] as const)
              .map(([label, value]) => <div key={label}><dt>{t(label)}</dt><dd><Ltr>{value} {quote.currency}</Ltr></dd></div>)}
            <div><dt>{t('feeSource')}</dt><dd>{t(quote.source === 'wallet' ? 'feeWallet' : 'feeCode')}</dd></div>
            <div><dt>{t('expiry')}</dt><dd><Ltr>{quote.voucherExpiry}</Ltr></dd></div>
            <div><dt>{t('quoteExpiry')}</dt><dd><Ltr>{quote.expiresAt}</Ltr></dd></div>
          </dl>
          <div className="entry-actions">
            <button className="primary" disabled={busy || !!pending} onClick={() => move('send', undefined, quote.id)}>{t('confirmTransfer')}</button>
            {!quote.claimId && <button className="secondary" disabled={busy || !!pending} onClick={() => move('offer', undefined, quote.id)}>{t('offerVoucher')}</button>}
          </div>
        </>}
      </>}
      <button className="text-button" onClick={() => { setEditor(null); setQuote(null) }}>{t('closeVoucherEditor')}</button>
    </article>}
    {tab === 'owned' && <>
      <form className="panel finance-form" onSubmit={submitIssue}>
        <h2>{t('issue')}</h2>
        <label>{t('amount')}<input name="voucher-amount" value={amount} onChange={(event) => setAmount(event.target.value)} dir="ltr" inputMode="decimal" maxLength={20} required /></label>
        <label>{t('currency')}<select dir="ltr" value={currency} onChange={(event) => setCurrency(event.target.value)}><option>USD</option><option>EUR</option></select></label>
        <label>{t('voucherKind')}<select value={kind} onChange={(event) => setKind(event.target.value)}><option value="standard">{t('standard')}</option><option value="vip">{t('vip')}</option></select></label>
        {kind === 'vip' && <label>{t('expiryDays')}<input type="number" min="1" max="184" dir="ltr" value={days} onChange={(event) => setDays(event.target.value)} required /></label>}
        <button className="primary" disabled={busy || !!pending}>{t('issue')}</button>
      </form>
      <RemoteContent remote={vouchers}>{(items) => items.length === 0 ? <p>{t('empty')}</p>
        : <ul className="record-list">{items.map((v) => <li className="record" key={v.id}>
          <VoucherSummary voucher={v} />
          {revealed?.id === v.id && <p className="voucher-secret"><Ltr>{revealed.code}</Ltr> <button className="text-button" onClick={() => setRevealed(null)}>{t('hideSecret')}</button></p>}
          <div className="quick-actions">
            {v.state === 'active' && !v.locked && !v.restricted && <>
              <button className="secondary" disabled={busy || !!pending} onClick={() => setConfirmation({ voucher: v, action: 'reveal' })}>{t('revealVoucher')}</button>
              {!v.offered && <>
                <button className="secondary" disabled={busy || !!pending} onClick={() => viewEditor(v, 'transfer')}>{t('sendVoucher')}</button>
                <button className="secondary" disabled={busy || !!pending} onClick={() => viewEditor(v, 'split')}>{t('splitVoucher')}</button>
                <button className="secondary" disabled={busy || !!pending} onClick={() => setConfirmation({ voucher: v, action: 'redeem' })}>{t('redeem')}</button>
                {v.transfers === 0 && <button className="secondary" disabled={busy || !!pending} onClick={() => setConfirmation({ voucher: v, action: 'cancel' })}>{t('cancelVoucher')}</button>}
              </>}
            </>}
            {v.state === 'active' && !v.locked && <button className="secondary" disabled={busy || !!pending} onClick={() => move('freeze', v.id)}>{t('freezeVoucher')}</button>}
            {v.locked && (v.state === 'active' || v.refundPending) && <button className="secondary" disabled={busy || !!pending} onClick={() => setConfirmation({ voucher: v, action: 'unfreeze' })}>{t('unfreezeVoucher')}</button>}
            {v.state === 'expired' && !v.refundPending && <button className="secondary" disabled={busy || !!pending} onClick={() => setConfirmation({ voucher: v, action: 'refund' })}>{t('requestRefund')}</button>}
            {v.refundPending && <span>{t('pendingReview')}</span>}
          </div>
        </li>)}</ul>
      }</RemoteContent>
    </>}
    {tab === 'inbox' && <>
      <form className="panel finance-form" onSubmit={(event) => {
        event.preventDefault()
        void run(async () => { await command({ action: 'claim', code: external }); setExternal('') })
      }}>
        <h2>{t('claimVoucher')}</h2>
        <label>{t('voucherCode')}<input value={external} dir="ltr" type="password" onChange={(event) => setExternal(event.target.value)}
          autoComplete="off" spellCheck={false} maxLength={32} required /></label>
        <button className="primary" disabled={busy || !!pending}>{t('claimVoucher')}</button>
      </form>
      <RemoteContent remote={inbox}>{(items) => items.length === 0 ? <p>{t('empty')}</p>
        : <ul className="record-list">{items.map((item) => <li className="record" key={item.id}>
          <h3>{t(item.category === 'offer' ? 'offerVoucher' : 'claimVoucher')} · {t(item.direction === 'incoming' ? 'inboxIncoming' : 'inboxOutgoing')}</h3>
          <p>{t(labels[item.status] ?? item.status)} {item.party && <Ltr>@{item.party.username}</Ltr>}</p>
          {item.net && <p>{t('net')} <Ltr>{item.net} {item.currency}</Ltr></p>}
          {item.deadline && <p><Ltr>{item.deadline}</Ltr></p>}
          <div className="quick-actions">
            {item.category === 'offer' && item.status === 'open' && (item.direction === 'incoming'
              ? <><button className="primary" disabled={busy || !!pending} onClick={() => move('accept', undefined, item.id)}>{t('acceptOffer')}</button>
                <button className="secondary" disabled={busy || !!pending} onClick={() => move('decline', undefined, item.id)}>{t('declineOffer')}</button></>
              : <button className="secondary" disabled={busy || !!pending} onClick={() => move('cancel_offer', undefined, item.id)}>{t('cancelOffer')}</button>)}
            {item.category === 'claim' && item.status === 'pending' && item.direction === 'incoming' && <>
              <button className="primary" disabled={busy || !!pending} onClick={() => {
                if (vouchers.result.kind === 'ready') {
                  const v = vouchers.result.data.find((v) => v.id === item.voucherId)
                  if (v) viewEditor(v, 'transfer', item)
                }
              }}>{t('authorizeClaim')}</button>
              <button className="secondary" disabled={busy || !!pending} onClick={() => move('decline_claim', undefined, item.id)}>{t('declineClaim')}</button>
            </>}
          </div>
        </li>)}</ul>
      }</RemoteContent>
      <section className="panel"><h2>{t('voucherNotices')}</h2>
        <RemoteContent remote={notices}>{(items) => items.length === 0 ? <p>{t('empty')}</p>
          : <ul>{items.map((item) => <li key={item.voucherId + item.kind}>{t(labels[item.kind] ?? item.kind)} · <Ltr>{item.dueAt}</Ltr></li>)}</ul>
        }</RemoteContent>
      </section>
    </>}
    {tab === 'history' && <RemoteContent remote={history}>{(items) => items.length === 0 ? <p>{t('empty')}</p>
      : <ul className="record-list">{items.map((item) => <li className="record" key={item.reference}>
        <h3>{t(labels[item.action] ?? item.action)}</h3>
        <Link to={'/vouchers/receipt/' + item.reference}><Ltr>{item.reference}</Ltr></Link>
        <p>{t(labels[item.status] ?? item.status)} · <Ltr>{item.at}</Ltr></p>
      </li>)}</ul>
    }</RemoteContent>}
  </>
}
