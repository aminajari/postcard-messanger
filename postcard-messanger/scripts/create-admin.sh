#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
docker compose exec synapse register_new_matrix_user --admin -c /data/homeserver.yaml http://localhost:8008
