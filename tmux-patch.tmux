#!/usr/bin/env bash
# tmux-patch
#
# Custom tmux patches and plugins:
#
#   1. Resurrect enhancements:
#      - Vim/Neovim: Auto-creates Session.vim on save so the built-in
#        @resurrect-strategy-vim 'session' works reliably.
#      - Claude Code: Saves session IDs on save and resumes them on restore
#        via `claude --resume <id>`.
#
#      - Codex (local Linux): exact rollout ID and original CODEX_HOME.
#        Requires Python 3; ambiguous/unidentified conversations are skipped.
#
#   2. Meta-aware URL opener (replaces tmux-open):
#      - Detects D/T/S/P/ME/N patterns and opens them on internalfb.com
#      - Opens URLs, file paths, or falls back to Google search
#      - Binds 'o' in copy-mode-vi to open, 'S' to search, 'c' to code search
#
#   3. Meta-aware URL search (replaces copycat C-u):
#      - Finds standard URLs + Meta asset references (D12345, T12345, etc.)
#      - Uses tmux's native regex search (no Unicode offset bugs)
#      - n/N to cycle through matches, o to open
#
#   4. Hash/hostname/IP search (replaces copycat C-h):
#      - Finds SHA hashes, IPv4 addresses, hostnames
#      - Native tmux search, no flashing
#
# Requirements:
#   - tmux-resurrect (for resurrect features)
#   - Claude Code CLI (for claude feature)
#
# Important: Do NOT add 'claude', 'codex', or 'node' to @resurrect-processes. This plugin
# handles Claude restoration via --resume to preserve conversation context.
#
# Usage:
#   run-shell /path/to/tmux-patch/tmux-patch.tmux

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# =============================================================================
# Resurrect patches
# =============================================================================

# Set hooks idempotently (no chaining — always overwrite to prevent
# duplicates from repeated tmux source-file).
tmux set-option -g @resurrect-hook-post-save-all \
    "$CURRENT_DIR/scripts/save.sh"

tmux set-option -g @resurrect-hook-post-restore-all \
    "$CURRENT_DIR/scripts/restore.sh"

# =============================================================================
# Meta-aware URL opener (replaces tmux-open)
# =============================================================================

OPEN_SCRIPT="$CURRENT_DIR/scripts/open.sh"

# 'o' in copy-mode-vi: open selected text (Meta patterns, URLs, files)
tmux bind-key -T copy-mode-vi o send-keys -X copy-pipe-and-cancel "$OPEN_SCRIPT"
tmux bind-key -T copy-mode    o send-keys -X copy-pipe-and-cancel "$OPEN_SCRIPT"

# 'S' in copy-mode-vi: Google search selected text
tmux bind-key -T copy-mode-vi S send-keys -X copy-pipe-and-cancel \
    "tr -d '\n' | sed 's/ /+/g' | xargs -I{} open 'https://www.google.com/search?q={}'"
tmux bind-key -T copy-mode    S send-keys -X copy-pipe-and-cancel \
    "tr -d '\n' | sed 's/ /+/g' | xargs -I{} open 'https://www.google.com/search?q={}'"

# =============================================================================
# Meta-aware URL/pattern search (replaces copycat C-u)
# =============================================================================

# Uses tmux's native regex search instead of copycat's awk-based positioning
# which breaks on Unicode characters (⏺, ⎿, etc. from Claude Code output).
# After first match: n = next match, N = previous match, o = open in browser
SEARCH_SCRIPT="$CURRENT_DIR/scripts/search.sh"

tmux bind-key -T prefix C-u run-shell "$SEARCH_SCRIPT"

# =============================================================================
# File path search (replaces copycat C-f)
# =============================================================================
# Native tmux search — no flashing, no double-matches, no Unicode bugs.
# Matches paths with extensions, anchored paths, and deep relative paths.
# After first match: n = next, N = previous, o = open
FILE_SEARCH_SCRIPT="$CURRENT_DIR/scripts/search_file.sh"

tmux bind-key -T prefix C-f run-shell "$FILE_SEARCH_SCRIPT"

# =============================================================================
# Hash, hostname, IP, device serial search (replaces copycat C-h)
# =============================================================================
# Matches SHA hashes (12-40 hex), IPv4, IPv6 (4+ groups), hostnames,
# and ADB/device serial numbers (10-20 uppercase alphanumeric).
# Native tmux search, no flashing, no Unicode bugs.
# After first match: n = next, N = previous, o = open
HASH_SEARCH_SCRIPT="$CURRENT_DIR/scripts/search_hash.sh"

tmux bind-key -T prefix C-h run-shell "$HASH_SEARCH_SCRIPT"

# =============================================================================
# =============================================================================
# Performance patches for tmux-resurrect
# =============================================================================

# Replace resurrect's ps.sh save strategy with a fast O(1) version.
# The default scans ALL processes per pane (~3s each on loaded systems).
RESURRECT_PS="$HOME/.tmux/plugins/tmux-resurrect/save_command_strategies/ps.sh"
FAST_PS="$CURRENT_DIR/patches/resurrect_ps_fast.sh"
if [[ -f "$FAST_PS" && -f "$RESURRECT_PS" ]]; then
    if ! cmp -s "$FAST_PS" "$RESURRECT_PS"; then
        cp "$FAST_PS" "${RESURRECT_PS}.tmp.$$" &&
            mv -f "${RESURRECT_PS}.tmp.$$" "$RESURRECT_PS"
    fi
fi

# =============================================================================
# Meta code search
# =============================================================================
# 'c' in copy-mode-vi: search selected text in Meta code search
CODESEARCH_SCRIPT="$CURRENT_DIR/scripts/codesearch.sh"

tmux bind-key -T copy-mode-vi c send-keys -X copy-pipe-and-cancel "$CODESEARCH_SCRIPT"
tmux bind-key -T copy-mode    c send-keys -X copy-pipe-and-cancel "$CODESEARCH_SCRIPT"

# Bypass trash wrappers for resurrect's temporary files on customized hosts.
if [[ -x /bin/rm.default ]]; then
    python3 - "$HOME/.tmux/plugins/tmux-resurrect/scripts" <<'PY_RM'
from pathlib import Path
import re
import sys
for path in Path(sys.argv[1]).glob('*.sh'):
    source = path.read_text()
    updated = re.sub(r'(?<![\w/])rm (?=[-"\$])', '/bin/rm.default ', source)
    if source != updated:
        path.write_text(updated)
PY_RM
fi
