import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

import 'theme.dart';
import 'windows_catalog.dart';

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
    this.open = launchUrl,
  });
  final Future<Catalog> Function() fetch;
  final Future<bool> Function(Uri) open;
  @override
  State<WindowsSettings> createState() => _WindowsSettingsState();
}

class _WindowsSettingsState extends State<WindowsSettings> {
  bool apps = false;
  String query = '';
  Future<Catalog>? catalog;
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
                  'Diese Einstellung ist auf diesem PC nicht verf?gbar.',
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
                onSelectionChanged: (v) => setState(() {
                  apps = v.single;
                  search.clear();
                  query = '';
                  if (apps) catalog ??= widget.fetch();
                }),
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
                          'Windows x64 • Download the ZIP, extract all files and open the app.',
                          'Windows x64 • ZIP herunterladen, alle Dateien entpacken und App öffnen.',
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
                            : () => setState(() => catalog = widget.fetch()),
                        icon: const Icon(Icons.refresh),
                      ),
                    ),
                  ],
                ),
                FutureBuilder<Catalog>(
                  future: catalog,
                  builder: (context, s) {
                    if (s.connectionState != ConnectionState.done &&
                        !s.hasData) {
                      return const LinearProgressIndicator();
                    }
                    final data = s.data;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (s.connectionState != ConnectionState.done)
                          const LinearProgressIndicator(),
                        if (data == null || data.failed > 0)
                          Text(
                            t(
                              'Check your connection or retry later. Some versions may be out of date.',
                              'Einige Versionen konnten nicht geprüft werden. Später erneut versuchen.',
                            ),
                          ),
                        if (data != null &&
                            (data.failed == 0 || data.releases.isNotEmpty))
                          tiles([
                            for (final r in data.releases)
                              if ('${r.name} ${r.tag}'.toLowerCase().contains(
                                query,
                              ))
                                tile(
                                  r.name,
                                  r.tag,
                                  Icons.inventory_2_outlined,
                                  r.uri,
                                ),
                          ]),
                      ],
                    );
                  },
                ),
              ] else ...[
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
