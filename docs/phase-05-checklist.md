# Phase 5 Sandbox evidence

| Requirement | Status and evidence |
| --- | --- |
| Manual IRR order, independent evidence and approval | Verified in PostgreSQL by TestManualRialDeposit and TestManualCardReceipt. Chromium verified card display, upload, bank matching, approval and customer history in 360px Persian RTL. |
| USD preview, atomic wallet/quota/inventory holds, unknown recovery | Verified in PostgreSQL by TestManualRialDeposit. One configured synthetic route with zero network fee. Additional asset rows are inventory identifiers only. |
| Withdrawal UI | Implemented for preview, reservation, cancellation and buyer-scoped history in English and Persian. The operator UX remains open. |
| Synthetic identity decision | Implemented for IR, TR and other fixture paths. Independent approval verified by TestSection44. Document collection and a complete UI are open. |
| Section 44 | Verified by TestSection44 on isolated PostgreSQL using balanced fixture reset journals and application services. The control equation is 100.450000 = 89.188120 + 1.436880 + 9.825000. |
| Payout controls and replay | Migration 012 upgrades existing unknown payouts. Confirmed evidence replay has one financial effect. |
| Daily and on-demand reconciliation | Migration 013 and `TestManualRialDeposit` verify immutable reports, reviewer authorization, the Istanbul day boundary, and payout inventory drift. |
| §40–43 acceptance | Evidence in `TestManualRialDeposit`, `TestMerchantSandbox`, `TestFinancialIntegration`, and `TestUpgradePayoutDispatchIntent`. Simultaneous manual receipt approval, two USD 80 reservations with USD 100 route inventory, expired quotes, held principal during unknown outcomes, original quota attribution, and Sandbox isolation have targeted coverage. |
| Open Sandbox gates | Additional deterministic crypto routes, multiple events per TXID, shared bank settlement, native gas expense and multi-asset reservation, full role separation and operator UX, comprehensive reconciliation with correction tracking and complete OpenAPI parity. |
| Browser smoke | Chromium exercised English web sign-in at 1280px and simulated Telegram sign-in in Persian RTL at 360px. Both verified withdrawal preview, reserve, cancel, and no horizontal overflow. Unimplemented provider and operator paths remain open. |
| WP7 release gates | Live route and market approvals, key custody, production access, incident exercises including point-in-time recovery, audit, and operating evidence remain outside Sandbox acceptance. |

## Local verification of payout controls

- Migration 012 creates immutable policy versions and backfills dispatch intents for existing payouts with an executor. The upgrade fixture carries an unknown payout through the migration. Existing resolution paths stay available while new previews, reservations and dispatch are stopped.
- An executor stops the route with the current version and a reason. A different reviewer resumes it with the stop version and a reason. After resumption the customer must obtain a fresh preview for a new reservation. Exact preview retries return the stored result during a stop. A changed request under the same key returns a conflict.
- A cold physical PostgreSQL 17.6 Sandbox backup was archived after a clean shutdown and restored to a new disposable cluster with the API off. The source held the completed Section 44 fixture. Sorted row fingerprints agreed for ledger accounts, journals, ledger entries, payouts, payout inventory and payout evidence. A separately restored Sandbox key opened an active voucher through the service. Replaying a confirmed payout against the restored database left all six fingerprints unchanged. This drill did not exercise point-in-time recovery.


## Operator runbook

Apply migrations with the existing Sandbox migration command before starting the API. Migration 013 adds immutable reconciliation history and can be rolled forward independently of application restarts. On startup and each existing worker tick, the API checks whether a scheduled run exists for the current Europe/Istanbul date. A reviewer can run an additional report with `POST /v1/treasury/reconciliation` using the existing authenticated Sandbox session and origin. Each finding includes an account, payout, receipt, or route reference. Treat discrepancies as investigation records and preserve the original report.

For the demo, sign in with a Sandbox fixture, observe and approve the synthetic IRR credit with independent accounts, and preview and reserve the USD withdrawal. The executor records dispatch and its outcome. An independent reviewer resolves an unknown outcome only after matching the payout intent with the fixture evidence. During a route incident, stop the policy with the current version and a reason. Close the incident and resume with the reviewer account. Exact replay of the same confirmed outcome returns the stored payout.

For a cold restore drill, stop the disposable source PostgreSQL instance and archive its data directory. Back up the Sandbox voucher key separately with restricted permissions. Restore each into a fresh disposable destination with the API and dispatch worker off. Compare ordered ledger account, journal, entry, payout, inventory, and evidence rows. Load the restored Sandbox key, open an active voucher through the service, and repeat payout confirmation while verifying that ledger and inventory fingerprints remain identical.


### Payout expiry and history

Migration 014 adds the expired payout state and scheduler audit events. The existing Sandbox worker checks deadlines and releases eligible wallet, quota and inventory holds in one transaction. Expiry is limited to previews, liquidity waits and reservations without an executor or dispatch intent. A retry or restart leaves an already expired request unchanged. Submitting, submitted and unknown requests retain their holds for evidence-based resolution.

Customer history is available through the scoped payout API and withdrawal screen, including terminal state and any posted journal reference. The Sandbox web and Telegram fixtures use the same screen.

### Synthetic TRON USDT deposit

Migration 015 adds immutable orders, claims, fixture events, finality observations, and review outcomes. A dedicated destination binds each order to the receipt beneficiary. The quote snapshots the named 1:1 Sandbox fixture and six decimal places. The treasury evidence role records independent synthetic observations using the OpenAPI evidence endpoint. The treasury reviewer processes customer claims through the review endpoint. Order review matches the network, transaction, log index, allowlisted contract, beneficiary, native amount, execution outcome and finality. A finalized observation can follow an unfinalized one without replacing the original event.

The review transaction writes the external allocation, wallet journal, reviewer decision and outbox event together. The database uniquely constrains allocated network, TXID and event index. Exceptions retain the original claim and provider observation. The browser supports opening an order, filing a TXID and reading the status and journal reference in English web and Persian simulated Telegram sessions.

Open crypto cases include external recovery of an unfunded shortfall, and the remaining asset and network routes. Fixture observation time determines the late-receipt exception in this route. Provider receipt time and operator workflows must be completed for additional routes.

Migration 016 preserves existing claims and reviews as attempt 1. After an exception, the buyer can submit a corrected TXID against the current attempt. The reviewer must supply the attempt being reviewed. Concurrent corrections against the same version share one decision and a stale review cannot credit the replacement.

The evidence role can report an orphaned fixture event. Before credit, the reviewer records an orphaned receipt exception. After credit, the event is disputed and only the available portion of that receipt's USD exposure is held. An independent reviewer can reverse a fully held credit. This releases the exposure hold and posts the linked corrective journal and reversal outbox event in one transaction. Duplicate reversal requests return the existing journal reference. Partially covered exposure stays open for recovery and never triggers an unbacked debit.

Migration 017 records a buyer's exact consent for recovery shortfalls and one reviewed reinstatement per orphaned event. Reviewers cannot reverse a shortfall until the original exposure hold and the buyer's recovery hold cover the receipt. An unfunded shortfall remains disputed. The system does not create an overdraft or automatically collect unrelated balances. Buyer consent and review are bound to the event, and all prior allocation and reversal records are retained.

For a finalized TRON fixture event that returns to the chain, the evidence operator submits its synthetic block reference and a separate reviewer approves reinstatement. Before credit, this allows a corrected claim to be evaluated against the restored evidence. Before reversal, reinstatement releases the original and recovery holds. After reversal, it creates exactly one corrective journal linked to the reversal. Migration 018 preserves existing lifecycle records as cycle 1. Submit the next cycle with a new orphan report only after the previous cycle closes. Keep the same cycle on every retry, recovery consent and reviewer decision. Each reversal corrects the latest effective credit journal, and a reinstatement corrects its own cycle reversal. A cycle without a reversal releases its holds without posting.

Visa and Mastercard — Deferred by owner — خارج از محدودهٔ فعلی. Domestic manual card-to-card and associated bank settlement remain in overall Phase 5 scope.

Prior Section 44 and backup restore evidence was verified on `3e024098bf99399ca60952d21ea951a911d6a15c`. These drills were not repeated for migration 018.


### Iranian receipts scope

Phonatic automated verification and the Iranian gateway — Deferred by owner — pending provider approval. Operator deposit settings expose a reserved provider slot as pending approval and disabled. Provider identifiers and integration contracts are pending official documentation. Visa and Mastercard remain deferred by owner.

The active Sandbox acceptance path is manual card-to-card. Configure the synthetic destination with `FWD_SANDBOX_MANUAL_DEPOSIT_CARD`. Each order snapshots the destination card, IRR amount, quote and policy version. The buyer uploads a PNG or JPEG receipt with its bank transaction reference. A treasury evidence operator enters the independently observed reference, amount and destination card from the statement, with a reason. The reference is the canonical bank transaction identity and is unique across manual allocations within the brand. An independent reviewer records the decision. A credited order returns its journal reference in history. Existing fixture-only deposits keep their historical rules for Section 44.


### Direct Sandbox payout

Migration 020 adds wallet, quote, network fee and transaction-hash snapshots. Configure the optional direct fixture with `FWD_SANDBOX_PAYOUT_WALLET` and `FWD_SANDBOX_PAYOUT_SIGNING_KEY_FILE`. The latter points to a mode-0600 server-side file containing a 32-byte synthetic Ed25519 seed. The public wallet identifier must match the key. The only configured direct route is synthetic USDT on TRON with synthetic TRX as its native fee asset. Seed both inventory rows independently before attempting a withdrawal. The existing zero-fee Section 44 fixture remains available without the optional signer configuration.

The Sandbox node records independent receipts keyed by transaction hash. The service commits intent, signer address and expected hash before broadcast. On a timeout, reviewers consult the receipt for the same hash. They cannot dispatch again or release funds on missing evidence. Actual native fee usage is recorded and unused allowance returns to inventory. Wallet debit continues under the existing withdrawal-fee policy.

The node and quote interfaces are the integration boundaries for owner-supplied RPC and rate configuration. The in-process node uses fixture receipts only.

Migration 021 binds the optional offline TRON protocol mode to its token contract at quote time. Configure `FWD_SANDBOX_TRON_OFFLINE_SIGNING_KEY_FILE`, `FWD_SANDBOX_PAYOUT_WALLET` and `FWD_SANDBOX_TRON_TOKEN_CONTRACT` with synthetic fixtures. The mode builds a TRC20 transfer with synthetic TAPOS and deliberately historical timestamps, hashes protobuf raw data, signs with secp256k1, and verifies the recovered sender before recording a fixture receipt. TronWeb 6.2.0 offline vectors cover the TRX and TRC20 codecs. The Sandbox route can be configured as native TRX or USDT/TRON. Native TRX uses one inventory row for both principal and network expense. Its acceptance test covers principal-only inventory, combined funded inventory and receipt settlement.

Owner wiring remains open. A live TRON node adapter requires an owner-provided endpoint, server-side authentication reference, network identity, current TAPOS reference, verified asset contract, fee estimation and hash-based receipt lookup. The owner rate adapter requires the URL and credential reference plus the exact quote format, asset/currency pair, source, timestamp, expiry and rate units. Until supplied, the existing node and quote contracts use only local fixtures. Additional wallet and asset routes beyond TRON and non-parity conversion remain open.

### VPS acceptance handoff

| Item | Status |
| --- | --- |
| Native TRX, shared fee inventory, scoped payout queue, and native inventory reconciliation | Implemented. Compile, migrations, tests, build and browser acceptance are pending VPS. |
| Additional wallet and asset networks, complete corrective discrepancy workflow, and full operator-role and Telegram acceptance | Open. The existing simulated Telegram shares the customer journey; verify it on the VPS. |
| Owner RPC and owner rates | Owner dependencies. Supply RPC URL, chain identity, TAPOS, receipt and fee contracts, and secure auth reference. Supply rate URL, quote contract, asset units, expiry and auth reference. Sandbox owner mode fails closed when the URLs are missing or the live adapters are unavailable. |
| Iranian receipts | Manual card-to-card remains active. Automatic Phonatic and the Iranian gateway remain deferred pending provider approval. Visa and Mastercard remain deferred by owner. |

Prior offline signing and direct-payout evidence applies to `b5cf816d1ae1b2a5ceab76bd2ed94152907c82c4`. Prior Section 44 and backup evidence remains associated with the SHA recorded above. This handoff did not execute builds, tests, browser checks, Section 44 or restore.

#### Install, configure and run acceptance

Install Git, Docker Engine with Compose v2, Go 1.25.5, Node 24.24.0 with npm, curl and PostgreSQL 17 client tools. Use an authenticated Git session and a separate checkout. Compare the checked-out SHA with PR #5 before migration.

```sh
git clone --branch feature/phase-05-treasury-operations https://github.com/arashdm2020/FWD.git fwd-acceptance
cd fwd-acceptance
git rev-parse HEAD
go version
node --version
docker compose version
umask 077
export FWD_ENV=sandbox FWD_FIXTURE_AUTH=true FWD_ORIGIN=http://localhost:8080
export FWD_PAYOUT_MODE=sandbox FWD_DISABLE_PAYOUT_DISPATCH=true
docker run -d --name fwd-acceptance-db -p 127.0.0.1:55439:5432 \
  -e POSTGRES_DB=fwd -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17.6-alpine
export FWD_TEST_DATABASE_URL='postgres://postgres@127.0.0.1:55439/fwd?sslmode=disable'
export DATABASE_URL="$FWD_TEST_DATABASE_URL"
until pg_isready -d "$DATABASE_URL"; do sleep 1; done
go run ./backend/cmd/api migrate
go test -count=1 -v -run '^TestSection44$' ./backend/internal/finance
go test -count=1 ./...
npm --prefix web ci
npm --prefix web run typecheck
npm --prefix web run build
go build -o /tmp/fwd-vps-api ./backend/cmd/api
```

The loopback-only database uses disposable data. Keep any credentials or keys supplied by the owner outside the checkout and terminal logs. The dispatch switch applies to the running API; direct-payout integration tests bring their own in-process node with synthetic input. Confirm Section 44 wallets USD 19.988120 and USD 20.000000, vouchers USD 39.60 and USD 9.60, merchant treasury zero, and equation USD 100.450000 = USD 89.188120 + USD 1.436880 + USD 9.825000. Reconcile route inventory separately.

Run the API and frontend on loopback in separate terminals. Tunnel loopback over SSH for browser access.

```sh
export FWD_VOUCHER_KEY_FILE="$HOME/.local/state/fwd-acceptance/sandbox.key"
install -d -m 700 "$(dirname "$FWD_VOUCHER_KEY_FILE")"
FWD_ADDR=127.0.0.1:8081 /tmp/fwd-vps-api
# Another terminal, from the checkout:
(cd web && ./node_modules/.bin/vite preview --host 127.0.0.1 --port 8080)
# Once both are serving:
FWD_ORIGIN=http://localhost:8080 sh scripts/finance-smoke.sh
```

Use the English desktop web fixture and Persian simulated Telegram fixture at 360 px. Check manual IRR order/receipt/approval, quote and withdrawal history, payout queue permissions, and reconciliation findings. For a fully isolated operator demonstration, provision a separate synthetic Sandbox with a mode-0600 32-byte seed, the matching synthetic wallet and `FWD_SANDBOX_TRON_PAYOUT_ASSET=SIM-TRX` or `SIM-USDT`; set the synthetic contract for USDT only. Keep the owner adapters off. Record evidence and the exact SHA.

#### Restore drill with dispatch disabled

In a disposable source Sandbox, issue an active voucher and complete a fixture payout. Record the voucher ID and payout reference without writing voucher contents or signing keys into logs. Stop the source API and archive the source database while preserving it. Use a separate destination instance.

```sh
umask 077
export FWD_DISABLE_PAYOUT_DISPATCH=true
drill="$(mktemp -d)"
pg_dump --format=custom "$DATABASE_URL" >"$drill/fwd.dump"
install -m 600 "$FWD_VOUCHER_KEY_FILE" "$drill/sandbox.key"
docker run -d --name fwd-restore-db -p 127.0.0.1:55440:5432 \
  -e POSTGRES_DB=fwd_restore -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17.6-alpine
restored='postgres://postgres@127.0.0.1:55440/fwd_restore?sslmode=disable'
until pg_isready -d "$restored"; do sleep 1; done
pg_restore --exit-on-error --dbname="$restored" "$drill/fwd.dump"
for table in journals ledger_accounts ledger_entries sandbox_payouts sandbox_payout_inventory sandbox_payout_evidence; do
  psql -At "$DATABASE_URL" -c "SELECT to_jsonb(t) FROM $table t ORDER BY 1" | sha256sum
  psql -At "$restored" -c "SELECT to_jsonb(t) FROM $table t ORDER BY 1" | sha256sum
done
DATABASE_URL="$restored" FWD_VOUCHER_KEY_FILE="$drill/sandbox.key" FWD_ADDR=127.0.0.1:8081 /tmp/fwd-vps-api
```

Compare each fingerprint pair, open the active voucher using the restored key, and replay the authorized payout confirmation. Require the original payout reference and matching fingerprints before and after replay. Keep archive and key private. Record the verdict and SHA in the PR.
