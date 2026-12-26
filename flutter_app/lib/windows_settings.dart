import 'dart:async';

import 'windows_shell.dart';
import 'windows_features.dart';
import 'windows_tray.dart';

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:maprisma_ui/settings.dart' show WindowsTrayClient, WindowsTraySettingsItems;
import 'window.dart' show AppWindow;
import 'package:url_launcher/url_launcher.dart';

import 'theme.dart';
import 'theme_page.dart';
import 'skin.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show configureLanguage, tr;
import 'windows_catalog.dart';
import 'windows_apps.dart';
import 'windows_local_dialog.dart';
import 'windows_dashboard.dart';
import 'windows_hardware.dart';

const sections = [
  ('Windows', 'Windows', Icons.space_dashboard_outlined, <String>{}),
  ('Maprisma', 'Maprisma', Icons.apps_outlined, <String>{}),
  (
    'Devices',
    'Geräte',
    Icons.devices_outlined,
    {'display', 'sound', 'bluetooth', 'mousetouchpad'},
  ),
  ('Network', 'Netzwerk', Icons.wifi, {'network-wifi', 'network-status'}),
  (
    'Appearance',
    'Darstellung',
    Icons.palette_outlined,
    {'personalization', 'easeofaccess-display', 'notifications'},
  ),
  (
    'System',
    'System',
    Icons.settings_outlined,
    {
      'powersleep',
      'storagesense',
      'appsfeatures',
      'startupapps',
      'regionlanguage',
      'dateandtime',
      'privacy',
      'windowsupdate',
      'about',
    },
  ),
  ('Theme', 'Theme', Icons.color_lens_outlined, <String>{}),
];

const appDetails = {
  'maprisma': (
    Icons.account_tree_outlined,
    'Explore projects and work with AI',
    'Projekte erkunden und mit KI arbeiten',
  ),
  'ai-monitor': (
    Icons.auto_stories_outlined,
    'Review your AI activity',
    'KI-Aktivitäten ansehen',
  ),
  'radio': (
    Icons.radio_outlined,
    'Listen to stations worldwide',
    'Radiosender weltweit hören',
  ),
  'bluetooth-monitor': (
    Icons.bluetooth_searching,
    'Monitor Bluetooth devices',
    'Bluetooth-Geräte überwachen',
  ),
  'chords': (
    Icons.music_note_outlined,
    'Identify chords in songs',
    'Akkorde in Musik erkennen',
  ),
  'hue-lights': (
    Icons.lightbulb_outline,
    'Control Philips Hue lights',
    'Philips-Hue-Lampen steuern',
  ),
  'llm-monitor': (
    Icons.memory,
    'Monitor local AI models',
    'Lokale KI-Modelle überwachen',
  ),
  'mail': (
    Icons.mail_outline,
    'Read and organize email',
    'E-Mails lesen und organisieren',
  ),
  'wlan-monitor': (
    Icons.wifi,
    'Monitor wireless networks',
    'WLAN-Netze überwachen',
  ),
};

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
    this.page,
    this.fetch = loadCatalog,
    this.createManager = ManagedApps.local,
    this.open = launchUrl,
    this.readPower = powerInfo,
  });
  final Future<Map> Function([String?]) readPower;
  final String? page;
  final ManagedApps? Function() createManager;
  final Future<Catalog> Function() fetch;
  final Future<bool> Function(Uri) open;
  @override
  State<WindowsSettings> createState() => _WindowsSettingsState();
}

class _WindowsSettingsState extends State<WindowsSettings> {
  int section = 0;
  bool get apps => section == 1;
  int filter = 0;
  bool grouped = false;
  late final hotkeys = AppKeys();
  TrayHost? tray;
  Future<void> startKeys(ManagedApps store) async {
    await hotkeys.restore(store, (repo) {
      if (mounted && busy == null && store.installed(repo) != null) {
        runAction(context, repo, 'launch', null, store.installed(repo));
      }
    });
    if (mounted) setState(() {});
  }

  String appearance = 'system';
  ThemeMode get appearanceMode => ThemeMode.values
      .where((mode) => mode.name == appearance)
      .firstOrNull ?? ThemeMode.dark;

  Future<Map<String, dynamic>> themeGallery(String method, [Map<String, dynamic> params = const {}]) async {
    switch (method) {
      case 'theme.list':
        return {
          'themes': [
            for (final id in appSkins)
              if (skinStyle(id) case final style?)
                {
                  'slug': id,
                  'name': skinLabel(id, tr),
                  'mode': 'dark',
                  'colors': style.desktopColors(selectionMix: 0.28),
                  'current': appearance == id,
                },
          ],
        };
      case 'theme.apply':
        final id = params['slug'] as String;
        if (skinStyle(id) == null) throw ArgumentError.value(id);
        setAppearance(id);
        return {};
      default:
        throw UnsupportedError(method);
    }
  }
  File? get preference =>
      manager == null ? null : File('${manager!.root.path}/appearance.txt');

  void setAppearance(String choice) {
    try {
      final file = preference;
      if (file == null) throw const FileSystemException();
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(choice);
    } on FileSystemException {
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Theme applies to this session only.',
              'Design gilt nur für diese Sitzung.',
            ),
          ),
        ),
      );
    }
    setState(() => appearance = choice);
  }

  Widget themePicker() => PopupMenuButton<ThemeMode>(
    tooltip: t('Settings theme', 'Design der Einstellungen'),
    initialValue: skinStyle(appearance) == null ? appearanceMode : null,
    onSelected: (mode) => setAppearance(mode.name),
    icon: Icon(skinStyle(appearance) != null ? Icons.palette_outlined : switch (appearanceMode) {
      ThemeMode.system => Icons.brightness_auto_outlined,
      ThemeMode.light => Icons.light_mode_outlined,
      ThemeMode.dark => Icons.dark_mode_outlined,
    }),
    itemBuilder: (_) => [
      PopupMenuItem(
        value: ThemeMode.system,
        child: Text(t('Use Windows theme', 'Windows-Design übernehmen')),
      ),
      PopupMenuItem(value: ThemeMode.light, child: Text(t('Light', 'Hell'))),
      PopupMenuItem(value: ThemeMode.dark, child: Text(t('Dark', 'Dunkel'))),
    ],
  );

  Widget navigation(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 24, 12, 16),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 22),
            child: Row(
              children: [
                Icon(Icons.tune, color: colors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    t('Settings', 'Einstellungen'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
          ),
          for (int i = 0; i < sections.length; i++) ...[
            if (i == 2) const Divider(height: 28),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                selected: section == i,
                selectedTileColor: colors.secondaryContainer,
                selectedColor: colors.onSecondaryContainer,
                leading: Icon(sections[i].$3, size: 21),
                title: Text(t(sections[i].$1, sections[i].$2)),
                onTap: () => selectSection(i),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget header(BuildContext context, bool wide) => Row(
    children: [
      Expanded(
        child: wide
            ? Text(
                section == 0
                    ? t('Overview', 'Übersicht')
                    : section == 1
                    ? t('Maprisma apps', 'Maprisma-Apps')
                    : t(sections[section].$1, sections[section].$2),
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w600),
              )
            : DropdownButtonHideUnderline(
                child: DropdownButton<int>(
                  isExpanded: true,
                  value: section,
                  onChanged: (v) {
                    if (v != null) selectSection(v);
                  },
                  items: [
                    for (int i = 0; i < sections.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text(t(sections[i].$1, sections[i].$2)),
                      ),
                  ],
                ),
              ),
      ),
      if (Platform.isWindows)
        IconButton(
          icon: const Icon(Icons.add_to_home_screen_outlined),
          tooltip: t('Settings shortcuts', 'Verknüpfungen für Einstellungen'),
          onPressed: busy == null
              ? () => shortcuts(
                  context,
                  AppShortcuts(
                    'Maprisma Settings',
                    Platform.resolvedExecutable,
                  ),
                )
              : null,
        ),
      themePicker(),
    ],
  );

  Widget filters() => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      FilterChip(
        label: Text(t('Categories', 'Kategorien')),
        selected: grouped,
        onSelected: (v) => setState(() => grouped = v),
      ),
      for (final item in [
        (0, t('All', 'Alle')),
        (1, t('Installed', 'Installiert')),
        (2, t('Available', 'Verfügbar')),
        (3, 'Updates'),
      ])
        ChoiceChip(
          showCheckmark: false,
          selected: filter == item.$1,
          label: Text(item.$2),
          onSelected: (_) => setState(() => filter = item.$1),
        ),
    ],
  );

  String query = '';
  Future<Catalog>? catalog;
  Future<Catalog>? overview;
  UpdateNotices? notices;
  String? batchStatus;

  void setupNotices(ManagedApps store) {
    final service = UpdateNotices(
      store,
      widget.fetch,
      (names) async {
        if (!mounted) return false;
        final text = t(
          'Updates available for ${names.join(", ")}',
          'Updates verfügbar für ${names.join(", ")}',
        );
        try {
          if (await shellChannel.invokeMethod<bool>('notify', {'text': text}) ==
              true) {
            return true;
          }
        } on Exception {
          /* Fall back to the in-app notice. */
        }
        if (!mounted || messenger.currentState == null) return false;
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(text),
            action: SnackBarAction(label: 'Updates', onPressed: showUpdates),
          ),
        );
        return true;
      },
      (data) {
        if (!mounted || busy != null) return false;
        setState(() {
          if (catalog == null) {
            overview = Future.value(data);
          } else {
            catalog = Future.value(data);
          }
        });
        return true;
      },
    );
    notices = service;
    shellChannel.setMethodCallHandler((call) async {
      if (call.method == 'showUpdates' && mounted) showUpdates();
    });
    service.schedule();
    final initial = overview;
    if (initial != null && service.enabled) {
      initial.then((data) {
        if (mounted && !(apps && store.automatic)) {
          unawaited(service.check(data));
        }
      }, onError: (Object _) {});
    }
  }

  void showUpdates() {
    if (!mounted) return;
    selectSection(1);
    setState(() => filter = 3);
  }

  Future<void> shortcuts(BuildContext context, AppShortcuts links) async {
    if (busy != null) return;
    setState(() => busy = 'shortcuts');
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ShortcutDialog(links: links, t: t),
      );
    } finally {
      if (mounted) setState(() => busy = null);
    }
  }

  bool changingNotices = false;
  Widget noticeOption() => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(t('Update notifications', 'Update-Benachrichtigungen')),
    subtitle: Text(
      t(
        'Check hourly while Settings is open or minimized.',
        'Stündlich prüfen, solange die Einstellungen geöffnet oder minimiert sind.',
      ),
    ),
    value: notices!.enabled,
    onChanged: busy != null || changingNotices
        ? null
        : (value) async {
            setState(() => changingNotices = true);
            try {
              notices!.enable(value);
              if (value) {
                Catalog? data;
                try {
                  data = await catalog;
                } on Exception {
                  /* Retry directly. */
                }
                if (mounted) await notices!.check(data);
              }
            } on FileSystemException {
              messenger.currentState?.showSnackBar(
                SnackBar(
                  content: Text(
                    t(
                      'Could not save notification preference.',
                      'Benachrichtigungseinstellung konnte nicht gespeichert werden.',
                    ),
                  ),
                ),
              );
            } finally {
              if (mounted) setState(() => changingNotices = false);
            }
          },
  );

  Widget batchButton(BuildContext context, Catalog data) {
    final pending = manager!.updates(data).toList();
    if (pending.isEmpty && batchStatus == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: batchStatus != null
            ? Text(batchStatus!)
            : FilledButton.icon(
                onPressed: busy != null
                    ? null
                    : () => confirmBatch(context, pending),
                icon: const Icon(Icons.system_update_alt),
                label: Text(
                  '${t("Update all", "Alle aktualisieren")} (${pending.length})',
                ),
              ),
      ),
    );
  }

  Future<void> confirmBatch(
    BuildContext context,
    List<WinRelease> approved,
  ) async {
    if (busy != null) return;
    setState(() => busy = 'confirm');
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(t('Update all', 'Alle aktualisieren')),
          scrollable: true,
          content: Text(
            [
              t(
                'Close these apps first. Previous versions will be backed up. Paused and linked apps are skipped.',
                'Diese Apps zuerst schließen. Vorherige Versionen werden gesichert. Pausierte und verknüpfte Apps werden übersprungen.',
              ),
              for (final r in approved) '${r.name}  →  ${r.tag}',
            ].join('\n\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(t('Cancel', 'Abbrechen')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(t('Update', 'Aktualisieren')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final outcome = await updateBatch(manager!, approved, (r, value) {
        if (!mounted) return;
        final repo = r.uri.pathSegments[1];
        if (busy != repo || value == 1 || value - progress >= 0.02) {
          setState(() {
            busy = repo;
            progress = value;
            batchStatus =
                '${approved.indexOf(r) + 1}/${approved.length}  ·  ${r.name}  ${(value * 100).round()}%';
          });
        }
      }, active: () => mounted);
      if (!mounted) return;
      final message = [
        t(
          '${outcome.updated.length} updated',
          '${outcome.updated.length} aktualisiert',
        ),
        if (outcome.skipped.isNotEmpty)
          t(
            'Skipped: ${outcome.skipped.join(", ")}',
            'Übersprungen: ${outcome.skipped.join(", ")}',
          ),
        if (outcome.failed.isNotEmpty)
          t(
            'Failed: ${outcome.failed.join(", ")}. Close these apps and try again.',
            'Fehlgeschlagen: ${outcome.failed.join(", ")}. Apps schließen und erneut versuchen.',
          ),
      ].join('\n');
      messenger.currentState?.showSnackBar(SnackBar(content: Text(message)));
      if (outcome.updated.isNotEmpty) await notices?.clear();
    } finally {
      if (mounted) {
        setState(() {
          busy = null;
          batchStatus = null;
          progress = 0;
        });
      }
    }
  }

  void _jumpToPage(String? rawPage) {
    final page = rawPage?.toLowerCase();
    final target = switch (page) {
      'power' => 'powersleep',
      'apps' || 'shortcuts' => 'maprisma',
      'input' || 'displays' => 'devices',
      _ => page,
    };
    final index = sections.indexWhere(
      (s) => s.$1.toLowerCase() == target || s.$4.contains(target),
    );
    if (index >= 0) section = index;
  }

  @override
  void initState() {
    super.initState();
    configureLanguage(t('en', 'de'));
    _jumpToPage(widget.page);
    WindowsTrayClient.defaultClient.channel.setMethodCallHandler((call) async {
      if (call.method != 'open' || !mounted) return null;
      final args = [
        for (final item in (call.arguments as List? ?? const []))
          if (item is String) item,
      ];
      final next = AppWindow.pageOf(args);
      if (next != null) {
        final target = switch (next.toLowerCase()) {
          'power' => 'powersleep',
          'apps' || 'shortcuts' => 'maprisma',
          'input' || 'displays' => 'devices',
          final p => p,
        };
        final index = sections.indexWhere(
          (s) => s.$1.toLowerCase() == target || s.$4.contains(target),
        );
        if (index >= 0) selectSection(index);
      }
      return null;
    });
    try {
      final name = preference?.readAsStringSync().trim();
      if (name != null && (ThemeMode.values.any((mode) => mode.name == name) || appSkins.contains(name) && name != 'native')) {
        appearance = name;
      }
    } on FileSystemException {
      /* New profile. */
    }
    final store = manager;
    if (store != null &&
        windowsApps.keys.any((repo) => store.installed(repo) != null)) {
      overview = widget.fetch();
    }
    if (store != null) {
      setupNotices(store);
      unawaited(startKeys(store));
      tray = TrayHost(
        store,
        t,
        (message) => messenger.currentState?.showSnackBar(
          SnackBar(content: Text(message)),
        ),
        () {
          if (mounted) setState(() {});
        },
      );
      unawaited(tray!.start());
    }
    if (apps) catalog ??= checkCatalog();
  }

  void selectSection(int value) => setState(() {
    section = value;
    filter = 0;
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
    WindowsTrayClient.defaultClient.channel.setMethodCallHandler(null);
    if (notices != null) shellChannel.setMethodCallHandler(null);
    tray?.dispose();
    hotkeys.dispose();
    notices?.dispose();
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
  final skinThemes = <String, ThemeData>{};
  @override
  Widget build(BuildContext context) => MaterialApp(
    scaffoldMessengerKey: messenger,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en'), Locale('de')],
    debugShowCheckedModeBanner: false,
    title: 'Maprisma Settings',
    themeMode: appearanceMode,
    theme: light,
    darkTheme: skinStyle(appearance) == null
        ? dark
        : skinThemes.putIfAbsent(appearance, () => appTheme(Brightness.dark, {}, 12, skin: appearance)),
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
          builder: (context, c) {
            final wide = c.maxWidth >= 760;
            return Row(
              children: [
                if (wide) SizedBox(width: 206, child: navigation(context)),
                Expanded(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 16, 0),
                        child: header(context, wide),
                      ),
                      Expanded(
                        child: sections[section].$1 == 'Theme'
                            ? ThemePage(core: themeGallery, searchFocus: focus, paletteOnly: true)
                            : ListView(
                          key: ValueKey(section),
                          padding: const EdgeInsets.symmetric(
                            vertical: 16,
                            horizontal: 20,
                          ),
                          children: [
                            TextField(
                              focusNode: focus,
                              controller: search,
                              onChanged: (s) => setState(
                                () => query = s.trim().toLowerCase(),
                              ),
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
                                      onPressed:
                                          s.connectionState ==
                                              ConnectionState.waiting
                                          ? null
                                          : () => setState(
                                              () => catalog = checkCatalog(),
                                            ),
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
                                      icon: const Icon(
                                        Icons.folder_copy_outlined,
                                      ),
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
                                                  builder: (_) =>
                                                      LocalAppsDialog(
                                                        store: manager!,
                                                        t: t,
                                                        open: open,
                                                        catalog: catalog,
                                                      ),
                                                );
                                              } finally {
                                                if (mounted) {
                                                  setState(() => busy = null);
                                                }
                                              }
                                            },
                                    ),
                                  ),
                                ),
                              if (manager != null)
                                ExpansionTile(
                                  tilePadding: EdgeInsets.zero,
                                  leading: const Icon(Icons.settings_outlined),
                                  title: Text(
                                    t(
                                      'Updates and notifications',
                                      'Updates und Benachrichtigungen',
                                    ),
                                  ),
                                  children: [
                                    CheckboxListTile(
                                      contentPadding: EdgeInsets.zero,
                                      controlAffinity:
                                          ListTileControlAffinity.leading,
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
                                                manager!.automatic =
                                                    value == true;
                                                setState(() {});
                                              } on FileSystemException {
                                                messenger.currentState
                                                    ?.showSnackBar(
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
                                    noticeOption(),
                                    Builder(
                                      builder: (ctx) => WindowsTraySettingsItems(
                                        language: Localizations.localeOf(ctx)
                                            .languageCode,
                                        appTitle: 'Maprisma Settings',
                                        useListTile: true,
                                      ),
                                    ),
                                  ],
                                ),
                              if (manager != null) filters(),
                              const SizedBox(height: 8),
                              FutureBuilder<Catalog>(
                                future: catalog,
                                builder: (context, s) {
                                  final data = s.data;
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (s.connectionState !=
                                          ConnectionState.done)
                                        const LinearProgressIndicator(),
                                      if (s.connectionState ==
                                              ConnectionState.done &&
                                          (data == null || data.failed > 0))
                                        Text(
                                          t(
                                            'Check your connection or retry later. Some versions may be out of date.',
                                            'Einige Versionen konnten nicht geprüft werden. Später erneut versuchen.',
                                          ),
                                        ),
                                      if (manager != null && data != null)
                                        batchButton(context, data),
                                      appList(data),
                                    ],
                                  );
                                },
                              ),
                            ] else ...[
                              if (query.isEmpty &&
                                  const [2, 3, 5].contains(section))
                                HardwareCard(
                                  key: ValueKey(section),
                                  page: switch (section) {
                                    2 => 'devices',
                                    3 => 'radios',
                                    _ => 'power',
                                  },
                                  t: t,
                                  open: open,
                                ),
                              if (query.isEmpty &&
                                  const [2, 4, 5].contains(section))
                                DesktopTools(
                                  key: ValueKey('desktop-$section'),
                                  section: section,
                                  readPower: widget.readPower,
                                  t: t,
                                  open: open,
                                ),
                              if (section == 0 && query.isEmpty)
                                WindowsDashboard(
                                  store: manager,
                                  t: t,
                                  catalog: catalog ?? overview,
                                  showApps: () => selectSection(1),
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
                                  if (section == 0 ||
                                      sections[section].$4.contains(d.$3))
                                    if ('${d.$1} ${d.$2} ${d.$5}'
                                        .toLowerCase()
                                        .contains(query))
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
                    ],
                  ),
                ),
              ],
            );
          },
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
    if (action == 'shortcuts') {
      await shortcuts(context, AppShortcuts.managed(store, repo));
      return;
    }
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
      setState(() => busy = 'confirm');
      bool? ok;
      try {
        ok = await showDialog<bool>(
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
                  if (remove)
                    t(
                      'Shortcuts created here will also be removed.',
                      'Hier erstellte Verknüpfungen werden ebenfalls entfernt.',
                    ),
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
      } finally {
        if (mounted) setState(() => busy = null);
      }
      if (ok != true || !mounted) return;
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
        if (tray?.enabled.contains(repo) == true) await tray!.set(repo, false);
        final keyRemoved = await hotkeys.remove(repo);
        final cleaned = await AppShortcuts.managed(store, repo).removeOwned();
        if ((!cleaned || !keyRemoved) && mounted) {
          messenger.currentState?.showSnackBar(
            SnackBar(
              content: Text(
                t(
                  'Check for leftover shortcuts.',
                  'Verbleibende Verknüpfungen prüfen.',
                ),
              ),
            ),
          );
        }
      } else {
        await store.install(repo, release!, (value) {
          if (mounted && (value - progress >= 0.02 || value == 1)) {
            setState(() => progress = value);
          }
        });
      }
      if (!mounted || launch) return;
      if (notices?.enabled == true) unawaited(notices!.clear());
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
    final all = <Widget>[];
    final groups = <WinGroup, List<Widget>>{};
    final visible = <String>{};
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
      final update =
          current != null && release != null && newer(release.tag, current);
      if ((filter == 1 && current == null) ||
          (filter == 2 && current != null) ||
          (filter == 3 && !update)) {
        continue;
      }
      visible.add(repo);
      final items = grouped
          ? groups.putIfAbsent(groupFor(repo), () => <Widget>[])
          : all;
      final detail = appDetails[repo] ?? (Icons.apps, entry.value, entry.value);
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
                        CircleAvatar(
                          radius: 18,
                          child: Icon(detail.$1, size: 20),
                        ),
                        const SizedBox(width: 10),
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
                                value: 'shortcuts',
                                child: Text(
                                  t(
                                    'Start menu and desktop',
                                    'Startmenü und Desktop',
                                  ),
                                ),
                              ),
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
                      t(detail.$2, detail.$3),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      current == null
                          ? release!.tag
                          : "${t('Installed', 'Installiert')} $current${update ? ' → ${release.tag}' : ''}",
                    ),
                    const SizedBox(height: 8),
                    if (current != null && tray != null)
                      FilterChip(
                        avatar: const Icon(Icons.notifications_none, size: 18),
                        label: Text(t('Tray icon', 'Infobereich')),
                        tooltip: t(
                          'Keep this icon available after closing Settings.',
                          'Das Symbol bleibt nach dem Schließen der Einstellungen sichtbar.',
                        ),
                        selected: tray!.enabled.contains(repo),
                        onSelected: busy == null && !tray!.pending.contains(repo)
                            ? (value) => tray!.set(repo, value)
                            : null,
                      ),
                    if (tray?.enabled.contains(repo) == true)
                      TrayStartup(host: tray!, repo: repo, disabled: busy != null),
                    if (current != null)
                      ActionChip(
                        avatar: const Icon(Icons.keyboard, size: 18),
                        label: Text(hotkeys.label(repo, t)),
                        onPressed: busy != null || !hotkeys.ready
                            ? null
                            : () async {
                                await hotkeys.edit(context, repo, t);
                                if (mounted) setState(() {});
                              },
                      ),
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
    if (groups.isNotEmpty) {
      final pending = manager != null && data != null
          ? manager!
                .updates(data)
                .where((r) => visible.contains(r.uri.pathSegments[1]))
                .toList()
          : <WinRelease>[];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final g in WinGroup.values)
            if (groups.containsKey(g)) categoryCard(g, groups[g]!, pending),
        ],
      );
    }
    final items = all;
    if (items.isEmpty &&
        (data == null || (data.failed > 0 && filter == 0)) &&
        query.isEmpty) {
      return const SizedBox.shrink();
    }
    if (items.isEmpty && filter == 3 && query.isEmpty && data?.failed == 0) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(t('No updates available', 'Keine Updates verfügbar')),
      );
    }
    return tiles(items);
  }

  Widget categoryCard(
    WinGroup group,
    List<Widget> children,
    List<WinRelease> pending,
  ) {
    final updates = groupUpdates(group, pending);
    return Builder(
      builder: (ctx) => Card(
        color: Theme.of(ctx).colorScheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    group.title(t),
                    style: Theme.of(ctx).textTheme.titleMedium,
                  ),
                  if (updates.isNotEmpty)
                    TextButton.icon(
                      icon: const Icon(Icons.system_update_alt),
                      label: Text(
                        '${t("Update group", "Gruppe aktualisieren")} (${updates.length})',
                      ),
                      onPressed: busy == null
                          ? () => confirmBatch(ctx, updates)
                          : null,
                    ),
                ],
              ),
              tiles(children),
            ],
          ),
        ),
      ),
    );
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
