#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
STAMP=$(date +%Y%m%d-%H%M%S)
umask 077
DEST="$PWD/backups/$STAMP"
mkdir -p "$DEST"; chmod 700 "$DEST"
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' > "$DEST/postgres.sql"
# tar exits 1 when the running server changes files during the read; that is only a warning.
rc=0
tar -czf "$DEST/synapse-config-and-media.tar.gz" synapse branding web.env tls.mode certs fonts caddy .env docker-compose.yml || rc=$?
((rc <= 1)) || exit "$rc"
chmod 600 "$DEST"/*
echo "Backup created: $DEST"
echo "Copy this backup off the VPS and test restore procedures."
