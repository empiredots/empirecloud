<p align="center">
  <strong>Free, open-source web hosting control panel for Ubuntu VPS.</strong><br>
  Admin, reseller, and end-user roles in one panel, installed with a single command.
</p>

<p align="center">
  <a href="https://github.com/empiredots/empirecloud/releases/latest"><img src="https://img.shields.io/github/v/release/empiredots/empirecloud?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/Ubuntu-24.04%20LTS-E95420?logo=ubuntu&logoColor=white" alt="Ubuntu 24.04 LTS">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT"></a>
</p>

## Installation

On a clean **Ubuntu 24.04** server, as root:

```bash
wget https://github.com/empiredots/empirecloud/releases/latest/download/setup.sh
bash setup.sh --admin-email you@example.com
```

When installation finishes, the script prints the panel URL (`https://<hostname>:2222`), admin username, and a one-time password (not written to logs).

Before you run it, the server hostname should be an FQDN with matching **A** and **PTR** records, and the required ports must be open. `setup.sh` checks this and exits if something is missing (see below).

<details>
<summary><strong>Requirements and ports</strong></summary>

- Clean Ubuntu 24.04 LTS, root access.
- Hostname as FQDN, e.g. `server1.example.com`.
- **A record** hostname → server public IP (with Cloudflare: DNS only, not proxied). No conflicting **AAAA** pointing elsewhere.
- **PTR (reverse DNS)** public IP → hostname (set at your VPS provider).
- Ports open from the internet:

    | Port                             | Service                      |
    | -------------------------------- | ---------------------------- |
    | 80, 443                          | Websites and Let's Encrypt   |
    | 2222                             | Panel                        |
    | 22                               | SFTP and SSH                 |
    | 21, 35000–35999                  | FTP (passive)                |
    | 25, 110, 143, 465, 587, 993, 995 | Mail (SMTP, POP3, IMAP)      |
    | 53 TCP and UDP                   | DNS                          |

With that in place, `setup.sh` obtains a **Let's Encrypt** certificate for the hostname (`certbot.timer` renews it), so the panel is available at `https://<hostname>:2222` and HTTP redirects there.

</details>

<details>
<summary><strong>Options, panel mail, and password reset</strong></summary>

A release `setup.sh` downloads the matching package from GitHub and verifies checksums. Pin a version with `--version 1.4.1`. Website PHP versions default to **8.3, 8.4, 8.5**; override with `--php-versions "8.3 8.4"`. Already-installed PHP versions are not removed. Safe to re-run if interrupted. Full options: `bash setup.sh --help`.

**Panel email** (verification, password reset) is sent via local Postfix (port 587, login `empirehost@<hostname>`) with DKIM from OpenDKIM. After install, `setup.sh` shows required DNS records and saves them in `/etc/empirehost/dns-records.txt`:

| Record | Name                                   | Value                                               |
| ------ | -------------------------------------- | --------------------------------------------------- |
| SPF    | TXT `<hostname>`                       | `v=spf1 a ~all`                                     |
| DKIM   | TXT `empirehost._domainkey.<hostname>` | `v=DKIM1; k=rsa; p=…` (key created at install)      |
| DMARC  | TXT `_dmarc.<hostname>`                | `v=DMARC1; p=none; adkim=r; aspf=r`                 |

Run `setup.sh` again anytime to re-check DNS status.

**Forgot admin password?** On the server as root:

```bash
empirehost reset-password admin
```

A new password is shown once; existing sessions for that user are revoked.

</details>

## Highlights

- **No license fee.** Aimed at a practical shared-hosting feature set with auditable source code.
- **Panel is not root.** The web UI runs as an unprivileged user; system changes go through `empirehostd` with a fixed action allowlist.
- **Per-account isolation.** Each hosting account is a Linux user with a `0710` home and cgroup limits (CPU, memory, I/O).
- **Familiar layout.** DirectAdmin-style paths and panel port **2222**; `.htaccess` still works for WordPress.
- **Reseller-ready.** Admin → reseller → user hierarchy, packages with overselling, custom branding and nameservers per reseller.

## Features (overview)

- **Web:** domains, subdomains, aliases, pointers, redirects; Nginx → Apache → per-account PHP-FPM with PHP **8.3–8.5** per domain and optional ionCube; per-site settings, logs, GoAccess stats. **Node.js** apps (Node 22) run as account-scoped services with Nginx proxying.
- **SSL:** Let's Encrypt (including wildcard and `mail.<domain>`), custom certs, CSR, self-signed.
- **Databases:** MariaDB with one-click phpMyAdmin, import/export, remote access by IP. **PostgreSQL** per account. Optional per-account **Redis** over a private Unix socket.
- **WordPress:** one-click install, updates, staging, scheduled updates, WP-CLI as the account user.
- **Apps:** Laravel installer via Composer (PHP 8.3+, SQLite or MySQL) served from `public/`.
- **Mail:** Postfix, Dovecot, Rspamd, Roundcube; forwarders, filters, spam settings, DKIM/SPF/DMARC helpers, queues.
- **DNS:** PowerDNS with zone templates and reseller nameservers.
- **Files & access:** file manager, FTP/FTPS, SFTP, jailed SSH with keys and Composer, cron.
- **Backups & migration:** account and server backups, remote copies (SFTP, FTP, S3), account transfer, cPanel/DirectAdmin import helpers.
- **WHMCS:** server module in `whmcs/` (provision, suspend, SSO, usage sync).
- **Operations:** API with login keys, notifications, tickets, service monitor, process monitor, config editor, audit log, in-panel updates, config drift detection.
- **Locales:** Indonesian and English UI per user.
- **Security:** 2FA/passkeys, fail2ban integration, optional nftables firewall, optional ClamAV and ModSecurity (OWASP CRS).

<details>
<summary><strong>More screenshots</strong></summary>

<p align="center">
  <img src=".github/screenshots/admin-accounts.png" alt="Hosting accounts" width="900">
  <img src=".github/screenshots/user-domains.png" alt="User domains" width="900">
  <img src=".github/screenshots/user-files.png" alt="File manager" width="900">
  <img src=".github/screenshots/user-databases.png" alt="Databases" width="900">
</p>

</details>

## How it works

```mermaid
flowchart LR
    browser["Browser"] -- "HTTPS :2222" --> panel["Web panel<br/>Laravel + React<br/>non-root user"]
    panel -- "Unix socket<br/>allowlisted actions" --> agent["empirehostd<br/>Go, root"]
    agent --> web["Nginx · Apache · PHP-FPM"]
    agent --> db["MariaDB"]
    agent --> mail["Postfix · Dovecot · Rspamd"]
    agent --> dns["PowerDNS"]
    agent --> access["Pure-FTPd · SSH · cgroups"]
```

Servers install **pre-built release packages** (panel, agent, phpMyAdmin, Roundcube). `setup.sh` downloads artifacts and verifies checksums. PHP/Node/Go on the server are for customer workloads and the build pipeline—not for compiling the panel at install time.

| Layer      | Stack                                                       |
| ---------- | ----------------------------------------------------------- |
| OS         | Ubuntu 24.04 LTS (primary target)                           |
| Panel      | Laravel, Inertia, React, TypeScript, Tailwind               |
| Auth       | Laravel Fortify (2FA, passkeys; public signup disabled)     |
| Agent      | Go single binary as root                                    |
| Web        | Nginx → Apache → PHP-FPM per user                           |
| DNS        | PowerDNS                                                    |
| Mail       | Postfix, Dovecot, Rspamd, Roundcube                         |
| FTP        | Pure-FTPd (MySQL auth)                                      |

## Development

### Local panel (Laragon, Herd, or similar)

Use `AGENT_DRIVER=fake` on non-Linux hosts. Example:

```bash
composer install && bun install
cp .env.example .env && php artisan key:generate
php artisan migrate --seed
bun run build   # or: composer run dev
```

Set `APP_URL` to your local site URL. Checks: `composer test`, `vendor/bin/pint`, `vendor/bin/phpstan analyse`, `bun run check`, `bun run types:check`.

### Agent (`agent/`, Go)

```bash
cd agent
make check      # vet, tests -race, gofmt
make build      # macOS binaries in bin/
make linux      # static Linux binaries in bin/linux-amd64|arm64/
```

On macOS you can run `empirehostd` against a Unix socket for integration tests; set `AGENT_DRIVER=socket` and `AGENT_SOCKET` in `.env`, then revert to `fake` when done.

### Releases

Push a version tag to run `.github/workflows/release.yml`:

```bash
git tag v1.0.0 && git push origin v1.0.0
```

That builds `installer/build-release.sh` output: `setup.sh`, `empirehost-<version>-linux-{amd64,arm64}.tar.gz`, WHMCS module zip, and `.sha256` files on [GitHub Releases](https://github.com/empiredots/empirecloud/releases).

Local smoke test: `installer/build-release.sh 0.9.0-dev`, copy `dist/` to a server, then `bash setup.sh --package empirehost-0.9.0-dev-linux-amd64.tar.gz`.

## Help

Use [GitHub Discussions](https://github.com/empiredots/empirecloud/discussions) for questions and [Issues](https://github.com/empiredots/empirecloud/issues) for bugs.

## License

[MIT License](LICENSE).