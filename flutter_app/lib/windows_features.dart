import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'windows_apps.dart';
import 'windows_catalog.dart';
import 'windows_hardware.dart' show Labels;

part 'desktop_widgets.part.dart';

enum WinGroup {
  ai,
  office,
  media,
  desktop,
  other;

  String title(Labels t) => switch (this) {
    ai => t('AI & Agents', 'KI & Agenten'),
    office => t('Office & Productivity', 'Büro & Produktivität'),
    media => t('Media & Audio', 'Medien & Audio'),
    desktop => t('Desktop & System', 'Desktop & System'),
    other => t('Other', 'Sonstige'),
  };
}

WinGroup groupFor(String repo) => switch (repo) {
  'maprisma' || 'ai-monitor' || 'llm-monitor' => WinGroup.ai,
  'mail' => WinGroup.office,
  'radio' || 'chords' => WinGroup.media,
  'bluetooth-monitor' ||
  'hue-lights' ||
  'presets' ||
  'wlan-monitor' => WinGroup.desktop,
  _ => WinGroup.other,
};
List<WinRelease> groupUpdates(WinGroup group, Iterable<WinRelease> releases) =>
    [
      for (final r in releases)
        if (r.uri.pathSegments.length >= 2 &&
            groupFor(r.uri.pathSegments[1]) == group)
          r,
    ];

const desktopChannel = MethodChannel('maprisma/settings/desktop');
Future<bool> applyDesktop(String name, [Object? value]) async {
  try {
    return await desktopChannel.invokeMethod<bool>(name, value) ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

const modifiers = {3: 'Ctrl + Alt', 6: 'Ctrl + Shift', 7: 'Ctrl + Alt + Shift'};
String chordLabel(int chord) =>
    '${modifiers[chord >> 8]} + ${String.fromCharCode(chord & 255)}';
bool validChord(int chord) =>
    modifiers.containsKey(chord >> 8) &&
    (chord & 255) >= 65 &&
    (chord & 255) <= 90;

class AppKeys {
  final saved = <String, int>{};
  final conflicts = <String>{};
  final repos = windowsApps.keys.toList();
  bool ready = false;
  bool disposed = false;
  late File file;
  String label(String repo, Labels t) => saved[repo] == null
      ? t('Set hotkey', 'Tastenkürzel')
      : '${chordLabel(saved[repo]!)}${conflicts.contains(repo) ? t(" (in use)", " (belegt)") : ""}';
  Future<bool> bind(String repo, int key) =>
      applyDesktop('bind', [repos.indexOf(repo) + 1, key]);
  Future<void> restore(ManagedApps store, ValueChanged<String> launch) async {
    file = File(p.join(store.root.path, 'hotkeys.json'));
    desktopChannel.setMethodCallHandler((call) async {
      if (call.method == 'launch' && call.arguments is int) {
        final id = call.arguments as int;
        if (!disposed && id > 0 && id <= repos.length) launch(repos[id - 1]);
      }
    });
    try {
      final data = jsonDecode(file.readAsStringSync());
      if (data is Map) {
        for (final repo in repos) {
          final chord = data[repo];
          if (disposed) return;
          if (chord is int &&
              validChord(chord) &&
              store.installed(repo) != null) {
            saved[repo] = chord;
            if (!await bind(repo, chord)) conflicts.add(repo);
          }
        }
      }
    } on FileSystemException {
      /* New profile. */
    } on FormatException {
      /* Ignore malformed settings. */
    }
    ready = true;
  }

  void dispose() {
    disposed = true;
    if (fileInitialized) {
      desktopChannel.setMethodCallHandler(null);
      for (final repo in saved.keys) {
        unawaited(bind(repo, 0));
      }
    }
  }

  bool get fileInitialized => ready || saved.isNotEmpty;
  void persist() {
    file.parent.createSync(recursive: true);
    final tmp = File('${file.path}.tmp');
    tmp.writeAsStringSync(jsonEncode(saved), flush: true);
    tmp.renameSync(file.path);
  }

  bool reserved(String repo, int chord) =>
      saved.entries.any((entry) => entry.key != repo && entry.value == chord);

  Future<bool> remove(String repo) async {
    if (saved.remove(repo) == null) return true;
    conflicts.remove(repo);
    final released = await bind(repo, 0);
    try {
      persist();
      return released;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> edit(BuildContext context, String repo, Labels t) async {
    final old = saved[repo];
    int mods = old == null ? 3 : old >> 8;
    int? key = old == null ? null : old & 255;
    final result = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          scrollable: true,
          title: Text(windowsApps[repo]!),
          content: SizedBox(
            width: 510,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t(
                    'Launch from any app while Settings is running.',
                    'Start aus jeder App, solange Einstellungen läuft.',
                  ),
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final m in modifiers.entries)
                      ChoiceChip(
                        label: Text(m.value),
                        selected: mods == m.key,
                        onSelected: (_) => refresh(() => mods = m.key),
                      ),
                  ],
                ),
                for (final row in [
                  t('QWERTYUIOP', 'QWERTZUIOP'),
                  'ASDFGHJKL',
                  t('ZXCVBNM', 'YXCVBNM'),
                ])
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 3,
                    children: [
                      for (final letter in row.codeUnits)
                        ChoiceChip(
                          showCheckmark: false,
                          label: Text(String.fromCharCode(letter)),
                          selected: key == letter,
                          onSelected: (_) => refresh(() => key = letter),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          actions: [
            if (old != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 0),
                child: Text(t('Remove', 'Entfernen')),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('Cancel', 'Abbrechen')),
            ),
            FilledButton(
              onPressed: key == null
                  ? null
                  : () => Navigator.pop(ctx, (mods << 8) | key!),
              child: Text(t('Save', 'Speichern')),
            ),
          ],
        ),
      ),
    );
    if (result == null || disposed) return;
    String? error;
    if (reserved(repo, result) || !await bind(repo, result)) {
      error = t(
        'Hotkey unavailable. Choose another combination.',
        'Tastenkürzel nicht verfügbar. Andere Kombination wählen.',
      );
    } else {
      if (result == 0) {
        saved.remove(repo);
      } else {
        saved[repo] = result;
      }
      conflicts.remove(repo);
      try {
        persist();
      } on FileSystemException {
        error = t(
          'Change applies to this session only.',
          'Änderung gilt nur für diese Sitzung.',
        );
      }
    }
    if (error != null && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
  }
}

double? batteryHealth(num full, num design) =>
    full > 0 && design > 0 && full < 0xffffffff && design < 0xffffffff
    ? 100 * full / design
    : null;
Future<Map> powerInfo([String? plan]) async {
  final root = Platform.environment['SystemRoot'];
  if (!Platform.isWindows || root == null) return {};
  final process = await Process.start(
    p.join(root, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
    [
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-Command',
      r'''
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$plans=@(Get-CimInstance -Namespace root/cimv2/power -ClassName Win32_PowerPlan -OperationTimeoutSec 3 -ErrorAction SilentlyContinue)
if($env:MAPRISMA_PLAN){
  $selected=@($plans | Where-Object InstanceID -eq $env:MAPRISMA_PLAN)
  if($selected.Count -ne 1){exit 1}
  $id=[guid]($selected[0].InstanceID.Split('\')[-1])
  & "$env:SystemRoot\System32\powercfg.exe" /setactive $id.ToString() | Out-Null
  if($LASTEXITCODE -ne 0){exit 1}
  $plans=@(Get-CimInstance -Namespace root/cimv2/power -ClassName Win32_PowerPlan -OperationTimeoutSec 3)
}
$static=@(Get-CimInstance -Namespace root/wmi -ClassName BatteryStaticData -OperationTimeoutSec 3 -ErrorAction SilentlyContinue)
$batteries=@(foreach($b in (Get-CimInstance -Namespace root/wmi -ClassName BatteryFullChargedCapacity -OperationTimeoutSec 3 -ErrorAction SilentlyContinue)){
  $match=$static | Where-Object InstanceName -eq $b.InstanceName
  if($match){@{design=$match.DesignedCapacity;full=$b.FullChargedCapacity}}
})
@{plans=@($plans | Select-Object InstanceID,ElementName,IsActive);batteries=$batteries}|ConvertTo-Json -Depth 4 -Compress
''',
    ],
    environment: {'MAPRISMA_PLAN': plan ?? ''},
  );
  unawaited(process.stderr.drain<void>());
  final output = process.stdout.transform(utf8.decoder).join();
  final code = await process.exitCode.timeout(
    const Duration(seconds: 15),
    onTimeout: () {
      process.kill();
      return -1;
    },
  );
  final raw = await output;
  if (code != 0) throw const ProcessException('powercfg', []);
  return jsonDecode(raw) as Map;
}
