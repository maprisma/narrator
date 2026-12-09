// The desktop's palette, corners, and fonts from fake session files and a fake ProcessRunner
// (never the real hyprctl, gsettings, or desktop configs), and the window's theme built from it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/process.dart';
import 'package:maprisma_narrator/app_theme.dart';
import 'package:maprisma_narrator/bridge.dart';
import 'package:maprisma_narrator/desktop_look.dart';
import 'package:maprisma_narrator/look.dart';
import 'package:maprisma_narrator/main.dart';

const scheme = {
  'colours': {
    'primary': 'E78A4E',
    'surface': '231a13',
    'onSurface': 'e8d5b7',
    'outline': '9c8a78',
    'surfaceContainerHighest': '3c2f25',
    'error': 'ea6962',
    'yellow': 'd8a657',
    'peach': 'e78a4e',
    'green': 'a9b665',
    'onPrimary': 'zzzzzz',
  },
};

class _Bridge extends Bridge {
  _Bridge() : super(script: '/nonexistent');
  @override
  Future<Json> request(Json payload) async => {};
}

class _FakeRunner implements ProcessRunner {
  _FakeRunner(this.handler);

  final RunOutput Function(List<String> argv) handler;
  final List<List<String>> calls = [];

  @override
  Future<RunOutput> run(
    List<String> argv, {
    Duration? timeout,
    int? maxBytes,
    String? stdin,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    calls.add(List<String>.of(argv));
    return handler(argv);
  }
}

class _SlowRunner implements ProcessRunner {
  _SlowRunner(this.gate, this.handler);

  final Future<void> gate;
  final RunOutput Function() handler;

  @override
  Future<RunOutput> run(
    List<String> argv, {
    Duration? timeout,
    int? maxBytes,
    String? stdin,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    await gate;
    return handler();
  }
}

void main() {
  late Directory tmp;
  late Map<String, String> env;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('desktop-look-test-');
    env = {'HOME': tmp.path};
    // The window's own settings (corners): none, never the user's file.
    lookSettingsFile = () => File('${tmp.path}/interface.json');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File file(String path) => File('${tmp.path}/$path')..createSync(recursive: true);

  test('Hyprland: Maprisma Shell scheme.json, XDG_STATE_HOME, and rounding', () {
    env['XDG_CURRENT_DESKTOP'] = 'Hyprland';
    expect(readDesktopLook(env: env, root: tmp.path), const DesktopLook(desktop: 'hyprland'));
    file('.local/state/maprisma-shell/scheme.json').writeAsStringSync(jsonEncode(scheme));
    final look = readDesktopLook(env: env, root: tmp.path, hyprRounding: 15);
    expect(look.colors, {
      'accent': '#e78a4e',
      'background': '#231a13',
      'foreground': '#e8d5b7',
      'muted': '#9c8a78',
      'selection': '#3c2f25',
      'red': '#ea6962',
      'yellow': '#d8a657',
      'orange': '#e78a4e',
      'green': '#a9b665',
    });
    expect(look.rounding, 15);
    expect(look.isDark, isTrue);
    // XDG_STATE_HOME moves it.
    env['XDG_STATE_HOME'] = '${tmp.path}/elsewhere';
    expect(readDesktopLook(env: env, root: tmp.path).colors, isEmpty);
  });

  test('KDE: kdeglobals colors, rounding 8, and light/dark fallbacks', () {
    env['XDG_CURRENT_DESKTOP'] = 'KDE';
    file('.config/kdeglobals').writeAsStringSync('''
[Colors:Window]
BackgroundNormal=35,26,19
ForegroundNormal=232,213,183
ForegroundInactive=156,138,120

[Colors:View]
ForegroundNegative=234,105,98
DecorationFocus=1,2,3

[General]
AccentColor=231,138,78
''');
    final look = readDesktopLook(env: env, root: tmp.path);
    expect(look.desktop, 'kde');
    expect(look.rounding, 8);
    expect(look.isDark, isTrue);
    expect(look.colors['accent'], '#e78a4e'); // AccentColor before DecorationFocus
    expect(look.colors['background'], '#231a13');
    expect(look.colors['foreground'], '#e8d5b7');
    expect(look.colors['muted'], '#9c8a78');
    expect(look.colors['red'], '#ea6962');
    expect(look.colors['green'], '#8ff0a4'); // dark fallback

    file('.config/kdeglobals').writeAsStringSync('[Colors:Window]\nBackgroundNormal=250,250,250\n');
    final light = readDesktopLook(env: env, root: tmp.path);
    expect(light.isDark, isFalse);
    expect(light.colors['accent'], '#3daee9');
    expect(light.colors['foreground'], '#323233'); // light fallback
  });

  test('COSMIC v1: RON float structs and radius_s', () {
    env['XDG_CURRENT_DESKTOP'] = 'COSMIC';
    file('.config/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark').writeAsStringSync('false');
    const dir = '.config/cosmic/com.system76.CosmicTheme.Light/v1';
    file('$dir/accent').writeAsStringSync(
      '(base: (red: 1.0, green: 0.5, blue: 0.0, alpha: 1.0), hover: (red: 0.0, green: 0.0, blue: 0.0))',
    );
    file('$dir/background').writeAsStringSync(
      '(base: (red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0), on: (red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))',
    );
    file('$dir/corner_radii').writeAsStringSync(
      '(radius_0: (0.0, 0.0, 0.0, 0.0), radius_s: (8.0, 8.0, 8.0, 8.0), radius_m: (16.0, 16.0, 16.0, 16.0))',
    );
    final look = readDesktopLook(env: env, root: tmp.path);
    expect(look.desktop, 'cosmic');
    expect(look.colors['accent'], '#ff8000');
    expect(look.colors['background'], '#ffffff');
    expect(look.colors['foreground'], '#000000');
    expect(look.rounding, 8);
    expect(look.isDark, isFalse);
  });

  test('COSMIC v2: "#RRGGBBAA" hex colors with empty v1, user before system', () {
    env['XDG_CURRENT_DESKTOP'] = 'COSMIC';
    file('.config/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark').writeAsStringSync('true');
    Directory('${tmp.path}/.config/cosmic/com.system76.CosmicTheme.Dark/v1').createSync(recursive: true);
    const dir = '.config/cosmic/com.system76.CosmicTheme.Dark/v2';
    file('$dir/accent').writeAsStringSync('(base: "#8fbc8fff", on: "#1a2125ff")');
    file('$dir/background').writeAsStringSync('(base: "#1a2125ff", on: "#e5ecf0ff")');
    file('$dir/corner_radii').writeAsStringSync(
      '(radius_0: (0.0, 0.0, 0.0, 0.0), radius_s: (4.0, 4.0, 4.0, 4.0), radius_m: (16.0, 16.0, 16.0, 16.0))',
    );
    // System v1 defaults come only after the user's v2.
    file('usr/share/cosmic/com.system76.CosmicTheme.Dark/v1/accent')
        .writeAsStringSync('(base: (red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))');
    file('usr/share/cosmic/com.system76.CosmicTheme.Dark/v1/corner_radii')
        .writeAsStringSync('(radius_s: (12.0, 12.0, 12.0, 12.0))');

    var look = readDesktopLook(env: env, root: tmp.path);
    expect(look.colors['accent'], '#8fbc8f');
    expect(look.colors['background'], '#1a2125');
    expect(look.colors['foreground'], '#e5ecf0');
    expect(look.rounding, 4);
    expect(look.isDark, isTrue);

    // Without user config, falls back to system defaults under root.
    Directory('${tmp.path}/.config/cosmic/com.system76.CosmicTheme.Dark').deleteSync(recursive: true);
    look = readDesktopLook(env: env, root: tmp.path);
    expect(look.colors['accent'], '#ff0000');
    expect(look.rounding, 12);
  });

  test('other desktops: empty colors and null rounding', () {
    env['XDG_CURRENT_DESKTOP'] = 'Sway';
    expect(readDesktopLook(env: env, root: tmp.path), const DesktopLook());
  });

  test('desktopName falls back to session variables and live Hyprland socket', () {
    expect(desktopName({'XDG_SESSION_DESKTOP': 'KDE', 'DESKTOP_SESSION': 'plasma'}), 'kde');
    expect(desktopName({'DESKTOP_SESSION': '/usr/share/wayland-sessions/plasmawayland.desktop'}), 'kde');
    expect(desktopName({'XDG_SESSION_DESKTOP': 'COSMIC'}), 'cosmic');
    expect(desktopName({'DESKTOP_SESSION': 'hyprland-uwsm'}), 'hyprland');
    expect(desktopName({'HYPRLAND_INSTANCE_SIGNATURE': 'abc'}), 'other');
    file('run/hypr/abc/.socket.sock');
    final run = '${tmp.path}/run';
    expect(desktopName({'HYPRLAND_INSTANCE_SIGNATURE': 'abc', 'XDG_RUNTIME_DIR': run}), 'hyprland');
    expect(desktopName({'HYPRLAND_INSTANCE_SIGNATURE': 'gone', 'XDG_RUNTIME_DIR': run}), 'other');
    expect(desktopName({'HYPRLAND_INSTANCE_SIGNATURE': '../hypr/abc', 'XDG_RUNTIME_DIR': run}), 'other');
    expect(desktopName({'XDG_CURRENT_DESKTOP': 'KDE', 'HYPRLAND_INSTANCE_SIGNATURE': 'abc', 'XDG_RUNTIME_DIR': run}), 'kde');
    expect(desktopName({'KDE_FULL_SESSION': 'true'}), 'kde');
    expect(desktopName({'XDG_CURRENT_DESKTOP': '', 'DESKTOP_SESSION': 'sway'}), 'other');
    expect(desktopName({'XDG_CURRENT_DESKTOP': 'Sway', 'KDE_FULL_SESSION': 'true'}), 'other');
  });

  test('fonts: COSMIC CosmicTk (v2 first), KDE kdeglobals, Hyprland gtkFonts', () {
    env['XDG_CURRENT_DESKTOP'] = 'COSMIC';
    expect(readDesktopLook(env: env, root: tmp.path).fonts, isEmpty);
    const tk = '.config/cosmic/com.system76.CosmicTk';
    file('$tk/v1/interface_font').writeAsStringSync('(\n    family: "Old Sans",\n    weight: Normal,\n)');
    file('$tk/v2/interface_font').writeAsStringSync('(\n    family: "Open Sans",\n    weight: Normal,\n)');
    file('$tk/v1/monospace_font').writeAsStringSync('(\n    family: "Hack",\n    weight: Normal,\n)');
    expect(readDesktopLook(env: env, root: tmp.path).fonts, {'ui': 'Open Sans', 'mono': 'Hack'});

    env['XDG_CURRENT_DESKTOP'] = 'KDE';
    file('.config/kdeglobals')
        .writeAsStringSync('[General]\nfixed=Hack,10,-1,5,400,0,0,0,0,0\nfont=Noto Sans,10,-1,5,400,0,0,0,0,0\n');
    expect(readDesktopLook(env: env, root: tmp.path).fonts, {'ui': 'Noto Sans', 'mono': 'Hack'});

    env['XDG_CURRENT_DESKTOP'] = 'Hyprland';
    expect(readDesktopLook(env: env, root: tmp.path, gtkFonts: ('Noto Sans', null)).fonts, {'ui': 'Noto Sans'});
    expect(readDesktopLook(env: env, root: tmp.path).fonts, isEmpty);
  });

  test('DesktopLookWatcher: files every 5 s, hyprctl and gsettings every 30 s', () async {
    env['XDG_CURRENT_DESKTOP'] = 'Hyprland';
    var hyprCalls = 0;
    var gsettingsCalls = 0;
    final runner = _FakeRunner((argv) {
      if (argv.first == 'hyprctl') {
        final r = 10 + hyprCalls++;
        return RunOutput(exitCode: 0, stdout: '{"int": $r}');
      }
      if (argv.first == 'gsettings') {
        gsettingsCalls++;
        final key = argv.last;
        if (key == 'font-name') return const RunOutput(exitCode: 0, stdout: "'Noto Sans  10'\n");
        if (key == 'monospace-font-name') return const RunOutput(exitCode: 0, stdout: "'Hack, 10.5'\n");
      }
      return const RunOutput(exitCode: 1);
    });

    final watcher = DesktopLookWatcher(env: env, root: tmp.path, processRunner: runner);
    final t0 = DateTime(2026);
    final initial = await watcher.read(now: t0);
    expect(initial.rounding, 10);
    expect(initial.fonts, {'ui': 'Noto Sans', 'mono': 'Hack'});
    expect(hyprCalls, 1);
    expect(gsettingsCalls, 2);

    // File changed, but within 5 s -> still cached.
    final schemeFile = file('.local/state/maprisma-shell/scheme.json')..writeAsStringSync(jsonEncode(scheme));
    expect((await watcher.read(now: t0.add(const Duration(seconds: 2)))).colors, isEmpty);
    expect(hyprCalls, 1);
    expect(gsettingsCalls, 2);

    // At 5 s -> files re-read, subprocesses stay cached.
    final fresh = await watcher.read(now: t0.add(const Duration(seconds: 5)));
    expect(fresh.colors['background'], '#231a13');
    expect(fresh.rounding, 10);
    expect(hyprCalls, 1);
    expect(gsettingsCalls, 2);

    // At 28 s -> files re-read, subprocesses still cached.
    await watcher.read(now: t0.add(const Duration(seconds: 28)));
    expect(hyprCalls, 1);
    expect(gsettingsCalls, 2);

    // At 30 s (only 2 s after 28 s file read!) -> subprocesses refresh immediately.
    schemeFile.deleteSync();
    final updated = await watcher.read(now: t0.add(const Duration(seconds: 30)));
    expect(updated.rounding, 11);
    expect(updated.colors, isEmpty);
    expect(hyprCalls, 2);
    expect(gsettingsCalls, 4);
  });

  test('DesktopLookWatcher on COSMIC and KDE skips subprocesses; other runs gsettings only', () async {
    for (final desktop in const ['COSMIC', 'KDE']) {
      final runner = _FakeRunner((_) => const RunOutput(exitCode: 0, stdout: ''));
      final watcher = DesktopLookWatcher(env: {...env, 'XDG_CURRENT_DESKTOP': desktop}, root: tmp.path, processRunner: runner);
      await watcher.read(now: DateTime(2026));
      expect(runner.calls, isEmpty, reason: desktop);
    }

    final otherRunner = _FakeRunner((argv) {
      if (argv.first == 'gsettings' && argv.last == 'font-name') {
        return const RunOutput(exitCode: 0, stdout: "'Noto Sans 10'\n");
      }
      return const RunOutput(exitCode: 1);
    });
    final otherWatcher = DesktopLookWatcher(env: {...env, 'XDG_CURRENT_DESKTOP': 'Sway'}, root: tmp.path, processRunner: otherRunner);
    final look = await otherWatcher.read(now: DateTime(2026));
    expect(look.fonts, {'ui': 'Noto Sans'});
    expect(otherRunner.calls.map((c) => c.first), everyElement('gsettings'));
  });

  test('DesktopLookWatcher: failed subprocesses, coalescing, and isDark equality', () async {
    env['XDG_CURRENT_DESKTOP'] = 'Hyprland';
    final failRunner = _FakeRunner((_) => const RunOutput(exitCode: 1, stdout: 'garbage'));
    final failing = DesktopLookWatcher(env: env, root: tmp.path, processRunner: failRunner);
    final bad = await failing.read(now: DateTime(2026));
    expect(bad.rounding, isNull);
    expect(bad.fonts, isEmpty);

    // Overlapping reads coalesce into a single subprocess pass.
    final gate = Completer<void>();
    var calls = 0;
    final slowRunner = _SlowRunner(gate.future, () {
      calls++;
      return const RunOutput(exitCode: 0, stdout: '{"int": 12}');
    });
    final watcher = DesktopLookWatcher(env: env, root: tmp.path, processRunner: slowRunner);
    final t0 = DateTime(2026);
    final f1 = watcher.read(now: t0);
    final f2 = watcher.read(now: t0.add(const Duration(seconds: 1)));
    gate.complete();
    final results = await Future.wait([f1, f2]);
    expect(results[0], results[1]);
    expect(results[0].rounding, 12);
    // 1 hyprctl + 2 gsettings calls total (not doubled).
    expect(calls, 3);

    // isDark is included in equality and hashCode.
    final dark = DesktopLook.fromKit({'desktop': 'cosmic', 'colors': const <String, String>{}, 'is_dark': true});
    final light = DesktopLook.fromKit({'desktop': 'cosmic', 'colors': const <String, String>{}, 'is_dark': false});
    expect(dark, isNot(equals(light)));
  });

  testWidgets("the window takes the desktop's palette and corners", (tester) async {
    desktopLook.value = const DesktopLook(
      desktop: 'hyprland',
      colors: {'background': '#231a13', 'accent': '#e78a4e', 'foreground': '#e8d5b7', 'green': '#a9b665'},
      rounding: 15,
    );
    addTearDown(() => desktopLook.value = const DesktopLook());
    await tester.pumpWidget(SettingsApp(bridge: _Bridge()));
    final context = tester.element(find.byType(Scaffold).first);
    final theme = Theme.of(context);
    expect(theme.colorScheme.surface, const Color(0xff231a13));
    expect(theme.colorScheme.primary, const Color(0xffe78a4e));
    expect(theme.colorScheme.onSurface, const Color(0xffe8d5b7));
    expect(theme.colorScheme.onPrimary, Colors.white); // luminance .36: white text on the accent
    expect(theme.brightness, Brightness.dark);
    expect(stateColors(context).ok, const Color(0xffa9b665));
    look.value = readLook();
    await tester.pump();
    expect(Theme.of(context).extension<Corners>()!.radius, 15); // Corners: Like the desktop
    // A new scheme: the window follows.
    desktopLook.value =
        const DesktopLook(desktop: 'hyprland', colors: {'background': '#fafafa', 'accent': '#3584e4'}, rounding: 0);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1)); // the theme's change animation
    final light = Theme.of(tester.element(find.byType(Scaffold).first));
    expect(light.colorScheme.surface, const Color(0xfffafafa));
    expect(light.brightness, Brightness.light);
    expect(light.extension<Corners>()!.radius, 0);
  });

  testWidgets("the window takes the desktop's fonts", (tester) async {
    desktopLook.value = const DesktopLook(desktop: 'kde', fonts: {'ui': 'Noto Sans', 'mono': 'Hack'});
    addTearDown(() => desktopLook.value = const DesktopLook());
    await tester.pumpWidget(SettingsApp(bridge: _Bridge()));
    final context = tester.element(find.byType(Scaffold).first);
    expect(Theme.of(context).textTheme.bodyMedium!.fontFamily, 'Noto Sans');
    expect(monoFont(context), 'Hack');
  });
}
