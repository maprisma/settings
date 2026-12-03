import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr;

import 'ai_page.dart';
import 'apps_page.dart';
import 'bar_editor.dart';
import 'core_call.dart';
import 'jobs_model.dart';
import 'desktop_page.dart';
import 'notifications_page.dart';
import 'optimize_page.dart';
import 'pages.dart';
import 'power_page.dart';
import 'presets_page.dart';
import 'settings_page.dart';
import 'skin.dart';
import 'system_apps_page.dart';
import 'theme_page.dart';
import 'theme.dart';
import 'voice_page.dart';
import 'window.dart';

/// The window's pages, in the sidebar's order.
enum Section { systemApps, apps, network, bluetooth, appearance, theme, presets, bar, displays, sound, notifications, ai, voice, power, optimize, input, shortcuts, applications, time, about, settings }

/// The window as COSMIC Settings lays it out: a sidebar of pages left (icon and name, the open
/// one highlighted), the page right. Below [condensedBelow] the sidebar hides behind a toggle
/// that shows it over the whole window until a page is chosen. Ctrl+1…9 open a page, Ctrl+B the
/// bar, Ctrl+, the settings, Ctrl+F the list's filter. The sidebar's entries and separators are
/// dragged into the order the user likes (settings `sidebar_order`; right-click adds or removes
/// a separator or puts the default order back).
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
    this.skinSetting = 'native',
    this.screenshotKey = true,
    this.compatBackground = true,
    this.onSettingsChanged,
    this.page,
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
  final themeSearchFocus = FocusNode();
  final ValueNotifier<int> _refreshTrigger = ValueNotifier<int>(0);

  /// The desktop as apps.list told it ('other': no bar of ours, so no Bar page).
  String desktop = 'cosmic';

  /// The sidebar's order: page names and [separator]s ([defaultOrder] until the saved one loads).
  List<String> order = defaultOrder();

  /// A separator line in [order].
  static const separator = '-';

  /// Enum order, one separator above Settings (as COSMIC Settings has it).
  static List<String> defaultOrder() => [for (final s in Section.values) if (s != Section.settings) s.name, separator, Section.settings.name];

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

  /// A saved order made fit: unknown names and doubled/leading/trailing separators go, pages
  /// added since it was saved come in after the page they follow in [defaultOrder].
  static List<String> mergeOrder(List? saved) {
    if (saved == null || saved.isEmpty) return defaultOrder();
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

  bool _shown(String entry) => entry == separator || (entry != Section.bar.name || desktop != 'other');

  /// The sidebar's entries on this desktop (no Bar without a bar of ours).
  List<String> get entries => [for (final e in order) if (_shown(e)) e];

  List<Section> get sections => [for (final e in entries) if (e != separator) Section.values.byName(e)];

  /// The sidebar was reordered to [shown]: hidden pages keep their place, consecutive/leading/
  /// trailing separators are normalized, and the order is saved.
  void reorder(List<String> shown) {
    final next = List.of(shown);
    for (final (i, e) in order.indexed) {
      if (!_shown(e)) next.insert(min(i, next.length), e);
    }
    final normalized = normalizeSeparators(next);
    setState(() => order = normalized);
    unawaited(_saveOrder(normalized));
  }

  /// The default order back (the saved one is removed).
  void resetOrder() {
    setState(() => order = defaultOrder());
    unawaited(_saveOrder(null));
  }

  Future<void> _saveOrder(List<String>? value) async {
    try {
      await widget.core('settings.set', {'key': 'sidebar_order', 'value': value});
    } catch (_) {
      // Not saved: the order holds until the window closes.
    }
  }

  Future<void> _loadOrder() async {
    try {
      final r = await widget.core('settings.get');
      if (mounted && r['sidebar_order'] is List) setState(() => order = mergeOrder(r['sidebar_order'] as List));
    } catch (_) {}
  }

  static IconData icon(Section s, {bool on = false}) => switch (s) {
    Section.systemApps => on ? Icons.apps : Icons.apps_outlined,
    Section.apps => on ? Icons.widgets : Icons.widgets_outlined,
    Section.network => on ? Icons.wifi : Icons.wifi_outlined,
    Section.bluetooth => on ? Icons.bluetooth : Icons.bluetooth_outlined,
    Section.appearance => on ? Icons.palette : Icons.palette_outlined,
    Section.theme => on ? Icons.style : Icons.style_outlined,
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
    Section.applications => on ? Icons.grid_view : Icons.grid_view_outlined,
    Section.time => on ? Icons.schedule : Icons.schedule_outlined,
    Section.about => on ? Icons.info : Icons.info_outlined,
    Section.settings => on ? Icons.settings : Icons.settings_outlined,
  };

  static String name(Section s) => switch (s) {
    Section.systemApps => tr('Apps'),
    Section.apps => tr('Maprisma Apps'),
    Section.network => tr('Network & Wireless'),
    Section.bluetooth => tr('Bluetooth'),
    Section.appearance => tr('Appearance'),
    Section.theme => tr('Theme'),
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
    Section.about => tr('About'),
    Section.settings => tr('Settings'),
  };

  /// Searchable keywords for the Ctrl+K Quick Search command palette.
  static String keywords(Section s) => switch (s) {
    Section.systemApps => tr('apps installed packages updates pacman flatpak uninstall'),
    Section.apps => tr('maprisma apps launcher theme mail narrator translator playground dictation install update'),
    Section.network => tr('network wifi wireless ethernet vpn lan devices monitor ip connections bandwidth'),
    Section.bluetooth => tr('bluetooth bt headphones speaker mouse keyboard pair devices'),
    Section.appearance => tr('appearance animations hyprland look windows rounding blur'),
    Section.theme => tr('theme themes colors dark light wallpapers favorites palette'),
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
      builder: (_) => QuickSearchDialog(sections: sections, current: section),
    );
    if (picked != null && mounted) open(picked);
  }

  void open(Section s) {
    if (navOpen) setState(() => navOpen = false);
    if (!sections.contains(s) || s == section) return;
    final left = section;
    setState(() => section = s);
    // Back on either list: the keyboard goes to its filter again.
    if (s == Section.systemApps) WidgetsBinding.instance.addPostFrameCallback((_) => systemAppsKey.currentState?.filterFocus.requestFocus());
    if (s == Section.apps) WidgetsBinding.instance.addPostFrameCallback((_) => appsKey.currentState?.filterFocus.requestFocus());
    // Back from the bar: the list shows the bar states as they are now.
    if (left == Section.bar) unawaited(appsKey.currentState?.reload());
  }

  bool _keys(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    // Only while no dialog or menu is above the window.
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    final hw = HardwareKeyboard.instance;
    final k = event.logicalKey;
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
    _refreshTrigger.dispose();
    super.dispose();
  }

  Widget _page(Section s) => switch (s) {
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
    Section.theme => ThemePage(key: const ValueKey('theme-page'), core: widget.core, onShowApps: () => open(Section.apps), searchFocus: themeSearchFocus),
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
    Section.about => AboutPage(key: const ValueKey('about-page'), core: widget.core),
    Section.settings => ManagerSettingsPage(
      key: const ValueKey('settings-page'),
      core: widget.core,
      languageSetting: widget.languageSetting,
      cornersSetting: widget.cornersSetting,
      skinSetting: widget.skinSetting,
      screenshotKey: widget.screenshotKey,
      compatBackground: widget.compatBackground,
      onLanguageChanged: () async {
        await widget.onLanguageChanged?.call();
        await Future.wait([
          ?appsKey.currentState?.reload(),
          ?systemAppsKey.currentState?.reload(),
        ]);
      },
      onSettingsChanged: widget.onSettingsChanged,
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
          Positioned.fill(child: PageRefreshScope(trigger: _refreshTrigger, child: _page(section))),
        if (condensed && navOpen)
          Positioned.fill(
            child: CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => setState(() => navOpen = false)},
              child: Focus(
                autofocus: true,
                child: Container(
                  color: Theme.of(context).colorScheme.surface,
                  alignment: Alignment.topLeft,
                  child: Sidebar(entries: entries, selected: section, onSelected: open, onReorder: reorder, onReset: resetOrder, onQuickSearch: openQuickSearch, full: true),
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
            Sidebar(entries: entries, selected: section, onSelected: open, onReorder: reorder, onReset: resetOrder, onQuickSearch: openQuickSearch),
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

/// COSMIC Settings' navigation: a rounded panel of entries, icon and name, the open one on a
/// light pill in the accent's colour. [full]: the condensed window's, as wide as the window.
/// The entries and the separator lines ([ManagerHomeState.separator]) are dragged into another
/// order ([onReorder] gets the new list); right-click adds a separator below an entry, removes
/// one, or puts the default order back ([onReset]).
class Sidebar extends StatelessWidget {
  const Sidebar({super.key, required this.entries, required this.selected, required this.onSelected, this.onReorder, this.onReset, this.onQuickSearch, this.full = false});
  final List<String> entries;
  final Section selected;
  final ValueChanged<Section> onSelected;
  final ValueChanged<List<String>>? onReorder;
  final VoidCallback? onReset;
  final VoidCallback? onQuickSearch;
  final bool full;

  /// COSMIC's nav_bar: at most 280 wide, 8 padding, 32 px rows 8 apart, 16 px icons.
  static const width = 240.0, itemHeight = 32.0, gap = 8.0;

  /// A separator's row: a line with room to grab it.
  static const separatorHeight = 12.0;

  static const _sep = ManagerHomeState.separator;

  /// [entries] with the entry at [from] moved to [to] (its index after the move).
  static List<String> moved(List<String> entries, int from, int to) {
    final next = List.of(entries);
    next.insert(to, next.removeAt(from));
    return next;
  }

  Future<void> _menu(BuildContext context, Offset at, int? index) async {
    final isSep = index != null && entries[index] == _sep;
    final canAdd = !isSep && index != null && index < entries.length - 1 && entries[index + 1] != _sep;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        if (isSep) PopupMenuItem(key: const ValueKey('nav-menu-remove'), value: 'remove', child: Text(tr('Remove this separator'))),
        if (!isSep) PopupMenuItem(key: const ValueKey('nav-menu-add'), enabled: canAdd, value: 'add', child: Text(index == null ? tr('Add a separator') : tr('Add a separator below'))),
        PopupMenuItem(key: const ValueKey('nav-menu-reset'), value: 'reset', child: Text(tr('Default order'))),
      ],
    );
    switch (choice) {
      case 'remove':
        onReorder?.call(List.of(entries)..removeAt(index!));
      case 'add':
        if (canAdd) onReorder?.call(List.of(entries)..insert(index + 1, _sep));
      case 'reset':
        onReset?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = cornerSizes(context);
    final skin = activeSkinStyle(context);
    final r = min(radius.radius, 16.0);
    final canMove = onReorder != null;
    var separators = 0;
    final keys = [for (final e in entries) e == _sep ? 'sep-${separators++}' : e];

    Widget item(BuildContext context, int i) {
      final e = entries[i];
      final Widget row = e == _sep
          ? Tooltip(
              message: tr('Drag to move · right-click to remove'),
              waitDuration: const Duration(milliseconds: 800),
              child: MouseRegion(
                cursor: canMove ? SystemMouseCursors.grab : MouseCursor.defer,
                child: SizedBox(
                  key: ValueKey('nav-separator-${keys[i].substring(4)}'),
                  height: separatorHeight,
                  child: Center(child: Divider(height: 1, thickness: 1, color: scheme.outlineVariant.withValues(alpha: .6))),
                ),
              ),
            )
          : _Entry(section: Section.values.byName(e), on: e == selected.name, onTap: () => onSelected(Section.values.byName(e)), radius: r);
      Widget child = Padding(padding: const EdgeInsets.only(bottom: Sidebar.gap), child: row);
      if (canMove) {
        child = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onSecondaryTapUp: (d) => _menu(context, d.globalPosition, i),
          child: ReorderableDragStartListener(index: i, child: child),
        );
      }
      return KeyedSubtree(key: ValueKey('nav-item-${keys[i]}'), child: child);
    }

    return Container(
      key: const ValueKey('sidebar'),
      width: full ? double.infinity : width,
      margin: EdgeInsets.fromLTRB(8, full ? 4 : 8, full ? 8 : 0, 8),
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
            if (onQuickSearch != null) ...[
              Tooltip(
                message: tr('Quick search (Ctrl+K)'),
                child: Material(
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(r),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: const ValueKey('nav-quick-search'),
                    onTap: onQuickSearch,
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
              const SizedBox(height: 8),
            ],
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onSecondaryTapUp: canMove ? (d) => _menu(context, d.globalPosition, null) : null,
                child: !canMove
                    ? ListView(children: [for (var i = 0; i < entries.length; i++) item(context, i)])
                    : ReorderableListView.builder(
                        buildDefaultDragHandles: false,
                        itemCount: entries.length,
                        itemBuilder: item,
                        onReorderItem: (from, to) => onReorder!(moved(entries, from, to)),
                        proxyDecorator: (child, _, _) => Material(
                          color: scheme.surfaceContainerHighest,
                          elevation: 3,
                          borderRadius: BorderRadius.circular(r),
                          child: child,
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Modal Quick-Search / Command Palette (Ctrl+K) indexing all sidebar sections and keywords.
class QuickSearchDialog extends StatefulWidget {
  const QuickSearchDialog({super.key, required this.sections, required this.current});
  final List<Section> sections;
  final Section current;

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
                              ManagerHomeState.name(s),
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

class _Entry extends StatelessWidget {
  const _Entry({required this.section, required this.on, required this.onTap, required this.radius});
  final Section section;
  final bool on;
  final VoidCallback onTap;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // As COSMIC's NavBar style: the open one on a 20 % neutral, accent text, semibold; hover 30 %.
    final color = on ? scheme.primary : scheme.onSurface;
    final neutral = scheme.onSurface;
    final label = ManagerHomeState.name(section);
    final entry = Material(
      color: on ? neutral.withValues(alpha: .12) : Colors.transparent,
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('nav-${section.name}'),
        onTap: onTap,
        hoverColor: neutral.withValues(alpha: .08),
        child: SizedBox(
          height: Sidebar.itemHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(ManagerHomeState.icon(section, on: on), size: 16, color: color),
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
    return Semantics(selected: on, button: true, child: entry);
  }
}
