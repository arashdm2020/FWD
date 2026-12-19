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

## Production transfer authorization

The transfer authorization candidate introduces:

- Production-only transfer journal structure validation.
- Mandatory binding to a unique transfer preview.
- Sender and recipient account ownership validation.
- Currency, principal, fee and total validation.
- Deferred economic consistency checks before commit.
- Rejection of fee-funded and self-directed transfers.

Validated against the complete 20-migration production
foundation on isolated PostgreSQL 17.

Regression test:
db/security/tests/transfer-authorization.sql

Acceptance results:

- Missing preview: rejected.
- Fee account debit: rejected.
- Preview amount mismatch: rejected.
- Self-transfer: rejected.
- Unbalanced journal: rejected.
- Valid transfer: accepted.
- Direct balance mutation: denied.
- Ledger conservation: verified.
- Disposable fixture rollback: verified.

Remaining security requirements:

- Independent active fee policy enforcement.
- Preview creation and expiry authorization.
- Authenticated actor binding.
- Operation-specific posting privileges.
- Removal of unrestricted runtime journal creation.
- Protection against alternate journal-kind abuse.
- Restricted-role HTTP integration acceptance.

These controls are not yet a complete production
financial authorization boundary.

Production deployment remains prohibited until
the remaining requirements are satisfied.

## Operation-specific transfer execution

Production wallet transfers use a dedicated
SECURITY DEFINER execution boundary:

public.execute_wallet_transfer(text,uuid,text)

The execution principal is fwd_transfer_executor,
a restricted NOLOGIN role.

The runtime supplies the original session token,
preview identifier and idempotency key.

The database independently derives the actor,
validates preview ownership, checks financial policy,
locks the relevant accounts and posts the transfer.

Journal creation, ledger entries, transfer binding,
operation result and outbox insertion are atomic.

Validated on disposable PostgreSQL 17 with the
complete production foundation.

Acceptance:

- Invalid session rejection.
- Foreign preview rejection.
- Direct journal creation denial.
- Direct reservation mutation denial.
- Authorized transfer execution.
- Identical idempotent retry.
- Idempotency conflict rejection.
- Consumed preview rejection.
- Atomic posting and ledger conservation.
- Complete fixture rollback.

Regression test:
db/security/tests/transfer-executor.sql

Remaining requirements:

- Go receipt contract compatibility.
- Reference format compatibility.
- Production runtime identity permissions.
- Authorized preview creation.
- Session token logging protection.
- Concurrent execution acceptance.
- Independent negative financial policy tests.
- Authenticated HTTP integration.

Production deployment remains prohibited.
