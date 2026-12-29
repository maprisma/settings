import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'windows_apps.dart';
import 'windows_hardware.dart' show Labels;
import 'windows_portable.dart';

class WindowsPresetsPage extends StatefulWidget {
  const WindowsPresetsPage({
    super.key,
    required this.t,
    required this.manager,
    required this.onGet,
    this.configFile,
  });

  final Labels t;
  final ManagedApps? manager;
  final VoidCallback onGet;
  final File? configFile;

  @override
  State<WindowsPresetsPage> createState() => _WindowsPresetsPageState();
}

class _WindowsPresetsPageState extends State<WindowsPresetsPage>
    with WidgetsBindingObserver {
  late var snapshot = _readConfig();
  late var executable = _findExecutable();
  bool opening = false;
  String preview = 'side-by-side';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  void refresh() => setState(() {
    snapshot = _readConfig();
    executable = _findExecutable();
  });

  Future<Map<String, dynamic>?> _readConfig() async {
    final local = Platform.environment['LOCALAPPDATA'];
    final file =
        widget.configFile ??
        (local == null
            ? null
            : File(p.join(local, 'Maprisma', 'Presets', 'config.json')));
    if (file == null || !await file.exists()) return null;
    if (await file.length() > 512 * 1024) throw const FormatException();
    final data = jsonDecode(await file.readAsString());
    if (data is! Map<String, dynamic> || data['presets'] is! List) {
      throw const FormatException();
    }
    return data;
  }

  Future<String?> _findExecutable() async {
    final manager = widget.manager;
    if (manager?.installed('presets') != null) {
      return manager!.executable('presets').path;
    }
    final local = Platform.environment['LOCALAPPDATA'];
    for (final root in [
      if (local != null) p.join(local, 'Programs'),
      Platform.environment['ProgramFiles'],
    ]) {
      if (root == null) continue;
      final file = File(
        p.join(root, 'Maprisma Presets', executables['presets']!),
      );
      if (await file.exists()) return file.path;
    }
    if (manager != null) {
      for (final app in await PortableLinks(manager.root).read()) {
        if (app.repo == 'presets' && !app.missing) return app.path;
      }
    }
    return null;
  }

  Future<void> openPresets(String path) async {
    setState(() => opening = true);
    try {
      await Process.start(
        path,
        const [],
        workingDirectory: p.dirname(path),
        mode: ProcessStartMode.detached,
      );
    } on ProcessException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.t(
                'Could not open Presets. Check its installation in Maprisma apps.',
                'Presets konnte nicht geöffnet werden. Prüfe die Installation unter Maprisma-Apps.',
              ),
            ),
          ),
        );
        refresh();
      }
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  String layoutName(Object? layout) {
    final t = widget.t;
    return switch (layout) {
      'one-window' => t('One window', 'Ein Fenster'),
      'side-by-side' => t('Side by side', 'Nebeneinander'),
      'stacked' => t('Stacked', 'Übereinander'),
      'master-left' => t('Main window on the left', 'Hauptfenster links'),
      'master-right' => t('Main window on the right', 'Hauptfenster rechts'),
      'columns' => t('Columns', 'Spalten'),
      'grid' => t('Grid', 'Raster'),
      'floating' => t('Floating', 'Schwebend'),
      'native' => t('Native', 'Windows-Standard'),
      _ => t('Default layout', 'Standardlayout'),
    };
  }

  Widget layoutPreview() {
    final colors = Theme.of(context).colorScheme;
    Widget pane(int number) => Expanded(
      child: Container(
        alignment: Alignment.center,
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: number == 1
              ? colors.primaryContainer
              : colors.secondaryContainer,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          '$number',
          style: TextStyle(
            color: number == 1
                ? colors.onPrimaryContainer
                : colors.onSecondaryContainer,
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.t('Preview layouts', 'Layouts ansehen'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final layout in [
              'side-by-side',
              'stacked',
              'master-left',
              'grid',
            ])
              ChoiceChip(
                label: Text(layoutName(layout)),
                selected: preview == layout,
                onSelected: (_) => setState(() => preview = layout),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SizedBox(
            height: 140,
            child: switch (preview) {
              'stacked' => Column(children: [pane(1), pane(2)]),
              'master-left' => Row(
                children: [
                  pane(1),
                  Expanded(child: Column(children: [pane(2), pane(3)])),
                ],
              ),
              'grid' => Column(
                children: [
                  Expanded(child: Row(children: [pane(1), pane(2)])),
                  Expanded(child: Row(children: [pane(3), pane(4)])),
                ],
              ),
              _ => Row(children: [pane(1), pane(2)]),
            },
          ),
        ),
      ],
    );
  }

  Widget presetCard(Map card, Map config) {
    final t = widget.t;
    final id = card['id'];
    final name = card['name'];
    final cap = card['cap'] ?? config['default_cap'] ?? 2;
    final defaults = config['default_layouts'];
    final layout =
        card['layout'] ?? (defaults is Map ? defaults['$cap'] : null);
    final appMode = card['mode'] == 'app-preset';
    final app = card['app_preset'];
    final windows = app is Map && app['windows'] is List
        ? app['windows'] as List
        : const [];
    final monitor = card['target_monitor'];
    return Card(
      child: ExpansionTile(
        leading: Icon(appMode ? Icons.apps : Icons.grid_view),
        title: Text(
          name is String && name.trim().isNotEmpty ? name : 'Preset $id',
        ),
        subtitle: Text(
          appMode
              ? t(
                  'App preset · ${windows.length} saved windows',
                  'App-Vorlage · ${windows.length} gespeicherte Fenster',
                )
              : layoutName(layout),
        ),
        trailing: id == config['active_preset_id']
            ? Tooltip(
                message: t('Active preset', 'Aktive Vorlage'),
                child: const Icon(Icons.check_circle_outline),
              )
            : null,
        children: [
          ListTile(
            title: Text(t('Monitor', 'Monitor')),
            subtitle: Text(
              monitor is String && monitor.isNotEmpty
                  ? monitor
                  : t('Primary monitor', 'Hauptmonitor'),
            ),
          ),
          if (!appMode)
            ListTile(
              title: Text(t('Window limit', 'Fensterlimit')),
              subtitle: Text('$cap'),
            ),
          if (appMode) ...[
            for (final window in windows.whereType<Map>())
              if (window['display_name'] is String)
                ListTile(
                  leading: const Icon(Icons.web_asset),
                  title: Text(window['display_name'] as String),
                ),
            ListTile(
              title: Text(
                t('Restore at sign-in', 'Bei Anmeldung wiederherstellen'),
              ),
              subtitle: Text(
                app is Map && app['autostart'] == true
                    ? t('Enabled', 'Aktiviert')
                    : t('Off', 'Aus'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          t('Workspace presets', 'Arbeitsbereich-Vorlagen'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(
          t(
            'Open Presets to arrange windows on this desktop, save an app layout, or set it to restore at sign-in.',
            'Öffne Presets, um Fenster auf diesem Desktop anzuordnen, ein App-Layout zu speichern oder es bei der Anmeldung wiederherzustellen.',
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FutureBuilder<String?>(
              future: executable,
              builder: (context, result) {
                final path = result.data;
                return FilledButton.icon(
                  icon: Icon(path == null ? Icons.apps : Icons.open_in_new),
                  label: Text(
                    path == null
                        ? t('Find in Maprisma apps', 'In Maprisma-Apps suchen')
                        : t('Open Presets', 'Presets öffnen'),
                  ),
                  onPressed:
                      opening ||
                          result.connectionState == ConnectionState.waiting
                      ? null
                      : path == null
                      ? widget.onGet
                      : () => openPresets(path),
                );
              },
            ),
            OutlinedButton.icon(
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
              label: Text(t('Refresh', 'Aktualisieren')),
            ),
          ],
        ),
        const SizedBox(height: 16),
        layoutPreview(),
        const SizedBox(height: 16),
        Text(
          t('Saved presets', 'Gespeicherte Vorlagen'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        FutureBuilder<Map<String, dynamic>?>(
          future: snapshot,
          builder: (context, result) {
            if (result.connectionState == ConnectionState.waiting) {
              return const LinearProgressIndicator();
            }
            if (result.hasError) {
              return Text(
                t(
                  'Could not read the Presets configuration.',
                  'Die Presets-Konfiguration konnte nicht gelesen werden.',
                ),
              );
            }
            final config = result.data;
            final cards = (config?['presets'] as List?)?.whereType<Map>();
            if (config == null || cards == null || cards.isEmpty) {
              return Text(
                t(
                  'Your preset cards appear here after you save a layout in Presets.',
                  'Deine Vorlagen erscheinen hier, sobald du ein Layout in Presets speicherst.',
                ),
              );
            }
            return Column(
              children: [for (final card in cards) presetCard(card, config)],
            );
          },
        ),
      ],
    );
  }
}
