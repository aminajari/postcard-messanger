#!/usr/bin/env bash
set -Eeuo pipefail
cd /opt/postcard
docker compose exec synapse register_new_matrix_user -c /data/homeserver.yaml http://localhost:8008
