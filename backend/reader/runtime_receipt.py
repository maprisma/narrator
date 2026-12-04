"""Receipts of the reader's private Python runtimes, and how they are made again.

After a successful install a runtime gets the receipt `<prefix>/.verified-<name>`: the
SHA256 of `requirements-<name>.txt` and the identity of the runtime folder it was written
in (its inode). A runtime counts as ready only with a current receipt: read without
following links, owned by this user and writable by no one else, matching the current
requirements and this very runtime folder. A runtime without one (for example from 1.4.2
or earlier, or one replaced by hand) never runs: setup moves it aside and makes it again
from the system Python with rebuild().

The current requirements are those of the installed backend
(`~/.local/share/maprisma-narrator/backend/reader`), not the copies setup leaves in the
reader's app folder: the launcher and the ocrvox.service condition run `/usr/bin/python3 -I
<backend>/reader/runtime_receipt.py check <prefix> <name>` before a runtime's Python, the
bridge calls verified() before it starts the service, and the installed reader gets that
folder as MAPRISMA_NARRATOR_REQUIREMENTS, so an update with new requirements makes every
check fail until setup. (Set up from an AppImage, whose folder is gone after it closes,
the copies in the app folder are used.)
Stdlib only: setup runs it with the system Python, the reader with the runtime's.
"""
import hashlib
import os
from pathlib import Path
import shutil
import stat
import sys
import time

HERE = Path(__file__).resolve().parent
NOFOLLOW = os.O_NOFOLLOW | os.O_CLOEXEC
SYSTEM_PYTHON = '/usr/bin/python3'  # runs the receipt check, never a runtime's Python
NEEDS_SETUP = 'Reader did not become ready. Run setup to repair it.'
# What pip installs into each runtime (from requirements-<name>.txt next to this file).
PIP = {'base': (), 'piper': ('--only-binary=:all:',)}


# The backend's reader/ folder (see the module docstring). Defaults strictly to HERE so
# setup, bridge, and the `check` CLI always verify against this backend's requirements;
# only the installed reader copy in DATA/app opts into MAPRISMA_NARRATOR_REQUIREMENTS.
REQUIREMENTS = HERE


def use_env():
    """Opt-in for the installed reader copy in DATA/app: point REQUIREMENTS at the
    backend folder passed in MAPRISMA_NARRATOR_REQUIREMENTS."""
    folder = os.environ.get('MAPRISMA_NARRATOR_REQUIREMENTS')
    if folder:
        global REQUIREMENTS
        REQUIREMENTS = Path(folder)


def requirements(name):
    return REQUIREMENTS / f'requirements-{name}.txt'


def digest(name):
    return hashlib.sha256(requirements(name).read_bytes()).hexdigest()


def marker(prefix, name):
    return Path(prefix) / f'.verified-{name}'


def _private(info):
    """Owned by this user and writable by no one else."""
    return info.st_uid == os.getuid() and not info.st_mode & 0o022


def _receipt(prefix, name):
    """(runtime identity, receipt bytes) without following links: the runtime folder must
    be a real directory of this user, the receipt a small regular file of this user.
    None when either is missing, a link, someone else's or otherwise unreadable."""
    try:
        folder = os.open(prefix, os.O_RDONLY | os.O_DIRECTORY | NOFOLLOW)
    except OSError:
        return None
    try:
        info = os.fstat(folder)
        if not _private(info):
            return None
        fd = os.open(marker(prefix, name).name, os.O_RDONLY | os.O_NONBLOCK | NOFOLLOW, dir_fd=folder)
        try:
            receipt = os.fstat(fd)
            if not stat.S_ISREG(receipt.st_mode) or not _private(receipt) or receipt.st_size > 4096:
                return None
            return f'runtime {info.st_ino}', os.read(fd, 4097)
        finally:
            os.close(fd)
    except OSError:
        return None
    finally:
        os.close(folder)


def verified(prefix, name):
    """Whether `prefix` has a current receipt for `name` (see the module docstring).
    Runs nothing from the runtime; callers check this before they start its Python."""
    found = _receipt(prefix, name)
    try:
        return found is not None and found[1] == f'{digest(name)}\n{found[0]}\n'.encode()
    except OSError:
        return False


def complete(prefix, name):
    """Writes the receipt (atomically, 0600) after `name` was installed into `prefix`."""
    identity = os.lstat(prefix)
    if not stat.S_ISDIR(identity.st_mode):
        raise RuntimeError('The runtime folder is not a directory: ' + str(prefix))
    target = marker(prefix, name)
    temporary = target.with_name(f'.receipt-{os.getpid()}-{os.urandom(4).hex()}')
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, 'w') as output:
            output.write(f'{digest(name)}\nruntime {identity.st_ino}\n')
        os.replace(temporary, target)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise


def rebuild(prefix, name, run, base_python, backups):
    """A runtime without a current receipt is never run or upgraded in place: it is moved
    aside and made again from `base_python` (the system Python, whose venv module also
    supplies pip), `requirements-<name>.txt` is installed into it and the receipt written.
    On failure the old runtime is put back; after success it is deleted."""
    prefix, old = Path(prefix), None
    base_python = Path(base_python).resolve()  # never an interpreter inside `prefix`
    if prefix.resolve() in base_python.parents:
        raise RuntimeError('Run setup with the system Python')
    if prefix.exists() or prefix.is_symlink():
        Path(backups).mkdir(parents=True, exist_ok=True)
        old = Path(backups) / f'{prefix.name}-{time.strftime("%Y%m%d-%H%M%S")}-{os.getpid()}'
        os.rename(prefix, old)
    try:
        run([str(base_python), '-m', 'venv', str(prefix)])
        run([str(prefix / 'bin/python'), '-m', 'pip', 'install', *PIP[name], '-r', str(requirements(name))])
        complete(prefix, name)
    except BaseException:  # a cancelled setup (SystemExit) puts the old runtime back too
        shutil.rmtree(prefix, ignore_errors=True)
        if old is not None:
            os.rename(old, prefix)
        raise
    if old is not None:
        if old.is_dir() and not old.is_symlink():
            shutil.rmtree(old, ignore_errors=True)
        else:
            old.unlink(missing_ok=True)


if __name__ == '__main__':
    # check PREFIX NAME: exit 0 only with a current receipt. The launchers and the
    # ocrvox.service ExecCondition run this with the system Python before the runtime's.
    if len(sys.argv) != 4 or sys.argv[1] != 'check' or sys.argv[3] not in PIP:
        print('usage: runtime_receipt.py check PREFIX base|piper', file=sys.stderr)
        sys.exit(2)
    if not verified(sys.argv[2], sys.argv[3]):
        print(NEEDS_SETUP, file=sys.stderr)
        sys.exit(1)
