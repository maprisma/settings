import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf, currentLanguage;
import 'package:maprisma_ui/update.dart';

import 'ai_page.dart';
import 'apps_page.dart';
import 'app_facts.dart' show updateReasons;
import 'bar_editor.dart';
import 'core_call.dart';
import 'jobs_model.dart';
import 'desktop_page.dart';
import 'notifications_page.dart';
import 'optimize_page.dart';
import 'pages.dart';
import 'plugins_page.dart';
import 'power_page.dart';
import 'presets_page.dart';
import 'settings_page.dart';
import 'skin.dart';
import 'storage_page.dart';
import 'system_apps_page.dart';
import 'theme_page.dart';
import 'theme.dart';
import 'voice_page.dart';
import 'wallpaper_page.dart';
import 'window.dart';

/// The window's pages, in the sidebar's order.
enum Section { systemApps, apps, plugins, network, bluetooth, appearance, theme, wallpaper, presets, bar, displays, sound, notifications, ai, voice, power, optimize, input, shortcuts, applications, time, storage, overview, about, settings }

/// The window as COSMIC Settings lays it out: a sidebar of pages left (icon and name, the open
/// one highlighted), the page right. Below [condensedBelow] the sidebar hides behind a toggle
/// that shows it over the whole window until a page is chosen. Ctrl+1…9 open a page, Ctrl+B the
/// bar, Ctrl+, the settings, Ctrl+F the list's filter. The sidebar's pages sit in groups the user
/// makes, names, folds, deletes and drags into the order they like (settings `sidebar_groups`;
/// Settings › Sidebar or a right-click puts the default back).
class ManagerHome extends StatefulWidget {
  const ManagerHome({
    super.key,
    required this.core,
    required this.jobs,
    required this.systemJobs,
    this.onRestart,
    this.checkOnStart = true,
    this.onLanguageChanged,
    this.languageSetting = 'auto',
    this.cornersSetting = 'windows',
    this.skinSetting = followSkin,
    this.screenshotKey = true,
    this.compatBackground = true,
    this.onSettingsChanged,
    this.page,
    this.updater,
  });
  final CoreCall core;

  /// The first page (a Section's name); a later `--page` comes through AppWindow.onOpen.
  final String? page;
  final JobsModel jobs;
  final JobsModel systemJobs;
  final VoidCallback? onRestart;
  final bool checkOnStart;
  final Future<void> Function()? onLanguageChanged, onSettingsChanged;
  final String languageSetting, cornersSetting, skinSetting;
  final bool screenshotKey;
  final bool compatBackground;
  final Updater? updater;
  @override
  State<ManagerHome> createState() => ManagerHomeState();
}

/// COSMIC's condensed window: below 280 + 8 + 360 px the sidebar hides behind a toggle.
const condensedBelow = 648.0;

class ManagerHomeState extends State<ManagerHome> {
  Section section = Section.systemApps;

  /// Condensed: the sidebar is shown over the page.
  bool navOpen = false;
  final systemAppsKey = GlobalKey<SystemAppsPageState>();
  final appsKey = GlobalKey<AppsPageState>();
  final shortcutsSearchFocus = FocusNode();
  String? wallpaperSlug;
  final wallpaperSearchFocus = FocusNode();
  final themeSearchFocus = FocusNode();
  final ValueNotifier<int> _refreshTrigger = ValueNotifier<int>(0);

  /// The desktop as apps.list told it ('other': no bar of ours, so no Bar page).
  String desktop = 'cosmic';

  /// The sidebar's groups ([defaultGroups] until the saved ones load).
  List<NavGroup> groups = defaultGroups();
  Set<String> hiddenPages = <String>{};
  List<String> pinnedPages = <String>[];
  bool showHiddenSidebar = false;
  bool welcomeSeen = false;

  static const everydayPages = <String>{
    'systemApps', 'apps', 'applications', 'shortcuts', 'network', 'bluetooth', 'appearance', 'theme', 'wallpaper',
    'displays', 'sound', 'input', 'power', 'time', 'storage', 'overview', 'about', 'settings',
  };

  final List<Section> _navHistory = <Section>[Section.systemApps];
  int _navIndex = 0;

  /// The sidebar's width as the user dragged its edge ([Sidebar.defaultWidth] by default).
  double sidebarWidth = Sidebar.defaultWidth;

  /// The sidebar's edge was dragged by [dx] (kept within [Sidebar.minWidth]…[Sidebar.maxWidth]).
  void resizeSidebar(double dx) => setState(() => sidebarWidth = (sidebarWidth + dx).clamp(Sidebar.minWidth, Sidebar.maxWidth));

  /// The width is saved when the drag ends; [reset] (a double-click) puts the default back.
  Future<void> saveSidebarWidth({bool reset = false}) async {
    if (reset) setState(() => sidebarWidth = Sidebar.defaultWidth);
    try {
      await widget.core('settings.set', {'key': 'sidebar_width', 'value': reset ? null : sidebarWidth.round()});
    } catch (_) {}
  }

  /// A separator line in an older saved flat order (`sidebar_order`).
  static const separator = '-';

  /// The default groups, by topic (as KDE's System Settings, macOS and Windows group theirs), each
  /// named by [topicName] in the window's language; Settings last on its own (as COSMIC Settings).
  static const topics = <(String, List<Section>)>[
    ('apps', [Section.systemApps, Section.apps, Section.plugins, Section.applications, Section.notifications, Section.shortcuts]),
    ('network', [Section.network, Section.bluetooth]),
    ('look', [Section.appearance, Section.theme, Section.wallpaper, Section.presets, Section.bar]),
    ('devices', [Section.displays, Section.sound, Section.input]),
    ('ai', [Section.ai, Section.voice]),
    ('system', [Section.overview, Section.power, Section.optimize, Section.time, Section.storage, Section.about]),
    ('', [Section.settings]),
  ];

  static List<NavGroup> defaultGroups() {
    final groups = [for (final (topic, pages) in topics) NavGroup(topic: topic, pages: [for (final s in pages) s.name])];
    // a page no topic has yet goes into System
    final placed = {for (final g in groups) ...g.pages};
    groups[groups.length - 2].pages.addAll([for (final s in Section.values) if (!placed.contains(s.name)) s.name]);
    return groups;
  }

  /// A built-in group's name (its topic) in the window's language.
  static String topicName(String topic) => switch (topic) {
    'apps' => tr('Apps & Windows'),
    'network' => tr('Network'),
    'look' => tr('Appearance & Style'),
    'devices' => tr('Input & Output'),
    'ai' => tr('AI & Voice'),
    'system' => tr('System'),
    _ => '',
  };

  /// Strips leading, trailing, and consecutive [separator] entries.
  static List<String> normalizeSeparators(List<String> list) {
    final out = <String>[];
    for (final e in list) {
      if (e == separator && (out.isEmpty || out.last == separator)) continue;
      out.add(e);
    }
    while (out.isNotEmpty && out.last == separator) {
      out.removeLast();
    }
    return out;
  }

  /// An older saved flat order made fit: unknown names and doubled/leading/trailing separators
  /// go, pages added since it was saved come in after the page they follow.
  static List<String> mergeOrder(List? saved) {
    if (saved == null || saved.isEmpty) return [for (final (i, g) in defaultGroups().indexed) ...[if (i > 0) separator, ...g.pages]];
    final known = {for (final s in Section.values) s.name};
    final out = <String>[];
    for (final v in saved) {
      if (v == separator) {
        if (out.isEmpty || out.last == separator) continue;
        out.add(separator);
      } else if (v is String && known.contains(v) && !out.contains(v)) {
        out.add(v);
      }
    }
    for (final (i, s) in Section.values.indexed) {
      if (out.contains(s.name)) continue;
      final before = i == 0 ? -1 : out.indexOf(Section.values[i - 1].name);
      out.insert(before + 1, s.name);
    }
    return normalizeSeparators(out);
  }

  /// A flat order's separators become group boundaries.
  static List<NavGroup> groupsFromOrder(List<String> order) {
    final out = [NavGroup()];
    for (final e in order) {
      if (e == separator) {
        out.add(NavGroup());
      } else {
        out.last.pages.add(e);
      }
    }
    return out;
  }

  /// Saved groups made fit: unknown or doubled pages go, pages added since they were saved come
  /// in after the page they follow in the enum (else at the start of the first group).
  static List<NavGroup> mergeGroups(List? saved) {
    if (saved == null || saved.isEmpty) return defaultGroups();
    final known = {for (final s in Section.values) s.name};
    final seen = <String>{};
    final out = <NavGroup>[];
    for (final g in saved) {
      if (g is! Map) continue;
      out.add(NavGroup(
        name: g['name'] is String ? g['name'] as String : '',
        topic: g['topic'] is String ? g['topic'] as String : '',
        collapsed: g['collapsed'] == true,
        hidden: g['hidden'] == true,
        pages: [for (final p in (g['pages'] as List?) ?? const []) if (p is String && known.contains(p) && seen.add(p)) p],
      ));
    }
    if (out.isEmpty) return defaultGroups();
    for (final (i, s) in Section.values.indexed) {
      if (seen.contains(s.name)) continue;
      final before = i == 0 ? null : Section.values[i - 1].name;
      final home = before == null ? null : out.where((g) => g.pages.contains(before)).firstOrNull;
      if (home == null) {
        out.first.pages.insert(0, s.name);
      } else {
        home.pages.insert(home.pages.indexOf(before!) + 1, s.name);
      }
      seen.add(s.name);
    }
    return out;
  }

  bool _systemShown(String page) => page != Section.bar.name || desktop != 'other';

  bool _shown(String page) {
    if (!_systemShown(page)) return false;
    if (page == Section.settings.name || showHiddenSidebar) return true;
    if (hiddenPages.contains(page)) return false;
    for (final g in groups) {
      if (g.hidden && g.pages.contains(page)) return false;
    }
    return true;
  }

  int get userHiddenCount {
    final set = <String>{...hiddenPages};
    var emptyHiddenGroups = 0;
    for (final g in groups) {
      if (g.hidden) {
        if (g.pages.isEmpty) {
          emptyHiddenGroups++;
        } else {
          set.addAll(g.pages);
        }
      }
    }
    set.remove(Section.settings.name);
    return set.length + emptyHiddenGroups;
  }

  /// The sidebar's groups on this desktop (no Bar without a bar of ours; hidden groups/pages omitted unless Show Hidden is on, except Settings).
  List<NavGroup> get shownGroups => [
    for (final g in groups)
      if (showHiddenSidebar || g.pages.contains(Section.settings.name) || (!g.hidden && (g.pages.isEmpty || g.pages.any(_shown))))
        g.copyWith(pages: [for (final p in g.pages) if (_shown(p)) p]),
  ];

  List<Section> get sections => [
    for (final p in pinnedPages) if (_shown(p)) Section.values.byName(p),
    for (final g in shownGroups)
      for (final p in g.pages)
        if (!pinnedPages.contains(p)) Section.values.byName(p),
  ];

  List<Section> get allSearchSections => [
    for (final g in groups)
      for (final p in g.pages)
        if (_systemShown(p)) Section.values.byName(p),
  ];

  /// The sidebar's groups were changed to [shown]: hidden groups and hidden pages stay in their
  /// place, and the groups are saved.
  void setGroups(List<NavGroup> shown) {
    final next = [for (final g in shown) g.copyWith(pages: List.of(g.pages))];
    final shownIds = {for (final g in next) g.id};
    for (final (gi, old) in groups.indexed) {
      if (!shownIds.contains(old.id) && (old.hidden || old.pages.any((p) => !_shown(p)))) {
        next.insert(min(gi, next.length), old.copyWith(pages: <String>[]));
      }
    }
    if (next.isEmpty) next.add(NavGroup());
    for (final old in groups) {
      for (final (i, p) in old.pages.indexed) {
        if (next.any((g) => g.pages.contains(p))) continue;
        if (_shown(p) && !old.hidden) continue;
        final home = next.where((g) => g.id == old.id).firstOrNull ?? next.first;
        home.pages.insert(min(i, home.pages.length), p);
      }
    }
    setState(() => groups = next);
    unawaited(_saveGroups(next));
  }

  /// The default groups and order back (the saved ones are removed).
  void resetOrder() {
    setState(() {
      showHiddenSidebar = false;
      groups = defaultGroups();
      hiddenPages = <String>{};
      pinnedPages = <String>[];
    });
    unawaited(_saveGroups(null));
    unawaited(_saveSetting('hidden_pages', null));
    unawaited(_saveSetting('sidebar_pinned', null));
  }

  Future<void> _saveSetting(String key, Object? value) async {
    try {
      await widget.core('settings.set', {'key': key, 'value': value});
    } catch (_) {}
  }

  void togglePageHidden(String page) {
    if (page == Section.settings.name) return;
    final next = Set<String>.from(hiddenPages);
    if (!next.add(page)) next.remove(page);
    setState(() {
      hiddenPages = next;
      if (!_shown(section.name)) {
        section = sections.isNotEmpty ? sections.first : Section.settings;
      }
    });
    unawaited(_saveSetting('hidden_pages', next.toList()));
  }

  void toggleGroupHidden(int groupId) {
    final next = [
      for (final g in groups)
        if (g.id == groupId && !g.pages.contains(Section.settings.name))
          g.copyWith(hidden: !g.hidden)
        else
          g,
    ];
    setState(() {
      groups = next;
      if (!_shown(section.name)) {
        section = sections.isNotEmpty ? sections.first : Section.settings;
      }
    });
    unawaited(_saveGroups(next));
  }

  void deleteGroup(int groupId) {
    final gi = groups.indexWhere((g) => g.id == groupId);
    if (gi < 0 || groups.length <= 1) return;
    final next = Sidebar.deleted(groups, gi);
    setState(() => groups = next);
    unawaited(_saveGroups(next));
  }

  void togglePagePinned(String page) {
    final next = List<String>.from(pinnedPages);
    if (next.contains(page)) {
      next.remove(page);
    } else {
      next.add(page);
    }
    setState(() => pinnedPages = next);
    unawaited(_saveSetting('sidebar_pinned', next));
  }

  void applySidebarPreset(String preset) {
    final nextHidden = preset == 'everyday'
        ? {for (final s in Section.values) if (!everydayPages.contains(s.name) && s != Section.settings) s.name}
        : <String>{};
    final nextGroups = [for (final g in groups) g.copyWith(hidden: false)];
    setState(() {
      hiddenPages = nextHidden;
      groups = nextGroups;
      if (!_shown(section.name)) {
        section = sections.isNotEmpty ? sections.first : Section.settings;
      }
    });
    unawaited(_saveSetting('hidden_pages', nextHidden.toList()));
    unawaited(_saveGroups(nextGroups));
  }

  void restoreHiddenSidebar() {
    final nextGroups = [for (final g in groups) g.copyWith(hidden: false)];
    setState(() {
      showHiddenSidebar = false;
      hiddenPages = <String>{};
      groups = nextGroups;
    });
    unawaited(_saveSetting('hidden_pages', <String>[]));
    unawaited(_saveGroups(nextGroups));
  }

  void toggleShowHiddenSidebar() => setState(() => showHiddenSidebar = !showHiddenSidebar);

  void dismissWelcome() {
    setState(() => welcomeSeen = true);
    unawaited(_saveSetting('welcome_seen', true));
  }

  Future<void> _saveGroups(List<NavGroup>? value) async {
    try {
      await widget.core('settings.set', {'key': 'sidebar_groups', 'value': value == null ? null : [for (final g in value) g.toJson()]});
    } catch (_) {
      // Not saved: the groups hold until the window closes.
    }
  }

  Future<void> _loadOrder() async {
    try {
      final r = await widget.core('settings.get');
      if (!mounted) return;
      if (r['sidebar_width'] is int) setState(() => sidebarWidth = (r['sidebar_width'] as int).toDouble().clamp(Sidebar.minWidth, Sidebar.maxWidth));
      if (r['sidebar_groups'] is List) {
        setState(() => groups = mergeGroups(r['sidebar_groups'] as List));
      } else if (r['sidebar_order'] is List) {
        setState(() => groups = groupsFromOrder(mergeOrder(r['sidebar_order'] as List)));
      }
      if (r['hidden_pages'] is List) {
        final known = {for (final s in Section.values) s.name};
        setState(() => hiddenPages = {
          for (final p in r['hidden_pages'] as List)
            if (p is String && known.contains(p) && p != Section.settings.name) p,
        });
      }
      if (r['sidebar_pinned'] is List) {
        final known = {for (final s in Section.values) s.name};
        setState(() => pinnedPages = [
          for (final p in r['sidebar_pinned'] as List)
            if (p is String && known.contains(p)) p,
        ]);
      }
      if (r['welcome_seen'] == true) {
        setState(() => welcomeSeen = true);
      }
    } catch (_) {}
  }

  static IconData icon(Section s, {bool on = false}) => switch (s) {
    Section.systemApps => on ? Icons.apps : Icons.apps_outlined,
    Section.apps => on ? Icons.widgets : Icons.widgets_outlined,
    Section.plugins => on ? Icons.extension : Icons.extension_outlined,
    Section.network => on ? Icons.wifi : Icons.wifi_outlined,
    Section.bluetooth => on ? Icons.bluetooth : Icons.bluetooth_outlined,
    Section.appearance => on ? Icons.palette : Icons.palette_outlined,
    Section.theme => on ? Icons.style : Icons.style_outlined,
    Section.wallpaper => on ? Icons.wallpaper : Icons.wallpaper_outlined,
    Section.presets => on ? Icons.view_quilt : Icons.view_quilt_outlined,
    Section.bar => on ? Icons.view_week : Icons.view_week_outlined,
    Section.displays => on ? Icons.monitor : Icons.monitor_outlined,
    Section.sound => on ? Icons.volume_up : Icons.volume_up_outlined,
    Section.notifications => on ? Icons.notifications : Icons.notifications_outlined,
    Section.ai => on ? Icons.auto_awesome : Icons.auto_awesome_outlined,
    Section.voice => on ? Icons.mic : Icons.mic_outlined,
    Section.power => on ? Icons.power_settings_new : Icons.power_settings_new_outlined,
    Section.optimize => on ? Icons.speed : Icons.speed_outlined,
    Section.input => on ? Icons.keyboard : Icons.keyboard_outlined,
    Section.shortcuts => on ? Icons.keyboard_command_key : Icons.keyboard_command_key_outlined,
    Section.applications => on ? Icons.rocket_launch : Icons.rocket_launch_outlined,
    Section.time => on ? Icons.schedule : Icons.schedule_outlined,
    Section.overview => on ? Icons.dashboard : Icons.dashboard_outlined,
    Section.storage => on ? Icons.storage : Icons.storage_outlined,
    Section.about => on ? Icons.info : Icons.info_outlined,
    Section.settings => on ? Icons.settings : Icons.settings_outlined,
  };

  static String name(Section s) => switch (s) {
    Section.systemApps => tr('Apps'),
    Section.apps => tr('Maprisma Apps'),
    Section.plugins => tr('Plugins'),
    Section.network => tr('Network & Wireless'),
    Section.bluetooth => tr('Bluetooth'),
    Section.appearance => tr('Appearance'),
    Section.theme => tr('Theme'),
    Section.wallpaper => tr('Wallpaper'),
    Section.presets => tr('Presets'),
    Section.bar => tr('Bar'),
    Section.displays => tr('Displays'),
    Section.sound => tr('Sound'),
    Section.notifications => tr('Notifications'),
    Section.ai => tr('AI'),
    Section.voice => tr('Voice'),
    Section.power => tr('Power'),
    Section.optimize => tr('Optimize'),
    Section.input => tr('Input devices'),
    Section.shortcuts => tr('Shortcuts'),
    Section.applications => tr('Applications'),
    Section.time => tr('Time & Language'),
    Section.overview => tr('Overview'),
    Section.storage => tr('Storage & System'),
    Section.about => tr('About'),
    Section.settings => tr('Settings'),
  };

  /// Searchable keywords for the Ctrl+K Quick Search command palette.
  static String keywords(Section s) => switch (s) {
    Section.systemApps => tr('apps installed packages updates pacman flatpak uninstall'),
    Section.plugins => tr('plugins add-ons extensions widgets applets kwin scripts effects skills mcp servers claude omarchy'),
    Section.apps => tr('maprisma apps launcher theme mail narrator translator playground dictation install update'),
    Section.network => tr('network wifi wireless ethernet vpn lan devices monitor ip connections bandwidth'),
    Section.bluetooth => tr('bluetooth bt headphones speaker mouse keyboard pair devices'),
    Section.appearance => tr('appearance animations hyprland look windows rounding blur'),
    Section.theme => tr('theme themes colors dark light wallpapers favorites palette'),
    Section.wallpaper => tr('wallpaper backgrounds images desktop wallhaven workspaces'),
    Section.presets => tr('presets workspaces tiling layouts split autostart app presets'),
    Section.bar => tr('bar panel dock applets tray icons top bar'),
    Section.displays => tr('displays monitors screen resolution refresh rate scale hdr vrr orientation'),
    Section.sound => tr('sound audio volume pipewire microphone speaker output input mute amplification'),
    Section.notifications => tr('notifications alerts dnd do not disturb notifier history popups'),
    Section.ai => tr('ai assistant helper rules claude codex gemini updates web search'),
    Section.voice => tr('voice dictation speech whisper wake word noise cancel pipewire microphone'),
    Section.power => tr('power battery performance balanced power saver idle sleep suspend lock'),
    Section.optimize => tr('optimize mirrors dns bbr tcp wifi powersave bluetooth tuning speed pacman'),
    Section.input => tr('input keyboard mouse touchpad layout repeat rate natural scroll'),
    Section.shortcuts => tr('shortcuts keybindings hotkeys keys binds conflicts cheat sheet chords'),
    Section.applications => tr('applications default apps browser terminal file manager autostart'),
    Section.time => tr('time clock timezone ntp date locale language region'),
    Section.overview => tr('Quick start'),
    Section.storage => tr('storage disk partition nvme ssd luks btrfs fstab ram memory cpu gpu free space'),
    Section.about => tr('about system hardware cpu gpu memory kernel version os'),
    Section.settings => tr('settings language corners skin screenshot f12 preferences'),
  };

  /// Refreshes whichever section is currently open (F5 / Ctrl+R).
  void refreshCurrentPage() {
    if (section == Section.systemApps) {
      unawaited(systemAppsKey.currentState?.checkUpdates(force: true));
    } else if (section == Section.apps) {
      unawaited(appsKey.currentState?.checkUpdates(force: true));
    } else if (section == Section.settings) {
      unawaited(widget.onSettingsChanged?.call());
    } else {
      _refreshTrigger.value++;
    }
  }

  /// Opens the Ctrl+K global quick-search command palette and jumps to the picked section.
  Future<void> openQuickSearch() async {
    if (!mounted) return;
    final picked = await showDialog<Section>(
      context: context,
      builder: (_) => QuickSearchDialog(
        sections: allSearchSections,
        current: section,
        hiddenPages: {for (final s in allSearchSections) if (!_shown(s.name)) s},
      ),
    );
    if (picked != null && mounted) open(picked);
  }

  /// Opens the Navigation & sidebar legend dialog.
  Future<void> openLegend() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => const SidebarLegendDialog(),
    );
  }

  void open(Section s, {bool fromHistory = false}) {
    if (navOpen) setState(() => navOpen = false);
    if (!allSearchSections.contains(s) || s == section) return;
    final left = section;
    if (!fromHistory) {
      if (_navIndex < _navHistory.length - 1) {
        _navHistory.removeRange(_navIndex + 1, _navHistory.length);
      }
      _navHistory.add(s);
      if (_navHistory.length > 40) _navHistory.removeAt(0);
      _navIndex = _navHistory.length - 1;
    }
    setState(() => section = s);
    // Back on either list: the keyboard goes to its filter again.
    if (s == Section.systemApps) WidgetsBinding.instance.addPostFrameCallback((_) => systemAppsKey.currentState?.filterFocus.requestFocus());
    if (s == Section.apps) WidgetsBinding.instance.addPostFrameCallback((_) => appsKey.currentState?.filterFocus.requestFocus());
    // Back from the bar: the list shows the bar states as they are now.
    if (left == Section.bar) unawaited(appsKey.currentState?.reload());
    if (left == Section.shortcuts) {
      unawaited(appsKey.currentState?.reloadShortcuts());
      unawaited(systemAppsKey.currentState?.reloadShortcuts());
    }
  }

  void navBack() {
    if (_navIndex > 0) {
      _navIndex -= 1;
      open(_navHistory[_navIndex], fromHistory: true);
    }
  }

  void navForward() {
    if (_navIndex < _navHistory.length - 1) {
      _navIndex += 1;
      open(_navHistory[_navIndex], fromHistory: true);
    }
  }

  bool _keys(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    // Only while no dialog or menu is above the window.
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    final hw = HardwareKeyboard.instance;
    final k = event.logicalKey;
    if (hw.isAltPressed && !hw.isControlPressed && !hw.isMetaPressed && !hw.isShiftPressed) {
      if (k == LogicalKeyboardKey.arrowLeft) {
        navBack();
        return true;
      }
      if (k == LogicalKeyboardKey.arrowRight) {
        navForward();
        return true;
      }
    }
    if (k == LogicalKeyboardKey.f5 && !hw.isControlPressed && !hw.isShiftPressed && !hw.isAltPressed && !hw.isMetaPressed) {
      refreshCurrentPage();
      return true;
    }
    if (!hw.isControlPressed || hw.isAltPressed || hw.isMetaPressed) return false;
    if (k == LogicalKeyboardKey.keyR && !hw.isShiftPressed) {
      refreshCurrentPage();
      return true;
    }
    if (k == LogicalKeyboardKey.keyK && !hw.isShiftPressed) {
      unawaited(openQuickSearch());
      return true;
    }
    final digits = [
      LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6, LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8, LogicalKeyboardKey.digit9,
    ];
    final i = digits.indexOf(k);
    if (i >= 0 && i < sections.length) {
      open(sections[i]);
      return true;
    }
    if (k == LogicalKeyboardKey.keyB && desktop != 'other') {
      open(section == Section.bar ? Section.systemApps : Section.bar);
      return true;
    }
    if (k == LogicalKeyboardKey.comma) {
      open(Section.settings);
      return true;
    }
    if (k == LogicalKeyboardKey.keyF) {
      if (section == Section.apps) {
        appsKey.currentState?.filterFocus.requestFocus();
      } else if (section == Section.shortcuts) {
        shortcutsSearchFocus.requestFocus();
      } else if (section == Section.theme) {
        themeSearchFocus.requestFocus();
      } else if (section == Section.wallpaper) {
        wallpaperSearchFocus.requestFocus();
      } else {
        open(Section.systemApps);
        systemAppsKey.currentState?.filterFocus.requestFocus();
      }
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_keys);
    unawaited(_loadOrder());
    final first = sectionNamed(widget.page);
    if (first != null) section = first;
    _navHistory
      ..clear()
      ..add(section);
    _navIndex = 0;
    AppWindow.onOpen((words) {
      final s = sectionNamed(AppWindow.pageOf(words));
      if (s != null && mounted) open(s);
    });
  }

  /// Esc (esc_close.dart): a page other than the top Apps page, or the condensed window's page list, is open.
  bool get onSidePage => navOpen || section != Section.systemApps;

  /// Esc there: the page list closes, or Back to the top Apps page.
  void back() {
    if (navOpen) {
      setState(() => navOpen = false);
    } else {
      open(Section.systemApps);
    }
  }

  /// Installs app [id] from a page (Notifications without Maprisma Notifier, Voice without Maprisma Dictation): the Maprisma Apps page's
  /// install job, whose sheet shows there; null while the list doesn't know the app or it
  /// can't be installed on this desktop.
  VoidCallback? _installer(String id) {
    final list = appsKey.currentState;
    final app = list?.apps.where((a) => a['id'] == id).firstOrNull;
    if (list == null || app == null || app['supportedHere'] == false || (app['support'] as Map?)?['install'] == false) return null;
    return () {
      open(Section.apps);
      unawaited(list.startJob(app, 'install'));
    };
  }

  /// A Section by its name ("power"), null for an unknown one.
  static Section? sectionNamed(String? name) {
    if (name == 'system-apps' || name == 'installed-apps') return Section.systemApps;
    if (name == 'keybindings' || name == 'hotkeys' || name == 'keys') return Section.shortcuts;
    return Section.values.where((s) => s.name == name).firstOrNull;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_keys);
    shortcutsSearchFocus.dispose();
    themeSearchFocus.dispose();
    wallpaperSearchFocus.dispose();
    _refreshTrigger.dispose();
    super.dispose();
  }

  Widget _overview() {
    final scheme = Theme.of(context).colorScheme;
    final personal = appsKey.currentState?.apps.where((a) => updateReasons(a).isNotEmpty).length;
    final system = systemAppsKey.currentState?.apps.where((a) => a['update'] != null).length;
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text(tr('Overview'), style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 16),
      for (final (label, pages) in [
        (tr('Quick start'), [Section.theme, Section.wallpaper, Section.displays, Section.shortcuts, Section.sound, Section.storage]),
        (tr('Updates'), [Section.systemApps, Section.apps, Section.plugins]),
      ]) ...[
        Text(label, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        LayoutBuilder(builder: (context, box) {
          final cols = (box.maxWidth / 215).floor().clamp(1, 3);
          return Wrap(spacing: 8, runSpacing: 8, children: [
            for(final page in pages)
              SizedBox(width:(box.maxWidth-8*(cols-1))/cols,
                child: Card(margin: EdgeInsets.zero, clipBehavior:Clip.antiAlias, child:ListTile(
                  leading: Icon(icon(page),color:scheme.primary),
                  title: Text(name(page), maxLines:2, overflow:TextOverflow.ellipsis),
                  trailing: switch(page){
                    Section.apps when (personal??0)>0 => Badge(label: Text('$personal')),
                    Section.systemApps when (system??0)>0 => Badge(label: Text('$system')),
                    _=>const Icon(Icons.chevron_right, size:18),
                  },onTap:()=>open(page)))),
          ]);
        }),
        const SizedBox(height: 22),
      ]
    ]);
  }

  Widget _page(Section s) => switch (s) {
    Section.overview => _overview(),
    // Both app lists stay alive (their filter, scroll and job sheet) while another page is open.
    Section.systemApps || Section.apps => const SizedBox.shrink(),
    Section.bar => BarEditorPage(
      key: const ValueKey('bar-page'),
      core: widget.core,
      apps: appsKey.currentState?.apps ?? const [],
      embedded: true,
      onLeave: () => open(Section.systemApps),
      onIconsChanged: () => unawaited(appsKey.currentState?.reload()),
    ),
    Section.power => PowerPage(key: const ValueKey('power-page'), core: widget.core),
    Section.optimize => OptimizePage(key: const ValueKey('optimize-page'), core: widget.core),
    Section.appearance => AppearancePage(
      key: const ValueKey('appearance-page'),
      core: widget.core,
      theme: appsKey.currentState?.apps.where((a) => a['id'] == 'theme').firstOrNull,
      onShowApps: () => open(Section.apps),
    ),
    Section.theme => ThemePage(key: const ValueKey('theme-page'), core: widget.core, onShowApps: () => open(Section.apps), searchFocus: themeSearchFocus,
      showFavorites: true, onWallpaper: (slug) {
        wallpaperSlug = slug;
        open(Section.wallpaper);
      }),
    Section.wallpaper => WallpaperPage(core: widget.core, initialSlug: wallpaperSlug, searchFocus: wallpaperSearchFocus, onThemes: () => open(Section.theme)),
    Section.presets => PresetsPage(key: const ValueKey('presets-page'), core: widget.core, onShowApps: () => open(Section.apps)),
    Section.network => NetworkPage(key: const ValueKey('network-page'), core: widget.core),
    Section.bluetooth => BluetoothPage(key: const ValueKey('bluetooth-page'), core: widget.core),
    Section.sound => SoundPage(key: const ValueKey('sound-page'), core: widget.core),
    Section.notifications => NotificationsPage(
      key: const ValueKey('notifications-page'),
      core: widget.core,
      onInstall: _installer('notifier'),
      onOpenAi: () => open(Section.ai),
    ),
    Section.ai => AiPage(key: const ValueKey('ai-page'), core: widget.core, onAiChanged: () => appsKey.currentState?.reload()),
    Section.voice => VoicePage(key: const ValueKey('voice-page'), core: widget.core, onInstall: _installer('dictation')),
    Section.displays => DisplaysPage(key: const ValueKey('displays-page'), core: widget.core),
    Section.input => InputPage(key: const ValueKey('input-page'), core: widget.core),
    Section.shortcuts => ShortcutsPage(key: const ValueKey('shortcuts-page'), core: widget.core, searchFocus: shortcutsSearchFocus),
    Section.applications => ApplicationsPage(key: const ValueKey('applications-page'), core: widget.core),
    Section.time => TimePage(key: const ValueKey('time-page'), core: widget.core),
    Section.storage => StoragePage(key: const ValueKey('storage-page'), core: widget.core),
    Section.about => AboutPage(key: const ValueKey('about-page'), core: widget.core),
    Section.plugins => PluginsPage(key: const ValueKey('plugins-page'), core: widget.core, onOpenBar: () => open(Section.bar)),
    Section.settings => ManagerSettingsPage(
      key: const ValueKey('settings-page'),
      core: widget.core,
      languageSetting: widget.languageSetting,
      cornersSetting: widget.cornersSetting,
      skinSetting: widget.skinSetting,
      screenshotKey: widget.screenshotKey,
      compatBackground: widget.compatBackground,
      onResetSidebar: resetOrder,
      onApplySidebarPreset: applySidebarPreset,
      onLanguageChanged: () async {
        await widget.onLanguageChanged?.call();
        await Future.wait([
          ?appsKey.currentState?.reload(),
          ?systemAppsKey.currentState?.reload(),
        ]);
      },
      onSettingsChanged: widget.onSettingsChanged,
      updater: widget.updater,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final condensed = MediaQuery.sizeOf(context).width < condensedBelow;
    final systemApps = SystemAppsPage(
      key: systemAppsKey,
      core: widget.core,
      jobs: widget.systemJobs,
      checkOnStart: widget.checkOnStart,
    );
    final apps = AppsPage(
      key: appsKey,
      core: widget.core,
      jobs: widget.jobs,
      onRestart: widget.onRestart,
      checkOnStart: widget.checkOnStart,
      onOpenBar: () => open(Section.bar),
      onBack: () => open(Section.systemApps),
      onDesktop: (d) {
        if (d != desktop && mounted) {
          setState(() {
            desktop = d;
            if (!sections.contains(section)) section = Section.systemApps;
          });
        }
      },
    );
    final pages = Stack(
      children: [
        // Hidden, each list keeps its state but not the keyboard (Esc, F5 there act on the open list).
        Offstage(
          offstage: section != Section.systemApps,
          child: ExcludeFocus(excluding: section != Section.systemApps, child: TickerMode(enabled: section == Section.systemApps, child: systemApps)),
        ),
        Offstage(
          offstage: section != Section.apps,
          child: ExcludeFocus(excluding: section != Section.apps, child: TickerMode(enabled: section == Section.apps, child: apps)),
        ),
        if (section != Section.systemApps && section != Section.apps)
          Positioned.fill(
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 160),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (currentChild, previousChildren) => Stack(
                fit: StackFit.expand,
                children: [...previousChildren, ?currentChild],
              ),
              child: KeyedSubtree(
                key: ValueKey('page-${section.name}'),
                child: PageRefreshScope(trigger: _refreshTrigger, child: _page(section)),
              ),
            ),
          ),
        if (condensed && navOpen)
          Positioned.fill(
            child: CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => setState(() => navOpen = false)},
              child: Focus(
                autofocus: true,
                child: Container(
                  color: Theme.of(context).colorScheme.surface,
                  alignment: Alignment.topLeft,
                  child: Sidebar(
                    groups: shownGroups,
                    selected: section,
                    onSelected: open,
                    onChanged: setGroups,
                    onReset: resetOrder,
                    onQuickSearch: openQuickSearch,
                    onLegend: openLegend,
                    pinnedPages: [for (final p in pinnedPages) if (_shown(p)) p],
                    hiddenPages: hiddenPages,
                    hiddenCount: userHiddenCount,
                    showHidden: showHiddenSidebar,
                    onTogglePin: togglePagePinned,
                    onToggleHidePage: togglePageHidden,
                    onToggleHideGroup: toggleGroupHidden,
                    onDeleteGroup: deleteGroup,
                    onToggleShowHidden: toggleShowHiddenSidebar,
                    onRestoreHidden: restoreHiddenSidebar,
                    onApplyPreset: applySidebarPreset,
                    welcomeSeen: welcomeSeen,
                    onDismissWelcome: dismissWelcome,
                    full: true,
                    updater: widget.updater,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    if (!condensed) {
      return Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Sidebar(
              groups: shownGroups,
              selected: section,
              onSelected: open,
              onChanged: setGroups,
              onReset: resetOrder,
              onQuickSearch: openQuickSearch,
              onLegend: openLegend,
              pinnedPages: [for (final p in pinnedPages) if (_shown(p)) p],
              hiddenPages: hiddenPages,
              hiddenCount: userHiddenCount,
              showHidden: showHiddenSidebar,
              onTogglePin: togglePagePinned,
              onToggleHidePage: togglePageHidden,
              onToggleHideGroup: toggleGroupHidden,
              onDeleteGroup: deleteGroup,
              onToggleShowHidden: toggleShowHiddenSidebar,
              onRestoreHidden: restoreHiddenSidebar,
              onApplyPreset: applySidebarPreset,
              welcomeSeen: welcomeSeen,
              onDismissWelcome: dismissWelcome,
              width: sidebarWidth,
              updater: widget.updater,
            ),
            SidebarResizer(onDrag: resizeSidebar, onEnd: saveSidebarWidth, onReset: () => saveSidebarWidth(reset: true)),
            Expanded(child: pages),
          ],
        ),
      );
    }
    // Condensed: a header with the toggle, as COSMIC's header bar (the page shows its own title).
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('nav-toggle'),
                  tooltip: navOpen ? tr('Hide the pages') : tr('Show the pages'),
                  isSelected: navOpen,
                  onPressed: () => setState(() => navOpen = !navOpen),
                  icon: const Icon(Icons.menu),
                ),
                const Spacer(),
                if (widget.updater != null) ...[
                  UpdateHeaderButton(
                    updater: widget.updater!,
                    onOpenSettings: () => open(Section.settings),
                    language: currentLanguage,
                  ),
                  const SizedBox(width: 4),
                ],
                IconButton(
                  key: const ValueKey('nav-legend-condensed'),
                  tooltip: tr('Navigation & sidebar legend'),
                  onPressed: openLegend,
                  icon: const Icon(Icons.info_outline, size: 20),
                ),
                IconButton(
                  key: const ValueKey('nav-quick-search-condensed'),
                  tooltip: tr('Quick search (Ctrl+K)'),
                  onPressed: openQuickSearch,
                  icon: const Icon(Icons.search, size: 20),
                ),
              ],
            ),
          ),
          Expanded(child: pages),
        ],
      ),
    );
  }
}

/// A group of the sidebar: an optional name, folded or not, and its pages (Section names).
/// [id] only tells groups apart while the window runs (it isn't saved).
class NavGroup {
  NavGroup({this.name = '', this.topic = '', this.collapsed = false, this.hidden = false, List<String>? pages, int? id}) : pages = pages ?? [], id = id ?? _next++;
  static int _next = 0;
  final int id;

  /// The name the user gave it ('' none: a built-in group shows its [topic]'s name).
  final String name;

  /// A built-in group's id ([ManagerHomeState.topics]), '' for one the user made.
  final String topic;
  final bool collapsed;
  final bool hidden;
  final List<String> pages;

  NavGroup copyWith({String? name, bool? collapsed, bool? hidden, List<String>? pages}) =>
      NavGroup(name: name ?? this.name, topic: topic, collapsed: collapsed ?? this.collapsed, hidden: hidden ?? this.hidden, pages: pages ?? List.of(this.pages), id: id);

  /// What the sidebar shows as its name ('' none: a grab bar).
  String get shown => name.isNotEmpty ? name : ManagerHomeState.topicName(topic);

  Map<String, Object> toJson() => {'name': name, if (topic.isNotEmpty) 'topic': topic, 'collapsed': collapsed, if (hidden) 'hidden': true, 'pages': pages};

  @override
  String toString() => 'NavGroup($name, $pages${collapsed ? ', folded' : ''}${hidden ? ', hidden' : ''})';
}

/// A page being dragged in the sidebar.
class _PageDrag {
  const _PageDrag(this.page);
  final String page;
}

/// COSMIC Settings' navigation: a rounded panel of entries, icon and name, the open one on a
/// light pill in the accent's colour. [full]: the condensed window's, as wide as the window.
/// The pages sit in group cards (as the Launcher's groups): a group with a name has a heading
/// (fold arrow, name, ⋮ menu), one without a thin grab bar. Groups are dragged by their heading
/// into another order, pages into another place or group; New group at the bottom (drop a page
/// on it to start a group with it). Right-click: rename, move, delete, new group, default order.
/// Every change goes to [onChanged] as the whole new list.
class Sidebar extends StatefulWidget {
  const Sidebar({
    super.key,
    required this.groups,
    required this.selected,
    required this.onSelected,
    this.onChanged,
    this.onReset,
    this.onQuickSearch,
    this.onLegend,
    this.pinnedPages = const [],
    this.hiddenPages = const {},
    this.hiddenCount = 0,
    this.showHidden = false,
    this.onTogglePin,
    this.onToggleHidePage,
    this.onToggleHideGroup,
    this.onDeleteGroup,
    this.onToggleShowHidden,
    this.onRestoreHidden,
    this.onApplyPreset,
    this.welcomeSeen = true,
    this.onDismissWelcome,
    this.full = false,
    this.width = Sidebar.defaultWidth,
    this.updater,
  });
  final List<NavGroup> groups;

  /// Its width beside the page (the user drags it with [SidebarResizer]).
  final double width;
  final Section selected;
  final ValueChanged<Section> onSelected;
  final ValueChanged<List<NavGroup>>? onChanged;
  final VoidCallback? onReset;
  final VoidCallback? onQuickSearch;
  final VoidCallback? onLegend;
  final List<String> pinnedPages;
  final Set<String> hiddenPages;
  final int hiddenCount;
  final bool showHidden;
  final ValueChanged<String>? onTogglePin;
  final ValueChanged<String>? onToggleHidePage;
  final ValueChanged<int>? onToggleHideGroup;
  final ValueChanged<int>? onDeleteGroup;
  final VoidCallback? onToggleShowHidden;
  final VoidCallback? onRestoreHidden;
  final ValueChanged<String>? onApplyPreset;
  final bool welcomeSeen;
  final VoidCallback? onDismissWelcome;
  final bool full;
  final Updater? updater;

  /// COSMIC's nav_bar: at most 280 wide, 8 padding, 32 px rows 8 apart, 16 px icons.
  static const defaultWidth = 280.0, itemHeight = 32.0, gap = 6.0, minWidth = 180.0, maxWidth = 480.0;

  /// A group without a name: a bar with room to grab it; with a name: its heading.
  static const grabHeight = 12.0, headingHeight = 36.0;

  /// A group's symbol: a built-in group's by its topic, a group the user made a folder. None of
  /// them is a page's symbol too ([ManagerHomeState.icon]): every symbol in the sidebar is its own.
  static IconData groupIcon(NavGroup g) => switch (g.topic) {
    'apps' => Icons.window_outlined,
    'network' => Icons.lan_outlined,
    'look' => Icons.brush_outlined,
    'devices' => Icons.devices_other_outlined,
    'ai' => Icons.psychology_outlined,
    'system' => Icons.memory_outlined,
    _ => Icons.folder_outlined,
  };

  static List<NavGroup> _copy(List<NavGroup> groups) => [for (final g in groups) g.copyWith()];

  /// [groups] with the group at [from] moved to [to] (its index after the move).
  static List<NavGroup> movedGroup(List<NavGroup> groups, int from, int to) {
    final next = _copy(groups);
    next.insert(to, next.removeAt(from));
    return next;
  }

  /// [groups] with [page] put into group [group] before the page at [index] (as counted before
  /// the move; the group's length: at its end).
  static List<NavGroup> movedPage(List<NavGroup> groups, String page, int group, int index) {
    final next = _copy(groups);
    for (final (gi, g) in next.indexed) {
      final at = g.pages.indexOf(page);
      if (at < 0) continue;
      g.pages.removeAt(at);
      if (gi == group && at < index) index--;
    }
    final target = next[group].pages;
    target.insert(index.clamp(0, target.length), page);
    return next;
  }

  /// A new group at the end, with [page] moved into it.
  static List<NavGroup> withNewGroup(List<NavGroup> groups, String name, {String? page}) {
    final next = _copy(groups);
    if (page != null) {
      for (final g in next) {
        g.pages.remove(page);
      }
    }
    return [...next, NavGroup(name: name, pages: [?page])];
  }

  /// The pages after [index] in group [group] go into a new group without a name below it.
  static List<NavGroup> split(List<NavGroup> groups, int group, int index) {
    final next = _copy(groups);
    final rest = next[group].pages.sublist(index + 1);
    next[group].pages.removeRange(index + 1, next[group].pages.length);
    next.insert(group + 1, NavGroup(pages: rest));
    return next;
  }

  /// Group [group] goes; its pages move to the end of the group above (the first one: to the
  /// start of the group below).
  static List<NavGroup> deleted(List<NavGroup> groups, int group) {
    final next = _copy(groups);
    final gone = next.removeAt(group);
    if (next.isEmpty) return [gone.copyWith(name: '')];
    if (group > 0) {
      next[group - 1].pages.addAll(gone.pages);
    } else {
      next[0].pages.insertAll(0, gone.pages);
    }
    return next;
  }

  /// A group's name as the user sees it (a group without one by its place).
  static String label(List<NavGroup> groups, int i) => groups[i].shown.isNotEmpty ? groups[i].shown : trf('Group {0}', [i + 1]);

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  /// Where a dragged page would land: group, page index (before it), or null.
  (int, int)? _hover;

  /// The group heading a dragged page is over (it goes to that group's end).
  int? _hoverGroup;

  bool _overNewGroup = false;

  /// Sideways scrolling when a name is longer than the sidebar is wide.
  final _sideways = ScrollController();

  @override
  void dispose() {
    _sideways.dispose();
    super.dispose();
  }

  /// The width the longest page or group name needs (icon, paddings and the heading's controls
  /// included), measured in the window's font and text size.
  double _contentWidth(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    double text(String s, TextStyle? style) {
      final tp = TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr, textScaler: scaler, maxLines: 1)..layout();
      final w = tp.width;
      tp.dispose();
      return w;
    }

    // as the Text widgets draw them: the app's default text style (its font) merged with the style
    final base = DefaultTextStyle.of(context).style;
    final heading = base.merge(theme.titleSmall).copyWith(fontWeight: FontWeight.w700, letterSpacing: .2);
    final page = base.merge(theme.bodyMedium).copyWith(fontWeight: FontWeight.w600);
    final small = base.merge(theme.labelSmall);
    var need = 0.0;
    for (final g in groups) {
      if (g.shown.isNotEmpty) {
        // symbol 10 + 24 + 10, count chip (2 + 5 + digits + 5), fold arrow 20, ⋮ 24
        final count = g.collapsed || g.pages.isEmpty ? 12 + text('${g.pages.length}', small) : 0.0;
        need = max(need, 44 + text(g.shown, heading) + count + 20 + 24 + 4);
      }
      for (final p in g.pages) {
        // padding 16, icon 16, gap 8, padding 16
        need = max(need, 56 + text(ManagerHomeState.name(Section.values.byName(p)), page) + 2);
      }
    }
    return need.ceilToDouble();
  }

  /// [list] in a sideways scroll view of [inner] width when that is wider than [width].
  Widget _scrollSideways(Widget list, double width, double inner, double height) {
    if (inner <= width) return list;
    return Scrollbar(
      key: const ValueKey('sidebar-sideways'),
      controller: _sideways,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _sideways,
        scrollDirection: Axis.horizontal,
        child: SizedBox(width: inner, height: height, child: list),
      ),
    );
  }

  List<NavGroup> get groups => widget.groups;
  bool get canMove => widget.onChanged != null;
  void _change(List<NavGroup> next) => widget.onChanged?.call(next);

  void _clearHover() {
    if (_hover != null || _hoverGroup != null || _overNewGroup) {
      setState(() {
        _hover = null;
        _hoverGroup = null;
        _overNewGroup = false;
      });
    }
  }

  Future<String?> _askName(String title, {String initial = ''}) =>
      showDialog<String>(context: context, builder: (_) => _GroupNameDialog(title: title, initial: initial));

  Future<void> _newGroup({String? page}) async {
    final name = await _askName(tr('New group'));
    if (name == null || !mounted) return;
    _change(Sidebar.withNewGroup(groups, name, page: page));
  }

  Future<void> _rename(int gi) async {
    final name = await _askName(tr('Rename group'), initial: groups[gi].shown);
    if (name == null || !mounted || gi >= groups.length) return;
    _change([for (final (i, g) in groups.indexed) i == gi ? g.copyWith(name: name) : g.copyWith()]);
  }

  void _toggle(int gi) => _change([for (final (i, g) in groups.indexed) i == gi ? g.copyWith(collapsed: !g.collapsed) : g.copyWith()]);

  Future<void> _delete(int gi) async {
    if (groups[gi].pages.isNotEmpty) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(trf('Delete “{0}”?', [Sidebar.label(groups, gi)])),
          content: Text(gi == 0 ? tr('Its pages move to the group below.') : tr('Its pages move to the group above.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
            FilledButton(key: const ValueKey('nav-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Delete'))),
          ],
        ),
      );
      if (sure != true || !mounted || gi >= groups.length) return;
    }
    if (widget.onDeleteGroup != null) {
      widget.onDeleteGroup!(groups[gi].id);
    } else {
      _change(Sidebar.deleted(groups, gi));
    }
  }

  RelativeRect _at(Offset at) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    return RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size);
  }

  /// A group's menu (its heading's ⋮ or a right-click on it).
  Future<void> _groupMenu(Offset at, int gi) async {
    final named = groups[gi].shown.isNotEmpty;
    final choice = await showMenu<String>(
      context: context,
      position: _at(at),
      items: [
        PopupMenuItem(key: const ValueKey('nav-menu-rename'), value: 'rename', child: _MenuLine(Icons.edit, named ? tr('Rename…') : tr('Name this group…'))),
        if (named) PopupMenuItem(key: const ValueKey('nav-menu-fold'), value: 'fold', child: _MenuLine(groups[gi].collapsed ? Icons.unfold_more : Icons.unfold_less, groups[gi].collapsed ? tr('Unfold') : tr('Fold'))),
        if (widget.onToggleHideGroup != null)
          PopupMenuItem(
            key: const ValueKey('nav-menu-hide-group'),
            value: 'hide',
            enabled: !groups[gi].pages.contains(Section.settings.name),
            child: _MenuLine(groups[gi].hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, groups[gi].hidden ? tr('Show group') : tr('Hide group')),
          ),
        PopupMenuItem(key: const ValueKey('nav-menu-up'), value: 'up', enabled: gi > 0, child: _MenuLine(Icons.arrow_upward, tr('Move up'))),
        PopupMenuItem(key: const ValueKey('nav-menu-down'), value: 'down', enabled: gi < groups.length - 1, child: _MenuLine(Icons.arrow_downward, tr('Move down'))),
        PopupMenuItem(key: const ValueKey('nav-menu-delete'), value: 'delete', enabled: groups.length > 1, child: _MenuLine(Icons.delete_outline, tr('Delete group'))),
        const PopupMenuDivider(),
        PopupMenuItem(key: const ValueKey('nav-menu-new'), value: 'new', child: _MenuLine(Icons.add, tr('New group…'))),
        PopupMenuItem(key: const ValueKey('nav-menu-reset'), value: 'reset', child: _MenuLine(Icons.restart_alt, tr('Default groups by topic'))),
      ],
    );
    if (!mounted || gi >= groups.length) return;
    switch (choice) {
      case 'rename':
        await _rename(gi);
      case 'fold':
        _toggle(gi);
      case 'hide':
        widget.onToggleHideGroup?.call(groups[gi].id);
      case 'up':
        _change(Sidebar.movedGroup(groups, gi, gi - 1));
      case 'down':
        _change(Sidebar.movedGroup(groups, gi, gi + 1));
      case 'delete':
        await _delete(gi);
      case 'new':
        await _newGroup();
      case 'reset':
        widget.onReset?.call();
    }
  }

  /// A page's menu: pin/hide, move to another group, split the group below it, a new group with it.
  Future<void> _pageMenu(Offset at, int gi, int index) async {
    final page = groups[gi].pages[index];
    final isPinned = widget.pinnedPages.contains(page);
    final isHidden = widget.hiddenPages.contains(page);
    final choice = await showMenu<String>(
      context: context,
      position: _at(at),
      items: [
        for (final (i, _) in groups.indexed)
          if (i != gi) PopupMenuItem(key: ValueKey('nav-menu-move-$i'), value: 'move-$i', child: _MenuLine(Icons.drive_file_move_outline, trf('Move to “{0}”', [Sidebar.label(groups, i)]))),
        PopupMenuItem(key: const ValueKey('nav-menu-add'), value: 'split', enabled: index < groups[gi].pages.length - 1, child: _MenuLine(Icons.horizontal_rule, tr('Start a new group below'))),
        PopupMenuItem(key: const ValueKey('nav-menu-new-with'), value: 'new', child: _MenuLine(Icons.create_new_folder_outlined, tr('New group with this page…'))),
        if (widget.onTogglePin != null || widget.onToggleHidePage != null) const PopupMenuDivider(),
        if (widget.onTogglePin != null)
          PopupMenuItem(key: const ValueKey('nav-menu-pin'), value: 'pin', child: _MenuLine(Icons.push_pin_outlined, isPinned ? tr('Unpin') : tr('Pin to top'))),
        if (widget.onToggleHidePage != null)
          PopupMenuItem(key: const ValueKey('nav-menu-hide-page'), value: 'hide', enabled: page != Section.settings.name, child: _MenuLine(isHidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, isHidden ? tr('Show page') : tr('Hide page'))),
        const PopupMenuDivider(),
        PopupMenuItem(key: const ValueKey('nav-menu-reset'), value: 'reset', child: _MenuLine(Icons.restart_alt, tr('Default groups by topic'))),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'pin') {
      widget.onTogglePin?.call(page);
      return;
    }
    if (choice == 'hide') {
      widget.onToggleHidePage?.call(page);
      return;
    }
    if (choice.startsWith('move-')) {
      final to = int.parse(choice.substring(5));
      if (to < groups.length) _change(Sidebar.movedPage(groups, page, to, groups[to].pages.length));
      return;
    }
    switch (choice) {
      case 'split':
        _change(Sidebar.split(groups, gi, index));
      case 'new':
        await _newGroup(page: page);
      case 'reset':
        widget.onReset?.call();
    }
  }

  /// The page row at [gi]/[index]: dragged, a place to drop another page before or after it.
  Widget _page(BuildContext context, int gi, int index, double r, double width) {
    final scheme = Theme.of(context).colorScheme;
    final name = groups[gi].pages[index];
    final section = Section.values.byName(name);
    final entry = _Entry(section: section, on: name == widget.selected.name, onTap: () => widget.onSelected(section), radius: r);
    final last = index == groups[gi].pages.length - 1;
    Widget row = Padding(padding: EdgeInsets.only(bottom: last ? 0 : Sidebar.gap), child: entry);
    if (!canMove) return row;
    final hover = _hover;
    final lineBefore = hover == (gi, index), lineAfter = last && hover == (gi, index + 1);
    row = Stack(
      clipBehavior: Clip.none,
      children: [
        row,
        if (lineBefore || lineAfter)
          Positioned(
            left: 4,
            right: 4,
            top: lineBefore ? -Sidebar.gap / 2 - 1 : null,
            bottom: lineAfter ? -Sidebar.gap / 2 - 1 : null,
            height: 2,
            child: DecoratedBox(decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(1))),
          ),
      ],
    );
    final target = Builder(
      builder: (rowContext) => DragTarget<_PageDrag>(
        onWillAcceptWithDetails: (_) => true,
        onMove: (d) {
          final box = rowContext.findRenderObject();
          if (box is! RenderBox || !box.attached) return;
          // the dragged row's middle above this row's middle: before it, else after it
          final centre = d.offset.dy + Sidebar.itemHeight / 2;
          final top = box.localToGlobal(Offset.zero).dy;
          final spot = (gi, centre < top + Sidebar.itemHeight / 2 ? index : index + 1);
          if (_hover != spot || _hoverGroup != null) {
            setState(() {
              _hover = spot;
              _hoverGroup = null;
            });
          }
        },
        onLeave: (_) => _clearHover(),
        onAcceptWithDetails: (d) {
          final spot = _hover ?? (gi, index);
          _clearHover();
          _change(Sidebar.movedPage(groups, d.data.page, spot.$1, spot.$2));
        },
        builder: (context, _, _) => row,
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (d) => _pageMenu(d.globalPosition, gi, index),
      child: Draggable<_PageDrag>(
        data: _PageDrag(name),
        feedback: Material(
          color: scheme.surfaceContainerHighest,
          elevation: 3,
          borderRadius: BorderRadius.circular(r),
          child: SizedBox(width: width, child: _Entry(section: section, on: false, onTap: () {}, radius: r)),
        ),
        childWhenDragging: Opacity(opacity: .35, child: row),
        onDragEnd: (_) => _clearHover(),
        child: target,
      ),
    );
  }

  /// A group's top: its heading (name, fold arrow, count when folded, ⋮) or, without a name, a
  /// grab bar. It drags the group; a page dropped on it goes to the group's end.
  Widget _heading(BuildContext context, int gi, double r) {
    final scheme = Theme.of(context).colorScheme;
    final g = groups[gi];
    final named = g.shown.isNotEmpty;
    final dropHere = _hoverGroup == gi;
    Widget head = named
        ? SizedBox(
            height: Sidebar.headingHeight,
            child: Row(
              children: [
                const SizedBox(width: 10),
                Container(
                  key: ValueKey('nav-group-icon-$gi'),
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(color: scheme.primary.withValues(alpha: .16), borderRadius: BorderRadius.circular(min(r, 8.0))),
                  child: Icon(Sidebar.groupIcon(g), size: 15, color: scheme.primary),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    g.shown,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w700, letterSpacing: .2),
                  ),
                ),
                if (g.collapsed || g.pages.isEmpty)
                  Container(
                    margin: const EdgeInsets.only(left: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(color: scheme.onSurface.withValues(alpha: .08), borderRadius: BorderRadius.circular(10)),
                    child: Text('${g.pages.length}', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                Padding(
                  padding: const EdgeInsets.only(left: 2),
                  child: Icon(g.collapsed ? Icons.chevron_right : Icons.expand_more, size: 18, color: scheme.onSurfaceVariant),
                ),
                if (canMove)
                  Builder(
                    builder: (context) => IconButton(
                      key: ValueKey('nav-group-menu-$gi'),
                      tooltip: tr('Group actions'),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(width: 24, height: 28),
                      iconSize: 16,
                      icon: Icon(Icons.more_vert, color: scheme.onSurfaceVariant),
                      onPressed: () {
                        final box = context.findRenderObject()! as RenderBox;
                        _groupMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)), gi);
                      },
                    ),
                  ),
              ],
            ),
          )
        : SizedBox(
            height: Sidebar.grabHeight,
            child: Center(
              child: Container(
                width: 28,
                height: 3,
                decoration: BoxDecoration(color: scheme.onSurfaceVariant.withValues(alpha: canMove ? .35 : .15), borderRadius: BorderRadius.circular(2)),
              ),
            ),
          );
    head = Container(
      decoration: BoxDecoration(
        color: dropHere ? scheme.primary.withValues(alpha: .14) : Colors.transparent,
        borderRadius: BorderRadius.circular(r),
      ),
      child: head,
    );
    if (named) {
      head = Material(
        type: MaterialType.transparency,
        child: InkWell(key: ValueKey('nav-group-fold-$gi'), borderRadius: BorderRadius.circular(r), onTap: () => _toggle(gi), child: head),
      );
    }
    head = KeyedSubtree(key: ValueKey('nav-group-$gi'), child: head);
    if (!canMove) return head;
    final plain = head;
    head = DragTarget<_PageDrag>(
      onWillAcceptWithDetails: (_) {
        setState(() {
          _hoverGroup = gi;
          _hover = null;
        });
        return true;
      },
      onLeave: (_) => _clearHover(),
      onAcceptWithDetails: (d) {
        _clearHover();
        _change(Sidebar.movedPage(groups, d.data.page, gi, groups[gi].pages.length));
      },
      builder: (context, _, _) => plain,
    );
    return Tooltip(
      message: named ? tr('Click to fold · drag to move the group · right-click for its menu') : tr('Drag to move the group · right-click for its menu'),
      waitDuration: const Duration(milliseconds: 800),
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onSecondaryTapUp: (d) => _groupMenu(d.globalPosition, gi),
          child: ReorderableDragStartListener(index: gi, child: head),
        ),
      ),
    );
  }

  Widget _group(BuildContext context, int gi, double r, double width) {
    final scheme = Theme.of(context).colorScheme;
    final g = groups[gi];
    // folded: the open page stays visible
    final shown = [for (final (i, p) in g.pages.indexed) if (!g.collapsed || p == widget.selected.name) i];
    final empty = g.pages.isEmpty && !g.collapsed;
    return Container(
      key: ValueKey('nav-groupcard-${g.id}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 4),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: .035),
        borderRadius: BorderRadius.circular(r + 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _heading(context, gi, r),
          for (final i in shown) _page(context, gi, i, r, width),
          if (empty)
            DragTarget<_PageDrag>(
              onAcceptWithDetails: (d) => _change(Sidebar.movedPage(groups, d.data.page, gi, 0)),
              builder: (context, cands, _) => Container(
                key: ValueKey('nav-group-empty-$gi'),
                height: Sidebar.itemHeight,
                alignment: Alignment.center,
                margin: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  border: Border.all(color: (cands.isEmpty ? scheme.outlineVariant : scheme.primary).withValues(alpha: .7)),
                  borderRadius: BorderRadius.circular(r),
                ),
                child: Text(tr('Drag pages here'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
            ),
        ],
      ),
    );
  }

  /// New group: a button, and a place to drop a page to start a group with it.
  Widget _newGroupButton(BuildContext context, double r) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<_PageDrag>(
      onWillAcceptWithDetails: (_) {
        setState(() => _overNewGroup = true);
        return true;
      },
      onLeave: (_) => _clearHover(),
      onAcceptWithDetails: (d) {
        _clearHover();
        _newGroup(page: d.data.page);
      },
      builder: (context, _, _) => Tooltip(
        message: tr('New group (or drop a page here to start one with it)'),
        child: Container(
          decoration: BoxDecoration(
            color: _overNewGroup ? scheme.primary.withValues(alpha: .14) : Colors.transparent,
            borderRadius: BorderRadius.circular(r),
          ),
          child: TextButton.icon(
            key: const ValueKey('nav-new-group'),
            onPressed: _newGroup,
            style: TextButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.symmetric(horizontal: 16)),
            icon: const Icon(Icons.create_new_folder_outlined, size: 16),
            label: Text(tr('New group')),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = cornerSizes(context);
    final skin = activeSkinStyle(context);
    final r = min(radius.radius, 16.0);

    return Container(
      key: const ValueKey('sidebar'),
      width: widget.full ? double.infinity : widget.width,
      margin: EdgeInsets.fromLTRB(8, widget.full ? 4 : 8, widget.full ? 8 : 0, 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(radius.control),
        border: skin == null ? null : Border.all(color: skin.borderTint.withValues(alpha: 0.48), width: skin.borderWidth),
      ),
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.onQuickSearch != null || widget.onLegend != null || widget.updater != null) ...[
              Row(
                children: [
                  if (widget.onQuickSearch != null)
                    Expanded(
                      child: Tooltip(
                        message: tr('Quick search (Ctrl+K)'),
                        child: Material(
                          color: scheme.surfaceContainerHigh.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(r),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: const ValueKey('nav-quick-search'),
                            onTap: widget.onQuickSearch,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              child: Row(
                                children: [
                                  Icon(Icons.search, size: 16, color: scheme.onSurfaceVariant),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      tr('Quick search…'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                    ),
                                  ),
                                  Text(
                                    'Ctrl+K',
                                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant.withValues(alpha: 0.75)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (widget.onLegend != null)
                    IconButton(
                      key: const ValueKey('nav-legend'),
                      tooltip: tr('Navigation & sidebar legend'),
                      onPressed: widget.onLegend,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      icon: Icon(Icons.info_outline, size: 18, color: scheme.onSurfaceVariant),
                    ),
                  if (widget.updater != null)
                    UpdateHeaderButton(
                      updater: widget.updater!,
                      onOpenSettings: () => widget.onSelected(Section.settings),
                      language: currentLanguage,
                      compact: !widget.full,
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  // scrolling sideways: a little room past the longest name, so nothing is cut
                  final need = _contentWidth(context);
                  final inner = need > box.maxWidth ? need + 16 : box.maxWidth;
                  final width = inner;
                  if (groups.isEmpty && widget.pinnedPages.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(tr('All categories are hidden.'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant), textAlign: TextAlign.center),
                            const SizedBox(height: 8),
                            OutlinedButton(
                              key: const ValueKey('nav-restore-all'),
                              onPressed: widget.onRestoreHidden,
                              child: Text(tr('Restore all')),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  if (!canMove) {
                    return _scrollSideways(
                      ListView(
                        children: [
                          if (widget.pinnedPages.isNotEmpty) ...[
                            _pinnedGroup(context, r),
                            const SizedBox(height: Sidebar.gap),
                          ],
                          for (var gi = 0; gi < groups.length; gi++) _group(context, gi, r, width),
                        ],
                      ),
                      box.maxWidth,
                      inner,
                      box.maxHeight,
                    );
                  }
                  return _scrollSideways(GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onSecondaryTapUp: (d) async {
                      final choice = await showMenu<String>(
                        context: context,
                        position: _at(d.globalPosition),
                        items: [
                          PopupMenuItem(key: const ValueKey('nav-menu-new'), value: 'new', child: _MenuLine(Icons.add, tr('New group…'))),
                          if (widget.onApplyPreset != null) ...[
                            PopupMenuItem(key: const ValueKey('nav-menu-preset-everyday'), value: 'everyday', child: _MenuLine(Icons.filter_list, tr('Everyday sidebar'))),
                            PopupMenuItem(key: const ValueKey('nav-menu-preset-power'), value: 'power', child: _MenuLine(Icons.apps, tr('Power User sidebar'))),
                          ],
                          PopupMenuItem(key: const ValueKey('nav-menu-reset'), value: 'reset', child: _MenuLine(Icons.restart_alt, tr('Default groups by topic'))),
                        ],
                      );
                      if (choice == 'new') await _newGroup();
                      if (choice == 'everyday') widget.onApplyPreset?.call('everyday');
                      if (choice == 'power') widget.onApplyPreset?.call('power');
                      if (choice == 'reset') widget.onReset?.call();
                    },
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      header: widget.pinnedPages.isNotEmpty
                          ? Padding(
                              padding: const EdgeInsets.only(bottom: Sidebar.gap),
                              child: _pinnedGroup(context, r),
                            )
                          : null,
                      itemCount: groups.length,
                      itemBuilder: (context, gi) => KeyedSubtree(key: ValueKey('nav-groupitem-${groups[gi].id}'), child: _group(context, gi, r, width)),
                      onReorderItem: (from, to) => _change(Sidebar.movedGroup(groups, from, to)),
                      footer: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _newGroupButton(context, r),
                          if (!widget.welcomeSeen && widget.onDismissWelcome != null) _welcomeCard(context, r),
                        ],
                      ),
                      proxyDecorator: (child, _, _) => Material(
                        color: scheme.surfaceContainerHighest,
                        elevation: 3,
                        borderRadius: BorderRadius.circular(r + 2),
                        child: child,
                      ),
                    ),
                  ), box.maxWidth, inner, box.maxHeight);
                },
              ),
            ),
            if (widget.hiddenCount > 0 || widget.showHidden)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        key: const ValueKey('nav-toggle-hidden'),
                        onPressed: widget.onToggleShowHidden,
                        style: TextButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4)),
                        child: Text(
                          widget.showHidden ? tr('Hide hidden') : trf('{0} hidden', [widget.hiddenCount]),
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('nav-restore-hidden'),
                      onPressed: widget.onRestoreHidden,
                      style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                      child: Text(tr('Restore'), style: Theme.of(context).textTheme.labelSmall),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
  Widget _welcomeCard(BuildContext context, double r) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('welcome-banner'),
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(r),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(Icons.auto_awesome_outlined, size: 14, color: scheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Tooltip(
              message: tr('New here? Drag sidebar groups, right-click any item to hide or pin it, or press Ctrl+K to search.'),
              child: Text(
                tr('Tip: right-click to hide/pin'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
          ),
          if (widget.onApplyPreset != null)
            TextButton(
              key: const ValueKey('welcome-everyday-btn'),
              onPressed: () {
                widget.onApplyPreset!('everyday');
                widget.onDismissWelcome?.call();
              },
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(tr('Everyday'), style: Theme.of(context).textTheme.labelSmall),
            ),
          const SizedBox(width: 2),
          InkWell(
            key: const ValueKey('welcome-dismiss-btn'),
            onTap: widget.onDismissWelcome,
            child: Icon(Icons.close, size: 14, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _pinnedGroup(BuildContext context, double r) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('nav-pinned-group'),
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(r + 2),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
            child: Row(
              children: [
                Icon(Icons.push_pin_outlined, size: 13, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(tr('Pinned'), style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
          for (final (idx, p) in widget.pinnedPages.indexed)
            GestureDetector(
              onSecondaryTapUp: (d) async {
                final choice = await showMenu<String>(
                  context: context,
                  position: _at(d.globalPosition),
                  items: [PopupMenuItem(value: 'unpin', child: _MenuLine(Icons.push_pin_outlined, tr('Unpin')))],
                );
                if (choice == 'unpin') widget.onTogglePin?.call(p);
              },
              child: Padding(
                padding: EdgeInsets.only(bottom: idx == widget.pinnedPages.length - 1 ? 0 : Sidebar.gap),
                child: _Entry(
                  section: Section.values.byName(p),
                  on: p == widget.selected.name,
                  onTap: () => widget.onSelected(Section.values.byName(p)),
                  radius: r,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MenuLine extends StatelessWidget {
  const _MenuLine(this.icon, this.text);
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 16),
      const SizedBox(width: 10),
      Flexible(child: Text(text, overflow: TextOverflow.ellipsis)),
    ],
  );
}

/// A group's name (empty: a group without a name); it owns its field's controller.
class _GroupNameDialog extends StatefulWidget {
  const _GroupNameDialog({required this.title, this.initial = ''});
  final String title, initial;
  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late final controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _ok() => Navigator.pop(context, controller.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 320,
      child: TextField(
        key: const ValueKey('nav-group-name'),
        controller: controller,
        autofocus: true,
        maxLength: 40,
        decoration: InputDecoration(hintText: tr('Name (may stay empty)')),
        onSubmitted: (_) => _ok(),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
      FilledButton(key: const ValueKey('nav-group-name-ok'), onPressed: _ok, child: Text(tr('OK'))),
    ],
  );
}

/// The sidebar's right edge: dragged sideways it makes the sidebar wider or narrower (saved when
/// the drag ends); a double-click puts the default width back.
class SidebarResizer extends StatelessWidget {
  const SidebarResizer({super.key, required this.onDrag, required this.onEnd, required this.onReset});
  final ValueChanged<double> onDrag;
  final VoidCallback onEnd, onReset;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tr('Drag to make the sidebar wider or narrower · double-click: default width'),
    waitDuration: const Duration(milliseconds: 800),
    child: MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: const ValueKey('sidebar-resizer'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) => onEnd(),
        onDoubleTap: onReset,
        child: const SizedBox(width: 8),
      ),
    ),
  );
}

/// Modal Quick-Search / Command Palette (Ctrl+K) indexing all sidebar sections and keywords.
class QuickSearchDialog extends StatefulWidget {
  const QuickSearchDialog({super.key, required this.sections, required this.current, this.hiddenPages = const {}});
  final List<Section> sections;
  final Section current;
  final Set<Section> hiddenPages;

  @override
  State<QuickSearchDialog> createState() => _QuickSearchDialogState();
}

class _QuickSearchDialogState extends State<QuickSearchDialog> {
  final _ctrl = TextEditingController();
  String _query = '';
  int _selected = 0;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  List<Section> _matches() {
    final tokens = _query.trim().toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (tokens.isEmpty) return widget.sections;
    return [
      for (final s in widget.sections)
        if (_matchesSection(s, tokens)) s,
    ];
  }

  bool _matchesSection(Section s, List<String> tokens) {
    final hay = '${ManagerHomeState.name(s)} ${s.name} ${ManagerHomeState.keywords(s)}'.toLowerCase();
    return tokens.every(hay.contains);
  }

  void _pick(Section s) => Navigator.of(context).pop(s);

  KeyEventResult _onKey(FocusNode node, KeyEvent event, List<Section> hits) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (hits.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _selected = (_selected + 1) % hits.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _selected = (_selected - 1 + hits.length) % hits.length);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = cornerSizes(context).radius;
    final hits = _matches();
    final idx = hits.isEmpty ? 0 : _selected.clamp(0, hits.length - 1);

    return Dialog(
      key: const ValueKey('quick-search-dialog'),
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 480),
        child: Focus(
          onKeyEvent: (node, event) => _onKey(node, event, hits),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: TextField(
                  key: const ValueKey('quick-search-field'),
                  controller: _ctrl,
                  autofocus: true,
                  onChanged: (v) => setState(() {
                    _query = v;
                    _selected = 0;
                  }),
                  onSubmitted: (_) {
                    if (hits.isNotEmpty) _pick(hits[idx]);
                  },
                  decoration: InputDecoration(
                    hintText: tr('Jump to a setting or page (e.g. DNS, BBR, HDR, Shortcuts)…'),
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: tr('Clear'),
                            onPressed: () {
                              _ctrl.clear();
                              setState(() {
                                _query = '';
                                _selected = 0;
                              });
                            },
                            icon: const Icon(Icons.close, size: 16),
                          ),
                  ),
                ),
              ),
              Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
              Flexible(
                child: hits.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Center(
                          child: Text(
                            tr('No matching settings pages.'),
                            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: hits.length,
                        itemBuilder: (context, i) {
                          final s = hits[i];
                          final active = i == idx;
                          final isCurrent = s == widget.current;
                          return ListTile(
                            key: ValueKey('quick-search-item-${s.name}'),
                            dense: true,
                            selected: active,
                            selectedTileColor: scheme.primary.withValues(alpha: 0.14),
                            leading: Icon(
                              ManagerHomeState.icon(s, on: active || isCurrent),
                              size: 18,
                              color: active || isCurrent ? scheme.primary : scheme.onSurfaceVariant,
                            ),
                            title: Text(
                              widget.hiddenPages.contains(s) ? '${ManagerHomeState.name(s)} · ${tr('Hidden')}' : ManagerHomeState.name(s),
                              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                fontWeight: active || isCurrent ? FontWeight.w600 : FontWeight.w400,
                              ),
                            ),
                            trailing: isCurrent
                                ? Text(
                                    tr('Open'),
                                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.primary),
                                  )
                                : null,
                            onTap: () => _pick(s),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SidebarLegendDialog extends StatelessWidget {
  const SidebarLegendDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final items = [
      (
        Icons.drag_indicator,
        tr('Drag groups & pages'),
        tr('Drag a group heading to reorder groups, or drag a page into another group.'),
      ),
      (
        Icons.more_vert,
        tr('Right-click menu'),
        tr('Right-click a group, page, or sidebar background to hide, pin, rename, or switch presets.'),
      ),
      (
        Icons.push_pin_outlined,
        tr('Pinned pages'),
        tr('Pinned pages stay in a quick-access card at the top of the sidebar.'),
      ),
      (
        Icons.visibility_off_outlined,
        tr('Hidden items'),
        tr('Hidden pages and groups stay out of sight; use the bottom bar to reveal or restore them.'),
      ),
      (
        Icons.auto_awesome_outlined,
        tr('Sidebar presets'),
        tr('Switch between Everyday and Power User views from the sidebar menu or Settings.'),
      ),
      (
        Icons.search,
        tr('Quick search'),
        tr('Press Ctrl+K to jump to any page, including hidden ones.'),
      ),
      (
        Icons.swap_horiz,
        tr('Resize sidebar'),
        tr('Drag the sidebar edge to resize; double-click to reset to default width.'),
      ),
    ];
    return Dialog(
      key: const ValueKey('sidebar-legend-dialog'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 540),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.info_outline, size: 20, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(tr('Navigation & sidebar'), style: theme.textTheme.titleMedium),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Divider(height: 1),
              const SizedBox(height: 10),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (icon, title, desc) in items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Icon(icon, size: 18, color: scheme.primary),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(title, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 2),
                                    Text(desc, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(tr('Close')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({required this.section, required this.on, required this.onTap, required this.radius});
  final Section section;
  final bool on;
  final VoidCallback onTap;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final color = on ? scheme.primary : scheme.onSurface;
    final neutral = scheme.onSurface;
    final label = ManagerHomeState.name(section);
    final entry = Material(
      animationDuration: reduced ? Duration.zero : const Duration(milliseconds: 160),
      color: on ? scheme.primary.withValues(alpha: .13) : Colors.transparent,
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('nav-${section.name}'),
        onTap: onTap,
        hoverColor: neutral.withValues(alpha: .08),
        child: SizedBox(
          height: Sidebar.itemHeight,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: 10),
            child: Row(
              children: [
                AnimatedContainer(duration: reduced ? Duration.zero : const Duration(milliseconds: 160),
                  width: 3, height: on ? 18 : 0,
                  decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(3))),
                const SizedBox(width: 10),
                Icon(ManagerHomeState.icon(section, on: on), size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color, fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Semantics(selected: on, button: true, child: Tooltip(message: label, excludeFromSemantics: true, child: entry));
  }
}
