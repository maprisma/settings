import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/omarchy_gallery_dialog.dart';
import 'package:maprisma_manager/omarchy_theme_catalog.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_settings.dart';
import 'package:maprisma_manager/windows_theme_library.dart';
import 'package:maprisma_manager/windows_theme_platform.dart';
import 'package:path/path.dart' as p;

class FakeWindowsThemePlatform extends WindowsThemePlatform {
  final List<Map<String, dynamic>> applyCalls = [];
  final List<Map<String, dynamic>> frameCalls = [];
  int restoreCalls = 0;
  bool hasBackup = false;
  bool highContrast = false;
  WindowsThemeRestoreOutcome? nextRestoreOutcome;

  @override
  Future<WindowsThemeCapabilities> capabilities() async =>
      WindowsThemeCapabilities(
        build: 22631,
        supportsWindowColors: true,
        highContrast: highContrast,
        hasBackup: hasBackup,
        appsLight: false,
      );

  @override
  Future<List<String>> installedFonts() async => const [
        'Cascadia Mono',
        'Consolas',
        'Segoe UI',
      ];

  @override
  Future<void> setWindowFrame({
    required bool dark,
    String? captionHex,
    String? textHex,
    String? borderHex,
  }) async {
    frameCalls.add({
      'dark': dark,
      'caption': captionHex,
      'text': textHex,
      'border': borderHex,
    });
  }

  @override
  Future<WindowsThemeApplyOutcome> apply({
    String? wallpaperPath,
    String? mode,
    String? accentHex,
    bool? borderAccent,
    bool? taskbarAccent,
    int? textScale,
    String? fontFamily,
    int? fontSizePt,
  }) async {
    applyCalls.add({
      'wallpaper': wallpaperPath,
      'mode': mode,
      'accent': accentHex,
      'border_accent': borderAccent,
      'taskbar_accent': taskbarAccent,
      'text_scale': textScale,
      'font_family': fontFamily,
      'font_size_pt': fontSizePt,
    });
    hasBackup = true;
    return WindowsThemeApplyOutcome(
      applied: [
        if (wallpaperPath != null) 'wallpaper',
        if (mode != null) 'mode',
        if (accentHex != null) 'accent',
      ],
      hasBackup: true,
    );
  }

  @override
  Future<WindowsThemeRestoreOutcome> restoreBaseline() async {
    restoreCalls++;
    final override = nextRestoreOutcome;
    if (override != null) return override;
    hasBackup = false;
    return const WindowsThemeRestoreOutcome(
      restored: ['wallpaper', 'mode', 'accent'],
      hasBackup: false,
    );
  }
}

void main() {
  test('parseColorsToml and resolveOmarchyColors support light.mode and ANSI fallback', () {
    final parsed = parseColorsToml('''
# Comment
color0 = "#fdf6e3"
color7 = "#657b83"
color4 = "#268bd2"
''');
    final resolved = resolveOmarchyColors(parsed, lightModeFile: true);
    expect(resolved['background'], '#fdf6e3');
    expect(resolved['foreground'], '#657b83');
    expect(resolved['accent'], '#268bd2');
    expect(resolved['mode'], 'light');
  });

  test('WindowsThemeLibrary migrates legacy appearance.txt and isolates wallpaper-only apply', () async {
    final dir = Directory.systemTemp.createTempSync('win-theme-lib-');
    addTearDown(() => dir.deleteSync(recursive: true));

    final legacy = File(p.join(dir.path, 'appearance.txt'))
      ..writeAsStringSync('zen');
    final fakePlatform = FakeWindowsThemePlatform();
    final writtenSkins = <String>[];

    final themeDir = Directory(p.join(dir.path, 'Themes', 'omarchy-nord'))
      ..createSync(recursive: true);
    File(p.join(themeDir.path, 'colors.toml')).writeAsStringSync(
      'mode = "dark"\naccent = "#88c0d0"\nbackground = "#2e3440"\nforeground = "#eceff4"\n',
    );
    File(p.join(themeDir.path, '.omarchy-theme.json')).writeAsStringSync(
      jsonEncode({
        'slug': 'nord',
        'name': 'Nord',
        'commit': '1111111111111111111111111111111111111111',
        'mode': 'dark',
      }),
    );
    final bgDir = Directory(p.join(themeDir.path, 'backgrounds'))..createSync();
    final wp1 = File(p.join(bgDir.path, 'a.png'))..writeAsBytesSync([1, 2, 3]);
    final wp2 = File(p.join(bgDir.path, 'b.jpg'))..writeAsBytesSync([4, 5, 6]);

    final library = WindowsThemeLibrary(
      themesRoot: Directory(p.join(dir.path, 'Themes')),
      legacyAppearanceFile: legacy,
      platform: fakePlatform,
      prepareWallpaper: (src, cache) async => src,
      writeGlobalSkinFn: (skin) async => writtenSkins.add(skin),
      refreshGlobalSkinsFn: () {},
    );

    final initial = library.loadState();
    expect(initial.selectedId, 'builtin:zen');

    final applyRes = await library.applyTheme('omarchy:nord');
    expect(applyRes.state.selectedId, 'omarchy:nord');
    expect(applyRes.state.pinnedWallpaper, wp1.path);
    expect(fakePlatform.applyCalls.single['mode'], 'dark');
    expect(fakePlatform.applyCalls.single['accent'], '#88c0d0');
    expect(fakePlatform.applyCalls.single['wallpaper'], wp1.path);
    expect(writtenSkins, ['native']);

    // Wallpaper-only sends no mode, accent, font, or global skin write.
    await library.applyWallpaperOnly('omarchy:nord', wp2.path);
    expect(fakePlatform.applyCalls.length, 2);
    expect(fakePlatform.applyCalls.last['wallpaper'], wp2.path);
    expect(fakePlatform.applyCalls.last['mode'], isNull);
    expect(fakePlatform.applyCalls.last['accent'], isNull);
    expect(fakePlatform.applyCalls.last['font_family'], isNull);
    expect(writtenSkins.length, 1);
    expect(library.loadState().pinnedWallpaper, wp2.path);
  });

  testWidgets('WindowsSettings Theme page supports Omarchy catalog, customization, and restore', (tester) async {
    final dir = Directory.systemTemp.createTempSync('win-theme-ui-');
    addTearDown(() => dir.deleteSync(recursive: true));

    final store = ManagedApps(Directory(p.join(dir.path, 'Apps')));
    final fakePlatform = FakeWindowsThemePlatform();
    final writtenSkins = <String>[];

    final requests = <Uri>[];
    final catalogJson = utf8.encode(
      jsonEncode({
        'schema_version': 1,
        'themes': [
          {
            'slug': 'night-sky',
            'name': 'Night Sky',
            'repo': 'https://github.com/example/night-sky',
            'commit': '3333333333333333333333333333333333333333',
            'mode': 'dark',
          },
          {
            'slug': 'nord-frost',
            'name': 'Nord Frost',
            'repo': 'https://github.com/omacom/nord-frost-theme',
            'commit': '2222222222222222222222222222222222222222',
            'mode': 'light',
            'stars': 10,
            'colors': {
              'background': '#eceff4',
              'foreground': '#2e3440',
              'accent': '#5e81ac',
            },
          },
        ],
      }),
    );

    final catalog = OmarchyThemeCatalog(
      Directory(p.join(dir.path, 'Themes')),
      fetcher: (uri, {required allowedHosts, maxBytes = 0, allowGitHubCodeloadRedirect = false, onProgress}) async {
        requests.add(uri);
        return catalogJson;
      },
    );

    final library = WindowsThemeLibrary(
      themesRoot: Directory(p.join(dir.path, 'Themes')),
      legacyAppearanceFile: File(p.join(store.root.path, 'appearance.txt')),
      platform: fakePlatform,
      catalog: catalog,
      prepareWallpaper: (src, cache) async => src,
      writeGlobalSkinFn: (skin) async => writtenSkins.add(skin),
      refreshGlobalSkinsFn: () {},
    );

    await tester.pumpWidget(
      WindowsSettings(
        page: 'theme',
        createManager: () => store,
        themeLibrary: library,
        themePlatform: fakePlatform,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('omarchy-gallery-open')), findsOneWidget);
    expect(find.byKey(const ValueKey('windows-theme-scope')), findsOneWidget);
    expect(find.byKey(const ValueKey('windows-theme-fonts')), findsOneWidget);

    final skins = find.text('Built-in skins');
    final downloads = find.text('Downloaded themes');
    expect(tester.getTopLeft(find.byKey(const ValueKey('theme-set-default'))).dy,
        lessThan(tester.getTopLeft(skins).dy));
    await tester.ensureVisible(skins);
    await tester.tap(skins);
    await tester.pumpAndSettle();
    expect(downloads, findsOneWidget);
    expect(find.byKey(const ValueKey('theme-builtin:zen')), findsNothing);
    await tester.ensureVisible(skins);
    await tester.tap(skins);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('theme-builtin:zen')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('theme-search')));

    expect(requests, isEmpty);
    expect(library.findById('omarchy:night-sky'), isNull);

    // Apply Zen skin and verify global skin + platform apply + restore button appears.
    await tester.enterText(find.byKey(const ValueKey('theme-search')), 'zen');
    await tester.pumpAndSettle();
    final applyBtn = find.byKey(const ValueKey('theme-apply'));
    await tester.ensureVisible(applyBtn);
    await tester.tap(applyBtn);
    await tester.pumpAndSettle();

    expect(writtenSkins, contains('zen'));
    expect(fakePlatform.applyCalls, isNotEmpty);

    final restoreBtn = find.byKey(const ValueKey('win-restore-baseline'));
    expect(restoreBtn, findsOneWidget);
    await tester.ensureVisible(restoreBtn);
    await tester.tap(restoreBtn);
    await tester.pumpAndSettle();
    expect(fakePlatform.restoreCalls, 1);

    final installed = Directory(p.join(dir.path, 'Themes', 'omarchy-nord-frost'))
      ..createSync(recursive: true);
    File(p.join(installed.path, '.omarchy-theme.json')).writeAsStringSync(
      jsonEncode({
        'slug': 'nord-frost',
        'name': 'Nord Frost',
        'commit': '2222222222222222222222222222222222222222',
        'mode': 'light',
      }),
    );
    File(p.join(installed.path, 'colors.toml')).writeAsStringSync(
      'mode = "light"\naccent = "#5e81ac"\n',
    );
    library.invalidateCache();
    final galleryBtn = find.byKey(const ValueKey('omarchy-gallery-open'));
    await tester.ensureVisible(galleryBtn);
    await tester.tap(galleryBtn);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('omarchy-title-nord-frost')),
      findsOneWidget,
    );

    expect(requests, [Uri.parse(omarchyCatalogJsonUrl)]);
    final search = find.byKey(const ValueKey('omarchy-catalog-search'));
    await tester.enterText(search, 'Night Sky');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('omarchy-install-night-sky')), findsOneWidget);
    expect(find.byKey(const ValueKey('omarchy-title-nord-frost')), findsNothing);
    await tester.tap(find.descendant(
      of: find.byType(OmarchyGalleryDialog),
      matching: find.text('Light'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('No matching themes.'), findsOneWidget);
    await tester.enterText(search, '');
    await tester.pumpAndSettle();
    expect(library.findById('omarchy:night-sky'), isNull);
    expect(requests, [Uri.parse(omarchyCatalogJsonUrl)]);

    final useTheme = find.byKey(const ValueKey('omarchy-use-nord-frost'));
    await tester.ensureVisible(useTheme);
    await tester.tap(useTheme);
    await tester.pumpAndSettle();
    expect(library.loadState().selectedId, 'omarchy:nord-frost');
    expect(fakePlatform.applyCalls.last['accent'], '#5e81ac');

    await tester.ensureVisible(galleryBtn);
    await tester.tap(galleryBtn);
    await tester.pumpAndSettle();
    installed.deleteSync(recursive: true);
    final callsBefore = fakePlatform.applyCalls.length;
    await tester.ensureVisible(useTheme);
    await tester.tap(useTheme);
    await tester.pumpAndSettle();
    expect(find.text('This theme is no longer available in your library.'), findsOneWidget);
    expect(fakePlatform.applyCalls.length, callsBefore);

    final source = Directory(p.join(dir.path, 'My palette'))..createSync();
    File(p.join(source.path, 'colors.toml')).writeAsStringSync('accent = "#112233"');
    final imported = (await tester.runAsync(() => library.importLocalFolder(source)))!;
    final reset = find.byKey(const ValueKey('theme-set-default'));
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(library.findById(imported.id), isNotNull);
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Set to Windows default'));
    await tester.pumpAndSettle();
    expect(library.findById(imported.id), isNotNull);
    expect(library.loadState().selectedId, 'builtin:system');
    expect(library.findById('builtin:dark'), isNotNull);
    expect(source.existsSync(), isTrue);
  });

  test('resetToDefault aborts on platform errors and preserves unmanaged folders', () async {
    final dir = Directory.systemTemp.createTempSync('win-theme-reset-guard-');
    addTearDown(() => dir.deleteSync(recursive: true));

    final fakePlatform = FakeWindowsThemePlatform();
    final themesDir = Directory(p.join(dir.path, 'Themes'))..createSync();
    final unmanagedDir = Directory(p.join(themesDir.path, 'my-custom-notes'))
      ..createSync();
    File(p.join(unmanagedDir.path, 'colors.toml'))
        .writeAsStringSync('accent = "#224466"');

    final source = Directory(p.join(dir.path, 'ImportSource'))..createSync();
    File(p.join(source.path, 'colors.toml'))
        .writeAsStringSync('accent = "#112233"');

    final library = WindowsThemeLibrary(
      themesRoot: themesDir,
      platform: fakePlatform,
      writeGlobalSkinFn: (_) async {},
      refreshGlobalSkinsFn: () {},
    );
    final imported = await library.importLocalFolder(source);
    library.saveState(
      library.loadState().copyWith(selectedId: imported.id, favorites: {imported.id}),
    );

    fakePlatform.nextRestoreOutcome =
        const WindowsThemeRestoreOutcome(fromPlatformError: true);
    await expectLater(library.resetToDefault(), throwsStateError);
    expect(library.findById(imported.id), isNotNull);
    expect(library.loadState().selectedId, imported.id);

    fakePlatform.nextRestoreOutcome = null;
    await library.resetToDefault();
    expect(library.findById(imported.id), isNotNull);
    expect(unmanagedDir.existsSync(), isTrue);
    expect(library.loadState().favorites, contains(imported.id));
    expect(library.loadState().selectedId, 'builtin:system');
  });
}
