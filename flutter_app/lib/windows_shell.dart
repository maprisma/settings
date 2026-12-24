import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'windows_apps.dart';
import 'windows_catalog.dart';

const shellChannel = MethodChannel('maprisma/settings/shell');

enum LinkState { absent, owned, conflict, failed }

class AppShortcuts {
  const AppShortcuts(this.title, this.target);
  factory AppShortcuts.managed(ManagedApps store, String repo) {
    final name = windowsApps[repo]!;
    return AppShortcuts(
      repo == 'maprisma' ? name : 'Maprisma $name',
      store.executable(repo).absolute.path,
    );
  }
  final String title, target;
  static const locations = ['start', 'desktop'];

  Future<LinkState> change(String location, String action) async {
    try {
      final index = await shellChannel.invokeMethod<int>(action, {
        'title': title,
        'target': target,
        'location': location,
      });
      if (index != null && index >= 0 && index < LinkState.values.length) {
        return LinkState.values[index];
      }
    } on Exception {
      /* The app remains usable when the shell is unavailable. */
    }
    return LinkState.failed;
  }

  Future<bool> removeOwned() async {
    var ok = true;
    for (final location in locations) {
      final result = await change(location, 'remove');
      if (result == LinkState.failed || result == LinkState.owned) ok = false;
    }
    return ok;
  }
}

class ShortcutDialog extends StatefulWidget {
  const ShortcutDialog({super.key, required this.links, required this.t});
  final AppShortcuts links;
  final String Function(String, String) t;
  @override
  State<ShortcutDialog> createState() => _ShortcutDialogState();
}

class _ShortcutDialogState extends State<ShortcutDialog> {
  final states = <String, LinkState>{};
  bool working = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    for (final location in AppShortcuts.locations) {
      states[location] = await widget.links.change(location, 'status');
    }
    if (mounted) setState(() => working = false);
  }

  Future<void> toggle(String location, bool enabled) async {
    setState(() => working = true);
    final result = await widget.links.change(
      location,
      enabled ? 'create' : 'remove',
    );
    if (!mounted) return;
    setState(() {
      states[location] = result;
      working = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    return PopScope(
      canPop: !working,
      child: AlertDialog(
        title: Text(widget.links.title),
        scrollable: true,
        content: SizedBox(
          width: 390,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t(
                  'Shortcuts for this Windows account',
                  'Verknüpfungen für dieses Windows-Konto',
                ),
              ),
              for (final location in AppShortcuts.locations)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    location == 'start'
                        ? t('Start menu', 'Startmenü')
                        : 'Desktop',
                  ),
                  subtitle: switch (states[location]) {
                    LinkState.conflict => Text(
                      t(
                        'A different shortcut already uses this name.',
                        'Der Name ist bereits vergeben.',
                      ),
                    ),
                    LinkState.failed => Text(
                      t('Check folder permissions.', 'Ordnerrechte prüfen.'),
                    ),
                    _ => null,
                  },
                  value: states[location] == LinkState.owned,
                  onChanged: working || states[location] == LinkState.conflict
                      ? null
                      : (v) => toggle(location, v),
                ),
              if (working) const LinearProgressIndicator(),
              SelectableText(
                widget.links.target,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: working ? null : () => Navigator.pop(context),
            child: Text(t('Done', 'Fertig')),
          ),
        ],
      ),
    );
  }
}

typedef BatchResult = ({
  List<String> updated,
  List<String> failed,
  List<String> skipped,
});

/// Re-check the approved list before each download. Never install a missing
/// app or include a release that appeared after confirmation.
Future<BatchResult> updateBatch(
  ManagedApps store,
  List<WinRelease> approved,
  void Function(WinRelease, double) progress, {
  required bool Function() active,
}) async {
  final updated = <String>[], failed = <String>[], skipped = <String>[];
  for (final release in approved) {
    if (!active()) break;
    final repo = release.uri.pathSegments[1];
    final current = store.installed(repo);
    if (current == null || store.paused(repo) || !newer(release.tag, current)) {
      skipped.add(release.name);
      continue;
    }
    try {
      progress(release, 0);
      await store.install(repo, release, (v) => progress(release, v));
      updated.add(release.name);
    } on Object {
      failed.add(release.name);
    }
  }
  return (updated: updated, failed: failed, skipped: skipped);
}

/// Poll only while Settings is running. This path never installs an update.
class UpdateNotices {
  UpdateNotices(this.store, this.fetch, this.show, this.accept);
  final ManagedApps store;
  final Future<Catalog> Function() fetch;
  final Future<bool> Function(List<String>) show;
  final bool Function(Catalog) accept;
  Timer? _timer;
  bool _reading = false;
  bool _disposed = false;
  String _last = '';
  File get flag => File('${store.root.path}/.update-notices');
  late bool _enabled = flag.existsSync();
  bool get enabled => _enabled;

  void schedule() {
    _timer?.cancel();
    if (enabled) {
      _timer = Timer.periodic(
        const Duration(hours: 1),
        (_) => unawaited(check()),
      );
    }
  }

  void enable(bool value) {
    if (value) {
      flag.createSync(recursive: true);
    } else if (enabled) {
      flag.deleteSync();
    }
    _enabled = value;
    schedule();
    if (!value) {
      _last = '';
      unawaited(clear());
    }
  }

  Future<void> clear() async {
    _last = '';
    try {
      await shellChannel.invokeMethod<void>('clear');
    } on Exception {
      /* No tray icon. */
    }
  }

  Future<void> check([Catalog? initial]) async {
    if (_disposed || _reading || !enabled) return;
    _reading = true;
    try {
      if (!windowsApps.keys.any((repo) => store.installed(repo) != null)) {
        _last = '';
        await clear();
        return;
      }
      final data = initial ?? await fetch();
      if (_disposed || !enabled || !accept(data)) return;
      final updates = store.updates(data).toList();
      if (updates.isEmpty) {
        if (data.failed == 0) {
          _last = '';
          await clear();
        }
        return;
      }
      final key = updates.map((r) => '${r.name}@${r.tag}').join('|');
      if (key != _last && await show(updates.map((r) => r.name).toList())) {
        _last = key;
      }
    } on Exception {
      /* A failed background check is retried next hour. */
    } finally {
      _reading = false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}
