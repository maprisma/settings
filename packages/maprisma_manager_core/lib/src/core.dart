import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart' show atomicPrivateWrite, makePrivateFolder;
import 'package:maprisma_core_kit/skin.dart' show followSkin;

import 'translations.dart';

import 'about.dart';
import 'ai/ask_ai.dart' show DirectLocalServer, directLocalServers;
import 'ai/rules.dart';
import 'ai_update.dart';
import 'applications.dart';
import 'bar.dart';
import 'bluetooth.dart';
import 'catalog.dart';
import 'compat.dart';
import 'context.dart';
import 'desktop_look.dart';
import 'discovery.dart';
import 'displays.dart';
import 'effects.dart';
import 'icons.dart';
import 'animations.dart';
import 'window_border.dart';
import 'appearance_fonts.dart';
import 'input.dart';
import 'shortcuts.dart';
import 'presets_view.dart';
import 'theme_view.dart';
import 'jobs.dart';
import 'network.dart';
import 'notifications.dart';
import 'native.dart';
import 'paths.dart';
import 'plugins.dart';
import 'power.dart';
import 'local_catalog.dart';
import 'mirrors.dart';
import 'tuning.dart';
import 'procs.dart';
import 'protocol.dart';
import 'removal.dart';
import 'sources.dart';
import 'run.dart';
import 'sound.dart';
import 'status.dart';
import 'sysproc.dart';
import 'system_apps.dart';
import 'time_lang.dart';
import 'voice.dart';

/// The CLI lives under bin/ and Flutter lives at the bundle root.
final String coreVersion = _bundleVersion();

String _bundleVersion() {
  final dir = File(Platform.resolvedExecutable).parent;
  final root = dir.path.endsWith('${Platform.pathSeparator}bin') ? dir.parent : dir;
  try {
    final metadata = jsonDecode(File('${root.path}/data/flutter_assets/version.json').readAsStringSync());
    if (metadata is Map && metadata['version'] is String) {
      final value = (metadata['version'] as String).trim().split('+').first;
      if (value.isNotEmpty) return value;
    }
  } on FileSystemException {
    // Source runs and standalone test binaries have no Flutter bundle.
  } on FormatException {
    // Do not guess the installed version from malformed metadata.
  }
  return const String.fromEnvironment('MAPRISMA_SETTINGS_VERSION', defaultValue: 'unknown');
}

/// How long a fetch counts as fresh (plan: "fetch at most every 30 min unless forced").
const fetchInterval = Duration(minutes: 30);

/// Routes that read the found GitHub repos ([GitHub.resolveLinks]); a job keeps the ones of its
/// start (`jobs.start`).
const _usesLinks = {
  'apps.list', 'apps.get', 'git.fetch', 'github.refresh', 'jobs.start', 'apps.remove_plan',
  'discovered.list', 'discovered.clone', 'discovered.open_folder', 'discovered.add_to_catalog',
};

/// The core behind the protocol (docs/protocol.md): one JSON frame in, one out.
final class CoreService {
  /// What the start moved from the folders of the old name (Maprisma Manager), for `core.hello`.
  List<String> migrationNotes = const [];

  CoreService({
    required Map<String, String> environment,
    Paths? paths,
    DesktopId? desktop,
    Runner? runner,
    DateTime Function()? clock,
    int? uid,
    this.localServers = directLocalServers,
  }) {
    final real = paths == null;
    paths ??= Paths.fromEnvironment(environment);
    // The rename from Maprisma Manager: the folders of the old name, once (the real environment
    // only; tests call it themselves).
    if (real) migrationNotes = migrateLegacyFolders(paths);
    ctx = Ctx(
      paths: paths,
      environment: environment,
      desktop: desktop,
      runner: runner,
      clock: clock,
      uid: uid,
    );
    configureLanguage(ctx.settings.str('language'), environment);
    jobs = JobEngine(ctx);
    routes = {
      'core.hello': (_) async => {
        'version': coreVersion,
        'protocol': protocolVersion,
        'desktop': ctx.desktop.name,
        'projectsDir': ctx.projectsDir,
        'projectsSource': ctx.projectsSource,
        if (migrationNotes.isNotEmpty) 'migrated': migrationNotes,
      },
      'settings.get': (_) async {
        final settings = Settings.load(ctx.paths);
        return {
          'language': settings.str('language') ?? 'auto',
          'systemLanguage': systemLanguage(ctx.environment),
          'corners': settings.corners,
          'skin': settings.skin,
          'screenshot_key': settings.screenshotKey,
          'compat_background': settings.compatBackground,
          'ai_updates': settings.values['ai_updates'] == true,
          // The window's size as the user left it (rule 5a), null when missing or broken.
          'window_size': windowSize(settings.values['window_size']),
          // Hyprland: where the user left the window ([x, y]), null when missing or broken.
          'window_position': windowPosition(settings.values['window_position']),
          // The sidebar's order as the user dragged it (page names and "-" separators), null: the default.
          'sidebar_order': sidebarOrder(settings.values['sidebar_order']),
          // The sidebar's groups ({name, collapsed, pages}) as the user made them, null: the default
          // (or the older sidebar_order above, which the window turns into groups).
          'sidebar_groups': sidebarGroups(settings.values['sidebar_groups']),
          // The sidebar's width as the user dragged it (160…520 px), null: the default.
          'sidebar_width': sidebarWidth(settings.values['sidebar_width']),
          'hidden_pages': sidebarPageList(settings.values['hidden_pages'], excludeSettings: true),
          'sidebar_pinned': sidebarPageList(settings.values['sidebar_pinned']),
          'welcome_seen': settings.values['welcome_seen'] == true,
          // The shortcut overlay dialog's saved [width, height], null when unset.
          'shortcut_dialog_size': shortcutDialogSize(settings.values['shortcut_dialog_size']),
        };
      },
      'settings.language': (params) async {
        final value = params['language'];
        if (value != 'auto' && !languageNames.containsKey(value)) {
          throw RouteError('bad_params', 'language');
        }
        _saveSetting('language', value);
        configureLanguage(value as String, ctx.environment);
        return {'language': value};
      },
      // The settings menu: Corners (windows, slight, rounded, square), App skin and F12 saves a screenshot.
      'settings.set': (params) async {
        final key = params['key'], value = params['value'];
        final ok = switch (key) {
          'corners' => cornerSettings.contains(value),
          'skin' => skinSettings.contains(value),
          'screenshot_key' => value is bool,
          // Background desktop compatibility checks (systemd --user path + daily timer).
          'compat_background' => value is bool,
          // Let AI do the updates (off by default); its helper is the shared one (ai.set_helper).
          'ai_updates' => value is bool,
          // Sound › Amplification: volumes up to 150 %.
          'sound_amplify' => value is bool,
          // The window's size (GTK's [width, height]), saved after a resize.
          'window_size' => windowSize(value) != null,
          // Hyprland: the window's place ([x, y]), saved when it moved.
          'window_position' => windowPosition(value) != null,
          // The sidebar's order (page names, "-" a separator); null puts the default back.
          'sidebar_order' => value == null || sidebarOrder(value) != null,
          // The sidebar's groups; null puts the default back (and drops an older sidebar_order).
          'sidebar_groups' => value == null || sidebarGroups(value) != null,
          // The sidebar's width; null puts the default back.
          'sidebar_width' => value == null || sidebarWidth(value) != null,
          'hidden_pages' => value == null || sidebarPageList(value, excludeSettings: true) != null,
          'sidebar_pinned' => value == null || sidebarPageList(value) != null,
          'welcome_seen' => value is bool,
          // Resizable shortcut dialog dimensions [width, height].
          'shortcut_dialog_size' => shortcutDialogSize(value) != null,
          _ => false,
        };
        if (!ok) throw RouteError('bad_params', 'key, value');
        if (key == 'compat_background' && value is bool) {
          final err = await compat.setBackgroundEnabled(value);
          if (err != null) throw RouteError('unavailable', err);
        }
        _saveSetting(key as String, value);
        return {'key': key, 'value': value};
      },
      'desktop.look': (_) async => desktopLook(ctx),
      // Let AI do the updates (ai_update.dart): the helpers, one run at a time, polled.
      'ai.helpers': (_) async => ai.helpers(),
      // The AI page: the helper every Maprisma app uses (maprisma-ai/settings.json).
      'ai.set_helper': (params) => ai.setHelper(params),
      // The AI page: may the shared helper search the web (maprisma-ai/settings.json web_search).
      'ai.set_web_search': (params) => ai.setWebSearch(params),
      // The AI page: the Ask AI rules every Maprisma app enforces (docs/ask-ai-rules.md) and the log.
      'ai.rules': (_) async => askAiRulesView(ctx.paths, environment: ctx.environment),
      'ai.set_rule': (params) async {
        final kind = params['kind'], id = params['id'], on = params['on'], level = params['level'];
        if (level != null && level is! String || kind != null && (kind is! String || id is! String || on is! bool)) {
          throw RouteError('bad_params', 'level | kind, id, on');
        }
        try {
          writeAskAiRule(ctx.paths, level: level as String?, kind: kind as String?, id: id as String?, on: on as bool?);
        } on ArgumentError catch (e) {
          throw RouteError('bad_params', '${e.message}');
        } on FileSystemException catch (e) {
          throw RouteError('unreadable', e.message);
        }
        return askAiRulesView(ctx.paths, environment: ctx.environment);
      },
      'ai.reset_rules': (_) async {
        resetAskAiRules(ctx.paths);
        return askAiRulesView(ctx.paths, environment: ctx.environment);
      },
      'ai.log': (params) async => {'entries': readAskAiLog(ctx.paths, limit: params['limit'] is int ? params['limit'] as int : 100)},
      'ai.clear_log': (_) async {
        clearAskAiLog(ctx.paths);
        return {'entries': <Object>[]};
      },
      'ai.start': (params) async => ai.start(params),
      'ai.get': (_) async => ai.get(),
      'ai.cancel': (_) => ai.cancel(),
      'apps.list': (params) async {
        final status = StatusReader(_withDesktop(params));
        return {..._header(status.ctx), 'apps': await status.apps(), 'discovered': await discover(ctx)};
      },
      // End-user desktop compatibility checks (local probes + remote compat.json advisory feed).
      'compat.status': (_) => compat.status(),
      'compat.check': (params) => compat.check(
        forceFeed: params['force'] != false,
        allowNetwork: params['offline'] != true,
        notify: params['notify'] == true,
        waitForPacman: params['waitForPacman'] == true,
      ),
      'compat.dismiss': (params) => compat.dismiss(params),
      // New Maprisma apps the catalog doesn't know: shown only; a GitHub-only one can be cloned.
      'discovered.list': (_) => discover(ctx),
      'discovered.clone': (params) {
        final repo = params['repo'];
        if (repo is! String || !RegExp(r'^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$').hasMatch(repo) || repo.contains('..')) {
          throw RouteError('bad_params', 'repo (org/name)');
        }
        return cloneDiscovered(ctx, repo);
      },
      'discovered.add_to_catalog': (params) async {
        final name = params['name'];
        if (name is! String || name.trim().isEmpty) throw RouteError('bad_params', 'name');
        final d = await discover(ctx);
        final app = (d['apps'] as List)
            .cast<Map<String, dynamic>>()
            .where((a) => a['name'] == name)
            .firstOrNull;
        if (app == null) throw RouteError('not_found', 'discovered app "$name" not found');
        try {
          final spec = inferLocalAppSpec(app, ctx.paths);
          final entry = addLocalAppEntry(ctx.paths, spec);
          return {'added': true, 'id': entry.id, 'name': entry.name};
        } on FormatException catch (e) {
          throw RouteError('bad_params', e.message);
        } on FileSystemException catch (e) {
          throw RouteError('io_error', e.message);
        }
      },
      // The folder of a new app (one of discovered.list's), opened with xdg-open.
      'discovered.open_folder': (params) async {
        final name = params['name'];
        if (name is! String) throw RouteError('bad_params', 'name');
        final d = await discover(ctx);
        final app = (d['apps'] as List).cast<Map<String, dynamic>>().where((a) => a['name'] == name && a['folder'] != null).firstOrNull;
        if (app == null) throw RouteError('not_found', trf('no new app {0} with a folder', [name]));
        final open = ctx.runner.which('xdg-open');
        if (open == null) throw RouteError('unavailable', tr('xdg-open is missing'));
        if (!await jobs.startDetached(open, [app['folder'] as String])) throw RouteError('internal', tr('could not start xdg-open'));
        return {'name': name, 'folder': app['folder'], 'opened': true};
      },
      'apps.get': (params) async {
        final id = _app(params);
        final status = StatusReader(_withDesktop(params));
        return {..._header(status.ctx), 'app': (await status.apps(only: id, detail: true)).single};
      },
      'git.fetch': _fetch,
      'github.refresh': (params) async {
        final force = params['force'] ?? false;
        if (force is! bool) throw RouteError('bad_params', 'force');
        final only = params.containsKey('id') ? appSlugs(ctx, findApp(_app(params))!) : null;
        if (only != null && only.isEmpty) return {'force': force, 'repos': const [], 'facts': const {}, 'note': tr('not on GitHub')};
        return ctx.github.refresh(only: only, force: force);
      },
      'bar.get': (params) => Bar(ctx).get(params),
      'bar.place': (params) => _bar((b) => b.place(params)),
      'bar.move': (params) => _bar((b) => b.move(params)),
      'bar.remove': (params) => _bar((b) => b.remove(params)),
      'bar.apply': (params) => _bar((b) => b.applyWanted()),
      'jobs.start': (params) async => jobs.start(params),
      'jobs.get': (params) async => jobs.get(params),
      'jobs.list': (params) async => jobs.list(params),
      'jobs.cancel': (params) => jobs.cancel(params),
      'jobs.log': (params) async => jobs.readLog(params),
      'icons.get': (params) => icons.get(params),
      'icons.gallery': (params) => icons.gallery(params),
      'icons.set': (params) => icons.set(params),
      'icons.reset': (params) => icons.reset(params),
      // The Power page: the desktop's own settings app, or Maprisma Shell's idle times and the
      // power profile (power.dart).
      'power.get': (_) => power.get(),
      'power.set_idle': (params) => power.setIdle(params),
      'power.set_profile': (params) => power.setProfile(params),
      'power.open_native': (_) => power.openNative(),
      // Optimize › Rank mirrors (mirrors.dart): CachyOS's cachyos-rate-mirrors and its timer.
      'mirrors.get': (_) => mirrors.get(),
      'mirrors.rank': (_) => mirrors.rank(),
      'mirrors.set_timer': (params) => mirrors.setTimer(params),
      'mirrors.restore': (_) => mirrors.restore(),
      // Optimize › Network and Bluetooth (tuning.dart).
      'tune_net.get': (_) => tuneNet.get(),
      'tune_net.test_dns': (_) => tuneNet.testDns(),
      'tune_net.set_dns': (params) => tuneNet.setDns(params),
      'tune_net.set_powersave': (params) => tuneNet.setPowersave(params),
      'tune_net.set_bbr': (params) => tuneNet.setBbr(params),
      'tune_bt.get': (_) => tuneBt.get(),
      'tune_bt.set': (params) => tuneBt.set(params),
      // COSMIC's and KDE's own settings app for a page (native.dart).
      'native.get': (params) async => native.get(params),
      'native.open': (params) => native.open(params),
      // The Sound page on Hyprland (sound.dart, pactl).
      'sound.get': (_) => sound.get(),
      'sound.volume': (params) => sound.volume(params),
      'sound.mute': (params) => sound.mute(params),
      'sound.default': (params) => sound.setDefault(params),
      'sound.stream': (params) => sound.stream(params),
      'sound.profile': (params) => sound.profile(params),
      // The Notifications page: Maprisma Notifier's settings and history, Maprisma Shell's
      // popups on Hyprland, do not disturb per desktop (notifications.dart).
      'notifications.get': (_) => notifications.get(),
      'notifications.set': (params) => notifications.set(params),
      'notifications.set_shell': (params) => notifications.setShell(params),
      'notifications.clear_history': (_) => notifications.clearHistory(),
      // The Voice page: Maprisma Dictation's voice service through its CLI (voice.dart).
      'voice.get': (_) => voice.get(),
      'voice.set': (params) => voice.set(params),
      'voice.unset': (params) => voice.unset(params),
      'voice.download': (params) => voice.download(params),
      'voice.remove': (params) => voice.remove(params),
      'voice.try': (params) => voice.tryIt(params),
      'voice.tasks': (_) async => voice.tasks(),
      'voice.cancel': (params) => voice.cancel(params),
      'voice.status': (_) => voice.status(),
      'voice.wake_test': (params) => voice.wakeTest(params),
      'voice.noise_cancel': (params) => voice.setNoiseCancel(params),
      // Displays and Input devices on Hyprland (hypr-manager.lua, hypr_config.dart).
      'displays.get': (_) => displays.get(),
      'displays.set': (params) => displays.set(params),
      'displays.undo': (_) => displays.undo(),
      'displays.keep': (_) => displays.keep(),
      'displays.store': (params) => displays.store(params),
      'input.get': (_) => input.get(),
      'input.set': (params) => input.set(params),
      // Keyboard shortcuts on Hyprland (maprisma-settings-shortcuts.lua, shortcuts.dart).
      'shortcuts.get': (_) => shortcuts.get(),
      'shortcuts.targets': (_) => shortcuts.targets(),
      'shortcuts.add': (params) => shortcuts.add(params),
      'shortcuts.update': (params) => shortcuts.update(params),
      'shortcuts.rebind': (params) => shortcuts.rebind(params),
      'shortcuts.remove': (params) => shortcuts.remove(params),
      'shortcuts.reset': (params) => shortcuts.reset(params),
      'shortcuts.disable': (params) => shortcuts.disable(params),
      'shortcuts.restore': (params) => shortcuts.restore(params),
      'shortcuts.undo': (_) => shortcuts.undo(),
      'shortcuts.test': (params) => shortcuts.testAction(params),
      'shortcuts.capture': (params) => shortcuts.capture(params),
      // Hyprland's animations on the Appearance page (hypr-manager.lua, animations.dart).
      'animations.get': (_) => animations.get(),
      'animations.set': (params) => animations.set(params),
      'animations.setMany': (params) => animations.setMany(params),
      'animations.reset': (_) => animations.reset(),
      // Active window border thickness (KDE maprisma-tiling, COSMIC active_hint, Hyprland border_size).
      'appearance.border.get': (_) => windowBorder.get(),
      'appearance.border.set': (params) => windowBorder.set(params),
      'appearance.border.reset': (_) => windowBorder.reset(),
      // Hyprland window layout and visual effects (effects.dart).
      'appearance.effects.get': (params) => effects.get(params),
      'appearance.effects.set': (params) => effects.set(params),
      'appearance.effects.reset': (params) => effects.reset(params),
      // Fonts, text size, text rendering, CJK forms, cursor and shell text colour on the
      // Appearance page, on every desktop (appearance_fonts.dart).
      'appearance.get': (_) => appearance.get(),
      'appearance.set': (params) => appearance.set(params),
      'appearance.reset': (params) => appearance.reset(params),
      'appearance.install_font': (params) => appearance.installFont(params),
      // The Theme page: Maprisma Theme's themes, applied through its core (theme_view.dart).
      for (final route in ThemeViewService.libraryRoutes)
        'theme.$route': (params) => themeView.library(route, params),
      'theme.list': (_) => themeView.list(),
      'theme.wallpapers': themeView.wallpapers,
      'theme.apply': (params) => themeView.apply(params),
      'theme.set_wallpaper': (params) => themeView.setWallpaper(params),
      // The Presets page: workspace presets, app presets and saved presets through Maprisma Theme's core.
      'presets.load': (_) => presetsView.load(),
      'presets.set': (params) => presetsView.set(params),
      'presets.bulk': (params) => presetsView.bulk(params),
      'presets.reset': (_) => presetsView.reset(),
      'presets.apply_tiling': (_) => presetsView.applyTiling(),
      'presets.undo': (_) => presetsView.undo(),
      'presets.app_launchers': (_) => presetsView.appLaunchers(),
      'presets.app_add': (params) => presetsView.appAdd(params),
      'presets.app_save': (params) => presetsView.appSave(params),
      'presets.app_remove': (params) => presetsView.appRemove(params),
      'presets.app_remove_all': (_) => presetsView.appRemoveAll(),
      'presets.app_autostart': (params) => presetsView.appAutostart(params),
      'presets.app_restore': (params) => presetsView.appRestore(params),
      'presets.saved_save': (params) => presetsView.savedSave(params),
      'presets.saved_apply': (params) => presetsView.savedApply(params),
      'presets.saved_delete': (params) => presetsView.savedDelete(params),
      'presets.saved_assign': (params) => presetsView.savedAssign(params),
      // Network & Wireless and Bluetooth on Hyprland (nmcli, bluetoothctl).
      'network.get': (params) => network.get(params),
      'network.wifi': (params) => network.wifi(params),
      'network.up': (params) => network.up(params),
      'network.down': (params) => network.down(params),
      'network.forget': (params) => network.forget(params),
      'network.connect': (params) => network.connect(params),
      'network.devices': (params) => network.devices(params),
      'network.monitor': (params) => network.monitor(params),
      'bluetooth.get': (_) => bluetooth.get(),
      'bluetooth.power': (params) => bluetooth.power(params),
      'bluetooth.scan': (params) => bluetooth.scan(params),
      'bluetooth.connect': (params) => bluetooth.device('connect', params),
      'bluetooth.disconnect': (params) => bluetooth.device('disconnect', params),
      'bluetooth.forget': (params) => bluetooth.device('forget', params),
      'bluetooth.pair': (params) => bluetooth.device('pair', params),
      // Applications, Time & Language and About on Hyprland.
      'apps_default.get': (_) => applications.defaults(),
      'apps_default.set': (params) => applications.setDefault(params),
      'autostart.list': (_) async => applications.autostart(),
      'autostart.set': (params) async => applications.setAutostart(params),
      'autostart.add': (params) async => applications.add(params),
      'autostart.remove': (params) async => applications.remove(params),
      'time.get': (_) => timeLang.time(),
      'time.set_ntp': (params) => timeLang.setNtp(params),
      'time.set_timezone': (params) => timeLang.setTimezone(params),
      'locale.get': (_) => timeLang.locale(),
      'locale.set': (params) => timeLang.setLocale(params),
      'about.get': (_) => about.get(),
      'storage.get': (_) => about.storageOverview(),
      // The Plugins page: desktop plugins, Maprisma add-ons, AI agent plugins, Omarchy plugins.
      'plugins.check_updates': (_) => plugins.checkUpdates(),
      'plugins.list': (_) => plugins.list(),
      // Switches, updates or removes a plugin: one of the actions plugins.list gave it.
      'plugins.act': (params) {
        final key = params['key'], action = params['action'];
        if (key is! String || action is! String) throw RouteError('bad_params', 'key, action');
        return plugins.act(key, action);
      },
      // A plugin's folder (one plugins.list found), opened with xdg-open.
      'plugins.open_folder': (params) async {
        final key = params['key'];
        if (key is! String) throw RouteError('bad_params', 'key');
        final items = ((await plugins.list())['items'] as List).cast<Map<String, Object?>>();
        final path = '${items.where((i) => i['key'] == key).firstOrNull?['path'] ?? ''}';
        if (path.isEmpty) throw RouteError('not_found', trf('no plugin {0} with a folder', [key]));
        final folder = FileSystemEntity.isDirectorySync(path) ? path : File(path).parent.path;
        final open = ctx.runner.which('xdg-open');
        if (open == null) throw RouteError('unavailable', tr('xdg-open is missing'));
        if (!await jobs.startDetached(open, [folder])) throw RouteError('internal', tr('could not start xdg-open'));
        return {'key': key, 'folder': folder, 'opened': true};
      },
      // One read per page.
      'applications.get': (_) async => {...await applications.defaults(), 'autostart': applications.autostart()},
      'timelang.get': (_) async => {'time': await timeLang.time(), 'locale': await timeLang.locale()},
      'apps.open': (params) async {
        final app = findApp(_app(params))!;
        final cmd = app.open;
        if (cmd == null) throw RouteError('unavailable', trf('{0} has no window of its own', [app.name]));
        final exe = ctx.paths.expand(cmd.first);
        if (!isExecutableFile(exe)) throw RouteError('not_installed', trf('{0} is missing', [exe]));
        final ok = await jobs.startDetached(exe, cmd.skip(1).toList());
        if (!ok) throw RouteError('internal', trf('could not start {0}', [exe]));
        return {'id': app.id, 'opened': true};
      },
      // A GitHub page of an app (the details' link), opened with xdg-open.
      'links.open': (params) async {
        final url = params['url'];
        if (url is! String || !RegExp(r'^https://github\.com/[A-Za-z0-9._-]+(/[A-Za-z0-9._/-]*)?$').hasMatch(url) || url.contains('..')) {
          throw RouteError('bad_params', tr('url (a https://github.com/ page)'));
        }
        final open = ctx.runner.which('xdg-open');
        if (open == null) throw RouteError('unavailable', tr('xdg-open is missing'));
        final ok = await jobs.startDetached(open, [url]);
        if (!ok) throw RouteError('internal', tr('could not start xdg-open'));
        return {'url': url, 'opened': true};
      },
      'apps.remove_plan': (params) async {
        final id = _app(params);
        final del = params['delete_settings'] ?? false;
        if (del is! bool) throw RouteError('bad_params', 'delete_settings');
        return (await removePlan(ctx, findApp(id)!, deleteSettings: del)).json;
      },
      // Installed non-Maprisma apps (the top Apps page: system_apps.dart).
      'system_apps.list': (_) => systemApps.list(),
      'system_apps.check_updates': (params) => systemApps.checkUpdates(force: params['force'] == true),
      'system_apps.open': (params) => systemApps.open(params),
      'system_apps.open_url': (params) => systemApps.openUrl(params),
      'system_apps.autostart': (params) => systemApps.setAutostart(params),
      'system_apps.remove_plan': (params) => systemApps.removePlan(params),
      'system_jobs.start': (params) => systemApps.jobStart(params),
      'system_jobs.get': (params) async => systemApps.jobGet(params),
      'system_jobs.log': (params) async => systemApps.jobLog(params),
      'system_jobs.cancel': (params) async => systemApps.jobCancel(params),
    };
  }

  late final Ctx ctx;
  late final Map<String, Handler> routes;

  /// The job engine (install, update, reinstall, remove).
  late final JobEngine jobs;

  /// Desktop compatibility monitor (compat.*).
  late final CompatService compat = CompatService(ctx);

  /// The loopback model servers the AI helpers are looked for on (tests pass none, so a
  /// llama-server or Ollama running on the test machine is not taken for a helper).
  final List<DirectLocalServer> localServers;

  /// Let AI do the updates (ai.*).
  late final AiUpdater ai = AiUpdater(ctx, jobs, fetch: () => _fetch(const {}), localServers: localServers);

  /// The desktop's own settings app (native.*).
  late final NativeSettings native = NativeSettings(ctx, jobs.startDetached);

  /// The Displays and Input devices pages (displays.*, input.*); one service each for the
  /// whole session (Displays keeps what to undo).
  late final DisplaysService displays = DisplaysService(ctx);
  late final InputService input = InputService(ctx);
  late final ShortcutsService shortcuts = ShortcutsService(ctx, jobs.startDetached);

  /// Hyprland's animations (animations.*); one service, so changes go one after another.
  late final AnimationsService animations = AnimationsService(ctx);

  /// Active window border thickness (appearance.border.*).
  late final WindowBorderService windowBorder = WindowBorderService(ctx);

  /// Hyprland window layout and visual effects (appearance.effects.*).
  late final EffectsService effects = EffectsService(ctx);

  /// Fonts, text size, rendering, cursor (appearance.*); one service, so changes go one after another.
  late final AppearanceFontsService appearance = AppearanceFontsService(ctx, jobs.startDetached);

  /// The Theme page (theme.*): Maprisma Theme's core does the work.
  late final ThemeViewService themeView = ThemeViewService(ctx);

  /// The Presets page (presets.*): Maprisma Theme's core does the work.
  late final PresetsViewService presetsView = PresetsViewService(ctx, themeView);

  /// The Network & Wireless and Bluetooth pages (network.*, bluetooth.*).
  late final NetworkService network = NetworkService(ctx);
  late final BluetoothService bluetooth = BluetoothService(ctx);

  /// The Applications, Time & Language and About pages.
  late final ApplicationsService applications = ApplicationsService(ctx);
  late final TimeLangService timeLang = TimeLangService(ctx);
  late final AboutService about = AboutService(ctx);
  late final PluginsService plugins = PluginsService(ctx);

  /// The Sound page (sound.*).
  late final SoundService sound = SoundService(ctx);

  /// The Notifications page (notifications.*).
  late final NotificationsService notifications = NotificationsService(ctx, native);

  /// The Voice page (voice.*).
  late final VoiceService voice = VoiceService(ctx, sound);

  /// The Power page (power.*).
  late final PowerService power = PowerService(ctx, jobs.startDetached);

  /// The Optimize page's Rank mirrors (mirrors.*).
  late final MirrorsService mirrors = MirrorsService(ctx, jobs.startDetached);

  /// The Optimize page's Network and Bluetooth cards (tune_net.*, tune_bt.*).
  late final NetTuneService tuneNet = NetTuneService(ctx);
  late final BtTuneService tuneBt = BtTuneService(ctx);

  /// Bar icon changes (icons.*).
  late final IconService icons = IconService(ctx, jobs);

  /// Installed non-Maprisma apps (system_apps.*, system_jobs.*).
  late final SystemAppsService systemApps = SystemAppsService(ctx, jobs.startDetached);

  Future<Map<String, dynamic>> Function(List<ProcInfo> before)? _followPanel;

  /// Waits for cosmic-panel after a write; tests replace it (the jobs' bar steps use it too).
  Future<Map<String, dynamic>> Function(List<ProcInfo> before)? get followPanel => _followPanel;
  set followPanel(Future<Map<String, dynamic>> Function(List<ProcInfo> before)? f) {
    _followPanel = f;
    // the jobs' bar steps and the applet nudge after an install: replaced together, so a
    // replaced follow-up never meets a real cosmic-panel
    jobs.follow = f;
  }

  Future<Map<String, dynamic>> _bar(Future<Map<String, dynamic>> Function(Bar b) f) => f(Bar(ctx)
    ..follow = followPanel
    ..startTray = jobs.startTray
    ..stopTrays = (trays) => stopProcesses(trays, signaller: jobs.signaller, procRoot: ctx.paths.proc, uid: ctx.uid, grace: jobs.stopGrace));

  /// A `desktop` param shows the status as another desktop would see it.
  /// One setting into settings.json; the others stay (written whole, then renamed into place).
  void _saveSetting(String key, Object? value) {
    final settings = Map<String, dynamic>.of(Settings.load(ctx.paths).values);
    if ((key == 'skin' && value == followSkin) || ((key == 'sidebar_order' || key == 'sidebar_width') && value == null)) {
      settings.remove(key);
    } else if (key == 'sidebar_groups') {
      // The groups replace the older flat order either way.
      settings.remove('sidebar_order');
      if (value == null) {
        settings.remove(key);
      } else {
        settings[key] = sidebarGroups(value);
      }
    } else {
      settings[key] = value;
    }
    final file = File(ctx.paths.settingsFile);
    makePrivateFolder(file.parent.path);
    atomicPrivateWrite(file.path, jsonEncode(settings));
  }

  Ctx _withDesktop(Map<String, dynamic> params) {
    final raw = params['desktop'];
    if (raw == null) return ctx;
    final d = raw is String ? parseDesktop(raw) : null;
    if (d == null) throw RouteError('bad_params', 'desktop');
    if (d == ctx.desktop) return ctx;
    final other = Ctx(paths: ctx.paths, environment: ctx.environment, desktop: d, runner: ctx.runner, clock: ctx.clock, uid: ctx.uid)
      ..cloneUrlFor = ctx.cloneUrlFor;
    other.github.links = ctx.github.links;
    return other;
  }

  Map<String, dynamic> _header(Ctx c) {
    final f = c.flutter();
    return {
      'desktop': c.desktop.name,
      'projectsDir': c.projectsDir,
      'projectsSource': c.projectsSource,
      'flutter': f.exe,
      'flutterSource': f.source,
    };
  }

  String _app(Map<String, dynamic> params) {
    final id = params['id'];
    if (id is! String || id.isEmpty) throw RouteError('bad_params', 'id');
    if (findApp(id) == null) throw RouteError('not_found', trf('no app {0}', [id]));
    return canonicalAppId(id);
  }

  /// Fetches the configured upstream's remote of each input repo (of one app with `id`, else all)
  /// and its GitHub remote (the remote whose URL is the input's GitHub repo) when that is another
  /// one. Repos fetched (or tried) within [fetchInterval] are skipped unless `force` is true.
  Future<Map<String, dynamic>> _fetch(Map<String, dynamic> params) async {
    final force = params['force'] ?? false;
    if (force is! bool) throw RouteError('bad_params', 'force');
    final apps = params.containsKey('id') ? [findApp(_app(params))!] : catalog;
    final inputs = <String, Input>{};
    for (final a in apps) {
      for (final i in a.inputs) {
        inputs.putIfAbsent(i.repo, () => i);
      }
    }
    final now = ctx.clock();
    final results = await Future.wait([
      for (final input in inputs.values)
        () async {
          final repo = input.repo;
          final folder = ctx.repoFolder(repo);
          final before = await ctx.git.inspect(repo, folder);
          if (!before.isRepo) return {'repo': repo, 'fetched': false, 'skipped': before.present ? 'not a repo' : 'missing'};
          final upstream = before.upstream != null && before.upstreamRemote != null && before.upstreamRemote != '.' ? before.upstreamRemote : null;
          final slug = ctx.github.slugOf(input);
          final gh = slug == null ? null : await githubRemote(ctx, folder, slug, upstreamRemote: before.upstreamRemote);
          final remotes = [?upstream, if (gh != null && gh.name != upstream) gh.name];
          if (remotes.isEmpty) return {'repo': repo, 'fetched': false, 'skipped': 'no upstream'};
          final last = [before.lastFetch, ctx.fetchAttempts[repo]].whereType<DateTime>().fold<DateTime?>(
            null,
            (a, b) => a == null || b.isAfter(a) ? b : a,
          );
          if (!force && last != null && now.difference(last) < fetchInterval) {
            return {'repo': repo, 'fetched': false, 'skipped': 'recent', 'lastFetch': last.toUtc().toIso8601String()};
          }
          ctx.fetchAttempts[repo] = now;
          final fetched = <Map<String, dynamic>>[];
          for (final remote in remotes) {
            final r = await ctx.git.fetch(folder, remote);
            fetched.add({'remote': remote, 'fetched': r.ok, if (!r.ok) 'error': _firstLine(r.stderr), if (remote == gh?.name) 'github': true});
          }
          final after = await ctx.git.inspect(repo, folder);
          final ok = fetched.every((f) => f['fetched'] == true);
          Map<String, dynamic>? github;
          if (gh != null && after.head != null) {
            final branch = githubBranch(ctx.github.facts(slug!), after);
            final c = await ctx.git.compare(folder, '${gh.name}/$branch');
            github = {'remote': gh.name, 'ref': '${gh.name}/$branch', 'fetched': c.exists, 'behind': c.behind, 'relation': c.relation.name};
          }
          return {
            'repo': repo,
            'fetched': ok,
            if (!ok) 'error': fetched.firstWhere((f) => f['fetched'] != true)['error'],
            'remotes': fetched,
            if (upstream != null) ...{'behind': after.behind, 'relation': after.relation.name},
            'github': ?github,
          };
        }(),
    ]);
    return {'force': force, 'repos': results};
  }

  Future<Map<String, dynamic>> call(String method, [Map<String, dynamic> params = const {}]) async {
    final handler = routes[method];
    if (handler == null) throw RouteError('unknown_route', method);
    // The GitHub repos of catalog apps without one (folder remotes, the org's list), as the
    // folders are now: only for the routes that use them (not for job polls, the bar, icons).
    if (_usesLinks.contains(method)) await ctx.github.resolveLinks();
    return await handler(params);
  }

  Future<String> handleAsync(String frame) async {
    int? id;
    try {
      final request = Request.decode(frame);
      id = request.id;
      final result = await call(request.method, request.params);
      final out = jsonEncode({'id': id, 'result': result});
      if (out.length > maxResponse) return jsonEncode({'id': id, 'error': {'code': 'response_too_large'}});
      return out;
    } on RouteError catch (e) {
      return jsonEncode({'id': id, 'error': {'code': e.code, 'message': e.message}});
    } on FormatException {
      return jsonEncode({'id': id, 'error': {'code': 'bad_request'}});
    } on ServiceError catch (e) {
      return jsonEncode({'id': id, 'error': {'code': e.code, 'message': e.reason}});
    } catch (e) {
      return jsonEncode({'id': id, 'error': {'code': 'internal', 'message': '$e'}});
    }
  }
}

String _firstLine(String s) => s.trim().split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => 'failed');

/// A saved window size: [width, height], whole numbers 100…20000; else null.
/// A window place `[x, y]` (Hyprland's layout pixels, may be negative), or null.
/// The sidebar's order: page names (letters only, at most 64) and "-" for a separator, null when
/// it isn't such a list. Unknown names are kept: the window drops them (a page of a newer version).
List<String>? sidebarOrder(Object? value) {
  if (value is! List || value.isEmpty || value.length > 64) return null;
  final names = <String>[];
  for (final v in value) {
    if (v is! String || !(v == '-' || RegExp(r'^[A-Za-z]{1,32}$').hasMatch(v))) return null;
    if (v != '-' && names.contains(v)) return null;
    names.add(v);
  }
  return names;
}

/// The sidebar's groups: at most 32 of `{name, topic, collapsed, pages}` (topic: a built-in group's
/// id, lower-case letters, shown by its translated name while name is empty); a name of at most 40 characters
/// (control characters out, spaces folded, "" for a group without a name), pages as in
/// [sidebarOrder] and in one group only. Null when it isn't such a list.
List<Map<String, Object>>? sidebarGroups(Object? value) {
  if (value is! List || value.isEmpty || value.length > 32) return null;
  final seen = <String>{};
  final out = <Map<String, Object>>[];
  for (final g in value) {
    if (g is! Map) return null;
    final name = g['name'] ?? '', collapsed = g['collapsed'] ?? false, hidden = g['hidden'] ?? false, pages = g['pages'], topic = g['topic'] ?? '';
    if (name is! String || name.length > 200 || collapsed is! bool || hidden is! bool || pages is! List || pages.length > 64) return null;
    if (topic is! String || !(topic.isEmpty || RegExp(r'^[a-z]{1,32}$').hasMatch(topic))) return null;
    final clean = name.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]'), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
    final names = <String>[];
    for (final p in pages) {
      if (p is! String || !RegExp(r'^[A-Za-z]{1,32}$').hasMatch(p) || !seen.add(p)) return null;
      names.add(p);
    }
    out.add({'name': clean.length > 40 ? clean.substring(0, 40).trim() : clean, if (topic.isNotEmpty) 'topic': topic, 'collapsed': collapsed, if (hidden) 'hidden': true, 'pages': names});
  }
  return out;
}

List<String>? sidebarPageList(Object? value, {bool excludeSettings = false}) {
  if (value is! List || value.length > 64) return null;
  final seen = <String>{};
  final out = <String>[];
  for (final p in value) {
    if (p is! String || !RegExp(r'^[A-Za-z]{1,32}$').hasMatch(p)) return null;
    if (excludeSettings && p == 'settings') continue;
    if (seen.add(p)) out.add(p);
  }
  return out;
}

/// The sidebar's width: a whole number of pixels, 160…520; else null.
int? sidebarWidth(Object? value) => value is int && value >= 160 && value <= 520 ? value : null;

List<int>? windowPosition(Object? value) => value is List &&
        value.length == 2 &&
        value.every((v) => v is int && v.abs() <= 100000)
    ? [value[0] as int, value[1] as int]
    : null;

List<int>? windowSize(Object? value) => value is List &&
        value.length == 2 &&
        value.every((v) => v is int && v >= 100 && v <= 20000)
    ? [value[0] as int, value[1] as int]
    : null;
