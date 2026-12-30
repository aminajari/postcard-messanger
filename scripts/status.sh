#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
docker compose ps
echo
docker compose logs --tail=50 synapse caddy
