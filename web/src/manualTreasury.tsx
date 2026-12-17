import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { request } from './api'
import { Ltr, RemoteContent, useRemote } from './finance'

type Deposit = { id: string; rial: string; usd: string; state: string; reference?: string; reason?: string }

export function ManualTreasury({ operator = false }: { operator?: boolean }) {
  const { t } = useTranslation()
  const path = 'treasury/' + (operator ? 'operations' : 'deposits')
  const remote = useRemote<Deposit[]>(path)
  const [rial, setRial] = useState('')
  const [reason, setReason] = useState('')
  const [error, setError] = useState(false)
  const busy = useRef(false)
  const intent = useRef<{ rial: string; key: string } | null>(null)
  async function submit(body: object, key?: string) {
    if (busy.current) return
    busy.current = true
    setError(false)
    try {
      const headers: Record<string, string> = { 'Content-Type': 'application/json' }
      if (key) headers['Idempotency-Key'] = key
      await request(path, { method: 'POST', headers, body: JSON.stringify(body) })
      intent.current = null
      remote.retry()
    } catch { setError(true) }
    finally { busy.current = false }
  }
  return <section className="panel"><h1>{t(operator ? 'manualReview' : 'manualDeposit')}</h1>
    <p>{t('manualSandbox')}</p>
    {error && <p role="alert">{t('error')}</p>}
    {operator ? <label>{t('manualReason')}<input value={reason} onChange={(e) => setReason(e.target.value)} maxLength={300} /></label> :
      <form className="finance-form" onSubmit={(e) => {
        e.preventDefault()
        if (intent.current?.rial !== rial) intent.current = { rial, key: crypto.randomUUID() }
        void submit({ rial }, intent.current.key)
      }}><label>{t('manualRial')}<input dir="ltr" inputMode="numeric" pattern="[1-9][0-9]{0,11}" required value={rial} onChange={(e) => setRial(e.target.value)} /></label>
        <button className="primary">{t('manualDeposit')}</button></form>}
    <RemoteContent remote={remote}>{(items) => <ul className="record-list">{items.map((item) => <li className="record" key={item.id}>
      <Ltr>{item.rial} IRR · {item.usd} USD</Ltr><p>{t('manual_' + item.state)}</p>
      {item.reference && <Ltr>{item.reference}</Ltr>}{item.reason && <p>{item.reason}</p>}
      {operator && ['awaiting_evidence', 'review'].includes(item.state) && <div className="quick-actions">
        {(item.state === 'review' ? ['approve', 'reject'] : ['observe']).map((action) => <button className="secondary" key={action}
          disabled={!reason.trim()} onClick={() => void submit({ id: item.id, action, reason })}>{t('manual_' + action)}</button>)}
      </div>}
    </li>)}</ul>}</RemoteContent>
  </section>
}
