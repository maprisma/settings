import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'windows_hardware.dart' show Labels;

const _script = r'''
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$root=Join-Path ([Environment]::GetFolderPath('Programs')) 'Maprisma Settings shortcuts'
$prefix=$env:MAPRISMA_SHORTCUT_PREFIX
if($prefix -notmatch '^[a-f0-9]{32}$'){throw 'Invalid identifier'}
$target=$env:MAPRISMA_SHORTCUT_TARGET
$argsText=$env:MAPRISMA_SHORTCUT_ARGS
if($env:MAPRISMA_SHORTCUT_OP -eq 'list' -and !(Test-Path -LiteralPath $root)){Write-Output '[]';exit}
[IO.Directory]::CreateDirectory($root) | Out-Null
if(([IO.File]::GetAttributes($root) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'Invalid shortcut directory'}
$shell=New-Object -ComObject WScript.Shell
function CanonicalKey([string]$raw){
  if(!$raw){return ''}
  $parts=$raw.ToUpperInvariant().Split('+')
  $keys=@('CTRL','ALT','SHIFT' | Where-Object {$parts -contains $_})
  return (@($keys)+@($parts[-1])) -join '+'
}
$owned=@{}
foreach($file in [IO.Directory]::GetFiles($root,"$prefix-*.lnk")){
  if(([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) -ne 0){continue}
  $link=$shell.CreateShortcut($file)
  if($link.TargetPath -eq $target -and $link.Arguments -ceq $argsText){
    $owned[[IO.Path]::GetFileNameWithoutExtension($file)]=$link
  }
}
if($env:MAPRISMA_SHORTCUT_OP -eq 'list'){
  ConvertTo-Json -Compress -InputObject @(foreach($pair in $owned.GetEnumerator()){[pscustomobject]@{id=$pair.Key;key=(CanonicalKey $pair.Value.Hotkey)}})
  exit
}
$id=$env:MAPRISMA_SHORTCUT_ID
if($id){
  if(!$owned.ContainsKey($id)){throw 'Shortcut changed'}
  $link=$owned[$id]
  if($env:MAPRISMA_SHORTCUT_OP -eq 'remove'){[IO.File]::Delete($link.FullName);exit}
}else{
  $id=$prefix+'-'+[guid]::NewGuid().ToString('N')
  $link=$shell.CreateShortcut((Join-Path $root "$id.lnk"))
}
$key=$env:MAPRISMA_SHORTCUT_KEY
if($key -notmatch '^(CTRL\+ALT|CTRL\+SHIFT|ALT\+SHIFT)\+[A-Z]$'){throw 'Invalid keyboard shortcut'}
foreach($other in [IO.Directory]::GetFiles($root,'*.lnk')){
  if($other -ne $link.FullName -and (CanonicalKey ($shell.CreateShortcut($other).Hotkey)) -eq $key){throw 'Shortcut already assigned'}
}
$link.TargetPath=$target
$link.Arguments=$argsText
$link.Description=$env:MAPRISMA_SHORTCUT_NAME
$link.Hotkey=$key
$link.Save()
''';

Future<void> showWindowsAppKeys(
  BuildContext context,
  Labels t,
  String name, {
  String? appId,
  String? executable,
}) async {
  final system = Platform.environment['SystemRoot'];
  if (system == null || (appId == null) == (executable == null)) return;
  if (appId != null &&
      (appId.contains('"') || RegExp(r'[\x00-\x1f]').hasMatch(appId)))
    return;
  final target = executable ?? p.join(system, 'explorer.exe');
  final args = appId == null ? '' : '"shell:AppsFolder\\$appId"';
  final prefix = sha256
      .convert(utf8.encode('${target.toLowerCase()}\x00$args'))
      .toString()
      .substring(0, 32);
  Future<List<Map>> run(String op, {String id = '', String key = ''}) async {
    final result = await Process.run(
      p.join(system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
      [
        '-WindowStyle',
        'Hidden',
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        _script,
      ],
      stdoutEncoding: utf8,
      environment: {
        'MAPRISMA_SHORTCUT_NAME': name,
        'MAPRISMA_SHORTCUT_TARGET': target,
        'MAPRISMA_SHORTCUT_ARGS': args,
        'MAPRISMA_SHORTCUT_PREFIX': prefix,
        'MAPRISMA_SHORTCUT_OP': op,
        'MAPRISMA_SHORTCUT_ID': id,
        'MAPRISMA_SHORTCUT_KEY': key,
      },
    );
    if (result.exitCode != 0) throw StateError('Shortcut operation failed');
    return op == 'list'
        ? (jsonDecode(result.stdout as String) as List).cast<Map>()
        : [];
  }

  var items = run('list');
  String? editing;
  var mods = 'CTRL+ALT', letter = 'A', busy = false, error = '';
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        Future<void> change(String op, {String id = ''}) async {
          update(() {
            busy = true;
            error = '';
          });
          try {
            await run(op, id: id, key: '$mods+$letter');
            if (context.mounted)
              update(() {
                items = run('list');
                editing = null;
              });
          } catch (_) {
            if (context.mounted)
              update(
                () => error = t(
                  'Could not update the shortcut. Check whether the keys are already assigned.',
                  'Die Tastenkombination konnte nicht gespeichert werden. Prüfe, ob sie bereits vergeben ist.',
                ),
              );
          } finally {
            if (context.mounted) update(() => busy = false);
          }
        }

        return AlertDialog(
          title: Text(name),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FutureBuilder<List<Map>>(
                    future: items,
                    builder: (context, state) {
                      if (state.hasError)
                        return Text(
                          t(
                            'Could not load keyboard shortcuts.',
                            'Tastenkombinationen konnten nicht geladen werden.',
                          ),
                        );
                      if (!state.hasData)
                        return const LinearProgressIndicator();
                      return Column(
                        children: [
                          for (final entry in state.data!)
                            ListTile(
                              title: Text(entry['key'] as String),
                              onTap: busy
                                  ? null
                                  : () => update(() {
                                      editing = entry['id'] as String;
                                      final parts = (entry['key'] as String)
                                          .toUpperCase()
                                          .split('+');
                                      final candidate = parts.removeLast();
                                      final modifiers = parts.join('+');
                                      letter =
                                          RegExp(r'^[A-Z]$').hasMatch(candidate)
                                          ? candidate
                                          : 'A';
                                      mods =
                                          [
                                            'CTRL+ALT',
                                            'CTRL+SHIFT',
                                            'ALT+SHIFT',
                                          ].contains(modifiers)
                                          ? modifiers
                                          : 'CTRL+ALT';
                                    }),
                              trailing: IconButton(
                                tooltip: t(
                                  'Remove shortcut',
                                  'Tastenkombination entfernen',
                                ),
                                icon: const Icon(Icons.delete_outline),
                                onPressed: busy
                                    ? null
                                    : () => change(
                                        'remove',
                                        id: entry['id'] as String,
                                      ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  Row(
                    children: [
                      DropdownButton<String>(
                        value: mods,
                        items: [
                          for (final v in [
                            'CTRL+ALT',
                            'CTRL+SHIFT',
                            'ALT+SHIFT',
                          ])
                            DropdownMenuItem(value: v, child: Text(v)),
                        ],
                        onChanged: busy ? null : (v) => update(() => mods = v!),
                      ),
                      const SizedBox(width: 12),
                      DropdownButton<String>(
                        value: letter,
                        items: [
                          for (var i = 65; i <= 90; i++)
                            DropdownMenuItem(
                              value: String.fromCharCode(i),
                              child: Text(String.fromCharCode(i)),
                            ),
                        ],
                        onChanged: busy
                            ? null
                            : (v) => update(() => letter = v!),
                      ),
                    ],
                  ),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => change('save', id: editing ?? ''),
                    child: Text(
                      editing == null
                          ? t('Add shortcut', 'Tastenkombination hinzufügen')
                          : t('Save shortcut', 'Tastenkombination speichern'),
                    ),
                  ),
                  if (error.isNotEmpty) Text(error),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(t('Close', 'Schließen')),
            ),
          ],
        );
      },
    ),
  );
}
