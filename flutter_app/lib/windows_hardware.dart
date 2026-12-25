import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

typedef Labels = String Function(String, String);

/// Only a single matching active WMI panel can be adjusted. External displays
/// without the Windows brightness provider keep the native settings shortcut.
Future<int?> panelBrightness([int? value]) async {
  final system = Platform.environment['SystemRoot'];
  if (!Platform.isWindows || system == null) return null;
  try {
    final process = await Process.start(
      p.join(system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
      [
        '-WindowStyle',
        'Hidden',
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'''
 $ErrorActionPreference='Stop'
 $panels=@(Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorBrightness -OperationTimeoutSec 3 | Where-Object Active)
 if($panels.Count -ne 1){exit 1}
 $panel=$panels[0]
 $methods=@(Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorBrightnessMethods -OperationTimeoutSec 3 | Where-Object { $_.InstanceName -eq $panel.InstanceName -and $_.Active })
 if($methods.Count -ne 1){exit 1}
 if($env:MAPRISMA_PANEL_LEVEL -ne 'read'){
   $level=[byte]$env:MAPRISMA_PANEL_LEVEL
   if($level -lt 1 -or $level -gt 100){exit 1}
   $answer=Invoke-CimMethod -InputObject $methods[0] -MethodName WmiSetBrightness -Arguments @{Timeout=[uint32]0;Brightness=$level} -OperationTimeoutSec 3
   if($answer.ReturnValue -ne 0){exit 1}
   Write-Output $level
 }else{Write-Output $panel.CurrentBrightness}
 ''',
      ],
      environment: {'MAPRISMA_PANEL_LEVEL': value?.toString() ?? 'read'},
    );
    final output = process.stdout.transform(utf8.decoder).join();
    unawaited(process.stderr.drain<void>());
    final code = await process.exitCode.timeout(
      const Duration(seconds: 12),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    if (code != 0) return null;
    return int.tryParse((await output).trim());
  } on ProcessException {
    return null;
  } on FormatException {
    return null;
  }
}

class HardwareCard extends StatefulWidget {
  const HardwareCard({
    super.key,
    required this.page,
    required this.t,
    required this.open,
    this.brightness = panelBrightness,
  });
  final String page;
  final Labels t;
  final Future<void> Function(Uri) open;
  final Future<int?> Function([int?]) brightness;
  @override
  State<HardwareCard> createState() => _HardwareCardState();
}

class _HardwareCardState extends State<HardwareCard>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('maprisma/settings/system');
  List<Map> devices = [];
  Map status = {};
  final selected = <bool, String>{};
  bool busy = false;
  bool failed = false;
  double? brightness;
  double? lastBrightness;
  bool checking = false;
  final levels = <String, double>{};
  String t(String en, String de) => widget.t(en, de);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
    if (widget.page == 'devices') checkPanel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !busy) {
      refresh();
      if (widget.page == 'devices') checkPanel();
    }
  }

  Future<void> checkPanel([int? value]) async {
    if (checking) return;
    setState(() => checking = true);
    int? level;
    try {
      level = await widget.brightness(value);
    } on Exception {
      level = null;
    }
    if (!mounted) return;
    setState(() {
      brightness = level?.clamp(1, 100).toDouble() ?? lastBrightness;
      if (level != null) lastBrightness = brightness;
      checking = false;
    });
    if (level == null && value != null)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t('Brightness unavailable.', 'Helligkeit nicht verfügbar.'),
          ),
        ),
      );
  }

  Future<void> refresh([Map? edit]) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      if (widget.page == 'devices') {
        final list = await channel.invokeListMethod<dynamic>('devices', edit);
        devices = list?.whereType<Map>().toList() ?? [];
      } else {
        status = await channel.invokeMapMethod(widget.page) ?? {};
      }
      failed = false;
    } on Exception {
      failed = true;
      if (edit != null && mounted) {
        devices = [];
        try {
          final list = await channel.invokeListMethod<dynamic>('devices');
          devices = list?.whereType<Map>().toList() ?? [];
        } on Exception {
          /* The refresh button stays available. */
        }
      }
    } finally {
      if (mounted)
        setState(() {
          busy = false;
          levels.clear();
        });
    }
  }

  Widget endpoint(bool input) {
    final list = devices.where((d) => d['input'] == input).toList();
    if (list.isEmpty) return const SizedBox.shrink();
    final row =
        list.where((d) => d['id'] == selected[input]).firstOrNull ?? list.first;
    final id = row['id'] as String;
    final muted = row['muted'] == true;
    final level = (levels[id] ?? row['volume'] as double).clamp(0.0, 1.0);
    final title = input ? t('Microphone', 'Mikrofon') : t('Output', 'Ausgabe');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge),
        DropdownButton<String>(
          value: id,
          isExpanded: true,
          onChanged: busy
              ? null
              : (v) {
                  if (v != null) setState(() => selected[input] = v);
                },
          items: [
            for (final d in list)
              DropdownMenuItem(
                value: d['id'] as String,
                child: Text(
                  d['name'] as String,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
        Row(
          children: [
            IconButton(
              tooltip: muted
                  ? t('Unmute', 'Ton an')
                  : t('Mute', 'Stummschalten'),
              icon: Icon(
                input
                    ? (muted ? Icons.mic_off : Icons.mic)
                    : (muted ? Icons.volume_off : Icons.volume_up),
              ),
              onPressed: busy
                  ? null
                  : () => refresh({'id': id, 'mute': !muted}),
            ),
            Expanded(
              child: Slider(
                value: level,
                onChanged: busy ? null : (v) => setState(() => levels[id] = v),
                onChangeEnd: busy
                    ? null
                    : (v) => refresh({'id': id, 'volume': v}),
              ),
            ),
            Text('${(level * 100).round()}%'),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final devicesPage = widget.page == 'devices';
    final wifi = status['wifi'];
    final plugged = status['plugged'];
    final percent = status['battery'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(switch (widget.page) {
                    'devices' => t('Device controls', 'Gerätesteuerung'),
                    'radios' => t('Wireless status', 'Funkverbindungen'),
                    _ => t('Power status', 'Stromversorgung'),
                  }, style: Theme.of(context).textTheme.titleMedium),
                ),
                IconButton(
                  tooltip: t('Refresh', 'Aktualisieren'),
                  icon: const Icon(Icons.refresh),
                  onPressed: busy
                      ? null
                      : () {
                          refresh();
                          if (devicesPage) checkPanel();
                        },
                ),
              ],
            ),
            if (busy) const LinearProgressIndicator(),
            if (failed)
              Text(
                t(
                  'Could not access the device. Refresh or use Windows Settings.',
                  'Gerät nicht verfügbar. Aktualisieren oder Windows-Einstellungen öffnen.',
                ),
              ),
            if (devicesPage) ...[
              if (brightness != null)
                Row(
                  children: [
                    const Icon(Icons.brightness_6_outlined),
                    Expanded(
                      child: Slider(
                        min: 1,
                        max: 100,
                        value: brightness!,
                        semanticFormatterCallback: (v) => '${v.round()}%',
                        onChanged: checking
                            ? null
                            : (v) => setState(() => brightness = v),
                        onChangeEnd: checking
                            ? null
                            : (v) => checkPanel(v.round()),
                      ),
                    ),
                    Text('${brightness!.round()}%'),
                  ],
                ),
              if (devices.isNotEmpty) ...[
                Text(
                  t(
                    'Select a device to adjust its level. Windows defaults stay the same.',
                    'Gerät für die Lautstärke auswählen. Windows-Standardgeräte bleiben unverändert.',
                  ),
                ),
                const SizedBox(height: 12),
                endpoint(false),
                endpoint(true),
              ],
              TextButton.icon(
                icon: const Icon(Icons.open_in_new, size: 16),
                onPressed: () => widget.open(Uri.parse('ms-settings:sound')),
                label: Text(
                  t('Change default devices', 'Standardgeräte ändern'),
                ),
              ),
            ] else if (!busy && !failed && widget.page == 'radios') ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.wifi),
                title: Text(t('Wi-Fi', 'WLAN')),
                subtitle: Text(
                  wifi == null
                      ? t('Status unavailable', 'Status nicht verfügbar')
                      : wifi == true
                      ? t('Connected', 'Verbunden')
                      : t('Disconnected', 'Nicht verbunden'),
                ),
                onTap: () => widget.open(Uri.parse('ms-settings:network-wifi')),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.bluetooth),
                title: const Text('Bluetooth'),
                subtitle: Text(
                  status['bluetooth'] == null
                      ? t('Status unavailable', 'Status nicht verfügbar')
                      : status['bluetooth'] == true
                      ? t('Radio detected', 'Adapter erkannt')
                      : t('No radio detected', 'Kein Adapter erkannt'),
                ),
                onTap: () => widget.open(Uri.parse('ms-settings:bluetooth')),
              ),
            ] else if (!busy && !failed) ...[
              Text(
                plugged == null
                    ? t('Status unavailable', 'Status nicht verfügbar')
                    : plugged == true
                    ? t('Connected to power', 'Netzbetrieb')
                    : t('On battery', 'Akkubetrieb'),
              ),
              if (percent is int) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: percent / 100),
                Text(
                  [
                    '$percent%',
                    if (status['charging'] == true)
                      t('Charging', 'Wird geladen'),
                    if (status['saver'] == true)
                      t('Energy saver', 'Energiesparmodus'),
                  ].join(' · '),
                ),
              ],
              TextButton(
                onPressed: () =>
                    widget.open(Uri.parse('ms-settings:powersleep')),
                child: Text(t('Power mode', 'Energiemodus')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
