#!/usr/bin/env bash
set -Eeuo pipefail
cd /opt/postcard
docker compose ps
echo
docker compose logs --tail=50 synapse caddy
