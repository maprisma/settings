// Found GitHub repos and new apps: catalog apps without a GitHub repo in the catalog get the one
// of their folder's remote or the org repo of their name; maprisma* folders and org repos the
// catalog doesn't know are listed, and a GitHub-only one can be cloned. Never the network.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'github_test.dart' show restFixture;
import 'support.dart';

Map<String, dynamic> orgRepo(String name, {bool private = false, bool archived = false, String? description}) => {
  'name': name,
  'html_url': 'https://github.com/maprisma/$name',
  'private': private,
  'archived': archived,
  'fork': false,
  'description': description,
};

Map<String, dynamic> userRepo(String name, {bool private = false, bool archived = false, String? description}) => {
  'name': name,
  'html_url': 'https://github.com/uBruckhaus/$name',
  'private': private,
  'archived': archived,
  'fork': false,
  'description': description,
};

Map<String, dynamic> appOf(Map<String, dynamic> list, String id) =>
    (list['apps'] as List).cast<Map<String, dynamic>>().firstWhere((a) => a['id'] == id);

void main() {
  late World w;
  setUp(() {
    w = World.create();
    w.fake('pacman', 'exit 1');
  });
  tearDown(() => w.dispose());

  /// The org's list as the REST API gives it (everything else 404).
  HttpGet org(List<Map<String, dynamic>> repos, List<String> calls) => restFixture({'orgs/maprisma/repos': (200, repos)}, calls);

  test('a catalog app without a GitHub repo gets its folder\'s GitHub remote', () async {
    final dir = w.repo('maprisma-theme');
    w.git(dir, ['remote', 'add', 'origin', 'https://github.com/maprisma/theme.git']);
    final core = w.core();
    final a = appOf(await core.call('apps.list'), 'theme');
    final input = ((a['sources'] as Map)['inputs'] as List).first as Map;
    expect(input['github']['repo'], 'maprisma/theme');
    expect(input['github']['linkedBy'], 'remote');
    expect(input['remote']['name'], 'origin');
    expect((a['sources'] as Map)['where'], 'both');
    expect(core.ctx.github.slugs(), contains('maprisma/theme'));
  });

  test('without a GitHub remote: the org repo of its name, once the org was listed', () async {
    w.repo('maprisma-display'); // no remote
    final core = w.core();
    expect(((appOf(await core.call('apps.list'), 'display')['sources'] as Map)['inputs'] as List).first['github'], isNull);

    final calls = <String>[];
    core.ctx.github.http = org([orgRepo('display'), orgRepo('launcher')], calls);
    final r = await core.call('github.refresh', {'force': true});
    expect((r['org'] as Map)['checked'], isTrue);
    expect(calls.first, 'orgs/maprisma/repos'); // (the query, page=1, isn't in the recorded path)
    // the found repo is refreshed in the same run
    expect([for (final x in r['repos'] as List) x['repo']], contains('maprisma/display'));

    final input = ((appOf(await core.call('apps.list'), 'display')['sources'] as Map)['inputs'] as List).first as Map;
    expect(input['github']['repo'], 'maprisma/display');
    expect(input['github']['linkedBy'], 'org');
    expect(input['remote'], isNull); // the folder has no remote that is it
  });

  test('a catalog GitHub repo is never replaced by a folder remote', () async {
    final dir = w.repo('maprisma-wlan-monitor');
    w.git(dir, ['remote', 'add', 'origin', 'https://github.com/someone/fork.git']);
    final core = w.core();
    final input = ((appOf(await core.call('apps.list'), 'wlan')['sources'] as Map)['inputs'] as List).first as Map;
    expect(input['github']['repo'], 'maprisma/wlan-monitor');
    expect(input['github']['linkedBy'], 'catalog');
  });

  test('new apps: unknown maprisma* folders and org repos; known ones, copies, omarchy and archived are not listed', () async {
    // a new local app with its GitHub remote, a local-only one, a copy of a known app
    final sky = w.repo('maprisma-sky');
    w.git(sky, ['remote', 'add', 'origin', 'git@github.com:maprisma/sky.git']);
    w.repo('maprisma-notes');
    final copy = w.repo('maprisma-wlan-old');
    w.git(copy, ['remote', 'add', 'origin', 'https://github.com/maprisma/wlan-monitor.git']);
    Directory(p.join(w.projects, 'maprisma-plain')).createSync(recursive: true); // no git repo
    w.repo('other-thing');

    final core = w.core();
    final calls = <String>[];
    core.ctx.github.http = org([
      orgRepo('sky', description: 'Sky'),
      orgRepo('notes'), // the local-only folder of its name
      orgRepo('clock', private: true, description: 'A clock'),
      orgRepo('wlan-monitor'),
      orgRepo('omarchy-maprisma'),
      orgRepo('old', archived: true),
      orgRepo('maprisma-addons'),
      orgRepo('../escape'),
      orgRepo('.github'),
    ], calls);
    await core.call('github.refresh', {'force': true});

    final d = (await core.call('apps.list'))['discovered'] as Map;
    final apps = (d['apps'] as List).cast<Map<String, dynamic>>();
    expect([for (final a in apps) a['name']], ['clock', 'maprisma-notes', 'maprisma-sky']);
    final clock = apps[0], notes = apps[1], skyApp = apps[2];
    expect(clock['folder'], isNull);
    expect(clock['cloneTo'], p.join(w.projects, 'maprisma-clock'));
    expect(clock['github'], containsPair('public', false));
    expect(clock['github'], containsPair('linkedBy', 'org'));
    expect(notes['folder'], p.join(w.projects, 'maprisma-notes'));
    expect(notes['github'], containsPair('linkedBy', 'name'));
    expect(skyApp['github'], containsPair('repo', 'maprisma/sky'));
    expect(skyApp['github'], containsPair('linkedBy', 'remote'));
    expect(skyApp['github'], containsPair('description', 'Sky'));
    expect((d['org'] as Map)['known'], isTrue);
  });

  test('a GitHub-only new app is cloned into the projects folder; nothing else is', () async {
    final bare = p.join(w.dir, 'github', 'clock.git');
    final src = p.join(w.dir, 'src-clock');
    Directory(src).createSync(recursive: true);
    w.git(src, ['init', '-q', '-b', 'main']);
    File(p.join(src, 'README.md')).writeAsStringSync('clock\n');
    w.git(src, ['add', '.']);
    w.git(src, ['commit', '-q', '-m', 'one']);
    w.git(w.dir, ['clone', '-q', '--bare', src, bare]);

    final core = w.core();
    core.ctx.cloneUrlFor = (slug) => slug == 'maprisma/clock' ? bare : '/nowhere/$slug.git';
    core.ctx.github.http = org([orgRepo('clock')], <String>[]);
    await core.call('github.refresh', {'force': true});

    await expectLater(core.call('discovered.clone', {'repo': 'maprisma/launcher'}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'not_found')));
    await expectLater(core.call('discovered.clone', {'repo': '../x'}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')));

    final r = await core.call('discovered.clone', {'repo': 'maprisma/clock'});
    final to = p.join(w.projects, 'maprisma-clock');
    expect(r['folder'], to);
    expect(File(p.join(to, 'README.md')).readAsStringSync(), 'clock\n');
    expect(Directory(w.projects).listSync().map((e) => p.basename(e.path)).where((n) => n.contains('.clone-')), isEmpty);

    // now it has a folder: listed with it, and not cloned again
    final d = (await core.call('discovered.list'))['apps'] as List;
    expect((d.single as Map)['folder'], to);
    await expectLater(core.call('discovered.clone', {'repo': 'maprisma/clock'}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'exists')));
  });

  test('a failed clone leaves nothing behind', () async {
    final core = w.core();
    core.ctx.cloneUrlFor = (slug) => p.join(w.dir, 'gone.git');
    core.ctx.github.http = org([orgRepo('clock')], <String>[]);
    await core.call('github.refresh', {'force': true});
    await expectLater(core.call('discovered.clone', {'repo': 'maprisma/clock'}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'clone_failed')));
    expect(Directory(w.projects).existsSync() ? Directory(w.projects).listSync().map((e) => p.basename(e.path)).where((n) => n.contains('clock')) : const [], isEmpty);
  });

  test('the org list: refreshed at most every 30 minutes; a failure keeps the last list', () async {
    var now = DateTime.utc(2026, 11, 10, 8);
    final core = w.core(clock: () => now);
    final calls = <String>[];
    core.ctx.github.http = org([orgRepo('clock')], calls);
    expect((await core.ctx.github.refreshOrg())['checked'], isTrue);
    expect((await core.ctx.github.refreshOrg())['skipped'], 'recent');
    now = now.add(const Duration(minutes: 31));
    core.ctx.github.http = restFixture({'orgs/maprisma/repos': (500, {'message': 'boom'})}, calls);
    expect((await core.ctx.github.refreshOrg())['checked'], isFalse);
    expect([for (final r in core.ctx.github.orgRepos()) r['name']], ['clock']);
    expect(core.ctx.github.orgFacts()['error'], contains('500'));
  });

  test('the org list: every page is read; a failing later page keeps the last full list', () async {
    final core = w.core();
    final pages = <String>[];
    var failPage2 = false;
    core.ctx.github.http = (uri) async {
      final page = int.parse(uri.queryParameters['page'] ?? '1');
      pages.add('$page');
      if (failPage2 && page == 2) return (status: 500, body: '{"message":"boom"}', headers: const <String, String>{});
      final names = page == 1 ? [for (var i = 0; i < 100; i++) 'app$i'] : (page == 2 ? ['last'] : <String>[]);
      return (status: 200, body: jsonEncode([for (final n in names) orgRepo(n)]), headers: const <String, String>{});
    };
    final r = await core.ctx.github.refreshOrg(force: true);
    expect(r['repos'], 101);
    expect(pages, ['1', '2']);
    expect(core.ctx.github.orgRepos().last['name'], 'last');

    failPage2 = true;
    pages.clear();
    expect((await core.ctx.github.refreshOrg(force: true))['checked'], isFalse);
    expect(core.ctx.github.orgRepos(), hasLength(101)); // the last full list stays
  });

  test('a new app\'s clone folder is never a catalog app\'s nor another new app\'s', () async {
    final core = w.core();
    core.ctx.github.http = org([orgRepo('maprisma-launcher'), orgRepo('clock'), orgRepo('maprisma-clock')], <String>[]);
    await core.call('github.refresh', {'force': true});
    final apps = ((await core.call('discovered.list'))['apps'] as List).cast<Map<String, dynamic>>();
    Map<String, dynamic> named(String n) => apps.firstWhere((a) => a['name'] == n);
    // the catalog's Launcher is maprisma/launcher, in the folder maprisma-launcher
    expect(named('maprisma-launcher')['cloneTo'], isNull);
    expect(named('maprisma-launcher')['cloneBlocked'], contains('a catalog app'));
    // clock and maprisma-clock would both go to maprisma-clock: only the first one may
    expect(named('clock')['cloneTo'], p.join(w.projects, 'maprisma-clock'));
    expect(named('maprisma-clock')['cloneTo'], isNull);
    await expectLater(core.call('discovered.clone', {'repo': 'maprisma/maprisma-launcher'}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'exists')));
    expect(Directory(p.join(w.projects, 'maprisma-launcher')).existsSync(), isFalse);
  });

  test('notAnApp excludes non-app org repos and prefixes', () async {
    for (final name in [
      'website',
      'maprisma-kit',
      'maprisma-kit-rs',
      'maprisma-addons',
      'maprisma-de-redirect',
      'maprisma-kwin-scripts',
      'libcosmic',
      'macos-theme',
      'omarchy-maprisma',
      'aur-maprisma-bin',
      'maprisma',
    ]) {
      expect(notAnApp(name), isTrue, reason: name);
    }
    expect(notAnApp('clock'), isFalse);
    expect(notAnApp('maprisma-notes'), isFalse);

    final core = w.core();
    core.ctx.github.http = org([
      orgRepo('website'),
      orgRepo('maprisma-kit'),
      orgRepo('maprisma-kit-rs'),
      orgRepo('maprisma-addons'),
      orgRepo('maprisma-de-redirect'),
      orgRepo('maprisma-kwin-scripts'),
      orgRepo('libcosmic'),
      orgRepo('macos-launcher'),
      orgRepo('aur-maprisma'),
      orgRepo('clock', description: 'Ready clock app'),
    ], <String>[]);
    await core.call('github.refresh', {'force': true});
    final apps = ((await core.call('discovered.list'))['apps'] as List).cast<Map<String, dynamic>>();
    expect([for (final a in apps) a['name']], ['clock']);
  });

  test('discovered org apps include release readiness info fetched by github.refresh', () async {
    final core = w.core();
    final calls = <String>[];
    core.ctx.github.http = restFixture({
      'orgs/maprisma/repos': (200, [
        orgRepo('clock', description: 'Ready clock'),
        orgRepo('draft-app', description: 'No release yet'),
        orgRepo('beta-app', description: 'Prerelease only'),
        orgRepo('website', description: 'Not an app'),
      ]),
      'repos/maprisma/clock/releases/latest': (200, {
        'tag_name': 'v0.3.0',
        'name': 'v0.3.0',
        'published_at': '2026-11-10T10:00:00Z',
        'html_url': 'https://github.com/maprisma/clock/releases/tag/v0.3.0',
        'prerelease': false,
        'assets': const [],
      }),
      'repos/maprisma/beta-app/releases/latest': (200, {
        'tag_name': 'v0.1.0-beta.1',
        'name': 'v0.1.0-beta.1',
        'published_at': '2026-11-10T10:00:00Z',
        'html_url': 'https://github.com/maprisma/beta-app/releases/tag/v0.1.0-beta.1',
        'prerelease': true,
        'assets': const [],
      }),
    }, calls);
    await core.call('github.refresh', {'force': true});
    expect(calls, contains('repos/maprisma/clock/releases/latest'));
    expect(calls, isNot(contains('repos/maprisma/website/releases/latest')));

    final apps = ((await core.call('discovered.list'))['apps'] as List).cast<Map<String, dynamic>>();
    Map<String, dynamic> named(String n) => apps.firstWhere((a) => a['name'] == n);

    final clockGh = named('clock')['github'] as Map;
    expect(clockGh['hasRelease'], isTrue);
    expect(clockGh['ready'], isTrue);
    expect((clockGh['release'] as Map)['tag'], 'v0.3.0');

    final draftGh = named('draft-app')['github'] as Map;
    expect(draftGh['hasRelease'], isFalse);
    expect(draftGh['ready'], isFalse);
    expect(draftGh['release'], isNull);

    final betaGh = named('beta-app')['github'] as Map;
    expect(betaGh['hasRelease'], isTrue);
    expect(betaGh['ready'], isFalse);
    expect((betaGh['release'] as Map)['tag'], 'v0.1.0-beta.1');
  });

  test('discovered release checks respect throttle, REST budget cap, and rate-limit/offline stop', () async {
    var now = DateTime.utc(2026, 11, 10, 12);
    final core = w.core(clock: () => now);
    final calls = <String>[];
    final many = [for (var i = 0; i < 8; i++) orgRepo('newapp$i')];
    core.ctx.github.http = restFixture({
      'orgs/maprisma/repos': (200, many),
      for (final s in core.ctx.github.slugs()) 'repos/$s': (200, {'html_url': 'https://github.com/$s', 'private': false, 'default_branch': 'main'}),
    }, calls);
    var r = await core.call('github.refresh', {'force': true});
    final disc = (r['discovered'] as List).cast<Map>();
    expect(disc, hasLength(8));
    // REST budget cap is 6 per refresh; the remaining 2 are skipped with 'budget'.
    expect(disc.where((e) => e['checked'] == true), hasLength(6));
    expect(disc.where((e) => e['skipped'] == 'budget'), hasLength(2));

    // A non-forced refresh within githubInterval skips the 6 recently checked repos without extra calls.
    calls.clear();
    now = now.add(const Duration(minutes: 5));
    r = await core.call('github.refresh');
    final disc2 = (r['discovered'] as List).cast<Map>();
    expect(disc2.where((e) => e['skipped'] == 'recent'), hasLength(6));
    expect(disc2.where((e) => e['checked'] == true), hasLength(2));

    // Rate limit during discovered loop stops immediately and reports the rest as skipped.
    now = now.add(const Duration(hours: 1));
    calls.clear();
    core.ctx.github.http = restFixture({
      'orgs/maprisma/repos': (200, [orgRepo('newapp0'), orgRepo('newapp1')]),
      for (final s in core.ctx.github.slugs()) 'repos/$s': (200, {'html_url': 'https://github.com/$s', 'private': false, 'default_branch': 'main'}),
      'repos/maprisma/newapp0/releases/latest': (403, {'message': 'API rate limit exceeded'}),
    }, calls, headers: {'x-ratelimit-remaining': '0', 'x-ratelimit-reset': '1794225600'});
    r = await core.call('github.refresh', {'force': true});
    final disc3 = (r['discovered'] as List).cast<Map>();
    expect(disc3[0]['error'], startsWith('rate limited'));
    expect(disc3[1]['skipped'], startsWith('rate limited'));
    expect(calls, isNot(contains('repos/maprisma/newapp1/releases/latest')));
  });

  test('displayNameForApp formats repo slugs with Maprisma prefix and preserved acronyms', () {
    expect(displayNameForApp('ai-monitor'), 'Maprisma AI Monitor');
    expect(displayNameForApp('price-watch'), 'Maprisma Price Watch');
    expect(displayNameForApp('maprisma-llm-monitor'), 'Maprisma LLM Monitor');
    expect(displayNameForApp('wlan-monitor'), 'Maprisma WLAN Monitor');
    expect(displayNameForApp('hue-lights'), 'Maprisma Hue Lights');
    expect(displayNameForApp('maprisma'), 'Maprisma');
    expect(displayNameForApp('MAPRISMA'), 'Maprisma');
    expect(displayNameForApp('maprisma-hdr_ui-mcp-cli'), 'Maprisma HDR UI MCP CLI');
    expect(displayNameForApp('tts_pdf-vpn_ssh-usb'), 'Maprisma TTS PDF VPN SSH USB');
    expect(displayNameForApp('  '), '');
  });

  test('discovers public maprisma-* repos under uBruckhaus, deduped against maprisma org and catalog, and attaches displayName', () async {
    final core = w.core();
    final calls = <String>[];
    core.ctx.github.http = restFixture({
      'orgs/maprisma/repos': (200, [
        orgRepo('clock', description: 'Org clock'),
      ]),
      'users/uBruckhaus/repos': (200, [
        userRepo('maprisma-budget', description: 'Personal budget'),
        userRepo('maprisma-ai-notes', description: 'AI notes'),
        userRepo('maprisma-clock', description: 'Duplicate of org clock'),
        userRepo('maprisma-price-watch', description: 'Duplicate of catalog app'),
        userRepo('maprisma-ai-monitor', description: 'Duplicate of catalog AI Monitor'),
        userRepo('maprisma-theme', description: 'Duplicate of catalog local app'),
        userRepo('maprisma-settings', description: 'Alias of maprisma-manager'),
        userRepo('maprisma-private-exp', private: true, description: 'Private repo'),
        userRepo('maprisma-old', archived: true, description: 'Archived repo'),
        userRepo('maprisma-kit', description: 'Non-app repo'),
        userRepo('maprisma-website', description: 'Prefixed non-app repo'),
        userRepo('maprisma-macos-theme', description: 'Prefixed macos repo'),
        userRepo('omarchy-ai-monitor', description: 'Omarchy plugin'),
        userRepo('random-project', description: 'Unrelated repo'),
      ]),
      'repos/ubruckhaus/maprisma-budget/releases/latest': (200, {
        'tag_name': 'v0.4.0',
        'name': 'v0.4.0',
        'published_at': '2026-11-12T10:00:00Z',
        'html_url': 'https://github.com/uBruckhaus/maprisma-budget/releases/tag/v0.4.0',
        'prerelease': false,
        'assets': const [],
      }),
    }, calls);

    final r = await core.call('github.refresh', {'force': true});
    expect(calls, contains('orgs/maprisma/repos'));
    expect(calls, contains('users/uBruckhaus/repos'));
    expect(calls, contains('repos/ubruckhaus/maprisma-budget/releases/latest'));
    expect(calls, isNot(contains('repos/ubruckhaus/maprisma-clock/releases/latest')));
    expect(calls, isNot(contains('repos/ubruckhaus/maprisma-price-watch/releases/latest')));
    expect(calls, isNot(contains('repos/ubruckhaus/maprisma-private-exp/releases/latest')));
    expect((r['user'] as Map)['checked'], isTrue);

    final d = await core.call('discovered.list');
    final apps = (d['apps'] as List).cast<Map<String, dynamic>>();
    expect([for (final a in apps) a['name']], ['clock', 'maprisma-ai-notes', 'maprisma-budget']);
    expect([for (final a in apps) a['displayName']], ['Maprisma Clock', 'Maprisma AI Notes', 'Maprisma Budget']);

    final budget = apps.firstWhere((a) => a['name'] == 'maprisma-budget');
    expect(budget['cloneTo'], p.join(w.projects, 'maprisma-budget'));
    expect(budget['github'], containsPair('repo', 'ubruckhaus/maprisma-budget'));
    expect(budget['github'], containsPair('linkedBy', 'user'));
    expect(budget['github'], containsPair('ready', true));
    expect(((budget['github'] as Map)['release'] as Map)['tag'], 'v0.4.0');

    final notes = apps.firstWhere((a) => a['name'] == 'maprisma-ai-notes');
    expect(notes['github'], containsPair('ready', false));
    expect((d['user'] as Map)['known'], isTrue);
  });

  test('force: true bypasses the 30-min throttle for org, uBruckhaus, and discovered releases', () async {
    var now = DateTime.utc(2026, 11, 15, 9);
    final core = w.core(clock: () => now);
    final calls = <String>[];
    var released = false;

    core.ctx.github.http = (uri) async {
      final path = uri.path.substring(1);
      calls.add(path);
      if (path == 'orgs/maprisma/repos') {
        return (status: 200, body: jsonEncode([orgRepo('clock')]), headers: const <String, String>{});
      }
      if (path == 'users/uBruckhaus/repos') {
        return (status: 200, body: jsonEncode([if (released) userRepo('maprisma-rss', description: 'RSS reader')]), headers: const <String, String>{});
      }
      if (path == 'repos/maprisma/clock/releases/latest' && released) {
        return (
          status: 200,
          body: jsonEncode({'tag_name': 'v1.0.0', 'name': 'v1.0.0', 'published_at': '2026-11-15T09:05:00Z', 'html_url': 'https://github.com/maprisma/clock/releases/tag/v1.0.0', 'prerelease': false, 'assets': const []}),
          headers: const <String, String>{},
        );
      }
      if (path == 'repos/ubruckhaus/maprisma-rss/releases/latest' && released) {
        return (
          status: 200,
          body: jsonEncode({'tag_name': 'v0.1.0', 'name': 'v0.1.0', 'published_at': '2026-11-15T09:05:00Z', 'html_url': 'https://github.com/uBruckhaus/maprisma-rss/releases/tag/v0.1.0', 'prerelease': false, 'assets': const []}),
          headers: const <String, String>{},
        );
      }
      return (status: 404, body: '{"message":"Not Found"}', headers: const <String, String>{});
    };

    await core.call('github.refresh', {'force': true});
    var apps = ((await core.call('discovered.list'))['apps'] as List).cast<Map<String, dynamic>>();
    expect(apps, hasLength(1));
    expect((apps.single['github'] as Map)['ready'], isFalse);

    // 2 minutes later: a non-forced refresh skips org, user, and recently checked discovered releases.
    now = now.add(const Duration(minutes: 2));
    released = true;
    calls.clear();
    final skipped = await core.call('github.refresh');
    expect((skipped['org'] as Map)['skipped'], 'recent');
    expect((skipped['user'] as Map)['skipped'], 'recent');
    expect(calls, isNot(contains('orgs/maprisma/repos')));
    expect(calls, isNot(contains('users/uBruckhaus/repos')));
    expect(calls, isNot(contains('repos/maprisma/clock/releases/latest')));

    // With force: true, org, uBruckhaus, and discovered releases are all re-checked immediately.
    calls.clear();
    final forced = await core.call('github.refresh', {'force': true});
    expect((forced['org'] as Map)['checked'], isTrue);
    expect((forced['user'] as Map)['checked'], isTrue);
    expect(calls, contains('orgs/maprisma/repos'));
    expect(calls, contains('users/uBruckhaus/repos'));
    expect(calls, contains('repos/maprisma/clock/releases/latest'));
    expect(calls, contains('repos/ubruckhaus/maprisma-rss/releases/latest'));

    apps = ((await core.call('discovered.list'))['apps'] as List).cast<Map<String, dynamic>>();
    expect([for (final a in apps) a['displayName']], ['Maprisma Clock', 'Maprisma Rss']);
    expect((apps[0]['github'] as Map)['ready'], isTrue);
    expect((apps[1]['github'] as Map)['ready'], isTrue);
  });

  test('refreshUserRepos: throttled, keeps previous list on error/404, reads all pages', () async {
    var now = DateTime.utc(2026, 11, 16, 10);
    final core = w.core(clock: () => now);
    final pages = <String>[];
    var failPage2 = false;
    core.ctx.github.http = (uri) async {
      final page = int.parse(uri.queryParameters['page'] ?? '1');
      pages.add('$page');
      if (failPage2 && page == 2) return (status: 500, body: '{"message":"boom"}', headers: const <String, String>{});
      final batch = page == 1
          ? [for (var i = 0; i < 100; i++) userRepo(i == 0 ? 'maprisma-first' : 'other-$i')]
          : (page == 2 ? [userRepo('maprisma-second')] : <Map<String, dynamic>>[]);
      return (status: 200, body: jsonEncode(batch), headers: const <String, String>{});
    };

    final r1 = await core.ctx.github.refreshUserRepos();
    expect(r1['checked'], isTrue);
    expect(r1['repos'], 2);
    expect(pages, ['1', '2']);
    expect([for (final r in core.ctx.github.userRepos()) r['name']], ['maprisma-first', 'maprisma-second']);

    // Within 30 min: skipped.
    expect((await core.ctx.github.refreshUserRepos())['skipped'], 'recent');

    // Failing page 2 keeps the full previous list.
    failPage2 = true;
    pages.clear();
    expect((await core.ctx.github.refreshUserRepos(force: true))['checked'], isFalse);
    expect([for (final r in core.ctx.github.userRepos()) r['name']], ['maprisma-first', 'maprisma-second']);

    // 404 after interval also keeps previous list and records error.
    now = now.add(const Duration(minutes: 31));
    core.ctx.github.http = restFixture(const {}, <String>[]);
    expect((await core.ctx.github.refreshUserRepos())['checked'], isFalse);
    expect([for (final r in core.ctx.github.userRepos()) r['name']], ['maprisma-first', 'maprisma-second']);
    expect(core.ctx.github.userFacts()['error'], contains('uBruckhaus'));
  });

  test('a uBruckhaus discovered repo can be cloned into the projects folder', () async {
    final bare = p.join(w.dir, 'github', 'maprisma-budget.git');
    final src = p.join(w.dir, 'src-budget');
    Directory(src).createSync(recursive: true);
    w.git(src, ['init', '-q', '-b', 'main']);
    File(p.join(src, 'README.md')).writeAsStringSync('budget\n');
    w.git(src, ['add', '.']);
    w.git(src, ['commit', '-q', '-m', 'init']);
    w.git(w.dir, ['clone', '-q', '--bare', src, bare]);

    final core = w.core();
    core.ctx.cloneUrlFor = (slug) => slug == 'ubruckhaus/maprisma-budget' ? bare : '/nowhere/$slug.git';
    core.ctx.github.http = restFixture({
      'orgs/maprisma/repos': (200, const []),
      'users/uBruckhaus/repos': (200, [userRepo('maprisma-budget', description: 'Budget')]),
    }, <String>[]);
    await core.call('github.refresh', {'force': true});

    final r = await core.call('discovered.clone', {'repo': 'ubruckhaus/maprisma-budget'});
    final to = p.join(w.projects, 'maprisma-budget');
    expect(r['folder'], to);
    expect(File(p.join(to, 'README.md')).readAsStringSync(), 'budget\n');
  });
}
