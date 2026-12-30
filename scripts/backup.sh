#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
STAMP=$(date +%Y%m%d-%H%M%S)
DEST="/opt/postcard/backups/$STAMP"
mkdir -p "$DEST"; chmod 700 "$DEST"
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' > "$DEST/postgres.sql"
tar -czf "$DEST/synapse-config-and-media.tar.gz" synapse element caddy .env docker-compose.yml
chmod 600 "$DEST"/*
echo "Backup created: $DEST"
echo "Copy this backup off the VPS and test restore procedures."
