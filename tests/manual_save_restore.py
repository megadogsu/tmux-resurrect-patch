"""Opt-in integration test; requires an existing idle Codex session and remote control.
Set CODEX_TEST_SESSION_ID, CODEX_TEST_CWD, CODEX_TEST_TITLE. No prompts are submitted.
"""
import os, subprocess, tempfile, time, pathlib, shlex, shutil
root=pathlib.Path(__file__).resolve().parents[1]
session_id=os.environ['CODEX_TEST_SESSION_ID']
project=os.environ['CODEX_TEST_CWD']
assert __import__('re').fullmatch(r'[0-9a-fA-F-]{36}', session_id)
socket_name='tmux-patch-verify-'+str(os.getpid())
tmp=pathlib.Path(tempfile.mkdtemp(prefix='tmux-patch-live-'))
(tmp/'bin').mkdir(); (tmp/'saved').mkdir()
wrapper=tmp/'bin/tmux'; wrapper.write_text('#!/bin/sh\nexec '+shlex.quote(shutil.which('tmux'))+' -L '+socket_name+' "$@"\n'); wrapper.chmod(0o755)
env=dict(os.environ,PATH=str(tmp/'bin')+':'+os.environ['PATH']);env.pop('TMUX',None);env.pop('BASH_ENV',None);env.pop('ENV',None)
def run(*args):return subprocess.check_output(args,env=env,text=True,timeout=45).strip()
def tm(*args):return run('tmux',*args)
try:
 tm('-f','/dev/null','new-session','-d','-s','verify','-c',project,'/bin/bash --noprofile --norc')
 env['TMUX']=tm('display-message','-p','#{socket_path}')+',0,0'
 tm('set-option','-g','default-shell','/bin/bash')
 tm('set-option','-g','default-command','/bin/bash --noprofile --norc')
 tm('set-option','-g','@resurrect-dir',str(tmp/'saved'))
 tm('set-option','-g','@resurrect-hook-post-save-all',str(root/'scripts/save.sh'))
 tm('set-option','-g','@resurrect-hook-post-restore-all',str(root/'scripts/restore.sh'))
 tm('set-option','-g','@resurrect-processes','vim')
 tm('send-keys','-t','verify:0.0','codex resume '+session_id,'Enter')
 for _ in range(240):
  time.sleep(.5)
  if os.environ['CODEX_TEST_TITLE'] in tm('display-message','-pt','verify:0.0','#{pane_title}') and tm('display-message','-pt','verify:0.0','#{pane_current_command}') not in ('bash','zsh'):break
 else:raise Exception('Codex startup failed: '+tm('capture-pane','-pt','verify:0.0'))
 # Preserve two-pane layout, cwd, and exact Codex identity.
 tm('split-window','-h','-t','verify:0','-c',str(root))
 run(str(pathlib.Path.home()/'.tmux/plugins/tmux-resurrect/scripts/save.sh'),'quiet')
 snapshot=(tmp/'saved/last').resolve()
 rows=(tmp/'saved/codex_sessions.txt').read_text()
 assert session_id in rows, rows
 assert rows.strip().endswith('\t1'), 'This test requires remote control enabled'
 print('SAVED',snapshot.name,'Codex exact ID + remote control enabled; panes:',tm('list-panes','-t','verify','-F','#{pane_current_path}'))
 # Keep a bootstrap session so the server survives removal of saved session.
 tm('new-session','-d','-s','bootstrap')
 tm('kill-session','-t','verify')
 run(str(pathlib.Path.home()/'.tmux/plugins/tmux-resurrect/scripts/restore.sh'))
 for _ in range(240):
  time.sleep(.5)
  if os.environ['CODEX_TEST_TITLE'] in tm('display-message','-pt','verify:0.0','#{pane_title}') and tm('display-message','-pt','verify:0.0','#{pane_current_command}') not in ('bash','zsh'):break
 else:raise Exception('Restore did not resume Codex: '+tm('capture-pane','-pt','verify:0.0'))
 panes=tm('list-panes','-t','verify','-F','#{pane_pid}\t#{pane_current_path}').splitlines()
 assert len(panes)==2,panes
 pid=panes[0].split('\t')[0]
 identity=run('python3',str(root/'scripts/codex_sessions.py'),'--pid',pid)
 assert identity.startswith(session_id+'\t'),identity
 assert identity.endswith('\t1'),identity
 print('RESTORED: 2 panes, correct directories, exact conversation, remote control enabled')
 print('EVIDENCE',tmp)
finally:
 try:tm('kill-server')
 except subprocess.CalledProcessError:pass
