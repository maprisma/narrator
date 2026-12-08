import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_narrator/ai_settings.dart';
import 'package:maprisma_narrator/ask_ai.dart';
import 'package:maprisma_narrator/bridge.dart';
import 'package:maprisma_narrator/main.dart';
import 'package:maprisma_narrator/widgets.dart';

class FakeBridge extends Bridge {
  FakeBridge(this.state) : super(script: '/dev/null');
  final Json state;
  final sent = <Json>[];

  @override
  Future<Json> request(Json payload) async {
    sent.add(payload);
    return state;
  }
}

void main() {
  late Directory tempDir;
  late File Function() savedAiFile;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('narrator-page-test-');
    savedAiFile = aiSettingsFile;
    aiSettingsFile = () => File('${tempDir.path}/settings.json');
    aiSettings.value = const NarratorAiSettings();
  });

  tearDown(() {
    aiSettingsFile = savedAiFile;
    aiSettings.value = const NarratorAiSettings();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets(
    'renders every group from a full state and collapses advanced engines by default',
    (tester) async {
      tester.view.physicalSize = const Size(720, 4200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runner = FakeNarratorAskRunner(
        helpers: const [
          NarratorAiHelper(
            id: 'claude',
            name: 'Claude Code',
            installed: true,
            ready: true,
            local: false,
            verified: true,
          ),
        ],
        localServers: const [
          DetectedLocalLlmServer(
            name: 'Ollama',
            endpoint: 'http://127.0.0.1:11434/v1',
            models: ['qwen3:8b', 'llama3.2'],
          ),
        ],
      );

      final bridge = FakeBridge({
        'status': 'Off',
        'enabled': false,
        'backend_ready': true,
        'setup_busy': false,
        'missing_packages': [],
        'checks': [
          {
            'ok': false,
            'problem': 'No voice yet',
            'fixes': [
              {'label': 'Install voice', 'command': 'install-kokoro'},
            ],
          },
        ],
        'notices': [
          {'title': 'Voice', 'text': 'failed'},
        ],
        'languages': [
          {'value': 'en', 'label': 'English'},
          {'value': 'de', 'label': 'German · Deutsch'},
        ],
        'voices': [
          {'value': 'kokoro-martin', 'label': 'Martin · Kokoro'},
        ],
        'audio_outputs': [
          {'value': 'auto', 'label': 'Automatic'},
        ],
        'kokoro_packs': {
          'de': {'installed': true},
          'en': {'installed': true, 'variant': 'full'},
        },
        'kokoro_languages': {'de': true, 'en': true},
        'kokoro_updates': {
          'de': {'available': true, 'message': 'A newer model is available'},
        },
        'translator_models': ['qwen2.5'],
        'key_ready': true,
        'translator_key_ready': true,
        'online_models': ['tts-1'],
        'custom_area': [0, 0, 800, 600],
        'settings': {
          'language': 'en',
          'speed': 1.0,
          'voice': 'kokoro-martin',
          'audio_output': 'auto',
          'translate_to': 'de',
          'translator': 'llm',
          'translator_endpoint': 'http://127.0.0.1:8080/v1',
          'translator_model': 'qwen2.5',
          'provider': 'Local',
        },
      });

      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();

      for (final text in [
        'Install voice',
        'Last problem',
        'Ask AI',
        'Reading',
        'Turns Kindle and PDF pages automatically; waits if a page needs a manual turn',
        'Selected area (800×600 px)',
        'Voice',
        'Kokoro German',
        'Kokoro Multilingual v1.0',
        'Update',
        'Translation',
        'Translator',
        'Detected model servers',
        'Test translation',
        'Advanced voice engines',
        'Corners',
        'F12 saves a screenshot',
      ]) {
        expect(find.text(text), findsWidgets, reason: text);
      }

      // Advanced engines (Qwen + Speech server) stay collapsed when Local voice is active.
      expect(find.text('Qwen voice'), findsNothing);
      expect(find.text('Speech server'), findsNothing);

      // Expand Advanced voice engines to verify Qwen & Speech server are accessible.
      await tester.tap(find.byKey(const ValueKey('advanced-engines-toggle')));
      await tester.pumpAndSettle();
      for (final text in [
        'Qwen voice',
        'Speech server',
        'Models on the server',
        'Saved token of the server in use',
      ]) {
        expect(find.text(text), findsWidgets, reason: text);
      }

      // Find models / Test / Use: the typed address is named next to them, with the note,
      // also before a speech server is in use.
      expect(
        find.byKey(const ValueKey('speech-server-destination-note')),
        findsNothing,
      );
      await tester.enterText(
        find.descendant(
          of: find.widgetWithText(
            EntryPrefRow,
            'Server address (https://…/v1, or http://localhost)',
          ),
          matching: find.byType(TextField),
        ),
        'http://127.0.0.1:8880/v1',
      );
      await tester.pump();
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('speech-server-typed-note')),
                matching: find.byType(Text),
              ),
            )
            .data,
        'Find models, Test and Use send text to 127.0.0.1:8880. The server there may pass it on '
        'to other services (for example a cloud model); Maprisma Narrator cannot check this.',
      );

      await tester.tap(find.text('Install voice'));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'install-kokoro'});

      await tester.tap(find.text('Select…'));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'select-area'});

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a speech server in use is named in the Voice row and its group', (tester) async {
    tester.view.physicalSize = const Size(720, 4200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bridge = FakeBridge({
      'status': 'Ready',
      'enabled': false,
      'backend_ready': true,
      'setup_busy': false,
      'checks': [
        {'ok': true},
      ],
      'languages': [
        {'value': 'en', 'label': 'English'},
      ],
      'settings': {
        'language': 'en',
        'speed': 1.0,
        'provider': 'Online',
        'online_endpoint': 'https://speech.example.org/v1',
        'online_model': 'tts-1',
        'online_voice': 'alloy',
      },
    });
    await tester.pumpWidget(
      SettingsApp(bridge: bridge, askRunner: FakeNarratorAskRunner(helpers: const [])),
    );
    await tester.pumpAndSettle();
    const note =
        'Text being read goes to speech.example.org:443. The server there may pass it on to other '
        'services (for example a cloud model); Maprisma Narrator cannot check this.';
    expect(find.textContaining(note), findsWidgets);
    if (find.byKey(const ValueKey('advanced-engines-toggle')).evaluate().isNotEmpty &&
        find.byKey(const ValueKey('speech-server-destination-note')).evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('advanced-engines-toggle')));
      await tester.pumpAndSettle();
    }
    expect(
      find.byKey(const ValueKey('speech-server-destination-note')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'status group offers Start, Pause, Stop, Prev/Next page, Read again and Read active window',
    (tester) async {
      tester.view.physicalSize = const Size(640, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final bridge = FakeBridge({
        'status': 'Ready',
        'enabled': false,
        'backend_ready': true,
        'setup_busy': false,
        'missing_packages': [],
        'checks': [
          {'ok': true},
        ],
        'settings': {'language': 'en', 'speed': 1.0, 'provider': 'Local'},
      });

      await tester.pumpWidget(
        SettingsApp(
          bridge: bridge,
          askRunner: FakeNarratorAskRunner(helpers: const []),
        ),
      );
      await tester.pump();

      expect(find.text('Start'), findsOneWidget);
      await tester.tap(find.text('Start'));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'on'});

      bridge.state['enabled'] = true;
      await tester.pumpWidget(
        SettingsApp(
          bridge: bridge,
          askRunner: FakeNarratorAskRunner(helpers: const []),
        ),
      );
      await tester.pump();

      expect(find.text('Read again'), findsOneWidget);
      expect(find.text('Read active window'), findsOneWidget);
      expect(find.text('Pause'), findsOneWidget);
      expect(find.text('Stop'), findsOneWidget);
      expect(find.byKey(const ValueKey('prev-page-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('next-page-button')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('prev-page-button')));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'prev-page'});

      await tester.tap(find.byKey(const ValueKey('next-page-button')));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'next-page'});

      await tester.tap(find.text('Read again'));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'reread'});

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Ask AI off: no helper discovery, local servers still listed for Translation', (
    tester,
  ) async {
    saveAiSettings(enabled: false);
    final runner = FakeNarratorAskRunner();
    final bridge = FakeBridge({
      'status': 'Ready',
      'enabled': false,
      'backend_ready': true,
      'setup_busy': false,
      'settings': {'language': 'en', 'speed': 1.0, 'provider': 'Local'},
    });
    await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
    await tester.pumpAndSettle();
    expect(runner.discoverCalls, 0);
    expect(runner.probeCalls, 1);
    expect(find.byKey(const ValueKey('narrator-ask-ai-submit')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Ask AI card fills suggestions, sends prompt, runs 1-click actions, and hides cloud notice for local helpers',
    (tester) async {
      tester.view.physicalSize = const Size(720, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runner = FakeNarratorAskRunner(
        helpers: const [
          NarratorAiHelper(
            id: 'claude',
            name: 'Claude Code',
            installed: true,
            ready: true,
            local: false,
            verified: true,
          ),
          NarratorAiHelper(
            id: 'llama:qwen3',
            name: 'llama-server · qwen3',
            installed: true,
            ready: true,
            local: true,
            verified: true,
            address: '127.0.0.1:8080',
          ),
          NarratorAiHelper(
            id: 'ollama:qwen3:8b',
            name: 'Ollama · qwen3:8b',
            installed: true,
            ready: true,
            verified: true,
            address: '127.0.0.1:11434',
          ),
        ],
      );

      final bridge = FakeBridge({
        'status': 'Ready',
        'enabled': false,
        'backend_ready': true,
        'setup_busy': false,
        'checks': [
          {'ok': true},
        ],
        'languages': [
          {'value': 'en', 'label': 'English'},
          {'value': 'de', 'label': 'German · Deutsch'},
        ],
        'settings': {'language': 'en', 'speed': 1.0, 'provider': 'Local'},
      });

      // Automatic would take the local server first; this test starts with the cloud agent.
      saveAiSettings(helper: 'claude');
      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();

      // Cloud helper shows token hint.
      expect(
        find.byKey(const ValueKey('narrator-ask-ai-token-hint')),
        findsOneWidget,
      );

      // Clicking a suggestion fills the prompt without auto-sending.
      await tester.tap(find.byKey(const ValueKey('narrator-ask-suggestion-0')));
      await tester.pump();
      expect(runner.calls, isEmpty);

      // Clicking Ask sends the prompt and renders answer + 1-click actions.
      await tester.tap(find.byKey(const ValueKey('narrator-ask-ai-submit')));
      await tester.pumpAndSettle();
      expect(runner.calls.length, 1);
      expect(runner.calls.first.helperId, 'claude');
      expect(
        find.byKey(const ValueKey('narrator-ask-ai-answer')),
        findsOneWidget,
      );
      expect(find.text('Install Kokoro German (Martin)'), findsOneWidget);

      // Clicking the 1-click action sends install-kokoro to the bridge.
      await tester.tap(find.byKey(const ValueKey('narrator-ask-action-0')));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'install-kokoro', 'language': 'de'});

      String destination() => tester
          .widget<Text>(find.byKey(const ValueKey('narrator-ask-ai-destination')))
          .data!;
      // An agent: named, with the forwarding note that is always shown.
      expect(
        destination(),
        'Your question goes to Claude Code. Claude Code may pass your question on to other '
        'services (for example a cloud model); Maprisma Narrator cannot check this.',
      );

      // A model server: no cost notice, but its address and the same forwarding note.
      saveAiSettings(helper: 'llama:qwen3');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('narrator-ask-ai-token-hint')),
        findsNothing,
      );
      expect(
        destination(),
        startsWith('Your question goes to llama-server · qwen3 at 127.0.0.1:8080. '),
      );
      expect(destination(), contains('Maprisma Narrator cannot check this.'));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('narrator-ask-ai-group')),
          matching: find.textContaining('Local'),
        ),
        findsNothing,
      );

      saveAiSettings(helper: 'ollama:qwen3:8b');
      await tester.pump();
      expect(
        destination(),
        startsWith('Your question goes to Ollama · qwen3:8b at 127.0.0.1:11434. '),
      );

      // Closing the cost notice for good never hides where the question goes.
      saveAiSettings(helper: 'claude', tokenHint: false);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('narrator-ask-ai-token-hint')),
        findsNothing,
      );
      expect(destination(), startsWith('Your question goes to Claude Code.'));

      // A chosen helper that is not ready is reported, never replaced.
      saveAiSettings(helper: 'codex');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('narrator-ask-ai-helper-missing')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Kokoro pack downloads, variant selection, progress cancel, and Piper voice picker',
    (tester) async {
      tester.view.physicalSize = const Size(720, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final bridge = FakeBridge({
        'status': 'Ready',
        'enabled': false,
        'backend_ready': true,
        'setup_busy': false,
        'installing_kokoro': false,
        'checks': [
          {'ok': true},
        ],
        'languages': [
          {'value': 'de', 'label': 'German · Deutsch'},
          {'value': 'en', 'label': 'English'},
        ],
        'kokoro_packs': [
          {'id': 'de', 'installed': false, 'mb': 326},
          {'id': 'en', 'installed': false, 'mb': 353, 'active_variant': null},
        ],
        'piper_voices': [
          {'id': 'de', 'language': 'de', 'label': 'Thorsten'},
          {'id': 'de_kerstin', 'language': 'de', 'label': 'Kerstin · female'},
        ],
        'settings': {'language': 'de', 'speed': 1.0, 'provider': 'Local'},
      });

      await tester.pumpWidget(
        SettingsApp(
          bridge: bridge,
          askRunner: FakeNarratorAskRunner(helpers: const []),
        ),
      );
      await tester.pumpAndSettle();

      // Neither pack installed -> Check/Update hidden, Download buttons shown.
      expect(find.text('Check'), findsNothing);
      expect(find.byKey(const ValueKey('download-kokoro-de')), findsOneWidget);
      expect(find.byKey(const ValueKey('download-kokoro-en')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('download-kokoro-de')));
      await tester.pump();
      expect(bridge.sent.last, {'command': 'install-kokoro', 'language': 'de'});

      // Select Fast CPU INT8 variant and download Multilingual v1.0.
      await tester.tap(find.byKey(const ValueKey('kokoro-variant-choice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fast CPU INT8 · 142 MB'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('download-kokoro-en')));
      await tester.pump();
      expect(bridge.sent.last, {
        'command': 'install-kokoro',
        'language': 'en',
        'variant': 'int8',
      });

      // Switch Install more voices engine to Piper, pick Kerstin, and click Install.
      await tester.tap(find.text('Piper'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('install-piper-voice')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('install-piper-voice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kerstin · female'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('install-voice-button')));
      await tester.pump();
      expect(bridge.sent.last, {
        'command': 'setup',
        'language': 'de',
        'engine': 'piper',
        'voice': 'de_kerstin',
      });

      // Inline progress shows when installing_kokoro is true.
      bridge.state['installing_kokoro'] = true;
      bridge.state['provider_status'] = 'Downloading kokoro-v1.0.onnx: 45%';
      await tester.pumpWidget(
        SettingsApp(
          bridge: bridge,
          askRunner: FakeNarratorAskRunner(helpers: const []),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('kokoro-install-progress')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('kokoro-install-progress')),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pump();
      expect(bridge.sent.last, {'command': 'cancel-kokoro-install'});

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'llama.cpp without loadable models: not ready in Translation and Ask AI, no chip',
    (tester) async {
      tester.view.physicalSize = const Size(720, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runner = FakeNarratorAskRunner(
        localServers: const [
          DetectedLocalLlmServer(
            name: 'llama.cpp',
            endpoint: 'http://127.0.0.1:8080/v1',
            models: [],
            noLoadableModels: true,
            modelsFolder: '~/models',
          ),
        ],
      );
      final bridge = FakeBridge({
        'status': 'Ready',
        'enabled': false,
        'backend_ready': true,
        'setup_busy': false,
        'nllb_ready': false,
        'translator_key_ready': true,
        'checks': [
          {'ok': true},
        ],
        'languages': [
          {'value': 'en', 'label': 'English'},
          {'value': 'de', 'label': 'German · Deutsch'},
        ],
        'settings': {
          'language': 'en',
          'translate_to': 'de',
          'translator': 'nllb',
          'provider': 'Local',
        },
      });

      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();
      await tester.tap(find.text('LLM server'));
      await tester.pumpAndSettle();

      const note = 'llama.cpp is running — no models in ~/models yet.';
      final translation = find.byKey(
        const ValueKey('detected-server-llama.cpp'),
      );
      expect(translation, findsOneWidget);
      expect(tester.widget(translation), isA<Text>());
      expect((tester.widget(translation) as Text).data, note);
      expect(
        find
            .byType(ActionChip)
            .evaluate()
            .where(
              (e) =>
                  e.widget.key == const ValueKey('detected-server-llama.cpp'),
            ),
        isEmpty,
      );
      final askAi = find.byKey(
        const ValueKey('narrator-ask-ai-llama-no-models'),
      );
      expect(askAi, findsOneWidget);
      expect((tester.widget(askAi) as Text).data, note);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'simplified Translation UI supports Offline NLLB-200 and Local/Custom LLM with detected servers and manual fields',
    (tester) async {
      tester.view.physicalSize = const Size(720, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runner = FakeNarratorAskRunner(
        helpers: const [],
        localServers: const [
          DetectedLocalLlmServer(
            name: 'Ollama',
            endpoint: 'http://127.0.0.1:11434/v1',
            models: ['qwen3:8b', 'llama3.2'],
          ),
        ],
      );

      final bridge = FakeBridge({
        'status': 'Ready',
        'enabled': false,
        'backend_ready': true,
        'setup_busy': false,
        'nllb_ready': false,
        'translator_key_ready': true,
        'checks': [
          {'ok': true},
        ],
        'languages': [
          {'value': 'en', 'label': 'English'},
          {'value': 'de', 'label': 'German · Deutsch'},
        ],
        'settings': {
          'language': 'en',
          'translate_to': 'de',
          'translator': 'nllb',
          'provider': 'Local',
        },
      });

      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();

      // Offline NLLB-200 shows 1-click Install button.
      expect(find.text('Offline (NLLB-200)'), findsOneWidget);
      expect(find.text('Offline translator'), findsOneWidget);

      // Switch to an LLM server: only reveals the fields + typed destination note;
      // sends neither configure nor translator-models until Apply / Find models.
      List<Json> nonStatus() =>
          bridge.sent.where((p) => p['command'] != 'status').toList();
      bridge.sent.clear();
      await tester.tap(find.text('LLM server'));
      await tester.pumpAndSettle();
      expect(nonStatus(), isEmpty);
      expect(
        find.byKey(const ValueKey('translator-destination-note')),
        findsNothing,
      );
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('translator-typed-note')),
                matching: find.byType(Text),
              ),
            )
            .data,
        'Apply and Find models send text to 127.0.0.1:8080. The server there may pass it on to '
        'other services (for example a cloud model); Maprisma Narrator cannot check this.',
      );

      // Switching back to Offline while unapplied also sends nothing.
      await tester.tap(find.text('Offline (NLLB-200)'));
      await tester.pumpAndSettle();
      expect(nonStatus(), isEmpty);
      expect(find.text('Offline translator'), findsOneWidget);

      // Reveal LLM server again.
      await tester.tap(find.text('LLM server'));
      await tester.pumpAndSettle();
      expect(nonStatus(), isEmpty);

      // Click detected Ollama server chip -> fills URL + first model and updates typed note,
      // without sending configure or translator-models.
      expect(
        find.byKey(const ValueKey('detected-server-Ollama')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('detected-server-Ollama')));
      await tester.pump();
      expect(nonStatus(), isEmpty);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('translator-typed-note')),
                matching: find.byType(Text),
              ),
            )
            .data,
        'Apply and Find models send text to 127.0.0.1:11434. The server there may pass it on to '
        'other services (for example a cloud model); Maprisma Narrator cannot check this.',
      );

      // In draft mode (!llmActive), Save key is disabled, Clear is hidden, and picking a
      // discovered model only fills the model field without calling configure.
      expect(
        find.byKey(const ValueKey('clear-translator-key')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('translator-model-choice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('llama3.2').last);
      await tester.pumpAndSettle();
      expect(nonStatus(), isEmpty);

      // Clicking Apply activates LLM on that endpoint + picked model, without querying translator-models.
      await tester.tap(
        find.byKey(const ValueKey('apply-translator-endpoint')),
      );
      await tester.pump();
      expect(nonStatus(), [
        {
          'command': 'configure',
          'settings': {
            'translator': 'llm',
            'translator_endpoint': 'http://127.0.0.1:11434/v1',
            'translator_model': 'llama3.2',
          },
        },
      ]);

      // Explicit Refresh / Find models queries translator-models for the typed endpoint.
      await tester.tap(
        find.byKey(const ValueKey('refresh-translator-models')),
      );
      await tester.pump();
      expect(nonStatus().last, {
        'command': 'translator-models',
        'endpoint': 'http://127.0.0.1:11434/v1',
      });

      // With a server saved, the active note names it and says it may pass the text on.
      bridge.state['settings'] = {
        ...bridge.state['settings'] as Map<String, dynamic>,
        'translator': 'llm',
        'translator_endpoint': 'http://127.0.0.1:11434/v1',
        'translator_model': 'llama3.2',
      };
      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('translator-typed-note')),
        findsNothing,
      );
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('translator-destination-note')),
                matching: find.byType(Text),
              ),
            )
            .data,
        'Text to translate goes to 127.0.0.1:11434. The server there may pass it on to other '
        'services (for example a cloud model); Maprisma Narrator cannot check this.',
      );

      // When active on the same endpoint, picking a discovered model applies it directly.
      bridge.sent.clear();
      await tester.tap(find.byKey(const ValueKey('translator-model-choice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('qwen3:8b').last);
      await tester.pumpAndSettle();
      expect(nonStatus(), [
        {
          'command': 'configure',
          'settings': {
            'translator': 'llm',
            'translator_endpoint': 'http://127.0.0.1:11434/v1',
            'translator_model': 'qwen3:8b',
          },
        },
      ]);

      // Typing a different custom HTTPS endpoint live-updates translator-typed-note while keeping
      // the active translator-destination-note until Apply.
      bridge.sent.clear();
      final endpointField = find.descendant(
        of: find.byKey(const ValueKey('translator-endpoint-entry')),
        matching: find.byType(TextField),
      );
      await tester.enterText(endpointField, 'https://api.example.com/v1');
      await tester.pump();
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('translator-typed-note')),
                matching: find.byType(Text),
              ),
            )
            .data,
        'Apply and Find models send text to api.example.com:443. The server there may pass it '
        'on to other services (for example a cloud model); Maprisma Narrator cannot check this.',
      );
      expect(
        find.byKey(const ValueKey('translator-destination-note')),
        findsOneWidget,
      );

      // Clicking Find models queries the newly typed endpoint directly.
      await tester.tap(
        find.byKey(const ValueKey('find-translator-models')),
      );
      await tester.pump();
      expect(nonStatus().last, {
        'command': 'translator-models',
        'endpoint': 'https://api.example.com/v1',
      });

      // Clicking Apply sends configure only (no translator-models).
      bridge.sent.clear();
      await tester.tap(
        find.byKey(const ValueKey('apply-translator-endpoint')),
      );
      await tester.pump();
      expect(nonStatus(), [
        {
          'command': 'configure',
          'settings': {
            'translator': 'llm',
            'translator_endpoint': 'https://api.example.com/v1',
            'translator_model': 'qwen3:8b',
          },
        },
      ]);

      // Enter manual model name + Apply (carries the visible endpoint as well).
      final modelField = find.descendant(
        of: find.byKey(const ValueKey('translator-model-entry')),
        matching: find.byType(TextField),
      );
      await tester.enterText(modelField, 'gpt-4o-mini');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('apply-translator-model')));
      await tester.pump();
      expect(bridge.sent.last, {
        'command': 'configure',
        'settings': {
          'translator': 'llm',
          'translator_endpoint': 'https://api.example.com/v1',
          'translator_model': 'gpt-4o-mini',
        },
      });

      // While the typed URL differs from the active saved endpoint, Save key is disabled,
      // Clear is hidden, and submitting the token field sends nothing (no leak to the old server).
      bridge.sent.clear();
      final tokenField = find.descendant(
        of: find.byKey(const ValueKey('translator-token-entry')),
        matching: find.byType(TextField),
      );
      await tester.enterText(tokenField, 'sk-secret-123');
      await tester.pump();
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('save-translator-key')),
            )
            .onPressed,
        isNull,
      );
      expect(
        find.byKey(const ValueKey('clear-translator-key')),
        findsNothing,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(nonStatus(), isEmpty);

      // Once the new endpoint is active in settings (also matching with a trailing slash),
      // Save key and Clear send configure-translator-token bound to that endpoint.
      bridge.state['settings'] = {
        ...bridge.state['settings'] as Map<String, dynamic>,
        'translator': 'llm',
        'translator_endpoint': 'https://api.example.com/v1',
        'translator_model': 'gpt-4o-mini',
      };
      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();
      await tester.enterText(endpointField, 'https://api.example.com/v1/');
      await tester.enterText(tokenField, 'sk-secret-123');
      await tester.pump();
      bridge.sent.clear();
      await tester.tap(find.byKey(const ValueKey('save-translator-key')));
      await tester.pump();
      expect(nonStatus(), [
        {
          'command': 'configure-translator-token',
          'endpoint': 'https://api.example.com/v1/',
          'token': 'sk-secret-123',
          'remember_token': false,
        },
      ]);

      await tester.tap(find.byKey(const ValueKey('clear-translator-key')));
      await tester.pump();
      expect(nonStatus().last, {
        'command': 'configure-translator-token',
        'endpoint': 'https://api.example.com/v1/',
        'token': '',
        'remember_token': false,
      });

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'switching to LLM server during active reading or clicking a preset chip sends nothing until Apply',
    (tester) async {
      tester.view.physicalSize = const Size(720, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final runner = FakeNarratorAskRunner(
        helpers: const [],
        localServers: const [],
      );
      final bridge = FakeBridge({
        'status': 'Reading',
        'enabled': true,
        'backend_ready': true,
        'setup_busy': false,
        'nllb_ready': true,
        'checks': [
          {'ok': true},
        ],
        'languages': [
          {'value': 'en', 'label': 'English'},
          {'value': 'de', 'label': 'German · Deutsch'},
        ],
        'settings': {
          'language': 'en',
          'translate_to': 'de',
          'translator': 'nllb',
          'translator_endpoint': 'http://127.0.0.1:8080/v1',
          'translator_model': 'old-model',
          'provider': 'Local',
        },
      });

      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();

      List<Json> nonStatus() =>
          bridge.sent.where((p) => p['command'] != 'status').toList();
      bridge.sent.clear();
      // Toggling to LLM server during active reading sends nothing (no read_again / no models).
      await tester.tap(find.text('LLM server'));
      await tester.pumpAndSettle();
      expect(nonStatus(), isEmpty);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('translator-typed-note')),
                matching: find.byType(Text),
              ),
            )
            .data,
        contains('127.0.0.1:8080'),
      );

      // Clicking a preset chip only fills the URL and updates the typed note.
      await tester.tap(find.byKey(const ValueKey('preset-server-LM Studio')));
      await tester.pump();
      expect(nonStatus(), isEmpty);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('translator-typed-note')),
                matching: find.byType(Text),
              ),
            )
            .data,
        'Apply and Find models send text to 127.0.0.1:1234. The server there may pass it on to '
        'other services (for example a cloud model); Maprisma Narrator cannot check this.',
      );

      // When LLM IS active, switching back to Offline sends configure(translator: nllb).
      bridge.state['settings'] = {
        ...bridge.state['settings'] as Map<String, dynamic>,
        'translator': 'llm',
      };
      await tester.pumpWidget(SettingsApp(bridge: bridge, askRunner: runner));
      await tester.pumpAndSettle();
      bridge.sent.clear();
      await tester.tap(find.text('Offline (NLLB-200)'));
      await tester.pump();
      expect(nonStatus(), [
        {
          'command': 'configure',
          'settings': {'translator': 'nllb'},
        },
      ]);

      await tester.pumpWidget(const SizedBox());
    },
  );
}
