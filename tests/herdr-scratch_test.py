"""Exercise actual popup key routing with disposable Herdr servers and a private HOME."""

import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import subprocess
import tempfile
import termios
import time
import unittest


HERDR = shutil.which('herdr')
BIN = Path(__file__).resolve().parents[1] / 'dot_local/bin'
BACKEND = 'dotfiles-scratch'
TOGGLE = b'\x01t'


@unittest.skipUnless(HERDR and shutil.which('zsh'), 'requires Herdr and zsh')
class Scratch(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.env = dict(HOME=temp.name, XDG_CONFIG_HOME=str(self.home / '.config'),
                        XDG_RUNTIME_DIR=temp.name, PATH=os.environ['PATH'],
                        SHELL=shutil.which('zsh'), TERM='xterm-256color', LANG='C.UTF-8')
        config = self.home / '.config/herdr/config.toml'
        config.parent.mkdir(parents=True)
        (self.home / '.local/bin').mkdir(parents=True)
        for name in ('herdr-scratch', 'herdr-popup-picker'):
            binary = self.home / '.local/bin' / name
            shutil.copyfile(BIN / f'executable_{name}', binary)
            binary.chmod(0o755)
        config.write_text('''onboarding = false
[keys]
prefix = "ctrl+a"
[[keys.command]]
key = "prefix+t"
type = "popup"
command = 'exec ~/.local/bin/herdr-scratch'
width = "80%"
height = "80%"
[[keys.command]]
key = "prefix+p"
type = "popup"
command = '~/.local/bin/herdr-popup-picker'
width = "90%"
height = "90%"
''')
        # Herdr repaints only cells covered by the popup. Put an identifying
        # line behind its center so we can wait for actual dismissal.
        (self.home / '.zshrc').write_text('''
if [[ $HERDR_SESSION == dotfiles-scratch ]]; then
    PROMPT='SCRATCH_READY> '
else
    repeat 10 print
    print "                    PARENT_VISIBLE_$HERDR_TAB_ID"
    PROMPT='PARENT_READY> '
fi
''')
        self.owner = 'scratch-test'
        for name in (self.owner, BACKEND):
            status = self.cli(name, 'status', 'server', '--json')
            self.assertFalse(status['running'])
            self.assertTrue(Path(status['socket']).is_relative_to(self.home))
            self.addCleanup(self.stop, name)
        self.work = self.home / 'active folder'
        self.work.mkdir()
        self.server = subprocess.Popen([HERDR, '--session', self.owner, 'server'],
                                       env=self.env, cwd=self.work, start_new_session=True,
                                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
        self.wait(lambda: self.cli(self.owner, 'status', 'server', '--json')['running'])
        self.parent = self.cli(self.owner, 'workspace', 'create', '--cwd', str(self.work),
                               '--focus')['result']
        self.pid, self.fd = pty.fork()
        if not self.pid:
            termios.tcsetwinsize(0, (36, 120))
            os.chdir(self.work)
            os.execve(HERDR, [HERDR, '--session', self.owner], self.env)
        self.addCleanup(self.detach)
        self.until(b'PARENT_READY')

    def cli(self, name, *args):
        return json.loads(subprocess.check_output([HERDR, '--session', name, *args],
                                                  cwd=self.home, env=self.env, timeout=5))

    def detach(self):
        os.close(self.fd)
        if not os.waitpid(self.pid, os.WNOHANG)[0]:
            os.kill(self.pid, signal.SIGHUP)
            os.waitpid(self.pid, 0)

    def stop(self, name):
        if self.cli(name, 'status', 'server', '--json')['running']:
            subprocess.run([HERDR, '--session', name, 'server', 'stop'],
                           env=self.env, cwd=self.home, check=True, timeout=5)
        if name == self.owner and hasattr(self, 'server'):
            self.server.wait(timeout=5)

    def wait(self, check):
        deadline = time.monotonic() + 6
        while not check():
            if time.monotonic() >= deadline:
                self.fail('Timed out waiting for Herdr')
            time.sleep(0.05)

    def until(self, text):
        data = b''
        end = time.monotonic() + 6
        while time.monotonic() < end:
            if select.select([self.fd], [], [], 0.1)[0]:
                data += os.read(self.fd, 65536)
                if text in data:
                    return
        self.fail(f'Missing {text!r}: {data[-1200:]!r}')

    def workspaces(self):
        return self.cli(BACKEND, 'workspace', 'list')['result']['workspaces']

    def test_toggle_and_tab_ownership(self):
        os.write(self.fd, TOGGLE)
        self.until(b'SCRATCH_READY')
        os.write(self.fd, b'print -r -- "$PWD" > ~/first; token=retained; sleep 1; print done > ~/finished\r')
        self.wait(lambda: (self.home / 'first').exists())
        self.assertEqual((self.home / 'first').read_text().strip(), str(self.work))
        os.write(self.fd, TOGGLE[:1])
        time.sleep(0.1)
        os.write(self.fd, TOGGLE[1:])
        self.until(b'PARENT_VISIBLE')
        self.wait(lambda: (self.home / 'finished').exists())
        os.write(self.fd, TOGGLE)
        self.until(b'SCRATCH_READY')
        os.write(self.fd, b'print -r -- "$token" > ~/second\r')
        self.wait(lambda: (self.home / 'second').exists())
        self.assertEqual((self.home / 'second').read_text().strip(), 'retained')
        os.write(self.fd, TOGGLE)
        self.until(b'PARENT_VISIBLE')
        first = self.workspaces()[0]['workspace_id']
        second = self.cli(self.owner, 'tab', 'create', '--workspace', self.parent['workspace']['workspace_id'],
                          '--cwd', str(self.home), '--focus')['result']
        self.cli(self.owner, 'pane', 'wait-output', second['root_pane']['pane_id'],
                 '--match', 'PARENT_READY', '--timeout', '3000')
        os.write(self.fd, TOGGLE)
        self.until(b'SCRATCH_READY')
        self.assertEqual(len(self.workspaces()), 2)
        self.cli(self.owner, 'tab', 'close', self.parent['tab']['tab_id'])
        self.wait(lambda: len(self.workspaces()) == 1)
        self.assertNotEqual(self.workspaces()[0]['workspace_id'], first)
        os.write(self.fd, b'exit\r')
        self.until(b'PARENT_VISIBLE')
        self.wait(lambda: not self.workspaces())

    @unittest.skipUnless(shutil.which('fzf'), 'requires fzf')
    def test_picker_and_direct_binding_toggle_the_same_shell(self):
        os.write(self.fd, TOGGLE)
        self.until(b'SCRATCH_READY')
        os.write(self.fd, b'print $$ > ~/original\r')
        self.wait(lambda: (self.home / 'original').exists())
        for key in (b'\x01', b'p', b't'):
            os.write(self.fd, key)
            time.sleep(0.05)
        self.until(b'PARENT_VISIBLE')
        os.write(self.fd, b'\x01p')
        self.until(b'Terminal')
        os.write(self.fd, b't')
        self.until(b'SCRATCH_READY')
        os.write(self.fd, b'print $$ > ~/reopened\r')
        self.wait(lambda: (self.home / 'reopened').exists())
        self.assertEqual((self.home / 'original').read_text(), (self.home / 'reopened').read_text())
        os.write(self.fd, TOGGLE)
        self.until(b'PARENT_VISIBLE')
        self.cli(self.owner, 'workspace', 'close', self.parent['workspace']['workspace_id'])
        self.wait(lambda: not self.workspaces())

    def test_new_shell_after_exit_and_cleanup_on_workspace_close(self):
        os.write(self.fd, TOGGLE)
        self.until(b'SCRATCH_READY')
        first = self.workspaces()[0]['workspace_id']
        os.write(self.fd, b'\x04')
        self.until(b'PARENT_VISIBLE')
        self.wait(lambda: not self.workspaces())
        os.write(self.fd, TOGGLE)
        self.until(b'SCRATCH_READY')
        self.assertNotEqual(self.workspaces()[0]['workspace_id'], first)
        os.write(self.fd, TOGGLE)
        self.until(b'PARENT_VISIBLE')
        self.cli(self.owner, 'workspace', 'close', self.parent['workspace']['workspace_id'])
        self.wait(lambda: not self.workspaces())


if __name__ == '__main__':
    unittest.main()
