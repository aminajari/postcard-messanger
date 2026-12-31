# Chocolate Cake Messenger

A self-hosted web messenger starter built on Matrix Synapse, PostgreSQL, FluffyChat and Caddy.

**Any domain, any VPS:** each person deploys their own independent Chocolate Cake instance. the original author's server, or another installer's database.

> **UI:** desktop and mobile use the same FluffyChat web client, with your own name, colour and logo.

## What the installer asks for

1. Matrix identity domain (example: `example.com`; this becomes the suffix in Matrix IDs such as `@alice:example.com`).
2. Matrix API hostname (example: `matrix.example.com`).
3. Web app hostname (example: `chat.example.com`).
4. Whether to allow public username/password registration without email or phone.

There are no hard-coded `naajvaa.ir` hostnames. Runtime configuration is generated for the domain entered by the operator.

## Architecture

- Synapse homeserver
- PostgreSQL database
- FluffyChat web client (AGPL-3.0), with your branding
- Caddy reverse proxy with automatic HTTPS
- Client API exposed through Caddy; Synapse admin API path blocked publicly
- Federation is intentionally not enabled in this starter; each instance is a standalone community server
- Each installation stores its own configuration, signing key, users, database and media under `/opt/postcard`

## Requirements

- Ubuntu 22.04/24.04 or compatible Debian-based Linux
- Docker Engine and Docker Compose v2 plugin
- A domain you control and two DNS records pointing to the VPS:
  - `matrix.<your-domain>` → VPS IP
  - `chat.<your-domain>` → VPS IP
- Inbound TCP ports 80 and 443 available to Caddy
- For testing: 2 GB RAM may work for a very small deployment. For around 50 users, plan for 4–8 GB RAM and monitor usage. Voice/video calling (TURN/MatrixRTC) is not included.

## Quick install

```bash
git clone https://github.com/aminajari/postcard-messanger.git
cd postcard-messanger
sudo bash install.sh
```

The installer prompts for all domain values. It writes runtime files to `/opt/postcard`, generates a Synapse signing key on first install, creates a strong PostgreSQL password, builds the branded web client, writes the Caddy virtual hosts and starts the containers.

### Important domain choice

The Matrix `server_name` is a permanent identity. For example, choosing `example.com` creates IDs like `@alice:example.com`, even though the web app is hosted at `chat.example.com`. Do not change it after users have registered; changing it requires a proper migration.

## Your brand

Set `BRAND_NAME` and `BRAND_COLOR` in `branding/brand.env`, replace `branding/logo.png` (square, 512×512), then run `sudo bash install.sh` again.

## Create an administrator

```bash
sudo bash /opt/postcard/scripts/create-admin.sh
```

## Operations

```bash
sudo bash /opt/postcard/scripts/status.sh
sudo bash /opt/postcard/scripts/backup.sh
sudo bash /opt/postcard/scripts/update.sh
```

Backups are stored under `/opt/postcard/backups`. Copy them off-server and test restores. Updates pull current image tags; take a backup and review upstream release notes first. For production, pin tested image versions instead of using `latest`.

## Registration and security

Open registration without verification is optional and is disabled by default in the installer. If enabled, anyone can create an account using a username and password without email or phone. Synapse explicitly warns that unverified public registration can enable spam and abuse; use rate limits, CAPTCHA or registration tokens for public-facing deployments where appropriate. See the [Synapse registration configuration](https://element-hq.github.io/synapse/latest/usage/configuration/config_documentation.html#registration).

Other notes:

- PostgreSQL is not published to the host. Synapse is bound to host loopback and proxied by Caddy.
- Never publish `/opt/postcard`, `.env`, Synapse signing keys, database dumps or media backups.
- Encrypted rooms must be created encrypted from the start. Users should securely store recovery keys and verify devices.
- The installer refuses a different Matrix `server_name` on an existing data directory. It does not automatically migrate an existing SQLite installation to PostgreSQL.
- This starter is not security-audited. Test signup, login, private/encrypted rooms, backup/restore and mobile browser behavior before wider launch.

## License

MIT. See [LICENSE](LICENSE).

## راهنمای رفع خطای نصب

**خطای `403 Forbidden` یا دانلود نشدن ایمیج‌ها**

```bash
sudo bash scripts/set-docker-mirror.sh
sudo bash install.sh
```

این اسکریپت از `daemon.json` بکاپ می‌گیرد، mirror را تنظیم می‌کند و Docker را restart می‌کند. mirrorها سرویس شخص ثالث‌اند؛ برای استفاده از آدرس دیگر:

```bash
sudo DOCKER_MIRRORS="https://mirror.example.com" bash scripts/set-docker-mirror.sh
```

**هشدار `unable to resolve host`**

```bash
echo "127.0.1.1 $(hostname)" | sudo tee -a /etc/hosts
```

**گواهی HTTPS صادر نمی‌شود:** رکورد DNS هر دو زیردامنه باید به IP سرور اشاره کند و پورت‌های 80 و 443 باز باشند. لاگ: `sudo bash /opt/postcard/scripts/status.sh`

**فونت‌ها:** همه از پوشه‌ی `fonts` روی سرور خودتان ارسال می‌شوند (مجوز OFL).

## نصب آفلاین (Ubuntu 22.04 / 24.04، معماری x86_64)

**۱. ساخت بسته، وقتی اینترنت دارید:** در GitHub به **Actions → Offline bundle → Run workflow** بروید، نسخه‌ی Ubuntu سرور را انتخاب کنید و artifact را دانلود کنید. یا روی یک ماشین دارای Docker:

```bash
bash scripts/make-offline-bundle.sh 24.04
```

**۲. نصب روی سرور:**

```bash
tar -xzf postcard-offline-ubuntu24.04.tar.gz
cd postcard-messanger
sudo bash install.sh
```

**گواهی HTTPS:** گزینه‌ی `auto` به اینترنت بین‌الملل نیاز دارد. برای قطعی طولانی، فایل‌های `certs/fullchain.pem` و `certs/privkey.pem` را قرار دهید و `files` را انتخاب کنید. گزینه‌ی `internal` گواهی خصوصی می‌سازد و هر کاربر باید ریشه‌ی آن را روی دستگاهش نصب کند:

```bash
cd /opt/postcard && sudo docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt ./postcard-root.crt
```

کاربران در زمان قطعی هم باید بتوانند نام `chat` و `matrix` را به IP سرور ترجمه (resolve) کنند.
