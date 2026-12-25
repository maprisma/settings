import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'windows_apps.dart';
import 'windows_catalog.dart';
import 'windows_hardware.dart' show Labels;

const trayChannel = MethodChannel('maprisma/settings/tray');
typedef TrayOption = ({String label, String action});

List<TrayOption> favoriteOptions(Object? source) {
  final list = source is Map ? source['favorites'] : source;
  if (list is! List) return [];
  final options = <TrayOption>[];
  for (final entry in list.take(2000)) {
    if (entry is! Map) continue;
    final id = entry['uuid'] ?? entry['stationuuid'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9._:-]{1,247}$').hasMatch(id)) {
      continue;
    }
    final custom = entry['customName'] ?? entry['custom_name'];
    final name = custom is String && custom.trim().isNotEmpty
        ? custom
        : entry['name'];
    if (name is! String || name.trim().isEmpty) continue;
    final label = String.fromCharCodes(
      name.replaceAll(RegExp(r'[\x00-\x1f]'), ' ').trim().runes.take(80),
    );
    if (label.isNotEmpty) options.add((label: label, action: 'play-fav:$id'));
  }
  return options;
}

Future<List<TrayOption>> readFavorites() async {
  final env = Platform.environment;
  final xdg = env['XDG_CONFIG_HOME'] ?? '';
  final base = p.windows.isAbsolute(xdg) ? xdg : env['APPDATA'];
  if (base == null) return [];
  try {
    final file = File(p.join(base, 'maprisma-radio', 'favorites.json'));
    if (await file.length() > 16 * 1024 * 1024) return [];
    return favoriteOptions(jsonDecode(await file.readAsString()));
  } on FileSystemException {
    return [];
  } on FormatException {
    return [];
  }
}

List<String>? trayLaunchArgs(String repo, String action) {
  if (action == 'open') return [];
  if (repo != 'radio') return null;
  if (const {'full', 'small', 'widget'}.contains(action)) {
    return ['--view', action];
  }
  if (action == 'play' ||
      RegExp(r'^play-fav:[A-Za-z0-9._:-]{1,247}$').hasMatch(action)) {
    return ['--control', action];
  }
  return null;
}

class TrayHost {
  TrayHost(this.store, this.t, this.report, this.changed, this.busy);
  final ManagedApps store;
  final Labels t;
  final void Function(String) report;
  final void Function() changed;
  final bool Function() busy;
  final enabled = <String>{};
  final repos = windowsApps.keys.toList();
  bool disposed = false, handling = false;
  int id(String repo) => 100 + repos.indexOf(repo);
  File flag(String repo) => File(p.join(store.root.path, '.tray-$repo'));
  Future<void> start() async {
    trayChannel.setMethodCallHandler((call) async {
      final index = call.arguments;
      if (disposed ||
          handling ||
          index is! int ||
          index < 100 ||
          index >= 100 + repos.length) {
        return;
      }
      final repo = repos[index - 100];
      if (!enabled.contains(repo)) return;
      handling = true;
      try {
        final action = call.method == 'menu' ? await menu(repo) : 'open';
        if (action != null && !disposed) await act(repo, action);
      } on Exception {
        await warning(repo, t('Tray action failed.', 'Aktion fehlgeschlagen.'));
      } finally {
        handling = false;
      }
    });
    for (final repo in repos) {
      if (disposed) return;
      if (flag(repo).existsSync() && store.installed(repo) != null) {
        await set(repo, true);
      }
    }
  }

  Future<void> set(String repo, bool value) async {
    try {
      if (value) {
        if (store.installed(repo) == null) return;
        final added = await trayChannel.invokeMethod<bool>('add', [
          id(repo),
          store.executable(repo).absolute.path,
          windowsApps[repo],
          repo == 'radio',
        ]);
        if (added != true) throw const FileSystemException();
        enabled.add(repo);
        if (!flag(repo).existsSync()) flag(repo).createSync();
      } else {
        await trayChannel.invokeMethod<void>('remove', [id(repo)]);
        enabled.remove(repo);
        if (flag(repo).existsSync()) flag(repo).deleteSync();
      }
    } on Exception {
      report(
        t(
          'Could not apply or save the tray preference.',
          'Infobereich-Einstellung konnte nicht gespeichert werden.',
        ),
      );
    }
    if (!disposed) changed();
  }

  Future<void> hide() async {
    if (enabled.isNotEmpty) {
      await trayChannel.invokeMethod<void>('hide', [id(enabled.first)]);
    }
  }

  Future<void> warning(String repo, String message) async {
    if (enabled.contains(repo)) {
      await trayChannel.invokeMethod<String>('action', [id(repo), 'settings']);
    }
    report(message);
  }

  Future<String?> choose(String repo, List<TrayOption> options) async {
    final n = await trayChannel.invokeMethod<int>('menu', [
      id(repo),
      [for (final option in options) option.label],
    ]);
    return n == null || n < 0 || n >= options.length ? null : options[n].action;
  }

  Future<String?> menu(String repo) async {
    final choice = await choose(repo, [
      (
        label: t('Start / Open', 'Starten / Öffnen') + ' ' + windowsApps[repo]!,
        action: 'open',
      ),
      if (repo == 'radio') ...[
        (label: t('Full app', 'Vollansicht'), action: 'full'),
        (label: t('Small player', 'Kleiner Player'), action: 'small'),
        (label: t('Widget player', 'Widget-Player'), action: 'widget'),
        (label: '', action: ''),
        (label: t('Play favorite…', 'Favorit abspielen…'), action: 'favorites'),
        (label: t('Play / Resume', 'Wiedergabe / Fortsetzen'), action: 'play'),
        (label: 'Pause', action: 'pause'),
        (label: t('Stop playback', 'Wiedergabe stoppen'), action: 'stop'),
      ],
      (label: t('Stop app', 'App beenden'), action: 'close'),
      (label: '', action: ''),
      (label: t('Open Settings', 'Einstellungen öffnen'), action: 'settings'),
      (label: t('Remove tray icon', 'Symbol entfernen'), action: 'remove'),
    ]);
    if (choice != 'favorites') return choice;
    final favorites = await readFavorites();
    if (favorites.isEmpty) {
      await warning(
        repo,
        t(
          'Save a station in Audio Atlas first.',
          'Zuerst einen Sender in Audio Atlas speichern.',
        ),
      );
      return null;
    }
    return choose(repo, favorites);
  }

  Future<void> act(String repo, String action) async {
    if (action == 'remove') {
      await trayChannel.invokeMethod<String>('action', [id(repo), 'settings']);
      await set(repo, false);
      return;
    }
    if (action != 'settings' && (busy() || store.installed(repo) == null)) {
      await warning(
        repo,
        t(
          'App is unavailable or busy.',
          'App ist nicht verfügbar oder beschäftigt.',
        ),
      );
      return;
    }
    final result = await trayChannel.invokeMethod<String>('action', [
      id(repo),
      action,
    ]);
    if (result == 'ok') return;
    if (result == 'absent') {
      final args = trayLaunchArgs(repo, action);
      if (args == null) return;
      if (store.installed(repo) == null) return;
      await Process.start(
        store.executable(repo).path,
        args,
        workingDirectory: store.folder(repo).path,
        mode: ProcessStartMode.detached,
      );
      return;
    }
    await warning(
      repo,
      result == 'unsupported'
          ? t(
              'Update Audio Atlas for live tray controls.',
              'Audio Atlas für die Infobereich-Steuerung aktualisieren.',
            )
          : t('App did not respond.', 'App reagiert nicht.'),
    );
  }

  void dispose() {
    disposed = true;
    trayChannel.setMethodCallHandler(null);
  }
}
