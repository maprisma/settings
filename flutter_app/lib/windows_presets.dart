import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'desktop_layouts.dart';

import 'windows_apps.dart';
import 'windows_hardware.dart' show Labels;
import 'windows_portable.dart';
import 'windows_preset_store.dart';

class WindowsPresetsPage extends StatefulWidget {
  const WindowsPresetsPage({
    super.key,
    required this.t,
    required this.manager,
    required this.onGet,
    this.configFile,
    this.layouts,
  });

  final Labels t;
  final ManagedApps? manager;
  final VoidCallback onGet;
  final File? configFile;
  final DesktopLayouts? layouts;

  @override
  State<WindowsPresetsPage> createState() => _WindowsPresetsPageState();
}

class _WindowsPresetsPageState extends State<WindowsPresetsPage>
    with WidgetsBindingObserver {
  late var snapshot = _readConfig();
  late var executable = _findExecutable();
  bool opening = false;
  bool everywhere = false;
  bool applying = false;
  late final DesktopLayouts? layouts =
      widget.layouts ??
      (widget.configFile == null ? null : DesktopLayouts(store));

  void changed() {
    if (mounted) setState(() {});
  }

  String preview = 'side-by-side';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    layouts?.addListener(changed);
    if (widget.layouts == null) layouts?.start();
  }

  @override
  void dispose() {
    layouts?.removeListener(changed);
    if (widget.layouts == null) layouts?.dispose();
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

  WindowsPresetStore get store => widget.configFile == null
      ? WindowsPresetStore.local()
      : WindowsPresetStore(widget.configFile!);

  Future<Map<String, dynamic>?> _readConfig() {
    final result = Future.sync(() => store.read());
    // FutureBuilder subscribes during the next frame after a refresh.
    result.ignore();
    return result;
  }

  Future<void> editPreset({Map? previous}) async {
    final t = widget.t;
    try {
      final config = store.read();
      final cards = (config?['presets'] as List? ?? []).cast<Map>();
      final occupied = cards
          .where(
            (card) =>
                (card['name'] as String? ?? '').trim().isNotEmpty ||
                card['app_preset'] != null ||
                card['target_monitor'] != null ||
                card['split'] != null ||
                card['cap'] != null ||
                card['layout'] != null,
          )
          .map((card) => card['id'])
          .toSet();
      final available = [
        for (var i = 1; i <= 8; i++)
          if (!occupied.contains(i)) i,
      ];
      if (previous == null && available.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t(
                'All eight slots are in use. Edit an existing preset.',
                'Alle acht Plätze sind belegt. Bearbeite eine vorhandene Vorlage.',
              ),
            ),
          ),
        );
        return;
      }
      final id = previous?['id'] as int? ?? available.first;
      final original =
          previous ?? cards.where((card) => card['id'] == id).firstOrNull;
      var name = previous?['name'] as String? ?? '';
      var cap = previous?['cap'] as int? ?? config?['default_cap'] as int? ?? 2;
      if (!WindowsPresetStore.layouts.containsKey(cap)) cap = 2;
      var layout =
          previous?['layout'] as String? ??
          WindowsPresetStore.layouts[cap]!.first;
      if (!WindowsPresetStore.layouts[cap]!.contains(layout))
        layout = WindowsPresetStore.layouts[cap]!.first;
      final saved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text(
              previous == null
                  ? t('Create preset', 'Vorlage erstellen')
                  : t('Edit preset', 'Vorlage bearbeiten'),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: name,
                  autofocus: true,
                  maxLength: 80,
                  decoration: InputDecoration(labelText: t('Name', 'Name')),
                  onChanged: (value) => update(() => name = value),
                ),
                DropdownButtonFormField<int>(
                  initialValue: cap,
                  decoration: InputDecoration(
                    labelText: t('Window limit', 'Fensterlimit'),
                  ),
                  items: [
                    for (final value in WindowsPresetStore.layouts.keys)
                      DropdownMenuItem(value: value, child: Text('$value')),
                  ],
                  onChanged: (value) => update(() {
                    cap = value!;
                    layout = WindowsPresetStore.layouts[cap]!.first;
                  }),
                ),
                DropdownButtonFormField<String>(
                  key: ValueKey(cap),
                  initialValue: layout,
                  decoration: InputDecoration(labelText: t('Layout', 'Layout')),
                  items: [
                    for (final value in WindowsPresetStore.layouts[cap]!)
                      DropdownMenuItem(
                        value: value,
                        child: Text(layoutName(value)),
                      ),
                  ],
                  onChanged: (value) => update(() => layout = value!),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(t('Cancel', 'Abbrechen')),
              ),
              FilledButton(
                onPressed: name.trim().isEmpty
                    ? null
                    : () => Navigator.pop(context, true),
                child: Text(t('Save', 'Speichern')),
              ),
            ],
          ),
        ),
      );
      if (saved != true || !mounted) return;
      store.save(
        id: id,
        name: name,
        cap: cap,
        layout: layout,
        previous: original,
      );
      refresh();
    } on Object {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not save this preset. Refresh and try again.',
                'Vorlage konnte nicht gespeichert werden. Aktualisiere die Liste und versuche es erneut.',
              ),
            ),
          ),
        );
    }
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

  Future<void> applyLayout(Map card, Map config, String layout) async {
    final t = widget.t;
    if (applying || layouts == null) return;
    if (everywhere && layouts!.hasOverrides) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            t('Replace desktop layouts?', 'Desktop-Layouts ersetzen?'),
          ),
          content: Text(
            t(
              'All desktops will use this layout. Your saved presets will stay available.',
              'Alle Desktops verwenden dieses Layout. Gespeicherte Vorlagen bleiben erhalten.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(t('Cancel', 'Abbrechen')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(t('Apply to all', 'Auf alle anwenden')),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() => applying = true);
    try {
      final count = await layouts!.apply(card, config, everywhere: everywhere);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              layout == 'native' || layout == 'floating'
                  ? t(
                      'This layout leaves window positions unchanged.',
                      'Dieses Layout behält die Fensterpositionen bei.',
                    )
                  : t(
                      'Windows arranged: $count',
                      'Angeordnete Fenster: $count',
                    ),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not apply the layout on this monitor.',
                'Das Layout konnte auf diesem Monitor nicht angewendet werden.',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => applying = false);
    }
  }

  Widget presetCard(Map card, Map config) {
    final t = widget.t;
    final id = card['id'];
    final name = card['name'];
    final (cap, layout) = DesktopLayouts.layoutFor(card, config);
    final selected = layouts?.hasAssignments == true
        ? (everywhere ? layouts?.shared : layouts?.active)
        : config['active_preset_id'];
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
        trailing: id == selected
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
            TextButton.icon(
              onPressed: applying
                  ? null
                  : () => applyLayout(card, config, layout),
              icon: const Icon(Icons.grid_view),
              label: Text(t('Apply layout', 'Layout anwenden')),
            ),
          TextButton.icon(
            onPressed: () => editPreset(previous: card),
            icon: const Icon(Icons.edit),
            label: Text(t('Edit preset', 'Vorlage bearbeiten')),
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
            'Each desktop keeps its own apps. Settings reapplies the layout when you switch desktops.',
            'Jeder Desktop behält seine Apps. Beim Wechsel wendet Settings das Layout erneut an.',
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final all in [false, true])
              ChoiceChip(
                label: Text(
                  all
                      ? t('All desktops', 'Alle Desktops')
                      : t('This desktop', 'Dieser Desktop'),
                ),
                selected: everywhere == all,
                onSelected: applying
                    ? null
                    : (_) => setState(() => everywhere = all),
              ),
            if (layouts?.hasAssignments == true)
              TextButton(
                onPressed: applying
                    ? null
                    : () {
                        try {
                          layouts!.clear();
                        } on FileSystemException {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                t(
                                  'Could not clear layouts.',
                                  'Layouts konnten nicht zurückgesetzt werden.',
                                ),
                              ),
                            ),
                          );
                        }
                      },
                child: Text(
                  t('Clear all assignments', 'Alle Zuordnungen entfernen'),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: () => editPreset(),
              icon: const Icon(Icons.add),
              label: Text(t('Create preset', 'Vorlage erstellen')),
            ),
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
                  'No saved presets yet.',
                  'Noch keine gespeicherten Vorlagen.',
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
