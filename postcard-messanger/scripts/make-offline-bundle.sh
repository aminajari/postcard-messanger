#!/usr/bin/env bash
# Run on an ONLINE x86_64 machine with Docker (or let the GitHub workflow run it).
# Output: dist/postcard-offline-ubuntu<version>.tar.gz
set -Eeuo pipefail
cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.."
UBUNTU=${1:-24.04}
[[ $UBUNTU == 22.04 || $UBUNTU == 24.04 ]] || { echo "Usage: $0 [22.04|24.04]" >&2; exit 1; }
IMAGES=(postgres:15-alpine matrixdotorg/synapse:latest caddy:2-alpine ghcr.io/krille-chan/fluffychat:latest)

work=$(mktemp -d)
stage=$work/postcard-messanger
mkdir -p "$stage/offline/debs" dist
tar --exclude=./.git --exclude=./dist --exclude=./offline --exclude=./certs -cf - . | tar -xf - -C "$stage"

for image in "${IMAGES[@]}"; do docker pull --platform linux/amd64 "$image"; done
docker save "${IMAGES[@]}" | gzip > "$stage/offline/images.tar.gz"
printf '%s\n' "$UBUNTU" > "$stage/offline/ubuntu-version"

# A clean container downloads Docker, Python and OpenSSL with all their dependencies.
docker run --rm --platform linux/amd64 -v "$stage/offline/debs:/out" "ubuntu:$UBUNTU" bash -c '
  set -e
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --download-only docker.io docker-compose-v2 python3 python3-yaml openssl
  cp /var/cache/apt/archives/*.deb /out/'

out=dist/postcard-offline-ubuntu$UBUNTU.tar.gz
tar -czf "$out" -C "$work" postcard-messanger
(cd dist && sha256sum "${out#dist/}" > "${out#dist/}.sha256")
rm -rf "$work" 2>/dev/null || true
echo "Created $out"
