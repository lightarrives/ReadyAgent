"""Exercise the production Inno launcher installer without admin rights."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


PACKAGING = Path(__file__).resolve().parents[1] / 'windows' / 'packaging'
ISCC = shutil.which('ISCC.exe')


@unittest.skipUnless(os.name == 'nt' and ISCC, 'requires Windows and Inno Setup')
class WindowsLauncher(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='ReadyAgent launcher ')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.dest = self.root / 'app'
        self.dest.mkdir()
        self.launcher = self.dest / 'ReadyAgent.exe'
        # Only the file operations are under test. Never execute the fixture.
        (self.root / 'ReadyAgent.exe').write_bytes(b'new launcher')
        shutil.copy2(PACKAGING / 'launcher.iss', self.root)
        script = self.root / 'test.iss'
        script.write_text('''
#define MyAppExeName "ReadyAgent.exe"
#define LauncherHash GetSHA256OfFile(SourcePath + MyAppExeName)
[Setup]
AppName=ReadyAgent launcher test
AppVersion=1
PrivilegesRequired=lowest
DefaultDirName={localappdata}\\ReadyAgentLauncherTest
UsePreviousAppDir=no
Uninstallable=no
CreateUninstallRegKey=no
OutputDir=.
OutputBaseFilename=LauncherTest
[Files]
Source: "ReadyAgent.exe"; DestDir: "{tmp}"; Flags: ignoreversion deleteafterinstall; AfterInstall: InstallLauncher
Source: "test.iss"; DestDir: "{app}"
[Code]
#include "launcher.iss"
''', encoding='utf-8-sig')
        subprocess.run([ISCC, '/Q', str(script)], check=True, cwd=self.root)
        self.command = [str(self.root / 'LauncherTest.exe'), '/SP-', '/VERYSILENT',
                        '/NORESTART', '/NOCLOSEAPPLICATIONS', '/SUPPRESSMSGBOXES',
                        f'/DIR={self.dest}', f'/LOG={self.root / "test.log"}']

    def test_new_and_identical(self):
        subprocess.run(self.command, check=True, timeout=70)
        self.assertEqual(self.launcher.read_bytes(), b'new launcher')
        with self.launcher.open('rb'):
            subprocess.run(self.command, check=True, timeout=15)

    def test_lock_longer_than_inno_retry_window(self):
        self.launcher.write_bytes(b'old launcher')
        with self.launcher.open('rb') as lock:
            process = subprocess.Popen(self.command)
            self.addCleanup(process.wait, timeout=70)
            time.sleep(7)
            self.assertIsNone(process.poll())
            self.assertEqual(lock.read(), b'old launcher')
        self.assertEqual(process.wait(timeout=70), 0)
        self.assertEqual(self.launcher.read_bytes(), b'new launcher')
        self.assertTrue((self.dest / 'test.iss').exists())

    def test_old_launcher_cannot_even_be_read_until_unlocked(self):
        from _winapi import CloseHandle, CreateFile, GENERIC_READ, OPEN_EXISTING
        from stat import FILE_ATTRIBUTE_NORMAL
        self.launcher.write_bytes(b'old launcher')
        handle = CreateFile(str(self.launcher), GENERIC_READ, 0, 0,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0)
        try:
            process = subprocess.Popen(self.command)
            self.addCleanup(process.wait, timeout=70)
            time.sleep(5)
            self.assertIsNone(process.poll())
        finally:
            CloseHandle(handle)
        self.assertEqual(process.wait(timeout=70), 0)
        self.assertEqual(self.launcher.read_bytes(), b'new launcher')

    def test_timeout_preserves_old_launcher_and_stops_install(self):
        self.launcher.write_bytes(b'old launcher')
        with self.launcher.open('rb'):
            result = subprocess.run(self.command, timeout=75)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.launcher.read_bytes(), b'old launcher')
        self.assertFalse((self.dest / 'test.iss').exists())
        self.assertFalse(list(self.dest.glob('ReadyAgent.exe.*.tmp')))
