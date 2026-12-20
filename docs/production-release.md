# Production release procedure

## Current activation status

The default API entrypoint remains identity-only in production. A separate
financial entrypoint requires a signed, expiring release authorization and
is disabled by default. Passing
foundation acceptance verifies the contracts actually included in the test
suite. It does not authorize activation of the treasury, merchant, voucher
transfer, refund, administrative or other incomplete production operations.

The working branch is `feature/production-readiness`. Never apply its
candidate SQL contracts to the operational database while either production
guard is closed. Sandbox remains a merchant integration environment.

## Isolated acceptance

On a Docker-capable developer host, from a clean checkout of the candidate:

```bash
bash scripts/production-acceptance.sh
```

The script creates a uniquely named PostgreSQL container and Docker network.
It does not publish ports, read the operational environment, mount existing
database volumes or use production credentials. It runs Go packages with
separate test databases, validates the production foundation, applies bootstrap
and security contracts, verifies their regressions, exercises the restricted
HTTP adapter, builds both images and tests backups, restore and isolated
startup. Test fixtures are restricted to disposable databases.

## Configuration and migration ordering

Before an authorized operational release:

1. Record the exact tested commit and image digests. Inventory the existing
   production Compose project, reverse proxy routes, secrets and database
   roles. Do not overwrite the merchant Sandbox or unrelated VPS services.
2. Confirm that the release implements all approved operations and that
   production startup validates their configuration and database contracts.
   The current identity-only mode is explicitly insufficient.
3. Provision separate production database credentials for schema migration,
   application runtime, restricted financial executors and audited operations.
   The voucher expiry/refund and review roles and treasury review role are
   separate from the consumer runtime. Do not grant their membership to it.
   Executing integration tests requires none of these credentials.
4. Supply the Telegram bot token through `FWD_TELEGRAM_BOT_TOKEN_FILE`, with
   runtime-readable private file permissions. Use the configured production
   origin `https://fwd.foxwd.tech` and bot `@vchapp`.
   Keep voucher keyring versions, provider credentials and signing keys out
   of the repository and ordinary logs. Preserve all versions required to
   decrypt or locate outstanding codes.
5. Provision approved versioned fee, FX, treasury, liquidity and route
   policies. Unavailable provider routes must remain disabled. Never seed
   production with synthetic balances or FX quotes.
6. Apply the complete, reviewed production manifest through the migration
   principal in its declared order. The current foundation order is in
   `db/migrations/production_foundation.go`. Apply approved financial and
   voucher bootstrap before dependent execution contracts.
   The existing security contract order is maintained in
   `scripts/production-acceptance.sh`. This script is an acceptance harness,
   not the operational migrator. Candidate contracts (including the native-asset ledger and IRR evidence/settlement) must be incorporated
   into a verified, versioned deployment migration before release.
7. Validate schema ownership, role membership and grants, immutable history,
   journal posting, reservation and liability conservation using the real
   restricted runtime role. Ensure `fwd_runtime` cannot mutate balances or
   create arbitrary postings.

## Backup and operational rollout

Before any database change, stop new financial writes using the approved
maintenance procedure, drain workers, reconcile pending operations and record
external settlement identifiers. Capture an encrypted PostgreSQL custom
format backup, cluster-wide role definitions and versioned secret/keyring
backups separately. Restrict access, checksum the backups and prove recovery
to a separate database. Never print secrets or include them in Git.

Build and deploy only tested image digests to the dedicated FWD production
Compose project. Keep traffic away from the candidate until health and
readiness pass and startup guards confirm the complete execution contract.
Verify the HTTPS route, Telegram authentication, database role, capability
flags, reconciliation and audit stream. Do not use real payments in acceptance.

## Rollback

If readiness or accounting checks fail, remove public access and pause
financial writers and dispatchers. Preserve journals, outbox events, provider
identifiers and current database evidence. Roll back API and web images only
when the schema remains compatible with the previous tested versions.
Otherwise restore into a separate database and reconcile every operation
committed after the backup before an authorized cutover. Do not restore a
stale backup over an active ledger or replay an external settlement blindly.

No provisional contract or successful isolated build is sufficient to enable
production financial operations.

## Candidate integrations

The Telegram navigation webhook is registered only when
`FWD_TELEGRAM_WEBHOOK_SECRET_FILE` points to a private file containing a
32–256 character Telegram webhook secret. Configure Telegram's setWebhook
with the same secret and the HTTPS `/telegram/webhook` URL through a
secret-aware operator process. Never include the bot token in URLs recorded
by shell history or logs. Mini App authentication still validates initData.

The merchant delivery worker is disabled by default. Its image entrypoint
can be overridden with `fwd-webhook-worker` after provisioning a dedicated
database login authorized to assume `fwd_merchant_delivery_worker`.
Mount its private connection string as `FWD_WEBHOOK_DATABASE_URL_FILE`.
Set `FWD_WEBHOOK_WORKER_ENABLED=true` and mount the operator-controlled
`FWD_WEBHOOK_DESTINATIONS_FILE` JSON array. Each entry contains serviceId,
destination (the registered endpoint identifier), keyVersion, url and
keyFile. Keys are raw bytes, at least 32 bytes, mounted separately. URLs must
use HTTPS on port 443. Redirects and non-public resolved addresses are
rejected. Receivers must verify the HMAC over timestamp, event ID and exact
body, enforce a timestamp window and deduplicate event IDs. Retain old key
versions until their deliveries drain. No worker should be enabled before
endpoint ownership and key distribution have been verified.

## Passkey verifier

Apply `production-passkeys.sql` after the voucher runtime boundary.
Provision a dedicated PostgreSQL LOGIN with NOINHERIT and membership solely
in `fwd_passkey_service`. It must have no elevated attributes or other role
memberships. Mount its connection string in a private regular file and set
`FWD_PASSKEY_DATABASE_URL_FILE`. The service assumes the restricted role on
each connection. Keep this credential separate from the API runtime login.

Initial enrollment requires an independently verified, short-lived
`production_passkey_enrollments` authorization inserted by an authorized
offline operator for the exact user's session digest. Record the approval
reference; never authorize enrollment solely from possession of a Telegram
session. Enrollment authorization is consumed on successful registration.
Thereafter a user-verified WebAuthn assertion grants two minutes of voucher
disclosure access for that session. Recovery and replacement require another
independently verified offline authorization. Devices without WebAuthn
support cannot disclose codes. Financial mode remains disabled.

## Atomic candidate installer

The release image includes `fwd-production-migrate`. Supply the dedicated
migration principal's connection string as a private regular file readable by
the container user, referenced by `FWD_MIGRATION_DATABASE_URL_FILE`.
Use `fwd-production-migrate --check` for a read-only checksum check.
Use `fwd-production-migrate --install` only against a fresh, empty database
after the backup and role review above. Installation runs the pinned schema,
bootstrap and security contracts in one transaction. Repeating it verifies
the existing manifest. Cluster-level role names must be available or match
the expected restricted roles. A partial or changed manifest is rejected.

The installer currently supports fresh installations and verification of the
same manifest. It deliberately refuses upgrades to a different manifest.
Existing databases require a separately reviewed incremental migration and
restore test. The installer does not enable the API, provider dispatch or
production financial startup. Never use it to overwrite an existing ledger.

## Restricted service preflight

The image includes `fwd-production-preflight`, which verifies the manifest,
restricted login boundaries, service assembly and in-process health checks.
It starts no listener. Set `FWD_ENV=production`, `FWD_PRODUCTION_MODE=identity-only`,
`FWD_FIXTURE_AUTH=false`, and `FWD_ORIGIN=https://fwd.foxwd.tech`.
Mount private regular files (mode 0600, readable by UID 65532) for
`FWD_CONSUMER_DATABASE_URL_FILE`, `FWD_IDENTITY_DATABASE_URL_FILE`,
`FWD_PASSKEY_DATABASE_URL_FILE`, `FWD_MERCHANT_MANAGEMENT_DATABASE_URL_FILE`,
`FWD_TREASURY_REVIEW_DATABASE_URL_FILE`, and
`FWD_VOUCHER_REVIEW_DATABASE_URL_FILE`. Each must use a distinct dedicated
NOINHERIT login with only its corresponding restricted role. All must target
the same database. Provide the Telegram bot token and webhook secret via
their respective private files. Mount voucher keys under
`FWD_VOUCHER_KEY_DIRECTORY` as `voucher-vN.key` and configure
`FWD_VOUCHER_KEY_VERSIONS` and `FWD_VOUCHER_KEY_ACTIVE`.

The preflight is not a public release switch. The default API entrypoint
still runs identity-only mode. External settlement routes require independently
provisioned policies, liquidity and verified provider evidence. Keep
dispatchers disabled until the operational release is authorized. Use
`fwd-voucher-worker` and `fwd-payout-expiry-worker` with dedicated private
credentials in `FWD_VOUCHER_WORKER_DATABASE_URL_FILE` and
`FWD_PAYOUT_EXPIRY_DATABASE_URL_FILE` respectively. The Telegram worker uses
`FWD_TELEGRAM_DELIVERY_DATABASE_URL_FILE` and must be explicitly enabled.

## Financial release entrypoint

The image contains `fwd-production-api`. It refuses to listen unless
`FWD_PRODUCTION_RELEASE_ENABLED=true`, `FWD_PRODUCTION_MODE=financial-release`,
all restricted services and the installed manifest validate, and the offline
release authorization verifies. The authorization expires at its stated
deadline and the listener stops. Keep the default image entrypoint until the
independent release decision is recorded.

Run `fwd-production-api --manifest-digest` inside the exact image to obtain
the embedded manifest digest. Hash the executable itself with SHA-256 in
that image. The offline release authority signs the exact authorization JSON
bytes with Ed25519. The JSON contains `buildSha256`, `manifestSha256`,
`origin`, `notBefore`, `expiresAt`, and an `evidence` object with SHA-256
digests for product, engineering, finance, security, operations and market.
These identify retained, independently reviewed evidence for the exact build.
Use RFC 3339 UTC timestamps and lowercase hexadecimal digests.

Mount the document as `FWD_RELEASE_AUTHORIZATION_FILE`, the base64 signature
as `FWD_RELEASE_SIGNATURE_FILE`, and the trusted base64 public key as
`FWD_RELEASE_PUBLIC_KEY_FILE`. Protect the public key's integrity through
deployment configuration controlled independently of the application.
Never mount the signing key in the application. An authorization is not
evidence of provider approval by itself. Review route-specific approvals,
liquidity, custody limits, monitoring and recovery evidence before signing.
Do not enable a route whose approvals have expired.

The release entrypoint does not start delivery or expiry workers. Deploy
each required worker separately using its dedicated role, monitor its
health and verify its recovery behavior before opening traffic. Disable
public traffic and stop financial workers on revocation or incident.

## Treasury intake risk snapshots

New IRR and crypto orders require a current, independently approved valuation
in `production_treasury_risk_snapshots`. Provision snapshots through the
offline migration/operations principal, never through the runtime role.
Amounts are integer USD micro-units. The approved valuation must include
existing obligations and outstanding commitments as of `as_of`, using
documented asset valuations, haircuts and stress assumptions. Set a bounded
`intake_budget_usd` and validity period. The executor reserves every new
order against the smaller of this budget and stressed coverage headroom.
Expired orders remain counted until a new approved valuation accounts for
them. A zero budget stops new intake. Existing orders can still be reviewed.
Snapshot versions and reservations are immutable. Reconcile outstanding
commitments and native holdings independently before publishing a new version.
The treasury panel exposes the current budget and reservation totals.

## Financial policy publication

A finance administrator proposes limits and an optional EUR quote in the
financial policy panel. A different finance administrator must approve the
proposal. Publication checks both expected versions and atomically archives
the previous financial policy. Standard and VIP transfer rates remain 1% and
0.1%, and the split base remains 1%. Without a verified EUR quote the
published policy supports USD only. No promotional campaign is enabled by
this procedure. Review limits and FX validity before approval.

## Identity review and evidence

KYC submissions reference an independently controlled encrypted evidence store.
Risk reviewers must verify the evidence and supply its stable, 32-byte keyed
identity fingerprint as 64 lowercase hexadecimal characters when approving.
The evidence system must derive the fingerprint from a canonical verified
person identifier, consistently across document replacements and accounts.
Do not use a raw document number, an unkeyed hash, or a browser-generated value.
The application records the fingerprint and prevents reuse by another wallet,
including after verification is revoked. Rejection must omit the fingerprint.
Only authorized reviewers should access evidence references. Retain the identity
binding under the applicable retention policy and coordinate key rotation with
the evidence system to preserve duplicate detection. Keep approvals disabled
until this evidence workflow and retention policy have been validated.

For an evidence authority without an existing fingerprint service, the offline
`backend/cmd/identity-fingerprint` utility derives the same brand-scoped
HMAC-SHA256 fingerprint from an exact canonical identifier. Run it on the
trusted evidence host with `-key-file`, `-subject-file` and `-output-file`.
The key is exactly 32 random bytes. The subject file contains 1–256 exact
canonical bytes, with no implicit whitespace normalization. Both inputs must
be private regular files. The output is a new mode-0600 file containing the
lowercase fingerprint. Keep the key and canonical identifiers off the API
host. Use a single authoritative canonical person namespace across document
types. Changing the key or namespace requires a reviewed migration of all
existing bindings. Remove temporary files according to the retention policy.

## Standard initial release

VIP membership, administration, issuance and preferential fees are deferred.
Production resolves all tiers to Standard. Database triggers reject production
VIP grants and voucher mutations. Historical records remain available for
authorized investigation. Standard transfers retain the 1% rate.

The private Compose file uses a separate Sandbox project and binds port
18080 to loopback. Supply a URL-safe random FWD_PRIVATE_DB_PASSWORD privately.
Use docker compose -f compose.private.yaml up --build -d on the target host.
The private stack uses synthetic identities and disables payout dispatch.
Production installation and external financial routes remain subject to the
release procedure above.
