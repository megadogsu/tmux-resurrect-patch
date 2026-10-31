#!/usr/bin/env bash
# Shared helper functions for tmux-resurrect-patch

get_resurrect_dir() {
    local dir
    dir=$(tmux show-option -gqv @resurrect-dir 2>/dev/null)
    if [[ -z "$dir" ]]; then
        # Match tmux-resurrect's own fallback logic:
        # use ~/.tmux/resurrect if it exists, otherwise XDG_DATA_HOME
        if [[ -d "$HOME/.tmux/resurrect" ]]; then
            dir="$HOME/.tmux/resurrect"
        else
            dir="${XDG_DATA_HOME:-$HOME/.local/share}/tmux/resurrect"
        fi
    fi
    dir="${dir/#\~/$HOME}"
    echo "$dir"
}

display_message() {
    tmux display-message "resurrect-patch: $1"
}

# --- Vim helpers ---

# Save vim/nvim sessions by sending :mksession! to panes running vim/nvim.
# Prints the count of vim panes processed.
save_vim_sessions() {
    local count=0

    while IFS=$'\t' read -r pane_target pane_cmd pane_dir; do
        case "$pane_cmd" in
            vim|nvim|vi)
                # Escape to normal mode, then save session file in the pane's cwd
                tmux send-keys -t "$pane_target" Escape
                tmux send-keys -t "$pane_target" ":mksession! Session.vim" C-m
                count=$((count + 1))
                ;;
        esac
    done < <(tmux list-panes -a -F \
        '#{session_name}:#{window_index}.#{pane_index}	#{pane_current_command}	#{pane_current_path}')

    echo "$count"
}

# --- Agent helpers ---

# Get all descendant PIDs of a given PID (recursive).
get_descendant_pids() {
    local pid="$1"
    local children
    children=$(pgrep -P "$pid" 2>/dev/null)
    for child in $children; do
        child="${child// /}"
        [[ -z "$child" || "$child" == "$$" ]] && continue
        echo "$child"
        get_descendant_pids "$child"
    done
}

# Extract Hermes session info from a pane's process tree.
# Requires Hermes CLI to publish $HERMES_HOME/runtime/tmux-resurrect/<pid>.tsv.
# Prints "session_id<TAB>launch_dir<TAB>profile" to stdout.
get_hermes_session_info() {
    local shell_pid="$1"
    local pane_dir="$2"

    local all_pids
    all_pids=$(get_descendant_pids "$shell_pid")

    for pid in $all_pids; do
        [[ -z "$pid" ]] && continue

        local hermes_home="$HOME/.hermes"
        if [[ -d /proc ]]; then
            local env_home
            env_home=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | \
                       sed -n 's/^HERMES_HOME=//p' | head -1)
            [[ -n "$env_home" ]] && hermes_home="$env_home"
        fi

        local marker="$hermes_home/runtime/tmux-resurrect/${pid}.tsv"
        [[ -f "$marker" ]] || continue

        local session_id launch_dir profile
        IFS=$'\t' read -r session_id launch_dir profile < "$marker"
        [[ -z "$session_id" ]] && continue
        launch_dir="${launch_dir:-$pane_dir}"
        profile="${profile:-default}"
        printf '%s\t%s\t%s\n' "$session_id" "$launch_dir" "$profile"
        return 0
    done

    return 1
}

# --- Claude helpers ---

# Given a CLAUDE_LAUNCHER_SESSION_FILE path, extract the active session ID,
# session file path, and launch directory.
# Prints "session_id<TAB>session_file_path<TAB>launch_dir" to stdout.
_extract_from_launcher_file() {
    local launcher_file="$1"
    [[ ! -f "$launcher_file" ]] && return 1
    # The last START line contains the current active session
    # Format: START<TAB>session_id<TAB>session_file_path<TAB><TAB>working_dir
    local line
    line=$(grep '^START' "$launcher_file" 2>/dev/null | tail -1)
    [[ -z "$line" ]] && return 1

    local session_id session_file_path launch_dir
    session_id=$(echo "$line" | cut -f2)
    session_file_path=$(echo "$line" | cut -f3)
    launch_dir=$(echo "$line" | cut -f5)
    [[ -z "$session_id" ]] && return 1

    printf '%s\t%s\t%s\n' "$session_id" "$session_file_path" "$launch_dir"
}

# Extract Claude session info from a pane's process tree.
# Prints "session_id<TAB>session_file_path<TAB>launch_dir" to stdout.
#
# Tries four methods in order:
#   1. (Linux) Parse bwrap /proc/PID/cmdline for CLAUDE_LAUNCHER_SESSION_FILE
#   2. (Linux) Read CLAUDE_LAUNCHER_SESSION_FILE from /proc/PID/environ
#   3. (All)   Use lsof to find open claude_launcher_*.sessions files
#   4. (All)   Most recently modified session .jsonl matching the pane directory
get_claude_session_info() {
    local shell_pid="$1"
    local pane_dir="$2"

    local all_pids
    all_pids=$(get_descendant_pids "$shell_pid")

    # --- Linux-specific methods using /proc ---
    if [[ -d /proc ]]; then
        # Method 1: Parse bwrap command line (world-readable /proc/PID/cmdline)
        for pid in $all_pids; do
            [[ -z "$pid" ]] && continue

            local cmdline
            cmdline=$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null) || continue
            [[ -z "$cmdline" ]] && continue

            local launcher_file
            launcher_file=$(echo "$cmdline" | grep -A1 '^CLAUDE_LAUNCHER_SESSION_FILE$' | tail -1)

            if [[ -n "$launcher_file" && "$launcher_file" != "CLAUDE_LAUNCHER_SESSION_FILE" ]]; then
                local result
                result=$(_extract_from_launcher_file "$launcher_file")
                if [[ -n "$result" ]]; then
                    echo "$result"
                    return 0
                fi
            fi
        done

        # Method 2: Read from /proc/PID/environ (may fail inside bwrap)
        for pid in $all_pids; do
            [[ -z "$pid" ]] && continue

            local launcher_file
            launcher_file=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | \
                           sed -n 's/^CLAUDE_LAUNCHER_SESSION_FILE=//p' | head -1)

            if [[ -n "$launcher_file" ]]; then
                local result
                result=$(_extract_from_launcher_file "$launcher_file")
                if [[ -n "$result" ]]; then
                    echo "$result"
                    return 0
                fi
            fi
        done
    fi

    # --- Cross-platform methods ---

    # Method 3: Use lsof to find open claude_launcher session files.
    # Works on macOS and Linux. lsof -Fn outputs "n<filename>" lines.
    if command -v lsof &>/dev/null && [[ -n "$all_pids" ]]; then
        local pid_list
        pid_list=$(echo "$all_pids" | tr '\n' ',' | sed 's/,$//')

        if [[ -n "$pid_list" ]]; then
            local launcher_file
            launcher_file=$(lsof -p "$pid_list" -Fn 2>/dev/null | \
                           sed -n 's/^n//p' | \
                           grep 'claude_launcher_.*\.sessions' | head -1)

            if [[ -n "$launcher_file" ]]; then
                local result
                result=$(_extract_from_launcher_file "$launcher_file")
                if [[ -n "$result" ]]; then
                    echo "$result"
                    return 0
                fi
            fi

            # Method 3b: The sessions file isn't kept open, but the launcher
            # log file IS. Derive the sessions file path from the log filename.
            local log_file
            log_file=$(lsof -p "$pid_list" -Fn 2>/dev/null | \
                       sed -n 's/^n//p' | \
                       grep 'claude_code_invocation_.*\.log' | head -1)

            if [[ -n "$log_file" ]]; then
                local invocation_id
                invocation_id=$(basename "$log_file" .log)
                local tmpdir="${TMPDIR:-/tmp}"
                local sessions_file="${tmpdir}/claude_launcher_${invocation_id}.sessions"
                if [[ -f "$sessions_file" ]]; then
                    local result
                    result=$(_extract_from_launcher_file "$sessions_file")
                    if [[ -n "$result" ]]; then
                        echo "$result"
                        return 0
                    fi
                fi
            fi

            # Also try finding the .jsonl session file directly via lsof
            local session_jsonl
            session_jsonl=$(lsof -p "$pid_list" -Fn 2>/dev/null | \
                           sed -n 's/^n//p' | \
                           grep '\.claude/projects/.*\.jsonl' | head -1)

            if [[ -n "$session_jsonl" ]]; then
                local session_id
                session_id=$(basename "$session_jsonl" .jsonl)
                # Derive launch_dir from the project dir key
                local dir_key
                dir_key=$(dirname "$session_jsonl")
                dir_key=$(basename "$dir_key")
                # dir_key is like -home-chinposu; convert back: replace leading -, then - with /
                local launch_dir
                launch_dir=$(echo "$dir_key" | sed 's/^-/\//' | tr '-' '/')
                printf '%s\t%s\t%s\n' "$session_id" "$session_jsonl" "$launch_dir"
                return 0
            fi
        fi
    fi

    # Method 4: Most recently modified session file in matching project dir
    if [[ -n "$pane_dir" ]]; then
        local dir_key
        dir_key=$(echo "$pane_dir" | tr '/' '-')
        local project_dir="$HOME/.claude/projects/${dir_key}"

        if [[ -d "$project_dir" ]]; then
            local latest
            latest=$(ls -t "$project_dir"/*.jsonl 2>/dev/null | head -1)
            if [[ -n "$latest" ]]; then
                local session_id
                session_id=$(basename "$latest" .jsonl)
                printf '%s\t%s\t%s\n' "$session_id" "$latest" "$pane_dir"
                return 0
            fi
        fi
    fi

    return 1
}
