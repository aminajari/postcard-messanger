#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID -eq 0 ]] || { echo "Run: sudo bash install.sh" >&2; exit 1; }
command -v docker >/dev/null || { echo "Docker Engine is required; see README.md." >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "Docker Compose v2 plugin is required." >&2; exit 1; }
command -v python3 >/dev/null || { apt-get update && apt-get install -y python3 python3-yaml; }
python3 -c 'import yaml' >/dev/null 2>&1 || { apt-get update && apt-get install -y python3-yaml; }
command -v openssl >/dev/null || { apt-get update && apt-get install -y openssl; }
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE=/opt/postcard
mkdir -p "$BASE"/{synapse,postgres,element,backups,caddy,scripts}
chmod 700 "$BASE" "$BASE/backups"
read -rp "Matrix server name [naajvaa.ir]: " SERVER_NAME; SERVER_NAME=${SERVER_NAME:-naajvaa.ir}
read -rp "Matrix API hostname [matrix.naajvaa.ir]: " MATRIX_HOST; MATRIX_HOST=${MATRIX_HOST:-matrix.naajvaa.ir}
read -rp "Web client hostname [chat.naajvaa.ir]: " CHAT_HOST; CHAT_HOST=${CHAT_HOST:-chat.naajvaa.ir}
read -rp "Allow public username/password registration without email/phone? [Y/n]: " OPEN_REG; OPEN_REG=${OPEN_REG:-Y}
case "$OPEN_REG" in y|Y|yes|YES) OPEN_REG=true;; n|N|no|NO) OPEN_REG=false;; *) echo "Please answer Y or n." >&2; exit 1;; esac
# Preserve the existing DB password on re-runs.
if [[ -f "$BASE/.env" ]]; then
  DB_PASSWORD="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$BASE/.env" | head -n1)"
  [[ -n "$DB_PASSWORD" ]] || { echo "Existing .env has no DB password; refusing to overwrite." >&2; exit 1; }
else
  DB_PASSWORD="$(openssl rand -hex 32)"; umask 077
  printf 'POSTGRES_USER=synapse\nPOSTGRES_PASSWORD=%s\nPOSTGRES_DB=synapse\n' "$DB_PASSWORD" > "$BASE/.env"
fi
chmod 600 "$BASE/.env"
if [[ ! -f "$BASE/synapse/homeserver.yaml" ]]; then
  docker run --rm -v "$BASE/synapse:/data" -e SYNAPSE_SERVER_NAME="$SERVER_NAME" -e SYNAPSE_REPORT_STATS=no matrixdotorg/synapse:latest generate
fi
export SERVER_NAME MATRIX_HOST CHAT_HOST OPEN_REG DB_PASSWORD BASE
python3 - <<'PY'
import os, pathlib, yaml
p=pathlib.Path(os.environ['BASE'])/'synapse/homeserver.yaml'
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
c['listeners']=[{'port':8008,'bind_addresses':['0.0.0.0'],'tls':False,'type':'http','x_forwarded':True,'resources':[{'names':['client'],'compress':False}]}]
c['database']={'name':'psycopg2','args':{'user':'synapse','password':os.environ['DB_PASSWORD'],'database':'synapse','host':'db','port':5432,'cp_min':1,'cp_max':5}}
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
  element:
    image: vectorim/element-web:latest
    restart: unless-stopped
    volumes:
      - ./element/config.json:/app/config.json:ro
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
python3 - <<'PY'
import json, os, pathlib
p=pathlib.Path('/opt/postcard/element/config.json')
data={'brand':'Postcard','default_server_config':{'m.homeserver':{'base_url':'https://'+os.environ['MATRIX_HOST'],'server_name':os.environ['SERVER_NAME']}},'disable_custom_urls':True,'disable_guests':True,'default_theme':'dark','disable_3pid_login':True}
p.write_text(json.dumps(data,ensure_ascii=False,indent=2)+'\n')
PY
cat > "$BASE/caddy/Caddyfile" <<EOF_CADDY
${MATRIX_HOST} {
  @admin path /_synapse/admin /_synapse/admin/*
  respond @admin 404
  encode zstd gzip
  reverse_proxy synapse:8008
}
${CHAT_HOST} {
  encode zstd gzip
  reverse_proxy element:80
}
EOF_CADDY
install -m 0755 "$SCRIPT_DIR"/scripts/*.sh "$BASE/scripts/"
cd "$BASE"
docker compose config >/dev/null
docker compose up -d
cat <<EOF_DONE
Postcard services started.
Web client: https://${CHAT_HOST}
Matrix API: https://${MATRIX_HOST}
Matrix IDs: @username:${SERVER_NAME}
Public registration: ${OPEN_REG}
Admin creation: sudo bash ${BASE}/scripts/create-admin.sh
Status: sudo bash ${BASE}/scripts/status.sh
Ensure both DNS records point here and TCP 80/443 are reachable.
EOF_DONE
