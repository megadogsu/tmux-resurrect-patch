#!/usr/bin/env bash
# install.sh — Deploy tmux-patch to ~/.tmux/plugins/tmux-patch
#
# Copies plugin files from this canonical source into the TPM plugins
# directory, stripping the .git folder so the runtime copy is clean.

set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST_DIR="${HOME}/.tmux/plugins/tmux-patch"

echo "Installing tmux-patch..."
echo "  Source:      $SRC_DIR"
echo "  Destination: $DEST_DIR"

CONFIG="${HOME}/.tmux.conf"
LINE='run-shell ~/.tmux/plugins/tmux-patch/scripts/continuum.sh'
if ! grep -Fxq "$LINE" "$CONFIG"; then
    printf '\n# Keep continuum autosave after status-line plugins.\n%s\n' "$LINE" >> "$CONFIG"
fi

if [[ "$SRC_DIR" == "$DEST_DIR" ]]; then
    echo "Run install.sh from the source checkout, outside the plugin directory." >&2
    exit 1
fi

# Copy everything except .git
mkdir -p "$DEST_DIR"
rsync -a --delete --exclude=".git" --exclude="install.sh" --exclude="uninstall.sh" \
    "$SRC_DIR/" "$DEST_DIR/"

echo "  Installed. Reload tmux config to activate:"
echo "    tmux source-file ~/.tmux.conf"
