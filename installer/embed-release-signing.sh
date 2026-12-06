#!/usr/bin/env bash
#
# Embed installer/release-signing.pub and installer/release-signing.fpr into
# installer/setup.sh (RELEASE_SIGNING_KEY / RELEASE_SIGNING_FPR). The private
# key stays in GitHub Actions as GPG_PRIVATE_KEY; never commit it.
#
#   gpg --armor --export YOUR_KEY_ID > installer/release-signing.pub
#   gpg --fingerprint YOUR_KEY_ID | awk -F'= ' '/Fingerprint/{print $2}' | tr -d ' ' > installer/release-signing.fpr
#   bash installer/embed-release-signing.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PUB="$ROOT/installer/release-signing.pub"
FPR="$ROOT/installer/release-signing.fpr"
SETUP="$ROOT/installer/setup.sh"

[[ -f "$PUB" ]] || { echo "Missing $PUB" >&2; exit 1; }
[[ -f "$FPR" ]] || { echo "Missing $FPR" >&2; exit 1; }

EMPIREHOST_SETUP="$SETUP" EMPIREHOST_PUB="$PUB" EMPIREHOST_FPR="$FPR" python3 <<'PY'
import os
import re
from pathlib import Path

setup = Path(os.environ["EMPIREHOST_SETUP"])
pub = Path(os.environ["EMPIREHOST_PUB"]).read_text().strip()
fpr = re.sub(r"\s+", "", Path(os.environ["EMPIREHOST_FPR"]).read_text().strip()).upper()

if "BEGIN PGP PUBLIC KEY BLOCK" not in pub:
    raise SystemExit("release-signing.pub does not look like an armored public key")
if not re.fullmatch(r"[0-9A-F]{40}", fpr):
    raise SystemExit("release-signing.fpr must be a 40-character key fingerprint (hex, no spaces)")

text = setup.read_text()
pub_escaped = pub.replace("'", "'\"'\"'")

key_pat = r"readonly RELEASE_SIGNING_KEY='(?:''|[^']|'\"'\"')*'"
fpr_pat = r"readonly RELEASE_SIGNING_FPR='[^']*'"

new_key = f"readonly RELEASE_SIGNING_KEY='{pub_escaped}'"
new_fpr = f"readonly RELEASE_SIGNING_FPR='{fpr}'"

if not re.search(key_pat, text, flags=re.DOTALL):
    raise SystemExit("Could not find RELEASE_SIGNING_KEY in setup.sh")
if not re.search(fpr_pat, text):
    raise SystemExit("Could not find RELEASE_SIGNING_FPR in setup.sh")

text = re.sub(key_pat, new_key, text, count=1, flags=re.DOTALL)
text = re.sub(fpr_pat, new_fpr, text, count=1)
setup.write_text(text)
print(f"Updated {setup} with release signing key (fingerprint {fpr})")
PY