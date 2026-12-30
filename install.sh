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
if ((${#missing[@]})); then
  command -v apt-get >/dev/null 2>&1 || { echo "Missing packages: ${missing[*]}. Install them and rerun." >&2; exit 1; }
  apt-get update
  apt-get install -y "${missing[@]}"
fi
docker compose version >/dev/null 2>&1 || { echo "Docker Compose v2 plugin is required." >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker daemon is not running (try: systemctl enable --now docker)." >&2; exit 1; }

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

mkdir -p "$BASE"/{synapse,postgres,element,backups,caddy,scripts}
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

client={
  'brand':'Postcard',
  'default_server_config':{'m.homeserver':{
    'base_url':'https://'+os.environ['MATRIX_HOST'],
    'server_name':os.environ['SERVER_NAME']
  }},
  'disable_custom_urls':True,
  'disable_guests':True,
  'default_theme':'custom-Postcard Dark',
  'branding':{
    'auth_header_logo_url':'https://'+os.environ['CHAT_HOST']+'/branding/logo.svg',
    'welcome_background_url':'https://'+os.environ['CHAT_HOST']+'/branding/background.svg',
    'logo_link_url':'https://'+os.environ['CHAT_HOST'],
    'auth_footer_links':[]
  },
  'setting_defaults':{'layout':'bubble','custom_themes':[
    {'name':'Postcard Dark','is_dark':True,
     'colors':{'accent-color':'#8774E1','primary-color':'#8774E1','warning-color':'#E53935','sidebar-color':'#0F0F0F','roomlist-background-color':'#212121','roomlist-text-color':'#FFFFFF','roomlist-text-secondary-color':'#AAAAAA','roomlist-highlights-color':'#2C2C2C','roomlist-separator-color':'#303030','timeline-background-color':'#0F0F0F','timeline-text-color':'#FFFFFF','timeline-text-secondary-color':'#AAAAAA','timeline-highlights-color':'#2C2C2C'}},
    {'name':'Postcard Light','is_dark':False,
     'colors':{'accent-color':'#3390EC','primary-color':'#3390EC','warning-color':'#E53935','sidebar-color':'#F4F4F5','roomlist-background-color':'#FFFFFF','roomlist-text-color':'#000000','roomlist-text-secondary-color':'#707579','roomlist-highlights-color':'#F4F4F5','roomlist-separator-color':'#DADCE0','timeline-background-color':'#F4F4F5','timeline-text-color':'#000000','timeline-text-secondary-color':'#707579','timeline-highlights-color':'#F4F4F5'}}
  ]},
  'disable_3pid_login':True
}
element_config=base/'element/config.json'
element_config.write_text(__import__('json').dumps(client,ensure_ascii=False,indent=2)+'\n')
# Element runs as an unprivileged user, so it must be able to read this public file.
element_config.chmod(0o644)
# Phones get FluffyChat, because Element Web is not designed for mobile browsers.
mobile={'applicationName':'Postcard','defaultHomeserver':os.environ['MATRIX_HOST'],
  'presetHomeserver':os.environ['MATRIX_HOST'],'colorSchemeSeedInt':0xFF8774E1}
mobile_config=base/'element/mobile-config.json'
mobile_config.write_text(__import__('json').dumps(mobile,indent=2)+'\n')
mobile_config.chmod(0o644)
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
  element:
    image: vectorim/element-web:latest
    restart: unless-stopped
    volumes:
      - ./element/config.json:/app/config.json:ro
      - ./element/branding:/app/branding:ro
  fluffychat:
    image: ghcr.io/krille-chan/fluffychat:latest
    restart: unless-stopped
    volumes:
      - ./element/mobile-config.json:/usr/share/nginx/html/config.json:ro

  caddy:
    image: caddy:2-alpine
    restart: unless-stopped
    depends_on: [synapse, element]
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    volumes:
      - ./caddy/Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy_data:/data
      - caddy_config:/config
volumes:
  caddy_data:
  caddy_config:
EOF_COMPOSE

cat > "$BASE/caddy/Caddyfile" <<EOF_CADDY
${MATRIX_HOST} {
  @admin path /_synapse/admin /_synapse/admin/*
  respond @admin 404
  encode zstd gzip
  reverse_proxy synapse:8008
}
${CHAT_HOST} {
  encode zstd gzip
  @mobile header_regexp User-Agent "(?i)(android|iphone|ipad|ipod)"
  handle @mobile {
    reverse_proxy fluffychat:80
  }
  handle {
    reverse_proxy element:80
  }
}
EOF_CADDY

# Public images served by Element; its unprivileged user must be able to read them.
install -d -m 0755 "$BASE/element/branding"
install -m 0644 "$SCRIPT_DIR"/branding/*.svg "$BASE/element/branding/"
install -m 0755 "$SCRIPT_DIR"/scripts/*.sh "$BASE/scripts/"
cd "$BASE"
docker compose config >/dev/null
# Recreate so that changes to mounted config files take effect on reruns.
docker compose up -d --force-recreate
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
