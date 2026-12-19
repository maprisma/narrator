import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_narrator/app_theme.dart';
import 'package:maprisma_narrator/bridge.dart';
import 'package:maprisma_narrator/i18n.dart';
import 'package:maprisma_narrator/look.dart';
import 'package:maprisma_narrator/main.dart';
import 'package:maprisma_narrator/skin.dart';
import 'package:maprisma_ui/window_style.dart';

class _Bridge extends Bridge {
  _Bridge() : super(script: '/dev/null');
  @override
  Future<Json> request(Json payload) async => {
    'status': 'Ready',
    'backend_ready': true,
    'settings': <String, dynamic>{},
  };
}

void main() {
  // The skins themselves (ids, colours, recipes) are tested in maprisma-kit; here only the
  // app's wrapper: the kit's narrator recipe with the app's corner radius.
  test('applySkinToTheme is the kit applySkin with the narrator recipe and the app corners', () {
    final base = appTheme(Brightness.dark, const {}, 10);
    expect(identical(applySkinToTheme(base, 'native'), base), isTrue);
    expect(identical(applySkinToTheme(base, null), base), isTrue);
    const tweaks = SkinTweaks(recipe: SkinRecipe.narrator);
    for (final name in appSkins.skip(1)) {
      expect(applySkinToTheme(base, name) == applySkin(base, name, radius: 10, tweaks: tweaks), isTrue, reason: name);
      expect(applySkinToTheme(base, name, radius: 4) == applySkin(base, name, radius: 4, tweaks: tweaks), isTrue, reason: name);
    }
    // The recipe matters: the kit's default (classic) builds another theme.
    expect(applySkinToTheme(base, 'zen') == applySkin(base, 'zen', radius: 10), isFalse);
    expect((applySkinToTheme(base, 'zen').cardTheme.shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(10));
    expect((applySkinToTheme(ThemeData(), 'zen').cardTheme.shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(12));
    expect(applySkinToTheme(base, 'disco').extension<AppSkin>()!.skin, 'disco');
  });

  test('a saved skin is read leniently (trimmed, any case); labels go through the app catalog', () {
    expect(LookSettings.fromJson({'skin': ' Disco '}).skin, 'disco');
    expect(LookSettings.fromJson({'skin': 'ZEN'}).skin, 'zen');
    expect(LookSettings.fromJson({'skin': 'neon'}).skin, 'native');
    final language = interfaceLanguage.value;
    addTearDown(() => interfaceLanguage.value = language);
    interfaceLanguage.value = 'de';
    expect(skinLabel('native', tr), 'Nativ');
    expect(skinLabel('zen', tr), 'Zen');
  });

  test('theme, extensions and window transparency compose', () {
    final base = appTheme(
      Brightness.dark,
      const {},
      6,
      fonts: const {'ui': 'Example', 'mono': 'Mono'},
    );
    expect(identical(applySkinToTheme(base, 'native'), base), isTrue);
    for (final name in appSkins.skip(1)) {
      final style = skinStyle(name)!;
      final theme = applySkinToTheme(base, name, radius: 6);
      expect(theme.colorScheme.primary, style.accent);
      expect(theme.colorScheme.surface, style.windowBg);
      expect(theme.colorScheme.onSurface, style.foreground);
      expect(theme.extension<Corners>()!.radius, 6);
      expect(theme.extension<AppFonts>()!.mono, 'Mono');
      expect(theme.extension<StateColors>(), isNotNull);
      expect(
        (theme.cardTheme.shape as RoundedRectangleBorder).side.width,
        style.borderWidth,
      );
      final glass = withWindowAlpha(theme, .6);
      expect(glass.scaffoldBackgroundColor.a, closeTo(.6, .001));
      expect(glass.cardTheme.color!.a, closeTo(.8, .001));
      expect(glass.dialogTheme.backgroundColor!.a, 1);
      expect(glass.popupMenuTheme.color!.a, 1);
      expect(glass.menuTheme.style!.backgroundColor!.resolve({})!.a, 1);
    }
  });

  test('settings preserve other keys and omit Follow Maprisma', () {
    final dir = Directory.systemTemp.createTempSync('skin-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/settings.json')
      ..writeAsStringSync('{"language":"de","corners":"rounded"}');
    saveLook(skin: 'disco', file: file);
    expect(readLook(file).skin, 'disco');
    expect(jsonDecode(file.readAsStringSync()), {
      'language': 'de',
      'corners': 'rounded',
      'skin': 'disco',
    });
    saveLook(skin: 'follow', file: file);
    expect(jsonDecode(file.readAsStringSync()), {
      'language': 'de',
      'corners': 'rounded',
    });
    expect(LookSettings.fromJson({'skin': 'bogus'}).skin, 'native');
    expect(LookSettings.fromJson({}).skin, 'follow');
  });

  testWidgets('selecting a skin saves and applies it live', (tester) async {
    final dir = Directory.systemTemp.createTempSync('skin-widget-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final original = lookSettingsFile;
    lookSettingsFile = () => File('${dir.path}/settings.json');
    look.value = const LookSettings();
    addTearDown(() {
      lookSettingsFile = original;
      look.value = const LookSettings();
    });
    tester.view.physicalSize = const Size(900, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(SettingsApp(bridge: _Bridge()));
    await tester.pump();
    expect(find.text('App skin'), findsWidgets);
    final button = find.byWidgetPredicate(
      (w) =>
          w is OutlinedButton &&
          w.child is Row &&
          find
              .descendant(of: find.byWidget(w), matching: find.text('Follow Maprisma'))
              .evaluate()
              .isNotEmpty,
    );
    await tester.tap(button.first);
    await tester.pump();
    await tester.tap(find.text('Disco').last);
    await tester.pump();
    await tester.pump();
    expect(look.value.skin, 'disco');
    expect(jsonDecode(lookSettingsFile().readAsStringSync())['skin'], 'disco');
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.dark);
    expect(app.darkTheme!.colorScheme.primary, skinStyle('disco')!.accent);
    await tester.pumpWidget(const SizedBox());
  });
}
