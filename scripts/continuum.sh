#!/usr/bin/env bash
# Run after status-line plugins: Powerline replaces continuum's save trigger.
set -eu
script="${TMUX_PLUGIN_MANAGER_PATH:-$HOME/.tmux/plugins/}tmux-continuum/scripts/continuum_save.sh"
[[ -x "$script" ]] || exit 0
trigger="#($script)"
status=$(tmux show-option -gqv status-right)
if [[ "$status" != *"$trigger"* ]]; then
    tmux set-option -g status-right "${trigger}${status}"
fi
