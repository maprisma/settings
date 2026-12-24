import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

import 'theme.dart';
import 'windows_catalog.dart';
import 'windows_apps.dart';
import 'windows_local_dialog.dart';
import 'windows_dashboard.dart';

const destinations = [
  (
    'Display',
    'Anzeige',
    'display',
    Icons.monitor,
    'resolution scale Auflösung Skalierung',
  ),
  (
    'Sound',
    'Sound',
    'sound',
    Icons.volume_up_outlined,
    'microphone speakers Mikrofon Lautsprecher',
  ),
  ('Wi-Fi', 'WLAN', 'network-wifi', Icons.wifi, 'network Netzwerk'),
  ('Bluetooth', 'Bluetooth', 'bluetooth', Icons.bluetooth, 'devices Geräte'),
  (
    'Network & Internet',
    'Netzwerk und Internet',
    'network-status',
    Icons.public,
    'Ethernet VPN',
  ),
  (
    'Personalization',
    'Personalisierung',
    'personalization',
    Icons.palette_outlined,
    'wallpaper colors Hintergrund Farben',
  ),
  (
    'Notifications',
    'Benachrichtigungen',
    'notifications',
    Icons.notifications_outlined,
    '',
  ),
  (
    'Power & battery',
    'Strom und Akku',
    'powersleep',
    Icons.battery_charging_full,
    'sleep Energie',
  ),
  ('Storage', 'Speicher', 'storagesense', Icons.storage, 'disk Laufwerk'),
  (
    'Installed apps',
    'Installierte Apps',
    'appsfeatures',
    Icons.apps,
    'uninstall deinstallieren',
  ),
  (
    'Startup apps',
    'Autostart',
    'startupapps',
    Icons.rocket_launch_outlined,
    '',
  ),
  ('Mouse', 'Maus', 'mousetouchpad', Icons.mouse_outlined, ''),
  (
    'Language & region',
    'Sprache und Region',
    'regionlanguage',
    Icons.language,
    'keyboard Tastatur',
  ),
  ('Date & time', 'Datum und Uhrzeit', 'dateandtime', Icons.schedule, ''),
  (
    'Accessibility: display',
    'Barrierefreiheit: Anzeige',
    'easeofaccess-display',
    Icons.accessibility_new,
    '',
  ),
  ('Privacy', 'Datenschutz', 'privacy', Icons.lock_outline, ''),
  (
    'Windows Update',
    'Windows Update',
    'windowsupdate',
    Icons.system_update_alt,
    '',
  ),
  (
    'About this PC',
    'PC-Informationen',
    'about',
    Icons.info_outline,
    'version system',
  ),
];

class WindowsSettings extends StatefulWidget {
  const WindowsSettings({
    super.key,
    this.fetch = loadCatalog,
    this.createManager = ManagedApps.local,
    this.open = launchUrl,
  });
  final ManagedApps? Function() createManager;
  final Future<Catalog> Function() fetch;
  final Future<bool> Function(Uri) open;
  @override
  State<WindowsSettings> createState() => _WindowsSettingsState();
}

class _WindowsSettingsState extends State<WindowsSettings> {
  bool apps = false;
  String query = '';
  Future<Catalog>? catalog;
  Future<Catalog>? overview;
  @override
  void initState() {
    super.initState();
    final store = manager;
    if (store != null &&
        windowsApps.keys.any((repo) => store.installed(repo) != null)) {
      overview = widget.fetch();
    }
  }

  void selectTab(bool value) => setState(() {
    apps = value;
    search.clear();
    query = '';
    if (apps) catalog ??= checkCatalog();
  });
  final focus = FocusNode();
  final search = TextEditingController();
  final messenger = GlobalKey<ScaffoldMessengerState>();
  String t(String en, String de) =>
      Platform.localeName.toLowerCase().startsWith('de') ? de : en;

  @override
  void dispose() {
    focus.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> open(Uri uri) async {
    try {
      if (await widget.open(uri)) return;
    } on Exception {
      /* Show the same recovery message below. */
    }
    if (!mounted) return;
    messenger.currentState?.clearSnackBars();
    messenger.currentState?.showSnackBar(
      SnackBar(
        content: Text(
          uri.scheme == 'ms-settings'
              ? t(
                  'This settings page is unavailable on this PC.',
                  'Diese Einstellung ist auf diesem PC nicht verfügbar.',
                )
              : t(
                  'Could not open this link. Check your default apps.',
                  'Link kann nicht geöffnet werden. Standard-Apps prüfen.',
                ),
        ),
      ),
    );
  }

  late final light = appTheme(Brightness.light, {}, 12);
  late final dark = appTheme(Brightness.dark, {}, 12);
  @override
  Widget build(BuildContext context) => MaterialApp(
    scaffoldMessengerKey: messenger,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en'), Locale('de')],
    debugShowCheckedModeBanner: false,
    title: 'Maprisma Settings',
    theme: light,
    darkTheme: dark,
    home: Scaffold(
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              focus.requestFocus,
          const SingleActivator(LogicalKeyboardKey.escape): () => setState(() {
            search.clear();
            query = '';
            focus.unfocus();
          }),
        },
        child: LayoutBuilder(
          builder: (context, c) => ListView(
            padding: EdgeInsets.symmetric(
              vertical: 20,
              horizontal: c.maxWidth > 960 ? (c.maxWidth - 920) / 2 : 20,
            ),
            children: [
              const Text(
                'Maprisma Settings',
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 18),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                    value: false,
                    label: Text('Windows'),
                    icon: Icon(Icons.desktop_windows_outlined),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text('Maprisma'),
                    icon: Icon(Icons.apps),
                  ),
                ],
                showSelectedIcon: false,
                selected: {apps},
                onSelectionChanged: (v) => selectTab(v.single),
              ),
              const SizedBox(height: 16),
              TextField(
                focusNode: focus,
                controller: search,
                onChanged: (s) =>
                    setState(() => query = s.trim().toLowerCase()),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: t('Search', 'Suchen'),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: t('Clear', 'Löschen'),
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() {
                            search.clear();
                            query = '';
                          }),
                        ),
                ),
              ),
              const SizedBox(height: 14),
              if (apps) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        t(
                          'Windows x64 - Only apps installed here are managed.',
                          'Windows x64 - Nur hier installierte Apps werden verwaltet.',
                        ),
                      ),
                    ),
                    FutureBuilder(
                      future: catalog,
                      builder: (context, s) => IconButton(
                        tooltip: t(
                          'Refresh (15 min cache)',
                          'Aktualisieren (15 Min. Cache)',
                        ),
                        onPressed: s.connectionState == ConnectionState.waiting
                            ? null
                            : () => setState(() => catalog = checkCatalog()),
                        icon: const Icon(Icons.refresh),
                      ),
                    ),
                  ],
                ),
                if (manager != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Builder(
                      builder: (ctx) => OutlinedButton.icon(
                        icon: const Icon(Icons.folder_copy_outlined),
                        label: Text(
                          t(
                            'Local apps and backups',
                            'Lokale Apps und Sicherungen',
                          ),
                        ),
                        onPressed: busy != null
                            ? null
                            : () async {
                                setState(() => busy = 'local');
                                try {
                                  await showDialog<void>(
                                    context: ctx,
                                    builder: (_) => LocalAppsDialog(
                                      store: manager!,
                                      t: t,
                                      open: open,
                                      catalog: catalog,
                                    ),
                                  );
                                } finally {
                                  if (mounted) setState(() => busy = null);
                                }
                              },
                      ),
                    ),
                  ),
                if (manager != null)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: manager!.automatic,
                    title: Text(
                      t(
                        'Automatically update managed apps on the next catalog check',
                        'Verwaltete Apps bei der nächsten Katalogprüfung automatisch aktualisieren',
                      ),
                    ),
                    subtitle: Text(
                      t(
                        'Close apps first. Previous versions stay in Backups.',
                        'Apps vorher schließen. Vorherige Versionen bleiben in den Sicherungen.',
                      ),
                    ),
                    onChanged: busy != null
                        ? null
                        : (value) {
                            try {
                              manager!.automatic = value == true;
                              setState(() {});
                            } on FileSystemException {
                              messenger.currentState?.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    t(
                                      'Could not save this setting.',
                                      'Einstellung konnte nicht gespeichert werden.',
                                    ),
                                  ),
                                ),
                              );
                            }
                          },
                  ),
                FutureBuilder<Catalog>(
                  future: catalog,
                  builder: (context, s) {
                    final data = s.data;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (s.connectionState != ConnectionState.done)
                          const LinearProgressIndicator(),
                        if (s.connectionState == ConnectionState.done &&
                            (data == null || data.failed > 0))
                          Text(
                            t(
                              'Check your connection or retry later. Some versions may be out of date.',
                              'Einige Versionen konnten nicht geprüft werden. Später erneut versuchen.',
                            ),
                          ),
                        appList(data),
                      ],
                    );
                  },
                ),
              ] else ...[
                if (query.isEmpty)
                  WindowsDashboard(
                    store: manager,
                    t: t,
                    catalog: catalog ?? overview,
                    showApps: () => selectTab(true),
                    open: open,
                  ),
                Text(
                  t(
                    'Opens the corresponding page in Windows Settings.',
                    'Öffnet die passende Seite in den Windows-Einstellungen.',
                  ),
                ),
                const SizedBox(height: 8),
                tiles([
                  for (final d in destinations)
                    if ('${d.$1} ${d.$2} ${d.$5}'.toLowerCase().contains(query))
                      tile(
                        t(d.$1, d.$2),
                        null,
                        d.$4,
                        Uri.parse('ms-settings:${d.$3}'),
                      ),
                ]),
              ],
            ],
          ),
        ),
      ),
    ),
  );

  late final manager = widget.createManager();
  String? busy;
  double progress = 0;

  Future<Catalog> checkCatalog() async {
    final first = overview;
    overview = null;
    final data = await (first ?? widget.fetch());
    final store = manager;
    if (mounted && store != null && store.automatic) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || !apps || busy != null) return;
        for (final release in store.updates(data)) {
          if (!mounted || !apps || busy != null || !store.automatic) break;
          final repo = release.uri.pathSegments[1];
          await runAction(
            context,
            repo,
            'automatic',
            release,
            store.installed(repo),
          );
        }
      });
    }
    return data;
  }

  Future<void> runAction(
    BuildContext context,
    String repo,
    String action,
    WinRelease? release,
    String? installed,
  ) async {
    if (busy != null) return;
    final store = manager!;
    final name = windowsApps[repo]!;
    if (action == 'zip') {
      await open(release!.uri);
      return;
    }
    if (action == 'folder') {
      await open(store.folder(repo).uri);
      return;
    }
    if (action == 'install' && installed == null && store.occupied(repo)) {
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            t(
              'This folder is already in use. Move it before installing.',
              'Ordner bereits belegt. Vor der Installation verschieben.',
            ),
          ),
          action: SnackBarAction(
            label: t('Show', 'Anzeigen'),
            onPressed: () => open(store.root.uri),
          ),
        ),
      );
      return;
    }
    final remove = action == 'remove';
    final launch = action == 'launch';
    if (action == 'automatic' && installed == null) return;
    if (!launch && action != 'automatic') {
      final verb = remove
          ? t('Remove', 'Entfernen')
          : installed == null
          ? t('Install', 'Installieren')
          : t('Update', 'Aktualisieren');
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('$verb · $name'),
          content: SingleChildScrollView(
            child: Text(
              [
                if (!remove)
                  t(
                    'Install ${release!.tag} from GitHub for this Windows account?',
                    '${release.tag} von GitHub für dieses Windows-Konto installieren?',
                  ),
                store.folder(repo).path,
                if (installed != null)
                  t(
                    'Close the app first. Its current folder will move to Backups.',
                    'App zuerst schließen. Der bisherige Ordner wird nach Backups verschoben.',
                  ),
              ].join('\n\n'),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(t('Cancel', 'Abbrechen')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(verb),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || busy != null) return;
    }
    setState(() {
      busy = repo;
      progress = 0;
    });
    try {
      if (launch) {
        await store.launch(repo);
      } else if (remove) {
        store.remove(repo, installed!);
      } else {
        await store.install(repo, release!, (value) {
          if (mounted && (value - progress >= 0.02 || value == 1)) {
            setState(() => progress = value);
          }
        });
      }
      if (!mounted || launch) return;
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            remove
                ? t('$name moved to Backups.', '$name nach Backups verschoben.')
                : t('$name installed.', '$name installiert.'),
          ),
          action: remove || installed != null
              ? SnackBarAction(
                  label: t('Backups', 'Sicherungen'),
                  onPressed: () => open(store.root.uri.resolve('Backups/')),
                )
              : null,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            error is FormatException
                ? t(
                    'Could not verify the package. Refresh and retry.',
                    'Paketprüfung fehlgeschlagen. Aktualisieren und erneut versuchen.',
                  )
                : t(
                    'Could not complete the action. Close the app and check your connection and folder permissions.',
                    'Aktion fehlgeschlagen. App schließen, Verbindung und Ordnerrechte prüfen.',
                  ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => busy = null);
    }
  }

  Widget appList(Catalog? data) {
    final items = <Widget>[];
    for (final entry in windowsApps.entries) {
      final repo = entry.key;
      final release = data?.releases
          .where((r) => r.name == entry.value)
          .firstOrNull;
      final current = manager?.installed(repo);
      if (release == null && current == null) continue;
      if (!'${entry.value} ${release?.tag ?? ''} ${current ?? ''}'
          .toLowerCase()
          .contains(query)) {
        continue;
      }
      if (manager == null) {
        items.add(
          tile(
            entry.value,
            release!.tag,
            Icons.inventory_2_outlined,
            release.uri,
          ),
        );
        continue;
      }
      final update =
          current != null && release != null && newer(release.tag, current);
      items.add(
        Builder(
          builder: (context) {
            void act(String action) =>
                runAction(context, repo, action, release, current);
            final label = current == null
                ? t('Install', 'Installieren')
                : update
                ? t('Update', 'Aktualisieren')
                : t('Open', 'Öffnen');
            return Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            entry.value,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        PopupMenuButton<String>(
                          enabled: busy == null,
                          onSelected: act,
                          itemBuilder: (_) => [
                            if (update)
                              PopupMenuItem(
                                value: 'launch',
                                child: Text(t('Open', 'Öffnen')),
                              ),
                            if (release != null)
                              PopupMenuItem(
                                value: 'zip',
                                child: Text(
                                  t('Download ZIP', 'ZIP herunterladen'),
                                ),
                              ),
                            if (current != null) ...[
                              PopupMenuItem(
                                value: 'folder',
                                child: Text(
                                  t('Show folder', 'Ordner anzeigen'),
                                ),
                              ),
                              PopupMenuItem(
                                value: 'remove',
                                child: Text(t('Remove', 'Entfernen')),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                    Text(
                      current == null
                          ? release!.tag
                          : "${t('Installed', 'Installiert')} $current${update ? ' → ${release.tag}' : ''}",
                    ),
                    const SizedBox(height: 8),
                    if (current != null && manager!.paused(repo))
                      TextButton(
                        onPressed: busy != null
                            ? null
                            : () {
                                try {
                                  manager!.resume(repo);
                                  setState(() {});
                                } on FileSystemException {
                                  messenger.currentState?.showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        t(
                                          'Check folder permissions.',
                                          'Ordnerrechte kontrollieren.',
                                        ),
                                      ),
                                    ),
                                  );
                                }
                              },
                        child: Text(
                          t(
                            'Updates paused - resume',
                            'Updates pausiert - fortsetzen',
                          ),
                        ),
                      ),
                    if (busy == repo)
                      LinearProgressIndicator(
                        value: progress == 0 || progress == 1 ? null : progress,
                      )
                    else
                      FilledButton.tonal(
                        onPressed: busy == null
                            ? () => act(
                                current == null || update
                                    ? 'install'
                                    : 'launch',
                              )
                            : null,
                        child: Text(label),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    }
    if (items.isEmpty && (data == null || data.failed > 0) && query.isEmpty) {
      return const SizedBox.shrink();
    }
    return tiles(items);
  }

  Widget tiles(List<Widget> items) => items.isEmpty
      ? Padding(
          padding: const EdgeInsets.all(24),
          child: Text(t('No results', 'Keine Treffer')),
        )
      : LayoutBuilder(
          builder: (context, c) {
            final width = c.maxWidth >= 680 ? (c.maxWidth - 8) / 2 : c.maxWidth;
            return Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final item in items) SizedBox(width: width, child: item),
              ],
            );
          },
        );

  Widget tile(String title, String? version, IconData icon, Uri uri) => Card(
    child: ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: version == null ? null : Text(version),
      trailing: version == null
          ? const Icon(Icons.open_in_new, size: 18)
          : Tooltip(
              message: t('Download ZIP', 'ZIP herunterladen'),
              child: const Icon(Icons.download),
            ),
      onTap: () => open(uri),
    ),
  );
}
