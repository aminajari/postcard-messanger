#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
bash scripts/backup.sh
docker compose pull || { echo "Cannot download images. Offline? Run install.sh from a newer offline bundle." >&2; exit 1; }
bash scripts/apply-brand.sh
docker compose up -d --force-recreate --remove-orphans
docker compose ps
