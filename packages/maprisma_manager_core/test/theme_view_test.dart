import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fakes.dart';
import 'support.dart';

void main() {
  late World w;
  setUp(() => w = World.create());
  tearDown(() => w.dispose());

  List<String> log() {
    final f = File(p.join(w.home, 'theme.log'));
    return f.existsSync() ? f.readAsLinesSync() : const [];
  }

  test('theme.list: Theme core\'s list without hidden themes; previews only when there; colours checked', () async {
    fakeThemeCore(w);
    final r = await w.core().call('theme.list');
    expect(r['current'], 'nord');
    final themes = (r['themes'] as List).cast<Map>();
    expect(themes.map((t) => t['slug']), ['nord', 'latte', 'autumn']);
    expect(themes[0], {
      'slug': 'nord',
      'name': 'Nord',
      'current': true,
      'favorite': true,
      'preview': p.join(w.home, 'themes/nord/preview.png'),
      'wallpapers': [p.join(w.home, 'themes/nord/backgrounds/b.png'), p.join(w.home, 'themes/nord/backgrounds/a.png')],
      'pinned_wallpaper': p.join(w.home, 'themes/nord/backgrounds/b.png'),
      'mode': 'dark',
      'colors': {'background': '#2e3440', 'foreground': '#d8dee9', 'accent': '#88c0d0'},
    });
    expect(themes[1]['mode'], 'light');
    expect(themes[1]['wallpapers'], [p.join(w.home, 'themes/nord/backgrounds/a.png')]);
    expect(themes[2]['load_wallpapers'], isTrue);
    expect(themes[2]['preview'], isNull, reason: 'the file is not there');
    expect((themes[2]['colors'] as Map).containsKey('green'), isFalse, reason: 'not a colour');
  });

  test('theme.wallpapers loads only usable pictures and puts the current one first', () async {
    fakeThemeCore(w);
    final core = w.core();
    final result = await core.call('theme.wallpapers', {'slug': 'autumn'});
    final dir = p.join(w.home, 'themes/nord/backgrounds');
    expect(result['wallpapers'], ['$dir/b.png', '$dir/a.png']);
    expect(result['pinned_wallpaper'], '$dir/b.png');
    await expectLater(core.call('theme.wallpapers', {'slug': '../bad'}), throwsA(isA<RouteError>()));
  });

  test('theme.apply runs Theme core\'s apply; its refusals and bad slugs come back as errors', () async {
    fakeThemeCore(w);
    final core = w.core();
    final r = await core.call('theme.apply', {'slug': 'latte'});
    expect(r['applied'], 'latte');
    expect(log(), ['apply latte']);
    expect(((await core.call('theme.list'))['current']), 'latte');
    await expectLater(core.call('theme.apply', {'slug': 'broken'}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'not_found')));
    for (final bad in ['-x', '../etc', '', 'a b']) {
      await expectLater(core.call('theme.apply', {'slug': bad}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')), reason: bad);
    }
    await expectLater(core.call('theme.apply', {'slug': 3}), throwsA(isA<RouteError>()));
    expect(log(), ['apply latte', 'apply broken']);
  });

  test('theme.apply with wallpaper and theme.set_wallpaper pass the wallpaper path and reject bad paths', () async {
    fakeThemeCore(w);
    final core = w.core();
    final wallA = p.join(w.home, 'themes/nord/backgrounds/a.png');
    final r = await core.call('theme.apply', {'slug': 'nord', 'wallpaper': wallA});
    expect(r['applied'], 'nord');
    expect(r['wallpaper_set'], isTrue);
    final setR = await core.call('theme.set_wallpaper', {'slug': 'nord', 'path': wallA});
    expect(setR['set'], isTrue);
    expect(log(), ['apply nord $wallA', 'bg set nord $wallA']);
    for (final bad in ['relative.png', '', '/a\nb.png', '/a\x00b.png', 42]) {
      await expectLater(
        core.call('theme.apply', {'slug': 'nord', 'wallpaper': bad}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')),
        reason: '$bad',
      );
      await expectLater(
        core.call('theme.set_wallpaper', {'slug': 'nord', 'path': bad}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')),
        reason: '$bad',
      );
    }
    await expectLater(
      core.call('theme.set_wallpaper', {'slug': 'nord'}),
      throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')),
    );
  });

  test('without Theme: use the embedded library; an older Theme core without list: too_old', () async {
    expect((await w.core().call('theme.list'))['themes'], isEmpty);
    fakeThemeCore(w, old: true);
    await expectLater(w.core().call('theme.list'), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'too_old')));
  });

  test('embedded library shares favorites and hidden pictures, without exposing other routes', () async {
    final folder = p.join(w.home, '.config/maprisma-theme/themes/summer/backgrounds');
    w.writeFile(p.join(folder, 'sky.png'), 'fixture');
    w.writeFile(p.join(folder, 'sea.png'), 'fixture');
    final core = w.core();
    await core.call('theme.themes.favorite', {'slug': 'summer', 'favorite': true});
    expect((await core.call('theme.list'))['themes'].single['favorite'], true);
    await core.call('theme.wallpapers.hide', {'slug': 'summer', 'name': 'sky.png', 'hidden': true});
    final list = await core.call('theme.wallpapers.list', {'slug': 'summer'});
    expect((list['wallpapers'] as List).singleWhere((w) => w['name'] == 'sky.png')['hidden'], true);
    await expectLater(core.call('theme.themes.delete', {'slug': 'summer'}), throwsA(isA<RouteError>()));
    expect(Directory(folder).existsSync(), true);
  });

  test('the wallpaper library follows a Theme installation added during this session', () async {
    final core = w.core();
    const args = {'slug': 'rain'};
    await expectLater(core.call('theme.wallpapers.list', args), throwsA(isA<RouteError>()));
    final bundle = p.join(w.home, 'other-bundle');
    final cli = p.join(bundle, 'bin/maprisma-theme-core');
    w.writeFile(cli, '#!/bin/sh\nexit 1\n', mode: '755');
    w.writeFile(p.join(bundle, 'share/maprisma-theme/themes/rain/backgrounds/drop.png'), 'fixture');
    final link = Link(p.join(w.fakeBin, 'maprisma-theme-core'))..createSync(cli);
    final list = await core.call('theme.wallpapers.list', args);
    expect(list['wallpapers'].single['name'], 'drop.png');
    link.deleteSync();
    await expectLater(core.call('theme.wallpapers.list', args), throwsA(isA<RouteError>()));
  });

  test('per-theme effects and slideshow share Theme settings without exposing arbitrary preferences', () async {
    w.writeFile(p.join(w.home,'.config/maprisma-theme/themes/summer/backgrounds/sky.png'), 'fixture');
    final core = w.core(extra: {'MAPRISMA_THEME_DESKTOP': 'generic'});
    expect((await core.call('theme.slideshow'))['minutes'], 0);
    await core.call('theme.slideshow', {'minutes': 15});
    expect((await core.call('theme.slideshow'))['minutes'], 15);
    await expectLater(core.call('theme.slideshow', {'minutes': 2}), throwsA(isA<RouteError>()));
    await expectLater(core.call('theme.settings.set', {'key': 'language', 'value': 'de'}), throwsA(isA<RouteError>()));
    await core.call('theme.looks.set', {'slug': 'summer', 'look': {'text_color': '#ffaaaa'}});
    expect((await core.call('theme.looks.get', {'slug': 'summer'}))['look']['text_color'], '#ffaaaa');
  });

  test('MAPRISMA_THEME_CORE names another Theme core build', () async {
    fakeThemeCore(w);
    final other = p.join(w.dir, 'other-core');
    w.writeFile(other, '#!/bin/sh\necho \'{"current":"x","themes":[]}\'\n', mode: '755');
    final r = await w.core(extra: {'MAPRISMA_THEME_CORE': other}).call('theme.list');
    expect(r['current'], 'x');
    expect(r['themes'], isEmpty);
    // not absolute: ignored
    expect((await w.core(extra: {'MAPRISMA_THEME_CORE': 'other-core'}).call('theme.list'))['current'], 'nord');
  });

  test('theme.list: the preview settings from Theme core, else read from Theme\'s settings.json, else defaults', () async {
    fakeThemeCore(w);
    const defaults = {'preview_flip_3d': true, 'preview_flip_delay': 2.0, 'preview_big_auto_rotate': true};
    expect((await w.core().call('theme.list'))['settings'], defaults);
    final file = p.join(w.home, '.config/maprisma-theme/settings.json');
    w.writeFile(file, '{"preview_flip_3d":false,"preview_flip_delay":1.5,"preview_big_auto_rotate":false,"language":"de"}');
    expect((await w.core().call('theme.list'))['settings'], {'preview_flip_3d': false, 'preview_flip_delay': 1.5, 'preview_big_auto_rotate': false});
    w.writeFile(file, '{"preview_flip_3d":"no","preview_flip_delay":7}');
    expect((await w.core().call('theme.list'))['settings'], defaults, reason: 'values Theme would refuse');
    w.writeFile(file, 'not json');
    expect((await w.core().call('theme.list'))['settings'], defaults);
    // a newer Theme core says them itself; the file is not asked then
    final other = p.join(w.dir, 'other-core');
    w.writeFile(other, '#!/bin/sh\necho \'{"current":"x","themes":[],"settings":{"preview_flip_3d":true,"preview_flip_delay":0,"preview_big_auto_rotate":false}}\'\n', mode: '755');
    expect((await w.core(extra: {'MAPRISMA_THEME_CORE': other}).call('theme.list'))['settings'],
        {'preview_flip_3d': true, 'preview_flip_delay': 0.0, 'preview_big_auto_rotate': false});
    expect(File(file).readAsStringSync(), 'not json', reason: 'never written');
  });
}
