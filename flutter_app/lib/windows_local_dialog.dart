import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import 'windows_apps.dart';
import 'windows_catalog.dart';
import 'windows_portable.dart';

class LocalAppsDialog extends StatefulWidget {
  const LocalAppsDialog({
    super.key,
    required this.store,
    required this.t,
    required this.open,
    required this.catalog,
  });
  final ManagedApps store;
  final String Function(String, String) t;
  final Future<void> Function(Uri) open;
  final Future<Catalog>? catalog;
  @override
  State<LocalAppsDialog> createState() => _LocalAppsDialogState();
}

class _LocalAppsDialogState extends State<LocalAppsDialog> {
  late final links = PortableLinks(widget.store.root);
  late Future<List<PortableApp>> portable = links.read();
  late final discovered = discoverPortable(widget.store.root);
  bool working = false;
  String? error;
  String t(String en, String de) => widget.t(en, de);

  Future<void> run(Future<void> Function() task) async {
    if (working) return;
    setState(() {
      working = true;
      error = null;
    });
    try {
      await task();
      if (mounted) portable = links.read();
    } on FormatException {
      error = t(
        'Select a supported Maprisma Windows executable outside the managed folder.',
        'Eine unterstützte Maprisma-EXE außerhalb des verwalteten Ordners auswählen.',
      );
    } catch (_) {
      error = t(
        'Close the app and check folder access.',
        'App schließen und Ordnerzugriff prüfen.',
      );
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> choose() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Windows', extensions: ['exe']),
      ],
    );
    if (file != null) await links.add(file.path);
  }

  Future<void> restore(AppBackup backup) async {
    final store = widget.store;
    final current = store.installed(backup.repo);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${windowsApps[backup.repo]} ${backup.tag}'),
        content: Text(
          [
            t(
              'Close the app first. Automatic updates for this app will pause.',
              'App zuerst schließen. Automatische Updates für diese App werden pausiert.',
            ),
            if (current != null)
              t(
                'The current version $current will be backed up.',
                'Die aktuelle Version $current wird gesichert.',
              ),
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('Cancel', 'Abbrechen')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('Restore', 'Wiederherstellen')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) store.restore(backup, current);
  }

  Widget linked(PortableApp app, Catalog? catalog) {
    final name = windowsApps[app.repo]!;
    final latest = catalog?.releases.where((r) => r.name == name).firstOrNull;
    final update =
        app.version != null &&
        latest != null &&
        newer(latest.tag, app.version!);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        '$name · ${app.missing ? t("File missing", "Datei fehlt") : app.version ?? t("Unknown version", "Version unbekannt")}',
      ),
      subtitle: SelectableText(app.path),
      trailing: IconButton(
        tooltip: t(
          'Unlink without deleting files',
          'Verknüpfung lösen, Dateien behalten',
        ),
        icon: const Icon(Icons.link_off),
        onPressed: working
            ? null
            : () => run(() async {
                links.forget(app.repo);
              }),
      ),
      onTap: app.missing ? null : () => widget.open(File(app.path).parent.uri),
      leading: update
          ? IconButton(
              tooltip: t(
                'Download ${latest.tag}',
                '${latest.tag} herunterladen',
              ),
              icon: const Icon(Icons.download),
              onPressed: () => widget.open(latest.uri),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    List<AppBackup>? history;
    try {
      history = store.history();
    } on FileSystemException {
      history = null;
    }
    return AlertDialog(
      title: Text(t('Local apps', 'Lokale Apps')),
      scrollable: true,
      content: SizedBox(
        width: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Text(
              t(
                'Link one copy per app to check its version. Linking leaves files untouched. Select a row to open its folder.',
                'Pro App eine Kopie zur Versionsprüfung verknüpfen. Dateien bleiben unverändert. Zeile auswählen, um den Ordner zu öffnen.',
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: working ? null : () => run(choose),
              icon: const Icon(Icons.add_link),
              label: Text(t('Link existing app', 'Vorhandene App verknüpfen')),
            ),
            FutureBuilder(
              future: portable,
              builder: (context, s) {
                if (s.hasError) {
                  return Text(
                    t('Unable to read links.', 'Verknüpfungen nicht lesbar.'),
                  );
                }
                if (!s.hasData) return const LinearProgressIndicator();
                return FutureBuilder(
                  future: widget.catalog,
                  builder: (context, data) => Column(
                    children: [
                      for (final app in s.data!) linked(app, data.data),
                      FutureBuilder(
                        future: discovered,
                        builder: (context, found) {
                          if (found.hasError) {
                            return Text(
                              t(
                                'Automatic search unavailable.',
                                'Automatische Suche nicht verfügbar.',
                              ),
                            );
                          }
                          if (!found.hasData) {
                            return const LinearProgressIndicator();
                          }
                          final candidates = found.data!
                              .where(
                                (file) => !s.data!.any(
                                  (app) =>
                                      app.repo == links.repoFor(file.path) &&
                                      !app.missing,
                                ),
                              )
                              .toList();
                          if (candidates.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t('Found on this PC', 'Auf diesem PC gefunden'),
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              for (final file in candidates)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(
                                    windowsApps[links.repoFor(file.path)]!,
                                  ),
                                  subtitle: Text(file.path),
                                  trailing: IconButton(
                                    tooltip: t('Link', 'Verknüpfen'),
                                    icon: const Icon(Icons.link),
                                    onPressed: working
                                        ? null
                                        : () => run(() => links.add(file.path)),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                );
              },
            ),
            const Divider(height: 28),
            Row(
              children: [
                Expanded(
                  child: Text(
                    t('Backups', 'Sicherungen'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (store.backups.existsSync())
                  IconButton(
                    tooltip: t('Show folder', 'Ordner anzeigen'),
                    onPressed: () => widget.open(store.backups.uri),
                    icon: const Icon(Icons.folder_open),
                  ),
              ],
            ),
            if (history == null)
              Text(t('Unable to read backups.', 'Sicherungen nicht lesbar.'))
            else if (history.isEmpty)
              Text(
                t(
                  'Previous versions appear here after updates or removal.',
                  'Nach Updates oder Entfernen erscheinen hier frühere Versionen.',
                ),
              )
            else
              for (final backup in history)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${windowsApps[backup.repo]} ${backup.tag}'),
                  subtitle: Text(
                    '${MaterialLocalizations.of(context).formatMediumDate(backup.date)} · ${TimeOfDay.fromDateTime(backup.date).format(context)}',
                  ),
                  trailing: IconButton(
                    tooltip: t('Restore', 'Wiederherstellen'),
                    onPressed: working
                        ? null
                        : () => run(() => restore(backup)),
                    icon: const Icon(Icons.restore),
                  ),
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
    );
  }
}
