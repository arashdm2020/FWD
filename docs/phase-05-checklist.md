# Phase 5 Sandbox evidence

| Requirement | Status and evidence |
| --- | --- |
| Manual IRR order, independent evidence and approval | Verified in PostgreSQL by TestManualRialDeposit. |
| USD preview, atomic wallet/quota/inventory holds, unknown recovery | Verified in PostgreSQL by TestManualRialDeposit. One configured synthetic route with zero network fee. Additional asset rows are inventory identifiers only. |
| Withdrawal UI | Implemented for preview, reservation and cancellation. Operation history and operator UX remain open. |
| Synthetic identity decision | Implemented for IR, TR and other fixture paths. Independent approval verified by TestSection44. Document collection and a complete UI are open. |
| Section 44 | Verified by TestSection44 on isolated PostgreSQL using balanced fixture reset journals and application services. The control equation is 100.450000 = 89.188120 + 1.436880 + 9.825000. |
| Production gates and remaining work | Open: full crypto/card routes, gas, policy changes and emergency controls, scheduled reconciliation, complete OpenAPI, focused browser and backup/restore. No real routes enabled. |

## Local verification of payout controls

- Migration 012 creates immutable policy versions and backfills dispatch intents for existing payouts with an executor. The upgrade fixture carries an unknown payout through the migration. Existing resolution paths stay available while new previews, reservations and dispatch are stopped.
- An executor stops the route with the current version and a reason. A different reviewer resumes it with the stop version and a reason. After resumption the customer must obtain a fresh preview for a new reservation. Exact preview retries return the stored result during a stop. A changed request under the same key returns a conflict.
- A cold physical PostgreSQL 17.6 Sandbox backup was archived after a clean shutdown and restored to a new disposable cluster with the API off. The source held the completed Section 44 fixture. Sorted row fingerprints agreed for ledger accounts, journals, ledger entries, payouts, payout inventory and payout evidence. A separately restored Sandbox key opened an active voucher through the service. Replaying a confirmed payout against the restored database left all six fingerprints unchanged. This drill did not exercise point-in-time recovery.
