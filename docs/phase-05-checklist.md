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

Migration 021 binds the optional offline TRON protocol mode to its token contract at quote time. Configure `FWD_SANDBOX_TRON_OFFLINE_SIGNING_KEY_FILE`, `FWD_SANDBOX_PAYOUT_WALLET` and `FWD_SANDBOX_TRON_TOKEN_CONTRACT` with synthetic fixtures. The mode builds a TRC20 transfer with synthetic TAPOS and deliberately historical timestamps, hashes protobuf raw data, signs with secp256k1, and verifies the recovered sender before recording a fixture receipt. TronWeb 6.2.0 offline vectors cover the TRX and TRC20 codecs. TRX native transfer is codec-only; the current integrated payout route is still USDT/TRON.

Owner wiring remains open. A live TRON node adapter requires an owner-provided endpoint, server-side authentication reference, network identity, current TAPOS reference, verified asset contract, fee estimation and hash-based receipt lookup. The owner rate adapter requires the URL and credential reference plus the exact quote format, asset/currency pair, source, timestamp, expiry and rate units. Until supplied, the existing node and quote contracts use only local fixtures. Additional wallet/asset routes, native TRX payout inventory accounting and non-parity conversion remain open.
