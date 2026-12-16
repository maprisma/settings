import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;
import 'package:maprisma_ui/settings.dart';

import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart';

/// Active window border thickness on the Appearance page (`appearance.border.*`):
/// KDE Plasma (`maprisma-tiling`), COSMIC (`active_hint`), and Hyprland (`general:border_size`).
/// Hides itself when unavailable.
class WindowBorderCard extends StatefulWidget {
  const WindowBorderCard({super.key, required this.core});
  final CoreCall core;

  @override
  State<WindowBorderCard> createState() => _WindowBorderCardState();
}

class _WindowBorderCardState extends State<WindowBorderCard> with RoutePage {
  @override
  CoreCall get core => widget.core;
  @override
  String get getRoute => 'appearance.border.get';

  bool unavailable = false;
  int? _draft;

  @override
  Future<void> load() async {
    try {
      final r = await core(getRoute);
      if (mounted) {
        setState(() {
          data = r;
          error = null;
          _draft = null;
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

  @override
  Widget build(BuildContext context) {
    if (unavailable) return const SizedBox.shrink();
    final d = data;
    if (d == null) {
      return error == null
          ? const SizedBox.shrink()
          : SettingsSection(title: tr('Active window border'), note: error, children: const []);
    }
    final min = (d['min'] as num?)?.toInt() ?? 0;
    final max = (d['max'] as num?)?.toInt() ?? 16;
    final current = _draft ?? ((d['width'] as num?)?.toInt() ?? 3).clamp(min, max);
    final overridden = d['overridden'] == true;
    final writable = !working && d['writable'] == true;
    final label = current == 0 ? tr('Off') : trf('{0} px', ['$current']);

    return SettingsSection(
      title: tr('Active window border'),
      children: [
        SettingsItem(
          leading: const Icon(Icons.border_outer_outlined),
          title: tr('Border thickness'),
          description: tr('Thickness of the frame around the focused window (0 hides it).'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 170,
                child: Slider(
                  key: const ValueKey('window-border-slider'),
                  min: min.toDouble(),
                  max: max.toDouble(),
                  divisions: max - min,
                  value: current.toDouble(),
                  label: label,
                  onChanged: writable ? (v) => setState(() => _draft = v.round()) : null,
                  onChangeEnd: writable
                      ? (v) async {
                          final next = v.round();
                          setState(() => _draft = next);
                          await act('appearance.border.set', {'width': next});
                          if (mounted) setState(() => _draft = null);
                        }
                      : null,
                ),
              ),
              SizedBox(
                width: 52,
                child: Text(
                  label,
                  key: const ValueKey('window-border-value'),
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              if (overridden) ...[
                const SizedBox(width: 8),
                TextButton(
                  key: const ValueKey('window-border-reset'),
                  onPressed: writable ? () => act('appearance.border.reset', const {}) : null,
                  child: Text(tr('Reset')),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
