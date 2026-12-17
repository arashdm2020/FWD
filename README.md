# FWD

FWD provides an English/Persian financial Sandbox for the browser and the Telegram Mini App host. Phase 2 adds posted USD and EUR balances, balance transfers, activity, and receipts. Phase 3 adds owner-scoped vouchers, split and transfer, external Claims, timely expiry refunds, and VIP status. The Sandbox makes no live identity, messaging or payment calls.

## Start the Sandbox

```sh
docker compose up --build
```

Open http://localhost:8080. Use **Continue on web** or **Simulate Telegram** to enter through two synthetic identities linked to the same account. The Telegram simulation exercises the viewport, safe areas and back navigation without loading a remote SDK. When supplied by a host, the Telegram WebApp bridge provides host theme, viewport, safe area and BackButton events. Phase 1 does not verify real Telegram credentials.

Compose waits for PostgreSQL, applies transactional migrations and serves the UI and API on the same loopback origin. The named database volume persists across ordinary stops and starts. A second migration run skips recorded versions. If you change the port, set both `FWD_PORT` and `FWD_ORIGIN` consistently. Use the configured hostname exactly. The example database credentials are intended solely for the isolated Compose database.

## Try a Sandbox transfer

1. Sign in, open Home and show the balances. On a fresh database the sender has USD 250 and EUR 120 available.
2. Choose **Send**, resolve `@SandboxRecipient`, and verify the name and stable account ID. Enter USD 100 and review the preview.
3. Confirm to post a USD 101 debit from the Standard sender, a USD 100 credit to the recipient, and USD 1 in fee revenue. Open the receipt or search by its reference under Activity. On a fresh database the sender’s USD balance falls to USD 149. Restarting the Sandbox preserves that balance.

The recipient is a trusted VIP fixture. There is no recipient sign-in or tier-switch control. The VIP balance transfer rate is 0.1%, exercised in the integration test. The preview expires after five minutes. Confirmation retries reuse the same idempotency key and recover the original committed receipt.

## Financial boundaries

The ledger stores integer millionths and the API uses decimal strings. PostgreSQL seals balanced journals, updates account projections, and commits transfers, durable results and outbox records together. Runtime funds holds can be reserved, captured or released internally without external dispatch. Monthly issuance and withdrawal reservations are measured against their USD basis and resolve in the original Europe/Istanbul month. The policies cap unverified issuance at USD 500 and external withdrawals at USD 200 or USD 15,000 based on verification. The verified issuance route requires an explicit policy. P2P uses no issuance or withdrawal quota.

The Go service derives environment and brand from server configuration and hashes session tokens before storage. Sessions expire in 20 minutes. The HTTP Sandbox uses an HttpOnly SameSite=Strict cookie, with Secure enabled for HTTPS origins. State-changing requests require the exact configured Origin. The server refuses to start in production until real identity providers are implemented. Browser language preferences persist locally. The profile API reports the seeded account default.

## Checks

Run these from the repository root with Go 1.25.5 and Node 24.24.0:

```sh
test -z "$(gofmt -l backend db)"
go test ./...
(cd web && npm ci && npm run typecheck && npm run build)
```

Set `FWD_TEST_DATABASE_URL` to an empty disposable PostgreSQL database to include migration upgrade, tenant isolation, posting, idempotency and hold tests. CI supplies a dedicated database. After Compose startup, verify the HTTP and production configuration paths with:

```sh
sh scripts/smoke.sh
# This optional check posts a synthetic USD 1 transfer in a disposable Sandbox.
sh scripts/finance-smoke.sh
```

See [OpenAPI](api/openapi.yaml) for the API contract. Phase 4 adds Sandbox merchant checkout and service treasuries. External funding and payouts remain outside this release.

## Sandbox voucher lifecycle

Open **Vouchers** with the default Sandbox account. On a fresh database, issue a USD 100 Standard voucher and split it with weights `70,30`. The parent retires and the children hold USD 69.30 and USD 29.70. The issuer’s wallet debits USD 100 at issue. At split, the outstanding voucher control liability falls to USD 99 and fee revenue rises by USD 1.

Use **Send voucher** to preview a named recipient and fee source. **Send for acceptance** reserves the voucher until the recipient accepts, declines, or the offer expires. To exercise external Claim, reveal a child after confirming the Sandbox step-up, sign out, use **Sign in as demo recipient**, and enter the code under **Inbox**. Sign back in as the sender to review and authorize the Claim. Only the recipient can reveal the replacement. The former code is retired.

Card acquiring, live cash-out and external notifications are outside this Sandbox. Scheduled notices are persisted and delivered to the Sandbox inbox. A voucher ceases to spend at expiry. Its beneficiary can request a fee-free wallet refund until the 168-hour deadline. Restricted timely requests stay pending for authorized review. Unclaimed amounts stay in the voucher liability.

Migrations 005 and 006 preserve existing wallets and seed only voucher policies, system accounts and membership fixtures. Compose persists the locally generated lookup and wrapping keys in the `voucher-keys` named volume. A direct API run uses the gitignored `.fwd/sandbox.key` by default. Use `FWD_VOUCHER_KEY_FILE` to select another private path and retain the same key with its database. Keep raw codes and key files out of logs, version control, and receipts.

The Sandbox recipient has an independent VIP fixture. The membership screen shows configured 3, 6 and 12 month terms. Purchase is unavailable because approved prices and funding policy have not been supplied. Internal reviewed grants and settlement evidence support overlapping terms, qualified net turnover and linked reversals. The two demo personas do not generate independently reviewed turnover.

## Sandbox merchant checkout

1. Start the stack with `docker compose up --build`. In the browser sign in as **demo merchant**, select **Sandbox Books**, and create a USD 37 order with a unique merchant order number. Keep the FWD checkout URL.
2. Sign out, enter as the customer, and issue a USD 100 Standard voucher. Reveal it with Sandbox step-up and enter it only at the FWD checkout URL. Review the service and USD 63 voucher change, then confirm.
3. Return to the merchant workspace and capture the authorized order. The merchant response exposes its reference, USD 37 price, USD 0.555 fee and USD 36.445 treasury credit. Only the buyer sees the replacement.
4. Request a USD 37 refund. The system reserves USD 36.445 and reports a USD 0.555 shortfall. In **Treasury**, post USD 0.555 using a unique synthetic evidence ID. The buyer receives USD 37 once. The service closes at zero, the USD 63 voucher remains, and checkout revenue remains USD 0.555.

**Sandbox Studio** has a separate treasury, credentials, orders and webhook history. It permits partial refunds. The demo reviewer can approve turnover for an already settled Books purchase, and has read-only access to Studio. Related-party purchases, excessive daily purchases and repeated small-change conversions are blocked by Sandbox rules.

### Server-to-server integration

Use [the OpenAPI contract](api/openapi.yaml). The merchant manager can issue scoped Sandbox keys, rotate them or revoke them in **API keys**. Issuance and rotation reveal the new secret once. Use only a local backend process environment. In Bash, use `read -rs FWD_MERCHANT_KEY; export FWD_MERCHANT_KEY` to enter it without echoing it. Unset it when finished.

```sh
go run ./backend/cmd/merchant-sim order order-37 USD 37
# Confirm the corresponding order in FWD as the buyer.
go run ./backend/cmd/merchant-sim capture ORDER_ID
go run ./backend/cmd/merchant-sim treasury
go run ./backend/cmd/merchant-sim receipt TR-REFERENCE
```

The simulator calls the same Bearer-authenticated API as an integration partner and accepts only a loopback origin. Production integrations require HTTPS and a later release decision. For an uncertain response, look up the client operation ID or use the original operation ID, idempotency key and payload. For batches, reuse the original ordered envelope and optionally set `retryFailed=true`. A successful item is never redispatched. Pending refund or settlement status advances separately.

### Sandbox treasury and delivery rules

Policy v1 deducts the 3.7% treasury issuance or exit fee from the quoted gross. Issuance debits gross and credits the recipient's new voucher for net. A settlement request holds gross and shows the quoted fee. It neither dispatches funds nor recognizes that fee. Cancellation releases the hold and allows queued refunds to take priority. The statement reconciles inception-to-date journal lines and shows refund and settlement reserves separately. Sandbox purchases count toward VIP only after independent review of settled evidence, with linked reversals for completed refunds.

Each service sends events only to its controlled local inbox. HMAC-SHA256 covers `UnixSeconds.eventUUID.rawBody` with a versioned service/destination key. The receiver validates scope, version and five-minute clock skew and deduplicates by consumer and event. A replay retries delivery with a fresh signature and the original event ID. An expired worker lease is recoverable. Review attempts in **Webhook history**.

Migrations 007 and 008 add service and checkout tables, role fixtures, and zero-balance treasury accounts. They preserve prior wallets and voucher liabilities. No external settlement adapter, live webhook endpoint, payment provider or funded VIP purchase is enabled.

## Phase 5 work in progress

The Sandbox manual rial deposit slice accepts a canonical IRR integer and uses
a fixed synthetic quote of IRR 800,000 per USD. Open **Manual deposit** as a
customer. In **Deposit review**, the demo merchant can simulate bank evidence
and the separate demo reviewer can approve or reject it. Approval posts
a USD wallet credit exactly once. The reconciliation API reports observed and
allocated rial and a fixed IRR 1,000,000 stress scenario.

Still open: route eligibility and verification, crypto and processor assets,
native inventory and gas, withdrawals and settlement dispatch/recovery, versioned
operator policies, scheduled reconciliation, integrated acceptance and restore
drills. This branch is a partial Sandbox implementation.

A partial USD payout slice is available at `POST /v1/treasury/payouts/preview` (session, idempotency key, decimal `amount` and synthetic `SIM-` destination) and `POST /v1/treasury/payouts/progress` (session, `id`, `action`). Preview holds nothing. The owner can reserve or cancel before dispatch. The demo executor can record dispatch, submission or uncertainty. The separate reviewer can register simulated definitive evidence. This fixture uses SIM-USDT on TRON at 1:1 with zero network expense. Other inventory records do not enable routes.

See the [Phase 5 completion checklist](docs/phase-05-checklist.md) for the
isolated Section 44 test and remaining Sandbox release work.
