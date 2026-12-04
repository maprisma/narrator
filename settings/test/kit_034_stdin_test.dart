// maprisma-kit v0.3.4: a catalog helper gets the question only on stdin (never in argv), and a
// stream-json helper (agy) gets one NDJSON user message and answers with a final result event.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/ai.dart' as kit;
import 'package:maprisma_core_kit/files.dart' show whichCommand;
import 'package:maprisma_narrator/ask_ai.dart';
import 'package:path/path.dart' as p;

const _question = 'Explain SECRET-NARRATOR-42.';

void main() {
  late Directory t;
  late Directory bin;
  late SystemNarratorAskRunner runner;

  void fake(String name, String reply) {
    final cat = whichCommand('cat', Platform.environment) ?? '/bin/cat';
    final script = File(p.join(bin.path, name))
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'printf "%s\\n" "\$@" > "${t.path}/$name.argv"\n'
        '"$cat" > "${t.path}/$name.stdin"\n'
        "printf '%s' '$reply'\n",
      );
    Process.runSync('chmod', ['755', script.path]);
  }

  setUp(() {
    t = Directory.systemTemp.createTempSync('narrator-kit034-');
    bin = Directory(p.join(t.path, 'bin'))..createSync();
    final catalog = kit.parseHelpersCatalog(
      jsonEncode({
        'version': 999,
        'helpers': [
          {
            'id': 'fakeplain',
            'command': 'fakeplain',
            'ask': {
              'argv': ['fakeplain', '-p', '--quiet'],
              'stdin': true,
            },
          },
          {
            'id': 'fakeagy',
            'command': 'fakeagy',
            'ask': {
              'argv': [
                'fakeagy',
                '--input-format',
                'stream-json',
                '--output-format',
                'stream-json',
              ],
              'stdin': true,
            },
          },
          {
            'id': 'fakeargv',
            'command': 'fakeargv',
            'ask': {
              'argv': ['fakeargv', '-p', '{prompt}'],
            },
          },
        ],
      }),
    );
    runner = SystemNarratorAskRunner(
      home: t.path,
      configHome: p.join(t.path, '.config'),
      environment: {
        'PATH': '${bin.path}:/usr/bin:/bin',
        'HOME': t.path,
        'XDG_CONFIG_HOME': p.join(t.path, '.config'),
      },
      probeLocal: false,
      catalogOverride: catalog,
    );
  });

  tearDown(() {
    if (t.existsSync()) t.deleteSync(recursive: true);
  });

  test(
    'a catalog helper never gets the question in argv, only on stdin',
    () async {
      await expectLater(
        runner.ask(
          helperId: 'fakeargv',
          helperName: 'fakeargv',
          userPrompt: _question,
          languageCode: 'en',
        ),
        throwsA(
          isA<NarratorAiError>().having(
            (e) => e.message,
            'message',
            'Unknown AI helper.',
          ),
        ),
      );

      fake('fakeplain', 'Here is your answer.');
      final ans = await runner.ask(
        helperId: 'fakeplain',
        helperName: 'fakeplain',
        userPrompt: _question,
        languageCode: 'en',
      );
      expect(ans.text, 'Here is your answer.');
      final argv = File(p.join(t.path, 'fakeplain.argv')).readAsStringSync();
      expect(argv, isNot(contains('SECRET-NARRATOR-42')));
      expect(argv.trim().split('\n'), ['-p', '--quiet']);
      expect(
        File(p.join(t.path, 'fakeplain.stdin')).readAsStringSync(),
        contains('SECRET-NARRATOR-42'),
      );
    },
  );

  test('an agy-format helper gets one NDJSON message on stdin and its result event is the answer', () async {
    final result = jsonEncode({
      'event': 'result',
      'result': {'status': 'SUCCESS', 'response': 'Stream answer'},
    });
    fake('fakeagy', '{"event":"start"}\n$result\n');
    final ans = await runner.ask(
      helperId: 'fakeagy',
      helperName: 'fakeagy',
      userPrompt: _question,
      languageCode: 'en',
    );
    expect(ans.text, 'Stream answer');
    expect(
      File(p.join(t.path, 'fakeagy.argv')).readAsStringSync(),
      isNot(contains('SECRET-NARRATOR-42')),
    );
    final stdin = File(p.join(t.path, 'fakeagy.stdin')).readAsStringSync();
    expect(stdin.endsWith('\n'), isTrue);
    expect(stdin.trim().split('\n'), hasLength(1));
    final message = jsonDecode(stdin) as Map;
    expect(message['event'], 'user');
    expect(
      message['message']['content'][0]['text'],
      contains('SECRET-NARRATOR-42'),
    );

    final failed = jsonEncode({
      'event': 'result',
      'result': {'status': 'ERROR', 'error': 'quota exceeded'},
    });
    fake('fakeagy', '$failed\n');
    await expectLater(
      runner.ask(
        helperId: 'fakeagy',
        helperName: 'fakeagy',
        userPrompt: _question,
        languageCode: 'en',
      ),
      throwsA(
        isA<NarratorAiError>().having(
          (e) => e.message,
          'message',
          'quota exceeded',
        ),
      ),
    );
    fake('fakeagy', 'plain text, no events');
    await expectLater(
      runner.ask(
        helperId: 'fakeagy',
        helperName: 'fakeagy',
        userPrompt: _question,
        languageCode: 'en',
      ),
      throwsA(
        isA<NarratorAiError>().having(
          (e) => e.message,
          'message',
          'No answer.',
        ),
      ),
    );
  });
}
