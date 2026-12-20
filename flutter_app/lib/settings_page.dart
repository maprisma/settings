import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf, currentLanguage, languageNames, systemLanguage;
import 'package:maprisma_ui/settings.dart';
import 'package:maprisma_ui/update.dart';
import 'package:maprisma_ui/window_style.dart';

import 'core_call.dart';
import 'skin.dart';
import 'theme.dart';

/// The Manager's own settings (they were the toolbar's Language and Settings menus): language,
/// corners and F12 (Let AI do the updates and the helper are on the AI page).
class ManagerSettingsPage extends StatefulWidget {
  const ManagerSettingsPage({
    super.key,
    required this.core,
    required this.languageSetting,
    required this.cornersSetting,
    this.skinSetting = followSkin,
    required this.screenshotKey,
    this.compatBackground = true,
    this.onLanguageChanged,
    this.onSettingsChanged,
    this.onResetSidebar,
    this.onApplySidebarPreset,
    this.updater,
  });
  final CoreCall core;
  final String languageSetting, cornersSetting, skinSetting;
  final bool screenshotKey;
  final bool compatBackground;
  final Future<void> Function()? onLanguageChanged, onSettingsChanged;

  /// Settings › Sidebar: the default groups and order back.
  final VoidCallback? onResetSidebar;
  final ValueChanged<String>? onApplySidebarPreset;
  final Updater? updater;
  @override
  State<ManagerSettingsPage> createState() => ManagerSettingsPageState();
}

class ManagerSettingsPageState extends State<ManagerSettingsPage> {
  String windowStyle = chosenWindowStyle();
  bool checkingCompat = false;

  Future<void> _checkCompatNow() async {
    if (checkingCompat) return;
    setState(() => checkingCompat = true);
    try {
      final r = await widget.core('compat.check', {'force': true});
      final findings = [
        for (final f in (r['findings'] as List?) ?? const [])
          if (f is Map && (f['severity'] == 'warning' || f['severity'] == 'breaking')) f,
      ];
      if (!mounted) return;
      _tell(findings.isEmpty
          ? tr('All installed Maprisma apps look compatible with this desktop.')
          : trf('{0} compatibility hint(s) found. Check Maprisma Apps for details.', [findings.length]));
    } on Object {
      if (mounted) _tell(tr('Compatibility check failed.'));
    } finally {
      if (mounted) setState(() => checkingCompat = false);
    }
  }

  /// Settings › App windows: written to the file all Maprisma apps read.
  Future<void> _windowStyle(String value) async {
    try {
      await writeWindowsSetting('style', value);
      WindowStyleWatcher.refreshAll();
      if (mounted) setState(() => windowStyle = value);
    } on Object {
      if (mounted) _tell(tr('Could not save the setting.'));
    }
  }

  /// Settings › All Maprisma apps: written to the file all Maprisma apps read.
  Future<void> _globalSkin(String value) async {
    try {
      await writeGlobalSkin(value);
      GlobalSkinWatcher.refreshAll();
      if (mounted) setState(() {});
    } on Object {
      if (mounted) _tell(tr('Could not save the setting.'));
    }
  }

  void _tell(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _set(String key, Object? value) async {
    try {
      await widget.core('settings.set', {'key': key, 'value': value});
      await widget.onSettingsChanged?.call();
    } on Object {
      if (mounted) _tell(tr('Could not save the setting.'));
    }
  }

  Future<void> _language(String value) async {
    try {
      await widget.core('settings.language', {'language': value});
      await widget.onLanguageChanged?.call();
    } on Object {
      if (mounted) _tell(tr('Could not save the language setting.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsPage(
      title: tr('Settings'),
      children: [
        SettingsSection(
          title: tr('Window'),
          children: [
            SettingsChoice<String>(
              key: const ValueKey('settings-language'),
              title: tr('Language'),
              value: widget.languageSetting,
              choices: [
                ('auto', trf('System ({0})', [languageNames[systemLanguage(Platform.environment)]])),
                for (final e in languageNames.entries) (e.key, e.value),
              ],
              onChanged: _language,
            ),
            SettingsChoice<String>(
              key: const ValueKey('settings-corners'),
              title: tr('Corners'),
              value: widget.cornersSetting,
              choices: [
                ('windows', tr('Like windows')),
                ('slight', trf('Slightly rounded ({0} px)', [slightRadius])),
                ('rounded', trf('Rounded ({0} px)', [roundedRadius])),
                ('square', tr('Square')),
              ],
              onChanged: (v) => _set('corners', v),
            ),
            SettingsChoice<String>(
              key: const ValueKey('settings-skin'),
              title: tr('App skin'),
              description: tr('Visual accent for cards and borders; Follow Maprisma uses the global skin below, Native keeps your desktop theme untouched.'),
              value: normalizeAppSkin(widget.skinSetting),
              choices: [for (final s in perAppSkins) (s, skinLabel(s, tr))],
              swatch: (s) => skinStyle(s)?.accent,
              onChanged: (v) => _set(skinKey, v),
            ),
            SettingsChoice<String>(
              key: const ValueKey('settings-global-skin'),
              title: tr('All Maprisma apps'),
              description: tr('Default skin for every Maprisma app set to Follow Maprisma; Native keeps your desktop theme untouched.'),
              value: chosenGlobalSkin(),
              choices: [for (final s in appSkins) (s, skinLabel(s, tr))],
              swatch: (s) => skinStyle(s)?.accent,
              onChanged: _globalSkin,
            ),
            SettingsToggle(
              key: const ValueKey('settings-screenshot-key'),
              title: tr('F12 saves a screenshot'),
              description: tr('A picture of this window goes to ~/Pictures/Maprisma Settings; then you can add a note about what is wrong, saved next to it.'),
              value: widget.screenshotKey,
              onChanged: (v) => _set('screenshot_key', v),
            ),
            SettingsChoice<String>(
              key: const ValueKey('settings-window-style'),
              title: tr('App windows'),
              description: tr('For all Maprisma apps: see-through windows, blurred behind where the desktop blurs (Glassy). Follow the desktop uses Omarchy\'s window style, elsewhere Glassy while Maprisma Theme has blur on.'),
              value: windowStyle,
              choices: windowStyleChoices(tr),
              onChanged: _windowStyle,
            ),
          ],
        ),
        if (widget.onResetSidebar != null)
          SettingsSection(
            title: tr('Sidebar'),
            children: [
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                title: Text(tr('Groups and order of the pages')),
                subtitle: Text(tr('Drag pages and groups in the sidebar; right-click or ⋮ to name, fold, move or delete a group. Reset groups the pages by topic again.')),
                trailing: OutlinedButton(
                  key: const ValueKey('settings-sidebar-reset'),
                  onPressed: () {
                    widget.onResetSidebar!();
                    _tell(tr('The sidebar is back to its default groups and order.'));
                  },
                  child: Text(tr('Reset to default')),
                ),
              ),
              if (widget.onApplySidebarPreset != null)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  title: Text(tr('Sidebar preset')),
                  subtitle: Text(tr('Everyday hides advanced pages; Power User shows all available pages.')),
                  trailing: Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(
                        key: const ValueKey('settings-sidebar-everyday'),
                        onPressed: () {
                          widget.onApplySidebarPreset!('everyday');
                          _tell(tr('Everyday sidebar applied.'));
                        },
                        child: Text(tr('Everyday')),
                      ),
                      OutlinedButton(
                        key: const ValueKey('settings-sidebar-power'),
                        onPressed: () {
                          widget.onApplySidebarPreset!('power');
                          _tell(tr('Power User sidebar applied.'));
                        },
                        child: Text(tr('Power User')),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        SettingsSection(
          title: tr('Desktop compatibility'),
          children: [
            SettingsToggle(
              key: const ValueKey('settings-compat-background'),
              title: tr('Check compatibility in the background'),
              description: tr('Checks installed Maprisma apps after desktop or system upgrades and fetches compatibility advisories from maprisma.com.'),
              value: widget.compatBackground,
              onChanged: (v) => _set('compat_background', v),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
              title: Text(tr('Check installed Maprisma apps now')),
              subtitle: Text(tr('Checks desktop versions, shared libraries, and published compatibility hints.')),
              trailing: OutlinedButton(
                key: const ValueKey('settings-compat-check-now'),
                onPressed: checkingCompat ? null : _checkCompatNow,
                child: Text(checkingCompat ? tr('Checking…') : tr('Check now')),
              ),
            ),
          ],
        ),
        if (widget.updater != null)
          UpdateSettingsSection(
            updater: widget.updater!,
            language: currentLanguage,
          ),
      ],
    );
  }
}
