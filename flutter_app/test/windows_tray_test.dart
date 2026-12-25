import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_tray.dart';

class _Store extends ManagedApps {
  _Store(super.root);
  @override
  String? installed(String repo) => 'v1.0.0';
}

void main() {
  late Directory root;
  late TrayHost host;
  final startup = <String>{};
  final errors = <String>[];
  bool failCommand = false;
  TrayHost create() => TrayHost(
    _Store(root),
    (a, b) => a,
    errors.add,
    () {},
    command: (repo, action) async {
      if (failCommand) return 2;
      if (action == 'enable') startup.add(repo);
      if (action == 'disable' || action == 'remove') startup.remove(repo);
      return startup.contains(repo) ? 1 : 0;
    },
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('settings-tray-');
    startup.clear();
    errors.clear();
    failCommand = false;
    host = create();
  });
  tearDown(() {
    host.dispose();
    root.deleteSync(recursive: true);
  });

  test('Sign-in is opt-in and restored separately for each app', () async {
    for (final repo in executables.keys) {
      await host.set(repo, true);
    }
    expect(host.startup, isEmpty);
    await host.signIn('mail', true);
    await host.signIn('chords', true);
    host.dispose();
    host = create();
    await host.start();
    expect(host.enabled, executables.keys.toSet());
    expect(host.startup, {'mail', 'chords'});
    await host.set('mail', false);
    expect(host.flag('mail').existsSync(), isFalse);
    expect(startup, {'chords'});
    expect(host.enabled, executables.keys.toSet()..remove('mail'));
  });
  test('First install observes removal from the tray menu', () async {
    root.deleteSync();
    await host.start();
    root.createSync();
    await host.set('mail', true);
    await host.signIn('mail', true);
    host.flag('mail').deleteSync();
    for (var i = 0; i < 50 && host.enabled.contains('mail'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    expect(host.enabled, isEmpty);
    expect(host.startup, isEmpty);
  }, skip: !Platform.isWindows);

  test('Worker failure rolls back only new preferences', () async {
    await host.set('mail', true);
    failCommand = true;
    await host.set('radio', true);
    await host.signIn('mail', true);
    expect(errors, hasLength(2));
    expect(host.startup, isEmpty);
    expect(host.flag('radio').existsSync(), isFalse);
    expect(host.flag('mail').existsSync(), isTrue);
  });
  testWidgets('Startup button and hint reflect the selected app', (
    tester,
  ) async {
    await host.set('mail', true);
    Future<void> render() => tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: TrayStartup(host: host, repo: 'mail', disabled: false),
        ),
      ),
    );
    await render();
    expect(find.textContaining('restarting Windows'), findsOneWidget);
    await tester.tap(find.text('Start at sign-in'));
    await render();
    expect(startup, {'mail'});
    await tester.tap(find.text('Disable startup'));
    await tester.pump();
    expect(startup, isEmpty);
    expect(host.enabled, {'mail'});
  });
}
