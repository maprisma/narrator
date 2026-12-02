import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
import kokoro_updates as updates


class ModelUpdateTests(unittest.TestCase):
    def test_official_german_metadata_supplies_pinned_revision_and_checksums(self):
        names = ['kokoro-martin.onnx', 'voices-martin.npz']
        data = dict(sha='a'*40, siblings=[dict(rfilename=name, lfs=dict(sha256='b'*64)) for name in names])
        with patch('kokoro_updates.metadata', return_value=data):
            revision, assets = updates.upstream('de')
        self.assertEqual(revision, 'a'*40)
        self.assertTrue(all('/resolve/' + revision + '/' in a[1] for a in assets))

    def test_missing_checksum_does_not_enable_unverified_update(self):
        data = dict(sha='a'*40, siblings=[dict(rfilename='kokoro-martin.onnx')])
        with patch('kokoro_updates.metadata', return_value=data):
            with self.assertRaisesRegex(ValueError, 'checksum'):
                updates.upstream('de')

    def test_standard_release_checksums_required_for_new_assets(self):
        data = dict(tag_name='model-files-v1.1', assets=[dict(name=a[0], digest=None) for a in updates.ASSETS['en']])
        with patch('kokoro_updates.metadata', return_value=[data]):
            with self.assertRaisesRegex(ValueError, 'checksum'):
                updates.upstream('en')

    def test_default_models_report_up_to_date_by_content(self):
        with tempfile.TemporaryDirectory() as folder:
            paths=[Path(folder)/name for name in ('model', 'voice')]
            for path in paths: path.write_bytes(b'known')
            digest=hashlib.sha256(b'known').hexdigest()
            assets=[(p.name,'https://example.test/',digest) for p in paths]
            with patch('kokoro_updates.upstream', return_value=('revision',assets)), patch('kokoro_updates.model_paths', return_value=paths):
                self.assertFalse(updates.check('de')['available'])
                paths[0].write_bytes(b'old')
                self.assertTrue(updates.check('de')['available'])

    def test_failed_second_download_keeps_previous_active_pair(self):
        with tempfile.TemporaryDirectory() as folder:
            active=Path(folder)/'active-models.json'
            original={'de': {'folder': 'versions/old', 'revision': 'old'}}
            active.write_text(json.dumps(original))
            assets=[(a[0],'https://example.test/','b'*64) for a in updates.ASSETS['de']]
            with patch.object(updates,'FOLDER',Path(folder)), patch.object(updates,'ACTIVE',active), patch('kokoro_updates.upstream',return_value=('new',assets)), patch('kokoro_updates.download_asset',side_effect=[None,OSError('offline')]):
                with self.assertRaises(OSError): updates.update('de')
            self.assertEqual(json.loads(active.read_text()), original)

    def test_update_activates_pair_only_after_voice_validation(self):
        with tempfile.TemporaryDirectory() as folder:
            active=Path(folder)/'active-models.json';base=Path(folder)
            assets=[(a[0],'https://example.test/','b'*64) for a in updates.ASSETS['de']]
            model=Mock();model.get_voices.return_value=['martin'];model.create.return_value=([.1],24000)
            with patch.object(updates,'FOLDER',base), patch.object(updates,'ACTIVE',active), patch('kokoro_updates.upstream',return_value=('new',assets)), patch('kokoro_updates.download_asset'), patch('kokoro_compat.load',return_value=model), patch('kokoro_updates.write_launcher'):
                result=updates.update('de')
            self.assertFalse(result['available'])
            self.assertEqual(json.loads(active.read_text())['de']['revision'],'new')

    def test_active_paths_cannot_escape_private_model_folder(self):
        with patch('kokoro_updates.active_models', return_value={'de': {'folder':'../../outside'}}):
            self.assertEqual(updates.model_paths('de'),[updates.FOLDER/a[0] for a in updates.ASSETS['de']])

    def test_variant_install_records_active_variant_and_resolves_paths(self):
        import install_kokoro
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder)
            active = base / 'active-models.json'
            def fake_download(name, _url, _digest, target_dir, _report):
                (target_dir / name).write_bytes(b'model-bytes')
            with patch.object(updates, 'FOLDER', base), patch.object(updates, 'ACTIVE', active), \
                 patch('install_kokoro.importlib.util.find_spec', return_value=object()), \
                 patch('install_kokoro.download_asset', side_effect=fake_download), \
                 patch('install_kokoro.write_launcher'):
                self.assertIsNone(updates.installed_variant('en'))
                self.assertTrue(install_kokoro.install('en', variant='fp16'))
                self.assertEqual(updates.installed_variant('en'), 'fp16')
                self.assertEqual([p.name for p in updates.model_paths('en')],
                                 ['kokoro-v1.0.fp16.onnx', 'voices-v1.0.bin'])
                self.assertEqual(json.loads(active.read_text())['en']['variant'], 'fp16')
                # Switching to int8 updates active-models.json and resolved paths.
                self.assertTrue(install_kokoro.install('en', variant='int8'))
                self.assertEqual(updates.installed_variant('en'), 'int8')
                self.assertEqual([p.name for p in updates.model_paths('en')],
                                 ['kokoro-v1.0.int8.onnx', 'voices-v1.0.bin'])

    def test_check_only_requires_japanese_modules_even_when_active_set(self):
        import install_kokoro
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder)
            active = base / 'active-models.json'
            fp16 = base / 'kokoro-v1.0.fp16.onnx'
            voices = base / 'voices-v1.0.bin'
            fp16.write_bytes(b'fp16')
            voices.write_bytes(b'voices')
            active.write_text(json.dumps({
                'en': {
                    'folder': '',
                    'variant': 'fp16',
                    'revision': 'model-files-v1.1',
                    'digests': {
                        'kokoro-v1.0.fp16.onnx': hashlib.sha256(b'fp16').hexdigest(),
                        'voices-v1.0.bin': hashlib.sha256(b'voices').hexdigest(),
                    },
                }
            }))
            def only_core(name):
                return object() if name in ('kokoro_onnx', 'soundfile', 'onnxruntime') else None
            with patch.object(updates, 'FOLDER', base), patch.object(updates, 'ACTIVE', active), \
                 patch('install_kokoro.importlib.util.find_spec', side_effect=only_core):
                self.assertTrue(install_kokoro.install('en', check_only=True))
                self.assertFalse(install_kokoro.install('ja', check_only=True))
            with patch.object(updates, 'FOLDER', base), patch.object(updates, 'ACTIVE', active), \
                 patch('install_kokoro.importlib.util.find_spec', return_value=object()):
                self.assertTrue(install_kokoro.install('ja', check_only=True))

    def test_upstream_and_update_preserve_chosen_en_variant(self):
        digest_m = 'c' * 64
        digest_v = 'd' * 64
        release = dict(tag_name='model-files-v1.2', draft=False, prerelease=False, assets=[
            dict(name='kokoro-v1.0.onnx', digest='sha256:' + 'a' * 64),
            dict(name='kokoro-v1.0.fp16.onnx', digest='sha256:' + digest_m),
            dict(name='voices-v1.0.bin', digest='sha256:' + digest_v),
        ])
        with patch('kokoro_updates.active_models', return_value={'en': {'variant': 'fp16', 'revision': 'model-files-v1.1'}}), \
             patch('kokoro_updates.metadata', return_value=[release]):
            revision, assets = updates.upstream('en')
        self.assertEqual(revision, 'model-files-v1.2')
        self.assertEqual([a[0] for a in assets], ['kokoro-v1.0.fp16.onnx', 'voices-v1.0.bin'])
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder)
            active = base / 'active-models.json'
            model = Mock(); model.get_voices.return_value = ['af_heart']; model.create.return_value = ([.1], 24000)
            with patch.object(updates, 'FOLDER', base), patch.object(updates, 'ACTIVE', active), \
                 patch('kokoro_updates.upstream', return_value=(revision, assets)), \
                 patch('kokoro_updates.download_asset'), \
                 patch('kokoro_compat.load', return_value=model), \
                 patch('kokoro_updates.write_launcher'):
                updates.update('en')
            saved = json.loads(active.read_text())['en']
            self.assertEqual(saved['variant'], 'fp16')
            self.assertEqual(saved['revision'], 'model-files-v1.2')

    def test_kokoro_compat_session_options_and_custom_blended_voices(self):
        import numpy as np
        import kokoro_compat
        import kokoro_tts
        opts = kokoro_compat.session_options()
        self.assertGreaterEqual(opts.intra_op_num_threads, 1)
        self.assertLessEqual(opts.intra_op_num_threads, 4)
        self.assertEqual(opts.inter_op_num_threads, 1)
        with tempfile.TemporaryDirectory() as folder:
            custom = Path(folder)
            style_a = np.ones((4, 1, 8), dtype=np.float32) * 2.0
            style_b = np.ones((4, 1, 8), dtype=np.float32) * 4.0
            np.savez(custom / 'extra.npz', custom_a=style_a)
            # Corrupt/non-numpy file is ignored safely.
            (custom / 'bad.bin').write_bytes(b'not-a-numpy-archive')
            loaded = kokoro_tts.load_custom_voices(custom)
            self.assertIn('custom_a', loaded)
            self.assertNotIn('bad', loaded)
            model = Mock()
            model.voices = {'af_heart': style_b}
            model.get_voice_style.side_effect = lambda name: model.voices[name]
            kokoro_tts.merge_custom_voices(model, custom)
            self.assertIn('custom_a', model.voices)
            blended = kokoro_tts.resolve_voice(model, 'custom_a+af_heart')
            self.assertEqual(blended.dtype, np.float32)
            self.assertTrue(np.allclose(blended, 3.0))
            with self.assertRaises(ValueError):
                kokoro_tts.resolve_voice(model, 'custom_a+missing_voice')
