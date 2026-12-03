import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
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
        with patch('bridge.socket.socket') as socket, patch('bridge.subprocess.run') as start, patch('bridge.time.sleep'):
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
