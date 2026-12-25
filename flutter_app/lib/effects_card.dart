import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr;
import 'package:maprisma_ui/settings.dart';

import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart';

/// Hyprland window layout and visual effects (`appearance.effects.*`) on the Appearance page.
/// Hides itself automatically on desktops other than Hyprland.
class EffectsCard extends StatefulWidget {
  const EffectsCard({super.key, required this.core});
  final CoreCall core;

  @override
  State<EffectsCard> createState() => _EffectsCardState();
}

class _EffectsCardState extends State<EffectsCard> with PageRefreshListener {
  List<String>? _groups;
  String? _loadError;
  bool _unavailable = false;
  final Set<String> _expanded = {};
  final Map<String, List<Map<String, dynamic>>> _items = {};
  final Map<String, int> _gen = {};
  final Set<String> _loading = {};
  final Set<String> _saving = {};
  final Map<String, double> _drafts = {};

  @override
  void onPageRefresh() {
    if (_groups == null) {
      unawaited(_loadGroups());
      return;
    }
    for (final group in _expanded) {
      unawaited(_loadGroup(group));
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadGroups());
  }

  Future<void> _loadGroups() async {
    try {
      final r = await widget.core('appearance.effects.get');
      if (!mounted) return;
      final list = (r['groups'] as List?)?.cast<String>() ?? const <String>[];
      setState(() {
        _groups = list;
        _loadError = null;
      });
      if (list.length == 1 && !_expanded.contains(list.first)) {
        _expanded.add(list.first);
        unawaited(_loadGroup(list.first));
      }
    } on ServiceError catch (e) {
      if (!mounted) return;
      if (e.code == 'unavailable') {
        setState(() {
          _unavailable = true;
          _loadError = null;
        });
      } else {
        setState(() => _loadError = failure(e));
      }
    }
  }

  Future<void> _loadGroup(String group) async {
    final ticket = (_gen[group] ?? 0) + 1;
    _gen[group] = ticket;
    setState(() => _loading.add(group));
    try {
      final r = await widget.core('appearance.effects.get', {'group': group});
      if (!mounted || _gen[group] != ticket) return;
      final items = ((r['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      setState(() {
        _items[group] = items;
        _loading.remove(group);
        for (final item in items) {
          _drafts.remove(item['key']);
        }
      });
    } on ServiceError catch (e) {
      if (!mounted || _gen[group] != ticket) return;
      setState(() => _loading.remove(group));
      tellOn(this, failure(e));
    }
  }

  Future<void> _save(String group, String key, Object? value) async {
    if (_saving.contains(group)) return;
    setState(() => _saving.add(group));
    try {
      if (value == null) {
        await widget.core('appearance.effects.reset', {'key': key});
      } else {
        await widget.core('appearance.effects.set', {'key': key, 'value': value});
      }
    } on ServiceError catch (e) {
      tellOn(this, failure(e));
    } finally {
      if (mounted) {
        setState(() => _saving.remove(group));
        await _loadGroup(group);
      }
    }
  }

  static String _layoutLabel(String mode) => switch (mode) {
        'dwindle' => '${tr('Split recursively')} ($mode)',
        'master' => '${tr('One main window')} ($mode)',
        'scrolling' => '${tr('Scrollable columns')} ($mode)',
        _ => mode,
      };

  Widget _buildRow(String group, Map<String, dynamic> item) {
    final key = item['key'] as String;
    final title = tr(item['title'] as String);
    final kind = item['kind'] as String;
    final saved = item['saved'] == true;
    final busy = _saving.contains(group);
    final resetBtn = saved
        ? IconButton(
            key: ValueKey('effect-reset-$key'),
            tooltip: tr('Reset'),
            icon: const Icon(Icons.undo, size: 18),
            onPressed: busy ? null : () => _save(group, key, null),
          )
        : null;

    if (kind == 'toggle') {
      final active = item['value'] == true;
      return SettingsItem(
        key: ValueKey('effect-$key'),
        title: title,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Switch(
              value: active,
              onChanged: busy ? null : (v) => _save(group, key, v),
            ),
            if (resetBtn != null) resetBtn,
          ],
        ),
      );
    }

    if (kind == 'layout') {
      final current = item['value'] as String;
      const modes = ['dwindle', 'master', 'scrolling'];
      return SettingsItem(
        key: ValueKey('effect-$key'),
        title: title,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButton<String>(
              value: modes.contains(current) ? current : modes.first,
              underline: const SizedBox.shrink(),
              items: [
                for (final m in modes)
                  DropdownMenuItem(value: m, child: Text(_layoutLabel(m))),
              ],
              onChanged: busy ? null : (v) => v == null || v == current ? null : _save(group, key, v),
            ),
            if (resetBtn != null) resetBtn,
          ],
        ),
      );
    }

    final isPercent = kind == 'percent';
    final isLevel = kind == 'level';
    final scale = isPercent ? 100.0 : 1.0;
    final min = ((item['low'] as num).toDouble() * scale).round();
    final max = ((item['high'] as num).toDouble() * scale).round();
    final serverVal = ((item['value'] as num).toDouble() * scale).round().clamp(min, max);
    final current = (_drafts[key]?.round() ?? serverVal).clamp(min, max);
    final unit = isPercent ? '%' : (isLevel ? '' : ' px');

    return SettingsItem(
      key: ValueKey('effect-$key'),
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 150,
            child: Slider(
              min: min.toDouble(),
              max: max.toDouble(),
              divisions: max > min ? max - min : 1,
              value: current.toDouble(),
              label: '$current$unit',
              onChanged: busy ? null : (v) => setState(() => _drafts[key] = v),
              onChangeEnd: busy
                  ? null
                  : (v) {
                      final nextInt = v.round();
                      if (nextInt == serverVal) {
                        setState(() => _drafts.remove(key));
                        return;
                      }
                      _save(group, key, isPercent ? nextInt / 100.0 : nextInt);
                    },
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              '$current$unit',
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          if (resetBtn != null) resetBtn,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_unavailable) return const SizedBox.shrink();
    if (_groups == null) {
      if (_loadError == null) return const SizedBox.shrink();
      return SettingsSection(
        title: tr('Window layout and effects'),
        note: _loadError,
        children: [
          SettingsItem(
            title: tr('Unavailable'),
            trailing: TextButton(
              onPressed: () {
                setState(() => _loadError = null);
                unawaited(_loadGroups());
              },
              child: Text(tr('Reload')),
            ),
          ),
        ],
      );
    }
    if (_groups!.isEmpty) return const SizedBox.shrink();
    return SettingsSection(
      title: tr('Window layout and effects'),
      note: tr('Reset removes your override and uses the desktop setting again.'),
      children: [
        for (final group in _groups!)
          ExpansionTile(
            key: ValueKey('effects-group-$group'),
            initiallyExpanded: _groups!.length == 1,
            title: Text(tr(group)),
            shape: const Border(),
            collapsedShape: const Border(),
            onExpansionChanged: (expanded) {
              if (expanded) {
                _expanded.add(group);
                unawaited(_loadGroup(group));
              } else {
                _expanded.remove(group);
              }
            },
            children: [
              if (_loading.contains(group) && !_items.containsKey(group))
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                )
              else if ((_items[group] ?? const []).isEmpty)
                SettingsItem(title: tr('Unavailable'))
              else
                for (final item in _items[group]!) _buildRow(group, item),
            ],
          ),
      ],
    );
  }
}
