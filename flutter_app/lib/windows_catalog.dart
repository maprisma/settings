import 'dart:convert';
import 'dart:io';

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
      !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9.+_-]*$').hasMatch(tag) ||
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

Future<Catalog> loadCatalog() async {
  final client = HttpClient()
    ..userAgent = 'Maprisma-Settings'
    ..findProxy = HttpClient.findProxyFromEnvironment;
  final root = Platform.environment['LOCALAPPDATA'];
  final results = <WinRelease>[];
  int failed = 0;
  bool stop = false;

  Future<Map> latest(String repo) async {
    final request = await client.getUrl(
      Uri.https('api.github.com', '/repos/maprisma/$repo/releases/latest'),
    );
    final response = await request.close();
    if (response.statusCode != 200) {
      await response.drain<void>();
      if (response.statusCode == 404) return {};
      if (response.statusCode == 403 || response.statusCode == 429) stop = true;
      throw HttpException('GitHub HTTP ${response.statusCode}');
    }
    return jsonDecode(await response.transform(utf8.decoder).join()) as Map;
  }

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
          if (cached != null && !age.isNegative && age.inMinutes < 15) {
            results.add(cached);
            continue;
          }
          if (age.inDays >= 1) cached = null;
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
        final data = await latest(repo).timeout(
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
        if (error is SocketException) stop = true;
        failed++;
        if (cached != null) results.add(cached);
      }
    }
    return (releases: results, failed: failed);
  } finally {
    client.close(force: true);
  }
}
