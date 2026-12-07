/// End-user Desktop Compatibility Monitor for Maprisma Settings:
/// combines fast local read-only probes for installed Maprisma apps with the
/// curated remote advisory feed (`https://maprisma.com/api/compat.json`).
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart' show atomicPrivateWrite, makePrivateFolder;
import 'package:maprisma_core_kit/net.dart';
import 'package:path/path.dart' as p;

import 'catalog.dart';
import 'context.dart';
import 'dir_list.dart' show readTextCapped;
import 'paths.dart' show appFolder;
import 'status.dart';
import 'translations.dart';

/// Public HTTPS advisory feed published by Maprisma Dev Monitor on Netcup.
const defaultCompatFeedUrl = 'https://maprisma.com/api/compat.json';

/// How long a fetched advisory feed counts as fresh before revalidating via ETag.
const compatFeedTtl = Duration(hours: 6);

/// Max accepted advisory feed size (512 KiB) and local state/cache JSON size (256 KiB).
const _maxFeedBytes = 512 * 1024;
const _maxLocalJsonBytes = 256 * 1024;
const _maxStoredKeys = 200;

/// Desktop and CachyOS runtime packages tracked for compatibility checks.
const compatTrackedPackages = <String>[
  'hyprland',
  'quickshell',
  'quickshell-git',
  'plasma-desktop',
  'kwin',
  'kglobalaccel',
  'cosmic-session',
  'cosmic-comp',
  'cosmic-panel',
  'cosmic-applets',
  'gtk3',
  'qt6-base',
  'wayland',
  'pipewire',
  'python',
  'icu',
  'openssl',
];

final _ctrlChars = RegExp(r'[\x00-\x1f\x7f]');

/// Strips terminal control characters and caps untrusted text length.
String sanitizeCompatText(Object? raw, {int maxLength = 300}) {
  if (raw is! String) return '';
  final cleaned = raw.replaceAll(_ctrlChars, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return cleaned.length <= maxLength ? cleaned : '${cleaned.substring(0, maxLength - 1)}…';
}

/// Strips Arch epoch (`1:1.12.0-1.1` -> `1.12.0`), leading `v`, and pkgrel.
String normalizeCompatVersion(String raw) {
  var v = raw.trim();
  if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
  final colon = v.indexOf(':');
  if (colon > 0 && RegExp(r'^\d+$').hasMatch(v.substring(0, colon))) {
    v = v.substring(colon + 1);
  }
  final dash = v.lastIndexOf('-');
  if (dash > 0) {
    final tail = v.substring(dash + 1);
    if (RegExp(r'^[0-9]+(\.[0-9]+)?$').hasMatch(tail)) {
      v = v.substring(0, dash);
    }
  }
  return v;
}

/// Pacman/semver segment comparison (negative: a < b, 0: equal, positive: a > b).
int compareCompatVersions(String a, String b) {
  List<Object> tok(String s) => [
    for (final m in RegExp(r'(\d+|[A-Za-z]+)').allMatches(normalizeCompatVersion(s)))
      int.tryParse(m.group(0)!) ?? m.group(0)!.toLowerCase(),
  ];
  final ta = tok(a), tb = tok(b);
  final len = ta.length > tb.length ? ta.length : tb.length;
  for (var i = 0; i < len; i++) {
    final va = i < ta.length ? ta[i] : 0;
    final vb = i < tb.length ? tb[i] : 0;
    if (va is int && vb is int) {
      final c = va.compareTo(vb);
      if (c != 0) return c;
    } else if (va is String && vb is String) {
      final c = va.compareTo(vb);
      if (c != 0) return c;
    } else {
      return va is int ? 1 : -1;
    }
  }
  return 0;
}

/// Parses `pacman -Q` output lines (`<name> <ver>`).
Map<String, String> parseCompatPacmanQuery(String output) {
  final out = <String, String>{};
  for (final line in output.split('\n')) {
    final s = line.trim();
    final idx = s.indexOf(' ');
    if (idx > 0) out[s.substring(0, idx)] = s.substring(idx + 1).trim();
  }
  return out;
}

/// Parses `ldd` output for missing shared libraries (`foo.so => not found`).
List<String> parseCompatLddMissing(String output) => [
  for (final line in output.split('\n'))
    if (line.contains('=> not found')) sanitizeCompatText(line.split('=>').first, maxLength: 80),
].where((s) => s.isNotEmpty).toList();

String? _optStr(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

/// Evaluates `compat.json` advisories defensively against [desktop], [installedPackages],
/// and [installedApps] (map of app id -> installed version string or empty).
/// Malformed entries are skipped individually without breaking the check.
List<Map<String, dynamic>> evaluateCompatAdvisories({
  required Map<String, dynamic> manifest,
  required String desktop,
  required Map<String, String> installedPackages,
  required Map<String, String> installedApps,
  String language = 'en',
}) {
  final rawAdvisories = manifest['advisories'];
  if (rawAdvisories is! List) return const [];
  final findings = <Map<String, dynamic>>[];

  for (final entry in rawAdvisories) {
    if (entry is! Map) continue;
    final status = _optStr(entry['status']) ?? 'investigating';
    if (status == 'resolved' || status == 'draft') continue;

    final rawDesktops = entry['desktops'];
    if (rawDesktops is! List) continue;
    final desktops = [for (final d in rawDesktops) if (d is String) d.toLowerCase()];
    if (desktops.isNotEmpty && !desktops.contains(desktop.toLowerCase()) && !desktops.contains('all')) {
      continue;
    }

    final trigger = entry['trigger'];
    if (trigger is! Map) continue;
    final pkgName = _optStr(trigger['package']);
    if (pkgName == null) continue;
    final pkgVer = installedPackages[pkgName];
    if (pkgVer == null || pkgVer.isEmpty) continue;

    final minVerRaw = trigger['min_version'];
    final maxVerRaw = trigger['max_version'];
    // Reject non-string, non-null range bounds instead of crashing.
    if (minVerRaw != null && minVerRaw is! String) continue;
    if (maxVerRaw != null && maxVerRaw is! String) continue;
    final minVer = _optStr(minVerRaw);
    final maxVer = _optStr(maxVerRaw);
    if (minVer != null && compareCompatVersions(pkgVer, minVer) < 0) continue;
    if (maxVer != null && compareCompatVersions(pkgVer, maxVer) > 0) continue;

    final advisoryId = sanitizeCompatText(entry['id'], maxLength: 80);
    if (advisoryId.isEmpty) continue;

    final rawSeverity = (_optStr(entry['severity']) ?? 'warning').toLowerCase();
    final severity = (rawSeverity == 'info' || rawSeverity == 'warning' || rawSeverity == 'breaking')
        ? rawSeverity
        : 'warning';

    final titleMap = entry['title'] is Map ? entry['title'] as Map : const <Object?, Object?>{};
    final hintMap = entry['hint'] is Map ? entry['hint'] as Map : const <Object?, Object?>{};
    final title = sanitizeCompatText(titleMap[language] ?? titleMap['en'] ?? advisoryId, maxLength: 120);
    final baseHint = sanitizeCompatText(hintMap[language] ?? hintMap['en'] ?? '', maxLength: 360);

    final rawApps = entry['affected_apps'];
    if (rawApps is! List) continue;
    for (final appSpec in rawApps) {
      if (appSpec is! Map) continue;
      final rawId = _optStr(appSpec['id']);
      if (rawId == null) continue;
      final appId = canonicalAppId(rawId);
      if (!installedApps.containsKey(appId)) continue;

      final fixedRaw = appSpec['fixed_in'];
      if (fixedRaw != null && fixedRaw is! String) continue;
      final fixedIn = _optStr(fixedRaw);
      final appVer = installedApps[appId] ?? '';
      if (fixedIn != null && appVer.isNotEmpty && compareCompatVersions(appVer, fixedIn) >= 0) {
        continue; // User already has the fixed version installed.
      }

      final hasFix = fixedIn != null;
      final hint = hasFix
          ? trf('{0} (fixed in {1})', [baseHint.isEmpty ? title : baseHint, fixedIn])
          : (baseHint.isEmpty ? title : baseHint);

      // Stable key independent of pkgrel rebuilds so notifications & dismissals stick.
      findings.add({
        'key': 'advisory:$advisoryId:$appId',
        'id': advisoryId,
        'app': appId,
        'source': 'advisory',
        'status': status,
        'kind': hasFix ? 'fix_available' : 'known_issue',
        'severity': severity,
        'package': pkgName,
        'packageVersion': pkgVer,
        'fixedIn': ?fixedIn,
        'title': title,
        'hint': hint,
      });
    }
  }
  return findings;
}

/// End-user Desktop Compatibility service wired into [CoreService].
final class CompatService {
  CompatService(
    this.ctx, {
    Fetcher? fetcher,
    this.pacmanPollInterval = const Duration(seconds: 2),
    this.pacmanSettleDelay = const Duration(seconds: 15),
    this.pacmanMaxWait = const Duration(minutes: 10),
  }) : _fetcher = fetcher ?? IoFetcher(timeout: const Duration(seconds: 8), userAgent: 'maprisma-settings');

  final Ctx ctx;
  final Fetcher _fetcher;
  final Duration pacmanPollInterval;
  final Duration pacmanSettleDelay;
  final Duration pacmanMaxWait;

  String get _cacheDir => p.join(ctx.paths.cache, appFolder);
  String get _feedCacheFile => p.join(_cacheDir, 'compat-feed.json');
  String get _reportCacheFile => p.join(_cacheDir, 'compat-report.json');
  String get _dismissedFile => p.join(ctx.paths.managerState, 'compat-dismissed.json');
  String get _notifiedFile => p.join(ctx.paths.managerState, 'compat-notified.json');

  String get _feedUrl => ctx.environment['MAPRISMA_COMPAT_FEED_URL'] ?? defaultCompatFeedUrl;

  /// Returns cached compatibility report only when desktop, language, installed
  /// app versions, and tracked package versions still match (and within TTL);
  /// otherwise re-evaluates immediately (reusing cached feed when within TTL).
  Future<Map<String, dynamic>> status({bool allowNetwork = true}) async {
    final cached = _readOwnJsonMap(_reportCacheFile);
    if (cached != null) {
      final checkedAt = DateTime.tryParse('${cached['checkedAt'] ?? ''}');
      final fresh = checkedAt != null && ctx.clock().toUtc().difference(checkedAt) < compatFeedTtl;
      final sameDesktop = cached['desktop'] == ctx.desktop.name;
      final sameLang = cached['language'] == currentLanguage;
      if (fresh && sameDesktop && sameLang) {
        final currentPkgs = await _readInstalledPackages();
        final currentApps = (await _readInstalledApps()).versions;
        if (_stringMapsEqual(cached['packages'], currentPkgs) &&
            _stringMapsEqual(cached['installedApps'], currentApps)) {
          return _decorateReport(cached);
        }
      }
    }
    return check(forceFeed: false, allowNetwork: allowNetwork);
  }

  /// Runs local read-only probes for installed Maprisma apps + advisory feed match.
  Future<Map<String, dynamic>> check({
    bool forceFeed = true,
    bool allowNetwork = true,
    bool notify = false,
    bool waitForPacman = false,
  }) async {
    if (waitForPacman) {
      final ready = await _waitForPacmanUnlock();
      if (!ready) {
        // Pacman stayed locked too long: return last cached report without false positives.
        final cached = _readOwnJsonMap(_reportCacheFile);
        if (cached != null) return _decorateReport({...cached, 'deferred': 'pacman_locked'});
        return {
          'checkedAt': ctx.clock().toUtc().toIso8601String(),
          'desktop': ctx.desktop.name,
          'deferred': 'pacman_locked',
          'findings': const <Object>[],
          'byApp': const <String, Object>{},
          'bannerDismissed': false,
          'backgroundEnabled': ctx.settings.compatBackground,
        };
      }
    }

    final now = ctx.clock().toUtc();
    final desktop = ctx.desktop.name;

    // 1. Collect installed desktop & CachyOS runtime package versions.
    final installedPackages = await _readInstalledPackages();

    // 2. Collect installed Maprisma apps & their versions via StatusReader.
    final appsInfo = await _readInstalledApps();
    final installedApps = appsInfo.versions;
    final installedAppNames = appsInfo.names;

    // 3. Fast local read-only probes on installed Maprisma apps.
    final findings = <Map<String, dynamic>>[];
    findings.addAll(await _runLocalProbes(desktop, installedPackages, installedApps));

    // 4. Fetch/load remote compat.json advisory feed & evaluate against installed apps.
    final feedResult = await _loadAdvisoryFeed(force: forceFeed, allowNetwork: allowNetwork, now: now);
    if (feedResult.manifest != null) {
      findings.addAll(evaluateCompatAdvisories(
        manifest: feedResult.manifest!,
        desktop: desktop,
        installedPackages: installedPackages,
        installedApps: installedApps,
        language: currentLanguage,
      ));
    }

    // Group findings by app id for fast UI lookup.
    final byApp = <String, List<Map<String, dynamic>>>{};
    for (final f in findings) {
      final appId = '${f['app'] ?? ''}';
      if (appId.isEmpty) continue;
      byApp.putIfAbsent(appId, () => []).add(f);
    }

    final report = <String, dynamic>{
      'checkedAt': now.toIso8601String(),
      'desktop': desktop,
      'language': currentLanguage,
      'desktopVersion': _primaryDesktopVersion(desktop, installedPackages),
      'packages': installedPackages,
      'installedApps': installedApps,
      'feedStatus': feedResult.status,
      'findings': findings,
      'byApp': byApp,
      'backgroundEnabled': ctx.settings.compatBackground,
    };
    _writeJsonPrivate(_reportCacheFile, report);

    final decorated = _decorateReport(report);
    if (notify && ctx.settings.compatBackground) {
      await _notifyNewFindings(decorated, installedAppNames);
    }
    return decorated;
  }

  /// Dismisses only the summary banner for the current finding set (keeping per-app
  /// "Update needed" badges visible), or resets banner dismissal when `reset: true`.
  Future<Map<String, dynamic>> dismiss(Map<String, dynamic> params) async {
    if (params['reset'] == true) {
      _writeJsonPrivate(_dismissedFile, {'bannerSignature': ''});
      return status(allowNetwork: false);
    }
    final current = _readOwnJsonMap(_reportCacheFile);
    final sig = _bannerSignatureFor((current?['findings'] as List?) ?? const []);
    _writeJsonPrivate(_dismissedFile, {'bannerSignature': sig});
    return status(allowNetwork: false);
  }

  /// Enables or disables the `systemd --user` background path & timer units.
  /// When disabling, missing systemctl or missing units are treated as success so the user
  /// can always turn the toggle off cleanly. Returns an error string only when enabling fails.
  Future<String?> setBackgroundEnabled(bool enabled) async {
    if (ctx.paths.root != '/') return null; // never touch host systemd in tests
    if (ctx.runner.which('systemctl') == null) {
      return enabled ? tr('systemctl is not available') : null;
    }
    final verb = enabled ? 'enable' : 'disable';
    final res = await ctx.runner.run(
      ['systemctl', '--user', verb, '--now', 'maprisma-compat-check.path', 'maprisma-compat-check.timer'],
      timeout: const Duration(seconds: 10),
    );
    if (!res.ok) {
      if (!enabled) return null; // Disabling an absent/inactive unit is already off.
      final msg = sanitizeCompatText(res.stderr.isNotEmpty ? res.stderr : res.stdout, maxLength: 180);
      return msg.isEmpty ? trf('systemctl exited with code {0}', [res.code]) : msg;
    }
    return null;
  }

  Future<bool> _waitForPacmanUnlock() async {
    final lockPath = ctx.paths.sys('/var/lib/pacman/db.lck');
    var sawLock = false;
    final deadline = ctx.clock().add(pacmanMaxWait);
    while (FileSystemEntity.typeSync(lockPath, followLinks: false) != FileSystemEntityType.notFound) {
      sawLock = true;
      if (!ctx.clock().isBefore(deadline)) return false;
      if (pacmanPollInterval > Duration.zero) {
        await Future<void>.delayed(pacmanPollInterval);
      }
    }
    if (sawLock && pacmanSettleDelay > Duration.zero) {
      await Future<void>.delayed(pacmanSettleDelay);
    }
    return FileSystemEntity.typeSync(lockPath, followLinks: false) == FileSystemEntityType.notFound;
  }

  Future<Map<String, String>> _readInstalledPackages() async {
    if (ctx.runner.which('pacman') == null) return const {};
    final res = await ctx.runner.run(['pacman', '-Q', ...compatTrackedPackages]);
    return parseCompatPacmanQuery(res.stdout);
  }

  Future<({Map<String, String> versions, Map<String, String> names})> _readInstalledApps() async {
    final appStatuses = await StatusReader(ctx).apps();
    final versions = <String, String>{};
    final names = <String, String>{};
    for (final a in appStatuses) {
      final state = a['state'];
      if (state != 'installed' && state != 'partial') continue;
      final id = '${a['id']}';
      versions[id] = '${(a['versions'] as Map?)?['installed'] ?? ''}';
      names[id] = '${a['name'] ?? id}';
    }
    return (versions: versions, names: names);
  }

  Future<List<Map<String, dynamic>>> _runLocalProbes(
    String desktop,
    Map<String, String> pkgs,
    Map<String, String> installedApps,
  ) async {
    final out = <Map<String, dynamic>>[];

    // A. ELF shared-library check (`ldd`) on key executables of installed Maprisma apps.
    if (ctx.runner.which('ldd') != null) {
      for (final app in catalog) {
        if (!installedApps.containsKey(app.id)) continue;
        final keyPath = _keyExecutableFor(app);
        if (keyPath == null) continue;
        final expanded = ctx.paths.expand(keyPath);
        if (!_isElf(expanded)) continue;
        final res = await ctx.runner.run(['ldd', expanded], timeout: const Duration(seconds: 6));
        final missing = parseCompatLddMissing(res.stdout);
        if (missing.isEmpty) continue;
        out.add({
          'key': 'local:ldd:${app.id}:${missing.first}',
          'id': 'local-missing-lib-${app.id}',
          'app': app.id,
          'source': 'local',
          'kind': 'local_probe_failed',
          'severity': 'breaking',
          'title': trf('Missing shared library ({0})', [missing.first]),
          'hint': trf('System library upgrade broke {0} (missing {1}). Update or reinstall the app.', [app.name, missing.join(', ')]),
        });
      }
    }

    // B. Active desktop contract probes.
    if (desktop == 'hyprland' && installedApps.containsKey('shell')) {
      if (ctx.runner.which('quickshell') == null && ctx.runner.which('qs') == null) {
        out.add({
          'key': 'local:hyprland:quickshell-missing',
          'id': 'local-quickshell-missing',
          'app': 'shell',
          'source': 'local',
          'kind': 'local_probe_failed',
          'severity': 'breaking',
          'title': tr('Quickshell is not installed'),
          'hint': tr('Maprisma Shell needs Quickshell on Hyprland.'),
        });
      }
    }

    if (desktop == 'kde') {
      final plasmaVer = pkgs['plasma-desktop'];
      final plasmaMajor = plasmaVer == null ? null : int.tryParse(normalizeCompatVersion(plasmaVer).split('.').first);
      if (plasmaMajor != null && installedApps.containsKey('tiling')) {
        final metaPath = p.join(ctx.paths.data, 'kwin/scripts/maprisma-tiling/metadata.json');
        final meta = _readOwnJsonMap(metaPath);
        final rawMinApi = meta?['X-Plasma-API-Minimum-Version'];
        final minApi = rawMinApi is String ? rawMinApi : null;
        final apiMajor = minApi == null ? null : int.tryParse(minApi.split('.').first);
        if (apiMajor != null && apiMajor < plasmaMajor) {
          out.add({
            'key': 'local:kde:tiling-api:$plasmaMajor',
            'id': 'local-kde-tiling-api',
            'app': 'tiling',
            'source': 'local',
            'kind': 'local_probe_failed',
            'severity': 'breaking',
            'package': 'plasma-desktop',
            'packageVersion': plasmaVer,
            'title': trf('Plasma {0} compatibility issue', [plasmaMajor]),
            'hint': trf('Maprisma Tiling targets Plasma {0} while Plasma {1} is installed. Update Maprisma Tiling.', [apiMajor, plasmaMajor]),
          });
        }
      }
    }

    return out;
  }

  Future<({Map<String, dynamic>? manifest, String status})> _loadAdvisoryFeed({
    required bool force,
    required bool allowNetwork,
    required DateTime now,
  }) async {
    final cached = _readOwnJsonMap(_feedCacheFile);
    final cachedManifest = cached?['manifest'] is Map ? Map<String, dynamic>.from(cached!['manifest'] as Map) : null;
    final cachedAt = DateTime.tryParse('${cached?['fetchedAt'] ?? ''}');
    final etag = cached?['etag'] is String ? cached!['etag'] as String : null;

    if (!force && cachedManifest != null && cachedAt != null && now.difference(cachedAt) < compatFeedTtl) {
      return (manifest: cachedManifest, status: 'cached');
    }
    if (!allowNetwork) {
      return (manifest: cachedManifest, status: cachedManifest == null ? 'offline' : 'cached');
    }

    try {
      final reply = await _fetcher.get(_feedUrl, maxBytes: _maxFeedBytes, etag: etag);
      if (reply.status == 304 && cachedManifest != null) {
        _writeJsonPrivate(_feedCacheFile, {
          'fetchedAt': now.toIso8601String(),
          'etag': reply.etag ?? etag,
          'manifest': cachedManifest,
        });
        return (manifest: cachedManifest, status: 'not_modified');
      }
      if (reply.ok) {
        final decoded = jsonDecode(reply.body);
        if (decoded is Map<String, dynamic> && decoded['schema'] == 1) {
          _writeJsonPrivate(_feedCacheFile, {
            'fetchedAt': now.toIso8601String(),
            'etag': reply.etag,
            'manifest': decoded,
          });
          return (manifest: decoded, status: 'fresh');
        }
      }
    } on Object {
      // Offline or fetch failed: keep using cached feed if available.
    }
    return (manifest: cachedManifest, status: cachedManifest == null ? 'unavailable' : 'stale_cache');
  }

  Future<void> _notifyNewFindings(
    Map<String, dynamic> report,
    Map<String, String> appNames,
  ) async {
    final findings = [
      for (final f in (report['findings'] as List?) ?? const [])
        if (f is Map<String, dynamic> && (f['severity'] == 'warning' || f['severity'] == 'breaking')) f,
    ];
    final activeKeys = {for (final f in findings) '${f['key']}'};
    final prevNotified = _readKeyList(_notifiedFile);
    // Prune resolved keys so a fixed issue that later recurs notifies again.
    final stillActiveNotified = [for (final k in prevNotified) if (activeKeys.contains(k)) k];
    if (findings.isEmpty) {
      if (prevNotified.isNotEmpty) _writeJsonPrivate(_notifiedFile, {'keys': const <String>[]});
      return;
    }

    final notifiedSet = stillActiveNotified.toSet();
    final fresh = [
      for (final f in findings)
        if (!notifiedSet.contains('${f['key']}')) f,
    ];
    if (fresh.isEmpty) {
      if (stillActiveNotified.length != prevNotified.length) {
        _writeJsonPrivate(_notifiedFile, {'keys': stillActiveNotified});
      }
      return;
    }

    final notifyBin = ctx.runner.which('notify-send');
    if (notifyBin == null) return;

    final affectedNames = {
      for (final f in fresh) appNames['${f['app']}'] ?? '${f['app']}',
    }.toList()..sort();
    final hasBreaking = fresh.any((f) => f['severity'] == 'breaking');
    final title = tr('Maprisma Desktop Compatibility');
    final body = affectedNames.length == 1
        ? trf('{0} may be affected by a desktop or system upgrade. Open Maprisma Settings to check.', [affectedNames.first])
        : trf('{0} Maprisma apps may be affected by a desktop or system upgrade ({1}). Open Maprisma Settings to check.', [affectedNames.length, affectedNames.take(3).join(', ')]);

    final res = await ctx.runner.run([
      'notify-send',
      '--app-name=Maprisma Settings',
      '--icon=com.maprisma.Settings',
      '--urgency=${hasBreaking ? 'critical' : 'normal'}',
      title,
      body,
    ]);
    if (!res.ok) return;

    // Record active notified keys (bounded).
    final nextKeys = [...stillActiveNotified, for (final f in fresh) '${f['key']}'];
    final deduped = <String>[];
    final seen = <String>{};
    for (final k in nextKeys.reversed) {
      if (seen.add(k)) deduped.add(k);
      if (deduped.length >= _maxStoredKeys) break;
    }
    _writeJsonPrivate(_notifiedFile, {'keys': deduped.reversed.toList()});
  }

  Map<String, dynamic> _decorateReport(Map<String, dynamic> report) {
    final findings = [
      for (final raw in (report['findings'] as List?) ?? const [])
        if (raw is Map) Map<String, dynamic>.from(raw),
    ];
    final byApp = <String, List<Map<String, dynamic>>>{};
    for (final f in findings) {
      final appId = '${f['app'] ?? ''}';
      if (appId.isNotEmpty) byApp.putIfAbsent(appId, () => []).add(f);
    }
    final sig = _bannerSignatureFor(findings);
    final dismissedMap = _readOwnJsonMap(_dismissedFile);
    final dismissedSig = dismissedMap?['bannerSignature'] is String ? dismissedMap!['bannerSignature'] as String : '';
    final bannerDismissed = sig.isNotEmpty && dismissedSig == sig;

    return {
      ...report,
      'findings': findings,
      'byApp': byApp,
      'bannerDismissed': bannerDismissed,
      'backgroundEnabled': ctx.settings.compatBackground,
    };
  }

  String _bannerSignatureFor(List<dynamic> findings) {
    final keys = [
      for (final f in findings)
        if (f is Map && (f['severity'] == 'warning' || f['severity'] == 'breaking') && f['key'] is String)
          f['key'] as String,
    ]..sort();
    return keys.join('|');
  }

  bool _stringMapsEqual(Object? rawA, Map<String, String> b) {
    if (rawA is! Map) return false;
    if (rawA.length != b.length) return false;
    for (final e in b.entries) {
      if (rawA[e.key] != e.value) return false;
    }
    return true;
  }

  String? _primaryDesktopVersion(String desktop, Map<String, String> pkgs) => switch (desktop) {
    'hyprland' => pkgs['hyprland'],
    'kde' => pkgs['plasma-desktop'] ?? pkgs['kwin'],
    'cosmic' => pkgs['cosmic-comp'] ?? pkgs['cosmic-session'],
    _ => null,
  };

  String? _keyExecutableFor(AppEntry app) {
    for (final c in app.components) {
      for (final path in c.paths) {
        if (path.key && path.kind == PathKind.executable) return path.path;
      }
    }
    return null;
  }

  bool _isElf(String path) {
    final f = File(path);
    if (!f.existsSync()) return false;
    try {
      final raf = f.openSync();
      try {
        final hdr = raf.readSync(4);
        return hdr.length == 4 && hdr[0] == 0x7f && hdr[1] == 0x45 && hdr[2] == 0x4c && hdr[3] == 0x46;
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return false;
    }
  }

  List<String> _readKeyList(String filePath) {
    final map = _readOwnJsonMap(filePath);
    return [for (final k in (map?['keys'] as List?) ?? const []) if (k is String) k];
  }

  /// Reads a regular JSON file (never following symlinks, capped at 256 KiB).
  Map<String, dynamic>? _readOwnJsonMap(String filePath) {
    if (FileSystemEntity.typeSync(filePath, followLinks: false) != FileSystemEntityType.file) return null;
    try {
      final text = readTextCapped(File(filePath), maxBytes: _maxLocalJsonBytes);
      if (text == null) return null;
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on Object {
      return null;
    }
  }

  void _writeJsonPrivate(String filePath, Map<String, dynamic> data) {
    makePrivateFolder(p.dirname(filePath));
    atomicPrivateWrite(filePath, '${const JsonEncoder.withIndent('  ').convert(data)}\n');
  }
}
