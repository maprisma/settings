import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_catalog.dart';
import 'package:maprisma_manager/windows_tray.dart';

class _Store extends ManagedApps {
  _Store(super.root);
  @override
  String? installed(String repo) => 'v1.0.0';
}

void main() {
  test('Tray radio options use saved identifiers, never stream URLs or command strings', () {
    final rows = favoriteOptions({
      'favorites': [
        {'uuid': 'ab-123', 'name': 'Station', 'customName': 'Morning & news'},
        {'stationuuid': '42', 'name': 'Jazz'},
        {'uuid': '--other command', 'name': 'bad'},
        {'uuid': 'http://example.org', 'name': 'bad'},
        null,
      ],
    });
    expect(rows, [
      (label: 'Morning & news', action: 'play-fav:ab-123'),
      (label: 'Jazz', action: 'play-fav:42'),
    ]);
    expect(trayLaunchArgs('radio', rows.first.action), [
      '--control',
      'play-fav:ab-123',
    ]);
    expect(trayLaunchArgs('radio', 'full'), ['--view', 'full']);
    expect(trayLaunchArgs('radio', 'widget'), ['--view', 'widget']);
    expect(trayLaunchArgs('radio', 'small'), ['--view', 'small']);
    expect(trayLaunchArgs('radio', 'play'), ['--control', 'play']);
    for (final cmd in [
      'pause',
      'close',
      'stop',
      'run-scheduled',
      'play-fav:bad arg',
    ]) {
      expect(trayLaunchArgs('radio', cmd), isNull);
    }
    expect(trayLaunchArgs('mail', 'play'), isNull);
  });
  testWidgets(
    'Each managed app opts in independently and persists the icon across restarts',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('settings-tray-');
      addTearDown(() => root.deleteSync(recursive: true));
      final bridge =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      bridge.setMockMethodCallHandler(trayChannel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'add' => true,
          'action' => 'ok',
          _ => null,
        };
      });
      addTearDown(() => bridge.setMockMethodCallHandler(trayChannel, null));
      TrayHost host() =>
          TrayHost(_Store(root), (a, b) => a, fail, () {}, () => false);
      final first = host();
      await first.start();
      expect(calls, isEmpty);
      for (final repo in windowsApps.keys) {
        await first.set(repo, true);
      }
      expect(first.enabled, windowsApps.keys.toSet());
      expect(
        calls.map((c) => c.arguments[0]).toSet().length,
        windowsApps.length,
      );
      await first.set('mail', false);
      first.dispose();
      final second = host();
      await second.start();
      expect(second.enabled, windowsApps.keys.toSet()..remove('mail'));
      await second.act('radio', 'pause');
      expect(calls.last.arguments, [second.id('radio'), 'pause']);
      await second.act('radio', 'close');
      expect(calls.last.arguments, [second.id('radio'), 'close']);
      await second.hide();
      expect(calls.last.method, 'hide');
      second.dispose();
    },
  );
}
