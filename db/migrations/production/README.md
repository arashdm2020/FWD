# Production Migration Contract

Status: BLOCKED — schema review pending.

## Requirements

- Preserve historical Sandbox migrations.
- Never execute Sandbox fixture seeds in Production.
- Reuse environment-neutral schema definitions.
- Review mixed DDL and fixture migrations explicitly.
- No synthetic balances, opening journals or treasury inventory.
- No fixture identities or merchant credentials.
- No unapproved active financial policies.
- Preserve ledger constraints and immutable audit records.
- Production readiness must fail closed until the complete
  Production manifest has been approved and applied.

Production and Sandbox use independent PostgreSQL databases.

Historical migration files must not be modified.

Production financial routes and payout dispatch remain disabled.
