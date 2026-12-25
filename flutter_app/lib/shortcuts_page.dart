import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart'
    show
        editableShortcutCategories,
        findShortcutConflictIndices,
        formatMarkdownCheatSheet,
        isMouseShortcut,
        isOriginalOrigin,
        modLabels,
        modOrder,
        shortcutCategories,
        shortcutComboId,
        shortcutComboLabel,
        shortcutComboString,
        shortcutDialogSize,
        shortcutKeyLabel,
        shortcutLeader,
        shortcutModMask,
        shortcutsCollide,
        summarizeShortcutAction,
        syntheticShortcutTarget,
        makeShortcutCombo,
        tr,
        trf;
import 'package:maprisma_ui/settings.dart';

import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart';
import 'theme.dart';

/// Metadata for each shortcut subcategory group card.
typedef _CatMeta = ({String title, String description, IconData icon});

_CatMeta _categoryMeta(String cat) => switch (cat) {
  'custom' => (
    title: tr('Custom & User'),
    description: tr('Shortcuts you defined in Maprisma Settings or in your own desktop configuration.'),
    icon: Icons.star_outline,
  ),
  'apps' => (
    title: tr('Apps'),
    description: tr('Launch applications, Maprisma apps, terminals, browsers, and web apps.'),
    icon: Icons.apps_outlined,
  ),
  'navigation' => (
    title: tr('Navigation & Workspaces'),
    description: tr('Switch workspaces, focus windows and monitors, scratchpad, and window groups.'),
    icon: Icons.open_with_outlined,
  ),
  'windows' => (
    title: tr('Windows & Tiling'),
    description: tr('Close, fullscreen, float, split, swap, resize, and arrange windows.'),
    icon: Icons.view_quilt_outlined,
  ),
  'system' => (
    title: tr('Menus & System'),
    description: tr('Desktop menus, bar panels, notifications, lock screen, and system toggles.'),
    icon: Icons.tune_outlined,
  ),
  'media' => (
    title: tr('Capture & Media'),
    description: tr('Screenshots, screen recording, volume, brightness, and media playback.'),
    icon: Icons.volume_up_outlined,
  ),
  'clipboard' => (
    title: tr('Clipboard & Input'),
    description: tr('Universal copy/paste, clipboard history, emojis, dictation, and keyboard layouts.'),
    icon: Icons.content_copy_outlined,
  ),
  'originals' => (
    title: tr('Other Originals'),
    description: tr('Additional built-in desktop and compositor shortcuts.'),
    icon: Icons.keyboard_outlined,
  ),
  'disabled' => (
    title: tr('Disabled'),
    description: tr('Original or external shortcuts turned off here. Restore them any time.'),
    icon: Icons.restore_outlined,
  ),
  _ => (title: cat, description: '', icon: Icons.keyboard_outlined),
};

const _filterModes = <(String, String)>[
  ('all', 'All'),
  ('conflicts', 'Conflicts'),
  ('custom_all', 'Custom'),
  ('apps', 'Apps'),
  ('navigation', 'Navigation'),
  ('windows', 'Windows'),
  ('system', 'System'),
  ('media', 'Media'),
  ('clipboard', 'Clipboard'),
  ('originals_all', 'Originals'),
  ('disabled', 'Disabled'),
];

const _keyRows = [
  ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0', 'minus', 'equal'],
  ['Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P', 'bracketleft', 'bracketright'],
  ['A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L', 'semicolon', 'apostrophe', 'backslash'],
  ['grave', 'Z', 'X', 'C', 'V', 'B', 'N', 'M', 'comma', 'period', 'slash'],
  ['F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11', 'F12'],
  ['Return', 'space', 'Tab', 'BackSpace', 'Delete', 'Home', 'End', 'Page_Up', 'Page_Down', 'Insert', 'Print', 'Left', 'Right', 'Up', 'Down'],
];

const _defaultExpanded = {'custom', 'apps', 'disabled'};

/// Map Flutter's [LogicalKeyboardKey] to a Hyprland/XKB keysym name.
final _flutterKeyNames = <LogicalKeyboardKey, String>{
  for (var i = 0; i < 26; i++)
    LogicalKeyboardKey(LogicalKeyboardKey.keyA.keyId + i): String.fromCharCode(65 + i),
  for (var i = 0; i < 10; i++)
    LogicalKeyboardKey(LogicalKeyboardKey.digit0.keyId + i): '$i',
  LogicalKeyboardKey.f1: 'F1', LogicalKeyboardKey.f2: 'F2', LogicalKeyboardKey.f3: 'F3',
  LogicalKeyboardKey.f4: 'F4', LogicalKeyboardKey.f5: 'F5', LogicalKeyboardKey.f6: 'F6',
  LogicalKeyboardKey.f7: 'F7', LogicalKeyboardKey.f8: 'F8', LogicalKeyboardKey.f9: 'F9',
  LogicalKeyboardKey.f10: 'F10', LogicalKeyboardKey.f11: 'F11', LogicalKeyboardKey.f12: 'F12',
  LogicalKeyboardKey.enter: 'Return', LogicalKeyboardKey.numpadEnter: 'Return',
  LogicalKeyboardKey.space: 'space', LogicalKeyboardKey.tab: 'Tab',
  LogicalKeyboardKey.backspace: 'BackSpace', LogicalKeyboardKey.delete: 'Delete',
  LogicalKeyboardKey.home: 'Home', LogicalKeyboardKey.end: 'End',
  LogicalKeyboardKey.pageUp: 'Page_Up', LogicalKeyboardKey.pageDown: 'Page_Down',
  LogicalKeyboardKey.insert: 'Insert', LogicalKeyboardKey.printScreen: 'Print',
  LogicalKeyboardKey.arrowLeft: 'Left', LogicalKeyboardKey.arrowRight: 'Right',
  LogicalKeyboardKey.arrowUp: 'Up', LogicalKeyboardKey.arrowDown: 'Down',
  LogicalKeyboardKey.minus: 'minus', LogicalKeyboardKey.equal: 'equal',
  LogicalKeyboardKey.bracketLeft: 'bracketleft', LogicalKeyboardKey.bracketRight: 'bracketright',
  LogicalKeyboardKey.backslash: 'backslash', LogicalKeyboardKey.semicolon: 'semicolon',
  LogicalKeyboardKey.quote: 'apostrophe', LogicalKeyboardKey.backquote: 'grave',
  LogicalKeyboardKey.comma: 'comma', LogicalKeyboardKey.period: 'period', LogicalKeyboardKey.slash: 'slash',
};

final _modifierKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftRight,
  LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlRight,
  LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight,
  LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight,
  LogicalKeyboardKey.superKey, LogicalKeyboardKey.hyper,
  LogicalKeyboardKey.capsLock, LogicalKeyboardKey.numLock,
};

/// The Shortcuts sidebar page: native Shortcuts settings + Maprisma Launcher on COSMIC/KDE,
/// and full subcategory group-card shortcut management on Hyprland.
class ShortcutsPage extends StatelessWidget {
  const ShortcutsPage({super.key, required this.core, this.searchFocus});
  final CoreCall core;
  final FocusNode? searchFocus;

  @override
  Widget build(BuildContext context) => DesktopSettingsPage(
    core: core,
    page: 'shortcuts',
    title: tr('Shortcuts'),
    what: tr('keyboard shortcuts'),
    own: (_) => _ShortcutsBody(core: core, searchFocus: searchFocus),
    // KDE / COSMIC: the desktop's settings app stays one click away, the list works here too.
    ownWithNative: (_, card) => _ShortcutsBody(core: core, searchFocus: searchFocus, nativeCard: card),
  );
}

class _ShortcutsBody extends StatefulWidget {
  const _ShortcutsBody({required this.core, this.searchFocus, this.nativeCard});
  final CoreCall core;
  final FocusNode? searchFocus;

  /// "This is set in System Settings" with its button, shown above the list on KDE / COSMIC.
  final Widget? nativeCard;
  @override
  State<_ShortcutsBody> createState() => _ShortcutsBodyState();
}

class _ShortcutsBodyState extends State<_ShortcutsBody> with PageRefreshListener {
  @override
  void onPageRefresh() {
    if (!_busy) unawaited(_load());
  }

  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = true;
  bool _busy = false;
  String _filterMode = 'all';
  String _query = '';
  final Set<String> _expanded = Set<String>.of(_defaultExpanded);
  bool _allExpanded = false;
  late final TextEditingController _searchCtrl = TextEditingController();
  late final FocusNode _ownSearchFocus = FocusNode();
  Size? _savedDialogSize;

  FocusNode get _searchFocus => widget.searchFocus ?? _ownSearchFocus;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadDialogSize());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _ownSearchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadDialogSize() async {
    try {
      final r = await widget.core('settings.get');
      final sz = shortcutDialogSize(r['shortcut_dialog_size']);
      if (mounted && sz != null) {
        _savedDialogSize = Size(sz[0].toDouble(), sz[1].toDouble());
      }
    } catch (_) {}
  }

  Future<void> _saveDialogSize(Size size) async {
    final norm = shortcutDialogSize([size.width.round(), size.height.round()]);
    if (norm == null) return;
    _savedDialogSize = Size(norm[0].toDouble(), norm[1].toDouble());
    try {
      await widget.core('settings.set', {'key': 'shortcut_dialog_size', 'value': norm});
    } catch (_) {}
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data == null;
      _error = null;
    });
    try {
      final r = await widget.core('shortcuts.get');
      if (mounted) {
        setState(() {
          _data = r;
          _loading = false;
        });
      }
    } on ServiceError catch (e) {
      if (mounted) {
        setState(() {
          _error = failure(e);
          _loading = false;
        });
      }
    }
  }

  Map<String, String> get _keycodeMap {
    final raw = _data?['keycodeMap'];
    if (raw is Map) return {for (final e in raw.entries) '${e.key}': '${e.value}'};
    return const {};
  }

  List<Map<String, dynamic>> get _items =>
      [for (final e in (_data?['items'] as List?) ?? const []) if (e is Map) Map<String, dynamic>.from(e)];

  Future<void> _mutate(
    String route,
    Map<String, dynamic> params, {
    required String toast,
    (String, String, String)? testPayload,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await widget.core(route, params);
      if (!mounted) return;
      setState(() {
        _data = r;
        _busy = false;
      });
      _showToast(toast, testPayload: testPayload);
    } on ServiceError catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      tellOn(this, failure(e));
    } finally {
      // any other error (not a ServiceError) must not leave the page stuck busy
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  void _showToast(String message, {(String, String, String)? testPayload}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        duration: Duration(seconds: testPayload != null ? 6 : 4),
        action: testPayload == null
            ? null
            : SnackBarAction(
                label: tr('Test'),
                onPressed: () => unawaited(_runTest(testPayload.$1, testPayload.$2, testPayload.$3)),
              ),
      ));
  }

  Future<void> _runTest(String kind, String value, String desc) async {
    try {
      await widget.core('shortcuts.test', {'action_kind': kind, 'action_value': value});
      if (mounted) tellOn(this, trf('Tested “{0}”.', [desc]));
    } on ServiceError catch (e) {
      if (mounted) tellOn(this, trf('Could not test shortcut: {0}', [e.reason ?? e.code]));
    }
  }

  Future<void> _openDialog([Map<String, dynamic>? item]) async {
    if (_data == null || _busy) return;
    final res = await showDialog<_DialogResult>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ShortcutDialog(
        core: widget.core,
        items: _items,
        keycodeMap: _keycodeMap,
        item: item,
        initialSize: _savedDialogSize,
        onSizeChanged: _saveDialogSize,
        // Two-step chords are Hyprland submaps; KDE and COSMIC bind single chords.
        allowTwoStep: '${_data?['backend'] ?? 'hyprland'}' == 'hyprland',
      ),
    );
    if (res == null || !mounted) return;
    await _mutate(res.route, res.params, toast: res.toast, testPayload: res.testPayload);
  }

  Future<void> _copyCheatSheet() async {
    final md = formatMarkdownCheatSheet(
      _items,
      keycodeMap: _keycodeMap,
      title: tr('Keyboard Shortcuts'),
      categoryTitle: (c) => _categoryMeta(c).title,
    );
    await Clipboard.setData(ClipboardData(text: md));
    if (mounted) _showToast(tr('Shortcut cheat sheet copied to clipboard.'));
  }

  bool _matches(Map<String, dynamic> item, {required bool isConflict}) {
    final etype = '${item['entry_type'] ?? ''}';
    final isOrig = item['is_original'] == true;
    if (_filterMode == 'conflicts') {
      if (!isConflict) return false;
    } else if (_filterMode == 'custom_all') {
      if (etype == 'disabled' || isOrig) return false;
    } else if (_filterMode == 'originals_all') {
      if (etype == 'disabled' || !isOrig) return false;
    } else if (_filterMode != 'all') {
      if ('${item['category'] ?? ''}' != _filterMode) return false;
    }
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final combo = Map<String, dynamic>.from((item['combo'] as Map?) ?? const {});
    final hay = [
      item['description'],
      shortcutComboLabel(combo, _keycodeMap),
      shortcutComboString(combo),
      item['summary'],
      item['source_label'],
      item['action_value'],
    ].join(' ').toLowerCase();
    return q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).every(hay.contains);
  }

  Map<String, List<Map<String, dynamic>>> _grouped(List<Map<String, dynamic>> list) {
    final map = {for (final c in shortcutCategories) c: <Map<String, dynamic>>[]};
    for (final it in list) {
      final cat = '${it['category'] ?? 'originals'}';
      (map[cat] ?? map['originals']!).add(it);
    }
    int naturalCompare(String a, String b) {
      final pa = RegExp(r'\d+|\D+').allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
      final pb = RegExp(r'\d+|\D+').allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
      for (var i = 0; i < math.min(pa.length, pb.length); i++) {
        final na = int.tryParse(pa[i]), nb = int.tryParse(pb[i]);
        final c = (na != null && nb != null) ? na.compareTo(nb) : pa[i].compareTo(pb[i]);
        if (c != 0) return c;
      }
      return pa.length.compareTo(pb.length);
    }

    for (final list in map.values) {
      list.sort((a, b) {
        final ma = a['modified'] == true ? 0 : 1;
        final mb = b['modified'] == true ? 0 : 1;
        if (ma != mb) return ma.compareTo(mb);
        return naturalCompare('${a['description'] ?? ''}', '${b['description'] ?? ''}');
      });
    }
    return map;
  }

  int _pillCount(
    String fid,
    List<Map<String, dynamic>> all,
    Map<String, List<Map<String, dynamic>>> allGrouped,
    Set<int> conflicts,
  ) =>
      switch (fid) {
        'all' => all.where((it) => it['entry_type'] != 'disabled').length,
        'conflicts' => conflicts.length,
        'custom_all' => all.where((it) => it['entry_type'] != 'disabled' && it['is_original'] != true).length,
        'originals_all' => all.where((it) => it['entry_type'] != 'disabled' && it['is_original'] == true).length,
        _ => allGrouped[fid]?.length ?? 0,
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final marks = markColors(context);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final canUndo = _data?['canUndo'] == true;
    final undoLabel = '${_data?['undoLabel'] ?? ''}';
    final allItems = _items;
    final conflictIndices = findShortcutConflictIndices(allItems);
    final conflictItems = Set<Map<String, dynamic>>.identity()
      ..addAll([for (final i in conflictIndices) allItems[i]]);
    final allGrouped = _grouped(allItems);
    final filtered = [
      for (var i = 0; i < allItems.length; i++)
        if (_matches(allItems[i], isConflict: conflictIndices.contains(i))) allItems[i],
    ];
    final shownGrouped = _grouped(filtered);
    final forceExpand = _query.trim().isNotEmpty || (_filterMode != 'all' && _filterMode != 'originals_all');

    return SettingsPage(
      title: tr('Shortcuts'),
      actions: [
        FilledButton.icon(
          key: const ValueKey('shortcuts-new'),
          onPressed: (_busy || _data == null) ? null : () => _openDialog(),
          icon: const Icon(Icons.add, size: 18),
          label: Text(tr('New shortcut')),
        ),
        const SizedBox(width: 6),
        if (wide)
          OutlinedButton.icon(
            key: const ValueKey('shortcuts-copy-cheatsheet'),
            onPressed: (_busy || _data == null) ? null : () => unawaited(_copyCheatSheet()),
            icon: const Icon(Icons.content_copy, size: 16),
            label: Text(tr('Copy cheat sheet')),
          )
        else
          IconButton(
            key: const ValueKey('shortcuts-copy-cheatsheet'),
            tooltip: tr('Copy cheat sheet'),
            onPressed: (_busy || _data == null) ? null : () => unawaited(_copyCheatSheet()),
            icon: const Icon(Icons.content_copy, size: 18),
          ),
        const SizedBox(width: 4),
        IconButton(
          key: const ValueKey('shortcuts-undo'),
          tooltip: canUndo ? trf('Undo: {0}', [undoLabel]) : tr('Undo last change'),
          onPressed: (_busy || !canUndo)
              ? null
              : () => unawaited(_mutate('shortcuts.undo', const {}, toast: trf('Undone: {0}', [undoLabel]))),
          icon: const Icon(Icons.undo),
        ),
        IconButton(
          key: const ValueKey('shortcuts-refresh'),
          tooltip: tr('Refresh'),
          onPressed: _busy ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
      children: [
        if (_loading)
          const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
        else if (_error != null)
          Text(_error!, style: TextStyle(color: scheme.error))
        else ...[
          ?widget.nativeCard,
          if ('${_data?['readError'] ?? ''}'.isNotEmpty)
            SettingsSection(
              children: [
                SettingsItem(
                  leading: Icon(Icons.error_outline, color: scheme.error),
                  title: tr('Could not read the desktop shortcuts'),
                  description: '${_data?['readError']}',
                ),
              ],
            ),
          if (_data?['liveOk'] == false)
            SettingsSection(
              children: [
                SettingsItem(
                  leading: Icon(Icons.info_outline, color: scheme.primary),
                  title: tr('Hyprland is not reachable'),
                  description: tr('Showing shortcuts parsed from configuration files.'),
                ),
              ],
            ),
          // Search & expand/collapse bar
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('shortcuts-search'),
                  controller: _searchCtrl,
                  focusNode: _searchFocus,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: tr('Search shortcuts, keys, or commands…'),
                    prefixIcon: const Icon(Icons.search, size: 18),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: tr('Clear'),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.close, size: 16),
                          ),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(cornerSizes(context).control)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                key: const ValueKey('shortcuts-expand-all'),
                onPressed: () => setState(() {
                  _allExpanded = !_allExpanded;
                  _expanded
                    ..clear()
                    ..addAll(_allExpanded ? shortcutCategories : _defaultExpanded);
                }),
                child: Text(_allExpanded ? tr('Collapse all') : tr('Expand all')),
              ),
            ],
          ),
          // Filter chips
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (fid, flabel) in _filterModes)
                Builder(builder: (context) {
                  final cnt = _pillCount(fid, allItems, allGrouped, conflictIndices);
                  final isConflictPill = fid == 'conflicts';
                  final lbl = cnt > 0 ? '${tr(flabel)} ($cnt)' : tr(flabel);
                  return ChoiceChip(
                    key: ValueKey('shortcuts-filter-$fid'),
                    avatar: isConflictPill && cnt > 0
                        ? Icon(Icons.warning_amber_rounded, size: 16, color: marks.update)
                        : null,
                    label: Text(lbl),
                    selected: _filterMode == fid,
                    onSelected: (_) => setState(() => _filterMode = fid),
                    visualDensity: VisualDensity.compact,
                  );
                }),
            ],
          ),
          // Subcategory group cards
          for (final cat in shortcutCategories)
            if ((shownGrouped[cat] ?? const []).isNotEmpty)
              _buildGroupCard(
                context,
                cat,
                shownGrouped[cat]!,
                expanded: forceExpand || _expanded.contains(cat),
                conflictItems: conflictItems,
              ),
          if (filtered.isEmpty)
            SettingsSection(
              children: [
                SettingsItem(
                  title: _query.trim().isNotEmpty
                      ? trf('No shortcuts match “{0}”.', [_query.trim()])
                      : _filterMode == 'conflicts'
                          ? tr('No conflicting shortcuts.')
                          : (_filterMode == 'disabled' ? tr('No disabled shortcuts.') : tr('No shortcuts in this category yet.')),
                ),
              ],
            ),
        ],
      ],
    );
  }

  Widget _buildGroupCard(
    BuildContext context,
    String cat,
    List<Map<String, dynamic>> items, {
    required bool expanded,
    required Set<Map<String, dynamic>> conflictItems,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final radius = cornerSizes(context).radius;
    final meta = _categoryMeta(cat);

    return Container(
      key: ValueKey('shortcuts-group-$cat'),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('shortcuts-group-toggle-$cat'),
            onTap: () => setState(() {
              if (_expanded.contains(cat)) {
                _expanded.remove(cat);
              } else {
                _expanded.add(cat);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Icon(meta.icon, size: 18, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(meta.title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                        if (meta.description.isNotEmpty)
                          Text(
                            meta.description,
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text('${items.length}', style: Theme.of(context).textTheme.labelSmall),
                  ),
                  const SizedBox(width: 6),
                  Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 20, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, thickness: 1, color: scheme.outlineVariant.withValues(alpha: 0.35)),
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) Divider(height: 1, indent: 16, endIndent: 16, color: scheme.outlineVariant.withValues(alpha: 0.2)),
              _buildRow(context, items[i], isConflict: conflictItems.contains(items[i])),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, Map<String, dynamic> item, {bool isConflict = false}) {
    final scheme = Theme.of(context).colorScheme;
    final marks = markColors(context);
    final etype = '${item['entry_type'] ?? ''}';
    final combo = Map<String, dynamic>.from((item['combo'] as Map?) ?? const {});
    final origCombo = item['orig_combo'] is Map ? Map<String, dynamic>.from(item['orig_combo'] as Map) : null;
    final desc = '${item['description'] ?? ''}';
    final parts = <String>[
      if (isConflict) tr('Conflict'),
      if ('${item['source_label'] ?? ''}'.isNotEmpty) '${item['source_label']}',
      if (etype == 'override' && origCombo != null) trf('changed from {0}', [shortcutComboLabel(origCombo, _keycodeMap)]),
      if (etype == 'custom' && '${item['replaces'] ?? ''}'.isNotEmpty) trf('replaces “{0}”', ['${item['replaces']}']),
      if (etype == 'disabled') tr('disabled'),
      if ('${item['summary'] ?? ''}'.isNotEmpty) '${item['summary']}',
    ];

    final canEdit = item['can_rebind'] == true;
    final canTest = const ['command', 'launch', 'omarchy_expr', 'native'].contains('${item['action_kind'] ?? ''}') &&
        '${item['action_value'] ?? ''}'.isNotEmpty &&
        !isMouseShortcut(combo);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (isConflict) ...[
                      Icon(Icons.warning_amber_rounded, size: 16, color: marks.update),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        desc,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: etype == 'disabled' ? scheme.onSurfaceVariant : scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                if (parts.isNotEmpty)
                  Text(
                    parts.join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _Keycaps(combo: combo, keycodeMap: _keycodeMap, dim: etype == 'disabled'),
          const SizedBox(width: 8),
          if (etype == 'disabled')
            TextButton(
              onPressed: _busy
                  ? null
                  : () => unawaited(_mutate(
                        'shortcuts.restore',
                        {'mods': combo['mods'], 'key': combo['key']},
                        toast: trf('Restored {0}.', [shortcutComboLabel(combo, _keycodeMap)]),
                      )),
              child: Text(tr('Restore')),
            )
          else ...[
            if (canTest)
              IconButton(
                tooltip: tr('Test shortcut'),
                visualDensity: VisualDensity.compact,
                onPressed: _busy ? null : () => unawaited(_runTest('${item['action_kind']}', '${item['action_value']}', desc)),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
              ),
            IconButton(
              tooltip: canEdit ? tr('Change shortcut') : tr('Built-in action — can be disabled or replaced by a new shortcut'),
              visualDensity: VisualDensity.compact,
              onPressed: (_busy || !canEdit) ? null : () => _openDialog(item),
              icon: const Icon(Icons.edit_outlined, size: 18),
            ),
            if (etype == 'override')
              IconButton(
                tooltip: tr('Reset to original shortcut'),
                visualDensity: VisualDensity.compact,
                onPressed: _busy
                    ? null
                    : () => unawaited(_mutate(
                          'shortcuts.reset',
                          {'id': item['id']},
                          toast: trf('Restored original shortcut for {0}.', [desc]),
                        )),
                icon: const Icon(Icons.restore, size: 18),
              ),
            if (etype == 'custom')
              IconButton(
                tooltip: tr('Remove shortcut'),
                visualDensity: VisualDensity.compact,
                onPressed: _busy
                    ? null
                    : () {
                        final lbl = shortcutComboLabel(combo, _keycodeMap);
                        final rep = '${item['replaces'] ?? ''}';
                        final extra = rep.isNotEmpty ? ' ${trf('“{0}” works again.', [rep])}' : '';
                        unawaited(_mutate('shortcuts.remove', {'id': item['id']}, toast: '${trf('Removed {0}.', [lbl])}$extra'));
                      },
                icon: const Icon(Icons.delete_outline, size: 18),
              )
            else
              IconButton(
                tooltip: tr('Disable shortcut'),
                visualDensity: VisualDensity.compact,
                onPressed: _busy
                    ? null
                    : () {
                        final orig = origCombo ?? combo;
                        unawaited(_mutate(
                          'shortcuts.disable',
                          {
                            'mods': orig['mods'],
                            'key': orig['key'],
                            'description': desc,
                            'source': item['source_label'] ?? 'Omarchy',
                            'category': item['category'] ?? 'originals',
                          },
                          toast: trf('Disabled {0}. Restore it any time from Disabled.', [shortcutComboLabel(orig, _keycodeMap)]),
                        ));
                      },
                icon: const Icon(Icons.block_outlined, size: 18),
              ),
          ],
        ],
      ),
    );
  }
}

/// Tactile keycap badges: `[Super] [Shift] [F]`.
class _Keycaps extends StatelessWidget {
  const _Keycaps({required this.combo, this.keycodeMap, this.large = false, this.dim = false});
  final Map<String, dynamic> combo;
  final Map<String, String>? keycodeMap;
  final bool large;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mods = [for (final m in (combo['mods'] as List?) ?? const []) modLabels['$m'] ?? '$m'];
    final key = '${combo['key'] ?? ''}';
    final then = '${combo['then'] ?? ''}';

    Widget cap(String text) => Container(
      padding: EdgeInsets.symmetric(horizontal: large ? 10 : 7, vertical: large ? 4 : 2),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.onSurface.withValues(alpha: 0.30)),
        boxShadow: [
          BoxShadow(
            color: scheme.onSurface.withValues(alpha: 0.26),
            offset: const Offset(0, 1.5),
          ),
        ],
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: large ? 14 : 12,
          fontWeight: FontWeight.w600,
          color: dim ? scheme.onSurface.withValues(alpha: 0.5) : scheme.onSurface,
        ),
      ),
    );

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final m in mods) cap(m),
        if (key.isNotEmpty) cap(shortcutKeyLabel(key, keycodeMap)),
        if (then.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(tr('then'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ),
          cap(shortcutKeyLabel(then, keycodeMap)),
        ],
      ],
    );
  }
}

class _DialogResult {
  const _DialogResult(this.route, this.params, this.toast, this.testPayload);
  final String route;
  final Map<String, dynamic> params;
  final String toast;
  final (String, String, String)? testPayload;
}

String _baseName(String pathOrId) {
  final idx = pathOrId.lastIndexOf('/');
  return idx >= 0 ? pathOrId.substring(idx + 1) : pathOrId;
}

String _stripDesktopExt(String s) => s.endsWith('.desktop') ? s.substring(0, s.length - 8) : s;

String _commandExecutable(List<String> tokens) {
  var i = 0;
  final n = tokens.length;
  while (i < n) {
    final tok = tokens[i];
    final base = _baseName(tok);
    if (base == 'env') {
      i++;
      while (i < n) {
        if (tokens[i] == '--') {
          i++;
          break;
        }
        if (const {'-u', '--unset', '-C', '--chdir', '-a', '--argv0'}.contains(tokens[i])) {
          i += 2;
          continue;
        }
        if (const {'-i', '--ignore-environment', '-0', '--null', '-v', '--debug'}.contains(tokens[i])) {
          i++;
          continue;
        }
        if (tokens[i].startsWith('-')) return '';
        if (tokens[i].contains('=')) {
          i++;
          continue;
        }
        break;
      }
      continue;
    }
    if (base == 'uwsm-app' || base == 'uwsm') {
      i++;
      if (base == 'uwsm' && i < n && tokens[i] == 'app') i++;
      while (i < n) {
        if (tokens[i] == '--') {
          i++;
          break;
        }
        if (const {'-t', '-s', '-a', '-d', '-T'}.contains(tokens[i])) {
          i += 2;
          continue;
        }
        if (tokens[i].startsWith('-')) {
          i++;
          continue;
        }
        break;
      }
      continue;
    }
    if (tok.contains('=') && !tok.startsWith('/') && !tok.startsWith('./')) {
      i++;
      continue;
    }
    return tok;
  }
  return tokens.isNotEmpty ? tokens.first : '';
}

/// Returns active shortcuts (or disabled ones if [includeDisabled] is true) matching [app].
List<Map<String, dynamic>> shortcutsForApp(
  List<Map<String, dynamic>> items,
  Map<String, dynamic> app, {
  bool isMaprisma = false,
  bool includeDisabled = false,
}) {
  final desktopPath = '${app['desktopPath'] ?? app['desktop_path'] ?? ''}'.trim();
  final desktopId = '${app['desktopId'] ?? app['desktop_id'] ?? ''}'.trim();
  final appId = '${app['id'] ?? ''}'.trim();
  final appIcon = '${app['appIcon'] ?? ''}'.trim();
  final program = '${app['program'] ?? ''}'.trim();
  final exec = '${app['exec'] ?? ''}'.trim();
  final filePath = '${app['file'] ?? app['appimage'] ?? ''}'.trim();
  final bareId = _stripDesktopExt(desktopId.isNotEmpty ? desktopId : appId);
  final maprismaExe = appId == 'settings' ? 'maprisma-settings' : (appId.isNotEmpty ? 'maprisma-$appId' : '');
  final maprismaDesktopIds = <String>{
    if (appIcon.isNotEmpty) _stripDesktopExt(_baseName(appIcon)).toLowerCase(),
    if (appId.isNotEmpty) 'com.maprisma.$appId'.toLowerCase(),
    if (appId == 'settings') 'com.maprisma.manager',
  };

  final matched = <Map<String, dynamic>>[];
  for (final item in items) {
    final etype = '${item['entry_type'] ?? ''}';
    if (!includeDisabled && etype == 'disabled') continue;
    final kind = '${item['action_kind'] ?? ''}';
    final val = '${item['action_value'] ?? ''}'.trim();
    var hit = false;

    if (kind == 'launch' && val.isNotEmpty) {
      final baseVal = _baseName(val);
      final targetPath = val.contains('.desktop:') ? val.substring(0, val.indexOf('.desktop:') + 8) : val;
      final targetBase = _baseName(targetPath);
      final targetBare = _stripDesktopExt(targetBase);
      if (desktopPath.isNotEmpty && targetPath == desktopPath) {
        hit = true;
      } else if (filePath.isNotEmpty && val == filePath) {
        hit = true;
      } else if (program.isNotEmpty && val == program) {
        hit = true;
      } else if (bareId.isNotEmpty && targetBare == bareId) {
        hit = true;
      } else if (desktopId.isNotEmpty && (baseVal == desktopId || baseVal.startsWith('$desktopId:'))) {
        hit = true;
      } else if (isMaprisma && maprismaDesktopIds.contains(targetBare.toLowerCase())) {
        hit = true;
      }
    } else if (kind == 'command' && val.isNotEmpty) {
      final tokens = val.split(RegExp(r'\s+')).map((t) => t.replaceAll(RegExp(r'''^['"]|['"]$'''), '')).toList();
      final firstToken = _commandExecutable(tokens);
      if (isMaprisma && appId == 'settings' && tokens.contains('--page')) {
        hit = false;
      } else if (exec.isNotEmpty && val == exec) {
        hit = true;
      } else if (filePath.isNotEmpty && (val == filePath || firstToken == filePath)) {
        hit = true;
      } else if (program.isNotEmpty && (val == program || firstToken == program)) {
        hit = true;
      } else if (isMaprisma && maprismaExe.isNotEmpty) {
        if (firstToken.isNotEmpty && _baseName(firstToken) == maprismaExe) {
          hit = true;
        }
      }
    }

    if (hit) matched.add(item);
  }
  return matched;
}

/// Clickable shortcut pill shown on an app row when it has one or more shortcuts.
class AppShortcutChip extends StatelessWidget {
  const AppShortcutChip({
    super.key,
    required this.shortcuts,
    required this.keycodeMap,
    this.onTap,
  });

  final List<Map<String, dynamic>> shortcuts;
  final Map<String, String> keycodeMap;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (shortcuts.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final first = shortcuts.first;
    final firstCombo = Map<String, dynamic>.from((first['combo'] as Map?) ?? const {});
    final label = shortcutComboLabel(firstCombo, keycodeMap);
    final suffix = shortcuts.length > 1 ? ' +${shortcuts.length - 1}' : '';
    final tipLines = [
      for (final s in shortcuts)
        '${shortcutComboLabel(Map<String, dynamic>.from((s['combo'] as Map?) ?? const {}), keycodeMap)} — ${s['description'] ?? ''}',
      tr('Click to edit or reset shortcut'),
    ];
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Tooltip(
        message: tipLines.join('\n'),
        child: InkWell(
          borderRadius: BorderRadius.circular(cornerSizes(context).control),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(cornerSizes(context).control),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.45)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.keyboard_outlined, size: 12, color: scheme.primary),
                const SizedBox(width: 4),
                Text(
                  '$label$suffix',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens [ShortcutDialog] to edit an existing shortcut [item]. Returns true when saved.
Future<bool> openEditShortcutItem(
  BuildContext context,
  CoreCall core, {
  required Map<String, dynamic> item,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  Map<String, dynamic> data;
  try {
    data = await core('shortcuts.get');
  } on ServiceError catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(trf('Could not apply shortcuts: {0}', [e.reason ?? e.code]))));
    return false;
  }
  if (!context.mounted) return false;
  final items = [
    for (final x in (data['items'] as List?) ?? const [])
      if (x is Map) Map<String, dynamic>.from(x),
  ];
  final keycodeMap = {
    for (final e in ((data['keycodeMap'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
  };
  Size? initialSize;
  try {
    final s = await core('settings.get');
    final sz = shortcutDialogSize(s['shortcut_dialog_size']);
    if (sz != null) initialSize = Size(sz[0].toDouble(), sz[1].toDouble());
  } catch (_) {}
  if (!context.mounted) return false;
  final res = await showDialog<_DialogResult>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => ShortcutDialog(
      core: core,
      items: items,
      keycodeMap: keycodeMap,
      item: item,
      initialSize: initialSize,
      onSizeChanged: (size) async {
        final norm = shortcutDialogSize([size.width.round(), size.height.round()]);
        if (norm == null) return;
        try {
          await core('settings.set', {'key': 'shortcut_dialog_size', 'value': norm});
        } catch (_) {}
      },
      allowTwoStep: '${data['backend'] ?? 'hyprland'}' == 'hyprland',
    ),
  );
  if (res == null || !context.mounted) return false;
  try {
    await core(res.route, res.params);
    if (!context.mounted) return true;
    final tp = res.testPayload;
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(res.toast),
          duration: tp == null ? const Duration(seconds: 4) : const Duration(seconds: 6),
          action: tp == null
              ? null
              : SnackBarAction(
                  label: tr('Test'),
                  onPressed: () => unawaited(
                    core('shortcuts.test', {'action_kind': tp.$1, 'action_value': tp.$2}).catchError((_) => <String, dynamic>{}),
                  ),
                ),
        ),
      );
    return true;
  } on ServiceError catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(trf('Could not apply shortcuts: {0}', [e.reason ?? e.code]))));
    return false;
  }
}

/// Removes a custom shortcut, resets an overridden one, or disables an original shortcut.
Future<bool> resetOrRemoveShortcut(
  BuildContext context,
  CoreCall core, {
  required Map<String, dynamic> item,
  Map<String, String> keycodeMap = const {},
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final etype = '${item['entry_type'] ?? ''}';
  final combo = Map<String, dynamic>.from((item['combo'] as Map?) ?? const {});
  final origCombo = item['orig_combo'] is Map ? Map<String, dynamic>.from(item['orig_combo'] as Map) : null;
  final desc = '${item['description'] ?? ''}';
  try {
    String toast;
    if (etype == 'custom') {
      await core('shortcuts.remove', {'id': item['id']});
      final lbl = shortcutComboLabel(combo, keycodeMap);
      final rep = '${item['replaces'] ?? ''}';
      final extra = rep.isNotEmpty ? ' ${trf('“{0}” works again.', [rep])}' : '';
      toast = '${trf('Removed {0}.', [lbl])}$extra';
    } else if (etype == 'override') {
      await core('shortcuts.reset', {'id': item['id']});
      toast = trf('Restored original shortcut for {0}.', [desc]);
    } else {
      final orig = origCombo ?? combo;
      await core('shortcuts.disable', {
        'mods': orig['mods'],
        'key': orig['key'],
        'description': desc,
        'source': item['source_label'] ?? 'Omarchy',
        'category': item['category'] ?? 'originals',
        if ('${item['action_kind'] ?? ''}'.isNotEmpty) 'action_kind': item['action_kind'],
        if ('${item['action_value'] ?? ''}'.isNotEmpty) 'action_value': item['action_value'],
      });
      toast = trf('Disabled {0}. Restore it any time from Disabled.', [shortcutComboLabel(orig, keycodeMap)]);
    }
    if (!context.mounted) return true;
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(toast)));
    return true;
  } on ServiceError catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(trf('Could not apply shortcuts: {0}', [e.reason ?? e.code]))));
    return false;
  }
}

/// Opens the resizable [ShortcutDialog] from any page (such as Apps or Maprisma Apps),
/// pre-selecting [app] and an optional freedesktop [actionId] (e.g. a Private Window action).
Future<bool> openAddShortcutForApp(
  BuildContext context,
  CoreCall core, {
  required Map<String, dynamic> app,
  String actionId = '',
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  Map<String, dynamic> data;
  try {
    data = await core('shortcuts.get');
  } on ServiceError catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text(trf('Could not apply shortcuts: {0}', [e.reason ?? e.code]))),
    );
    return false;
  }
  if (!context.mounted) return false;
  final items = [
    for (final x in (data['items'] as List?) ?? const [])
      if (x is Map) Map<String, dynamic>.from(x),
  ];
  final keycodeMap = {
    for (final e in ((data['keycodeMap'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
  };
  Size? initialSize;
  try {
    final s = await core('settings.get');
    final sz = shortcutDialogSize(s['shortcut_dialog_size']);
    if (sz != null) initialSize = Size(sz[0].toDouble(), sz[1].toDouble());
  } catch (_) {}
  if (!context.mounted) return false;
  final res = await showDialog<_DialogResult>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => ShortcutDialog(
      core: core,
      items: items,
      keycodeMap: keycodeMap,
      initialApp: app,
      initialActionId: actionId,
      initialSize: initialSize,
      onSizeChanged: (size) async {
        final norm = shortcutDialogSize([size.width.round(), size.height.round()]);
        if (norm == null) return;
        try {
          await core('settings.set', {'key': 'shortcut_dialog_size', 'value': norm});
        } catch (_) {}
      },
      allowTwoStep: '${data['backend'] ?? 'hyprland'}' == 'hyprland',
    ),
  );
  if (res == null || !context.mounted) return false;
  try {
    await core(res.route, res.params);
    if (!context.mounted) return true;
    final tp = res.testPayload;
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(res.toast),
          duration: tp == null ? const Duration(seconds: 4) : const Duration(seconds: 6),
          action: tp == null
              ? null
              : SnackBarAction(
                  label: tr('Test'),
                  onPressed: () => unawaited(
                    core('shortcuts.test', {'action_kind': tp.$1, 'action_value': tp.$2}).catchError((_) => <String, dynamic>{}),
                  ),
                ),
        ),
      );
    return true;
  } on ServiceError catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text(trf('Could not apply shortcuts: {0}', [e.reason ?? e.code]))),
    );
    return false;
  }
}

/// Resizable App Manager-style Shortcut Overlay Dialog.
class ShortcutDialog extends StatefulWidget {
  const ShortcutDialog({
    super.key,
    required this.core,
    required this.items,
    required this.keycodeMap,
    this.item,
    this.initialApp,
    this.initialActionId = '',
    this.initialSize,
    this.onSizeChanged,
    this.allowTwoStep = true,
  });

  /// True while a [ShortcutDialog] is actively capturing a shortcut key so global handlers
  /// (such as F12 screenshots) do not steal the pressed key.
  static bool get isCapturing => _capturingCount > 0;
  static int _capturingCount = 0;

  final CoreCall core;
  final bool allowTwoStep;
  final List<Map<String, dynamic>> items;
  final Map<String, String> keycodeMap;
  final Map<String, dynamic>? item;
  final Map<String, dynamic>? initialApp;
  final String initialActionId;
  final Size? initialSize;
  final Future<void> Function(Size size)? onSizeChanged;

  @override
  State<ShortcutDialog> createState() => _ShortcutDialogState();
}

class _ShortcutDialogState extends State<ShortcutDialog> {
  bool get _isNew => widget.item == null;
  bool get _isCustomEdit => widget.item != null && widget.item!['entry_type'] == 'custom';
  bool get _hasTargetEditor => _isNew || _isCustomEdit;

  late double _width;
  late double _height;
  Timer? _saveSizeTimer;

  String _targetMode = 'command'; // command | app | action
  String _category = 'custom';
  final _descCtrl = TextEditingController();
  final _cmdCtrl = TextEditingController();
  final _appSearchCtrl = TextEditingController();
  final _descFocus = FocusNode();
  final _cmdFocus = FocusNode();
  final _appSearchFocus = FocusNode();
  final _captureFocus = FocusNode();

  List<Map<String, dynamic>> _apps = const [];
  List<Map<String, dynamic>> _builtins = const [];
  bool _loadingTargets = false;
  Map<String, dynamic>? _selectedApp;
  int _selectedAppActionIdx = 0; // 0 = app itself, 1..N = sub-actions
  int _selectedBuiltinIdx = 0;

  final Set<String> _mods = {'SUPER', 'SHIFT'};
  String? _key;
  String? _then;
  bool _twoStep = false;
  bool _capturing = false;
  bool _testing = false;
  String? _testStatus;
  bool _testStatusError = false;
  DateTime _lastModPress = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _width = widget.initialSize?.width ?? 620;
    _height = widget.initialSize?.height ?? (_hasTargetEditor ? 680 : 560);

    for (final f in [_descFocus, _cmdFocus, _appSearchFocus]) {
      f.addListener(() {
        if (f.hasFocus && _capturing) _setCapture(false);
      });
    }

    if (widget.item != null) {
      final combo = Map<String, dynamic>.from((widget.item!['combo'] as Map?) ?? const {});
      final m = [for (final x in (combo['mods'] as List?) ?? const []) '$x'];
      _mods
        ..clear()
        ..addAll(m.isEmpty ? const ['SUPER', 'SHIFT'] : m);
      if (_isCustomEdit) {
        _key = combo['key'] as String?;
        _then = combo['then'] as String?;
        _twoStep = (_then ?? '').isNotEmpty;
        _descCtrl.text = '${widget.item!['description'] ?? ''}';
        final kind = '${widget.item!['action_kind'] ?? 'command'}';
        final val = '${widget.item!['action_value'] ?? ''}';
        if (kind == 'launch') {
          _targetMode = 'app';
          _selectedApp = {
            'name': _descCtrl.text,
            'desktop_id': '',
            'desktop_path': val.split(':').first,
            'action_kind': 'launch',
            'action_value': val,
            'actions': const <Map<String, dynamic>>[],
          };
        } else {
          _targetMode = 'command';
          _cmdCtrl.text = val;
        }
        final cat = '${widget.item!['category'] ?? 'custom'}';
        if (editableShortcutCategories.contains(cat)) _category = cat;
      }
    } else if (widget.initialApp != null) {
      _targetMode = 'app';
      _category = 'apps';
    }

    HardwareKeyboard.instance.addHandler(_onKey);
    if (_hasTargetEditor) {
      unawaited(_loadTargets());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setCapture(true);
      });
    }
  }

  @override
  void dispose() {
    _saveSizeTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    if (_capturing) {
      _capturing = false;
      ShortcutDialog._capturingCount = math.max(0, ShortcutDialog._capturingCount - 1);
      unawaited(widget.core('shortcuts.capture', {'enabled': false}).catchError((_) => <String, dynamic>{}));
    }
    _descCtrl.dispose();
    _cmdCtrl.dispose();
    _appSearchCtrl.dispose();
    _descFocus.dispose();
    _cmdFocus.dispose();
    _appSearchFocus.dispose();
    _captureFocus.dispose();
    super.dispose();
  }

  void _scheduleSaveSize() {
    _saveSizeTimer?.cancel();
    _saveSizeTimer = Timer(const Duration(milliseconds: 300), () {
      unawaited(widget.onSizeChanged?.call(Size(_width, _height)));
    });
  }

  Future<void> _loadTargets() async {
    setState(() => _loadingTargets = true);
    try {
      final r = await widget.core('shortcuts.targets');
      if (!mounted) return;
      final loadedApps = [
        for (final a in (r['apps'] as List?) ?? const [])
          if (a is Map) Map<String, dynamic>.from(a),
      ];
      final loadedBuiltins = [
        for (final b in (r['builtins'] as List?) ?? const [])
          if (b is Map) Map<String, dynamic>.from(b),
      ];
      Map<String, dynamic>? preselected;
      var preselectedActionIdx = _selectedAppActionIdx;
      if (widget.item == null && widget.initialApp != null) {
        final want = widget.initialApp!;
        final wantPath = '${want['desktopPath'] ?? want['desktop_path'] ?? want['desktop'] ?? ''}'.trim();
        final wantId = '${want['desktopId'] ?? want['desktop_id'] ?? want['id'] ?? ''}'.trim();
        final wantName = '${want['name'] ?? ''}'.trim().toLowerCase();
        for (final info in loadedApps) {
          if (wantPath.isNotEmpty && '${info['desktop_path'] ?? ''}' == wantPath) {
            preselected = info;
            break;
          }
          if (wantId.isNotEmpty &&
              ('${info['desktop_id'] ?? ''}' == wantId || '${info['desktop_id'] ?? ''}' == '$wantId.desktop')) {
            preselected = info;
            break;
          }
        }
        if (preselected == null && wantName.isNotEmpty) {
          for (final info in loadedApps) {
            if ('${info['name'] ?? ''}'.trim().toLowerCase() == wantName) {
              preselected = info;
              break;
            }
          }
        }
        if (preselected == null) {
          final rawExec = '${want['exec'] ?? ''}'.trim();
          // a bare program path (AppImage) becomes a shell-quoted command: file names are data
          final target = syntheticShortcutTarget(
            desktopPath: wantPath,
            exec: rawExec,
            program: want['program'] is String ? want['program'] as String : '',
          );
          if (target != null) {
            preselected = {
              'name': '${want['name'] ?? wantId}',
              'desktop_id': wantId,
              'desktop_path': wantPath,
              'exec': rawExec,
              'action_kind': target.$1,
              'action_value': target.$2,
              'subtitle': wantId,
              'actions': [
                for (final act in ((want['actions'] as List?) ?? const []))
                  if (act is Map && '${act['id'] ?? ''}'.isNotEmpty && wantPath.isNotEmpty)
                    {
                      'id': '${act['id']}',
                      'name': '${act['name'] ?? act['id']}',
                      'action_kind': 'launch',
                      'action_value': '$wantPath:${act['id']}',
                    },
              ],
            };
            loadedApps.insert(0, preselected);
          }
        }
        if (preselected != null) {
          final acts = (preselected['actions'] as List?) ?? const [];
          preselectedActionIdx = 0;
          if (widget.initialActionId.isNotEmpty) {
            for (var i = 0; i < acts.length; i++) {
              final act = acts[i];
              if (act is Map && '${act['id'] ?? ''}' == widget.initialActionId) {
                preselectedActionIdx = i + 1;
                break;
              }
            }
          }
        }
      }
      setState(() {
        _apps = loadedApps;
        _builtins = loadedBuiltins;
        if (preselected != null) {
          _selectedApp = preselected;
          _selectedAppActionIdx = preselectedActionIdx;
        }
        _loadingTargets = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingTargets = false);
    }
  }

  void _setCapture(bool enabled) {
    if (_capturing == enabled) return;
    if (enabled) {
      ShortcutDialog._capturingCount++;
    } else {
      ShortcutDialog._capturingCount = math.max(0, ShortcutDialog._capturingCount - 1);
    }
    setState(() => _capturing = enabled);
    if (enabled) _captureFocus.requestFocus();
    unawaited(widget.core('shortcuts.capture', {'enabled': enabled}).catchError((_) => <String, dynamic>{}));
  }

  bool get _typingInEntry => _descFocus.hasFocus || _cmdFocus.hasFocus || _appSearchFocus.hasFocus;

  bool get _pickingThen => _twoStep && _key != null;

  Map<String, dynamic>? get _currentCombo {
    if (_key == null) return null;
    final mods = [for (final m in modOrder) if (_mods.contains(m)) m];
    if (_twoStep) return _then == null ? null : makeShortcutCombo(mods, _key, then: _then);
    return makeShortcutCombo(mods, _key);
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    if (_typingInEntry) return false;

    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.escape) {
      _setCapture(false);
      Navigator.of(context).pop();
      return true;
    }
    if (!_capturing) return false;
    if (_modifierKeys.contains(k)) return true;

    final hw = HardwareKeyboard.instance;
    final heldMods = <String>[
      if (hw.isMetaPressed) 'SUPER',
      if (hw.isShiftPressed) 'SHIFT',
      if (hw.isControlPressed) 'CTRL',
      if (hw.isAltPressed) 'ALT',
    ];

    if ((k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) && heldMods.isEmpty) {
      if (_canApply) _apply();
      return true;
    }
    if (k == LogicalKeyboardKey.tab && heldMods.isEmpty) return false;

    final name = _flutterKeyNames[k];
    if (name == null || makeShortcutCombo(const [], name) == null) {
      setState(() {
        _key = null;
        _testStatus = tr('That key cannot be used for a shortcut.');
        _testStatusError = true;
      });
      return true;
    }

    final now = DateTime.now();
    if (widget.allowTwoStep && heldMods.isEmpty && _key != null && !_twoStep && now.difference(_lastModPress).inSeconds < 3) {
      _twoStep = true;
    }
    if (heldMods.isNotEmpty) _lastModPress = now;

    if (heldMods.isEmpty && _pickingThen) {
      setState(() {
        _then = makeShortcutCombo(const [], name)!['key'] as String;
        _testStatus = null;
      });
      return true;
    }

    setState(() {
      if (heldMods.isNotEmpty) {
        _mods
          ..clear()
          ..addAll(heldMods);
      }
      _key = name;
      _then = null;
      _testStatus = null;
    });
    return true;
  }

  (String desc, String kind, String val, String cat) _resolvedTarget() {
    if (!_hasTargetEditor && widget.item != null) {
      return (
        '${widget.item!['description'] ?? ''}',
        '${widget.item!['action_kind'] ?? ''}',
        '${widget.item!['action_value'] ?? ''}',
        '${widget.item!['category'] ?? 'originals'}',
      );
    }
    if (_targetMode == 'command') {
      final cmd = _cmdCtrl.text.trim();
      final desc = _descCtrl.text.trim().isNotEmpty ? _descCtrl.text.trim() : summarizeShortcutAction('command', cmd);
      if (cmd.isEmpty) return ('', '', '', _category);
      return (desc, 'command', cmd, _category);
    }
    if (_targetMode == 'app') {
      final app = _selectedApp;
      if (app == null) return ('', '', '', _category);
      final actions = [for (final a in (app['actions'] as List?) ?? const []) if (a is Map) Map<String, dynamic>.from(a)];
      if (_selectedAppActionIdx >= 1 && _selectedAppActionIdx <= actions.length) {
        final act = actions[_selectedAppActionIdx - 1];
        return ('${app['name']} — ${act['name']}', '${act['action_kind']}', '${act['action_value']}', _category);
      }
      return ('${app['name']}', '${app['action_kind'] ?? 'launch'}', '${app['action_value'] ?? app['desktop_path'] ?? ''}', _category);
    }
    if (_builtins.isEmpty || _selectedBuiltinIdx >= _builtins.length) return ('', '', '', _category);
    final b = _builtins[_selectedBuiltinIdx];
    return ('${b['label']}', '${b['kind']}', '${b['value']}', _category);
  }

  (String level, String owner) _classify(Map<String, dynamic> combo) {
    final editingId = widget.item?['id'] as String?;
    final editingCombo = (widget.item != null && !_isCustomEdit) ? Map<String, dynamic>.from(widget.item!['combo'] as Map) : null;
    if (editingCombo != null && shortcutComboId(combo) == shortcutComboId(editingCombo)) return ('same', '');

    final cid = shortcutComboId(combo);
    final mask = shortcutModMask(combo);
    final keyCf = '${combo['key']}'.toLowerCase();

    for (final it in widget.items) {
      final et = '${it['entry_type'] ?? ''}';
      if (et != 'custom' && et != 'override') continue;
      if (editingId != null && it['id'] == editingId) continue;
      final ic = Map<String, dynamic>.from(it['combo'] as Map);
      if (shortcutComboId(ic) == cid) return ('managed', '${it['description']}');
      if (shortcutsCollide(ic, combo)) return ('managed', '${it['description']}');
    }

    if ((combo['then'] as String?)?.isNotEmpty == true) {
      for (final it in widget.items) {
        final et = '${it['entry_type'] ?? ''}';
        if (et != 'custom' && et != 'override') continue;
        final ic = Map<String, dynamic>.from(it['combo'] as Map);
        if ((ic['then'] as String?)?.isNotEmpty == true &&
            shortcutModMask(ic) == mask &&
            '${ic['key']}'.toLowerCase() == keyCf) {
          return ('free', '');
        }
      }
      return _classify(shortcutLeader(combo));
    }

    for (final it in widget.items) {
      if (it['entry_type'] != 'external') continue;
      if (editingId != null && it['id'] == editingId) continue;
      final ic = Map<String, dynamic>.from(it['combo'] as Map);
      if (shortcutModMask(ic) == mask && '${ic['key']}'.toLowerCase() == keyCf) {
        return (isOriginalOrigin('${it['origin']}') ? 'omarchy' : 'custom', '${it['description']}');
      }
    }
    return ('free', '');
  }

  bool get _canTest {
    final (_, kind, val, _) = _resolvedTarget();
    return val.isNotEmpty && const ['command', 'launch', 'omarchy_expr', 'native'].contains(kind);
  }

  bool get _canApply {
    final (_, _, val, _) = _resolvedTarget();
    final combo = _currentCombo;
    if (val.isEmpty || combo == null || (combo['mods'] as List).isEmpty) return false;
    final (level, _) = _classify(combo);
    if (level == 'same' && !_isCustomEdit) return false;
    return true;
  }

  Future<void> _runTest() async {
    final (desc, kind, val, _) = _resolvedTarget();
    if (val.isEmpty) return;
    _setCapture(false);
    setState(() {
      _testing = true;
      _testStatus = null;
    });
    try {
      await widget.core('shortcuts.test', {'action_kind': kind, 'action_value': val});
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testStatus = trf('✓ Tested — ran “{0}”.', [desc.isNotEmpty ? desc : val]);
        _testStatusError = false;
      });
    } on ServiceError catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testStatus = trf('Could not test shortcut: {0}', [e.reason ?? e.code]);
        _testStatusError = true;
      });
    }
  }

  void _apply() {
    final combo = _currentCombo;
    final (desc, kind, val, cat) = _resolvedTarget();
    if (combo == null || val.isEmpty) return;
    final (level, owner) = _classify(combo);
    final replaces = (level == 'custom' || level == 'omarchy') ? owner : '';
    final comboLbl = shortcutComboLabel(combo, widget.keycodeMap);

    _setCapture(false);
    unawaited(widget.onSizeChanged?.call(Size(_width, _height)));

    if (_isNew) {
      Navigator.of(context).pop(_DialogResult(
        'shortcuts.add',
        {
          'mods': combo['mods'],
          'key': combo['key'],
          if (combo.containsKey('then')) 'then': combo['then'],
          'description': desc,
          'action_kind': kind,
          'action_value': val,
          'category': cat,
          'replaces': replaces,
        },
        trf('Added shortcut {0} → {1}', [comboLbl, desc]),
        (kind, val, desc),
      ));
    } else if (_isCustomEdit) {
      Navigator.of(context).pop(_DialogResult(
        'shortcuts.update',
        {
          'id': widget.item!['id'],
          'mods': combo['mods'],
          'key': combo['key'],
          if (combo.containsKey('then')) 'then': combo['then'],
          'description': desc,
          'action_kind': kind,
          'action_value': val,
          'category': cat,
          'replaces': replaces,
        },
        trf('Updated shortcut {0} → {1}', [comboLbl, desc]),
        (kind, val, desc),
      ));
    } else {
      final orig = Map<String, dynamic>.from((widget.item!['orig_combo'] ?? widget.item!['combo']) as Map);
      Navigator.of(context).pop(_DialogResult(
        'shortcuts.rebind',
        {
          'orig_mods': orig['mods'],
          'orig_key': orig['key'],
          'orig_source': widget.item!['source_label'] ?? 'Omarchy',
          'mods': combo['mods'],
          'key': combo['key'],
          if (combo.containsKey('then')) 'then': combo['then'],
          'description': widget.item!['description'],
          'action_kind': widget.item!['action_kind'],
          'action_value': widget.item!['action_value'],
          'category': widget.item!['category'] ?? 'originals',
          'replaces': replaces,
          if (widget.item!['entry_type'] == 'override') 'override_id': widget.item!['id'],
        },
        trf('Changed {0} to {1}', ['${widget.item!['description']}', comboLbl]),
        ('${widget.item!['action_kind']}', '${widget.item!['action_value']}', '${widget.item!['description']}'),
      ));
    }
  }

  void _pickKey(String k) {
    final mods = [for (final m in modOrder) if (_mods.contains(m)) m];
    final cand = makeShortcutCombo(mods, k);
    final cur = _currentCombo;
    setState(() {
      _testStatus = null;
      if (cand != null && cur != null && shortcutComboId(cand) == shortcutComboId(cur)) {
        _key = null;
        _then = null;
      } else {
        _key = k;
        _then = null;
      }
    });
  }

  void _pickThen(String k) {
    setState(() {
      _testStatus = null;
      _then = (_then != null && _then!.toLowerCase() == k.toLowerCase()) ? null : k;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final marks = markColors(context);
    final screen = MediaQuery.sizeOf(context);
    final maxW = math.max(460.0, math.min(1600.0, screen.width - 48));
    final maxH = math.max(420.0, math.min(1200.0, screen.height - 48));
    final w = _width.clamp(460.0, maxW);
    final h = _height.clamp(420.0, maxH);
    final radius = cornerSizes(context).radius;

    final combo = _currentCombo;
    final (_, _, targetVal, _) = _resolvedTarget();
    final modsList = [for (final m in modOrder) if (_mods.contains(m)) m];

    // Status message & apply button label
    String statusText;
    Color statusColor = scheme.onSurfaceVariant;
    String applyLabel = _isNew ? tr('Assign') : (_isCustomEdit ? tr('Save') : tr('Change'));
    if (_testStatus != null) {
      statusText = _testStatus!;
      statusColor = _testStatusError ? scheme.error : marks.running;
    } else if (_hasTargetEditor && targetVal.isEmpty) {
      statusText = switch (_targetMode) {
        'command' => tr('Enter a command to run, then choose a key combination.'),
        'app' => tr('Select an application, then choose a key combination.'),
        _ => tr('Choose an action, then choose a key combination.'),
      };
    } else if (combo == null) {
      statusText = _pickingThen
          ? tr('Now press the second key on its own, or pick one below.')
          : (_twoStep ? tr('Press the first combo (with modifiers), or pick a key below.') : tr('Press a key, or pick a free key below.'));
    } else if (modsList.isEmpty) {
      statusText = tr('Choose at least one modifier — Super is recommended.');
    } else {
      final (level, owner) = _classify(combo);
      if (level == 'same' && !_isCustomEdit) {
        statusText = tr('That is the current key — press a different one.');
      } else if (level == 'free' || level == 'same') {
        final tip = modsList.contains('SUPER') ? '' : ' ${tr('Without Super, apps can no longer receive it.')}';
        statusText = '${tr('✓ Free.')}$tip';
        statusColor = marks.running;
      } else if (level == 'managed') {
        statusText = trf('Already assigned to “{0}”. Assigning replaces it.', [owner]);
        statusColor = marks.fresh;
        applyLabel = tr('Replace');
      } else if (level == 'custom') {
        statusText = trf('Your binding “{0}”. Assigning turns it off while this shortcut exists; removing brings it back.', [owner]);
        statusColor = marks.fresh;
        applyLabel = tr('Rebind');
      } else {
        statusText = trf('Desktop default “{0}”. Assigning turns it off while this shortcut exists; removing brings it back.', [owner]);
        statusColor = scheme.primary;
        applyLabel = tr('Rebind');
      }
    }

    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        key: const ValueKey('shortcut-dialog-box'),
        width: w,
        height: h,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _isNew ? tr('New shortcut') : tr('Change shortcut'),
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      IconButton(
                        tooltip: tr('Close'),
                        onPressed: () {
                          _setCapture(false);
                          unawaited(widget.onSizeChanged?.call(Size(_width, _height)));
                          Navigator.of(context).pop();
                        },
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
                // Body
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!_isNew && widget.item != null) ...[
                          _buildCurrentSummary(context),
                          const SizedBox(height: 14),
                        ],
                        if (_hasTargetEditor) ...[
                          _buildTargetEditor(context),
                          const SizedBox(height: 14),
                          Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
                          const SizedBox(height: 12),
                        ],
                        // Key capture header
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                tr('Shortcut keys'),
                                style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                            FilterChip(
                              key: const ValueKey('shortcut-record-btn'),
                              label: Text(tr('Record key')),
                              selected: _capturing,
                              onSelected: _setCapture,
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        // Modifier toggles
                        Row(
                          children: [
                            for (var i = 0; i < modOrder.length; i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              Expanded(
                                child: FilterChip(
                                  key: ValueKey('shortcut-mod-${modOrder[i]}'),
                                  label: Center(child: Text(modLabels[modOrder[i]]!)),
                                  showCheckmark: false,
                                  selected: _mods.contains(modOrder[i]),
                                  onSelected: (on) => setState(() {
                                    if (on) {
                                      _mods.add(modOrder[i]);
                                    } else {
                                      _mods.remove(modOrder[i]);
                                    }
                                    _testStatus = null;
                                  }),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (widget.allowTwoStep) CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _twoStep,
                          onChanged: (v) => setState(() {
                            _twoStep = v == true;
                            _then = null;
                            _testStatus = null;
                          }),
                          title: Text(
                            tr('Two steps — then press another key (e.g. Super + Alt + Space, N)'),
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                        const SizedBox(height: 8),
                        // Capture box + Test + Assign
                        Row(
                          children: [
                            Expanded(
                              child: Focus(
                                focusNode: _captureFocus,
                                child: InkWell(
                                  key: const ValueKey('shortcut-capture-box'),
                                  borderRadius: BorderRadius.circular(cornerSizes(context).control),
                                  onTap: () => _setCapture(true),
                                  child: Container(
                                    constraints: const BoxConstraints(minHeight: 44),
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: _capturing ? scheme.primary.withValues(alpha: 0.1) : scheme.surfaceContainer,
                                      borderRadius: BorderRadius.circular(cornerSizes(context).control),
                                      border: Border.all(
                                        color: _capturing ? scheme.primary : scheme.outlineVariant,
                                        width: _capturing ? 2 : 1,
                                      ),
                                    ),
                                    alignment: Alignment.centerLeft,
                                    child: combo != null
                                        ? _Keycaps(combo: combo, keycodeMap: widget.keycodeMap, large: true)
                                        : Wrap(
                                            spacing: 6,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              if (_pickingThen) ...[
                                                _Keycaps(combo: {'mods': modsList, 'key': _key}, keycodeMap: widget.keycodeMap, large: true),
                                                Text(tr('then'), style: Theme.of(context).textTheme.bodySmall),
                                                Text(
                                                  tr('a second key'),
                                                  style: TextStyle(fontStyle: FontStyle.italic, color: scheme.onSurfaceVariant),
                                                ),
                                              ] else ...[
                                                if (modsList.isNotEmpty)
                                                  _Keycaps(combo: {'mods': modsList, 'key': ''}, keycodeMap: widget.keycodeMap, large: true),
                                                Text(
                                                  tr('press or pick a key'),
                                                  style: TextStyle(fontStyle: FontStyle.italic, color: scheme.onSurfaceVariant),
                                                ),
                                              ],
                                            ],
                                          ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              key: const ValueKey('shortcut-test-btn'),
                              onPressed: (_canTest && !_testing) ? _runTest : null,
                              child: Text(tr('Test')),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              key: const ValueKey('shortcut-apply-btn'),
                              onPressed: _canApply ? _apply : null,
                              child: Text(applyLabel),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(statusText, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: statusColor)),
                        const SizedBox(height: 14),
                        // Free keys grid + legend
                        Text(
                          _pickingThen
                              ? trf('Second key after {0}', [shortcutComboLabel({'mods': modsList, 'key': _key}, widget.keycodeMap)])
                              : (modsList.isNotEmpty
                                  ? trf('Keys with {0}', [modsList.map((m) => modLabels[m]!).join(' + ')])
                                  : tr('Free keys')),
                          style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 12,
                          children: [
                            Text('● ${tr('free')}', style: TextStyle(fontSize: 11, color: marks.running)),
                            Text('● ${tr('yours')}', style: TextStyle(fontSize: 11, color: marks.fresh)),
                            Text('● ${tr('desktop default')}', style: TextStyle(fontSize: 11, color: scheme.primary)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (modsList.isEmpty)
                          Text(
                            tr('Choose modifiers above to see every key.'),
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          )
                        else
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final row in _keyRows)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      for (final k in row) _buildKeyChip(context, k, modsList),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            // Right edge resize handle
            Positioned(
              right: 0,
              top: 44,
              bottom: 18,
              width: 8,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeLeftRight,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanUpdate: (d) {
                    setState(() => _width = (_width + d.delta.dx).clamp(460.0, maxW));
                    _scheduleSaveSize();
                  },
                ),
              ),
            ),
            // Bottom edge resize handle
            Positioned(
              left: 16,
              right: 18,
              bottom: 0,
              height: 8,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUpDown,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanUpdate: (d) {
                    setState(() => _height = (_height + d.delta.dy).clamp(420.0, maxH));
                    _scheduleSaveSize();
                  },
                ),
              ),
            ),
            // Bottom-right corner resize grip
            Positioned(
              right: 2,
              bottom: 2,
              width: 18,
              height: 18,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUpLeftDownRight,
                child: GestureDetector(
                  key: const ValueKey('shortcut-dialog-resize-grip'),
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) {
                    setState(() {
                      _width = (_width + d.delta.dx).clamp(460.0, maxW);
                      _height = (_height + d.delta.dy).clamp(420.0, maxH);
                    });
                    _scheduleSaveSize();
                  },
                  child: Icon(Icons.drag_handle, size: 14, color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCurrentSummary(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final it = widget.item!;
    final combo = Map<String, dynamic>.from(it['combo'] as Map);
    final orig = it['orig_combo'] is Map ? Map<String, dynamic>.from(it['orig_combo'] as Map) : null;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('${it['description']}', style: Theme.of(context).textTheme.titleSmall)),
              Text('${it['source_label'] ?? ''}', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(tr('Current:'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              const SizedBox(width: 8),
              _Keycaps(combo: combo, keycodeMap: widget.keycodeMap),
              if (orig != null) ...[
                const Spacer(),
                Text(
                  trf('Original: {0}', [shortcutComboLabel(orig, widget.keycodeMap)]),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTargetEditor(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = cornerSizes(context).control;
    final q = _appSearchCtrl.text.trim().toLowerCase();
    final filteredApps = [
      for (final a in _apps)
        if (q.isEmpty ||
            '${a['name']}'.toLowerCase().contains(q) ||
            '${a['desktop_id']}'.toLowerCase().contains(q) ||
            '${a['subtitle'] ?? ''}'.toLowerCase().contains(q) ||
            ((a['actions'] as List?) ?? const []).any((act) => '${(act as Map)['name']}'.toLowerCase().contains(q)))
          a,
    ].take(80).toList();
    final selectedActions = [
      for (final a in (_selectedApp?['actions'] as List?) ?? const [])
        if (a is Map) Map<String, dynamic>.from(a),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(tr('Action'), style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: [
            ButtonSegment(value: 'command', label: Text(tr('Command'))),
            ButtonSegment(value: 'app', label: Text(tr('Application'))),
            ButtonSegment(value: 'action', label: Text(tr('Built-in action'))),
          ],
          selected: {_targetMode},
          onSelectionChanged: (sel) => setState(() {
            _targetMode = sel.first;
            _testStatus = null;
            if (_targetMode == 'app') _category = 'apps';
            if (_targetMode == 'action' && _builtins.isNotEmpty && _selectedBuiltinIdx < _builtins.length) {
              final c = '${_builtins[_selectedBuiltinIdx]['category'] ?? 'custom'}';
              if (editableShortcutCategories.contains(c)) _category = c;
            }
          }),
        ),
        const SizedBox(height: 10),
        if (_targetMode == 'command') ...[
          TextField(
            key: const ValueKey('shortcut-desc-field'),
            controller: _descCtrl,
            focusNode: _descFocus,
            onChanged: (_) => setState(() => _testStatus = null),
            decoration: InputDecoration(
              hintText: tr('Name (e.g. Toggle HDR)'),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('shortcut-cmd-field'),
            controller: _cmdCtrl,
            focusNode: _cmdFocus,
            onChanged: (_) => setState(() => _testStatus = null),
            decoration: InputDecoration(
              hintText: tr('Command (e.g. omarchy-toggle-hdr)'),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
            ),
          ),
        ] else if (_targetMode == 'app') ...[
          TextField(
            key: const ValueKey('shortcut-app-search'),
            controller: _appSearchCtrl,
            focusNode: _appSearchFocus,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: tr('Filter apps, Maprisma apps & plugins…'),
              prefixIcon: const Icon(Icons.search, size: 18),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 150,
            child: Material(
              color: scheme.surfaceContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radius),
                side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
              ),
              clipBehavior: Clip.antiAlias,
              child: _loadingTargets
                  ? const Center(child: CircularProgressIndicator())
                  : filteredApps.isEmpty
                      ? Center(child: Text(tr('No matching applications.'), style: TextStyle(color: scheme.onSurfaceVariant)))
                      : ListView.builder(
                          itemCount: filteredApps.length,
                          itemBuilder: (ctx, i) {
                            final app = filteredApps[i];
                            final isSel = _selectedApp != null &&
                                _selectedApp!['action_value'] == app['action_value'] &&
                                _selectedApp!['name'] == app['name'];
                            return ListTile(
                              dense: true,
                              selected: isSel,
                              selectedTileColor: scheme.primary.withValues(alpha: 0.14),
                              title: Text('${app['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                '${app['subtitle'] ?? app['desktop_id'] ?? ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                              onTap: () => setState(() {
                                _selectedApp = app;
                                _selectedAppActionIdx = 0;
                                _testStatus = null;
                                final cat = '${app['category'] ?? 'apps'}';
                                if (editableShortcutCategories.contains(cat)) _category = cat;
                              }),
                            );
                          },
                        ),
            ),
          ),
          if (selectedActions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Text(tr('Opens'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField<int>(
                    key: ValueKey('app-action-${_selectedApp!['desktop_id']}'),
                    initialValue: _selectedAppActionIdx.clamp(0, selectedActions.length),
                    isDense: true,
                    decoration: InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
                    ),
                    items: [
                      DropdownMenuItem(value: 0, child: Text('${_selectedApp!['name']}')),
                      for (var i = 0; i < selectedActions.length; i++)
                        DropdownMenuItem(value: i + 1, child: Text(tr((selectedActions[i]['name'] ?? '').toString()))),
                    ],
                    onChanged: (v) => setState(() {
                      _selectedAppActionIdx = v ?? 0;
                      _testStatus = null;
                    }),
                  ),
                ),
              ],
            ),
          ],
        ] else ...[
          DropdownButtonFormField<int>(
            key: ValueKey('builtin-${_builtins.length}'),
            initialValue: _builtins.isEmpty ? null : _selectedBuiltinIdx.clamp(0, _builtins.length - 1),
            isDense: true,
            decoration: InputDecoration(
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
            ),
            items: [
              for (var i = 0; i < _builtins.length; i++)
                DropdownMenuItem(value: i, child: Text(tr((_builtins[i]['label'] ?? '').toString()))),
            ],
            onChanged: (v) => setState(() {
              _selectedBuiltinIdx = v ?? 0;
              _testStatus = null;
              if (_selectedBuiltinIdx < _builtins.length) {
                final c = '${_builtins[_selectedBuiltinIdx]['category'] ?? 'custom'}';
                if (editableShortcutCategories.contains(c)) _category = c;
              }
            }),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            Text(tr('Category'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _category,
                isDense: true,
                decoration: InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
                ),
                items: [
                  for (final c in editableShortcutCategories)
                    DropdownMenuItem(value: c, child: Text(_categoryMeta(c).title)),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _category = v);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildKeyChip(BuildContext context, String k, List<String> mods) {
    final scheme = Theme.of(context).colorScheme;
    final marks = markColors(context);
    final combo = _pickingThen
        ? makeShortcutCombo(mods, _key, then: k)
        : (mods.isNotEmpty ? makeShortcutCombo(mods, k) : null);
    final (level, owner) = combo != null ? _classify(combo) : ('none', '');
    final picked = _pickingThen
        ? (_then != null && _then!.toLowerCase() == k.toLowerCase())
        : (_key != null && _key!.toLowerCase() == k.toLowerCase());

    final Color color = switch (level) {
      'free' => marks.running,
      'managed' || 'custom' => marks.fresh,
      'omarchy' => scheme.primary,
      'same' => scheme.onSurface,
      _ => scheme.onSurfaceVariant,
    };

    final tip = combo == null
        ? tr('Choose modifiers first')
        : switch (level) {
            'free' => trf('{0} — free', [shortcutComboLabel(combo, widget.keycodeMap)]),
            'same' => trf('{0} — current shortcut', [shortcutComboLabel(combo, widget.keycodeMap)]),
            'omarchy' => trf('{0} — desktop default “{1}”; click to rebind', [shortcutComboLabel(combo, widget.keycodeMap), owner]),
            _ => trf('{0} — your binding “{1}”; click to rebind', [shortcutComboLabel(combo, widget.keycodeMap), owner]),
          };

    return Tooltip(
      message: tip,
      child: InkWell(
        key: ValueKey('key-$k'),
        borderRadius: BorderRadius.circular(cornerSizes(context).small),
        onTap: mods.isEmpty ? null : () => _pickingThen ? _pickThen(k) : _pickKey(k),
        child: Container(
          constraints: const BoxConstraints(minWidth: 30),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: picked ? 0.55 : 0.18),
            borderRadius: BorderRadius.circular(cornerSizes(context).small),
            border: Border.all(color: picked ? scheme.onSurface : color, width: picked ? 2 : 1),
          ),
          child: Text(
            shortcutKeyLabel(k, widget.keycodeMap),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: picked ? FontWeight.w700 : FontWeight.w500),
          ),
        ),
      ),
    );
  }
}
