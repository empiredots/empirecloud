#!/usr/bin/env python3
"""Replace remaining Nginx wording with OpenResty (not OS package names/paths)."""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SKIP = {".git", "vendor", "node_modules", "public", "dist", "tools/scrub-nginx-wording.py", "tools/migrate-openresty.py"}
EXTS = {".go", ".php", ".sh", ".tsx", ".ts", ".json", ".tmpl", ".conf", ".md", ".yml", ".service"}

# Order matters: longer / specific first.
REPLACEMENTS = [
    ("TestWhatNginxRejects", "TestWhatOpenRestyRejects"),
    ("TestOpenTakesBackWhatNginxRejects", "TestOpenTakesBackWhatOpenRestyRejects"),
    ("TestSuspendAccountRollsBackWhenNginxRejectsIt", "TestSuspendAccountRollsBackWhenOpenRestyRejectsIt"),
    ("TestNginxVhostLogsWordPressSignInsForFail2ban", "TestOpenrestyVhostLogsWordPressSignInsForFail2ban"),
    ("TestRenderedNginxVhostWithHTTPS", "TestRenderedOpenrestyVhostWithHTTPS"),
    ("TestRenderedNginxVhostForcingHTTPS", "TestRenderedOpenrestyVhostForcingHTTPS"),
    ("TestRenderedNginxVhostSendsVisitorsToOneName", "TestRenderedOpenrestyVhostSendsVisitorsToOneName"),
    ("TestRenderedNginxVhostServesACMEChallenges", "TestRenderedOpenrestyVhostServesACMEChallenges"),
    ("TestRenderedNginxVhost", "TestRenderedOpenrestyVhost"),
    ('assertContains(t, "nginx vhost"', 'assertContains(t, "openresty vhost"'),
    ('assertNotContains(t, "nginx vhost"', 'assertNotContains(t, "openresty vhost"'),
    ('assertContains(t, "Nginx vhost"', 'assertContains(t, "OpenResty vhost"'),
    ("unexpected nginx vhost", "unexpected openresty vhost"),
    ("the Nginx vhost was not restored", "the OpenResty vhost was not restored"),
    ("a refused port touched Nginx", "a refused port touched OpenResty"),
    ("IPv6 appearing changes the Nginx vhost", "IPv6 appearing changes the OpenResty vhost"),
    ("nginx vhost with IPv6", "openresty vhost with IPv6"),
    ("nginx vhost on its own IPv4 address", "openresty vhost on its own IPv4 address"),
    ("nginx vhost on its own addresses", "openresty vhost on its own addresses"),
    ("nginxGroup", "edgeGroup"),
    ("nginxDir", "openrestyDir"),
    ("reload nginx:", "reload openresty:"),
    ("nginx-mail", "openresty-mail"),
    ("nginx syntax", "openresty directive syntax"),
    ("a redirect with nginx syntax", "a redirect with openresty directive syntax"),
    ("an Nginx vhost", "an OpenResty vhost"),
    ("Nginx vhost", "OpenResty vhost"),
    ("Nginx and Apache", "OpenResty and Apache"),
    ("Nginx or Apache", "OpenResty or Apache"),
    ("Nginx reverse", "OpenResty reverse"),
    ("Nginx's", "OpenResty's"),
    ("Nginx ", "OpenResty "),
    (" Nginx", " OpenResty"),
    ("by Nginx", "by OpenResty"),
    ("behind Nginx", "behind OpenResty"),
    ("custom Nginx", "custom OpenResty"),
    ("the Nginx", "the OpenResty"),
    ("reload Nginx", "reload OpenResty"),
    ("-> Nginx", "-> OpenResty"),
    ("Nginx ->", "OpenResty ->"),
    ("Nginx+", "OpenResty+"),
    ("Nginx:", "OpenResty:"),
    ("Nginx,", "OpenResty,"),
    ("Nginx.", "OpenResty."),
    ("(Nginx", "(OpenResty"),
]

# In Go tests: `nginx := env.read` -> `vhost := env.read` but keep render variable separate
VAR_PATTERNS = [
    (re.compile(r"\bnginx := env\.read"), "vhost := env.read"),
    (re.compile(r"\bnginx = env\.read"), "vhost = env.read"),
    (re.compile(r", nginx\)"), ", vhost)"),
    (re.compile(r"\bnginx,"), "vhost,"),
    (re.compile(r"\(nginx,"), "(vhost,"),
    (re.compile(r" strings\.Contains\(nginx,"), " strings.Contains(vhost,"),
    (re.compile(r" strings\.Count\(nginx,"), " strings.Count(vhost,"),
    (re.compile(r" strings\.Index\(nginx,"), " strings.Index(vhost,"),
    (re.compile(r" strings\.Cut\(nginx,"), " strings.Cut(vhost,"),
    (re.compile(r"!= nginx "), "!= vhost "),
    (re.compile(r"!= nginx\n"), "!= vhost\n"),
    (re.compile(r"\[\]byte\(nginx\)"), "[]byte(vhost)"),
    (re.compile(r"servesChallenges\(\[\]byte\(nginx\)"), "servesChallenges([]byte(vhost)"),
    (re.compile(r"\bnginx\)"), "vhost)"),
    (re.compile(r"\bnginx\n"), "vhost\n"),
    (re.compile(r", mode, nginx\)"), ", mode, vhost)"),
    (re.compile(r"tc\.mode, nginx\)"), "tc.mode, vhost)"),
]


def skip_file(path: Path) -> bool:
    if any(p in SKIP for p in path.parts):
        return True
    if path.suffix not in EXTS and path.name not in ("setup.sh", "build-release.sh"):
        return False
    return False


def scrub(text: str, path: Path) -> str:
    if "nginx.conf" in text and path.name == "setup.sh":
        pass  # still allow comment fixes elsewhere in file
    for old, new in REPLACEMENTS:
        text = text.replace(old, new)
    if path.suffix == ".go" and "_test.go" in path.name:
        for pat, repl in VAR_PATTERNS:
            text = pat.sub(repl, text)
        # render local in webserver.go
        text = text.replace("\tnginx, err := render", "\tvhost, err := render")
        text = text.replace("content: nginx}", "content: vhost}")
        text = text.replace("content: nginx,", "content: vhost,")
    if path.name == "openrestymail_test.go":
        text = text.replace("nginx := e.read", "conf := e.read")
        text = text.replace("nginx,", "conf,")
        text = text.replace("nginx)", "conf)")
        text = text.replace("t.Fatalf(\"nginx:", "t.Fatalf(\"conf:")
    if path.name == "websettings.go":
        text = text.replace("nginx := strconv.Itoa", "statuses := strconv.Itoa")
        text = text.replace("NginxStatuses: nginx", "NginxStatuses: statuses")
    if path.name == "check.go":
        text = text.replace("\tnginx, err := render", "\tvhost, err := render")
        text = text.replace("content: nginx})", "content: vhost})")
    return text


def main() -> None:
    changed = 0
    for path in ROOT.rglob("*"):
        if not path.is_file() or skip_file(path):
            continue
        if path.suffix not in EXTS and path.name not in ("setup.sh",):
            continue
        try:
            orig = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        new = scrub(orig, path)
        if new != orig:
            path.write_text(new, encoding="utf-8", newline="\n")
            changed += 1
            print(path.relative_to(ROOT))
    print("files changed:", changed)


if __name__ == "__main__":
    main()