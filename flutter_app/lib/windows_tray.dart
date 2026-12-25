import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'windows_apps.dart';
import 'windows_hardware.dart' show Labels;

class TrayHost {
  TrayHost(
    this.store,
    this.t,
    this.report,
    this.changed, {
    this.command = runWorker,
  });
  final ManagedApps store;
  final Labels t;
  final ValueChanged<String> report;
  final VoidCallback changed;
  final Future<int> Function(String, String) command;
  final enabled = <String>{};
  final startup = <String>{};
  final pending = <String>{};
  bool disposed = false;
  StreamSubscription<FileSystemEvent>? watcher;
  File flag(String repo) => File(p.join(store.root.path, '.tray-$repo'));

  static Future<int> runWorker(String repo, String action) async {
    final path = p.join(
      p.dirname(Platform.resolvedExecutable),
      'MaprismaTray.exe',
    );
    return (await Process.run(path, [repo, action])).exitCode;
  }

  void watchFlags() {
    if (Platform.isWindows && watcher == null && store.root.existsSync()) {
      watcher = store.root.watch(events: FileSystemEvent.delete).listen((
        event,
      ) {
        if (disposed) return;
        for (final repo in enabled.toList()) {
          if (event.path == flag(repo).path && !flag(repo).existsSync()) {
            enabled.remove(repo);
            startup.remove(repo);
            changed();
          }
        }
      }, onError: (Object _) {});
    }
  }

  Future<void> start() async {
    watchFlags();
    await Future.wait([
      for (final repo in executables.keys)
        if (flag(repo).existsSync() && store.installed(repo) != null)
          set(repo, true),
    ]);
  }

  Future<void> set(String repo, bool value) =>
      apply(repo, value ? 'start' : 'remove');
  Future<void> signIn(String repo, bool value) =>
      apply(repo, value ? 'enable' : 'disable');

  Future<void> apply(String repo, String action) async {
    if (disposed || !pending.add(repo)) return;
    changed();
    final file = flag(repo);
    final create = action == 'start' && !file.existsSync();
    try {
      if (action != 'remove' && store.installed(repo) == null) {
        throw StateError('Missing app');
      }
      if (create) file.createSync();
      watchFlags();
      final result = await command(repo, action);
      if (result != 0 && result != 1) throw StateError('Tray command failed');
      if (action == 'remove') {
        if (file.existsSync()) file.deleteSync();
        enabled.remove(repo);
      } else if (file.existsSync()) {
        enabled.add(repo);
      }
      if (result == 1 && enabled.contains(repo)) {
        startup.add(repo);
      } else {
        startup.remove(repo);
      }
    } catch (_) {
      if (create && file.existsSync()) file.deleteSync();
      if (!disposed) {
        report(
          t(
            'Could not change the tray or startup setting.',
            'Infobereich oder Autostart konnte nicht geändert werden.',
          ),
        );
      }
    } finally {
      pending.remove(repo);
      if (!disposed) changed();
    }
  }

  void dispose() {
    disposed = true;
    watcher?.cancel();
  }
}

class TrayStartup extends StatelessWidget {
  const TrayStartup({
    super.key,
    required this.host,
    required this.repo,
    required this.disabled,
  });
  final TrayHost host;
  final String repo;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final on = host.startup.contains(repo);
    final t = host.t;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          on
              ? t(
                  'This icon starts at sign-in, even when Settings is closed.',
                  'Das Symbol startet bei der Anmeldung, auch ohne geöffnete Einstellungen.',
                )
              : t(
                  'Want this icon after restarting Windows? Enable it at sign-in.',
                  'Symbol auch nach einem Neustart anzeigen? Autostart aktivieren.',
                ),
        ),
        OutlinedButton.icon(
          icon: Icon(
            on ? Icons.check_circle_outline : Icons.power_settings_new,
          ),
          label: Text(
            on
                ? t('Disable startup', 'Autostart deaktivieren')
                : t('Start at sign-in', 'Autostart aktivieren'),
          ),
          onPressed: disabled || host.pending.contains(repo)
              ? null
              : () => host.signIn(repo, !on),
        ),
      ],
    );
  }
}
