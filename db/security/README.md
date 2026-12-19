# FWD Production Database Security

## Status

Validated ledger privilege contract.
Not yet authorized for production deployment.

## Security model

- fwd_owner: non-login schema ownership.
- fwd_migrator: controlled migration execution.
- fwd_runtime: restricted application access.
- fwd_ledger_writer: non-login journal posting principal.
- fwd_auditor: explicitly scoped read-only access.

## Validated controls

- Direct runtime balance updates are denied.
- Initial balance injection is denied.
- Ledger history mutation is denied.
- Runtime trigger modification is denied.
- Journal posting uses a restricted SECURITY DEFINER.
- Journal-related functions use fixed search paths.
- Unbalanced journals are rejected.
- Direct insertion of sealed journals is denied.
- Financial reference registration is supported.
- Posting search path shadowing test passed.
- Compatibility with the 20-migration production
  foundation schema was verified.

## Deployment prerequisites

- Dedicated production database.
- Independently provisioned database roles.
- Trusted ownership of application schema objects.
- No inherited owner or writer privileges for runtime.
- Explicit module-specific runtime permissions.
- Financial authorization for journal creation.
- Verified treasury funding and settlement controls.
- Runtime integration and reconciliation acceptance.

## Outstanding limitations

Ledger integrity does not establish financial authorization.
A balanced journal may still represent an unauthorized
economic operation.

Reservation authorization and account creation scope
require additional enforcement.

The SQL contract is not part of the production migration
manifest and must not be applied to an active database
before deployment acceptance.

Full owner, migrator, runtime and auditor provisioning
remains pending.

Historical sandbox migrations remain unchanged.
Production migration and runtime activation remain blocked.
