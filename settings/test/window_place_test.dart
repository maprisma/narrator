import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/process.dart' show RunOutput;
import 'package:maprisma_core_kit/testing.dart' show FakeProcessCall, FakeProcessRunner;
import 'package:maprisma_narrator/private_files.dart';
import 'package:maprisma_narrator/window.dart';

void main() {
  const clients = '[{"pid": 7, "floating": true, "fullscreen": 0, "at": [2860, 42], "size": [560, 700]},'
      '{"pid": 8, "floating": false, "fullscreen": 0, "at": [0, 0], "size": [10, 10]}]';
  const monitors = '[{"x": 0, "y": 0, "width": 3840, "height": 2160, "scale": 2.0}]';
  const hypr = {'XDG_CURRENT_DESKTOP': 'Hyprland'};

  test('places from hyprctl and the file; a place must stay on a screen', () {
    expect(hyprPosition(clients, 7), (2860, 42));
    expect(hyprPosition(clients, 8), isNull); // tiled
    expect(hyprPosition(clients, 9), isNull);
    expect(AppWindow.parsePlace({'x': -20, 'y': 42}), (-20, 42));
    expect(AppWindow.parsePlace({'x': 1.5, 'y': 2}), isNull);
    expect(AppWindow.parsePlace({'x': 200000, 'y': 2}), isNull);
    expect(AppWindow.parsePlace('x'), isNull);
    expect(onAMonitor(monitors, (1300, 42), (560, 700)), isTrue);
    expect(onAMonitor(monitors, (2000, 42), (560, 700)), isFalse); // past the 1920 px logical width
    expect(onAMonitor('nonsense', (0, 0), (560, 700)), isFalse);
  });

  test('the place is kept next to the size in window.json, and the size next to the place', () {
    final folder = Directory.systemTemp.createTempSync('window-place');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/sub/window.json');
    final window = AppWindow(channel: const MethodChannel('test/window-place'), file: () => file, defaultSize: const Size(640, 820));
    expect(window.readPlace(), isNull);
    window.savePlace(300, -60);
    expect(jsonDecode(file.readAsStringSync()), {'x': 300, 'y': -60});
    window.save(const Size(700, 500));
    expect(jsonDecode(file.readAsStringSync()), {'width': 700, 'height': 500, 'x': 300, 'y': -60});
    window.savePlace(10, 20);
    expect(window.readPlace(), (10, 20));
    expect(window.readSaved(), const Size(700, 500));
  });

  /// hyprctl, faked: `-j clients` answers [now] (this window is pid 7), `-j monitors` one 4K screen.
  FakeProcessRunner hyprctl(String Function() now) => FakeProcessRunner()
    ..onProgram('hyprctl', (FakeProcessCall call) {
      final out = call.argv.contains('clients') ? now() : call.argv.contains('monitors') ? monitors : '';
      return RunOutput(exitCode: 0, stdout: out, stderr: '');
    });

  test('a moved window is saved once; shown again it is moved back; only on Hyprland, never in tests', () async {
    var now = '[{"pid": 7, "floating": true, "fullscreen": 0, "at": [100, 50], "size": [560, 700]}]';
    final runner = hyprctl(() => now);
    final saved = <(int, int)>[];
    final keeper = WindowPlaceKeeper(
      saved: (300, 60),
      save: (x, y) async => saved.add((x, y)),
      environment: hypr,
      processRunner: runner,
      processId: 7,
      restoreDelay: Duration.zero,
    );
    await keeper.restore();
    expect(runner.argvs.last, ['hyprctl', 'eval', "hl.dispatch(hl.dsp.window.move({ x = 300, y = 60, window = 'pid:7' }))"]);
    await keeper.sample(); // still at 100,50 in the fake: that is where it is now
    expect(saved, [(100, 50)]);
    await keeper.sample();
    expect(saved, [(100, 50)]); // unchanged: not saved again
    now = '[{"pid": 7, "floating": false, "fullscreen": 0, "at": [0, 0], "size": [560, 700]}]';
    await keeper.sample();
    expect(saved, [(100, 50)]); // tiled: not the user's place

    expect(WindowPlaceKeeper(saved: null, save: (x, y) async {}, environment: const {'XDG_CURRENT_DESKTOP': 'KDE'}).active, isFalse);
    expect(WindowPlaceKeeper(saved: null, save: (x, y) async {}, environment: const {...hypr, 'FLUTTER_TEST': 'true'}).active, isFalse);
    // inactive: lifecycle changes ask nothing
    final quiet = hyprctl(() => now);
    WindowPlaceKeeper(saved: (1, 1), save: (x, y) async {}, environment: const {'XDG_CURRENT_DESKTOP': 'KDE'}, processRunner: quiet)
      ..lifecycle(placeLifecycle(AppLifecycleState.hidden))
      ..lifecycle(placeLifecycle(AppLifecycleState.resumed));
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(quiet.argvs, isEmpty);
  });

  test('the kit keeper through the app\'s window.json: hiding samples the place once more', () async {
    final folder = Directory.systemTemp.createTempSync('window-place');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/window.json');
    final window = AppWindow(channel: const MethodChannel('test/window-place'), file: () => file, defaultSize: const Size(640, 820));
    window.save(const Size(700, 500));
    const now = '[{"pid": 7, "floating": true, "fullscreen": 0, "at": [222, 111], "size": [560, 700]}]';
    final keeper = WindowPlaceKeeper(
      saved: window.readPlace(),
      save: (x, y) async => window.savePlace(x, y),
      environment: hypr,
      processRunner: hyprctl(() => now),
      processId: 7,
      every: const Duration(hours: 1),
    )..start();
    addTearDown(keeper.dispose);
    keeper.lifecycle(placeLifecycle(AppLifecycleState.inactive));
    keeper.lifecycle(placeLifecycle(AppLifecycleState.hidden));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(jsonDecode(file.readAsStringSync()), {'width': 700, 'height': 500, 'x': 222, 'y': 111});
  });

  test('replaceFileAtomically: a missing folder is made, the file is 0600, no temp file stays', () {
    final folder = Directory.systemTemp.createTempSync('atomic-write');
    addTearDown(() => folder.deleteSync(recursive: true));
    final target = File('${folder.path}/sub/settings.json');
    replaceFileAtomically(target, '{"a":1}');
    replaceFileAtomically(target, '{"a":2}');
    expect(target.readAsStringSync(), '{"a":2}');
    expect(target.statSync().mode & 0x1ff, 0x180);
    expect(target.parent.listSync().map((e) => e.uri.pathSegments.last), ['settings.json']);
    // the folder is made as dart:io makes one (the umask's mode), not the kit's private 0700
    final plain = Directory('${folder.path}/plain')..createSync();
    expect(target.parent.statSync().mode & 0x1ff, plain.statSync().mode & 0x1ff);
    // a link in the target's place is replaced, never written through
    final other = File('${folder.path}/other.json')..writeAsStringSync('keep');
    target.deleteSync();
    Link(target.path).createSync(other.path);
    replaceFileAtomically(target, '{"a":3}');
    expect(other.readAsStringSync(), 'keep');
    expect(FileSystemEntity.isLinkSync(target.path), isFalse);
  });
}
