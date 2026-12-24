import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'windows_catalog.dart';
import 'windows_apps.dart';

class WindowsDashboard extends StatefulWidget {
  const WindowsDashboard({
    super.key,
    required this.store,
    required this.t,
    required this.catalog,
    required this.showApps,
    required this.open,
  });
  final ManagedApps? store;
  final Future<Catalog>? catalog;
  final VoidCallback showApps;
  final String Function(String, String) t;
  final Future<void> Function(Uri) open;
  @override
  State<WindowsDashboard> createState() => _WindowsDashboardState();
}

class _WindowsDashboardState extends State<WindowsDashboard>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('maprisma/settings/system');
  Map<String, dynamic> info = {};
  double? dragging;
  bool saving = false;
  int revision = 0;
  String t(String en, String de) => widget.t(en, de);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !saving) {
      dragging = null;
      refresh();
    }
  }

  Future<void> refresh([String method = 'snapshot', Object? value]) async {
    if (saving) return;
    final id = ++revision;
    if (method != 'snapshot') setState(() => saving = true);
    try {
      final snapshot = await channel.invokeMapMethod<String, dynamic>(
        method,
        value,
      );
      if (mounted && revision == id) setState(() => info = snapshot ?? {});
    } on Exception {
      if (mounted && revision == id) {
        setState(() {
          info = Map.of(info)
            ..remove('volume')
            ..remove('muted');
          dragging = null;
        });
        if (method != 'snapshot') {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                t('Audio output unavailable.', 'Audioausgabe nicht verfügbar.'),
              ),
            ),
          );
        }
      }
    } finally {
      if (mounted && revision == id && saving) {
        setState(() {
          saving = false;
          dragging = null;
        });
      }
    }
  }

  String gb(int bytes) => (bytes / 1073741824).toStringAsFixed(1);
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final memory = info['memory'] as int?;
    final free = info['free'] as int?;
    final capacity = info['capacity'] as int?;
    final level = dragging ?? info['volume'] as double?;
    final muted = info['muted'] == true;
    final store = widget.store;
    final installed = store == null
        ? <String>[]
        : windowsApps.keys
              .where((repo) => store.installed(repo) != null)
              .toList();
    final pc = Card(
      color: colors.primaryContainer,
      child: InkWell(
        onTap: () => widget.open(Uri.parse('ms-settings:about')),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.computer_outlined),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      Platform.localHostname,
                      style: theme.textTheme.titleMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(Icons.open_in_new, size: 16),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                [
                  if (memory != null) '${gb(memory)} GiB RAM',
                  '${Platform.numberOfProcessors} ${t("logical CPUs", "logische CPUs")}',
                ].join('   ·   '),
              ),
              if (free != null && capacity != null && capacity > 0) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: (1 - free / capacity).clamp(0, 1),
                ),
                const SizedBox(height: 6),
                Text(
                  t(
                    'System drive · ${gb(free)} of ${gb(capacity)} GiB free',
                    'Systemlaufwerk · ${gb(free)} von ${gb(capacity)} GiB frei',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    final apps = Card(
      child: InkWell(
        onTap: widget.showApps,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.widgets_outlined),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t('Maprisma apps', 'Maprisma-Apps'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  const Icon(Icons.arrow_forward, size: 18),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                t(
                  '${installed.length} managed apps',
                  '${installed.length} verwaltete Apps',
                ),
              ),
              const SizedBox(height: 10),
              if (installed.isEmpty)
                Text(
                  t(
                    'Browse or link an existing app',
                    'Apps ansehen oder verknüpfen',
                  ),
                  style: TextStyle(color: colors.primary),
                )
              else
                FutureBuilder<Catalog>(
                  future: widget.catalog,
                  builder: (context, s) {
                    final releases = s.data?.releases;
                    if (s.connectionState == ConnectionState.waiting) {
                      return const LinearProgressIndicator();
                    }
                    if (s.data == null)
                      return Text(
                        t('Check for updates', 'Nach Updates suchen'),
                      );
                    int updates = 0, checked = 0;
                    for (final repo in installed) {
                      final release = releases
                          ?.where((r) => r.name == windowsApps[repo])
                          .firstOrNull;
                      if (release != null) {
                        checked++;
                        if (newer(release.tag, store!.installed(repo) ?? '')) {
                          updates++;
                        }
                      }
                    }
                    final partial =
                        checked < installed.length || (s.data?.failed ?? 1) > 0;
                    return Text(
                      [
                        if (updates == 1)
                          t('1 update available', '1 Update verfügbar')
                        else if (!partial || updates > 0)
                          t(
                            '$updates updates available',
                            '$updates Updates verfügbar',
                          ),
                        if (partial)
                          t('Incomplete check', 'Prüfung unvollständig'),
                      ].join(' · '),
                      style: TextStyle(color: colors.primary),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
    return Column(
      children: [
        LayoutBuilder(
          builder: (context, c) => c.maxWidth < 660
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [pc, apps],
                )
              : IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: pc),
                      Expanded(child: apps),
                    ],
                  ),
                ),
        ),
        Card(
          child: Row(
            children: [
              if (level != null) ...[
                IconButton(
                  tooltip: muted
                      ? t('Unmute', 'Ton an')
                      : t('Mute', 'Stummschalten'),
                  onPressed: saving ? null : () => refresh('mute', !muted),
                  icon: Icon(muted ? Icons.volume_off : Icons.volume_up),
                ),
                Expanded(
                  child: Slider(
                    value: level.clamp(0, 1),
                    label: '${(level * 100).round()}%',
                    onChanged: saving
                        ? null
                        : (v) => setState(() => dragging = v),
                    onChangeEnd: saving ? null : (v) => refresh('volume', v),
                  ),
                ),
                Text('${(level * 100).round()}%'),
              ] else
                Expanded(
                  child: TextButton.icon(
                    onPressed: () =>
                        widget.open(Uri.parse('ms-settings:sound')),
                    icon: const Icon(Icons.volume_up),
                    label: Text(t('Sound settings', 'Soundeinstellungen')),
                  ),
                ),
              IconButton(
                tooltip: t(
                  'Refresh system information',
                  'Systeminformationen aktualisieren',
                ),
                onPressed: saving ? null : () => refresh(),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
      ],
    );
  }
}
