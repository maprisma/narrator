"""First-use setup, runnable with system Python before the reader exists."""
import argparse
import datetime
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import shlex
import signal
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
# Its own folders first: the applet and tray run `/usr/bin/python3 -I -B setup_backend.py --migrate`
# (-I leaves the script's folder out of sys.path).
sys.path[:0] = [str(ROOT), str(ROOT / 'reader')]
from i18n import tr, trf  # noqa: E402
import languages  # noqa: E402  (stdlib only, shared with the reader runtime)
import runtime_receipt  # noqa: E402
DATA = Path.home() / '.local/share/kindle-reader'
UNIT = Path.home() / '.config/systemd/user/ocrvox.service'
PROGRESS = DATA / 'setup-progress.json'
# Windows and focus come from the COSMIC desktop service; it takes screenshots with grim,
# lets you drag an area with slurp and turns pages with wtype.
PACKAGES = {'magick': 'imagemagick', 'tesseract': 'tesseract', 'mpv': 'mpv',
            'pactl': 'libpulse', 'notify-send': 'libnotify', 'busctl': 'systemd',
            'grim': 'grim', 'slurp': 'slurp', 'wtype': 'wtype'}
MODULES = ('PySide6', 'kokoro_onnx', 'numpy', 'soundfile', 'onnxruntime')
# Nothing starts the runtime's Python before its receipt is checked against the current
# requirements (reader/runtime_receipt.py): the launcher and the service run check_command()
# with the system Python first and stop when it fails.
SAFE_PATH = re.compile(r'[A-Za-z0-9._/+-]+')
KOKORO_LAUNCHER_MARKERS = ('Kindle Reader Kokoro-82M TTS Wrapper', 'Managed by Read Aloud',
                           'Managed by ubruckhaus.simple-reader')
# The marker of the launcher, unit and drop-in this app writes, and the one of its first release
# (Screen Narrator for COSMIC). The Omarchy plugin's files carry the marker without the suffix:
# they are the plugin's, which puts them under its own check.
MANAGED = '# Managed by ubruckhaus.simple-reader (Maprisma Narrator)'
OWN_MARKERS = (MANAGED, '# Managed by ubruckhaus.simple-reader (Screen Narrator for COSMIC)')
OVERRIDE = 'read-aloud-runtime.conf'
READ_LIMIT = 65536  # launchers, units and drop-ins are a few hundred bytes


class Busy(Exception):
    """Setup (or another migration) holds the setup lock."""

child = None
phase = ''


def missing_packages(language):
    result = [package for command, package in PACKAGES.items() if not shutil.which(command)]
    if shutil.which('tesseract'):
        available = subprocess.run(['tesseract', '--list-langs'], capture_output=True, text=True, timeout=10).stdout.split()
        for lang in dict.fromkeys(('eng', languages.ocr_language(language))):
            if lang not in available and not (DATA / 'tessdata' / (lang + '.traineddata')).is_file():
                result.append('tesseract-data-' + lang)
    else:
        result.extend('tesseract-data-' + lang for lang in dict.fromkeys(('eng', languages.ocr_language(language))))
    return list(dict.fromkeys(result))


def app_sources(reader):
    """The files setup installs into DATA/app (and the bridge compares with the installed ones)."""
    return sorted(source for source in Path(reader).iterdir()
                  if (source.suffix in ('.py', '.qml') or (source.name.startswith('requirements-') and source.suffix == '.txt'))
                  and not source.name.startswith('test_'))


def from_appimage():
    """This backend runs from an AppImage (its folder is gone once it closes)."""
    appdir = os.environ.get('APPDIR')
    return bool(appdir) and (ROOT == Path(appdir) or Path(appdir) in ROOT.parents)


def requirements_dir():
    """The folder with the current requirements and runtime_receipt.py: the installed backend's
    reader/ folder; set up from an AppImage (its folder is gone once it closes) the copies in
    DATA/app. Spelled so it needs no quoting in a unit or shell line."""
    folder = str(DATA / 'app' if from_appimage() else ROOT / 'reader')
    if not SAFE_PATH.fullmatch(folder):
        raise RuntimeError(tr('Move Maprisma Narrator to a folder whose path has only letters, digits and . _ + - /'))
    return folder


def check_command(folder=None):
    """The receipt check of the base runtime against the current requirements."""
    return (runtime_receipt.SYSTEM_PYTHON + ' -I ' + (folder or requirements_dir()) + '/runtime_receipt.py check '
            '%h/.local/share/kindle-reader/venv base')


def launcher_text(folder):
    """~/.local/bin/simple-reader (the command of the desktop entry, its actions and shortcut
    bindings): the runtime starts only after the receipt check with the system Python against
    the requirements in `folder`. folder None (a backend path that would need quoting): never."""
    check = (runtime_receipt.SYSTEM_PYTHON + ' -I ' + folder + '/runtime_receipt.py check ' +
             shlex.quote(str(DATA / 'venv')) + ' base') if folder else '/usr/bin/false'
    return ('#!/usr/bin/env bash\n' + MANAGED + '\n' +
            ('export MAPRISMA_NARRATOR_REQUIREMENTS=' + folder + '\n' if folder else '') +
            'if ! ' + check + '; then\n' +
            '  notify-send -a "Maprisma Narrator" "Maprisma Narrator" ' +
            shlex.quote(tr(runtime_receipt.NEEDS_SETUP)) + ' 2>/dev/null\n  exit 1\nfi\nexec ' +
            shlex.quote(str(DATA / 'venv/bin/python')) + ' ' +
            shlex.quote(str(DATA / 'app/reader.py')) + ' "$@"\n')


def service_override(folder, old):
    """The text of the managed ocrvox.service drop-in. Its ExecCondition= and ExecStart= replace
    those of every earlier unit; folder None (a backend path that cannot be written into a unit)
    makes the condition always skip the start. A Qwen model folder chosen in `old` is kept."""
    kept = [line for line in (old or '').splitlines()
            if line.startswith('Environment=QWEN_TTS_MODEL_DIR=')][-1:]
    return (MANAGED + '''
[Service]
# The runtime starts only with a current receipt (otherwise the start is skipped).
ExecCondition=
ExecCondition=''' + (check_command(folder) if folder else '/usr/bin/false') + '''
ExecStart=
ExecStart=%h/.local/share/kindle-reader/venv/bin/python %h/.local/share/kindle-reader/app/reader.py
Environment=OCRVOX_BAR_WIDGET=1
# No windows of its own: the bar icon is the COSMIC applet, the settings a Flutter app.
Environment=QT_QPA_PLATFORM=offscreen
Environment=PYTHONDONTWRITEBYTECODE=1
''' + ('Environment=MAPRISMA_NARRATOR_REQUIREMENTS=' + folder + '\n' if folder else '') +
            ''.join(line + '\n' for line in kept))


def runtime_verified():
    """The runtime has a current receipt for this app's requirements (nothing of it runs)."""
    return runtime_receipt.verified(DATA / 'venv', 'base') and (DATA / 'venv/bin/python').is_file()


def runtime_ready():
    python = DATA / 'venv/bin/python'
    if not runtime_verified():
        return False
    code = 'import importlib.util; import sys; sys.exit(not all(importlib.util.find_spec(m) for m in ' + repr(MODULES) + '))'
    try:
        return subprocess.run([str(python), '-c', code], stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=10).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def setup_state():
    try:
        state = json.loads(PROGRESS.read_text())
        if state.get('busy') and not setup_pid(state.get('pid'), state.get('start')):
            return dict(busy=False, message=tr('Setup was interrupted. Retry setup.'), phase='error')
        return state
    except (OSError, ValueError, TypeError):
        return dict(busy=False, message='', phase='idle')


def process_start(pid, proc='/proc'):
    """Start time of a process in clock ticks since boot (/proc/<pid>/stat field 22), or None."""
    try:
        stat = (Path(proc) / str(pid) / 'stat').read_text()
        return int(stat[stat.rindex(')') + 2:].split()[19])
    except (OSError, ValueError, IndexError):
        return None


def setup_pid(pid, start=None, proc='/proc'):
    """Whether pid is still the setup run that wrote the progress file: this user's Python
    running this setup_backend.py, started at the recorded time (a reused pid fails)."""
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 1 or not isinstance(start, int):
        return False
    try:
        process = Path(proc) / str(pid)
        argv = (process / 'cmdline').read_bytes().split(b'\0')
        return (process.stat().st_uid == os.getuid() and str(ROOT / 'setup_backend.py').encode() in argv
                and Path(os.readlink(process / 'exe')).name.startswith('python')
                and process_start(pid, proc) == start)
    except OSError:
        return False


def report(message, stage=None, busy=True):
    global phase
    if stage:
        phase = stage
    DATA.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix='.setup-', dir=DATA)
    with os.fdopen(fd, 'w') as output:
        json.dump(dict(message=message, phase=phase, busy=busy, pid=os.getpid(),
                       start=process_start(os.getpid())), output)
    os.replace(name, PROGRESS)
    print(message, flush=True)


def run(args, stream=False):
    global child
    child = subprocess.Popen([str(a) for a in args], start_new_session=True,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    tail = []
    try:
        for line in child.stdout:
            tail.append(line.strip())
            tail = tail[-8:]
            if stream:
                report(line.strip())
        if child.wait():
            raise RuntimeError('\n'.join(tail)[-1200:] or trf('Command failed: {0}', [args[0]]))
    finally:
        child = None


def interrupted(*_):
    if child is not None:
        try:
            os.killpg(child.pid, signal.SIGTERM)
            child.wait(timeout=5)
        except (OSError, subprocess.TimeoutExpired):
            pass
    report(tr('Setup cancelled. Installed files are kept; you can retry.'), 'cancelled', False)
    raise SystemExit(130)


def managed_service(text):
    return ('Managed by ubruckhaus.simple-reader' in text or
            ('Description=Simple Reader' in text and
             any(path in text for path in ('.local/bin/ocrvox', 'kindle-reader/app/reader.py'))))


def install_launcher(backup):
    """Preserve the desktop ID and command used by existing shortcut bindings."""
    template = (ROOT / 'maprisma-narrator.desktop').read_text()
    launcher = Path.home() / '.local/bin/simple-reader'
    desktop = Path.home() / '.local/share/applications/simple-reader.desktop'
    for path in (launcher, desktop):
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.exists():
            shutil.copy2(path, backup / path.name)
    # The runtime starts only with a receipt for the current requirements; otherwise setup has
    # to repair it. The reader checks its Piper runtime against the same requirements.
    launcher.write_text(launcher_text(requirements_dir()))
    launcher.chmod(0o755)
    desktop.write_text(template)
    # Earlier releases wrote ~/.local/bin/kindle-kokoro-tts, which started the runtime's Python
    # unchecked. The reader speaks through its own worker; the launcher is removed (backed up).
    old = Path.home() / '.local/bin/kindle-kokoro-tts'
    try:
        text = old.read_text() if old.is_file() and not old.is_symlink() else ''
    except (OSError, UnicodeError):
        text = ''
    if any(marker in text for marker in KOKORO_LAUNCHER_MARKERS):
        shutil.copy2(old, backup / old.name)
        old.unlink()


def read_own(path, markers):
    """(present, text) of a launcher, unit or drop-in: text only for a small regular file of this
    user carrying one of `markers`, read without following a link. A link, someone else's file, a
    large or unreadable one is present but not ours (None); a missing one is (False, None)."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except FileNotFoundError:
        return False, None
    except OSError:
        return True, None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > READ_LIMIT:
            return True, None
        data = b''
        while len(data) <= READ_LIMIT:
            chunk = os.read(fd, READ_LIMIT + 1 - len(data))
            if not chunk:
                break
            data += chunk
        text = data.decode('utf-8') if len(data) <= READ_LIMIT else ''
    except (OSError, UnicodeError):
        return True, None
    finally:
        os.close(fd)
    return True, (text if any(marker in text for marker in markers) else None)


def _write(path, text, mode):
    """Replaces `path` atomically (a link there is replaced, never followed)."""
    fd, temporary = tempfile.mkstemp(prefix='.maprisma-narrator-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as output:
            output.write(text)
            os.fchmod(output.fileno(), mode)
        os.replace(temporary, path)
    except BaseException:
        Path(temporary).unlink(missing_ok=True)
        raise


def _keep(backup, name, text):
    """Backs up what was read (mode 0600: a backed-up launcher must not stay runnable)."""
    backup.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(backup / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    with os.fdopen(fd, 'w') as output:
        output.write(text)


def _systemctl(*args, allowed=(0,)):
    result = subprocess.run(['systemctl', '--user', *args], timeout=60, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode not in allowed:
        raise subprocess.CalledProcessError(result.returncode, ['systemctl', '--user', *args])


def _without_notice(text):
    # The notification line follows the interface language; a launcher in another language is current.
    return re.sub(r'(?m)^  notify-send .*\n', '', text)


def _is_private_dir(path):
    """True when `path` is a real directory (not a symlink) owned by this user and not group/other writable."""
    try:
        info = os.lstat(path)
    except OSError:
        return False
    return stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and not (info.st_mode & 0o022)


def _app_matches(source_dir, app):
    for source in app_sources(source_dir):
        try:
            target = app / source.name
            if target.is_symlink() or not target.is_file() or source.read_bytes() != target.read_bytes():
                return False
        except OSError:
            return False
    return True


def migrate(sync_app=False):
    """Puts the entry points earlier releases wrote under the receipt check before anything can
    start the runtime with them: run by the applet and the tray when they start and by the bridge
    before every request. Under the setup lock (held: Busy), and everything is read only after
    taking it. Only files with this app's marker change (backed up, 0600): a managed
    ~/.local/bin/simple-reader (target of the desktop entry, its actions and shortcut bindings) is
    rewritten with the check, the unchecked ~/.local/bin/kindle-kokoro-tts of 1.4.2 and earlier is
    removed, and a managed ocrvox.service gets the current drop-in, whose ExecCondition= and
    ExecStart= replace the unit's, then systemd is reloaded. Whenever this app's drop-in governs
    the service, a reader running without a current receipt is stopped, changed files or not.
    When `sync_app` is true (install.sh), an already set-up installation whose runtime receipt is
    still current also refreshes DATA/app from ROOT/reader (stopping any running reader first,
    backing up replaced files 0600), so code-only updates never ask for setup again.
    From an AppImage, entry points checked against another installation's backend are left
    alone, DATA/app is never synced, and with an unverified runtime the entry points it writes
    never start (/usr/bin/false). Nothing is started. Returns the names of the files changed."""
    DATA.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock = os.open(DATA / 'setup.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Busy() from None
        return _migrate_locked(sync_app=sync_app)
    finally:
        os.close(lock)


def _migrate_locked(sync_app=False):
    home = Path.home()
    launcher = home / '.local/bin/simple-reader'
    kokoro = home / '.local/bin/kindle-kokoro-tts'
    override = UNIT.with_name('ocrvox.service.d') / OVERRIDE
    try:
        folder = requirements_dir()
    except RuntimeError:
        folder = None  # entry points that never start the runtime (setup asks to move the app)
    appimage = from_appimage()
    if appimage and not runtime_verified():
        # DATA/app and the runtime are still those of an earlier AppImage (their requirements
        # match each other, not this one's): nothing starts until setup has refreshed both.
        folder = None

    def elsewhere(text):
        """From an AppImage: an entry point already checked against another installation's
        backend (install.sh) is that installation's; it is never pointed at DATA/app."""
        found = re.search(r'^(?:export |Environment=)MAPRISMA_NARRATOR_REQUIREMENTS=(\S+)$', text, re.M)
        return appimage and found is not None and found[1] != str(DATA / 'app')

    changed = []
    backup = DATA / 'backups' / (datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f') + '-migrate')
    text = read_own(launcher, OWN_MARKERS)[1]
    wanted = launcher_text(folder)
    if text is not None and not elsewhere(text) and _without_notice(text) != _without_notice(wanted):
        _keep(backup, launcher.name, text)
        _write(launcher, wanted, 0o755)
        changed.append(launcher.name)
    text = read_own(kokoro, KOKORO_LAUNCHER_MARKERS)[1]
    if text is not None:
        _keep(backup, kokoro.name, text)
        kokoro.unlink()
        changed.append(kokoro.name)
    # The service is this app's when its drop-in is there, or, without any drop-in, its unit.
    present, old = read_own(override, OWN_MARKERS)
    if override.parent.is_symlink():
        present, old = True, None  # a linked drop-in folder is never written through
    ours = old is not None if present else read_own(UNIT, OWN_MARKERS)[1] is not None
    if not ours:
        return changed
    wanted = old if old is not None and elsewhere(old) else service_override(folder, old)
    if old != wanted:
        if old is not None:
            _keep(backup, override.name, old)
        override.parent.mkdir(mode=0o700, exist_ok=True)
        _write(override, wanted, 0o600)
        try:
            _systemctl('daemon-reload')
        except (OSError, subprocess.SubprocessError):
            # systemd still has the old definition: put the old file back so the next run retries.
            if old is None:
                override.unlink(missing_ok=True)
            else:
                _write(override, old, 0o600)
            raise
        changed.append(override.name)
    # A reader started by an old definition, or one whose receipt went stale with an update,
    # keeps running unchecked: stop it (an inactive or unloaded unit, 5, needs nothing).
    if not runtime_verified():
        _systemctl('stop', 'ocrvox.service', allowed=(0, 5))
    elif sync_app and not appimage and folder is not None:
        app = DATA / 'app'
        if _is_private_dir(app) and not _app_matches(ROOT / 'reader', app):
            _systemctl('stop', 'ocrvox.service', allowed=(0, 5))
            for source in app_sources(ROOT / 'reader'):
                target = app / source.name
                try:
                    tfd = os.open(target, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
                except OSError:
                    tfd = None
                if tfd is not None:
                    try:
                        info = os.fstat(tfd)
                        if stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid():
                            backup.mkdir(mode=0o700, parents=True, exist_ok=True)
                            bfd = os.open(backup / source.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
                            with os.fdopen(bfd, 'wb') as out, os.fdopen(tfd, 'rb') as inp:
                                tfd = None
                                shutil.copyfileobj(inp, out)
                    finally:
                        if tfd is not None:
                            os.close(tfd)
                fd, temporary = tempfile.mkstemp(prefix='.app-', dir=app)
                try:
                    os.close(fd)
                    shutil.copy2(source, temporary)
                    os.replace(temporary, target)
                except BaseException:
                    Path(temporary).unlink(missing_ok=True)
                    raise
            changed.append('app')
    return changed


def install(language, backend_only=False, engine=None, ocr_language=None, translator=None, variant=None, voice=None):
    """Set up the reader: OCR data for `ocr_language` (default: `language`) and a voice for `language`."""
    if not languages.valid(language) or not languages.valid(ocr_language or language):
        raise ValueError(tr('Choose a supported language'))
    if variant is not None and variant not in languages.KOKORO_VARIANTS:
        raise ValueError(tr('Invalid setup option'))
    if engine is None and language not in languages.KOKORO:
        engine = 'piper'  # Kokoro has no voice for this language; Piper does.
        backend_only = True
    if engine == 'piper' and language not in languages.PIPER:
        raise ValueError(tr('Piper has no voice for this language; use Kokoro'))
    if voice is not None:
        try:
            languages.piper_voice_spec(language, voice)
        except ValueError:
            raise ValueError(tr('Invalid setup option'))
    requirements_dir()  # the unit and launcher name this folder: refuse before anything changes
    DATA.mkdir(parents=True, exist_ok=True)
    flags = os.O_RDWR | os.O_CREAT | getattr(os, 'O_NOFOLLOW', 0)
    lock = os.open(DATA / 'setup.lock', flags, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(lock)
        raise RuntimeError(tr('Setup is already running'))
    try:
        existing = UNIT.read_text() if UNIT.exists() else ''
        if existing and not managed_service(existing):
            raise RuntimeError(tr('An unmanaged ocrvox.service exists. Its configuration was preserved; choose a different service before setup.'))
        packages = missing_packages(ocr_language or language)
        if packages:
            # The package names are Arch's (pacman); elsewhere the user installs them.
            if not shutil.which('pacman'):
                raise RuntimeError(trf('Install these packages with your package manager (Arch names), then retry setup: {0}', [', '.join(packages)]))
            report(trf('Authorize installation of: {0}', [', '.join(packages)]), 'packages')
            run(['pkexec', 'pacman', '-S', '--needed', '--noconfirm', *packages])
        report(tr('Preparing private Python runtime…'), 'runtime')
        python = DATA / 'venv/bin/python'
        if not runtime_ready():
            # A runtime without a current receipt never runs (not even its pip): it is made
            # again from the system Python. The reader runs from it: stop it first.
            run(['systemctl', '--user', 'stop', 'ocrvox.service']) if existing else None
            runtime_receipt.rebuild(DATA / 'venv', 'base', lambda argv: run(argv, stream=True),
                                    getattr(sys, '_base_executable', sys.executable), DATA / 'backups')
        backup = DATA / 'backups' / datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')
        backup.mkdir(parents=True)
        report(tr('Updating reader runtime (existing files backed up)…'), 'runtime')
        # Stop the known reader before replacing code, preserving service enablement.
        run(['systemctl', '--user', 'stop', 'ocrvox.service']) if existing else None
        app = DATA / 'app'
        app.mkdir(exist_ok=True)
        for source in app_sources(ROOT / 'reader'):
            target = app / source.name
            if target.exists():
                shutil.copy2(target, backup / source.name)
            fd, temporary = tempfile.mkstemp(prefix='.app-', dir=app)
            os.close(fd)
            shutil.copy2(source, temporary)
            os.replace(temporary, target)
        UNIT.parent.mkdir(parents=True, exist_ok=True)
        if existing:
            shutil.copy2(UNIT, backup / 'ocrvox.service')
        else:
            UNIT.write_text(MANAGED + '''
[Unit]
Description=Maprisma Narrator OCR and speech
PartOf=graphical-session.target
After=graphical-session.target
[Service]
Type=simple
ExecCondition=''' + check_command() + '''
ExecStart=%h/.local/share/kindle-reader/venv/bin/python %h/.local/share/kindle-reader/app/reader.py
Restart=on-failure
RestartSec=3
KillMode=control-group
TimeoutStopSec=5
UMask=0077
''')
        # A managed override updates legacy launchers without replacing their unit.
        drop = UNIT.with_name('ocrvox.service.d')
        drop.mkdir(exist_ok=True)
        override = drop / OVERRIDE
        previous = None
        if override.exists():
            shutil.copy2(override, backup / override.name)
            previous = override.read_text()
        override.write_text(service_override(requirements_dir(), previous))
        install_launcher(backup)
        if not backend_only:
            report(tr('Installing selected Kokoro voice…'), 'voice')
            cmd = [python, app / 'install_kokoro.py', '--language', language]
            if variant:
                cmd.extend(['--variant', variant])
            run(cmd, stream=True)
        run(['systemctl', '--user', 'daemon-reload'])
        run(['systemctl', '--user', 'start', 'ocrvox.service'])
        if engine == 'piper':
            from install_piper import install as install_voice
            if voice:
                install_voice(DATA, language, run, report, voice_id=voice)
            else:
                install_voice(DATA, language, run, report)
        if translator == 'nllb':
            report(tr('Installing offline translator (about 1.4 GB)…'), 'translator')
            run([python, app / 'install_nllb.py'], stream=True)
        report(tr('Ready. Test provider voice, then choose Use provider.'), 'ready', False)
    except Exception as error:
        report(trf('Setup failed: {0}', [error]), 'error', False)
        raise
    finally:
        os.close(lock)


if __name__ == '__main__':
    os.umask(0o077)
    if sys.argv[1:] in (['--migrate'], ['--migrate', '--sync-app']):  # install.sh, applet, tray
        sync_app = '--sync-app' in sys.argv[1:]
        try:
            changed = migrate(sync_app=sync_app)
        except Busy:
            sys.exit(0)  # setup writes these files itself; the bridge refuses requests meanwhile
        except Exception as error:
            print('Maprisma Narrator: ' + str(error), file=sys.stderr)
            sys.exit(1)
        if changed:
            print('Maprisma Narrator: put under the runtime receipt check: ' + ', '.join(changed))
        sys.exit(0)
    signal.signal(signal.SIGTERM, interrupted)
    parser = argparse.ArgumentParser()
    parser.add_argument('--language', choices=sorted(languages.LANGUAGES), default='de')
    parser.add_argument('--backend-only', action='store_true')
    parser.add_argument('--engine', choices=('piper',))
    parser.add_argument('--ocr-language', choices=sorted(languages.LANGUAGES))
    parser.add_argument('--translator', choices=('nllb',))
    parser.add_argument('--variant', choices=sorted(languages.KOKORO_VARIANTS))
    parser.add_argument('--voice')
    options = parser.parse_args()
    try:
        install(options.language, options.backend_only or options.engine is not None, options.engine, options.ocr_language, options.translator, variant=options.variant, voice=options.voice)
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
