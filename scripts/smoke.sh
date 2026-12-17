#!/bin/sh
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
        exit 1
    fi
}

expect 200 "$origin/healthz"
expect 200 "$origin/readyz"
expect 200 "$origin/v1/meta"
expect 401 "$origin/v1/me"
expect 403 -X POST -H "Origin: https://invalid.example" "$origin/v1/sandbox/sign-in/web"
for channel in web telegram; do
    expect 204 -X POST -H "Origin: $origin" -c "$scratch/cookies" "$origin/v1/sandbox/sign-in/$channel"
    expect 200 -b "$scratch/cookies" "$origin/v1/me"
    grep -q '"username":"SandboxDemo"' "$scratch/body"
    cp "$scratch/body" "$scratch/$channel"
    expect 204 -X POST -H "Origin: $origin" -b "$scratch/cookies" "$origin/v1/session/logout"
    expect 401 -b "$scratch/cookies" "$origin/v1/me"
done
cmp "$scratch/web" "$scratch/telegram"

if [ -n "${FWD_TEST_API_BIN:-}" ]; then
    if FWD_ENV=production FWD_FIXTURE_AUTH=true "$FWD_TEST_API_BIN" >"$scratch/production" 2>&1; then
        exit 1
    fi
else
    if docker compose run --rm --no-deps -e FWD_ENV=production -e FWD_FIXTURE_AUTH=true api >"$scratch/production" 2>&1; then
        exit 1
    fi
fi
grep -q 'fixture authentication is forbidden in production' "$scratch/production"
printf 'Sandbox HTTP and production fixture rejection passed\n'
