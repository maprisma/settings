import 'catalog_model.dart' show DesktopId;
import 'context.dart';
import 'hypr_config.dart';
import 'translations.dart';

/// Allowlisted Hyprland window layout and visual effects overrides (`appearance.effects.*`),
/// shared by the Appearance editor and the `hypr-manager.lua` writer.
final class EffectSpec {
  const EffectSpec(this.group, this.title, this.kind, this.low, this.high);
  final String group;
  final String title;
  final String kind; // 'toggle' | 'layout' | 'pixels' | 'percent'
  final double low;
  final double high;

  bool accepts(Object? value) {
    if (kind == 'toggle') return value is bool;
    if (kind == 'layout') return value is String && EffectsService.layouts.contains(value);
    if (value is bool) return false;
    if (kind == 'pixels') {
      return value is int && value >= low && value <= high;
    }
    if (kind == 'percent') {
      return value is num && value.isFinite && value >= low && value <= high;
    }
    return false;
  }
}

final class EffectsService {
  EffectsService(this.ctx) : hypr = HyprConfig(ctx);
  final Ctx ctx;
  final HyprConfig hypr;

  static const List<String> layouts = ['dwindle', 'master', 'scrolling'];

  static const Map<String, EffectSpec> options = {
    'general:gaps_in': EffectSpec('Window spacing', 'Space between windows (px)', 'pixels', 0, 60),
    'general:gaps_out': EffectSpec('Window spacing', 'Space at screen edges (px)', 'pixels', 0, 100),
    'decoration:rounding': EffectSpec('Window spacing', 'Corner radius (px)', 'pixels', 0, 40),
    'general:resize_on_border': EffectSpec('Window spacing', 'Drag borders to resize', 'toggle', 0, 0),
    'general:snap:enabled': EffectSpec('Window snapping', 'Snap floating windows to nearby edges', 'toggle', 0, 0),
    'general:snap:window_gap': EffectSpec('Window snapping', 'Snap distance to other windows (px)', 'pixels', 0, 80),
    'general:snap:monitor_gap': EffectSpec('Window snapping', 'Snap distance to screen edges (px)', 'pixels', 0, 80),
    'general:snap:respect_gaps': EffectSpec('Window snapping', 'Keep gaps when snapping', 'toggle', 0, 0),
    'general:layout': EffectSpec('Tiling layout', 'Arrange new windows', 'layout', 0, 0),
    'dwindle:preserve_split': EffectSpec('Tiling layout', 'Dwindle · Keep split direction', 'toggle', 0, 0),
    'dwindle:smart_split': EffectSpec('Tiling layout', 'Dwindle · Split toward the pointer', 'toggle', 0, 0),
    'master:mfact': EffectSpec('Tiling layout', 'Master · Main window share (%)', 'percent', 0.1, 0.9),
    'scrolling:column_width': EffectSpec('Tiling layout', 'Scrolling · Column width (%)', 'percent', 0.1, 1.0),
    'decoration:active_opacity': EffectSpec('Focus and opacity', 'Active window opacity (%)', 'percent', 0.3, 1.0),
    'decoration:inactive_opacity': EffectSpec('Focus and opacity', 'Other windows’ opacity (%)', 'percent', 0.3, 1.0),
    'decoration:dim_inactive': EffectSpec('Focus and opacity', 'Darken inactive windows', 'toggle', 0, 0),
    'decoration:dim_strength': EffectSpec('Focus and opacity', 'Dimming strength (%)', 'percent', 0.0, 0.9),
    'decoration:blur:enabled': EffectSpec('Background blur', 'Blur behind transparent windows', 'toggle', 0, 0),
    'decoration:blur:size': EffectSpec('Background blur', 'Blur radius (px)', 'pixels', 1, 32),
    'decoration:blur:passes': EffectSpec('Background blur', 'Blur passes (more uses more GPU)', 'pixels', 1, 5),
    'decoration:blur:popups': EffectSpec('Background blur', 'Blur behind pop-ups', 'toggle', 0, 0),
    'decoration:shadow:enabled': EffectSpec('Shadows and glow', 'Draw shadows under windows', 'toggle', 0, 0),
    'decoration:shadow:range': EffectSpec('Shadows and glow', 'Shadow reach (px)', 'pixels', 1, 100),
    'decoration:glow:enabled': EffectSpec('Shadows and glow', 'Highlight window edges with a glow', 'toggle', 0, 0),
    'decoration:glow:range': EffectSpec('Shadows and glow', 'Glow reach (px)', 'pixels', 1, 100),
    'group:groupbar:enabled': EffectSpec('Grouped windows', 'Show a tab bar for window groups', 'toggle', 0, 0),
    'group:groupbar:render_titles': EffectSpec('Grouped windows', 'Show window titles on tabs', 'toggle', 0, 0),
    'group:groupbar:height': EffectSpec('Grouped windows', 'Tab height (px)', 'pixels', 1, 60),
    'group:groupbar:rounding': EffectSpec('Grouped windows', 'Tab corner radius (px)', 'pixels', 0, 30),
    'group:groupbar:gradients': EffectSpec('Grouped windows', 'Use colour gradients on tabs', 'toggle', 0, 0),
  };

  static List<String> get groupNames {
    final seen = <String>{};
    return [for (final s in options.values) if (seen.add(s.group)) s.group];
  }

  static Map<String, Object> clean(Object? raw) {
    if (raw is! Map) return <String, Object>{};
    final out = <String, Object>{};
    for (final entry in options.entries) {
      final val = raw[entry.key];
      if (entry.value.accepts(val)) {
        out[entry.key] = val as Object;
      }
    }
    return out;
  }

  static String renderLua(Object? raw) {
    final cleaned = clean(raw);
    if (cleaned.isEmpty) return '';
    final b = StringBuffer();
    for (final entry in cleaned.entries) {
      final value = entry.value;
      var expr = value is String ? '"$value"' : value.toString().toLowerCase();
      for (final field in entry.key.split(':').reversed) {
        expr = '{ $field = $expr }';
      }
      b.writeln('hl.config($expr)');
    }
    return b.toString();
  }

  static Object? normalizeLiveValue(String key, Object? value) {
    final spec = options[key];
    if (spec == null) return null;
    if (spec.kind == 'toggle' && (value == 0 || value == 1)) {
      return value == 1;
    }
    if (key.startsWith('general:gaps_') && value is String) {
      final sides = value.trim().split(RegExp(r'[ ,]+')).where((s) => s.isNotEmpty).toSet();
      if (sides.length == 1 && RegExp(r'^[0-9]{1,3}$').hasMatch(sides.first)) {
        return int.parse(sides.first);
      }
    }
    return value;
  }

  Future<Object?> _liveEffect(String key) async {
    final raw = await hypr.option(key);
    return normalizeLiveValue(key, raw);
  }

  Future<Map<String, dynamic>> get(Map<String, dynamic> params) async {
    if (ctx.desktop != DesktopId.hyprland) {
      throw RouteError('unavailable', tr('Only on Hyprland; this desktop has its own settings'));
    }
    hypr.need();
    final group = params['group'];
    if (group == null) {
      return {'groups': groupNames};
    }
    if (group is! String || !groupNames.contains(group)) {
      throw RouteError('bad_params', 'group');
    }
    final saved = clean(hypr.read()['effects']);
    final items = <Map<String, dynamic>>[];
    String? layout;
    for (final entry in options.entries) {
      final spec = entry.value;
      if (spec.group != group) continue;
      final prefix = entry.key.split(':').first;
      if (layouts.contains(prefix) && prefix != layout && !saved.containsKey(entry.key)) {
        continue;
      }
      final isSaved = saved.containsKey(entry.key);
      final value = isSaved ? saved[entry.key] : await _liveEffect(entry.key);
      if (spec.accepts(value)) {
        if (entry.key == 'general:layout' && value is String) {
          layout = value;
        }
        items.add({
          'key': entry.key,
          'title': spec.title,
          'kind': spec.kind,
          'low': spec.low,
          'high': spec.high,
          'value': value,
          'saved': isSaved,
        });
      }
    }
    return {'group': group, 'items': items};
  }

  Future<Map<String, dynamic>> set(Map<String, dynamic> params) async {
    hypr.need();
    final key = params['key'];
    final value = params['value'];
    if (key is! String) throw RouteError('bad_params', 'key');
    final spec = options[key];
    if (spec == null || !spec.accepts(value)) {
      throw RouteError('bad_params', tr('Invalid Hyprland option'));
    }
    final live = await _liveEffect(key);
    if (!spec.accepts(live)) {
      throw RouteError('unavailable', tr('Invalid Hyprland option'));
    }
    return hypr.locked(() async {
      final state = hypr.read();
      final saved = clean(state['effects']);
      saved[key] = value as Object;
      state['effects'] = saved;
      return hypr.write(state);
    });
  }

  Future<Map<String, dynamic>> reset(Map<String, dynamic> params) async {
    hypr.need();
    final key = params['key'];
    if (key is! String || !options.containsKey(key)) {
      throw RouteError('bad_params', 'key');
    }
    return hypr.locked(() async {
      final state = hypr.read();
      final saved = clean(state['effects']);
      saved.remove(key);
      if (saved.isEmpty) {
        state.remove('effects');
      } else {
        state['effects'] = saved;
      }
      return hypr.write(state);
    });
  }
}
