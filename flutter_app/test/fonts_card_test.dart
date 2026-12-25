// The Appearance page's fonts, text size, rendering, CJK, cursor and text colour groups against
// the core with fake tools (the core tests' fakes) in a temporary HOME: the rows each desktop
// has, a font picked with Undo, a typed colour, an inline error. Never the real gsettings,
// omarchy, hyprctl or configs.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/core_call.dart';
import 'package:maprisma_manager/fonts_card.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;

import '../../packages/maprisma_manager_core/test/fakes.dart';
import '../../packages/maprisma_manager_core/test/support.dart';
import 'page_shots.dart';

void main() {
  group('Linux desktop', _desktopTests,
      skip: Platform.isWindows ? 'Requires POSIX shell, chmod and symlinks' : false);
}

void _desktopTests() {
  late World w;
  setUpAll(loadShotFonts);
  setUp(() {
    configureLanguage('en');
    w = World.create();
    w.fake('setsid', r'exec "$@"');
  });
  tearDown(() => w.dispose());

  List<String> log(String n) {
    final f = File(p.join(w.home, n));
    return f.existsSync() ? f.readAsLinesSync() : const [];
  }

  CoreCall call(CoreService core) {
    final inner = inProcess(core);
    return (m, [params = const {}]) async {
      final r = await Zone.root.run(() => inner(m, params).then<Object>((v) => v, onError: (Object e) => _Failed(e)));
      if (r is _Failed) throw r.error;
      return r as Map<String, dynamic>;
    };
  }

  Future<void> settle(WidgetTester tester, [int rounds = 6]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> show(WidgetTester tester, String desktop) async {
    tester.view.physicalSize = const Size(1000, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final core = w.core(desktop: desktop);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: FontsCard(core: call(core), themeButton: const Text('theme-button')))),
    ));
    await settle(tester);
    await saveShot(tester, 'appearance-fonts-${desktop.toLowerCase()}');
  }

  testWidgets('Omarchy: every group; a monospace font picked with Undo; the shell text colour; an inline error', (tester) async {
    fakeAppearance(w, omarchy: true);
    w.writeFile(p.join(w.home, '.config/hypr/hyprland.lua'), 'require("default.hypr.omarchy")\n');
    await show(tester, 'Hyprland');
    for (final t in ['Fonts', 'Text size', 'Text rendering', 'Chinese, Japanese and Korean', 'Cursor', 'Text colour']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.byKey(const ValueKey('text-omarchy')), findsOneWidget);
    expect(find.byKey(const ValueKey('font-nerd')), findsOneWidget);
    expect(find.byKey(const ValueKey('font-monospace-size')), findsNothing, reason: 'Omarchy: the size is under Text size');
    expect(find.text('Shell text colour (Omarchy)'), findsOneWidget);
    expect(find.text('theme-button'), findsOneWidget);
    // the preview line is drawn in the chosen family
    expect(tester.widget<Text>(find.byKey(const ValueKey('font-preview-monospace'))).style?.fontFamily, 'JetBrainsMono Nerd Font');

    await tester.tap(find.byKey(const ValueKey('font-monospace-pick')));
    await settle(tester, 2);
    await tester.tap(find.byKey(const ValueKey('pick-Hack')));
    await settle(tester);
    expect(log('omarchy.log'), contains('font set Hack'));
    expect(tester.widget<Text>(find.byKey(const ValueKey('font-preview-monospace'))).style?.fontFamily, 'Hack');
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(log('omarchy.log').where((l) => l.startsWith('font set')).last, 'font set JetBrainsMono Nerd Font');

    await tester.enterText(find.byKey(const ValueKey('colour-field')), '#33CC99');
    await tester.tap(find.byKey(const ValueKey('colour-apply')));
    await settle(tester);
    expect(File(p.join(w.home, '.config/omarchy/shell.toml')).readAsStringSync(), contains('[bar]\ntext = "#33cc99" # maprisma-settings'));

    await tester.enterText(find.byKey(const ValueKey('cursor-size-custom')), 'huge');
    await tester.tap(find.byKey(const ValueKey('cursor-size-apply')));
    await settle(tester, 2);
    expect(find.text('A number from 16 to 128'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('GNOME: fonts with sizes and a document font, scaling, rendering, cursor; no Omarchy rows', (tester) async {
    fakeAppearance(w);
    await show(tester, 'GNOME');
    expect(find.byKey(const ValueKey('font-document')), findsOneWidget);
    expect(find.byKey(const ValueKey('font-interface-size')), findsOneWidget);
    expect(find.byKey(const ValueKey('text-scale')), findsOneWidget);
    expect(find.byKey(const ValueKey('text-omarchy')), findsNothing);
    expect(find.byKey(const ValueKey('cjk-card')), findsNothing);
    expect(find.byKey(const ValueKey('font-nerd')), findsNothing);
    expect(find.text('Shell text colour (Omarchy)'), findsNothing);
    expect(find.text('Text colours come from your theme'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('rendering-antialias')), matching: find.byType(DropdownButton<String>)));
    await settle(tester, 2);
    await tester.tap(find.text('Subpixel (LCD)').last);
    await settle(tester);
    expect(log('gsettings.log'), contains("set font-antialiasing 'rgba'"));
    expect(File(p.join(w.home, '.config/fontconfig/conf.d/80-maprisma-settings-rendering.conf')).existsSync(), isTrue);
    await tester.tap(find.byKey(const ValueKey('appearance-reset-rendering')));
    await settle(tester);
    expect(File(p.join(w.home, '.config/fontconfig/conf.d/80-maprisma-settings-rendering.conf')).existsSync(), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a typed NaN or Infinity is refused in the card; a failure that is no ServiceError never leaves it busy', (tester) async {
    fakeAppearance(w);
    tester.view.physicalSize = const Size(1000, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final inner = call(w.core(desktop: 'GNOME'));
    final sent = <Object?>[];
    var fail = false;
    Future<Map<String, dynamic>> core(String m, [Map<String, dynamic> params = const {}]) {
      if (m == 'appearance.set') {
        sent.add(params['value']);
        if (fail) return Future.error(StateError('not JSON'));
      }
      return inner(m, params);
    }

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: FontsCard(core: core))),
    ));
    await settle(tester);
    for (final bad in ['NaN', 'Infinity', '-inf']) {
      await tester.enterText(find.byKey(const ValueKey('text-scale-custom')), bad);
      await tester.tap(find.byKey(const ValueKey('text-scale-apply')));
      await settle(tester, 2);
      expect(find.text('A number from 50 to 300'), findsOneWidget, reason: bad);
    }
    expect(sent, isEmpty);
    fail = true;
    await tester.enterText(find.byKey(const ValueKey('text-scale-custom')), '120');
    await tester.tap(find.byKey(const ValueKey('text-scale-apply')));
    await settle(tester);
    expect(sent, [1.2]);
    expect(find.textContaining('not JSON'), findsOneWidget);
    // not stuck: the button works again
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('text-scale-apply'))).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('COSMIC: interface and monospace families only (no sizes, no cursor, no scaling)', (tester) async {
    fakeAppearance(w);
    await show(tester, 'COSMIC');
    expect(find.byKey(const ValueKey('font-interface')), findsOneWidget);
    expect(find.byKey(const ValueKey('font-interface-size')), findsNothing);
    expect(find.byKey(const ValueKey('font-document')), findsNothing);
    expect(find.byKey(const ValueKey('cursor-card')), findsNothing);
    expect(find.byKey(const ValueKey('text-card')), findsNothing);
    expect(find.byKey(const ValueKey('rendering-card')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

final class _Failed {
  _Failed(this.error);
  final Object error;
}
