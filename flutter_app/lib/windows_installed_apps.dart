import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'windows_app_keys.dart';
import 'windows_hardware.dart' show Labels;

const inventoryScript = r'''
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$apps=@(Get-StartApps | ForEach-Object { [pscustomobject]@{name=$_.Name; id=$_.AppID; publisher=''; version=''} })
$launch=@{}
foreach($app in $apps){ if(!$launch.ContainsKey($app.name)){$launch[$app.name]=$app} }
$registered=@{}
foreach($root in 'HKLM:\SOFTWARE','HKLM:\SOFTWARE\WOW6432Node','HKCU:\SOFTWARE','HKCU:\SOFTWARE\WOW6432Node'){
  foreach($entry in (Get-ItemProperty "$root\Microsoft\Windows\CurrentVersion\Uninstall\*" -ErrorAction SilentlyContinue)){
    if(!$entry.DisplayName -or $entry.SystemComponent -eq 1 -or $entry.ParentKeyName){continue}
    $name=[string]$entry.DisplayName
    if($launch.ContainsKey($name)){
      $launch[$name].publisher=[string]$entry.Publisher
      $launch[$name].version=[string]$entry.DisplayVersion
    }else{
      $key=$name+'|'+[string]$entry.Publisher+'|'+[string]$entry.DisplayVersion
      $registered[$key]=[pscustomobject]@{name=$name;id='';publisher=[string]$entry.Publisher;version=[string]$entry.DisplayVersion}
    }
  }
}
ConvertTo-Json -InputObject @(($apps+@($registered.Values)) | Sort-Object name,id) -Compress
''';

Future<List<Map>> installedWindowsApps() async {
  final system = Platform.environment['SystemRoot'];
  if (system == null)
    throw const ProcessException('Windows', [], 'SystemRoot unavailable');
  final result = await Process.run(
    p.join(system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
    [
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-Command',
      inventoryScript,
    ],
    stdoutEncoding: utf8,
  );
  if (result.exitCode != 0)
    throw const FileSystemException('Cannot read installed apps');
  return (jsonDecode(result.stdout as String) as List).cast<Map>();
}

class InstalledWindowsAppsPage extends StatefulWidget {
  const InstalledWindowsAppsPage({
    super.key,
    required this.t,
    this.load = installedWindowsApps,
  });
  final Labels t;
  final Future<List<Map>> Function() load;
  @override
  State<InstalledWindowsAppsPage> createState() => _InstalledWindowsAppsState();
}

class _InstalledWindowsAppsState extends State<InstalledWindowsAppsPage> {
  late Future<List<Map>> apps = widget.load();
  String query = '';
  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: InputDecoration(
                    labelText: t(
                      'Search installed apps',
                      'Installierte Apps suchen',
                    ),
                    prefixIcon: const Icon(Icons.search),
                  ),
                  onChanged: (v) =>
                      setState(() => query = v.trim().toLowerCase()),
                ),
              ),
              IconButton(
                tooltip: t('Refresh', 'Aktualisieren'),
                icon: const Icon(Icons.refresh),
                onPressed: () => setState(() => apps = widget.load()),
              ),
            ],
          ),
          Expanded(
            child: FutureBuilder<List<Map>>(
              future: apps,
              builder: (context, snapshot) {
                if (snapshot.hasError)
                  return Center(
                    child: Text(
                      t(
                        'Could not read installed applications.',
                        'Installierte Apps konnten nicht gelesen werden.',
                      ),
                    ),
                  );
                if (!snapshot.hasData)
                  return const Center(child: CircularProgressIndicator());
                final shown = snapshot.data!
                    .where(
                      (app) => ('${app['name']} ${app['publisher']}')
                          .toLowerCase()
                          .contains(query),
                    )
                    .toList();
                if (shown.isEmpty)
                  return Center(
                    child: Text(
                      t(
                        'No installed apps found',
                        'Keine installierten Apps gefunden',
                      ),
                    ),
                  );
                return ListView.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, index) {
                    final app = shown[index];
                    return ListTile(
                      leading: const Icon(Icons.apps),
                      title: Text(app['name'] as String),
                      subtitle: Text(
                        [app['publisher'], app['version']]
                            .whereType<String>()
                            .where((s) => s.isNotEmpty)
                            .join(' · '),
                      ),
                      trailing: PopupMenuButton<String>(
                        onSelected: (action) => handle(app, action),
                        itemBuilder: (_) => [
                          if ((app['id'] as String).isNotEmpty)
                            PopupMenuItem(
                              value: 'open',
                              child: Text(t('Open', 'Öffnen')),
                            ),
                          if ((app['id'] as String).isNotEmpty)
                            PopupMenuItem(
                              value: 'keys',
                              child: Text(
                                t('Keyboard shortcuts', 'Tastenkombinationen'),
                              ),
                            ),
                          PopupMenuItem(
                            value: 'details',
                            child: Text(t('Details', 'Details')),
                          ),
                          PopupMenuItem(
                            value: 'manage',
                            child: Text(
                              t('Manage in Windows', 'In Windows verwalten'),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> handle(Map app, String action) async {
    final t = widget.t;
    if (action == 'keys') {
      await showWindowsAppKeys(
        context,
        t,
        app['name'] as String,
        appId: app['id'] as String,
      );
      return;
    }
    if (action == 'details') {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(app['name'] as String),
          content: SelectableText(
            [
              app['publisher'],
              app['version'],
              app['id'],
            ].whereType<String>().where((s) => s.isNotEmpty).join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(t('Close', 'Schließen')),
            ),
          ],
        ),
      );
      return;
    }
    try {
      final system = Platform.environment['SystemRoot'];
      if (system == null)
        throw const ProcessException('Windows', [], 'SystemRoot unavailable');
      await Process.start(p.join(system, 'explorer.exe'), [
        action == 'manage'
            ? 'ms-settings:appsfeatures'
            : 'shell:AppsFolder\\${app['id']}',
      ], mode: ProcessStartMode.detached);
    } on ProcessException {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not open this application.',
                'Diese Anwendung konnte nicht gestartet werden.',
              ),
            ),
          ),
        );
    }
  }
}
