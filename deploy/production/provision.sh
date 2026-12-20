#!/bin/sh
set -eu
umask 077
export PGHOST=postgres PGUSER=fwd_owner PGDATABASE=fwd_production
PGPASSWORD="$(cat /run/fwd/passwords/owner)"
export PGPASSWORD
for id in consumer identity passkey merchant treasury voucher voucher_worker payout_worker telegram_worker webhook_worker; do
  value="$(cat "/run/fwd/passwords/$id")"
  case "$value" in *[!0-9a-f]*|'') echo "Invalid generated database password" >&2; exit 1 ;; esac
  [ "${#value}" -eq 64 ] || exit 1
  name="$(printf '%s' "$id" | tr '[:lower:]' '[:upper:]')"
  export "FWD_ROLE_${name}_PASSWORD=$value"
done
exec psql -X -q -v ON_ERROR_STOP=1 -f /opt/roles.sql
