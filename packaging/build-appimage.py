#!/usr/bin/env python3
"""Build the Maprisma Narrator AppImage:
dist/Maprisma-Narrator-<version>-x86_64.AppImage and its SHA-256.

The AppDir bundles the Flutter Linux release build under usr/lib/maprisma-narrator,
the Rust helpers (maprisma-narrator-applet, maprisma-narrator-desktop,
maprisma-narrator-tray) under usr/bin, the Python backend under
usr/share/maprisma-narrator/backend, desktop metadata and icons under usr/share,
and at the top the desktop entry, icon and AppRun. appimagetool and its runtime
are pinned, checked files (no download while building):

    packaging/build-appimage.py [--tool <appimagetool>] [--runtime <runtime-x86_64>] [--skip-build]

defaults ~/Applications/appimagetool-1.9.1-x86_64.AppImage and
~/Applications/appimage-runtime-20251108-x86_64 (AppImage/type2-runtime release 20251108).
"""
import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_ID = 'com.maprisma.Narrator'
APP_SLUG = 'maprisma-narrator'
FLUTTER_BIN = Path('/mnt/Data/flutter/bin')
TOOL = Path.home() / 'Applications/appimagetool-1.9.1-x86_64.AppImage'
TOOL_SHA = 'ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0'
RUNTIME = Path.home() / 'Applications/appimage-runtime-20251108-x86_64'
RUNTIME_SHA = '2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d'
RUST_BINS = (
    'maprisma-narrator-applet',
    'maprisma-narrator-desktop',
    'maprisma-narrator-tray',
)
ICONS = (
    'io.github.ubruckhaus.CosmicMaprismaNarrator-symbolic.svg',
    'io.github.ubruckhaus.CosmicMaprismaNarrator-active-symbolic.svg',
)
APPRUN = '''#!/bin/sh
here="$(dirname "$(readlink -f "$0")")"
export PATH="$here/usr/bin:$PATH"
export XDG_DATA_DIRS="$here/usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
export SCREEN_NARRATOR_BACKEND="${SCREEN_NARRATOR_BACKEND:-$here/usr/share/maprisma-narrator/backend}"
export PYTHONDONTWRITEBYTECODE=1
exec "$here/usr/lib/maprisma-narrator/maprisma-narrator" "$@"
'''


def version() -> str:
    text = (ROOT / 'settings/pubspec.yaml').read_text(encoding='utf-8')
    match = re.search(r'^version:\s*([^+\s]+)', text, re.MULTILINE)
    if not match:
        sys.exit('Could not parse version from settings/pubspec.yaml')
    return match.group(1)


def checked(path: Path, sha: str) -> Path:
    if not path.is_file():
        sys.exit(f'{path} is missing')
    if hashlib.sha256(path.read_bytes()).hexdigest() != sha:
        sys.exit(f'{path} is not the pinned file (SHA-256 differs)')
    return path


def build_artifacts() -> None:
    env = os.environ.copy()
    if FLUTTER_BIN.is_dir():
        env['PATH'] = f"{FLUTTER_BIN}:{env.get('PATH', '')}"
    subprocess.run(['cargo', 'build', '--release'], cwd=ROOT, env=env, check=True)
    subprocess.run(['flutter', 'build', 'linux', '--release'], cwd=ROOT / 'settings', env=env, check=True)


def render_desktop(src: Path) -> str:
    lines = []
    for line in src.read_text(encoding='utf-8').splitlines():
        if line.startswith('Icon='):
            lines.append(f'Icon={APP_ID}')
        elif line.startswith('Exec='):
            lines.append(f'Exec={APP_SLUG}')
        elif line.startswith('NoDisplay='):
            continue
        else:
            lines.append(line)
    return '\n'.join(lines) + '\n'


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--tool', type=Path, default=TOOL)
    parser.add_argument('--runtime', type=Path, default=RUNTIME)
    parser.add_argument('--skip-build', action='store_true',
                        help='Package existing cargo/flutter release outputs without rebuilding')
    args = parser.parse_args()

    ver = version()
    tool = checked(args.tool, TOOL_SHA) if args.tool == TOOL else args.tool
    runtime = checked(args.runtime, RUNTIME_SHA) if args.runtime == RUNTIME else args.runtime

    if not args.skip_build:
        build_artifacts()

    bundle = ROOT / 'settings/build/linux/x64/release/bundle'
    if not (bundle / APP_SLUG).is_file():
        sys.exit(f'Flutter release bundle missing at {bundle}')
    for name in RUST_BINS:
        binary = ROOT / 'target/release' / name
        if not binary.is_file():
            sys.exit(f'Rust release binary missing at {binary}')

    dist = ROOT / 'dist'
    dist.mkdir(parents=True, exist_ok=True)
    out = dist / f'Maprisma-Narrator-{ver}-x86_64.AppImage'

    with tempfile.TemporaryDirectory(prefix='appimage-', dir=dist) as temp:
        appdir = Path(temp) / 'MaprismaNarrator.AppDir'
        shutil.copytree(bundle, appdir / f'usr/lib/{APP_SLUG}', symlinks=True)

        bin_dir = appdir / 'usr/bin'
        bin_dir.mkdir(parents=True, exist_ok=True)
        for name in RUST_BINS:
            dst = bin_dir / name
            shutil.copy2(ROOT / 'target/release' / name, dst)
            dst.chmod(0o755)
        (bin_dir / APP_SLUG).symlink_to(f'../lib/{APP_SLUG}/{APP_SLUG}')

        shutil.copytree(
            ROOT / 'backend',
            appdir / f'usr/share/{APP_SLUG}/backend',
            ignore=shutil.ignore_patterns('__pycache__', '*.pyc', '*.pyo'),
        )

        icons_dir = appdir / 'usr/share/icons/hicolor/scalable/apps'
        icons_dir.mkdir(parents=True, exist_ok=True)
        for icon_name in ICONS:
            shutil.copy2(ROOT / 'data/icons' / icon_name, icons_dir / icon_name)
        primary_icon = ROOT / 'data/icons' / ICONS[0]
        shutil.copy2(primary_icon, icons_dir / f'{APP_ID}.svg')
        shutil.copy2(primary_icon, appdir / f'{APP_ID}.svg')
        (appdir / '.DirIcon').symlink_to(f'{APP_ID}.svg')

        desktop_text = render_desktop(ROOT / f'data/{APP_ID}.desktop')
        apps_dir = appdir / 'usr/share/applications'
        apps_dir.mkdir(parents=True, exist_ok=True)
        (apps_dir / f'{APP_ID}.desktop').write_text(desktop_text, encoding='utf-8')
        (appdir / f'{APP_ID}.desktop').write_text(desktop_text, encoding='utf-8')

        shutil.copy2(ROOT / 'LICENSE', appdir / 'usr/share/LICENSE')
        notices = ROOT / 'THIRD_PARTY_NOTICES.md'
        if notices.is_file():
            shutil.copy2(notices, appdir / 'usr/share/THIRD_PARTY_NOTICES.md')

        apprun = appdir / 'AppRun'
        apprun.write_text(APPRUN, encoding='utf-8')
        apprun.chmod(0o755)

        out.unlink(missing_ok=True)
        env = {**os.environ, 'ARCH': 'x86_64', 'APPIMAGE_EXTRACT_AND_RUN': '1'}
        subprocess.run(
            [str(tool), '--runtime-file', str(runtime), str(appdir), str(out)],
            env=env,
            check=True,
        )

    digest = hashlib.sha256(out.read_bytes()).hexdigest()
    (dist / f'{out.name}.sha256').write_text(f'{digest}  {out.name}\n', encoding='utf-8')
    print(f'\n{out}\nsha256 {digest}')


if __name__ == '__main__':
    main()
