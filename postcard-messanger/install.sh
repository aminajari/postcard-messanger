#!/usr/bin/env bash
set -Eeuo pipefail

# Postcard Messenger installer: one independent Matrix homeserver per installation.
[[ ${EUID} -eq 0 ]] || { echo "Run with sudo: sudo bash install.sh" >&2; exit 1; }

BASE="${POSTCARD_BASE_DIR:-/opt/postcard}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

os_id() {
  # shellcheck disable=SC1091
  (. /etc/os-release 2>/dev/null && printf '%s' "${ID:-}") || true
}

missing=()
command -v openssl >/dev/null 2>&1 || missing+=(openssl)
command -v python3 >/dev/null 2>&1 || missing+=(python3)
python3 -c 'import yaml' >/dev/null 2>&1 || missing+=(python3-yaml)
if ! docker compose version >/dev/null 2>&1; then
  # docker-compose-v2 is an Ubuntu package; elsewhere use Docker's own repository.
  if [[ $(os_id) == ubuntu ]] && { ! command -v docker >/dev/null 2>&1 || dpkg -s docker.io >/dev/null 2>&1; }; then
    missing+=(docker.io docker-compose-v2)
  else
    echo "Install Docker Engine with the Compose v2 plugin (https://docs.docker.com/engine/install/), then rerun." >&2
    exit 1
  fi
fi
OFFLINE="$SCRIPT_DIR/offline"
if ((${#missing[@]})); then
  command -v apt-get >/dev/null 2>&1 || { echo "Missing packages: ${missing[*]}. Install them and rerun." >&2; exit 1; }
  if [[ -d "$OFFLINE/debs" ]]; then
    shopt -s nullglob
    if [[ " ${missing[*]} " == *" docker.io "* ]]; then
      debs=("$OFFLINE"/debs/*.deb)
    else
      # Leave an already installed Docker untouched.
      debs=("$OFFLINE"/debs/{python3,libpython3,libyaml,openssl,libssl}*.deb)
    fi
    shopt -u nullglob
    apt-get install -y --no-download "${debs[@]}"
  else
    apt-get update
    apt-get install -y "${missing[@]}"
  fi
fi
docker compose version >/dev/null 2>&1 || { echo "Docker Compose v2 plugin is required." >&2; exit 1; }
docker info >/dev/null 2>&1 || systemctl enable --now docker || true
docker info >/dev/null 2>&1 || { echo "Docker daemon is not running (try: systemctl enable --now docker)." >&2; exit 1; }

if [[ -f "$OFFLINE/images.tar.gz" ]]; then
  echo "Offline bundle found: loading container images..."
  docker load -i "$OFFLINE/images.tar.gz"
fi

valid_host() {
  local h="$1"
  [[ ${#h} -le 253 && "$h" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]
}

printf '\n=== Postcard Messenger setup ===\n'
printf 'Each installation creates its own homeserver, users and database.\n\n'
read -rp 'Your main domain / Matrix ID domain (e.g. example.com): ' SERVER_NAME
read -rp "Matrix API hostname (e.g. matrix.${SERVER_NAME}): " MATRIX_HOST
read -rp "Web app hostname (e.g. chat.${SERVER_NAME}): " CHAT_HOST

for pair in "Matrix server name:$SERVER_NAME" "Matrix hostname:$MATRIX_HOST" "Web hostname:$CHAT_HOST"; do
  label=${pair%%:*}; value=${pair#*:}
  valid_host "$value" || { echo "Invalid $label: $value" >&2; exit 1; }
done
[[ "$MATRIX_HOST" != "$CHAT_HOST" ]] || { echo "Matrix and Web hostnames must be different." >&2; exit 1; }

read -rp 'Allow open username/password registration without email or phone? [y/N]: ' OPEN_REG
case "${OPEN_REG,,}" in
  y|yes) OPEN_REG=true ;;
  ''|n|no) OPEN_REG=false ;;
  *) echo 'Please answer y or n.' >&2; exit 1 ;;
esac

has_certs() { [[ -f "$1/certs/fullchain.pem" && -f "$1/certs/privkey.pem" ]]; }
DEFAULT_TLS=$(cat "$BASE/tls.mode" 2>/dev/null || true)
if [[ -z "$DEFAULT_TLS" ]]; then
  if has_certs "$SCRIPT_DIR"; then DEFAULT_TLS=files; else DEFAULT_TLS=auto; fi
fi
printf "\nHTTPS certificate:\n  auto     = Let's Encrypt (needs international internet)\n  files    = your own certs/fullchain.pem and certs/privkey.pem\n  internal = private CA (every user must install its root certificate)\n"
read -rp "Choose [${DEFAULT_TLS}]: " TLS_MODE
TLS_MODE=${TLS_MODE:-$DEFAULT_TLS}
case "$TLS_MODE" in
  auto) TLS_LINE='' ;;
  files)
    has_certs "$SCRIPT_DIR" || has_certs "$BASE" || { echo "Put fullchain.pem and privkey.pem in $SCRIPT_DIR/certs/ first." >&2; exit 1; }
    TLS_LINE='tls /certs/fullchain.pem /certs/privkey.pem' ;;
  internal) TLS_LINE='tls internal' ;;
  *) echo 'Choose auto, files or internal.' >&2; exit 1 ;;
esac

if [[ -e "$BASE/synapse/homeserver.yaml" ]]; then
  echo "Existing Synapse configuration found at $BASE."
  echo "This installer will preserve its server_name and signing key, but it does not migrate an existing SQLite database to PostgreSQL."
  python3 - "$BASE/synapse/homeserver.yaml" "$SERVER_NAME" <<'PY'
import sys, yaml
cfg=yaml.safe_load(open(sys.argv[1]))
if cfg.get('server_name') != sys.argv[2]:
    raise SystemExit('Refusing to change an existing Matrix server_name. Use the original value or perform a documented migration.')
PY
  # An interrupted first install has a config but no data, and must stay rerunnable.
  if [[ ! -f "$BASE/postgres/PG_VERSION" ]] && [[ -f "$BASE/synapse/homeserver.db" || -f "$BASE/.installed" ]]; then
    echo "Existing data detected but PostgreSQL data directory is empty. Stop here and migrate/restore the database first." >&2
    exit 1
  fi
fi

mkdir -p "$BASE"/{synapse,postgres,branding,backups,caddy,certs,fonts,scripts}
chmod 700 "$BASE" "$BASE/backups"

# Create DB credentials once and keep them stable across reruns.
if [[ -f "$BASE/.env" ]]; then
  DB_PASSWORD="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$BASE/.env" | head -n1)"
  [[ -n "$DB_PASSWORD" ]] || { echo "Existing .env has no POSTGRES_PASSWORD; refusing to overwrite." >&2; exit 1; }
else
  DB_PASSWORD="$(openssl rand -hex 32)"
  umask 077
  printf 'POSTGRES_USER=synapse\nPOSTGRES_PASSWORD=%s\nPOSTGRES_DB=synapse\n' "$DB_PASSWORD" > "$BASE/.env"
fi
chmod 600 "$BASE/.env"

# Generate Synapse identity only on first installation.
if [[ ! -f "$BASE/synapse/homeserver.yaml" ]]; then
  docker run --rm \
    -v "$BASE/synapse:/data" \
    -e SYNAPSE_SERVER_NAME="$SERVER_NAME" \
    -e SYNAPSE_REPORT_STATS=no \
    matrixdotorg/synapse:latest generate
fi

export SERVER_NAME MATRIX_HOST CHAT_HOST OPEN_REG DB_PASSWORD BASE
python3 - <<'PY'
import os, pathlib, yaml
base=pathlib.Path(os.environ['BASE'])
p=base/'synapse/homeserver.yaml'
c=yaml.safe_load(p.read_text())
if c.get('server_name') != os.environ['SERVER_NAME']:
    raise SystemExit('Existing Synapse server_name differs; refusing identity change.')
c['public_baseurl']=f"https://{os.environ['MATRIX_HOST']}/"
c['enable_registration']=os.environ['OPEN_REG']=='true'
c['enable_registration_without_verification']=os.environ['OPEN_REG']=='true'
c['registration_requires_token']=False
c['registrations_require_3pid']=[]
c['disable_msisdn_registration']=True
c['enable_3pid_lookup']=False
c['allow_guest_access']=False
c['federation_domain_whitelist']=[]
# Nothing to fetch from other servers, so startup never depends on the internet.
c['trusted_key_servers']=[]
# Only the Matrix client API is exposed; federation is intentionally not configured.
c['listeners']=[{
  'port':8008,
  'bind_addresses':['0.0.0.0'],
  'tls':False,
  'type':'http',
  'x_forwarded':True,
  'resources':[{'names':['client'],'compress':False}]
}]
c['database']={'name':'psycopg2','args':{
  'user':'synapse','password':os.environ['DB_PASSWORD'],'database':'synapse',
  'host':'db','port':5432,'cp_min':1,'cp_max':5
}}
p.write_text(yaml.safe_dump(c,sort_keys=False))

PY

cat > "$BASE/docker-compose.yml" <<'EOF_COMPOSE'
services:
  db:
    image: postgres:15-alpine
    restart: unless-stopped
    env_file: .env
    environment:
      POSTGRES_INITDB_ARGS: --encoding=UTF8 --lc-collate=C --lc-ctype=C
    volumes:
      - ./postgres:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U synapse -d synapse"]
      interval: 10s
      timeout: 5s
      retries: 12
  synapse:
    image: matrixdotorg/synapse:latest
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
    environment:
      SYNAPSE_CONFIG_PATH: /data/homeserver.yaml
    volumes:
      - ./synapse:/data
    ports:
      - "127.0.0.1:8008:8008"
  web:
    image: ghcr.io/krille-chan/fluffychat:latest
    restart: unless-stopped
    volumes:
      - ./web:/usr/share/nginx/html:ro
  caddy:
    image: caddy:2-alpine
    restart: unless-stopped
    depends_on: [synapse, web]
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    volumes:
      - ./caddy/Caddyfile:/etc/caddy/Caddyfile:ro
      - ./fonts:/srv/fonts:ro
      - ./certs:/certs:ro
      - caddy_data:/data
      - caddy_config:/config
volumes:
  caddy_data:
  caddy_config:
EOF_COMPOSE

cat > "$BASE/caddy/Caddyfile" <<EOF_CADDY
${MATRIX_HOST} {
  ${TLS_LINE}
  @admin path /_synapse/admin /_synapse/admin/*
  respond @admin 404
  encode zstd gzip
  reverse_proxy synapse:8008
}
${CHAT_HOST} {
  ${TLS_LINE}
  encode zstd gzip
  # The app asks for Google Fonts paths; answer them all from local files.
  handle_path /gfonts/* {
    root * /srv/fonts
    header Cache-Control "public, max-age=31536000"
    # Send every emoji shard to one URL, so browsers download it only once.
    @shard path_regexp notocoloremoji
    redir @shard /gfonts/emoji.ttf
    map {path} {font} {
      ~emoji emoji.ttf
      ~notosansarabic arabic.ttf
      ~roboto roboto.ttf
      ~notosanssymbols symbols.ttf
      default sans.ttf
    }
    rewrite * /{font}
    file_server
  }
  handle {
    reverse_proxy web:80
  }
}
EOF_CADDY

install -m 0644 "$SCRIPT_DIR"/branding/{brand.env,logo.png} "$BASE/branding/"
printf 'MATRIX_HOST=%s\n' "$MATRIX_HOST" > "$BASE/web.env"
install -m 0755 "$SCRIPT_DIR"/scripts/*.sh "$BASE/scripts/"
chmod 755 "$BASE/fonts"
install -m 0644 "$SCRIPT_DIR"/fonts/* "$BASE/fonts/"
if [[ $TLS_MODE == files ]] && has_certs "$SCRIPT_DIR"; then
  install -m 0600 "$SCRIPT_DIR"/certs/{fullchain,privkey}.pem "$BASE/certs/"
fi
printf '%s\n' "$TLS_MODE" > "$BASE/tls.mode"
cd "$BASE"
docker compose config >/dev/null
bash scripts/apply-brand.sh
# Recreate so that changes to mounted config files take effect on reruns.
docker compose up -d --force-recreate --remove-orphans
touch "$BASE/.installed"

cat <<EOF_DONE

Postcard is starting.
Web app:       https://${CHAT_HOST}
Matrix API:    https://${MATRIX_HOST}
Matrix IDs:    @username:${SERVER_NAME}
Registration:  ${OPEN_REG}
Admin account: sudo bash ${BASE}/scripts/create-admin.sh
Status:        sudo bash ${BASE}/scripts/status.sh
Backup:        sudo bash ${BASE}/scripts/backup.sh

Before using it, point BOTH DNS hostnames to this VPS and allow inbound TCP 80/443.
EOF_DONE
