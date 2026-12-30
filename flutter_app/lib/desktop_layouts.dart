import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'windows_preset_store.dart';

/// Settings owns desktop assignments. The standalone Presets app owns the
/// shared card file and may rewrite it, so keep assignments alongside it.
class DesktopLayouts extends ChangeNotifier {
  DesktopLayouts(this.store);
  final WindowsPresetStore store;
  static const channel = MethodChannel('maprisma/settings/desktop');
  static const all = '*';
  String desktop = '';
  Map<String, int> _bindings = {};
  Timer? _timer;
  bool _checking = false, _applying = false, _disposed = false;
  bool get hasOverrides => _bindings.keys.any((key) => key != all);
  bool get hasAssignments => _bindings.isNotEmpty;
  int? get active => _bindings[desktop] ?? _bindings[all];
  int? get shared => _bindings[all];
  File get _file => File('${store.file.path}.desktops');

  Future<void> start() async {
    try {
      if (_file.existsSync() &&
          _file.lengthSync() <= WindowsPresetStore.limit) {
        final data = jsonDecode(_file.readAsStringSync()) as Map;
        _bindings = Map<String, int>.from(data);
      }
    } on Object {
      // A damaged assignment file must not prevent access to the cards.
      _bindings = {};
    }
    await checkDesktop();
    _watch();
  }

  void _watch() {
    _timer?.cancel();
    if (!_disposed && hasAssignments) {
      _timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => checkDesktop(),
      );
    }
  }

  Future<void> checkDesktop() async {
    if (_checking || _applying || _disposed) return;
    _checking = true;
    try {
      final id = await channel.invokeMethod<String>('presetDesktop');
      if (_disposed || _applying || id == null || id.isEmpty || desktop == id) {
        return;
      }
      desktop = id;
      notifyListeners();
      final selected = active;
      if (selected == null) return;
      // Let Explorer finish uncloaking the destination windows. The native
      // method rejects a stale desktop ID after another rapid switch.
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (_disposed || _applying || active != selected) return;
      final config = store.read();
      if (config == null) return;
      final card = (config['presets'] as List)
          .whereType<Map>()
          .where((c) => c['id'] == selected)
          .firstOrNull;
      if (card != null && card['mode'] != 'app-preset') {
        await _arrange(card, config, id);
      }
    } on Object {
      // Explorer or a target monitor may be unavailable during a switch.
    } finally {
      _checking = false;
    }
  }

  static (int, String) layoutFor(Map card, Map config) {
    final rawCap = card['cap'] ?? config['default_cap'];
    final cap = rawCap is int && WindowsPresetStore.layouts.containsKey(rawCap)
        ? rawCap
        : 2;
    final defaults = config['default_layouts'];
    final candidate =
        card['layout'] ?? (defaults is Map ? defaults['$cap'] : null);
    final choices = WindowsPresetStore.layouts[cap]!;
    return (
      cap,
      candidate is String && choices.contains(candidate)
          ? candidate
          : choices.first,
    );
  }

  Future<int> _arrange(Map card, Map config, String scope) async {
    final (cap, layout) = layoutFor(card, config);
    final split = (card['split'] ?? config['default_split'] ?? 0.5) as num;
    final count = await channel.invokeMethod<int>('presetLayout', [
      layout,
      cap,
      split.toDouble(),
      config['gap_px'] ?? 8,
      card['target_monitor'] ?? '',
      scope,
    ]);
    if (count == null || count < 0) throw StateError('layout');
    return count;
  }

  Future<int> apply(Map card, Map config, {required bool everywhere}) async {
    if (_applying || card['mode'] == 'app-preset') throw StateError('preset');
    if (jsonEncode(store.read()) != jsonEncode(config)) {
      throw StateError('Preset changed');
    }
    _applying = true;
    try {
      final id = await channel.invokeMethod<String>('presetDesktop');
      // A shared layout enumerates all desktops and needs no current GUID.
      if (_disposed || (!everywhere && (id == null || id.isEmpty))) {
        throw StateError('desktop');
      }
      desktop = id ?? '';
      final scope = everywhere ? all : desktop;
      final next = <String, int>{
        if (!everywhere) ..._bindings,
        scope: card['id'] as int,
      };
      final temp = File(
        '${_file.path}.${Random.secure().nextInt(1 << 32)}.tmp',
      );
      temp.createSync(exclusive: true);
      try {
        temp.writeAsStringSync(jsonEncode(next), flush: true);
        final count = await _arrange(card, config, scope);
        temp.renameSync(_file.path);
        _bindings = next;
        _watch();
        if (!_disposed) notifyListeners();
        return count;
      } finally {
        if (temp.existsSync()) temp.deleteSync();
      }
    } finally {
      _applying = false;
    }
  }

  void clear() {
    if (_applying) return;
    if (_file.existsSync()) _file.deleteSync();
    _bindings = {};
    _watch();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
