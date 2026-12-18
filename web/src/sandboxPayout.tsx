import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { request } from './api'
import { Ltr, RemoteContent, useRemote } from './finance'

type Quote = { id: string; state: string; gross: string; fee: string; net: string; destination: string; expiresAt: string; reference?: string }

export function SandboxPayout() {
  const { t } = useTranslation()
  const history = useRemote<Quote[]>('treasury/payouts')
  const [amount, setAmount] = useState('')
  const [destination, setDestination] = useState('SIM-BENEFICIARY')
  const [quote, setQuote] = useState<Quote>()
  const [error, setError] = useState(false)
  const [busy, setBusy] = useState(false)
  const lock = useRef(false)
  const intent = useRef<{ body: string; key: string } | null>(null)
  async function send(route: 'preview' | 'progress', input: object) {
    if (lock.current) return
    lock.current = true
    setBusy(true)
    setError(false)
    const body = JSON.stringify(input)
    if (route === 'preview' && intent.current?.body !== body) intent.current = { body, key: crypto.randomUUID() }
    try {
      const headers: Record<string, string> = { 'Content-Type': 'application/json' }
      if (route === 'preview' && intent.current) headers['Idempotency-Key'] = intent.current.key
      setQuote(await request<Quote>('treasury/payouts/' + route, { method: 'POST', headers, body }))
      intent.current = null
      history.retry()
    } catch { setError(true) }
    finally { lock.current = false; setBusy(false) }
  }
  return <section className="panel">
    <h1>{t('sandboxWithdrawal')}</h1>
    <p><Ltr>SIM-USDT / TRON</Ltr></p>
    <form className="finance-form" onSubmit={(event) => { event.preventDefault(); void send('preview', { amount, destination }) }}>
      <label>{t('amount')} <Ltr>USD</Ltr><input required dir="ltr" inputMode="decimal" maxLength={20} value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
      <label>{t('sandboxDestination')}<input required dir="ltr" pattern="SIM-[A-Za-z0-9._-]+" maxLength={100} value={destination} onChange={(e) => setDestination(e.target.value)} /></label>
      <button className="primary" disabled={busy}>{t('reviewTransfer')}</button>
    </form>
    {error && <p role="alert">{t('error')}</p>}
    {quote && <article className="record" role="status">
      <p>{t('payout_' + quote.state)}</p>
      <p>{t('amount')} <Ltr>{quote.gross} USD</Ltr></p>
      <p>{t('fee')} <Ltr>{quote.fee} USD</Ltr></p>
      <p>{t('sandboxNet')} <Ltr>{quote.net} SIM-USDT</Ltr></p>
      <p>{t('sandboxDestination')} <Ltr>{quote.destination}</Ltr></p>
      <p>{t('quoteExpiry')} <Ltr>{quote.expiresAt}</Ltr></p>
      <div className="quick-actions">
        {quote.state === 'preview' && <button className="primary" disabled={busy} onClick={() => void send('progress', { id: quote.id, action: 'reserve' })}>{t('confirmTransfer')}</button>}
        {['preview', 'pending_liquidity', 'reserved'].includes(quote.state) && <button className="secondary" disabled={busy}
          onClick={() => void send('progress', { id: quote.id, action: 'cancel' })}>{t('sandboxCancel')}</button>}
      </div>
    </article>}
    <h2>{t('payoutHistory')}</h2>
    <RemoteContent remote={history}>{(payouts) => payouts.map((payout) => (
      <article className="record" key={payout.id}>
        <p>{t('payout_' + payout.state)} <Ltr>{payout.net} SIM-USDT</Ltr></p>
        <p><Ltr>{payout.destination}</Ltr></p>
        {payout.reference && <p><Ltr>{payout.reference}</Ltr></p>}
      </article>
    ))}</RemoteContent>
  </section>
}
