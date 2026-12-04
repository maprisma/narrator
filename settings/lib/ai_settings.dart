/// Per-app Ask AI settings for Maprisma Narrator, stored alongside the
/// interface language and look settings in `~/.config/maprisma-narrator/settings.json`.
///
/// - `ai_enabled`: `null` (or absent) = automatic (Ask AI is enabled whenever at
///   least one CLI AI agent or local LLM server is ready); `true` = always on;
///   `false` = always off (Ask AI UI hidden, nothing is ever sent).
/// - `ai_helper`: `''` (or absent / `'auto'`) = follow Maprisma shared AI
///   settings (`~/.config/maprisma-ai/settings.json`) via `maprisma_core_kit`'s
///   `readSharedHelper()` or fall back to the first ready helper; otherwise an
///   explicit helper id up to 260 characters (e.g. `'claude'`, `'llama:qwen3'`,
///   `'ollama:llama3.2'`).
/// - `ai_token_hint`: `true` by default; controls the closable cloud-token notice
///   in the Ask AI card (never shown for local LLMs).
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:maprisma_core_kit/ai.dart'
    show
        maxSharedHelperIdLength,
        readSharedHelper,
        sharedAiSettingsFile,
        sharedHelperAuto;
import 'package:maprisma_core_kit/files.dart' show xdgConfigHome;

import 'i18n.dart';
import 'private_files.dart';

/// Default AI settings for Maprisma Narrator (`ai_enabled: null` = automatic).
const aiSettingDefaults = <String, Object?>{
  'ai_enabled': null,
  'ai_helper': '',
  'ai_token_hint': true,
};

/// The settings file where Narrator's AI settings live (tests can override this).
File Function() aiSettingsFile = languageSettingsFile;

/// Whether [value] is valid for an AI setting [key].
bool validAiSetting(String key, Object? value) => switch (key) {
  'ai_enabled' => value == null || value is bool,
  'ai_helper' =>
    value == null ||
        (value is String &&
            value.length <= maxSharedHelperIdLength &&
            !value.contains('\x00')),
  'ai_token_hint' => value is bool,
  _ => false,
};

/// Whether Ask AI is effectively active given the persisted `ai_enabled`
/// [setting] and currently [readyHelpers].
bool aiEffective(Object? setting, Iterable<Object?> readyHelpers) =>
    setting is bool ? setting : readyHelpers.isNotEmpty;

/// Immutable snapshot of Narrator's per-app Ask AI settings.
@immutable
class NarratorAiSettings {
  const NarratorAiSettings({
    this.enabled,
    this.helper = '',
    this.tokenHint = true,
  });

  /// `null` = automatic, `true` = always on, `false` = always off.
  final bool? enabled;

  /// `''` = automatic (follow shared Maprisma AI helper), or explicit helper id.
  final String helper;

  /// Whether to show the closable cloud-token notice for cloud helpers.
  final bool tokenHint;

  factory NarratorAiSettings.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    final rawEnabled = map['ai_enabled'];
    final rawHelper = map['ai_helper'];
    final rawHint = map['ai_token_hint'];
    return NarratorAiSettings(
      enabled: rawEnabled is bool ? rawEnabled : null,
      helper: normalizeAiHelperSetting(rawHelper),
      tokenHint: rawHint is bool ? rawHint : true,
    );
  }

  /// String mode value for UI selectors (`'auto'`, `'on'`, `'off'`).
  String get modeValue => switch (enabled) {
    true => 'on',
    false => 'off',
    null => 'auto',
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is NarratorAiSettings &&
          other.enabled == enabled &&
          other.helper == helper &&
          other.tokenHint == tokenHint);

  @override
  int get hashCode => Object.hash(enabled, helper, tokenHint);
}

/// Reads Narrator's AI settings from [file] (default: `~/.config/maprisma-narrator/settings.json`).
NarratorAiSettings readAiSettings([File? file]) {
  try {
    final target = file ?? aiSettingsFile();
    return NarratorAiSettings.fromJson(jsonDecode(target.readAsStringSync()));
  } on Object {
    return const NarratorAiSettings();
  }
}

/// Live notifier for Narrator's Ask AI settings.
final aiSettings = ValueNotifier<NarratorAiSettings>(readAiSettings());

/// Sentinel for distinguishing "omit `enabled` change" from "set `enabled` to `null` (Automatic)".
const Object _keepEnabled = Object();

/// Persists one or more AI settings into `~/.config/maprisma-narrator/settings.json`
/// while preserving all existing keys in that file.
NarratorAiSettings saveAiSettings({
  Object? enabled = _keepEnabled,
  String? helper,
  bool? tokenHint,
  File? file,
}) {
  final target = file ?? aiSettingsFile();
  var settings = <String, dynamic>{};
  try {
    final decoded = jsonDecode(target.readAsStringSync());
    if (decoded is Map) {
      settings = decoded.cast<String, dynamic>();
    }
  } on Object {
    // First save or malformed existing file: start from an empty map.
  }

  if (!identical(enabled, _keepEnabled)) {
    if (enabled == null) {
      settings.remove('ai_enabled');
    } else if (enabled is bool) {
      settings['ai_enabled'] = enabled;
    }
  }

  if (helper != null) {
    if (!validAiSetting('ai_helper', helper)) {
      throw ArgumentError.value(helper, 'helper', 'Invalid AI helper id');
    }
    final normalized = normalizeAiHelperSetting(helper);
    if (normalized.isEmpty) {
      settings.remove('ai_helper');
    } else {
      settings['ai_helper'] = normalized;
    }
  }

  if (tokenHint != null) {
    settings['ai_token_hint'] = tokenHint;
  }

  replaceFileAtomically(target, jsonEncode(settings));

  final updated = NarratorAiSettings.fromJson(settings);
  if (file == null) {
    aiSettings.value = updated;
  }
  return updated;
}

/// Whether [id] is a model of Narrator's direct llama-server (`llama:`) or LM Studio
/// (`lmstudio:`) connection: the first tier of Automatic's order. Only an order: no text
/// promises that a question stays on this PC (any server may pass it on, e.g. through a
/// proxy to a cloud model), for these, Ollama ([isNarratorOllamaHelperId]) or an AI agent.
bool isNarratorLocalHelperId(String id) =>
    id.startsWith('llama:') || id.startsWith('lmstudio:');

/// Whether [id] is a model of the loopback Ollama server (Automatic's second tier).
bool isNarratorOllamaHelperId(String id) => id.startsWith('ollama:');

/// Automatic's order, the same for every list, the shown helper and the helper a question
/// goes to: 0 = llama-server / LM Studio, 1 = Ollama, 2 = AI agents.
int narratorHelperTier(String id) =>
    isNarratorLocalHelperId(id) ? 0 : (isNarratorOllamaHelperId(id) ? 1 : 2);

/// [helpers] in Automatic's order ([narratorHelperTier]), stable within a tier.
List<NarratorAiHelper> orderNarratorHelpers(
  Iterable<NarratorAiHelper> helpers,
) => [
  for (var tier = 0; tier < 3; tier++)
    for (final h in helpers)
      if (narratorHelperTier(h.id) == tier) h,
];

/// Descriptor of a discovered AI agent or model server model.
class NarratorAiHelper {
  const NarratorAiHelper({
    required this.id,
    required this.name,
    this.installed = false,
    this.ready = false,
    this.local = false,
    this.note = '',
    this.verified = false,
    this.address = '',
  });

  final String id;
  final String name;
  final bool installed;
  final bool ready;

  /// A llama-server or LM Studio model ([isNarratorLocalHelperId]): Automatic's first tier.
  /// No text depends on it: nothing promises that a question stays on this PC.
  final bool local;
  final String note;
  final bool verified;

  /// Where a question goes for a model server (`127.0.0.1:<port>`); `''` for an AI agent.
  final String address;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is NarratorAiHelper &&
          other.id == id &&
          other.name == name &&
          other.installed == installed &&
          other.ready == ready &&
          other.local == local &&
          other.note == note &&
          other.verified == verified &&
          other.address == address);

  @override
  int get hashCode =>
      Object.hash(id, name, installed, ready, local, note, verified, address);
}

/// Returns only helpers that are ready to answer right now, in Automatic's order
/// ([orderNarratorHelpers]: llama-server / LM Studio, then Ollama, AI agents last).
List<NarratorAiHelper> readyNarratorHelpers(
  Iterable<NarratorAiHelper> helpers,
) => orderNarratorHelpers([
  for (final h in helpers)
    if (h.ready) h,
]);

/// Returns the ids of all ready helpers in Automatic's order.
List<String> readyNarratorHelperIds(Iterable<NarratorAiHelper> helpers) => [
  for (final h in readyNarratorHelpers(helpers)) h.id,
];

/// Reads the shared Maprisma default AI helper from
/// `~/.config/maprisma-ai/settings.json` using `maprisma_core_kit`'s [readSharedHelper].
///
/// Returns `''` when absent, unreadable, symlinked, or set to `'auto'`.
String readSharedAiHelper({
  Map<String, String>? environment,
  String? configHome,
}) {
  final env = environment ?? Platform.environment;
  final cfg = configHome ?? xdgConfigHome(env);
  final path = sharedAiSettingsFile(cfg);
  final helper = readSharedHelper(path);
  return helper == sharedHelperAuto ? '' : helper;
}

/// Safely normalizes an `ai_helper` setting (`''`, `'auto'`, or `'shared'` -> `''`).
String normalizeAiHelperSetting(Object? raw) {
  if (raw is! String || !validAiSetting('ai_helper', raw)) return '';
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed == sharedHelperAuto || trimmed == 'shared') {
    return '';
  }
  return trimmed;
}

/// Resolves the active ready [NarratorAiHelper] using:
/// 1. Explicit app-level [appHelper]: if set (non-empty and not `'auto'`/`'shared'`),
///    returns that exact ready helper or `null` if unavailable (never another helper).
/// 2. Shared Maprisma default [sharedHelper] (from `~/.config/maprisma-ai/settings.json`):
///    likewise that exact ready helper or `null`, never a replacement.
/// 3. Automatic: the first ready helper in [orderNarratorHelpers]' order, i.e. a llama-server
///    or LM Studio model, else an Ollama model, else the first signed-in AI agent.
/// Returns `null` when no helper is ready. The list, the shown helper and the helper a
/// question goes to all come from here, so they always agree.
NarratorAiHelper? resolveNarratorAiHelper({
  Object? appHelper,
  Object? sharedHelper,
  required List<NarratorAiHelper> helpers,
}) {
  final ready = readyNarratorHelpers(helpers);

  final chosen = narratorChosenHelperId(
    appHelper: appHelper,
    sharedHelper: sharedHelper,
  );
  if (chosen.isNotEmpty) {
    for (final h in ready) {
      if (h.id == chosen) return h;
    }
    return null;
  }

  return ready.isEmpty ? null : ready.first;
}

/// The helper id chosen in Narrator ([appHelper]) or else in the shared Maprisma
/// settings ([sharedHelper]); `''` = Automatic.
String narratorChosenHelperId({Object? appHelper, Object? sharedHelper}) {
  final app = normalizeAiHelperSetting(appHelper);
  return app.isNotEmpty ? app : normalizeAiHelperSetting(sharedHelper);
}
