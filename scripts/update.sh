#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
bash scripts/backup.sh
docker compose pull
docker compose up -d
docker compose ps
