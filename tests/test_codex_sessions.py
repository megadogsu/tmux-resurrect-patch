import importlib.util
import json
import os
import subprocess
import sys
from pathlib import Path
import shlex
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('sessions', Path(__file__).resolve().parents[1] / 'scripts/codex_sessions.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
SID = '11111111-1111-4111-8111-111111111111'
OTHER = '22222222-2222-4222-8222-222222222222'

class Sessions(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.path = self.home / 'sessions/rollout-test.jsonl'
        self.path.parent.mkdir()
        self.path.write_text(json.dumps({'type':'session_meta','payload':{'id':SID,'cwd':'/project'}})+'\n')
        self.info = dict(args=['codex'],home=str(self.home),cwd='/project',files=[str(self.path)],pane='%1')
        with sqlite3.connect(self.home / 'state_5.sqlite') as db:
            db.execute('CREATE TABLE threads (id TEXT, cwd TEXT, rollout_path TEXT, archived INT, name TEXT)')
            db.execute('INSERT INTO threads VALUES (?,?,?,0,?)',(SID,'/project',str(self.path),'Exact title'))

    def test_open_rollout(self):
        self.assertEqual(m.resolve(self.info)[0], SID)

    def test_ambiguous_rollouts(self):
        other = self.path.with_name('rollout-other.jsonl')
        other.write_text(json.dumps({'type':'session_meta','payload':{'id':OTHER}})+'\n')
        self.info['files'].append(str(other))
        self.assertIsNone(m.resolve(self.info))

    def test_explicit_resume(self):
        self.info.update(files=[],args=['codex','resume',SID])
        self.assertEqual(m.resolve(self.info)[0],SID)

    def test_shared_daemon_exact_title(self):
        self.info['files'] = []
        with patch.object(m.subprocess,'check_output',return_value='⠋ Exact title | project\n'):
            self.assertEqual(m.resolve(self.info)[0],SID)
        with patch.object(m.subprocess,'check_output',return_value='⠋ Exact tit… | project\n'):
            self.assertIsNone(m.resolve(self.info))

    def test_duplicate_title_is_skipped(self):
        self.info['files'] = []
        with sqlite3.connect(self.home/'state_5.sqlite') as db:
            db.execute('INSERT INTO threads VALUES (?,?,?,0,?)',(OTHER,'/project','/other','Exact title'))
        with patch.object(m.subprocess,'check_output',return_value='⠋ Exact title | project\n'):
            self.assertIsNone(m.resolve(self.info))

    def test_no_directory_guess(self):
        self.info.update(files=[],pane=None)
        self.assertIsNone(m.resolve(self.info))

    def test_command_and_remote_control(self):
        cwd="/project ' $(touch /tmp/never)"
        args=shlex.split(m.command(SID,cwd,str(self.home)))
        self.assertEqual(args[:3],['cd','--',cwd])
        self.assertEqual(args[-2:],['resume',SID])
        self.assertIn('remote-control start &&',m.command(SID,cwd,str(self.home),remote=True))
        with self.assertRaises(ValueError):m.command('bad;',cwd,str(self.home))

    def test_daemon_pid_json(self):
        daemon=self.home/'app-server-daemon';daemon.mkdir()
        (daemon/'daemon.pid').write_text(json.dumps({'pid':12345}))
        original=Path.read_bytes
        def read(path):
            if str(path)=='/proc/12345/cmdline':return b'codex\0app-server\0--remote-control\0'
            return original(path)
        with patch.object(Path,'read_bytes',read):self.assertTrue(m.remote_enabled(str(self.home)))

class SnapshotIsolation(unittest.TestCase):
    def test_missing_or_empty_sidecar_never_uses_old_agents(self):
        root = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as folder:
            saved = Path(folder)
            (saved/'last').symlink_to('tmux_resurrect_current.txt')
            (saved/'claude_sessions_old.txt').write_text('test:0.0\told-session\t/tmp\t/old\n')
            (saved/'claude_sessions.txt').write_text('test:0.0\told-session\t/tmp\t/old\n')
            binary = saved/'tmux'
            binary.write_text('#!'+sys.executable+'\nimport os,sys\n'
                'if sys.argv[1]=="show-option": print(os.environ["SAVED"])\n'
                'elif sys.argv[1]=="send-keys": open(os.environ["SAVED"]+"/sent","w").write("bad")\n')
            binary.chmod(0o755)
            env = dict(os.environ, PATH=str(saved)+':/usr/bin:/bin', SAVED=str(saved))
            env.pop('BASH_ENV',None)
            env.pop('ENV',None)
            for empty in (False, True):
                if empty: (saved/'claude_sessions_current.txt').touch()
                subprocess.run(['/bin/bash',str(root/'scripts/restore.sh')],env=env,check=True)
                self.assertFalse((saved/'sent').exists())

if __name__=='__main__':unittest.main()
