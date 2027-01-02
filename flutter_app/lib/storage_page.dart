import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;
import 'package:maprisma_ui/settings.dart';

import 'core_call.dart';
import 'desktop_page.dart';

const _kSegmentPalette = <Color>[
  Color(0xFF3D94EB),
  Color(0xFF38B294),
  Color(0xFF8F73E0),
  Color(0xFF59A6D1),
  Color(0xFFE08A4F),
];

class _SegmentRect {
  const _SegmentRect({
    required this.index,
    required this.left,
    required this.width,
  });

  final int index;
  final double left;
  final double width;

  double get right => left + width;
  double get center => left + width / 2.0;
}

List<_SegmentRect> _computeSegmentRects(
  double totalWidth,
  int driveSize,
  List<Map<String, dynamic>> segments,
) {
  if (totalWidth <= 4 || segments.isEmpty) return const [];
  final valid = <(int, int)>[];
  for (var i = 0; i < segments.length; i++) {
    final sz = (segments[i]['size_bytes'] as num?)?.toInt() ?? 0;
    if (sz > 0) valid.add((i, sz));
  }
  if (valid.isEmpty) return const [];

  final sumParts = valid.fold<int>(0, (acc, e) => acc + e.$2);
  final total = max(driveSize, max(sumParts, 1));
  final minW = min(14.0, totalWidth / valid.length);

  final widths = <double>[
    for (final (_, sz) in valid) (sz / total) * totalWidth,
  ];

  // Ensure thin partitions stay visible & clickable without clipping the rightmost segment.
  var deficit = 0.0;
  var surplus = 0.0;
  for (var i = 0; i < widths.length; i++) {
    if (widths[i] < minW) {
      deficit += minW - widths[i];
      widths[i] = minW;
    } else {
      surplus += widths[i] - minW;
    }
  }
  if (deficit > 0 && surplus > 0) {
    final ratio = min(1.0, deficit / surplus);
    for (var i = 0; i < widths.length; i++) {
      if (widths[i] > minW) {
        widths[i] -= (widths[i] - minW) * ratio;
      }
    }
  }

  final out = <_SegmentRect>[];
  var x = 0.0;
  for (var i = 0; i < valid.length; i++) {
    final w = min(widths[i], max(0.0, totalWidth - x));
    out.add(_SegmentRect(index: valid[i].$1, left: x, width: w));
    x += w;
  }
  return out;
}

int? _hitTestSegment(double localX, List<_SegmentRect> rects) {
  if (rects.isEmpty) return null;
  for (final r in rects) {
    if (localX >= r.left && localX <= r.right) return r.index;
  }
  var best = rects.first;
  var bestDist = (localX - best.center).abs();
  for (final r in rects.skip(1)) {
    final d = (localX - r.center).abs();
    if (d < bestDist) {
      best = r;
      bestDist = d;
    }
  }
  return best.index;
}

Color _segmentColor(Map<String, dynamic> seg, int index, ColorScheme scheme) {
  if (seg['kind'] == 'unallocated') {
    return scheme.outlineVariant;
  }
  return _kSegmentPalette[index % _kSegmentPalette.length];
}

List<String> _segmentMountpoints(Map<String, dynamic> seg) {
  final raw = seg['mountpoints'];
  if (raw is List) {
    return [
      for (final m in raw)
        if (m is String && m.isNotEmpty) m,
    ];
  }
  final single = '${seg['mountpoint'] ?? ''}'.trim();
  return single.isNotEmpty ? [single] : const [];
}

String _segmentDisplayName(Map<String, dynamic> seg) {
  if (seg['kind'] == 'unallocated') return tr('Unallocated');
  final label = '${seg['label'] ?? ''}'.trim();
  if (label.isNotEmpty) return label;
  final partLabel = '${seg['partlabel'] ?? ''}'.trim();
  if (partLabel.isNotEmpty) return partLabel;
  final mps = _segmentMountpoints(seg);
  if (mps.isNotEmpty) return mps.first;
  final name = '${seg['name'] ?? ''}'.trim();
  if (name.isNotEmpty) return '/dev/$name';
  return tr('Unmounted');
}

String _segmentShortLabel(Map<String, dynamic> seg) {
  if (seg['kind'] == 'unallocated') return tr('Unallocated');
  final label = '${seg['label'] ?? ''}'.trim();
  if (label.isNotEmpty) return label;
  final partLabel = '${seg['partlabel'] ?? ''}'.trim();
  if (partLabel.isNotEmpty) return partLabel;
  final mps = _segmentMountpoints(seg);
  if (mps.isNotEmpty) return mps.first;
  if (seg['locked'] == true) return 'LUKS';
  final fstype = '${seg['fstype'] ?? ''}'.trim();
  if (fstype.isNotEmpty) return fstype;
  return '${seg['name'] ?? ''}';
}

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

  final Map<String, String> _selectedSegments = {};
  final Map<String, String> _selectedMounts = {};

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

  List<Map<String, dynamic>> _effectiveSegments(Map<String, dynamic> drv) {
    final rawSegs = drv['segments'] is List
        ? [for (final s in drv['segments'] as List) if (s is Map) Map<String, dynamic>.from(s)]
        : const <Map<String, dynamic>>[];
    final parts = drv['partitions'] is List
        ? [for (final p in drv['partitions'] as List) if (p is Map) Map<String, dynamic>.from(p)]
        : const <Map<String, dynamic>>[];

    if (rawSegs.isNotEmpty) {
      return [
        for (var i = 0; i < rawSegs.length; i++)
          _enrichSegmentFallback(rawSegs[i], parts, i),
      ];
    }

    // Fallback for payloads that only provide `partitions` (no `segments`).
    final byId = <String, Map<String, dynamic>>{};
    final order = <String>[];
    for (var i = 0; i < parts.length; i++) {
      final p = parts[i];
      final id = '${p['segment_id'] ?? p['part_name'] ?? p['name'] ?? 'part-$i'}';
      final mp = '${p['mountpoint'] ?? ''}'.trim();
      final existing = byId[id];
      if (existing == null) {
        order.add(id);
        final pct = (p['use_pct'] as num?)?.toInt();
        final fstype = '${p['fstype'] ?? ''}'.trim();
        final enc = p['encrypted'] == true || fstype == 'crypto_LUKS';
        byId[id] = {
          'id': id,
          'kind': 'partition',
          'name': '${p['part_name'] ?? p['name'] ?? ''}',
          'label': '${p['label'] ?? ''}',
          'partlabel': '${p['partlabel'] ?? ''}',
          'fstype': fstype,
          'size_bytes': (p['size_bytes'] as num?)?.toInt() ?? 0,
          'used_bytes': pct != null ? ((p['used_bytes'] as num?)?.toInt() ?? 0) : null,
          'avail_bytes': pct != null ? ((p['avail_bytes'] as num?)?.toInt() ?? 0) : null,
          'use_pct': pct,
          'mountpoints': mp.isNotEmpty ? <String>[mp] : <String>[],
          'encrypted': enc,
          'locked': enc && fstype == 'crypto_LUKS' && mp.isEmpty,
          'compress': '${p['compress'] ?? ''}',
          'compressed': p['compressed'] == true,
          'readonly': p['readonly'] == true,
          'fstab': p['fstab'] == true,
        };
      } else {
        final mps = existing['mountpoints'] as List<String>;
        if (mp.isNotEmpty && !mps.contains(mp)) mps.add(mp);
        if (p['fstab'] == true) existing['fstab'] = true;
      }
    }
    return [for (final id in order) byId[id]!];
  }

  Map<String, dynamic> _enrichSegmentFallback(
    Map<String, dynamic> seg,
    List<Map<String, dynamic>> parts,
    int index,
  ) {
    final id = '${seg['id'] ?? seg['name'] ?? 'seg-$index'}';
    final kind = '${seg['kind'] ?? 'partition'}';
    if (kind == 'unallocated' || seg.containsKey('fstype')) {
      return {...seg, 'id': id, 'kind': kind};
    }
    // Enrich minimal legacy segment using matching partition entries.
    final matching = parts.where((p) {
      final pid = '${p['segment_id'] ?? p['part_name'] ?? p['name'] ?? ''}';
      return pid == id;
    }).toList();
    final first = matching.isNotEmpty ? matching.first : const <String, dynamic>{};
    final mps = <String>[
      for (final p in matching)
        if ('${p['mountpoint'] ?? ''}'.trim().isNotEmpty) '${p['mountpoint']}'.trim(),
    ];
    final pct = (seg['use_pct'] as num?)?.toInt() ?? (first['use_pct'] as num?)?.toInt();
    final fstype = '${first['fstype'] ?? ''}'.trim();
    final enc = matching.any((p) => p['encrypted'] == true) || fstype == 'crypto_LUKS';
    return {
      ...seg,
      'id': id,
      'kind': kind,
      'label': '${first['label'] ?? ''}',
      'partlabel': '${first['partlabel'] ?? ''}',
      'fstype': fstype,
      'used_bytes': pct != null ? ((first['used_bytes'] as num?)?.toInt() ?? 0) : null,
      'avail_bytes': pct != null ? ((first['avail_bytes'] as num?)?.toInt() ?? 0) : null,
      'use_pct': pct,
      'mountpoints': mps,
      'encrypted': enc,
      'locked': enc && fstype == 'crypto_LUKS' && mps.isEmpty,
      'compress': '${first['compress'] ?? ''}',
      'compressed': first['compressed'] == true,
      'readonly': matching.isNotEmpty && matching.every((p) => p['readonly'] == true),
      'fstab': matching.any((p) => p['fstab'] == true),
    };
  }

  String _resolveSelectedSegmentId(String driveKey, List<Map<String, dynamic>> segments) {
    if (segments.isEmpty) return '';
    final existing = _selectedSegments[driveKey];
    if (existing != null && segments.any((s) => '${s['id']}' == existing)) {
      return existing;
    }
    for (final s in segments) {
      if (_segmentMountpoints(s).contains('/')) return '${s['id']}';
    }
    for (final s in segments) {
      if (_segmentMountpoints(s).isNotEmpty) return '${s['id']}';
    }
    return '${segments.first['id']}';
  }

  void _selectSegment(String driveKey, Map<String, dynamic> seg, {String? mountpoint}) {
    final segId = '${seg['id'] ?? ''}';
    final mps = _segmentMountpoints(seg);
    setState(() {
      _selectedSegments[driveKey] = segId;
      if (mountpoint != null && mountpoint.isNotEmpty) {
        _selectedMounts[driveKey] = mountpoint;
      } else if (mps.isNotEmpty) {
        final cur = _selectedMounts[driveKey];
        if (cur == null || !mps.contains(cur)) {
          _selectedMounts[driveKey] = mps.first;
        }
      } else {
        _selectedMounts.remove(driveKey);
      }
    });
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
    final parts = drv['partitions'] is List
        ? [for (final p in drv['partitions'] as List) if (p is Map) Map<String, dynamic>.from(p)]
        : const <Map<String, dynamic>>[];
    final segments = _effectiveSegments(drv);

    final selectedId = _resolveSelectedSegmentId(dName, segments);
    final selectedIndex = segments.indexWhere((s) => '${s['id']}' == selectedId);
    final selectedSeg = selectedIndex >= 0 ? segments[selectedIndex] : null;
    final activeMount = _selectedMounts[dName] ??
        (selectedSeg != null && _segmentMountpoints(selectedSeg).isNotEmpty
            ? _segmentMountpoints(selectedSeg).first
            : '');

    final segIndexById = <String, int>{
      for (var i = 0; i < segments.length; i++) '${segments[i]['id']}': i,
    };

    final title = dModel.isNotEmpty ? '$dModel (/dev/$dName)' : '/dev/$dName';
    final subtitle = [
      _fmtBytes(dSize),
      if (dTran.isNotEmpty) dTran,
      if (removable) tr('Removable'),
    ].join(' · ');

    // A partition mounted at several paths must only count once. Unmounted
    // and locked volumes are not free space, so use measured filesystems only.
    var used = 0, free = 0;
    final seen = <String>{};
    for (final seg in segments) {
      final u = seg['used_bytes'], a = seg['avail_bytes'];
      if (u is! num || a is! num || u < 0 || a < 0 || seg['locked'] == true ||
          !seen.add('${seg['uuid'] ?? seg['id']}')) continue;
      used += u.toInt();
      free += a.toInt();
    }
    final ratio = used + free > 0 ? used / (used + free) : null;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
      key: PageStorageKey('drive-$dName-$dModel-$dSize'),
      initiallyExpanded: true,
      shape: const Border(),
      leading: Icon(removable ? Icons.usb : Icons.storage_outlined),
      title: Text(title, style: Theme.of(context).textTheme.titleSmall),
      subtitle: Padding(padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(subtitle),
          if (ratio != null) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(key: ValueKey('drive-usage-$dName'), value: ratio,
              semanticsLabel: tr('Mounted storage'), color: ratio >= .9 ? scheme.error : scheme.primary,
              minHeight: 6, borderRadius: BorderRadius.circular(6)),
            const SizedBox(height: 4),
            Text(trf('{0}% used · {1} used · {2} available on mounted volumes', [(ratio * 100).round(), _fmtBytes(used), _fmtBytes(free)])),
          ] else Text(tr('Usage unavailable')),
        ])),
      children: [
        if (segments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: _InteractivePartitionBar(
              key: ValueKey('partition-bar-$dName'),
              driveSize: dSize,
              segments: segments,
              selectedIndex: selectedIndex >= 0 ? selectedIndex : 0,
              onSelect: (idx) => _selectSegment(dName, segments[idx]),
            ),
          ),
        if (selectedSeg != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: _buildSelectedOverview(
              context,
              driveKey: dName,
              seg: selectedSeg,
              segIndex: selectedIndex,
              activeMount: activeMount,
              parts: parts,
            ),
          ),
        for (final part in parts)
          _buildPartitionRow(
            context,
            driveKey: dName,
            part: part,
            segments: segments,
            segIndexById: segIndexById,
            selectedSegmentId: selectedId,
            activeMount: activeMount,
            scheme: scheme,
          ),
      ],
    ));
  }

  Widget _buildSelectedOverview(
    BuildContext context, {
    required String driveKey,
    required Map<String, dynamic> seg,
    required int segIndex,
    required String activeMount,
    required List<Map<String, dynamic>> parts,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isUnallocated = seg['kind'] == 'unallocated';
    final swatchColor = _segmentColor(seg, segIndex, scheme);
    final displayName = _segmentDisplayName(seg);
    final devName = '${seg['name'] ?? ''}'.trim();
    final segId = '${seg['id'] ?? ''}';
    final sz = (seg['size_bytes'] as num?)?.toInt() ?? 0;
    final used = (seg['used_bytes'] as num?)?.toInt();
    final avail = (seg['avail_bytes'] as num?)?.toInt();
    final pct = (seg['use_pct'] as num?)?.toInt();
    final locked = seg['locked'] == true;
    final mps = _segmentMountpoints(seg);
    final currentMp = activeMount.isNotEmpty && mps.contains(activeMount)
        ? activeMount
        : (mps.isNotEmpty ? mps.first : '');

    // Derive mount-specific flags from the active matching volume when available.
    Map<String, dynamic>? activeVol;
    if (!isUnallocated) {
      for (final p in parts) {
        final pid = '${p['segment_id'] ?? p['part_name'] ?? p['name'] ?? ''}';
        if (pid != segId) continue;
        final pmp = '${p['mountpoint'] ?? ''}'.trim();
        if (currentMp.isNotEmpty && pmp == currentMp) {
          activeVol = p;
          break;
        }
        activeVol ??= p;
      }
    }
    final metaSrc = activeVol ?? seg;
    final fstype = '${metaSrc['fstype'] ?? seg['fstype'] ?? ''}'.trim();
    final compress = '${metaSrc['compress'] ?? ''}'.trim();
    final badges = <String>[
      if (fstype.isNotEmpty) fstype,
      if (metaSrc['encrypted'] == true) 'LUKS',
      if (locked) tr('Locked'),
      if (compress.isNotEmpty) compress else if (metaSrc['compressed'] == true) tr('Compressed'),
      if (metaSrc['fstab'] == true) 'fstab',
      if (metaSrc['readonly'] == true) 'RO',
    ];

    final usageBarColor = pct == null
        ? scheme.primary
        : (pct >= 90 ? scheme.error : (pct >= 80 ? Colors.amber.shade700 : scheme.primary));

    return Container(
      key: ValueKey('partition-overview-$driveKey'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Row 1: Identity (swatch, name, /dev/name, total capacity)
          Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: isUnallocated ? scheme.surfaceContainerHighest : swatchColor,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(
                    color: isUnallocated ? scheme.outline : swatchColor.withValues(alpha: 0.9),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  displayName,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (devName.isNotEmpty && displayName != '/dev/$devName') ...[
                const SizedBox(width: 8),
                Text(
                  '/dev/$devName',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
              const Spacer(),
              Text(
                _fmtBytes(sz),
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Row 2: Used / Free Space summary
          if (isUnallocated)
            Row(
              children: [
                Text(
                  tr('No filesystem'),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                const Spacer(),
                Text(
                  '${_fmtBytes(sz)} ${tr('free')}',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            )
          else if (pct != null && used != null && avail != null) ...[
            Row(
              children: [
                Text(
                  '${_fmtBytes(used)} ${tr('used')} ($pct%)',
                  style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
                ),
                const Spacer(),
                Text(
                  '${_fmtBytes(avail)} ${tr('free')}',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (pct / 100.0).clamp(0.0, 1.0),
                minHeight: 6,
                color: usageBarColor,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
          ] else
            Row(
              children: [
                if (locked) ...[
                  Icon(Icons.lock_outline, size: 14, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 5),
                ],
                Text(
                  locked
                      ? 'LUKS · ${tr('Locked')}'
                      : (currentMp.isNotEmpty ? currentMp : tr('Unmounted')),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                const Spacer(),
                Text(
                  tr('Usage unavailable'),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          // Row 3: Format type badges + Mountpoints + Open folder
          if (badges.isNotEmpty || mps.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (badges.isNotEmpty) ...[
                        Text(
                          tr('Format'),
                          style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        for (final b in badges)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              b,
                              style: theme.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w500),
                            ),
                          ),
                      ],
                      if (mps.length > 1)
                        for (final mp in mps)
                          InkWell(
                            borderRadius: BorderRadius.circular(5),
                            onTap: () => _selectSegment(driveKey, seg, mountpoint: mp),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: mp == currentMp
                                    ? scheme.primary.withValues(alpha: 0.22)
                                    : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: mp == currentMp
                                      ? scheme.primary.withValues(alpha: 0.7)
                                      : Colors.transparent,
                                ),
                              ),
                              child: Text(
                                mp,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontWeight: mp == currentMp ? FontWeight.w600 : FontWeight.w400,
                                ),
                              ),
                            ),
                          )
                      else if (mps.length == 1 && mps.first != displayName)
                        Text(
                          mps.first,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                if (currentMp.startsWith('/')) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: tr('Open folder'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _openFolder(currentMp),
                    icon: const Icon(Icons.folder_open_outlined, size: 18),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPartitionRow(
    BuildContext context, {
    required String driveKey,
    required Map<String, dynamic> part,
    required List<Map<String, dynamic>> segments,
    required Map<String, int> segIndexById,
    required String selectedSegmentId,
    required String activeMount,
    required ColorScheme scheme,
  }) {
    final pname = '${part['name'] ?? ''}';
    final segId = '${part['segment_id'] ?? part['part_name'] ?? pname}';
    final segIdx = segIndexById[segId] ?? 0;
    final swatchColor = segIdx < segments.length
        ? _segmentColor(segments[segIdx], segIdx, scheme)
        : _kSegmentPalette[segIdx % _kSegmentPalette.length];

    final mp = '${part['mountpoint'] ?? ''}';
    final lbl = '${part['label'] ?? ''}';
    final fstype = '${part['fstype'] ?? 'unknown'}';
    final sz = (part['size_bytes'] as num?)?.toInt() ?? 0;
    final used = (part['used_bytes'] as num?)?.toInt() ?? 0;
    final avail = (part['avail_bytes'] as num?)?.toInt() ?? 0;
    final pct = (part['use_pct'] as num?)?.toInt();

    final isSegSelected = segId == selectedSegmentId;
    final isExactActive = isSegSelected && (mp.isEmpty || activeMount.isEmpty || mp == activeMount);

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

    return Material(
      color: isExactActive
          ? scheme.primary.withValues(alpha: 0.12)
          : (isSegSelected ? scheme.primary.withValues(alpha: 0.05) : Colors.transparent),
      child: ListTile(
        selected: isExactActive,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        leading: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: swatchColor,
            shape: BoxShape.circle,
          ),
        ),
        minLeadingWidth: 16,
        title: Text(title, style: Theme.of(context).textTheme.bodyMedium),
        subtitle: Text(sub, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        onTap: segIdx >= 0 && segIdx < segments.length
            ? () => _selectSegment(driveKey, segments[segIdx], mountpoint: mp.isNotEmpty ? mp : null)
            : null,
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
      ),
    );
  }
}

class _InteractivePartitionBar extends StatefulWidget {
  const _InteractivePartitionBar({
    super.key,
    required this.driveSize,
    required this.segments,
    required this.selectedIndex,
    required this.onSelect,
  });

  final int driveSize;
  final List<Map<String, dynamic>> segments;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  State<_InteractivePartitionBar> createState() => _InteractivePartitionBarState();
}

class _InteractivePartitionBarState extends State<_InteractivePartitionBar> {
  bool _focused = false;

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || widget.segments.isEmpty) {
      return KeyEventResult.ignored;
    }
    final last = widget.segments.length - 1;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onSelect(max(0, widget.selectedIndex - 1));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onSelect(min(last, widget.selectedIndex + 1));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.home) {
      widget.onSelect(0);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.end) {
      widget.onSelect(last);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selectedSeg = widget.selectedIndex >= 0 && widget.selectedIndex < widget.segments.length
        ? widget.segments[widget.selectedIndex]
        : null;
    final semanticLabel = selectedSeg != null ? _segmentDisplayName(selectedSeg) : '';

    return Focus(
      onFocusChange: (f) => setState(() => _focused = f),
      onKeyEvent: _handleKey,
      child: Semantics(
        label: semanticLabel,
        selected: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final rects = _computeSegmentRects(width, widget.driveSize, widget.segments);
            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) {
                  final hit = _hitTestSegment(details.localPosition.dx, rects);
                  if (hit != null) widget.onSelect(hit);
                },
                child: SizedBox(
                  height: 46,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _PartitionBarPainter(
                      driveSize: widget.driveSize,
                      segments: widget.segments,
                      rects: rects,
                      selectedIndex: widget.selectedIndex,
                      focused: _focused,
                      scheme: scheme,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PartitionBarPainter extends CustomPainter {
  _PartitionBarPainter({
    required this.driveSize,
    required this.segments,
    required this.rects,
    required this.selectedIndex,
    required this.focused,
    required this.scheme,
  });

  final int driveSize;
  final List<Map<String, dynamic>> segments;
  final List<_SegmentRect> rects;
  final int selectedIndex;
  final bool focused;
  final ColorScheme scheme;

  static const double _barHeight = 36.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4 || size.height <= 4) return;
    final barRect = Rect.fromLTWH(0, 0, size.width, _barHeight);
    final rrect = RRect.fromRectAndRadius(barRect, const Radius.circular(8));

    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(barRect, Paint()..color = scheme.surfaceContainerHighest);

    _SegmentRect? selectedRect;
    for (final sr in rects) {
      final seg = segments[sr.index];
      final isSelected = sr.index == selectedIndex;
      if (isSelected) selectedRect = sr;
      final drawW = max(0.0, sr.width - 1.5);
      if (drawW <= 0) continue;
      final segRect = Rect.fromLTWH(sr.left, 0, drawW, _barHeight);
      final isUnallocated = seg['kind'] == 'unallocated';

      if (isUnallocated) {
        canvas.drawRect(segRect, Paint()..color = scheme.surfaceContainerHigh);
        // Subtle diagonal hatching for unallocated space
        canvas.save();
        canvas.clipRect(segRect);
        final hatch = Paint()
          ..color = scheme.onSurface.withValues(alpha: 0.14)
          ..strokeWidth = 1.2;
        for (var dx = -_barHeight; dx < drawW + _barHeight; dx += 7.0) {
          canvas.drawLine(
            Offset(sr.left + dx, _barHeight),
            Offset(sr.left + dx + _barHeight, 0),
            hatch,
          );
        }
        canvas.restore();
      } else {
        final base = _segmentColor(seg, sr.index, scheme);
        final pct = (seg['use_pct'] as num?)?.toInt();
        if (pct == null) {
          // Unmounted or locked partition: distinct muted fill
          canvas.drawRect(segRect, Paint()..color = base.withValues(alpha: 0.36));
        } else {
          // Free space tint + saturated used fill
          canvas.drawRect(segRect, Paint()..color = base.withValues(alpha: 0.25));
          if (pct > 0) {
            final usedW = max(2.0, drawW * (pct / 100.0));
            canvas.drawRect(
              Rect.fromLTWH(sr.left, 0, min(usedW, drawW), _barHeight),
              Paint()..color = base.withValues(alpha: 0.86),
            );
          }
        }
      }

      // Inline short label when segment is wide enough
      if (drawW >= 54) {
        final label = _segmentShortLabel(seg);
        final tp = TextPainter(
          text: TextSpan(
            text: label,
            style: TextStyle(
              color: isUnallocated
                  ? scheme.onSurfaceVariant
                  : scheme.onSurface.withValues(alpha: 0.94),
              fontSize: 11,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              shadows: isUnallocated
                  ? null
                  : [Shadow(color: scheme.surface.withValues(alpha: 0.65), blurRadius: 3)],
            ),
          ),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: drawW - 12);
        tp.paint(canvas, Offset(sr.left + 6, (_barHeight - tp.height) / 2.0));
      }
    }
    canvas.restore();

    // Subtle outer border (stronger when keyboard-focused)
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = focused ? 1.8 : 1.0
        ..color = focused
            ? scheme.primary
            : scheme.outlineVariant.withValues(alpha: 0.55),
    );

    // High-contrast selection highlight + downward pointer triangle
    if (selectedRect != null) {
      final selW = max(2.0, selectedRect.width - 1.5);
      final selRect = Rect.fromLTWH(selectedRect.left + 1.0, 1.0, max(1.0, selW - 2.0), _barHeight - 2.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(selRect, const Radius.circular(6)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..color = scheme.onSurface,
      );

      final cx = (selectedRect.left + selW / 2.0).clamp(10.0, size.width - 10.0);
      final tri = Path()
        ..moveTo(cx - 5.5, _barHeight + 8.0)
        ..lineTo(cx, _barHeight + 2.0)
        ..lineTo(cx + 5.5, _barHeight + 8.0)
        ..close();
      canvas.drawPath(tri, Paint()..color = scheme.onSurface.withValues(alpha: 0.85));
    }
  }

  @override
  bool shouldRepaint(covariant _PartitionBarPainter old) =>
      old.driveSize != driveSize ||
      old.segments != segments ||
      old.selectedIndex != selectedIndex ||
      old.focused != focused ||
      old.scheme != scheme;
}
