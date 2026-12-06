#!/usr/bin/env python3
"""Bulk nginx -> OpenResty replacements (run once after manual review)."""
from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

REPLACEMENTS = [
    ("/etc/nginx", "/etc/openresty"),
    ("empirehost-nginx", "empirehost-openresty"),
    ("empirehost-nginx", "empirehost-openresty"),
    ("configure_nginx", "configure_openresty"),
    ("nginx-hostname.conf", "openresty-hostname.conf"),
    ("nginx-panel-app.conf", "openresty-panel-app.conf"),
    ("nginx-panel.conf", "openresty-panel.conf"),
    ("nginx-phpmyadmin.conf", "openresty-phpmyadmin.conf"),
    ("nginx-mail.conf", "openresty-mail.conf"),
    ("nginx-default.conf", "openresty-default.conf"),
    ("nginx-vhost.conf.tmpl", "openresty-vhost.conf.tmpl"),
    ("nginx-login.conf.tmpl", "openresty-login.conf.tmpl"),
    ("nginx-mail-webmail.conf.tmpl", "openresty-mail-webmail.conf.tmpl"),
    ("nginx-vhost", "openresty-vhost"),
    ("nginx-http", "openresty-http"),
    ("nginx-website", "openresty-website"),
    ("NginxDir", "OpenrestyDir"),
    ("NginxMailDir", "OpenrestyMailDir"),
    ("NginxAccountDir", "OpenrestyAccountDir"),
    ("CustomNginx", "CustomOpenresty"),
    ("nginxAccountDir", "openrestyAccountDir"),
    ("nginxVhost", "openrestyVhost"),
    ("nginxService", "openrestyService"),
    ("nginxProgram", "openrestyProgram"),
    ("nginxMailTemplate", "openrestyMailTemplate"),
    ("nginxMailTemplateFile", "openrestyMailTemplateFile"),
    ("nginxMailData", "openrestyMailData"),
    ("renderNginxMail", "renderOpenrestyMail"),
    ("/usr/sbin/nginx", "/usr/bin/openresty"),
    ("systemctl reload nginx", "systemctl reload openresty"),
    ("systemctl restart nginx", "systemctl restart openresty"),
    (
        "systemctl enable --now mariadb postgresql nginx cron",
        "systemctl enable --now mariadb postgresql openresty cron",
    ),
    ("nginx -t", "openresty -t"),
    ("nginx.service", "openresty.service"),
    ("nginx -T", "openresty -T"),
    ("journalctl -u nginx", "journalctl -u openresty"),
    ('quietly "${apt[@]}" install nginx ', 'quietly "${apt[@]}" install openresty '),
    ("for package in apache2 nginx ", "for package in apache2 openresty "),
    ('Label: "Nginx"', 'Label: "OpenResty"'),
    ('{"nginx", "Nginx"}', '{"openresty", "OpenResty"}'),
    (' unit: "nginx"', ' unit: "openresty"'),
    ('die "Nginx is not listening', 'die "OpenResty is not listening'),
    ("Nginx is listening on ports", "OpenResty is listening on ports"),
    ('echo "    Nginx=', 'echo "    OpenResty='),
    ("applyMailWebmailNginx", "applyMailWebmailOpenresty"),
    ("backupNginxMailConfigs", "backupOpenrestyMailConfigs"),
    ("restoreNginxMailConfigs", "restoreOpenrestyMailConfigs"),
    ("/var/lib/nginx", "/var/lib/openresty"),
    ("TestApplySNIWritesMailWebmailNginx", "TestApplySNIWritesMailWebmailOpenresty"),
    ("case 'nginx-vhost'", "case 'openresty-vhost'"),
    ('grep -v \'"nginx"\'', 'grep -v \'"openresty"\''),
    ('*"nginx"*', '*"openresty"*'),
    ("nginxMail", "openrestyMail"),
    ("nginxmail", "openrestymail"),
    ("nginx restarted", "openresty restarted"),
    ("nginx has no", "openresty has no"),
    ("MainPID --value nginx", "MainPID --value openresty"),
    ("for service in nginx php", "for service in openresty php"),
    ('"nginx"', '"openresty"'),
    ("'nginx'", "'openresty'"),
    ("reserved.*nginx", "reserved openresty"),
]

EXTS = {".go", ".php", ".sh", ".conf", ".tmpl", ".tsx", ".ts", ".json", ".md", ".yml", ".sql"}
SKIP_DIRS = {".git", "vendor", "node_modules", "public", "dist"}


def should_process(path: Path) -> bool:
    if any(part in SKIP_DIRS for part in path.parts):
        return False
    if path.name.startswith("nginx-") and path.suffix == ".conf" and "installer/files" in path.as_posix():
        return False
    if path.name == "migrate-openresty.py":
        return False
    if path.suffix in EXTS:
        return True
    return path.name in ("setup.sh", "build-release.sh", "AGENTS.md")


def main() -> None:
    changed = 0
    for path in ROOT.rglob("*"):
        if not path.is_file() or not should_process(path):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        orig = text
        for old, new in REPLACEMENTS:
            text = text.replace(old, new)
        if text != orig:
            path.write_text(text, encoding="utf-8", newline="\n")
            changed += 1
            print(path.relative_to(ROOT))
    print("files changed:", changed)


if __name__ == "__main__":
    main()