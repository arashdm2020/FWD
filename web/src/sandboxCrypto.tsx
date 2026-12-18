import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { request } from './api'
import { Ltr, RemoteContent, useRemote } from './finance'

type CryptoOrder = {
  id: string
  amount: string
  usd: string
  destination: string
  expiresAt: string
  attempt: number
  state: string
  txid?: string
  reason?: string
  reference?: string
  recoveryShortfall?: string
  recoveryEventIndex?: number
  recoveryCycle?: number
}

export function SandboxCrypto() {
  const { t } = useTranslation()
  const path = 'treasury/crypto'
  const remote = useRemote<CryptoOrder[]>(path)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState(false)
  const orderIntent = useRef<{ amount: string; key: string } | null>(null)
  const lock = useRef(false)

  async function submit(suffix: string, input: object, key?: string) {
    if (lock.current) return
    lock.current = true
    setBusy(true)
    setError(false)
    try {
      const headers: Record<string, string> = { 'Content-Type': 'application/json' }
      if (key) headers['Idempotency-Key'] = key
      await request(path + suffix, { method: 'POST', headers, body: JSON.stringify(input) })
      if (key) orderIntent.current = null
      remote.retry()
    } catch {
      setError(true)
    } finally {
      lock.current = false
      setBusy(false)
    }
  }

  return <section className="panel">
    <h2>{t('cryptoDeposit')}</h2>
    <p><Ltr>SIM-USDT / TRON</Ltr></p>
    <form className="finance-form" onSubmit={(event) => {
      event.preventDefault()
      const amount = String(new FormData(event.currentTarget).get('amount'))
      if (orderIntent.current?.amount !== amount) orderIntent.current = { amount, key: crypto.randomUUID() }
      void submit('', { amount }, orderIntent.current.key)
    }}>
      <label>{t('amount')}<input name="amount" required inputMode="decimal" maxLength={20} dir="ltr" /></label>
      <button className="primary" disabled={busy}>{t('cryptoCreate')}</button>
    </form>
    {error && <p role="alert">{t('error')}</p>}
    <RemoteContent remote={remote}>{(orders) => orders.map((order) => <article className="record" key={order.id}>
      <p>{t('crypto_' + order.state)} <Ltr>{order.amount} SIM-USDT / {order.usd} USD</Ltr></p>
      <p>{t('sandboxDestination')} <Ltr>{order.destination}</Ltr></p>
      <p>{t('quoteExpiry')} <Ltr>{order.expiresAt}</Ltr></p>
      {order.txid && <p><Ltr>{order.txid}</Ltr></p>}
      {order.reason && <p>{t('crypto_' + order.reason)}</p>}
      {order.reference && <p><Ltr>{order.reference}</Ltr></p>}
      {order.recoveryShortfall && order.recoveryShortfall !== '0.000000' && <>
        <p>{t('cryptoRecoveryShortfall')} <Ltr>{order.recoveryShortfall} USD</Ltr></p>
        <button className="secondary" disabled={busy} onClick={() => void submit('/recovery-funds', {
          txid: order.txid, eventIndex: order.recoveryEventIndex, cycle: order.recoveryCycle, amount: order.recoveryShortfall,
        })}>{t('cryptoFundRecovery')}</button>
      </>}
      {(order.state === 'ordered' || order.state === 'exception') && <form className="finance-form" onSubmit={(event) => {
        event.preventDefault()
        const txid = String(new FormData(event.currentTarget).get('txid'))
        if (order.state === 'exception') {
          void submit('/' + order.id + '/correction', { txid, previousAttempt: order.attempt })
        } else {
          void submit('/' + order.id + '/claim', { txid })
        }
      }}>
        <label>TXID<input name="txid" required pattern="[a-fA-F0-9]{64}" maxLength={64} dir="ltr" /></label>
        <button className="secondary" disabled={busy}>{t(order.state === 'exception' ? 'cryptoCorrect' : 'cryptoClaim')}</button>
      </form>}
    </article>)}</RemoteContent>
  </section>
}
