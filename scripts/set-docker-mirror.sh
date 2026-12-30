#!/usr/bin/env bash
# Use when image pulls fail (for example "403 Forbidden" from Docker Hub).
set -Eeuo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "Docker is not installed. Run install.sh first." >&2; exit 1; }

FILE=${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}
MIRRORS=${DOCKER_MIRRORS:-"https://docker.arvancloud.ir https://docker-mirror.liara.ir"}
GHCR_MIRROR=${GHCR_MIRROR:-ghcr-mirror.liara.ir}

mkdir -p "$(dirname "$FILE")"
if [[ -f "$FILE" ]]; then cp "$FILE" "$FILE.bak.$(date +%s)"; fi
# Keep every other setting already present in daemon.json.
python3 - "$FILE" "$MIRRORS" <<'PY'
import json, pathlib, sys
path, mirrors = pathlib.Path(sys.argv[1]), sys.argv[2].split()
text = path.read_text() if path.exists() else ''
config = json.loads(text) if text.strip() else {}
config['registry-mirrors'] = mirrors
path.write_text(json.dumps(config, indent=2) + '\n')
PY
systemctl restart docker

# registry-mirrors only covers Docker Hub, so ghcr.io images need their own fallback.
image=krille-chan/fluffychat:latest
if ! docker pull "ghcr.io/$image"; then
  docker pull "$GHCR_MIRROR/$image"
  docker tag "$GHCR_MIRROR/$image" "ghcr.io/$image"
fi
echo "Mirror configured. Now run: sudo bash install.sh"
