import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
import setup_backend as setup
import bridge


def setUpModule():
    # Bridge requests in these tests never touch the real launchers or service unit;
    # MigrationTests checks migrate() itself, in a temp HOME.
    global _migrate
    _migrate = patch.object(bridge, 'migrate', return_value=[])
    _migrate.start()


def tearDownModule():
    _migrate.stop()


class SetupTests(unittest.TestCase):
    def test_hyprland_only_in_its_own_session(self):
        with tempfile.TemporaryDirectory() as run:
            (Path(run) / 'hypr/live').mkdir(parents=True)
            (Path(run) / 'hypr/live/.socket.sock').touch()
            live = {'HYPRLAND_INSTANCE_SIGNATURE': 'live', 'XDG_RUNTIME_DIR': run}
            self.assertTrue(bridge.on_hyprland({**live, 'XDG_CURRENT_DESKTOP': 'Hyprland'}))
            self.assertTrue(bridge.on_hyprland(live))
            # KDE / COSMIC with a stale or foreign signature: not Hyprland.
            self.assertFalse(bridge.on_hyprland({**live, 'XDG_CURRENT_DESKTOP': 'KDE'}))
            self.assertFalse(bridge.on_hyprland({'HYPRLAND_INSTANCE_SIGNATURE': 'gone', 'XDG_RUNTIME_DIR': run}))
            self.assertFalse(bridge.on_hyprland({}))

    def test_bridge_requests_are_json_objects(self):
        for payload in ([], 'status', None, 3):
            with self.assertRaises(ValueError):
                bridge.request(payload)

    def test_selected_language_only_requires_its_ocr_data(self):
        with patch.object(setup, 'DATA', Path('/nonexistent-maprisma-narrator-test')), patch('setup_backend.shutil.which', return_value='/usr/bin/tool'), patch('setup_backend.subprocess.run') as run:
            run.return_value.stdout = 'eng'
            self.assertEqual(setup.missing_packages('en'), [])
            self.assertEqual(setup.missing_packages('de'), ['tesseract-data-deu'])
            self.assertEqual(setup.missing_packages('fr'), ['tesseract-data-fra'])
            self.assertEqual(setup.missing_packages('zh'), ['tesseract-data-chi_sim'])

    def test_language_without_kokoro_installs_piper(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); data = base / 'data'; source = base / 'source'
            (source / 'reader').mkdir(parents=True)
            with patch.object(setup, 'DATA', data), patch.object(setup, 'UNIT', base / 'ocrvox.service'), patch.object(setup, 'ROOT', source), patch.object(setup, 'missing_packages', return_value=[]), patch.object(setup, 'runtime_ready', return_value=True), patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run') as run, patch('install_piper.install') as piper:
                setup.install('nl')
            piper.assert_called_once()
            self.assertEqual(piper.call_args.args[1], 'nl')
            self.assertFalse(any('install_kokoro.py' in str(c.args[0]) for c in run.call_args_list))

    def test_setup_forwards_kokoro_variant_and_piper_voice(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); data = base / 'data'; source = base / 'source'
            (source / 'reader').mkdir(parents=True)
            with patch.object(setup, 'DATA', data), patch.object(setup, 'UNIT', base / 'ocrvox.service'), patch.object(setup, 'ROOT', source), patch.object(setup, 'missing_packages', return_value=[]), patch.object(setup, 'runtime_ready', return_value=True), patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run') as run:
                setup.install('en', variant='fp16')
            kokoro_cmds = [c.args[0] for c in run.call_args_list if 'install_kokoro.py' in str(c.args[0])]
            self.assertEqual(len(kokoro_cmds), 1)
            self.assertEqual(kokoro_cmds[0][-4:], ['--language', 'en', '--variant', 'fp16'])
            with patch.object(setup, 'DATA', data), patch.object(setup, 'UNIT', base / 'ocrvox.service'), patch.object(setup, 'ROOT', source), patch.object(setup, 'missing_packages', return_value=[]), patch.object(setup, 'runtime_ready', return_value=True), patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run'), patch('install_piper.install') as piper:
                setup.install('de', backend_only=True, engine='piper', voice='de_kerstin')
            piper.assert_called_once()
            self.assertEqual(piper.call_args.kwargs.get('voice_id'), 'de_kerstin')
        with self.assertRaises(ValueError):
            setup.install('en', variant='unknown')
        with self.assertRaises(ValueError):
            setup.install('en', backend_only=True, engine='piper', voice='de_kerstin')

    def test_without_pacman_setup_names_the_packages_instead(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder)
            (base / 'source/reader').mkdir(parents=True)
            which = lambda name: None if name == 'pacman' else '/usr/bin/' + name
            with patch.object(setup, 'DATA', base / 'data'), patch.object(setup, 'UNIT', base / 'ocrvox.service'), patch.object(setup, 'ROOT', base / 'source'), patch.object(setup, 'missing_packages', return_value=['grim', 'slurp']), patch('setup_backend.shutil.which', side_effect=which), patch.object(setup, 'report'), patch.object(setup, 'run') as run:
                with self.assertRaisesRegex(RuntimeError, 'grim, slurp'):
                    setup.install('en', backend_only=True)
            run.assert_not_called()

    def test_ocr_language_can_differ_from_voice_language(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder)
            (base / 'source/reader').mkdir(parents=True)
            with patch.object(setup, 'DATA', base / 'data'), patch.object(setup, 'UNIT', base / 'ocrvox.service'), patch.object(setup, 'ROOT', base / 'source'), patch.object(setup, 'missing_packages', return_value=[]) as missing, patch.object(setup, 'runtime_ready', return_value=True), patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run'):
                setup.install('en', backend_only=True, ocr_language='de')
            missing.assert_called_once_with('de')
        with self.assertRaises(ValueError):
            setup.install('en', ocr_language='xx')
        with self.assertRaises(ValueError):
            bridge.request({'command': 'setup', 'language': 'en', 'ocr_language': '../de'})

    def test_unknown_language_is_rejected(self):
        for value in ('xx', '../de', 'de\n', None):
            with self.assertRaises(ValueError):
                setup.install(value)
            with self.assertRaises(ValueError):
                bridge.request({'command': 'setup', 'language': value})

    def test_interrupted_setup_is_retryable(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder) / 'progress.json'
            state.write_text(json.dumps(dict(busy=True, pid=12345)))
            with patch.object(setup, 'PROGRESS', state), patch.object(setup, 'setup_pid', return_value=False):
                self.assertFalse(setup.setup_state()['busy'])
                self.assertEqual(setup.setup_state()['phase'], 'error')

    def test_unknown_service_is_preserved(self):
        with tempfile.TemporaryDirectory() as folder:
            data = Path(folder) / 'data'
            unit = Path(folder) / 'ocrvox.service'
            unit.write_text('[Service]\nExecStart=/unrelated/program\n')
            with patch.object(setup, 'DATA', data), patch.object(setup, 'UNIT', unit), patch.object(setup, 'report'), patch.object(setup, 'run') as run:
                with self.assertRaisesRegex(RuntimeError, 'unmanaged'):
                    setup.install('en')
                run.assert_not_called()
            self.assertIn('/unrelated/program', unit.read_text())

    def test_legacy_service_gets_runtime_update_and_backup(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); data = base / 'data'; source = base / 'source'
            (data / 'app').mkdir(parents=True); (source / 'reader').mkdir(parents=True)
            (data / 'app/reader.py').write_text('old runtime')
            (source / 'reader/reader.py').write_text('new runtime')
            unit = base / 'ocrvox.service'
            original = 'Description=Simple Reader local OCR and speech\nExecStart=%h/.local/bin/ocrvox\n'
            unit.write_text(original)
            with patch.object(setup, 'DATA', data), patch.object(setup, 'UNIT', unit), patch.object(setup, 'ROOT', source), patch.object(setup, 'missing_packages', return_value=[]), patch.object(setup, 'runtime_ready', return_value=True), patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run') as run:
                setup.install('de', backend_only=True)
            self.assertEqual((data / 'app/reader.py').read_text(), 'new runtime')
            backups = list((data / 'backups').iterdir())
            self.assertEqual((backups[0] / 'reader.py').read_text(), 'old runtime')
            self.assertEqual(unit.read_text(), original)
            self.assertIn('kindle-reader/app/reader.py', (base / 'ocrvox.service.d/read-aloud-runtime.conf').read_text())
            calls = [c.args[0] for c in run.call_args_list]
            self.assertIn(['systemctl', '--user', 'daemon-reload'], calls)
            self.assertIn(['systemctl', '--user', 'start', 'ocrvox.service'], calls)

    def test_upgrade_keeps_custom_qwen_model_folder(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); data = base / 'data'; source = base / 'source'
            (data / 'app').mkdir(parents=True); (source / 'reader').mkdir(parents=True)
            unit = base / 'ocrvox.service'
            unit.write_text('# Managed by ubruckhaus.simple-reader\n')
            (base / 'ocrvox.service.d').mkdir()
            override = base / 'ocrvox.service.d/read-aloud-runtime.conf'
            override.write_text('[Service]\nEnvironment=QWEN_TTS_MODEL_DIR=/models/qwen\nEnvironment=OTHER=1\n')
            with patch.object(setup, 'DATA', data), patch.object(setup, 'UNIT', unit), patch.object(setup, 'ROOT', source), patch.object(setup, 'missing_packages', return_value=[]), patch.object(setup, 'runtime_ready', return_value=True), patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run'):
                setup.install('de', backend_only=True)
            text = override.read_text()
            self.assertIn('Environment=QWEN_TTS_MODEL_DIR=/models/qwen\n', text)
            self.assertNotIn('OTHER=1', text)
            self.assertNotIn('/mnt/', text)

    def test_first_use_status_works_without_backend(self):
        with patch.object(bridge, 'setup_state', return_value={'busy': False}), patch.object(bridge, 'runtime_ready', return_value=False), patch.object(bridge, 'readiness', return_value={'backend_ready': False, 'missing_packages': ['mpv']}), patch('bridge.Path.exists', return_value=False), patch('bridge.Path.read_text', side_effect=OSError):
            state = bridge.request({'command': 'status'})
            self.assertFalse(state['backend_ready'])
            self.assertFalse(state['enabled'])
            self.assertEqual(state['missing_packages'], ['mpv'])

    def test_invalid_setup_language_does_not_spawn(self):
        with patch.object(bridge, 'setup_state', return_value={'busy': False}), patch('bridge.subprocess.Popen') as spawn:
            with self.assertRaises(ValueError):
                bridge.request({'command': 'setup', 'language': '--bad-option'})
            spawn.assert_not_called()

    def test_setup_pid_needs_recorded_start_time(self):
        with tempfile.TemporaryDirectory() as folder:
            process = Path(folder) / '4242'
            process.mkdir()
            (process / 'cmdline').write_bytes(b'/usr/bin/python3\0' + str(setup.ROOT / 'setup_backend.py').encode() + b'\0--language\0en\0')
            (process / 'stat').write_text('4242 (python3 a) S ' + ' '.join(['0'] * 18) + ' 777 0 0\n')
            (process / 'exe').symlink_to('/usr/bin/python3.14')
            self.assertEqual(setup.process_start(4242, folder), 777)
            self.assertTrue(setup.setup_pid(4242, 777, folder))
            self.assertFalse(setup.setup_pid(4242, 778, folder))  # pid reused by a later process
            self.assertFalse(setup.setup_pid(4242, None, folder))  # no recorded start time
            (process / 'exe').unlink()
            (process / 'exe').symlink_to('/usr/bin/nvim')
            self.assertFalse(setup.setup_pid(4242, 777, folder))  # an editor with the script open

    def test_non_object_requests_are_errors(self):
        for payload in ([], None, {'command': []}, {'command': 7}):
            with self.assertRaises(ValueError):
                bridge.request(payload)

    def test_package_transaction_cannot_be_cancelled(self):
        with patch.object(bridge, 'setup_state', return_value={'busy': True, 'phase': 'packages'}), patch('bridge.os.kill') as kill:
            with self.assertRaisesRegex(ValueError, 'transaction'):
                bridge.request({'command': 'cancel-setup'})
            kill.assert_not_called()

    def test_startup_waits_for_connect_not_stale_socket_file(self):
        with patch('bridge.socket.socket') as socket, patch('bridge.subprocess.run') as start, patch('bridge.time.sleep'), \
             patch.object(bridge, 'runtime_verified', return_value=True):
            client = socket.return_value.__enter__.return_value
            client.connect.side_effect = [ConnectionRefusedError(), None]
            client.recv.return_value = b'{"enabled":false}\n'
            self.assertFalse(bridge.socket_request({'command': 'status'})['enabled'])
            self.assertEqual(client.connect.call_count, 2)
            start.assert_called_once()

    def test_launcher_actions_use_updated_runtime_and_preserve_existing_files(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            backup = home / 'backup'; backup.mkdir()
            desktop = home / '.local/share/applications/simple-reader.desktop'
            desktop.parent.mkdir(parents=True)
            desktop.write_text('old entry')
            launcher = home / '.local/bin/simple-reader'
            launcher.parent.mkdir(parents=True)
            launcher.write_text('old launcher')
            with patch('setup_backend.Path.home', return_value=home), patch.object(setup, 'DATA', home / 'data'):
                setup.install_launcher(backup)
            self.assertEqual((backup / 'simple-reader.desktop').read_text(), 'old entry')
            self.assertEqual((backup / 'simple-reader').read_text(), 'old launcher')
            self.assertIn('data/app/reader.py', launcher.read_text())
            self.assertNotIn('Work/KindleReader', launcher.read_text())
            self.assertTrue(launcher.stat().st_mode & 0o100)
            text = desktop.read_text()
            for command in ('toggle', 'on', 'off'):
                self.assertIn('Exec=simple-reader ' + command, text)
            self.assertIn('Name=Maprisma Narrator', text)


def fake_runtime(base):
    """A temp HOME layout: source/reader (the installed backend: runtime_receipt.py,
    requirements-base.txt), data/app with copies of both as setup leaves them, and data/venv
    with a fake python that records each start in ran.txt. Returns (data, source)."""
    import shutil
    reader = Path(setup.__file__).resolve().parent / 'reader'
    source = base / 'source'; (source / 'reader').mkdir(parents=True)
    data = base / 'data'; (data / 'venv/bin').mkdir(parents=True); (data / 'app').mkdir(parents=True)
    for name in ('runtime_receipt.py', 'requirements-base.txt'):
        shutil.copy2(reader / name, source / 'reader' / name)
        shutil.copy2(reader / name, data / 'app' / name)
    (source / 'maprisma-narrator.desktop').write_text('[Desktop Entry]\n')
    python = data / 'venv/bin/python'
    python.write_text('#!/bin/sh\necho "$@" >> ' + str(base / 'ran.txt') + '\n')
    python.chmod(0o700)
    return data, source


def complete_with(folder, prefix, name='base'):
    """Writes a receipt with the runtime_receipt (and requirements) in `folder`, as setup does."""
    import subprocess, sys
    subprocess.run([sys.executable, '-I', '-c', 'import sys; sys.path.insert(0, sys.argv[1]); import runtime_receipt; '
                    'runtime_receipt.complete(sys.argv[2], sys.argv[3])', str(folder), str(prefix), name], check=True)


def change_requirements(source):
    """An update with new requirements (the copy in data/app stays the old one)."""
    with (source / 'reader/requirements-base.txt').open('a') as lock:
        lock.write('# changed\n')


class ReceiptTests(unittest.TestCase):
    """The private runtime's Python runs only after its receipt is checked against the current
    requirements of the installed backend."""

    def test_receipt_matches_requirements_and_runtime_and_is_read_without_links(self):
        import runtime_receipt as receipt, os, shutil
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); prefix = base / 'venv'; prefix.mkdir()
            self.assertFalse(receipt.verified(prefix, 'base'))                       # missing
            receipt.complete(prefix, 'base')
            self.assertTrue(receipt.verified(prefix, 'base'))                        # valid
            self.assertEqual(receipt.marker(prefix, 'base').stat().st_mode & 0o777, 0o600)
            with patch.object(receipt, 'digest', return_value='0' * 64):
                self.assertFalse(receipt.verified(prefix, 'base'))                   # stale
            other = base / 'other'; shutil.copytree(prefix, other)
            self.assertFalse(receipt.verified(other, 'base'))                        # another runtime
            moved = base / 'receipt'; os.rename(receipt.marker(prefix, 'base'), moved)
            receipt.marker(prefix, 'base').symlink_to(moved)
            self.assertFalse(receipt.verified(prefix, 'base'))                       # linked receipt
            receipt.marker(prefix, 'base').unlink(); os.rename(moved, receipt.marker(prefix, 'base'))
            (base / 'link').symlink_to(prefix)
            self.assertFalse(receipt.verified(base / 'link', 'base'))                # linked runtime
            receipt.marker(prefix, 'base').chmod(0o622)
            self.assertFalse(receipt.verified(prefix, 'base'))                       # writable by others
            receipt.marker(prefix, 'base').chmod(0o600)
            self.assertTrue(receipt.verified(prefix, 'base'))

    def test_installed_reader_checks_against_the_requirements_it_is_given(self):
        import subprocess, sys
        with tempfile.TemporaryDirectory() as folder:
            data, source = fake_runtime(Path(folder))
            complete_with(source / 'reader', data / 'venv')
            code = ('import sys; sys.path.insert(0, sys.argv[1]); import runtime_receipt; '
                    'runtime_receipt.use_env(); '
                    'sys.exit(0 if runtime_receipt.verified(sys.argv[2], "base") else 1)')
            def check(env):
                return subprocess.run([sys.executable, '-I', '-c', code, str(data / 'app'), str(data / 'venv')], env=env).returncode
            env = {'MAPRISMA_NARRATOR_REQUIREMENTS': str(source / 'reader')}
            self.assertEqual(check(env), 0)
            change_requirements(source)
            self.assertEqual(check(env), 1)
            self.assertEqual(check({}), 0)        # only the stale app copy would still match
            # The `check` CLI and direct imports (setup/bridge) ignore any ambient env var and use HERE.
            stale_env = {'MAPRISMA_NARRATOR_REQUIREMENTS': str(data / 'app')}
            cli = subprocess.run([sys.executable, '-I', str(source / 'reader/runtime_receipt.py'),
                                  'check', str(data / 'venv'), 'base'], env=stale_env,
                                 capture_output=True)
            self.assertEqual(cli.returncode, 1)
            direct = subprocess.run([sys.executable, '-I', '-c',
                                     'import sys; sys.path.insert(0, sys.argv[1]); import runtime_receipt; '
                                     'sys.exit(0 if runtime_receipt.verified(sys.argv[2], "base") else 1)',
                                     str(source / 'reader'), str(data / 'venv')], env=stale_env)
            self.assertEqual(direct.returncode, 1)

    def test_open_settings_strips_requirements_env_var(self):
        import os, sys
        sys.path.insert(0, str(Path(setup.__file__).resolve().parent / 'reader'))
        import cosmic_desktop
        with patch.object(cosmic_desktop, 'call', side_effect=RuntimeError('no dbus')), \
             patch.dict(os.environ, {'MAPRISMA_NARRATOR_REQUIREMENTS': '/stale/app'}, clear=False), \
             patch.object(cosmic_desktop.subprocess, 'Popen') as popen:
            self.assertEqual(cosmic_desktop.main(['open-settings']), 0)
            popen.assert_called_once()
            self.assertNotIn('MAPRISMA_NARRATOR_REQUIREMENTS', popen.call_args.kwargs['env'])

    def test_unverified_runtime_is_made_again_never_run(self):
        import runtime_receipt as receipt, sys
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); prefix = base / 'venv'; backups = base / 'backups'
            (prefix / 'bin').mkdir(parents=True); (prefix / 'old.txt').write_text('old')
            calls = []
            def run(argv):
                calls.append(argv)
                if argv[1:3] == ['-m', 'venv']:
                    Path(argv[3], 'bin').mkdir(parents=True)
            receipt.rebuild(prefix, 'base', run, sys.executable, backups)
            self.assertEqual(calls[0], [str(Path(sys.executable).resolve()), '-m', 'venv', str(prefix)])
            self.assertEqual(calls[1][:5], [str(prefix / 'bin/python'), '-m', 'pip', 'install', '-r'])
            self.assertFalse((prefix / 'old.txt').exists())
            self.assertTrue(receipt.verified(prefix, 'base'))
            # A failed or cancelled rebuild puts the previous runtime back, still without a receipt.
            for error in (RuntimeError('pip failed'), SystemExit(130)):
                (prefix / 'keep.txt').write_text('previous'); receipt.marker(prefix, 'base').unlink(missing_ok=True)
                def fail(argv):
                    run(argv)
                    if argv[1:3] == ['-m', 'pip']:
                        raise error
                with self.assertRaises(type(error)):
                    receipt.rebuild(prefix, 'base', fail, sys.executable, backups)
                self.assertEqual((prefix / 'keep.txt').read_text(), 'previous')
                self.assertFalse(receipt.verified(prefix, 'base'))

    def test_setup_rebuilds_a_runtime_without_receipt_and_keeps_a_verified_one(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); data, source = fake_runtime(base)
            common = dict(DATA=data, UNIT=base / 'ocrvox.service', ROOT=source)
            with patch.multiple(setup, **common), patch.object(setup, 'missing_packages', return_value=[]), \
                 patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run') as run, \
                 patch('runtime_receipt.rebuild') as rebuild:
                setup.install('de', backend_only=True)
                rebuild.assert_called_once()                                         # missing: made again
                self.assertFalse((base / 'ran.txt').exists())                        # the old one never ran
                self.assertFalse(any('pip' in map(str, c.args[0]) for c in run.call_args_list))
                rebuild.reset_mock()
                with patch.object(setup, 'runtime_ready', return_value=True):
                    setup.install('de', backend_only=True)
                rebuild.assert_not_called()

    def test_check_command_exit_codes(self):
        import subprocess
        with tempfile.TemporaryDirectory() as folder:
            data, source = fake_runtime(Path(folder))
            check = ['/usr/bin/python3', '-I', str(source / 'reader/runtime_receipt.py'), 'check', str(data / 'venv'), 'base']
            self.assertEqual(subprocess.run(check, capture_output=True).returncode, 1)          # missing
            complete_with(source / 'reader', data / 'venv')
            self.assertEqual(subprocess.run(check, capture_output=True).returncode, 0)          # valid
            change_requirements(source)
            self.assertEqual(subprocess.run(check, capture_output=True).returncode, 1)          # stale
            self.assertEqual(subprocess.run(check[:-1] + ['../base'], capture_output=True).returncode, 2)

    def test_desktop_launcher_runs_the_runtime_only_with_a_receipt_for_the_current_requirements(self):
        import subprocess
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source = fake_runtime(home)
            tools = home / 'tools'; tools.mkdir()
            notify = tools / 'notify-send'   # records the notification instead of showing one
            notify.write_text('#!/bin/sh\necho "$@" >> ' + str(home / 'notified.txt') + '\n'); notify.chmod(0o700)
            backup = home / 'backup'; backup.mkdir()
            with patch('setup_backend.Path.home', return_value=home), patch.object(setup, 'DATA', data), \
                 patch.object(setup, 'ROOT', source):
                setup.install_launcher(backup)
            launcher = home / '.local/bin/simple-reader'
            def start():
                return subprocess.run(['/usr/bin/bash', str(launcher), 'toggle'], env={'PATH': str(tools), 'HOME': str(home)},
                                      capture_output=True).returncode
            self.assertEqual(start(), 1)                                             # missing
            self.assertFalse((home / 'ran.txt').exists())
            self.assertIn('Maprisma Narrator', (home / 'notified.txt').read_text())
            complete_with(source / 'reader', data / 'venv')
            self.assertEqual(start(), 0)                                             # valid
            self.assertIn('reader.py toggle', (home / 'ran.txt').read_text())
            self.assertIn('MAPRISMA_NARRATOR_REQUIREMENTS=' + str(source / 'reader'), launcher.read_text())
            (home / 'ran.txt').unlink()
            change_requirements(source)                                              # updated backend, old app copy
            self.assertEqual(start(), 1)                                             # stale
            self.assertFalse((home / 'ran.txt').exists())

    def test_appimage_setup_checks_the_copies_in_the_app_folder(self):
        with tempfile.TemporaryDirectory() as folder:
            data, source = fake_runtime(Path(folder))
            with patch.object(setup, 'DATA', data), patch.object(setup, 'ROOT', source), \
                 patch.dict('os.environ', {'APPDIR': str(Path(folder))}):
                self.assertEqual(setup.requirements_dir(), str(data / 'app'))
            with patch.object(setup, 'DATA', data), patch.object(setup, 'ROOT', source), \
                 patch.dict('os.environ', {'APPDIR': '/tmp/.mount_other'}):
                self.assertEqual(setup.requirements_dir(), str(source / 'reader'))

    def test_setup_refuses_a_backend_path_that_would_need_quoting(self):
        with patch.object(setup, 'ROOT', Path('/home/u/my apps/backend')), patch.object(setup, 'run') as run, \
             patch.dict('os.environ', {}, clear=False) as env:
            env.pop('APPDIR', None)
            with self.assertRaises(RuntimeError):
                setup.install('en')
            run.assert_not_called()

    def test_setup_removes_the_old_unchecked_kokoro_launcher(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source = fake_runtime(home)
            old = home / '.local/bin/kindle-kokoro-tts'; old.parent.mkdir(parents=True)
            old.write_text('#!' + str(data / 'venv/bin/python') + '\n# Managed by ubruckhaus.simple-reader\nimport runpy\n')
            backup = home / 'backup'; backup.mkdir()
            with patch('setup_backend.Path.home', return_value=home), patch.object(setup, 'DATA', data), \
                 patch.object(setup, 'ROOT', source):
                setup.install_launcher(backup)                   # also on a backend-only setup
                self.assertFalse(old.exists())
                self.assertIn('Managed by ubruckhaus', (backup / 'kindle-kokoro-tts').read_text())
                old.write_text('#!/bin/sh\necho my own tool\n')  # not ours: kept
                setup.install_launcher(backup)
                self.assertTrue(old.exists())

    def test_piper_runtime_is_made_again_without_a_receipt(self):
        import importlib
        install_piper = importlib.import_module('install_piper')
        with tempfile.TemporaryDirectory() as folder:
            data = Path(folder); (data / 'piper-runtime/bin').mkdir(parents=True); (data / 'piper-runtime/bin/python').write_text('')
            with patch('runtime_receipt.rebuild', side_effect=RuntimeError('stop here')) as rebuild:
                with self.assertRaisesRegex(RuntimeError, 'stop here'):
                    install_piper.install(data, 'nl', Mock(), Mock())
            rebuild.assert_called_once()
            self.assertEqual(rebuild.call_args.args[1], 'piper')

    def test_service_condition_checks_the_receipt_against_the_current_requirements(self):
        import shlex, subprocess
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); home = base / 'home'; data, source = fake_runtime(home)
            (source / 'reader/reader.py').write_text('x')
            unit = base / 'ocrvox.service'
            with patch.object(setup, 'DATA', base / 'data2'), patch.object(setup, 'UNIT', unit), patch.object(setup, 'ROOT', source), \
                 patch.object(setup, 'missing_packages', return_value=[]), patch.object(setup, 'runtime_ready', return_value=True), \
                 patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run'):
                setup.install('de', backend_only=True)
                command = setup.check_command()
            self.assertIn(str(source / 'reader/runtime_receipt.py'), command)
            self.assertTrue((base / 'data2/app/requirements-base.txt').is_file())     # copied for AppImage setups
            override = (base / 'ocrvox.service.d/read-aloud-runtime.conf').read_text()
            for text in (unit.read_text(), override):
                self.assertIn('ExecCondition=' + command + '\n', text)
                self.assertLess(text.index('ExecCondition=/'), text.index('ExecStart=%h'))
            self.assertIn('ExecCondition=\nExecCondition=/', override)
            self.assertIn('Environment=MAPRISMA_NARRATOR_REQUIREMENTS=' + str(source / 'reader') + '\n', override)
            (home / '.local/share').mkdir(parents=True); (home / '.local/share/kindle-reader').symlink_to(data)
            argv = shlex.split(command.replace('%h', str(home)))
            self.assertEqual(subprocess.run(argv, capture_output=True).returncode, 1)
            complete_with(source / 'reader', data / 'venv')
            self.assertEqual(subprocess.run(argv, capture_output=True).returncode, 0)
            change_requirements(source)
            self.assertEqual(subprocess.run(argv, capture_output=True).returncode, 1)

    def test_changed_requirements_alone_ask_for_setup(self):
        import shutil
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); source = base / 'source/reader'; app = base / 'app'
            source.mkdir(parents=True); app.mkdir()
            for name, text in (('reader.py', 'code'), ('requirements-piper.txt', 'piper-tts==1.8.0')):
                (source / name).write_text(text); shutil.copy2(source / name, app / name)
            self.assertTrue(bridge._matches_installed(source, app))
            (source / 'requirements-piper.txt').write_text('piper-tts==1.9.0')
            self.assertFalse(bridge._matches_installed(source, app))

    def test_bridge_starts_the_service_only_with_a_current_receipt(self):
        import runtime_receipt as receipt
        with tempfile.TemporaryDirectory() as folder:
            data, _ = fake_runtime(Path(folder))
            with patch.object(setup, 'DATA', data), patch('bridge.socket.socket') as socket, \
                 patch('bridge.subprocess.run') as start, patch('bridge.time.sleep'):
                client = socket.return_value.__enter__.return_value
                client.connect.side_effect = ConnectionRefusedError()
                with self.assertRaises(ValueError):                                  # missing
                    bridge.request({'command': 'on'})
                start.assert_not_called()
                with patch.object(bridge, 'setup_state', return_value={'busy': False}), \
                     patch.object(bridge, 'readiness', return_value={'backend_ready': False, 'missing_packages': []}), \
                     patch('bridge.Path.exists', return_value=True):
                    state = bridge.request({'command': 'status'})
                self.assertFalse(state['enabled'])
                start.assert_not_called()
                receipt.complete(data / 'venv', 'base')                              # valid
                client.connect.side_effect = [ConnectionRefusedError(), None]
                client.recv.return_value = b'{"enabled":true}\n'
                self.assertTrue(bridge.socket_request({'command': 'on'})['enabled'])
                start.assert_called_once()
                start.reset_mock()
                with patch.object(receipt, 'digest', return_value='0' * 64):         # stale
                    client.connect.side_effect = ConnectionRefusedError()
                    with self.assertRaises(ValueError):
                        bridge.socket_request({'command': 'on'})
                start.assert_not_called()


OLD_LAUNCHER = '#!/usr/bin/env bash\n# Managed by ubruckhaus.simple-reader (Maprisma Narrator)\nexec {python} {reader} "$@"\n'  # 1.4.2 and earlier
OLD_UNIT = """# Managed by ubruckhaus.simple-reader (Maprisma Narrator)
[Unit]
Description=Maprisma Narrator OCR and speech
[Service]
Type=simple
ExecStart=%h/.local/share/kindle-reader/venv/bin/python %h/.local/share/kindle-reader/app/reader.py
Restart=on-failure
"""  # 1.4.2 and earlier: no condition
OLD_OVERRIDE = """# Managed by ubruckhaus.simple-reader (Maprisma Narrator)
[Service]
ExecStart=
ExecStart=%h/.local/share/kindle-reader/venv/bin/python %h/.local/share/kindle-reader/app/reader.py
Environment=QWEN_TTS_MODEL_DIR=/models/qwen
"""
PLUGIN_LAUNCHER = '#!/usr/bin/env bash\n# Managed by ubruckhaus.simple-reader\nexec /x/python /x/reader.py "$@"\n'


class MigrationTests(unittest.TestCase):
    """After an update without setup, no entry point of an earlier release starts the runtime's
    Python before the receipt check (migrate(): applet/tray start and every bridge request)."""

    def old_install(self, home, override=True):
        data, source = fake_runtime(home)
        (source / 'reader/reader.py').write_text('x')
        bin_dir = home / '.local/bin'; bin_dir.mkdir(parents=True)
        launcher = bin_dir / 'simple-reader'
        launcher.write_text(OLD_LAUNCHER.format(python=data / 'venv/bin/python', reader=data / 'app/reader.py'))
        launcher.chmod(0o755)
        kokoro = bin_dir / 'kindle-kokoro-tts'
        kokoro.write_text('#!' + str(data / 'venv/bin/python') + '\n# Managed by ubruckhaus.simple-reader\nimport sys, runpy\n')
        kokoro.chmod(0o755)
        unit = home / '.config/systemd/user/ocrvox.service'; unit.parent.mkdir(parents=True)
        unit.write_text(OLD_UNIT)
        if override:
            (unit.parent / 'ocrvox.service.d').mkdir()
            (unit.parent / 'ocrvox.service.d/read-aloud-runtime.conf').write_text(OLD_OVERRIDE)
        return data, source, launcher, kokoro, unit

    def migrate(self, home, data, source, unit, codes=None, appdir=None, sync_app=False):
        codes = list(codes or [])
        def systemctl(argv, **kwargs):
            return Mock(returncode=codes.pop(0) if codes else 0)
        with patch('setup_backend.Path.home', return_value=home), patch.object(setup, 'DATA', data), \
             patch.object(setup, 'ROOT', source), patch.object(setup, 'UNIT', unit), \
             patch('setup_backend.subprocess.run', side_effect=systemctl) as run, \
             patch.dict('os.environ') as env:
            env.pop('APPDIR', None)
            if appdir:
                env['APPDIR'] = str(appdir)
            return setup.migrate(sync_app=sync_app), [c.args[0][2:] for c in run.call_args_list]

    def start(self, home, launcher):
        import subprocess
        tools = home / 'tools'; tools.mkdir(exist_ok=True)
        notify = tools / 'notify-send'
        notify.write_text('#!/bin/sh\necho "$@" >> ' + str(home / 'notified.txt') + '\n'); notify.chmod(0o700)
        return subprocess.run(['/usr/bin/bash', str(launcher), 'toggle'], env={'PATH': str(tools), 'HOME': str(home)},
                              capture_output=True).returncode

    def test_old_launchers_and_service_are_put_under_the_check_without_starting_anything(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            override = unit.with_name('ocrvox.service.d') / 'read-aloud-runtime.conf'
            changed, calls = self.migrate(home, data, source, unit)
            self.assertEqual(changed, ['simple-reader', 'kindle-kokoro-tts', 'read-aloud-runtime.conf'])
            # systemd reads the new definition; the old reader (no receipt) is stopped, never started.
            self.assertEqual(calls, [['daemon-reload'], ['stop', 'ocrvox.service']])
            self.assertEqual(unit.read_text(), OLD_UNIT)                   # the unit stays, the drop-in overrides it
            text = override.read_text()
            self.assertIn('ExecCondition=\nExecCondition=/usr/bin/python3 -I ' + str(source / 'reader/runtime_receipt.py') + ' check ', text)
            self.assertIn('ExecStart=\nExecStart=%h/', text)
            self.assertIn('Environment=QWEN_TTS_MODEL_DIR=/models/qwen\n', text)
            self.assertEqual(override.stat().st_mode & 0o777, 0o600)
            self.assertFalse(kokoro.exists())
            backups = list((data / 'backups').iterdir())
            self.assertEqual(len(backups), 1)
            for name in ('simple-reader', 'kindle-kokoro-tts', 'read-aloud-runtime.conf'):
                self.assertEqual((backups[0] / name).stat().st_mode & 0o777, 0o600)    # not runnable
            self.assertEqual((backups[0] / 'read-aloud-runtime.conf').read_text(), OLD_OVERRIDE)
            # The rewritten launcher (target of the desktop entry and shortcuts) checks first.
            self.assertIn('if ! /usr/bin/python3 -I ' + str(source / 'reader/runtime_receipt.py') + ' check ' + str(data / 'venv') + ' base; then',
                          launcher.read_text())
            self.assertEqual(self.start(home, launcher), 1)
            self.assertFalse((home / 'ran.txt').exists())
            complete_with(source / 'reader', data / 'venv')
            self.assertEqual(self.start(home, launcher), 0)
            self.assertIn('reader.py toggle', (home / 'ran.txt').read_text())
            # Done once: with a current receipt the next run changes nothing and calls nothing.
            self.assertEqual(self.migrate(home, data, source, unit), ([], []))

    def test_an_old_unit_without_drop_in_gets_one_and_a_verified_reader_keeps_running(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home, override=False)
            complete_with(source / 'reader', data / 'venv')
            changed, calls = self.migrate(home, data, source, unit)
            self.assertIn('read-aloud-runtime.conf', changed)
            self.assertEqual(calls, [['daemon-reload']])                       # receipt current: no stop
            self.assertIn('ExecCondition=/usr/bin/python3 -I ', (unit.parent / 'ocrvox.service.d/read-aloud-runtime.conf').read_text())

    def test_a_reader_without_a_current_receipt_is_stopped_even_when_nothing_changes(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            complete_with(source / 'reader', data / 'venv')
            self.migrate(home, data, source, unit)
            self.assertEqual(self.migrate(home, data, source, unit), ([], []))
            import runtime_receipt, subprocess
            with patch.object(runtime_receipt, 'digest', return_value='0' * 64):   # an update with new requirements
                self.assertEqual(self.migrate(home, data, source, unit), ([], [['stop', 'ocrvox.service']]))
                # An inactive or unloaded unit (exit 5) is fine; another failure is not.
                self.assertEqual(self.migrate(home, data, source, unit, codes=[5]), ([], [['stop', 'ocrvox.service']]))
                with self.assertRaises(subprocess.CalledProcessError):
                    self.migrate(home, data, source, unit, codes=[1])

    def test_files_without_this_apps_marker_are_left_alone(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            override = unit.with_name('ocrvox.service.d') / 'read-aloud-runtime.conf'
            launcher.write_text(PLUGIN_LAUNCHER)                               # the Omarchy plugin's
            kokoro.write_text('#!/bin/sh\necho my own tool\n')
            plugin_drop_in = '# Managed by ubruckhaus.simple-reader\n[Service]\nExecStart=\nExecStart=/plugin\n'
            override.write_text(plugin_drop_in)                                # the plugin's drop-in governs
            self.assertEqual(self.migrate(home, data, source, unit), ([], []))
            self.assertEqual(launcher.read_text(), PLUGIN_LAUNCHER)
            self.assertTrue(kokoro.exists())
            self.assertEqual(override.read_text(), plugin_drop_in)
            override.unlink()
            unit.write_text('[Service]\nExecStart=/unrelated/program\n')       # someone else's unit
            self.assertEqual(self.migrate(home, data, source, unit), ([], []))
            self.assertFalse(override.exists())
            # Links are not read or written through: a launcher, a drop-in, a drop-in folder.
            target = home / 'elsewhere'; target.write_text(OLD_LAUNCHER)
            launcher.unlink(); launcher.symlink_to(target)
            unit.write_text(OLD_UNIT)
            override.symlink_to(home / 'elsewhere-drop-in'); (home / 'elsewhere-drop-in').write_text(OLD_OVERRIDE)
            self.assertEqual(self.migrate(home, data, source, unit), ([], []))
            self.assertEqual(target.read_text(), OLD_LAUNCHER)
            self.assertEqual((home / 'elsewhere-drop-in').read_text(), OLD_OVERRIDE)
            override.unlink(); override.parent.rmdir()
            (home / 'drop-ins').mkdir(); (home / 'drop-ins/read-aloud-runtime.conf').write_text(OLD_OVERRIDE)
            override.parent.symlink_to(home / 'drop-ins')
            self.assertEqual(self.migrate(home, data, source, unit), ([], []))
            self.assertEqual((home / 'drop-ins/read-aloud-runtime.conf').read_text(), OLD_OVERRIDE)

    def test_a_failed_reload_restores_the_old_drop_in_so_the_next_run_retries(self):
        import subprocess
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            override = unit.with_name('ocrvox.service.d') / 'read-aloud-runtime.conf'
            with self.assertRaises(subprocess.CalledProcessError):
                self.migrate(home, data, source, unit, codes=[1])
            self.assertEqual(override.read_text(), OLD_OVERRIDE)
            changed, calls = self.migrate(home, data, source, unit)
            self.assertIn('read-aloud-runtime.conf', changed)
            self.assertIn(['daemon-reload'], calls)

    def test_running_setup_keeps_the_lock_and_nothing_is_read_meanwhile(self):
        import fcntl, os
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            lock = os.open(data / 'setup.lock', os.O_RDWR | os.O_CREAT, 0o600)
            try:
                fcntl.flock(lock, fcntl.LOCK_EX)
                with patch.object(setup, 'read_own', side_effect=AssertionError('read before the lock')), \
                     self.assertRaises(setup.Busy):
                    self.migrate(home, data, source, unit)
            finally:
                os.close(lock)
            self.assertIn('exec ' + str(data / 'venv/bin/python'), launcher.read_text())

    def test_a_backend_path_that_needs_quoting_gets_entry_points_that_never_start(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            moved = home / 'my apps'; source.rename(moved)
            self.migrate(home, data, moved, unit)
            text = (unit.with_name('ocrvox.service.d') / 'read-aloud-runtime.conf').read_text()
            self.assertIn('ExecCondition=\nExecCondition=/usr/bin/false\n', text)
            self.assertNotIn('my apps', text)
            complete_with(moved / 'reader', data / 'venv')
            self.assertEqual(self.start(home, launcher), 1)
            self.assertFalse((home / 'ran.txt').exists())

    def test_a_launcher_in_another_interface_language_is_current(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            self.migrate(home, data, source, unit)
            launcher.write_text(launcher.read_text().replace('Reader did not become ready', 'Das Leseprogramm'))
            self.assertNotIn('simple-reader', self.migrate(home, data, source, unit)[0])

    def test_an_appimage_with_new_requirements_leaves_entry_points_that_never_start(self):
        import runtime_receipt
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            override = unit.with_name('ocrvox.service.d') / 'read-aloud-runtime.conf'
            complete_with(source / 'reader', data / 'venv')
            self.migrate(home, data, source, unit, appdir=source)              # set up from the earlier AppImage
            self.assertIn('MAPRISMA_NARRATOR_REQUIREMENTS=' + str(data / 'app'), launcher.read_text())
            self.assertEqual(self.start(home, launcher), 0)                    # DATA/app copies match the receipt
            (home / 'ran.txt').unlink()
            with patch.object(runtime_receipt, 'digest', return_value='0' * 64):   # the new AppImage's requirements
                changed, calls = self.migrate(home, data, source, unit, appdir=source)
            self.assertEqual(changed, ['simple-reader', 'read-aloud-runtime.conf'])
            self.assertEqual(calls, [['daemon-reload'], ['stop', 'ocrvox.service']])
            self.assertIn('ExecCondition=\nExecCondition=/usr/bin/false\n', override.read_text())
            # The old DATA/app copies still match the old receipt, but nothing starts until setup.
            self.assertEqual(self.start(home, launcher), 1)
            self.assertFalse((home / 'ran.txt').exists())

    def test_an_appimage_never_repoints_another_installations_entry_points(self):
        import runtime_receipt
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            override = unit.with_name('ocrvox.service.d') / 'read-aloud-runtime.conf'
            complete_with(source / 'reader', data / 'venv')
            self.migrate(home, data, source, unit)                             # install.sh: checked against its backend
            before = launcher.read_text(), override.read_text()
            self.assertIn('MAPRISMA_NARRATOR_REQUIREMENTS=' + str(source / 'reader'), before[0])
            self.assertEqual(self.migrate(home, data, source, unit, appdir=source), ([], []))
            with patch.object(runtime_receipt, 'digest', return_value='0' * 64):   # unverified for the AppImage
                self.assertEqual(self.migrate(home, data, source, unit, appdir=source), ([], [['stop', 'ocrvox.service']]))
            self.assertEqual((launcher.read_text(), override.read_text()), before)

    def test_install_sh_migrates_right_after_installing_the_backend(self):
        script = (Path(setup.__file__).resolve().parent.parent / 'install.sh').read_text()
        installed = script.index('mv "$data/maprisma-narrator/backend.new" "$data/maprisma-narrator/backend"')
        migration = script.index('if ! /usr/bin/python3 -I -B "$data/maprisma-narrator/backend/setup_backend.py" --migrate --sync-app; then')
        self.assertLess(installed, migration)
        self.assertLess(migration, script.index('"$flutter" build linux'))
        self.assertIn('exit 1', script[migration:script.index('fi', migration)])

    def test_sync_app_refreshes_verified_installation_without_needing_setup_again(self):
        import runtime_receipt
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data, source, launcher, kokoro, unit = self.old_install(home)
            complete_with(source / 'reader', data / 'venv')
            self.migrate(home, data, source, unit)
            # Simulate an update that edits reader.py while requirements-base.txt stays unchanged.
            (source / 'reader/reader.py').write_text('updated reader code\n')
            self.assertFalse(bridge._matches_installed(source / 'reader', data / 'app'))
            changed, calls = self.migrate(home, data, source, unit, sync_app=True)
            self.assertEqual(changed, ['app'])
            self.assertEqual(calls, [['stop', 'ocrvox.service']])
            self.assertEqual((data / 'app/reader.py').read_text(), 'updated reader code\n')
            self.assertTrue(bridge._matches_installed(source / 'reader', data / 'app'))
            # Running sync again is a no-op (no stop, no backup).
            self.assertEqual(self.migrate(home, data, source, unit, sync_app=True), ([], []))
            # If requirements changed (unverified), sync_app never refreshes DATA/app.
            (source / 'reader/reader.py').write_text('needs new deps\n')
            with patch.object(runtime_receipt, 'digest', return_value='0' * 64):
                changed, calls = self.migrate(home, data, source, unit, sync_app=True)
            self.assertEqual(changed, [])
            self.assertEqual(calls, [['stop', 'ocrvox.service']])
            self.assertEqual((data / 'app/reader.py').read_text(), 'updated reader code\n')
            # From an AppImage, sync_app never overwrites another installation's DATA/app.
            self.assertEqual(self.migrate(home, data, source, unit, appdir=source, sync_app=True), ([], []))
            self.assertEqual((data / 'app/reader.py').read_text(), 'updated reader code\n')
            # A symlinked DATA/app is refused.
            real_app = home / 'elsewhere-app'; real_app.mkdir()
            (real_app / 'reader.py').write_text('untouched\n')
            import shutil
            shutil.rmtree(data / 'app')
            (data / 'app').symlink_to(real_app)
            self.assertEqual(self.migrate(home, data, source, unit, sync_app=True), ([], []))
            self.assertEqual((real_app / 'reader.py').read_text(), 'untouched\n')

    def test_bridge_migrates_before_it_can_reach_or_start_the_reader(self):
        with patch.object(bridge, 'migrate', side_effect=RuntimeError('read-only')), \
             patch.object(bridge, 'socket_request') as socket_request, patch('bridge.subprocess') as subprocess:
            subprocess.SubprocessError = Exception
            for command in ('on', 'toggle', 'status', 'setup'):
                with self.assertRaisesRegex(ValueError, 'runtime check: read-only'):
                    bridge.request({'command': command})
            socket_request.assert_not_called()
            subprocess.Popen.assert_not_called()
            subprocess.run.assert_not_called()

    def test_bridge_fails_closed_while_the_setup_lock_is_held(self):
        with patch.object(bridge, 'migrate', side_effect=setup.Busy()), \
             patch.object(bridge, 'socket_request') as socket_request, patch('bridge.subprocess.Popen') as spawn:
            with patch.object(bridge, 'setup_state', return_value={'busy': False}):
                for command in ('on', 'status', 'setup'):
                    with self.assertRaisesRegex(ValueError, 'in progress'):
                        bridge.request({'command': command})
            # Setup itself holds the lock: its progress is still shown, the reader never asked.
            with patch.object(bridge, 'setup_state', return_value={'busy': True, 'message': 'Installing', 'phase': 'runtime'}), \
                 patch.object(bridge, 'readiness', return_value={'backend_ready': False, 'missing_packages': []}), \
                 patch('bridge.Path.read_text', side_effect=OSError):
                state = bridge.request({'command': 'status'})
                self.assertTrue(state['setup_busy'])
                with self.assertRaisesRegex(ValueError, 'Wait for setup'):
                    bridge.request({'command': 'on'})
            socket_request.assert_not_called()
            spawn.assert_not_called()

    def test_bridge_checks_the_receipt_before_it_talks_to_a_running_reader(self):
        with tempfile.TemporaryDirectory() as folder:
            data, _ = fake_runtime(Path(folder))
            with patch.object(setup, 'DATA', data), patch('bridge.socket.socket') as socket, patch('bridge.subprocess.run') as start:
                with self.assertRaisesRegex(ValueError, 'Run setup'):
                    bridge.socket_request({'command': 'status'})
                socket.assert_not_called()                                    # not even connected
                start.assert_not_called()

    def test_applet_and_tray_start_run_the_migration_with_the_system_python(self):
        import subprocess
        root = Path(setup.__file__).resolve().parent
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); launcher = home / '.local/bin/simple-reader'; launcher.parent.mkdir(parents=True)
            launcher.write_text(OLD_LAUNCHER.format(python='/x/python', reader='/x/reader.py'))
            result = subprocess.run(['/usr/bin/python3', '-I', '-B', str(root / 'setup_backend.py'), '--migrate'],
                                    env={'HOME': str(home), 'PATH': '/nonexistent'}, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('runtime_receipt.py check', launcher.read_text())
            self.assertFalse((home / '.local/share/kindle-reader/setup-progress.json').exists())


class ClipboardTests(unittest.TestCase):
    """Text fields never read the clipboard; explicit paste reads it bounded."""

    def test_bounded_runner_stops_endless_and_silent_helpers(self):
        import time
        self.assertEqual(bridge.run_bounded(['printf', 'ok'], 100, 3), (0, b'ok'))
        with self.assertRaises(ValueError):
            bridge.run_bounded(['yes'], 64 * 1024, 5)                 # streaming owner
        start = time.monotonic()
        with self.assertRaises(TimeoutError):
            bridge.run_bounded(['sleep', '30'], 1024, 1)             # owner that never answers
        self.assertLess(time.monotonic() - start, 4)

    def test_paste_reads_plain_text_only_and_cleans_it(self):
        def fake(args, limit, timeout):
            if '--list-types' in args:
                return 0, b'image/png\ntext/plain;charset=utf-8\n'
            self.assertEqual(args[-1], 'text/plain;charset=utf-8')
            self.assertLessEqual(limit, 8 * 1024)
            self.assertLessEqual(timeout, 2)
            return 0, b'sk-token\r\n\x1b[31mred'
        with patch('bridge.run_bounded', side_effect=fake):
            self.assertEqual(bridge.request({'command': 'paste'}), {'clipboard': 'sk-token[31mred'})

    def test_paste_without_text_or_too_large(self):
        with patch('bridge.run_bounded', return_value=(0, b'image/png\n')):
            self.assertEqual(bridge.read_clipboard(), {'clipboard': ''})
        with patch('bridge.run_bounded', return_value=(1, b'')):
            self.assertEqual(bridge.read_clipboard(), {'clipboard': ''})   # empty clipboard
        calls = iter([(0, b'text/plain\n')])
        def too_large(args, limit, timeout):
            if '--list-types' in args:
                return next(calls)
            raise ValueError('too large')
        with patch('bridge.run_bounded', side_effect=too_large), self.assertRaisesRegex(ValueError, '8 KiB'):
            bridge.read_clipboard()

    def test_no_qt_text_inputs_in_the_shell_ui(self):
        import re
        root = Path(__file__).resolve().parent.parent
        for qml in list(root.glob('*.qml')) + list((root / 'native').rglob('*.qml')):
            code = re.sub(r'//[^\n]*', '', qml.read_text())
            for pattern in (r'\bTextInput\s*\{', r'\bTextEdit\s*\{', r'\bTextArea\s*\{', r'QQC\.TextField', r'editable:\s*true'):
                self.assertIsNone(re.search(pattern, code), f'{qml.name}: {pattern}')
