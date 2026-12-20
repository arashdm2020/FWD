# Merchant integration

The production contract is in `api/production/merchant.openapi.json`.
The existing `api/openapi.yaml` describes the merchant Sandbox and uses
separate credentials and endpoints. Production financial activation remains
disabled until release acceptance.

Store the bearer credential on the merchant server in a private file.
Never embed it in a browser, log it or send it to a different origin.
Create an invoice with a stable operation ID, order key and idempotency key.
The example defaults to a dry run. Passing `--send` submits a real request
when production is enabled. Keep the same identifiers on retries and query
`GET /v1/merchant/operations/{operation}` after an uncertain outcome.
The customer confirms the invoice in the Mini App. The merchant then reads
the authorization ID and submits a redemption with a new operation and
idempotency key. Verify signed webhooks and deduplicate event IDs as described
in `docs/production-release.md`.

Merchant treasury withdrawals use `POST /v1/merchant/withdrawals` with
`operationId`, `amount` and `currency`. The amount is a decimal string.
The response includes the settlement ID and the fee. A held settlement
requires independent review and external evidence. Before review begins,
`POST /v1/merchant/withdrawal-cancel` accepts a new operation ID and the
settlement ID. Use a distinct idempotency key for each new intent and reuse
that key with the identical body when retrying an uncertain request.
