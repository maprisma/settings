import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;

import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart';
import 'package:maprisma_ui/settings.dart';

/// Displays, as COSMIC Settings' page without the arrangement canvas: per display on/off,
/// resolution, refresh rate, scale, orientation, variable refresh rate, position and
/// mirroring. Hyprland: `displays.*`; every change asks "Keep these display settings?" and goes
/// back by itself after [keepSeconds] (a mode the screen can't show leaves it black).
class DisplaysPage extends StatelessWidget {
  const DisplaysPage({super.key, required this.core, this.keepSeconds = 15});
  final CoreCall core;
  final int keepSeconds;
  @override
  Widget build(BuildContext context) => DesktopSettingsPage(
    core: core,
    page: 'displays',
    title: tr('Displays'),
    what: tr('the displays'),
    own: (_) => _Displays(core: core, keepSeconds: keepSeconds),
    ownWithNative: (_, nativeCard) => _Displays(core: core, keepSeconds: keepSeconds, nativeCard: nativeCard),
  );
}

class _Displays extends StatefulWidget {
  const _Displays({required this.core, required this.keepSeconds, this.nativeCard});
  final CoreCall core;
  final int keepSeconds;
  final Widget? nativeCard;
  @override
  State<_Displays> createState() => _DisplaysState();
}

class _DisplaysState extends State<_Displays> with RoutePage {
  @override
  CoreCall get core => widget.core;
  @override
  String get getRoute => 'displays.get';

  static String orientation(int t) => switch (t) {
    1 => tr('Rotate 90°'),
    2 => tr('Rotate 180°'),
    3 => tr('Rotate 270°'),
    _ => tr('Standard'),
  };

  static String position(String p) => switch (p) {
    'auto' => tr('Automatic'),
    'auto-right' => tr('Right of the others'),
    'auto-left' => tr('Left of the others'),
    'auto-up' => tr('Above the others'),
    'auto-down' => tr('Below the others'),
    'auto-center-right' => tr('Right, centred'),
    'auto-center-left' => tr('Left, centred'),
    _ => p,
  };

  static String scale(num s) => '${(s * 100).round()} %';

  /// Changes [output] and asks at once whether to keep it. The core goes back by itself when it
  /// isn't kept in time, also when this page is gone meanwhile; Revert goes back now.
  Future<void> change(String output, Map<String, dynamic> values) async {
    final ok = await act('displays.set', {'output': output, ...values}, reload: false);
    if (!ok || !mounted) return;
    // The dialog ends a second before the core goes back, so a Keep in time is never too late.
    final keep = await showDialog<bool>(context: context, barrierDismissible: false, builder: (_) => _KeepDialog(seconds: widget.keepSeconds - 1));
    if (!mounted) return; // the core goes back by itself
    if (keep == true) {
      try {
        final r = await core('displays.keep');
        if (r['kept'] != true) tellOn(this, tr('Too late: the previous display settings are back'));
      } on ServiceError catch (e) {
        tellOn(this, failure(e));
      }
      if (mounted) await load();
    } else if (keep == false) {
      await act('displays.undo', const {});
    } else {
      // the time ran out: the core is going back by itself
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (mounted) await load();
    }
  }

  Widget _monitor(Map m, List<Map> all, Map d) {
    final name = '${m['name']}';
    final modes = (m['modes'] as List).cast<String>();
    final res = '${m['mode']}'.split('@').first;
    final resolutions = <String>{for (final x in modes) x.split('@').first}.toList();
    if (!resolutions.contains(res)) resolutions.insert(0, res);
    final rates = [for (final x in modes) if (x.startsWith('$res@')) x];
    if (!rates.contains(m['mode'])) rates.insert(0, '${m['mode']}');
    final vrr = (m['stored'] as Map)['vrr'] as int? ?? (m['vrr'] == true ? 1 : 0);
    final others = [for (final o in all) if (o['name'] != name) '${o['name']}'];
    final scales = [for (final s in (d['scales'] as List)) (s as num).toDouble()];
    final s = (m['scale'] as num).toDouble();
    if (!scales.contains(s)) scales.insert(0, s);
    final positions = (d['positions'] as List).cast<String>();
    final storedPos = (m['stored'] as Map)['position'] as String?;
    final pos = storedPos ?? '${m['position']}';
    return SettingsSection(
      key: ValueKey('display-$name'),
      title: '${m['description'] ?? name} ($name)',
      children: [
        if (all.length > 1)
          SettingsToggle(
            key: ValueKey('display-on-$name'),
            title: tr('Enable display'),
            value: m['enabled'] == true,
            onChanged: working ? null : (v) => change(name, {'disabled': !v}),
          ),
        if (m['enabled'] == true) ...[
          SettingsChoice<String>(
            key: ValueKey('display-resolution-$name'),
            title: tr('Resolution'),
            value: res,
            choices: [for (final r in resolutions) (r, r.replaceAll('x', ' × '))],
            onChanged: working ? null : (r) {
              // the highest refresh rate of that resolution
              final best = ([for (final x in modes) if (x.startsWith('$r@')) x]..sort((a, b) => double.parse(b.split('@')[1]).compareTo(double.parse(a.split('@')[1])))).firstOrNull;
              if (best != null) change(name, {'mode': best});
            },
          ),
          SettingsChoice<String>(
            key: ValueKey('display-rate-$name'),
            title: tr('Refresh rate'),
            value: '${m['mode']}',
            choices: [for (final x in rates) (x, '${double.parse(x.split('@')[1]).toStringAsFixed(2)} Hz')],
            onChanged: working ? null : (x) => change(name, {'mode': x}),
          ),
          SettingsChoice<int>(
            key: ValueKey('display-vrr-$name'),
            title: tr('Variable refresh rate'),
            value: vrr,
            choices: [(0, tr('Disabled')), (1, tr('Always')), (2, tr('Automatic'))],
            onChanged: working ? null : (v) => change(name, {'vrr': v}),
          ),
          SettingsChoice<double>(
            key: ValueKey('display-scale-$name'),
            title: tr('Scale'),
            value: s,
            choices: [for (final x in scales) (x, scale(x))],
            onChanged: working ? null : (x) => change(name, {'scale': x}),
          ),
          SettingsChoice<int>(
            key: ValueKey('display-orientation-$name'),
            title: tr('Orientation'),
            value: m['transform'] as int? ?? 0,
            choices: [for (final t in [0, 1, 2, 3]) (t, orientation(t))],
            onChanged: working ? null : (t) => change(name, {'transform': t}),
          ),
          if (all.length > 1) ...[
            SettingsChoice<String>(
              key: ValueKey('display-position-$name'),
              title: tr('Position'),
              value: positions.contains(pos) ? pos : '${m['position']}',
              choices: [
                if (!positions.contains(pos)) ('${m['position']}', trf('At {0}', ['${m['position']}'.replaceAll('x', ', ')])),
                for (final p in positions) (p, position(p)),
              ],
              onChanged: working ? null : (p) => change(name, {'position': p}),
            ),
            if (d['backend'] != 'kde')
              SettingsChoice<String>(
                key: ValueKey('display-mirror-$name'),
                title: tr('Mirroring'),
                value: m['mirror'] as String? ?? '',
                choices: [('', tr('Don\'t mirror')), for (final o in others) (o, trf('Mirror {0}', [o]))],
                onChanged: working ? null : (o) => change(name, {'mirror': o.isEmpty ? null : o}),
              ),
          ],
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (d == null) {
      if (error != null && widget.nativeCard != null) {
        return SettingsPage(title: tr('Displays'), children: [widget.nativeCard!]);
      }
      return SettingsPage(title: tr('Displays'), actions: reloadActions(), children: loadingOrError(context));
    }
    final all = (d['monitors'] as List).cast<Map>();
    final isKde = d['backend'] == 'kde';
    return SettingsPage(
      title: tr('Displays'),
      actions: reloadActions(),
      children: [
        if (all.isNotEmpty)
          _DisplayArrangementCanvas(
            monitors: all,
            enabled: !working,
            onArrange: (output, pos) => change(output, {'position': pos}),
          ),
        for (final m in all) _monitor(m, all, d),
        if (widget.nativeCard != null) widget.nativeCard!,
        Text(
          isKde
              ? tr('Applied live via kscreen-doctor; KDE System Settings also shows these changes.')
              : tr('Saved in ~/.config/hypr/hypr-manager.lua, which Hyprland loads after your own config.'),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// "Keep these display settings?" with a countdown; true keeps them.
class _KeepDialog extends StatefulWidget {
  const _KeepDialog({required this.seconds});
  final int seconds;
  @override
  State<_KeepDialog> createState() => _KeepDialogState();
}

class _KeepDialogState extends State<_KeepDialog> {
  late int left = widget.seconds;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      if (--left <= 0) {
        t.cancel();
        Navigator.pop(context);
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('Keep these display settings?')),
    content: Text(trf('Going back to the previous settings in {0} s.', [left])),
    actions: [
      TextButton(key: const ValueKey('display-revert'), onPressed: () => Navigator.pop(context, false), child: Text(tr('Revert'))),
      FilledButton(key: const ValueKey('display-keep'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Keep changes'))),
    ],
  );
}

class _DisplayArrangementCanvas extends StatefulWidget {
  const _DisplayArrangementCanvas({
    required this.monitors,
    required this.enabled,
    required this.onArrange,
  });

  final List<Map> monitors;
  final bool enabled;
  final void Function(String output, String position) onArrange;

  @override
  State<_DisplayArrangementCanvas> createState() => _DisplayArrangementCanvasState();
}

class _DisplayArrangementCanvasState extends State<_DisplayArrangementCanvas> {
  String? _dragName;
  String? _selected;
  Offset _delta = Offset.zero;
  Map<String, Rect> _baseRects = const {};
  Map<String, Rect> _rects = const {};

  static Rect _logicalRect(Map m) {
    final modeParts = '${m['mode'] ?? '1920x1080'}'.split('@').first.split('x');
    final mw = double.tryParse(modeParts.isNotEmpty ? modeParts[0] : '') ?? 1920;
    final mh = double.tryParse(modeParts.length > 1 ? modeParts[1] : '') ?? 1080;
    final w = (m['width'] as num?)?.toDouble() ?? mw;
    final h = (m['height'] as num?)?.toDouble() ?? mh;
    var scale = (m['scale'] as num?)?.toDouble() ?? 1.0;
    if (scale <= 0) scale = 1.0;
    var lw = w / scale;
    var lh = h / scale;
    final trVal = (m['transform'] as num?)?.toInt() ?? 0;
    if (trVal == 1 || trVal == 3) {
      final tmp = lw;
      lw = lh;
      lh = tmp;
    }
    var x = (m['x'] as num?)?.toDouble();
    var y = (m['y'] as num?)?.toDouble();
    if (x == null || y == null) {
      final posMatch = RegExp(r'^(-?\d+)x(-?\d+)$').firstMatch('${m['position'] ?? ''}');
      if (posMatch != null) {
        x ??= double.tryParse(posMatch.group(1)!);
        y ??= double.tryParse(posMatch.group(2)!);
      }
    }
    return Rect.fromLTWH(x ?? 0.0, y ?? 0.0, math.max(320.0, lw), math.max(200.0, lh));
  }

  void _computeRects(Size size) {
    if (size.width <= 20 || size.height <= 20) {
      _baseRects = const {};
      _rects = const {};
      return;
    }
    final logical = <String, Rect>{};
    for (final m in widget.monitors) {
      final name = '${m['name'] ?? ''}';
      if (name.isNotEmpty) logical[name] = _logicalRect(m);
    }
    if (logical.isEmpty) {
      _baseRects = const {};
      _rects = const {};
      return;
    }
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final r in logical.values) {
      minX = math.min(minX, r.left);
      minY = math.min(minY, r.top);
      maxX = math.max(maxX, r.right);
      maxY = math.max(maxY, r.bottom);
    }
    final spanW = math.max(maxX - minX, 1.0);
    final spanH = math.max(maxY - minY, 1.0);
    const pad = 20.0;
    final scaleF = math.min((size.width - 2 * pad) / spanW, (size.height - 2 * pad) / spanH);
    final ox = (size.width - spanW * scaleF) / 2.0 - minX * scaleF;
    final oy = (size.height - spanH * scaleF) / 2.0 - minY * scaleF;
    final base = <String, Rect>{};
    final rendered = <String, Rect>{};
    for (final entry in logical.entries) {
      final r = entry.value;
      final bx = ox + r.left * scaleF;
      final by = oy + r.top * scaleF;
      final sw = math.max(36.0, r.width * scaleF);
      final sh = math.max(24.0, r.height * scaleF);
      base[entry.key] = Rect.fromLTWH(bx, by, sw, sh);
      rendered[entry.key] = _dragName == entry.key
          ? Rect.fromLTWH(bx + _delta.dx, by + _delta.dy, sw, sh)
          : base[entry.key]!;
    }
    _baseRects = base;
    _rects = rendered;
  }

  String? _proposedPos(String name, Offset d) {
    if (d.distance < 12 || _baseRects.length < 2) return null;
    final baseRect = _baseRects[name];
    if (baseRect == null) return null;
    final center = baseRect.center + d;
    final others = [for (final e in _baseRects.entries) if (e.key != name) e.value.center];
    if (others.isEmpty) return null;
    final avg = others.reduce((a, b) => a + b) / others.length.toDouble();
    final v = center - avg;
    return v.dx.abs() >= v.dy.abs()
        ? (v.dx >= 0 ? 'auto-right' : 'auto-left')
        : (v.dy >= 0 ? 'auto-down' : 'auto-up');
  }

  static String _posBadge(String pos) => switch (pos) {
    'auto-left' => '← ${tr('Left')}',
    'auto-right' => '→ ${tr('Right')}',
    'auto-up' => '↑ ${tr('Above')}',
    'auto-down' => '↓ ${tr('Below')}',
    _ => pos,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _selected ?? (widget.monitors.isNotEmpty ? '${widget.monitors.first['name'] ?? ''}' : '');

    return SettingsSection(
      key: const ValueKey('display-arrangement-canvas'),
      title: tr('Display arrangement'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: SizedBox(
            height: 176,
            width: double.infinity,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = Size(constraints.maxWidth, constraints.maxHeight);
                _computeRects(size);
                final dragPos = _dragName != null ? _proposedPos(_dragName!, _delta) : null;
                return GestureDetector(
                  onPanStart: !widget.enabled
                      ? null
                      : (details) {
                          for (final entry in _baseRects.entries) {
                            if (entry.value.contains(details.localPosition)) {
                              setState(() {
                                _dragName = entry.key;
                                _selected = entry.key;
                                _delta = Offset.zero;
                              });
                              return;
                            }
                          }
                        },
                  onPanUpdate: (details) {
                    if (_dragName != null) setState(() => _delta += details.delta);
                  },
                  onPanEnd: (_) {
                    final name = _dragName;
                    final d = _delta;
                    setState(() {
                      _dragName = null;
                      _delta = Offset.zero;
                    });
                    if (name == null) return;
                    final pos = _proposedPos(name, d);
                    if (pos == null) return;
                    widget.onArrange(name, pos);
                  },
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: CustomPaint(
                      size: size,
                      painter: _DisplayCanvasPainter(
                        monitors: widget.monitors,
                        rects: _rects,
                        selected: selected,
                        dragName: _dragName,
                        dragBadge: dragPos != null ? _posBadge(dragPos) : null,
                        primary: scheme.primary,
                        onPrimary: scheme.onPrimary,
                        surface: scheme.surfaceContainerHighest,
                        onSurface: scheme.onSurface,
                        outline: scheme.outlineVariant,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (widget.monitors.length >= 2)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                for (final (pos, lbl) in [
                  ('auto-left', tr('Left')),
                  ('auto-right', tr('Right')),
                  ('auto-up', tr('Above')),
                  ('auto-down', tr('Below')),
                ])
                  TextButton(
                    onPressed: widget.enabled && selected.isNotEmpty ? () => widget.onArrange(selected, pos) : null,
                    child: Text(lbl),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Text(
            tr('Drag a display to place it Left, Right, Above, or Below the others.'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

class _DisplayCanvasPainter extends CustomPainter {
  _DisplayCanvasPainter({
    required this.monitors,
    required this.rects,
    required this.selected,
    required this.primary,
    required this.onPrimary,
    required this.surface,
    required this.onSurface,
    required this.outline,
    this.dragName,
    this.dragBadge,
  });

  final List<Map> monitors;
  final Map<String, Rect> rects;
  final String selected;
  final String? dragName;
  final String? dragBadge;
  final Color primary;
  final Color onPrimary;
  final Color surface;
  final Color onSurface;
  final Color outline;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = surface.withValues(alpha: 0.45));
    for (final m in monitors) {
      final name = '${m['name'] ?? ''}';
      final rect = rects[name];
      if (rect == null) continue;
      final enabled = m['enabled'] == true;
      final isSelected = selected == name;
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(6));
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = !enabled
              ? surface
              : (isSelected ? primary.withValues(alpha: 0.28) : primary.withValues(alpha: 0.14)),
      );
      canvas.drawRRect(
        rrect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isSelected ? 2.0 : 1.2
          ..color = isSelected ? primary : outline,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: name,
          style: TextStyle(
            color: enabled ? onSurface : onSurface.withValues(alpha: 0.5),
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: math.max(0.0, rect.width - 8));
      tp.paint(
        canvas,
        Offset(rect.left + (rect.width - tp.width) / 2, rect.top + (rect.height - tp.height) / 2),
      );
    }
    if (dragName != null && dragBadge != null && rects[dragName!] != null) {
      final rect = rects[dragName!]!;
      final bp = TextPainter(
        text: TextSpan(
          text: dragBadge,
          style: TextStyle(color: onPrimary, fontSize: 11, fontWeight: FontWeight.w600),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final bw = bp.width + 14;
      final bh = 20.0;
      final bx = (rect.center.dx - bw / 2).clamp(6.0, math.max(6.0, size.width - bw - 6.0)).toDouble();
      final by = (rect.top > bh + 10 ? rect.top - bh - 6 : rect.bottom + 6).clamp(6.0, math.max(6.0, size.height - bh - 6.0)).toDouble();
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(bx, by, bw, bh), const Radius.circular(6)),
        Paint()..color = primary.withValues(alpha: 0.94),
      );
      bp.paint(canvas, Offset(bx + 7, by + (bh - bp.height) / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _DisplayCanvasPainter old) =>
      old.rects != rects ||
      old.selected != selected ||
      old.monitors != monitors ||
      old.dragName != dragName ||
      old.dragBadge != dragBadge;
}
