// The Appearance page's fonts, text size, rendering, CJK forms, cursor and shell text colour
// (appearance.*) against fake tools in a temporary HOME: never the real gsettings, omarchy,
// hyprctl, fc-list or configs.
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fakes.dart';
import 'support.dart';

typedef S = AppearanceFontsService;

void main() {
  late World w;
  setUp(() => w = World.create());
  tearDown(() => w.dispose());

  List<String> log(String n) {
    final f = File(p.join(w.home, n));
    return f.existsSync() ? f.readAsLinesSync() : const [];
  }

  String read(String rel) => File(p.join(w.home, rel)).readAsStringSync();
  Future<Object?> refusal(Future<Object?> f) async {
    try {
      await f;
    } on RouteError catch (e) {
      return e.code;
    }
    return null;
  }

  group('parsers and writers', () {
    test('Pango and Qt font names, GVariant strings', () {
      expect(S.splitPango('Noto Sans 11'), ('Noto Sans', 11.0));
      expect(S.splitPango('Hack, 10.5'), ('Hack', 10.5));
      expect(S.splitPango('Cantarell'), ('Cantarell', null));
      expect(S.pango('Inter', 12.0), 'Inter 12');
      expect(S.pango('Inter', 10.5), 'Inter 10.5');
      expect(S.gvString("it's \\ x"), r"'it\'s \\ x'");
      expect(S.gvParse("'it\\'s'\n"), "it's");
      expect(S.gvParse('uint32 24'), '24');
      expect(S.splitQfont('Noto Sans,10,-1,5,400,0'), ('Noto Sans', 10.0));
      expect(S.qfontWith('Noto Sans,10,-1,5', family: 'Inter', size: 11, fallback: 'x,9'), 'Inter,11,-1,5');
      expect(S.qfontWith(null, family: 'Inter', fallback: 'Hack,10,-1'), 'Inter,10,-1');
    });

    test('terminal sizes: only the size key changes, the rest stays', () {
      const alacritty = 'general.import = [ "x" ]\n\n[font]\nnormal = { family = "JetBrainsMono Nerd Font" }\nsize = 9\n\n[window]\npadding.x = 14\n';
      expect(S.alacrittySize(alacritty), 9);
      expect(S.alacrittyWithSize(alacritty, 12), alacritty.replaceFirst('size = 9', 'size = 12'));
      expect(S.alacrittyWithSize('[window]\nsize = 3\n', 11), '[window]\nsize = 3\n\n[font]\nsize = 11\n', reason: 'a size in another table is not the font\'s');
      expect(S.alacrittyWithSize('[font]\nnormal = {}\n', 10.5), '[font]\nsize = 10.5\nnormal = {}\n');
      expect(S.alacrittyWithSize(alacritty, null), isNot(contains('size = 9')));

      const kitty = 'include x.conf\n# font_size 12\nfont_size 12.0\nfont_family Hack\n';
      expect(S.terminalSize('kitty', kitty), 12);
      expect(S.terminalWithSize('kitty', kitty, 14), 'include x.conf\n# font_size 12\nfont_size 14.0\nfont_family Hack\n');
      expect(S.terminalWithSize('kitty', 'include x.conf\n', 10), 'include x.conf\n\nfont_size 10.0\n');

      const ghostty = 'config-file = ?"x"\nfont-family = "Hack"\nfont-size = 9\nwindow-padding-x = 14\n';
      expect(S.terminalSize('ghostty', ghostty), 9);
      expect(S.terminalWithSize('ghostty', ghostty, 13), ghostty.replaceFirst('font-size = 9', 'font-size = 13'));

      const foot = 'include=~/x/foot.ini\nfont=JetBrainsMono Nerd Font:size=9,Noto Color Emoji:size=8\n[colors]\nalpha=1\n';
      expect(S.footSize(foot), 9);
      expect(S.footWithSize(foot, 12), 'include=~/x/foot.ini\nfont=JetBrainsMono Nerd Font:size=12,Noto Color Emoji:size=8\n[colors]\nalpha=1\n');
      expect(S.footWithSize('[colors]\nalpha=1\n', 11), 'font=monospace:size=11\n[colors]\nalpha=1\n');
      expect(S.footWithSize(foot, null), contains('font=JetBrainsMono Nerd Font,Noto Color Emoji:size=8'));
    });

    test('the rendering file carries its values and its marker', () {
      final t = S.renderingConf('subpixel', 'full', 'bgr');
      expect(t, contains('<const>hintfull</const>'));
      expect(t, contains('<const>bgr</const>'));
      expect(t, contains('lcdfilter'));
      expect(S.parseRenderingConf(t), {'antialias': 'subpixel', 'hinting': 'full', 'rgba': 'bgr'});
      final none = S.renderingConf('none', 'none', 'rgb');
      expect(none, contains('<edit name="antialias" mode="assign"><bool>false</bool></edit>'));
      expect(none, contains('<edit name="rgba" mode="assign"><const>none</const></edit>'));
      expect(S.parseRenderingConf('<fontconfig/>'), isNull, reason: 'not ours');
    });

    test('shell.toml: set and take out our marked lines only, other sections and keys stay', () {
      const user = '[font]\nbase-size = 16\n\n[bar]\nheight = 30\n';
      var t = S.tomlSet(user, 'bar', 'text', 'text = "#ff0000" ${S.shellMarker}');
      t = S.tomlSet(t, 'menu', 'text', 'text = "#ff0000" ${S.shellMarker}');
      expect(t, '[font]\nbase-size = 16\n\n[bar]\nheight = 30\ntext = "#ff0000" # maprisma-settings\n\n[menu]\ntext = "#ff0000" # maprisma-settings\n');
      expect(S.shellTextColor(t), '#ff0000');
      expect(S.omarchyBaseSize(t), 16);
      t = S.tomlSet(t, 'bar', 'text', null, onlyMarked: true);
      t = S.tomlSet(t, 'menu', 'text', null, onlyMarked: true);
      expect(t, isNot(contains('#ff0000')));
      expect(t, startsWith('[font]\nbase-size = 16\n\n[bar]\nheight = 30\n'));
      expect(S.tomlSet('[bar]\ntext = "#111111"\n', 'bar', 'text', null, onlyMarked: true), '[bar]\ntext = "#111111"\n', reason: 'the user\'s own');
    });
  });

  group('GNOME (gsettings)', () {
    late CoreService core;
    setUp(() {
      fakeAppearance(w);
      core = w.core(desktop: 'GNOME');
    });

    test('appearance.get: fonts, scale, rendering and cursor from gsettings; Omarchy rows absent', () async {
      final r = await core.call('appearance.get');
      final fonts = r['fonts'] as Map;
      expect(fonts['interface'], {'family': 'Cantarell', 'size': 11.0});
      expect(fonts['document'], {'family': 'Cantarell', 'size': 11.0});
      expect(fonts['monospace'], {'family': 'Source Code Pro', 'size': 10.0});
      expect(fonts['families'], contains('Inter'));
      expect(fonts['families'], isNot(contains('Inter Display')), reason: 'first name of each line');
      expect(fonts['monoFamilies'], ['Hack', 'JetBrainsMono Nerd Font', 'Source Code Pro']);
      expect(fonts['nerdFonts'], isEmpty);
      expect((r['text'] as Map)['scale'], 1.0);
      expect((r['text'] as Map)['omarchySize'], isNull);
      expect(r['rendering'], containsPair('antialias', 'grayscale'));
      expect((r['rendering'] as Map)['managed'], isFalse);
      expect(r['cjk'], isNull);
      expect(r['shellText'], isNull);
      expect((r['cursor'] as Map)['theme'], 'Adwaita');
      expect((r['cursor'] as Map)['themes'], ['Adwaita', 'Bibata-Modern-Ice']);
    });

    test('a family must be installed; sizes are clamped; previous comes back for Undo', () async {
      expect(await refusal(core.call('appearance.set', {'key': 'interface.family', 'value': 'Comic Sans'})), 'bad_params');
      expect(await refusal(core.call('appearance.set', {'key': 'monospace.family', 'value': 'Inter'})), 'bad_params', reason: 'not monospaced');
      expect(await refusal(core.call('appearance.set', {'key': 'nonsense', 'value': 1})), 'bad_params');
      var r = await core.call('appearance.set', {'key': 'interface.family', 'value': 'Inter'});
      expect(r['previous'], 'Cantarell');
      expect(log('gsettings.log').last, "set font-name 'Inter 11'");
      r = await core.call('appearance.set', {'key': 'interface.size', 'value': 500});
      expect(r['previous'], 11.0);
      expect(log('gsettings.log').last, "set font-name 'Inter 72'");
      await core.call('appearance.set', {'key': 'document.size', 'value': 10.26});
      expect(log('gsettings.log').last, "set document-font-name 'Cantarell 10.5'");
      await core.call('appearance.set', {'key': 'text.scale', 'value': 9});
      expect(log('gsettings.log').last, 'set text-scaling-factor 3.0');
      expect(await refusal(core.call('appearance.set', {'key': 'text.scale', 'value': 'big'})), 'bad_params');
      expect(await refusal(core.call('appearance.set', {'key': 'cjk', 'value': 'jp'})), 'unavailable');
    });

    test('an existing gtk-font-name line follows the interface font; a missing one is not added', () async {
      w.writeFile(p.join(w.home, '.config/gtk-3.0/settings.ini'), '[Settings]\ngtk-font-name=Cantarell 11\ngtk-theme-name=Adwaita\n');
      w.writeFile(p.join(w.home, '.config/gtk-4.0/settings.ini'), '[Settings]\ngtk-theme-name=Adwaita\n');
      await core.call('appearance.set', {'key': 'interface.family', 'value': 'Noto Sans'});
      expect(read('.config/gtk-3.0/settings.ini'), '[Settings]\ngtk-font-name=Noto Sans 11\ngtk-theme-name=Adwaita\n');
      expect(read('.config/gtk-4.0/settings.ini'), '[Settings]\ngtk-theme-name=Adwaita\n');
    });

    test('rendering: gsettings plus one marked fontconfig file; Reset takes both back; a foreign file is left alone', () async {
      await core.call('appearance.set', {'key': 'rendering.antialias', 'value': 'subpixel'});
      await core.call('appearance.set', {'key': 'rendering.rgba', 'value': 'bgr'});
      final file = p.join(w.home, '.config/fontconfig/conf.d/80-maprisma-settings-rendering.conf');
      expect(S.parseRenderingConf(File(file).readAsStringSync()), {'antialias': 'subpixel', 'hinting': 'slight', 'rgba': 'bgr'});
      expect(log('gsettings.log'), containsAll(["set font-antialiasing 'rgba'", "set font-rgba-order 'bgr'"]));
      final r = await core.call('appearance.get');
      expect(r['rendering'], allOf(containsPair('antialias', 'subpixel'), containsPair('managed', true)));
      expect(await refusal(core.call('appearance.set', {'key': 'rendering.hinting', 'value': 'extreme'})), 'bad_params');
      await core.call('appearance.reset', {'group': 'rendering'});
      expect(File(file).existsSync(), isFalse);
      expect(log('gsettings.log'), containsAll(['reset font-antialiasing', 'reset font-hinting', 'reset font-rgba-order']));
      // someone else's file in our place: never replaced or removed
      w.writeFile(file, '<fontconfig><!-- mine --></fontconfig>\n');
      expect(await refusal(core.call('appearance.set', {'key': 'rendering.hinting', 'value': 'full'})), 'refused');
      expect(await refusal(core.call('appearance.reset', {'group': 'rendering'})), 'refused');
      expect(File(file).readAsStringSync(), contains('mine'));
      expect(((await core.call('appearance.get'))['rendering'] as Map)['blocked'], isTrue);
    });

    test('cursor: an installed theme only, size clamped, gsettings; Reset', () async {
      expect(await refusal(core.call('appearance.set', {'key': 'cursor.theme', 'value': 'hicolor'})), 'bad_params', reason: 'no cursors/');
      expect(await refusal(core.call('appearance.set', {'key': 'cursor.theme', 'value': '../../etc'})), 'bad_params');
      final r = await core.call('appearance.set', {'key': 'cursor.theme', 'value': 'Bibata-Modern-Ice'});
      expect(r['previous'], 'Adwaita');
      await core.call('appearance.set', {'key': 'cursor.size', 'value': 1000});
      expect(log('gsettings.log'), containsAll(["set cursor-theme 'Bibata-Modern-Ice'", 'set cursor-size 128']));
      await core.call('appearance.reset', {'group': 'cursor'});
      expect(log('gsettings.log'), containsAll(['reset cursor-theme', 'reset cursor-size']));
    });

    test('Reset fonts and text size: gsettings back to its defaults, installed terminals to their default size', () async {
      w.fake('kitty', 'exit 0');
      w.writeFile(p.join(w.home, '.config/kitty/kitty.conf'), 'font_family Hack\nfont_size 15.0\n');
      final r = await core.call('appearance.get');
      expect(((r['text'] as Map)['terminals'] as List).single, containsPair('size', 15.0));
      await core.call('appearance.set', {'key': 'terminal.kitty', 'value': 13});
      expect(read('.config/kitty/kitty.conf'), 'font_family Hack\nfont_size 13.0\n');
      expect(await refusal(core.call('appearance.set', {'key': 'terminal.alacritty', 'value': 13})), 'unavailable', reason: 'not installed');
      await core.call('appearance.reset', {'group': 'fonts'});
      expect(log('gsettings.log'), containsAll(['reset font-name', 'reset document-font-name', 'reset monospace-font-name']));
      await core.call('appearance.reset', {'group': 'text'});
      expect(log('gsettings.log'), contains('reset text-scaling-factor'));
      expect(read('.config/kitty/kitty.conf'), 'font_family Hack\n', reason: 'no Omarchy default: Kitty\'s own');
    });
  });

  group('Omarchy (Hyprland)', () {
    late CoreService core;
    setUp(() {
      fakeAppearance(w, omarchy: true);
      w.fake('alacritty', 'exit 0');
      w.fake('kitty', 'exit 0');
      w.fake('pkill', r'echo "$*" >> "$HOME/pkill.log"');
      w.fake('setsid', r'exec "$@"');
      w.writeFile(p.join(w.home, '.config/hypr/hyprland.lua'), 'require("default.hypr.omarchy")\nrequire("hypr.looknfeel")\n');
      core = w.core(desktop: 'Hyprland');
    });

    test('appearance.get: Omarchy\'s monospace font, Nerd Fonts, text size, CJK and shell text', () async {
      w.writeFile(p.join(w.home, '.config/omarchy/shell.toml'), '[font]\nbase-size = 16\n');
      final r = await core.call('appearance.get');
      final fonts = r['fonts'] as Map;
      expect(r['omarchy'], isTrue);
      expect(fonts['monospace'], {'family': 'JetBrainsMono Nerd Font', 'size': null});
      expect(fonts['monoSize'], isFalse);
      expect(fonts['monoFamilies'], ['Hack', 'JetBrainsMono Nerd Font', 'Source Code Pro']);
      final nerd = {for (final n in (fonts['nerdFonts'] as List).cast<Map>()) n['id']: n['installed']};
      expect(nerd.keys, ['cascadia', 'meslo', 'fira', 'victor', 'bitstream', 'iosevka']);
      expect(nerd['cascadia'], isTrue);
      expect(nerd['fira'], isFalse);
      expect((r['text'] as Map)['omarchySize'], 16);
      expect(r['cjk'], 'default');
      expect(r['shellText'], containsPair('color', null));
      expect((r['cursor'] as Map)['saved'], isFalse);
    });

    test('monospace font through omarchy font set; text size through omarchy display text size', () async {
      var r = await core.call('appearance.set', {'key': 'monospace.family', 'value': 'Hack'});
      expect(r['previous'], 'JetBrainsMono Nerd Font');
      expect(log('omarchy.log'), contains('font set Hack'));
      expect(await refusal(core.call('appearance.set', {'key': 'monospace.size', 'value': 12})), 'unavailable');
      r = await core.call('appearance.set', {'key': 'text.omarchy', 'value': 40});
      expect(log('omarchy.log'), contains('display text size 20'), reason: 'clamped to 9–20');
      expect(r['previous'], 12);
      await core.call('appearance.reset', {'group': 'text'});
      expect(log('omarchy.log'), contains('display text size reset'));
      await core.call('appearance.reset', {'group': 'fonts'});
      expect(log('omarchy.log').last, 'font set JetBrainsMono Nerd Font');
    });

    test('CJK forms and a Nerd Font install in a visible terminal (fixed argv)', () async {
      expect(await refusal(core.call('appearance.set', {'key': 'cjk', 'value': 'xx'})), 'bad_params');
      final r = await core.call('appearance.set', {'key': 'cjk', 'value': 'jp'});
      expect(r['previous'], 'default');
      expect(log('omarchy.log'), contains('font cjk jp'));
      await core.call('appearance.reset', {'group': 'cjk'});
      expect(log('omarchy.log'), contains('font cjk default'));
      expect(await refusal(core.call('appearance.install_font', {'id': 'evil; rm -rf'})), 'bad_params');
      await core.call('appearance.install_font', {'id': 'fira'});
      for (var i = 0; i < 50 && !log('omarchy.log').any((l) => l.startsWith('install font')); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      expect(log('omarchy.log'), contains('install font Fira Code ttf-firacode-nerd FiraCode Nerd Font'));
    });

    test('terminal sizes: only the size key, symlinks followed to their file, Kitty told to reload', () async {
      final dot = p.join(w.dir, 'dotfiles/alacritty.toml');
      w.writeFile(dot, '[font]\nnormal = { family = "Hack" }\nsize = 9\n\n[window]\nopacity = 0.9\n');
      Link(p.join(w.home, '.config/alacritty/alacritty.toml')).createSync(dot, recursive: true);
      w.writeFile(p.join(w.home, '.config/kitty/kitty.conf'), 'include theme.conf\n# font_size 12\n');
      final terms = (((await core.call('appearance.get'))['text'] as Map)['terminals'] as List).cast<Map>();
      expect([for (final t in terms) (t['id'], t['size'])], [('alacritty', 9.0), ('kitty', null)]);
      await core.call('appearance.set', {'key': 'terminal.alacritty', 'value': 12});
      expect(File(dot).readAsStringSync(), '[font]\nnormal = { family = "Hack" }\nsize = 12\n\n[window]\nopacity = 0.9\n');
      expect(FileSystemEntity.isLinkSync(p.join(w.home, '.config/alacritty/alacritty.toml')), isTrue, reason: 'the link stays');
      await core.call('appearance.set', {'key': 'terminal.kitty', 'value': 11.5});
      expect(read('.config/kitty/kitty.conf'), 'include theme.conf\n# font_size 12\n\nfont_size 11.5\n');
      expect(log('pkill.log'), ['-USR1 -x kitty']);
    });

    test('cursor: live with hyprctl setcursor, kept as hl.env in hypr-manager.lua loaded from hyprland.lua; Reset', () async {
      await core.call('appearance.set', {'key': 'cursor.theme', 'value': 'Bibata-Modern-Ice'});
      await core.call('appearance.set', {'key': 'cursor.size', 'value': 32});
      final lua = read('.config/hypr/hypr-manager.lua');
      expect(lua, contains('hl.env("XCURSOR_THEME", "Bibata-Modern-Ice")'));
      expect(lua, contains('hl.env("XCURSOR_SIZE", "32")'));
      expect(lua, contains('hl.env("HYPRCURSOR_THEME", "Bibata-Modern-Ice")'), reason: 'it has a manifest.hl');
      expect(lua, contains('hl.env("HYPRCURSOR_SIZE", "32")'));
      final main = read('.config/hypr/hyprland.lua');
      expect(main, startsWith('require("default.hypr.omarchy")\nrequire("hypr.looknfeel")\n'));
      expect(main, contains('pcall(dofile, "${p.join(w.home, '.config/hypr/hypr-manager.lua')}")'));
      expect(File(p.join(w.home, '.config/hypr/hypr-user.lua')).existsSync(), isFalse, reason: 'Omarchy loads no hypr-user.lua');
      expect(log('hyprctl.log'), containsAll(['setcursor Bibata-Modern-Ice 24', 'setcursor Bibata-Modern-Ice 32']));
      expect(log('gsettings.log'), containsAll(["set cursor-theme 'Bibata-Modern-Ice'", 'set cursor-size 32']));
      final got = (await core.call('appearance.get'))['cursor'] as Map;
      expect((got['theme'], got['size'], got['saved']), ('Bibata-Modern-Ice', 32, true));
      // a second change does not add the hook again
      await core.call('appearance.set', {'key': 'cursor.size', 'value': 48});
      expect('hypr-manager.lua"'.allMatches(read('.config/hypr/hyprland.lua')).length, 1);
      await core.call('appearance.reset', {'group': 'cursor'});
      expect(read('.config/hypr/hypr-manager.lua'), isNot(contains('XCURSOR')));
      expect(log('hyprctl.log').last, 'setcursor Adwaita 24');
    });

    test('shell text colour: marked lines in ~/.config/omarchy/shell.toml, the base size kept; Reset takes only ours out', () async {
      w.writeFile(p.join(w.home, '.config/omarchy/shell.toml'), '[font]\nbase-size = 16\n');
      expect(await refusal(core.call('appearance.set', {'key': 'shell.text', 'value': 'red'})), 'bad_params');
      await core.call('appearance.set', {'key': 'shell.text', 'value': '#FFAA00'});
      final t = read('.config/omarchy/shell.toml');
      expect(t, startsWith('[font]\nbase-size = 16\n'));
      for (final s in S.shellTextSections) {
        expect(t, contains('[$s]\ntext = "#ffaa00" # maprisma-settings'));
      }
      expect((await core.call('appearance.get'))['shellText'], containsPair('color', '#ffaa00'));
      await core.call('appearance.reset', {'group': 'shellText'});
      expect(read('.config/omarchy/shell.toml'), allOf(startsWith('[font]\nbase-size = 16\n'), isNot(contains('#ffaa00'))));
    });
  });

  test('Hyprland without Omarchy (Maprisma Shell): the hook still goes to hypr-user.lua; foot follows the monospace font', () async {
    fakeAppearance(w);
    fakeHypr(w);
    w.fake('hyprctl', r'case "$1" in setcursor) echo "setcursor $2 $3" >> "$HOME/hyprctl.log" ;; reload) echo ok ;; *) exit 1 ;; esac');
    w.writeFile(p.join(w.home, '.config/foot/foot.ini'), 'font=Hack:size=11,Noto Color Emoji\n[colors]\n');
    final core = w.core(desktop: 'Hyprland');
    await core.call('appearance.set', {'key': 'monospace.family', 'value': 'Source Code Pro'});
    expect(log('gsettings.log').last, "set monospace-font-name 'Source Code Pro 10'");
    expect(read('.config/foot/foot.ini'), 'font=Source Code Pro:size=11,Noto Color Emoji\n[colors]\n');
    await core.call('appearance.set', {'key': 'cursor.theme', 'value': 'Adwaita'});
    expect(read('.config/hypr/hypr-user.lua'), endsWith('${HyprConfig.requireLine}\n'));
    expect(read('.config/hypr/hypr-manager.lua'), isNot(contains('HYPRCURSOR_THEME')), reason: 'no hyprcursor shapes');
  });

  group('KDE Plasma', () {
    late CoreService core;
    setUp(() {
      fakeAppearance(w, kde: true);
      w.writeFile(p.join(w.home, '.config/kdeglobals'),
          '[General]\nfont=Noto Sans,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1\nmenuFont=Noto Sans,10,-1,5\ntoolBarFont=Ubuntu,9,-1,5\nfixed=Hack,10,-1,5\nXftAntialias=true\nXftHintStyle=hintfull\nXftSubPixel=rgb\n');
      w.writeFile(p.join(w.home, '.config/kcminputrc'), '[Mouse]\ncursorTheme=Adwaita\ncursorSize=32\n');
      core = w.core(desktop: 'KDE');
    });

    test('get: kdeglobals fonts and Xft rendering, kcminputrc cursor; no document font, no text scaling', () async {
      final r = await core.call('appearance.get');
      final fonts = r['fonts'] as Map;
      expect(fonts['interface'], {'family': 'Noto Sans', 'size': 10.0});
      expect(fonts['monospace'], {'family': 'Hack', 'size': 10.0});
      expect(fonts['document'], isNull);
      expect((r['text'] as Map)['scale'], isNull);
      expect(r['rendering'], allOf(containsPair('antialias', 'subpixel'), containsPair('hinting', 'full'), containsPair('desktop', 'kde')));
      expect((r['cursor'] as Map)['theme'], 'Adwaita');
      expect((r['cursor'] as Map)['size'], 32);
    });

    test('set: kwriteconfig6 with the family (followers of the same family too), rendering keys, cursor', () async {
      await core.call('appearance.set', {'key': 'interface.family', 'value': 'Inter'});
      expect(log('kwrite.log'), [
        '--file kdeglobals --group General --key font -- Inter,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1',
        '--file kdeglobals --group General --key menuFont -- Inter,10,-1,5',
      ]);
      await core.call('appearance.set', {'key': 'monospace.size', 'value': 12});
      expect(log('kwrite.log').last, '--file kdeglobals --group General --key fixed -- Hack,12,-1,5');
      expect(await refusal(core.call('appearance.set', {'key': 'document.family', 'value': 'Inter'})), 'unavailable');
      await core.call('appearance.set', {'key': 'rendering.antialias', 'value': 'grayscale'});
      expect(log('kwrite.log'), containsAll(['--file kdeglobals --group General --key XftAntialias -- true', '--file kdeglobals --group General --key XftSubPixel -- none']));
      await core.call('appearance.set', {'key': 'cursor.theme', 'value': 'Bibata-Modern-Ice'});
      expect(log('kwrite.log').last, '--file kcminputrc --group Mouse --key cursorTheme -- Bibata-Modern-Ice');
      expect(log('plasma.log'), ['Bibata-Modern-Ice']);
      await core.call('appearance.reset', {'group': 'fonts'});
      expect(log('kwrite.log'), containsAll(['--file kdeglobals --group General --key font --delete', '--file kdeglobals --group General --key fixed --delete']));
      expect(log('gsettings.log'), isEmpty, reason: 'KDE keeps its own settings');
    });
  });

  test('COSMIC: CosmicTk families as Maprisma Theme writes them; no sizes, no cursor', () async {
    fakeAppearance(w);
    w.writeFile(p.join(w.root, 'usr/share/cosmic/com.system76.CosmicTk/v1/interface_font'), '(\n    family: "Open Sans",\n    weight: Normal,\n)');
    final core = w.core(desktop: 'COSMIC');
    var r = await core.call('appearance.get');
    expect((r['fonts'] as Map)['interface'], {'family': 'Open Sans', 'size': null});
    expect((r['fonts'] as Map)['sizes'], isFalse);
    expect(r['cursor'], isNull);
    final set = await core.call('appearance.set', {'key': 'interface.family', 'value': 'Inter'});
    expect(set['previous'], 'Open Sans');
    expect(read('.config/cosmic/com.system76.CosmicTk/v1/interface_font'), contains('family: "Inter"'));
    expect(await refusal(core.call('appearance.set', {'key': 'interface.size', 'value': 12})), 'unavailable');
    r = await core.call('appearance.get');
    expect((r['fonts'] as Map)['interface'], {'family': 'Inter', 'size': null});
    await core.call('appearance.reset', {'group': 'fonts'});
    expect(File(p.join(w.home, '.config/cosmic/com.system76.CosmicTk/v1/interface_font')).existsSync(), isFalse);
  });
}
