import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_facts.dart';
import 'app_icon.dart';
import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart' show PageRefreshListener;
import 'icon_picker.dart';
import 'package:maprisma_ui/settings.dart' show pageTitleStyle;
import 'theme.dart';

const _areas = ['left', 'center', 'right'];

/// The bar's three areas (left / centre / right) as rows of chips in their real order, the
/// desktop's own entries greyed but movable (`bar.get`). Drag a chip within an area or into
/// another, or into "Not in the bar"; with a chip focused: Left/Right move it, Up/Down to the area
/// above or below, Delete takes one of ours out. Writes with `bar.move` / `bar.place` / `bar.remove`, each
/// with the revision it was read at: a concurrent edit (`changed`) is shown with Reload.
class BarEditorPage extends StatefulWidget {
  const BarEditorPage({super.key, required this.core, required this.apps, this.embedded = false, this.onLeave, this.onIconsChanged});
  final CoreCall core;

  /// In the sidebar's Bar page: no Back button; Esc calls [onLeave] (back to the list).
  final bool embedded;
  final VoidCallback? onLeave;
  final VoidCallback? onIconsChanged;
  final List<App> apps;
  @override
  State<BarEditorPage> createState() => BarEditorPageState();
}

class BarEditorPageState extends State<BarEditorPage> with PageRefreshListener {
  @override
  void onPageRefresh() => unawaited(load());

  Map<String, dynamic>? bar;
  String? error;
  bool stale = false, working = false;
  String? selected;
  final _keys = <String, GlobalKey>{};
  final _focus = <String, FocusNode>{};
  ({String area, int slot})? _dropAt;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  @override
  void dispose() {
    for (final f in _focus.values) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> load() async {
    try {
      final r = await widget.core('bar.get');
      if (!mounted) return;
      setState(() {
        bar = r;
        error = r['error'] as String?;
        stale = false;
      });
      final s = selected;
      if (s != null) WidgetsBinding.instance.addPostFrameCallback((_) => _focus[s]?.requestFocus());
    } on ServiceError catch (e) {
      if (mounted) setState(() => error = '${e.code}: ${e.reason ?? ''}');
    }
  }

  App? _app(Object? id) => widget.apps.where((a) => a['id'] == id).firstOrNull;

  List<Map> entries(String area) => (((bar?['areas'] as Map?)?[area] as List?) ?? const []).cast<Map>();
  /// Our icons that are out of the bar, of installed apps only.
  List<Map> get out => [
    for (final o in ((bar?['out'] as List?) ?? []).cast<Map>())
      if (_app(o['app']) case final a? when installed(a)) o,
  ];

  Future<void> _write(String route, Map<String, dynamic> params) async {
    if (working) return;
    setState(() => working = true);
    try {
      await widget.core(route, {...params, 'revision': ?bar?['revision']});
    } on ServiceError catch (e) {
      if (!mounted) return;
      if (e.code == 'changed') {
        setState(() => stale = true);
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(trf('That did not work ({0}){1}', [e.code, e.reason == null ? '' : ': ${e.reason}']))));
    } finally {
      if (mounted) setState(() => working = false);
    }
    if (!stale) await load();
  }

  /// [entry] to [area] before the chip at [slot] (counted with the entry itself where it is).
  Future<void> moveTo(Map entry, String area, int slot) async {
    final from = entries(area).indexWhere((e) => e['id'] == entry['id']);
    final index = from >= 0 && slot > from ? slot - 1 : slot;
    if (from >= 0 && index == from) return;
    selected = '${entry['id']}';
    await _write('bar.move', {
      if (entry['ours'] == true && entry['app'] != null) 'app': entry['app'] else 'entry': entry['id'],
      'area': area,
      'index': index,
    });
  }

  Future<void> place(Map item, String area, int slot) async {
    selected = '${item['id']}';
    await _write('bar.place', {'app': item['app'], 'area': area, 'index': slot});
  }

  Future<void> takeOut(Map entry) async {
    if (entry['ours'] != true || entry['app'] == null) return;
    selected = '${entry['id']}';
    await _write('bar.remove', {'app': entry['app']});
  }

  Future<void> _changeIcon(App app) async {
    final changed = await showDialog<bool>(context: context, builder: (_) => IconPicker(core: widget.core, app: app));
    if (changed == true && mounted) {
      await load();
      widget.onIconsChanged?.call();
    }
  }

  String _label(Map e) {
    final app = _app(e['app']);
    return app == null ? '${e['name'] ?? e['id']}' : '${app['name']}'.replaceFirst('Maprisma ', '');
  }

  Widget _chip(Map e, {required String? area}) {
    final scheme = Theme.of(context).colorScheme;
    final id = '${e['id']}';
    final ours = e['ours'] == true || area == null;
    final app = _app(e['app']);
    final icon = app?['icon'] as Map?;
    final canChangeIcon = app != null && installed(app) && (e['iconChangeable'] ?? ours) == true;
    final iconChanged = e['iconChanged'] == true;
    final barIconFile = e['barIconFile'] as String?;
    final barIconSha = e['barIconSha'] as String?;
    final showBarIcon = iconChanged && barIconFile != null;
    final focus = _focus.putIfAbsent(id, () => FocusNode(debugLabel: id));
    final on = selected == id;
    final hidden = e['shown'] == false;
    // The measuring key only on the chip in the bar: the drag's feedback and placeholder are copies.
    Widget box({Key? key, bool interactive = false}) => Container(
      key: key,
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      padding: EdgeInsets.fromLTRB(8, 4, canChangeIcon ? 6 : 12, 4),
      decoration: BoxDecoration(
        color: ours ? scheme.secondaryContainer.withValues(alpha: .7) : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        border: Border.all(color: on ? scheme.primary : (ours ? scheme.outlineVariant : scheme.outlineVariant.withValues(alpha: .5)), width: on ? 2 : 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (app != null)
            AppIcon(
              showBarIcon ? barIconFile : icon?['file'] as String?,
              symbolic: showBarIcon || icon?['symbolic'] == true,
              size: 20,
              cacheKey: barIconSha,
            )
          else
            Icon(Icons.widgets_outlined, size: 18, color: scheme.onSurfaceVariant.withValues(alpha: .6)),
          const SizedBox(width: 8),
          Text(
            _label(e),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: ours ? scheme.onSurface : scheme.onSurfaceVariant.withValues(alpha: .75)),
          ),
          if (hidden) ...[
            const SizedBox(width: 4),
            Tooltip(message: tr('Not running: it keeps its place but isn\'t drawn'), child: Icon(Icons.visibility_off, size: 14, color: scheme.onSurfaceVariant)),
          ],
          if (canChangeIcon) ...[
            const SizedBox(width: 4),
            if (interactive)
              Tooltip(
                message: tr('Change icon…'),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: ValueKey('bar-icon-${app['id']}'),
                    borderRadius: BorderRadius.circular(4),
                    onTap: working ? null : () => unawaited(_changeIcon(app)),
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: Center(
                        child: Icon(
                          Icons.edit_outlined,
                          size: 14,
                          color: iconChanged ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              )
            else
              SizedBox(
                width: 22,
                height: 22,
                child: Center(
                  child: Icon(
                    Icons.edit_outlined,
                    size: 14,
                    color: iconChanged ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
    final body = box(key: _keys.putIfAbsent(id, GlobalKey.new), interactive: true);
    final chip = Focus(
      focusNode: focus,
      onFocusChange: (f) {
        if (f) setState(() => selected = id);
      },
      onKeyEvent: (_, event) => _chipKey(e, area, event),
      child: GestureDetector(
        onTap: () {
          setState(() => selected = id);
          focus.requestFocus();
        },
        child: Tooltip(
          message: area == null
              ? trf('{0}: drag it into an area (Enter: the end of the centre)', [_label(e)])
              : ours
              ? trf('{0}: drag it, or use the arrow keys (Delete takes it out)', [_label(e)])
              : trf('{0} (the desktop\'s own): it can be moved, not taken out', [_label(e)]),
          waitDuration: Duration(milliseconds: 700),
          child: body,
        ),
      ),
    );
    return Draggable<Map>(
      data: {...e, 'fromArea': area},
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(color: Colors.transparent, child: Opacity(opacity: .85, child: box())),
      childWhenDragging: Opacity(opacity: .3, child: box()),
      onDragEnd: (_) => setState(() => _dropAt = null),
      child: chip,
    );
  }

  KeyEventResult _chipKey(Map e, String? area, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (area == null) {
      if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.space) {
        unawaited(place(e, 'center', entries('center').length));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final list = entries(area);
    final i = list.indexWhere((x) => x['id'] == e['id']);
    if (k == LogicalKeyboardKey.arrowLeft && i > 0) {
      unawaited(moveTo(e, area, i - 1));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight && i >= 0 && i < list.length - 1) {
      unawaited(moveTo(e, area, i + 2));
      return KeyEventResult.handled;
    }
    final a = _areas.indexOf(area);
    if (k == LogicalKeyboardKey.arrowUp && a > 0) {
      unawaited(moveTo(e, _areas[a - 1], entries(_areas[a - 1]).length));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown && a < 2) {
      unawaited(moveTo(e, _areas[a + 1], 0));
      return KeyEventResult.handled;
    }
    if ((k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace) && e['ours'] == true) {
      unawaited(takeOut(e));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Where a drop at [globalPos] lands in [area]: row-aware for wrapped chips,
  /// before the first chip on the same row whose middle is right of it (or at
  /// the end of the row when dropping past its last chip).
  int _slot(String area, Offset globalPos) {
    final list = entries(area);
    for (var i = 0; i < list.length; i++) {
      final box = _keys['${list[i]['id']}']?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      if (globalPos.dy < topLeft.dy) return i;
      if (globalPos.dy <= topLeft.dy + box.size.height &&
          globalPos.dx < topLeft.dx + box.size.width / 2) {
        return i;
      }
    }
    return list.length;
  }

  Widget _area(String area) {
    final scheme = Theme.of(context).colorScheme;
    final list = entries(area);
    final title = switch (area) {
      'left' => tr('Left'),
      'center' => tr('Centre'),
      _ => tr('Right'),
    };
    Widget line() => Container(width: 3, height: 30, margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 4), color: scheme.primary);
    return DragTarget<Map>(
      onWillAcceptWithDetails: (_) => !working,
      onMove: (d) {
        final s = _slot(area, d.offset);
        if (_dropAt?.area != area || _dropAt?.slot != s) setState(() => _dropAt = (area: area, slot: s));
      },
      onLeave: (_) => setState(() => _dropAt = null),
      onAcceptWithDetails: (d) {
        final s = _slot(area, d.offset);
        setState(() => _dropAt = null);
        final e = d.data;
        if (e['fromArea'] == null) {
          unawaited(place(e, area, s));
        } else {
          unawaited(moveTo(e, area, s));
        }
      },
      builder: (context, candidates, _) => Container(
        key: ValueKey('area-$area'),
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(cornerSizes(context).board),
          border: Border.all(color: candidates.isNotEmpty ? scheme.primary : scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
                const Spacer(),
                Text('${list.length}', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (var i = 0; i < list.length; i++) ...[
                    if (_dropAt?.area == area && _dropAt?.slot == i) line(),
                    _chip(list[i], area: area),
                  ],
                  if (_dropAt?.area == area && _dropAt?.slot == list.length) line(),
                  if (list.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(tr('Empty: drop an icon here'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _outRow() {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<Map>(
      onWillAcceptWithDetails: (d) => !working && d.data['fromArea'] != null && d.data['ours'] == true,
      onAcceptWithDetails: (d) => unawaited(takeOut(d.data)),
      builder: (context, candidates, _) => Container(
        key: const ValueKey('area-out'),
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(cornerSizes(context).board),
          border: Border.all(color: candidates.isNotEmpty ? scheme.primary : scheme.outlineVariant, style: BorderStyle.solid),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('Not in the bar'), style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 4),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final o in out) _chip(o, area: null),
                if (out.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(tr('Every installed Maprisma icon is in the bar: drop one here to take it out'),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final b = bar;
    final kind = b?['kind'];
    Widget body;
    if (b == null) {
      body = error != null ? Center(child: Text(error!, style: TextStyle(color: scheme.error))) : const Center(child: CircularProgressIndicator());
    } else if (kind == 'none') {
      body = Center(child: Text(tr('This desktop has no bar Maprisma Settings can edit.')));
    } else if (kind == 'systemTray') {
      final trays = ((b['trays'] as List?) ?? const []).cast<Map>();
      body = ListView(
        padding: EdgeInsets.all(16),
        children: [
          Text('${b['note'] ?? b['error'] ?? tr('Without Maprisma Icons in the panel the icons sit in the system tray: their order is Plasma\'s.')}'),
          SizedBox(height: 12),
          for (final t in trays)
            Builder(
              builder: (context) {
                final app = _app(t['app']);
                final canChangeIcon = app != null && installed(app) && (t['iconChangeable'] ?? true) == true;
                final iconChanged = t['iconChanged'] == true;
                final barIconFile = t['barIconFile'] as String?;
                final barIconSha = t['barIconSha'] as String?;
                final icon = app?['icon'] as Map?;
                final showBarIcon = iconChanged && barIconFile != null;
                return ListTile(
                  leading: app != null
                      ? AppIcon(
                          showBarIcon ? barIconFile : icon?['file'] as String?,
                          symbolic: showBarIcon || icon?['symbolic'] == true,
                          size: 24,
                          cacheKey: barIconSha,
                        )
                      : null,
                  title: Text(_label({'app': t['app'], 'id': t['id']})),
                  subtitle: Text('${t['startsAtLogin'] == true ? tr('starts at login') : tr('doesn\'t start at login')} · ${t['running'] == true ? 'running' : tr('not running')}'),
                  trailing: canChangeIcon
                      ? IconButton(
                          key: ValueKey('bar-icon-${app['id']}'),
                          tooltip: tr('Change icon…'),
                          onPressed: working ? null : () => unawaited(_changeIcon(app)),
                          icon: Icon(Icons.edit_outlined, size: 18, color: iconChanged ? scheme.primary : scheme.onSurfaceVariant),
                        )
                      : null,
                );
              },
            ),
        ],
      );
    } else {
      body = ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          if (error != null) Padding(padding: EdgeInsets.only(bottom: 8), child: Text(error!, style: TextStyle(color: scheme.error))),
          Text(
            kind == 'cosmicPanel'
                ? trf('COSMIC panel "{0}": drag the icons where you want them. The greyed ones are COSMIC\'s own.', [b['panel']])
                : kind == 'maprismaBar'
                    ? tr('Maprisma Bar: drag the icons where you want them. The greyed ones are the bar\'s own.')
                    : tr('Maprisma Icons in the panel: drag the icons where you want them. The greyed ones are Plasma\'s own.'),
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          SizedBox(height: 8),
          for (final a in _areas) _area(a),
          _outRow(),
          const SizedBox(height: 8),
          Text(
            tr('Keys: Tab to a chip; Left and Right move it, Up and Down to the area above or below, Delete takes it out; Enter puts one from "Not in the bar" into the centre.'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    return Scaffold(
      body: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => widget.embedded ? widget.onLeave?.call() : Navigator.maybePop(context)},
        child: Focus(
          autofocus: true,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 12, 16, 4),
                child: Row(
                  children: [
                    if (!widget.embedded)
                      TextButton.icon(
                        onPressed: () => Navigator.maybePop(context),
                        icon: const Icon(Icons.arrow_back, size: 18),
                        label: Text(tr('Back')),
                      ),
                    if (widget.embedded)
                      Expanded(child: Padding(padding: const EdgeInsets.only(left: 8), child: Text(tr('Bar'), maxLines: 1, overflow: TextOverflow.ellipsis, style: pageTitleStyle(context))))
                    else
                      const Spacer(),
                    if (working) Padding(padding: EdgeInsets.only(right: 8), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
                    IconButton(tooltip: tr('Reload'), onPressed: load, icon: Icon(Icons.refresh)),
                    if (!widget.embedded) Text(tr('BAR'), style: TextStyle(letterSpacing: 1.2, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
                  ],
                ),
              ),
              if (stale)
                MaterialBanner(
                  key: const ValueKey('bar-changed'),
                  backgroundColor: scheme.surfaceContainerHigh,
                  leading: Icon(Icons.sync_problem, color: markColors(context).update),
                  content: Text(tr('The bar was changed meanwhile (by COSMIC\'s settings or another program): nothing was written. Reload to see it as it is now.')),
                  actions: [TextButton(onPressed: load, child: Text(tr('Reload')))],
                ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }
}
