#!/bin/bash
# Installs the latest Vitals and opens it.
#   curl -fsSL https://raw.githubusercontent.com/strakovic/vitals/main/install.sh | bash
set -euo pipefail

if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != "1" ]]; then      # also right in a Terminal that runs under Rosetta
  echo "Vitals needs a Mac with Apple silicon (M1 or newer)." >&2
  exit 1
fi

URL="https://github.com/strakovic/vitals/releases/latest/download/Vitals.zip"
DEST="/Applications"
if [[ -d "$DEST/Vitals.app" && ! -w "$DEST" && ! -d "$HOME/Applications/Vitals.app" ]]; then      # a second copy next to it would not help
  echo "This account may not change Vitals in Applications. Download Vitals.dmg and drag the new one in. macOS asks for an admin password." >&2
  exit 1
fi
# Where Vitals already is, or else in Applications if you may write there.
[[ -w "$DEST" && ! ( -d "$HOME/Applications/Vitals.app" && ! -d "$DEST/Vitals.app" ) ]] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading Vitals..."
curl -fsSL "$URL" -o "$TMP/Vitals.zip"
ditto -x -k "$TMP/Vitals.zip" "$TMP"

pkill -x Vitals 2>/dev/null || true
for _ in {1..50}; do pgrep -x Vitals >/dev/null || break; sleep 0.2; done     # it saves first
pkill -9 -x Vitals 2>/dev/null || true
rm -rf "$DEST/Vitals.app"
ditto "$TMP/Vitals.app" "$DEST/Vitals.app"
[[ "$DEST" == "/Applications" ]] && rm -rf "$HOME/Applications/Vitals.app"      # a second copy would start too
# Downloaded with curl, so macOS adds no quarantine flag; clear one just in case.
xattr -dr com.apple.quarantine "$DEST/Vitals.app" 2>/dev/null || true

open "$DEST/Vitals.app"
echo "Done. Vitals is in your menu bar and opens at login (System Settings > General > Login Items)."
