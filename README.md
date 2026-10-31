# tmux-patch

Custom tmux-resurrect hooks and terminal navigation tools.

Run `./install.sh` from this checkout. Load `tmux-patch.tmux` before TPM so
continuum's startup restore sees the agent hooks. The installer adds a final
`continuum.sh` invocation to `~/.tmux.conf`: it restores the autosave trigger
after Powerline replaces `status-right`. Continuum's configured save interval
still applies (15 minutes by default); prefix Ctrl-s saves immediately and
prefix Ctrl-r restores the selected `last` snapshot.

## Agent restoration

Snapshots carry matching Codex, Claude, Hermes, and SSH sidecars, including empty
sidecars. Restoration never borrows agents from a different historical snapshot.
Codex records the exact conversation ID, directory, original CODEX_HOME, and
whether remote control was enabled. Restore starts remote control before resuming
the conversation. It skips panes already running a foreground application.

Codex detection requires Linux `/proc` and Python 3. It uses an open rollout file
or an explicit resume UUID. For shared-daemon clients (tested with Codex 0.166),
it matches the complete tmux terminal title to a unique unarchived thread name
and directory in `state_5.sqlite`. Duplicate, truncated, overridden, or unavailable
titles are skipped rather than choosing an arbitrary conversation. Keep Codex's
terminal-title updates enabled. This fallback depends on Codex's local schema.
Remote control is recorded per CODEX_HOME; pairing and account access remain
managed by Codex. A phone connection itself cannot be verified from tmux.

Hermes requires its runtime marker under HERMES_HOME/runtime/tmux-resurrect.
SSH restoration currently reconnects SSH and resumes remote Claude sessions;
remote Codex over SSH is not implemented.

On hosts with a trash wrapper replacing `/bin/rm`, the plugin uses the retained
`/bin/rm.default` binary for temporary-file cleanup and patches resurrect's
cleanup calls to do the same. This prevents saves hanging in trash-put.

## Verification

`python3 -m unittest discover -s tests -v`

`bash -n tmux-patch.tmux install.sh scripts/*.sh`
