#!/bin/bash
# Installs (or removes) the root helper and polkit rule used by the
# io.github.matyasholba.bandwidth-limiter shell plugin. All privileged work happens in a single
# elevated step: sudo when run from a terminal, otherwise pkexec (a graphical
# password prompt from the Omarchy polkit agent).
#
#   ./install.sh            install / update
#   ./install.sh uninstall  remove limits, helper and rule
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HELPER_DIR=/usr/local/lib/omarchy-bwlimit
RULE=/etc/polkit-1/rules.d/50-omarchy-bwlimit.rules
MODULES=/etc/modules-load.d/omarchy-bwlimit.conf
USER_NAME=$(id -un)

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user; it asks for your password itself." >&2
  exit 1
fi

if [[ -t 0 ]]; then
  ELEVATE=(sudo)
else
  ELEVATE=(pkexec)
fi

if [[ ${1:-} == uninstall ]]; then
  "${ELEVATE[@]}" /bin/bash -c '
    set -e
    [[ -x "$1/bwlimit-apply" ]] && "$1/bwlimit-apply" clear || true
    rm -f "$2" "$3"
    rm -rf "$1"
  ' bwlimit-uninstall "$HELPER_DIR" "$RULE" "$MODULES"
  rm -f "${XDG_RUNTIME_DIR:-/run/user/$EUID}/omarchy-bwlimit/applied"
  echo "Bandwidth limiter helper removed."
  exit 0
fi

[[ $USER_NAME =~ ^[a-z_][a-z0-9_-]*$ ]] || { echo "Unsupported user name: $USER_NAME" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
chmod 755 "$STAGE"
install -m 755 "$DIR/system/bwlimit-apply" "$STAGE/bwlimit-apply"
sed "s/@USER@/$USER_NAME/g" "$DIR/system/50-omarchy-bwlimit.rules" > "$STAGE/rule"
printf '%s\n' ifb sch_htb sch_fq_codel act_mirred act_connmark cls_fw cls_matchall nft_socket > "$STAGE/modules"
chmod 644 "$STAGE/rule" "$STAGE/modules"

"${ELEVATE[@]}" /bin/bash -c '
  set -e
  install -d -m 755 -o root -g root "$2"
  install -m 755 -o root -g root "$1/bwlimit-apply" "$2/bwlimit-apply"
  install -m 644 -o root -g root "$1/rule" "$3"
  install -m 644 -o root -g root "$1/modules" "$4"
' bwlimit-install "$STAGE" "$HELPER_DIR" "$RULE" "$MODULES"

echo "Bandwidth limiter helper installed for $USER_NAME."
"$DIR/bin/bwlimit" apply --force >/dev/null && echo "Saved limits applied."
