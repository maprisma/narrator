// The settings window: Language/Look, Status, Ask AI advisor, Reading, Voice (with Kokoro packs
// & Piper voices), simplified Translation, and collapsible Advanced voice engines (Qwen + Speech
// server). Every change goes to the reader at once through the bridge; state is polled every 1.5 s.

import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_ui/update.dart';

import 'ai_settings.dart';
import 'app_look.dart';
import 'app_theme.dart';
import 'ask_ai.dart';
import 'ask_ai_view.dart';
import 'bridge.dart';
import 'i18n.dart';
import 'look.dart';
import 'skin.dart';
import 'widgets.dart';

const servers = [
  ('llama.cpp', 'http://127.0.0.1:8080/v1'),
  ('LM Studio', 'http://127.0.0.1:1234/v1'),
  ('Ollama', 'http://127.0.0.1:11434/v1'),
];

/// Normalizes an http(s) endpoint URL the same way `endpoint_url` in reader.py does
/// (trim whitespace, strip trailing slashes, lowercase scheme/host) for safe equality checks.
String normalizeEndpointUrl(String url) {
  final trimmed = url.trim().replaceFirst(RegExp(r'/+$'), '');
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (!uri.isScheme('http') && !uri.isScheme('https'))) {
    return trimmed;
  }
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  final port = uri.hasPort ? ':${uri.port}' : '';
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return '${uri.scheme}://$host$port$path';
}

bool endpointMatches(String a, String b) {
  final na = normalizeEndpointUrl(a);
  final nb = normalizeEndpointUrl(b);
  return na.isNotEmpty && na == nb;
}

/// `host:port` of a server [url] (the scheme's port when none is given); `''` when it is
/// no http(s) URL. Shown wherever text goes to a server.
String serverAddress(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty || !uri.isScheme('http') && !uri.isScheme('https')) {
    return '';
  }
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return '$host:${uri.port}';
}

/// What goes to the server at [url] and that it may go further ([what]: a text with `{0}`
/// for the address). Always shown while that server is in use; no server is promised to
/// keep text on this PC.
String serverNote(String what, String url) {
  final address = serverAddress(url);
  return '${trf(what, [address.isEmpty ? url.trim() : address])} '
      '${tr('The server there may pass it on to other services (for example a cloud model); Maprisma Narrator cannot check this.')}';
}

const _kokoroMultilingualCodes = ['en', 'es', 'fr', 'it', 'ja', 'pt', 'hi', 'zh'];

// Qwen speaks with a llama.cpp TTS runner, two model files and a recording of the speaker.
List<(String, String, String)> get qwenFiles => [
  (
    'qwen_runner',
    tr('Speech runner'),
    tr('The llama.cpp TTS program (llama-tts)'),
  ),
  ('qwen_model', tr('Voice model'), tr('The Qwen3-TTS 1.7B model (.gguf)')),
  (
    'qwen_projection',
    tr('Audio model'),
    tr('Its matching audio projection (mmproj-….gguf)'),
  ),
  (
    'qwen_speaker',
    tr('Speaker recording'),
    tr('A clear recording of the voice to speak with (.wav)'),
  ),
];

const qwenLanguages = [
  'zh',
  'en',
  'ja',
  'ko',
  'de',
  'fr',
  'ru',
  'pt',
  'es',
  'it',
];

List<(String, String, String)> get readingSwitches => [
  (
    'follow',
    tr('Read new pages'),
    tr('Also pages you turn yourself; off reads one page'),
  ),
  ('highlight', tr('Highlight the passage being read'), ''),
  (
    'pdf_page_area',
    tr('Read only the page in PDF viewers'),
    tr('Document Viewer and Papers: no toolbar, sidebar or page numbers'),
  ),
  ('kindle_crop', tr('Skip the Kindle toolbar and progress bar'), ''),
  (
    'auto_page_turn',
    tr('Turn Kindle and PDF pages after reading'),
    tr(
      'Turns Kindle and PDF pages automatically; waits if a page needs a manual turn',
    ),
  ),
];

/// A number as JavaScript prints it (800, not 800.0).
String jsNumber(Object? value) {
  if (value is num && value == value.roundToDouble() && value.isFinite) {
    return value.toInt().toString();
  }
  return '$value';
}

List<Option> options(Object? list) => [
  if (list is List)
    for (final o in list.whereType<Map>()) ('${o['value']}', '${o['label']}'),
];

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.bridge,
    this.askRunner,
    this.updater,
  });

  final Bridge bridge;
  final NarratorAskRunner? askRunner;
  final Updater? updater;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _updatesKey = GlobalKey();
  Json _state = {};
  Timer? _timer;
  bool _polling = false;

  late final NarratorAskRunner _askRunner =
      widget.askRunner ?? SystemNarratorAskRunner();
  List<NarratorAiHelper> _aiHelpers = const [];
  String _sharedAiHelper = '';
  bool _loadingAiHelpers = false;
  List<DetectedLocalLlmServer> _detectedLocalServers = const [];
  bool _probingLocalServers = false;

  String? _installLanguage;
  String? _installEngine;
  String? _installPiperVoice;
  String _kokoroVariant = 'full';
  bool _kokoroVariantInitialized = false;

  bool _serverFilled = false;
  bool _translatorFilled = false;
  bool _translatorRememberFilled = false;
  bool _editingLlmTranslator = false;
  bool _remember = false;
  bool _translatorRemember = false;
  String? _testedToken;

  bool _advancedEnginesExpanded = false;
  bool _advancedEnginesAutoChecked = false;

  final _endpoint = TextEditingController();
  final _model = TextEditingController();
  final _voiceId = TextEditingController();
  final _token = TextEditingController();
  final _translatorEndpoint = TextEditingController();
  final _translatorModel = TextEditingController();
  final _translatorToken = TextEditingController();
  final _qwenPaths = {
    for (final (key, _, _) in qwenFiles) key: TextEditingController(),
  };

  @override
  void initState() {
    super.initState();
    for (final c in [
      _endpoint,
      _model,
      _voiceId,
      _token,
      _translatorEndpoint,
      _translatorModel,
      _translatorToken,
      ..._qwenPaths.values,
    ]) {
      c.addListener(_changed);
    }
    _refresh();
    // Ask AI off: no helper discovery (the local server list still feeds Translation).
    if (aiSettings.value.enabled != false) _refreshAiHelpers();
    _probeLocalServers();
    _timer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _refresh(),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _askRunner.cancel();
    for (final c in [
      _endpoint,
      _model,
      _voiceId,
      _token,
      _translatorEndpoint,
      _translatorModel,
      _translatorToken,
      ..._qwenPaths.values,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Json get _settings =>
      (_state['settings'] as Map?)?.cast<String, dynamic>() ?? {};

  Future<void> _refreshAiHelpers() async {
    if (_loadingAiHelpers) return;
    setState(() => _loadingAiHelpers = true);
    try {
      final shared = _askRunner.readSharedHelperChoice();
      final helpers = await _askRunner.discoverHelpers();
      if (!mounted) return;
      setState(() {
        _sharedAiHelper = shared;
        _aiHelpers = helpers;
        _loadingAiHelpers = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _loadingAiHelpers = false);
    }
  }

  Future<void> _probeLocalServers() async {
    if (_probingLocalServers) return;
    setState(() => _probingLocalServers = true);
    try {
      final detected = await _askRunner.probeLocalServers();
      if (!mounted) return;
      setState(() {
        _detectedLocalServers = detected;
        _probingLocalServers = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _probingLocalServers = false);
    }
  }

  Future<void> _send(Json payload) async {
    final state = await widget.bridge.request(payload);
    if (!mounted) return;
    if (state['error'] != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message('${state['error']}')),
            duration: const Duration(seconds: 6),
          ),
        );
    } else {
      _update(state);
    }
  }

  void _configure(Json settings) =>
      _send({'command': 'configure', 'settings': settings});

  Future<void> _refresh() async {
    // A status poll still waiting in the queue is enough; do not stack more behind it.
    if (_polling) return;
    _polling = true;
    final state = await widget.bridge.request({'command': 'status'});
    _polling = false;
    if (mounted && state['error'] == null) _update(state);
  }

  void _update(Json state) {
    setState(() {
      _state = state;
      final settings = _settings;

      if (!_kokoroVariantInitialized && state['kokoro_packs'] != null) {
        final multiPack = _kokoroPack(state, 'en');
        final v = multiPack?['active_variant'] ?? multiPack?['variant'];
        if (v is String && kokoroValidVariants.contains(v)) {
          _kokoroVariant = v;
        }
        _kokoroVariantInitialized = true;
      }

      if (!_advancedEnginesAutoChecked && state['settings'] != null) {
        _advancedEnginesAutoChecked = true;
        if (settings['provider'] == 'Online' ||
            settings['voice'] == 'qwen-custom') {
          _advancedEnginesExpanded = true;
        }
      }

      if (!_translatorRememberFilled && state['settings'] != null) {
        _translatorRememberFilled = true;
        _translatorRemember = truthy(settings['remember_translator_token']);
      }

      if (settings['translator'] == 'llm' || !truthy(settings['translate_to'])) {
        _editingLlmTranslator = false;
      }

      if (!_translatorFilled && state['settings'] != null) {
        _translatorFilled = true;
        _translatorEndpoint.text =
            settings['translator_endpoint'] as String? ?? servers.first.$2;
        _translatorModel.text = settings['translator_model'] as String? ?? '';
      }

      if (!_serverFilled && state['settings'] != null) {
        // The fields start from the server in use (or the last one tried) and are then the user's.
        _serverFilled = true;
        for (final (key, _, _) in qwenFiles) {
          if (truthy(settings[key])) _qwenPaths[key]!.text = '${settings[key]}';
        }
        _endpoint.text =
            settings['online_endpoint'] as String? ??
            'https://api.openai.com/v1';
        _model.text = settings['online_model'] as String? ?? '';
        _voiceId.text = settings['online_voice'] as String? ?? 'alloy';
        _remember = truthy(settings['remember_token']);
      }
    });
  }

  String? _speechLanguage() {
    final settings = _settings;
    return truthy(settings['translate_to'])
        ? '${settings['translate_to']}'
        : settings['language'] as String?;
  }

  Json _qwenCandidate() => {
    'provider': 'Local',
    'voice': 'qwen-custom',
    for (final entry in _qwenPaths.entries)
      if (entry.value.text.trim().isNotEmpty)
        entry.key: entry.value.text.trim(),
  };

  Json _candidate() => {
    'provider': 'Online',
    'online_endpoint': _endpoint.text.trim(),
    'online_model': _model.text.trim(),
    'online_voice': _voiceId.text.trim(),
  };

  String? _tokenOrNull() => _token.text.isEmpty ? null : _token.text;

  bool _matchesVerified(Json candidate) {
    final verified = (_state['verified_provider'] as Map?) ?? {};
    return candidate.entries.every((e) => verified[e.key] == e.value);
  }

  Future<void> _chooseFile(String key, String title) async {
    final current = _qwenPaths[key]!.text.trim();
    final file = await openFile(
      confirmButtonText: tr('Open'),
      initialDirectory: current.isEmpty ? null : File(current).parent.path,
    );
    if (file != null) _qwenPaths[key]!.text = file.path;
  }

  void _applyTranslatorEndpoint() {
    final url = _translatorEndpoint.text.trim();
    if (url.isEmpty) return;
    if (_translatorEndpoint.text != url) {
      _translatorEndpoint.text = url;
    }
    final model = _translatorModel.text.trim();
    _configure({
      'translator': 'llm',
      'translator_endpoint': url,
      if (model.isNotEmpty) 'translator_model': model,
    });
  }

  void _applyTranslatorModel([String? overrideModel]) {
    final model = (overrideModel ?? _translatorModel.text).trim();
    if (_translatorModel.text != model) {
      _translatorModel.text = model;
    }
    final url = _translatorEndpoint.text.trim();
    if (url.isEmpty) return;
    _configure({
      'translator': 'llm',
      'translator_endpoint': url,
      'translator_model': model,
    });
  }

  void _refreshTranslatorModels() {
    final url = _translatorEndpoint.text.trim();
    if (url.isEmpty) return;
    _send({
      'command': 'translator-models',
      'endpoint': url,
      if (_translatorToken.text.isNotEmpty) 'token': _translatorToken.text,
    });
  }

  bool get _translatorTokenMatchesActive =>
      _settings['translator'] == 'llm' &&
      endpointMatches(
        _translatorEndpoint.text,
        '${_settings['translator_endpoint'] ?? ''}',
      );

  void _applyTranslatorToken() {
    if (_translatorToken.text.isEmpty || !_translatorTokenMatchesActive) return;
    _send({
      'command': 'configure-translator-token',
      'endpoint': _translatorEndpoint.text.trim(),
      'token': _translatorToken.text,
      'remember_token': _translatorRemember,
    });
    _translatorToken.text = '';
  }

  void _saveAi(void Function() write) {
    try {
      write();
      setState(() {});
    } on FileSystemException catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.osError?.message ?? error.message)),
      );
    }
  }

  Future<void> _runAiAction(NarratorAiAction action) async {
    if (action.type == NarratorAiActionType.installTranslator) {
      if (_editingLlmTranslator) {
        setState(() => _editingLlmTranslator = false);
      }
      if (_settings['translator'] != 'nllb') {
        await _send({
          'command': 'configure',
          'settings': {'translator': 'nllb'},
        });
      }
    }
    await _send(action.toBridgePayload());
  }

  /// Extracts a Kokoro pack entry (`'de'` or `'en'`) from `state['kokoro_packs']`
  /// whether formatted as a Map keyed by pack ID or as a List of pack maps.
  Map? _kokoroPack(Json state, String family) {
    final packs = state['kokoro_packs'];
    if (packs is Map) {
      final entry = packs[family];
      if (entry is Map) return entry;
    } else if (packs is List) {
      for (final item in packs.whereType<Map>()) {
        final id = '${item['id'] ?? item['family'] ?? item['language'] ?? ''}';
        if (id == family) return item;
      }
    }
    return null;
  }

  /// Extracts Piper voice options for [language] from `state['piper_voices']`.
  List<Option> _piperVoicesFor(Json state, String? language) {
    if (language == null || language.isEmpty) return const [];
    final raw = state['piper_voices'];
    if (raw is Map) {
      return options(raw[language]);
    }
    if (raw is List) {
      return [
        for (final item in raw.whereType<Map>())
          if (item['language'] == language)
            ('${item['value'] ?? item['id']}', '${item['label'] ?? item['name']}'),
      ];
    }
    return const [];
  }

  /// Settings › App skin, Corners, F12 screenshot, and Ask AI mode.
  List<Widget> _lookRows(BuildContext context, NarratorAiSettings aiConf) {
    final desktop = desktopLook.value.rounding;
    void save(void Function() write) {
      try {
        write();
        setState(() {});
      } on FileSystemException catch (error) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.osError?.message ?? error.message)),
        );
      }
    }

    return [
      PrefRow(
        title: tr('App skin'),
        subtitle: tr(
          'Visual accent for cards and borders; Native keeps your desktop theme untouched.',
        ),
        suffixes: [
          ChoiceButton(
            title: tr('App skin'),
            options: [for (final skin in perAppSkins) (skin, skinLabel(skin, tr))],
            swatches: {
              for (final skin in perAppSkins)
                if (skinStyle(skin) case final style?) skin: style.accent,
            },
            value: look.value.skin,
            onPick: (value) => save(() => saveLook(skin: value)),
          ),
        ],
      ),
      PrefRow(
        title: tr('Corners'),
        suffixes: [
          ChoiceButton(
            title: tr('Corners'),
            options: [
              for (final choice in cornerChoices)
                (choice, cornerLabel(choice, desktop)),
            ],
            value: look.value.corners,
            onPick: (value) => save(() => saveLook(corners: value)),
          ),
        ],
      ),
      SwitchPrefRow(
        title: tr('F12 saves a screenshot'),
        value: look.value.screenshotKey,
        onChanged: (on) => save(() => saveLook(screenshotKey: on)),
      ),
      PrefRow(
        title: tr('Ask AI'),
        subtitle: tr(
          'Voice advisor using your installed AI agents or model servers',
        ),
        suffixes: [
          ChoiceButton(
            title: tr('Ask AI'),
            options: [
              ('auto', tr('Automatic')),
              ('on', tr('On')),
              ('off', tr('Off')),
            ],
            value: aiConf.modeValue,
            onPick: (value) {
              final next = switch (value) {
                'on' => true,
                'off' => false,
                _ => null,
              };
              _saveAi(() => saveAiSettings(enabled: next));
              if (next != false) unawaited(_refreshAiHelpers());
            },
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final settings = _settings;
    final ready =
        state['backend_ready'] == true && !truthy(state['setup_busy']);
    final languages = options(state['languages']);

    return ValueListenableBuilder<NarratorAiSettings>(
      valueListenable: aiSettings,
      builder: (context, aiConf, _) {
        final readyHelpers = readyNarratorHelpers(_aiHelpers);
        final showAskAi = aiEffective(aiConf.enabled, readyHelpers);
        return Scaffold(
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.lg,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.updater case final updater?)
                            Align(
                              alignment: Alignment.centerRight,
                              child: UpdateHeaderButton(
                                updater: updater,
                                language: activeLanguage,
                                onOpenSettings: () {
                                  final ctx = _updatesKey.currentContext;
                                  if (ctx != null) {
                                    unawaited(
                                      Scrollable.ensureVisible(
                                        ctx,
                                        duration: const Duration(
                                          milliseconds: 250,
                                        ),
                                      ),
                                    );
                                  }
                                },
                              ),
                            ),
                          PrefGroup(
                            title: tr('Language'),
                            children: [
                              PrefRow(
                                title: tr('Language'),
                                suffixes: [
                                  ChoiceButton(
                                    title: tr('Language'),
                                    options: [
                                      (
                                        'auto',
                                        trf('System ({0})', [
                                          languageNames[systemLanguage(
                                            Platform.environment,
                                          )],
                                        ]),
                                      ),
                                      ...languageNames.entries.map(
                                        (e) => (e.key, e.value),
                                      ),
                                    ],
                                    value: interfaceLanguage.value,
                                    onPick: (value) {
                                      try {
                                        setInterfaceLanguage(value);
                                        setState(() {});
                                      } on FileSystemException {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              tr(
                                                'Could not save the language setting.',
                                              ),
                                            ),
                                          ),
                                        );
                                      }
                                    },
                                  ),
                                ],
                              ),
                              ..._lookRows(context, aiConf),
                            ],
                          ),
                          _statusGroup(state),
                          if (showAskAi) _askAiGroup(state, aiConf),
                          _readingGroup(state, settings, languages, ready),
                          _voiceGroup(state, settings, languages, ready),
                          _translationGroup(state, settings, languages, ready),
                          _advancedEnginesGroup(
                            state,
                            settings,
                            languages,
                            ready,
                          ),
                          if (widget.updater case final updater?)
                            KeyedSubtree(
                              key: _updatesKey,
                              child: UpdateSettingsSection(
                                updater: updater,
                                language: activeLanguage,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _statusGroup(Json state) {
    final theme = Theme.of(context);
    final step = nextStep(state);
    final window = state['window'];
    final notices = state['notices'];
    final notice = notices is List && notices.isNotEmpty
        ? notices.last as Map?
        : null;
    final ready =
        state['backend_ready'] == true && !truthy(state['setup_busy']);
    final reading = truthy(state['enabled']);
    final paused = truthy(state['paused']);
    final canStart =
        ready && !reading && state['can_start'] != false && step == null;
    return PrefGroup(
      children: [
        PrefRow(
          title: message(state['status'] as String? ?? tr('Maprisma Narrator')),
          subtitle: step?.text == null
              ? (truthy(window) ? trf('Reading: {0}', [window]) : '')
              : message(step!.text!),
          suffixes: [
            if (truthy(state['setup_busy']))
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            if (step != null && step.label.isNotEmpty && step.payload != null)
              FilledButton(
                onPressed: () => _send(step.payload!),
                child: Text(message(step.label)),
              ),
            if (step == null && ready) ...[
              if (!reading)
                FilledButton(
                  onPressed: canStart ? () => _send({'command': 'on'}) : null,
                  child: Text(tr('Start')),
                ),
              if (reading) ...[
                OutlinedButton(
                  onPressed: () => _send({'command': 'pause'}),
                  child: Text(paused ? tr('Resume') : tr('Pause')),
                ),
                OutlinedButton(
                  onPressed: () => _send({'command': 'off'}),
                  child: Text(tr('Stop')),
                ),
              ],
            ],
          ],
        ),
        if (step == null && ready && reading)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Book'), style: theme.textTheme.bodyMedium),
                Text(
                  tr('Re-read this page or switch to the focused window'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton.outlined(
                      key: const ValueKey('prev-page-button'),
                      tooltip: tr('Previous page'),
                      icon: const Icon(Icons.chevron_left, size: 18),
                      onPressed: () => _send({'command': 'prev-page'}),
                    ),
                    IconButton.outlined(
                      key: const ValueKey('next-page-button'),
                      tooltip: tr('Next page'),
                      icon: const Icon(Icons.chevron_right, size: 18),
                      onPressed: () => _send({'command': 'next-page'}),
                    ),
                    OutlinedButton(
                      onPressed: () => _send({'command': 'reread'}),
                      child: Text(tr('Read again')),
                    ),
                    OutlinedButton(
                      onPressed: () => _send({'command': 'read'}),
                      child: Text(tr('Read active window')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (notice != null)
          PrefRow(
            title: tr('Last problem'),
            subtitle:
                '${tr('${notice['title']}')}: ${message('${notice['text']}')}',
            error: true,
          ),
      ],
    );
  }

  Widget _askAiGroup(Json state, NarratorAiSettings aiConf) {
    return AskAiCard(
      runner: _askRunner,
      helpers: _aiHelpers,
      sharedHelperId: _sharedAiHelper,
      settings: aiConf,
      loadingHelpers: _loadingAiHelpers,
      narratorState: state,
      onSelectHelper: (helper) =>
          _saveAi(() => saveAiSettings(helper: helper)),
      onDismissTokenHintForever: () =>
          _saveAi(() => saveAiSettings(tokenHint: false)),
      onRefreshHelpers: () {
        unawaited(_refreshAiHelpers());
        unawaited(_probeLocalServers());
      },
      onRunAction: (action) => unawaited(_runAiAction(action)),
      localServers: _detectedLocalServers,
    );
  }

  Widget _readingGroup(
    Json state,
    Json settings,
    List<Option> languages,
    bool ready,
  ) {
    final custom = state['custom_area'];
    final kindle = settings['kindle_area'];
    final area = truthy(custom)
        ? trf('Selected area ({0}×{1} px)', [
            jsNumber((custom as List)[2]),
            jsNumber(custom[3]),
          ])
        : truthy(kindle)
        ? trf('Kindle ({0}% × {1}%)', [
            (((kindle as List)[2] as num) * 100).round(),
            ((kindle[3] as num) * 100).round(),
          ])
        : tr('The whole active window');
    return PrefGroup(
      title: tr('Reading'),
      children: [
        PrefRow(
          title: tr('Text language'),
          subtitle: tr('The language of the text on screen'),
          enabled: ready,
          suffixes: [
            ChoiceButton(
              title: tr('Text language'),
              options: languages,
              value: settings['language'] as String?,
              searchable: true,
              onPick: (language) => _configure({'language': language}),
            ),
          ],
        ),
        PrefRow(
          title: tr('Reading speed'),
          enabled: ready,
          suffixes: [
            SpinField(
              value: ((settings['speed'] as num?) ?? 1).toDouble(),
              lower: 0.6,
              upper: 2,
              step: 0.05,
              digits: 2,
              onChanged: (v) => _configure({'speed': (v * 100).round() / 100}),
            ),
          ],
        ),
        for (final (key, title, subtitle) in readingSwitches)
          SwitchPrefRow(
            title: tr(title),
            subtitle: tr(subtitle),
            enabled: ready,
            value: settings[key] is bool
                ? settings[key] as bool
                : truthy(settings[key] ?? true),
            onChanged: (value) => _configure({key: value}),
          ),
        PrefRow(
          title: tr('Reading area'),
          subtitle: area,
          enabled: ready,
          suffixes: [
            if (truthy(custom) || truthy(kindle))
              TextButton(
                onPressed: () => _send({'command': 'clear-area'}),
                child: Text(tr('Reset')),
              ),
            OutlinedButton(
              onPressed: () => _send({'command': 'select-area'}),
              child: Text(tr('Select…')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _voiceGroup(
    Json state,
    Json settings,
    List<Option> languages,
    bool ready,
  ) {
    final theme = Theme.of(context);
    final colors = stateColors(context);
    final online = settings['provider'] == 'Online';
    final voices = options(state['voices']);
    final kokoroLangs = (state['kokoro_languages'] as Map?) ?? {};
    final updates = (state['kokoro_updates'] as Map?) ?? {};
    final installing = truthy(state['installing_kokoro']);
    final checking = truthy(state['kokoro_checking']);
    final providerStatus = state['provider_status'];

    // Kokoro packs (from state['kokoro_packs'], falling back to state['kokoro_languages'])
    final dePack = _kokoroPack(state, 'de');
    final enPack = _kokoroPack(state, 'en');
    final deInstalled = dePack != null
        ? dePack['installed'] == true
        : kokoroLangs['de'] == true;
    final enInstalled = enPack != null
        ? enPack['installed'] == true
        : _kokoroMultilingualCodes.any((c) => kokoroLangs[c] == true);
    final installedVariantRaw =
        enPack?['active_variant'] ?? enPack?['variant'];
    final installedVariant =
        installedVariantRaw is String &&
            kokoroValidVariants.contains(installedVariantRaw)
        ? installedVariantRaw
        : 'full';
    final deUpdate = (updates['de'] as Map?) ?? {};
    final enUpdate = (updates['en'] as Map?) ?? {};

    final variantOptions = <Option>[
      ('full', tr('Full · 353 MB')),
      ('fp16', tr('Compact FP16 · 191 MB')),
      ('int8', tr('Fast CPU INT8 · 142 MB')),
    ];

    // Install more voices (Piper & other languages)
    final installLang = _installLanguage ?? settings['language'] as String?;
    final supportsKokoro =
        installLang != null && kokoroSupportedLanguages.contains(installLang);
    final supportsPiper = installLang != null && installLang != 'ja';
    final supportsBoth = supportsKokoro && supportsPiper;
    final effectiveEngine = supportsBoth
        ? (_installEngine == 'piper' ? 'piper' : 'kokoro')
        : (supportsKokoro ? 'kokoro' : 'piper');
    final piperVoices = effectiveEngine == 'piper'
        ? _piperVoicesFor(state, installLang)
        : const <Option>[];
    final selectedPiperVoice = piperVoices.any((v) => v.$1 == _installPiperVoice)
        ? _installPiperVoice
        : (piperVoices.isNotEmpty ? piperVoices.first.$1 : null);

    Widget installedBadge() => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: colors.ok.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(cornerSizes(context).pill),
        border: Border.all(color: colors.ok.withValues(alpha: 0.45)),
      ),
      child: Text(
        tr('Installed'),
        style: theme.textTheme.labelSmall?.copyWith(
          color: colors.ok,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    return PrefGroup(
      title: tr('Voice'),
      children: [
        PrefRow(
          title: tr('Voice'),
          // With a speech server in use, Test sends to it: named here with the note.
          subtitle: online
              ? '${tr('A speech server is in use; choosing a voice here switches back')}\n'
                    '${serverNote('Text being read goes to {0}.', '${settings['online_endpoint'] ?? ''}')}'
              : voices.isNotEmpty
              ? ''
              : tr('No voice is installed for this language yet'),
          enabled: ready,
          suffixes: [
            TextButton(
              onPressed: () => _send({'command': 'test-voice'}),
              child: Text(tr('Test')),
            ),
            ChoiceButton(
              title: tr('Voice'),
              options: voices,
              value: online ? null : settings['voice'] as String?,
              onPick: (voice) =>
                  _configure({'provider': 'Local', 'voice': voice}),
            ),
          ],
        ),
        PrefRow(
          title: tr('Audio output'),
          enabled: ready,
          suffixes: [
            ChoiceButton(
              title: tr('Audio output'),
              options: [
                for (final o in options(state['audio_outputs']))
                  (o.$1, o.$1 == 'auto' ? tr('System default') : o.$2),
              ],
              value: settings['audio_output'] as String?,
              onPick: (value) => _configure({'audio_output': value}),
            ),
          ],
        ),

        // Inline Kokoro download/update progress
        if (installing)
          PrefRow(
            key: const ValueKey('kokoro-install-progress'),
            title: tr('Installing Kokoro model…'),
            subtitle: truthy(providerStatus)
                ? message('$providerStatus')
                : tr('Downloading verified model files…'),
            suffixes: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              OutlinedButton(
                onPressed: () => _send({'command': 'cancel-kokoro-install'}),
                child: Text(tr('Cancel')),
              ),
            ],
          ),

        // Kokoro Pack 1: German Martin
        PrefRow(
          key: const ValueKey('kokoro-pack-de'),
          title: tr('Kokoro German'),
          subtitle: deInstalled
              ? (checking
                    ? tr('Checking the official Kokoro model sources…')
                    : (truthy(deUpdate['message'])
                          ? message('${deUpdate['message']}')
                          : tr('Martin · ~326 MB · Natural German voice')))
              : tr('Martin · ~326 MB · Natural German voice'),
          enabled: ready && !installing,
          suffixes: [
            if (deInstalled) ...[
              installedBadge(),
              TextButton(
                onPressed: !checking && !truthy(state['enabled'])
                    ? () => _send({
                        'command': 'check-kokoro-updates',
                        'language': 'de',
                      })
                    : null,
                child: Text(tr('Check')),
              ),
              if (deUpdate['available'] == true)
                FilledButton(
                  onPressed: () =>
                      _send({'command': 'update-kokoro', 'language': 'de'}),
                  child: Text(tr('Update')),
                ),
            ] else
              OutlinedButton(
                key: const ValueKey('download-kokoro-de'),
                onPressed: () =>
                    _send({'command': 'install-kokoro', 'language': 'de'}),
                child: Text(tr('Download')),
              ),
          ],
        ),

        // Kokoro Pack 2: Multilingual v1.0 (54 voices, selectable size variant)
        Sensitive(
          enabled: ready && !installing,
          child: Padding(
            key: const ValueKey('kokoro-pack-en'),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Kokoro Multilingual v1.0'),
                            style: theme.textTheme.bodyMedium,
                          ),
                          Text(
                            enInstalled
                                ? (checking
                                      ? tr(
                                          'Checking the official Kokoro model sources…',
                                        )
                                      : (truthy(enUpdate['message'])
                                            ? message('${enUpdate['message']}')
                                            : tr(
                                                'en, es, fr, it, ja, pt, hi, zh · 54 voices',
                                              )))
                                : tr(
                                    'en, es, fr, it, ja, pt, hi, zh · 54 voices',
                                  ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (enInstalled) installedBadge(),
                  ],
                ),
                const SizedBox(height: AppSpace.sm),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceButton(
                      key: const ValueKey('kokoro-variant-choice'),
                      title: tr('Model size'),
                      options: variantOptions,
                      value: _kokoroVariant,
                      onPick: (value) => setState(() => _kokoroVariant = value),
                    ),
                    if (!enInstalled)
                      OutlinedButton(
                        key: const ValueKey('download-kokoro-en'),
                        onPressed: () => _send({
                          'command': 'install-kokoro',
                          'language': 'en',
                          'variant': _kokoroVariant,
                        }),
                        child: Text(tr('Download')),
                      )
                    else if (_kokoroVariant != installedVariant)
                      OutlinedButton(
                        key: const ValueKey('switch-kokoro-variant'),
                        onPressed: () => _send({
                          'command': 'install-kokoro',
                          'language': 'en',
                          'variant': _kokoroVariant,
                        }),
                        child: Text(tr('Switch size')),
                      )
                    else ...[
                      TextButton(
                        onPressed: !checking && !truthy(state['enabled'])
                            ? () => _send({
                                'command': 'check-kokoro-updates',
                                'language': 'en',
                              })
                            : null,
                        child: Text(tr('Check')),
                      ),
                      if (enUpdate['available'] == true)
                        FilledButton(
                          onPressed: () => _send({
                            'command': 'update-kokoro',
                            'language': 'en',
                          }),
                          child: Text(tr('Update')),
                        ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),

        // Install more voices (Piper & other languages, with OCR)
        Sensitive(
          enabled: !truthy(state['setup_busy']),
          child: Padding(
            key: const ValueKey('install-more-voices'),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('Install more voices'),
                  style: theme.textTheme.bodyMedium,
                ),
                Text(
                  tr('With text recognition for the language'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceButton(
                      key: const ValueKey('install-voice-language'),
                      title: tr('Install a voice'),
                      options: languages,
                      value: installLang,
                      searchable: true,
                      onPick: (value) => setState(() {
                        _installLanguage = value;
                        _installPiperVoice = null;
                      }),
                    ),
                    if (supportsBoth)
                      SegmentedButton<String>(
                        key: const ValueKey('install-voice-engine'),
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(
                            value: 'kokoro',
                            label: Text(tr('Kokoro')),
                          ),
                          ButtonSegment(
                            value: 'piper',
                            label: Text(tr('Piper')),
                          ),
                        ],
                        selected: {effectiveEngine},
                        onSelectionChanged: (picked) => setState(() {
                          _installEngine = picked.first;
                          _installPiperVoice = null;
                        }),
                      ),
                    if (effectiveEngine == 'piper' && piperVoices.length > 1)
                      ChoiceButton(
                        key: const ValueKey('install-piper-voice'),
                        title: tr('Piper voice'),
                        options: piperVoices,
                        value: selectedPiperVoice,
                        onPick: (value) =>
                            setState(() => _installPiperVoice = value),
                      ),
                    OutlinedButton(
                      key: const ValueKey('install-voice-button'),
                      onPressed: truthy(installLang)
                          ? () => _send({
                              'command': 'setup',
                              'language': installLang,
                              if (effectiveEngine == 'piper') 'engine': 'piper',
                              if (effectiveEngine == 'piper' &&
                                  selectedPiperVoice != null &&
                                  selectedPiperVoice.isNotEmpty)
                                'voice': selectedPiperVoice,
                            })
                          : null,
                      child: Text(tr('Install')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _translationGroup(
    Json state,
    Json settings,
    List<Option> languages,
    bool ready,
  ) {
    final theme = Theme.of(context);
    final colors = stateColors(context);
    final target = settings['translate_to'] as String? ?? '';
    final translating = target.isNotEmpty;
    final llmActive = settings['translator'] == 'llm';
    final llmSelected = llmActive || _editingLlmTranslator;
    final offlineSelected = !llmSelected;
    final installingTranslator = truthy(state['installing_translator']);
    final nllbReady = truthy(state['nllb_ready']);
    final server = translating && llmSelected;
    final translatorKeyReady = truthy(state['translator_key_ready']);

    final savedEndpoint = '${settings['translator_endpoint'] ?? ''}'.trim();
    final currentEndpoint = _translatorEndpoint.text.trim();
    final sameEndpoint = endpointMatches(currentEndpoint, savedEndpoint);
    final activeSameEndpoint = llmActive && sameEndpoint;
    final detectedForEndpoint = _detectedLocalServers
        .where((s) => endpointMatches(s.endpoint, currentEndpoint))
        .firstOrNull;
    final models = <String>{
      if (state['translator_models'] is List)
        for (final m in state['translator_models'] as List)
          if (truthy(m)) '$m',
      if (detectedForEndpoint != null) ...detectedForEndpoint.models,
      if (truthy(settings['translator_model']) &&
          (savedEndpoint.isEmpty || sameEndpoint))
        '${settings['translator_model']}',
    }.toList();

    return PrefGroup(
      title: tr('Translation'),
      description: tr('Read the text in one language and hear it in another'),
      children: [
        PrefRow(
          title: tr('Speak in'),
          enabled: ready,
          suffixes: [
            ChoiceButton(
              title: tr('Speak in'),
              options: [
                ('', tr('Off · read in the text language')),
                ...languages.where((o) => o.$1 != settings['language']),
              ],
              value: target,
              searchable: true,
              onPick: (value) {
                if (value.isEmpty && _editingLlmTranslator) {
                  setState(() => _editingLlmTranslator = false);
                }
                _configure({'translate_to': value});
              },
            ),
          ],
        ),
        if (translating)
          PrefRow(
            title: tr('Translator'),
            subtitle: offlineSelected
                ? tr('Works offline with zero server setup')
                : tr('Uses an OpenAI-compatible LLM server'),
            enabled: ready,
            suffixes: [
              SegmentedButton<String>(
                key: const ValueKey('translation-mode-toggle'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: 'nllb',
                    label: Text(tr('Offline (NLLB-200)')),
                  ),
                  ButtonSegment(
                    value: 'llm',
                    label: Text(tr('LLM server')),
                  ),
                ],
                selected: {offlineSelected ? 'nllb' : 'llm'},
                onSelectionChanged: (picked) {
                  final mode = picked.first;
                  if (mode == 'nllb') {
                    setState(() => _editingLlmTranslator = false);
                    if (llmActive) {
                      _configure({'translator': 'nllb'});
                    }
                  } else {
                    // Reveal the server fields and destination note first; only Apply / Find models contact a server.
                    setState(() => _editingLlmTranslator = true);
                  }
                },
              ),
            ],
          ),
        if (translating && offlineSelected)
          PrefRow(
            title: tr('Offline translator'),
            subtitle: nllbReady && !installingTranslator
                ? tr('Installed and ready (NLLB-200)')
                : tr(
                    'NLLB-200 1.3B, about 1.4 GB, non-commercial use only (CC-BY-NC 4.0)',
                  ),
            suffixes: [
              if (!nllbReady || installingTranslator)
                OutlinedButton(
                  onPressed: () => _send({
                    'command': installingTranslator
                        ? 'cancel-translator-install'
                        : 'install-translator',
                  }),
                  child: Text(
                    installingTranslator ? tr('Cancel') : tr('Install'),
                  ),
                ),
            ],
          ),
        if (server)
          Sensitive(
            enabled: ready,
            child: Padding(
              key: const ValueKey('translation-local-servers'),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.md,
                vertical: AppSpace.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr('Detected model servers'),
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('scan-local-servers-button'),
                        onPressed: _probingLocalServers
                            ? null
                            : () => unawaited(_probeLocalServers()),
                        icon: _probingLocalServers
                            ? const SizedBox.square(
                                dimension: 13,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(tr('Scan')),
                      ),
                    ],
                  ),
                  if (_detectedLocalServers.isNotEmpty) ...[
                    const SizedBox(height: AppSpace.xs),
                    Wrap(
                      spacing: AppSpace.sm,
                      runSpacing: AppSpace.xs,
                      children: [
                        for (final srv in _detectedLocalServers)
                          if (srv.noLoadableModels)
                            // llama.cpp lists models.ini presets without a model
                            // file: not ready, nothing to pick.
                            Text(
                              llamaNoModelsNote([srv])!,
                              key: ValueKey('detected-server-${srv.name}'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            )
                          else
                            ActionChip(
                              key: ValueKey('detected-server-${srv.name}'),
                              visualDensity: VisualDensity.compact,
                              avatar: Icon(
                                Icons.circle,
                                size: 10,
                                color: colors.ok,
                              ),
                              label: Text(
                                srv.models.isEmpty
                                    ? srv.name
                                    : trf('{0} ({1})', [
                                        srv.name,
                                        srv.models.length,
                                      ]),
                              ),
                              onPressed: () {
                                _translatorEndpoint.text = srv.endpoint;
                                if (_translatorModel.text.trim().isEmpty &&
                                    srv.models.isNotEmpty) {
                                  _translatorModel.text = srv.models.first;
                                }
                              },
                            ),
                      ],
                    ),
                  ] else ...[
                    Text(
                      tr(
                        'No running server found on localhost — pick a preset or enter any URL below',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpace.xs),
                    Wrap(
                      spacing: AppSpace.sm,
                      runSpacing: AppSpace.xs,
                      children: [
                        for (final (name, url) in servers)
                          ActionChip(
                            key: ValueKey('preset-server-$name'),
                            visualDensity: VisualDensity.compact,
                            label: Text(name),
                            onPressed: () => _translatorEndpoint.text = url,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        if (server)
          EntryPrefRow(
            key: const ValueKey('translator-endpoint-entry'),
            title: tr('Server URL (http://127.0.0.1:…/v1 or https://…/v1)'),
            controller: _translatorEndpoint,
            enabled: ready,
            onSubmitted: (_) => _applyTranslatorEndpoint(),
            suffixes: [
              OutlinedButton(
                key: const ValueKey('apply-translator-endpoint'),
                onPressed: _translatorEndpoint.text.trim().isNotEmpty
                    ? () => _applyTranslatorEndpoint()
                    : null,
                child: Text(tr('Apply')),
              ),
            ],
          ),
        // Typed destination note: always shown before Apply or when editing to another server.
        if (server && currentEndpoint.isNotEmpty && !activeSameEndpoint)
          Padding(
            key: const ValueKey('translator-typed-note'),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.xs,
            ),
            child: Text(
              serverNote(
                'Apply and Find models send text to {0}.',
                currentEndpoint,
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        // Where the text to translate goes, always shown while a server translates.
        if (server && llmActive && savedEndpoint.isNotEmpty)
          Padding(
            key: const ValueKey('translator-destination-note'),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.xs,
            ),
            child: Text(
              serverNote(
                'Text to translate goes to {0}.',
                savedEndpoint,
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (server && models.isNotEmpty)
          PrefRow(
            title: tr('Discovered models'),
            subtitle: tr('A chat or instruct model of the server'),
            enabled: ready,
            suffixes: [
              TextButton(
                key: const ValueKey('refresh-translator-models'),
                onPressed: currentEndpoint.isNotEmpty
                    ? _refreshTranslatorModels
                    : null,
                child: Text(tr('Refresh')),
              ),
              ChoiceButton(
                key: const ValueKey('translator-model-choice'),
                title: tr('Model'),
                options: [for (final m in models) (m, m)],
                value: _translatorModel.text.trim().isNotEmpty
                    ? _translatorModel.text.trim()
                    : settings['translator_model'] as String?,
                onPick: (value) {
                  if (activeSameEndpoint) {
                    _applyTranslatorModel(value);
                  } else {
                    _translatorModel.text = value;
                  }
                },
              ),
            ],
          ),
        if (server)
          EntryPrefRow(
            key: const ValueKey('translator-model-entry'),
            title: tr('Model name'),
            controller: _translatorModel,
            enabled: ready,
            onSubmitted: (_) => _applyTranslatorModel(),
            suffixes: [
              if (models.isEmpty)
                TextButton(
                  key: const ValueKey('find-translator-models'),
                  onPressed: currentEndpoint.isNotEmpty
                      ? _refreshTranslatorModels
                      : null,
                  child: Text(tr('Find models')),
                ),
              OutlinedButton(
                key: const ValueKey('apply-translator-model'),
                onPressed:
                    currentEndpoint.isNotEmpty &&
                        _translatorModel.text.trim().isNotEmpty
                    ? () => _applyTranslatorModel()
                    : null,
                child: Text(tr('Apply')),
              ),
            ],
          ),
        if (server)
          EntryPrefRow(
            key: const ValueKey('translator-token-entry'),
            title: translatorKeyReady && activeSameEndpoint
                ? tr(
                    'API key / token (one is in use; enter a new one to replace it)',
                  )
                : tr('API key / token, only for servers that need one'),
            controller: _translatorToken,
            password: true,
            enabled: ready,
            onSubmitted: activeSameEndpoint
                ? (_) => _applyTranslatorToken()
                : null,
            suffixes: [
              OutlinedButton(
                key: const ValueKey('save-translator-key'),
                onPressed:
                    activeSameEndpoint && _translatorToken.text.isNotEmpty
                    ? _applyTranslatorToken
                    : null,
                child: Text(tr('Save key')),
              ),
              if (translatorKeyReady && activeSameEndpoint)
                TextButton(
                  key: const ValueKey('clear-translator-key'),
                  onPressed: () => _send({
                    'command': 'configure-translator-token',
                    'endpoint': currentEndpoint,
                    'token': '',
                    'remember_token': false,
                  }),
                  child: Text(tr('Clear')),
                ),
            ],
          ),
        if (server)
          SwitchPrefRow(
            title: tr('Remember the token on this device'),
            subtitle: tr(
              'Saved in an owner-only plain-text file, for this server only',
            ),
            value: _translatorRemember,
            enabled: ready,
            onChanged: (value) => setState(() => _translatorRemember = value),
          ),
        if (translating)
          PrefRow(
            title: tr('Test translation'),
            subtitle: message(state['translation_status'] as String? ?? ''),
            enabled: ready,
            suffixes: [
              OutlinedButton(
                onPressed: () => _send({'command': 'test-translation'}),
                child: Text(tr('Test')),
              ),
            ],
          ),
      ],
    );
  }

  Widget _advancedEnginesGroup(
    Json state,
    Json settings,
    List<Option> languages,
    bool ready,
  ) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey('advanced-engines-toggle'),
              onTap: () => setState(
                () => _advancedEnginesExpanded = !_advancedEnginesExpanded,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.md,
                  vertical: AppSpace.sm + 2,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Advanced voice engines'),
                            style: theme.textTheme.titleSmall,
                          ),
                          Text(
                            tr(
                              'Qwen voice cloning (local files) and OpenAI-compatible speech servers',
                            ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      _advancedEnginesExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_advancedEnginesExpanded) ...[
            const SizedBox(height: AppSpace.md),
            _qwenGroup(state, settings, languages, ready),
            _serverGroup(state, settings, ready),
          ],
        ],
      ),
    );
  }

  // A Qwen voice: like a speech server it is tested first, then used.
  Widget _qwenGroup(
    Json state,
    Json settings,
    List<Option> languages,
    bool ready,
  ) {
    final spoken = _speechLanguage();
    final candidate = _qwenCandidate();
    final canUse =
        qwenFiles.every((f) => candidate.containsKey(f.$1)) &&
        _matchesVerified(candidate);
    final spokenLabel =
        languages.where((o) => o.$1 == spoken).firstOrNull?.$2 ?? spoken;
    final providerStatus = state['provider_status'];
    final testSubtitle = !qwenLanguages.contains(spoken)
        ? trf('Qwen does not speak {0}', [spokenLabel])
        : truthy(state['testing_voice'])
        ? tr('Testing the voice…')
        : (truthy(providerStatus) ? message('$providerStatus') : '');
    return PrefGroup(
      title: tr('Qwen voice'),
      description: tr(
        'Qwen3-TTS through llama.cpp speaks with the voice of any recording you choose. It needs the files below; nothing is downloaded for it.',
      ),
      children: [
        for (final (key, title, help) in qwenFiles)
          _qwenFileRow(key, title, help, ready),
        PrefRow(
          title: tr('Test the voice, then use it'),
          subtitle: testSubtitle,
          enabled: ready,
          suffixes: [
            OutlinedButton(
              onPressed: () => _send({
                'command': 'test-provider',
                'settings': _qwenCandidate(),
              }),
              child: Text(tr('Test')),
            ),
            FilledButton(
              onPressed: canUse
                  ? () => _send({
                      'command': 'use-provider',
                      'settings': _qwenCandidate(),
                    })
                  : null,
              child: Text(tr('Use')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _qwenFileRow(String key, String title, String help, bool ready) {
    final path = _qwenPaths[key]!.text.trim();
    final missing = path.isNotEmpty && !FileSystemEntity.isFileSync(path)
        ? tr(' · not found')
        : '';
    final subtitle = path.isNotEmpty
        ? '${path.split('/').last}$missing'
        : tr(help);
    final theme = Theme.of(context);
    return Sensitive(
      enabled: ready,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.md,
          AppSpace.xs,
          AppSpace.md,
          AppSpace.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _qwenPaths[key],
                autocorrect: false,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontFamily: monoFont(context),
                ),
                decoration: InputDecoration(
                  labelText: tr(title),
                  helperText: subtitle,
                  helperStyle: missing.isNotEmpty
                      ? theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        )
                      : null,
                  border: InputBorder.none,
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            OutlinedButton(
              onPressed: () => _chooseFile(key, title),
              child: Text(tr('Choose…')),
            ),
          ],
        ),
      ),
    );
  }

  // An OpenAI-compatible speech server instead of the voices on this computer. It is tested
  // first (a sample sentence through the audio output), then used.
  Widget _serverGroup(Json state, Json settings, bool ready) {
    final online = settings['provider'] == 'Online';
    final speechModels = [
      if (state['online_models'] is List)
        for (final m in state['online_models'] as List) ('$m', '$m'),
    ];
    final candidate = _candidate();
    final complete =
        candidate['online_endpoint'] != '' &&
        candidate['online_model'] != '' &&
        candidate['online_voice'] != '';
    final canUse =
        complete &&
        _token.text == (_testedToken ?? '') &&
        _matchesVerified(candidate);
    final keyReady = truthy(state['key_ready']);
    final providerStatus = state['provider_status'];
    return PrefGroup(
      title: tr('Speech server'),
      description: tr(
        'An OpenAI-compatible server with /v1/audio/speech and WAV output. It receives the text being read and may charge for speech.',
      ),
      children: [
        PrefRow(
          title: tr('In use'),
          subtitle: online
              ? trf('Speech server · {0} · {1} / {2}', [
                  settings['online_endpoint'],
                  settings['online_model'],
                  settings['online_voice'],
                ])
              : tr('Voices on this computer (Kokoro or Piper)'),
          enabled: ready,
          suffixes: [
            if (online)
              OutlinedButton(
                onPressed: () => _configure({'provider': 'Local'}),
                child: Text(tr('Use voices on this computer')),
              ),
          ],
        ),
        // Where the text being read goes, always shown while the speech server is in use.
        if (online)
          Padding(
            key: const ValueKey('speech-server-destination-note'),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.xs,
            ),
            child: Text(
              serverNote(
                'Text being read goes to {0}.',
                '${settings['online_endpoint'] ?? ''}',
              ),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        EntryPrefRow(
          title: tr('Server address (https://…/v1, or http://localhost)'),
          controller: _endpoint,
          enabled: ready,
        ),
        EntryPrefRow(
          title: tr('Speech model'),
          controller: _model,
          enabled: ready,
          suffixes: [
            TextButton(
              onPressed: () => _send({
                'command': 'online-models',
                'endpoint': _endpoint.text.trim(),
                'token': _tokenOrNull(),
              }),
              child: Text(tr('Find models')),
            ),
          ],
        ),
        if (speechModels.isNotEmpty)
          PrefRow(
            title: tr('Models on the server'),
            subtitle: tr('Chat models cannot speak: choose a speech model'),
            suffixes: [
              ChoiceButton(
                title: tr('Models on the server'),
                options: speechModels,
                value: _model.text.trim(),
                searchable: true,
                onPick: (model) => _model.text = model,
              ),
            ],
          ),
        EntryPrefRow(title: tr('Voice'), controller: _voiceId, enabled: ready),
        EntryPrefRow(
          title:
              keyReady && _endpoint.text.trim() == settings['online_endpoint']
              ? tr(
                  'API key / token (the saved one is used; type to replace it)',
                )
              : tr('API key / token, if the server needs one'),
          controller: _token,
          password: true,
          enabled: ready,
        ),
        SwitchPrefRow(
          title: tr('Remember the token on this device'),
          subtitle: tr('Saved in an owner-only plain-text file'),
          value: _remember,
          enabled: ready,
          onChanged: (value) => setState(() => _remember = value),
        ),
        // Find models, Test and Use send to the typed address: always named next to them,
        // whether or not a speech server is in use yet.
        if (_endpoint.text.trim().isNotEmpty)
          Padding(
            key: const ValueKey('speech-server-typed-note'),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.xs,
            ),
            child: Text(
              serverNote(
                'Find models, Test and Use send text to {0}.',
                _endpoint.text,
              ),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        PrefRow(
          title: tr('Test the voice, then use the server'),
          subtitle: truthy(state['models_loading'])
              ? tr('Asking the server for its models…')
              : truthy(state['testing_voice'])
              ? tr('Testing the voice…')
              : (truthy(providerStatus) ? message('$providerStatus') : ''),
          enabled: ready,
          suffixes: [
            OutlinedButton(
              onPressed: () {
                setState(() => _testedToken = _token.text);
                _send({
                  'command': 'test-provider',
                  'settings': _candidate(),
                  'token': _tokenOrNull(),
                });
              },
              child: Text(tr('Test')),
            ),
            FilledButton(
              onPressed: canUse
                  ? () => _send({
                      'command': 'use-provider',
                      'settings': _candidate(),
                      'token': _tokenOrNull(),
                      'remember_token': _remember,
                    })
                  : null,
              child: Text(tr('Use')),
            ),
          ],
        ),
        if (keyReady)
          PrefRow(
            title: tr('Saved token of the server in use'),
            suffixes: [
              TextButton(
                onPressed: () => _send({
                  'command': 'configure-token',
                  'token': '',
                  'remember_token': false,
                }),
                child: Text(tr('Clear')),
              ),
            ],
          ),
      ],
    );
  }
}
