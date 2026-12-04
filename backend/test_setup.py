import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
import setup_backend as setup
import bridge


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
    """A temp HOME layout: data/venv with a fake python that records each start in ran.txt,
    data/app with runtime_receipt.py and requirements-base.txt as setup copies them."""
    import shutil
    reader = Path(setup.__file__).resolve().parent / 'reader'
    data = base / 'data'; (data / 'venv/bin').mkdir(parents=True); (data / 'app').mkdir(parents=True)
    for name in ('runtime_receipt.py', 'requirements-base.txt'):
        shutil.copy2(reader / name, data / 'app' / name)
    python = data / 'venv/bin/python'
    python.write_text('#!/bin/sh\necho "$@" >> ' + str(base / 'ran.txt') + '\n')
    python.chmod(0o700)
    return data


def complete_with_app_copy(data, name='base', prefix=None):
    """Writes a receipt with the installed copy of runtime_receipt (data/app), as setup leaves it."""
    import subprocess, sys
    subprocess.run([sys.executable, '-I', '-c', 'import sys; sys.path.insert(0, sys.argv[1]); import runtime_receipt; '
                    'runtime_receipt.complete(sys.argv[2], sys.argv[3])', str(data / 'app'), str(prefix or data / 'venv'), name],
                   check=True)


class ReceiptTests(unittest.TestCase):
    """The private runtime's Python runs only after its receipt is checked."""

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
            # A failed rebuild puts the previous runtime back, still without a receipt.
            (prefix / 'keep.txt').write_text('previous'); receipt.marker(prefix, 'base').unlink()
            def fail(argv):
                run(argv)
                if argv[1:3] == ['-m', 'pip']:
                    raise RuntimeError('pip failed')
            with self.assertRaises(RuntimeError):
                receipt.rebuild(prefix, 'base', fail, sys.executable, backups)
            self.assertEqual((prefix / 'keep.txt').read_text(), 'previous')
            self.assertFalse(receipt.verified(prefix, 'base'))

    def test_setup_rebuilds_a_runtime_without_receipt_and_keeps_a_verified_one(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); data = fake_runtime(base); source = base / 'source'
            (source / 'reader').mkdir(parents=True)
            common = dict(DATA=data, UNIT=base / 'ocrvox.service', ROOT=source)
            with patch.multiple(setup, **common), patch.object(setup, 'missing_packages', return_value=[]), \
                 patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run') as run, \
                 patch('runtime_receipt.rebuild') as rebuild:
                setup.install('de', backend_only=True)
                rebuild.assert_called_once()                                         # missing: made again
                self.assertFalse((base / 'ran.txt').exists())                        # the old one never ran
                self.assertFalse(any('pip' in map(str, c.args[0]) for c in run.call_args_list))
                rebuild.reset_mock()
                complete_with_app_copy(data)
                with patch.object(setup, 'runtime_ready', return_value=True):
                    setup.install('de', backend_only=True)
                rebuild.assert_not_called()

    def test_check_command_exit_codes(self):
        import subprocess
        with tempfile.TemporaryDirectory() as folder:
            data = fake_runtime(Path(folder))
            check = ['/usr/bin/python3', '-I', str(data / 'app/runtime_receipt.py'), 'check', str(data / 'venv'), 'base']
            self.assertEqual(subprocess.run(check, capture_output=True).returncode, 1)          # missing
            complete_with_app_copy(data)
            self.assertEqual(subprocess.run(check, capture_output=True).returncode, 0)          # valid
            with (data / 'app/requirements-base.txt').open('a') as lock:
                lock.write('# changed\n')
            self.assertEqual(subprocess.run(check, capture_output=True).returncode, 1)          # stale
            self.assertEqual(subprocess.run(check[:-1] + ['../base'], capture_output=True).returncode, 2)

    def test_desktop_launcher_runs_the_runtime_only_with_a_current_receipt(self):
        import subprocess
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data = fake_runtime(home)
            tools = home / 'tools'; tools.mkdir()
            notify = tools / 'notify-send'   # records the notification instead of showing one
            notify.write_text('#!/bin/sh\necho "$@" >> ' + str(home / 'notified.txt') + '\n'); notify.chmod(0o700)
            backup = home / 'backup'; backup.mkdir()
            with patch('setup_backend.Path.home', return_value=home), patch.object(setup, 'DATA', data):
                setup.install_launcher(backup)
            launcher = home / '.local/bin/simple-reader'
            def start():
                return subprocess.run(['/usr/bin/bash', str(launcher), 'toggle'], env={'PATH': str(tools), 'HOME': str(home)},
                                      capture_output=True).returncode
            self.assertEqual(start(), 1)                                             # missing
            self.assertFalse((home / 'ran.txt').exists())
            self.assertIn('Maprisma Narrator', (home / 'notified.txt').read_text())
            complete_with_app_copy(data)
            self.assertEqual(start(), 0)                                             # valid
            self.assertIn('reader.py toggle', (home / 'ran.txt').read_text())
            (home / 'ran.txt').unlink()
            with (data / 'app/requirements-base.txt').open('a') as lock:
                lock.write('# changed\n')
            self.assertEqual(start(), 1)                                             # stale
            self.assertFalse((home / 'ran.txt').exists())

    def test_kokoro_launcher_runs_the_runtime_only_with_a_current_receipt(self):
        import importlib, subprocess
        install_kokoro = importlib.import_module('install_kokoro')
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder); data = fake_runtime(home)
            source = data / 'app/install_kokoro.py'; source.write_text('')
            with patch.object(install_kokoro, '__file__', str(source)), patch('install_kokoro.Path.home', return_value=home), \
                 patch.object(install_kokoro.sys, 'prefix', str(data / 'venv')), \
                 patch.object(install_kokoro.sys, 'executable', str(data / 'venv/bin/python')):
                install_kokoro.write_launcher()
            launcher = home / '.local/bin/kindle-kokoro-tts'
            def start():
                return subprocess.run(['/usr/bin/bash', str(launcher), '-m', 'x'], env={'PATH': '/nonexistent'},
                                      capture_output=True).returncode
            self.assertEqual(start(), 1)                                             # missing
            self.assertFalse((home / 'ran.txt').exists())
            complete_with_app_copy(data)
            self.assertEqual(start(), 0)                                             # valid
            self.assertIn('kokoro_tts.py -m x', (home / 'ran.txt').read_text())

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

    def test_service_condition_checks_the_receipt_before_the_runtime(self):
        import shlex, subprocess
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder); source = base / 'source'
            (source / 'reader').mkdir(parents=True); (source / 'reader/reader.py').write_text('x')
            (source / 'reader/requirements-base.txt').write_text('locked')
            unit = base / 'ocrvox.service'
            with patch.object(setup, 'DATA', base / 'data'), patch.object(setup, 'UNIT', unit), patch.object(setup, 'ROOT', source), \
                 patch.object(setup, 'missing_packages', return_value=[]), patch.object(setup, 'runtime_ready', return_value=True), \
                 patch.object(setup, 'report'), patch.object(setup, 'install_launcher'), patch.object(setup, 'run'):
                setup.install('de', backend_only=True)
            self.assertEqual((base / 'data/app/requirements-base.txt').read_text(), 'locked')   # the check finds it
            override = (base / 'ocrvox.service.d/read-aloud-runtime.conf').read_text()
            for text in (unit.read_text(), override):
                self.assertIn('ExecCondition=' + setup.CHECK + '\n', text)
                self.assertLess(text.index('ExecCondition=/'), text.index('ExecStart=%h'))
            self.assertIn('ExecCondition=\nExecCondition=/', override)
            home = base / 'home'; data = fake_runtime(home)
            (home / '.local/share').mkdir(parents=True); (home / '.local/share/kindle-reader').symlink_to(data)
            command = shlex.split(setup.CHECK.replace('%h', str(home)))
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 1)
            complete_with_app_copy(data)
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 0)

    def test_bridge_starts_the_service_only_with_a_current_receipt(self):
        import runtime_receipt as receipt
        with tempfile.TemporaryDirectory() as folder:
            data = fake_runtime(Path(folder))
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
