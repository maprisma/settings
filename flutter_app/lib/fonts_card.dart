import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;
import 'package:maprisma_ui/settings.dart';

import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart';

/// The Appearance page's fonts, text size, text rendering, CJK glyph forms (Omarchy), cursor and
/// text colour (`appearance.*`), on every desktop: a row is only there where the desktop can do
/// it (the core's answer says which). Pickers apply at once (with Undo in the snack bar), typed
/// values with Apply; a failure is shown in its group.
class FontsCard extends StatefulWidget {
  const FontsCard({super.key, required this.core, this.themeButton});
  final CoreCall core;

  /// The button that opens Maprisma Theme (or points to the Apps page), for the Text colour row.
  final Widget? themeButton;
  @override
  State<FontsCard> createState() => _FontsCardState();
}

/// The CJK glyph forms `omarchy font cjk` takes.
String cjkName(String v) => switch (v) {
  'jp' => tr('Japanese'),
  'kr' => tr('Korean'),
  'sc' => tr('Simplified Chinese'),
  'tc' => tr('Traditional Chinese (Taiwan)'),
  'hk' => tr('Traditional Chinese (Hong Kong)'),
  _ => tr('Default'),
};

String _num(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : '${double.parse(v.toStringAsFixed(2))}';

class _FontsCardState extends State<FontsCard> with RoutePage {
  @override
  CoreCall get core => widget.core;
  @override
  String get getRoute => 'appearance.get';

  /// The last failure of each group (fonts, text, rendering, cjk, cursor, colour), shown in it.
  final errors = <String, String>{};
  final scaleField = TextEditingController(), cursorField = TextEditingController(), colourField = TextEditingController();

  @override
  void dispose() {
    scaleField.dispose();
    cursorField.dispose();
    colourField.dispose();
    super.dispose();
  }

  /// Runs [route]; a failure goes to [group]'s error line; reloads after.
  Future<Map<String, dynamic>?> _do(String group, String route, Map<String, dynamic> params) async {
    if (working) return null;
    setState(() {
      working = true;
      errors.remove(group);
    });
    Map<String, dynamic>? r;
    try {
      r = await core(route, params);
    } on ServiceError catch (e) {
      if (mounted) setState(() => errors[group] = failure(e));
    } on Object catch (e) {
      // anything else (a value the request can't carry) is shown too, never leaves the card busy
      if (mounted) setState(() => errors[group] = '$e');
    } finally {
      try {
        if (mounted) await load();
      } finally {
        if (mounted) setState(() => working = false);
      }
    }
    return r;
  }

  /// `appearance.set` {key, value}; the snack bar offers Undo (the value before) when there was one.
  Future<void> _set(String group, String key, Object value, {String? said}) async {
    final r = await _do(group, 'appearance.set', {'key': key, 'value': value});
    final previous = r?['previous'];
    if (r == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(said ?? tr('Changed')),
          action: previous == null || previous == value
              ? null
              : SnackBarAction(
                  label: tr('Undo'),
                  onPressed: () => unawaited(_set(group, key, previous as Object, said: tr('Changed back'))),
                ),
        ),
      );
  }

  Future<void> _reset(String group) => _do(group, 'appearance.reset', {'group': group});

  Widget _error(String group) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
    child: Text(
      errors[group]!,
      key: ValueKey('appearance-error-$group'),
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );

  Widget _resetRow(String group, String what) => SettingsItem(
    title: tr('Reset to the defaults'),
    description: what,
    trailing: OutlinedButton(key: ValueKey('appearance-reset-$group'), onPressed: working ? null : () => unawaited(_reset(group)), child: Text(tr('Reset'))),
  );

  Future<void> _pickFamily(String role, List<String> families, String? current) async {
    final picked = await pickOne(
      context,
      title: role == 'monospace' ? tr('Monospace font') : tr('Choose a font'),
      choices: [for (final f in families) (f, f)],
      current: current,
    );
    if (picked != null && picked != current) await _set('fonts', '$role.family', picked);
  }

  static const _fontSizes = [7.0, 8.0, 9.0, 10.0, 10.5, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0, 18.0, 20.0, 24.0];

  Widget _sizeMenu(String key, double? size, String group, String setKey) {
    final now = size ?? 11.0;
    final sizes = {..._fontSizes, now}.toList()..sort();
    return DropdownButtonHideUnderline(
      child: DropdownButton<double>(
        key: ValueKey(key),
        value: now,
        isDense: true,
        items: [
          for (final s in sizes) DropdownMenuItem(value: s, child: Text(trf('{0} pt', [_num(s)]))),
        ],
        onChanged: working ? null : (v) => v == null || v == now ? null : unawaited(_set(group, setKey, v)),
      ),
    );
  }

  /// A font row: the family as a button that opens the picker, the size beside it where it is set.
  Widget _fontRow(String role, String title, String description, Map font, List<String> families, {required bool sized}) {
    final family = font['family'] as String?;
    final size = (font['size'] as num?)?.toDouble();
    return SettingsItem(
      key: ValueKey('font-$role'),
      title: title,
      description: description,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (sized) ...[_sizeMenu('font-$role-size', size, 'fonts', '$role.size'), const SizedBox(width: 12)],
          FilledButton.tonal(
            key: ValueKey('font-$role-pick'),
            onPressed: working || families.isEmpty ? null : () => unawaited(_pickFamily(role, families, family)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(
                family ?? tr('Default'),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontFamily: family),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _fonts(Map d) {
    final f = d['fonts'] as Map;
    final omarchy = d['omarchy'] == true;
    final families = ((f['families'] as List?) ?? const []).cast<String>();
    final mono = ((f['monoFamilies'] as List?) ?? const []).cast<String>();
    final ui = f['interface'] as Map?, doc = f['document'] as Map?, fixed = f['monospace'] as Map?;
    final nerd = ((f['nerdFonts'] as List?) ?? const []).cast<Map>();
    if (ui == null && doc == null && fixed == null) return const [];
    final sizes = f['sizes'] == true;
    final scheme = Theme.of(context).colorScheme;
    return [
      SettingsSection(
        key: const ValueKey('fonts-card'),
        title: tr('Fonts'),
        note: families.isEmpty ? tr('The installed fonts could not be listed (fc-list)') : null,
        children: [
          if (ui != null) _fontRow('interface', tr('Interface font'), tr('Menus, buttons and window titles'), ui, families, sized: sizes),
          if (doc != null)
            _fontRow('document', tr('Document font'), tr('Text in documents and web pages that ask for the default font'), doc, families, sized: sizes),
          if (fixed != null)
            _fontRow(
              'monospace',
              tr('Monospace / terminal font'),
              omarchy
                  ? tr('Omarchy uses it for terminals, the bar, the lock screen and every app that asks for monospace')
                  : tr('Terminals, code and other fixed-width text'),
              fixed,
              mono,
              sized: f['monoSize'] == true,
            ),
          Padding(
            key: const ValueKey('font-preview'),
            padding: SettingsMetrics.rowPadding.copyWith(top: 12, bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('Preview'), style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                if (ui != null)
                  Text(
                    tr('The quick brown fox jumps over the lazy dog'),
                    key: const ValueKey('font-preview-interface'),
                    style: TextStyle(fontFamily: ui['family'] as String?, fontSize: 15),
                  ),
                if (fixed != null)
                  Text(
                    '0O 1lI {} [] => fn main() { println!("~/.config"); }',
                    key: const ValueKey('font-preview-monospace'),
                    style: TextStyle(fontFamily: fixed['family'] as String?, fontSize: 14),
                  ),
              ],
            ),
          ),
          if (nerd.isNotEmpty)
            SettingsItem(
              title: tr('Install a Nerd Font'),
              description: tr('Omarchy\'s own installer opens in a terminal, installs the package and switches the monospace font to it.'),
              trailing: PopupMenuButton<String>(
                key: const ValueKey('font-nerd'),
                enabled: !working,
                tooltip: tr('Install a Nerd Font'),
                onSelected: (id) => unawaited(_do('fonts', 'appearance.install_font', {'id': id})),
                itemBuilder: (_) => [
                  for (final n in nerd)
                    PopupMenuItem(
                      key: ValueKey('font-nerd-${n['id']}'),
                      value: '${n['id']}',
                      child: Row(
                        children: [
                          Expanded(child: Text('${n['label']}')),
                          if (n['installed'] == true) ...[const SizedBox(width: 12), Text(tr('installed'), style: TextStyle(color: scheme.onSurfaceVariant))],
                        ],
                      ),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [const Icon(Icons.download_outlined, size: 18), const SizedBox(width: 6), Text(tr('Install…'))],
                  ),
                ),
              ),
            ),
          if (errors['fonts'] != null) _error('fonts'),
          _resetRow(
            'fonts',
            omarchy ? tr('The desktop\'s fonts again; Omarchy\'s monospace font is JetBrainsMono Nerd Font.') : tr('The desktop\'s own fonts again.'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _text(Map d) {
    final t = d['text'] as Map;
    final scale = (t['scale'] as num?)?.toDouble();
    final omarchySize = t['omarchySize'] as int?;
    final terms = ((t['terminals'] as List?) ?? const []).cast<Map>();
    if (scale == null && omarchySize == null && terms.isEmpty) return const [];
    final presets = [
      for (final s in (t['scales'] as List? ?? const [1.0])) (s as num).toDouble(),
    ];
    return [
      SettingsSection(
        key: const ValueKey('text-card'),
        title: tr('Text size'),
        children: [
          if (omarchySize != null)
            SettingsSlider(
              key: const ValueKey('text-omarchy'),
              title: tr('Text size (Omarchy)'),
              description: tr('The bar and the shell\'s text; GTK apps and terminals are scaled along (omarchy display text size).'),
              value: omarchySize.toDouble().clamp(9, 20),
              min: 9,
              max: 20,
              divisions: 11,
              label: (v) => trf('{0} px', [v.round()]),
              // (never switched off while busy: a slider toggling between enabled and disabled trips a
              // semantics assertion in Flutter; _do ignores a second change while one runs)
              onChangeEnd: (v) => v.round() == omarchySize ? null : unawaited(_set('text', 'text.omarchy', v.round())),
            ),
          if (scale != null) ...[
            SettingsChoice<double>(
              key: const ValueKey('text-scale'),
              title: tr('Interface text scaling'),
              description: tr('Text in GTK apps, larger or smaller'),
              value: scale,
              choices: [
                for (final s in {...presets, scale}) (s, '${_num(s * 100)} %'),
              ],
              onChanged: working ? null : (v) => v == scale ? null : unawaited(_set('text', 'text.scale', v)),
            ),
            SettingsItem(
              title: tr('Custom scaling'),
              description: tr('50 to 300 %'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 72,
                    child: TextField(
                      key: const ValueKey('text-scale-custom'),
                      controller: scaleField,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(isDense: true, suffixText: '%'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('text-scale-apply'),
                    onPressed: working
                        ? null
                        : () {
                            final pct = double.tryParse(scaleField.text.trim().replaceAll(',', '.'));
                            if (pct == null || !pct.isFinite) return setState(() => errors['text'] = tr('A number from 50 to 300'));
                            unawaited(_set('text', 'text.scale', (pct.clamp(50, 300)) / 100));
                          },
                    child: Text(tr('Apply')),
                  ),
                ],
              ),
            ),
          ],
          for (final term in terms)
            SettingsItem(
              key: ValueKey('text-terminal-${term['id']}'),
              title: trf('{0} font size', ['${term['name']}']),
              description: '${term['file']}',
              trailing: _sizeMenu('text-terminal-${term['id']}-size', (term['size'] as num?)?.toDouble(), 'text', 'terminal.${term['id']}'),
            ),
          if (errors['text'] != null) _error('text'),
          _resetRow(
            'text',
            d['omarchy'] == true
                ? tr('Omarchy\'s text size: 12 px in the shell, 100 % in GTK apps, 9 pt in terminals.')
                : tr('100 % again, and the terminals\' own font size.'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _rendering(Map d) {
    final r = d['rendering'] as Map;
    final blocked = r['blocked'] == true;
    final on = !working && !blocked;
    final aa = '${r['antialias']}';
    return [
      SettingsSection(
        key: const ValueKey('rendering-card'),
        title: tr('Text rendering'),
        note: blocked
            ? trf('{0} is not Maprisma Settings\' file; it is left alone', ['${r['file']}'])
            : trf('Also saved for apps that are not GTK apps in {0}; open apps pick it up when they start again.', ['${r['file']}']),
        children: [
          SettingsChoice<String>(
            key: const ValueKey('rendering-antialias'),
            title: tr('Antialiasing'),
            description: tr('Smooth edges on letters'),
            value: aa,
            choices: [('none', tr('None')), ('grayscale', tr('Grayscale')), ('subpixel', tr('Subpixel (LCD)'))],
            onChanged: on ? (v) => unawaited(_set('rendering', 'rendering.antialias', v)) : null,
          ),
          SettingsChoice<String>(
            key: const ValueKey('rendering-hinting'),
            title: tr('Hinting'),
            description: tr('Fits letters to the pixel grid: sharper, but less true to the font'),
            value: '${r['hinting']}',
            choices: [('none', tr('None')), ('slight', tr('Slight')), ('medium', tr('Medium')), ('full', tr('Full'))],
            onChanged: on ? (v) => unawaited(_set('rendering', 'rendering.hinting', v)) : null,
          ),
          SettingsChoice<String>(
            key: const ValueKey('rendering-rgba'),
            title: tr('Subpixel order'),
            description: tr('How the screen\'s colour dots are ordered (only for subpixel antialiasing)'),
            value: '${r['rgba']}',
            choices: [('rgb', 'RGB'), ('bgr', 'BGR'), ('vrgb', tr('Vertical RGB')), ('vbgr', tr('Vertical BGR'))],
            onChanged: on && aa == 'subpixel' ? (v) => unawaited(_set('rendering', 'rendering.rgba', v)) : null,
          ),
          if (errors['rendering'] != null) _error('rendering'),
          _resetRow('rendering', tr('The desktop\'s own text rendering; Maprisma Settings\' fontconfig file is removed.')),
        ],
      ),
    ];
  }

  List<Widget> _cjk(Map d) {
    final v = d['cjk'] as String?;
    if (v == null) return const [];
    return [
      SettingsSection(
        key: const ValueKey('cjk-card'),
        title: tr('Chinese, Japanese and Korean'),
        note: tr('Omarchy restarts its shell; open apps show the change when they start again.'),
        children: [
          SettingsChoice<String>(
            key: const ValueKey('cjk-forms'),
            title: tr('Glyph forms'),
            description: tr('Which region\'s character shapes CJK text uses where the text does not say'),
            value: v,
            choices: [
              for (final c in const ['default', 'jp', 'kr', 'sc', 'tc', 'hk']) (c, cjkName(c)),
            ],
            onChanged: working ? null : (c) => c == v ? null : unawaited(_set('cjk', 'cjk', c)),
          ),
          if (errors['cjk'] != null) _error('cjk'),
          _resetRow('cjk', tr('Default forms again')),
        ],
      ),
    ];
  }

  List<Widget> _cursor(Map d) {
    final c = d['cursor'] as Map?;
    if (c == null) return const [];
    final theme = '${c['theme']}';
    final size = (c['size'] as num).toInt();
    final themes = ((c['themes'] as List?) ?? const []).cast<String>();
    final sizes = [
      for (final s in (c['sizes'] as List? ?? const [24])) (s as num).toInt(),
    ];
    final hypr = d['desktop'] == 'hyprland';
    return [
      SettingsSection(
        key: const ValueKey('cursor-card'),
        title: tr('Cursor'),
        note: hypr
            ? tr('Set at once with hyprctl and kept in ~/.config/hypr/hypr-manager.lua; apps started from now on use it.')
            : d['desktop'] == 'kde'
            ? tr('Saved in KDE\'s settings; some apps show the new size after the next login.')
            : tr('Apps started from now on use it.'),
        children: [
          SettingsChoice<String>(
            key: const ValueKey('cursor-theme'),
            title: tr('Cursor theme'),
            value: theme,
            choices: [
              for (final t in {...themes, theme}) (t, t),
            ],
            onChanged: working || themes.isEmpty ? null : (t) => t == theme ? null : unawaited(_set('cursor', 'cursor.theme', t)),
          ),
          SettingsChoice<int>(
            key: const ValueKey('cursor-size'),
            title: tr('Cursor size'),
            value: size,
            choices: [
              for (final s in ({...sizes, size}.toList()..sort())) (s, trf('{0} px', [s])),
            ],
            onChanged: working ? null : (s) => s == size ? null : unawaited(_set('cursor', 'cursor.size', s)),
          ),
          SettingsItem(
            title: tr('Custom size'),
            description: tr('16 to 128 px'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 72,
                  child: TextField(
                    key: const ValueKey('cursor-size-custom'),
                    controller: cursorField,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(isDense: true, suffixText: 'px'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const ValueKey('cursor-size-apply'),
                  onPressed: working
                      ? null
                      : () {
                          final px = int.tryParse(cursorField.text.trim());
                          if (px == null) return setState(() => errors['cursor'] = tr('A number from 16 to 128'));
                          unawaited(_set('cursor', 'cursor.size', px.clamp(16, 128)));
                        },
                  child: Text(tr('Apply')),
                ),
              ],
            ),
          ),
          if (errors['cursor'] != null) _error('cursor'),
          _resetRow('cursor', tr('The desktop\'s own cursor again')),
        ],
      ),
    ];
  }

  static Color? _parseHex(String s) {
    final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(s.trim());
    return m == null ? null : Color(0xff000000 | int.parse(m.group(1)!, radix: 16));
  }

  List<Widget> _colour(Map d) {
    final shell = d['shellText'] as Map?;
    final current = shell?['color'] as String?;
    final typed = _parseHex(colourField.text) ?? _parseHex(current ?? '');
    return [
      SettingsSection(
        key: const ValueKey('colour-card'),
        title: tr('Text colour'),
        note: shell == null ? null : trf('Kept over theme switches in {0} (lines marked # maprisma-settings).', ['${shell['file']}']),
        children: [
          SettingsItem(
            leading: const Icon(Icons.format_color_text),
            title: tr('Text colours come from your theme'),
            description: tr('Each theme sets the text colour of apps and terminals together with its other colours; pick or edit a theme to change it.'),
            trailing: widget.themeButton,
          ),
          if (shell != null) ...[
            SettingsItem(
              title: tr('Shell text colour (Omarchy)'),
              description: tr('The text of the bar, its menus and popups, the launcher, notifications and tooltips, over the theme\'s'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    key: const ValueKey('colour-swatch'),
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: typed ?? Colors.transparent,
                      shape: BoxShape.circle,
                      border: Border.all(color: Theme.of(context).colorScheme.outline),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 96,
                    child: TextField(
                      key: const ValueKey('colour-field'),
                      controller: colourField,
                      decoration: InputDecoration(isDense: true, hintText: current ?? '#rrggbb'),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('colour-apply'),
                    onPressed: working
                        ? null
                        : () {
                            final c = colourField.text.trim();
                            final hex = c.startsWith('#') ? c : '#$c';
                            if (_parseHex(hex) == null) return setState(() => errors['colour'] = tr('A colour as #rrggbb'));
                            unawaited(_set('colour', 'shell.text', hex.toLowerCase()));
                          },
                    child: Text(tr('Apply')),
                  ),
                ],
              ),
            ),
            if (errors['colour'] != null) _error('colour'),
            SettingsItem(
              title: tr('Reset to the defaults'),
              description: tr('The theme\'s text colour in the shell again'),
              trailing: OutlinedButton(
                key: const ValueKey('appearance-reset-shellText'),
                onPressed: working || current == null ? null : () => unawaited(_do('colour', 'appearance.reset', {'group': 'shellText'})),
                child: Text(tr('Reset')),
              ),
            ),
          ],
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (d == null) {
      if (error == null) return const SizedBox.shrink(key: ValueKey('fonts-pending'));
      return SettingsSection(
        title: tr('Fonts'),
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(children: loadingOrError(context)),
          ),
        ],
      );
    }
    final sections = [..._fonts(d), ..._text(d), ..._rendering(d), ..._cjk(d), ..._cursor(d), ..._colour(d)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < sections.length; i++) ...[if (i > 0) const SizedBox(height: SettingsMetrics.sectionGap), sections[i]],
      ],
    );
  }
}
