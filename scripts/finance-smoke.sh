#!/bin/sh
# Run against a disposable Sandbox; this posts a USD 1 transfer.
set -eu
origin=${FWD_ORIGIN:-http://localhost:8080}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM

expect() {
    expected=$1
    shift
    actual=$(curl -sS --max-time 8 -o "$scratch/body" -w '%{http_code}' "$@")
    if [ "$actual" != "$expected" ]; then
        printf 'Expected HTTP %s, got %s\n' "$expected" "$actual" >&2
        cat "$scratch/body" >&2
        exit 1
    fi
}

expect 401 "$origin/v1/wallet"
expect 204 -X POST -H "Origin: $origin" -c "$scratch/cookies" "$origin/v1/sandbox/sign-in/web"
expect 200 -b "$scratch/cookies" "$origin/v1/wallet"
grep -q '"currency":"USD"' "$scratch/body"
grep -q '"currency":"EUR"' "$scratch/body"
expect 200 -b "$scratch/cookies" "$origin/v1/recipients/resolve?recipient=SandboxRecipient"
recipient=$(sed -n 's/.*"id":"\([^"]*\)".*/\1/p' "$scratch/body")
expect 201 -b "$scratch/cookies" -H "Origin: $origin" -H 'Content-Type: application/json' \
    -d "{\"recipientId\":\"$recipient\",\"amount\":\"1\",\"currency\":\"USD\"}" "$origin/v1/transfers/preview"
grep -q '"fee":"0.010000"' "$scratch/body"
preview=$(sed -n 's/^{"id":"\([^"]*\)".*/\1/p' "$scratch/body")
for attempt in first replay; do
    expect 200 -b "$scratch/cookies" -H "Origin: $origin" -H 'Content-Type: application/json' \
        -H "Idempotency-Key: smoke-$preview" -d "{\"previewId\":\"$preview\"}" "$origin/v1/transfers/confirm"
    cp "$scratch/body" "$scratch/$attempt"
done
cmp "$scratch/first" "$scratch/replay"
reference=$(sed -n 's/^{"reference":"\([^"]*\)".*/\1/p' "$scratch/body")
expect 200 -b "$scratch/cookies" "$origin/v1/activity?reference=$reference"
grep -q "\"reference\":\"$reference\"" "$scratch/body"
expect 200 -b "$scratch/cookies" "$origin/v1/receipt?reference=$reference"
cmp "$scratch/body" "$scratch/first"
expect 204 -X POST -H "Origin: $origin" -b "$scratch/cookies" "$origin/v1/session/logout"
expect 401 -b "$scratch/cookies" "$origin/v1/receipt?reference=$reference"
printf 'Sandbox financial HTTP smoke passed\n'
