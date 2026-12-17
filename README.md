# FWD

Phase 1 provides a local identity Sandbox and a shared English/Persian interface for the browser and the Telegram Mini App host. All balances, vouchers and receipts are read-only examples. The Sandbox makes no live identity, messaging or payment calls.

## Start the Sandbox

```sh
docker compose up --build
```

Open http://localhost:8080. Use **Continue on web** or **Simulate Telegram** to enter through two synthetic identities linked to the same account. The Telegram simulation exercises the viewport, safe areas and back navigation without loading a remote SDK. When supplied by a host, the Telegram WebApp bridge provides host theme, viewport, safe area and BackButton events. Phase 1 does not verify real Telegram credentials.

Compose waits for PostgreSQL, applies transactional migrations and serves the UI and API on the same loopback origin. The named database volume persists across ordinary stops and starts. A second migration run skips recorded versions. If you change the port, set both `FWD_PORT` and `FWD_ORIGIN` consistently. Use the configured hostname exactly. The example database credentials are intended solely for the isolated Compose database.

The Go service derives environment and brand from server configuration and hashes session tokens before storage. Sessions expire in 20 minutes. The HTTP Sandbox uses an HttpOnly SameSite=Strict cookie, with Secure enabled for HTTPS origins. State-changing requests require the exact configured Origin. The server refuses to start in production until real identity providers are implemented. Browser language preferences persist locally. The profile API reports the seeded account default.

## Checks

Run these from the repository root with Go 1.25.5 and Node 24.24.0:

```sh
test -z "$(gofmt -l backend db)"
go test ./...
(cd web && npm ci && npm run typecheck && npm run build)
```

Set `FWD_TEST_DATABASE_URL` to an empty disposable PostgreSQL database to include the migration and tenant isolation test. CI supplies a dedicated database. After Compose startup, verify the HTTP and production configuration paths with:

```sh
sh scripts/smoke.sh
```

See [OpenAPI](api/openapi.yaml) for the API contract. Wallets, ledger entries, voucher mutations and payments belong to later phases.
