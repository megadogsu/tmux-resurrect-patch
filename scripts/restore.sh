#!/usr/bin/env bash
# Restore hook for tmux-resurrect-patch.
# Called via @resurrect-hook-post-restore-all AFTER resurrect recreates panes.
#
# - Claude (local): resumes via `claude --resume <id>`
# - Hermes (local): resumes via `hermes --resume <id>`
# - SSH + Claude: reconnects SSH, then resumes Claude on remote
# - Vim: handled by tmux-resurrect natively

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$CURRENT_DIR/helpers.sh"

RESURRECT_DIR="$(get_resurrect_dir)"

# Find the versioned session file matching the save being restored.
# Falls back to the most recent non-empty versioned file, then the
# unversioned file.
_find_session_file() {
    local prefix="$1"  # "claude_sessions" or "ssh_sessions"
    local last_save
    last_save="$(readlink "$RESURRECT_DIR/last" 2>/dev/null)"
    if [[ -n "$last_save" ]]; then
        local timestamp
        last_save="${last_save##*/}"
        timestamp="${last_save#tmux_resurrect_}"
        timestamp="${timestamp%.txt}"
        echo "$RESURRECT_DIR/${prefix}_${timestamp}.txt"
        return
    fi
    echo "$RESURRECT_DIR/${prefix}.txt"
}

CLAUDE_SESSIONS_FILE="$(_find_session_file claude_sessions)"
HERMES_SESSIONS_FILE="$(_find_session_file hermes_sessions)"
CODEX_SESSIONS_FILE="$(_find_session_file codex_sessions)"
SSH_SESSIONS_FILE="$(_find_session_file ssh_sessions)"

_quote() {
    printf '%q' "$1"
}

main() {
    local count=0

    sleep 0.5

    # --- Restore local Claude sessions ---
    if [[ -f "$CLAUDE_SESSIONS_FILE" && -s "$CLAUDE_SESSIONS_FILE" ]]; then
        while IFS=$'\t' read -r pane_target session_id launch_dir session_file; do
            [[ -z "$pane_target" || "$pane_target" =~ ^# ]] && continue
            tmux has-session -t "${pane_target%%:*}" 2>/dev/null || continue

            tmux send-keys -t "$pane_target" "cd -- $(_quote "$launch_dir") && claude --resume $(_quote "$session_id")" C-m
            count=$((count + 1))
        done < "$CLAUDE_SESSIONS_FILE"
    fi

    # --- Restore local Hermes sessions ---
    if [[ -f "$HERMES_SESSIONS_FILE" && -s "$HERMES_SESSIONS_FILE" ]]; then
        while IFS=$'\t' read -r pane_target session_id launch_dir profile; do
            [[ -z "$pane_target" || "$pane_target" =~ ^# ]] && continue
            [[ -z "$session_id" ]] && continue
            tmux has-session -t "${pane_target%%:*}" 2>/dev/null || continue

            local profile_args=""
            if [[ -n "$profile" && "$profile" != "default" && "$profile" != "custom" ]]; then
                profile_args=" -p $(_quote "$profile")"
            fi
            tmux send-keys -t "$pane_target" "cd -- $(_quote "$launch_dir") && hermes --resume $(_quote "$session_id")${profile_args}" C-m
            count=$((count + 1))
        done < "$HERMES_SESSIONS_FILE"
    fi

    # --- Restore exact local Codex conversations; never type into active clients. ---
    if [[ -s "$CODEX_SESSIONS_FILE" ]] && command -v python3 >/dev/null 2>&1; then
        while IFS=$'\t' read -r pane_target session_id launch_dir codex_home session_file remote_control; do
            [[ -z "$pane_target" || "$pane_target" =~ ^# ]] && continue
            tmux has-session -t "${pane_target%%:*}" 2>/dev/null || continue
            local current_command cmd
            current_command=$(tmux display-message -p -t "$pane_target" '#{pane_current_command}')
            case "$current_command" in bash|zsh|sh|fish|dash|ksh) ;; *) continue ;; esac
            local remote_args=()
            [[ "$remote_control" == "1" ]] && remote_args=(--remote-control)
            cmd=$(python3 "$CURRENT_DIR/codex_sessions.py" "${remote_args[@]}" --command "$session_id" "$launch_dir" "$codex_home") || continue
            tmux send-keys -l -t "$pane_target" "$cmd"
            tmux send-keys -t "$pane_target" C-m
            count=$((count + 1))
        done < "$CODEX_SESSIONS_FILE"
    fi

    # --- Restore SSH sessions ---
    # Resurrect does NOT restore ssh processes (not in @resurrect-processes).
    # We send the ssh command ourselves, wait for connection, then resume Claude.
    if [[ -f "$SSH_SESSIONS_FILE" && -s "$SSH_SESSIONS_FILE" ]]; then
        # First pass: send all SSH commands
        while IFS=$'\t' read -r pane_target ssh_target remote_session_id remote_dir; do
            [[ -z "$pane_target" || "$pane_target" =~ ^# ]] && continue
            [[ -z "$ssh_target" ]] && continue
            tmux has-session -t "${pane_target%%:*}" 2>/dev/null || continue

            tmux send-keys -t "$pane_target" "ssh ${ssh_target}" C-m
        done < "$SSH_SESSIONS_FILE"

        # Wait for SSH connections to establish
        sleep 3

        # Second pass: send Claude resume commands
        while IFS=$'\t' read -r pane_target ssh_target remote_session_id remote_dir; do
            [[ -z "$pane_target" || "$pane_target" =~ ^# ]] && continue
            [[ -z "$remote_session_id" ]] && continue
            tmux has-session -t "${pane_target%%:*}" 2>/dev/null || continue

            local cmd="cd ${remote_dir} && claude --resume ${remote_session_id}"
            tmux send-keys -t "$pane_target" "$cmd" C-m
            count=$((count + 1))
        done < "$SSH_SESSIONS_FILE"
    fi

    [[ $count -gt 0 ]] && display_message "Restored $count agent session(s)"
    return 0
}

main
