import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show helperDestination, tr, trf;

import 'ai_dialog.dart';
import 'ask_ai_rules.dart';
import 'core_call.dart';
import 'desktop_page.dart';
import 'package:maprisma_ui/settings.dart';

/// AI: the helper every Maprisma app uses (Launcher, Theme, Playground, Notifier's Check with AI,
/// Mail, Price Watch and the Manager's AI updates), saved in `~/.config/maprisma-ai/settings.json` (`ai.helpers`,
/// `ai.set_helper`), whether that helper may search the web (`web_search`, `ai.set_web_search`),
/// and Let AI do the updates (`settings.set ai_updates`).
class AiPage extends StatefulWidget {
  const AiPage({super.key, required this.core, this.onAiChanged});
  final CoreCall core;

  /// The Apps page's AI button follows Let AI do the updates.
  final VoidCallback? onAiChanged;
  @override
  State<AiPage> createState() => AiPageState();
}

class AiPageState extends State<AiPage> with RoutePage {
  @override
  CoreCall get core => widget.core;
  @override
  String get getRoute => 'ai.helpers';

  /// The helpers that can answer here (installed and signed in), in Automatic's order as the core
  /// lists them (llama-server / LM Studio, then Ollama, AI agents last).
  static List<Map> ready(Map d) => [for (final h in (d['helpers'] as List?) ?? const []) if ((h as Map)['signed_in'] == true) h];

  /// The ready model-server models (llama.cpp, LM Studio, Ollama: those with an `address`), in
  /// Automatic's order. A kind of helper, not a promise: any of them may pass a question on.
  static List<Map> serverReady(Map d) => [for (final h in ready(d)) if (h['address'] is String) h];

  /// Running model servers that have no model they can load (`servers_without_models`): llama.cpp
  /// lists its presets also without a model file. Shown as not ready, never as helpers.
  static List<Map> serversWithoutModels(Map d) => [
    for (final s in (d['servers_without_models'] as List?) ?? const [])
      if (s is Map && s['text'] is String) s,
  ];

  /// The choices: Automatic (naming the one it picks), then every ready helper, and a chosen
  /// helper that isn't ready as "… (not available)" (it is not replaced by another one).
  static List<(String, String)> choices(Map d) {
    final list = ready(d);
    final missing = d['missing'];
    return [
      ('auto', list.isEmpty ? tr('Automatic') : trf('Automatic ({0})', [AiDialogState.helperName(list.first)])),
      for (final h in list) ('${h['id']}', AiDialogState.helperName(h)),
      if (missing is String && !list.any((h) => h['id'] == missing)) (missing, trf('{0} (not available)', [missing])),
    ];
  }

  /// The shared choice: a ready helper, a chosen one that isn't ready (shown as not available),
  /// else Automatic.
  static String shown(Map d) {
    final helper = d['helper'];
    if (helper is String && helper == d['missing']) return helper;
    return ready(d).any((h) => h['id'] == helper) ? helper as String : 'auto';
  }

  /// Why web search can't be used with the helper in use now; null when it can (or when no
  /// helper is ready: the Helper card says so).
  static String? webSearchNote(Map d) {
    final chosen = d['chosen'];
    if (d['web_search_supported'] == true || chosen == null) return null;
    final h = ((d['helpers'] as List?) ?? const []).cast<Map>().where((h) => h['id'] == chosen).firstOrNull;
    return trf('Works with Claude Code; {0} can\'t search the web here', [h == null ? '$chosen' : '${h['name']}']);
  }

  Future<void> _set(String key, Object value) async {
    final ok = await act(switch (key) {
      'helper' => 'ai.set_helper',
      'web_search' => 'ai.set_web_search',
      _ => 'settings.set',
    }, switch (key) {
      'helper' => {'helper': value},
      'web_search' => {'on': value},
      _ => {'key': key, 'value': value},
    });
    if (ok && key == 'ai_updates') widget.onAiChanged?.call();
  }

  static String _short(String path) {
    final home = RegExp(r'^/home/[^/]+').firstMatch(path)?.group(0);
    return home == null ? path : '~${path.substring(home.length)}';
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (d == null) return SettingsPage(title: tr('AI'), actions: reloadActions(), children: loadingOrError(context));
    final list = ready(d);
    final serverList = serverReady(d);
    final noModels = serversWithoutModels(d);
    final helper = d['helper'];
    final scheme = Theme.of(context).colorScheme;
    final String? note;
    if (list.isEmpty) {
      note = tr('No AI helper is installed and signed in');
    } else if (d['missing'] is String) {
      note = trf('{0} is not ready: the apps don\'t use another helper in its place. Start it or choose another one.', [d['missing']]);
    } else {
      note = d['file'] is String ? trf('Saved in {0}', [_short(d['file'] as String)]) : null;
    }
    return SettingsPage(
      title: tr('AI'),
      actions: reloadActions(),
      children: [
        SettingsSection(
          title: tr('Helper'),
          note: note,
          children: [
            _HelperChoiceRow(
              key: const ValueKey('ai-page-helper'),
              title: tr('AI helper for all Maprisma apps'),
              description: tr('Launcher, Theme, Playground, Notifier (Check with AI), Mail, Price Watch and the AI updates of Maprisma Settings use it. Automatic picks the first ready helper that can do the job: llama.cpp or LM Studio, then Ollama, then an AI agent.'),
              value: shown(d),
              choices: choices(d),
              onChanged: working || list.isEmpty ? null : (v) => _set('helper', v),
            ),
            _InfoNote(
              key: const ValueKey('ai-helper-forwarding'),
              title: tr('Where the questions go'),
              text: tr('Each app names the helper, and for a model server its address, before it sends a question. Any helper may pass a question on to other services (for example a cloud model); Maprisma cannot check this, so no helper is promised to keep it on this computer. Apps send private data such as mail only to a helper you approved for it.'),
            ),
          ],
        ),
        SettingsSection(
          key: const ValueKey('ai-model-servers'),
          title: tr('Model servers'),
          note: serverList.isEmpty
              ? null
              : tr('llama-server and LM Studio use no API tokens of an online service. Click a model to use it across all Maprisma apps.'),
          children: [
            for (final s in noModels)
              SettingsItem(
                key: ValueKey('ai-server-no-models-${s['server']}'),
                leading: Icon(Icons.memory_outlined, color: scheme.onSurfaceVariant),
                title: '${s['text']}',
                description: tr('Put a GGUF model into that folder (Maprisma or AI Agents Map can download one), then refresh.'),
              ),
            if (serverList.isEmpty && noModels.isEmpty)
              SettingsItem(
                key: const ValueKey('ai-servers-none'),
                leading: Icon(Icons.memory_outlined, color: scheme.onSurfaceVariant),
                title: tr('No model server running'),
                description: tr('llama-server (127.0.0.1:8080), LM Studio (127.0.0.1:1234) and Ollama (127.0.0.1:11434) are found automatically while they run.'),
              )
            else if (serverList.isNotEmpty)
              Padding(
                padding: SettingsMetrics.rowPadding,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final h in serverList)
                      Tooltip(
                        message: helperDestination(h),
                        child: ChoiceChip(
                          key: ValueKey('ai-server-${h['id']}'),
                          avatar: const Icon(Icons.memory, size: 16),
                          label: Text('${h['name']}'),
                          selected: helper == h['id'],
                          onSelected: working ? null : (_) => _set('helper', h['id'] as String),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
        SettingsSection(
          title: tr('Web search'),
          note: webSearchNote(d),
          children: [
            SettingsToggle(
              key: const ValueKey('ai-web-search'),
              title: tr('Let the AI helper search the web'),
              description: tr('When an app can\'t find something, for example an app to install, the helper may search the web and read pages, nothing else. The app checks the results before it offers anything. Used by Maprisma Launcher\'s Ask AI; more apps later. Off until you turn it on.'),
              value: d['web_search'] == true,
              // can't be turned on with a helper that can't search the web; can always be turned off
              onChanged: working || (d['web_search_supported'] != true && d['web_search'] != true) ? null : (v) => _set('web_search', v),
            ),
            _InfoNote(
              key: const ValueKey('ai-web-privacy'),
              title: tr('Where the questions go'),
              text: tr('With web search on, the question and the helper\'s searches go to the helper\'s provider, and the pages it reads are fetched from the web. It gets no other tools: no commands, no files.'),
            ),
          ],
        ),
        SettingsSection(
          title: tr('AI updates'),
          children: [
            SettingsToggle(
              key: const ValueKey('ai-updates'),
              title: tr('Let AI do the updates'),
              description: tr('An installed, signed-in AI helper (Claude Code, Codex, pi, Hermes or a model server) decides what to update; Maprisma Settings checks each step and does it. Off until you turn it on; it runs only when you click the AI button.'),
              value: d['enabled'] == true,
              onChanged: working || (list.isEmpty && d['enabled'] != true) ? null : (v) => _set('ai_updates', v),
            ),
          ],
        ),
        AskAiRules(core: core),
      ],
    );
  }
}

/// Choice row whose dropdown is width-bounded (and stacks below on narrow cards), so long local
/// model names like `pi · gemma-4-26B-A4B-it-UD-Q4_K_M` never squeeze the title column.
class _HelperChoiceRow extends StatelessWidget {
  const _HelperChoiceRow({
    super.key,
    required this.title,
    required this.description,
    required this.value,
    required this.choices,
    required this.onChanged,
  });

  final String title;
  final String description;
  final String value;
  final List<(String, String)> choices;
  final ValueChanged<String>? onChanged;

  Widget _dropdown(BuildContext context) {
    final style = MaprismaStyleExtension.of(context);
    final scheme = Theme.of(context).colorScheme;
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: choices.any((c) => c.$1 == value) ? value : null,
        isDense: true,
        isExpanded: true,
        borderRadius: BorderRadius.circular(style.radius),
        dropdownColor: scheme.surfaceContainerHigh,
        selectedItemBuilder: (context) => [
          for (final (_, label) in choices)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
        ],
        items: [
          for (final (v, label) in choices)
            DropdownMenuItem<String>(
              value: v,
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: onChanged == null ? null : (v) => v == null ? null : onChanged!(v),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 520) {
          return Padding(
            padding: SettingsMetrics.rowPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title),
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 8),
                  child: Text(description, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ),
                _dropdown(context),
              ],
            ),
          );
        }
        final maxDrop = (constraints.maxWidth * 0.4).clamp(180.0, 260.0);
        return SettingsItem(
          title: title,
          description: description,
          trailing: SizedBox(width: maxDrop, child: _dropdown(context)),
        );
      },
    );
  }
}

/// An info level card (layout rules: info = accent mark before the heading and an accent left
/// edge), here for the privacy note.
class _InfoNote extends StatelessWidget {
  const _InfoNote({super.key, required this.title, required this.text});
  final String title, text;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.primary, width: 3))),
      child: SettingsItem(
        leading: Icon(Icons.info_outline, color: scheme.primary),
        title: title,
        description: text,
      ),
    );
  }
}
