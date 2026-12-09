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

The AppDir top (desktop entry, icon, .DirIcon, AppRun), appimagetool and the checksum are done by
packaging/appimage.py, a byte-identical copy of maprisma-kit-rs tools/appimage.py (never edit it here:
the kit's tools/check-appimage.py compares the copies, `--write` refreshes them); this script builds
the Flutter bundle and the Rust helpers and lays out usr/. The AppRun text stays here: it also
exports the backend folder and PYTHONDONTWRITEBYTECODE, which the shared apprun() does not write.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.dont_write_bytecode = True  # no packaging/__pycache__ from the import below
import appimage  # noqa: E402  (packaging/appimage.py)

APP_ID = 'com.maprisma.Narrator'
APP_SLUG = 'maprisma-narrator'
FLUTTER_BIN = Path('/mnt/Data/flutter/bin')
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
    parser.add_argument('--tool', type=Path, help='appimagetool (default: the pinned, checked one)')
    parser.add_argument('--runtime', type=Path, help='type2 runtime (default: the pinned, checked one)')
    parser.add_argument('--skip-build', action='store_true',
                        help='Package existing cargo/flutter release outputs without rebuilding')
    args = parser.parse_args()

    ver = version()
    try:
        tool, runtime = appimage.tools(args.tool, args.runtime)
    except appimage.AppImageError as error:
        sys.exit(f'Error: {error}')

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

    with tempfile.TemporaryDirectory(prefix='appimage-usr-', dir=dist) as temp:
        usr = Path(temp) / 'usr'
        shutil.copytree(bundle, usr / f'lib/{APP_SLUG}', symlinks=True)

        bin_dir = usr / 'bin'
        bin_dir.mkdir(parents=True, exist_ok=True)
        for name in RUST_BINS:
            dst = bin_dir / name
            shutil.copy2(ROOT / 'target/release' / name, dst)
            dst.chmod(0o755)
        (bin_dir / APP_SLUG).symlink_to(f'../lib/{APP_SLUG}/{APP_SLUG}')

        shutil.copytree(
            ROOT / 'backend',
            usr / f'share/{APP_SLUG}/backend',
            ignore=shutil.ignore_patterns('__pycache__', '*.pyc', '*.pyo'),
        )

        icons_dir = usr / 'share/icons/hicolor/scalable/apps'
        icons_dir.mkdir(parents=True, exist_ok=True)
        for icon_name in ICONS:
            shutil.copy2(ROOT / 'data/icons' / icon_name, icons_dir / icon_name)
        primary_icon = ROOT / 'data/icons' / ICONS[0]
        shutil.copy2(primary_icon, icons_dir / f'{APP_ID}.svg')

        desktop_text = render_desktop(ROOT / f'data/{APP_ID}.desktop')
        apps_dir = usr / 'share/applications'
        apps_dir.mkdir(parents=True, exist_ok=True)
        (apps_dir / f'{APP_ID}.desktop').write_text(desktop_text, encoding='utf-8')

        notices = ROOT / 'THIRD_PARTY_NOTICES.md'
        if notices.is_file():
            shutil.copy2(notices, usr / 'share/THIRD_PARTY_NOTICES.md')

        try:
            digest = appimage.build(out=out, desktop=apps_dir / f'{APP_ID}.desktop',
                                    icon=icons_dir / f'{APP_ID}.svg', apprun=APPRUN, usr=usr,
                                    license_file=ROOT / 'LICENSE', tool=tool, runtime=runtime)
        except appimage.AppImageError as error:
            sys.exit(f'Error: {error}')

    print(f'\n{out}\nsha256 {digest}')


if __name__ == '__main__':
    main()
