"""Install a pinned Piper runtime and one verified voice for the reading language."""
import argparse
import json
import subprocess
import sys
import tempfile
import wave
from pathlib import Path
from install_kokoro import atomic_write, download_asset
import runtime_receipt
from languages import PIPER, PIPER_EXTRA, PIPER_REVISION, piper_voice_spec, sample

BASE = 'https://huggingface.co/rhasspy/piper-voices/resolve/' + PIPER_REVISION + '/'


def installed_settings(data, language, voice_id=None):
    _prefix, name, _model_digest, _config_digest, _size = piper_voice_spec(language, voice_id)
    return dict(piper_runner=str(data / 'piper-runtime/bin/piper'),
                piper_model=str(data / 'piper-voices' / name),
                piper_config=str(data / 'piper-voices' / (name + '.json')))


def install(data, language, run, report, voice_id=None):
    data = Path(data)
    folder = data / 'piper-voices'
    folder.mkdir(parents=True, exist_ok=True)
    runtime = data / 'piper-runtime'
    python = runtime / 'bin/python'
    report('Preparing separate Piper runtime…', 'runtime')
    # Runs only with a current receipt; otherwise made again from the system Python.
    if not (python.exists() and (runtime / 'bin/piper').is_file() and runtime_receipt.verified(runtime, 'piper')):
        runtime_receipt.rebuild(runtime, 'piper', lambda argv: run(argv, stream=True),
                                getattr(sys, '_base_executable', sys.executable), data / 'backups')
    prefix, name, model_digest, config_digest, size = piper_voice_spec(language, voice_id)
    report(f'Downloading Piper voice (about {size} MB)…', 'voice')
    download_asset(name, BASE + prefix, model_digest, folder, report)
    download_asset(name + '.json', BASE + prefix, config_digest, folder, report)
    settings = installed_settings(data, language, voice_id)
    report('Checking Piper speech generation…', 'voice')
    with tempfile.TemporaryDirectory(prefix='.piper-test-', dir=data) as temporary:
        text = Path(temporary) / 'sample.txt'
        output = Path(temporary) / 'sample.wav'
        text.write_text(sample(language), encoding='utf-8')
        run([settings['piper_runner'], '-m', settings['piper_model'],
             '-c', settings['piper_config'], '--input-file', text, '-f', output])
        with wave.open(str(output)) as audio:
            if audio.getnframes() == 0:
                raise ValueError('Piper generated an empty voice sample')
    return settings


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--language', choices=sorted(PIPER), required=True)
    parser.add_argument('--voice')
    parser.add_argument('--data', default=str(Path.home() / '.local/share/kindle-reader'))
    parser.add_argument('--progress')
    args = parser.parse_args()
    def _report(message, _stage=None):
        print(message, flush=True)
        if args.progress:
            atomic_write(args.progress, json.dumps({'message': message}))
    def _run(cmd, stream=False):
        subprocess.run([str(part) for part in cmd], check=True)
    try:
        result = install(Path(args.data), args.language, _run, _report, voice_id=args.voice)
        print(json.dumps(result))
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f'Piper installation failed: {error}', file=sys.stderr)
        sys.exit(1)
