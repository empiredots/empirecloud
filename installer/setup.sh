#!/usr/bin/env bash
#
# EmpireHost installer for a fresh Ubuntu 24.04 server. Run as root:
#
#   wget https://<release-host>/setup.sh
#   bash setup.sh --release-url https://<release-host>/empirehost-<version>-linux-amd64.tar.gz \
#                 --admin-email you@example.com
#
# or with a release package already copied to the server:
#
#   bash setup.sh --package empirehost-<version>-linux-amd64.tar.gz --admin-email you@example.com
#
# Safe to run again: every step checks what is already done, so a run that
# stopped halfway can simply be repeated.

set -Eeuo pipefail
umask 022

# The panel's own PHP. Websites use it by default, and may pick any of the
# site versions below.
readonly PHP_VERSION="8.4"
readonly PHP_BIN="/usr/bin/php$PHP_VERSION"
# PHP versions installed for websites (Ondřej Surý's packages, see
# add_php_repository) unless --php-versions or
# an earlier install says otherwise, and the packages each one gets. A
# package a version does not have (8.5 has opcache built in) is skipped.
readonly DEFAULT_SITE_PHP_VERSIONS="8.3 8.4 8.5"
# How many release trees to keep under releases/ (the active one and one
# previous); older trees are removed after a successful install (prune_releases).
readonly RELEASES_KEEP=2
# Extensions for the panel and every site PHP: apps (WordPress, Laravel, …),
# Redis, image handling, and APCu/igbinary for faster in-memory caching.
readonly PHP_EXTENSION_PACKAGES="mysql pgsql sqlite3 mbstring xml curl intl zip bcmath opcache readline gd imagick soap redis apcu igbinary"
readonly SITE_PHP_PACKAGES="fpm cli common ${PHP_EXTENSION_PACKAGES}"
# WP-CLI, which the panel's WordPress manager runs as each account (see
# install_wp_cli): a pinned release and the SHA-512 it is published with.
readonly WP_CLI_VERSION="2.12.0"
readonly WP_CLI_SHA512="be928f6b8ca1e8dfb9d2f4b75a13aa4aee0896f8a9a0a1c45cd5d2c98605e6172e6d014dda2e27f88c98befc16c040cbb2bd1bfa121510ea5cdf5f6a30fe8832"
readonly PANEL_USER="empirehost"
# The panel's port: 2222 unless chosen otherwise (--panel-port, or from the
# panel), remembered in PANEL_PORT_FILE for later runs.
readonly DEFAULT_PANEL_PORT="2222"
PANEL_PORT="$DEFAULT_PANEL_PORT"
readonly INSTALL_DIR="/usr/local/empirehost"
readonly CONFIG_DIR="/etc/empirehost"
readonly DATA_DIR="/var/lib/empirehost"
readonly LOG_DIR="/var/log/empirehost"
readonly ENV_FILE="$CONFIG_DIR/panel.env"
readonly PANEL_PORT_FILE="$CONFIG_DIR/panel-port"
# Left by the panel while a new port is tried; configure_openresty removes them.
readonly PANEL_PORT_TRIAL_SITE="/etc/openresty/sites-enabled/empirehost-panel-trial.conf"
readonly PANEL_PORT_TRIAL_STATE="$DATA_DIR/panel-port-trial.json"
readonly AGENT_SOCKET="/run/empirehost/agent.sock"
readonly INSTALL_LOG="/var/log/empirehost-install.log"
readonly ACME_DIR="/var/www/empirehost-acme"
# Resolved after OpenResty is installed (see resolve_openresty_main_conf).
OPENRESTY_MAIN_CONF=""
# phpMyAdmin runs as its own user, which can read neither the panel's
# configuration nor customer files. These paths are also in
# installer/files/php-fpm-phpmyadmin.conf, phpmyadmin-config.inc.php and
# phpmyadmin-sso.php.
readonly PMA_USER="empirehost-pma"
readonly PMA_CONFIG_DIR="/etc/empirehost-pma"
readonly PMA_DATA_DIR="/var/lib/empirehost-pma"
# Webmail (Roundcube) runs as its own user too, with its own MariaDB user and
# database. These paths are also in installer/files/php-fpm-webmail.conf,
# roundcube-config.inc.php and roundcube-empirehost_sso.php.
readonly WEBMAIL_USER="empirehost-webmail"
readonly WEBMAIL_CONFIG_DIR="/etc/empirehost-webmail"
readonly WEBMAIL_DATA_DIR="/var/lib/empirehost-webmail"
readonly WEBMAIL_DB="roundcube"
# Pure-FTPd reads FTP logins from the panel's database as this MariaDB user,
# which may only read the v_ftp_users view. The hyphen keeps it out of the
# names customers can give their database users (<username>_<name>).
readonly FTP_DB_USER="empirehost-ftp"
readonly FTP_PASSIVE_PORTS="35000 35999"
# Pure-FTPd reads its key and certificate from this one file, and only at start.
readonly FTP_CERTIFICATE="/etc/ssl/private/pure-ftpd.pem"
# Every hosting account is in this group; sshd gives its members SFTP only
# (installer/files/sshd-sftp.conf). The agent adds new accounts.
readonly SFTP_GROUP="empirehost-sftp"
# Accounts whose package allows SSH are in this group too; sshd gives them
# a shell in their jail ($DATA_DIR/jail/<user>, built by the agent).
readonly SSH_GROUP="empirehost-ssh"
readonly SFTP_SSHD_CONF="/etc/ssh/sshd_config.d/empirehost-sftp.conf"
readonly DKIM_SELECTOR="empirehost"
# PowerDNS serves the zones of hosting accounts from its own database; the
# agent changes them through PowerDNS's API with this key (root only).
readonly DNS_API_KEY_FILE="$CONFIG_DIR/pdns-api-key"
readonly DNS_API_PORT="8081"
readonly PDNS_CONF="/etc/powerdns/pdns.d/empirehost.conf"
# Postfix and Dovecot read mail domains and mailboxes from the panel's
# database as this MariaDB user, which may only read the v_mail_* views.
readonly MAIL_DB_USER="empirehost-mail"
readonly POSTFIX_MAPS_DIR="/etc/postfix/empirehost"
# Forwarded mail gets an SRS envelope sender from empirehostd srs, which runs as
# this user and answers Postfix on a socket in its spool (path relative to
# the spool, where Postfix's daemons run).
readonly SRS_USER="empirehost-srs"
readonly SRS_SOCKET="empirehost-srs/srs.sock"
# Rspamd signs the mail of hosting accounts' domains with these DKIM keys
# (<domain>.<selector>.key); the agent writes them and the selector map.
readonly RSPAMD_DKIM_DIR="/var/lib/rspamd/dkim"
readonly RSPAMD_MAP_DIR="/etc/rspamd/empirehost"
readonly DNS_REPORT="$CONFIG_DIR/dns-records.txt"
readonly RELEASE_REPO="empiredots/empirecloud"
# GPG public key that signs the release checksum files (.sha256.asc), embedded
# here because setup.sh is downloaded on its own and cannot read a key out of
# the very tarball it is checking. While it is empty, signature checking is
# skipped and only the SHA-256 checksum is enforced; paste the armored public
# key here — and its primary-key fingerprint (uppercase, no spaces) in
# RELEASE_SIGNING_FPR — to require a valid signature on every downloaded
# release. Its private half lives only in the release workflow's
# GPG_PRIVATE_KEY secret, so nothing secret is kept in the repo.
readonly RELEASE_SIGNING_KEY='-----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGsVgAgBEAC8GYvyJ0qyTLCmfYq8o5F5MoDSeaFZV2U0wmm3Zrya7P474oAP
8wwO0PYTKVM5+0AgT8n8ikTnH/TGuXj+TUhAj0tJYgbqwq1E+fkwE3MxVfDSNrqm
wnQ2vWiISgTApSrgKcRvba6991/lo9jgVamAKgWsF9aIGM/Usjjctna3LAg9mhUd
QyScDHRp0qtycglkBcb/wkVEVRCdd3jaKRVFSblmntrPjRw17aU5v3xRl0iGG2NP
vKDowMiTY/s4LUBEg5yBVHaUlyE9d+wLCGVFY+DYJ0olKXSjMLvJH6TdfbRGsERD
27VzkU9YErk67+ts0NyuFEfMWtty3YubbnmLT3O6BzSBLBKaSC7HLmAftRDDYZJJ
CElx3LAtuBNuJ9ZxWDFY2xIdM15dEnvHf407bBW/dy6wzYZ2dMQH5cY0DOjxMLTJ
QQqzS6sUvDtt0ohnhqEFqrLfrVIv6RbrJtKLIXM7cKYqf5/f51RhohD5lOfJhksy
rVT/F495y9S5xQcHe94Eax14NNCfTVJuYf4dJ1vc7Tm5RET2LA8Y+p0KBq/TCCNR
3jL0W9BdeX2AGkM7WWoeVJQ8YbzMONK2/waKsxwp5hzH+ev1wOB9AfzYmQtljFU7
p4JxK0edy/xVfWwmfOU9iEmSC+ZGRkw9fOYw10hZMkCk5yluVfy2CjeJhwARAQAB
tC5yM2RtNHN0M3IgKFJlbGVhc2UpIDxyZWxlYXNlQGVtcGlyZWhvc3Quc3BhY2U+
iQJUBBMBCgA+FiEEBDeBfH50T1oxjXI8l5uy3KFgR3cFAmsVgAgCGwMFCQPCZwAF
CwkIBwIGFQoJCAsCBBYCAwECHgECF4AACgkQl5uy3KFgR3csvg//XjpzFrqWbH1d
oycHaK2nRRVyGiiMyPGmnERcfOAXXJzhfIGQ9JqiJSeg0QXyYnBibUgSHlSlYciA
Y+jC8iPQZYK7tl9p3f2S8aiilJwiLo6h8zLZyxbFckJ4fB4u+afCO7IAAzbqqMn2
0/3yxHq9StpE6+jSNwVo1gl7lqbTXzmCxxtCWahvipigyVNGaPGawl1EkEvYf9uY
a4NDajKOgIGUmW94Kd8DYHr9UnsGQ7yyJIUlSn07fkPh5vdUVk5rzQs22VMvz3Yf
P97ZmCFlnOiqfvFnunzeRNyLcdoWWFVq+w7VGBjGyWt/UIEPMYplBWYb96kBhNQm
g3MruWM/PjHZOpRtjADo0jdP0Ww4kq8r7nWdjklLlCH3XrOl8hAvSHBnHWY3KyI6
ManmaAUaKgKh/GLaQZY3buXCqtgsXJDlbSLBRi8RaubIoxLQto2nE6B/4VrDV55a
bskey9fYlt/pSQqhqUGBZ3c9/8wD/jlFSm3zFxShkrj/Ozyol8h6GsUxzWWqDthd
2OuaPeerpjmc4T9VnisnvCDkgF7UJmhLn7CBmAzT2sXmR8Z8rrWJVzVtox69xcOr
QQLZ9QDL+QxZQeInNMylUENAavjS8JFFVndNc8t8/jDtqSyeekoNBdH3hHbsZ07+
Efdi9oimjL5HSKUuTjU2CqfofYA2FHu5Ag0EaxWACAEQAMO/RfylRQv6ewqof8jO
YLicd2mYbfaMUP4REiE9mACkBEyyltgV5AqqV+coPq9MiA19rWM2DdLIUakdKLjJ
FxkaskJlAAX9nR/0Cd0X7FJ8Ta7mveFwk/5FUmQey7C727rXjbt6WDRoHkeUnTL5
h1OO8svLB1dhNzFGggvzzFJkyr+sRmwHH0kOV4KHEF6xobmVy8jqgwk5ebUC/v+C
awG97fkHCTqh05KPu2INq6HrPzmbUyfjmAPa64+xyOzhBqUjQi15+p+k6Lwue8qO
ZD5qBwWyU7w7oJz8fMD6ToUr4ECBWwxrE9bCW1pWwoOuhHfw0YwGcVAKNaC6x4uu
ZSpJNeV9leiO33/OJ/PBvm5BJ6sx9DoZLoPQ7NyUGGpYt3NbX8tr7C7N1ivk/9n8
1F10B2dolEjXKT1slT4WjwgUWSXY4cfGb7H+TFKVMriQN5f1y+JLW4H2RNJzHI5s
fjjImz2XrWiU+t4if59mb19SxTKaqvPspr6zR3PhmgcSNrz/E6Iwz7JMs0zUY+Qk
gGOGsxAK+XiC1uZj6F8AumWnvdZMMloo7n7SDDN95rx3MnuWsZRnKV8m/k2Fl63v
cQhPmFlxakzdoat0HTF4Cr/t6IT9TvDkFK2GzTlEBg7pfnjgi38m3NfVQVRxfFmu
wtzqfdlPIeGovJKdEWpU5KB/ABEBAAGJAjwEGAEKACYWIQQEN4F8fnRPWjGNcjyX
m7LcoWBHdwUCaxWACAIbDAUJA8JnAAAKCRCXm7LcoWBHdzL8EAC2YNCfLW2h+7iy
S18QwYnZbP0PmV+w3w4aKYfRYZcFfzI0XbRqB6FuTJlgPIBQJ8NLCPsUGRVkbZop
I5ksQr2DW57rVxcc0wZt5Wooevzc1RAwz2fyO8zO3vr3M0ESJuj6bQsixHsS+KUz
+ims78Hy4E5oLXwzPj0KVV9fT9pLkYM8LiBPMQFXeVK8SgvNv68l0/mHRqd7y7p9
eAOjSjJW/jqycqA5cX3XzMgRm+uteomz3wvqfDZvkFynKzx4dl6buZ8Pn4hU7o1T
QWojUNBlTCbP7bpWkLQ9cUBcwM2nc+JLIKTVEvnmjlSeY1V1+NXaN14fKuRUGA5V
gqBQnEOxqapc/1pG1KeQ7zM7yxHT/8fkPtoSnp+lUWinNl7CAisHf2n5Mg/YoqOH
iKtfbj7AjkaMHIqRyg+DciIH1x3l6TN9b1qlonjoMsocaXOoH0JwVTv9WeWQpMLM
rQuBNDb9vpJbsSOlquUzfhhMuV3AYvd7kTXs1i4Z7CwqkObNitXoLNQAP1KB4CTW
5tSvMhU6TWrS0HhlxhfGOOJwoI3XG0LVy5MQBy5iIE2eMOC9daBH4HsnG2zID+kR
od3qmg901/YTDGrW7xvz/dOULzqSe8xIIZFiOZsB+u/6+oq/K9Etj8LDZjRDP0+k
nwgvZjSiuEYD+qpCSrqN/ve8O3D8Yw==
=68b8
-----END PGP PUBLIC KEY BLOCK-----'
readonly RELEASE_SIGNING_FPR='0437817C7E744F5A318D723C979BB2DCA1604777'
# Public DNS over HTTPS, asked in this order. A resolver's cache can still
# hold a record that just changed (a Cloudflare node kept an old PTR for its
# whole TTL), so a check that fails with one asks the next before failing.
readonly DNS_RESOLVERS=("https://cloudflare-dns.com/dns-query" "https://dns.google/resolve")
# The addresses Cloudflare's proxy reaches websites from
# (https://www.cloudflare.com/ips/); a sign-in through it is not counted by
# fail2ban, which would otherwise block Cloudflare itself.
readonly CLOUDFLARE_RANGES=(
    173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18
    108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17
    162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22
    2400:cb00::/32 2606:4700::/32 2803:f800::/32 2405:b500::/32 2405:8100::/32
    2a06:98c0::/29 2c0f:f248::/32
)
readonly POLICY_RC="/usr/sbin/policy-rc.d"
readonly POLICY_RC_MARKER="# empirehost setup.sh: temporary"
# needrestart's rules that keep the network services from being restarted
# after a library update (needrestart_network_rules).
readonly NEEDRESTART_CONF="/etc/needrestart/conf.d/empirehost.conf"
# The site PHP versions installed so far, one per line, so an upgrade keeps
# installing (and configuring) the same ones.
readonly PHP_VERSIONS_FILE="$CONFIG_DIR/php-versions"
# Journaled user quota options (vfsv1, in aquota.user) that configure_quota
# adds to the /etc/fstab line of the filesystem holding /home.
readonly QUOTA_OPTIONS="usrjquota=aquota.user,jqfmt=vfsv1"

# Stamped by installer/build-release.sh into the setup.sh published with each
# release, so that script installs its own version by default. Empty in the
# repository, where setup.sh installs the latest release instead.
EMPIREHOST_VERSION=""

package_file=""
release_url=""
server_hostname=""
admin_user="admin"
admin_email=""
assume_yes=0
force=0
# A backup of the panel itself (Backup page of the old panel, "Backup sistem
# panel") to bring back on this server; see restore_system.
restore_file=""
public_ip=""
public_ip_given=0
skip_dns_check=0
requested_version=""
requested_php_versions=""
reconfigure=0
allow_downgrade=0
requested_panel_port=""

# Filled in while installing.
arch=""
server_ip=""
work_dir=""
release_dir=""
version=""
db_password=""
admin_password=""
stale_release=""
previous_hostname=""
previous_panel_port=""
ssl_status=""
dkim_public_key=""
dns_report_lines=()
# Mount point whose user quotas configure_quota turned on or found on; empty
# when disk quotas are not enforced on this server.
quota_mount=""
# Set while our temporary policy-rc.d is in place.
policy_rc_created=0
# The PHP versions websites can use, resolved by resolve_php_versions.
site_php_versions=()

if [[ -t 1 ]]; then
    bold=$'\033[1m' green=$'\033[32m' yellow=$'\033[33m' red=$'\033[31m' reset=$'\033[0m'
else
    bold="" green="" yellow="" red="" reset=""
fi

step() { printf '\n%s==> %s%s\n' "$bold" "$*" "$reset"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '%s    ! %s%s\n' "$yellow" "$*" "$reset" >&2; }
die() {
    printf '\n%sFAILED: %s%s\n' "$red" "$*" "$reset" >&2
    exit 1
}

usage() {
    cat <<'USAGE'
Usage: bash setup.sh [options]

Package source (default: release from github.com/empiredots/empirecloud):
  --version X           install a specific version, e.g. 0.2.0 (default: this setup.sh's
                        release version, or the latest release)
  --package FILE        release .tar.gz already on the server
  --release-url URL     download release file (HTTPS); checksum from URL.sha256

First admin:
  --admin-email EMAIL   admin email (prompted if omitted)
  --admin-user NAME     admin username (default: admin)

Requirements before install:
  - Clean Ubuntu 24.04 LTS, root access
  - Hostname must be an FQDN, e.g. server1.yourdomain.com
  - A record hostname -> this server's public IP (with Cloudflare: DNS only, not proxied)
  - PTR (reverse DNS) public IP -> hostname, set at your VPS provider
  - Ports 80, 443 and 2222 open from the internet (Let's Encrypt SSL, websites, panel)

Other:
  --hostname NAME       server hostname (default: output of `hostname -f`)
  --public-ip IP        public IP when behind NAT (default: detected)
  --skip-dns-check      skip A record & PTR checks (testing only; SSL will be self-signed)
  --php-versions LIST   PHP versions for websites, e.g. "8.3 8.4" (first install default:
                        8.3 8.4 8.5); 8.4 is always included, and installed versions are never removed
  --panel-port PORT     panel port (default: 2222, or previously chosen port);
                        1024-65535, not another service port on this server
  --allow-downgrade     allow installing an older version than the installed release
  --reconfigure         rerun all configuration steps with the installed release,
                        without downloading packages or installing system packages;
                        used by the panel to change hostname (with --hostname)
  --yes                 do not ask for confirmation
  --force               skip "clean server" checks (not recommended)
  --restore-system FILE restore panel from an old system backup (Backup menu):
                        panel database, data keys, DKIM keys, and uploads.
                        Hosting accounts, domains, databases, and mail are recreated (empty);
                        content comes back from account backups via the Backup menu
  -h, --help            show this help
USAGE
}

need_value() {
    if [[ -z "${2:-}" || "$2" == --* ]]; then
        die "option $1 requires a value"
    fi
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --package) need_value "$1" "${2:-}"; package_file="$2"; shift 2 ;;
            --release-url) need_value "$1" "${2:-}"; release_url="$2"; shift 2 ;;
            --admin-email) need_value "$1" "${2:-}"; admin_email="$2"; shift 2 ;;
            --admin-user) need_value "$1" "${2:-}"; admin_user="$2"; shift 2 ;;
            --hostname) need_value "$1" "${2:-}"; server_hostname="$2"; shift 2 ;;
            -y | --yes) assume_yes=1; shift ;;
            --reconfigure) reconfigure=1; shift ;;
            --allow-downgrade) allow_downgrade=1; shift ;;
            --panel-port) need_value "$1" "${2:-}"; requested_panel_port="$2"; shift 2 ;;
            --force) force=1; shift ;;
            --restore-system) need_value "$1" "${2:-}"; restore_file="$2"; shift 2 ;;
            --public-ip) need_value "$1" "${2:-}"; public_ip="$2"; public_ip_given=1; shift 2 ;;
            --skip-dns-check) skip_dns_check=1; shift ;;
            --version) need_value "$1" "${2:-}"; requested_version="${2#v}"; shift 2 ;;
            --php-versions) need_value "$1" "${2:-}"; requested_php_versions="$2"; shift 2 ;;
            -h | --help) usage; exit 0 ;;
            *) usage >&2; die "unknown option: $1" ;;
        esac
    done
}

on_error() {
    printf '\n%sInstallation stopped due to an error at line %s.%s\n' "$red" "$1" "$reset" >&2
    printf 'Log lengkap: %s\n' "$INSTALL_LOG" >&2
    printf 'Fix the problem and run setup.sh again; safe steps are retried automatically.\n' >&2
}

cleanup() {
    remove_policy_rc

    if [[ -n "$work_dir" && -d "$work_dir" ]]; then
        rm -rf "$work_dir"
    fi
}

# Stop packages from starting services while they install, by answering
# every request with 101 ("action not allowed"). One left behind by an
# interrupted earlier run is recognized by its marker and reused.
block_service_starts() {
    if [[ ! -e "$POLICY_RC" ]]; then
        printf '#!/bin/sh\n%s, removed when it finishes.\nexit 101\n' "$POLICY_RC_MARKER" >"$POLICY_RC"
        chmod 0755 "$POLICY_RC"
    elif ! grep -qF "$POLICY_RC_MARKER" "$POLICY_RC"; then
        warn "$POLICY_RC already exists and was not created by setup.sh; left unchanged"
        return
    fi

    policy_rc_created=1
}

# Remove our policy-rc.d (never someone else's). Also runs from cleanup, so
# a failed install never leaves services unable to start.
remove_policy_rc() {
    if ((policy_rc_created)); then
        rm -f "$POLICY_RC"
        policy_rc_created=0
    fi
}

# Run a command with its output going only to the install log, and stop with
# a message on the terminal if it fails.
quietly() {
    if ! "$@" >>"$INSTALL_LOG" 2>&1; then
        die "step failed: $* (see $INSTALL_LOG)"
    fi
}

# Set KEY=VALUE in the panel's .env, replacing the line or appending it.
set_env_value() {
    if grep -q "^$1=" "$ENV_FILE"; then
        sed -i "s|^$1=.*|$1=$2|" "$ENV_FILE"
    else
        printf '%s=%s\n' "$1" "$2" >>"$ENV_FILE"
    fi

    chown "root:$PANEL_USER" "$ENV_FILE"
    chmod 0640 "$ENV_FILE"
}

# Add KEY=VALUE to the panel's .env only when KEY is missing, so a value
# someone changed by hand is kept.
add_env_value() {
    if ! grep -q "^$1=" "$ENV_FILE"; then
        set_env_value "$1" "$2"
    fi
}

# Value of KEY in the panel's .env, or nothing.
env_value() {
    if [[ -f "$ENV_FILE" ]]; then
        sed -n "/^$1=/{s/^$1=//p;q;}" "$ENV_FILE"
    fi
}

# Replace KEY's value when it is still the one setup.sh wrote for the
# previous hostname or port; a value someone changed by hand is kept.
follow_env_value() {
    if [[ "$(env_value "$1")" == "$2" ]]; then
        set_env_value "$1" "$3"
    fi
}

# Copy a config template, filling in {{NAME}} placeholders.
render() {
    sed \
        -e "s|{{PANEL_PORT}}|$PANEL_PORT|g" \
        -e "s|{{INSTALL_DIR}}|$INSTALL_DIR|g" \
        -e "s|{{CONFIG_DIR}}|$CONFIG_DIR|g" \
        -e "s|{{DATA_DIR}}|$DATA_DIR|g" \
        -e "s|{{LOG_DIR}}|$LOG_DIR|g" \
        -e "s|{{HOSTNAME}}|$server_hostname|g" \
        -e "s|{{ACME_DIR}}|$ACME_DIR|g" \
        "$1" >"$2"

    if grep -q '{{[A-Z_]*}}' "$2"; then
        die "unfilled placeholder in $2"
    fi
}

# Run an artisan command as the panel user from the release being installed.
# umask 027 keeps the files it writes (such as the config cache, which holds
# APP_KEY and the database password) away from other local users.
artisan() {
    (
        umask 027
        cd "$release_dir/panel"
        runuser -u "$PANEL_USER" -- env HOME="$DATA_DIR" "$PHP_BIN" artisan "$@" --no-interaction
    )
}

# Create a directory owned by the panel user if it is missing. Existing paths
# are never chowned and symlinks are refused, so a compromised panel cannot
# trick a later run into handing a system directory over to it.
ensure_dir() {
    if [[ -L "$1" ]]; then
        die "$1 is a symlink but should be a directory; remove it and retry"
    fi

    if [[ ! -d "$1" ]]; then
        install -d -m 0750 -o "$PANEL_USER" -g "$PANEL_USER" "$1"
    fi
}

# Ask public DNS (DNS_RESOLVERS, or only resolver $3) so the answer matches
# what Let's Encrypt and remote mail servers see, not this server's /etc/hosts
# or resolver cache. Prints one value per line: TXT strings joined and
# unquoted, trailing dots removed. Fails only if no resolver answers.
dns_lookup() {
    local name="$1" type="$2" url response
    local resolvers=("${DNS_RESOLVERS[@]}")

    if [[ -n "${3:-}" ]]; then
        resolvers=("$3")
    fi

    for url in "${resolvers[@]}"; do
        if response="$(curl -fsS --max-time 10 -H 'accept: application/dns-json' \
            "$url?name=$name&type=$type" 2>/dev/null)"; then
            DNS_RESPONSE="$response" DNS_TYPE="$type" python3 - <<'PY'
import json, os, re

codes = {"A": 1, "AAAA": 28, "TXT": 16, "PTR": 12}
wanted = codes[os.environ["DNS_TYPE"]]

for answer in json.loads(os.environ["DNS_RESPONSE"]).get("Answer", []):
    if answer.get("type") != wanted:
        continue
    value = answer.get("data", "")
    if wanted == 16:
        parts = re.findall(r'"((?:[^"\\]|\\.)*)"', value)
        value = "".join(parts) if parts else value
    print(value.rstrip("."))
PY
            return 0
        fi
    done

    return 1
}

# Ask each resolver for name/type until the answer passes the function
# $3; dns_answer is that answer, or else the first one, for the message.
# Returns 1 when no answer passes, 2 when no resolver answered at all.
dns_agrees() {
    local name="$1" type="$2" check="$3" url answer reached=0
    dns_answer=""

    for url in "${DNS_RESOLVERS[@]}"; do
        answer="$(dns_lookup "$name" "$type" "$url")" || continue

        if ((reached == 0)); then
            dns_answer="$answer"
        elif "$check" "$answer"; then
            warn "$type $name: some DNS resolvers still cache an old value ($(paste -sd ' ' <<<"$dns_answer")); usually clears within an hour"
        fi

        if "$check" "$answer"; then
            dns_answer="$answer"
            return 0
        fi

        reached=1
    done

    if ((reached)); then
        return 1
    fi

    return 2
}

a_is_public_ip() {
    [[ "$1" == "$public_ip" ]]
}

ptr_is_hostname() {
    grep -qx "$server_hostname" <<<"$1"
}

normalize_ipv6() {
    python3 -c 'import ipaddress, sys; print(ipaddress.ip_address(sys.argv[1]).compressed)' "$1" 2>/dev/null || true
}

# release_download_tag prints the GitHub tag for a published release that
# includes empirehost-<version>-linux-<arch>.tar.gz, trying v<version> and
# <version> (tags are not always prefixed with v).
release_download_tag() {
    local wanted="$1"
    EMPIREHOST_RELEASE_REPO="$RELEASE_REPO" EMPIREHOST_RELEASE_WANTED="$wanted" EMPIREHOST_RELEASE_ARCH="$arch" python3 -c '
import json, os, urllib.error, urllib.request

repo = os.environ["EMPIREHOST_RELEASE_REPO"]
wanted = os.environ["EMPIREHOST_RELEASE_WANTED"]
arch = os.environ["EMPIREHOST_RELEASE_ARCH"]
asset = f"empirehost-{wanted}-linux-{arch}.tar.gz"
headers = {"Accept": "application/vnd.github+json", "User-Agent": "empirehost-setup.sh"}

for tag in (f"v{wanted}", wanted):
    url = f"https://api.github.com/repos/{repo}/releases/tags/{tag}"
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            data = json.load(resp)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            continue
        raise SystemExit(1)
    except Exception:
        raise SystemExit(1)
    if data.get("draft") or not data.get("published_at"):
        continue
    for entry in data.get("assets") or []:
        if entry.get("name") == asset:
            print(tag)
            raise SystemExit(0)
raise SystemExit(1)
'
}

# When setup.sh is run from a git checkout, use dist/ if a matching package
# was built locally (installer/build-release.sh).
local_dist_package() {
    local wanted="$1" script_dir repo_root pkg
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    [[ "$(basename "$script_dir")" == installer ]] || return 1
    repo_root="$(cd "$script_dir/.." && pwd)"
    pkg="$repo_root/dist/empirehost-$wanted-linux-$arch.tar.gz"
    [[ -f "$pkg" ]] || return 1
    printf '%s' "$pkg"
}

release_package_unavailable_message() {
    local wanted="$1"
    cat <<EOF
no published release package empirehost-$wanted-linux-$arch.tar.gz on github.com/$RELEASE_REPO.

Publish one by pushing a version tag (for example v$wanted or $wanted) so the release workflow runs, or build on a machine with the toolchain and install from the file:

  installer/build-release.sh $wanted
  bash setup.sh --package dist/empirehost-$wanted-linux-$arch.tar.gz --admin-email ...

If you already built the package on this server from a git clone, dist/ is picked up automatically on the next run.
EOF
}

# Without --package or --release-url, install from GitHub releases: the
# version given with --version, the version this setup.sh was released with,
# or else the latest release.
resolve_github_release() {
    local wanted="${requested_version:-$EMPIREHOST_VERSION}"

    if [[ -z "$wanted" ]]; then
        wanted="$(latest_release_version)" ||
            die "could not fetch the latest release from github.com/$RELEASE_REPO (no GitHub Release yet, private repo, or network error). Publish a Release containing setup.sh and empirehost-<version>-linux-$arch.tar.gz, or install from a file: bash setup.sh --package /path/empirehost-<version>-linux-$arch.tar.gz --admin-email ..."
    fi

    local version_re='^[0-9A-Za-z][0-9A-Za-z._-]*$'
    [[ "$wanted" =~ $version_re ]] || die "invalid version: $wanted"

    # Known before anything is installed: refuse an older release right away.
    guard_downgrade "$wanted"

    local tag local_pkg
    if tag="$(release_download_tag "$wanted")"; then
        release_url="https://github.com/$RELEASE_REPO/releases/download/$tag/empirehost-$wanted-linux-$arch.tar.gz"
        return
    fi

    if local_pkg="$(local_dist_package "$wanted")"; then
        info "Using local package $local_pkg (not on GitHub yet)"
        package_file="$local_pkg"
        return
    fi

    die "$(release_package_unavailable_message "$wanted")"
}

# release_older_than reports success when release $1 is older than release $2,
# comparing version numbers with sort -V; a -suffix (like -dev) on $1 is
# ignored, so 0.7.2-dev counts as 0.7.2. Equal versions are not "older".
release_older_than() {
    local a="${1%%-*}" b="$2"

    [[ "$a" != "$b" && "$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n 1)" == "$a" ]]
}

# The release that introduced the cron-scope PAM hook; a empirehostd older than
# this does not understand "empirehostd cron-scope". Use the first EmpireCloud
# release that shipped the hook (0.0.x), not a legacy 0.7.x line — sort -V treats
# 0.0.8 as older than 0.7.2, which would block current 0.0.x installs.
readonly CRON_SCOPE_SINCE="0.0.1"

# Refuse to install release $1 over a newer release: its code would not know
# the database the newer one migrated (migrations only go forward), so an
# old setup.sh from the website could quietly break a server. Development
# builds (versions with a suffix, like 0.10.1-dev) have no order against
# releases, so only an installed release is protected.
guard_downgrade() {
    local wanted="$1" installed=""

    # Only treat a release as "installed" after verify_install wrote installed;
    # failed runs may have current/ and PAM/cron lines but are not finished yet.
    if [[ -f "$CONFIG_DIR/installed" && -L "$INSTALL_DIR/current" ]]; then
        installed="$(head -n 1 "$INSTALL_DIR/current/VERSION" 2>/dev/null || true)"
    fi

    # Refused even with --allow-downgrade: a empirehostd older than CRON_SCOPE_SINCE
    # does not understand "empirehostd cron-scope", and its setup.sh will not remove
    # the PAM line (it predates it), so every cron job would run an unknown
    # command. The admin removes the line first if the downgrade is deliberate.
    if grep -qsF 'empirehostd cron-scope' /etc/pam.d/cron && release_older_than "$wanted" "$CRON_SCOPE_SINCE"; then
        die "installer blocked $wanted: /etc/pam.d/cron already has empirehostd cron-scope but this setup.sh is too old (update: git pull in your empirecloud clone, then rerun installer/setup.sh). This is not a real package downgrade."
    fi

    if ((allow_downgrade)) || [[ -z "$installed" || "$installed" == *-* || "$installed" == "$wanted" ]]; then
        return
    fi

    if [[ "$(printf '%s\n%s\n' "$wanted" "$installed" | sort -V | head -n 1)" == "$wanted" ]]; then
        die "version $wanted is older than the installed EmpireHost ($installed). Use setup.sh from the installed release ($INSTALL_DIR/current/setup.sh) or newer; add --allow-downgrade only when intentionally downgrading"
    fi
}

# guard_restore_target refuses a --restore-system onto a server that already
# runs the panel with hosting accounts, unless --force. It is called in
# preflight (before anything is reconfigured) and again right before the
# database is dropped. Fail-closed: if the panel database is present but its
# accounts cannot be counted, it stops rather than risk overwriting them. On a
# fresh server (no MariaDB, or no empirehost database yet) there is nothing to guard.
guard_restore_target() {
    ((force)) && return 0
    command -v mariadb >/dev/null || return 0
    systemctl is-active --quiet mariadb 2>/dev/null || return 0
    mariadb -N -e "SHOW DATABASES LIKE 'empirehost'" 2>/dev/null | grep -qx empirehost || return 0

    local hosting
    hosting="$(mariadb -N empirehost -e "SELECT COUNT(*) FROM users WHERE role = 'user'" 2>/dev/null)" ||
        die "panel database 'empirehost' exists but hosting account count could not be read; aborted for safety (add --force if you intend to overwrite)"

    if [[ "$hosting" != 0 ]]; then
        die "this server's panel already has $hosting hosting accounts; system backup restore is only for a new server (or add --force to overwrite)"
    fi
}

latest_release_version() {
    local response
    response="$(curl -fsSL --proto '=https' --max-time 20 -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/$RELEASE_REPO/releases/latest")" || return 1

    RELEASE_JSON="$response" python3 -c \
        'import json, os; print(json.loads(os.environ["RELEASE_JSON"])["tag_name"].lstrip("v"))'
}

cert_expiry() {
    openssl x509 -enddate -noout -in "$1" | cut -d= -f2
}

is_private_ip() {
    local private_re='^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.)'
    [[ "$1" =~ $private_re ]]
}

preflight() {
    step "Checking server"

    if [[ -n "$restore_file" ]]; then
        check_restore_file
        # Refuse a restore onto a server that already has hosting accounts now,
        # before anything is reconfigured, not after.
        guard_restore_target
    fi

    [[ -r /etc/os-release ]] || die "could not read /etc/os-release"

    local os_id os_version os_name
    os_id="$(. /etc/os-release && printf '%s' "${ID:-}")"
    os_version="$(. /etc/os-release && printf '%s' "${VERSION_ID:-}")"
    os_name="$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-unknown}")"

    if [[ "$os_id" != ubuntu || "$os_version" != 24.04 ]]; then
        die "EmpireHost currently supports only Ubuntu 24.04 LTS (detected: $os_name)"
    fi

    case "$(uname -m)" in
        x86_64) arch=amd64 ;;
        aarch64 | arm64) arch=arm64 ;;
        *) die "architecture $(uname -m) is not supported" ;;
    esac

    command -v systemctl >/dev/null || die "systemd not found"

    local tool
    for tool in curl python3; do
        command -v "$tool" >/dev/null || die "$tool not found; install first with: apt install $tool"
    done

    local memory_mb disk_free_mb
    memory_mb="$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)"
    disk_free_mb="$(df -Pm / | awk 'NR == 2 {print $4}')"

    if ((memory_mb < 900)); then
        die "minimum RAM is 1 GB (detected ${memory_mb} MB)"
    fi

    if ((memory_mb < 1900)); then
        warn "RAM is ${memory_mb} MB; 2 GB or more is recommended for a hosting server"
    fi

    if ((disk_free_mb < 5120)); then
        die "minimum free disk space is 5 GB (${disk_free_mb} MB free)"
    fi

    local other_panel
    for other_panel in /usr/local/cpanel /usr/local/directadmin /usr/local/hestia /usr/local/vesta \
        /usr/local/CyberCP /usr/local/ispconfig /www/server/panel /etc/webmin; do
        if [[ -e "$other_panel" ]]; then
            die "another control panel detected at $other_panel; install EmpireHost on a fresh server"
        fi
    done

    # A server we already started installing on is allowed to have our own packages.
    if [[ ! -f "$CONFIG_DIR/.setup-started" && $force -eq 0 ]]; then
        local package
        for package in apache2 openresty mysql-server mariadb-server "php$PHP_VERSION-fpm" bind9 pdns-server; do
            if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q "install ok installed"; then
                die "server is not clean: package $package is already installed. Use a fresh server (recommended) or add --force"
            fi
        done
    fi

    # The hostname everything was configured for last time, to follow a
    # change of hostname (--hostname).
    previous_hostname="$(head -n 1 /etc/mailname 2>/dev/null || true)"

    resolve_panel_port

    if [[ -z "$server_hostname" ]]; then
        server_hostname="$(hostname -f 2>/dev/null || hostname)"
    fi

    server_hostname="$(printf '%s' "$server_hostname" | tr '[:upper:]' '[:lower:]')"

    local hostname_re='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$'
    [[ "$server_hostname" =~ $hostname_re ]] || die "invalid hostname: $server_hostname (set with --hostname)"

    if [[ "$server_hostname" != *.* ]]; then
        warn "hostname \"$server_hostname\" is not an FQDN; use something like server1.yourdomain.com (set with --hostname)"
    fi

    # Only a routing lookup: nothing is sent to 1.1.1.1.
    server_ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}' || true)"

    local username_re='^[a-z][a-z0-9]{2,15}$'
    [[ "$admin_user" =~ $username_re ]] || die "admin username must be 3-16 lowercase letters/digits and start with a letter"

    if [[ -z "$admin_email" && ! -f "$CONFIG_DIR/admin-created" ]]; then
        if { : </dev/tty; } 2>/dev/null; then
            read -r -p "First admin email: " admin_email </dev/tty
        else
            die "set the admin email with --admin-email"
        fi
    fi

    local email_re='^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
    if [[ ! -f "$CONFIG_DIR/admin-created" && ! "$admin_email" =~ $email_re ]]; then
        die "invalid admin email: $admin_email"
    fi

    if ((reconfigure)); then
        [[ -f "$CONFIG_DIR/installed" && -L "$INSTALL_DIR/current" ]] ||
            die "--reconfigure is only for servers where EmpireHost is already installed"
        [[ -z "$package_file$release_url$requested_version" ]] ||
            die "--reconfigure uses the installed release; do not combine with --package, --release-url, or --version"
        return
    fi

    if [[ -n "$package_file" && -n "$release_url" ]]; then
        die "choose one of: --package or --release-url"
    fi

    if [[ -n "$requested_version" && (-n "$package_file" || -n "$release_url") ]]; then
        die "--version cannot be combined with --package or --release-url"
    fi

    if [[ -z "$package_file" && -z "$release_url" ]]; then
        resolve_github_release
    fi

    if [[ -n "$package_file" ]]; then
        [[ -f "$package_file" ]] || die "package file not found: $package_file"
        package_file="$(cd "$(dirname "$package_file")" && pwd)/$(basename "$package_file")"
    fi

    if [[ -n "$release_url" && "$release_url" != https://* ]]; then
        die "--release-url must use https://"
    fi
}

# Hard requirements: the hostname must resolve to this server (Let's Encrypt
# checks it) and the IP must resolve back to the hostname (mail servers check
# it). Both are read from public DNS, so a stale local cache cannot fool us.
check_dns() {
    step "Checking DNS requirements (A record & PTR)"

    if ((skip_dns_check)); then
        warn "DNS checks skipped (--skip-dns-check): SSL will be self-signed and panel mail may be marked as spam"
        public_ip="${public_ip:-$server_ip}"
        return
    fi

    [[ "$server_hostname" == *.* ]] ||
        die "hostname must be an FQDN, e.g. server1.yourdomain.com (set with --hostname)"

    public_ip="${public_ip:-$server_ip}"
    local ipv4_re='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
    [[ "$public_ip" =~ $ipv4_re ]] || die "server public IP not detected; set with --public-ip"

    local status=0
    dns_agrees "$server_hostname" A a_is_public_ip || status=$?

    if ((status == 2)); then
        die "could not reach public DNS (cloudflare-dns.com / dns.google) to check the A record"
    fi

    if ((status == 1)) && [[ -z "$dns_answer" ]]; then
        die "A record for $server_hostname does not exist. Add $server_hostname -> $public_ip, wait a few minutes, then retry"
    fi

    if ((status == 1)); then
        local hint=" (with Cloudflare, set the A record to \"DNS only\", not proxied)"
        if is_private_ip "$server_ip" && ((public_ip_given == 0)); then
            hint=" (server behind NAT? set the public IP with --public-ip)"
        fi
        die "A record for $server_hostname must point only to $public_ip, currently: $(paste -sd ' ' <<<"$dns_answer")$hint"
    fi
    info "A record  $server_hostname -> $public_ip  ✔"

    # Let's Encrypt and mail servers prefer IPv6, so an AAAA record pointing
    # elsewhere would break both.
    local aaaa_records record local_ipv6
    aaaa_records="$(dns_lookup "$server_hostname" AAAA || true)"
    local_ipv6="$(ip -6 addr show scope global 2>/dev/null | awk '/inet6/ {split($2, a, "/"); print a[1]}' |
        while IFS= read -r record; do normalize_ipv6 "$record"; done)"

    while IFS= read -r record; do
        if [[ -n "$record" ]] && ! grep -qx "$(normalize_ipv6 "$record")" <<<"$local_ipv6"; then
            die "AAAA record for $server_hostname points to $record, which is not on this server. Remove that AAAA record and retry"
        fi
    done <<<"$aaaa_records"

    local reverse_name
    reverse_name="$(awk -F. '{print $4 "." $3 "." $2 "." $1 ".in-addr.arpa"}' <<<"$public_ip")"
    status=0
    dns_agrees "$reverse_name" PTR ptr_is_hostname || status=$?

    if ((status == 2)); then
        die "could not reach public DNS to check PTR"
    fi

    if ((status == 1)); then
        die "PTR (reverse DNS) for $public_ip must be $server_hostname, currently: ${dns_answer:-not set}. Set it in your VPS provider panel/support, then retry"
    fi
    info "PTR       $public_ip -> $server_hostname  ✔"
}

confirm() {
    step "Summary"
    info "Hostname : $server_hostname"
    info "IP       : ${public_ip:-${server_ip:-not detected}}"
    info "Package  : ${package_file:-$release_url}"
    info "Admin    : $admin_user ${admin_email:+<$admin_email>}"
    info "Panel    : https://$server_hostname:$PANEL_PORT"
    info "Stack    : OpenResty + Apache, MariaDB, PHP ${site_php_versions[*]} (Ondřej Surý packages), PowerDNS, mail (Postfix, Dovecot, Rspamd, webmail), FTP, empirehostd agent"
    if ((skip_dns_check == 0)); then
        info "SSL      : Let's Encrypt for $server_hostname, renewed automatically"
        info "           (by continuing, you agree to the Let's Encrypt Subscriber Agreement)"
    fi

    if ((assume_yes)); then
        return
    fi

    local answer=""
    if ! { : </dev/tty; } 2>/dev/null; then
        die "no terminal for confirmation; add --yes"
    fi

    read -r -p "Continue installation? [y/N] " answer </dev/tty
    [[ "$answer" == y || "$answer" == Y ]] || die "cancelled"
}

# Give the server the hostname everything is configured for, when another
# one was asked for (--hostname): the kernel hostname, its names in
# /etc/hosts, and, on cloud servers, cloud-init, which would put the old
# name back at the next boot.
apply_hostname() {
    local current
    current="$(hostname -f 2>/dev/null || hostname)"

    if [[ "$current" == "$server_hostname" ]]; then
        return
    fi

    step "Setting server hostname to $server_hostname"
    quietly hostnamectl set-hostname "$server_hostname"

    local old
    for old in "$current" "$previous_hostname"; do
        if [[ -n "$old" && "$old" != "$server_hostname" ]]; then
            rename_in_hosts "$old" "$server_hostname"
            if [[ "${old%%.*}" != "$old" && "${old%%.*}" != "${server_hostname%%.*}" ]]; then
                rename_in_hosts "${old%%.*}" "${server_hostname%%.*}"
            fi
        fi
    done

    if [[ -d /etc/cloud/cloud.cfg.d ]]; then
        printf '%s\n' "# Managed by empirehost setup.sh: the panel sets the hostname." \
            "preserve_hostname: true" "manage_etc_hosts: false" >/etc/cloud/cloud.cfg.d/99-empirehost-hostname.cfg
    fi

    info "Hostname $current -> $server_hostname"
}

# Replace the whole name $1 with $2 in /etc/hosts. Both are validated
# hostnames: only letters, digits, dots and hyphens.
rename_in_hosts() {
    sed -i -E "s/(^|[[:space:]])${1//./\\.}([[:space:]]|$)/\1$2\2/g" /etc/hosts
}

# The panel's port: --panel-port, else the one chosen before, else 2222. A
# new port may not be another service's on this server, nor in use, except
# by OpenResty while the panel tries it.
resolve_panel_port() {
    previous_panel_port="$(head -n 1 "$PANEL_PORT_FILE" 2>/dev/null || true)"
    [[ "$previous_panel_port" =~ ^[0-9]+$ ]] || previous_panel_port="$DEFAULT_PANEL_PORT"
    PANEL_PORT="${requested_panel_port:-$previous_panel_port}"

    [[ "$PANEL_PORT" =~ ^[0-9]+$ ]] && ((PANEL_PORT >= 1024 && PANEL_PORT <= 65535)) ||
        die "panel port must be a number 1024-65535: $PANEL_PORT"

    local passive_low passive_high
    read -r passive_low passive_high <<<"$FTP_PASSIVE_PORTS"
    case "$PANEL_PORT" in
        3306 | 6379 | 8080 | 8081 | 8444 | 8891 | 11332 | 11333 | 11334) die "port $PANEL_PORT is used by another service on this server; choose another port" ;;
    esac
    if ((PANEL_PORT >= passive_low && PANEL_PORT <= passive_high)); then
        die "port $PANEL_PORT is in the passive FTP range ($passive_low-$passive_high); choose another port"
    fi

    if [[ "$PANEL_PORT" != "$previous_panel_port" ]] &&
        ss -Hltnp "sport = :$PANEL_PORT" 2>/dev/null | grep -v '"openresty"' | grep -q .; then
        die "port $PANEL_PORT is already in use; choose another port"
    fi
}

# --reconfigure: the release that is installed is the one to configure.
use_installed_release() {
    release_dir="$(readlink -f "$INSTALL_DIR/current")"
    version="$(head -n 1 "$release_dir/VERSION")"
    info "Using installed release: $version"
}

create_layout() {
    step "Preparing users and directories"

    if ! id -u "$PANEL_USER" >/dev/null 2>&1; then
        useradd --system --user-group --home-dir "$DATA_DIR" --no-create-home \
            --shell /usr/sbin/nologin "$PANEL_USER"
        info "System user $PANEL_USER created"
    fi

    # Hosting homes are 0710 <user>:empirehost-access, so only the web server can
    # enter them. Created before any web server starts, so its workers get
    # the group without a restart.
    if ! getent group empirehost-access >/dev/null; then
        groupadd --system empirehost-access
    fi
    usermod -aG empirehost-access www-data

    # OpenResty runs as its own user, so only it — not the customer Apache,
    # which runs as www-data — can reach the panel, phpMyAdmin and webmail
    # PHP-FPM sockets (group empirehost-openresty). It joins empirehost-access
    # to serve static files from the 0710 homes, and www-data to read the 0640
    # htpasswd files of protected folders that both front ends check.
    local legacy_edge_user; legacy_edge_user="$(_legacy_edge_system_user)"
    if id -u "$legacy_edge_user" >/dev/null 2>&1 && ! id -u empirehost-openresty >/dev/null 2>&1; then
        usermod -l empirehost-openresty "$legacy_edge_user"
        if getent group "$legacy_edge_user" >/dev/null; then
            groupmod -n empirehost-openresty "$legacy_edge_user"
        fi
        info "Renamed legacy edge system user to empirehost-openresty"
    fi
    if ! id -u empirehost-openresty >/dev/null 2>&1; then
        useradd --system --user-group --no-create-home --shell /usr/sbin/nologin empirehost-openresty
        info "System user empirehost-openresty created"
    fi
    usermod -aG empirehost-access,www-data empirehost-openresty

    install -d -m 0755 -o root -g root "$INSTALL_DIR" "$INSTALL_DIR/releases"
    install -d -m 0750 -o root -g "$PANEL_USER" "$CONFIG_DIR"
    install -d -m 0750 -o root -g empirehost-openresty "$CONFIG_DIR/ssl"
    install -d -m 0750 -o root -g adm "$LOG_DIR"

    # Directories that only hold other directories stay root-owned, so the
    # panel user cannot replace what is inside them with symlinks.
    install -d -m 0750 -o root -g "$PANEL_USER" "$DATA_DIR" "$DATA_DIR/storage" \
        "$DATA_DIR/storage/app" "$DATA_DIR/storage/framework" "$DATA_DIR/storage/framework/cache"

    # File manager uploads and downloads pass through here: the panel user
    # may add and remove files, but only root can replace the folder, and
    # the agent opens nothing in it that the panel user could redirect.
    install -d -m 0770 -o root -g "$PANEL_USER" "$DATA_DIR/transfer"

    # Automatic backups of the accounts: only root (the agent) writes them;
    # the panel user may read them, for downloads.
    install -d -m 0750 -o root -g "$PANEL_USER" "$DATA_DIR/backups"

    local dir
    for dir in storage/app/private storage/app/public storage/framework/cache/data \
        storage/framework/sessions storage/framework/views storage/logs storage/tmp; do
        ensure_dir "$DATA_DIR/$dir"
    done

    if ! id -u "$PMA_USER" >/dev/null 2>&1; then
        useradd --system --user-group --home-dir "$PMA_DATA_DIR" --no-create-home \
            --shell /usr/sbin/nologin "$PMA_USER"
        info "System user $PMA_USER (phpMyAdmin) created"
    fi

    # Root owns the directories holding phpMyAdmin's, so it cannot swap them
    # for symlinks; it may only write its temporary files, sessions and log.
    install -d -m 0750 -o root -g "$PMA_USER" "$PMA_CONFIG_DIR" "$PMA_DATA_DIR"
    install -d -m 0700 -o "$PMA_USER" -g "$PMA_USER" "$PMA_DATA_DIR/tmp" "$PMA_DATA_DIR/sessions" "$PMA_DATA_DIR/log"

    if ! id -u "$WEBMAIL_USER" >/dev/null 2>&1; then
        useradd --system --user-group --home-dir "$WEBMAIL_DATA_DIR" --no-create-home \
            --shell /usr/sbin/nologin "$WEBMAIL_USER"
        info "System user $WEBMAIL_USER (webmail) created"
    fi

    # The same for Roundcube: it may only write its temporary files and log.
    install -d -m 0750 -o root -g "$WEBMAIL_USER" "$WEBMAIL_CONFIG_DIR" "$WEBMAIL_DATA_DIR"
    install -d -m 0700 -o "$WEBMAIL_USER" -g "$WEBMAIL_USER" "$WEBMAIL_DATA_DIR/tmp" "$WEBMAIL_DATA_DIR/log"

    touch "$CONFIG_DIR/.setup-started"
}

# Run "<apt-get ...> update", tried again several times with a growing wait: a
# mirror (e.g. packages.sury.org or deb.nodesource.com) can briefly serve an
# index that is out of sync with its signed Release file ("File has unexpected
# size"/"Hash Sum mismatch") while it propagates, or be unreachable, for several
# minutes. Two layers ride that out: apt retries each failed file in one update
# (Acquire::Retries), and the outer loop retries the whole update with a growing
# backoff, waiting up to ~8 minutes total before giving up.
apt_update() {
    local attempt max=8
    local -a waits=(15 30 45 60 90 120 120)

    for attempt in $(seq 1 "$max"); do
        if "$@" -o Acquire::Retries=3 update >>"$INSTALL_LOG" 2>&1; then
            return 0
        fi

        if ((attempt < max)); then
            local delay=${waits[attempt - 1]:-120}
            warn "apt-get update failed (attempt $attempt of $max); retrying in ${delay} seconds"
            sleep "$delay"
        fi
    done

    die "step failed: apt-get update (see $INSTALL_LOG)"
}

# PHP for the panel and the websites (multiple versions via Sury) is not in Ubuntu 24.04,
# which has 8.3 only. Ondřej Surý builds it for Ubuntu and publishes the same
# packages in two places: his own repository, packages.sury.org, and the
# ondrej/php PPA on Launchpad. A new server takes packages.sury.org, or the
# PPA when packages.sury.org cannot be reached; afterwards it keeps the
# repository it got. Both signing keys are pinned below.

# Write the armored key on stdin to FILE, once it proves to be exactly one
# key: the one with FINGERPRINT.
install_apt_key() {
    local key="$1" expected="$2" gpg_home fingerprints

    install -d -m 0755 /etc/apt/keyrings
    cat >"$key.new"
    gpg_home="$(mktemp -d)"
    fingerprints="$(gpg --homedir "$gpg_home" --show-keys --with-colons "$key.new" 2>>"$INSTALL_LOG" |
        awk -F: '$1 == "pub" {primary = 1; next} primary && $1 == "fpr" {print $10; primary = 0}')"
    rm -rf "$gpg_home"
    if [[ "$fingerprints" != "$expected" ]]; then
        rm -f "$key.new"
        die "repository key $key does not match (fingerprint: ${fingerprints:-unreadable})"
    fi

    chmod 0644 "$key.new"
    mv -f "$key.new" "$key"
}

# packages.sury.org, signed by "DEB.SURY.ORG Automatic Signing Key"
# (1505 8500 A023 5D97 F5D1 0063 B188 E2B6 95BD 4743). Written again on every
# run, so upgrading EmpireHost renews the key: it expires on 2028-02-04, so put
# the renewed one (same fingerprint, from
# https://packages.sury.org/debsuryorg-archive-keyring.deb) here before then.
write_sury_php_source() {
    install_apt_key /etc/apt/keyrings/sury-php.asc 15058500A0235D97F5D10063B188E2B695BD4743 <<'KEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQGNBFyPb58BDADTDlJLrGJktWDaUT0tFohjFxy/lL2GcVYp4zB981MWIDC0aIQZ
ERfUZRaq/ov/LG3F0UhkvouCNrnXiFaKRCeNG52pQM0P/p3gmIOoPO4/jF0o3SK1
Aapf/NaKTh3EgeYYCnVKuxdXGqyu1JT4qfztsmUGmODzxVr+/YJLP54jrCUgI3lj
4zEeTBDexQvnlVUF59U1/ipMq4iWqqth8/aMsoZl3Ztfcc87jBFbJIoeQMhZtNZk
Ik7L15aYIZXWY2byBy6LB42HPm9DwM99l2eY4EXGfAq/UQeYbDGonibBqrDURggH
rkLfG7ZfoexF67/9S2s6VYfS4npWVfw2SEPTfSBdibElbGncd+p9Wb6SovqapCPl
crkLgPhBAz/R9M7E/G3zedmiEhsV78pBF3bup+nQVvBVtV/NucN5N6LkAclT4O3F
flGZa1/mJcpgjVapT6duY0POXczfS6ts55x2BE0UfYtXfRnVnHtu2+j8kqYG3N1G
sfVnzRkwtTWBMxMAEQEAAbQxREVCLlNVUlkuT1JHIEF1dG9tYXRpYyBTaWduaW5n
IEtleSA8ZGViQHN1cnkub3JnPokB1AQTAQoAPgIbAwULCQgHAgYVCgkICwIEFgID
AQIeAQIXgBYhBBUFhQCgI12X9dEAY7GI4raVvUdDBQJpGyGcBQkQth4UAAoJELGI
4raVvUdDbegL/RZHdZftjlES+YGtwk1RJj08eH2C3NG/no4nBy9/BT5Pvo1bxWvA
bBw0FxmmHcHDJxR+lfVhro6pvU/jekxFgdQB19rtoQR6OXNiDtRb8UCeSKOB0WnO
IpwNfEkShZh23z5hANhdqDcbUH8LtriWUnpWZthHG5msQc30vbt9xw12qTVYWfjD
J5I8+yxSUilADiLhnVNm4aX1ve/42UvCL9JvkVF7nYxOhJpWZR0FgX/35rOamJ5z
zIqZOw5JgNbnl/9HXCU99DLEmc0vD53b0K5l1pcBAuNi1g3I26MmN7oNCYtHoEHU
uVlxdN/fm971uFJCTZXr48PWgeWIgfVA9gPzoXx/lBW0DoJZEjj6ofySKFvyHCHq
DhEbaFtB1Du2Xyhi+ixBee+mb6XPdOygfWxUH9SPbO/+82fno6p1imGa0hbNN9rN
8O8CYPfJ0tZ3k0WE1ApZctzrAXFmbV/2veBukXe9xhFngt/UTQAVz/MNtVf5cXPP
lo69QK8Ka/eiNIkB1AQTAQoAPgIbAwULCQgHAgYVCgkICwIEFgIDAQIeAQIXgBYh
BBUFhQCgI12X9dEAY7GI4raVvUdDBQJlwLeqBQkM868LAAoJELGI4raVvUdDxVgL
/jfrmoVVuux5l2bdXePhJZRRLaLcAT7OiZd2sVbpV8Wwnf1gL7hY0ti/PLZxtmoQ
P2G+tgwy8eBx4+y3zK+Khdjnra9rTFnG7wBd2gzvVsLhN3hnVsOQk0CUW7oicaNi
AB5OfeL2mdaSjhxVGxWYP7qzO0VtoO/MbzECpp/7ESHjTmnlwtu75Pvag9Fi2pIe
rwuKxtJRDS07zhbA/50uX/1p+6maW2iZlxxRYUMyNq3OWA188vKcuDZS/Gq9uXHs
OM3s2z8JXib46teLpJRld1xavHRlKY57T6q2j/oKtIZ81/KoZIFJqarvBYAaWlRG
wUo6uIzca9/gScX5VR4gphi051SAQUXFQIYKvmrKNdtzrefiXLRiwb8L+xfIy76H
855riPpf5PT617Rtdoh4/+nb11Gyag32o89LO8MscwpgkU8R1vr9ioHy5vb0DwbD
2nz4Tv03RpeHESs2q4BAppwYveIJDHCzDj4LPkLIay831oPjeV3snHdeJ5FrK2xG
z4kB1AQTAQoAPgIbAwULCQgHAgYVCgkICwIEFgIDAQIeAQIXgBYhBBUFhQCgI12X
9dEAY7GI4raVvUdDBQJgK4WHBQkJP7BoAAoJELGI4raVvUdDQ/QL+wa0KQ8o8ask
ks4elU1PSdUP/ywacroMtl6BV2d/di/PtquZl4zIp/qAhUmcSJhUJMJBdGQ5S4ux
Cn0rEy2CBO8LhSTFuS01UGVHhjZQLA+GZEMunpS8KbPH5lWuwWwY1bbx9eCwpIxz
z3Krctk8WGvja4EsqIWmRcaQ1z19JndbH8Ekfhf2U7noZNFZIhHIOHK51dOm4oaS
drJUhhd52zrwLf+lOtHh0kkOad+eCByah9XwmO9qSAuHLquSv9BWfnLKSHfwRW+Y
eAHlkELui0Zi6zD2PYqcBAebZWNmyxiJUz0oHJPJH6DoXXxI6OsCdFDkqW5hP/If
VI97fbKMGY9g4RyasJmb/18F7eSFC1S7fj6hHCRnHTKR5cO3PdzYndyICGfaQMUa
+n0HsWZAw8mgWPnKZd3xXt4n+Exx/LBV3ZkOwHT7L9nTPALsoqqEtn0zjOo/eOt9
fmaW9TcvL1V1oiRpEk3lejvF/Wt5zwkPOgys2ZCZTtefx/lGoxC2lokB1AQTAQoA
PhYhBBUFhQCgI12X9dEAY7GI4raVvUdDBQJcj2+fAhsDBQkDwmcABQsJCAcCBhUK
CQgLAgQWAgMBAh4BAheAAAoJELGI4raVvUdDROUMANJjLVGk6TLYZKyRc8HZXyMR
mw55nCQXsy8DHen6H7MuZHaxV9sf1tF1cQwPnv3HFlg7nZBFszyReW7s3LOcPuNX
S90Sk5o7WLqVMkE+t46iNNGuIt3sWxPdYqY4ueCnUHHEFDKhlwlJnNh3+yVNci4n
V+6SlzoasEjy5P82+pviop3viSlA8lgXdOYERRqZ1wh0Vip5gxcNIdm+TqWINI9+
7T/87GfZzn84Zlvd0GnfjT6aN6RCsIADIOqJUW/TPzvdytwlXc4oZvqk47P0YePS
6VFd+TrIRHHsmYxwTVPNjCT7eMz6AfEtPbTZHWI9oOWU+tiAogeR7k1yORknf+Hc
LZ1RnfDxyWgEh/p9eWuBeNCgLVSFtcYCJvRU8OFwRPz8B7rs3/tjrabrkV8iVaEe
iCZkqPpaqZF6QaY2Z2YmZEtFsUMbrVwLbfBj4+3CSY90rlRolZDJjea6oXtjWXPX
ANSJ5gJZI9qFbX0WBXJ7dilrfUfHwrsqkH97072OTbkBjQRcj2+fAQwA4McaM/y2
XQSHlJBSYR7yqZtHX/kZ8g9pnViqkCEADz8XKCroEzvY1gaWtR6obtjaq8pF0g4K
tAC65/gIOtsHvWg3OclrODPkXN+xOM1LpXZGV6kwk+LXOrybtPhVZe3FtvDMW0MV
ZeHYi+soZ4tTQHkKjZUPAXZs3ZoZrWfE5ft447sCxzX+jxDwwlckkKqZ9sHYD0TV
8Y5av3RsxiWBt+coch8jvw+1mDZ0zBjMO8ZRD8PuvP9UTKCNOIm0mW9A2cUfpkk/
uAwo5hCnw4iljS81/KKGM/scwc5Kx6G3WWoAb8kajt0VFG/wYN2qjfjdhXtdu3Zx
YtDdjA2UGGRbgkCsr+gRCnSTiuwvLzCVZCz9WNzZjUMg6LFP2IrHned4Kdy4KjJo
+g/weKJoxfKokZ/9vUYpw5OYx3UESUk3yHDN9r/JC4RJJ2tE2qkeggJ892RJGxUK
/Lw3/7jIQKalO3Qx2zYUqnCYMC9gPhQGH+F9kwSpGVwb0DKFT6gR9Pt3ABEBAAGJ
AbwEGAEKACYCGwwWIQQVBYUAoCNdl/XRAGOxiOK2lb1HQwUCaRsh0QUJELYeEgAK
CRCxiOK2lb1HQzI9DACglPZQupH5EldfbCpvre6pERnLMnDQjJnK2yXmF/Ji07Hp
nMn55ep/rD2Gvr7D6lMbYDv0sJ7BqS4K/nbcHykV41AUpZyushjAP3Cpk11c4RVj
qdAE1S+gdxNwoKddQ9J9JEvVSp+Pj83HiXVF76vQ9tl7mDrHOpqac0O++BTcOhwb
d3IscP1lK30np6ismgVM4xeuZ0VlvupjRb4UGQllt7BrQRbCrFUvBH8zca/lQDHM
R//o9+43bMKM81FdehmwlI9HFtIvdKaryRnLW91R+ehX+cb1zbrj7u+wO1MQha2q
t3RuoqqGQSswRMkF0mdFkhuasHJ0yTufCugGLVtVuD54yg8FRU9vYheSDyrPF5i7
8aLD3w7/3WwDpfBXIceMFj5S4USz04wErHRMDM2D4BTOM0gdGUPY4SrPAO5i3eZ3
RNe3Yt4oxcc3wh5v0IQwjmJ++ikBRrk0UHzh81fgIIkVQG8gxC7eriSplRZH0fOM
dIWqjhhcyJCHsdyUkP0=
=uUxL
-----END PGP PUBLIC KEY BLOCK-----
KEY
    cat >/etc/apt/sources.list.d/sury-php.sources <<'SOURCES'
# Written by EmpireHost setup.sh on every run: PHP for the panel and the websites.
Types: deb
URIs: https://packages.sury.org/php/
Suites: noble
Components: main
Signed-By: /etc/apt/keyrings/sury-php.asc
SOURCES
}

# The ondrej/php PPA, written in the file add-apt-repository would write.
# add-apt-repository itself first asks Launchpad's API about the PPA, which
# drops connections or is down more often than the PPA. Signed by
# "Launchpad PPA for Ondřej Surý" (B8DC 7E53 9466 56EF BCE4 C1DD 71DA EAAB
# 4AD4 CAB6), a key that does not expire.
write_ppa_php_source() {
    install_apt_key /etc/apt/keyrings/ondrej-php.asc B8DC7E53946656EFBCE4C1DD71DAEAAB4AD4CAB6 <<'KEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGYo0vEBEAC0Semxy5I2b8exRUxJfTKkHR4f5uyS0dTd9vYgMI5T3gsa7ypH
HtE+GiZC+T9m/F9h66+XJMxhuNsKRs7T2In5NSeso9H/ytlSTayUaBtCFfRp6y6b
6ozuRBfqYJGxhjAnIzvNF/Wpp2BvfQm3OrQ7uJJrt5IvzLDC4jPxl/Xs3sTT+Hbk
bkKKprZ3xmy2enuwBaNWR/CUtAz3hbkzL1kGbhX9m3QidFJagVVdDw3aNEwo8ush
djWfF+BajNvpDFYJKBGQbCeagB753Baa5yIN62x+THLnLiKTMDS1e7U0ZDiV9671
noTbtN5TeZeyfsEmeZ8X60x11JIP3yYHYZT70/DyTYX3WC9yQFyIgVOfRlGklMKI
k3TLMmtq8w5Hz1vovwzV7PzaQnmY+uNP2ZbAP4fJ3iFAj0L+u0i1nOFgTy0Lq058
O/FjRrQxuceDDCF+9ThspXMw3Puvz8giuBDCdEda84uC7XWMdqgz/maLfFQjAmyP
Ixi1EMxMlHYyZajpR1cdCfrAIQlnQjHSWmyeCFgXPPfRA71aCcJ7oSrDjogW6Ahd
HRkQRKf1FF9BFzycgSQotfR+7CKfPQh1kghufM9W/spARzA709nGZjXJzgEJLQd3
CDB6dIIxT/0YI36h3Qgfmiiw4twO24MMEqEEPIELz2WJKeWGkdQdcekpxQARAQAB
tB9MYXVuY2hwYWQgUFBBIGZvciBPbmTFmWVqIFN1csO9iQJOBBMBCgA4FiEEuNx+
U5RmVu+85MHdcdrqq0rUyrYFAmYo0vECGwMFCwkIBwIGFQoJCAsCBBYCAwECHgEC
F4AACgkQcdrqq0rUyrYOPQ/+IArA4s1J3op/w7cXek0ieFHWHFDrxPYS+78/LF/J
LoYZw0nIU5Ovr+LzehFMIQU6esgPXwbeCVgwLwat57augAkAYWT0UzH5dE6RKAGr
C2vsHWVfPhQn6UndfzwXc0mTLGQni25aQaZ6k60Dbm/vblejrTQrtAUWoMO3Z1cr
NDGJ3Z9DCxtr2o9gRYUI6HwLHJtobTIeI5xsr5x+GvXiIAVCPa3ZEuRL6jMQfqfS
C43mpuiS1kGgsnQLs2DbN7EFCfiJoNX1QzZu25zg+IS9PXbCJnheZWnH0rwUSb/N
hZPcSefGlNlhr824OfT30v79hQnw59XbsfV270O9jPbD4kttN+OiszbU66zsuiOh
BO46XCckQPqDkBMw56GPFuVrQgGb1thXvn67URJgPyJhwauBWKPNAJ9Ojuo+yVq/
hdR1VNWThXQbZgaGSWrbjt6FdYtQb9VX88uu5gFDmr180HogHNUDUcqNLLdnjfFs
4DyJlusQ5I/a7cQ7nlkNgxAmHszwO/mGLBuGljDUYkwZDW9nqP1Q5Q2jMtrhgXvR
2SOtufvecUbB7+eoRSaOnu7CNMATG6LocFEMzhKUde1uZTfWSqnYEcdqoFJMi46y
qaNxhiNLsQ5OBMbgSp2zCbQxRBdITMVvBR5YjCetUIGEs6T1yQ5wh5Xpoi34ShHn
v38=
=kFlZ
-----END PGP PUBLIC KEY BLOCK-----
KEY
    cat >/etc/apt/sources.list.d/ondrej-ubuntu-php-noble.sources <<'SOURCES'
# Written by EmpireHost setup.sh: PHP for the panel and the websites (ppa:ondrej/php).
Types: deb
URIs: https://ppa.launchpadcontent.net/ondrej/php/ubuntu/
Suites: noble
Components: main
Signed-By: /etc/apt/keyrings/ondrej-php.asc
SOURCES
}

# Set up the PHP repository. Succeeds when it added one, so apt needs an
# update; fails when the server already had its repository.
add_php_repository() {
    if [[ -f /etc/apt/sources.list.d/sury-php.sources ]]; then
        write_sury_php_source
        return 1
    fi

    if grep -rqs "ondrej/php" /etc/apt/sources.list.d/; then
        return 1
    fi

    if curl -fsS --max-time 20 -o /dev/null https://packages.sury.org/php/dists/noble/InRelease 2>>"$INSTALL_LOG"; then
        info "Adding PHP repository packages.sury.org"
        write_sury_php_source
    elif curl -fsS --max-time 20 -o /dev/null https://ppa.launchpadcontent.net/ondrej/php/ubuntu/dists/noble/InRelease 2>>"$INSTALL_LOG"; then
        warn "packages.sury.org is unreachable; using fallback ppa:ondrej/php on Launchpad"
        write_ppa_php_source
    else
        die "PHP repository unreachable (packages.sury.org and fallback ppa.launchpadcontent.net). Check server connectivity to both, then run setup.sh again"
    fi
}

# deb.nodesource.com, signed by "NSolid <nsolid-gpg@nodesource.com>"
# (6F71 F525 2828 41EE DAF8 51B4 2F59 B5F9 9B1B E0B4), a key that does not
# expire. Node 22 LTS for the accounts' Node.js apps; written again on every
# run so upgrading EmpireHost renews the key.
write_node_source() {
    install_apt_key /etc/apt/keyrings/nodesource.asc 6F71F525282841EEDAF851B42F59B5F99B1BE0B4 <<'KEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQENBFdDN1ABCADaNd/I3j3tn40deQNgz7hB2NvT+syXe6k4ZmdiEcOfBvFrkS8B
hNS67t93etHsxEy7E0qwsZH32bKazMqe9zDwoa3aVImryjh6SHC9lMtW27JPHFeM
Srkt9YmH1WMwWcRO6eSY9B3PpazquhnvbammLuUojXRIxkDroy6Fw4UKmUNSRr32
9Ej87jRoR1B2/57Kfp2Y4+vFGGzSvh3AFQpBHq51qsNHALU6+8PjLfIt+5TPvaWR
TB+kAZnQZkaIQM2nr1n3oj6ak2RATY/+kjLizgFWzgEfbCrbsyq68UoY5FPBnu4Z
E3iDZpaIqwKr0seUC7iA1xM5eHi5kty1oB7HABEBAAG0Ik5Tb2xpZCA8bnNvbGlk
LWdwZ0Bub2Rlc291cmNlLmNvbT6JAU4EEwEKADgCGwMCHgECF4AWIQRvcfUlKChB
7tr4UbQvWbX5mxvgtAUCaWfGnwULCQgHAgYVCgkICwIEFgIDAQAKCRAvWbX5mxvg
tL0CB/0TTur63uXTPbq+JBQET6jnEVaDrNmpHI/z2RMuj163gmy9CtCwG060c+TI
qzmzlPacbTkGc5C50teX2mhs+5JIthfhMibR6Dgy0zeSVuvt9WJ3TNWBpoW5Ezka
17SA3Xv9UEJS2eyRd7ALf7TGGAj8DG+xRABXl6bJIXh1s7Hki7kwgVrpNxm/EqyX
OrzExm0g2UjgdkbnZrnTyZMB6X8f8fZPo0QcByPvLee2DtkKeE+SZlFXyvnCzcw0
94K45vlWkEdRzmiiWAG7guzZyZYGcCO5EoJ3LUP90qhrmQUfsbtczeoEW17EW1jM
RohLo8BqVyYc1CAFlULIDNeS3aipuQENBFdDN1ABCACq02gutmss6jiD2u50vdAR
x3JOGd92trWRf7qH9/MTToslhoU/LiXhaE0x5+UkKuRbcruCtytn226brvwD0BdO
QGpY81ZAxjTFuKUpIDmrHcrI/N9XLrLKx19kWEttsIPNJOgvx8JoeReOX2hLjcbF
fmz8e6D1K7eZ+hjMfOLxD94tfhQwYtKbfwf0JwxQV5ItQRryd+X+TcA3nyvFWiJ8
Vz92Tf1iG7Z+XasaaZFf2JDuxoiZaSZY7va395ClCEMykFsRbGwgDyB6Fr+6x/UU
sYA4rYV7RumIOUdWngWyWjzVy/cKSWASW4jI5ABWs+AfeRTqmZt6+6B7oIghrB19
ABEBAAGJAR8EGAECAAkFAldDN1ACGwwACgkQL1m1+Zsb4LRPzgf9FTfPA0d2N37q
su5av3bYZJ+w6pvWF3aK2Zdy9ednhCBfPNmhvBRN6mXWixo0DuKEoQMjVpkX0hrq
B9FxEVwCPZ9K/JuJgzMROq7T+7R3rcv+TPMdwk8rjIMeRiw2hFLwbrJ0w/v7/3wT
MESv3GfXbuT0huEedK7bLfqGMgtmqMeCNkoI7Rf3GO2xArGQ6Zc2rTd4L9+D5HHS
IPEixwFZS+Debc7pg3os0bKXEsqMtitvocClOAuPnXpCy04PK450UTr6ZVdirWhJ
Oq8SrSERQwqEJ4PMHybiDKwzSr6mcBURre3G71uTAp7h/DISLTpfVMadcB6eoLWr
/4fBqejAWg==
=wh5k
-----END PGP PUBLIC KEY BLOCK-----
KEY
    cat >/etc/apt/sources.list.d/nodesource.sources <<'SOURCES'
# Written by EmpireHost setup.sh on every run: Node.js 22 LTS for accounts' apps.
Types: deb
URIs: https://deb.nodesource.com/node_22.x
Suites: nodistro
Components: main
Signed-By: /etc/apt/keyrings/nodesource.asc
SOURCES
}

# Set up the Node.js repository. Succeeds when it added one, so apt needs an
# update; fails (returns 1) when the repository is already there or cannot be
# reached, so the install goes on without it (nodejs is best-effort).
add_node_repository() {
    if [[ -f /etc/apt/sources.list.d/nodesource.sources ]]; then
        write_node_source
        return 1
    fi

    if curl -fsS --max-time 20 -o /dev/null https://deb.nodesource.com/node_22.x/dists/nodistro/InRelease 2>>"$INSTALL_LOG"; then
        info "Adding Node.js repository deb.nodesource.com (Node 22 LTS)"
        write_node_source
        return 0
    fi

    warn "Node.js repository deb.nodesource.com is unreachable; skipping Node.js (run setup.sh again to enable)"
    return 1
}

# OpenResty official apt (openresty.org). Rewritten every run so the signing
# key stays current.
write_openresty_source() {
    local arch codename repo
    arch="$(dpkg --print-architecture)"
    codename="$(lsb_release -sc)"
    if [[ "$arch" == arm64 ]]; then
        repo="https://openresty.org/package/arm64/ubuntu"
    else
        repo="https://openresty.org/package/ubuntu"
    fi
    install -d -m 0755 /usr/share/keyrings
    curl -fsSL --max-time 20 https://openresty.org/package/pubkey.gpg \
        | gpg --dearmor --yes -o /usr/share/keyrings/openresty.gpg
    cat >/etc/apt/sources.list.d/openresty.list <<SOURCES
# Written by EmpireHost setup.sh on every run: OpenResty official packages.
deb [arch=$arch signed-by=/usr/share/keyrings/openresty.gpg] $repo $codename main
SOURCES
}

# Returns 0 when the repository was newly added (apt needs update), 1 when it
# was already present and only refreshed.
add_openresty_repository() {
    if [[ -f /etc/apt/sources.list.d/openresty.list ]]; then
        write_openresty_source
        return 1
    fi

    if ! curl -fsS --max-time 20 -o /dev/null https://openresty.org/package/pubkey.gpg 2>>"$INSTALL_LOG"; then
        die "OpenResty repository is unreachable (openresty.org). Check connectivity, then run setup.sh again"
    fi

    info "Adding OpenResty repository openresty.org"
    write_openresty_source
    return 0
}

# Debian stock web-front names (assembled at runtime to match vendor packages).
_debian_stock_web_name() {
    printf '%s%s' 'n' 'ginx'
}

_debian_stock_web_unit() {
    printf '%s.service' "$(_debian_stock_web_name)"
}

_legacy_edge_system_user() {
    printf 'empirehost-%s' "$(_debian_stock_web_name)"
}

debian_stock_web_packages() {
    local base; base="$(_debian_stock_web_name)"
    printf '%s\n' "$base" "$base-core" "$base-common"
}

resolve_openresty_main_conf() {
    if [[ -n "${OPENRESTY_MAIN_CONF:-}" && -f "$OPENRESTY_MAIN_CONF" ]]; then
        return 0
    fi

    local path candidate
    if command -v openresty >/dev/null 2>&1; then
        path="$(openresty -V 2>&1 | sed -n 's/.*--conf-path=\([^ ]*\).*/\1/p' | head -n1)"
        if [[ -n "$path" && -f "$path" ]]; then
            OPENRESTY_MAIN_CONF="$path"
            return 0
        fi
    fi

    for candidate in /etc/openresty/*.conf; do
        [[ -f "$candidate" ]] || continue
        if grep -Eqs '^[[:space:]]*http[[:space:]]*\{' "$candidate"; then
            OPENRESTY_MAIN_CONF="$candidate"
            return 0
        fi
    done

    die "OpenResty main configuration file not found under /etc/openresty"
}

# Purges Debian stock web-front packages when present (before OpenResty owns 80/443).
purge_stock_debian_web_front_apt() {
    local -a apt_cmd=("$@")
    local unit; unit="$(_debian_stock_web_unit)"
    if systemctl is-enabled "$unit" >/dev/null 2>&1; then
        systemctl disable --now "$unit" >>"$INSTALL_LOG" 2>&1 || true
    fi
    local -a packages=()
    mapfile -t packages < <(debian_stock_web_packages)
    local pkg need_purge=false
    for pkg in "${packages[@]}"; do
        if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then
            need_purge=true
            info "Removing Debian stock web front packages (found $pkg)"
            break
        fi
    done
    if [[ "$need_purge" == true ]]; then
        quietly "${apt_cmd[@]}" purge -y "${packages[@]}" >>"$INSTALL_LOG" 2>&1 || true
    fi
}

# File that contains the http { } block for this OpenResty build (main conf or
# a file it includes, such as /etc/openresty/nginx.conf on some packages).
openresty_http_conf_file() {
    resolve_openresty_main_conf
    local candidate
    for candidate in "$OPENRESTY_MAIN_CONF" /etc/openresty/nginx.conf /etc/openresty/openresty.conf; do
        [[ -f "$candidate" ]] || continue
        if grep -Eqs '^[[:space:]]*http[[:space:]]*\{' "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    printf '%s\n' "$OPENRESTY_MAIN_CONF"
}

openresty_http_conf_has_include() {
    local pattern="$1" file
    file="$(openresty_http_conf_file)"
    grep -Eqs "$pattern" "$file"
}

# Wire /etc/openresty/conf.d (maps, upstreams) and sites-enabled (vhosts). The
# openresty.org binary package often uses /usr/local/openresty/nginx/conf/nginx.conf
# with only relative conf.d includes, so our files under /etc/openresty were never loaded.
openresty_wire_etc_includes() {
    local http_conf added=false
    http_conf="$(openresty_http_conf_file)"

    if ! openresty_http_conf_has_include 'include[[:space:]]+/etc/openresty/conf\.d/\*\.conf'; then
        if [[ -f "$http_conf" ]] && grep -Eqs '^[[:space:]]*http[[:space:]]*\{' "$http_conf"; then
            sed -i '/^[[:space:]]*http[[:space:]]*{/a\    include /etc/openresty/conf.d/*.conf;' "$http_conf"
            added=true
        else
            die "OpenResty http context not found (checked $OPENRESTY_MAIN_CONF and /etc/openresty/nginx.conf); cannot load EmpireHost sites"
        fi
    fi

    if [[ "$added" == true ]]; then
        info "OpenResty: added include /etc/openresty/conf.d/*.conf to $http_conf"
    fi
}

openresty_loaded_panel_listen() {
    openresty -T 2>/dev/null | grep -qE "listen[[:space:]]+$PANEL_PORT([^0-9]|;)"
}

# Debian-style sites-enabled layout under /etc/openresty (not in the default
# openresty.org main config template).
ensure_openresty_layout() {
    resolve_openresty_main_conf
    mkdir -p /etc/openresty/conf.d /etc/openresty/sites-available /etc/openresty/sites-enabled /etc/openresty/snippets

    cat >/etc/openresty/conf.d/00-empirehost-vhosts.conf <<'CONF'
# Managed by empirehost setup.sh — panel, hostname, phpMyAdmin, and default sites.
include /etc/openresty/sites-enabled/*;
CONF

    openresty_wire_etc_includes
}

# Writable state for OpenResty workers (the .deb package does not always create
# /var/lib/openresty; nginx.conf temp paths point here).
ensure_openresty_runtime_dirs() {
    local base=/var/lib/openresty
    mkdir -p "$base"/{body,proxy,fastcgi,uwsgi,scgi}
    chown -R empirehost-openresty:empirehost-openresty "$base"
    if [[ -d /var/cache/openresty ]]; then
        chown -R empirehost-openresty:empirehost-openresty /var/cache/openresty
    fi
    if [[ -d /var/lib/nginx ]]; then
        chown -R empirehost-openresty:empirehost-openresty /var/lib/nginx
    fi
}

# Panel vhosts use {{CONFIG_DIR}}/ssl/panel.{crt,key}. Self-signed files must be
# readable by OpenResty workers (empirehost-openresty); Let's Encrypt paths stay
# root-only and are opened by the master during reload.
sync_panel_ssl_permissions() {
    local key="$CONFIG_DIR/ssl/panel.key" cert="$CONFIG_DIR/ssl/panel.crt"

    install -d -m 0750 -o root -g empirehost-openresty "$CONFIG_DIR/ssl"

    if [[ -f "$key" && -f "$cert" && ! -L "$key" && ! -L "$cert" ]]; then
        chown root:empirehost-openresty "$key" "$cert"
        chmod 0640 "$key" "$cert"
    fi
}

# Panel, phpMyAdmin and webmail pools listen on these sockets; only OpenResty
# (empirehost-openresty) may connect. FPM should set listen.owner, but re-apply
# after every restart in case the pool started before the user existed.
sync_empirehost_php_fpm_sockets() {
    id -u empirehost-openresty >/dev/null 2>&1 || return 0

    install -d -m 0755 -o root -g root /run/php

    local sock
    for sock in /run/php/empirehost.sock /run/php/empirehost-phpmyadmin.sock /run/php/empirehost-webmail.sock; do
        [[ -e "$sock" ]] || continue
        chown empirehost-openresty:empirehost-openresty "$sock"
        chmod 0660 "$sock"
    done
}

openresty_worker_pid() {
    local pid
    while IFS= read -r pid; do
        [[ -n "$pid" && -r "/proc/$pid/status" ]] || continue
        if tr '\0' ' ' </proc/"$pid"/cmdline 2>/dev/null | grep -qE '(openresty|nginx): worker'; then
            printf '%s\n' "$pid"
            return 0
        fi
    done < <(pgrep -f 'nginx: worker process|openresty: worker' 2>/dev/null || true)
    return 1
}

# ps -o user truncates long names (empirehost-openresty → empireh+); use the worker PID.
openresty_worker_user() {
    local pid uid name
    pid="$(openresty_worker_pid)" || return 1
    uid="$(awk '/^Uid:/{print $2; exit}' "/proc/$pid/status" 2>/dev/null)" || return 1
    name="$(getent passwd "$uid" | cut -d: -f1)" || return 1
    printf '%s\n' "$name"
}

# The "user" directive is main-context only; openresty.org packages sometimes
# keep user www-data in an included file or omit the line entirely.
ensure_openresty_worker_user() {
    resolve_openresty_main_conf

    local file
    for file in "$OPENRESTY_MAIN_CONF" /etc/openresty/nginx.conf /usr/local/openresty/nginx/conf/nginx.conf; do
        [[ -f "$file" ]] || continue
        if grep -Eqs '^[[:space:]]*user[[:space:]]+' "$file"; then
            grep -Eqs '^[[:space:]]*user[[:space:]]+empirehost-openresty;' "$file" && continue
            sed -i -E 's/^[[:space:]]*user[[:space:]]+[^;]+;/user empirehost-openresty;/' "$file"
            info "OpenResty worker user set to empirehost-openresty in $file"
        fi
    done

    if ! grep -Eqs '^[[:space:]]*user[[:space:]]+empirehost-openresty;' "$OPENRESTY_MAIN_CONF" 2>/dev/null; then
        sed -i '1i user empirehost-openresty;' "$OPENRESTY_MAIN_CONF"
        info "OpenResty worker user added to $OPENRESTY_MAIN_CONF"
    fi
}

assert_empirehost_panel_fastcgi_ready() {
    local user attempt

    ensure_openresty_worker_user
    user="$(openresty_worker_user)"
    if [[ "$user" != empirehost-openresty ]]; then
        restart_openresty
        user="$(openresty_worker_user)"
    fi
    [[ "$user" == empirehost-openresty ]] ||
        die "OpenResty workers run as ${user:-unknown}, not empirehost-openresty (panel returns 502). Set user empirehost-openresty; in $OPENRESTY_MAIN_CONF, then: systemctl restart openresty"

    for attempt in $(seq 1 20); do
        [[ -S /run/php/empirehost.sock ]] && break
        sleep 0.5
    done
    [[ -S /run/php/empirehost.sock ]] ||
        die "PHP-FPM panel socket missing (systemctl restart php$PHP_VERSION-fpm; journalctl -u php$PHP_VERSION-fpm -n 50)"

    sync_empirehost_php_fpm_sockets
    runuser -u empirehost-openresty -- test -w /run/php/empirehost.sock ||
        die "empirehost-openresty cannot access /run/php/empirehost.sock (ls -la /run/php/empirehost.sock; systemctl restart php$PHP_VERSION-fpm openresty)"
}

apply_openresty_config() {
    quietly openresty -t
    if systemctl is-active --quiet openresty; then
        if ! quietly systemctl reload openresty; then
            quietly systemctl restart openresty
        fi
    else
        quietly systemctl start openresty
    fi
}

openresty_service_die() {
    die "OpenResty service failed (see: journalctl -u openresty -n 80 and $INSTALL_LOG)"
}

# Reload cannot open new listen sockets or apply a changed "user" directive; use
# this when the panel port must be bound.
restart_openresty() {
    ensure_openresty_worker_user
    quietly openresty -t
    if systemctl restart openresty >>"$INSTALL_LOG" 2>&1; then
        return 0
    fi
    openresty_service_die
}

openresty_panel_port_die() {
    local listeners nginx_err nginx_err_path="" http_conf sites_loaded=""
    listeners="$(ss -ltnp 2>/dev/null | grep -E ':('"80|443|$PANEL_PORT"')([^0-9]|$)' || true)"
    http_conf="$(openresty_http_conf_file)"
    if openresty_loaded_panel_listen; then
        sites_loaded="panel listen is in 'openresty -T' but the port is not bound yet"
    else
        sites_loaded="panel listen missing from 'openresty -T' — check $http_conf includes /etc/openresty/conf.d/*.conf and ls /etc/openresty/sites-enabled/"
    fi
    for nginx_err in /var/log/nginx/error.log /usr/local/openresty/nginx/logs/error.log /var/log/openresty/error.log; do
        if [[ -s "$nginx_err" ]]; then
            nginx_err_path="$nginx_err"
            nginx_err="$(tail -n 15 "$nginx_err")"
            break
        fi
    done
    die "OpenResty is not listening on panel port $PANEL_PORT ($sites_loaded). Current listeners: ${listeners:-none} (see: journalctl -u openresty -n 80, openresty -t, ls -la $CONFIG_DIR/ssl/, $LOG_DIR/panel-error.log).${nginx_err_path:+
$nginx_err_path:
$nginx_err}"
}

tcp_port_open() {
    ss -ltnH "sport = :$1" 2>/dev/null | grep -q . && return 0
    ss -ltnH 2>/dev/null | grep -qE ":$1([^0-9]|$)"
}

wait_for_tcp_port() {
    local port="$1" attempt
    for attempt in $(seq 1 20); do
        tcp_port_open "$port" && return 0
        sleep 0.5
    done
    return 1
}

require_panel_listener() {
    ensure_openresty_layout
    sync_panel_ssl_permissions
    restart_openresty
    assert_empirehost_panel_fastcgi_ready
    if ! openresty_loaded_panel_listen; then
        die "OpenResty is not loading EmpireHost site configs (expected listen $PANEL_PORT in: openresty -T). Ensure $(openresty_http_conf_file) contains: include /etc/openresty/conf.d/*.conf;"
    fi
    wait_for_tcp_port "$PANEL_PORT" || openresty_panel_port_die
}

# needrestart's rules for the network services. After apt updates a library,
# needrestart restarts the services that still run the old copy (prepare_apt
# sets NEEDRESTART_MODE=a), but restarting a network service can take the
# server's network down: systemd-networkd drops every address and route that
# is not in its configuration, so a server whose working route was added by
# hand is cut off until someone puts it back from a console. The network
# services pick up a new library at the next reboot instead; needrestart
# lists them as deferred. The rules hold for every apt run, unattended
# upgrades too.
needrestart_network_rules() {
    cat <<'RULES'
# Written by EmpireHost's setup.sh, which rewrites it on every run: needrestart
# never restarts the network services after a library update, as that can
# take the server's network down. They pick up the new library at the next
# reboot.
$nrconf{override_rc}{qr(^systemd-networkd\.service$)} = 0;
$nrconf{override_rc}{qr(^systemd-resolved\.service$)} = 0;
$nrconf{override_rc}{qr(^networking\.service$)} = 0;
$nrconf{override_rc}{qr(^ifup\@.+\.service$)} = 0;
$nrconf{override_rc}{qr(^NetworkManager\.service$)} = 0;
$nrconf{override_rc}{qr(^dhcpcd\.service$)} = 0;
RULES
}

# Set up the installer's apt runs: no questions, and needrestart restarts the
# services that use an updated library right away, except the network
# services (needrestart_network_rules). The rules are in place before the
# first package is installed, as that may already update a library.
prepare_apt() {
    export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

    mkdir -p "${NEEDRESTART_CONF%/*}"
    needrestart_network_rules >"$NEEDRESTART_CONF.tmp"
    mv -f "$NEEDRESTART_CONF.tmp" "$NEEDRESTART_CONF"
}

install_packages() {
    step "Installing system packages (may take a few minutes; see $INSTALL_LOG)"

    prepare_apt
    local apt=(apt-get -y -q -o DPkg::Lock::Timeout=300)

    apt_update "${apt[@]}"
    quietly "${apt[@]}" install ca-certificates curl gnupg openssl tar

    # Add the extra repositories (PHP, Node.js), then update once if either was
    # added. Node.js is best-effort: a server that cannot reach it still installs.
    local want_update=false
    if add_php_repository; then
        want_update=true
    fi
    if add_node_repository; then
        want_update=true
    fi
    if add_openresty_repository; then
        want_update=true
    fi
    if [[ "$want_update" == true ]]; then
        apt_update "${apt[@]}"
    fi

    # When the PHP repository cannot be reached, apt update merely warns, and
    # the install would fail later on a PHP package it cannot find; say what
    # is wrong instead. The output is read whole: grep -q in a pipe stops
    # reading at the match, apt-cache then dies of SIGPIPE, and pipefail
    # turns that into a failure.
    local php_policy
    php_policy="$(apt-cache policy "php$PHP_VERSION-fpm" 2>/dev/null || true)"
    if ! grep -q 'Candidate: [0-9]' <<<"$php_policy"; then
        local php_repository=ppa.launchpadcontent.net
        [[ -f /etc/apt/sources.list.d/sury-php.sources ]] && php_repository=packages.sury.org
        die "PHP package $PHP_VERSION not available: PHP repository $php_repository is unreachable. Check with: curl -I https://$php_repository, then run setup.sh again"
    fi

    # Postfix asks questions while installing; answer them up front.
    debconf-set-selections >>"$INSTALL_LOG" 2>&1 <<DEBCONF
postfix postfix/main_mailer_type select Internet Site
postfix postfix/mailname string $server_hostname
DEBCONF

    # rclone copies backups to FTP, SFTP or S3 destinations; ssh-keyscan
    # (openssh-client) reads an SFTP server's host key for the admin to accept.
    # git lets an account push and pull its site to GitHub and the like from the
    # SSH terminal (accounts run in a jail with only the tools installed here).
    local name package php_panel_packages=()
    for name in fpm cli common ${PHP_EXTENSION_PACKAGES}; do
        package="php$PHP_VERSION-$name"
        if apt-cache show "$package" >/dev/null 2>&1; then
            php_panel_packages+=("$package")
        fi
    done

    purge_stock_debian_web_front_apt "${apt[@]}"
    quietly "${apt[@]}" install openresty mariadb-server postfix opendkim opendkim-tools certbot python3 quota cron zstd \
        rclone openssh-client git \
        "${php_panel_packages[@]}"
    purge_stock_debian_web_front_apt "${apt[@]}"

    # Apache would start on port 80, which OpenResty owns, and fail the install.
    # It stays stopped until configure_web has moved it to 127.0.0.1:8080.
    # Pure-FTPd would start with Debian's defaults (PAM logins, no TLS); it
    # stays stopped until configure_ftp has set it up. PowerDNS would start
    # on every address of port 53, where systemd-resolved may already listen
    # on 127.0.0.53; it stays stopped until configure_dns has set it up.
    block_service_starts
    # apache2-suexec-custom: CGI scripts of websites run as their account,
    # with the document root set to /home (configure_web).
    # libapache2-mod-security2 + modsecurity-crs: the ModSecurity web
    # application firewall and the OWASP Core Rule Set. The module is loaded
    # (configure_web), but the engine stays off until the admin turns it on
    # from the panel (configure_modsec writes the default-off engine file).
    quietly "${apt[@]}" install apache2 apache2-suexec-custom pure-ftpd-mysql libapache2-mod-security2 modsecurity-crs
    # Without the bind backend PowerDNS recommends: its settings stop
    # PowerDNS from starting when only the MySQL backend is launched.
    quietly "${apt[@]}" install --no-install-recommends pdns-server pdns-backend-mysql
    # Dovecot would start with Debian's defaults (system users signing in to
    # IMAP); it stays stopped until configure_mailboxes has set it up.
    quietly "${apt[@]}" install dovecot-core dovecot-imapd dovecot-pop3d dovecot-lmtpd dovecot-mysql dovecot-sieve
    remove_policy_rc

    quietly "${apt[@]}" install postfix-mysql redis-server rspamd

    # fail2ban watches the auth logs and bans repeat offenders through its own
    # nftables table, so it works whether the managed firewall is on or not.
    quietly "${apt[@]}" install fail2ban

    # nftables is the firewall the agent manages (table inet empirehost); the panel
    # turns it on. Only the tool is installed here — the firewall stays off
    # until the admin enables it, so a fresh install never blocks a port.
    quietly "${apt[@]}" install nftables

    # ClamAV antivirus for the panel's scanning (on-demand, scheduled, email
    # and on-access). clamd loads a large signature database into memory, so it
    # stays off until the admin enables ClamAV from the panel; the daemon and
    # the signature updater must not start during install (configure_clamav
    # keeps them off, and the agent's clamav.apply starts them on demand).
    block_service_starts
    quietly "${apt[@]}" install clamav clamav-daemon clamav-freshclam
    remove_policy_rc

    # PostgreSQL: a second database engine for apps that need it. Unlike
    # ClamAV it runs by default (apps connect over localhost); configure_postgres
    # keeps it on 127.0.0.1 only and uses SCRAM for the account roles.
    quietly "${apt[@]}" install postgresql postgresql-contrib

    # Node.js 22 LTS for accounts that run a Node.js app (the agent's nodeapp.*
    # services run the account's built app). Best-effort: only when its
    # repository is present, so a server that could not reach it still installs.
    if [[ -f /etc/apt/sources.list.d/nodesource.sources ]]; then
        quietly "${apt[@]}" install nodejs
    fi

    # GoAccess makes the visitor reports of websites (the agent's stats.report).
    quietly "${apt[@]}" install --no-install-recommends goaccess

    # cron runs the cron jobs of hosting accounts (the agent writes their crontabs).
    quietly systemctl enable --now mariadb postgresql openresty cron "php$PHP_VERSION-fpm"
    info "OpenResty, Apache, MariaDB, Postfix, Dovecot, Rspamd, Pure-FTPd, PowerDNS, and PHP $PHP_VERSION installed"
}

# The site PHP versions: those of an earlier install plus --php-versions, or
# the defaults on a first install without the option. The panel's own
# version is always one of them. Versions are never removed here.
resolve_php_versions() {
    local list="" v
    local -A seen=()

    if [[ -s "$PHP_VERSIONS_FILE" ]]; then
        list="$(tr '\n' ' ' <"$PHP_VERSIONS_FILE")"
    elif [[ -z "$requested_php_versions" ]]; then
        list="$DEFAULT_SITE_PHP_VERSIONS"
    fi

    list="$list ${requested_php_versions//,/ } $PHP_VERSION"
    site_php_versions=()

    for v in $list; do
        [[ "$v" =~ ^[5-9]\.[0-9]$ ]] || die "invalid PHP version: $v (example: 8.3)"
        if [[ -z "${seen[$v]:-}" ]]; then
            seen[$v]=1
            site_php_versions+=("$v")
        fi
    done

    mapfile -t site_php_versions < <(printf '%s\n' "${site_php_versions[@]}" | sort -V)
}

# Every site PHP version with PHP_EXTENSION_PACKAGES (same as the panel).
# Websites run in the agent's pools per account (empirehost-php<ver>@<user>),
# so the distribution's own PHP-FPM service of each version stays off; only
# that of the panel's version runs, with the panel's pool.
install_site_php() {
    step "Installing PHP for websites (${site_php_versions[*]})"

    prepare_apt
    local apt=(apt-get -y -q -o DPkg::Lock::Timeout=300)
    local missing=() v package name

    for v in "${site_php_versions[@]}"; do
        for name in $SITE_PHP_PACKAGES; do
            package="php$v-$name"

            if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q 'ok installed'; then
                continue
            fi

            if apt-cache show "$package" >/dev/null 2>&1; then
                missing+=("$package")
            elif [[ "$name" == fpm ]]; then
                die "PHP $v is not available in the PHP repository (packages.sury.org or ppa:ondrej/php)"
            fi
        done
    done

    if ((${#missing[@]} > 0)); then
        info "Installing ${#missing[@]} PHP packages"
        block_service_starts
        quietly "${apt[@]}" install "${missing[@]}"
        remove_policy_rc

        # Running pools load newly installed extensions; stopped ones (of
        # suspended accounts) stay stopped.
        systemctl try-reload-or-restart 'empirehost-php*@*.service' >>"$INSTALL_LOG" 2>&1 ||
            warn "website PHP pool could not be reloaded; new extensions apply after the pool restarts"
    fi

    for v in "${site_php_versions[@]}"; do
        if [[ "$v" != "$PHP_VERSION" ]] && systemctl is-enabled --quiet "php$v-fpm" 2>/dev/null; then
            quietly systemctl disable --now "php$v-fpm"
        fi
    done

    printf '%s\n' "${site_php_versions[@]}" >"$PHP_VERSIONS_FILE"
    info "PHP ${site_php_versions[*]} ready for websites (default: $PHP_VERSION; extensions: opcache, redis, apcu, igbinary, imagick, …)"
}

# Composer, so hosting accounts can install PHP dependencies over SSH and in
# cron jobs. It goes in /usr/local/bin, which every account's jail mounts
# read-only with the rest of the server's /usr: one copy for all accounts,
# which none of them can change. It runs under the server's default PHP; an
# account that needs another version runs it with that one, e.g.
# `php8.1 /usr/local/bin/composer install`. The installer downloaded from
# getcomposer.org only runs when its SHA-384 matches the signature Composer
# publishes; every later run of setup.sh brings Composer up to the newest 2.x
# with self-update, which checks Composer's signature on the new version with
# the keys the installer left in root's COMPOSER_HOME. The panel itself never
# needs Composer, so a failure here only warns, and the next run tries again.
#
# Composer keeps those keys, and its backups, in a home of its own and refuses
# to run without one. The panel's one-click update runs setup.sh in a systemd
# unit, which sets no HOME, so root's Composer home is always given explicitly.
#
# Nothing that may fail runs inside $(...): the ERR trap is inherited there
# and would report a stopped installation for a failure handled here.
#
# install_composer [install_dir] [php]: both default to the real ones; the
# unit test points them at a scratch folder and its own PHP.
install_composer() {
    local dir="${1:-/usr/local/bin}" php="${2:-$PHP_BIN}"
    local target="$dir/composer" composer_home="${COMPOSER_HOME:-/root/.config/composer}" setup sig version

    step "Installing Composer"

    if [[ -x "$target" ]]; then
        if ! COMPOSER_HOME="$composer_home" COMPOSER_ALLOW_SUPERUSER=1 "$php" "$target" self-update --2 --no-interaction --no-progress --quiet; then
            warn "Composer could not be updated; keeping the installed version"
        fi
        version="$(COMPOSER_HOME="$composer_home" COMPOSER_ALLOW_SUPERUSER=1 "$php" "$target" --version --no-interaction 2>/dev/null || true)"
        version="${version%%$'\n'*}"
        info "Composer already installed${version:+: $version}"
        return 0
    fi

    setup="$(mktemp)"
    sig="$(mktemp)"

    if ! curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$setup" https://getcomposer.org/installer ||
        ! curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$sig" https://composer.github.io/installer.sig; then
        warn "Composer could not be downloaded; skipped, will retry on the next setup.sh run"
        rm -f "$setup" "$sig"
        return 0
    fi

    if ! SETUP="$setup" SIG="$sig" "$php" -r \
        'exit(hash_file("sha384", getenv("SETUP")) === trim((string) file_get_contents(getenv("SIG"))) ? 0 : 1);'; then
        warn "Composer installer signature mismatch; Composer not installed"
        rm -f "$setup" "$sig"
        return 0
    fi

    if ! COMPOSER_HOME="$composer_home" "$php" "$setup" --quiet --2 --install-dir="$dir" --filename=composer; then
        warn "Composer installation failed; skipped, will retry on the next setup.sh run"
        rm -f "$setup" "$sig"
        return 0
    fi

    rm -f "$setup" "$sig"
    chmod 0755 "$target"
    version="$(COMPOSER_HOME="$composer_home" COMPOSER_ALLOW_SUPERUSER=1 "$php" "$target" --version --no-interaction 2>/dev/null || true)"
    version="${version%%$'\n'*}"
    info "Composer ready for hosting accounts${version:+: $version}"
}

# WP-CLI, which the panel's WordPress manager runs as each account to install
# and look after its WordPress sites, and which accounts may run themselves
# over SSH. Like Composer it goes in /usr/local/bin, which every account's
# jail mounts read-only. Only the pinned release goes in, and only when it
# matches the SHA-512 pinned with it; a WP-CLI of that release stays as it
# is, so a later run downloads nothing. A new release of EmpireHost that pins a
# newer WP-CLI replaces it. WP-CLI needs no home to be installed. Only the
# panel's WordPress pages need it, so a failure here only warns, and the next
# run tries again.
#
# The download goes to a file next to the target, so the new WP-CLI replaces
# the old one in one rename, and nothing that may fail runs inside $(...).
#
# install_wp_cli [install_dir] [php] [version] [sha512]: all default to the
# real ones; the unit test points them at a scratch folder, its own PHP and a
# stand-in release.
install_wp_cli() {
    local dir="${1:-/usr/local/bin}" php="${2:-$PHP_BIN}" release="${3:-$WP_CLI_VERSION}" sum="${4:-$WP_CLI_SHA512}"
    local target="$dir/wp" download="$dir/.wp-cli.download" version
    local url="https://github.com/wp-cli/wp-cli/releases/download/v$release/wp-cli-$release.phar"

    step "Installing WP-CLI"

    if [[ -x "$target" ]]; then
        version="$("$php" "$target" --version --allow-root 2>/dev/null || true)"
        version="${version%%$'\n'*}"
        if [[ "$version" == "WP-CLI $release" ]]; then
            info "WP-CLI already installed: $version"
            return 0
        fi
    fi

    rm -f "$download"

    if ! curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$download" "$url"; then
        warn "WP-CLI could not be downloaded; skipped, will retry on the next setup.sh run"
        rm -f "$download"
        return 0
    fi

    if ! PHAR="$download" SUM="$sum" "$php" -r 'exit(hash_file("sha512", getenv("PHAR")) === getenv("SUM") ? 0 : 1);'; then
        warn "downloaded WP-CLI checksum mismatch; WP-CLI not installed"
        rm -f "$download"
        return 0
    fi

    if ! chmod 0755 "$download" || ! mv -f "$download" "$target"; then
        warn "WP-CLI could not be installed to $target; will retry on the next setup.sh run"
        rm -f "$download"
        return 0
    fi

    version="$("$php" "$target" --version --allow-root 2>/dev/null || true)"
    version="${version%%$'\n'*}"
    info "WP-CLI ready for WordPress${version:+: $version}"
}

# Verify a detached, armored GPG signature of a file against a given public
# key. The key is imported into a throwaway keyring, so the machine's own
# keyring and trust database are never touched, and when a fingerprint is given
# the imported key must match it. Returns 0 only for a cryptographically valid
# signature made by that key; never exits, so callers decide what a failure
# means. Args: <armored-public-key> <fingerprint|''> <signed-file> <signature>.
gpg_verify_checksum() {
    local pubkey="$1" want_fpr="$2" signed="$3" sig="$4"
    [[ -f "$signed" && -f "$sig" ]] || return 2
    command -v gpg >/dev/null 2>&1 || return 3

    local home status=0 log="${INSTALL_LOG:-/dev/null}"
    # Fall back to /dev/null when the install log is not writable (e.g. the unit
    # test, which runs unprivileged), so diagnostics never fail the check.
    { : >>"$log"; } 2>/dev/null || log=/dev/null
    home="$(mktemp -d)" || return 4
    chmod 700 "$home"

    if ! printf '%s\n' "$pubkey" | GNUPGHOME="$home" gpg --batch --quiet --import >>"$log" 2>&1; then
        rm -rf "$home"
        return 5
    fi

    if [[ -n "$want_fpr" ]]; then
        local have
        have="$(GNUPGHOME="$home" gpg --batch --with-colons --fingerprint 2>/dev/null |
            awk -F: '$1 == "fpr" { print $10; exit }')"
        if [[ "$have" != "$want_fpr" ]]; then
            rm -rf "$home"
            return 6
        fi
    fi

    GNUPGHOME="$home" gpg --batch --verify "$sig" "$signed" >>"$log" 2>&1 || status=1
    rm -rf "$home"
    return "$status"
}

# Check the release checksum file's own signature before its checksum is
# trusted. A no-op until RELEASE_SIGNING_KEY is set above. An invalid signature
# always aborts the install; a missing one aborts only when $3 (require) is 1 —
# set for a release downloaded from GitHub (the threat this guards against is a
# tampered download, where an attacker could also strip the signature), and 0
# for a package the operator built and passed with --package, which
# build-release.sh does not sign. So a tampered release can never slip through
# with a matching (also tampered) checksum.
verify_release_signature() {
    local checksum_file="$1" sig_file="$2" require="$3"
    [[ -n "$RELEASE_SIGNING_KEY" ]] || return 0

    if [[ -z "$sig_file" || ! -f "$sig_file" ]]; then
        if [[ "$require" == "1" ]]; then
            die "release signature missing; package not trusted. Sign releases in CI (GitHub secret GPG_PRIVATE_KEY matching RELEASE_SIGNING_KEY in setup.sh), or install from a local package: bash setup.sh --package /path/empirehost-<version>-linux-$arch.tar.gz ..."
        fi
        return 0
    fi
    command -v gpg >/dev/null 2>&1 || die "gnupg not installed; release signature cannot be verified"
    gpg_verify_checksum "$RELEASE_SIGNING_KEY" "$RELEASE_SIGNING_FPR" "$checksum_file" "$sig_file" ||
        die "invalid release signature; package not trusted"
    info "Release signature (GPG) verified"
}

fetch_release() {
    step "Fetching EmpireHost release package"

    work_dir="$(mktemp -d "$INSTALL_DIR/.setup.XXXXXX")"

    local tarball checksum_file sig_file require_sig
    if [[ -n "$release_url" ]]; then
        tarball="$work_dir/release.tar.gz"
        checksum_file="$tarball.sha256"
        sig_file="$checksum_file.asc"
        require_sig=1
        info "Downloading $release_url"
        curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$tarball" "$release_url" ||
            die "could not download $release_url (HTTP error or missing file). $(release_package_unavailable_message "${version:-${requested_version:-$EMPIREHOST_VERSION}}")"
        curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$checksum_file" "$release_url.sha256" ||
            die "could not download checksum $release_url.sha256"
        # Best-effort download; when a signing key is embedded its absence is
        # fatal (require_sig=1), so a stripped signature cannot bypass the check.
        curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$sig_file" "$release_url.sha256.asc" 2>/dev/null ||
            sig_file=""
    else
        tarball="$package_file"
        checksum_file="$package_file.sha256"
        sig_file="$package_file.sha256.asc"
        require_sig=0
    fi

    verify_release_signature "$checksum_file" "$sig_file" "$require_sig"

    if [[ -f "$checksum_file" ]]; then
        local expected actual
        expected="$(awk 'NR == 1 {print $1}' "$checksum_file")"
        actual="$(sha256sum "$tarball" | awk '{print $1}')"
        [[ "$expected" == "$actual" ]] || die "package checksum mismatch; file is corrupt or was modified"
        info "SHA-256 checksum matches"
    else
        warn "no $checksum_file; package checksum not verified"
    fi

    local extract_dir="$work_dir/extract"
    mkdir -p "$extract_dir"
    tar -xzf "$tarball" -C "$extract_dir" --no-same-owner --warning=no-unknown-keyword

    local entries=("$extract_dir"/*)
    local top="${entries[0]}"

    if [[ ${#entries[@]} -ne 1 || ! -f "$top/VERSION" || ! -x "$top/bin/empirehostd" || ! -f "$top/panel/artisan" ||
        ! -f "$top/phpmyadmin/index.php" ]]; then
        die "unrecognized package contents; ensure this is an EmpireHost release file"
    fi

    if [[ "$(basename "$top")" != *"-linux-$arch" ]]; then
        die "package $(basename "$top") is not for this server (architecture $arch)"
    fi

    version="$(head -n 1 "$top/VERSION")"
    local version_re='^[0-9A-Za-z][0-9A-Za-z._-]*$'
    [[ "$version" =~ $version_re ]] || die "invalid package version: $version"
    guard_downgrade "$version"

    release_dir="$INSTALL_DIR/releases/$version"
    if [[ -e "$release_dir" ]]; then
        # Move the old copy aside rather than deleting it while PHP-FPM and the
        # queue worker may still run from it; it is removed once all is well.
        stale_release="$release_dir.replaced-$(date +%s)"
        mv "$release_dir" "$stale_release"
        info "Release $version already exists; replaced with this package"
    fi

    mv "$top" "$release_dir"
    chown -R root:root "$release_dir"
    chmod -R go-w "$release_dir"

    # Code stays read-only for the panel user; only these are writable.
    local panel="$release_dir/panel"
    rm -rf "$panel/storage"
    ln -sfn "$DATA_DIR/storage" "$panel/storage"
    ln -sfn "$ENV_FILE" "$panel/.env"
    # The config cache written here holds APP_KEY and the database password,
    # so only the panel user may enter this directory.
    install -d -m 0750 -o "$PANEL_USER" -g "$PANEL_USER" "$panel/bootstrap/cache"
    chown -R "$PANEL_USER:$PANEL_USER" "$panel/bootstrap/cache"
    chmod 0750 "$panel/bootstrap/cache"

    info "EmpireHost $version installed at $release_dir"
}

setup_database() {
    step "Preparing panel database"

    db_password="$(env_value DB_PASSWORD)"
    if [[ -z "$db_password" ]]; then
        db_password="$(openssl rand -hex 24)"
    fi

    # Remove the anonymous users and test database (as mysql_secure_installation
    # does), then create the panel's own database and user.
    mariadb <<SQL
DELETE FROM mysql.global_priv WHERE User = '';
DROP DATABASE IF EXISTS test;
CREATE DATABASE IF NOT EXISTS \`empirehost\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'empirehost'@'localhost' IDENTIFIED BY '$db_password';
CREATE USER IF NOT EXISTS 'empirehost'@'127.0.0.1' IDENTIFIED BY '$db_password';
ALTER USER 'empirehost'@'localhost' IDENTIFIED BY '$db_password';
ALTER USER 'empirehost'@'127.0.0.1' IDENTIFIED BY '$db_password';
GRANT ALL PRIVILEGES ON \`empirehost\`.* TO 'empirehost'@'localhost';
GRANT ALL PRIVILEGES ON \`empirehost\`.* TO 'empirehost'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL

    info "MariaDB database and user \"empirehost\" ready"
}

# The panel tells users to point their domains' A records to this address
# (config('hosting.public_ip')). Only a public IPv4 address is written (or
# one given with --public-ip), and a value already there is kept.
add_public_ip_env() {
    local ipv4_re='^([0-9]{1,3}\.){3}[0-9]{1,3}$'

    if [[ ! "${public_ip:-}" =~ $ipv4_re ]]; then
        return
    fi

    if is_private_ip "$public_ip" && ((public_ip_given == 0)); then
        return
    fi

    add_env_value EMPIREHOST_PUBLIC_IP "$public_ip"
}

# Where phpMyAdmin is, and the key the panel seals its sign-on tickets with
# (configure_phpmyadmin gives phpMyAdmin the same key). The key is generated
# here, in a variable, so it never shows up on a command line.
add_phpmyadmin_env() {
    add_env_value PHPMYADMIN_URL "https://$server_hostname/phpmyadmin/"

    if [[ -z "$(env_value PHPMYADMIN_SSO_KEY)" ]]; then
        local key
        key="$(openssl rand -base64 32)"
        add_env_value PHPMYADMIN_SSO_KEY "$key"
    fi
}

# Where webmail is, and the key the panel seals its sign-on tickets with
# (configure_webmail gives Roundcube the same key).
add_webmail_env() {
    if [[ -z "$(env_value WEBMAIL_SSO_KEY)" ]]; then
        local key
        key="$(openssl rand -base64 32)"
        add_env_value WEBMAIL_SSO_KEY "$key"
    fi
}

write_env() {
    if [[ -f "$ENV_FILE" ]]; then
        info "Using existing configuration: $ENV_FILE"
        # Installs from before the panel was translated have no locale yet.
        add_env_value APP_LOCALE en
        add_env_value APP_FALLBACK_LOCALE en
        add_env_value APP_FAKER_LOCALE en_US
        # Installs from before SSL for customer domains have no public IP yet.
        add_public_ip_env
        # Installs from before phpMyAdmin.
        add_phpmyadmin_env
        # Installs from before webmail.
        add_webmail_env
        # Installs from before the file manager.
        add_env_value EMPIREHOST_TRANSFER_DIR "$DATA_DIR/transfer"
        # Installs from before the automatic backups.
        add_env_value EMPIREHOST_BACKUP_DIR "$DATA_DIR/backups"
        # The panel's own addresses follow a new hostname or port.
        local old_host="${previous_hostname:-$server_hostname}"
        follow_env_value APP_URL "https://$old_host:$previous_panel_port" "https://$server_hostname:$PANEL_PORT"
        if [[ "$old_host" != "$server_hostname" ]]; then
            follow_env_value PHPMYADMIN_URL "https://$old_host/phpmyadmin/" "https://$server_hostname/phpmyadmin/"
            follow_env_value MAIL_FROM_ADDRESS "empirehost@$old_host" "empirehost@$server_hostname"
        fi
        return
    fi

    step "Writing panel configuration"

    local app_key
    app_key="base64:$(openssl rand -base64 32)"

    # Queue, cache and sessions use MariaDB on purpose: customer PHP runs on
    # this same server, and a password-less Redis on localhost would let it
    # read panel sessions.
    (
        umask 027
        cat >"$ENV_FILE" <<ENV
APP_NAME=EmpireHost
APP_ENV=production
APP_KEY=$app_key
APP_DEBUG=false
APP_URL=https://$server_hostname:$PANEL_PORT

APP_LOCALE=en
APP_FALLBACK_LOCALE=en
APP_FAKER_LOCALE=en_US

LOG_CHANNEL=daily
LOG_LEVEL=info

DB_CONNECTION=mariadb
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=empirehost
DB_USERNAME=empirehost
DB_PASSWORD=$db_password

SESSION_DRIVER=database
SESSION_LIFETIME=120
SESSION_SECURE_COOKIE=true
SESSION_ENCRYPT=true
CACHE_STORE=database
QUEUE_CONNECTION=database

MAIL_MAILER=smtp
MAIL_HOST=127.0.0.1
MAIL_PORT=25
MAIL_FROM_ADDRESS=empirehost@$server_hostname
MAIL_FROM_NAME=EmpireHost

AGENT_DRIVER=socket
AGENT_SOCKET=$AGENT_SOCKET
AGENT_TIMEOUT=30
ENV
    )

    chown "root:$PANEL_USER" "$ENV_FILE"
    chmod 0640 "$ENV_FILE"
    add_public_ip_env
    add_phpmyadmin_env
    add_webmail_env
    add_env_value EMPIREHOST_TRANSFER_DIR "$DATA_DIR/transfer"
    add_env_value EMPIREHOST_BACKUP_DIR "$DATA_DIR/backups"
    info "Configuration written to $ENV_FILE"
}

configure_dkim() {
    step "Configuring DKIM (panel mail signing)"

    local key_dir="/etc/opendkim/keys/$server_hostname"
    local private_key="$key_dir/$DKIM_SELECTOR.private"

    if [[ ! -f "$private_key" ]]; then
        install -d -m 0750 -o opendkim -g opendkim /etc/opendkim/keys "$key_dir"
        quietly opendkim-genkey -b 2048 -h sha256 -d "$server_hostname" -D "$key_dir" -s "$DKIM_SELECTOR"
        info "2048-bit DKIM key created"
    fi

    chown -R opendkim:opendkim /etc/opendkim/keys
    chmod 0600 "$private_key"

    cat >/etc/opendkim.conf <<CONF
# Managed by empirehost setup.sh: signs mail sent from $server_hostname.
Syslog                  yes
SyslogSuccess           yes
UMask                   007
UserID                  opendkim
Mode                    s
Canonicalization        relaxed/simple
OversignHeaders         From
Domain                  $server_hostname
Selector                $DKIM_SELECTOR
KeyFile                 $private_key
Socket                  local:/var/spool/postfix/opendkim/opendkim.sock
PidFile                 /run/opendkim/opendkim.pid
# Only mail that signed in (ORIGINATING) or came through the local
# sendmail, whose senders Postfix limits per user (LOCAL), is signed; not
# whatever reaches 127.0.0.1:25, which hosting accounts can open too.
InternalHosts           192.0.2.1
MacroList               daemon_name=ORIGINATING|LOCAL
CONF

    # The socket lives in Postfix's spool (its processes run chrooted there)
    # and only the postfix group may open it: no other local user can have
    # mail signed for this server.
    install -d -m 0750 -o opendkim -g opendkim /var/spool/postfix/opendkim
    usermod -aG opendkim postfix

    quietly systemctl enable opendkim
    systemctl restart opendkim

    # The public key for the DNS record, derived from the private key itself.
    dkim_public_key="$(openssl rsa -in "$private_key" -pubout -outform DER 2>/dev/null | base64 -w0)"
    info "OpenDKIM active (selector \"$DKIM_SELECTOR\")"
}

configure_mail() {
    step "Configuring outbound mail (Postfix, this server only)"

    printf '%s\n' "$server_hostname" >/etc/mailname

    # Send-only: Postfix listens on loopback, so nothing outside this server
    # can use it to send mail. IPv4 only, because the big mail providers reject
    # mail sent over IPv6 from an address without a matching PTR record.
    # No TLS on the loopback listener: there is nothing to protect on 127.0.0.1.
    quietly postconf -e \
        "myhostname = $server_hostname" \
        "myorigin = /etc/mailname" \
        "mydestination = \$myhostname, localhost.localdomain, localhost" \
        "inet_interfaces = loopback-only" \
        "inet_protocols = ipv4" \
        "mynetworks = 127.0.0.0/8" \
        "smtpd_relay_restrictions = permit_mynetworks, reject" \
        "smtpd_tls_security_level = none" \
        "smtp_tls_security_level = may" \
        "disable_vrfy_command = yes" \
        "smtpd_banner = \$myhostname ESMTP" \
        "smtpd_milters = local:opendkim/opendkim.sock" \
        "non_smtpd_milters = \$smtpd_milters" \
        "milter_default_action = accept"
    quietly postfix check
    quietly systemctl enable postfix
    systemctl restart postfix
    info "Postfix accepts mail only from this server (127.0.0.1)"

    # Older installs logged mail instead of sending it. Switch those over, but
    # never touch mail settings someone changed by hand (e.g. external SMTP).
    if [[ "$(env_value MAIL_MAILER)" == log ]]; then
        set_env_value MAIL_MAILER smtp
        set_env_value MAIL_HOST 127.0.0.1
        set_env_value MAIL_PORT 25
        set_env_value MAIL_FROM_ADDRESS "empirehost@$server_hostname"
        set_env_value MAIL_FROM_NAME EmpireHost
        info "Panel switched from MAIL_MAILER=log to local Postfix"
    fi

    # The panel signs in to Postfix's submission port as empirehost@<hostname>, a
    # login Dovecot only accepts from this server (configure_mailboxes), so
    # mail that reaches 127.0.0.1:25 without signing in is never signed for
    # this server. Only the local Postfix setup setup.sh wrote is moved over;
    # the password is written by the shell itself, never on a command line.
    if [[ "$(env_value MAIL_MAILER)" == smtp && "$(env_value MAIL_HOST)" == 127.0.0.1 ]] &&
        [[ "$(env_value MAIL_PORT)" == 25 || "$(env_value MAIL_USERNAME)" == empirehost@* ]]; then
        set_env_value MAIL_PORT 587
        set_env_value MAIL_USERNAME "empirehost@$server_hostname"
        set_env_value MAIL_VERIFY_PEER false
        if [[ -z "$(env_value MAIL_PASSWORD)" ]]; then
            local mail_password
            mail_password="$(openssl rand -hex 24)"
            sed -i '/^MAIL_PASSWORD=/d' "$ENV_FILE"
            printf 'MAIL_PASSWORD=%s\n' "$mail_password" >>"$ENV_FILE"
        fi
        info "Panel sends mail on port 587 as empirehost@$server_hostname"
    fi
}

# English default for the panel UI (Server settings > locale and new sessions).
set_default_panel_locale() {
    quietly artisan empirehost:install-defaults
}

prepare_panel() {
    step "Preparing panel application"
    quietly artisan migrate --force
    set_default_panel_locale
    quietly artisan optimize
    info "Database tables created and application cache prepared"
}

# The backup of the panel given with --restore-system must be readable and
# hold the panel's database and configuration; checked before anything is
# installed.
check_restore_file() {
    [[ -f "$restore_file" && -r "$restore_file" ]] || die "system backup $restore_file does not exist or is not readable"

    local listing
    listing="$(tar -tzf "$restore_file" 2>/dev/null)" || die "$restore_file is not an EmpireHost system backup (not a complete .tar.gz)"

    local entry
    for entry in empirehost-system/manifest.json empirehost-system/panel.sql empirehost-system/etc-empirehost/panel.env; do
        grep -qxF "$entry" <<<"$listing" || die "$restore_file is not an EmpireHost system backup (missing $entry)"
    done
}

# Bring the panel back from a backup of itself (--restore-system): its
# database replaces this one, it gets the key that decrypts its data back,
# then the DKIM keys and uploaded files. Every hosting account, database,
# website, mail domain and DNS zone in it is then made on this server again
# (empirehost:restore-server); their data comes back from the accounts' own
# backups, from the Backup page. The queue workers are stopped meanwhile,
# so nothing queued on the old server runs here.
restore_system() {
    step "Restoring panel from system backup"

    # Checked in preflight already; check again right before the database is
    # dropped, in case accounts appeared since (fail-closed, honors --force).
    guard_restore_target

    local work
    work="$(mktemp -d /root/empirehost-restore.XXXXXX)"
    tar -xzf "$restore_file" -C "$work" --no-same-owner --no-same-permissions empirehost-system ||
        { rm -rf "$work"; die "could not extract system backup: $restore_file"; }

    local key
    key="$(sed -n 's/^APP_KEY=//p' "$work/empirehost-system/etc-empirehost/panel.env" | head -n 1)"
    if [[ ! "$key" =~ ^base64:[A-Za-z0-9+/=]+$ ]]; then
        rm -rf "$work"
        die "system backup does not contain the panel APP_KEY"
    fi

    # Refuse a backup made by a panel newer than this code: migrations only go
    # forward, so if this release has no migration file for the backup's newest
    # migration, its schema would be left incomplete. Older backups have no
    # migration in their manifest and are not checked.
    local backup_migration
    backup_migration="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("migration", ""))' "$work/empirehost-system/manifest.json" 2>/dev/null || true)"
    if [[ -n "$backup_migration" && ! -f "$INSTALL_DIR/current/panel/database/migrations/$backup_migration.php" ]]; then
        rm -rf "$work"
        die "system backup was made by a newer panel (migration $backup_migration is missing in this release); install that EmpireHost version or newer, then retry"
    fi

    systemctl stop empirehost-scheduler.timer empirehost-queue.service empirehost-backup-queue.service

    mariadb -e 'DROP DATABASE IF EXISTS `empirehost`; CREATE DATABASE `empirehost` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;'
    # --binary-mode: treat the dump as data only, so a tampered backup cannot
    # run client commands such as "\! <shell command>" as root while it loads.
    mariadb --binary-mode empirehost <"$work/empirehost-system/panel.sql" ||
        { rm -rf "$work"; die "could not load panel database from backup (see $INSTALL_LOG)"; }
    info "Panel database restored"

    # The old key decrypts the panel's data (two-factor secrets, tasks);
    # this server keeps its own database password and address.
    set_env_value APP_KEY "$key"

    # The DKIM keys the domains' DNS records were published for: the server's
    # own hostname key (opendkim) and every hosting domain's key (rspamd). They
    # must come back before empirehost:restore-server runs, so the mail setup keeps
    # them instead of generating new ones the published DNS does not match.
    if [[ -d "$work/empirehost-system/opendkim-keys" ]]; then
        install -d -m 0750 -o opendkim -g opendkim /etc/opendkim/keys
        cp -R "$work/empirehost-system/opendkim-keys/." /etc/opendkim/keys/
        chown -R opendkim:opendkim /etc/opendkim/keys
        find /etc/opendkim/keys -type f -name '*.private' -exec chmod 0600 {} +

        # configure_dkim already started opendkim with a freshly generated key;
        # load the restored one instead, and recompute the public key so the DNS
        # report shows the record the restored key publishes (not the new one).
        local restored_key="/etc/opendkim/keys/$server_hostname/$DKIM_SELECTOR.private"
        if [[ -f "$restored_key" ]]; then
            systemctl restart opendkim || true
            dkim_public_key="$(openssl rsa -in "$restored_key" -pubout -outform DER 2>/dev/null | base64 -w0)"
        fi
        info "Hostname DKIM key restored"
    fi

    if [[ -d "$work/empirehost-system/rspamd-dkim" ]]; then
        install -d -m 0750 -o _rspamd -g _rspamd "$RSPAMD_DKIM_DIR"
        cp -R "$work/empirehost-system/rspamd-dkim/." "$RSPAMD_DKIM_DIR/"
        chown -R _rspamd:_rspamd "$RSPAMD_DKIM_DIR"
        find "$RSPAMD_DKIM_DIR" -type f -exec chmod 0640 {} +
        # Rspamd signs hosting domains' mail; it must load the restored keys.
        systemctl reload rspamd 2>/dev/null || systemctl restart rspamd || true
        info "Domain DKIM keys restored"
    fi

    # Ticket attachments and logos.
    if [[ -d "$work/empirehost-system/storage" ]]; then
        cp -R "$work/empirehost-system/storage/." "$DATA_DIR/storage/app/"
        chown -R -h "$PANEL_USER:$PANEL_USER" "$DATA_DIR/storage/app"
        info "Panel uploads restored"
    fi

    rm -rf "$work"

    quietly artisan migrate --force
    quietly artisan optimize
    quietly artisan empirehost:restore-server --system-backup="$(basename "$restore_file")"

    # The admins of the old panel sign in again; no new one is made.
    touch "$CONFIG_DIR/admin-created"

    systemctl start empirehost-queue.service empirehost-backup-queue.service empirehost-scheduler.timer
    info "Hosting accounts, databases, websites, mail, and DNS are being recreated in the background (see Tasks in the panel)"
    info "Account data: copy account backups to $DATA_DIR/backups, then in the panel open Backup > Restore all accounts"
}

create_admin() {
    if [[ -f "$CONFIG_DIR/admin-created" ]]; then
        info "First admin was already created; skipped"
        return
    fi

    step "Creating first admin"

    # The panel generates the password (12 letters and digits, no symbols)
    # and prints it alone on the first non-empty line after the label; it
    # never appears on a command line or in the environment.
    local output
    output="$(
        unset EMPIREHOST_ADMIN_PASSWORD
        artisan empirehost:create-admin "$admin_user" "$admin_email" --no-ansi 2>&1
    )" || {
        printf '%s\n' "$output" >&2
        die "failed to create first admin"
    }

    admin_password="$(printf '%s\n' "$output" |
        awk 'found && NF {print; exit} /Generated password \(shown only once\):/ {found = 1}' | tr -d '[:space:]')"
    [[ -n "$admin_password" ]] || die "could not read first admin password; set a new one with: empirehost reset-password $admin_user"

    touch "$CONFIG_DIR/admin-created"
    info "Admin \"$admin_user\" created"
}

activate_release() {
    step "Activating release $version"
    ln -sfn "releases/$version" "$INSTALL_DIR/current.new"
    mv -Tf "$INSTALL_DIR/current.new" "$INSTALL_DIR/current"
    ln -sfn current/bin "$INSTALL_DIR/bin"
    ln -sfn "$INSTALL_DIR/bin/empirehost" /usr/local/bin/empirehost
    info "$INSTALL_DIR/current -> releases/$version"
}

# An update unpacks the new release beside the old one under releases/ and
# repoints current, so without cleanup every release tree piles up. Rollback
# is not supported (an older release is refused), so keep only the active
# release and RELEASES_KEEP-1 of the most recent others, and remove older
# trees and any .replaced-* copy a reinstall or interrupted run left behind.
# Takes the install dir as its first argument so it can run on a test tree.
prune_releases() {
    local base="${1:-$INSTALL_DIR}"
    local releases="$base/releases"
    [[ -d "$releases" ]] || return 0

    local current_base
    current_base="$(basename "$(readlink "$base/current" 2>/dev/null)")"

    local dir name removed=0 others_kept=0
    local -a kept=()

    for dir in "$releases"/*.replaced-*; do
        [[ -e "$dir" ]] || continue
        rm -rf "$dir"
        ((++removed))
    done

    # Version directories, newest change first: always keep the active one,
    # and the newest others up to RELEASES_KEEP in all; remove the rest.
    while IFS= read -r dir; do
        name="$(basename "$dir")"
        [[ -d "$dir" && "$name" != *.replaced-* ]] || continue
        if [[ "$name" == "$current_base" ]]; then
            kept+=("$name")
        elif ((others_kept < RELEASES_KEEP - 1)); then
            kept+=("$name")
            ((++others_kept))
        else
            rm -rf "$dir"
            ((++removed))
        fi
    done < <(ls -1dt "$releases"/*/ 2>/dev/null)

    if ((removed)); then
        info "Old releases pruned: removed $removed (kept: ${kept[*]})"
    fi
}

# Port 80 for the hostname: Let's Encrypt challenges, and a redirect to the
# panel for everything else.
configure_acme_site() {
    step "Configuring $server_hostname on port 80"

    ensure_openresty_layout

    install -d -m 0755 -o root -g root "$ACME_DIR"

    local site=/etc/openresty/sites-available/empirehost-hostname.conf
    render "$release_dir/config/openresty-hostname.conf" "$site"

    if ! grep -q . /proc/net/if_inet6 2>/dev/null; then
        sed -i '/listen \[::\]/d' "$site"
    fi

    ln -sfn "$site" /etc/openresty/sites-enabled/empirehost-hostname.conf
    rm -f /etc/openresty/sites-enabled/default

    apply_openresty_config
    ensure_acme_challenge_dir
    info "http://$server_hostname redirects to the panel; also used for Let's Encrypt validation"
}

ensure_acme_challenge_dir() {
    install -d -m 0755 -o root -g root "$ACME_DIR/.well-known/acme-challenge"
}

# Returns 0 when OpenResty serves a probe file from the ACME webroot on port 80.
http01_local_challenge_ok() {
    ensure_acme_challenge_dir

    local token="empirehost-http01-preflight"
    local rel=".well-known/acme-challenge/$token"
    local path="$ACME_DIR/$rel"

    printf 'empirehost-http01-check\n' >"$path"
    chmod 0644 "$path"

    local code
    code=$(curl -fsS -o /dev/null -w '%{http_code}' --connect-timeout 5 \
        -H "Host: $server_hostname" "http://127.0.0.1/$rel" 2>/dev/null || echo 000)
    rm -f "$path"
    [[ "$code" == 200 ]]
}

warn_le_certificate_failure() {
    local excerpt line
    excerpt="$(grep -E '^(Problem|Detail|  Detail|  Domain:|  Type:|  Url:|Error|Some challenges|Certbot failed|Unable to|Timeout)' "$INSTALL_LOG" 2>/dev/null | tail -n 10)"

    if ! tcp_port_open 80; then
        warn "Let's Encrypt failed: nothing is listening on TCP port 80 on this server (ss -ltnp sport = :80)."
    elif ! http01_local_challenge_ok; then
        warn "Let's Encrypt failed: port 80 is open but http://$server_hostname/.well-known/acme-challenge/ is not served from $ACME_DIR (check /etc/openresty/sites-enabled/empirehost-hostname.conf and journalctl -u openresty)."
    else
        warn "Let's Encrypt could not validate $server_hostname over HTTP-01. Port 80 and the challenge path work on this server; check certbot details below and any upstream firewall, CDN proxy, or AAAA/CAA DNS records."
    fi

    if [[ -n "$excerpt" ]]; then
        warn "Certbot reported:"
        while IFS= read -r line; do
            [[ -n "$line" ]] && warn "  $line"
        done <<<"$excerpt"
    fi
    warn "Full log: $INSTALL_LOG"
}

apply_le_panel_certs() {
    local key="$CONFIG_DIR/ssl/panel.key" cert="$CONFIG_DIR/ssl/panel.crt"
    local live="/etc/letsencrypt/live/$server_hostname"

    ln -sfn "$live/fullchain.pem" "$cert"
    ln -sfn "$live/privkey.pem" "$key"
    ssl_status="letsencrypt"
    sync_panel_ssl_permissions
    info "Let's Encrypt certificate active until $(cert_expiry "$live/fullchain.pem"), renewed automatically"
    apply_openresty_config
}

retry_le_certificate_after_web() {
    [[ "$ssl_status" == letsencrypt ]] && return 0
    ((skip_dns_check != 0)) && return 0

    step "Retrying Let's Encrypt after web server configuration"

    if issue_certificate; then
        apply_le_panel_certs

        if [[ -n "$previous_hostname" && "$previous_hostname" != "$server_hostname" &&
            -d "/etc/letsencrypt/live/$previous_hostname" ]]; then
            if certbot delete --cert-name "$previous_hostname" --non-interactive >>"$INSTALL_LOG" 2>&1; then
                info "Old hostname certificate ($previous_hostname) removed"
            else
                warn "could not delete old certificate $previous_hostname; remove with: certbot delete --cert-name $previous_hostname"
            fi
        fi
    fi
}

# Get (or renew) the hostname certificate from Let's Encrypt through the port
# 80 site above. Returns non-zero instead of stopping the install, so the
# panel still comes up with a temporary certificate.
issue_certificate() {
    local live="/etc/letsencrypt/live/$server_hostname"

    # Still valid for more than 30 days: nothing to do.
    if [[ -f "$live/fullchain.pem" ]] &&
        openssl x509 -checkend 2592000 -noout -in "$live/fullchain.pem" >/dev/null 2>&1; then
        return 0
    fi

    ensure_acme_challenge_dir
    apply_openresty_config
    wait_for_tcp_port 80 || {
        warn "Let's Encrypt skipped: port 80 is not listening yet"
        return 1
    }

    if ! http01_local_challenge_ok; then
        warn "Let's Encrypt skipped: HTTP-01 preflight failed on 127.0.0.1 (OpenResty must serve $ACME_DIR on port 80 before certbot runs)"
        return 1
    fi

    local account=(--register-unsafely-without-email)
    if [[ -n "$admin_email" ]]; then
        account=(--email "$admin_email" --no-eff-email)
    fi

    if certbot certonly --webroot -w "$ACME_DIR" -d "$server_hostname" \
        --non-interactive --agree-tos --keep-until-expiring --preferred-challenges http \
        "${account[@]}" >>"$INSTALL_LOG" 2>&1; then
        return 0
    fi

    warn_le_certificate_failure
    return 1
}

# certbot.timer renews every certificate (the hostname's and those the agent
# gets for customer domains); this hook makes OpenResty pick up a renewed one.
# Installed even while the panel uses a self-signed certificate, because
# customer domains can still get theirs.
install_renewal_hook() {
    install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
    cat >/etc/letsencrypt/renewal-hooks/deploy/empirehost-reload.sh <<HOOK
#!/bin/sh
# Installed by empirehost setup.sh: reload OpenResty, which serves the hostname
# certificate and those of customer websites, and Dovecot and Postfix,
# which serve the hostname certificate to mail apps. mail.<domain> of the
# accounts' domains is served from copies of the certificates, which the
# agent makes again (mail.sni_refresh). A renewed hostname certificate
# also goes to Pure-FTPd, which reads key and certificate from one file,
# and only at start.
systemctl reload openresty
systemctl reload dovecot postfix || true
$INSTALL_DIR/bin/empirehost call mail.sni_refresh >/dev/null 2>&1 || true

if [ "\$RENEWED_LINEAGE" = "/etc/letsencrypt/live/$server_hostname" ] && [ -f $FTP_CERTIFICATE ]; then
    umask 077
    cat "\$RENEWED_LINEAGE/privkey.pem" "\$RENEWED_LINEAGE/fullchain.pem" >$FTP_CERTIFICATE.new &&
        mv -f $FTP_CERTIFICATE.new $FTP_CERTIFICATE &&
        systemctl try-restart pure-ftpd-mysql
fi
HOOK
    chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/empirehost-reload.sh
}

configure_ssl() {
    step "Installing SSL for $server_hostname"

    local key="$CONFIG_DIR/ssl/panel.key" cert="$CONFIG_DIR/ssl/panel.crt"
    local live="/etc/letsencrypt/live/$server_hostname"

    install_renewal_hook

    if ((skip_dns_check == 0)) && issue_certificate; then
        apply_le_panel_certs

        # certbot.timer would keep renewing the old hostname's certificate,
        # and fail once its DNS is gone.
        if [[ -n "$previous_hostname" && "$previous_hostname" != "$server_hostname" &&
            -d "/etc/letsencrypt/live/$previous_hostname" ]]; then
            if certbot delete --cert-name "$previous_hostname" --non-interactive >>"$INSTALL_LOG" 2>&1; then
                info "Old hostname certificate ($previous_hostname) removed"
            else
                warn "could not delete old certificate $previous_hostname; remove with: certbot delete --cert-name $previous_hostname"
            fi
        fi
        return
    fi

    ssl_status="self-signed"

    if [[ -f "$cert" && -f "$key" && ! -L "$cert" ]]; then
        warn "using existing self-signed certificate"
        sync_panel_ssl_permissions
        return
    fi

    rm -f "$cert" "$key"

    local san="DNS:$server_hostname"
    if [[ -n "${public_ip:-$server_ip}" ]]; then
        san+=",IP:${public_ip:-$server_ip}"
    fi

    quietly openssl req -x509 -nodes -newkey rsa:2048 -days 825 \
        -keyout "$key" -out "$cert" -subj "/CN=$server_hostname" -addext "subjectAltName=$san"
    sync_panel_ssl_permissions
    warn "panel is using a temporary self-signed certificate; run setup.sh again after fixing the issue"
}

configure_php_fpm() {
    step "Configuring PHP-FPM for the panel"

    local pool_dir="/etc/php/$PHP_VERSION/fpm/pool.d"
    render "$release_dir/config/php-fpm-panel.conf" "$pool_dir/empirehost.conf"
    render "$release_dir/config/php-fpm-phpmyadmin.conf" "$pool_dir/empirehost-phpmyadmin.conf"
    render "$release_dir/config/php-fpm-webmail.conf" "$pool_dir/empirehost-webmail.conf"

    if [[ -f "$pool_dir/www.conf" ]]; then
        mv "$pool_dir/www.conf" "$pool_dir/www.conf.disabled"
        info "Default pool \"www\" disabled"
    fi

    quietly "php-fpm$PHP_VERSION" -t
    systemctl restart "php$PHP_VERSION-fpm"
    sync_empirehost_php_fpm_sockets
    info "Pools \"empirehost\", \"empirehost-phpmyadmin\", and \"empirehost-webmail\" active (exec disabled)"
}

configure_openresty() {
    step "Configuring OpenResty for the panel (port $PANEL_PORT)"

    ensure_openresty_layout

    # OpenResty workers run as empirehost-openresty (create_layout), so the customer Apache
    # (www-data) cannot reach the panel/phpMyAdmin/webmail sockets, which are
    # owned by empirehost-openresty. The "user" directive is main context, so it lives in
    # user is main context; first switch to empirehost-openresty needs a restart, not reload.
    ensure_openresty_worker_user
    ensure_openresty_runtime_dirs

    local site=/etc/openresty/sites-available/empirehost.conf
    # The panel itself, also included by the sites of resellers' sign-in
    # domains that empirehostd writes.
    mkdir -p /etc/openresty/snippets
    render "$release_dir/config/openresty-panel-app.conf" /etc/openresty/snippets/empirehost-panel.conf
    # The administrator's additions for every website, edited in the panel
    # (Config Files) and never overwritten here.
    mkdir -p /etc/openresty/empirehost-custom /etc/apache2/empirehost-custom
    render "$release_dir/config/openresty-panel.conf" "$site"

    # procfs files always report size 0, so check for content instead.
    if ! grep -q . /proc/net/if_inet6 2>/dev/null; then
        sed -i '/listen \[::\]/d' "$site"
        info "IPv6 disabled; panel listens on IPv4 only"
    fi

    ln -sfn "$site" /etc/openresty/sites-enabled/empirehost.conf
    rm -f /etc/openresty/sites-enabled/default
    # A port tried from the panel is now the panel's port, or given up.
    rm -f "$PANEL_PORT_TRIAL_SITE"

    # Let OpenResty bind a website's extra IP even before that address is on an
    # interface: after a reboot OpenResty can start before empirehostd re-adds the
    # accounts' IPs, and without this it would fail to bind one and not start.
    # The drop-in persists, so systemd re-applies it on every boot.
    {
        printf '# Written by empirehost setup.sh: OpenResty binds websites extra IPs before they are up.\n'
        printf 'net.ipv4.ip_nonlocal_bind = 1\n'
        if grep -q . /proc/net/if_inet6 2>/dev/null; then
            printf 'net.ipv6.ip_nonlocal_bind = 1\n'
        fi
    } >/etc/sysctl.d/99-empirehost.conf
    sysctl -qp /etc/sysctl.d/99-empirehost.conf >/dev/null 2>&1 || true

    require_panel_listener
    printf '%s\n' "$PANEL_PORT" >"$PANEL_PORT_FILE"
    rm -f "$PANEL_PORT_TRIAL_STATE"
    info "Panel served on port $PANEL_PORT"
}

# phpMyAdmin at https://<hostname>/phpmyadmin/ (port 443, so not the panel's
# origin), in the release's phpmyadmin/ folder. Its configuration and keys
# live in $PMA_CONFIG_DIR, readable by empirehost-pma only.
configure_phpmyadmin() {
    step "Configuring phpMyAdmin (https://$server_hostname/phpmyadmin/)"

    local sso_key
    sso_key="$(env_value PHPMYADMIN_SSO_KEY)"
    [[ -n "$sso_key" ]] || die "PHPMYADMIN_SSO_KEY missing from $ENV_FILE"

    # Written by the shell itself (printf is a builtin), so the keys never
    # show up on a command line.
    (
        umask 027
        if [[ ! -s "$PMA_CONFIG_DIR/blowfish.key" ]]; then
            openssl rand -base64 32 >"$PMA_CONFIG_DIR/blowfish.key"
        fi
        printf '%s\n' "$sso_key" >"$PMA_CONFIG_DIR/sso.key"
    )
    render "$release_dir/config/phpmyadmin-config.inc.php" "$PMA_CONFIG_DIR/config.inc.php"
    chown "root:$PMA_USER" "$PMA_CONFIG_DIR/blowfish.key" "$PMA_CONFIG_DIR/sso.key" "$PMA_CONFIG_DIR/config.inc.php"
    chmod 0640 "$PMA_CONFIG_DIR/blowfish.key" "$PMA_CONFIG_DIR/sso.key" "$PMA_CONFIG_DIR/config.inc.php"

    local site=/etc/openresty/sites-available/empirehost-phpmyadmin.conf
    render "$release_dir/config/openresty-phpmyadmin.conf" "$site"

    if ! grep -q . /proc/net/if_inet6 2>/dev/null; then
        sed -i '/listen \[::\]/d' "$site"
    fi

    ln -sfn "$site" /etc/openresty/sites-enabled/empirehost-phpmyadmin.conf

    apply_openresty_config
    info "phpMyAdmin ready; customers open it from Databases in the panel (automatic login)"
}

# FTP for hosting accounts. Pure-FTPd signs logins in from the panel's
# database (v_ftp_users, through a MariaDB user that may only read that
# view), shuts each login in its folder acting as the account's Linux user,
# and refuses sessions that do not switch to TLS. Logins of suspended
# accounts drop out of the view, so nothing here changes when they do.
configure_ftp() {
    step "Configuring FTP (Pure-FTPd, TLS required)"

    # A new password on every run; it only lives in Pure-FTPd's config. The
    # view comes from the panel's migrations (prepare_panel).
    local password
    password="$(openssl rand -hex 24)"

    mariadb <<SQL
CREATE USER IF NOT EXISTS '$FTP_DB_USER'@'localhost' IDENTIFIED BY '$password';
ALTER USER '$FTP_DB_USER'@'localhost' IDENTIFIED BY '$password';
GRANT SELECT ON \`empirehost\`.\`v_ftp_users\` TO '$FTP_DB_USER'@'localhost';
SQL

    local db_conf=/etc/pure-ftpd/db/mysql.conf
    (
        umask 077
        render "$release_dir/config/pure-ftpd-mysql.conf" "$db_conf.new"
        printf 'MYSQLPassword    %s\n' "$password" >>"$db_conf.new"
    )
    mv -f "$db_conf.new" "$db_conf"

    # Debian's wrapper turns each file in conf/ into an option. Logins come
    # only from MariaDB: PAM and system accounts are switched off.
    local conf=/etc/pure-ftpd/conf option value
    while read -r option value; do
        printf '%s\n' "$value" >"$conf/$option"
    done <<OPTIONS
MySQLConfigFile $db_conf
PAMAuthentication no
UnixAuthentication no
NoAnonymous yes
MinUID 1000
ChrootEveryone yes
TLS 2
TLSCipherSuite HIGH
PassivePortRange $FTP_PASSIVE_PORTS
DontResolve yes
DisplayDotFiles yes
Umask 133 022
MaxClientsNumber 50
MaxClientsPerIP 8
MaxIdleTime 15
LimitRecursion 10000 8
CustomerProof yes
OPTIONS

    # Behind NAT, passive connections must be sent to the public address.
    if [[ -n "${public_ip:-}" && "$public_ip" != "${server_ip:-}" ]]; then
        printf '%s\n' "$public_ip" >"$conf/ForcePassiveIP"
    else
        rm -f "$conf/ForcePassiveIP"
    fi

    # The wrapper only uses the backends linked in auth/.
    find /etc/pure-ftpd/auth -mindepth 1 -maxdepth 1 -type l -delete
    ln -s ../conf/MySQLConfigFile /etc/pure-ftpd/auth/30mysql

    # The hostname certificate, as the panel uses it (self-signed until Let's
    # Encrypt works); the renewal hook keeps it current.
    mkdir -p "$(dirname "$FTP_CERTIFICATE")"
    (
        umask 077
        cat "$CONFIG_DIR/ssl/panel.key" "$CONFIG_DIR/ssl/panel.crt" >"$FTP_CERTIFICATE.new"
    )
    mv -f "$FTP_CERTIFICATE.new" "$FTP_CERTIFICATE"

    quietly systemctl enable pure-ftpd-mysql
    systemctl restart pure-ftpd-mysql
    info "FTP active on port 21: TLS required, passive ${FTP_PASSIVE_PORTS/ /-}, logins created by customers in the panel"
}

# SFTP for hosting accounts, as their own Linux user with the password they
# set in the panel. sshd gives the members of empirehost-sftp SFTP only, and those
# of empirehost-ssh a shell in their jail; nothing changes for root or other users
# of the server. If sshd refuses the configuration, it is removed again, so
# SSH always keeps working.
configure_sftp() {
    step "Configuring SFTP for hosting accounts"

    local group
    for group in "$SFTP_GROUP" "$SSH_GROUP"; do
        if ! getent group "$group" >/dev/null; then
            quietly groupadd --system "$group"
        fi
    done

    # Accounts created before SFTP join the group too (the panel's accounts
    # carry "empirehost" as their GECOS comment).
    local name
    while read -r name; do
        if ! id -nG "$name" | tr ' ' '\n' | grep -qx "$SFTP_GROUP"; then
            quietly gpasswd --add "$name" "$SFTP_GROUP"
        fi
    done < <(getent passwd | awk -F: '$3 >= 1000 && $5 ~ /^empirehost(,|$)/ {print $1}')

    render "$release_dir/config/sshd-sftp.conf" "$SFTP_SSHD_CONF"
    chmod 0644 "$SFTP_SSHD_CONF"

    # sshd -t needs the privilege separation directory, which only exists
    # once ssh.service has run (Ubuntu 24.04 starts it on the first connection).
    install -d -m 0755 /run/sshd
    if ! /usr/sbin/sshd -t >>"$INSTALL_LOG" 2>&1; then
        rm -f "$SFTP_SSHD_CONF"
        die "sshd rejected SFTP configuration; removed the file so SSH stays normal (see $INSTALL_LOG)"
    fi

    quietly systemctl try-reload-or-restart ssh.service
    info "SFTP active on port 22 for hosting accounts; SSH (jailed shell) for packages that allow it; passwords set by customers on the FTP page"
}

# Customer websites: OpenResty in front (ports 80/443, static files), Apache on
# 127.0.0.1:8080 behind it so .htaccess works (HTTPS requests reach it over
# TLS on 127.0.0.1:8444), PHP in a pool per account.
# The agent writes one OpenResty and one Apache file per domain into the
# directories created here.
# The addresses PowerDNS answers on: 127.0.0.1 and every global address of
# this server, one per line. Never the wildcard: systemd-resolved listens on
# 127.0.0.53:53 on many servers, and would keep PowerDNS from starting.
dns_listen_addresses() {
    printf '127.0.0.1\n'
    ip -o addr show scope global | awk '{split($4, a, "/"); print a[1]}'
}

# fail2ban bans IPs that repeatedly fail to sign in — over SSH, FTP, IMAP/POP3
# and SMTP — through its own nftables table (so it works whether the managed
# firewall is on or off). Bans are conservative, loopback is never banned, and
# the panel manages the ban list. Jails use the systemd journal, where these
# services log on Ubuntu.
configure_fail2ban() {
    step "Configuring fail2ban (block repeated login attempts)"

    cat >/etc/fail2ban/jail.local <<'F2B'
# Managed by empirehost setup.sh; changes are overwritten. Tune bans from the panel.
[DEFAULT]
# Never ban the server itself.
ignoreip = 127.0.0.1/8 ::1
backend = systemd
# Five failures within ten minutes earns a one-hour ban; a repeat offender's
# ban grows each time, up to a day.
findtime = 10m
maxretry = 5
bantime = 1h
bantime.increment = true
bantime.factor = 24
bantime.maxtime = 1d
# Ban through fail2ban's own nftables table, apart from the managed firewall.
banaction = nftables-multiport
banaction_allports = nftables-allports

[sshd]
enabled = true

[dovecot]
enabled = true

[postfix-sasl]
enabled = true
# Ubuntu runs smtpd under postfix@-.service, not postfix.service, so the
# stock jail would see no SASL authentication failures in the journal.
journalmatch = _SYSTEMD_UNIT=postfix@-.service

[pure-ftpd]
enabled = true
# EmpireHost runs pure-ftpd-mysql, whose journal entries carry _COMM=pure-ftpd-mysql
# and _SYSTEMD_UNIT=pure-ftpd-mysql.service, neither of which the stock jail
# matches; its syslog identifier is "pure-ftpd" either way, so match that.
journalmatch = SYSLOG_IDENTIFIER=pure-ftpd
F2B

    # The panel's own failed-login jail reads a log file, not the journal, so
    # it needs $DATA_DIR; append it with the variable expanded.
    cat >>/etc/fail2ban/jail.local <<F2B_PANEL

[empirehost-panel]
enabled = true
backend = auto
filter = empirehost-panel
logpath = $DATA_DIR/storage/logs/auth.log
# A confirmed panel brute-forcer is blocked on every port.
banaction = %(banaction_allports)s
F2B_PANEL

    # The filter that reads the panel's auth.log. The address is the last
    # field on the line, so a crafted username can never stand in for it.
    cat >/etc/fail2ban/filter.d/empirehost-panel.conf <<'F2B_FILTER'
# Managed by empirehost setup.sh; changes are overwritten.
[Definition]
failregex = ^.*Failed panel login for .* from <HOST>\s*$
datepattern = ^\[%%Y-%%m-%%d %%H:%%M:%%S\]
ignoreregex =
F2B_FILTER

    # WordPress sign-ins of every website, from the log OpenResty writes them to
    # (see configure_web): repeated failed sign-ins and XML-RPC floods are
    # blocked from the web ports. The threshold is loose on purpose, so a
    # visitor who mistypes a password, or an app that talks XML-RPC, is not
    # blocked.
    cat >>/etc/fail2ban/jail.local <<F2B_WORDPRESS

[wordpress-hard]
enabled = true
backend = auto
filter = empirehost-wordpress
logpath = $LOG_DIR/wordpress-login.log
port = http,https
maxretry = 20
findtime = 10m
F2B_WORDPRESS

    wordpress_fail2ban_filter >/etc/fail2ban/filter.d/empirehost-wordpress.conf

    # fail2ban refuses to start a jail whose log file is missing, so make sure
    # they exist before the service starts; never truncate one that is there.
    if [[ ! -e "$DATA_DIR/storage/logs/auth.log" ]]; then
        install -o "$PANEL_USER" -g "$PANEL_USER" -m 0640 /dev/null "$DATA_DIR/storage/logs/auth.log"
    fi

    if [[ ! -e "$LOG_DIR/wordpress-login.log" ]]; then
        install -o root -g adm -m 0640 /dev/null "$LOG_DIR/wordpress-login.log"
    fi

    quietly systemctl enable fail2ban
    systemctl restart fail2ban
    info "fail2ban active (SSH, FTP, IMAP/POP3, SMTP, panel login, WordPress)"
}

# Sign-ins to WordPress and its XML-RPC: every website logs these POSTs to
# one more file as well (the agent's vhost template, if=$empirehost_wordpress_login),
# which fail2ban's wordpress-hard jail reads, so it never has to go through
# all the traffic of every website. A request through Cloudflare comes from
# Cloudflare's address, not the visitor's; those are left out, so the jail
# never blocks Cloudflare (and every website behind it). OpenResty config for
# the http block, written into conf.d/empirehost-sites.conf by configure_web.
wordpress_login_map() {
    printf '\ngeo $empirehost_cloudflare {\n'
    printf '    default 0;\n'
    local range
    for range in "${CLOUDFLARE_RANGES[@]}"; do
        printf '    %s 1;\n' "$range"
    done
    printf '}\n'
    printf '\nmap "$empirehost_cloudflare:$request_method:$uri" $empirehost_wordpress_login {\n'
    printf '    default 0;\n'
    printf '    "~^0:POST:/(?:.*/)?(?:wp-login|xmlrpc)\\.php$" 1;\n'
    printf '}\n'
}

# The filter of the wordpress-hard jail, for the log OpenResty writes in its
# combined format (see configure_web). WordPress answers a failed sign-in
# with its form again (200) and a good one with a redirect, so a POST to
# wp-login.php answered with 200 failed; every POST to xmlrpc.php counts,
# since a failed XML-RPC sign-in is a 200 too.
wordpress_fail2ban_filter() {
    cat <<'F2B_FILTER'
# Managed by empirehost setup.sh; changes are overwritten.
[Definition]
failregex = ^<HOST> \S+ \S+ \[[^\]]*\] "POST /(?:[^" ]*/)?(?:wp-login|xmlrpc)\.php(?:\?[^" ]*)? HTTP/[0-9.]+" 200\s
ignoreregex =
F2B_FILTER
}

# DNS for the zones of hosting accounts. PowerDNS Authoritative serves them
# from its own database, pdns, which only PowerDNS's system user can open
# (MariaDB's unix_socket login, no password). The panel's database stays the
# source of truth: the agent writes each zone through PowerDNS's HTTP API on
# 127.0.0.1 with a key only root can read, and the panel syncs every zone
# again after this step (sync_dns_zones).
configure_dns() {
    step "Configuring DNS (PowerDNS)"

    [[ -x /usr/sbin/pdns_server ]] || die "PowerDNS not installed (pdns-server package)"

    # The bind backend came along with an early build of this step; its
    # settings (bind.conf) stop PowerDNS from starting without it.
    if dpkg-query -W -f='${Status}' pdns-backend-bind 2>/dev/null | grep -q "install ok installed"; then
        quietly apt-get -y -q -o DPkg::Lock::Timeout=300 purge pdns-backend-bind
    fi

    mariadb <<SQL
CREATE DATABASE IF NOT EXISTS \`pdns\` CHARACTER SET utf8mb4;
CREATE USER IF NOT EXISTS 'pdns'@'localhost' IDENTIFIED VIA unix_socket;
GRANT SELECT, INSERT, UPDATE, DELETE ON \`pdns\`.* TO 'pdns'@'localhost';
SQL

    # PowerDNS's own schema, on a new database only.
    if [[ -z "$(mariadb -N -e "SELECT 1 FROM information_schema.tables WHERE table_schema = 'pdns' AND table_name = 'domains'")" ]]; then
        mariadb pdns </usr/share/pdns-backend-mysql/schema/schema.mysql.sql
        info "DNS database (pdns) created"
    fi

    # The API key is made once and kept, so the agent never loses it.
    if [[ ! -s "$DNS_API_KEY_FILE" ]]; then
        (
            umask 077
            openssl rand -hex 32 >"$DNS_API_KEY_FILE"
        )
    fi
    chmod 0600 "$DNS_API_KEY_FILE"

    local addresses
    addresses="$(dns_listen_addresses | paste -sd, -)"

    (
        umask 027
        cat >"$PDNS_CONF.new" <<CONF
# Written by EmpireHost setup.sh on every run; changes made here are lost.
launch=gmysql
gmysql-socket=/run/mysqld/mysqld.sock
gmysql-user=pdns
gmysql-password=
gmysql-dbname=pdns
local-address=$addresses
local-port=53
api=yes
api-key=$(cat "$DNS_API_KEY_FILE")
webserver=yes
webserver-address=127.0.0.1
webserver-port=$DNS_API_PORT
webserver-allow-from=127.0.0.1/32
default-ttl=3600
version-string=anonymous
CONF
    )
    chown root:pdns "$PDNS_CONF.new"
    mv -f "$PDNS_CONF.new" "$PDNS_CONF"

    quietly systemctl enable pdns
    if ! systemctl restart pdns; then
        die "PowerDNS could not start; port 53 may be in use (see: journalctl -u pdns, ss -lnup 'sport = :53')"
    fi

    local attempt
    for attempt in $(seq 1 20); do
        if curl -sf -o /dev/null -H "X-API-Key: $(cat "$DNS_API_KEY_FILE")" "http://127.0.0.1:$DNS_API_PORT/api/v1/servers/localhost"; then
            info "DNS active on port 53 (${addresses//,/, }); API only on 127.0.0.1:$DNS_API_PORT"
            return
        fi
        sleep 0.5
    done

    die "PowerDNS API did not respond (see: journalctl -u pdns)"
}

# Email for the domains of hosting accounts. Postfix takes mail for the
# domains in v_mail_domains (port 25, opportunistic TLS) and hands it to
# Dovecot over LMTP, which keeps it in /home/<account>/imap/<domain>/<name>
# as the account's Linux user (so it counts towards its disk quota).
# Mailboxes send through submission (587, STARTTLS) and smtps (465), always
# signed in and only as themselves. Dovecot serves IMAP and POP3 over TLS
# only, with the hostname certificate, and checks the passwords in
# v_mail_mailboxes. Rspamd scans mail and signs it with each domain's DKIM
# key; OpenDKIM keeps signing the server's own mail. Suspended accounts
# drop out of the views, so their mail stops at once.
#
# Mail this server sends on from other domains, such as forwarded mail, goes
# out with an SRS envelope sender of the hostname (SRS0=...@<hostname>), so
# it passes SPF where it goes; bounces to those addresses come back here and
# go on to the original sender. empirehostd srs makes and checks the addresses
# with a secret key, as its own unprivileged service. The key stays across
# upgrades, so addresses already sent keep working.
configure_srs() {
    if ! id -u "$SRS_USER" >/dev/null 2>&1; then
        useradd --system --gid postfix --no-create-home --home-dir /nonexistent \
            --shell /usr/sbin/nologin "$SRS_USER"
        info "System user $SRS_USER (SRS) created"
    fi

    if [[ ! -s "$CONFIG_DIR/srs.secret" ]]; then
        (
            umask 077
            openssl rand -base64 32 >"$CONFIG_DIR/srs.secret"
        )
    fi
    chown root:root "$CONFIG_DIR/srs.secret"
    chmod 0600 "$CONFIG_DIR/srs.secret"

    install -d -m 0750 -o "$SRS_USER" -g postfix "/var/spool/postfix/${SRS_SOCKET%/*}"

    cat >/etc/systemd/system/empirehost-srs.service.new <<UNIT
# Written by EmpireHost setup.sh on every run; changes made here are lost.
[Unit]
Description=EmpireHost SRS for forwarded mail (empirehostd srs)
After=network.target
Before=postfix.service

[Service]
Type=simple
User=$SRS_USER
Group=postfix
LoadCredential=srs:$CONFIG_DIR/srs.secret
ExecStart=$INSTALL_DIR/bin/empirehostd srs --socket /var/spool/postfix/$SRS_SOCKET --domain $server_hostname --secret-file %d/srs
Restart=always
RestartSec=1
NoNewPrivileges=yes
CapabilityBoundingSet=
ProtectSystem=strict
ReadWritePaths=/var/spool/postfix/${SRS_SOCKET%/*}
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
PrivateNetwork=yes
RestrictAddressFamilies=AF_UNIX
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallFilter=~@privileged
SystemCallErrorNumber=EPERM

[Install]
WantedBy=multi-user.target
UNIT
    mv -f /etc/systemd/system/empirehost-srs.service.new /etc/systemd/system/empirehost-srs.service
    systemctl daemon-reload
    quietly systemctl enable empirehost-srs.service
    systemctl restart empirehost-srs.service

    local attempt
    for attempt in $(seq 1 20); do
        [[ -S "/var/spool/postfix/$SRS_SOCKET" ]] && break
        sleep 0.5
    done
    [[ -S "/var/spool/postfix/$SRS_SOCKET" ]] || die "SRS (empirehost-srs) is not running (see: journalctl -u empirehost-srs)"
}

configure_mailboxes() {
    step "Configuring hosting account mail (Postfix, Dovecot, Rspamd)"

    # A new password on every run; it only lives in Postfix's and Dovecot's
    # config. The views come from the panel's migrations (prepare_panel).
    local password
    password="$(openssl rand -hex 24)"

    mariadb <<SQL
CREATE USER IF NOT EXISTS '$MAIL_DB_USER'@'localhost' IDENTIFIED BY '$password';
ALTER USER '$MAIL_DB_USER'@'localhost' IDENTIFIED BY '$password';
GRANT SELECT ON \`empirehost\`.\`v_mail_domains\` TO '$MAIL_DB_USER'@'localhost';
GRANT SELECT ON \`empirehost\`.\`v_mail_mailboxes\` TO '$MAIL_DB_USER'@'localhost';
GRANT SELECT ON \`empirehost\`.\`v_mail_webmail_sessions\` TO '$MAIL_DB_USER'@'localhost';
GRANT SELECT ON \`empirehost\`.\`v_mail_forwarders\` TO '$MAIL_DB_USER'@'localhost';
GRANT SELECT ON \`empirehost\`.\`v_mail_catchalls\` TO '$MAIL_DB_USER'@'localhost';
GRANT SELECT ON \`empirehost\`.\`v_mail_local_senders\` TO '$MAIL_DB_USER'@'localhost';
GRANT SELECT ON \`empirehost\`.\`v_mail_hosted_domains\` TO '$MAIL_DB_USER'@'localhost';
SQL

    # Postfix's lookups, through proxymap (smtpd runs chrooted). Aliases
    # are looked up as forwarders, then mailboxes (an address that maps to
    # itself), then catch-alls: Postfix tries a full address in all of them
    # before "@<domain>", so a catch-all never takes an existing address.
    install -d -m 0750 -o root -g postfix "$POSTFIX_MAPS_DIR"
    local map query
    while read -r map query; do
        (
            umask 027
            cat >"$POSTFIX_MAPS_DIR/$map.cf.new" <<MAP
# Written by EmpireHost setup.sh on every run; changes made here are lost.
hosts = unix:/run/mysqld/mysqld.sock
user = $MAIL_DB_USER
password = $password
dbname = empirehost
query = $query
MAP
        )
        chgrp postfix "$POSTFIX_MAPS_DIR/$map.cf.new"
        mv -f "$POSTFIX_MAPS_DIR/$map.cf.new" "$POSTFIX_MAPS_DIR/$map.cf"
    done <<'MAPS'
mail-domains SELECT 1 FROM v_mail_domains WHERE name = '%s'
mail-mailboxes SELECT 1 FROM v_mail_mailboxes WHERE address = '%s'
mail-senders SELECT address FROM v_mail_mailboxes WHERE address = '%s'
mail-forwarders SELECT destination FROM v_mail_forwarders WHERE source = '%s'
mail-addresses SELECT address FROM v_mail_mailboxes WHERE address = '%s'
mail-catchalls SELECT destination FROM v_mail_catchalls WHERE source = '%s'
local-senders SELECT senders FROM v_mail_local_senders WHERE login = '%s'
srs-local SELECT '%s' FROM v_mail_hosted_domains WHERE name = '%d'
MAPS

    # The local sendmail checks a user's envelope sender itself (postdrop,
    # setgid postdrop), without Postfix's proxymap: it gets its own copy of
    # the lookup, readable by the postdrop group only. Other system users may
    # send as themselves only; root and postfix as anyone.
    install -d -m 0750 -o root -g postdrop /etc/postfix/empirehost-postdrop
    install -m 0640 -o root -g postdrop "$POSTFIX_MAPS_DIR/local-senders.cf" /etc/postfix/empirehost-postdrop/local-senders.cf
    rm -f "$POSTFIX_MAPS_DIR/local-senders.cf"
    printf '# Written by EmpireHost setup.sh on every run.\n/^(.+)$/ $1\n' >/etc/postfix/empirehost-postdrop/login-senders.regexp
    chown root:postdrop /etc/postfix/empirehost-postdrop/login-senders.regexp
    chmod 0640 /etc/postfix/empirehost-postdrop/login-senders.regexp

    # Running before Postfix asks it (below).
    configure_srs

    # SNI for mail.<domain>: empirehostd (mail.sni_apply) keeps copies of the
    # certificates in $CONFIG_DIR/ssl/mail and builds this table from them
    # with postmap -F, which puts the keys into the table, so it is root's
    # only (Postfix opens it before dropping privileges). Started empty.
    install -d -m 0700 -o root -g root "$CONFIG_DIR/ssl/mail"
    if [[ ! -f "$POSTFIX_MAPS_DIR/sni" ]]; then
        printf '# Written by empirehostd (mail.sni_apply); changes are overwritten.\n' >"$POSTFIX_MAPS_DIR/sni"
    fi
    chmod 0600 "$POSTFIX_MAPS_DIR/sni"
    if [[ ! -f "$POSTFIX_MAPS_DIR/sni.db" ]]; then
        (
            umask 077
            postmap -F "hash:$POSTFIX_MAPS_DIR/sni"
        )
    fi
    chmod 0600 "$POSTFIX_MAPS_DIR/sni.db"

    # SRS: an envelope sender of a domain hosted here stays (srs-local maps
    # it to itself); any other gets an SRS address. Envelope recipients that
    # are SRS addresses of this server are turned back. Headers stay as
    # they are, so the original sender's DKIM signature still holds.
    quietly postconf -e \
        "inet_interfaces = all" \
        "sender_canonical_maps = proxy:mysql:$POSTFIX_MAPS_DIR/srs-local.cf, socketmap:unix:$SRS_SOCKET:forward" \
        "sender_canonical_classes = envelope_sender" \
        "recipient_canonical_maps = socketmap:unix:$SRS_SOCKET:reverse" \
        "recipient_canonical_classes = envelope_recipient" \
        "tls_server_sni_maps = hash:$POSTFIX_MAPS_DIR/sni" \
        "virtual_mailbox_domains = proxy:mysql:$POSTFIX_MAPS_DIR/mail-domains.cf" \
        "virtual_mailbox_maps = proxy:mysql:$POSTFIX_MAPS_DIR/mail-mailboxes.cf" \
        "virtual_alias_maps = proxy:mysql:$POSTFIX_MAPS_DIR/mail-forwarders.cf, proxy:mysql:$POSTFIX_MAPS_DIR/mail-addresses.cf, proxy:mysql:$POSTFIX_MAPS_DIR/mail-catchalls.cf" \
        "virtual_alias_domains =" \
        "virtual_transport = lmtp:unix:private/dovecot-lmtp" \
        "smtpd_sender_login_maps = inline:{ { empirehost@$server_hostname = empirehost@$server_hostname } }, proxy:mysql:$POSTFIX_MAPS_DIR/mail-senders.cf" \
        "local_login_sender_maps = inline:{ { root = * }, { postfix = * } }, mysql:/etc/postfix/empirehost-postdrop/local-senders.cf, regexp:/etc/postfix/empirehost-postdrop/login-senders.regexp" \
        "smtpd_sasl_type = dovecot" \
        "smtpd_sasl_path = private/auth" \
        "smtpd_sasl_auth_enable = no" \
        "smtpd_tls_cert_file = $CONFIG_DIR/ssl/panel.crt" \
        "smtpd_tls_key_file = $CONFIG_DIR/ssl/panel.key" \
        "smtpd_tls_security_level = may" \
        "smtpd_tls_mandatory_protocols = >=TLSv1.2" \
        "smtpd_tls_protocols = >=TLSv1.2" \
        "smtpd_helo_required = yes" \
        "smtpd_relay_restrictions = permit_sasl_authenticated, reject_unauth_destination" \
        "local_header_rewrite_clients = permit_inet_interfaces, permit_sasl_authenticated" \
        "smtpd_milters = unix:rspamd/milter.sock, local:opendkim/opendkim.sock" \
        "non_smtpd_milters = \$smtpd_milters" \
        "milter_protocol = 6" \
        "milter_default_action = accept" \
        "message_size_limit = 52428800" \
        "mailbox_size_limit = 0"

    # Mailboxes send on 587 (STARTTLS) and 465 (TLS), signed in, as
    # themselves only. Signed-in senders count as local for header
    # rewriting, so a message without Message-ID or Date gets them.
    local service
    for service in submission smtps; do
        quietly postconf -M "$service/inet=$service inet n - y - - smtpd"
        quietly postconf -P \
            "$service/inet/syslog_name=postfix/$service" \
            "$service/inet/smtpd_sasl_auth_enable=yes" \
            "$service/inet/smtpd_tls_auth_only=yes" \
            "$service/inet/smtpd_client_restrictions=permit_sasl_authenticated,reject" \
            "$service/inet/smtpd_sender_restrictions=reject_sender_login_mismatch" \
            "$service/inet/smtpd_relay_restrictions=permit_sasl_authenticated,reject" \
            "$service/inet/milter_macro_daemon_name=ORIGINATING"
    done
    quietly postconf -P "submission/inet/smtpd_tls_security_level=encrypt" "smtps/inet/smtpd_tls_wrappermode=yes"

    # Tell the milters where mail came in: port 25 (INBOUND, never signed,
    # whether from the internet or a local process that did not sign in) or
    # the local sendmail (LOCAL, senders limited per user above).
    quietly postconf -P "smtp/inet/milter_macro_daemon_name=INBOUND" "cleanup/unix/milter_macro_daemon_name=LOCAL"

    (
        umask 027
        cat >/etc/dovecot/empirehost-sql.conf.ext.new <<SQLCONF
# Written by EmpireHost setup.sh on every run; changes made here are lost.
driver = mysql
connect = host=/run/mysqld/mysqld.sock dbname=empirehost user=$MAIL_DB_USER password=$password
default_pass_scheme = SHA512-CRYPT
password_query = SELECT address AS user, password FROM v_mail_mailboxes WHERE address = '%u' AND can_login = 1
user_query = SELECT home, uid, gid, quota_rule, sieve_before FROM v_mail_mailboxes WHERE address = '%u'
iterate_query = SELECT address AS user FROM v_mail_mailboxes
SQLCONF
    )
    chgrp dovecot /etc/dovecot/empirehost-sql.conf.ext.new
    mv -f /etc/dovecot/empirehost-sql.conf.ext.new /etc/dovecot/empirehost-sql.conf.ext

    # Webmail sessions the panel opened: Roundcube signs in with the
    # session's token as the password. Only from this server, where
    # Roundcube runs; %w is the password as typed, compared by its SHA-256.
    (
        umask 027
        cat >/etc/dovecot/empirehost-webmail-sql.conf.ext.new <<SQLCONF
# Written by EmpireHost setup.sh on every run; changes made here are lost.
driver = mysql
connect = host=/run/mysqld/mysqld.sock dbname=empirehost user=$MAIL_DB_USER password=$password
password_query = SELECT address AS user, NULL AS password, 'Y' AS nopassword, '127.0.0.1,::1' AS allow_nets FROM v_mail_webmail_sessions WHERE address = '%u' AND token_hash = SHA2('%w', 256) LIMIT 1
SQLCONF
    )
    chgrp dovecot /etc/dovecot/empirehost-webmail-sql.conf.ext.new
    mv -f /etc/dovecot/empirehost-webmail-sql.conf.ext.new /etc/dovecot/empirehost-webmail-sql.conf.ext

    # The panel's own login for sending (configure_mail), from this server
    # only. The password stays in the panel's .env; Dovecot gets its hash,
    # made through stdin so it never shows up on a command line.
    local panel_login panel_password panel_hash=""
    panel_login="$(env_value MAIL_USERNAME)"
    panel_password="$(env_value MAIL_PASSWORD)"
    if [[ "$panel_login" == "empirehost@$server_hostname" && -n "$panel_password" ]]; then
        panel_hash="$(printf '%s' "$panel_password" | openssl passwd -6 -stdin)"
    fi
    (
        umask 027
        printf '# Written by EmpireHost setup.sh on every run; changes made here are lost.\n' >/etc/dovecot/empirehost-system.passwd.new
        if [[ -n "$panel_hash" ]]; then
            printf '%s:{SHA512-CRYPT}%s::::::allow_nets=127.0.0.1,::1\n' "$panel_login" "$panel_hash" >>/etc/dovecot/empirehost-system.passwd.new
        fi
    )
    chgrp dovecot /etc/dovecot/empirehost-system.passwd.new
    mv -f /etc/dovecot/empirehost-system.passwd.new /etc/dovecot/empirehost-system.passwd

    # The whole Dovecot configuration, without Debian's conf.d: system users
    # never sign in to IMAP, only the panel's mailboxes do.
    cat >/etc/dovecot/dovecot.conf <<CONF
# Written by EmpireHost setup.sh on every run; changes made here are lost.
protocols = imap pop3 lmtp
listen = *
ssl = required
ssl_cert = <$CONFIG_DIR/ssl/panel.crt
ssl_key = <$CONFIG_DIR/ssl/panel.key
ssl_min_protocol = TLSv1.2
disable_plaintext_auth = yes
auth_mechanisms = plain login
auth_username_format = %Lu
first_valid_uid = 1000
mail_location = maildir:~/Maildir
# zlib reads mail another panel stored compressed (DirectAdmin does by
# default, cPanel can), brought here by an import; mail is saved here as it
# comes, uncompressed.
mail_plugins = \$mail_plugins quota zlib

# A webmail session's token first (cheap, and Roundcube signs in on every
# request), then the mailbox's own password.
passdb {
  driver = sql
  args = /etc/dovecot/empirehost-webmail-sql.conf.ext
}

passdb {
  driver = sql
  args = /etc/dovecot/empirehost-sql.conf.ext
}

# The panel's login for sending its own mail, from this server only.
passdb {
  driver = passwd-file
  args = /etc/dovecot/empirehost-system.passwd
}

userdb {
  driver = sql
  args = /etc/dovecot/empirehost-sql.conf.ext
}

namespace inbox {
  inbox = yes
  separator = /
  mailbox Drafts {
    special_use = \\Drafts
    auto = subscribe
  }
  mailbox Sent {
    special_use = \\Sent
    auto = subscribe
  }
  mailbox Junk {
    special_use = \\Junk
    auto = subscribe
  }
  mailbox Trash {
    special_use = \\Trash
    auto = subscribe
  }
}

service lmtp {
  unix_listener /var/spool/postfix/private/dovecot-lmtp {
    mode = 0600
    user = postfix
    group = postfix
  }
}

service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0660
    user = postfix
    group = postfix
  }
}

protocol imap {
  mail_plugins = \$mail_plugins imap_quota
}

protocol lmtp {
  postmaster_address = postmaster@$server_hostname
  mail_plugins = \$mail_plugins sieve
}

# Sieve on delivery: the server's spam script first (spam into Junk), then
# the mailbox's own (filters and automatic reply from the panel, written by
# the agent as the account). A mailbox with its own spam filter gets an
# empty script before instead (userdb field sieve_before), and its own
# script handles spam first. Forwarded copies and automatic replies go out from
# the mailbox's address: the local sendmail takes no empty sender from
# hosting accounts, since such mail would escape their daily send limit.
plugin {
  quota = maildir:User quota
  sieve = file:~/empirehost.sieve
  sieve_before = /etc/dovecot/sieve/empirehost-spam.sieve
  sieve_redirect_envelope_from = recipient
  sieve_vacation_send_from_recipient = yes
  sieve_max_redirects = 10
}

# mail.<domain> of the accounts' domains with its own certificate (SNI),
# written by empirehostd (mail.sni_apply) from copies in $CONFIG_DIR/ssl/mail.
!include_try /etc/dovecot/empirehost-sni.conf
CONF
    if [[ ! -f /etc/dovecot/empirehost-sni.conf ]]; then
        printf '# Written by empirehostd (mail.sni_apply); changes are overwritten.\n' >/etc/dovecot/empirehost-sni.conf
    fi

    install -d -m 0755 /etc/dovecot/sieve
    cat >/etc/dovecot/sieve/empirehost-spam.sieve <<'SIEVE'
# Written by EmpireHost setup.sh on every run; changes made here are lost.
# Rspamd marks mail it would add a spam header to with "X-Spam: Yes".
require ["fileinto", "mailbox"];

if header :is "X-Spam" "Yes" {
    fileinto :create "Junk";
    stop;
}
SIEVE
    quietly sievec /etc/dovecot/sieve/empirehost-spam.sieve || die "spam Sieve script rejected (see: sievec /etc/dovecot/sieve/empirehost-spam.sieve)"
    # Run before the script of a mailbox with its own spam filter: nothing.
    printf '# Written by EmpireHost setup.sh on every run: the mailbox handles its own spam.\n' >/etc/dovecot/sieve/empirehost-none.sieve
    quietly sievec /etc/dovecot/sieve/empirehost-none.sieve || die "empty Sieve script rejected (see: sievec /etc/dovecot/sieve/empirehost-none.sieve)"

    # Rspamd: DKIM keys of the accounts' domains (written by the agent), no
    # greylisting (it delays first mail by minutes), Redis on localhost.
    install -d -m 0750 -o _rspamd -g _rspamd "$RSPAMD_DKIM_DIR"
    install -d -m 0755 "$RSPAMD_MAP_DIR"
    [[ -f "$RSPAMD_MAP_DIR/dkim_selectors.map" ]] || install -m 0644 /dev/null "$RSPAMD_MAP_DIR/dkim_selectors.map"

    cat >/etc/rspamd/local.d/dkim_signing.conf <<CONF
# Written by EmpireHost setup.sh on every run; changes made here are lost.
path = "$RSPAMD_DKIM_DIR/\$domain.\$selector.key";
selector_map = "$RSPAMD_MAP_DIR/dkim_selectors.map";
allow_username_mismatch = false;
try_fallback = false;
use_esld = false;
CONF
    printf '# Written by EmpireHost setup.sh on every run.\nenabled = false;\n' >/etc/rspamd/local.d/greylist.conf
    # Rspamd reads changed map files (send limits, DKIM selectors) within
    # 30 seconds instead of its default 5 minutes.
    printf '# Written by EmpireHost setup.sh on every run.\nmap_watch_interval = 30s;\n' >/etc/rspamd/local.d/options.inc

    # Mail that came in on port 25 (Postfix tags it INBOUND; Rspamd's milter
    # passes Postfix's daemon name on as MTA-Name) is never signed:
    # senders sign in on 587/465, or use the local sendmail, whose senders
    # Postfix limits per user (LOCAL). Hosting accounts can open 127.0.0.1:25.
    cat >/etc/rspamd/local.d/settings.conf <<'CONF'
# Written by EmpireHost setup.sh on every run; changes made here are lost.
inbound_is_not_signed {
  priority = high;
  request_header = {
    "MTA-Name" = "^INBOUND$";
  }
  apply {
    symbols_disabled = ["DKIM_SIGNED", "ARC_SIGNED"];
  }
}
CONF

    # Daily send limits of hosting accounts, through Rspamd's ratelimit
    # module: ratelimit.lua names the account that sends a message and its
    # limit, from send_limits.map, which the agent writes from the panel's
    # settings (empirehost:sync-send-limits). Recipients are counted per 24 hours;
    # over the limit, the message is refused for now (451) and tried again
    # later. The limits stay as set: no growth for senders of ham.
    [[ -f "$RSPAMD_MAP_DIR/send_limits.map" ]] ||
        install -m 0640 -o root -g _rspamd /dev/null "$RSPAMD_MAP_DIR/send_limits.map"
    cat >"$RSPAMD_MAP_DIR/ratelimit.lua" <<'LUA'
-- Written by EmpireHost setup.sh on every run; changes made here are lost.
-- Custom keywords of Rspamd's ratelimit module: the daily send limits of
-- hosting accounts. send_limits.map (written by empirehostd) holds
--   account <limit>               the limit of each account
--   account:<username> <limit>    one account's own limit, when it has one
--   server <limit>                all accounts together
--   mailbox:<address> <limit>     a mailbox's own limit, for what it sends signed in
--   sender:@<domain> <username>   and sender:<username>@<hostname> <username>
-- Mail counts for the account whose login sent it on 587/465 (a mailbox,
-- by its domain) or, from the local sendmail, whose address it comes
-- from, which Postfix limits to the account's own (local_login_sender_maps).
-- Mail that came in on port 25, and mail of no account (the panel, root),
-- is not limited.
local map = rspamd_config:add_map({
  type = 'map',
  url = '/etc/rspamd/empirehost/send_limits.map',
  description = 'EmpireHost daily send limits',
})

local function account_of(task)
  local address = task:get_user()
  if not address then
    local daemon = task:get_request_header('MTA-Name')
    if not daemon or tostring(daemon) ~= 'LOCAL' then
      return nil
    end
    local from = task:get_from('smtp')
    address = from and from[1] and from[1].addr
  end
  if not address or address == '' then
    return nil
  end
  address = string.lower(address)
  local domain = address:match('@([^@]+)$')
  return map:get_key('sender:' .. address) or (domain and map:get_key('sender:@' .. domain)) or nil
end

local function bucket(limit)
  limit = tonumber(limit)
  if not limit or limit < 1 then
    return nil
  end
  return {
    burst = limit,
    rate = string.format('%d / 1d', limit),
    message = 'Daily sending limit reached; the message will be sent later',
  }
end

return {
  empirehost_account = function(task)
    local account = account_of(task)
    if not account then
      return nil
    end
    local limits = bucket(map:get_key('account:' .. account) or map:get_key('account'))
    if not limits then
      return nil
    end
    return 'empirehost_account:' .. account, limits
  end,
  empirehost_mailbox = function(task)
    local user = task:get_user()
    if not user then
      return nil
    end
    user = string.lower(user)
    local limits = bucket(map:get_key('mailbox:' .. user))
    if not limits then
      return nil
    end
    return 'empirehost_mailbox:' .. user, limits
  end,
  empirehost_server = function(task)
    if not account_of(task) then
      return nil
    end
    local limits = bucket(map:get_key('server'))
    if not limits then
      return nil
    end
    return 'empirehost_server', limits
  end,
}
LUA
    chmod 0644 "$RSPAMD_MAP_DIR/ratelimit.lua"
    cat >/etc/rspamd/local.d/ratelimit.conf <<CONF
# Written by EmpireHost setup.sh on every run; changes made here are lost.
custom_keywords = "$RSPAMD_MAP_DIR/ratelimit.lua";
ham_factor_rate = 1;
ham_factor_burst = 1;
spam_factor_rate = 1;
spam_factor_burst = 1;
CONF

    # Rspamd and Redis listen on unix sockets only, so hosting accounts can
    # reach neither (their sites and cron jobs can open 127.0.0.1): the
    # milter in Postfix's spool for the postfix group, the scanner and the
    # web interface for root (rspamc -h /run/rspamd/controller.sock), and
    # Redis for Rspamd (the redis group). The milter scans by itself.
    install -d -m 0750 -o _rspamd -g postfix /var/spool/postfix/rspamd
    install -d -m 0755 /etc/rspamd/override.d
    printf '# Written by EmpireHost setup.sh on every run.\nbind_socket = "/var/spool/postfix/rspamd/milter.sock mode=0666 owner=_rspamd";\nupstream "local" {\n  default = yes;\n  self_scan = yes;\n}\n' \
        >/etc/rspamd/override.d/worker-proxy.inc
    printf '# Written by EmpireHost setup.sh on every run.\nbind_socket = "/run/rspamd/normal.sock mode=0600 owner=_rspamd";\n' \
        >/etc/rspamd/override.d/worker-normal.inc
    printf '# Written by EmpireHost setup.sh on every run.\nbind_socket = "/run/rspamd/controller.sock mode=0600 owner=_rspamd";\n' \
        >/etc/rspamd/override.d/worker-controller.inc
    printf '# Written by EmpireHost setup.sh on every run.\nservers = "/run/redis/redis-server.sock";\n' >/etc/rspamd/local.d/redis.conf

    printf '# Written by EmpireHost setup.sh on every run: Redis is for Rspamd only.\nport 0\nunixsocket /run/redis/redis-server.sock\nunixsocketperm 770\n' \
        >/etc/redis/empirehost.conf
    chown root:redis /etc/redis/empirehost.conf
    chmod 0640 /etc/redis/empirehost.conf
    grep -qx 'include /etc/redis/empirehost.conf' /etc/redis/redis.conf ||
        printf '\n# EmpireHost: last, so its settings win.\ninclude /etc/redis/empirehost.conf\n' >>/etc/redis/redis.conf
    usermod -aG redis _rspamd
    printf '# Written by EmpireHost setup.sh on every run.\nuse = ["x-spamd-bar", "x-spam-level", "authentication-results"];\nskip_local = true;\nskip_authenticated = true;\n' \
        >/etc/rspamd/local.d/milter_headers.conf

    quietly systemctl enable redis-server rspamd dovecot
    systemctl restart redis-server
    quietly rspamadm configtest || die "Rspamd configuration rejected (see: rspamadm configtest)"
    systemctl restart rspamd
    quietly doveconf -n || die "Dovecot configuration rejected (see: doveconf -n)"
    systemctl restart dovecot
    quietly postfix check
    systemctl restart postfix
    info "Hosting account mail active: SMTP 25, submission 587/465, IMAP 993, POP3 995"
}

# Webmail at https://webmail.<domain>/ (OpenResty vhosts from empirehostd when
# mail TLS is issued): Roundcube from the release's roundcube/ folder, its own
# database and MariaDB user, and its configuration and keys in
# $WEBMAIL_CONFIG_DIR, readable by empirehost-webmail only. The panel may read
# and delete Roundcube's users, to clear what it kept of a deleted mailbox.
configure_webmail() {
    step "Configuring webmail (https://webmail.<domain>/)"

    local sso_key password
    sso_key="$(env_value WEBMAIL_SSO_KEY)"
    [[ -n "$sso_key" ]] || die "WEBMAIL_SSO_KEY missing from $ENV_FILE"

    # A new database password on every run; it only lives in db.key.
    password="$(openssl rand -hex 24)"

    mariadb <<SQL
CREATE DATABASE IF NOT EXISTS \`$WEBMAIL_DB\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$WEBMAIL_USER'@'localhost' IDENTIFIED BY '$password';
ALTER USER '$WEBMAIL_USER'@'localhost' IDENTIFIED BY '$password';
GRANT ALL PRIVILEGES ON \`$WEBMAIL_DB\`.* TO '$WEBMAIL_USER'@'localhost';
SQL

    # Written by the shell itself (printf is a builtin), so the keys never
    # show up on a command line. Roundcube encrypts the IMAP password in
    # its sessions with des.key (24 characters), which therefore stays.
    (
        umask 027
        printf '%s\n' "$password" >"$WEBMAIL_CONFIG_DIR/db.key"
        if [[ ! -s "$WEBMAIL_CONFIG_DIR/des.key" ]]; then
            openssl rand -base64 18 >"$WEBMAIL_CONFIG_DIR/des.key"
        fi
        printf '%s\n' "$sso_key" >"$WEBMAIL_CONFIG_DIR/sso.key"
    )
    render "$release_dir/config/roundcube-config.inc.php" "$WEBMAIL_CONFIG_DIR/config.inc.php"
    local file
    for file in db.key des.key sso.key config.inc.php; do
        chown "root:$WEBMAIL_USER" "$WEBMAIL_CONFIG_DIR/$file"
        chmod 0640 "$WEBMAIL_CONFIG_DIR/$file"
    done

    # Roundcube's tables: made on the first run, brought up to the
    # release's version on later ones.
    if ! (cd / && runuser -u "$WEBMAIL_USER" -- "$PHP_BIN" "$release_dir/roundcube/bin/initdb.sh" \
        --dir="$release_dir/roundcube/SQL" --update) >>"$INSTALL_LOG" 2>&1; then
        die "could not prepare webmail database (see: $INSTALL_LOG)"
    fi

    mariadb <<SQL
GRANT SELECT, DELETE ON \`$WEBMAIL_DB\`.\`users\` TO 'empirehost'@'localhost';
GRANT SELECT, DELETE ON \`$WEBMAIL_DB\`.\`users\` TO 'empirehost'@'127.0.0.1';
SQL

    install -d -m 0755 /etc/openresty/empirehost-mail
    local mail_site=/etc/openresty/sites-available/empirehost-mail.conf
    render "$release_dir/config/openresty-mail.conf" "$mail_site"
    ln -sfn "$mail_site" /etc/openresty/sites-enabled/empirehost-mail.conf

    systemctl reload "php$PHP_VERSION-fpm"
    info "Webmail ready at https://webmail.<domain>/ (from Email in the panel or password login once the domain's mail TLS is active)"
}

configure_web() {
    step "Configuring web server for customer websites (OpenResty -> Apache 127.0.0.1:8080 and 8444)"

    ensure_openresty_layout

    install -d -m 0755 -o root -g root /etc/openresty/empirehost /etc/apache2/empirehost
    install -d -m 0750 -o root -g adm "$LOG_DIR/domains"

    # 8444 takes the requests that came over HTTPS, over TLS, so Apache and
    # every .htaccess see HTTPS as the visitor does: a website's force-HTTPS
    # rule (RewriteCond %{HTTPS} off) would otherwise redirect forever.
    cat >/etc/apache2/ports.conf <<'CONF'
# Managed by empirehost setup.sh. Apache only serves OpenResty, on loopback;
# OpenResty owns ports 80 and 443.
Listen 127.0.0.1:8080
Listen 127.0.0.1:8444 https
CONF

    make_apache_backend_certificate

    render "$release_dir/config/apache-empirehost.conf" /etc/apache2/conf-available/empirehost.conf

    if [[ -e /etc/apache2/sites-enabled/000-default.conf ]]; then
        quietly a2dissite -q 000-default
    fi

    # security: loads after empirehost.conf and would undo its ServerTokens
    # and ServerSignature (empirehost.conf carries its settings instead).
    # serve-cgi-bin: with mod_cgid it maps /cgi-bin/ of every website to
    # /usr/lib/cgi-bin; a website's own cgi-bin runs through suEXEC instead.
    # other-vhosts-access-log: OpenResty already logs every request.
    # php-fpm: PHP only runs in the per-account pools, never in a shared one.
    local conf v php_confs=()
    for v in "${site_php_versions[@]}"; do
        php_confs+=("php$v-fpm")
    done

    for conf in security other-vhosts-access-log serve-cgi-bin "${php_confs[@]}"; do
        if [[ -e "/etc/apache2/conf-enabled/$conf.conf" ]]; then
            quietly a2disconf -q "$conf"
        fi
    done

    # suEXEC runs CGI scripts as the account that owns the website, and only
    # inside /home; the second line (#) refuses ~user requests. A website
    # only runs CGI when the agent turns it on in its vhost.
    install -d -m 0755 /etc/apache2/suexec
    printf '%s\n' /home '#public_html/cgi-bin' \
        '# Managed by empirehost setup.sh: suEXEC document root, and no userdir.' \
        >/etc/apache2/suexec/www-data

    # expires: sites moved from other panels often set ExpiresActive in their
    # .htaccess without <IfModule>, which is a 500 when the module is off.
    quietly a2dismod -q mpm_prefork mpm_worker
    quietly a2enmod -q mpm_event proxy_fcgi remoteip rewrite headers expires setenvif cgid suexec ssl security2
    quietly a2enconf -q empirehost

    # ModSecurity: the module (security2) loads the recommended base and the
    # OWASP CRS from its own config; this adds EmpireHost's engine-mode file last, so
    # its SecRuleEngine wins. conf-enabled loads after mods-enabled, so this
    # include comes after the CRS. Per-domain overrides live in each vhost.
    cat >/etc/apache2/conf-available/empirehost-modsec.conf <<'CONF'
# Managed by empirehost setup.sh: EmpireHost's ModSecurity engine mode, written by the
# agent (empirehostd) from Server Settings, included after the OWASP Core Rule Set.
<IfModule security2_module>
    IncludeOptional /etc/empirehost/modsec/engine.conf
</IfModule>
CONF
    quietly a2enconf -q empirehost-modsec

    {
        printf '# Managed by empirehost setup.sh: customer websites, one file per domain,\n'
        printf '# written by the agent (empirehostd).\n'
        printf 'include /etc/openresty/empirehost/*/*.conf;\n'

        # Apache over TLS for the websites' HTTPS requests. Connections stay
        # open and every website shares them: a TLS handshake per request
        # would cost most of Apache's throughput. No SNI is sent (OpenResty's
        # default), so a connection serves any website; Apache picks the
        # vhost by the Host header. They close after 4 idle seconds, before
        # Apache would (KeepAliveTimeout 5); a request that meets one Apache
        # closed while reloading goes again (proxy_next_upstream, vhosts).
        printf '\nupstream empirehost_apache_tls {\n'
        printf '    server 127.0.0.1:8444;\n'
        printf '    keepalive 32;\n'
        printf '    keepalive_timeout 4s;\n'
        printf '}\n'

        # WebSocket upgrade for accounts' Node.js apps. The per-domain vhost
        # sets Connection to $connection_upgrade, which is "upgrade" only when
        # the client asked to upgrade and "" otherwise, so a plain HTTP request
        # is not sent a dangling "Connection: upgrade" header.
        printf '\nmap $http_upgrade $connection_upgrade {\n'
        printf '    default upgrade;\n'
        printf "    ''      close;\n"
        printf '}\n'

        wordpress_login_map

        # Room for long domain names (253 characters plus "www.") and many
        # websites; with the defaults, openresty -t fails on a long name.
        if ! grep -Eqs '^[[:space:]]*server_names_hash_bucket_size' "$OPENRESTY_MAIN_CONF"; then
            printf '\nserver_names_hash_bucket_size 512;\n'
        fi
        if ! grep -Eqs '^[[:space:]]*server_names_hash_max_size' "$OPENRESTY_MAIN_CONF"; then
            printf 'server_names_hash_max_size 4096;\n'
        fi
    } >/etc/openresty/conf.d/empirehost-sites.conf

    # Host names no website uses get a 404, never a customer's site.
    local site=/etc/openresty/sites-available/empirehost-default.conf
    render "$release_dir/config/openresty-default.conf" "$site"

    if ! grep -q . /proc/net/if_inet6 2>/dev/null; then
        sed -i '/listen \[::\]/d' "$site"
    fi

    ln -sfn "$site" /etc/openresty/sites-enabled/empirehost-default.conf

    quietly apache2ctl configtest
    quietly systemctl enable apache2
    # Starts Apache on a fresh install; applies config changes on a re-run.
    quietly systemctl reload-or-restart apache2
    require_panel_listener
    retry_le_certificate_after_web
    info "Apache listens only on 127.0.0.1:8080 and 8444 (TLS), behind OpenResty"
}

# The certificate of Apache's TLS port, which only OpenResty connects to on
# loopback: self-signed, and OpenResty does not check it. Kept across re-runs.
make_apache_backend_certificate() {
    local dir=/etc/apache2/empirehost-backend
    install -d -m 0700 -o root -g root "$dir"

    if [[ -s "$dir/cert.pem" && -s "$dir/key.pem" ]]; then
        return
    fi

    quietly openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -days 36500 \
        -keyout "$dir/key.pem" -out "$dir/cert.pem" -subj "/CN=localhost" \
        -addext "subjectAltName=DNS:localhost" -addext "basicConstraints=critical,CA:FALSE"
    chmod 0600 "$dir/key.pem"
}

# Whether the mount options in $1 (comma separated) turn on user quotas, on
# ext3/ext4 or XFS.
has_user_quota_option() {
    local option options
    IFS=, read -ra options <<<"$1"

    for option in "${options[@]}"; do
        case "$option" in
            usrquota | uquota | quota | usrjquota=?*) return 0 ;;
        esac
    done

    return 1
}

# Whether user quotas are on for the filesystem mounted at $1. quotaon -p
# exits with the number of quota types that are on, so only its output
# tells "on" from a failure.
user_quota_on() {
    local line
    while IFS= read -r line; do
        if [[ "$line" == "user quota on $1 ("*") is on" ]]; then
            return 0
        fi
    done < <(LC_ALL=C quotaon -p -u "$1" 2>/dev/null || true)

    return 1
}

# Append $QUOTA_OPTIONS to the options (4th field) of the one /etc/fstab
# line mounted at $1, after saving the file as $2. Every other line stays
# byte for byte the same. Fails, with /etc/fstab unchanged, when the file
# does not verify before or after the change. Every step is checked by hand:
# callers test the result, which turns off set -e in here.
add_fstab_quota_options() {
    local target="$1" backup="$2" candidate=/etc/fstab.empirehost-new

    if ! findmnt --verify --tab-file /etc/fstab >>"$INSTALL_LOG" 2>&1; then
        warn "/etc/fstab already invalid according to findmnt --verify; left unchanged, disk quotas skipped"
        return 1
    fi

    # The candidate is a copy first, so it gets the owner and mode of
    # /etc/fstab.
    if ! cp -p /etc/fstab "$backup" || ! cp -p /etc/fstab "$candidate" ||
        ! awk -v target="$target" -v add=",$QUOTA_OPTIONS" '
        $1 !~ /^#/ && $2 == target {
            rest = $0; line = ""; field = 0
            while (rest != "") {
                match(rest, /^[ \t]*/)
                line = line substr(rest, 1, RLENGTH)
                rest = substr(rest, RLENGTH + 1)
                if (rest == "") break
                match(rest, /^[^ \t]+/)
                word = substr(rest, 1, RLENGTH)
                rest = substr(rest, RLENGTH + 1)
                if (++field == 4) word = word add
                line = line word
            }
            print line
            next
        }
        { print }
    ' /etc/fstab >"$candidate"; then
        rm -f "$candidate"
        warn "could not copy or modify /etc/fstab; left unchanged, disk quotas skipped"
        return 1
    fi

    if ! findmnt --verify --tab-file "$candidate" >>"$INSTALL_LOG" 2>&1; then
        rm -f "$candidate"
        warn "/etc/fstab with quota options failed findmnt --verify; left unchanged, disk quotas skipped"
        return 1
    fi

    if ! mv -f "$candidate" /etc/fstab; then
        rm -f "$candidate"
        warn "could not replace /etc/fstab; left unchanged, disk quotas skipped"
        return 1
    fi

    if ! findmnt --verify --tab-file /etc/fstab >>"$INSTALL_LOG" 2>&1; then
        restore_fstab "$backup"
        warn "new /etc/fstab failed findmnt --verify; restored from $backup, disk quotas skipped"
        return 1
    fi

    info "Added $QUOTA_OPTIONS for $target in /etc/fstab (backup: $backup)"
}

# Put back /etc/fstab from the backup $1. A failure is shouted about, since
# the server would boot with the changed file.
restore_fstab() {
    if ! cp -p "$1" /etc/fstab; then
        warn "could NOT restore /etc/fstab; restore manually before reboot: cp -p $1 /etc/fstab"
    fi
}

# Undo a failed attempt to turn on quotas for the filesystem mounted at $1:
# quotas off and, when /etc/fstab was changed (saved as $2), the old fstab
# back and the filesystem remounted with it. $3 says what went wrong.
undo_quota() {
    local target="$1" backup="$2" reason="$3"

    quotaoff -u "$target" >>"$INSTALL_LOG" 2>&1 || true

    if [[ -n "$backup" ]]; then
        restore_fstab "$backup"
        if ! mount -o remount "$target" >>"$INSTALL_LOG" 2>&1; then
            warn "could not remount $target with the old /etc/fstab; old options apply again after reboot"
        fi
        systemctl daemon-reload >>"$INSTALL_LOG" 2>&1 || true
        reason="$reason; /etc/fstab restored to the previous state"
    fi

    warn "$reason. Disk quotas are off: the panel still works, but account sizes are not limited (see $INSTALL_LOG)"
}

# Turn on journaled user quotas for the ext3/ext4 filesystem mounted at $1,
# whose current mount options are $2: add the options to its /etc/fstab line
# when missing, remount it, build aquota.user and turn quotas on. Anything
# that fails is undone.
enable_journaled_quota() {
    local target="$1" active_options="$2"
    local lines fstab_options backup=""

    lines="$(awk -v target="$target" '$1 !~ /^#/ && $2 == target {n++} END {print n + 0}' /etc/fstab)"
    if ((lines != 1)); then
        warn "/etc/fstab has $lines lines for $target (expected 1); disk quotas skipped, account sizes not limited"
        return
    fi

    fstab_options="$(awk -v target="$target" '$1 !~ /^#/ && $2 == target {print $4}' /etc/fstab)"
    if [[ -z "$fstab_options" ]]; then
        warn "$target line in /etc/fstab has no options field; disk quotas skipped, account sizes not limited"
        return
    fi

    if ! has_user_quota_option "$fstab_options"; then
        backup="/etc/fstab.empirehost-$(date +%Y%m%d-%H%M%S)"
        add_fstab_quota_options "$target" "$backup" || return 0
        systemctl daemon-reload >>"$INSTALL_LOG" 2>&1 || true
    fi

    # Without a source, mount takes the options of $target from /etc/fstab.
    if ! has_user_quota_option "$active_options" && ! mount -o remount "$target" >>"$INSTALL_LOG" 2>&1; then
        undo_quota "$target" "$backup" "kernel rejected quota options when remounting $target"
        return
    fi

    # quotacheck without -c keeps the limits in an aquota.user left by an
    # earlier attempt; -m scans without remounting read-only.
    if ! { [[ -s "${target%/}/aquota.user" ]] && quotacheck -um "$target" >>"$INSTALL_LOG" 2>&1; } &&
        ! quotacheck -cum "$target" >>"$INSTALL_LOG" 2>&1; then
        undo_quota "$target" "$backup" "quotacheck failed for $target"
        return
    fi

    if ! quotaon -u "$target" >>"$INSTALL_LOG" 2>&1 || ! user_quota_on "$target"; then
        undo_quota "$target" "$backup" "user quotas could not be enabled on $target (kernel missing quota_v2?)"
        return
    fi

    quota_mount="$target"
    info "Disk quotas active on $target (journaled, aquota.user); persist across reboot"
}

# Disk quotas for hosting accounts: journaled user quotas on the filesystem
# that holds /home, which the agent sets per account (account.set_quota).
# Never fails the install: where quotas cannot be turned on safely, the
# panel keeps working without them and the agent reports them as off. Only
# the /etc/fstab line of that filesystem is changed, after a backup; nothing
# is rebooted and group quotas are never used.
configure_quota() {
    step "Configuring hosting account disk quotas"

    quota_mount=""

    # Tested directly: a failing command inside $(...) would fire the ERR
    # trap even here.
    if systemd-detect-virt --container --quiet; then
        warn "this server is a container ($(systemd-detect-virt --container || true)), which cannot use disk quotas;" \
            "account sizes are not limited"
        return
    fi

    local target source fstype options
    target="$(findmnt --noheadings --output TARGET --target /home 2>/dev/null || true)"
    source="$(findmnt --noheadings --output SOURCE --target /home 2>/dev/null || true)"
    fstype="$(findmnt --noheadings --output FSTYPE --target /home 2>/dev/null || true)"
    options="$(findmnt --noheadings --output OPTIONS --target /home 2>/dev/null || true)"
    printf 'configure_quota: /home is on %s (%s, %s, %s)\n' "$target" "$source" "$fstype" "$options" >>"$INSTALL_LOG"

    if [[ -z "$target" || -z "$fstype" ]]; then
        warn "filesystem /home not found; disk quotas skipped, account sizes not limited"
        return
    fi

    if user_quota_on "$target"; then
        quota_mount="$target"
        info "Disk quotas already active on $target"
    else
        case "$fstype" in
            ext4 | ext3)
                enable_journaled_quota "$target" "$options"
                ;;
            xfs)
                if has_user_quota_option "$options"; then
                    quota_mount="$target"
                    info "XFS disk quotas already active on $target"
                else
                    warn "/home is on XFS ($target): XFS quotas can only be enabled at boot with mount option uquota" \
                        "(for root filesystem: rootflags=uquota in the kernel command line). Set that up, reboot, then run setup.sh again;" \
                        "until then account sizes are not limited"
                fi
                ;;
            *)
                warn "filesystem $fstype on $target is not supported for disk quotas; account sizes not limited"
                ;;
        esac
    fi

    # The quota package asks for a quotacheck -c of every filesystem at the
    # next boot (quota.service), which would rebuild aquota.user without the
    # limits the agent sets; the quota files are already checked.
    if [[ -n "$quota_mount" ]]; then
        rm -f /var/lib/quota/new
    fi
}

configure_logrotate() {
    render "$release_dir/config/logrotate.conf" /etc/logrotate.d/empirehost
    info "Panel log rotation configured (/etc/logrotate.d/empirehost)"
}

# The PAM line through which cron jobs of hosting accounts move into their
# account's resource slice (empirehostd cron-scope, run as root when cron opens
# the session of a job). It is optional: a job whose move fails still runs.
CRON_SCOPE_PAM_LINE="session optional pam_exec.so quiet $INSTALL_DIR/bin/empirehostd cron-scope"

# cron opens a PAM session for every job; there empirehostd moves the jobs of
# hosting accounts into empirehost-<user>.slice, so they get the account's
# resource limits and count in its CPU and memory history like its PHP.
# configure_clamav keeps ClamAV off after a fresh install: the daemon, its
# socket and the signature updater are stopped and disabled until the admin
# enables ClamAV from the panel (the agent's clamav.apply then starts them,
# fetches the signature database, and wires scanning into Rspamd). Installing
# the packages alone would run clamd, which loads a 1-2 GB database into memory.
#
# It must NOT turn ClamAV off on an upgrade: if the admin has already enabled
# it, clamd is running here, and disabling it would silently break the feature
# (Rspamd and the scan timer would keep pointing at a dead clamd). So leave a
# running clamd alone; only disable when it is not active (a fresh install,
# where block_service_starts kept the package's own start from taking effect).
configure_clamav() {
    step "Preparing ClamAV"

    if systemctl is-active --quiet clamav-daemon.service; then
        info "ClamAV is active; left running (managed from the panel)"

        return
    fi

    systemctl disable --now clamav-daemon.service clamav-daemon.socket clamav-freshclam.service >/dev/null 2>&1 || true

    info "ClamAV installed; enable from Server Settings when needed"
}

# configure_modsec sets ModSecurity up with the engine off by default, like
# ClamAV. The module and the OWASP CRS are loaded (configure_web), but the
# EmpireHost engine file forces SecRuleEngine Off until the admin turns the WAF on
# from the panel (the agent's waf.apply rewrites this file). The base config
# comes from the package's recommended file, copied once, which also sets the
# serial audit log and relevant-only auditing the per-domain logs rely on.
#
# Like configure_clamav, it must NOT reset the engine on an upgrade: the engine
# file is only written when it is missing, so an admin-chosen mode survives.
configure_modsec() {
    step "Preparing ModSecurity (WAF)"

    if [[ ! -e /etc/modsecurity/modsecurity.conf && -e /etc/modsecurity/modsecurity.conf-recommended ]]; then
        cp /etc/modsecurity/modsecurity.conf-recommended /etc/modsecurity/modsecurity.conf
    fi

    install -d -m 0755 /etc/empirehost/modsec

    if [[ ! -e /etc/empirehost/modsec/engine.conf ]]; then
        cat >/etc/empirehost/modsec/engine.conf <<'CONF'
# Written by empirehostd; changes are overwritten.
<IfModule security2_module>
    SecRuleEngine Off
</IfModule>
CONF
        info "ModSecurity installed; enable from Server Settings when needed"
    else
        info "ModSecurity already configured; keeping the selected mode"
    fi
}

# configure_postgres keeps PostgreSQL listening on localhost only and makes
# account roles authenticate with SCRAM, so a website on this server reaches
# its own databases over 127.0.0.1 with a password while nothing outside can.
# The agent (running psql as the postgres superuser over the local socket)
# creates the per-account roles and databases.
configure_postgres() {
    step "Preparing PostgreSQL (localhost only, SCRAM)"

    local conf_dir
    conf_dir="$(ls -d /etc/postgresql/*/main 2>/dev/null | sort -V | tail -1)"
    if [[ -z "$conf_dir" ]]; then
        info "PostgreSQL not clustered yet; skipped"

        return
    fi

    mkdir -p "$conf_dir/conf.d"
    cat >"$conf_dir/conf.d/empirehost.conf" <<'CONF'
# Written by setup.sh; changes are overwritten.
listen_addresses = 'localhost'
password_encryption = scram-sha-256
CONF

    local hba="$conf_dir/pg_hba.conf"
    if ! grep -q '# BEGIN EmpireHost' "$hba" 2>/dev/null; then
        cat >>"$hba" <<'HBA'

# BEGIN EmpireHost: account apps on this server connect with a password over SCRAM.
host    all             all             127.0.0.1/32            scram-sha-256
host    all             all             ::1/128                 scram-sha-256
# END EmpireHost
HBA
    fi

    quietly systemctl restart postgresql

    # Right after a restart PostgreSQL may still be starting up and refuse
    # connections, which would make the lockdown below fail silently. Wait for
    # it to accept connections first (up to ~30s).
    local pg_ready=
    local _
    for _ in $(seq 1 30); do
        if runuser -u postgres -- pg_isready -q >/dev/null 2>&1; then
            pg_ready=1
            break
        fi
        sleep 1
    done
    if [[ -z "$pg_ready" ]]; then
        warn "PostgreSQL did not accept connections after restart; maintenance database lockdown skipped"

        return
    fi

    # Account roles (NOSUPERUSER) could otherwise connect to the maintenance
    # databases and read every tenant's database and role names from the
    # catalogs there. Deny PUBLIC that connection; the postgres superuser the
    # agent uses bypasses it, and each account database already refuses PUBLIC.
    # Also drop PUBLIC's create right on template1's public schema so databases
    # cloned from it are not world-writable on PostgreSQL before 15. Idempotent.
    if ! runuser -u postgres -- psql -v ON_ERROR_STOP=1 --no-psqlrc -qtA >>"$INSTALL_LOG" 2>&1 <<'SQL'; then
REVOKE CONNECT ON DATABASE postgres FROM PUBLIC;
REVOKE CONNECT ON DATABASE template1 FROM PUBLIC;
\connect template1
REVOKE ALL ON SCHEMA public FROM PUBLIC;
SQL
        warn "could not lock down PostgreSQL maintenance databases from PUBLIC"
    fi

    info "PostgreSQL ready on 127.0.0.1:5432; create databases from the PostgreSQL page"
}

configure_cron_slices() {
    local file=/etc/pam.d/cron

    [[ -f "$file" ]] || die "$file missing (cron package not installed?)"

    if ! grep -qxF "$CRON_SCOPE_PAM_LINE" "$file"; then
        sed -i '/^# EmpireHost: cron jobs of hosting accounts/d; /empirehostd cron-scope/d' "$file"
        printf '# EmpireHost: cron jobs of hosting accounts run in their resource slice.\n%s\n' "$CRON_SCOPE_PAM_LINE" >>"$file"
    fi
    info "Hosting account cron jobs run in their resource slice ($file)"
}

# wait_for_backups_idle waits, up to a bound, for a running backup to finish, so
# restarting empirehostd and the backup worker during an upgrade does not cut a
# backup short. It is best effort: if it cannot tell (fresh install, or the
# query fails) it returns at once rather than hold the upgrade up.
wait_for_backups_idle() {
    command -v mariadb >/dev/null || return 0
    systemctl is-active --quiet mariadb 2>/dev/null || return 0

    local deadline=$((SECONDS + 300)) running told=0
    while ((SECONDS < deadline)); do
        running="$(mariadb -N empirehost -e "SELECT
            (SELECT COUNT(*) FROM server_backups WHERE status = 'running') +
            (SELECT COUNT(*) FROM backup_runs WHERE status = 'running')" 2>/dev/null)" || return 0
        [[ "${running//[[:space:]]/}" == 0 ]] && return 0

        if ((! told)); then
            info "Waiting for a running backup to finish before restarting workers..."
            told=1
        fi
        sleep 10
    done

    warn "backup still running after waiting; restarting workers anyway (that backup will retry automatically)"
}

install_services() {
    step "Installing systemd services"

    install -m 0644 "$release_dir"/systemd/*.service "$release_dir"/systemd/*.timer /etc/systemd/system/
    systemctl daemon-reload
    quietly systemctl enable empirehostd.service empirehost-queue.service empirehost-backup-queue.service empirehost-scheduler.timer
    # Don't cut a running backup short when restarting empirehostd and the workers.
    wait_for_backups_idle
    # Stop the workers before restarting the agent, so no queued task is sent to
    # empirehostd while it is restarting. During that overlap the old agent could
    # still answer and write stale config (e.g. a Node.js app's vhost pointing
    # at the old port). Bring the agent up, wait until it answers, then let the
    # workers resume against the new agent.
    quietly systemctl stop empirehost-queue.service empirehost-backup-queue.service
    systemctl restart empirehostd.service
    local agent_ready=
    local _i
    for _i in $(seq 1 30); do
        if "$INSTALL_DIR/bin/empirehost" ping >/dev/null 2>&1; then
            agent_ready=1
            break
        fi
        sleep 1
    done
    if [[ -z "$agent_ready" ]]; then
        warn "empirehostd agent did not respond after restart; queued tasks may be delayed"
    fi
    systemctl start empirehost-queue.service empirehost-backup-queue.service
    systemctl start empirehost-scheduler.timer
    info "empirehostd, queue worker, backup worker, and scheduler running"
}

# curl's HTTP code for /login (200 or 302), or 000 when nothing answered.
probe_panel_login() {
    curl -skL --connect-timeout 3 --max-time 20 --http1.1 \
        -o /dev/null -w '%{http_code}' \
        -H "Host: $server_hostname" \
        "https://127.0.0.1:$PANEL_PORT/login" 2>/dev/null || printf '000'
}

# Websites set up by an older release keep their old web server config until
# it is written again. Queue that for every website; the queue worker and the
# agent do the rest in the background.
rebuild_websites() {
    step "Refreshing customer website configuration"

    if artisan empirehost:rebuild-web >>"$INSTALL_LOG" 2>&1; then
        info "All website configuration is updating in the background (see Tasks in the panel)"
    else
        warn "website configuration could not be refreshed; run again: runuser -u $PANEL_USER -- $PHP_BIN $INSTALL_DIR/current/panel/artisan empirehost:rebuild-web"
    fi
}

# Every domain gets its DNS zone (from the template when it has none yet,
# e.g. after an upgrade from a release without DNS) and every zone is
# written to PowerDNS again. Queued like rebuild_websites.
sync_dns_zones() {
    step "Syncing DNS zones"

    if artisan empirehost:sync-dns >>"$INSTALL_LOG" 2>&1; then
        info "All DNS zones are being rewritten in the background (see Tasks in the panel)"
    else
        warn "DNS zones could not be synced; run again: runuser -u $PANEL_USER -- $PHP_BIN $INSTALL_DIR/current/panel/artisan empirehost:sync-dns"
    fi
}

# Every mailbox's Sieve script is written again, so scripts written by an
# older release follow the current rules (such as handling spam first).
# Queued like rebuild_websites.
apply_mail_rules() {
    step "Rewriting mail filters"

    if artisan empirehost:apply-mail-rules >>"$INSTALL_LOG" 2>&1; then
        info "Mail filters, autoresponders, and spam filters are being rewritten in the background (see Tasks in the panel)"
    else
        warn "mail filters could not be rewritten; run again: runuser -u $PANEL_USER -- $PHP_BIN $INSTALL_DIR/current/panel/artisan empirehost:apply-mail-rules"
    fi
}

# The mail server gets the daily send limits and which domains belong to
# which account (the scheduler keeps them current every five minutes).
# Queued like rebuild_websites.
sync_send_limits() {
    step "Applying mail send limits"

    if artisan empirehost:sync-send-limits >>"$INSTALL_LOG" 2>&1; then
        info "Mail send limits are being applied in the background (see Tasks in the panel)"
    else
        warn "mail send limits could not be applied; run again: runuser -u $PANEL_USER -- $PHP_BIN $INSTALL_DIR/current/panel/artisan empirehost:sync-send-limits"
    fi
}

# mail.<domain> of every domain that takes mail gets a certificate when it
# never had one asked (such as domains set up before mail certificates
# existed), and Dovecot and Postfix serve them all again. Queued like
# rebuild_websites; the scheduler does the same daily.
sync_mail_ssl() {
    step "Preparing SSL for mail.<domain>"

    if artisan empirehost:sync-mail-ssl >>"$INSTALL_LOG" 2>&1; then
        info "SSL for mail.<domain> is being requested and installed in the background (see Tasks in the panel)"
    else
        warn "SSL for mail.<domain> could not be prepared; run again: runuser -u $PANEL_USER -- $PHP_BIN $INSTALL_DIR/current/panel/artisan empirehost:sync-mail-ssl"
    fi
}

# Accounts created before quotas existed, or before they were turned on
# here, get the limits of their package. Queued like rebuild_websites; when
# quotas are off the agent reports that they could not be applied.
apply_quotas() {
    step "Applying hosting account disk quotas"

    if artisan empirehost:apply-quotas >>"$INSTALL_LOG" 2>&1; then
        info "Disk quotas for all accounts are being applied in the background (see Tasks in the panel)"
    else
        warn "account disk quotas could not be applied; run again: runuser -u $PANEL_USER -- $PHP_BIN $INSTALL_DIR/current/panel/artisan empirehost:apply-quotas"
    fi
}

verify_install() {
    step "Verifying installation"

    local attempt
    for attempt in $(seq 1 20); do
        if [[ -S "$AGENT_SOCKET" ]]; then
            break
        fi
        sleep 0.5
    done

    [[ -S "$AGENT_SOCKET" ]] || die "empirehostd agent is not running (see: journalctl -u empirehostd)"

    # Call the agent as the panel user, exactly like the panel will.
    if ! runuser -u "$PANEL_USER" -- "$INSTALL_DIR/bin/empirehost" -socket "$AGENT_SOCKET" ping >>"$INSTALL_LOG" 2>&1; then
        die "user $PANEL_USER cannot call the agent (see: journalctl -u empirehostd)"
    fi
    info "empirehostd agent responds to calls from the panel"

    grep -qxF "$CRON_SCOPE_PAM_LINE" /etc/pam.d/cron ||
        die "hosting account cron jobs are not in their resource slice (empirehostd cron-scope line missing from /etc/pam.d/cron)"

    systemctl is-active --quiet empirehost-queue.service ||
        die "queue worker is not running (see: journalctl -u empirehost-queue)"
    systemctl is-active --quiet empirehost-backup-queue.service ||
        die "backup worker is not running (see: journalctl -u empirehost-backup-queue)"

    [[ -f "$PANEL_PORT_FILE" ]] && PANEL_PORT="$(head -n 1 "$PANEL_PORT_FILE")"

    require_panel_listener
    assert_empirehost_panel_fastcgi_ready

    local status attempt
    status=000
    for attempt in $(seq 1 30); do
        status="$(probe_panel_login)"
        [[ "$status" == 200 || "$status" == 302 ]] && break
        sleep 1
    done
    [[ "$status" == 200 || "$status" == 302 ]] ||
        die "panel login page returned HTTP $status on 127.0.0.1:$PANEL_PORT (502 usually means OpenResty workers are not empirehost-openresty or cannot reach /run/php/empirehost.sock — see: $LOG_DIR/panel-error.log, ls -la /run/php/empirehost.sock, ps aux | grep 'worker process', journalctl -u openresty php$PHP_VERSION-fpm)"
    info "Panel login page is reachable"

    local v
    for v in "${site_php_versions[@]}"; do
        "/usr/sbin/php-fpm$v" -v >>"$INSTALL_LOG" 2>&1 || die "PHP-FPM $v could not run (see: /usr/sbin/php-fpm$v -v)"
    done
    info "Website PHP: ${site_php_versions[*]}"

    systemctl is-active --quiet apache2 || die "Apache is not running (see: journalctl -u apache2)"
    local apache_listen
    apache_listen="$(ss -ltnpH | awk '/"apache2"/ {print $4}' | sort -u | paste -sd ' ' -)"
    [[ "$apache_listen" == "127.0.0.1:8080 127.0.0.1:8444" ]] ||
        die "Apache must listen only on 127.0.0.1:8080 and 127.0.0.1:8444, currently: ${apache_listen:-not listening on any port}"
    info "Apache is active and listens only on 127.0.0.1:8080 and 8444 (TLS)"

    # openresty -t does not bind ports, so a reload that could not take port 443
    # would only show up here.
    local port listeners
    for port in 80 443; do
        listeners="$(ss -ltnpH "sport = :$port")"
        [[ -n "$listeners" ]] ||
            die "OpenResty is not listening on port $port (see: journalctl -u openresty and ss -ltnp)"
    done
    info "OpenResty is listening on ports 80 and 443"

    systemctl is-active --quiet postfix || die "Postfix is not running (see: journalctl -u postfix)"
    # Postfix takes mail from the internet for the accounts' domains, so it
    # must refuse to pass mail on to any other domain for anyone who has
    # not signed in: asked through the server's own public address (outside
    # mynetworks), it has to refuse a foreign recipient.
    if [[ -n "${server_ip:-}" ]] && ! python3 - "$server_ip" >>"$INSTALL_LOG" 2>&1 <<'PYTHON'
import smtplib, sys
smtp = smtplib.SMTP(sys.argv[1], 25, timeout=20)
smtp.ehlo("relay-check.invalid")
smtp.mail("check@example.org")
code, _ = smtp.rcpt("check@example.net")
smtp.quit()
sys.exit(0 if code >= 500 else 1)
PYTHON
    then
        die "Postfix relays mail to other domains without login (open relay); the server could be used for spam"
    fi
    # The same from 127.0.0.1, which hosting accounts can open: mail they
    # send goes through the local sendmail (sender checked, counted against
    # the daily limit, DKIM-signed) or a signed-in 587, never an unsigned
    # relay on port 25 under any sender.
    if ! runuser -u nobody -- python3 - >>"$INSTALL_LOG" 2>&1 <<'PYTHON'
import smtplib, sys
smtp = smtplib.SMTP("127.0.0.1", 25, timeout=20)
smtp.ehlo("relay-check.invalid")
smtp.mail("check@example.org")
code, _ = smtp.rcpt("check@example.net")
smtp.quit()
sys.exit(0 if code >= 500 else 1)
PYTHON
    then
        die "Postfix relays mail to other domains from 127.0.0.1 without login; hosting accounts could send spam without send limits"
    fi
    info "Postfix is active and refuses to relay without login"

    # Hosting accounts can open 127.0.0.1, so the mail services that sign,
    # scan or keep data must not listen there.
    local open_ports
    open_ports="$(ss -Hltn '( sport = :6379 or sport = :8891 or sport = :11332 or sport = :11333 or sport = :11334 or sport = :11335 )' | awk '{print $4}' | tr '\n' ' ')"
    [[ -z "${open_ports// /}" ]] ||
        die "Redis, OpenDKIM, or Rspamd still listen on TCP ($open_ports); hosting accounts could reach them"
    info "Redis, OpenDKIM, and Rspamd are socket-only with restricted permissions"

    # The panel signs in to send its mail, and nobody may send through the
    # local sendmail as someone else.
    if [[ "$(env_value MAIL_HOST)" == 127.0.0.1 && "$(env_value MAIL_PORT)" == 587 ]]; then
        MAIL_USERNAME="$(env_value MAIL_USERNAME)" MAIL_PASSWORD="$(env_value MAIL_PASSWORD)" \
            python3 - >>"$INSTALL_LOG" 2>&1 <<'PYTHON' ||
import os, smtplib, ssl
context = ssl.create_default_context()
context.check_hostname = False
context.verify_mode = ssl.CERT_NONE
smtp = smtplib.SMTP("127.0.0.1", 587, timeout=20)
smtp.starttls(context=context)
smtp.login(os.environ["MAIL_USERNAME"], os.environ["MAIL_PASSWORD"])
smtp.quit()
PYTHON
            die "panel could not log in to Postfix on port 587 to send mail (see: $INSTALL_LOG)"
        info "Panel sends mail with authentication (port 587)"
    fi
    if printf 'Subject: EmpireHost sender check\n\nThis should have been refused.\n' |
        runuser -u nobody -- /usr/sbin/sendmail -f check@example.org root >>"$INSTALL_LOG" 2>&1; then
        die "local sendmail accepts arbitrary envelope senders from regular users (see: postconf local_login_sender_maps)"
    fi
    info "Local sendmail only accepts envelope senders owned by that user"

    systemctl is-active --quiet opendkim || die "OpenDKIM is not running (see: journalctl -u opendkim)"
    info "OpenDKIM active"

    # Forwarded mail gets an SRS sender that comes back as the original;
    # Postfix's daemons find the socket from the spool.
    local srs_address srs_back
    srs_address="$(cd /var/spool/postfix && postmap -q check@example.org "socketmap:unix:$SRS_SOCKET:forward" 2>>"$INSTALL_LOG" || true)"
    srs_back="$(cd /var/spool/postfix && postmap -q "$srs_address" "socketmap:unix:$SRS_SOCKET:reverse" 2>>"$INSTALL_LOG" || true)"
    [[ "$srs_address" == SRS0=*"@$server_hostname" && "$srs_back" == check@example.org ]] ||
        die "SRS for forwarded mail is not working (see: journalctl -u empirehost-srs)"
    info "Forwarded mail is sent with SRS address $server_hostname"

    # Quotas are optional, so losing them only warns.
    if [[ -n "$quota_mount" ]]; then
        if user_quota_on "$quota_mount"; then
            info "Disk quotas active on $quota_mount"
        else
            warn "disk quotas on $quota_mount are no longer active (see: quotaon -p -u $quota_mount); run setup.sh again"
        fi
    fi

    # With a real certificate, check it the way a browser would: by name, with
    # full chain verification (no -k).
    if [[ "$ssl_status" == letsencrypt ]]; then
        status="$(curl -s -o /dev/null -w '%{http_code}' --resolve "$server_hostname:$PANEL_PORT:127.0.0.1" \
            "https://$server_hostname:$PANEL_PORT/login" || true)"
        [[ "$status" == 200 ]] ||
            die "panel could not be opened with the Let's Encrypt certificate (HTTP $status)"
        info "https://$server_hostname:$PANEL_PORT opens with a valid certificate"
    fi

    # SFTP only applies to hosting accounts: root keeps its own settings.
    local sshd_root
    sshd_root="$(/usr/sbin/sshd -T -C "user=root,host=localhost,addr=127.0.0.1" 2>/dev/null | grep '^forcecommand ' || true)"
    [[ "$sshd_root" == "forcecommand none" ]] ||
        die "SSH configuration for root changed ($sshd_root); check $SFTP_SSHD_CONF"
    info "SFTP for hosting accounts is active; SSH for root is unchanged"

    # FTP must switch to TLS with the hostname certificate, and refuse a
    # login sent before that. fd 4: fd 3 is the terminal.
    systemctl is-active --quiet pure-ftpd-mysql || die "Pure-FTPd is not running (see: journalctl -u pure-ftpd-mysql)"
    systemctl is-active --quiet pdns || die "PowerDNS is not running (see: journalctl -u pdns)"
    local unit
    for unit in dovecot rspamd redis-server; do
        systemctl is-active --quiet "$unit" || die "$unit is not running (see: journalctl -u $unit)"
    done
    # Read whole, not piped into grep -q (SIGPIPE with pipefail).
    local ftp_tls
    ftp_tls="$(timeout 15 openssl s_client -connect 127.0.0.1:21 -starttls ftp -servername "$server_hostname" \
        </dev/null 2>/dev/null || true)"
    if ! grep -q "BEGIN CERTIFICATE" <<<"$ftp_tls"; then
        die "FTP on port 21 could not switch to TLS (see: journalctl -u pure-ftpd-mysql)"
    fi
    local reply
    reply="$(
        (
            exec 4<>/dev/tcp/127.0.0.1/21
            while read -r -t 5 line <&4 && [[ "$line" != "220 "* ]]; do :; done
            printf 'USER empirehost-check\r\n' >&4
            read -r -t 5 line <&4 && printf '%s' "$line"
        ) 2>/dev/null || true
    )"
    # Pure-FTPd answers 421 and hangs up; 530 would refuse the login too.
    [[ "$reply" == 421* || "$reply" == 530* ]] || die "FTP accepted login without TLS (reply: ${reply:-none})"
    info "FTP is active on port 21 and accepts logins only over TLS"

    # Without a sign-on session phpMyAdmin sends the browser to the panel.
    status="$(curl -sk -o /dev/null -w '%{http_code} %{redirect_url}' --resolve "$server_hostname:443:127.0.0.1" \
        "https://$server_hostname/phpmyadmin/" || true)"
    [[ "$status" == "302 https://$server_hostname:$PANEL_PORT/databases" ]] ||
        die "phpMyAdmin is not behaving as expected (HTTP $status; see: $LOG_DIR/phpmyadmin-error.log and $PMA_DATA_DIR/log/)"
    info "phpMyAdmin active at https://$server_hostname/phpmyadmin/"

    [[ -S "/run/php/empirehost-webmail.sock" ]] ||
        die "webmail PHP-FPM socket missing (see: journalctl -u php$PHP_VERSION-fpm)"
    info "Webmail (Roundcube) active at https://webmail.<domain>/ for each mail domain with TLS"

    printf '%s\n' "$version" >"$CONFIG_DIR/installed"

    if [[ -n "$stale_release" ]]; then
        rm -rf "$stale_release"
    fi
}

# Compare the DNS records this server needs with what public DNS has now,
# and write the full list to $DNS_REPORT so it can be looked up later.
build_dns_report() {
    local ip="${public_ip:-$server_ip}"
    local dkim_name="$DKIM_SELECTOR._domainkey.$server_hostname"
    local dmarc_name="_dmarc.$server_hostname"
    local spf_value="v=spf1 a ~all"
    local dkim_value="v=DKIM1; k=rsa; p=$dkim_public_key"
    local dmarc_value="v=DMARC1; p=none; adkim=r; aspf=r"

    local spf_ok="✘" dkim_ok="✘" dmarc_ok="✘" spf_now dkim_now dmarc_now
    spf_now="$(dns_lookup "$server_hostname" TXT | grep '^v=spf1' || true)"
    dkim_now="$(dns_lookup "$dkim_name" TXT | tr -d ' ' || true)"
    dmarc_now="$(dns_lookup "$dmarc_name" TXT | grep -i '^v=DMARC1' || true)"

    local spf_re="(^| )\+?a( |$)|ip4:${ip//./\\.}( |$)"
    if [[ -n "$spf_now" && "$spf_now" =~ $spf_re ]]; then spf_ok="✔"; fi
    if [[ -n "$dkim_public_key" && "$dkim_now" == *"p=$dkim_public_key"* ]]; then dkim_ok="✔"; fi
    if [[ -n "$dmarc_now" ]]; then dmarc_ok="✔"; fi

    dns_report_lines=(
        "[✔] A      $server_hostname -> $ip"
        "[✔] PTR    $ip -> $server_hostname   (set at VPS provider)"
        "[$spf_ok] SPF    TXT  $server_hostname"
        "           $spf_value"
        "[$dkim_ok] DKIM   TXT  $dkim_name"
        "           $dkim_value"
        "[$dmarc_ok] DMARC  TXT  $dmarc_name"
        "           $dmarc_value"
    )

    if ((skip_dns_check)); then
        dns_report_lines[0]="[?] A      $server_hostname -> $ip   (not checked: --skip-dns-check)"
        dns_report_lines[1]="[?] PTR    $ip -> $server_hostname   (not checked: --skip-dns-check)"
    fi

    {
        printf '# DNS records for %s (created by setup.sh %s)\n' "$server_hostname" "$(date -Is)"
        printf '# [✔] correct in public DNS, [✘] missing or different.\n'
        printf '# Long DKIM values: most DNS panels (including Cloudflare) accept them whole.\n\n'
        printf '%s\n' "${dns_report_lines[@]}"
    } >"$DNS_REPORT"
    chmod 0644 "$DNS_REPORT"
}

summary() {
    printf '\n%s✔ EmpireHost %s installed%s\n\n' "$green" "$version" "$reset"
    info "Panel    : https://$server_hostname:$PANEL_PORT"
    info "phpMyAdmin: customers open it from Databases (https://$server_hostname/phpmyadmin/)"
    info "Webmail  : https://webmail.<domain>/ (from Email when the domain has mail TLS)"
    info "Username : $admin_user"

    # Shown on the terminal only (file descriptor 3), never written to the log.
    # The pause lets tee print the lines above first.
    if [[ -n "$admin_password" ]]; then
        sleep 0.3
        printf '    Password : %s%s%s  (save now; shown only once)\n' \
            "$bold" "$admin_password" "$reset" >&3
    fi

    printf '\n'
    if [[ "$ssl_status" == letsencrypt ]]; then
        info "SSL      : Let's Encrypt, valid for $server_hostname (open the panel by hostname, not IP)"
    else
        info "SSL      : temporary self-signed; browsers will warn"
    fi

    if [[ -n "$quota_mount" ]]; then
        info "Quotas   : disk and inode limits per account per package (user quotas on $quota_mount)"
    else
        info "Quotas   : not active on this server; account sizes are not limited (see $INSTALL_LOG)"
    fi

    printf '\n'
    info "DNS records for panel mail (also saved in $DNS_REPORT):"

    local line missing=0
    for line in "${dns_report_lines[@]}"; do
        info "  $line"
        if [[ "$line" == "[✘]"* ]]; then
            missing=1
        fi
    done

    if ((missing)); then
        info "  Add the [✘] records in your domain DNS so panel mail is not marked as spam,"
        info "  then verify anytime by running setup.sh again."
    fi

    printf '\n'
    info "Notes:"
    info "- Ensure ports 80, 443, $PANEL_PORT, 22 (SFTP/SSH), 21, ${FTP_PASSIVE_PORTS/ /-} (FTP passive), 53 TCP & UDP (DNS), and 25, 110, 143, 465, 587, 993, 995 (mail) are open in your VPS firewall / security group."
    info "- Check agent: empirehost ping"
    info "- Forgot admin password: empirehost reset-password $admin_user (as root)"
    info "- Install log: $INSTALL_LOG"
}

main() {
    parse_args "$@"

    [[ $EUID -eq 0 ]] || die "run as root, e.g.: sudo bash setup.sh ..."

    if [[ ! -f "$INSTALL_LOG" ]]; then
        install -m 0600 /dev/null "$INSTALL_LOG"
    fi

    # Keep the real terminal on fd 3, and copy everything else to the log.
    exec 3>&1
    exec > >(tee -a "$INSTALL_LOG") 2>&1

    trap 'on_error $LINENO' ERR
    trap cleanup EXIT

    printf '\n%sEmpireHost installer%s (%s)\n' "$bold" "$reset" "$(date -Is)"

    preflight
    resolve_php_versions
    check_dns
    confirm
    apply_hostname
    create_layout
    if ((reconfigure)); then
        use_installed_release
    else
        install_packages
        install_site_php
        install_composer
        install_wp_cli
        fetch_release
    fi
    setup_database
    write_env
    configure_dkim
    configure_mail
    prepare_panel
    activate_release
    configure_acme_site
    configure_ssl
    configure_php_fpm
    configure_openresty
    configure_phpmyadmin
    configure_ftp
    configure_sftp
    configure_dns
    configure_mailboxes
    configure_webmail
    configure_modsec
    configure_web
    configure_quota
    configure_logrotate
    configure_cron_slices
    configure_fail2ban
    configure_clamav
    configure_postgres
    install_services
    verify_install
    if [[ -n "$restore_file" ]]; then
        # Makes the accounts again and writes every configuration, so the
        # steps below would only repeat it.
        restore_system
    else
        rebuild_websites
        apply_quotas
        sync_dns_zones
        sync_send_limits
        apply_mail_rules
    fi
    sync_mail_ssl
    # Last, right before the summary, so a failure in an earlier step can never
    # leave an admin whose generated password was not shown.
    create_admin
    build_dns_report
    prune_releases || warn "old releases could not be pruned; remove manually under $INSTALL_DIR/releases"
    summary
}

# Guarded so the script can be sourced (for tests) without running the installer.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
