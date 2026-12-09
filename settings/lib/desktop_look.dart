// The desktop's palette, window corners, and fonts, backed by maprisma_core_kit:
// Maprisma Shell's scheme.json + hyprctl + gsettings on Hyprland, COSMIC v2/v1 theme and
// CosmicTk fonts on COSMIC, kdeglobals on KDE; nothing elsewhere. Pure Dart: no Flutter, so it is
// tested without a window.

import 'dart:async';
import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart' as kit;
import 'package:maprisma_core_kit/files.dart' as kit_files;
import 'package:maprisma_core_kit/process.dart' show ProcessRunner;

/// `{accent, background, foreground, muted, selection, red, yellow, orange, green}` as `#rrggbb`
/// (only those the desktop knows), the windows' corner [rounding] (null: unknown) and whether the
/// background is dark (null: no background). [fonts]: the desktop's interface and monospace
/// families `{ui, mono}`, each left out when unknown.
class DesktopLook {
  const DesktopLook({
    this.desktop = 'other',
    this.colors = const {},
    this.rounding,
    this.fonts = const {},
  }) : _isDark = null;

  const DesktopLook._(
    this._isDark, {
    required this.desktop,
    required this.colors,
    required this.rounding,
    required this.fonts,
  });

  factory DesktopLook.fromKit(Map<String, dynamic> raw) {
    Map<String, String> stringMap(Object? value) => value is Map
        ? {
            for (final e in value.entries)
              if (e.key is String && e.value is String) e.key as String: e.value as String,
          }
        : const {};
    return DesktopLook._(
      raw['is_dark'] is bool ? raw['is_dark'] as bool : null,
      desktop: raw['desktop'] is String ? raw['desktop'] as String : 'other',
      colors: stringMap(raw['colors']),
      rounding: raw['rounding'] is int ? raw['rounding'] as int : null,
      fonts: stringMap(raw['fonts']),
    );
  }

  final String desktop;
  final Map<String, String> colors;
  final int? rounding;
  final Map<String, String> fonts;
  final bool? _isDark;

  bool? get isDark {
    if (_isDark != null) return _isDark;
    final bg = colors['background'];
    if (bg == null || bg.length != 7 || !bg.startsWith('#')) return null;
    final v = int.tryParse(bg.substring(1), radix: 16);
    if (v == null) return null;
    final r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255;
    return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 < 0.5;
  }

  @override
  bool operator ==(Object other) =>
      other is DesktopLook &&
      other.desktop == desktop &&
      other.rounding == rounding &&
      other.isDark == isDark &&
      other.colors.length == colors.length &&
      colors.entries.every((e) => other.colors[e.key] == e.value) &&
      other.fonts.length == fonts.length &&
      fonts.entries.every((e) => other.fonts[e.key] == e.value);

  @override
  int get hashCode => Object.hash(
        desktop,
        rounding,
        isDark,
        Object.hashAllUnordered(colors.entries.map((e) => '${e.key}=${e.value}')),
        Object.hashAllUnordered(fonts.entries.map((e) => '${e.key}=${e.value}')),
      );

  @override
  String toString() => 'DesktopLook($desktop, $colors, rounding: $rounding, fonts: $fonts)';
}

final _desktopSuffixRe = RegExp(r'\.desktop$');

kit.DesktopId _detectDesktop(Map<String, String> env) {
  final detected = kit.detectDesktop(env);
  if (detected != kit.DesktopId.other) return detected;
  if ((env['XDG_CURRENT_DESKTOP'] ?? '').trim().isNotEmpty) return detected;
  // Also recognise session-file paths (.desktop) and uwsm wrappers (e.g. hyprland-uwsm).
  final session = '${env['XDG_SESSION_DESKTOP'] ?? ''}:${env['DESKTOP_SESSION'] ?? ''}';
  for (final part in session.split(':')) {
    final name = part.split('/').last.replaceFirst(_desktopSuffixRe, '').toLowerCase();
    if (name == 'cosmic' || name.startsWith('cosmic-')) return kit.DesktopId.cosmic;
    if (name == 'kde' || name.startsWith('plasma')) return kit.DesktopId.kde;
    if (name.startsWith('hyprland')) return kit.DesktopId.hyprland;
  }
  return kit.DesktopId.other;
}

/// Active desktop id (`cosmic`, `kde`, `hyprland`, `other`) via `maprisma_core_kit`.
String desktopName(Map<String, String> env) => _detectDesktop(env).name;

kit.LookPaths _lookPaths(Map<String, String> env, String root) => kit.LookPaths(
      config: kit_files.xdgConfigHome(env),
      state: kit_files.xdgStateHome(env),
      root: root,
    );

/// The look of the desktop in [env] (default: this process' environment). [root] is the file
/// system's root (tests point it elsewhere); [hyprRounding] is Hyprland's `decoration:rounding`
/// and [gtkFonts] GTK's interface and monospace fonts for Hyprland and other desktops.
DesktopLook readDesktopLook({
  Map<String, String>? env,
  String root = '/',
  int? hyprRounding,
  (String?, String?)? gtkFonts,
}) {
  final e = env ?? Platform.environment;
  return DesktopLook.fromKit(
    kit.desktopLook(
      desktop: _detectDesktop(e),
      env: e,
      paths: _lookPaths(e, root),
      hyprRounding: hyprRounding,
      gtkFonts: gtkFonts,
    ),
  );
}

/// Re-reads the look while the app runs: the files at most every 5 s, `hyprctl` and (on
/// Hyprland and other desktops) `gsettings`' fonts at most every 30 s (Maprisma Theme can change
/// the scheme and fonts at any time).
class DesktopLookWatcher {
  DesktopLookWatcher({
    Map<String, String>? env,
    this.root = '/',
    ProcessRunner? processRunner,
  }) : env = env ?? Platform.environment {
    _hypr = kit.HyprRounding(
      processRunner: processRunner,
      environment: this.env,
      every: hyprctlEvery,
      clock: () => _now,
    );
    _gtk = kit.GtkFonts(
      processRunner: processRunner,
      environment: this.env,
      every: hyprctlEvery,
      clock: () => _now,
    );
  }

  final Map<String, String> env;
  final String root;
  late final kit.HyprRounding _hypr;
  late final kit.GtkFonts _gtk;
  static const filesEvery = Duration(seconds: 5), hyprctlEvery = Duration(seconds: 30);

  DateTime _now = DateTime.fromMillisecondsSinceEpoch(0);
  DesktopLook? _look;
  DateTime? _filesAt, _hyprAt, _gtkAt;
  Future<DesktopLook>? _inFlight;

  Future<DesktopLook> read({DateTime? now}) {
    final running = _inFlight;
    if (running != null) return running;
    final at = now ?? DateTime.now();
    final id = _detectDesktop(env);
    final hyprDue =
        id == kit.DesktopId.hyprland && (_hyprAt == null || at.difference(_hyprAt!).abs() >= hyprctlEvery);
    final gtkDue = (id == kit.DesktopId.hyprland || id == kit.DesktopId.other) &&
        (_gtkAt == null || at.difference(_gtkAt!).abs() >= hyprctlEvery);
    final filesDue = _look == null || _filesAt == null || at.difference(_filesAt!).abs() >= filesEvery;
    if (!filesDue && !hyprDue && !gtkDue) return Future.value(_look!);
    _now = at;
    late final Future<DesktopLook> future;
    future = () async {
      final raw = await kit.readDesktopLook(
        desktop: id,
        env: env,
        paths: _lookPaths(env, root),
        hypr: _hypr,
        gtk: _gtk,
      );
      if (hyprDue) _hyprAt = at;
      if (gtkDue) _gtkAt = at;
      _filesAt = at;
      return _look = DesktopLook.fromKit(raw);
    }()
        .whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    return _inFlight = future;
  }
}
