# Phase 5 Sandbox evidence

| Requirement | Status and evidence |
| --- | --- |
| Manual IRR order, independent evidence and approval | Verified in PostgreSQL by TestManualRialDeposit. |
| USD preview, atomic wallet/quota/inventory holds, unknown recovery | Verified in PostgreSQL by TestManualRialDeposit. One configured synthetic route with zero network fee. Additional asset rows are inventory identifiers only. |
| Withdrawal UI | Implemented for preview, reservation and cancellation. Operation history and operator UX remain open. |
| Synthetic identity decision | Implemented for IR, TR and other fixture paths. Independent approval verified by TestSection44. Document collection and a complete UI are open. |
| Section 44 | Verified by TestSection44 on isolated PostgreSQL using balanced fixture reset journals and application services. The control equation is 100.450000 = 89.188120 + 1.436880 + 9.825000. |
| Production gates and remaining work | Open: full crypto/card routes, gas, policy changes and emergency controls, scheduled reconciliation, complete OpenAPI, focused browser and backup/restore. No real routes enabled. |
