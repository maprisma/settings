import 'dart:convert';
import 'dart:io';

import 'package:pub_semver/pub_semver.dart';

Version? parseTag(String value) {
  try {
    return Version.parse(value.replaceFirst(RegExp('^v'), '').split('+').first);
  } on FormatException {
    return null;
  }
}

bool newer(String candidate, String current) {
  final next = parseTag(candidate), old = parseTag(current);
  return next != null && old != null && next > old;
}

const windowsApps = {
  'maprisma': 'Maprisma',
  'ai-monitor': 'AI Journal',
  'radio': 'Audio Atlas',
  'bluetooth-monitor': 'Bluetooth Monitor',
  'chords': 'Chords',
  'hue-lights': 'Lights',
  'llm-monitor': 'LLM Monitor',
  'mail': 'Mail',
  'presets': 'Presets',
  'wlan-monitor': 'WLAN Monitor',
};

typedef WinRelease = ({String name, String tag, Uri uri});

WinRelease? windowsAsset(String repo, Map release) {
  final name = windowsApps[repo];
  final tag = release['tag_name'];
  if (name == null ||
      tag is! String ||
      !RegExp(r'^v?\d+\.\d+\.\d+$').hasMatch(tag) ||
      parseTag(tag) == null ||
      release['assets'] is! List ||
      release['draft'] == true ||
      release['prerelease'] == true) {
    return null;
  }
  final file =
      '${name == "Maprisma" ? "" : "Maprisma-"}${name.replaceAll(" ", "-")}-Windows-x64.zip';
  final uri = Uri.https(
    'github.com',
    '/maprisma/$repo/releases/download/$tag/$file',
  );
  for (final asset in release['assets'] as List) {
    if (asset is Map &&
        asset['name'] == file &&
        asset['browser_download_url'] == uri.toString() &&
        asset['state'] == 'uploaded') {
      return (name: name, tag: tag, uri: uri);
    }
  }
  return null;
}

typedef Catalog = ({List<WinRelease> releases, int failed});

// A repo's latest release can be Linux-only. Pick the latest stable
// Windows build by version, even if an older tag was published more recently.
Map? selectWindowsRelease(String repo, List releases) {
  Map? selected;
  for (final data in releases.whereType<Map>()) {
    final release = windowsAsset(repo, data);
    if (release != null &&
        (selected == null || newer(release.tag, selected['tag_name']))) {
      selected = data;
    }
  }
  return selected;
}

class _RateLimit extends HttpException {
  const _RateLimit() : super('Too many GitHub requests');
}

Future<Map> latestWindowsRelease(HttpClient client, String repo) async {
  if (!windowsApps.containsKey(repo)) throw ArgumentError(repo);
  const perPage = 30;
  // Bound requests even for a long sequence of releases for other platforms.
  for (var page = 1; page <= 3; page++) {
    final request = await client.getUrl(
      Uri.https('api.github.com', '/repos/maprisma/$repo/releases', {
        'per_page': '$perPage',
        'page': '$page',
      }),
    );
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != 200) {
      await response.drain<void>();
      if (response.statusCode == 403 || response.statusCode == 429) {
        throw const _RateLimit();
      }
      throw HttpException('GitHub HTTP ${response.statusCode}');
    }
    var received = 0;
    final text = await response
        .map((bytes) {
          received += bytes.length;
          if (received > 8 * 1024 * 1024) {
            throw const FormatException('Release metadata too large');
          }
          return bytes;
        })
        .transform(utf8.decoder)
        .join();
    final list = jsonDecode(text);
    if (list is! List) throw const FormatException('Expected release list');
    final latest = selectWindowsRelease(repo, list);
    if (latest != null) return latest;
    if (list.length < perPage) break;
  }
  throw const FormatException('No stable Windows release found');
}

Future<Catalog> loadCatalog({bool force = false}) async {
  final client = HttpClient()
    ..userAgent = 'Maprisma-Settings'
    ..findProxy = HttpClient.findProxyFromEnvironment;
  final root = Platform.environment['LOCALAPPDATA'];
  final results = <WinRelease>[];
  int failed = 0;
  bool stop = false;

  try {
    for (final repo in windowsApps.keys) {
      final file = root == null
          ? null
          : File('$root/Maprisma/Settings/releases/$repo.json');
      WinRelease? cached;
      if (file != null) {
        try {
          cached = windowsAsset(
            repo,
            jsonDecode(await file.readAsString()) as Map,
          );
          final age = DateTime.now().difference(await file.lastModified());
          if (!force &&
              cached != null &&
              !age.isNegative &&
              age.inMinutes < 15) {
            results.add(cached);
            continue;
          }
          if (age.isNegative || age.inDays >= 1) cached = null;
        } on FileSystemException {
          cached = null;
        } on FormatException {
          cached = null;
        } on TypeError {
          cached = null;
        }
      }
      try {
        if (stop) throw const HttpException('Catalog temporarily unavailable');
        final data = await latestWindowsRelease(client, repo).timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            stop = true;
            throw const HttpException('Request timed out');
          },
        );
        final release = windowsAsset(repo, data);
        if (release != null) results.add(release);
        if (file != null) {
          try {
            await file.parent.create(recursive: true);
            await file.writeAsString(jsonEncode(data));
          } on FileSystemException {
            /* The catalog also works without a cache. */
          }
        }
      } on Object catch (error) {
        if (error is SocketException || error is _RateLimit) stop = true;
        failed++;
        if (cached != null) results.add(cached);
      }
    }
    return (releases: results, failed: failed);
  } finally {
    client.close(force: true);
  }
}
