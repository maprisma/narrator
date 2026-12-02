import os
import re
import unittest
from unittest.mock import patch
import languages
from languages import KOKORO, LANGUAGES, PIPER

HEX = re.compile(r'^[0-9a-f]{64}$')


class LanguageCatalogTests(unittest.TestCase):
    def test_every_language_has_ocr_sample_and_a_local_voice(self):
        for code, (english, native, ocr, sample) in LANGUAGES.items():
            self.assertRegex(code, r'^[a-z]{2}$')
            self.assertRegex(ocr, r'^[a-z_]+$')
            self.assertTrue(english and native and sample.strip())
            self.assertTrue(code in PIPER or code in KOKORO, code)
        self.assertLessEqual(set(KOKORO) | set(PIPER), set(LANGUAGES))
        self.assertIn('ja', KOKORO)
        self.assertNotIn('ja', PIPER)  # Piper 1.8 cannot run its Japanese voice

    def test_piper_assets_are_pinned_and_checksummed(self):
        for code, (prefix, name, model, config, size) in PIPER.items():
            self.assertRegex(prefix, r'^[a-z]{2}/[a-z]{2}_[A-Z]{2}/[a-z0-9_]+/(x_low|low|medium|high)/$')
            self.assertTrue(name.startswith(prefix.split('/')[1] + '-') and name.endswith('.onnx'))
            self.assertRegex(model, HEX)
            self.assertRegex(config, HEX)
            self.assertGreater(size, 0)
        self.assertRegex(languages.PIPER_REVISION, r'^[0-9a-f]{40}$')

    def test_kokoro_voices_belong_to_one_language(self):
        seen = [voice for _, _, voices in KOKORO.values() for voice, _ in voices]
        self.assertEqual(len(seen), 55)
        self.assertEqual(len(seen), len(set(seen)))
        expected_counts = {'de': 1, 'en': 28, 'es': 3, 'fr': 1, 'it': 2, 'ja': 5, 'pt': 3, 'hi': 4, 'zh': 8}
        self.assertEqual({code: len(voices) for code, (_, _, voices) in KOKORO.items()}, expected_counts)
        self.assertEqual(languages.kokoro_voice_language('martin'), 'de')
        self.assertEqual(languages.kokoro_voice_language('ef_dora'), 'es')
        self.assertEqual(languages.kokoro_voice_language('em_santa'), 'es')
        self.assertEqual(languages.kokoro_voice_language('jf_tebukuro'), 'ja')
        self.assertEqual(languages.kokoro_voice_language('zm_yunyang'), 'zh')
        self.assertIsNone(languages.kokoro_voice_language('unknown'))
        self.assertEqual(languages.kokoro_family('fr'), 'en')
        self.assertEqual(languages.kokoro_phonemes('en', 'bf_emma'), 'en-gb')
        self.assertEqual(languages.kokoro_phonemes('en', 'bm_lewis'), 'en-gb')
        self.assertEqual(languages.kokoro_phonemes('zh', 'zf_xiaobei'), 'cmn')

    def test_kokoro_variants_are_pinned_and_checksummed(self):
        self.assertEqual(set(languages.KOKORO_VARIANTS), {'full', 'fp16', 'int8'})
        for key, info in languages.KOKORO_VARIANTS.items():
            self.assertTrue(info['label'])
            self.assertGreater(info['mb'], 0)
            self.assertEqual(len(info['assets']), 2)
            for name, base, digest in info['assets']:
                self.assertTrue(base.startswith('https://github.com/thewh1teagle/kokoro-onnx/releases/download/'))
                self.assertRegex(digest, HEX, f'{key}:{name}')

    def test_piper_extra_voices_and_helpers(self):
        self.assertEqual(set(languages.PIPER_EXTRA), {'de_kerstin', 'de_eva_k', 'de_ramona', 'de_karlsson', 'de_thorsten_emotional'})
        for voice_id, (lang, label, prefix, name, model, config, size) in languages.PIPER_EXTRA.items():
            self.assertIn(lang, LANGUAGES)
            self.assertTrue(label)
            self.assertRegex(prefix, r'^[a-z]{2}/[a-z]{2}_[A-Z]{2}/[a-z0-9_]+/(x_low|low|medium|high)/$')
            self.assertTrue(name.startswith(prefix.split('/')[1] + '-') and name.endswith('.onnx'))
            self.assertRegex(model, HEX, voice_id)
            self.assertRegex(config, HEX, voice_id)
            self.assertGreater(size, 0)
        self.assertEqual(languages.piper_voice_spec('de'), PIPER['de'])
        self.assertEqual(languages.piper_voice_spec('de', 'de'), PIPER['de'])
        self.assertEqual(languages.piper_voice_spec('de', 'de_kerstin')[1], 'de_DE-kerstin-low.onnx')
        with self.assertRaises(ValueError):
            languages.piper_voice_spec('en', 'de_kerstin')
        with self.assertRaises(ValueError):
            languages.piper_voice_spec('de', 'unknown_voice')
        with self.assertRaises(ValueError):
            languages.piper_voice_spec('ja')
        de_voices = languages.piper_voices_for('de')
        self.assertEqual(len(de_voices), 6)
        self.assertTrue(de_voices[0]['default'])
        self.assertEqual(de_voices[0]['id'], 'de')
        self.assertFalse(any(v['default'] for v in de_voices[1:]))
        self.assertEqual(languages.piper_voices_for('ja'), [])

    def test_kokoro_pack_catalog(self):
        packs = languages.kokoro_pack_catalog({'de': True, 'en': False}, {'de': 'full', 'en': 'fp16'})
        self.assertEqual([p['id'] for p in packs], ['de', 'en'])
        self.assertEqual(packs[0]['voice_count'], 1)
        self.assertEqual(packs[0]['mb'], 326)
        self.assertTrue(packs[0]['installed'])
        self.assertEqual(packs[0]['active_variant'], 'full')
        self.assertEqual(packs[1]['voice_count'], 54)
        self.assertEqual(set(packs[1]['languages']), {'en', 'es', 'fr', 'it', 'ja', 'pt', 'hi', 'zh'})
        self.assertFalse(packs[1]['installed'])
        self.assertEqual(packs[1]['active_variant'], 'fp16')
        self.assertEqual([v['id'] for v in packs[1]['variants']], ['full', 'fp16', 'int8'])

    def test_default_language_follows_locale(self):
        for value, expected in (('fr_FR.UTF-8', 'fr'), ('nb_NO.UTF-8', 'no'), ('C.UTF-8', 'en'), ('xx_YY', 'en'), ('', 'en')):
            with patch.dict(os.environ, {'LC_ALL': '', 'LC_MESSAGES': '', 'LANG': value}):
                self.assertEqual(languages.default_language(), expected)

    def test_untrusted_codes_fall_back_safely(self):
        for value in (None, 7, '../de', 'de\n', 'xx'):
            self.assertFalse(languages.valid(value))
            self.assertEqual(languages.ocr_language(value), 'eng')
