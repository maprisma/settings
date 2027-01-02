// The sidebar's desktop pages on Hyprland against fake tools (the core tests' fakes), and on
// COSMIC and KDE (only the link to their own settings). With MAPRISMA_SHOTS=<folder> it saves a
// PNG of every page.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/core_call.dart';
import 'package:maprisma_manager/flip_picture.dart';
import 'package:maprisma_manager/jobs_model.dart';
import 'package:maprisma_manager/network_page.dart' show formatConnectionsMarkdown;
import 'package:maprisma_ui/settings.dart';
import 'package:maprisma_manager/theme_page.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;

import '../../packages/maprisma_manager_core/test/fakes.dart';
import '../../packages/maprisma_manager_core/test/support.dart';
import 'page_shots.dart';

const _dark = {'background': '#1a2234', 'foreground': '#cdd6ee', 'accent': '#4dd6c8', 'muted': '#a0a9c0'};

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
    fakePactl(w);
    fakeHypr(w);
    fakeNmcli(w);
    fakeNetTools(w);
    fakeBluetoothctl(w);
    fakeSystem(w);
    w.writeFile(p.join(w.root, 'etc/os-release'), 'PRETTY_NAME="CachyOS Linux"\n');
    w.writeFile(p.join(w.proc, 'meminfo'), 'MemTotal:       65536000 kB\n');
    w.fake('cosmic-settings', r'echo "$*" >> "$HOME/cosmic.log"');
    w.fake('systemsettings', r'echo "$*" >> "$HOME/kde.log"');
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

  Future<void> open(WidgetTester tester, String desktop) async {
    tester.view.physicalSize = const Size(1000, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final core = w.core(desktop: desktop, extra: {'XDG_DATA_DIRS': '/usr/share', 'XDG_SESSION_TYPE': 'wayland'});
    final jobs = JobsModel(call(core), every: const Duration(milliseconds: 200));
    addTearDown(jobs.dispose);
    await tester.pumpWidget(ManagerApp(core: call(core), look: const {'colors': _dark}, checkOnStart: false, relook: null, jobs: jobs, screenshots: p.join(w.dir, 'shots')));
    await settle(tester);
  }

  Future<void> nav(WidgetTester tester, String page) async {
    await tester.ensureVisible(find.byKey(ValueKey('nav-$page')));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('nav-$page')));
    await settle(tester, 12);
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (shotsDir != null) await saveShot(tester, name);
  }

  Future<void> choose(WidgetTester tester, String key, String label) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pump();
    await tester.tap(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(DropdownButton<String>)));
    await settle(tester, 2);
    await tester.tap(find.text(label).last);
    await settle(tester);
  }

  testWidgets('Hyprland: Sound sets the output device and mutes', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'sound');
    expect(find.text('Output volume'), findsOneWidget);
    expect(find.text('Google Chrome'), findsOneWidget);
    expect(find.text('Device profiles'), findsOneWidget);
    await shot(tester, 'page-sound');
    await choose(tester, 'sink-device', 'USB Audio Speakers');
    await tester.tap(find.byKey(const ValueKey('sink-mute')));
    await settle(tester);
    expect(log('pactl.log'), ['set-default-sink speakers', 'set-sink-mute @DEFAULT_SINK@ 1']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Displays changes the scale, Revert undoes it; Keep keeps it', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'displays');
    expect(find.text('LG TV (HDMI-A-1)'), findsOneWidget);
    expect(find.text('Dell (DP-1)'), findsOneWidget);
    await shot(tester, 'page-displays');
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('display-scale-HDMI-A-1')), matching: find.byType(DropdownButton<double>)));
    await settle(tester, 2);
    await tester.tap(find.text('150 %').last);
    await settle(tester);
    expect(find.text('Keep these display settings?'), findsOneWidget);
    await shot(tester, 'page-displays-keep');
    final lua = File(p.join(w.home, '.config/hypr/hypr-manager.lua'));
    expect(lua.readAsStringSync(), contains('scale = 1.5'));
    await tester.tap(find.byKey(const ValueKey('display-revert')));
    await settle(tester);
    expect(lua.readAsStringSync(), isNot(contains('HDMI-A-1')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Input devices writes the layout and the Caps Lock key', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'input');
    expect(find.text('Input sources'), findsOneWidget);
    expect(find.text('Touchpad'), findsNothing);
    await shot(tester, 'page-input');
    await choose(tester, 'input-caps', 'Escape');
    final lua = File(p.join(w.home, '.config/hypr/hypr-manager.lua')).readAsStringSync();
    expect(lua, contains('kb_options = "caps:escape"'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Network lists known and visible networks; a password connects', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'network');
    expect(find.text('Home:Net'), findsOneWidget);
    expect(find.text('Neighbour'), findsOneWidget);
    expect(find.text('Wired connection 1'), findsOneWidget);
    expect(find.text('Work'), findsOneWidget);
    await shot(tester, 'page-network');
    await tester.tap(find.byKey(const ValueKey('visible-Neighbour')));
    await settle(tester, 2);
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'secret-pass-123');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wifi-connect')));
    await settle(tester);
    expect(log('nmcli.log'), contains('passwd-file: 802-11-wireless-security.psk:secret-pass-123'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Network Connect on known Wi-Fi prompts for password on auth failure and retries', (tester) async {
    w.writeFile(p.join(w.home, 'home-down'), '');
    w.writeFile(p.join(w.home, 'expected-psk'), 'right-pass-99');
    await open(tester, 'Hyprland');
    await nav(tester, 'network');
    final homeRow = find.byKey(const ValueKey('known-$uuidHome'));
    expect(find.descendant(of: homeRow, matching: find.text('Connect')), findsOneWidget);
    await tester.tap(find.descendant(of: homeRow, matching: find.text('Connect')));
    await settle(tester);
    // Saved password failed: password dialog opens with explanation.
    expect(find.byKey(const ValueKey('wifi-password')), findsOneWidget);
    expect(find.text('The saved password did not work. Enter a new password.'), findsOneWidget);
    // Wrong password re-opens the dialog with a retry note.
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'wrong-pass-11');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wifi-connect')));
    await settle(tester);
    expect(find.byKey(const ValueKey('wifi-password')), findsOneWidget);
    expect(find.text('Wrong password. Try again.'), findsOneWidget);
    // Correct password connects and closes the dialog.
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'right-pass-99');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wifi-connect')));
    await settle(tester);
    expect(find.byKey(const ValueKey('wifi-password')), findsNothing);
    expect(find.text('Connected to Home:Net'), findsOneWidget);
    final calls = log('nmcli.log');
    expect(calls.any((l) => l.startsWith('connection modify uuid $uuidHome ')), isTrue);
    expect(calls, contains('passwd-file: 802-11-wireless-security.psk:right-pass-99'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Network Change password menu opens dialog and updates known Wi-Fi', (tester) async {
    w.writeFile(p.join(w.home, 'expected-psk'), 'fresh-pass-42');
    await open(tester, 'Hyprland');
    await nav(tester, 'network');
    await tester.tap(find.byKey(const ValueKey('known-menu-$uuidHome')));
    await settle(tester, 2);
    expect(find.text('Change password'), findsOneWidget);
    await tester.tap(find.text('Change password'));
    await settle(tester, 2);
    expect(find.text('Change password for Home:Net'), findsOneWidget);
    expect(find.byKey(const ValueKey('wifi-password')), findsOneWidget);
    // 32 'ä' chars = 64 UTF-8 bytes (> 63 byte limit): Connect stays disabled.
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'ä' * 32);
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('wifi-connect'))).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'fresh-pass-42');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wifi-connect')));
    await settle(tester);
    expect(find.byKey(const ValueKey('wifi-password')), findsNothing);
    expect(find.text('Connected to Home:Net'), findsOneWidget);
    final calls = log('nmcli.log');
    expect(calls.any((l) => l.startsWith('connection modify uuid $uuidHome ')), isTrue);
    expect(calls, contains('passwd-file: 802-11-wireless-security.psk:fresh-pass-42'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Network wrong password on visible Wi-Fi re-opens password dialog with error note', (tester) async {
    w.writeFile(p.join(w.home, 'expected-psk'), 'neighbour-ok-1');
    await open(tester, 'Hyprland');
    await nav(tester, 'network');
    await tester.tap(find.byKey(const ValueKey('visible-Neighbour')));
    await settle(tester, 2);
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'wrong-pass-11');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wifi-connect')));
    await settle(tester);
    expect(find.byKey(const ValueKey('wifi-password')), findsOneWidget);
    expect(find.text('Wrong password. Try again.'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'neighbour-ok-1');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wifi-connect')));
    await settle(tester);
    expect(find.byKey(const ValueKey('wifi-password')), findsNothing);
    expect(find.text('Connected to Neighbour'), findsOneWidget);
    expect(log('nmcli.log'), contains('passwd-file: 802-11-wireless-security.psk:neighbour-ok-1'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Network open Wi-Fi requiring password opens dialog with note', (tester) async {
    w.writeFile(p.join(w.home, 'fail-open'), '');
    w.writeFile(p.join(w.home, 'expected-psk'), 'cafe-secret-8');
    await open(tester, 'Hyprland');
    await nav(tester, 'network');
    await tester.tap(find.byKey(const ValueKey('visible-Cafe')));
    await settle(tester);
    expect(find.byKey(const ValueKey('wifi-password')), findsOneWidget);
    expect(find.text('This network requires a password.'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('wifi-password')), 'cafe-secret-8');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wifi-connect')));
    await settle(tester);
    expect(find.byKey(const ValueKey('wifi-password')), findsNothing);
    expect(find.text('Connected to Cafe'), findsOneWidget);
    expect(log('nmcli.log'), contains('passwd-file: 802-11-wireless-security.psk:cafe-secret-8'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Network LAN Devices tab shows connection summary, filters, expands and copies IP', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'network');
    // Default tab is Wi-Fi & Connections.
    expect(find.byKey(const ValueKey('wifi-on')), findsOneWidget);

    // Switch to LAN Devices tab.
    await tester.tap(find.byKey(const ValueKey('network-tab-devices')));
    await settle(tester);
    expect(find.text('FRITZ!Box 7690'), findsOneWidget);
    expect(find.textContaining('6 GHz'), findsOneWidget);
    expect(find.textContaining('90 % (-55 dBm)'), findsOneWidget);
    expect(find.byKey(const ValueKey('device-192.168.178.1')), findsOneWidget);
    expect(find.byKey(const ValueKey('device-192.168.178.50')), findsOneWidget);
    expect(find.byKey(const ValueKey('device-192.168.178.80')), findsOneWidget);
    await shot(tester, 'page-network-devices');

    // Online only hides the STALE device (192.168.178.80).
    await tester.tap(find.byKey(const ValueKey('devices-online-only')));
    await tester.pump();
    expect(find.byKey(const ValueKey('device-192.168.178.80')), findsNothing);
    expect(find.byKey(const ValueKey('device-192.168.178.50')), findsOneWidget);

    // Search for a non-existent device shows empty message exactly once (U1).
    await tester.enterText(find.byKey(const ValueKey('devices-search')), 'no-such-device-xyz');
    await tester.pump();
    expect(find.text('No devices match the current filter.'), findsOneWidget);

    // Search narrows to Hue/Signify.
    await tester.enterText(find.byKey(const ValueKey('devices-search')), 'Hue');
    await tester.pump();
    expect(find.byKey(const ValueKey('device-192.168.178.50')), findsOneWidget);
    expect(find.byKey(const ValueKey('device-192.168.178.1')), findsNothing);

    // Tap expands device details showing MAC & state.
    await tester.tap(find.byKey(const ValueKey('device-192.168.178.50')));
    await tester.pump();
    expect(find.textContaining('00:17:88:11:22:33'), findsOneWidget);

    // Copy IP triggers snackbar.
    await tester.tap(find.byKey(const ValueKey('device-copy-192.168.178.50')));
    await settle(tester, 2);
    expect(find.text('Copied 192.168.178.50'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Network Monitor tab filters connections, switches By app / Interfaces, pauses and copies table', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'network');

    await tester.tap(find.byKey(const ValueKey('network-tab-monitor')));
    await settle(tester);

    expect(find.text('3 active · 2 listening · 2 external · 5 total'), findsOneWidget);
    expect(find.text('Showing 5 of 5 connections'), findsOneWidget);
    await shot(tester, 'page-network-monitor');

    // Protocol filter: UDP (2 connections: systemd-resolved DNS + firefox QUIC).
    await tester.tap(find.byKey(const ValueKey('monitor-proto-udp')));
    await tester.pump();
    expect(find.text('Showing 2 of 5 connections'), findsOneWidget);
    expect(find.text('QUIC'), findsOneWidget);

    // Clear filters brings all 5 back.
    await tester.tap(find.byKey(const ValueKey('monitor-clear-filters')));
    await tester.pump();
    expect(find.text('Showing 5 of 5 connections'), findsOneWidget);

    // Scope filter: Listening (U3: sshd LISTEN + systemd-resolved wildcard UDP UNCONN = 2).
    await tester.tap(find.byKey(const ValueKey('monitor-scope-listening')));
    await tester.pump();
    expect(find.text('Showing 2 of 5 connections'), findsOneWidget);
    expect(find.text('sshd'), findsOneWidget);

    // Scope filter: Local (S1: only real loopback 127.0.0.53, NOT 0.0.0.0 wildcard sshd!).
    await tester.tap(find.byKey(const ValueKey('monitor-scope-loopback')));
    await tester.pump();
    expect(find.text('Showing 1 of 5 connections'), findsOneWidget);
    expect(find.text('systemd-resolved'), findsOneWidget);
    expect(find.text('sshd'), findsNothing);

    // Clear and search for omamail.
    await tester.tap(find.byKey(const ValueKey('monitor-clear-filters')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('monitor-search')), 'omamail');
    await tester.pump();
    expect(find.text('Showing 1 of 5 connections'), findsOneWidget);
    expect(find.text('IMAPS'), findsOneWidget);

    // Pause / Resume toggle.
    await tester.tap(find.byKey(const ValueKey('monitor-pause')));
    await tester.pump();
    expect(find.text('Paused'), findsOneWidget);
    expect(find.text('Resume'), findsOneWidget);

    // Copy Markdown table.
    await tester.tap(find.byKey(const ValueKey('monitor-copy-table')));
    await settle(tester, 2);
    expect(find.text('Copied table to clipboard'), findsOneWidget);

    // Clear search, switch to By app, tap firefox -> exact app filter chip + 2 connections (B2).
    await tester.tap(find.byKey(const ValueKey('monitor-clear-filters')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('monitor-view-apps')));
    await tester.pump();
    expect(find.byKey(const ValueKey('monitor-app-firefox')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('monitor-app-firefox')));
    await tester.pump();
    expect(find.byKey(const ValueKey('monitor-app-filter-chip')), findsOneWidget);
    expect(find.text('App: firefox'), findsOneWidget);
    expect(find.text('Showing 2 of 5 connections'), findsOneWidget);

    // Switch to Interfaces sub-view and verify interface + DNS servers.
    await tester.tap(find.byKey(const ValueKey('monitor-view-interfaces')));
    await tester.pump();
    expect(find.byKey(const ValueKey('monitor-iface-wlan0')), findsOneWidget);
    expect(find.text('DNS servers'), findsOneWidget);
    expect(find.byKey(const ValueKey('monitor-dns-192.168.178.1')), findsOneWidget);
    expect(find.byKey(const ValueKey('monitor-dns-1.1.1.1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Network Monitor: duplicate udp 0.0.0.0:5353 sockets render without duplicate key crash & exact system filter works', (tester) async {
    w.writeFile(
      p.join(w.home, 'ss.out'),
      'Netid State     Recv-Q Send-Q Local Address:Port            Peer Address:Port Process\n'
      'udp   UNCONN    0      0      0.0.0.0:5353                  0.0.0.0:*         users:(("avahi-daemon",pid=501,fd=12))\n'
      'udp   UNCONN    0      0      0.0.0.0:5353                  0.0.0.0:*         users:(("systemd-resolved",pid=502,fd=13))\n'
      'udp   UNCONN    0      0      0.0.0.0:5353                  0.0.0.0:*\n',
    );
    await open(tester, 'Hyprland');
    await nav(tester, 'network');
    await tester.tap(find.byKey(const ValueKey('network-tab-monitor')));
    await settle(tester);
    expect(find.text('Showing 3 of 3 connections'), findsOneWidget);

    // B2: tapping "system" in By app filters ONLY to empty-process sockets (1), NOT "systemd-resolved"!
    await tester.tap(find.byKey(const ValueKey('monitor-view-apps')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('monitor-app-system')));
    await tester.pump();
    expect(find.byKey(const ValueKey('monitor-app-filter-chip')), findsOneWidget);
    expect(find.text('Showing 1 of 3 connections'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // S4: Markdown export escapes injection syntax cleanly.
    final md = formatConnectionsMarkdown([
      {
        'process': '[click](https://evil.test)|`cmd`*_x_\\\nnext',
        'proto': 'tcp',
        'state': 'ESTABLISHED',
        'localIp': '192.168.1.2',
        'localPort': 50000,
        'remoteIp': '1.1.1.1',
        'remotePort': 443,
        'service': 'HTTPS',
        'scope': 'external',
      },
    ]);
    expect(md, contains(r'\[click\]\(https://evil.test\) \`cmd\`\*\_x\_\\ next'));
    expect(md.split('\n').where((l) => l.isNotEmpty).length, 3);
  });

  testWidgets('COSMIC: Network page keeps native card and exposes Wi-Fi, LAN Devices & Network Monitor', (tester) async {
    await open(tester, 'COSMIC');
    await nav(tester, 'network');
    expect(find.byKey(const ValueKey('network-tab-wifi')), findsOneWidget);
    expect(find.byKey(const ValueKey('network-tab-devices')), findsOneWidget);
    expect(find.byKey(const ValueKey('network-tab-monitor')), findsOneWidget);
    await tester.ensureVisible(find.text('This is set in COSMIC Settings'));
    expect(find.text('This is set in COSMIC Settings'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('network-tab-devices')));
    await tester.tap(find.byKey(const ValueKey('network-tab-devices')));
    await settle(tester);
    expect(find.text('FRITZ!Box 7690'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Bluetooth shows the paired device with its battery and disconnects it', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'bluetooth');
    expect(find.text('My Headphones'), findsOneWidget);
    expect(find.text('Connected · Battery 80 %'), findsOneWidget);
    await shot(tester, 'page-bluetooth');
    await tester.tap(find.text('Disconnect'));
    await settle(tester);
    expect(log('bt.log'), contains('disconnect AA:BB:CC:DD:EE:01'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hyprland: Applications, Time & Language and About', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'applications');
    expect(find.text('Web browser'), findsOneWidget);
    await shot(tester, 'page-applications');
    await choose(tester, 'default-browser', 'Chrome');
    expect(log('xdg.log'), contains(startsWith('default chrome.desktop')));
    await tester.tap(find.byKey(const ValueKey('autostart-add')));
    await settle(tester, 2);
    await tester.tap(find.byKey(const ValueKey('pick-editor.desktop')));
    await settle(tester);
    expect(File(p.join(w.home, '.config/autostart/editor.desktop')).existsSync(), isTrue);

    await nav(tester, 'time');
    expect(find.text('Europe/Berlin'), findsOneWidget);
    await shot(tester, 'page-time');
    await tester.tap(find.byKey(const ValueKey('time-zone')));
    await settle(tester, 2);
    await tester.enterText(find.byKey(const ValueKey('pick-filter')), 'utc');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pick-UTC')));
    await settle(tester);
    expect(log('tdc.log'), contains('set-timezone UTC'));

    await nav(tester, 'about');
    expect(find.text('CachyOS Linux'), findsOneWidget);
    expect(find.text('62.5 GiB'), findsOneWidget);
    await shot(tester, 'page-about');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Appearance opens Maprisma Theme (or points to the Apps page)', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'appearance');
    expect(find.text('Maprisma Theme'), findsOneWidget);
    expect(find.byKey(const ValueKey('appearance-install-theme')), findsOneWidget);
    await shot(tester, 'page-appearance');
  });

  testWidgets('Hyprland: Appearance sets the animations (workspace style, windows off) and resets them', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'appearance');
    expect(find.text('Animations (Hyprland)'), findsOneWidget);
    expect(find.byKey(const ValueKey('anim-reset')), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('anim-reset'))).onPressed, isNull, reason: 'nothing set yet');
    await choose(tester, 'anim-workspaces-style', 'Slide and fade');
    final lua = File(p.join(w.home, '.config/hypr/hypr-manager.lua'));
    expect(lua.readAsStringSync(), contains('leaf = "workspaces", enabled = true, speed = 5, bezier = "standard", style = "slidefade 20%"'));
    // the Hyprland fake still answers with the config's values: make it answer with the new style
    final live = jsonDecode(jsonEncode(animationsFixture)) as List;
    for (final a in (live.first as List).cast<Map>()) {
      if (a['name'] == 'workspaces') a['style'] = 'slidefade 20%';
    }
    w.writeFile(p.join(w.home, 'hypr', 'animations.json'), jsonEncode(live));
    await nav(tester, 'apps');
    await nav(tester, 'appearance');
    // the fonts card above loads on its own; wait for it, so the page no longer moves
    for (var i = 0; i < 20 && find.byKey(const ValueKey('fonts-pending')).evaluate().isNotEmpty; i++) {
      await settle(tester, 1);
    }
    expect(find.byKey(const ValueKey('anim-workspaces-percent')), findsOneWidget, reason: 'slidefade takes a distance');
    await shot(tester, 'page-appearance-animations');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('anim-windows')));
    await tester.pump();
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('anim-windows')), matching: find.byType(Switch)));
    await settle(tester);
    expect(lua.readAsStringSync(), contains('leaf = "windowsIn", enabled = false'));
    await tester.ensureVisible(find.byKey(const ValueKey('anim-reset')));
    await tester.tap(find.byKey(const ValueKey('anim-reset')));
    await settle(tester);
    expect(lua.readAsStringSync(), isNot(contains('hl.animation')));
    expect(tester.takeException(), isNull);
  });

  /// Frames for a turn to land (the flip steps at most 0.1 s per frame).
  Future<void> frames(WidgetTester tester, [int n = 20]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Finder tile(String slug) => find.byKey(ValueKey('theme-$slug'));
  Finder bigName(String name) => find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.text(name));
  FlipPictureState? bigFlip() =>
      find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.byType(FlipPicture)).evaluate().map((e) => (e as StatefulElement).state as FlipPictureState).firstOrNull;

  testWidgets('Theme: Maprisma Theme\'s themes in small under a big preview; Light narrows; a double-click applies', (tester) async {
    fakeThemeCore(w);
    await open(tester, 'COSMIC');
    await nav(tester, 'theme');
    expect(find.byKey(const ValueKey('theme-page')), findsOneWidget);
    expect(find.descendant(of: tile('nord'), matching: find.text('Nord')), findsOneWidget);
    expect(find.text('Catppuccin Latte'), findsOneWidget);
    expect(find.text('Autumn'), findsOneWidget);
    expect(find.text('Secret'), findsNothing, reason: 'hidden in Maprisma Theme');
    expect(find.descendant(of: tile('nord'), matching: find.text('In use')), findsOneWidget);
    // nothing selected yet: the big preview shows the one in use
    expect(bigName('Nord'), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-big-swatches')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('theme-apply'))).onPressed, isNull, reason: 'in use already');
    await shot(tester, 'page-theme');
    await tester.tap(find.text('Light'));
    await settle(tester, 2);
    expect(tile('nord'), findsNothing);
    expect(bigName('Catppuccin Latte'), findsOneWidget, reason: 'the one in use is not shown: the first one');
    // one click selects (no apply), the second one applies
    await tester.tap(tile('latte'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(log('theme.log'), isEmpty);
    await tester.tap(tile('latte'));
    await settle(tester, 8);
    expect(log('theme.log'), ['apply latte']);
    expect(find.descendant(of: tile('latte'), matching: find.text('In use')), findsOneWidget);
    // the one in use is not applied again
    await tester.tap(tile('latte'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(tile('latte'));
    await settle(tester, 2);
    expect(log('theme.log'), ['apply latte']);
    expect(find.byKey(const ValueKey('theme-more')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Theme: the big preview follows a click, a resting pointer and the arrow keys; its Apply and Enter apply', (tester) async {
    fakeThemeCore(w);
    await open(tester, 'Hyprland');
    await nav(tester, 'theme');
    expect(bigName('Nord'), findsOneWidget);
    await tester.tap(tile('autumn'));
    await settle(tester, 2);
    expect(bigName('Autumn'), findsOneWidget);
    expect(bigName('Nord'), findsNothing);
    // the pointer resting on a card selects it; passing over one quickly doesn't
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(tile('latte')));
    await tester.pump(const Duration(milliseconds: 80));
    await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('theme-preview-settings'))));
    await tester.pump(const Duration(milliseconds: 400));
    expect(bigName('Autumn'), findsOneWidget, reason: 'only passed over');
    await mouse.moveTo(tester.getCenter(tile('latte')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(bigName('Catppuccin Latte'), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    // the keys: ← → (and ↑ ↓ by rows) move the selection, Enter applies it
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(bigName('Nord'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(bigName('Nord'), findsOneWidget, reason: 'the first one stays');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(bigName('Autumn'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester, 8);
    expect(log('theme.log'), ['apply autumn']);
    expect(find.descendant(of: tile('autumn'), matching: find.text('In use')), findsOneWidget);
    // Apply in the big preview
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(bigName('Nord'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('theme-apply')));
    await settle(tester, 8);
    expect(log('theme.log'), ['apply autumn', 'apply nord']);
    expect(find.descendant(of: find.byKey(const ValueKey('theme-apply')), matching: find.text('In use')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Theme: the big preview turns to the wallpapers after Theme\'s delay, ‹ › step; the cards turn under the pointer', (tester) async {
    fakeThemeCore(w);
    await open(tester, 'Hyprland');
    await nav(tester, 'theme');
    expect(bigName('Nord'), findsOneWidget);
    final flip = bigFlip()!;
    expect(tester.widget<SettingsToggle>(find.byKey(const ValueKey('theme-flip-3d'))).value, isTrue);
    expect(tester.widget<SettingsToggle>(find.byKey(const ValueKey('theme-auto-rotate'))).value, isTrue);
    // Auto-rotate (Theme's default delay, 2 s): it turns to the first wallpaper by itself
    await tester.pump(const Duration(seconds: 3));
    await frames(tester);
    expect(flip.isShowingWallpaper, isTrue);
    expect(flip.currentWallpaperPath, endsWith('/b.png'));
    await shot(tester, 'page-theme-flipped');
    final next = find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.byKey(const ValueKey('flip-next-nord')));
    await tester.tap(next);
    await frames(tester);
    expect(flip.currentWallpaperPath, endsWith('/a.png'));
    await tester.tap(next);
    await frames(tester);
    expect(flip.isShowingWallpaper, isFalse, reason: 'round to the preview');
    // a card turns under the pointer (3D flip to wallpaper on hover)
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(tile('nord')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await frames(tester);
    final card = tester.state<FlipPictureState>(find.descendant(of: tile('nord'), matching: find.byType(FlipPicture)));
    expect(card.isShowingWallpaper, isTrue);
    await mouse.moveTo(Offset.zero);
    await frames(tester);
    expect(card.isShowingWallpaper, isFalse, reason: 'back to the preview when the pointer leaves');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Theme: choosing a wallpaper on a card updates the big preview and Apply', (tester) async {
    fakeThemeCore(w);
    await open(tester, 'COSMIC');
    await nav(tester, 'theme');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(tile('nord')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await frames(tester);
    final next = find.descendant(of: tile('nord'), matching: find.byKey(const ValueKey('flip-next-nord')));
    await tester.tap(next);
    await frames(tester);
    final apply = find.byKey(const ValueKey('theme-apply'));
    await mouse.moveTo(tester.getCenter(apply));
    await frames(tester);
    final wallpaper = p.join(w.home, 'themes/nord/backgrounds/a.png');
    expect(bigFlip()!.currentWallpaperPath, wallpaper);
    expect(tester.widget<FilledButton>(apply).onPressed, isNotNull);
    await tester.tap(apply);
    await settle(tester, 8);
    expect(log('theme.log'), ['bg set nord $wallpaper']);
  });

  testWidgets('Theme: a theme without a cover can be applied with its selected wallpaper', (tester) async {
    fakeThemeCore(w);
    await open(tester, 'COSMIC');
    await nav(tester, 'theme');
    await tester.tap(tile('autumn'));
    await settle(tester, 8);
    final next = find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.byKey(const ValueKey('flip-next-autumn')));
    await tester.tap(next);
    await frames(tester);
    await tester.tap(next);
    await frames(tester);
    final path = p.join(w.home, 'themes/nord/backgrounds/a.png');
    expect(bigFlip()!.currentWallpaperPath, path);
    await tester.tap(find.byKey(const ValueKey('theme-apply')));
    await settle(tester, 8);
    expect(log('theme.log'), ['apply autumn $path']);
  });

  testWidgets('Theme: scrolling wallpapers in the big preview applies that exact wallpaper (both current and other themes)', (tester) async {
    fakeThemeCore(w);
    final wallA = p.join(w.home, 'themes/nord/backgrounds/a.png');
    final wallB = p.join(w.home, 'themes/nord/backgrounds/b.png');
    await open(tester, 'Hyprland');
    await nav(tester, 'theme');
    final flip = bigFlip()!;
    final applyBtn = find.byKey(const ValueKey('theme-apply'));
    final next = find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.byKey(const ValueKey('flip-next-nord')));

    // Current theme (Nord): auto-rotate lands on b.png (already pinned), so Apply stays disabled.
    expect(next, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await frames(tester);
    expect(flip.currentWallpaperPath, wallB);
    expect(tester.widget<FilledButton>(applyBtn).onPressed, isNull, reason: 'b.png is already pinned');

    // Scrolling to another wallpaper enables Apply and calls bg set for that exact wallpaper.
    await tester.tap(next);
    await frames(tester);
    expect(flip.currentWallpaperPath, wallA);
    expect(tester.widget<FilledButton>(applyBtn).onPressed, isNotNull);
    expect(find.descendant(of: applyBtn, matching: find.text('Apply')), findsOneWidget);
    await tester.tap(applyBtn);
    await settle(tester, 8);
    expect(log('theme.log'), ['bg set nord $wallA']);
    expect(tester.widget<FilledButton>(applyBtn).onPressed, isNull, reason: 'a.png is now pinned');
    expect(find.descendant(of: applyBtn, matching: find.text('In use')), findsOneWidget);

    // Switch to another theme (Autumn), then select Nord again (arrows visible immediately before auto-rotate),
    // scroll from preview (-1) -> b.png (0) -> a.png (1), and Apply theme -> sends exact wallpaper!
    await tester.tap(tile('autumn'));
    await settle(tester, 2);
    await tester.tap(applyBtn);
    await settle(tester, 8);
    expect(log('theme.log'), ['bg set nord $wallA', 'apply autumn']);

    await tester.tap(tile('nord'));
    await settle(tester, 2);
    expect(bigFlip()!.isShowingWallpaper, isFalse, reason: 'still on preview before the 2 s auto-rotate delay');
    final nextAgain = find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.byKey(const ValueKey('flip-next-nord')));
    expect(nextAgain, findsOneWidget, reason: 'arrows visible immediately on big preview');
    await tester.tap(nextAgain);
    await frames(tester);
    expect(bigFlip()!.currentWallpaperPath, wallB);
    await tester.tap(nextAgain);
    await frames(tester);
    expect(bigFlip()!.currentWallpaperPath, wallA);
    expect(find.descendant(of: applyBtn, matching: find.text('Apply theme')), findsOneWidget);
    await tester.tap(applyBtn);
    await settle(tester, 8);
    expect(log('theme.log'), ['bg set nord $wallA', 'apply autumn', 'apply nord $wallA']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Theme: Theme\'s switches off (no auto-turn, no card flip) and reduced motion keep the previews still', (tester) async {
    fakeThemeCore(w);
    w.writeFile(p.join(w.home, '.config/maprisma-theme/settings.json'), '{"preview_flip_3d":false,"preview_big_auto_rotate":false}');
    await open(tester, 'Hyprland');
    await nav(tester, 'theme');
    expect(tester.widget<SettingsToggle>(find.byKey(const ValueKey('theme-flip-3d'))).value, isFalse);
    expect(tester.widget<SettingsToggle>(find.byKey(const ValueKey('theme-auto-rotate'))).value, isFalse);
    expect(tester.widget<SettingsToggle>(find.byKey(const ValueKey('theme-auto-rotate'))).onChanged, isNull, reason: 'read only: set in Theme');
    expect(find.descendant(of: tile('nord'), matching: find.byType(FlipPicture)), findsNothing);
    final flip = bigFlip()!;
    await tester.pump(const Duration(seconds: 5));
    await frames(tester);
    expect(flip.isShowingWallpaper, isFalse);
    // arrows only
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.byKey(const ValueKey('flip-next-nord'))));
    await frames(tester);
    expect(flip.currentWallpaperPath, endsWith('/b.png'));

    // reduced motion: on with Theme's defaults, still nothing turns by itself; an arrow lands at once
    w.writeFile(p.join(w.home, '.config/maprisma-theme/settings.json'), '{}');
    final core = call(w.core(desktop: 'Hyprland'));
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(1000, 1100), disableAnimations: true),
        child: Scaffold(body: ThemePage(core: core)),
      ),
    ));
    await settle(tester, 4);
    expect(find.descendant(of: tile('nord'), matching: find.byType(FlipPicture)), findsNothing);
    final still = bigFlip()!;
    await tester.pump(const Duration(seconds: 5));
    expect(still.isShowingWallpaper, isFalse);
    expect(find.textContaining('Reduced motion is on'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('theme-big')), matching: find.byKey(const ValueKey('flip-next-nord'))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(still.currentWallpaperPath, endsWith('/b.png'));
    expect(still.currentAngleDegrees, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Theme: a theme applied elsewhere moves the mark once the palette changes', (tester) async {
    fakeThemeCore(w);
    final core = call(w.core(desktop: 'Hyprland'));
    Widget page(Brightness b) => MaterialApp(theme: ThemeData(brightness: b), home: Scaffold(body: ThemePage(core: core)));
    await tester.pumpWidget(page(Brightness.dark));
    await settle(tester, 4);
    expect(find.descendant(of: find.byKey(const ValueKey('theme-nord')), matching: find.text('In use')), findsOneWidget);
    // Maprisma Theme (its applet, say) applies Autumn; the desktop's palette follows
    w.writeFile(p.join(w.home, 'theme-current'), 'autumn');
    await tester.pumpWidget(page(Brightness.light));
    await settle(tester, 4);
    expect(find.descendant(of: find.byKey(const ValueKey('theme-autumn')), matching: find.text('In use')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('theme-nord')), matching: find.text('In use')), findsNothing);
  });

  testWidgets('Theme without Maprisma Theme points to the Apps page', (tester) async {
    await open(tester, 'Hyprland');
    await nav(tester, 'theme');
    expect(find.text('Maprisma Theme is not installed'), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-install')), findsOneWidget);
    await shot(tester, 'page-theme-missing');
  });

  testWidgets('COSMIC and KDE: no animations card on Appearance', (tester) async {
    for (final desktop in ['COSMIC', 'KDE']) {
      await open(tester, desktop);
      await nav(tester, 'appearance');
      expect(find.text('Maprisma Theme'), findsOneWidget, reason: desktop);
      expect(find.text('Animations (Hyprland)'), findsNothing, reason: desktop);
      expect(find.byKey(const ValueKey('anim-card')), findsNothing, reason: desktop);
    }
  });

  testWidgets('COSMIC: pages show full controls and keep COSMIC Settings link; KDE: one row per module', (tester) async {
    await open(tester, 'COSMIC');
    await nav(tester, 'sound');
    expect(find.text('Output volume'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('native-open-0')));
    await tester.pumpAndSettle();
    expect(find.text('This is set in COSMIC Settings'), findsOneWidget);
    await shot(tester, 'page-sound-cosmic');
    await tester.tap(find.byKey(const ValueKey('native-open-0')));
    await settle(tester);
    await nav(tester, 'input');
    expect(find.text('Keyboard layout'), findsOneWidget);
    await tester.ensureVisible(find.text('Mouse').first);
    await tester.pumpAndSettle();
    expect(find.text('Mouse'), findsWidgets);
    // the app shortcuts stay reachable
    expect(find.byKey(const ValueKey('input-shortcuts')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('native-open-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('native-open-2')));
    await settle(tester);
    expect(log('cosmic.log'), ['sound', 'touchpad']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('KDE: Input devices shows full controls and lists the three modules', (tester) async {
    await open(tester, 'KDE');
    await nav(tester, 'input');
    expect(find.text('Keyboard layout'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('native-open-1')));
    await tester.pumpAndSettle();
    expect(find.text('This is set in System Settings'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('native-open-1')));
    await settle(tester);
    expect(log('kde.log'), ['kcm_mouse']);
    expect(find.byKey(const ValueKey('input-shortcuts')), findsOneWidget);
    expect(find.text('Open Maprisma Launcher'), findsOneWidget);
    await shot(tester, 'page-input-kde');
  });
}

final class _Failed {
  _Failed(this.error);
  final Object error;
}
