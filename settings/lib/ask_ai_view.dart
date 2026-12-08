/// Compact Ask AI Voice & Model Advisor card for Maprisma Narrator Settings.
///
/// Integrates smoothly with Narrator's [PrefGroup], theme, skins, and [Corners],
/// letting users ask any ready CLI AI helper (`pi`, `claude`, `codex`, `hermes`,
/// catalog helpers) or local loopback LLM for optimal voice models and apply
/// strictly validated 1-click actions.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ai_settings.dart';
import 'app_look.dart';
import 'app_theme.dart';
import 'ask_ai.dart';
import 'bridge.dart' show Json;
import 'i18n.dart';
import 'widgets.dart';

class AskAiCard extends StatefulWidget {
  const AskAiCard({
    super.key,
    required this.runner,
    required this.helpers,
    required this.sharedHelperId,
    required this.settings,
    required this.loadingHelpers,
    required this.narratorState,
    required this.onSelectHelper,
    required this.onDismissTokenHintForever,
    required this.onRefreshHelpers,
    required this.onRunAction,
    this.localServers = const [],
  });

  final NarratorAskRunner runner;
  final List<NarratorAiHelper> helpers;
  final String sharedHelperId;
  final NarratorAiSettings settings;
  final bool loadingHelpers;
  final Json narratorState;
  final ValueChanged<String> onSelectHelper;
  final VoidCallback onDismissTokenHintForever;
  final VoidCallback onRefreshHelpers;
  final ValueChanged<NarratorAiAction> onRunAction;

  /// The running local model servers ([NarratorAskRunner.probeLocalServers]): a llama.cpp
  /// server without loadable models is shown as not ready ([llamaNoModelsNote]).
  final List<DetectedLocalLlmServer> localServers;

  @override
  State<AskAiCard> createState() => _AskAiCardState();
}

class _AskAiCardState extends State<AskAiCard> {
  final TextEditingController _promptController = TextEditingController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'narrator-ask-ai-prompt');

  bool _busy = false;
  bool _tokenHintDismissed = false;
  String _lastQuestion = '';
  NarratorAiAnswer? _answer;
  String? _error;

  @override
  void dispose() {
    widget.runner.cancel();
    _promptController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  List<String> get _suggestions => [
    tr('Best German voice (Kokoro vs Piper)'),
    tr('Suggest voices for English, French & Spanish'),
    tr('Fastest low-CPU voice for Kindle books'),
    tr('Set up English → German translation'),
  ];

  NarratorAiHelper? get _activeHelper => resolveNarratorAiHelper(
    appHelper: widget.settings.helper,
    sharedHelper: widget.sharedHelperId,
    helpers: widget.helpers,
  );

  void _fillSuggestion(String text) {
    _promptController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() {});
    _focusNode.requestFocus();
  }

  Future<void> _submit() async {
    final prompt = _promptController.text.trim();
    final helper = _activeHelper;
    if (prompt.isEmpty || helper == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _lastQuestion = prompt;
    });
    try {
      final answer = await widget.runner.ask(
        helperId: helper.id,
        helperName: helper.name,
        userPrompt: prompt,
        languageCode: activeLanguage,
        state: widget.narratorState,
      );
      if (!mounted) return;
      setState(() {
        _answer = answer;
        _busy = false;
      });
    } on NarratorAiError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _busy = false;
      });
    }
  }

  void _cancel() {
    widget.runner.cancel();
    setState(() => _busy = false);
  }

  void _clear() {
    _promptController.clear();
    setState(() {
      _answer = null;
      _error = null;
      _lastQuestion = '';
    });
  }

  IconData _actionIcon(NarratorAiActionType type) => switch (type) {
    NarratorAiActionType.installKokoro => Icons.download_rounded,
    NarratorAiActionType.installPiper => Icons.download_rounded,
    NarratorAiActionType.selectVoice => Icons.record_voice_over_rounded,
    NarratorAiActionType.setLanguage => Icons.language_rounded,
    NarratorAiActionType.installTranslator => Icons.translate_rounded,
    NarratorAiActionType.testVoice => Icons.play_arrow_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final readyHelpers = readyNarratorHelpers(widget.helpers);
    final active = _activeHelper;
    final canAsk = active != null && !_busy && _promptController.text.trim().isNotEmpty;
    // Cost notice (closable) only for AI agents: model servers use no API tokens of an
    // online service. The destination and forwarding note below is always shown.
    final showTokenNotice =
        active != null &&
        active.address.isEmpty &&
        widget.settings.tokenHint &&
        !_tokenHintDismissed;
    // A helper chosen here or in Maprisma Settings that is not ready is never replaced.
    final chosenId = narratorChosenHelperId(
      appHelper: widget.settings.helper,
      sharedHelper: widget.sharedHelperId,
    );
    final chosenMissing =
        active == null && chosenId.isNotEmpty && !widget.loadingHelpers;
    final llamaNote = llamaNoModelsNote(widget.localServers);

    return PrefGroup(
      key: const ValueKey('narrator-ask-ai-group'),
      title: tr('Ask AI'),
      description: tr(
        'Ask your AI helper to recommend voice models or translation settings and apply them in one click',
      ),
      children: [
        if (_busy)
          const LinearProgressIndicator(
            key: ValueKey('narrator-ask-ai-loading'),
            minHeight: 3,
          ),
        Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Helper selector bar
              _HelperSelectorBar(
                helpers: readyHelpers,
                activeHelper: active,
                sharedHelperId: widget.sharedHelperId,
                selectedHelperId: widget.settings.helper,
                loading: widget.loadingHelpers,
                busy: _busy,
                onSelectHelper: widget.onSelectHelper,
                onRefresh: widget.onRefreshHelpers,
              ),

              if (llamaNote != null) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  llamaNote,
                  key: const ValueKey('narrator-ask-ai-llama-no-models'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],

              if (chosenMissing) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  trf(
                    '{0} is not available. Start it or choose another helper.',
                    [chosenId],
                  ),
                  key: const ValueKey('narrator-ask-ai-helper-missing'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],

              // Where the question goes, always visible (never closed with the cost notice):
              // the helper and, for a model server, its address, and that it may pass the
              // question on. No helper is promised to keep it on this PC.
              if (active != null) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  narratorDestinationNote(active),
                  key: const ValueKey('narrator-ask-ai-destination'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],

              // Subtle closable cost notice for AI agents
              if (showTokenNotice) ...[
                const SizedBox(height: AppSpace.sm),
                Container(
                  key: const ValueKey('narrator-ask-ai-token-hint'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.sm + 2,
                    vertical: AppSpace.xs + 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(radii.control),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Text(
                          trf(
                            'Uses your {0} account/tokens when you press Ask. llama-server and LM Studio use no API tokens of an online service.',
                            [active.name],
                          ),
                          key: const ValueKey('narrator-ask-ai-token-hint-text'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('narrator-ask-ai-hint-never'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: () {
                          setState(() => _tokenHintDismissed = true);
                          widget.onDismissTokenHintForever();
                        },
                        child: Text(tr("Don't show again")),
                      ),
                      IconButton(
                        key: const ValueKey('narrator-ask-ai-hint-close'),
                        tooltip: tr('Dismiss'),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 26,
                          minHeight: 26,
                        ),
                        icon: const Icon(Icons.close_rounded, size: 16),
                        onPressed: () =>
                            setState(() => _tokenHintDismissed = true),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: AppSpace.sm),

              // Quick suggestion chips (fill prompt only)
              Wrap(
                key: const ValueKey('narrator-ask-ai-suggestions'),
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _suggestions.length; i++)
                    ActionChip(
                      key: ValueKey('narrator-ask-suggestion-$i'),
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        Icons.auto_awesome_outlined,
                        size: 14,
                        color: scheme.primary,
                      ),
                      label: Text(
                        _suggestions[i],
                        style: theme.textTheme.bodySmall,
                      ),
                      onPressed: _busy
                          ? null
                          : () => _fillSuggestion(_suggestions[i]),
                    ),
                ],
              ),

              const SizedBox(height: AppSpace.sm),

              // Prompt input + Ask / Cancel / Clear
              TextField(
                key: const ValueKey('narrator-ask-ai-input'),
                controller: _promptController,
                focusNode: _focusNode,
                enabled: !_busy && active != null,
                minLines: 1,
                maxLines: 3,
                textInputAction: TextInputAction.send,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => unawaited(_submit()),
                decoration: InputDecoration(
                  hintText: tr(
                    'Ask for the best voice model, language setup, or CPU-friendly option…',
                  ),
                  prefixIcon: const Icon(Icons.auto_awesome_outlined, size: 18),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(radii.control),
                  ),
                  isDense: true,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_promptController.text.isNotEmpty ||
                      _answer != null ||
                      _error != null)
                    TextButton(
                      key: const ValueKey('narrator-ask-ai-clear'),
                      onPressed: _busy ? null : _clear,
                      child: Text(tr('Clear')),
                    ),
                  if (_busy)
                    OutlinedButton(
                      key: const ValueKey('narrator-ask-ai-cancel'),
                      onPressed: _cancel,
                      child: Text(tr('Cancel')),
                    ),
                  FilledButton.icon(
                    key: const ValueKey('narrator-ask-ai-submit'),
                    onPressed: canAsk ? () => unawaited(_submit()) : null,
                    icon: _busy
                        ? SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: scheme.onPrimary,
                            ),
                          )
                        : const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: Text(_busy ? tr('Asking AI…') : tr('Ask')),
                  ),
                ],
              ),

              // Error message
              if (_error != null) ...[
                const SizedBox(height: AppSpace.sm),
                Container(
                  key: const ValueKey('narrator-ask-ai-error'),
                  padding: const EdgeInsets.all(AppSpace.sm + 2),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(radii.control),
                    border: Border.all(
                      color: scheme.error.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: scheme.error,
                      ),
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Text(
                          _error!,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // Answer + 1-click validated action buttons
              if (_answer case final answer?) ...[
                const SizedBox(height: AppSpace.sm),
                Container(
                  key: const ValueKey('narrator-ask-ai-answer'),
                  padding: const EdgeInsets.all(AppSpace.md),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(radii.control),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            size: 15,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              answer.helperName.isNotEmpty
                                  ? answer.helperName
                                  : tr('Ask AI'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: tr('Copy answer'),
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            icon: const Icon(Icons.copy_rounded, size: 15),
                            onPressed: () {
                              unawaited(
                                Clipboard.setData(
                                  ClipboardData(text: answer.text),
                                ),
                              );
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      tr('Answer copied to clipboard'),
                                    ),
                                  ),
                                );
                            },
                          ),
                        ],
                      ),
                      if (_lastQuestion.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          _lastQuestion,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                      if (answer.text.isNotEmpty) ...[
                        const SizedBox(height: AppSpace.sm),
                        SelectableText(
                          answer.text,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                      if (answer.actions.isNotEmpty) ...[
                        const SizedBox(height: AppSpace.sm + 2),
                        Wrap(
                          key: const ValueKey('narrator-ask-ai-actions'),
                          spacing: AppSpace.sm,
                          runSpacing: AppSpace.xs + 2,
                          children: [
                            for (var i = 0; i < answer.actions.length; i++)
                              FilledButton.tonalIcon(
                                key: ValueKey('narrator-ask-action-$i'),
                                onPressed: () =>
                                    widget.onRunAction(answer.actions[i]),
                                icon: Icon(
                                  _actionIcon(answer.actions[i].type),
                                  size: 16,
                                ),
                                label: Text(answer.actions[i].label),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _HelperSelectorBar extends StatelessWidget {
  const _HelperSelectorBar({
    required this.helpers,
    required this.activeHelper,
    required this.sharedHelperId,
    required this.selectedHelperId,
    required this.loading,
    required this.busy,
    required this.onSelectHelper,
    required this.onRefresh,
  });

  final List<NarratorAiHelper> helpers;
  final NarratorAiHelper? activeHelper;
  final String sharedHelperId;
  final String selectedHelperId;
  final bool loading;
  final bool busy;
  final ValueChanged<String> onSelectHelper;
  final VoidCallback onRefresh;

  // A model server's address is part of its name in the list.
  static String _helperLabel(NarratorAiHelper h) =>
      h.address.isEmpty ? h.name : trf('{0} ({1})', [h.name, h.address]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final colors = stateColors(context);

    final ready = activeHelper != null;
    final normalizedSelected = normalizeAiHelperSetting(selectedHelperId);
    final autoResolved = resolveNarratorAiHelper(
      sharedHelper: sharedHelperId,
      helpers: helpers,
    );
    final autoLabel = autoResolved != null
        ? trf('Automatic ({0})', [_helperLabel(autoResolved)])
        : tr('Automatic');

    // The bool marks a model server (an address): its own icon, no claim about where
    // the question ends up.
    final choices = <(String, String, bool)>[
      ('', autoLabel, autoResolved?.address.isNotEmpty ?? false),
      for (final h in helpers) (h.id, _helperLabel(h), h.address.isNotEmpty),
    ];
    if (normalizedSelected.isNotEmpty &&
        !choices.any((c) => c.$1 == normalizedSelected)) {
      choices.add((normalizedSelected, normalizedSelected, false));
    }

    return Container(
      key: const ValueKey('narrator-ask-ai-helper-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(radii.control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: ready ? colors.ok : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 8),
          if (loading && helpers.isEmpty)
            Expanded(
              child: Text(
                tr('Checking AI helpers…'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          else if (helpers.isEmpty)
            Expanded(
              child: Text(
                tr('No AI helper ready'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          else
            Expanded(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const ValueKey('narrator-ask-ai-helper-selector'),
                  value: normalizedSelected,
                  isDense: true,
                  isExpanded: true,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                  items: [
                    for (final (id, label, isServer) in choices)
                      DropdownMenuItem<String>(
                        value: id,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isServer
                                  ? Icons.dns_outlined
                                  : Icons.auto_awesome_outlined,
                              size: 15,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                  onChanged: busy
                      ? null
                      : (v) {
                          if (v != null) onSelectHelper(v);
                        },
                ),
              ),
            ),
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('narrator-ask-ai-refresh'),
            tooltip: tr('Refresh AI helpers'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: loading || busy ? null : onRefresh,
            icon: loading
                ? const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  )
                : Icon(
                    Icons.refresh_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
          ),
        ],
      ),
    );
  }
}

/// `llama.cpp is running — no models in <folder> yet.` for the first running llama.cpp
/// server in [servers] whose models (models.ini presets) cannot be loaded; `null` when
/// there is none. Such a server gives no helper and Automatic skips it.
String? llamaNoModelsNote(Iterable<DetectedLocalLlmServer> servers) {
  for (final s in servers) {
    if (!s.noLoadableModels) continue;
    final folder = s.modelsFolder;
    return trf('llama.cpp is running — no models in {0} yet.', [
      folder == null || folder.isEmpty ? tr('its model folder') : folder,
    ]);
  }
  return null;
}

/// Where a question to [h] goes and that it may go further: shown before every Ask.
String narratorDestinationNote(NarratorAiHelper h) {
  final where = h.address.isEmpty
      ? trf('Your question goes to {0}.', [h.name])
      : trf('Your question goes to {0} at {1}.', [h.name, h.address]);
  final further = trf(
    '{0} may pass your question on to other services (for example a cloud model); Maprisma Narrator cannot check this.',
    [h.name],
  );
  return '$where $further';
}
