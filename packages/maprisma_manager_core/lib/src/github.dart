/// GitHub facts (plan: "GitHub"): where an app's repo is on GitHub, whether it is public, its
/// default branch and latest release with its assets. Read through `gh api` when gh is installed
/// and logged in, else the public REST API without a token. Cached in
/// `~/.local/state/maprisma-settings/github.json` with the time they were checked; refreshed only
/// by `github.refresh` (and a release job), at most every [githubInterval] unless forced. Offline:
/// the last known facts with their age.
///
/// Tests never reach the network: [GitHub.http] and [GitHub.download] are injectable, and with
/// `MAPRISMA_MANAGER_OFFLINE=1` the built-in ones refuse and gh is used only when
/// `MAPRISMA_MANAGER_GH` names it.
library;

import 'translations.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'bar_cosmic.dart' show atomicWrite, withStateLock;
import 'catalog.dart';
import 'context.dart';
import 'paths.dart' show appFolder;

/// How long checked facts count as fresh.
const githubInterval = Duration(minutes: 30);

/// The GitHub org whose repos are Maprisma apps (linked to catalog apps, or listed as new ones).
const githubOrg = 'maprisma';

/// The GitHub user whose public `maprisma-*` repos are also checked for new Maprisma apps.
const githubUser = 'uBruckhaus';

/// Canonical app slug key with leading `maprisma-` stripped (lowercased), used to deduplicate
/// user-owned `maprisma-*` repos against the `maprisma` org and the catalog (including catalog
/// inputs without a `maprisma-` prefix).
String canonicalRepoKey(String name) {
  final lower = name.toLowerCase();
  return lower.startsWith('maprisma-') && lower.length > 9 ? lower.substring(9) : lower;
}

/// Shared filter/dedupe for public `maprisma-*` repos under [githubUser] (used by both
/// [GitHub.refresh] and [discover] so the two cannot drift apart).
bool isDiscoverableUserRepo(
  Map<String, dynamic> repo, {
  required Set<String> knownSlugs,
  required Set<String> knownRepos,
  required Set<String> knownCanonical,
  required Set<String> orgCanonical,
}) {
  final name = repo['name'];
  if (name is! String) return false;
  final lower = name.toLowerCase();
  final slug = '${githubUser.toLowerCase()}/$lower';
  final canon = canonicalRepoKey(name);
  return repo['archived'] != true &&
      repo['public'] == true &&
      lower.startsWith('maprisma-') &&
      !notAnApp(name) &&
      !notAnApp(canon) &&
      !knownSlugs.contains(slug) &&
      !knownRepos.contains(lower) &&
      !knownCanonical.contains(canon) &&
      !orgCanonical.contains(canon);
}

const _nonAppRepos = {
  githubOrg,
  'website',
  'maprisma-kit',
  'maprisma-kit-rs',
  'maprisma-addons',
  'maprisma-de-redirect',
  'maprisma-kwin-scripts',
  'libcosmic',
};

/// Org repos and folders that are no apps of their own (or whose name can't be a folder name:
/// the org's list comes from GitHub, and the name becomes a folder under the projects folder).
bool notAnApp(String name) {
  final n = name.toLowerCase();
  if (!RegExp(r'^[a-z0-9][a-z0-9._-]*$').hasMatch(n) || n.contains('..')) return true;
  return _nonAppRepos.contains(n) || n.startsWith('omarchy-') || n.startsWith('aur-') || n.startsWith('macos-');
}

/// The org repo names an input repo may have there: `maprisma-theme` → `maprisma-theme`, `theme`.
List<String> orgNamesFor(String repo) {
  return [
    for (final name in [repo, ...?repoFolderAliases[repo]])
      for (final r in [name.toLowerCase()]) ...[r, if (r.startsWith('maprisma-') && r.length > 9) r.substring(9)],
  ];
}

/// The first GitHub slug among a folder's remotes: `origin` first, then by name.
String? githubSlugOfRemotes(Map<String, String> remotes) {
  final names = remotes.keys.toList()..sort((a, b) => a == 'origin' ? -1 : (b == 'origin' ? 1 : a.compareTo(b)));
  for (final n in names) {
    final s = githubSlugOf(remotes[n]!);
    if (s != null) return s;
  }
  return null;
}

/// One HTTP answer (the REST API, or a download's first response).
typedef HttpAnswer = ({int status, String body, Map<String, String> headers});

/// A GET of an API URL; throws [SocketException]/[HttpException]/[TimeoutException] when offline.
typedef HttpGet = Future<HttpAnswer> Function(Uri uri);

/// Downloads [url] to [dest] (a new file); [cancelled] is asked between chunks (true: stop, the
/// partial file is removed by the caller). Throws on any failure.
typedef Download = Future<void> Function(Uri url, String dest, {required bool Function() cancelled});

final class GitHubError implements Exception {
  GitHubError(this.message, {this.status, this.rateLimited = false, this.reset});
  final String message;
  final int? status;
  final bool rateLimited;
  final DateTime? reset;
  @override
  String toString() => message;
}

/// An API answer: [json] for 200, null with [status] 404 for "not there".
final class ApiAnswer {
  ApiAnswer(this.status, this.json);
  final int status;
  final Object? json;
}

/// How the facts are read: `gh api` or the REST API.
abstract interface class GitHubApi {
  String get via;
  Future<ApiAnswer> get(String path);
}

/// `gh api <path>` (the user's own login; also private repos).
final class GhCliApi implements GitHubApi {
  GhCliApi(this.ctx, this.gh);
  final Ctx ctx;
  final String gh;

  @override
  String get via => 'gh';

  @override
  Future<ApiAnswer> get(String path) async {
    final r = await ctx.runner.run([gh, 'api', '-H', 'Accept: application/vnd.github+json', path],
        extraEnv: const {'GH_PROMPT_DISABLED': '1', 'NO_COLOR': '1', 'GH_NO_UPDATE_NOTIFIER': '1'}, timeout: const Duration(seconds: 30));
    if (r.ok) {
      try {
        return ApiAnswer(200, jsonDecode(r.stdout));
      } on FormatException {
        throw GitHubError(trf('gh api {0}: not JSON', [path]));
      }
    }
    final status = int.tryParse(RegExp(r'HTTP (\d{3})').firstMatch(r.stderr)?.group(1) ?? '');
    if (status == 404) return ApiAnswer(404, null);
    // no answer from GitHub at all: offline, like the REST API's SocketException
    if (status == null && (r.code == 124 || _transport.hasMatch(r.stderr))) {
      throw SocketException('gh: ${_firstLine(r.stderr)}');
    }
    final limited = status == 429 || (status == 403 && r.stderr.toLowerCase().contains(tr('rate limit')));
    throw GitHubError(
      limited ? tr('rate limited') : trf('gh api {0}: {1}', [path, _firstLine(r.stderr)]),
      status: status,
      rateLimited: limited,
    );
  }
}

/// The public REST API without a token (60 requests an hour per address).
final class RestApi implements GitHubApi {
  RestApi(this.http, {this.base = 'https://api.github.com/'});
  final HttpGet http;
  final String base;

  @override
  String get via => 'rest';

  @override
  Future<ApiAnswer> get(String path) async {
    final a = await http(Uri.parse('$base$path'));
    if (a.status == 200) {
      try {
        return ApiAnswer(200, jsonDecode(a.body));
      } on FormatException {
        throw GitHubError(trf('{0}: not JSON', [path]), status: 200);
      }
    }
    if (a.status == 404) return ApiAnswer(404, null);
    final remaining = a.headers['x-ratelimit-remaining'];
    final limited = a.status == 429 || (a.status == 403 && (remaining == '0' || a.body.toLowerCase().contains(tr('rate limit'))));
    final resetSec = int.tryParse(a.headers['x-ratelimit-reset'] ?? '');
    final reset = resetSec == null ? null : DateTime.fromMillisecondsSinceEpoch(resetSec * 1000, isUtc: true);
    throw GitHubError(
      limited ? trf('rate limited{0}', [reset == null ? '' : trf(' until {0}', [reset.toIso8601String()])]) : trf('{0}: HTTP {1}', [path, a.status]),
      status: a.status,
      rateLimited: limited,
      reset: reset,
    );
  }
}

/// The web URL `https://github.com/<org>/<repo>` and the clone URL for a slug.
String githubWebUrl(String slug) => 'https://github.com/$slug';

/// `org/repo` from a GitHub URL (https, ssh, git@), lower case; null for anything else.
String? githubSlugOf(String url) {
  final u = url.trim();
  final m = RegExp(r'^(?:https?://(?:[^@/]+@)?github\.com/|ssh://git@github\.com/|git@github\.com:|git://github\.com/)([^/]+)/([^/]+?)(?:\.git)?/?$',
          caseSensitive: false)
      .firstMatch(u);
  if (m == null) return null;
  return '${m.group(1)}/${m.group(2)}'.toLowerCase();
}

/// A version from a tag or package version: `v0.14.2`, `0.14.2-1`, `0.1.4+5` → [0, 14, 2] …;
/// null when it doesn't start with numbers.
List<int>? parseVersion(String? v) {
  if (v == null) return null;
  final m = RegExp(r'^[vV]?(\d+(?:\.\d+)*)').firstMatch(v.trim());
  if (m == null) return null;
  return [for (final part in m.group(1)!.split('.')) int.parse(part)];
}

/// < 0, 0, > 0; null when either isn't a version.
int? compareVersions(String? a, String? b) {
  final x = parseVersion(a), y = parseVersion(b);
  if (x == null || y == null) return null;
  for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}

/// The tag's version (`v0.1.4` → `0.1.4`).
String tagVersion(String tag) => tag.startsWith('v') || tag.startsWith('V') ? tag.substring(1) : tag;

/// A release as kept in the cache.
Map<String, dynamic> releaseFacts(Map json) => {
  'tag': json['tag_name'],
  'name': json['name'],
  'published': json['published_at'],
  'url': json['html_url'],
  'prerelease': json['prerelease'] == true,
  'assets': [
    for (final a in (json['assets'] as List? ?? const []))
      if (a is Map)
        {
          'name': a['name'],
          'size': a['size'],
          'url': a['browser_download_url'],
          if (a['digest'] is String) 'digest': a['digest'],
        },
  ],
};

/// The GitHub facts of one core: cache, refresh, releases, downloads.
final class GitHub {
  GitHub(this.ctx);
  final Ctx ctx;

  /// The REST API's GET (tests inject fixtures).
  HttpGet? http;

  /// Downloads (tests inject a copy from fixtures).
  Download? download;

  /// Tests: the API to use, whatever is installed.
  GitHubApi? api;

  /// When this process last tried each repo (a failed try counts for the throttle too).
  final Map<String, DateTime> _tried = {};

  bool get offline => ctx.environment['MAPRISMA_MANAGER_OFFLINE'] == '1';

  String get cacheFile => p.join(ctx.paths.managerState, 'github.json');
  String get downloads => p.join(ctx.paths.cache, appFolder, 'downloads');

  /// GitHub repos of catalog inputs that have none in the catalog, found by [resolveLinks]:
  /// input repo → slug and how (`remote`: a remote of its folder; `org`: the org repo of its name).
  Map<String, ({String slug, String via})> links = {};

  /// An input's GitHub repo: the catalog's, else the one found ([resolveLinks] first).
  String? slugOf(Input i) => i.github ?? links[i.repo]?.slug;

  /// How [slugOf] knows it: `catalog`, `remote`, `org`, or null (local only).
  String? linkVia(Input i) => i.github != null ? 'catalog' : links[i.repo]?.via;

  /// The URL to clone an input from; null = local only.
  String? cloneUrlOf(Input i) {
    final s = slugOf(i);
    return s == null ? null : ctx.cloneUrlFor(s);
  }

  /// Finds the GitHub repo of each catalog input without one: its folder's GitHub remote, else
  /// the org repo of its name (as last listed). No network.
  Future<void> resolveLinks() async {
    final org = [for (final r in orgRepos()) '${r['name']}'.toLowerCase()];
    final found = <String, ({String slug, String via})>{};
    for (final a in catalog) {
      for (final i in a.inputs) {
        if (i.github != null || found.containsKey(i.repo)) continue;
        final folder = ctx.repoFolder(i.repo);
        if (FileSystemEntity.typeSync(p.join(folder, '.git')) != FileSystemEntityType.notFound) {
          final s = githubSlugOfRemotes(await ctx.git.remotes(folder));
          if (s != null) {
            found[i.repo] = (slug: s, via: 'remote');
            continue;
          }
        }
        final name = orgNamesFor(i.repo).where(org.contains).firstOrNull;
        if (name != null) found[i.repo] = (slug: '$githubOrg/$name', via: 'org');
      }
    }
    links = found;
  }

  /// Every GitHub repo of the catalog (or of one app), in catalog order ([resolveLinks] first).
  List<String> slugs([AppEntry? app]) => [
    for (final a in app == null ? catalog : [app])
      for (final i in a.inputs) ?slugOf(i),
  ].fold<List<String>>([], (l, s) => l.contains(s) ? l : (l..add(s)));

  /// The org's repos as last listed (`{name, url, public, description, archived, fork}`).
  List<Map<String, dynamic>> orgRepos({Map<String, dynamic>? cache}) {
    final o = (cache ?? _load())['org'];
    final list = o is Map ? o['repos'] : null;
    return [for (final r in list is List ? list : const []) if (r is Map && r['name'] is String) Map<String, dynamic>.from(r)];
  }

  /// When the org was listed and how that went: `{org, known, checked, age, stale, error?}`.
  Map<String, dynamic> orgFacts({Map<String, dynamic>? cache}) {
    final o = (cache ?? _load())['org'];
    final checked = o is Map && o['checked'] is String ? DateTime.tryParse(o['checked']) : null;
    final now = ctx.clock();
    return {
      'org': githubOrg,
      'url': githubWebUrl(githubOrg),
      'known': o is Map && o['repos'] is List,
      'checked': checked?.toUtc().toIso8601String(),
      'age': checked == null ? null : now.difference(checked).inSeconds,
      'stale': checked == null || now.difference(checked) >= githubInterval,
      if (o is Map && o['error'] is String) 'error': o['error'],
    };
  }

  /// Public `maprisma-*` repos owned by [githubUser] as last listed.
  List<Map<String, dynamic>> userRepos({Map<String, dynamic>? cache}) {
    final u = (cache ?? _load())['user'];
    final list = u is Map ? u['repos'] : null;
    return [for (final r in list is List ? list : const []) if (r is Map && r['name'] is String) Map<String, dynamic>.from(r)];
  }

  /// When [githubUser]'s repos were listed and how that went: `{user, known, checked, age, stale, error?}`.
  Map<String, dynamic> userFacts({Map<String, dynamic>? cache}) {
    final u = (cache ?? _load())['user'];
    final checked = u is Map && u['checked'] is String ? DateTime.tryParse(u['checked']) : null;
    final now = ctx.clock();
    return {
      'user': githubUser,
      'url': githubWebUrl(githubUser),
      'known': u is Map && u['repos'] is List,
      'checked': checked?.toUtc().toIso8601String(),
      'age': checked == null ? null : now.difference(checked).inSeconds,
      'stale': checked == null || now.difference(checked) >= githubInterval,
      if (u is Map && u['error'] is String) 'error': u['error'],
    };
  }

  /// Lists public `maprisma-*` repos owned by [githubUser] (passing [notAnApp]), at most every
  /// [githubInterval] unless [force]. A failure keeps the last list.
  Future<Map<String, dynamic>> refreshUserRepos({bool force = false, GitHubApi? using}) async {
    final now = ctx.clock();
    final before = _load()['user'];
    final last = [
      if (before is Map && before['checked'] is String) DateTime.tryParse(before['checked']),
      if (before is Map && before['lastTry'] is String) DateTime.tryParse(before['lastTry']),
      _tried[':user'],
    ].whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    if (!force && last != null && now.difference(last) < githubInterval) return {'checked': false, 'skipped': 'recent'};
    _tried[':user'] = now;
    final api = using ?? await chooseApi();
    Map<String, dynamic> update;
    Map<String, dynamic> result;
    try {
      final all = <Object?>[];
      for (var page = 1;; page++) {
        if (page > 20) throw GitHubError(trf('the user {0} has more than 2000 repos: not listed', [githubUser]));
        final a = await api.get('users/$githubUser/repos?per_page=100&type=owner&page=$page');
        if (a.status == 404 || a.json is! List) throw GitHubError(trf('the user {0} was not found', [githubUser]), status: a.status);
        final got = a.json as List;
        all.addAll(got);
        if (got.length < 100) break;
      }
      final repos = [
        for (final r in all)
          if (r is Map &&
              r['name'] is String &&
              r['private'] != true &&
              r['visibility'] != 'private' &&
              (r['name'] as String).toLowerCase().startsWith('maprisma-') &&
              !notAnApp(r['name'] as String) &&
              !notAnApp(canonicalRepoKey(r['name'] as String)))
            {
              'name': r['name'],
              'url': r['html_url'] is String ? r['html_url'] : githubWebUrl('$githubUser/${r['name']}'),
              'public': true,
              'description': r['description'] is String ? r['description'] : null,
              if (r['default_branch'] is String) 'defaultBranch': r['default_branch'],
              'archived': r['archived'] == true,
              'fork': r['fork'] == true,
            },
      ];
      update = {'checked': now.toUtc().toIso8601String(), 'via': api.via, 'repos': repos};
      result = {'checked': true, 'via': api.via, 'repos': repos.length};
    } on GitHubError catch (err) {
      update = {'lastTry': now.toUtc().toIso8601String(), 'error': err.message, 'via': api.via};
      result = {'checked': false, 'error': err.message, if (err.rateLimited) 'rateLimited': true};
    } on Object catch (err) {
      final why = 'offline: ${err is SocketException ? err.message : err}';
      update = {'lastTry': now.toUtc().toIso8601String(), 'error': why, 'via': api.via};
      result = {'checked': false, 'error': why};
    }
    await withStateLock(ctx.paths, () async {
      final data = _load();
      final old = data['user'] is Map ? Map<String, dynamic>.from(data['user'] as Map) : <String, dynamic>{};
      data['user'] = update.containsKey('repos') ? update : {...old, ...update};
      data['schema'] = 1;
      _save(data);
    });
    return result;
  }

  /// Lists the org's repos (gh: also the private ones the login sees; REST: the public ones),
  /// at most every [githubInterval] unless [force]. A failure keeps the last list.
  Future<Map<String, dynamic>> refreshOrg({bool force = false, GitHubApi? using}) async {
    final now = ctx.clock();
    final before = _load()['org'];
    final last = [
      if (before is Map && before['checked'] is String) DateTime.tryParse(before['checked']),
      if (before is Map && before['lastTry'] is String) DateTime.tryParse(before['lastTry']),
      _tried[':org'],
    ].whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    if (!force && last != null && now.difference(last) < githubInterval) return {'checked': false, 'skipped': 'recent'};
    _tried[':org'] = now;
    final api = using ?? await chooseApi();
    Map<String, dynamic> update;
    Map<String, dynamic> result;
    try {
      // every page (100 each); the list is replaced only when all of them came
      final all = <Object?>[];
      for (var page = 1;; page++) {
        if (page > 20) throw GitHubError(trf('the org {0} has more than 2000 repos: not listed', [githubOrg]));
        final a = await api.get('orgs/$githubOrg/repos?per_page=100&type=all&page=$page');
        if (a.status == 404 || a.json is! List) throw GitHubError(trf('the org {0} was not found', [githubOrg]), status: a.status);
        final got = a.json as List;
        all.addAll(got);
        if (got.length < 100) break;
      }
      final repos = [
        for (final r in all)
          if (r is Map && r['name'] is String)
            {
              'name': r['name'],
              'url': r['html_url'] is String ? r['html_url'] : githubWebUrl('$githubOrg/${r['name']}'),
              'public': r['private'] is bool ? !(r['private'] as bool) : null,
              'description': r['description'] is String ? r['description'] : null,
              if (r['default_branch'] is String) 'defaultBranch': r['default_branch'],
              'archived': r['archived'] == true,
              'fork': r['fork'] == true,
            },
      ];
      update = {'checked': now.toUtc().toIso8601String(), 'via': api.via, 'repos': repos};
      result = {'checked': true, 'via': api.via, 'repos': repos.length};
    } on GitHubError catch (err) {
      update = {'lastTry': now.toUtc().toIso8601String(), 'error': err.message, 'via': api.via};
      result = {'checked': false, 'error': err.message, if (err.rateLimited) 'rateLimited': true};
    } on Object catch (err) {
      final why = 'offline: ${err is SocketException ? err.message : err}';
      update = {'lastTry': now.toUtc().toIso8601String(), 'error': why, 'via': api.via};
      result = {'checked': false, 'error': why};
    }
    await withStateLock(ctx.paths, () async {
      final data = _load();
      final old = data['org'] is Map ? Map<String, dynamic>.from(data['org'] as Map) : <String, dynamic>{};
      data['org'] = update.containsKey('repos') ? update : {...old, ...update};
      data['schema'] = 1;
      _save(data);
    });
    return result;
  }

  Map<String, dynamic> cacheSnapshot() => _load();

  Map<String, dynamic> _load() {
    try {
      final data = jsonDecode(File(cacheFile).readAsStringSync());
      if (data is Map<String, dynamic> && data['repos'] is Map<String, dynamic>) return data;
    } on FileSystemException {
      // none yet
    } on FormatException {
      // a broken cache counts as none
    }
    return {'schema': 1, 'repos': <String, dynamic>{}};
  }

  void _save(Map<String, dynamic> data) => atomicWrite(cacheFile, const JsonEncoder.withIndent('  ').convert(data));

  /// What is known about [slug] (cache only, no network): `{repo, url, known, …facts, checked,
  /// age (seconds), stale, error?, lastTry?}`.
  Map<String, dynamic> facts(String slug, {Map<String, dynamic>? cache}) {
    final e = ((cache ?? _load())['repos'] as Map)[slug];
    final out = <String, dynamic>{'repo': slug, 'url': githubWebUrl(slug), 'cloneUrl': ctx.cloneUrlFor(slug)};
    if (e is! Map) return {...out, 'known': false, 'stale': true};
    final checked = e['checked'] is String ? DateTime.tryParse(e['checked']) : null;
    final f = e['facts'];
    final now = ctx.clock();
    return {
      ...out,
      'known': f is Map,
      if (f is Map) ...{
        if (f['url'] is String) 'url': f['url'],
        'public': f['public'],
        'defaultBranch': f['defaultBranch'],
        'release': f['release'],
      },
      'checked': checked?.toUtc().toIso8601String(),
      'age': checked == null ? null : now.difference(checked).inSeconds,
      'stale': checked == null || now.difference(checked) >= githubInterval,
      if (e['error'] is String) 'error': e['error'],
      if (e['lastTry'] is String) 'lastTry': e['lastTry'],
      if (e['via'] is String) 'via': e['via'],
    };
  }

  /// The facts of every catalog repo at once (one read of the cache).
  Map<String, Map<String, dynamic>> allFacts() {
    final cache = _load();
    return {for (final s in slugs()) s: facts(s, cache: cache)};
  }

  /// gh when installed and logged in, else the REST API.
  Future<GitHubApi> chooseApi() async {
    if (api != null) return api!;
    final named = ctx.environment['MAPRISMA_MANAGER_GH'];
    final gh = named != null && named.isNotEmpty ? ctx.runner.which(named) : (offline ? null : ctx.runner.which('gh'));
    if (gh != null) {
      final st = await ctx.runner.run([gh, 'auth', 'status', '--hostname', 'github.com'],
          extraEnv: const {'GH_PROMPT_DISABLED': '1', 'NO_COLOR': '1'}, timeout: const Duration(seconds: 20));
      if (st.ok) return GhCliApi(ctx, gh);
    }
    return RestApi(http ?? _httpGet);
  }

  Future<HttpAnswer> _httpGet(Uri uri) async {
    if (offline) throw const SocketException('offline (MAPRISMA_MANAGER_OFFLINE)');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri);
      req.headers
        ..set('Accept', 'application/vnd.github+json')
        ..set('User-Agent', 'maprisma-settings')
        ..set('X-GitHub-Api-Version', '2022-11-28');
      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
      final headers = <String, String>{};
      res.headers.forEach((k, v) => headers[k.toLowerCase()] = v.join(','));
      return (status: res.statusCode, body: body, headers: headers);
    } finally {
      client.close(force: true);
    }
  }

  /// Reads the facts of one repo from GitHub (two requests: the repo and its latest release).
  Future<Map<String, dynamic>> _read(GitHubApi api, String slug) async {
    final repo = await api.get('repos/$slug');
    if (repo.status == 404 || repo.json is! Map) {
      throw GitHubError(tr('not found on GitHub (or private without access)'), status: 404);
    }
    final r = repo.json as Map;
    final latest = await api.get('repos/$slug/releases/latest');
    return {
      'url': r['html_url'] is String ? r['html_url'] : githubWebUrl(slug),
      'public': r['private'] is bool ? !(r['private'] as bool) : (r['visibility'] == null ? null : r['visibility'] == 'public'),
      'defaultBranch': r['default_branch'],
      'release': latest.status == 200 && latest.json is Map ? releaseFacts(latest.json as Map) : null,
    };
  }

  /// `github.refresh`: reads the facts of every repo (of [only]) not checked or tried within
  /// [githubInterval] (all of them with [force]). A failure keeps the last known facts.
  Future<Map<String, dynamic>> refresh({List<String>? only, bool force = false}) async {
    // Everything: the org's list first (it links catalog apps and shows new ones).
    Map<String, dynamic>? org;
    if (only == null) {
      org = await refreshOrg(force: force);
      await resolveLinks();
    }
    final list = only ?? slugs();
    final now = ctx.clock();
    final results = <Map<String, dynamic>>[];
    GitHubApi? api;
    // GitHub refused the org's list for the rate: no more requests now. (Offline: the first repo
    // tries once more and records the error with its facts.)
    String? stop = org?['rateLimited'] == true ? '${org!['error']}' : null;
    final updates = <String, Map<String, dynamic>>{};
    final before = _load();
    for (final slug in list) {
      final e = (before['repos'] as Map)[slug];
      final last = [
        if (e is Map && e['checked'] is String) DateTime.tryParse(e['checked']),
        if (e is Map && e['lastTry'] is String) DateTime.tryParse(e['lastTry']),
        _tried[slug],
      ].whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
      if (!force && last != null && now.difference(last) < githubInterval) {
        results.add({'repo': slug, 'checked': false, 'skipped': 'recent', 'at': last.toUtc().toIso8601String()});
        continue;
      }
      if (stop != null) {
        results.add({'repo': slug, 'checked': false, 'skipped': stop});
        continue;
      }
      api ??= await chooseApi();
      _tried[slug] = now;
      try {
        final f = await _read(api, slug);
        updates[slug] = {'checked': now.toUtc().toIso8601String(), 'via': api.via, 'facts': f};
        results.add({'repo': slug, 'checked': true, 'via': api.via, 'release': (f['release'] as Map?)?['tag']});
      } on GitHubError catch (err) {
        updates[slug] = {'lastTry': now.toUtc().toIso8601String(), 'error': err.message, 'via': api.via};
        results.add({'repo': slug, 'checked': false, 'error': err.message, 'status': ?err.status});
        if (err.rateLimited) stop = err.message;
      } on Object catch (err) {
        // offline, DNS, timeout: the last known facts stay
        final why = 'offline: ${err is SocketException ? err.message : err}';
        updates[slug] = {'lastTry': now.toUtc().toIso8601String(), 'error': why, 'via': api.via};
        results.add({'repo': slug, 'checked': false, 'error': why});
        stop = 'offline';
      }
    }
    // Also refresh public maprisma-* repos under githubUser and read the latest release for
    // uncataloged app repos across both maprisma org and githubUser (1 request each, reusing
    // the repo metadata already fetched, throttled by githubInterval unless force, and capped
    // per run so unauthenticated REST stays within its hourly budget).
    Map<String, dynamic>? user;
    final discoveredResults = <Map<String, dynamic>>[];
    if (only == null) {
      if (stop == null) {
        user = await refreshUserRepos(force: force, using: api);
        if (user['rateLimited'] == true) {
          stop = '${user['error']}';
        } else if ((user['error'] as String?)?.startsWith('offline:') == true) {
          stop = 'offline';
        }
      }
      final known = {for (final s in list) s.toLowerCase()};
      final knownRepos = {
        for (final a in catalog)
          for (final i in a.inputs) ...[
            i.repo.toLowerCase(),
            for (final alias in repoFolderAliases[i.repo] ?? const <String>[]) alias.toLowerCase(),
          ],
      };
      final knownCanonical = {
        for (final r in knownRepos) canonicalRepoKey(r),
        for (final s in known) canonicalRepoKey(s.split('/').last),
      };
      final orgCanonical = <String>{};
      final candidates = <({String slug, Map<String, dynamic> repo})>[];
      for (final r in orgRepos()) {
        final name = '${r['name']}';
        final slug = '$githubOrg/$name'.toLowerCase();
        if (r['archived'] == true || notAnApp(name) || known.contains(slug)) continue;
        orgCanonical.add(canonicalRepoKey(name));
        candidates.add((slug: slug, repo: r));
      }
      for (final r in userRepos()) {
        if (!isDiscoverableUserRepo(
          r,
          knownSlugs: known,
          knownRepos: knownRepos,
          knownCanonical: knownCanonical,
          orgCanonical: orgCanonical,
        )) {
          continue;
        }
        final name = '${r['name']}';
        final slug = '${githubUser.toLowerCase()}/${name.toLowerCase()}';
        candidates.add((slug: slug, repo: r));
      }
      var checkedDiscovered = 0;
      for (final (:slug, repo: r) in candidates) {
        final e = (before['repos'] as Map)[slug];
        final last = [
          if (e is Map && e['checked'] is String) DateTime.tryParse(e['checked']),
          if (e is Map && e['lastTry'] is String) DateTime.tryParse(e['lastTry']),
          _tried[slug],
        ].whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
        if (!force && last != null && now.difference(last) < githubInterval) {
          discoveredResults.add({'repo': slug, 'checked': false, 'skipped': 'recent', 'at': last.toUtc().toIso8601String()});
          continue;
        }
        if (stop != null) {
          discoveredResults.add({'repo': slug, 'checked': false, 'skipped': stop});
          continue;
        }
        api ??= await chooseApi();
        final limit = api.via == 'rest' ? 6 : 25;
        if (checkedDiscovered >= limit) {
          discoveredResults.add({'repo': slug, 'checked': false, 'skipped': 'budget'});
          continue;
        }
        checkedDiscovered++;
        _tried[slug] = now;
        try {
          final latest = await api.get('repos/$slug/releases/latest');
          final f = {
            'url': r['url'] is String ? r['url'] : githubWebUrl(slug),
            'public': r['public'],
            'defaultBranch': r['defaultBranch'],
            'release': latest.status == 200 && latest.json is Map ? releaseFacts(latest.json as Map) : null,
          };
          updates[slug] = {'checked': now.toUtc().toIso8601String(), 'via': api.via, 'facts': f};
          discoveredResults.add({'repo': slug, 'checked': true, 'via': api.via, 'release': (f['release'] as Map?)?['tag']});
        } on GitHubError catch (err) {
          updates[slug] = {'lastTry': now.toUtc().toIso8601String(), 'error': err.message, 'via': api.via};
          discoveredResults.add({'repo': slug, 'checked': false, 'error': err.message});
          if (err.rateLimited) stop = err.message;
        } on Object catch (err) {
          final why = 'offline: ${err is SocketException ? err.message : err}';
          updates[slug] = {'lastTry': now.toUtc().toIso8601String(), 'error': why, 'via': api.via};
          discoveredResults.add({'repo': slug, 'checked': false, 'error': why});
          stop = 'offline';
        }
      }
    }
    if (updates.isNotEmpty) {
      await withStateLock(ctx.paths, () async {
        final data = _load(); // again: another Manager may have written meanwhile
        final repos = data['repos'] as Map<String, dynamic>;
        for (final u in updates.entries) {
          final old = repos[u.key] is Map ? Map<String, dynamic>.from(repos[u.key] as Map) : <String, dynamic>{};
          if (u.value.containsKey('facts')) {
            repos[u.key] = u.value;
          } else {
            repos[u.key] = {...old, ...u.value}; // facts and checked kept
          }
        }
        data['schema'] = 1;
        _save(data);
      });
    }
    return {
      'force': force,
      'via': api?.via,
      'org': ?org,
      'user': ?user,
      'repos': results,
      if (only == null) 'discovered': discoveredResults,
      'facts': {for (final s in list) s: facts(s)},
    };
  }

  /// The release [tag] of [slug], read now (null: no such release); without a tag the latest,
  /// from the cache when fresh, else refreshed (null: none).
  Future<Map<String, dynamic>?> release(String slug, {String? tag}) async {
    if (tag == null) {
      var f = facts(slug);
      if (f['stale'] == true) {
        final r = await refresh(only: [slug], force: true);
        final res = (r['repos'] as List).single as Map;
        if (res['error'] != null && f['known'] != true) throw GitHubError('${res['error']}');
        f = facts(slug);
      }
      final rel = f['release'];
      return rel is Map ? Map<String, dynamic>.from(rel) : null;
    }
    final api = await chooseApi();
    final a = await api.get('repos/$slug/releases/tags/${Uri.encodeComponent(tag)}');
    if (a.status == 404 || a.json is! Map) return null;
    return releaseFacts(a.json as Map);
  }

  /// Downloads an asset with the injected [download], else HttpClient (redirects followed).
  Future<void> fetchTo(Uri url, String dest, {required bool Function() cancelled}) async {
    final d = download;
    if (d != null) return d(url, dest, cancelled: cancelled);
    if (offline) throw const SocketException('offline (MAPRISMA_MANAGER_OFFLINE)');
    if (url.scheme != 'https') throw GitHubError(trf('not an https URL: {0}', [url]));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    final out = File(dest).openWrite();
    try {
      final req = await client.getUrl(url);
      req.headers.set('User-Agent', 'maprisma-settings');
      final res = await req.close().timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) throw GitHubError(trf('download: HTTP {0}', [res.statusCode]), status: res.statusCode);
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        if (cancelled()) throw const _Stopped();
        out.add(chunk);
      }
    } finally {
      await out.close();
      client.close(force: true);
    }
  }
}

final class _Stopped implements Exception {
  const _Stopped();
  @override
  String toString() => 'cancelled';
}

/// The sha256 in a `.sha256` asset (`<hash>  <name>` or just the hash); the name, when there is
/// one, must be [asset]. Null when it isn't one.
String? parseSha256File(String text, String asset) {
  for (final line in const LineSplitter().convert(text)) {
    final m = RegExp(r'^\s*([0-9a-fA-F]{64})(?:\s+\*?(\S.*?))?\s*$').firstMatch(line);
    if (m == null) continue;
    final name = m.group(2);
    if (name != null && p.basename(name) != asset) return null;
    return m.group(1)!.toLowerCase();
  }
  return null;
}

/// sha256 of a file, streamed.
Future<String> sha256OfFile(String path) async => (await sha256.bind(File(path).openRead()).first).toString();

final _transport = RegExp(
  r'error connecting to|dial tcp|no such host|could not resolve|connection refused|network is unreachable|i/o timeout|timed out|TLS handshake',
  caseSensitive: false,
);

String _firstLine(String s) => s.trim().split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => 'failed');
