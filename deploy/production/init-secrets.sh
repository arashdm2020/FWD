#!/usr/bin/env bash
# Initialize only a NEW dedicated secrets directory. Never overwrite keys.
set -Eeuo pipefail
umask 077
[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }
dir="${1:?absolute new secrets directory required}"
[[ "$dir" = /* && ! -e "$dir" ]] || { echo "Require a new absolute directory" >&2; exit 1; }
command -v openssl >/dev/null
install -d -m 700 "$dir" "$dir/db-passwords" "$dir/runtime"
install -d -m 700 -o 65532 -g 65532 "$dir/voucher-keys"
openssl rand -hex 32 > "$dir/db-passwords/owner"
password="$(cat "$dir/db-passwords/owner")"
printf 'postgres://fwd_owner:%s@postgres:5432/fwd_production?sslmode=disable\n' "$password" > "$dir/runtime/owner.dsn"
for id in consumer identity passkey merchant treasury voucher voucher_worker payout_worker telegram_worker webhook_worker; do
  openssl rand -hex 32 > "$dir/db-passwords/$id"
  password="$(cat "$dir/db-passwords/$id")"
  printf 'postgres://fwd_login_%s:%s@postgres:5432/fwd_production?sslmode=disable\n' "$id" "$password" > "$dir/runtime/$id.dsn"
done
unset password
openssl rand 64 > "$dir/voucher-keys/voucher-v1.key"
chown 65532:65532 "$dir/voucher-keys/voucher-v1.key" "$dir"/runtime/*.dsn
chmod 600 "$dir/voucher-keys/voucher-v1.key" "$dir"/runtime/*.dsn "$dir"/db-passwords/*
echo "Initialized infrastructure credentials. Back up the voucher key securely before release."
