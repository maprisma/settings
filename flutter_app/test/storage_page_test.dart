import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/storage_page.dart';

void main() {
  testWidgets('StoragePage renders hardware, software, and clickable partition selection overview', (tester) async {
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
              'segments': [
                {
                  'id': 'nvme0n1p1',
                  'kind': 'partition',
                  'name': 'nvme0n1p1',
                  'label': 'EFI',
                  'partlabel': '',
                  'fstype': 'vfat',
                  'size_bytes': 100000000000,
                  'used_bytes': 10000000000,
                  'avail_bytes': 90000000000,
                  'use_pct': 10,
                  'mountpoints': ['/boot'],
                  'encrypted': false,
                  'locked': false,
                  'compress': '',
                  'readonly': false,
                  'fstab': true,
                },
                {
                  'id': 'nvme0n1p2',
                  'kind': 'partition',
                  'name': 'nvme0n1p2',
                  'label': 'Omarchy',
                  'partlabel': '',
                  'fstype': 'btrfs',
                  'size_bytes': 800000000000,
                  'used_bytes': 320000000000,
                  'avail_bytes': 480000000000,
                  'use_pct': 40,
                  'mountpoints': ['/', '/home'],
                  'encrypted': true,
                  'locked': false,
                  'compress': 'zstd',
                  'readonly': false,
                  'fstab': true,
                },
                {
                  'id': 'nvme0n1:unallocated',
                  'kind': 'unallocated',
                  'name': '',
                  'label': '',
                  'partlabel': '',
                  'fstype': '',
                  'size_bytes': 100000000000,
                  'used_bytes': null,
                  'avail_bytes': null,
                  'use_pct': null,
                  'mountpoints': <String>[],
                  'encrypted': false,
                  'locked': false,
                  'compress': '',
                  'readonly': false,
                  'fstab': false,
                },
              ],
              'partitions': [
                {
                  'name': 'nvme0n1p1',
                  'part_name': 'nvme0n1p1',
                  'segment_id': 'nvme0n1p1',
                  'label': 'EFI',
                  'fstype': 'vfat',
                  'size_bytes': 100000000000,
                  'used_bytes': 10000000000,
                  'avail_bytes': 90000000000,
                  'use_pct': 10,
                  'mountpoint': '/boot',
                  'encrypted': false,
                  'compressed': false,
                  'readonly': false,
                  'fstab': true,
                },
                {
                  'name': 'nvme0n1p2',
                  'part_name': 'nvme0n1p2',
                  'segment_id': 'nvme0n1p2',
                  'label': 'Omarchy',
                  'fstype': 'btrfs',
                  'size_bytes': 800000000000,
                  'used_bytes': 320000000000,
                  'avail_bytes': 480000000000,
                  'use_pct': 40,
                  'mountpoint': '/',
                  'encrypted': true,
                  'compress': 'zstd',
                  'readonly': false,
                  'fstab': true,
                },
                {
                  'name': 'nvme0n1p2',
                  'part_name': 'nvme0n1p2',
                  'segment_id': 'nvme0n1p2',
                  'label': 'Omarchy',
                  'fstype': 'btrfs',
                  'size_bytes': 800000000000,
                  'used_bytes': 320000000000,
                  'avail_bytes': 480000000000,
                  'use_pct': 40,
                  'mountpoint': '/home',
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

    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StoragePage(core: core))));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('storage-page')), findsOneWidget);
    expect(find.text('Framework Laptop 13'), findsOneWidget);
    expect(find.text('Omarchy Linux'), findsOneWidget);
    expect(find.text('PipeWire'), findsOneWidget);
    expect(find.textContaining('Samsung 990 PRO (/dev/nvme0n1)'), findsOneWidget);

    final meter = find.byKey(const ValueKey('drive-usage-nvme0n1'));
    expect(tester.widget<LinearProgressIndicator>(meter).value, closeTo(330/900, .001));
    final title = find.textContaining('Samsung 990 PRO (/dev/nvme0n1)');
    await tester.ensureVisible(title);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(meter, findsOneWidget);
    expect(find.byKey(const ValueKey('partition-bar-nvme0n1')), findsNothing);
    await tester.tap(title);
    await tester.pumpAndSettle();
    // Default selection prefers the partition mounted at '/'.
    final overview = find.byKey(const ValueKey('partition-overview-nvme0n1'));
    expect(overview, findsOneWidget);
    expect(find.descendant(of: overview, matching: find.text('Omarchy')), findsOneWidget);
    expect(find.descendant(of: overview, matching: find.text('btrfs')), findsOneWidget);
    expect(find.descendant(of: overview, matching: find.text('LUKS')), findsOneWidget);
    expect(find.descendant(of: overview, matching: find.text('zstd')), findsOneWidget);
    expect(find.descendant(of: overview, matching: find.textContaining('used')), findsOneWidget);
    expect(find.descendant(of: overview, matching: find.textContaining('free')), findsOneWidget);

    // Clicking a partition row below syncs the selected overview to EFI.
    final efiRow = find.text('/boot (EFI)');
    await tester.ensureVisible(efiRow);
    await tester.tap(efiRow);
    await tester.pumpAndSettle();

    expect(find.descendant(of: overview, matching: find.text('EFI')), findsOneWidget);
    expect(find.descendant(of: overview, matching: find.text('vfat')), findsOneWidget);

    // Clicking the rightmost segment on the partition bar selects Unallocated space.
    final bar = find.byKey(const ValueKey('partition-bar-nvme0n1'));
    await tester.ensureVisible(bar);
    final barRect = tester.getRect(bar);
    await tester.tapAt(Offset(barRect.right - 8, barRect.center.dy));
    await tester.pumpAndSettle();

    expect(find.descendant(of: overview, matching: find.text('Unallocated')), findsOneWidget);
    expect(find.descendant(of: overview, matching: find.text('No filesystem')), findsOneWidget);
  });
}
