import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

const omarchyCatalogJsonUrl = 'https://cdn.themes.omarchy.org/v1/catalog.json';
const omarchyMarketplaceUrl = 'https://themes.omarchy.org/';
const _cdnHost = 'cdn.themes.omarchy.org';
const _githubHost = 'github.com';
const _codeloadHost = 'codeload.github.com';

const maxCatalogBytes = 16 * 1024 * 1024;
const maxPreviewBytes = 3 * 1024 * 1024;
const maxArchiveBytes = 128 * 1024 * 1024;
const maxExpandedBytes = 128 * 1024 * 1024;
const maxArchiveEntries = 500;
const maxWallpapers = 64;
const catalogTtl = Duration(days: 1);

final _slugRe = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9._+-]{0,79}$');
final _commitRe = RegExp(r'^[0-9a-fA-F]{40}$');
final _hexRe = RegExp(r'^#[0-9a-fA-F]{6}$');
final _repoRe = RegExp(
  r'^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$',
);
final _reservedWinNames = RegExp(
  r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)',
  caseSensitive: false,
);
final _imageExts = {'.png', '.jpg', '.jpeg', '.webp', '.bmp'};

bool isSafeWindowsSegment(String segment) =>
    segment.isNotEmpty &&
    segment != '.' &&
    segment != '..' &&
    !segment.contains(':') &&
    !segment.contains('\x00') &&
    !segment.endsWith('.') &&
    !segment.endsWith(' ') &&
    !_reservedWinNames.hasMatch(segment);

String _plainText(String raw, {int limit = 160}) {
  final cleaned = raw.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
  return cleaned.length > limit ? cleaned.substring(0, limit) : cleaned;
}

(String owner, String repo)? parseGitHubRepo(String? url) {
  if (url == null) return null;
  final m = _repoRe.firstMatch(url.trim());
  if (m == null) return null;
  final owner = m[1]!;
  final repo = m[2]!;
  if (RegExp(r'^\.+$').hasMatch(owner) || RegExp(r'^\.+$').hasMatch(repo)) {
    return null;
  }
  return (owner, repo);
}

class OmarchyCatalogEntry {
  const OmarchyCatalogEntry({
    required this.slug,
    required this.name,
    required this.repo,
    required this.commit,
    required this.mode,
    required this.colors,
    this.author = '',
    this.description = '',
    this.license,
    this.hue = '',
    this.stars = 0,
    this.tags = const [],
    this.thumbUrl,
    this.previewUrl,
    this.backgroundCount = 0,
    this.backgroundBytes = 0,
    this.containsVideo = false,
    this.archived = false,
  });

  final String slug;
  final String name;
  final String repo;
  final String commit;
  final String mode;
  final Map<String, String> colors;
  final String author;
  final String description;
  final String? license;
  final String hue;
  final int stars;
  final List<String> tags;
  final String? thumbUrl;
  final String? previewUrl;
  final int backgroundCount;
  final int backgroundBytes;
  final bool containsVideo;
  final bool archived;

  Uri? get archiveUri {
    final parsed = parseGitHubRepo(repo);
    if (parsed == null || !_commitRe.hasMatch(commit)) return null;
    return Uri.https(
      _githubHost,
      '/${parsed.$1}/${parsed.$2}/archive/$commit.zip',
    );
  }

  Map<String, dynamic> toJson() => {
    'slug': slug,
    'name': name,
    'repo': repo,
    'commit': commit,
    'mode': mode,
    'colors': colors,
    'author': {'login': author},
    'description': description,
    'license': license,
    'hue': hue,
    'stars': stars,
    'tags': tags,
    'preview': {
      if (thumbUrl != null) 'thumb': thumbUrl,
      if (previewUrl != null) 'src': previewUrl,
    },
    'backgrounds': {
      'count': backgroundCount,
      'total_bytes': backgroundBytes,
      if (containsVideo) 'has_video': true,
    },
    'archived': archived,
  };

  static OmarchyCatalogEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final slug = raw['slug'];
    final name = raw['name'];
    final repo = raw['repo'];
    final commit = raw['commit'];
    if (slug is! String ||
        !_slugRe.hasMatch(slug) ||
        !isSafeWindowsSegment(slug)) {
      return null;
    }
    if (repo is! String || parseGitHubRepo(repo) == null) return null;
    if (commit is! String || !_commitRe.hasMatch(commit)) return null;
    final cleanName = name is String && _plainText(name).isNotEmpty
        ? _plainText(name, limit: 80)
        : slug;

    final rawColors = raw['colors'];
    final colors = <String, String>{};
    if (rawColors is Map) {
      for (final e in rawColors.entries) {
        if (e.key is String &&
            e.value is String &&
            _hexRe.hasMatch(e.value as String)) {
          colors[e.key as String] = (e.value as String).toLowerCase();
        }
      }
    }

    String? validCdn(Object? u) {
      if (u is! String) return null;
      final uri = Uri.tryParse(u);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host != _cdnHost ||
          uri.userInfo.isNotEmpty ||
          (uri.hasPort && uri.port != 443)) {
        return null;
      }
      return uri.toString();
    }

    final preview = raw['preview'];
    final thumbUrl = preview is Map ? validCdn(preview['thumb']) : null;
    final previewUrl = preview is Map ? validCdn(preview['src']) : null;

    final authorMap = raw['author'];
    final author = authorMap is Map && authorMap['login'] is String
        ? _plainText(authorMap['login'] as String, limit: 60)
        : '';
    final bg = raw['backgrounds'];
    final bgCount = bg is Map && bg['count'] is num
        ? (bg['count'] as num).toInt()
        : 0;
    final bgBytes = bg is Map && bg['total_bytes'] is num
        ? (bg['total_bytes'] as num).toInt()
        : 0;
    final tags = <String>[
      if (raw['tags'] is List)
        for (final t in (raw['tags'] as List).take(12))
          if (t is String && _plainText(t, limit: 30).isNotEmpty)
            _plainText(t, limit: 30),
    ];

    return OmarchyCatalogEntry(
      slug: slug,
      name: cleanName,
      repo: repo.replaceFirst(RegExp(r'/$'), ''),
      commit: commit.toLowerCase(),
      mode: raw['mode'] == 'light' ? 'light' : 'dark',
      colors: colors,
      author: author,
      description: raw['description'] is String
          ? _plainText(raw['description'] as String, limit: 240)
          : '',
      license: raw['license'] is String
          ? _plainText(raw['license'] as String, limit: 40)
          : null,
      hue: raw['hue'] is String ? _plainText(raw['hue'] as String, limit: 24) : '',
      stars: raw['stars'] is num ? (raw['stars'] as num).toInt() : 0,
      tags: tags,
      thumbUrl: thumbUrl,
      previewUrl: previewUrl,
      backgroundCount: bgCount,
      backgroundBytes: bgBytes,
      // Nested intro clips can be missing from backgrounds.has_video.
      containsVideo: (bg is Map && bg['has_video'] == true) ||
          (raw['installed_files'] is List &&
              (raw['installed_files'] as List).whereType<String>().any(
                (name) => const {'.mp4', '.webm', '.mov'}.contains(
                  p.posix.extension(name).toLowerCase(),
                ),
              )),
      archived: raw['archived'] == true,
    );
  }
}

class OmarchyCatalogResult {
  const OmarchyCatalogResult({
    required this.entries,
    required this.fetchedAt,
    this.fromCache = false,
    this.stale = false,
  });

  final List<OmarchyCatalogEntry> entries;
  final DateTime fetchedAt;
  final bool fromCache;
  final bool stale;
}

typedef OmarchyBytesFetch = Future<List<int>> Function(
  Uri uri, {
  required Set<String> allowedHosts,
  int maxBytes,
  bool allowGitHubCodeloadRedirect,
  void Function(double)? onProgress,
});

class OmarchyResponseTooLarge extends FormatException {
  const OmarchyResponseTooLarge() : super('Response exceeds size cap');
}

Future<List<int>> defaultOmarchyFetch(
  Uri uri, {
  required Set<String> allowedHosts,
  int maxBytes = maxCatalogBytes,
  bool allowGitHubCodeloadRedirect = false,
  void Function(double)? onProgress,
}) async {
  void checkUri(Uri u, Set<String> hosts) {
    if (u.scheme != 'https' ||
        !hosts.contains(u.host) ||
        u.userInfo.isNotEmpty ||
        (u.hasPort && u.port != 443) ||
        u.fragment.isNotEmpty) {
      throw HttpException('Refused URL host: ${u.host}', uri: u);
    }
  }

  checkUri(uri, allowedHosts);
  final client = HttpClient()
    ..userAgent = 'Maprisma-Settings'
    ..connectionTimeout = const Duration(seconds: 15)
    ..findProxy = HttpClient.findProxyFromEnvironment;

  Future<HttpClientResponse> getOnce(Uri target) async {
    final request = await client
        .getUrl(target)
        .timeout(const Duration(seconds: 20));
    request
      ..followRedirects = false
      ..maxRedirects = 0;
    return request.close().timeout(const Duration(seconds: 30));
  }

  final overallDeadline = DateTime.now().add(
    maxBytes > 16 * 1024 * 1024
        ? const Duration(seconds: 90)
        : const Duration(seconds: 30),
  );

  Future<List<int>> readBoundedResponse(
    HttpClientResponse resp,
    Uri sourceUri,
  ) async {
    if (resp.statusCode != 200) {
      throw HttpException('HTTP ${resp.statusCode}', uri: sourceUri);
    }
    if (resp.contentLength > maxBytes) {
      throw const OmarchyResponseTooLarge();
    }
    final expected = resp.contentLength > 0 ? resp.contentLength : null;
    final builder = BytesBuilder(copy: false);
    Future<List<int>> drain() async {
      await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
        if (DateTime.now().isAfter(overallDeadline)) {
          throw TimeoutException('Download exceeded overall deadline');
        }
        if (builder.length + chunk.length > maxBytes) {
          throw const OmarchyResponseTooLarge();
        }
        builder.add(chunk);
        if (expected != null && onProgress != null) {
          onProgress((builder.length / expected).clamp(0.0, 1.0));
        }
      }
      onProgress?.call(1.0);
      return builder.takeBytes();
    }

    final remaining = overallDeadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Download exceeded overall deadline');
    }
    return await drain().timeout(remaining);
  }

  try {
    final initRemaining = overallDeadline.difference(DateTime.now());
    if (initRemaining <= Duration.zero) {
      throw TimeoutException('Download exceeded overall deadline');
    }
    final response = await getOnce(uri).timeout(initRemaining);
    if (response.statusCode >= 300 && response.statusCode < 400 &&
        allowGitHubCodeloadRedirect) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      client.close(force: true);
      if (location == null) {
        throw HttpException('Missing redirect location', uri: uri);
      }
      final redirected = Uri.parse(location);
      checkUri(redirected, const {_codeloadHost});
      final nextClient = HttpClient()
        ..userAgent = 'Maprisma-Settings'
        ..connectionTimeout = const Duration(seconds: 15)
        ..findProxy = HttpClient.findProxyFromEnvironment;
      try {
        final remaining = overallDeadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          throw TimeoutException('Download exceeded overall deadline');
        }
        final req = await nextClient.getUrl(redirected).timeout(remaining);
        req
          ..followRedirects = false
          ..maxRedirects = 0;
        final nextResp = await req.close().timeout(
          overallDeadline.difference(DateTime.now()),
        );
        return await readBoundedResponse(nextResp, redirected);
      } finally {
        nextClient.close(force: true);
      }
    }
    return await readBoundedResponse(response, uri);
  } finally {
    client.close(force: true);
  }
}

/// Parses and validates `v1/catalog.json`.
List<OmarchyCatalogEntry> parseOmarchyCatalogJson(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map || decoded['schema_version'] != 1) {
    throw const FormatException('Unsupported Omarchy catalog schema');
  }
  final list = decoded['themes'];
  if (list is! List) {
    throw const FormatException('Missing themes list');
  }
  final bySlug = <String, OmarchyCatalogEntry>{};
  for (final item in list) {
    final entry = OmarchyCatalogEntry.fromJson(item);
    if (entry == null || entry.archived) continue;
    bySlug.putIfAbsent(entry.slug.toLowerCase(), () => entry);
  }
  final out = bySlug.values.toList()
    ..sort((a, b) {
      final starCmp = b.stars.compareTo(a.stars);
      return starCmp != 0
          ? starCmp
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return out;
}

// Both transport paths accept exactly the same Windows theme assets.
int? _assetLimit(List<String> parts) {
  if (parts.length == 2 &&
      parts.first.toLowerCase() == 'backgrounds' &&
      _imageExts.contains(p.posix.extension(parts.last).toLowerCase())) {
    return 32 * 1024 * 1024;
  }
  if (parts.length != 1) return null;
  return switch (parts.single.toLowerCase()) {
    'colors.toml' => 256 * 1024,
    'light.mode' => 1024,
    'preview.png' || 'preview.jpg' || 'preview.jpeg' || 'preview.webp' =>
      16 * 1024 * 1024,
    _ => null,
  };
}

File _assetFile(String root, List<String> parts) => File(
  parts.length == 2
      ? p.join(root, 'backgrounds', parts.last)
      : p.join(root, parts.single.toLowerCase()),
);

/// Extracts ONLY safe, recognized Omarchy theme files (`colors.toml`,
/// `light.mode`, `preview.*`, and `backgrounds/*.{png,jpg,jpeg,bmp,webp}`)
/// from an archive [zipPath] into [destination].
///
/// Validates ZIP central-directory headers (entry count, symlinks, path safety,
/// per-entry and total size caps) before decompressing any entry payload.
void unpackOmarchyArchive(String zipPath, String destination) {
  final input = InputFileStream(zipPath);
  try {
    final directory = ZipDirectory();
    var entryCount = 0;
    String? firstTopPrefix;
    var sameTopPrefix = true;
    for (final h in directory.headers(input, verify: true, files: false)) {
      if (++entryCount > maxArchiveEntries) {
        throw const FormatException('Too many archive entries');
      }
      final norm = h.filename.replaceAll('\\', '/');
      if (norm.isEmpty) continue;
      final firstSlash = norm.indexOf('/');
      if (firstSlash <= 0) {
        sameTopPrefix = false;
      } else {
        final candidate = norm.substring(0, firstSlash + 1);
        firstTopPrefix ??= candidate;
        if (firstTopPrefix != candidate) sameTopPrefix = false;
      }
    }
    if (directory.filePosition < 0) {
      throw const FormatException('Invalid or corrupt ZIP archive');
    }

    // GitHub archive ZIPs have one leading `<repo>-<commit>/` folder.
    final commonPrefix = sameTopPrefix ? firstTopPrefix : null;

    var totalExpanded = 0;
    var wallpaperCount = 0;
    var keptAssets = 0;
    final seenLower = <String>{};

    for (final header in directory.headers(input, verify: true)) {
      final unixMode = (header.externalFileAttributes >> 16) & 0xF000;
      if (unixMode == 0xA000) {
        throw const FormatException('Symlinks are not allowed in theme archives');
      }
      var rel = header.filename.replaceAll('\\', '/');
      if (commonPrefix != null && rel.startsWith(commonPrefix)) {
        rel = rel.substring(commonPrefix.length);
      }
      final isDir = rel.endsWith('/');
      rel = rel
          .replaceFirst(RegExp(r'^/+'), '')
          .replaceFirst(RegExp(r'/$'), '');
      if (rel.isEmpty) continue;

      final parts = rel.split('/');
      if (parts.any((seg) => !isSafeWindowsSegment(seg))) {
        throw FormatException('Unsafe path segment in archive: $rel');
      }
      if (isDir) continue;

      final lowerRel = rel.toLowerCase();
      if (!seenLower.add(lowerRel)) {
        throw FormatException('Case-insensitive path collision: $rel');
      }

      final fileCap = _assetLimit(parts);
      if (fileCap == null) continue;
      if (parts.length == 2 && wallpaperCount++ >= maxWallpapers) continue;
      if (header.uncompressedSize < 0 || header.uncompressedSize > fileCap) {
        throw FormatException('Theme file exceeds size limit: $rel');
      }
      if (totalExpanded + header.uncompressedSize > maxExpandedBytes) {
        throw const FormatException('Theme exceeds unpacked size cap');
      }

      final zipFile = header.file;
      if (zipFile == null) {
        throw FormatException('Invalid archive entry: $rel');
      }
      if (zipFile.uncompressedSize < 0 || zipFile.uncompressedSize > fileCap) {
        throw FormatException('Theme file exceeds size limit: $rel');
      }
      if (totalExpanded + zipFile.uncompressedSize > maxExpandedBytes) {
        throw const FormatException('Theme exceeds unpacked size cap');
      }
      zipFile.verify = true;
      zipFile.throwOnError = true;
      final content = zipFile.readBytes();
      if (content.length > fileCap ||
          content.length != zipFile.uncompressedSize ||
          (header.uncompressedSize > 0 &&
              content.length != header.uncompressedSize)) {
        throw FormatException('Corrupt archive entry size: $rel');
      }
      totalExpanded += content.length;
      if (totalExpanded > maxExpandedBytes) {
        throw const FormatException('Theme exceeds unpacked size cap');
      }

      final target = _assetFile(destination, parts);
      target.parent.createSync(recursive: true);
      target.createSync(exclusive: true);
      target.writeAsBytesSync(content);
      keptAssets++;
    }

    if (keptAssets == 0) {
      throw const FormatException('Archive contains no recognized theme files');
    }
  } finally {
    input.closeSync();
  }
}

final _backupSuffixRe = RegExp(r'^\d+_\d+$');

/// Extracts the exact destination folder name (e.g. `omarchy-nord-frost`)
/// from an atomic update backup directory name, rejecting partial prefix hits.
String? omarchyFolderForBackupName(String dirName) {
  if (!dirName.startsWith('.backup-')) return null;
  final rest = dirName.substring('.backup-'.length);
  final lastDash = rest.lastIndexOf('-');
  if (lastDash <= 0 || lastDash >= rest.length - 1) return null;
  final suffix = rest.substring(lastDash + 1);
  if (!_backupSuffixRe.hasMatch(suffix)) return null;
  final folder = rest.substring(0, lastDash);
  return folder.startsWith('omarchy-') ? folder : null;
}

String _backupMarkerName(String folderName) =>
    '.updating-${folderName.toLowerCase()}';

bool _sameFolderName(String a, String b) =>
    a.toLowerCase() == b.toLowerCase();

void _deleteMarkerQuietly(File marker) {
  if (!marker.existsSync()) return;
  try {
    marker.deleteSync();
  } on FileSystemException {
    /* Best-effort marker cleanup. */
  }
}

void _pruneObsoleteBackups(Directory themesRoot, String folderName) {
  if (!themesRoot.existsSync()) return;
  for (final entity in themesRoot.listSync(followLinks: false)) {
    if (entity is! Directory) continue;
    final recovered = omarchyFolderForBackupName(p.basename(entity.path));
    if (recovered != null && _sameFolderName(recovered, folderName)) {
      try {
        entity.deleteSync(recursive: true);
      } on FileSystemException {
        /* Best-effort obsolete backup cleanup. */
      }
    }
  }
}

/// Restores only the exact backup recorded in `.updating-<folder>` when
/// [folderName] is missing after an interrupted atomic replacement.
/// Returns `true` if recovery hit a filesystem error.
bool recoverMarkedOmarchyBackup(Directory themesRoot, String folderName) {
  final marker = File(p.join(themesRoot.path, _backupMarkerName(folderName)));
  if (!marker.existsSync()) return false;
  final dest = Directory(p.join(themesRoot.path, folderName));
  try {
    final backupName = marker.readAsStringSync().trim();
    final backupFolder = omarchyFolderForBackupName(backupName);
    final backupDir =
        backupFolder != null && _sameFolderName(backupFolder, folderName)
        ? Directory(p.join(themesRoot.path, backupName))
        : null;
    if (dest.existsSync()) {
      if (backupDir != null && backupDir.existsSync()) {
        backupDir.deleteSync(recursive: true);
      }
      _deleteMarkerQuietly(marker);
      return false;
    }
    if (backupDir != null && backupDir.existsSync()) {
      backupDir.renameSync(dest.path);
    }
    _deleteMarkerQuietly(marker);
    return false;
  } on FileSystemException {
    return true;
  }
}

/// Reconciles every `.updating-*` marker inside [themesRoot]. Returns `true` if
/// any marked recovery failed due to a filesystem error.
bool recoverAllMarkedOmarchyBackups(Directory themesRoot) {
  if (!themesRoot.existsSync()) return false;
  var anyFailed = false;
  try {
    for (final entity in themesRoot.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('.updating-')) continue;
      final folder = name.substring('.updating-'.length);
      if (!folder.startsWith('omarchy-')) continue;
      if (recoverMarkedOmarchyBackup(themesRoot, folder)) {
        anyFailed = true;
      }
    }
  } on FileSystemException {
    return true;
  }
  return anyFailed;
}

void _prunePreviewCacheSync(
  String previewsDirPath,
  String slug,
  String keepPath,
) {
  try {
    final dir = Directory(previewsDirPath);
    if (!dir.existsSync()) return;
    final files = dir
        .listSync(followLinks: false)
        .whereType<File>()
        .where((f) => f.path.endsWith('.webp'))
        .toList();
    final slugShaRe = RegExp(
      r'^' + RegExp.escape(slug.toLowerCase()) + r'-[0-9a-f]{12}\.webp$',
      caseSensitive: false,
    );
    final retained = <File>[];
    for (final f in files) {
      final name = p.basename(f.path);
      if (f.path != keepPath && slugShaRe.hasMatch(name)) {
        try {
          f.deleteSync();
        } on FileSystemException {
          retained.add(f);
        }
      } else {
        retained.add(f);
      }
    }
    if (retained.length > 80) {
      final timed = [
        for (final f in retained) (file: f, modified: f.statSync().modified),
      ]..sort((a, b) => b.modified.compareTo(a.modified));
      for (final entry in timed.skip(80)) {
        if (entry.file.path == keepPath) continue;
        try {
          entry.file.deleteSync();
        } on FileSystemException {
          /* Ignore locked preview cache file. */
        }
      }
    }
  } on FileSystemException {
    /* Best-effort preview cache pruning. */
  }
}

class OmarchyThemeCatalog {
  OmarchyThemeCatalog(
    this.themesRoot, {
    this.fetcher = defaultOmarchyFetch,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Directory themesRoot;
  final OmarchyBytesFetch fetcher;
  final DateTime Function() _clock;

  Directory get _cacheDir => Directory(p.join(themesRoot.path, '.cache'));
  File get _catalogCache => File(p.join(_cacheDir.path, 'catalog.json'));
  Directory get _previewsDir => Directory(p.join(_cacheDir.path, 'previews'));

  static String folderNameForSlug(String slug) => 'omarchy-$slug';

  Future<List<OmarchyCatalogEntry>> _parseCatalogPayload(String raw) async {
    if (Platform.environment.containsKey('FLUTTER_TEST') ||
        raw.length < 2 * 1024 * 1024) {
      return parseOmarchyCatalogJson(raw);
    }
    return Isolate.run(() => parseOmarchyCatalogJson(raw));
  }

  Future<OmarchyCatalogResult> load({bool force = false}) async {
    OmarchyCatalogResult? cached;
    if (_catalogCache.existsSync()) {
      try {
        final stat = _catalogCache.statSync();
        if (stat.size >= 0 && stat.size <= maxCatalogBytes) {
          final raw = stat.size < 2 * 1024 * 1024 ||
                  Platform.environment.containsKey('FLUTTER_TEST')
              ? _catalogCache.readAsStringSync()
              : await _catalogCache.readAsString();
          final entries = await _parseCatalogPayload(raw);
          final age = _clock().difference(stat.modified);
          final fresh = !age.isNegative && age < catalogTtl;
          cached = OmarchyCatalogResult(
            entries: entries,
            fetchedAt: stat.modified,
            fromCache: true,
            stale: !fresh,
          );
          if (fresh && !force) return cached;
        }
      } on Object {
        cached = null;
      }
    }

    try {
      final bytes = await fetcher(
        Uri.parse(omarchyCatalogJsonUrl),
        allowedHosts: const {_cdnHost},
        maxBytes: maxCatalogBytes,
      );
      final text = utf8.decode(bytes);
      final entries = await _parseCatalogPayload(text);
      try {
        if (Platform.environment.containsKey('FLUTTER_TEST')) {
          _cacheDir.createSync(recursive: true);
          final tmp = File('${_catalogCache.path}.tmp');
          tmp.writeAsStringSync(text, flush: true);
          tmp.renameSync(_catalogCache.path);
        } else {
          await _cacheDir.create(recursive: true);
          final tmp = File('${_catalogCache.path}.tmp');
          await tmp.writeAsString(text, flush: true);
          await tmp.rename(_catalogCache.path);
        }
      } on FileSystemException {
        /* Return fetched catalog even when cache persistence fails. */
      }
      return OmarchyCatalogResult(
        entries: entries,
        fetchedAt: _clock(),
        fromCache: false,
        stale: false,
      );
    } on Object {
      if (cached != null) {
        return OmarchyCatalogResult(
          entries: cached.entries,
          fetchedAt: cached.fetchedAt,
          fromCache: true,
          stale: true,
        );
      }
      rethrow;
    }
  }

  File? cachedPreview(String slug, String commit) {
    if (!_slugRe.hasMatch(slug) ||
        !isSafeWindowsSegment(slug) ||
        !_commitRe.hasMatch(commit)) {
      return null;
    }
    final shortSha = commit.substring(0, 12).toLowerCase();
    final file = File(p.join(_previewsDir.path, '$slug-$shortSha.webp'));
    return file.existsSync() ? file : null;
  }

  void invalidatePreview(String slug, String commit) {
    final file = cachedPreview(slug, commit);
    if (file == null) return;
    try {
      file.deleteSync();
    } on FileSystemException {
      /* Ignore locked preview delete failures. */
    }
  }

  Future<File?> ensurePreview(OmarchyCatalogEntry entry) async {
    final existing = cachedPreview(entry.slug, entry.commit);
    if (existing != null) return existing;
    final url = entry.thumbUrl ?? entry.previewUrl;
    if (url == null) return null;
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    try {
      final bytes = await fetcher(
        uri,
        allowedHosts: const {_cdnHost},
        maxBytes: maxPreviewBytes,
      );
      _previewsDir.createSync(recursive: true);
      final shortSha = entry.commit.substring(0, 12).toLowerCase();
      final dest = File(p.join(_previewsDir.path, '${entry.slug}-$shortSha.webp'));
      final tmp = File('${dest.path}.$pid.tmp');
      tmp.writeAsBytesSync(bytes, flush: true);
      tmp.renameSync(dest.path);
      if (Platform.environment.containsKey('FLUTTER_TEST')) {
        _prunePreviewCacheSync(_previewsDir.path, entry.slug, dest.path);
      } else {
        unawaited(
          Isolate.run(
            () => _prunePreviewCacheSync(
              _previewsDir.path,
              entry.slug,
              dest.path,
            ),
          ),
        );
      }
      return dest;
    } on Object {
      return null;
    }
  }

  // Resolve files from the same pinned revision as the ZIP. The catalog's
  // file list is only a hint, never a source of paths or URLs.
  Future<void> _downloadAssets(
    OmarchyCatalogEntry entry,
    Directory stage,
    void Function(double)? onProgress,
  ) async {
    final (owner, repo) = parseGitHubRepo(entry.repo)!;
    final commit = entry.commit;
    const api = 'api.github.com';
    const raw = 'raw.githubusercontent.com';
    final index = await fetcher(
      Uri.https(api, '/repos/$owner/$repo/git/trees/$commit', {'recursive': '1'}),
      allowedHosts: const {api},
      maxBytes: 1024 * 1024,
    );
    final response = jsonDecode(utf8.decode(index));
    if (response is! Map ||
        response['truncated'] != false ||
        response['tree'] is! List) {
      throw const FormatException('Incomplete GitHub theme tree');
    }
    final tree = response['tree'] as List;
    if (tree.length > maxArchiveEntries) {
      throw const FormatException('Too many archive entries');
    }
    final seen = <String>{};
    final assets = <({List<String> parts, int size})>[];
    var total = 0;
    var wallpapers = 0;
    for (final item in tree) {
      if (item is! Map || item['path'] is! String) {
        throw const FormatException('Invalid GitHub tree entry');
      }
      final path = item['path'] as String;
      final parts = path.split('/');
      if (path.contains('\\') || parts.any((s) => !isSafeWindowsSegment(s))) {
        throw FormatException('Unsafe theme path: $path');
      }
      if (item['type'] == 'tree') continue;
      // Ignore submodules like archive directories, without following them.
      if (item['type'] == 'commit' && item['mode'] == '160000') continue;
      if (item['type'] != 'blob' ||
          !const {'100644', '100755'}.contains(item['mode'])) {
        throw FormatException('Unsupported theme entry: $path');
      }
      if (!seen.add(path.toLowerCase())) {
        throw FormatException('Case-insensitive path collision: $path');
      }
      final limit = _assetLimit(parts);
      if (limit == null) continue;
      if (parts.length == 2 && wallpapers++ >= maxWallpapers) continue;
      final size = item['size'];
      if (size is! int || size < 0 || size > limit) {
        throw FormatException('Invalid theme file size: $path');
      }
      total += size;
      if (total > maxExpandedBytes) {
        throw const FormatException('Theme exceeds unpacked size cap');
      }
      assets.add((parts: parts, size: size));
    }
    if (assets.isEmpty) {
      throw const FormatException('No recognized theme files');
    }
    var received = 0;
    for (final asset in assets) {
      final bytes = await fetcher(
        Uri(
          scheme: 'https',
          host: raw,
          pathSegments: [owner, repo, commit, ...asset.parts],
        ),
        allowedHosts: const {raw},
        maxBytes: asset.size,
      );
      if (bytes.length != asset.size) {
        throw const FormatException('Unexpected theme file size');
      }
      final file = _assetFile(stage.path, asset.parts);
      await file.parent.create(recursive: true);
      await file.create(exclusive: true);
      await file.writeAsBytes(bytes);
      received += bytes.length;
      onProgress?.call(total == 0 ? 1 : received / total);
    }
  }

  Future<void> _stageTheme(
    OmarchyCatalogEntry entry,
    Uri uri,
    Directory stage,
    void Function(double)? onProgress,
  ) async {
    if (entry.containsVideo) {
      try {
        await _downloadAssets(entry, stage, onProgress);
        return;
      } on Object catch (error) {
        // Preserve ZIP installs when GitHub's API is unavailable or throttled.
        if (error is! SocketException &&
            error is! HttpException &&
            error is! TimeoutException) {
          rethrow;
        }
        await stage.delete(recursive: true);
        await stage.create();
      }
    }
    final List<int> bytes;
    try {
      bytes = await fetcher(
        uri,
        allowedHosts: const {_githubHost},
        maxBytes: maxArchiveBytes,
        allowGitHubCodeloadRedirect: true,
        onProgress: onProgress,
      );
    } on OmarchyResponseTooLarge {
      if (entry.containsVideo) rethrow;
      await _downloadAssets(entry, stage, onProgress);
      return;
    }
    final zipFile = File(p.join(stage.parent.path, 'theme.zip'));
    await zipFile.writeAsBytes(bytes, flush: true);
    await Isolate.run(() => unpackOmarchyArchive(zipFile.path, stage.path));
  }

  Future<Directory> install(
    OmarchyCatalogEntry entry, {
    void Function(double progress)? onProgress,
  }) async {
    final uri = entry.archiveUri;
    if (uri == null) {
      throw ArgumentError.value(entry.repo, 'repo', 'Invalid GitHub repo/commit');
    }
    themesRoot.createSync(recursive: true);
    final work = themesRoot.createTempSync('.staging-omarchy-');
    try {
      final stageDir = Directory(p.join(work.path, 'extracted'))..createSync();
      await _stageTheme(entry, uri, stageDir, onProgress);

      final meta = {
        'slug': entry.slug,
        'name': entry.name,
        'repo': entry.repo,
        'commit': entry.commit,
        'author': entry.author,
        'description': entry.description,
        'license': entry.license,
        'mode': entry.mode,
        'colors': entry.colors,
        'installed_at': _clock().toUtc().toIso8601String(),
      };
      File(p.join(stageDir.path, '.omarchy-theme.json'))
          .writeAsStringSync(jsonEncode(meta), flush: true);

      // Copy cached thumbnail as preview.webp if the repo itself lacked one.
      final hasPreview = ['preview.png', 'preview.jpg', 'preview.jpeg', 'preview.webp']
          .any((f) => File(p.join(stageDir.path, f)).existsSync());
      if (!hasPreview) {
        final thumb = await ensurePreview(entry);
        if (thumb != null && thumb.existsSync()) {
          thumb.copySync(p.join(stageDir.path, 'preview.webp'));
        }
      }

      final folderName = folderNameForSlug(entry.slug);
      final dest = Directory(p.join(themesRoot.path, folderName));
      // Recover an orphaned backup if an earlier replacement exited mid-rename.
      if (!dest.existsSync() && themesRoot.existsSync()) {
        if (recoverMarkedOmarchyBackup(themesRoot, folderName)) {
          throw FileSystemException(
            'Could not recover interrupted theme backup before installing',
            dest.path,
          );
        }
      }
      Directory? backup;
      File? updateMarker;
      if (dest.existsSync()) {
        final metaFile = File(p.join(dest.path, '.omarchy-theme.json'));
        var ownsDest = false;
        if (metaFile.existsSync()) {
          try {
            final decoded = jsonDecode(metaFile.readAsStringSync());
            ownsDest =
                decoded is Map &&
                decoded['slug']?.toString().toLowerCase() ==
                    entry.slug.toLowerCase();
          } on Object {
            ownsDest = false;
          }
        }
        if (!ownsDest) {
          throw FormatException(
            'Refusing to overwrite non-catalog theme folder: $folderName',
          );
        }
        _pruneObsoleteBackups(themesRoot, folderName);
        final suffix = '${pid}_${Random().nextInt(1 << 30)}';
        final backupName = '.backup-$folderName-$suffix';
        backup = Directory(p.join(themesRoot.path, backupName));
        updateMarker = File(
          p.join(themesRoot.path, _backupMarkerName(folderName)),
        )..writeAsStringSync(backupName, flush: true);
        try {
          dest.renameSync(backup.path);
        } catch (_) {
          _deleteMarkerQuietly(updateMarker);
          rethrow;
        }
      }
      var replaced = false;
      try {
        stageDir.renameSync(dest.path);
        replaced = true;
      } catch (_) {
        if (backup != null && backup.existsSync() && !dest.existsSync()) {
          try {
            backup.renameSync(dest.path);
            if (updateMarker != null) _deleteMarkerQuietly(updateMarker);
          } on FileSystemException {
            /* Leave backup and marker intact so interrupted update recovers this revision. */
          }
        }
        rethrow;
      }
      if (replaced) {
        var backupCleared = true;
        if (backup != null && backup.existsSync()) {
          try {
            backup.deleteSync(recursive: true);
          } on FileSystemException {
            backupCleared = !backup.existsSync();
          }
        }
        if (backupCleared && updateMarker != null) {
          _deleteMarkerQuietly(updateMarker);
        }
      }
      return dest;
    } finally {
      if (work.existsSync()) {
        try {
          work.deleteSync(recursive: true);
        } on FileSystemException {
          /* Best-effort cleanup. */
        }
      }
    }
  }
}
