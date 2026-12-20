import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr;
import 'package:maprisma_ui/settings.dart';

import 'core_call.dart';
import 'desktop_page.dart';

/// Graphical Hardware & Software Configuration Overview and Partitions / Storage Usage page.
class StoragePage extends StatefulWidget {
  const StoragePage({super.key, required this.core});
  final CoreCall core;

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> with RoutePage {
  @override
  CoreCall get core => widget.core;
  @override
  String get getRoute => 'storage.get';

  static String _fmtBytes(int numBytes) {
    var val = max(0, numBytes).toDouble();
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    for (var i = 0; i < units.length; i++) {
      if (val < 1024.0 || i == units.length - 1) {
        return i == 0 ? '${val.round()} B' : '${val.toStringAsFixed(1)} ${units[i]}';
      }
      val /= 1024.0;
    }
    return '${val.toStringAsFixed(1)} TiB';
  }

  void _openFolder(String path) {
    if (!path.startsWith('/')) return;
    unawaited(Process.start('xdg-open', [path], mode: ProcessStartMode.detached));
  }

  Widget _kvRow(String title, Object? value) {
    final text = value is List ? value.where((e) => '$e'.isNotEmpty).join(', ') : '${value ?? ''}';
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 420;
          final valStyle = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: 2),
                Text(text, style: valStyle),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.bodyMedium)),
              const SizedBox(width: 16),
              Flexible(
                child: Text(text, textAlign: TextAlign.end, style: valStyle),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _memRow(String title, int used, int total, int pct) {
    final scheme = Theme.of(context).colorScheme;
    final barColor = pct >= 90 ? scheme.error : (pct >= 80 ? Colors.amber.shade700 : scheme.primary);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.bodyMedium)),
              Text(
                '${_fmtBytes(used)} / ${_fmtBytes(total)} ($pct%)',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (pct / 100.0).clamp(0.0, 1.0),
              minHeight: 7,
              color: barColor,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (d == null) {
      return SettingsPage(
        key: const ValueKey('storage-page'),
        title: tr('Storage & System'),
        actions: reloadActions(),
        children: loadingOrError(context),
      );
    }

    final hw = d['hardware'] is Map ? Map<String, dynamic>.from(d['hardware'] as Map) : const <String, dynamic>{};
    final sw = d['software'] is Map ? Map<String, dynamic>.from(d['software'] as Map) : const <String, dynamic>{};
    final mem = hw['memory'] is Map ? Map<String, dynamic>.from(hw['memory'] as Map) : const <String, dynamic>{};
    final drives = d['drives'] is List
        ? [for (final item in d['drives'] as List) if (item is Map) Map<String, dynamic>.from(item)]
        : const <Map<String, dynamic>>[];

    final memTotal = (mem['total_bytes'] as num?)?.toInt() ?? 0;
    final swapTotal = (mem['swap_total_bytes'] as num?)?.toInt() ?? 0;

    return SettingsPage(
      key: const ValueKey('storage-page'),
      title: tr('Storage & System'),
      actions: reloadActions(),
      children: [
        SettingsSection(
          title: tr('Hardware & Memory'),
          children: [
            _kvRow(tr('Hardware model'), hw['model']),
            _kvRow(tr('Processor'), hw['cpu']),
            _kvRow(tr('Graphics'), hw['graphics']),
            if (memTotal > 0)
              _memRow(
                tr('Memory (RAM)'),
                (mem['used_bytes'] as num?)?.toInt() ?? 0,
                memTotal,
                (mem['use_pct'] as num?)?.toInt() ?? 0,
              ),
            if (swapTotal > 0)
              _memRow(
                tr('Swap'),
                (mem['swap_used_bytes'] as num?)?.toInt() ?? 0,
                swapTotal,
                (mem['swap_pct'] as num?)?.toInt() ?? 0,
              ),
          ],
        ),
        SettingsSection(
          title: tr('Software Configuration'),
          children: [
            _kvRow(tr('Operating system'), sw['os']),
            _kvRow(
              tr('Kernel'),
              [sw['kernel'], if ('${sw['arch'] ?? ''}'.isNotEmpty) '(${sw['arch']})']
                  .where((e) => e != null && '$e'.isNotEmpty)
                  .join(' '),
            ),
            _kvRow(
              tr('Desktop & Session'),
              [sw['desktop'], sw['session']].where((e) => e != null && '$e'.isNotEmpty).join(' · '),
            ),
            _kvRow(tr('Installed packages'), sw['packages']),
            _kvRow(tr('Audio stack'), sw['audio']),
            _kvRow(tr('Network stack'), sw['network']),
          ],
        ),
        if (drives.isEmpty)
          SettingsSection(
            title: tr('Drives & Partitions'),
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  tr('No physical drives reported.'),
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          )
        else
          for (final drv in drives) _buildDriveSection(context, drv),
      ],
    );
  }

  Widget _buildDriveSection(BuildContext context, Map<String, dynamic> drv) {
    final scheme = Theme.of(context).colorScheme;
    final dName = '${drv['name'] ?? 'disk'}';
    final dModel = '${drv['model'] ?? ''}'.trim();
    final dSize = (drv['size_bytes'] as num?)?.toInt() ?? 0;
    final dTran = '${drv['transport'] ?? ''}'.trim().toUpperCase();
    final removable = drv['removable'] == true;
    final segments = drv['segments'] is List
        ? [for (final s in drv['segments'] as List) if (s is Map) Map<String, dynamic>.from(s)]
        : const <Map<String, dynamic>>[];
    final parts = drv['partitions'] is List
        ? [for (final p in drv['partitions'] as List) if (p is Map) Map<String, dynamic>.from(p)]
        : const <Map<String, dynamic>>[];
    final barItems = segments.isNotEmpty ? segments : parts;

    final title = dModel.isNotEmpty ? '$dModel (/dev/$dName)' : '/dev/$dName';
    final subtitle = [
      _fmtBytes(dSize),
      if (dTran.isNotEmpty) dTran,
      if (removable) tr('Removable'),
    ].join(' · ');

    return SettingsSection(
      title: '$title  —  $subtitle',
      children: [
        if (barItems.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: SizedBox(
              height: 26,
              width: double.infinity,
              child: CustomPaint(
                painter: _PartitionBarPainter(
                  driveSize: dSize,
                  partitions: barItems,
                  trackColor: scheme.surfaceContainerHighest,
                  primary: scheme.primary,
                  error: scheme.error,
                ),
              ),
            ),
          ),
        for (final part in parts) _buildPartitionRow(context, part),
      ],
    );
  }

  Widget _buildPartitionRow(BuildContext context, Map<String, dynamic> part) {
    final scheme = Theme.of(context).colorScheme;
    final pname = '${part['name'] ?? ''}';
    final mp = '${part['mountpoint'] ?? ''}';
    final lbl = '${part['label'] ?? ''}';
    final fstype = '${part['fstype'] ?? 'unknown'}';
    final sz = (part['size_bytes'] as num?)?.toInt() ?? 0;
    final used = (part['used_bytes'] as num?)?.toInt() ?? 0;
    final avail = (part['avail_bytes'] as num?)?.toInt() ?? 0;
    final pct = (part['use_pct'] as num?)?.toInt();

    final compress = '${part['compress'] ?? ''}'.trim();
    final badges = <String>[
      fstype,
      if (part['encrypted'] == true) 'LUKS',
      if (compress.isNotEmpty) compress else if (part['compressed'] == true) tr('Compressed'),
      if (part['fstab'] == true) 'fstab',
      if (part['readonly'] == true) 'RO',
    ];

    final title = (mp.isNotEmpty ? mp : tr('Unmounted')) + (lbl.isNotEmpty ? ' ($lbl)' : '');
    final sub = pct != null
        ? '/dev/$pname · ${_fmtBytes(used)} / ${_fmtBytes(sz)} ($pct%, ${_fmtBytes(avail)} ${tr('free')}) · ${badges.join(' · ')}'
        : '/dev/$pname · ${_fmtBytes(sz)} · ${badges.join(' · ')}';

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      title: Text(title, style: Theme.of(context).textTheme.bodyMedium),
      subtitle: Text(sub, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pct != null)
            SizedBox(
              width: 88,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (pct / 100.0).clamp(0.0, 1.0),
                  minHeight: 7,
                  color: pct >= 90 ? scheme.error : (pct >= 80 ? Colors.amber.shade700 : scheme.primary),
                  backgroundColor: scheme.surfaceContainerHighest,
                ),
              ),
            ),
          if (mp.startsWith('/')) ...[
            const SizedBox(width: 8),
            IconButton(
              tooltip: tr('Open folder'),
              onPressed: () => _openFolder(mp),
              icon: const Icon(Icons.folder_open_outlined, size: 18),
            ),
          ],
        ],
      ),
    );
  }
}

class _PartitionBarPainter extends CustomPainter {
  _PartitionBarPainter({
    required this.driveSize,
    required this.partitions,
    required this.trackColor,
    required this.primary,
    required this.error,
  });

  final int driveSize;
  final List<Map<String, dynamic>> partitions;
  final Color trackColor;
  final Color primary;
  final Color error;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4 || size.height <= 4) return;
    final sumParts = partitions.fold<int>(0, (acc, p) => acc + ((p['size_bytes'] as num?)?.toInt() ?? 0));
    final total = max(driveSize, max(sumParts, 1));
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6));
    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(Offset.zero & size, Paint()..color = trackColor);

    const palette = <Color>[
      Color(0xFF3D94EB),
      Color(0xFF38B294),
      Color(0xFF8F73E0),
      Color(0xFF59A6D1),
    ];

    var x = 0.0;
    for (var i = 0; i < partitions.length; i++) {
      final part = partitions[i];
      final sz = (part['size_bytes'] as num?)?.toInt() ?? 0;
      if (sz <= 0) continue;
      var segW = max(6.0, (sz / total) * size.width);
      if (x + segW > size.width) segW = max(0.0, size.width - x);
      final pct = (part['use_pct'] as num?)?.toInt();
      final base = (pct != null && pct >= 90)
          ? error
          : ((pct != null && pct >= 80) ? Colors.amber.shade700 : palette[i % palette.length]);
      final drawW = max(0.0, segW - 1.5);
      canvas.drawRect(Rect.fromLTWH(x, 0, drawW, size.height), Paint()..color = base.withValues(alpha: 0.28));
      if (pct != null && pct > 0) {
        final usedW = max(2.0, drawW * (pct / 100.0));
        canvas.drawRect(Rect.fromLTWH(x, 0, usedW, size.height), Paint()..color = base.withValues(alpha: 0.88));
      }
      x += segW;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PartitionBarPainter old) =>
      old.driveSize != driveSize || old.partitions != partitions || old.primary != primary;
}
