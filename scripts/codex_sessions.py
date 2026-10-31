#!/usr/bin/env python3
"""Associate local interactive Codex panes with exact rollout identities."""
import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sqlite3

UUID = re.compile(r'^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$')


def metadata(path):
    try:
        with Path(path).open() as stream:
            row = json.loads(stream.readline())
        data = row.get('payload', {}) if row.get('type') == 'session_meta' else {}
        return data if UUID.fullmatch(data.get('id') or data.get('session_id', '')) else None
    except (OSError, ValueError, TypeError):
        return None


def process_info(pid):
    try:
        proc = Path('/proc') / str(pid)
        args = [x.decode(errors='replace') for x in (proc / 'cmdline').read_bytes().split(b'\0') if x]
        if not args or Path(args[0]).name not in ('codex', 'codex2'):
            return None
        if any(x in ('exec', 'e', 'app-server', 'exec-server', 'review', 'mcp', 'mcp-server', 'login', 'logout', 'remote-control', 'agents') for x in args[1:]):
            return None
        env = dict(x.decode(errors='replace').split('=', 1) for x in (proc / 'environ').read_bytes().split(b'\0') if b'=' in x)
        files = []
        for fd in (proc / 'fd').iterdir():
            try:
                files.append(os.readlink(str(fd)))
            except OSError:
                pass
        return {'pid': pid, 'args': args, 'home': env.get('CODEX_HOME', str(Path.home() / '.codex')), 'cwd': str((proc / 'cwd').resolve()), 'files': files, 'pane': env.get('TMUX_PANE')}
    except (OSError, ValueError):
        return None


def database_thread(info, home):
    """Match the TUI's full terminal title to a unique persisted thread name.

    Shared-daemon TUIs do not own rollout FDs. Never use cwd/mtime alone, or
    accept truncated/duplicate titles. A renamed or unidentifiable pane is skipped.
    """
    if not info.get('pane'):
        return None
    try:
        title = subprocess.check_output(
            ['tmux', 'display-message', '-p', '-t', info['pane'], '#{pane_title}'],
            text=True, timeout=3).strip()
        # Codex prefixes a single status glyph and appends " | directory".
        title = title.rsplit(' | ', 1)[0]
        if title and not title[0].isalnum():
            title = title[1:].lstrip()
        with sqlite3.connect((home / 'state_5.sqlite').as_uri() + '?mode=ro', uri=True, timeout=1) as db:
            rows = db.execute(
                'SELECT id, cwd, rollout_path FROM threads WHERE archived=0 AND name=? AND cwd=?',
                (title, info['cwd'])).fetchall()
        if len(rows) == 1 and UUID.fullmatch(rows[0][0]):
            sid, cwd, path = rows[0]
            return [sid, cwd, str(home), path]
    except (OSError, subprocess.SubprocessError, sqlite3.Error):
        pass
    return None


def remote_enabled(home):
    try:
        record = json.loads((Path(home) / 'app-server-daemon/daemon.pid').read_text())
        pid = int(record['pid'] if isinstance(record, dict) else record)
        args = (Path('/proc') / str(pid) / 'cmdline').read_bytes().split(b'\0')
        if b'app-server' in args and b'--remote-control' in args:
            return True
    except (OSError, ValueError, KeyError, TypeError):
        pass
    try:
        with sqlite3.connect((Path(home) / 'state_5.sqlite').as_uri() + '?mode=ro', uri=True, timeout=1) as db:
            return bool(db.execute('SELECT 1 FROM remote_control_enrollments WHERE remote_control_enabled=1 LIMIT 1').fetchone())
    except (OSError, ValueError, sqlite3.Error):
        return False


def resolve(info):
    home = Path(info['home']).expanduser().resolve()
    opened = [Path(f) for f in info['files'] if Path(f).name.startswith('rollout-') and f.endswith('.jsonl')]
    candidates = [(p, metadata(p)) for p in opened]
    candidates = [(p, d) for p, d in candidates if d]
    if not candidates:
        args = info['args']
        requested = next((args[i + 1] for i, arg in enumerate(args[:-1]) if arg == 'resume' and UUID.fullmatch(args[i + 1])), None)
        if not requested:
            return database_thread(info, home)
        candidates = [(p, metadata(p)) for p in (home / 'sessions').glob('**/rollout-*.jsonl')]
        candidates = [(p, d) for p, d in candidates if d and (d.get('id') or d.get('session_id')) == requested]
    identities = {d.get('id') or d.get('session_id') for _, d in candidates}
    if len(identities) != 1:
        return None
    path, data = candidates[0]
    result = [data.get('id') or data['session_id'], data.get('cwd') or info['cwd'], str(home), str(path)]
    return result if all(value and not any(c in value for c in '\t\r\n') for value in result) else None


def command(session, cwd, home, remote=False):
    if not UUID.fullmatch(session) or not cwd or not home or any(c in cwd + home for c in '\r\n\t'):
        raise ValueError('Invalid saved Codex session')
    prefix = 'cd -- {} && '.format(shlex.quote(cwd))
    env = 'env CODEX_HOME={} codex '.format(shlex.quote(home))
    return prefix + (env + 'remote-control start && ' if remote else '') + env + 'resume ' + shlex.quote(session)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--pid', type=int)
    parser.add_argument('--command', nargs=3)
    parser.add_argument('--remote-control', action='store_true')
    args = parser.parse_args()
    if args.command:
        print(command(*args.command, remote=args.remote_control))
        return
    if args.pid is None:
        parser.error('--pid required')
    table = {}
    for row in subprocess.check_output(['ps', '-axo', 'pid=,ppid='], universal_newlines=True).splitlines():
        pid, parent = map(int, row.split())
        table[pid] = parent
    owned = {args.pid}
    while True:
        expanded = owned | {pid for pid, parent in table.items() if parent in owned}
        if expanded == owned:
            break
        owned = expanded
    clients = [info for info in (process_info(pid) for pid in owned) if info]
    if len(clients) == 1:
        result = resolve(clients[0])
        if result:
            print('\t'.join(result + ['1' if remote_enabled(result[2]) else '0']))


if __name__ == '__main__':
    main()
