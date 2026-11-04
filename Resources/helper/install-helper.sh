#!/bin/sh
# Installs the SplitVPN root helper. Run once as root (the app asks for your password).
# Usage: install-helper.sh <username> <sing-box binary> [legacy pid file]
set -eu

USER_NAME="$1"
SING_BOX_SRC="$2"
LEGACY_PID="${3:-}"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
DEST=/usr/local/libexec/splitvpn

case "$USER_NAME" in
  ''|*[!a-zA-Z0-9._-]*) echo "invalid user name" >&2; exit 2 ;;
esac

# Root-owned copies, so nothing your user account can edit ever runs as root.
install -d -o root -g wheel -m 755 "$DEST"
install -o root -g wheel -m 755 "$SING_BOX_SRC" "$DEST/sing-box"
install -o root -g wheel -m 755 "$SRC_DIR/splitvpn-ctl" "$DEST/splitvpn-ctl"
install -d -o root -g wheel -m 755 "/Library/Application Support/SplitVPN"

RULE="$(mktemp)"
echo "$USER_NAME ALL=(root) NOPASSWD: $DEST/splitvpn-ctl" > "$RULE"
visudo -cf "$RULE" >/dev/null
install -o root -g wheel -m 440 "$RULE" /etc/sudoers.d/splitvpn
rm -f "$RULE"

# Stop a tunnel started by an older version of the app.
if [ -n "$LEGACY_PID" ] && [ -f "$LEGACY_PID" ]; then
  kill "$(cat "$LEGACY_PID")" 2>/dev/null || true
  rm -f "$LEGACY_PID"
fi
