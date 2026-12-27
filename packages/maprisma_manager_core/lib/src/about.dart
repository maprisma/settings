import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'context.dart';

/// The About page (COSMIC Settings' About), read only: device name, hardware (model, memory,
/// processor, graphics, disks) and the system (OS, architecture, kernel, desktop, windowing
/// system). Files through the paths' root and /proc (fakes in tests), tools by name.
final class AboutService {
  AboutService(this.ctx);
  final Ctx ctx;

  String _read(String absolute) {
    try {
      return File(ctx.paths.sys(absolute)).readAsStringSync().trim();
    } on FileSystemException {
      return '';
    }
  }

  String _proc(String name) {
    try {
      return File(p.join(ctx.paths.proc, name)).readAsStringSync();
    } on FileSystemException {
      return '';
    }
  }

  Future<String> _out(List<String> argv) async {
    if (ctx.runner.which(argv.first) == null) return '';
    final r = await ctx.runner.run(argv, timeout: const Duration(seconds: 8));
    return r.ok ? r.stdout : '';
  }

  /// "Advanced Micro Devices, Inc. [AMD/ATI] Navi 31 [Radeon RX 7900 XT] (rev c8)" → its last
  /// bracketed name ("Radeon RX 7900 XT"), else the text after the class.
  static String gpuName(String line) {
    final text = line.contains(': ') ? line.substring(line.indexOf(': ') + 2) : line;
    final brackets = RegExp(r'\[([^\]]+)\]').allMatches(text).toList();
    final name = brackets.length >= 2 ? brackets.last[1]! : text.replaceAll(RegExp(r'\s*\(rev [^)]*\)$'), '');
    final vendor = text.contains('AMD') ? 'AMD ' : text.contains('NVIDIA') ? 'NVIDIA ' : text.contains('Intel') ? 'Intel ' : '';
    return name.startsWith(vendor.trim()) ? name : '$vendor$name';
  }

  /// Bytes as "64 GB" / "2 TB" (powers of 1000, as disks are sold).
  static String size(num bytes) {
    const units = ['B', 'kB', 'MB', 'GB', 'TB', 'PB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= 1000 && i < units.length - 1) {
      v /= 1000;
      i++;
    }
    return '${v >= 100 || v == v.roundToDouble() ? v.round() : v.toStringAsFixed(1)} ${units[i]}';
  }

  Future<Map<String, dynamic>> get() async {
    String host = '';
    final hj = await _out(['hostnamectl', '--json=short']);
    if (hj.isNotEmpty) {
      try {
        final v = jsonDecode(hj);
        if (v is Map) host = '${v['PrettyHostname'] ?? v['StaticHostname'] ?? v['Hostname'] ?? ''}';
      } on FormatException {
        // fall back to the file
      }
    }
    if (host.isEmpty || host == 'null') host = _read('/etc/hostname');

    String model = [_read('/sys/class/dmi/id/sys_vendor'), _read('/sys/class/dmi/id/product_name')].where((x) => x.isNotEmpty && !x.contains('To be filled')).join(' ');
    final board = [_read('/sys/class/dmi/id/board_vendor'), _read('/sys/class/dmi/id/board_name')].where((x) => x.isNotEmpty).join(' ');
    if (board.isNotEmpty && (model.isEmpty || RegExp(r'MS-\d|System Product Name|Default string').hasMatch(model))) model = board;

    final mem = RegExp(r'MemTotal:\s+(\d+) kB').firstMatch(_proc('meminfo'))?.group(1);
    final cpuinfo = _proc('cpuinfo');
    final cpu = RegExp(r'^model name\s*:\s*(.+)$', multiLine: true).firstMatch(cpuinfo)?.group(1)?.trim();
    final threads = RegExp(r'^processor\s*:', multiLine: true).allMatches(cpuinfo).length;

    final gpus = [
      for (final l in (await _out(['lspci'])).split('\n'))
        if (RegExp(r'VGA compatible controller|3D controller|Display controller').hasMatch(l)) gpuName(l),
    ];

    var disk = 0;
    final lsblk = await _out(['lsblk', '-b', '-d', '-J', '-o', 'NAME,SIZE,TYPE']);
    if (lsblk.isNotEmpty) {
      try {
        for (final d in ((jsonDecode(lsblk) as Map)['blockdevices'] as List? ?? const [])) {
          final m = d as Map;
          if (m['type'] != 'disk' || '${m['name']}'.startsWith('zram') || '${m['name']}'.startsWith('loop')) continue;
          disk += (m['size'] as num?)?.toInt() ?? 0;
        }
      } on FormatException {
        // no disks then
      }
    }

    final os = RegExp(r'^PRETTY_NAME="?([^"\n]+)"?', multiLine: true).firstMatch(_read('/etc/os-release'))?.group(1);
    final kernel = _proc('sys/kernel/osrelease').trim();
    final arch = (await _out(['uname', '-m'])).trim();
    return {
      'hostname': host,
      'model': model,
      // Memory in GiB, as COSMIC shows it (disks in GB, as they are sold).
      'memory': mem == null ? '' : '${(int.parse(mem) / 1048576).toStringAsFixed(1)} GiB',
      'processor': cpu == null ? '' : (threads > 1 ? '$cpu × $threads' : cpu),
      'graphics': gpus,
      'disk': disk == 0 ? '' : size(disk),
      'os': os ?? '',
      'arch': arch,
      'kernel': kernel,
      'desktop': ctx.environment['XDG_CURRENT_DESKTOP'] ?? '',
      'session': ctx.environment['XDG_SESSION_TYPE'] ?? '',
    };
  }

  static int _asInt(Object? raw) {
    if (raw is int) return raw < 0 ? 0 : raw;
    if (raw is num) return raw < 0 ? 0 : raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? 0;
    return 0;
  }

  static int? _asPct(Object? raw) {
    if (raw is num) return raw.round().clamp(0, 100);
    if (raw is String) {
      final s = raw.trim().replaceAll('%', '');
      final v = int.tryParse(s);
      if (v != null) return v.clamp(0, 100);
    }
    return null;
  }

  static Map<String, dynamic> parseMeminfo(String text) {
    final vals = <String, int>{};
    for (final line in text.split('\n')) {
      final m = RegExp(r'^(\w+):\s+(\d+)\s+kB').firstMatch(line);
      if (m != null) vals[m.group(1)!] = int.parse(m.group(2)!) * 1024;
    }
    final total = vals['MemTotal'] ?? 0;
    final avail = vals['MemAvailable'] ?? vals['MemFree'] ?? 0;
    final used = total > 0 ? (total - avail).clamp(0, total) : 0;
    final swapTotal = vals['SwapTotal'] ?? 0;
    final swapFree = vals['SwapFree'] ?? 0;
    final swapUsed = swapTotal > 0 ? (swapTotal - swapFree).clamp(0, swapTotal) : 0;
    return {
      'total_bytes': total,
      'used_bytes': used,
      'avail_bytes': avail,
      'use_pct': total > 0 ? (used * 100 / total).round() : 0,
      'swap_total_bytes': swapTotal,
      'swap_used_bytes': swapUsed,
      'swap_pct': swapTotal > 0 ? (swapUsed * 100 / swapTotal).round() : 0,
    };
  }

  static Map<String, Map<String, Object>> parseMountsOptions(String text) {
    final out = <String, Map<String, Object>>{};
    for (final line in text.split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 4) continue;
      final mp = parts[1].replaceAll(r'\040', ' ');
      final opts = parts[3].split(',').toSet();
      var compress = '';
      for (final o in opts) {
        if (o.startsWith('compress=') || o.startsWith('compress-force=')) {
          compress = o.split('=')[1].split(':').first;
          break;
        }
      }
      out[mp] = {
        'fstype': parts[2],
        'compress': compress,
        'readonly': opts.contains('ro'),
      };
    }
    return out;
  }

  static Set<String> parseFstabMounts(String text) {
    final out = <String>{};
    for (final line in text.split('\n')) {
      final s = line.trim();
      if (s.isEmpty || s.startsWith('#')) continue;
      final parts = s.split(RegExp(r'\s+'));
      if (parts.length >= 2) out.add(parts[1].replaceAll(r'\040', ' '));
    }
    return out;
  }

  static List<(Map<String, dynamic>, bool)> _collectLeaves(Map<String, dynamic> node, [bool encrypted = false]) {
    final enc = encrypted || node['fstype'] == 'crypto_LUKS' || node['type'] == 'crypt';
    final children = node['children'] is List
        ? [for (final c in node['children'] as List) if (c is Map) Map<String, dynamic>.from(c)]
        : const <Map<String, dynamic>>[];
    if (children.isEmpty) return [(node, enc)];
    return [
      for (final child in children) ..._collectLeaves(child, enc),
    ];
  }

  static (Map<String, dynamic>, List<Map<String, dynamic>>) _resolvePartitionVolumes(
    Map<String, dynamic> node,
    Map<String, Map<String, Object>> mountsInfo,
    Set<String> fstabMounts,
  ) {
    final leaves = _collectLeaves(node);
    final physSize = _asInt(node['size']);
    final partName = '${node['name'] ?? ''}'.trim();
    final partLabel = '${node['partlabel'] ?? ''}'.trim();
    final nodeFstype = '${node['fstype'] ?? ''}'.trim();
    final hasChildren = node['children'] is List && (node['children'] as List).isNotEmpty;
    final volumes = <Map<String, dynamic>>[];
    final segMountpoints = <String>[];
    int? maxPct;
    var totalUsed = 0;
    var totalAvail = 0;
    var totalFs = 0;
    var leavesWithUsage = 0;
    var anyEncrypted = nodeFstype == 'crypto_LUKS' || node['type'] == 'crypt';
    var anyFstab = false;
    var allReadonly = true;
    var segLabel = '${node['label'] ?? ''}'.trim();
    var segFstype = nodeFstype;
    var segCompress = '';

    for (final (leaf, enc) in leaves) {
      final leafSize = _asInt(leaf['size']) > 0 ? _asInt(leaf['size']) : physSize;
      final usedB = _asInt(leaf['fsused']);
      final availB = _asInt(leaf['fsavail']);
      var pct = _asPct(leaf['fsuse%']);
      if (pct == null && usedB > 0 && (usedB + availB) > 0) {
        pct = (usedB * 100 / (usedB + availB)).round();
      }
      final rawMps = leaf['mountpoints'];
      final mps = <String>[];
      if (rawMps is List) {
        for (final m in rawMps) {
          if (m is String && m.isNotEmpty && !mps.contains(m)) mps.add(m);
        }
      }
      if (mps.isEmpty) {
        final single = '${leaf['mountpoint'] ?? ''}';
        mps.add(single);
      }
      final fstype = '${leaf['fstype'] ?? node['fstype'] ?? ''}'.trim();
      final label = '${leaf['label'] ?? node['label'] ?? ''}'.trim();
      if (segLabel.isEmpty && label.isNotEmpty) segLabel = label;
      if (fstype.isNotEmpty && (segFstype.isEmpty || segFstype == 'crypto_LUKS')) {
        segFstype = fstype;
      }
      if (enc) anyEncrypted = true;
      if (pct != null) {
        leavesWithUsage++;
        maxPct = maxPct == null ? pct : (pct > maxPct ? pct : maxPct);
        totalUsed += usedB;
        totalAvail += availB;
        totalFs += (usedB + availB) > 0 ? (usedB + availB) : leafSize;
      }
      for (final mp in mps) {
        final minfo = mountsInfo[mp];
        final compress = '${minfo?['compress'] ?? ''}';
        final ro = node['ro'] == true || leaf['ro'] == true || minfo?['readonly'] == true;
        final isFstab = mp.isNotEmpty && fstabMounts.contains(mp);
        if (segCompress.isEmpty && compress.isNotEmpty) segCompress = compress;
        if (!ro) allReadonly = false;
        if (isFstab) anyFstab = true;
        if (mp.isNotEmpty && !segMountpoints.contains(mp)) segMountpoints.add(mp);
        volumes.add({
          'name': '${leaf['name'] ?? partName}'.trim(),
          'part_name': partName,
          'segment_id': partName,
          'label': label,
          'partlabel': partLabel,
          'fstype': fstype,
          'size_bytes': leafSize,
          'used_bytes': usedB,
          'avail_bytes': availB,
          'use_pct': pct,
          'mountpoint': mp,
          'encrypted': enc,
          'compress': compress,
          'readonly': ro,
          'fstab': isFstab,
        });
      }
    }
    if (segMountpoints.contains('/') && segMountpoints.first != '/') {
      segMountpoints.remove('/');
      segMountpoints.insert(0, '/');
    }
    final allLeavesHaveUsage = leaves.isNotEmpty && leavesWithUsage == leaves.length;
    final int? segPct;
    if (!allLeavesHaveUsage) {
      segPct = null;
    } else if (leaves.length > 1 && totalFs > 0) {
      segPct = (totalUsed * 100 / totalFs).round();
    } else {
      segPct = maxPct;
    }
    final locked = anyEncrypted && !hasChildren && nodeFstype == 'crypto_LUKS';
    final barSeg = <String, dynamic>{
      'id': partName,
      'kind': 'partition',
      'name': partName,
      'label': segLabel,
      'partlabel': partLabel,
      'fstype': segFstype,
      'size_bytes': physSize,
      'used_bytes': allLeavesHaveUsage ? totalUsed : null,
      'avail_bytes': allLeavesHaveUsage ? totalAvail : null,
      'use_pct': segPct,
      'mountpoints': segMountpoints,
      'encrypted': anyEncrypted,
      'locked': locked,
      'compress': segCompress,
      'readonly': volumes.isNotEmpty ? allReadonly : (node['ro'] == true),
      'fstab': anyFstab,
    };
    return (barSeg, volumes);
  }

  static List<Map<String, dynamic>> parseLsblkDrives(
    String rawJson,
    Map<String, Map<String, Object>> mountsInfo,
    Set<String> fstabMounts,
  ) {
    if (rawJson.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map || decoded['blockdevices'] is! List) return const [];
      final drives = <Map<String, dynamic>>[];
      for (final raw in decoded['blockdevices'] as List) {
        if (raw is! Map) continue;
        final dev = Map<String, dynamic>.from(raw);
        final name = '${dev['name'] ?? ''}'.trim();
        if (dev['type'] != 'disk' || name.startsWith('zram') || name.startsWith('loop') || name.startsWith('ram')) {
          continue;
        }
        final children = dev['children'] is List ? dev['children'] as List : const [];
        final segments = <Map<String, dynamic>>[];
        final volumes = <Map<String, dynamic>>[];
        for (final c in children) {
          if (c is Map) {
            final (seg, vols) = _resolvePartitionVolumes(Map<String, dynamic>.from(c), mountsInfo, fstabMounts);
            segments.add(seg);
            volumes.addAll(vols);
          }
        }
        if (children.isEmpty && dev['fstype'] != null) {
          final (seg, vols) = _resolvePartitionVolumes(dev, mountsInfo, fstabMounts);
          seg['kind'] = 'whole_disk';
          segments.add(seg);
          volumes.addAll(vols);
        }
        final driveSize = _asInt(dev['size']);
        final physicalChildren = [
          for (final c in children)
            if (c is Map) c,
        ];
        final allPhysicalParts = physicalChildren.isNotEmpty &&
            physicalChildren.every((c) => c['type'] == 'part');
        final allocated = segments.fold<int>(0, (acc, s) => acc + ((s['size_bytes'] as num?)?.toInt() ?? 0));
        final unallocated = driveSize - allocated;
        if (allPhysicalParts && driveSize > 0 && unallocated >= 16 * 1024 * 1024) {
          segments.add({
            'id': '$name:unallocated',
            'kind': 'unallocated',
            'name': '',
            'label': '',
            'partlabel': '',
            'fstype': '',
            'size_bytes': unallocated,
            'used_bytes': null,
            'avail_bytes': null,
            'use_pct': null,
            'mountpoints': const <String>[],
            'encrypted': false,
            'locked': false,
            'compress': '',
            'readonly': false,
            'fstab': false,
          });
        }
        drives.add({
          'name': name,
          'model': '${dev['model'] ?? ''}'.trim(),
          'transport': '${dev['tran'] ?? ''}'.trim(),
          'removable': dev['rm'] == true,
          'size_bytes': driveSize,
          'segments': segments,
          'partitions': volumes,
        });
      }
      return drives;
    } on FormatException {
      return const [];
    }
  }

  Future<Map<String, dynamic>> storageOverview() async {
    final mem = parseMeminfo(_proc('meminfo'));
    final mountsInfo = parseMountsOptions(_proc('mounts'));
    final fstabMounts = parseFstabMounts(_read('/etc/fstab'));

    final lsblkOut = await _out([
      'lsblk', '-J', '-b', '-o',
      'NAME,KNAME,SIZE,FSTYPE,FSUSED,FSAVAIL,FSUSE%,MOUNTPOINTS,LABEL,PARTLABEL,TYPE,RO,RM,TRAN,MODEL',
    ]);
    final drives = parseLsblkDrives(lsblkOut, mountsInfo, fstabMounts);

    final base = await get();
    final pacOut = await _out(['pacman', '-Qq']);
    final pkgCount = pacOut.isEmpty
        ? ''
        : '${pacOut.split('\n').where((l) => l.trim().isNotEmpty).length}';
    final audioSrv = ctx.runner.which('pw-cli') != null
        ? 'PipeWire'
        : (ctx.runner.which('pactl') != null ? 'PulseAudio' : '');
    final netSrv = ctx.runner.which('nmcli') != null
        ? 'NetworkManager'
        : (ctx.runner.which('iwctl') != null ? 'iwd' : '');

    return {
      'hardware': {
        'model': base['model'] ?? '',
        'cpu': base['processor'] ?? '',
        'graphics': base['graphics'] ?? const [],
        'memory': mem,
      },
      'software': {
        'os': base['os'] ?? '',
        'kernel': base['kernel'] ?? '',
        'arch': base['arch'] ?? '',
        'desktop': base['desktop'] ?? '',
        'session': base['session'] ?? '',
        'packages': pkgCount,
        'audio': audioSrv,
        'network': netSrv,
      },
      'drives': drives,
    };
  }
}
