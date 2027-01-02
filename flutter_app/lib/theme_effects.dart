import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;

/// Edit a copy. Cancel leaves the stored look and the desktop alone.
class ThemeEffects extends StatefulWidget {
  const ThemeEffects({super.key, required this.data});
  final Map<String, dynamic> data;
  @override
  State<ThemeEffects> createState() => _ThemeEffectsState();
}

class _ThemeEffectsState extends State<ThemeEffects> {
  late final look = Map<String, dynamic>.from(widget.data['look'] as Map);
  late final text = TextEditingController(text: look['text_color'] as String?);
  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Color? color(Object? hex) =>
      hex is String && RegExp(r'^#[a-fA-F0-9]{6}$').hasMatch(hex)
      ? Color(0xff000000 | int.parse(hex.substring(1), radix: 16))
      : null;
  @override
  Widget build(BuildContext context) {
    final d = widget.data;
    final caps = d['caps'] as List;
    final palette = d['text_color'] as Map;
    final input = text.text.trim();
    final bg =
        color(palette['background']) ?? Theme.of(context).colorScheme.surface;
    final fg = color(input.isEmpty ? palette['theme'] : input);
    final valid = input.isEmpty || fg != null;
    final light = bg.computeLuminance() + .05,
        dark = (fg ?? Colors.black).computeLuminance() + .05;
    final contrast = light > dark ? light / dark : dark / light;
    final blur = look['blur'] as Map?;
    final strength = (blur?['strength'] as int?) ?? 5;
    return AlertDialog(
      title: Text(trf('Font & effects · {0}', [d['name']])),
      content: SizedBox(
        width: 430,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final key in ['ui_font', 'mono_font'])
                if (caps.contains(key))
                  DropdownButtonFormField<String>(
                    key: ValueKey('$key-${look[key]}'),
                    isExpanded: true,
                    initialValue: look[key] as String? ?? '',
                    decoration: InputDecoration(
                      labelText: key == 'ui_font'
                          ? tr('Interface font')
                          : tr('Monospace font'),
                    ),
                    items: [
                      for (final f in {
                        '',
                        ...?((d['fonts'][key] as List?)?.cast<String>()),
                        ?look[key] as String?,
                      })
                        DropdownMenuItem(
                          value: f,
                          child: Text(
                            f.isEmpty ? tr('Default') : f,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      if (v == null || v.isEmpty) {
                        look.remove(key);
                      } else {
                        look[key] = v;
                      }
                    }),
                  ),
              if (caps.contains('blur')) ...[
                DropdownButtonFormField<int>(
                  key: ValueKey('blur-${blur?['on']}'),
                  initialValue: blur == null
                      ? 0
                      : blur['on'] == true
                      ? 1
                      : 2,
                  decoration: InputDecoration(labelText: tr('Background blur')),
                  items: [
                    for (final (i, label) in [
                      tr('Default'),
                      tr('Blur'),
                      tr('No blur'),
                    ].indexed)
                      DropdownMenuItem(value: i, child: Text(label)),
                  ],
                  onChanged: (v) => setState(() {
                    if (v == 0) {
                      look.remove('blur');
                    } else {
                      look['blur'] = {'on': v == 1, 'strength': strength};
                    }
                  }),
                ),
                if (blur?['on'] == true)
                  Slider(
                    value: strength.toDouble(),
                    min: 1,
                    max: 15,
                    divisions: 14,
                    label: trf('Blur strength {0} of 15', [strength]),
                    onChanged: (v) => setState(
                      () => look['blur'] = {'on': true, 'strength': v.round()},
                    ),
                  ),
              ],
              TextField(
                controller: text,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: tr('Text colour'),
                  hintText: palette['theme'] as String? ?? '#rrggbb',
                  errorText: valid ? null : tr('A colour as #rrggbb'),
                ),
              ),
              const SizedBox(height: 12),
              if (fg != null)
                Container(
                  padding: const EdgeInsets.all(14),
                  color: bg,
                  child: Text(
                    "${d['name']}  ·  Aa 123",
                    style: TextStyle(
                      color: fg,
                      fontFamily: look['ui_font'] as String?,
                    ),
                  ),
                ),
              if (fg != null)
                Row(
                  children: [
                    Icon(
                      contrast >= 4.5
                          ? Icons.check_circle_outline
                          : Icons.warning_amber_outlined,
                      size: 16,
                    ),
                    const SizedBox(width: 6),
                    Text('${contrast.toStringAsFixed(2)} ∶ 1'),
                  ],
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            look.clear();
            text.clear();
          }),
          child: Text(tr('Reset')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          onPressed: valid
              ? () {
                  if (input.isEmpty) {
                    look.remove('text_color');
                  } else {
                    look['text_color'] = input;
                  }
                  Navigator.pop(context, look);
                }
              : null,
          child: Text(d['in_use'] == true ? tr('Apply') : tr('Save')),
        ),
      ],
    );
  }
}
