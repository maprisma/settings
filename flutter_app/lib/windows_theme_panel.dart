import 'package:flutter/material.dart';
import 'package:maprisma_ui/settings.dart';

import 'windows_hardware.dart' show Labels;
import 'windows_theme_library.dart';
import 'windows_theme_platform.dart';

class WindowsThemePanel extends StatelessWidget {
  const WindowsThemePanel({
    super.key,
    required this.state,
    required this.capabilities,
    required this.installedFonts,
    required this.busy,
    required this.t,
    this.onPreviewChanged,
    required this.onChanged,
    required this.onApplyNow,
    required this.onRestoreWindows,
    this.stateReadFailed = false,
    this.onResetState,
    required this.onOpenWindowsSettings,
  });

  final WindowsThemeState state;
  final WindowsThemeCapabilities capabilities;
  final List<String> installedFonts;
  final bool busy;
  final Labels t;
  final ValueChanged<WindowsThemeState>? onPreviewChanged;
  final ValueChanged<WindowsThemeState> onChanged;
  final VoidCallback onApplyNow;
  final VoidCallback onRestoreWindows;
  final bool stateReadFailed;
  final VoidCallback? onResetState;
  final ValueChanged<Uri> onOpenWindowsSettings;

  List<String> _fontChoices(String current) {
    final base = installedFonts.isNotEmpty
        ? installedFonts
        : const [
            'Segoe UI',
            'Segoe UI Variable',
            'Consolas',
            'Cascadia Mono',
            'Cascadia Code',
            'Arial',
            'Verdana',
            'Georgia',
          ];
    final set = <String>{...base};
    if (current.isNotEmpty) set.add(current);
    final sorted = set.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final uiFonts = _fontChoices(state.appUiFont);
    final monoFonts = _fontChoices(state.appMonoFont);
    final sysFonts = _fontChoices(state.systemFontFamily);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          key: const ValueKey('windows-theme-scope'),
          title: t('Apply to Windows & Maprisma', 'Auf Windows & Maprisma anwenden'),
          note: capabilities.highContrast
              ? t(
                  'Windows High Contrast is active: mode and accent color changes are skipped to preserve accessibility.',
                  'Hoher Kontrast in Windows ist aktiv: Modus- und Akzentfarben werden übersprungen.',
                )
              : t(
                  'Choose which Windows elements update when you apply a theme. Original settings are backed up before first change.',
                  'Wähle, welche Windows-Elemente beim Anwenden eines Themes aktualisiert werden. Vorherige Einstellungen werden gesichert.',
                ),
          children: [
            SettingsToggle(
              key: const ValueKey('win-apply-wallpaper'),
              title: t('Desktop wallpaper', 'Desktop-Hintergrund'),
              description: t(
                'Set the selected theme wallpaper across your monitors.',
                'Gewähltes Theme-Hintergrundbild auf den Monitoren setzen.',
              ),
              value: state.applyWallpaper,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(applyWallpaper: v)),
            ),
            SettingsToggle(
              key: const ValueKey('win-apply-mode'),
              title: t('Windows dark / light mode', 'Windows-Modus (Hell / Dunkel)'),
              description: t(
                'Switch Windows apps and taskbar between dark and light mode.',
                'Windows-Apps und Taskleiste zwischen hell und dunkel umschalten.',
              ),
              value: state.applyWindowsMode,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(applyWindowsMode: v)),
            ),
            SettingsToggle(
              key: const ValueKey('win-apply-border'),
              title: t('Window borders & accent color', 'Fensterrahmen & Akzentfarbe'),
              description: t(
                'Apply the theme accent to Windows title bars, window borders, and DWM accent colors.',
                'Theme-Akzent auf Windows-Titelleisten, Fensterrahmen und DWM-Akzentfarben anwenden.',
              ),
              value: state.applyWindowsBorder,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(applyWindowsBorder: v)),
            ),
            if (state.applyWindowsBorder)
              SettingsToggle(
                key: const ValueKey('win-apply-taskbar'),
                title: t('Taskbar & Start accent color', 'Taskleiste & Start mit Akzentfarbe'),
                description: t(
                  'Also show the theme accent color on the Windows taskbar and Start menu.',
                  'Akzentfarbe zusätzlich auf Taskleiste und Startmenü anzeigen.',
                ),
                value: state.applyWindowsTaskbar,
                onChanged: busy
                    ? null
                    : (v) => onChanged(state.copyWith(applyWindowsTaskbar: v)),
              ),
            SettingsToggle(
              key: const ValueKey('win-apply-maprisma'),
              title: t('All Maprisma apps', 'Alle Maprisma-Apps'),
              description: t(
                'Update shared Maprisma skin settings in windows.json for Maprisma, Mail, Chords, Audio Atlas, and AI Journal.',
                'Gemeinsames Maprisma-Skin in windows.json für Maprisma, Mail, Chords, Audio Atlas und AI Journal aktualisieren.',
              ),
              value: state.applyMaprismaApps,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(applyMaprismaApps: v)),
            ),
            if (capabilities.hasBackup)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: Icon(Icons.restore, color: scheme.primary),
                title: Text(
                  t(
                    'Restore original Windows look',
                    'Ursprüngliches Windows-Design wiederherstellen',
                  ),
                ),
                subtitle: Text(
                  t(
                    'Revert wallpaper, dark/light mode, border colors, text scale, and classic fonts to your saved baseline.',
                    'Hintergrundbild, Hell/Dunkel-Modus, Rahmenfarben, Textgröße und klassische Schriften zurücksetzen.',
                  ),
                ),
                trailing: OutlinedButton(
                  key: const ValueKey('win-restore-baseline'),
                  onPressed: busy ? null : onRestoreWindows,
                  child: Text(t('Restore', 'Wiederherstellen')),
                ),
              ),
            if (stateReadFailed && onResetState != null)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: Icon(Icons.warning_amber_rounded, color: scheme.error),
                title: Text(
                  t(
                    'Saved theme settings could not be read',
                    'Gespeicherte Theme-Einstellungen konnten nicht gelesen werden',
                  ),
                ),
                subtitle: Text(
                  t(
                    'Reload after fixing state.json, or reset theme settings to defaults before applying.',
                    'Nach Reparatur von state.json neu laden oder Theme-Einstellungen vor dem Anwenden zurücksetzen.',
                  ),
                ),
                trailing: OutlinedButton(
                  key: const ValueKey('win-reset-state'),
                  onPressed: busy ? null : onResetState,
                  child: Text(t('Reset settings', 'Zurücksetzen')),
                ),
              ),
          ],
        ),
        const SizedBox(height: SettingsMetrics.sectionGap),
        SettingsSection(
          key: const ValueKey('windows-theme-fonts'),
          title: t('Fonts & Text Size', 'Schriften & Schriftgröße'),
          note: t(
            'Maprisma fonts apply immediately to Settings; Windows text scale and classic Win32 metrics apply to Windows controls (some classic apps refresh after restart or sign-out).',
            'Maprisma-Schriften gelten sofort; Windows-Textgröße und klassische Win32-Schriften gelten für Windows-Steuerelemente (manche Programme erst nach Neustart/Abmeldung).',
          ),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: DropdownButtonFormField<String>(
                key: ValueKey('app-ui-font-${state.appUiFont}'),
                initialValue: uiFonts.contains(state.appUiFont)
                    ? state.appUiFont
                    : '',
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: t('Maprisma interface font', 'Maprisma-Oberflächenschrift'),
                ),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(t('System default', 'Systemstandard')),
                  ),
                  for (final f in uiFonts)
                    DropdownMenuItem(
                      value: f,
                      child: Text(f, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (v) => onChanged(state.copyWith(appUiFont: v ?? '')),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: DropdownButtonFormField<String>(
                key: ValueKey('app-mono-font-${state.appMonoFont}'),
                initialValue: monoFonts.contains(state.appMonoFont)
                    ? state.appMonoFont
                    : '',
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: t('Maprisma monospace font', 'Maprisma-Monospace-Schrift'),
                ),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(t('System default', 'Systemstandard')),
                  ),
                  for (final f in monoFonts)
                    DropdownMenuItem(
                      value: f,
                      child: Text(f, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (v) => onChanged(state.copyWith(appMonoFont: v ?? '')),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${t("Maprisma text scale", "Maprisma-Textgröße")} · ${(state.appFontScale * 100).round()}%',
                  ),
                  Slider(
                    value: state.appFontScale,
                    min: 0.85,
                    max: 1.4,
                    divisions: 11,
                    onChanged: busy
                        ? null
                        : (v) => (onPreviewChanged ?? onChanged)(
                            state.copyWith(appFontScale: v),
                          ),
                    onChangeEnd: busy
                        ? null
                        : (v) => onChanged(state.copyWith(appFontScale: v)),
                  ),
                ],
              ),
            ),
            SettingsToggle(
              key: const ValueKey('win-apply-text-scale'),
              title: t('Override Windows text size', 'Windows-Textgröße überschreiben'),
              description: t(
                'Sets Windows Accessibility TextScaleFactor (100%–200%).',
                'Setzt die Windows-Barrierefreiheits-Textgröße (100%–200%).',
              ),
              value: state.applyTextScale,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(applyTextScale: v)),
            ),
            if (state.applyTextScale)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t("Windows text size", "Windows-Textgröße")} · ${state.textScale}%',
                    ),
                    Slider(
                      value: state.textScale.clamp(100, 200).toDouble(),
                      min: 100,
                      max: 200,
                      divisions: 20,
                      onChanged: busy
                          ? null
                          : (v) => (onPreviewChanged ?? onChanged)(
                              state.copyWith(textScale: v.round()),
                            ),
                      onChangeEnd: busy
                          ? null
                          : (v) => onChanged(
                              state.copyWith(textScale: v.round()),
                            ),
                    ),
                  ],
                ),
              ),
            SettingsToggle(
              key: const ValueKey('win-apply-system-font'),
              title: t(
                'Override classic Windows fonts & size',
                'Klassische Windows-Schrift & -Größe überschreiben',
              ),
              description: t(
                'Updates Win32 title bar, menu, status, and message fonts via SystemParametersInfo.',
                'Aktualisiert Win32-Titelleisten-, Menü-, Status- und Meldungsschriften über SystemParametersInfo.',
              ),
              value: state.applySystemFont,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(applySystemFont: v)),
            ),
            if (state.applySystemFont) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: DropdownButtonFormField<String>(
                  key: ValueKey('win-sys-font-${state.systemFontFamily}'),
                  initialValue: sysFonts.contains(state.systemFontFamily)
                      ? state.systemFontFamily
                      : '',
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: t('Classic Windows font', 'Klassische Windows-Schrift'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(t('Keep current font', 'Aktuelle Schrift behalten')),
                    ),
                    for (final f in sysFonts)
                      DropdownMenuItem(
                        value: f,
                        child: Text(f, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: busy
                      ? null
                      : (v) => onChanged(
                            state.copyWith(systemFontFamily: v ?? ''),
                          ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t("Classic Windows font size", "Klassische Windows-Schriftgröße")} · ${state.systemFontSizePt} pt',
                    ),
                    Slider(
                      value: state.systemFontSizePt.clamp(8, 18).toDouble(),
                      min: 8,
                      max: 18,
                      divisions: 10,
                      onChanged: busy
                          ? null
                          : (v) => (onPreviewChanged ?? onChanged)(
                              state.copyWith(systemFontSizePt: v.round()),
                            ),
                      onChangeEnd: busy
                          ? null
                          : (v) => onChanged(
                              state.copyWith(systemFontSizePt: v.round()),
                            ),
                    ),
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('win-apply-fonts-now'),
                    onPressed: busy ? null : onApplyNow,
                    icon: const Icon(Icons.check, size: 18),
                    label: Text(t('Apply current settings', 'Einstellungen jetzt anwenden')),
                  ),
                  OutlinedButton.icon(
                    onPressed: () =>
                        onOpenWindowsSettings(Uri.parse('ms-settings:colors')),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: Text(t('Windows Colors', 'Windows-Farben')),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => onOpenWindowsSettings(
                      Uri.parse('ms-settings:easeofaccess-display'),
                    ),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: Text(t('Windows Text Size', 'Windows-Textgröße')),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: SettingsMetrics.sectionGap),
        SettingsSection(
          key: const ValueKey('windows-theme-preview-options'),
          title: t('Preview', 'Vorschau'),
          children: [
            SettingsToggle(
              title: t(
                '3D flip to wallpaper on hover',
                'Beim Überfahren in 3D zum Hintergrund drehen',
              ),
              value: state.previewFlip3d,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(previewFlip3d: v)),
            ),
            SettingsToggle(
              title: t(
                'Auto-rotate big preview',
                'Große Vorschau automatisch drehen',
              ),
              value: state.previewBigAutoRotate,
              onChanged: busy
                  ? null
                  : (v) => onChanged(state.copyWith(previewBigAutoRotate: v)),
            ),
          ],
        ),
      ],
    );
  }
}
