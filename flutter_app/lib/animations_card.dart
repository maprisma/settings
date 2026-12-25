import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr;

import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart';
import 'package:maprisma_ui/settings.dart';

/// Hyprland's animations on the Appearance page (`animations.*`, written to hypr-manager.lua):
/// all on/off; windows and workspaces on/off, style and speed; popups and launchers (layers)
/// on/off; back to the config's own. Not shown where `animations.get` is unavailable (other
/// desktops, no hyprctl).
class AnimationsCard extends StatefulWidget {
  const AnimationsCard({super.key, required this.core});
  final CoreCall core;
  @override
  State<AnimationsCard> createState() => _AnimationsCardState();
}

class _AnimationsCardState extends State<AnimationsCard> with RoutePage {
  @override
  CoreCall get core => widget.core;
  @override
  String get getRoute => 'animations.get';

  /// `animations.get` said this desktop has none (not Hyprland): the card is not there.
  bool unavailable = false;

  @override
  Future<void> load() async {
    try {
      final r = await core(getRoute);
      if (mounted) {
        setState(() {
          data = r;
          error = null;
        });
      }
    } on ServiceError catch (e) {
      if (!mounted) return;
      if (e.code == 'unavailable') {
        setState(() => unavailable = true);
      } else if (data != null) {
        tellOn(this, failure(e));
      } else {
        setState(() => error = failure(e));
      }
    }
  }

  /// The percentage the style takes, when one does (and its default).
  static const percent = {'popin': 80, 'slidefade': 20, 'slidefadevert': 20};

  static String styleName(String s) => switch (s) {
    'slide' => tr('Slide'),
    'popin' => tr('Pop in'),
    'gnomed' => tr('GNOME-like'),
    'slidevert' => tr('Slide vertically'),
    'fade' => tr('Fade'),
    'slidefade' => tr('Slide and fade'),
    'slidefadevert' => tr('Slide and fade vertically'),
    '' => tr('Default'),
    _ => s,
  };

  static String speedName(double f) => '${f == f.roundToDouble() ? f.toStringAsFixed(0) : '$f'}×';

  Future<void> set(String key, Object? value) => act('animations.set', {'key': key, 'value': value});

  Future<void> _applyPreset(String preset) {
    if (preset == 'off') return set('enabled', false);
    final values = switch (preset) {
      'snappy' => <String, Object?>{
        'enabled': true,
        'windows.enabled': true,
        'workspaces.enabled': true,
        'layers.enabled': true,
        'windows.style': 'popin 85%',
        'windows.speed': 1.5,
        'workspaces.style': 'slide',
        'workspaces.speed': 1.5,
      },
      'balanced' => <String, Object?>{
        'enabled': true,
        'windows.enabled': true,
        'workspaces.enabled': true,
        'layers.enabled': true,
        'windows.style': 'popin 80%',
        'windows.speed': 1.0,
        'workspaces.style': 'slide',
        'workspaces.speed': 1.0,
      },
      'smooth' => <String, Object?>{
        'enabled': true,
        'windows.enabled': true,
        'workspaces.enabled': true,
        'layers.enabled': true,
        'windows.style': 'slide',
        'windows.speed': 0.75,
        'workspaces.style': 'slidefade 20%',
        'workspaces.speed': 0.75,
      },
      _ => null,
    };
    if (values == null) return Future.value();
    return act('animations.setMany', {'values': values});
  }

  List<Widget> _group(Map d, String group, {required bool on, required String title, required String what}) {
    final g = d[group] as Map;
    final enabled = g['enabled'] == true;
    final style = '${g['style'] ?? ''}';
    final name = style.split(' ').first;
    final pct = int.tryParse(RegExp(r'(\d+)%').firstMatch(style)?.group(1) ?? '');
    final styles = ((group == 'windows' ? d['windowStyles'] : d['workspaceStyles']) as List).cast<String>();
    final speeds = [for (final s in d['speeds'] as List) (s as num).toDouble()];
    final factor = (g['speed'] as num?)?.toDouble() ?? 1.0;
    final index = speeds.contains(factor) ? speeds.indexOf(factor) : speeds.indexOf(1.0);
    final live = on && enabled && !working && d['writable'] == true;
    return [
      SettingsToggle(
        key: ValueKey('anim-$group'),
        title: title,
        description: what,
        value: enabled,
        onChanged: on && !working && d['writable'] == true ? (v) => set('$group.enabled', v) : null,
      ),
      SettingsChoice<String>(
        key: ValueKey('anim-$group-style'),
        title: group == 'windows' ? tr('Window style') : tr('Workspace style'),
        value: name,
        choices: [
          for (final s in styles) (s, styleName(s)),
          if (!styles.contains(name)) (name, styleName(name)),
        ],
        onChanged: live ? (s) => set('$group.style', percent.containsKey(s) ? '$s ${pct ?? percent[s]}%' : s) : null,
      ),
      if (percent.containsKey(name))
        SettingsSlider(
          key: ValueKey('anim-$group-percent'),
          title: name == 'popin' ? tr('Pop-in size') : tr('Fade distance'),
          value: (pct ?? percent[name]!).toDouble(),
          min: 10,
          max: 100,
          divisions: 18,
          label: (v) => '${v.round()} %',
          onChangeEnd: live ? (v) => set('$group.style', '$name ${v.round()}%') : null,
        ),
      SettingsSlider(
        key: ValueKey('anim-$group-speed'),
        title: group == 'windows' ? tr('Window speed') : tr('Workspace speed'),
        description: tr('Faster to the right'),
        value: index.toDouble(),
        min: 0,
        max: (speeds.length - 1).toDouble(),
        divisions: speeds.length - 1,
        label: (v) => speedName(speeds[v.round()]),
        onChangeEnd: live ? (v) => set('$group.speed', speeds[v.round()]) : null,
      ),
    ];
  }

  double _previewSpeed = 1.0;

  @override
  Widget build(BuildContext context) {
    if (unavailable) {
      return SettingsSection(
        key: const ValueKey('anim-preview-card'),
        title: tr('Animation previews'),
        note: tr('Preview how window and workspace transitions look. Tap any card to replay.'),
        children: [
          _AnimationPreviewStrip(
            speed: _previewSpeed,
            onSpeedChanged: (v) => setState(() => _previewSpeed = v),
          ),
        ],
      );
    }
    final d = data;
    if (d == null) {
      // Nothing until the first answer: on COSMIC and KDE that answer is "unavailable", and a
      // loading card would flash up before it.
      if (error == null) return const SizedBox.shrink(key: ValueKey('anim-pending'));
      return SettingsSection(title: tr('Animations (Hyprland)'), children: [Padding(padding: const EdgeInsets.all(12), child: Column(children: loadingOrError(context)))]);
    }
    final writable = d['writable'] == true;
    final on = d['enabled'] == true;
    final stored = (d['stored'] as Map?) ?? const {};
    return SettingsSection(
      key: const ValueKey('anim-card'),
      title: tr('Animations (Hyprland)'),
      note: writable ? tr('Saved in ~/.config/hypr/hypr-manager.lua; Hyprland reloads its config.') : tr('The Hyprland config cannot be written'),
      children: [
        SettingsItem(
          title: tr('Preset'),
          trailing: Wrap(
            spacing: 4,
            children: [
              for (final (key, lbl) in [
                ('snappy', tr('Snappy')),
                ('balanced', tr('Balanced')),
                ('smooth', tr('Smooth')),
                ('off', tr('Off')),
              ])
                TextButton(
                  onPressed: writable && !working ? () => unawaited(_applyPreset(key)) : null,
                  child: Text(lbl),
                ),
            ],
          ),
        ),
        _AnimationPreviewStrip(
          speed: ((d['windows'] as Map?)?['speed'] as num?)?.toDouble() ?? 1.0,
          activeStyle: '${(d['windows'] as Map?)?['style'] ?? ''}'.split(' ').first,
          onSelectStyle: writable && !working
              ? (style) {
                  final winStyles = ((d['windowStyles'] as List?) ?? const []).cast<String>();
                  final wsStyles = ((d['workspaceStyles'] as List?) ?? const []).cast<String>();
                  if (winStyles.contains(style)) {
                    set('windows.style', percent.containsKey(style) ? '$style ${percent[style]}%' : style);
                  } else if (wsStyles.contains(style)) {
                    set('workspaces.style', percent.containsKey(style) ? '$style ${percent[style]}%' : style);
                  }
                }
              : null,
        ),
        SettingsToggle(
          key: const ValueKey('anim-enabled'),
          title: tr('Animations'),
          description: tr('All of Hyprland\'s animations'),
          value: on,
          onChanged: writable && !working ? (v) => set('enabled', v) : null,
        ),
        ..._group(d, 'windows', on: on, title: tr('Windows'), what: tr('Opening, closing and moving windows')),
        ..._group(d, 'workspaces', on: on, title: tr('Workspaces'), what: tr('Switching workspaces')),
        SettingsToggle(
          key: const ValueKey('anim-layers'),
          title: tr('Popups and launchers'),
          description: tr('Menus, launchers, notifications and the bar\'s panels'),
          value: (d['layers'] as Map)['enabled'] == true,
          onChanged: on && writable && !working ? (v) => set('layers.enabled', v) : null,
        ),
        SettingsItem(
          title: tr('Reset to the defaults'),
          description: tr('Takes these settings out again; the Hyprland config\'s own animations apply.'),
          trailing: OutlinedButton(
            key: const ValueKey('anim-reset'),
            onPressed: stored.isEmpty || working || !writable ? null : () => unawaited(act('animations.reset', const {})),
            child: Text(tr('Reset')),
          ),
        ),
      ],
    );
  }
}

class _AnimationPreviewStrip extends StatefulWidget {
  const _AnimationPreviewStrip({
    required this.speed,
    this.activeStyle,
    this.onSelectStyle,
    this.onSpeedChanged,
  });

  final double speed;
  final String? activeStyle;
  final ValueChanged<String>? onSelectStyle;
  final ValueChanged<double>? onSpeedChanged;

  @override
  State<_AnimationPreviewStrip> createState() => _AnimationPreviewStripState();
}

class _AnimationPreviewStripState extends State<_AnimationPreviewStrip> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curved;

  static const _styles = [
    ('popin', 'Pop in'),
    ('slide', 'Slide'),
    ('fade', 'Fade'),
    ('slidefade', 'Slide and fade'),
  ];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _durationFor(widget.speed), value: 1.0);
    _curved = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
  }

  @override
  void didUpdateWidget(_AnimationPreviewStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speed != widget.speed) {
      _controller.duration = _durationFor(widget.speed);
    }
  }

  Duration _durationFor(double speed) {
    final s = speed <= 0 ? 1.0 : speed;
    return Duration(milliseconds: (420 / s).round().clamp(160, 1200));
  }

  void _replay() {
    _controller
      ..reset()
      ..forward();
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                tr('Preview'),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const Spacer(),
              if (widget.onSpeedChanged != null) ...[
                for (final spd in [0.75, 1.0, 1.5])
                  ChoiceChip(
                    key: ValueKey('anim-preview-speed-$spd'),
                    label: Text('${spd == 1.0 ? '1' : spd}×'),
                    selected: (widget.speed - spd).abs() < 0.05,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      _controller.duration = _durationFor(spd);
                      widget.onSpeedChanged!(spd);
                      _replay();
                    },
                  ),
                const SizedBox(width: 8),
              ],
              TextButton.icon(
                key: const ValueKey('anim-preview-replay'),
                onPressed: _replay,
                icon: const Icon(Icons.replay, size: 16),
                label: Text(tr('Replay')),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 520 ? 4 : 2;
              const gap = 8.0;
              final tileWidth = (constraints.maxWidth - gap * (cols - 1)) / cols;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final (style, label) in _styles)
                    SizedBox(
                      width: tileWidth,
                      child: _AnimationPreviewTile(
                        key: ValueKey('anim-preview-$style'),
                        style: style,
                        label: tr(label),
                        selected: widget.activeStyle == style,
                        animation: _curved,
                        onTap: () {
                          _replay();
                          widget.onSelectStyle?.call(style);
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _AnimationPreviewTile extends StatelessWidget {
  const _AnimationPreviewTile({
    super.key,
    required this.style,
    required this.label,
    required this.selected,
    required this.animation,
    required this.onTap,
  });

  final String style;
  final String label;
  final bool selected;
  final Animation<double> animation;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer.withValues(alpha: 0.45) : scheme.surfaceContainerHighest.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant.withValues(alpha: 0.6),
              width: selected ? 1.5 : 1.0,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  height: 44,
                  width: double.infinity,
                  color: scheme.surface.withValues(alpha: 0.7),
                  alignment: Alignment.center,
                  child: AnimatedBuilder(
                    animation: animation,
                    builder: (context, child) {
                      final t = animation.value.clamp(0.0, 1.0);
                      final double opacity = switch (style) {
                        'fade' || 'slidefade' => t,
                        'popin' => (0.3 + 0.7 * t).clamp(0.0, 1.0),
                        _ => 1.0,
                      };
                      final double scale = switch (style) {
                        'popin' => 0.55 + 0.45 * t,
                        _ => 1.0,
                      };
                      final Offset offset = switch (style) {
                        'slide' => Offset((1.0 - t) * 28.0, 0),
                        'slidefade' => Offset((1.0 - t) * 18.0, (1.0 - t) * 6.0),
                        _ => Offset.zero,
                      };
                      return Opacity(
                        opacity: opacity,
                        child: Transform.translate(
                          offset: offset,
                          child: Transform.scale(scale: scale, child: child),
                        ),
                      );
                    },
                    child: Container(
                      width: 44,
                      height: 26,
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      padding: const EdgeInsets.all(4),
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: Container(
                          width: 14,
                          height: 3,
                          decoration: BoxDecoration(
                            color: scheme.onPrimary.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
