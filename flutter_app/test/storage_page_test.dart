import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/storage_page.dart';

void main() {
  testWidgets('StoragePage renders hardware, software, and graphical partition bars', (tester) async {
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
      if (method == 'storage.get') {
        return {
          'hardware': {
            'model': 'Framework Laptop 13',
            'cpu': 'AMD Ryzen 7 7840U × 16',
            'graphics': ['AMD Radeon 780M'],
            'memory': {
              'total_bytes': 34359738368,
              'used_bytes': 17179869184,
              'avail_bytes': 17179869184,
              'use_pct': 50,
              'swap_total_bytes': 8589934592,
              'swap_used_bytes': 2147483648,
              'swap_pct': 25,
            },
          },
          'software': {
            'os': 'Omarchy Linux',
            'kernel': '6.18.0-arch1',
            'arch': 'x86_64',
            'desktop': 'Hyprland',
            'session': 'wayland',
            'packages': '1142',
            'audio': 'PipeWire',
            'network': 'NetworkManager',
          },
          'drives': [
            {
              'name': 'nvme0n1',
              'model': 'Samsung 990 PRO',
              'transport': 'nvme',
              'removable': false,
              'size_bytes': 1000000000000,
              'partitions': [
                {
                  'name': 'nvme0n1p1',
                  'label': 'EFI',
                  'fstype': 'vfat',
                  'size_bytes': 1073741824,
                  'used_bytes': 107374182,
                  'avail_bytes': 966367642,
                  'use_pct': 10,
                  'mountpoint': '/boot',
                  'encrypted': false,
                  'compressed': false,
                  'readonly': false,
                  'fstab': true,
                },
                {
                  'name': 'nvme0n1p2',
                  'label': 'Omarchy',
                  'fstype': 'btrfs',
                  'size_bytes': 998000000000,
                  'used_bytes': 400000000000,
                  'avail_bytes': 597000000000,
                  'use_pct': 40,
                  'mountpoint': '/',
                  'encrypted': true,
                  'compress': 'zstd',
                  'readonly': false,
                  'fstab': true,
                },
              ],
            },
          ],
        };
      }
      return {};
    }

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StoragePage(core: core))));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('storage-page')), findsOneWidget);
    expect(find.text('Framework Laptop 13'), findsOneWidget);
    expect(find.text('Omarchy Linux'), findsOneWidget);
    expect(find.text('PipeWire'), findsOneWidget);
    expect(find.textContaining('Samsung 990 PRO (/dev/nvme0n1)'), findsOneWidget);
    expect(find.text('/boot (EFI)'), findsOneWidget);
    expect(find.text('/ (Omarchy)'), findsOneWidget);
    expect(find.textContaining('LUKS'), findsOneWidget);
    expect(find.textContaining('zstd'), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);
  });
}
