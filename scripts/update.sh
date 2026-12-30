#!/usr/bin/env bash
set -Eeuo pipefail
cd /opt/postcard
/opt/postcard/scripts/backup.sh
docker compose pull
docker compose up -d
docker compose ps
