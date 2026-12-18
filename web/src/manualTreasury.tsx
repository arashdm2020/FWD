import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { request } from './api'
import { Ltr, RemoteContent, useRemote } from './finance'

type Deposit = { id: string; rial: string; toman: string; usd: string; destinationCard?: string; receiptReference?: string; state: string; reference?: string; reason?: string }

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
  async function submitEvidence(event: React.FormEvent<HTMLFormElement>, item: Deposit, match: boolean) {
    event.preventDefault()
    if (busy.current) return
    const values = new FormData(event.currentTarget)
    const bankReference = String(values.get('bankReference'))
    busy.current = true
    setError(false)
    try {
      if (match) {
        await request('treasury/operations/bank-match', {
          method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ id: item.id, bankReference, rial: values.get('bankRial'), destinationCard: values.get('bankCard'), reason }),
        })
      } else {
        const receipt = values.get('receipt')
        if (!(receipt instanceof File) || receipt.size < 1 || receipt.size > 524288) throw new Error('invalid receipt')
        await request('treasury/deposits/' + item.id + '/receipt', { method: 'PUT', headers: { 'Bank-Reference': bankReference }, body: receipt })
      }
      remote.retry()
    } catch { setError(true) }
    finally { busy.current = false }
  }
  return <section className="panel"><h1>{t(operator ? 'manualReview' : 'manualDeposit')}</h1>
    <p>{t('manualSandbox')}</p>
    {operator && <ManualProviderStatus />}
    {error && <p role="alert">{t('error')}</p>}
    {operator ? <label>{t('manualReason')}<input value={reason} onChange={(e) => setReason(e.target.value)} maxLength={300} /></label> :
      <form className="finance-form" onSubmit={(e) => {
        e.preventDefault()
        if (intent.current?.rial !== rial) intent.current = { rial, key: crypto.randomUUID() }
        void submit({ rial }, intent.current.key)
      }}><label>{t('manualRial')}<input dir="ltr" inputMode="numeric" pattern="[1-9][0-9]{0,11}" required value={rial} onChange={(e) => setRial(e.target.value)} /></label>
        <button className="primary">{t('manualDeposit')}</button></form>}
    <RemoteContent remote={remote}>{(items) => <ul className="record-list">{items.map((item) => <li className="record" key={item.id}>
      <Ltr>{item.rial} IRR · {item.toman} {t('manualToman')} · {item.usd} USD</Ltr>
      {item.destinationCard && <p>{t('manualDestination')} <Ltr>{item.destinationCard}</Ltr></p>}
      {item.receiptReference && <p><a href={'/v1/treasury/deposits/' + item.id + '/receipt'} target="_blank" rel="noreferrer">{t('manualViewReceipt')}</a></p>}
      {!operator && item.state === 'awaiting_receipt' && <form className="finance-form" onSubmit={(e) => void submitEvidence(e, item, false)}>
        <label>{t('manualBankReference')}<input name="bankReference" dir="ltr" maxLength={100} required /></label>
        <label>{t('manualReceipt')}<input name="receipt" type="file" accept="image/png,image/jpeg" required /></label>
        <button className="secondary">{t('manualUpload')}</button>
      </form>}
      {operator && item.state === 'awaiting_bank_match' && <form className="finance-form" onSubmit={(e) => void submitEvidence(e, item, true)}>
        <label>{t('manualBankReference')}<input name="bankReference" dir="ltr" maxLength={100} required /></label>
        <label>{t('manualRial')}<input name="bankRial" dir="ltr" inputMode="numeric" pattern="[1-9][0-9]{0,11}" required /></label>
        <label>{t('manualDestination')}<input name="bankCard" dir="ltr" inputMode="numeric" pattern="[0-9]{16}" required /></label>
        <button className="secondary" disabled={!reason.trim()}>{t('manualMatch')}</button>
      </form>}<p>{t('manual_' + item.state)}</p>
      {item.reference && <Ltr>{item.reference}</Ltr>}{item.reason && <p>{item.reason}</p>}
      {operator && ['awaiting_bank_match', 'review'].includes(item.state) && <div className="quick-actions">
        {(item.state === 'review' ? ['approve', 'reject'] : ['reject']).map((action) => <button className="secondary" key={action}
          disabled={!reason.trim()} onClick={() => void submit({ id: item.id, action, reason })}>{t('manual_' + action)}</button>)}
      </div>}
    </li>)}</ul>}</RemoteContent>
  </section>
}

function ManualProviderStatus() {
  const { t } = useTranslation()
  const providers = useRemote<{ reservedProvider: string }>('treasury/operations/deposit-providers')
  return <RemoteContent remote={providers}>{(settings) => settings.reservedProvider === 'pending_approval_disabled' &&
    <p>{t('manualProviderPending')}</p>}</RemoteContent>
}
