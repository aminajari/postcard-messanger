# Postcard Messenger

Self-hosted web messaging for a small community, using Matrix Synapse, PostgreSQL, Element Web and Caddy.

> \*\*UI note:\*\* this repository applies Postcard branding and a dark theme to the standard Element Web client. The approved mockup is a design reference, not a pixel-perfect custom frontend. A custom React client/theme is a separate development milestone.

## Architecture

* Synapse homeserver and PostgreSQL 15 database
* Element Web client branded as Postcard
* Caddy reverse proxy with automatic HTTPS
* Default hosts: `matrix.example.com` (API) and `chat.example.com` (web)
* Matrix IDs: `@username:example.com`
* Federation endpoint is not exposed; intended as a standalone community server
* Public username/password registration without email or phone is enabled by default; installer can disable it

## Requirements

* Ubuntu 22.04 or compatible Linux
* Docker Engine and Docker Compose v2 plugin
* DNS A/AAAA records for both hostnames pointing to the VPS
* Inbound TCP ports 80 and 443 available

A 2 GB RAM VPS is suitable only for testing or very small low-traffic use. For around 50 users, plan for 4–8 GB RAM and monitor memory, disk and database performance. Voice/video calling (TURN/MatrixRTC) is not included.

## Install

```bash
git clone https://github.com/aminnajari/postcard-messenger.git
cd postcard-messenger
sudo bash install.sh
```

The installer asks for the Matrix server name and hostnames. Defaults match `naajvaa.ir`. It generates Synapse signing material on first install, creates a strong PostgreSQL password, configures the client listener, writes runtime files to `/opt/postcard`, and starts containers.

**Important:** Matrix `server\_name` is the permanent identity of the homeserver. Choose it before creating accounts. Changing it later requires a migration.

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

Backups are stored under `/opt/postcard/backups`. Copy them off-server and test restores. Updates pull latest image tags; take a backup and review release notes first. For production, pin tested image versions instead of using `latest`.

## Security

* Synapse warns that unverified public registration can lead to spam and abuse. Monitor signups and apply rate limits; consider CAPTCHA or registration tokens if abuse occurs.
* Element's `disable\_3pid\_login` is a client UI setting; Synapse controls server-side registration.
* PostgreSQL is not published to the host. Synapse is bound to host loopback. Caddy blocks the Synapse admin API path publicly.
* Never publish `/opt/postcard`, `.env`, Synapse signing keys, database dumps or media backups.
* Encrypted rooms must be created encrypted from the start. Users should securely store recovery keys and verify devices.
* This starter is not security-audited. Test signup, login, private/encrypted rooms, backup/restore and mobile browser behavior before wider launch.

## License

MIT. See [LICENSE](LICENSE).

