import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/skin.dart';
import 'package:maprisma_manager/theme.dart';
import 'package:maprisma_ui/settings.dart' show MaprismaStyleExtension;
import 'package:maprisma_ui/window_style.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'sidebar_scroll.dart';

/// ThemeData properties as text (`#hash` ids cut), for themes built twice:
/// appTheme's slider theme holds a fresh knob shape on every build.
Map<String, String> themeText(ThemeData t) => {
  for (final p in t.copyWith(extensions: const []).toDiagnosticsNode().getProperties())
    p.name!: '${p.value}'.replaceAll(RegExp(r'#[0-9a-f]{5}'), ''),
};

List<Color>? markList(ThemeData t) {
  final m = t.extension<MarkColors>();
  return m == null ? null : [m.running, m.update, m.fresh];
}

void main() {
  tearDown(() => configureLanguage('en'));

  // Adapter tests: palette, ids and the panel recipe are the kit's
  // (maprisma_ui 0.7.0, tested there against this app's old skin.dart); here
  // only Settings' own choices are pinned: its tweaks, its desktop colours,
  // labels via tr and its accent swatch.
  group('kit App Skins with the Settings tweaks', () {
    const colors = {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'};
    final bases = {
      'light': appTheme(Brightness.light, colors, 10),
      'dark square': appTheme(Brightness.dark, const {'background': '#101010', 'foreground': '#eeeeee', 'accent': '#3366ff'}, 0),
      'plain': appTheme(Brightness.light, const {}, 20),
      // No Corners: radius 12, control radius min(12, 8).
      'bare': ThemeData(useMaterial3: true),
    };

    test('applySkinToTheme is the kit applySkin with panel, errorContrast, styleBorder', () {
      for (final entry in bases.entries) {
        final base = entry.value;
        for (final radius in const <double?>[null, 6]) {
          for (final id in appSkins.skip(1)) {
            final kit = applySkin(
              base,
              id,
              radius: radius ?? base.extension<Corners>()?.radius ?? 12,
              controlRadius: base.extension<Corners>()?.control,
              tweaks: const SkinTweaks(recipe: SkinRecipe.panel, errorContrast: true, styleBorder: true),
            );
            final app = applySkinToTheme(base, id, radius: radius);
            final reason = '${entry.key} $id r=$radius';
            expect(app.copyWith(extensions: const []) == kit.copyWith(extensions: const []), isTrue, reason: reason);
            expect(app.extension<AppSkin>(), kit.extension<AppSkin>(), reason: reason);
            expect(app.extension<MaprismaStyleExtension>()?.borderColor, kit.extension<MaprismaStyleExtension>()?.borderColor, reason: reason);
            expect(app.extension<MaprismaStyleExtension>()?.borderWidth, kit.extension<MaprismaStyleExtension>()?.borderWidth, reason: reason);
            expect(app.extension<MaprismaStyleExtension>()?.radius, kit.extension<MaprismaStyleExtension>()?.radius, reason: reason);
          }
        }
      }
    });

    test('appTheme merges the skin desktop colours with selection mix 0.28', () {
      // red/green/orange/yellow are no skin colours: merged, they stay the desktop's.
      const desktop = {...colors, 'red': '#c01c28', 'green': '#26a269', 'orange': '#e66100', 'yellow': '#c88d00'};
      const other = {...colors, 'red': '#ff7b7b', 'green': '#8ff0a4', 'orange': '#ffbe6f', 'yellow': '#f9f06b'};
      for (final id in appSkins.skip(1)) {
        final merged = {...desktop, ...skinStyle(id)!.desktopColors(selectionMix: 0.28)};
        final app = appTheme(Brightness.light, desktop, 10, skin: id);
        final expected = applySkinToTheme(appTheme(Brightness.light, merged, 10), id);
        expect(themeText(app), themeText(expected), reason: id);
        expect(markList(app), markList(expected), reason: id);
        // The desktop's status colours reach the skinned theme (marks are contrast-adjusted, so compare two desktops).
        final changed = appTheme(Brightness.light, other, 10, skin: id);
        expect(app.colorScheme.error, isNot(changed.colorScheme.error), reason: id);
        final a = markList(app)!, b = markList(changed)!;
        for (var i = 0; i < 3; i++) {
          expect(a[i], isNot(b[i]), reason: '$id mark $i');
        }
      }
    });

    test('skin labels come from the app catalog', () {
      configureLanguage('de');
      expect(skinLabel('cozy', tr), 'Gemütlich');
      expect(skinLabel('native', tr), 'Nativ');
      expect(skinLabel('zen', tr), 'Zen');
    });
  });

  group('normalizeAppSkin, resolveAppSkin, and global skin', () {
    test('normalizeAppSkin defaults to follow and maps unknown values to native', () {
      expect(normalizeAppSkin(null), followSkin);
      expect(normalizeAppSkin(''), followSkin);
      expect(normalizeAppSkin('   '), followSkin);
      expect(normalizeAppSkin('follow'), followSkin);
      expect(normalizeAppSkin(' FOLLOW '), followSkin);
      for (final id in appSkins) {
        expect(normalizeAppSkin(id), id);
        expect(normalizeAppSkin(' ${id.toUpperCase()} '), id);
      }
      expect(normalizeAppSkin('unknown'), 'native');
    });

    test('resolveAppSkin follows globalSkin only when per-app skin is follow', () async {
      expect(resolveAppSkin(null, globalSkin: 'cozy'), 'cozy');
      expect(resolveAppSkin('follow', globalSkin: 'synthwave'), 'synthwave');
      expect(resolveAppSkin('follow', globalSkin: 'follow'), 'native');
      expect(resolveAppSkin('follow', globalSkin: 'unknown'), 'native');
      expect(resolveAppSkin('native', globalSkin: 'cozy'), 'native');
      expect(resolveAppSkin('terminal', globalSkin: 'cozy'), 'terminal');

      final tmp = Directory.systemTemp.createTempSync('global-skin-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final env = {'HOME': tmp.path, 'XDG_CONFIG_HOME': '${tmp.path}/config'};
      expect(chosenGlobalSkin(env), 'native');
      expect(resolveAppSkin('follow', env: env), 'native');
      await writeGlobalSkin('terminal', env);
      expect(chosenGlobalSkin(env), 'terminal');
      expect(resolveAppSkin('follow', env: env), 'terminal');
      expect(resolveAppSkin('disco', env: env), 'disco');
    });
  });

  group('applySkinToTheme and withWindowAlpha composition', () {
    test('native returns base theme untouched', () {
      final base = appTheme(Brightness.light, {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'}, 12);
      final themed = applySkinToTheme(base, 'native');
      expect(identical(themed, base), isTrue);
      expect(themed.colorScheme.surface, const Color(0xffeff1f5));
      expect(themed.extension<AppSkin>(), isNull);
    });

    test('non-native skin overrides palette, card border, and composes cleanly with withWindowAlpha', () {
      final base = appTheme(Brightness.light, {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'}, 10);
      final synth = skinStyle('synthwave')!;
      final themed = applySkinToTheme(base, 'synthwave', radius: 10);

      expect(themed.brightness, Brightness.dark);
      expect(themed.colorScheme.surface, synth.windowBg);
      expect(themed.colorScheme.onSurface, synth.foreground);
      expect(themed.colorScheme.primary, synth.accent);
      expect(themed.colorScheme.outlineVariant, synth.borderTint.withValues(alpha: 0.42));
      expect(themed.extension<AppSkin>()?.skin, 'synthwave');

      final shape = themed.cardTheme.shape! as RoundedRectangleBorder;
      expect(shape.side.color, synth.borderTint.withValues(alpha: 0.48));
      expect(shape.side.width, synth.borderWidth);
      expect(themed.cardTheme.color!.a, closeTo(1.0, 0.001));

      final glassy = withWindowAlpha(themed, glassyAlpha);
      expect(glassy.scaffoldBackgroundColor.a, closeTo(glassyAlpha, 0.001));
      expect(glassy.cardTheme.color!.a, closeTo((1 + glassyAlpha) / 2, 0.001));
      expect(glassy.colorScheme.surfaceContainer.a, closeTo((1 + glassyAlpha) / 2, 0.001));
      expect(glassy.colorScheme.primary, synth.accent);
    });
  });

  group('Settings page App skin control', () {
    testWidgets('shows App skin with swatches, switches live, and saves via settings.set', (tester) async {
      configureLanguage('en');
      final settings = <String, dynamic>{'language': 'en', 'corners': 'windows', 'skin': 'native', 'screenshot_key': true};
      final calls = <(String, Object?)>[];
      Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
        switch (method) {
          case 'settings.get':
            return {...settings};
          case 'settings.set':
            calls.add((params['key'] as String, params['value']));
            settings[params['key'] as String] = params['value'];
            return {...params};
          case 'desktop.look':
            return {'colors': {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'}};
          case 'apps.list':
            return {'apps': <Map<String, dynamic>>[], 'desktop': 'other'};
        }
        return {};
      }

      // 840 px: the default window plus the 40 px the sidebar grew in 0.17.3 (240 → 280 px), so the
      // Settings page's drop-downs keep the room they had (the test font is wider than a real one).
      tester.view.physicalSize = const Size(840, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ManagerApp(
        core: core,
        look: const {'colors': {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'}},
        settings: settings,
        checkOnStart: false,
        relook: null,
      ));
      await tester.pumpAndSettle();

      ThemeData currentTheme() => Theme.of(tester.element(find.byType(Scaffold).first));
      expect(currentTheme().colorScheme.surface, const Color(0xffeff1f5));

      await showNavEntry(tester, 'nav-settings');

      await tester.tap(find.byKey(const ValueKey('nav-settings')));
      await tester.pumpAndSettle();

      final skinRow = find.byKey(const ValueKey('settings-skin'));
      expect(skinRow, findsOneWidget);
      final skinDropdown = find.descendant(of: skinRow, matching: find.byType(DropdownButton<String>));
      await tester.tap(skinDropdown);
      await tester.pumpAndSettle();

      for (final label in ['Follow Maprisma', 'Native', 'Synthwave', 'Cozy', 'Terminal', 'Disco', 'Zen']) {
        expect(find.text(label), findsWidgets);
      }
      // Each non-native skin has its accent as the swatch dot.
      for (final id in appSkins.skip(1)) {
        expect(
          find.byWidgetPredicate((w) => w is Container && w.decoration == BoxDecoration(color: skinStyle(id)!.accent, shape: BoxShape.circle)),
          findsWidgets,
          reason: id,
        );
      }

      await tester.tap(find.text('Synthwave').last);
      await tester.pumpAndSettle();

      expect(calls, contains(('skin', 'synthwave')));
      expect(currentTheme().colorScheme.surface, const Color(0xff130924));
      expect(currentTheme().colorScheme.primary, const Color(0xffff2e93));

      await tester.tap(skinDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Follow Maprisma').last);
      await tester.pumpAndSettle();

      expect(calls, contains(('skin', 'follow')));

      await tester.tap(skinDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Native').last);
      await tester.pumpAndSettle();

      expect(calls, contains(('skin', 'native')));
      expect(currentTheme().colorScheme.surface, const Color(0xffeff1f5));

      final globalSkinRow = find.byKey(const ValueKey('settings-global-skin'));
      expect(globalSkinRow, findsOneWidget);
      final globalDropdown = find.descendant(of: globalSkinRow, matching: find.byType(DropdownButton<String>));
      expect(tester.widget<DropdownButton<String>>(globalDropdown).value, chosenGlobalSkin());
      await tester.tap(globalDropdown);
      await tester.pumpAndSettle();

      for (final label in ['Native', 'Synthwave', 'Cozy', 'Terminal', 'Disco', 'Zen']) {
        expect(find.text(label), findsWidgets);
      }
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
    });
  });
}
