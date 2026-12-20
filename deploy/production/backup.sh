#!/usr/bin/env bash
# Encrypt backups directly from PostgreSQL; never write a plaintext dump.
set -Eeuo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
: "${FWD_PRODUCTION_COMPOSE_ENV:?path to production Compose environment required}"
: "${FWD_BACKUP_RECIPIENT:?age public recipient required}"
: "${FWD_BACKUP_DIR:?private backup directory required}"
command -v age >/dev/null
mkdir -p -m 700 "$FWD_BACKUP_DIR"
dc=(docker compose --env-file "$FWD_PRODUCTION_COMPOSE_ENV" -p fwd-production -f compose.production.yaml)
stamp="$(date -u +%Y%m%dT%H%M%SZ)-$(openssl rand -hex 4)"
tmp="$(mktemp "$FWD_BACKUP_DIR/.backup-XXXXXX")"
trap 'rm -f -- "$tmp"' EXIT
"${dc[@]}" exec -T postgres pg_dump -U fwd_owner -d fwd_production -Fc | age -r "$FWD_BACKUP_RECIPIENT" > "$tmp"
mv -- "$tmp" "$FWD_BACKUP_DIR/$stamp.dump.age"
tmp="$(mktemp "$FWD_BACKUP_DIR/.globals-XXXXXX")"
"${dc[@]}" exec -T postgres pg_dumpall -U fwd_owner --globals-only | age -r "$FWD_BACKUP_RECIPIENT" > "$tmp"
mv -- "$tmp" "$FWD_BACKUP_DIR/$stamp.globals.age"
(cd "$FWD_BACKUP_DIR"; sha256sum "$stamp.dump.age" "$stamp.globals.age" > "$stamp.sha256")
echo "Encrypted backup created: $stamp"
