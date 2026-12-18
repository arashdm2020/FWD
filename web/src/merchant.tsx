import { useRef, useState, type FormEvent, type ReactNode } from 'react'
import { Link, useParams } from 'react-router'
import { useTranslation } from 'react-i18next'
import { ApiError, request } from './api'
import { Ltr, RemoteContent, useRemote } from './finance'
import { VIPPanel } from './vouchers'

type Service = { id: string; name: string; role: string; partialRefunds: boolean; settlementRoute: string }
type Statement = { currency: string; opening: string; sales: string; saleFees: string; funding: string; refunds: string; issuance: string; issuanceFees: string; settlementHeld: string; settlementFeesQuoted: string; refundHeld: string; closing: string; reserved: string; available: string; reconciled: boolean }
type Order = { orderId: string; orderKey: string; state: string; amount: string; currency: string; reference?: string; refunded: string; pending: string }
type Result = { reference: string; state: string; orderId?: string; settlementId?: string; refundId?: string; currency?: string; gross?: string; fee?: string; net?: string; reserved?: string; missing?: string }
type ExitQuote = { id: string; currency: string; gross: string; fee: string; net: string; reserved: string; expiresAt: string; recipient?: { id: string; username: string; displayName: string } }
type Activity = { orders: Order[]; operations: Result[] }
type Credential = { id: string; label: string; permissions: string[]; secret?: string; revokedAt?: string }
type Delivery = { eventId: string; destinationId: string; reference: string; type: string; status: string; attempts: number; error?: string; history: { number: number; outcome?: string; startedAt: string }[] }
type CheckoutInfo = { orderId: string; service: string; serviceId: string; currency: string; price: string; expiresAt: string; state: string; quoteId?: string; change?: string; changeRoute?: string; replacementId?: string; reference?: string }

const permissions = ['read', 'orders', 'redeem', 'issue', 'withdraw', 'refund', 'batch']
const statusKeys: Record<string, string> = {
  open: 'merchantOpen', preview: 'reviewTransfer', authorized: 'merchantAuthorized', settled: 'merchantSettled',
  expired: 'expired', pending_funds: 'merchantPendingFunds', pending_review: 'pendingReview',
  completed: 'merchantCompleted', held: 'merchantHeld', cancelled: 'cancelled', funded: 'merchantFunded',
  issued: 'merchantIssued', reviewed: 'merchantReviewed', pending: 'merchantQueued', leased: 'merchantSending',
  delivered: 'merchantDelivered', dead: 'merchantFailed',
}
const errorKeys: Record<string, string> = {
  scope_denied: 'merchantDenied', auth_required: 'signIn', not_found: 'voucherUnavailable',
  idempotency_conflict: 'voucherConflict', stale_preview: 'stalePreview', order_settled: 'merchantSettled',
  voucher_unavailable: 'voucherUnavailable', insufficient_funds: 'insufficientFunds',
  refund_capacity: 'merchantRefundLimit', outflow_blocked: 'merchantBlocked', limited: 'voucherRate',
  amount_mismatch: 'invalidVoucher',
}

function post<T>(path: string, input: object, key?: string) {
  return request<T>(path, {
    method: 'POST',
    headers: key ? { 'Content-Type': 'application/json', 'Idempotency-Key': key } : { 'Content-Type': 'application/json' },
    body: JSON.stringify(input),
  })
}

function stateLabel(state: string) { return statusKeys[state] ?? state }

function useOperation() {
  const { t } = useTranslation()
  const inProgress = useRef(false)
  const prior = useRef<{ body: string; id: string } | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  async function run(task: () => Promise<void>) {
    if (inProgress.current) return
    inProgress.current = true
    setBusy(true)
    setError('')
    try { await task() }
    catch (problem) { setError(problem instanceof ApiError ? errorKeys[problem.code] ?? 'error' : 'error') }
    finally { inProgress.current = false; setBusy(false) }
  }
  async function send(path: string, payload: object) {
    const body = path + JSON.stringify(payload)
    const id = prior.current?.body === body ? prior.current.id : crypto.randomUUID()
    prior.current = { body, id }
    try {
      const result = await post<Result>(path, { ...payload, operationId: id }, id)
      prior.current = null
      return result
    } catch (error) {
      if (error instanceof ApiError && error.status < 500 && error.status !== 429) prior.current = null
      throw error
    }
  }
  return { busy, run, send, message: error ? <p className="notice" role="alert">{t(error)}</p> : null }
}

function MoneyFields({ fields, currency }: { fields: readonly (readonly [string, string | undefined])[]; currency?: string }) {
  const { t } = useTranslation()
  return <dl className="details">{fields.map(([label, value]) => value !== undefined && <div key={label}>
    <dt>{t(label)}</dt><dd><Ltr>{value}{currency ? ' ' + currency : ''}</Ltr></dd>
  </div>)}</dl>
}

export function CheckoutPage() {
  const { t } = useTranslation()
  const { order } = useParams()
  const path = 'checkout/' + encodeURIComponent(order ?? '')
  const remote = useRemote<CheckoutInfo>(path)
  const action = useOperation()
  const [code, setCode] = useState('')
  const [quote, setQuote] = useState<CheckoutInfo | null>(null)
  const [authorized, setAuthorized] = useState(false)
  function preview(event: FormEvent) {
    event.preventDefault()
    void action.run(async () => {
      const data = await post<CheckoutInfo>(path + '/preview', { code })
      setQuote(data)
      setCode('')
    })
  }
  return <>
    <div className="page-heading"><h1>{t('merchantCheckout')}</h1><p>{t('sandboxLedger')}</p></div>
    {action.message}
    <RemoteContent remote={remote}>{(info) => <section className="panel">
      <h2><bdi>{info.service}</bdi></h2>
      <p>{t('merchantVerifiedService')} · <Ltr>{info.serviceId}</Ltr></p>
      <MoneyFields fields={[[ 'merchantPrice', info.price ], [ 'merchantChange', info.change ]]} currency={info.currency} />
      {info.state === 'settled' ? <>
        <p role="status">{t('merchantSettled')}</p>
        {info.reference && <p><Ltr>{info.reference}</Ltr></p>}
        {info.changeRoute && <p>{t('changeRoute_' + info.changeRoute)}</p>}
        {info.replacementId && <Link to="/vouchers">{t('vouchers')}</Link>}
      </> : info.state === 'expired' ? <p>{t('expired')}</p> : authorized ? <>
        <p role="status">{t('merchantAwaitCapture')}</p>
        <button className="secondary" onClick={remote.retry}>{t('merchantRefresh')}</button>
      </> : quote ? <>
        <MoneyFields fields={[[ 'merchantChange', quote.change ]]} currency={quote.currency} />
        <p>{t('changeRoute_' + quote.changeRoute)}</p>
        <p>{t('quoteExpiry')} <Ltr>{quote.expiresAt}</Ltr></p>
        <div className="entry-actions"><button className="primary" disabled={action.busy} onClick={() => void action.run(async () => {
          await post(path + '/confirm', { quoteId: quote.quoteId })
          setAuthorized(true)
        })}>{t('merchantConfirm')}</button>
        <button className="secondary" disabled={action.busy} onClick={() => setQuote(null)}>{t('edit')}</button></div>
      </> : <form className="finance-form" onSubmit={preview}>
        <label>{t('voucherCode')}<input type="password" value={code} onChange={(event) => setCode(event.target.value)} dir="ltr" maxLength={32} autoComplete="off" required /></label>
        <button className="primary" disabled={action.busy}>{t('reviewTransfer')}</button>
        <Link to="/vouchers">{t('claimVoucher')}</Link>
      </form>}
    </section>}</RemoteContent>
  </>
}

export function ProfileExtras() {
  const { t } = useTranslation()
  const remote = useRemote<Service[]>('merchant-console/services')
  return <RemoteContent remote={remote}>{(services) => services.length > 0
    ? <Link className="secondary action-link" to="/merchant">{t('merchantConsole')}</Link>
    : <VIPPanel />}</RemoteContent>
}

export function MerchantPage() {
  const { t } = useTranslation()
  const services = useRemote<Service[]>('merchant-console/services')
  const [chosen, setChosen] = useState('')
  return <>
    <div className="page-heading"><h1>{t('merchantConsole')}</h1><Link to="/treasury-operations">{t('manualReview')}</Link><p>{t('sandboxLedger')}</p></div>
    <RemoteContent remote={services}>{(items) => {
      const current = items.find((item) => item.id === chosen) ?? items[0]
      return current ? <>
        <label className="merchant-service">{t('merchantService')} <select value={current.id} onChange={(event) => setChosen(event.target.value)}>
          {items.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
        </select></label>
        <MerchantConsole key={current.id} service={current} />
      </> : <p role="status">{t('merchantDenied')}</p>
    }}</RemoteContent>
  </>
}

function MerchantConsole({ service }: { service: Service }) {
  const { t } = useTranslation()
  const [tab, setTab] = useState('orders')
  const [receipt, setReceipt] = useState<Result | null>(null)
  const endpoint = (route: string) => 'merchant-console/' + route + '?serviceId=' + encodeURIComponent(service.id)
  const treasury = useRemote<Statement[]>(endpoint('treasury'))
  const activity = useRemote<Activity>(endpoint('activity'))
  const action = useOperation()
  const [amount, setAmount] = useState('')
  const [currency, setCurrency] = useState('USD')
  const [orderKey, setOrderKey] = useState('')
  const [fundEvidence, setFundEvidence] = useState('')
  const [recipient, setRecipient] = useState('')
  const [route, setRoute] = useState('vouchers')
  const [quote, setQuote] = useState<ExitQuote | null>(null)
  const [refundOrder, setRefundOrder] = useState<Order | null>(null)
  const [refundAmount, setRefundAmount] = useState('')
  const manager = service.role === 'manager'
  const mutable = manager || service.role === 'operator'
  function command(route: string, input: object) {
    void action.run(async () => {
      setReceipt(await action.send(endpoint(route), input))
      setQuote(null)
      setRefundOrder(null)
      treasury.retry(); activity.retry()
    })
  }
  const fields = (submit: (event: FormEvent) => void, children: ReactNode) => <form className="panel finance-form" onSubmit={submit}>
    <label>{t('amount')}<input value={amount} onChange={(event) => { setAmount(event.target.value); setQuote(null) }} inputMode="decimal" dir="ltr" required maxLength={20} /></label>
    <label>{t('currency')}<select dir="ltr" value={currency} onChange={(event) => { setCurrency(event.target.value); setQuote(null) }}><option>USD</option><option>EUR</option></select></label>
    {children}
  </form>
  return <>
    <p>{t('merchantRole_' + service.role)} · {t('merchantSettlementSandbox')} · {t(service.partialRefunds ? 'merchantPartialOn' : 'merchantPartialOff')}</p>
    <div className="quick-actions">{['orders', 'treasury', 'deliveries', ...(manager ? ['credentials'] : [])].map((name) =>
      <button className="secondary" key={name} aria-pressed={tab === name} onClick={() => { setTab(name); setQuote(null); setReceipt(null) }}>{t('merchantTab_' + name)}</button>)}
      <button className="secondary" onClick={() => { activity.retry(); treasury.retry() }}>{t('merchantRefresh')}</button>
    </div>
    {action.message}
    {receipt && <div className="panel" role="status"><strong>{t(stateLabel(receipt.state))}</strong>
      <MoneyFields currency={receipt.currency} fields={[[ 'gross', receipt.gross ], [ 'fee', receipt.fee ], [ 'net', receipt.net ], [ 'reserved', receipt.reserved ], [ 'merchantMissing', receipt.missing ]]} />
      <p><Ltr>{receipt.reference}</Ltr></p>
      {receipt.state === 'open' && receipt.orderId && <Link to={'/checkout/' + receipt.orderId}>{t('merchantOpenCheckout')}</Link>}
    </div>}
    {tab === 'orders' && <>
      {mutable && fields((event) => { event.preventDefault(); command('orders', { orderKey, amount, currency }) }, <>
        <label>{t('merchantOrderKey')}<input value={orderKey} onChange={(event) => setOrderKey(event.target.value)} dir="ltr" required maxLength={100} /></label>
        <button className="primary" disabled={action.busy}>{t('merchantCreateOrder')}</button>
      </>)}
      {refundOrder && <form className="panel finance-form" onSubmit={(event) => {
        event.preventDefault(); command('refunds', { orderId: refundOrder.orderId, amount: refundAmount, currency: refundOrder.currency })
      }}>
        <h2>{t('merchantRefund')}</h2><p><Ltr>{refundOrder.orderKey}</Ltr></p>
        <label>{t('amount')}<input value={refundAmount} onChange={(event) => setRefundAmount(event.target.value)} dir="ltr" inputMode="decimal" readOnly={!service.partialRefunds} required /></label>
        <button className="primary" disabled={action.busy}>{t('merchantRefund')}</button>
      </form>}
      <RemoteContent remote={activity}>{(data) => data.orders.length ? <ul className="record-list">{data.orders.map((order) => <li className="record" key={order.orderId}>
        <div className="section-heading"><strong><Ltr>{order.orderKey}</Ltr></strong><span className="status">{t(stateLabel(order.state))}</span></div>
        <MoneyFields fields={[[ 'merchantPrice', order.amount ], [ 'merchantRefunded', order.refunded ], [ 'merchantPending', order.pending ]]} currency={order.currency} />
        {order.reference && <p><Ltr>{order.reference}</Ltr></p>}
        <div className="quick-actions">
          {order.state === 'open' && <Link className="secondary action-link" to={'/checkout/' + order.orderId}>{t('merchantOpenCheckout')}</Link>}
          {order.state === 'authorized' && mutable && <button className="primary" disabled={action.busy} onClick={() => void action.run(async () => {
            const auth = await request<{ authorizationId: string }>(endpoint('authorization') + '&orderId=' + order.orderId)
            setReceipt(await action.send(endpoint('redemptions'), { orderId: order.orderId, authorizationId: auth.authorizationId }))
            activity.retry(); treasury.retry()
          })}>{t('merchantCapture')}</button>}
          {order.state === 'settled' && mutable && <button className="secondary" onClick={() => { setRefundOrder(order); setRefundAmount(order.amount) }}>{t('merchantRefund')}</button>}
          {order.state === 'settled' && service.role === 'reviewer' && <button className="secondary" disabled={action.busy}
            onClick={() => command('review-purchase', { orderId: order.orderId, evidence: 'sandbox-review-' + order.orderId })}>{t('merchantReviewPurchase')}</button>}
        </div>
      </li>)}</ul> : <p>{t('empty')}</p>}</RemoteContent>
    </>}
    {tab === 'treasury' && <>
      <RemoteContent remote={treasury}>{(rows) => <div className="balance-grid">{rows.map((row) => <article className="panel" key={row.currency}>
        <h2><Ltr>{row.currency}</Ltr> · {t(row.reconciled ? 'merchantReconciled' : 'merchantMismatch')}</h2>
        <MoneyFields fields={[[ 'merchantOpening', row.opening ], [ 'merchantSales', row.sales ], [ 'merchantSaleFees', row.saleFees ],
          [ 'merchantFunding', row.funding ], [ 'merchantRefunded', row.refunds ], [ 'merchantIssued', row.issuance ], [ 'merchantIssueFees', row.issuanceFees ],
          [ 'merchantSettlementHeld', row.settlementHeld ], [ 'merchantFeesQuoted', row.settlementFeesQuoted ],
          [ 'merchantRefundHeld', row.refundHeld ], [ 'merchantClosing', row.closing ], [ 'reserved', row.reserved ], [ 'available', row.available ]]} currency={row.currency} />
      </article>)}</div>}</RemoteContent>
      {manager && fields((event) => { event.preventDefault(); command('funding', { amount, currency, evidence: fundEvidence }) }, <>
        <h2>{t('merchantFunding')}</h2><label>{t('merchantEvidence')}<input dir="ltr" value={fundEvidence} onChange={(event) => setFundEvidence(event.target.value)} required maxLength={100} /></label>
        <button className="primary" disabled={action.busy}>{t('merchantFund')}</button>
      </>)}
      {mutable && fields((event) => {
        event.preventDefault()
        void action.run(async () => setQuote(await post<ExitQuote>(endpoint('preview'), { route, currency, amount, recipient: route === 'vouchers' ? recipient : '' })))
      }, <>
        <label>{t('merchantOutflow')}<select value={route} onChange={(event) => { setRoute(event.target.value); setQuote(null) }}>
          <option value="vouchers">{t('merchantTreasuryIssue')}</option><option value="withdrawals">{t('merchantSettlementHold')}</option>
        </select></label>
        {route === 'vouchers' && <label>{t('recipientHint')}<input dir="ltr" value={recipient} onChange={(event) => { setRecipient(event.target.value); setQuote(null) }} required /></label>}
        <button className="secondary" disabled={action.busy}>{t('reviewTransfer')}</button>
      </>)}
      {quote && <article className="panel"><h2>{t('reviewTransfer')}</h2>
        {quote.recipient && <p><bdi>{quote.recipient.displayName}</bdi> <Ltr>@{quote.recipient.username} · {quote.recipient.id}</Ltr></p>}
        <MoneyFields currency={quote.currency} fields={[[ 'gross', quote.gross ], [ 'fee', quote.fee ], [ 'net', quote.net ], [ 'reserved', quote.reserved ]]} />
        <p>{t('quoteExpiry')} <Ltr>{quote.expiresAt}</Ltr></p>
        <button className="primary" disabled={action.busy} onClick={() => command(route, { quoteId: quote.id })}>{t('merchantConfirm')}</button>
      </article>}
      <RemoteContent remote={activity}>{(data) => <ul className="record-list">{data.operations.filter((item) => item.refundId || item.settlementId || item.state === 'funded' || item.state === 'issued')
        .map((item) => <li className="record" key={item.reference}><strong>{t(stateLabel(item.state))}</strong> <Ltr>{item.reference}</Ltr>
          <MoneyFields currency={item.currency} fields={[[ 'gross', item.gross ], [ 'reserved', item.reserved ], [ 'merchantMissing', item.missing ]]} />
          {item.state === 'held' && mutable && <button className="secondary" disabled={action.busy} onClick={() => command('cancel-withdrawal', { settlementId: item.settlementId })}>{t('merchantCancelHold')}</button>}
        </li>)}</ul>}</RemoteContent>
    </>}
    {tab === 'credentials' && manager && <Credentials path={endpoint('credentials')} />}
    {tab === 'deliveries' && <DeliveryHistory path={endpoint('deliveries')} replay={endpoint('deliveries/replay')} manager={manager} />}
  </>
}

function Credentials({ path }: { path: string }) {
  const { t } = useTranslation()
  const remote = useRemote<Credential[]>(path)
  const action = useOperation()
  const [label, setLabel] = useState('')
  const [scope, setScope] = useState(['read'])
  const [secret, setSecret] = useState('')
  function change(input: object) {
    setSecret('')
    void action.run(async () => {
      const item = await post<Credential>(path, input)
      setSecret(item.secret ?? '')
      remote.retry()
    })
  }
  return <>
    {action.message}
    {secret && <section className="panel"><p>{t('merchantSecretOnce')}</p><p className="voucher-secret"><Ltr>{secret}</Ltr></p>
      <button className="secondary" onClick={() => setSecret('')}>{t('hideSecret')}</button></section>}
    <form className="panel finance-form" onSubmit={(event) => { event.preventDefault(); change({ action: 'issue', label, permissions: scope }) }}>
      <label>{t('merchantKeyLabel')}<input value={label} onChange={(event) => setLabel(event.target.value)} required maxLength={80} /></label>
      <fieldset><legend>{t('merchantPermissions')}</legend><div className="merchant-checkboxes">{permissions.map((item) => <label key={item}>
        <input type="checkbox" checked={scope.includes(item)} onChange={(event) => setScope(event.target.checked ? [...scope, item] : scope.filter((s) => s !== item))} />
        {t('merchantScope_' + item)}</label>)}</div></fieldset>
      <button className="primary" disabled={action.busy || !scope.length}>{t('merchantIssueKey')}</button>
    </form>
    <RemoteContent remote={remote}>{(items) => items.length === 0 ? <p>{t('empty')}</p> : <ul className="record-list">{items.map((item) => <li className="record" key={item.id}>
      <strong><bdi>{item.label}</bdi></strong><p>{item.permissions.map((p) => t('merchantScope_' + p)).join(' · ')}</p>
      {item.revokedAt ? <p>{t('revoked')}</p> : <div className="quick-actions">
        <button className="secondary" disabled={action.busy} onClick={() => change({ action: 'rotate', id: item.id })}>{t('merchantRotate')}</button>
        <button className="secondary" disabled={action.busy} onClick={() => change({ action: 'revoke', id: item.id })}>{t('merchantRevoke')}</button>
      </div>}
    </li>)}</ul>}</RemoteContent>
  </>
}

function DeliveryHistory({ path, replay, manager }: { path: string; replay: string; manager: boolean }) {
  const { t } = useTranslation()
  const remote = useRemote<Delivery[]>(path)
  const action = useOperation()
  return <>
    {action.message}
    <button className="secondary" onClick={remote.retry}>{t('merchantRefresh')}</button>
    <RemoteContent remote={remote}>{(items) => items.length === 0 ? <p>{t('empty')}</p> : <ul className="record-list">{items.map((item) => <li className="record" key={item.eventId}>
      <div className="section-heading"><strong><Ltr>{item.type}</Ltr></strong><span className="status">{t(stateLabel(item.status))}</span></div>
      <p><Ltr>{item.reference}</Ltr></p><p>{t('merchantAttempts')} <Ltr>{item.attempts}</Ltr></p>
      {item.history.length > 0 && <details><summary>{t('merchantAttemptHistory')}</summary><ul>{item.history.map((entry) =>
        <li key={entry.number}><Ltr>{entry.number} · {entry.startedAt} · {entry.outcome ?? ''}</Ltr></li>)}</ul></details>}
      {manager && (item.status === 'dead' || item.status === 'delivered') && <button className="secondary" disabled={action.busy} onClick={() => void action.run(async () => {
        await post(replay, { eventId: item.eventId, destinationId: item.destinationId }); remote.retry()
      })}>{t('merchantReplay')}</button>}
    </li>)}</ul>}</RemoteContent>
  </>
}
