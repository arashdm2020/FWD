export const balances = [
  { currency: 'USD', title: 'usd', available: '240.00', reserved: '35.00' },
  { currency: 'EUR', title: 'eur', available: '120.00', reserved: '10.00' },
] as const

export const vouchers = [
  { amount: '50.00 USD', code: 'FWD-•••••••••••••••-••K7', expiry: '2027-01-15' },
  { amount: '25.00 EUR', code: 'FWD-•••••••••••••••-••N3', expiry: '2027-01-20' },
] as const

export const activity = [
  { ref: 'TR-SBX00001-001-01-00001', title: 'sampleIssue', date: '2026-12-16', amount: '50.00 USD', fee: '0.00 USD' },
  { ref: 'TR-SBX00002-001-01-00002', title: 'sampleTransfer', date: '2026-12-15', amount: '25.00 EUR', fee: '0.25 EUR' },
] as const
