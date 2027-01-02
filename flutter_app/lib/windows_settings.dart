import 'dart:async';
import 'dart:convert' show jsonEncode;

import 'windows_shell.dart';
import 'windows_app_keys.dart';
import 'windows_features.dart';
import 'windows_tray.dart';

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:maprisma_ui/settings.dart' show WindowsTrayClient, WindowsTraySettingsItems;
import 'package:maprisma_ui/update.dart' show Updater, UpdateHeaderButton, UpdateSettingsSection;
import 'app.dart' show settingsUpdater;
import 'window.dart' show AppWindow;
import 'package:url_launcher/url_launcher.dart';

import 'backend.dart' show ServiceError;
import 'theme.dart';
import 'theme_page.dart';
import 'omarchy_gallery_dialog.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show configureLanguage;
import 'windows_catalog.dart';
import 'windows_apps.dart';
import 'windows_presets.dart';
import 'desktop_layouts.dart';
import 'windows_preset_store.dart';
import 'windows_installed_apps.dart';
import 'windows_local_dialog.dart';
import 'windows_dashboard.dart';
import 'windows_hardware.dart';
import 'windows_theme_library.dart';
import 'windows_theme_panel.dart';
import 'windows_theme_platform.dart';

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
  ('Theme', 'Theme', Icons.style_outlined, <String>{}),
  ('Presets', 'Presets', Icons.dashboard_customize_outlined, <String>{}),
  ('Apps', 'Apps', Icons.apps, <String>{}),
];

const _navOrder = [0, 8, 1, 2, 3, 4, 6, 7, 5];

const appDetails = {
  'presets': (
    Icons.dashboard_customize_outlined,
    'Arrange windows and restore workspaces',
    'Fenster anordnen und Arbeitsbereiche wiederherstellen',
  ),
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
    this.fetch,
    this.updater,
    this.startUpdater = false,
    this.createManager = ManagedApps.local,
    this.open = launchUrl,
    this.readPower = powerInfo,
    this.readInstalledApps = installedWindowsApps,
    this.themeLibrary,
    this.themePlatform = const WindowsThemePlatform(),
    this.pickDirectory,
    this.watchDesktopLayouts = false,
  });
  final bool watchDesktopLayouts;
  final Future<List<Map>> Function() readInstalledApps;
  final Future<Map> Function([String?]) readPower;
  final String? page;
  final ManagedApps? Function() createManager;
  final Future<Catalog> Function()? fetch;
  final Updater? updater;
  final bool startUpdater;
  final Future<bool> Function(Uri) open;
  final WindowsThemeLibrary? themeLibrary;
  final WindowsThemePlatform themePlatform;
  final Future<String?> Function()? pickDirectory;
  @override
  State<WindowsSettings> createState() => _WindowsSettingsState();
}

class _WindowsSettingsState extends State<WindowsSettings>
    with WidgetsBindingObserver {
  late final Updater _updater;
  Future<Catalog> _fetch({bool force = false}) =>
      widget.fetch?.call() ?? loadCatalog(force: force);

  DesktopLayouts? desktopLayouts;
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

  late final WindowsThemeLibrary themes = widget.themeLibrary ??
      WindowsThemeLibrary(
        themesRoot: manager != null
            ? Directory(
                manager!.root.path.endsWith('Apps')
                    ? '${manager!.root.parent.path}/Themes'
                    : '${manager!.root.path}/Themes',
              )
            : WindowsThemeLibrary.defaultThemesRoot(),
        legacyAppearanceFile: manager == null
            ? null
            : File('${manager!.root.path}/appearance.txt'),
        platform: widget.themePlatform,
      );
  final GlobalKey<ThemePageState> _themePageKey = GlobalKey<ThemePageState>();
  final GlobalKey<NavigatorState> _navigator = GlobalKey<NavigatorState>();
  WindowsThemeState themeState = const WindowsThemeState();
  WindowsThemeCapabilities themeCapabilities = const WindowsThemeCapabilities();
  List<String> installedFonts = const [];
  bool themeBusy = false;
  int _themeCapsEpoch = 0;
  String? _lastWindowFrameKey;
  Timer? _themeSaveTimer;
  final Map<Brightness, ({String key, ThemeData theme})> _themeCache = {};

  ThemeMode get appearanceMode {
    if (themeState.selectedId == 'builtin:system') return ThemeMode.system;
    final rec = themes.findById(themeState.selectedId);
    if (rec != null) {
      return rec.effectiveMode == 'light' ? ThemeMode.light : ThemeMode.dark;
    }
    return ThemeMode.dark;
  }

  Future<void> _loadThemePlatform({bool checkExternalWallpaper = false}) async {
    final epoch = _themeCapsEpoch;
    final caps = await themes.platform.capabilities();
    if (!mounted) return;
    var unpinnedExternally = false;
    if (epoch == _themeCapsEpoch && !caps.fromPlatformError) {
      if (themes.lastStateReadFailed) {
        final recovered = themes.loadState();
        if (!themes.lastStateReadFailed) {
          themeState = recovered;
        }
      }
      var nextState = themeState;
      if (checkExternalWallpaper &&
          !themeBusy &&
          caps.liveWallpapersComplete &&
          nextState.pinnedWallpaper != null &&
          nextState.pinnedWallpaperDigest != null &&
          !themes.matchesPreparedWallpaper(
            caps.attachedWallpapers.isNotEmpty
                ? caps.attachedWallpapers
                : caps.liveWallpapers,
            nextState.pinnedWallpaperDigest!,
          )) {
        nextState = nextState.copyWith(
          pinnedWallpaper: null,
          pinnedWallpaperDigest: null,
        );
        unpinnedExternally = true;
        try {
          themes.saveState(nextState);
        } on FileSystemException {
          themes.rememberUnpersistedState(nextState);
        }
      }
      setState(() {
        themeCapabilities = caps;
        if (unpinnedExternally) themeState = nextState;
        themes.systemLight =
            caps.appsLight ??
            (WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                Brightness.light);
      });
      _syncWindowFrame();
      if (unpinnedExternally) {
        unawaited(_themePageKey.currentState?.load());
      }
    }
    final fonts = await themes.platform.installedFonts();
    if (!mounted) return;
    setState(() => installedFonts = fonts);
  }

  void _reportApplyOutcome(
    WindowsThemeApplyOutcome outcome, {
    String? name,
    bool showSnackbar = true,
  }) {
    _themeCapsEpoch++;
    if (!mounted) return;
    setState(() {
      themeCapabilities = WindowsThemeCapabilities(
        build: themeCapabilities.build,
        supportsWindowColors: themeCapabilities.supportsWindowColors,
        highContrast: outcome.highContrast ?? themeCapabilities.highContrast,
        hasBackup: outcome.hasBackup || themeCapabilities.hasBackup,
        appsLight: themeCapabilities.appsLight,
        systemLight: themeCapabilities.systemLight,
        borderAccent: themeCapabilities.borderAccent,
        taskbarAccent: themeCapabilities.taskbarAccent,
        accent: themeCapabilities.accent,
        textScale: themeCapabilities.textScale,
        fontFamily: themeCapabilities.fontFamily,
        fontSizePt: themeCapabilities.fontSizePt,
        wallpaper: themeCapabilities.wallpaper,
      );
    });
    if (showSnackbar &&
        (outcome.failed.isNotEmpty || outcome.skipped.isNotEmpty)) {
      if (outcome.failed.contains('state_read')) {
        _showResetStateSnackBar();
        return;
      }
      if (outcome.applied.isEmpty &&
          outcome.failed.length == 1 &&
          outcome.failed.first == 'state') {
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Applied${name != null ? " $name" : ""} for this session (could not save state.json).',
                '${name ?? "Design"} für diese Sitzung angewendet (state.json konnte nicht gespeichert werden).',
              ),
            ),
          ),
        );
        return;
      }
      final notes = <String>[
        if (outcome.failed.isNotEmpty)
          t(
            'failed: ${outcome.failed.join(", ")}',
            'fehlgeschlagen: ${outcome.failed.join(", ")}',
          ),
        if (outcome.skipped.isNotEmpty)
          t(
            'skipped: ${outcome.skipped.join(", ")}',
            'übersprungen: ${outcome.skipped.join(", ")}',
          ),
      ];
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Applied${name != null ? " $name" : ""} (${notes.join("; ")}).',
              '${name ?? "Design"} angewendet (${notes.join("; ")}).',
            ),
          ),
        ),
      );
    }
  }

  Future<Map<String, dynamic>> themeGallery(
    String method, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (method == 'theme.apply' || method == 'theme.set_wallpaper') {
      if (themeBusy) {
        throw ServiceError(
          'busy',
          t(
            'A theme change is already in progress.',
            'Ein Theme-Wechsel läuft bereits.',
          ),
        );
      }
      setState(() => themeBusy = true);
      try {
        WindowsThemeApplyOutcome? applyOutcome;
        final res = await themes.callCore(method, params, (nextState, outcome) {
          applyOutcome = outcome;
          if (!mounted) return;
          setState(() => themeState = nextState);
          _syncWindowFrame();
          if (method == 'theme.set_wallpaper') {
            unawaited(_themePageKey.currentState?.load());
          }
          if (outcome != null) {
            _reportApplyOutcome(
              outcome,
              showSnackbar: method != 'theme.apply',
            );
          }
        });
        if (method == 'theme.apply' &&
            applyOutcome != null &&
            applyOutcome!.failed.contains('state_read')) {
          throw ServiceError(
            'state_read',
            t(
              'Saved theme settings (state.json) could not be read. Reset theme settings before applying.',
              'Gespeicherte Theme-Einstellungen (state.json) konnten nicht gelesen werden. Vor dem Anwenden zurücksetzen.',
            ),
          );
        }
        if (method == 'theme.apply' &&
            applyOutcome != null &&
            applyOutcome!.applied.isEmpty &&
            applyOutcome!.failed.length == 1 &&
            applyOutcome!.failed.first == 'state' &&
            applyOutcome!.skipped.isEmpty) {
          return {
            'message': t(
              'Theme applied for this session (could not save state.json).',
              'Theme für diese Sitzung angewendet (state.json konnte nicht gespeichert werden).',
            ),
          };
        }
        if (method == 'theme.apply' &&
            applyOutcome != null &&
            (applyOutcome!.failed.isNotEmpty ||
                applyOutcome!.skipped.isNotEmpty)) {
          final parts = <String>[
            if (applyOutcome!.failed.isNotEmpty)
              t(
                'failed: ${applyOutcome!.failed.join(", ")}',
                'fehlgeschlagen: ${applyOutcome!.failed.join(", ")}',
              ),
            if (applyOutcome!.skipped.isNotEmpty)
              t(
                'skipped: ${applyOutcome!.skipped.join(", ")}',
                'übersprungen: ${applyOutcome!.skipped.join(", ")}',
              ),
          ];
          return {
            'message': t(
              'Theme applied (${parts.join("; ")}).',
              'Theme angewendet (${parts.join("; ")}).',
            ),
          };
        }
        return res;
      } finally {
        if (mounted) setState(() => themeBusy = false);
      }
    }
    final startedSelectedId = themeState.selectedId;
    final startedPin = themeState.pinnedWallpaper;
    final res = await themes.callCore(method, params, (nextState, outcome) {
      if (!mounted) return;
      setState(() => themeState = nextState);
      _syncWindowFrame();
      if (outcome != null) _reportApplyOutcome(outcome);
    });
    if (method == 'theme.list' && mounted) {
      final selectionChanged =
          themeState.selectedId != startedSelectedId ||
          themeState.pinnedWallpaper != startedPin;
      if (selectionChanged) {
        if (params['refresh'] == true) {
          setState(() {});
          _syncWindowFrame(force: true);
        }
        return res;
      }
      final resolvedId = res['current'] as String?;
      final libState = themes.effectiveState;
      final missingSelected =
          resolvedId != null &&
          resolvedId != libState.selectedId &&
          !themes.lastScanFailed;
      if (missingSelected) {
        final caseOnlySlugUpdate =
            resolvedId.toLowerCase() == libState.selectedId.toLowerCase() &&
            resolvedId.toLowerCase().startsWith('omarchy:');
        String? preservedPin;
        if (caseOnlySlugUpdate && libState.pinnedWallpaper != null) {
          final resolvedTheme = themes.findById(resolvedId);
          final prevPinLower = libState.pinnedWallpaper!.toLowerCase();
          for (final wp in resolvedTheme?.wallpapers ?? const <String>[]) {
            if (wp.toLowerCase() == prevPinLower) {
              preservedPin = wp;
              break;
            }
          }
        }
        final nextState = libState.copyWith(
          selectedId: resolvedId,
          pinnedWallpaper: preservedPin,
          pinnedWallpaperDigest: preservedPin != null
              ? libState.pinnedWallpaperDigest
              : null,
        );
        try {
          themes.saveState(nextState);
        } on FileSystemException {
          themes.rememberUnpersistedState(nextState);
        }
        if (mounted) {
          setState(() => themeState = nextState);
          _syncWindowFrame(force: true);
        }
      } else if (params['refresh'] == true) {
        setState(() => themeState = themes.effectiveState);
        _syncWindowFrame(force: true);
      }
    }
    return res;
  }

  void _showResetStateSnackBar() {
    messenger.currentState?.showSnackBar(
      SnackBar(
        content: Text(
          t(
            'Saved theme settings (state.json) could not be read. Retry or reset theme settings.',
            'Gespeicherte Theme-Einstellungen (state.json) konnten nicht gelesen werden. Erneut versuchen oder zurücksetzen.',
          ),
        ),
        action: SnackBarAction(
          label: t('Reset', 'Zurücksetzen'),
          onPressed: () => unawaited(_resetThemeSettingsState()),
        ),
      ),
    );
  }

  bool _ensureReadableThemeState() {
    if (!themes.lastStateReadFailed) return true;
    final reloaded = themes.loadState();
    if (!themes.lastStateReadFailed) {
      if (mounted) setState(() => themeState = reloaded);
      return true;
    }
    _showResetStateSnackBar();
    return false;
  }

  Future<void> _setBuiltinQuickTheme(ThemeMode mode) async {
    if (themeBusy) return;
    if (!_ensureReadableThemeState()) return;
    final targetId = switch (mode) {
      ThemeMode.system => 'builtin:system',
      ThemeMode.light => 'builtin:light',
      ThemeMode.dark => 'builtin:dark',
    };
    final nextState = themeState.copyWith(
      selectedId: targetId,
      pinnedWallpaper: null,
    );
    try {
      themes.saveState(nextState);
    } on FileSystemException catch (e) {
      themes.rememberUnpersistedState(nextState);
      if (mounted) {
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not save Settings theme: ${e.message}',
                'Design konnte nicht gespeichert werden: ${e.message}',
              ),
            ),
          ),
        );
      }
    }
    final legacy = WindowsThemeLibrary.legacyAppearanceName(targetId);
    if (legacy != null && themes.legacyAppearanceFile != null) {
      try {
        themes.legacyAppearanceFile!.parent.createSync(recursive: true);
        themes.legacyAppearanceFile!.writeAsStringSync(legacy);
      } on FileSystemException {
        /* Best-effort legacy sync. */
      }
    }
    if (!mounted) return;
    setState(() => themeState = nextState);
    _syncWindowFrame();
    await _themePageKey.currentState?.load();
  }

  void _previewThemePanelState(WindowsThemeState next) {
    if (themes.lastStateReadFailed) {
      _showResetStateSnackBar();
      return;
    }
    final previewChanged =
        next.previewFlip3d != themeState.previewFlip3d ||
        next.previewBigAutoRotate != themeState.previewBigAutoRotate;
    setState(() => themeState = next);
    _syncWindowFrame();
    if (previewChanged) {
      unawaited(_themePageKey.currentState?.load());
    }
    _themeSaveTimer?.cancel();
    _themeSaveTimer = Timer(const Duration(milliseconds: 250), () {
      if (mounted) unawaited(_persistThemePanelState(themeState));
    });
  }

  Future<void> _updateThemePanelState(WindowsThemeState next) async {
    _themeSaveTimer?.cancel();
    final wasReadFailed = themes.lastStateReadFailed;
    if (!_ensureReadableThemeState()) return;
    if (wasReadFailed) {
      _syncWindowFrame();
      unawaited(_themePageKey.currentState?.load());
      return;
    }
    final previewChanged =
        next.previewFlip3d != themeState.previewFlip3d ||
        next.previewBigAutoRotate != themeState.previewBigAutoRotate;
    final persisted = await _persistThemePanelState(next);
    if (!persisted || !mounted) return;
    final wallpaperReenabled = !themeState.applyWallpaper && next.applyWallpaper;
    setState(() => themeState = next);
    _syncWindowFrame();
    if (previewChanged) {
      unawaited(_themePageKey.currentState?.load());
    }
    if (wallpaperReenabled) {
      unawaited(_loadThemePlatform(checkExternalWallpaper: true));
    }
  }

  Future<bool> _persistThemePanelState(WindowsThemeState next) async {
    try {
      themes.saveState(next);
      return true;
    } on FileSystemException catch (e) {
      if (mounted) {
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not save theme settings: ${e.message}',
                'Theme-Einstellungen konnten nicht gespeichert werden: ${e.message}',
              ),
            ),
          ),
        );
      }
      return false;
    }
  }

  Future<void> _resetThemeSettingsState() async {
    _themeSaveTimer?.cancel();
    const fresh = WindowsThemeState();
    try {
      themes.resetState();
    } on FileSystemException catch (e) {
      if (mounted) {
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not save theme settings: ${e.message}',
                'Theme-Einstellungen konnten nicht gespeichert werden: ${e.message}',
              ),
            ),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() => themeState = fresh);
    _syncWindowFrame();
    await _themePageKey.currentState?.load();
    if (mounted) {
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Theme settings reset to defaults.',
              'Theme-Einstellungen auf Standard zurückgesetzt.',
            ),
          ),
        ),
      );
    }
  }

  Future<void> _applyCurrentThemeNow() async {
    if (themeBusy) return;
    if (!_ensureReadableThemeState()) return;
    final found = themes.findById(themeState.selectedId);
    if (found == null && themes.lastScanFailed) {
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Could not read your themes folder. Retry Reload before applying.',
              'Theme-Ordner konnte nicht gelesen werden. Vor dem Anwenden erneut laden.',
            ),
          ),
        ),
      );
      return;
    }
    setState(() => themeBusy = true);
    try {
      final targetId = found?.id ?? 'builtin:system';
      final res = await themes.applyTheme(
        targetId,
        wallpaper: targetId == themeState.selectedId
            ? themeState.pinnedWallpaper
            : null,
        overrideState: themeState,
      );
      if (!mounted) return;
      setState(() => themeState = res.state);
      _syncWindowFrame();
      _reportApplyOutcome(
        res.outcome,
        showSnackbar: res.outcome.failed.isNotEmpty,
      );
      await _themePageKey.currentState?.load();
      if (mounted && res.outcome.failed.isEmpty) {
        final skippedNote = res.outcome.skipped.isEmpty
            ? ''
            : t(
                ' (skipped: ${res.outcome.skipped.join(", ")})',
                ' (übersprungen: ${res.outcome.skipped.join(", ")})',
              );
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              '${t('Theme and Windows settings applied', 'Theme und Windows-Einstellungen angewendet')}$skippedNote.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => themeBusy = false);
    }
  }

  Future<void> _restoreWindowsBaseline() async {
    if (themeBusy) return;
    setState(() => themeBusy = true);
    try {
      _themeCapsEpoch++;
      final outcome = await themes.platform.restoreBaseline();
      final caps = await themes.platform.capabilities();
      final restoredAnything =
          outcome.restored.isNotEmpty || outcome.failed.isEmpty;
      final nextState = restoredAnything &&
              outcome.restored.contains('wallpaper')
          ? themeState.copyWith(pinnedWallpaper: null)
          : themeState;
      var stateSaveFailed = false;
      if (nextState.pinnedWallpaper != themeState.pinnedWallpaper) {
        try {
          themes.saveState(nextState);
        } on FileSystemException {
          stateSaveFailed = true;
          themes.rememberUnpersistedState(nextState);
        }
      }
      if (!mounted) return;
      final effectiveOutcomeHasBackup = outcome.fromPlatformError
          ? themeCapabilities.hasBackup
          : outcome.hasBackup;
      final refreshedCaps = caps.fromPlatformError
          ? WindowsThemeCapabilities(
              build: themeCapabilities.build,
              supportsWindowColors: themeCapabilities.supportsWindowColors,
              highContrast: themeCapabilities.highContrast,
              hasBackup: effectiveOutcomeHasBackup,
              appsLight: themeCapabilities.appsLight,
              systemLight: themeCapabilities.systemLight,
              borderAccent: themeCapabilities.borderAccent,
              taskbarAccent: themeCapabilities.taskbarAccent,
              accent: themeCapabilities.accent,
              textScale: themeCapabilities.textScale,
              fontFamily: themeCapabilities.fontFamily,
              fontSizePt: themeCapabilities.fontSizePt,
              wallpaper: themeCapabilities.wallpaper,
              liveWallpapers: themeCapabilities.liveWallpapers,
              attachedWallpapers: themeCapabilities.attachedWallpapers,
              liveWallpapersComplete: themeCapabilities.liveWallpapersComplete,
            )
          : WindowsThemeCapabilities(
              build: caps.build,
              supportsWindowColors: caps.supportsWindowColors,
              highContrast: caps.highContrast,
              hasBackup: effectiveOutcomeHasBackup || caps.hasBackup,
              appsLight: caps.appsLight,
              systemLight: caps.systemLight,
              borderAccent: caps.borderAccent,
              taskbarAccent: caps.taskbarAccent,
              accent: caps.accent,
              textScale: caps.textScale,
              fontFamily: caps.fontFamily,
              fontSizePt: caps.fontSizePt,
              wallpaper: caps.wallpaper,
              liveWallpapers: caps.liveWallpapers,
              attachedWallpapers: caps.attachedWallpapers,
              liveWallpapersComplete: caps.liveWallpapersComplete,
            );
      setState(() {
        themeState = nextState;
        themeCapabilities = refreshedCaps;
      });
      _syncWindowFrame(force: true);
      await _themePageKey.currentState?.load();
      if (!mounted) return;
      final failedItems = [
        ...outcome.failed,
        if (stateSaveFailed) 'state',
      ];
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            failedItems.isEmpty
                ? t(
                    'Original Windows look restored.',
                    'Ursprüngliches Windows-Design wiederhergestellt.',
                  )
                : restoredAnything
                ? t(
                    'Restored with warnings (${failedItems.join(", ")}).',
                    'Mit Hinweisen wiederhergestellt (${failedItems.join(", ")}).',
                  )
                : t(
                    'Could not restore original Windows look (${failedItems.join(", ")}).',
                    'Ursprüngliches Windows-Design konnte nicht wiederhergestellt werden (${failedItems.join(", ")}).',
                  ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => themeBusy = false);
    }
  }

  Future<void> _openOmarchyCatalog() async {
    final navContext = _navigator.currentContext;
    if (navContext == null) return;
    final selectedId = await showDialog<String>(
      context: navContext,
      builder: (_) => OmarchyGalleryDialog(
        library: themes,
        t: t,
        openUrl: open,
        onInstalled: ([changedThemeId]) async {
          themes.invalidateCache();
          var reloaded = themes.effectiveState;
          // If the currently active theme itself was updated or removed, clear
          // any stale pinned wallpaper path so replaced images can be applied.
          if (reloaded.pinnedWallpaper != null) {
            final cur = themes.findById(reloaded.selectedId);
            final matched = cur == null
                ? null
                : WindowsThemeLibrary.matchWallpaperPath(
                    cur,
                    reloaded.pinnedWallpaper,
                  );
            var clearPin =
                !themes.lastScanFailed && (cur == null || matched == null);
            if (!clearPin &&
                cur != null &&
                matched != null &&
                changedThemeId != null &&
                cur.id.toLowerCase() == changedThemeId.toLowerCase()) {
              final currentDigest = await computeFileSha256(matched);
              if (currentDigest != null &&
                  (reloaded.pinnedWallpaperDigest == null ||
                      currentDigest != reloaded.pinnedWallpaperDigest)) {
                clearPin = true;
              }
            }
            if (clearPin) {
              reloaded = reloaded.copyWith(
                pinnedWallpaper: null,
                pinnedWallpaperDigest: null,
              );
              try {
                themes.saveState(reloaded);
              } on FileSystemException {
                themes.rememberUnpersistedState(reloaded);
              }
            } else if (matched != null && matched != reloaded.pinnedWallpaper) {
              reloaded = reloaded.copyWith(
                pinnedWallpaper: matched,
                pinnedWallpaperDigest: reloaded.pinnedWallpaperDigest,
              );
              try {
                themes.saveState(reloaded);
              } on FileSystemException {
                themes.rememberUnpersistedState(reloaded);
              }
            }
          }
          if (mounted) {
            setState(() => themeState = reloaded);
            _syncWindowFrame();
          }
          await _themePageKey.currentState?.load();
        },
      ),
    );
    if (selectedId == null || !mounted || themeBusy) return;
    if (!_ensureReadableThemeState()) return;
    setState(() => themeBusy = true);
    try {
      // The library may have changed on disk while the catalog was open.
      themes.invalidateCache();
      if (themes.findById(selectedId) == null) {
        messenger.currentState?.clearSnackBars();
        messenger.currentState?.showSnackBar(SnackBar(content: Text(t(
          'This theme is no longer available in your library.',
          'Dieses Theme ist in deiner Bibliothek nicht mehr verfügbar.',
        ))));
        return;
      }
      final res = await themes.applyTheme(selectedId);
      if (!mounted) return;
      setState(() => themeState = res.state);
      _syncWindowFrame();
      _reportApplyOutcome(res.outcome);
    } on FileSystemException catch (error) {
      if (mounted) {
        messenger.currentState?.showSnackBar(SnackBar(content: Text(t(
          'Could not apply the theme: ${error.message}',
          'Theme konnte nicht angewendet werden: ${error.message}',
        ))));
      }
    } finally {
      if (mounted) {
        setState(() => themeBusy = false);
        await _themePageKey.currentState?.load();
      }
    }
  }

  Future<void> _importLocalThemeFolder() async {
    if (themeBusy) return;
    final picked = widget.pickDirectory != null
        ? await widget.pickDirectory!()
        : await getDirectoryPath(
            confirmButtonText: t('Import theme', 'Theme importieren'),
          );
    if (picked == null || picked.isEmpty || !mounted || themeBusy) return;
    setState(() => themeBusy = true);
    try {
      final rec = await themes.importLocalFolder(Directory(picked));
      await _themePageKey.currentState?.load();
      if (!mounted) return;
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Imported ${rec.name}.',
              '${rec.name} importiert.',
            ),
          ),
        ),
      );
    } on Object catch (e) {
      if (!mounted) return;
      messenger.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Could not import folder: $e',
              'Ordner konnte nicht importiert werden: $e',
            ),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => themeBusy = false);
      }
    }
  }

  Future<void> _toggleFavoriteTheme(String id) async {
    if (themeBusy) return;
    if (!_ensureReadableThemeState()) return;
    final favs = {...themeState.favorites};
    final lower = id.toLowerCase();
    final isOmarchy = lower.startsWith('omarchy:');
    final alreadyFavorited = favs.contains(id) ||
        (isOmarchy && favs.any((f) => f.toLowerCase() == lower));
    if (alreadyFavorited) {
      favs.remove(id);
      if (isOmarchy) {
        favs.removeWhere((f) => f.toLowerCase() == lower);
      }
    } else {
      favs.add(id);
    }
    final next = themeState.copyWith(favorites: favs);
    try {
      themes.saveState(next);
    } on FileSystemException catch (e) {
      if (mounted) {
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not save favorites: ${e.message}',
                'Favoriten konnten nicht gespeichert werden: ${e.message}',
              ),
            ),
          ),
        );
      }
      return;
    }
    setState(() => themeState = next);
  }

  Future<void> _setThemeToDefault() async {
    final navContext = _navigator.currentContext;
    if (themeBusy || navContext == null) return;
    final confirmed = await showDialog<bool>(
      context: navContext,
      builder: (ctx) => AlertDialog(
        title: Text(t('Set to Windows default?', 'Windows-Standard wiederherstellen?')),
        content: Text(t(
          'Restore your original Windows appearance? Your themes stay in the library.',
          'Das ursprüngliche Windows-Design wiederherstellen? Deine Themes bleiben in der Bibliothek.',
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('Cancel', 'Abbrechen'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('Set to Windows default', 'Windows-Standard wiederherstellen'))),
        ],
      ),
    );
    if (confirmed != true || !mounted || themeBusy) return;
    _themeSaveTimer?.cancel();
    _themeCapsEpoch++;
    setState(() => themeBusy = true);
    var message = t('Default theme restored.', 'Standarddesign wiederhergestellt.');
    try {
      await themes.resetToDefault();
      _themePageKey.currentState?.select('builtin:system');
    } catch (e) {
      message = t('Could not finish resetting themes: $e', 'Themes konnten nicht vollständig zurückgesetzt werden: $e');
    } finally {
      if (mounted) {
        themes.invalidateCache();
        setState(() {
          themeState = themes.effectiveState;
          themeBusy = false;
        });
        _syncWindowFrame(force: true);
        messenger.currentState?.showSnackBar(SnackBar(content: Text(message)));
        await _themePageKey.currentState?.load();
        if (mounted) await _loadThemePlatform();
      }
    }
  }

  Future<void> _removeInstalledTheme(String id) async {
    if (themeBusy) return;
    final rec = themes.findById(id);
    final navContext = _navigator.currentContext;
    if (rec == null || !rec.removable || navContext == null) return;
    final ok = await showDialog<bool>(
      context: navContext,
      builder: (ctx) => AlertDialog(
        title: Text(t('Remove theme', 'Theme entfernen')),
        content: Text(
          t(
            'Delete "${rec.name}" from your downloaded themes?',
            '„${rec.name}“ aus den heruntergeladenen Themes löschen?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('Cancel', 'Abbrechen')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('Remove', 'Entfernen')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || themeBusy) return;
    try {
      await themes.removeTheme(id);
    } on FileSystemException catch (e) {
      themes.invalidateCache();
      if (mounted) {
        setState(() => themeState = themes.effectiveState);
        _syncWindowFrame();
        messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              t(
                'Could not remove "${rec.name}": ${e.message}',
                '„${rec.name}“ konnte nicht entfernt werden: ${e.message}',
              ),
            ),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() => themeState = themes.effectiveState);
    _syncWindowFrame();
  }

  void _syncWindowFrame({bool force = false}) {
    final platformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final resolved = themes.resolveSettingsUiTheme(
      themeState,
      platformBrightness,
    );
    final isDark = resolved.brightness == Brightness.dark;
    final rec = themes.findById(themeState.selectedId);
    final bg = rec != null && themeState.selectedId != 'builtin:system' &&
            themeState.selectedId != 'builtin:light' &&
            themeState.selectedId != 'builtin:dark'
        ? rec.colors['background']
        : null;
    final fg = rec != null && bg != null ? rec.colors['foreground'] : null;
    final accent = rec != null && bg != null ? rec.accentHex : null;
    final key = '$isDark|$bg|$fg|$accent';
    if (!force && key == _lastWindowFrameKey) return;
    _lastWindowFrameKey = key;
    unawaited(
      themes.platform.setWindowFrame(
        dark: isDark,
        captionHex: bg,
        textHex: fg,
        borderHex: accent,
      ),
    );
  }

  Widget themePicker() => PopupMenuButton<ThemeMode>(
    tooltip: t('Settings theme', 'Design der Einstellungen'),
    initialValue: themeState.selectedId == 'builtin:system'
        ? ThemeMode.system
        : themeState.selectedId == 'builtin:light'
        ? ThemeMode.light
        : themeState.selectedId == 'builtin:dark'
        ? ThemeMode.dark
        : null,
    onSelected: _setBuiltinQuickTheme,
    icon: Icon(
      themeState.selectedId == 'builtin:system'
          ? Icons.brightness_auto_outlined
          : themeState.selectedId == 'builtin:light'
          ? Icons.light_mode_outlined
          : themeState.selectedId == 'builtin:dark'
          ? Icons.dark_mode_outlined
          : Icons.palette_outlined,
    ),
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
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 24, 12, 16),
        child: Column(children: [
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
          for (final i in _navOrder) ...[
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
        ]),
      ),
    );
  }

  Future<void> _showSettingsUpdates(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      child: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              UpdateSettingsSection(
                updater: _updater,
                language: t('en', 'de'),
                title: t('Maprisma Settings updates', 'Updates für Maprisma Settings'),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(t('Close', 'Schließen')),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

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
                    for (final i in _navOrder)
                      DropdownMenuItem(
                        value: i,
                        child: Text(t(sections[i].$1, sections[i].$2)),
                      ),
                  ],
                ),
              ),
      ),
      AbsorbPointer(
        absorbing: busy != null,
        child: UpdateHeaderButton(
          updater: _updater,
          language: t('en', 'de'),
          compact: true,
          onOpenSettings: () => _showSettingsUpdates(context),
        ),
      ),
      IconButton(
        icon: const Icon(Icons.system_update_alt_outlined),
        tooltip: t('Maprisma Settings updates', 'Updates für Maprisma Settings'),
        onPressed: busy == null ? () => _showSettingsUpdates(context) : null,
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
      _fetch,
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
      'shortcuts' => 'maprisma',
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
    WidgetsBinding.instance.addObserver(this);
    configureLanguage(t('en', 'de'));
    _updater = widget.updater ?? settingsUpdater();
    if (widget.startUpdater) unawaited(_updater.start());
    _jumpToPage(widget.page);
    if (widget.watchDesktopLayouts && Platform.isWindows) {
      desktopLayouts = DesktopLayouts(WindowsPresetStore.local());
      unawaited(desktopLayouts!.start());
    }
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
          'shortcuts' => 'maprisma',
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
    themes.systemLight =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.light;
    themeState = themes.loadState();
    if (themes.findById(themeState.selectedId) == null &&
        !themes.lastScanFailed &&
        !themes.lastStateReadFailed) {
      themeState = themeState.copyWith(
        selectedId: 'builtin:system',
        pinnedWallpaper: null,
        pinnedWallpaperDigest: null,
      );
      try {
        themes.saveState(themeState);
      } on FileSystemException {
        themes.rememberUnpersistedState(themeState);
      }
    }
    unawaited(_loadThemePlatform(checkExternalWallpaper: true));
    _syncWindowFrame();
    final store = manager;
    if (store != null &&
        windowsApps.keys.any((repo) => store.installed(repo) != null)) {
      overview = _fetch();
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_loadThemePlatform(checkExternalWallpaper: true));
    }
  }

  @override
  void didChangePlatformBrightness() {
    themes.systemLight =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.light;
    _syncWindowFrame(force: true);
    unawaited(_themePageKey.currentState?.load());
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _themeSaveTimer?.cancel();
    if (widget.updater == null) _updater.dispose();
    WidgetsBinding.instance.removeObserver(this);
    WindowsTrayClient.defaultClient.channel.setMethodCallHandler(null);
    if (notices != null) shellChannel.setMethodCallHandler(null);
    desktopLayouts?.dispose();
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

  ThemeData _cachedTheme(
    Brightness brightness,
    Map<String, String> colors,
    Map<String, String?> fonts,
    String? skin,
  ) {
    final key =
        '${skin ?? ''}|${fonts['ui'] ?? ''}|${fonts['mono'] ?? ''}|${jsonEncode(colors)}';
    final cached = _themeCache[brightness];
    if (cached != null && cached.key == key) return cached.theme;
    final built = appTheme(
      brightness,
      colors,
      12,
      fonts: fonts,
      skin: skin,
      explicitBrightness: colors.isNotEmpty ? brightness : null,
    );
    _themeCache[brightness] = (key: key, theme: built);
    return built;
  }

  @override
  Widget build(BuildContext context) {
    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    final resolved = themes.resolveSettingsUiTheme(
      themeState,
      platformBrightness,
    );
    final lightTheme = resolved.skin == null && resolved.brightness == Brightness.light
        ? _cachedTheme(Brightness.light, resolved.colors, resolved.fonts, null)
        : _cachedTheme(Brightness.light, const {}, resolved.fonts, null);
    final darkTheme = resolved.skin != null || resolved.brightness == Brightness.dark
        ? _cachedTheme(Brightness.dark, resolved.colors, resolved.fonts, resolved.skin)
        : _cachedTheme(Brightness.dark, const {}, resolved.fonts, null);

    return MaterialApp(
    navigatorKey: _navigator,
    scaffoldMessengerKey: messenger,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en'), Locale('de')],
    debugShowCheckedModeBanner: false,
    title: 'Maprisma Settings',
    themeMode: appearanceMode,
    theme: lightTheme,
    darkTheme: darkTheme,
    builder: (context, child) {
      if ((themeState.appFontScale - 1.0).abs() < 0.01 || child == null) {
        return child ?? const SizedBox.shrink();
      }
      final mq = MediaQuery.of(context);
      return MediaQuery(
        data: mq.copyWith(
          textScaler: TextScaler.linear(
            (mq.textScaler.scale(1.0) * themeState.appFontScale).clamp(0.5, 4.0),
          ),
        ),
        child: child,
      );
    },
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
                            ? ThemePage(
                                key: _themePageKey,
                                core: themeGallery,
                                searchFocus: focus,
                                paletteOnly: true,
                                showFavorites: true,
                                onToggleFavorite: _toggleFavoriteTheme,
                                onRemoveTheme: _removeInstalledTheme,
                                busy: themeBusy,
                                allowWallpaperApply: themeState.applyWallpaper,
                                extraActions: [
                                  FilledButton.tonalIcon(
                                    key: const ValueKey('omarchy-gallery-open'),
                                    onPressed: themeBusy ? null : _openOmarchyCatalog,
                                    icon: const Icon(Icons.explore_outlined, size: 18),
                                    label: Text(
                                      t('Discover themes', 'Themes entdecken'),
                                    ),
                                  ),
                                  IconButton(
                                    key: const ValueKey('theme-import-folder'),
                                    tooltip: t(
                                      'Import local theme folder',
                                      'Lokalen Theme-Ordner importieren',
                                    ),
                                    onPressed: themeBusy
                                        ? null
                                        : _importLocalThemeFolder,
                                    icon: const Icon(Icons.folder_open_outlined),
                                  ),
                                ],
                                groupTitles: (t('Built-in skins', 'Integrierte Skins'), t('Downloaded themes', 'Heruntergeladene Themes')),
                                topAction: OutlinedButton.icon(
                                  key: const ValueKey('theme-set-default'),
                                  onPressed: themeBusy ? null : _setThemeToDefault,
                                  icon: const Icon(Icons.restore),
                                  label: Text(t('Set to Windows default', 'Windows-Standard wiederherstellen')),
                                ),
                                bottomSection: WindowsThemePanel(
                                  state: themeState,
                                  capabilities: themeCapabilities,
                                  installedFonts: installedFonts,
                                  busy: themeBusy,
                                  t: t,
                                  onPreviewChanged: _previewThemePanelState,
                                  onChanged: _updateThemePanelState,
                                  onApplyNow: _applyCurrentThemeNow,
                                  onRestoreWindows: _restoreWindowsBaseline,
                                  stateReadFailed: themes.lastStateReadFailed,
                                  onResetState: themes.lastStateReadFailed
                                      ? () => unawaited(_resetThemeSettingsState())
                                      : null,
                                  onOpenWindowsSettings: open,
                                ),
                              )
                            : sections[section].$1 == 'Apps'
                            ? InstalledWindowsAppsPage(t: t, load: widget.readInstalledApps)
                            : sections[section].$1 == 'Presets'
                            ? WindowsPresetsPage(
                                layouts: desktopLayouts,
                                t: t,
                                manager: manager,
                                onGet: () {
                                  selectSection(1);
                                  setState(() {
                                    search.text = 'Presets';
                                    query = 'presets';
                                  });
                                },
                              )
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
                                        'Check for updates now',
                                        'Jetzt nach Updates suchen',
                                      ),
                                      onPressed:
                                          s.connectionState ==
                                              ConnectionState.waiting
                                          ? null
                                          : () => setState(() {
                                              catalog = checkCatalog(force: true);
                                            }),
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
  }

  late final manager = widget.createManager();
  String? busy;
  double progress = 0;

  Future<Catalog> checkCatalog({bool force = false}) async {
    final first = force ? null : overview;
    overview = null;
    final data = await (first ?? _fetch(force: force));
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
    if (action == 'keys') {
      await showWindowsAppKeys(context, t, name, executable: store.executable(repo).absolute.path);
      return;
    }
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
                              PopupMenuItem(value: 'keys', child: Text(t('Keyboard shortcuts', 'Tastenkombinationen'))),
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
