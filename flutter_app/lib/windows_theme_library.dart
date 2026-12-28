import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr;
import 'package:path/path.dart' as p;

import 'omarchy_theme_catalog.dart';
import 'skin.dart';
import 'windows_theme_platform.dart';

final _hexColorRe = RegExp(r'^#[0-9A-Fa-f]{6}$');
final _tomlKeyRe = RegExp(r'^[A-Za-z0-9_-]+$');
final _tomlValRe = RegExp(r'^[A-Za-z0-9#(),._+/% -]*$');
final _wallpaperExts = {'.png', '.jpg', '.jpeg', '.bmp', '.webp'};

bool isHexColor(String? value) => value != null && _hexColorRe.hasMatch(value);

String displayNameForSlug(String slug) => slug
    .replaceAllMapped(
      RegExp(r'(^|[-_])([a-z])'),
      (m) => '${m[1]}${m[2]!.toUpperCase()}',
    )
    .replaceAll(RegExp(r'[-_]'), ' ')
    .trim();

Map<String, String> parseColorsToml(String text) {
  final out = <String, String>{};
  var currentTable = '';
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[')) {
      final close = line.indexOf(']');
      if (close > 0) {
        currentTable = line.substring(1, close).trim();
      }
      continue;
    }
    if (currentTable.isNotEmpty) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).replaceAll(RegExp('["\' ]'), '');
    var value = line.substring(eq + 1).trim();
    final q = value.indexOf(RegExp('["\']'));
    if (q >= 0) {
      final rest = value.substring(q + 1);
      final end = rest.indexOf(RegExp('["\']'));
      value = end >= 0 ? rest.substring(0, end) : rest;
    } else {
      final hash = value.indexOf(' #');
      if (hash >= 0) value = value.substring(0, hash).trim();
    }
    if (!_tomlKeyRe.hasMatch(key) || !_tomlValRe.hasMatch(value)) continue;
    out[key] = value;
  }
  return out;
}

(int, int, int) _rgbOf(String hex) {
  final v = int.parse(hex.substring(1), radix: 16);
  return ((v >> 16) & 255, (v >> 8) & 255, v & 255);
}

String _hexOf(int r, int g, int b) =>
    '#${[r, g, b].map((c) => c.clamp(0, 255).toRadixString(16).padLeft(2, '0')).join()}';

String _mixColor(String start, String end, double amount) {
  final a = amount.clamp(0.0, 1.0);
  final (r1, g1, b1) = _rgbOf(start);
  final (r2, g2, b2) = _rgbOf(end);
  int m(int x, int y) => (x * (1 - a) + y * a + 0.5).floor();
  return _hexOf(m(r1, r2), m(g1, g2), m(b1, b2));
}

bool _isLightHex(String hex) =>
    Color(0xFF000000 | int.parse(hex.substring(1), radix: 16))
        .computeLuminance() >=
    0.5;

Map<String, String> resolveOmarchyColors(
  Map<String, String> raw, {
  bool lightModeFile = false,
}) {
  final c = Map<String, String>.of(raw);
  bool has(String k) => (c[k] ?? '').isNotEmpty;
  void orElse(String key, List<String> candidates) {
    if (has(key)) return;
    for (final k in candidates) {
      if (has(k)) {
        c[key] = c[k]!;
        return;
      }
    }
  }

  const ansi = {
    'background': 'color0',
    'red': 'color1',
    'green': 'color2',
    'yellow': 'color3',
    'blue': 'color4',
    'magenta': 'color5',
    'cyan': 'color6',
    'foreground': 'color7',
  };
  ansi.forEach((key, fallback) => orElse(key, [fallback]));
  orElse('accent', ['blue', 'cyan', 'magenta', 'green']);
  orElse('bright_foreground', ['color15', 'foreground']);
  orElse('dark_foreground', ['color8', 'foreground']);
  orElse('muted', ['color8', 'dark_foreground']);
  orElse('selection', ['selection_background', 'color8', 'color0', 'background']);
  orElse('orange', ['yellow']);

  for (final k in ['red', 'yellow', 'green', 'cyan', 'blue', 'magenta']) {
    if (!has('bright_$k') && isHexColor(c[k])) {
      c['bright_$k'] = _mixColor(c[k]!, '#ffffff', 0.2);
    }
  }

  if (!has('mode')) {
    if (has('theme_type')) c['mode'] = c['theme_type']!;
  }
  if (!has('mode')) {
    if (lightModeFile) {
      c['mode'] = 'light';
    } else if (isHexColor(c['background'])) {
      c['mode'] = _isLightHex(c['background']!) ? 'light' : 'dark';
    } else {
      c['mode'] = 'dark';
    }
  }
  return c;
}

enum WindowsThemeSource { builtin, omarchy, local }

class WindowsThemeRecord {
  const WindowsThemeRecord({
    required this.id,
    required this.name,
    required this.source,
    required this.mode,
    required this.colors,
    this.skinId,
    this.omarchySlug,
    this.commit,
    this.repo,
    this.author = '',
    this.description = '',
    this.license,
    this.directory,
    this.previewPath,
    this.wallpapers = const [],
    this.revision,
  });

  final String id;
  final String name;
  final WindowsThemeSource source;
  final String mode; // 'dark' | 'light' | 'system'
  final Map<String, String> colors;
  final String? skinId;
  final String? omarchySlug;
  final String? commit;
  final String? repo;
  final String author;
  final String description;
  final String? license;
  final Directory? directory;
  final String? previewPath;
  final List<String> wallpapers;
  final String? revision;

  bool get removable =>
      source != WindowsThemeSource.builtin && directory != null;

  String get effectiveMode {
    if (mode == 'light' || mode == 'dark') return mode;
    final bg = colors['background'];
    if (isHexColor(bg)) {
      return _isLightHex(bg!) ? 'light' : 'dark';
    }
    return 'dark';
  }

  String? get accentHex => isHexColor(colors['accent'])
      ? colors['accent']
      : isHexColor(colors['blue'])
      ? colors['blue']
      : null;

  Map<String, dynamic> toGalleryMap({
    required bool current,
    required bool favorite,
    String? pinnedWallpaper,
    String effectiveSystemMode = 'dark',
  }) {
    final resolvedMode = mode == 'system' ? effectiveSystemMode : effectiveMode;
    final orderedWallpapers =
        current && pinnedWallpaper != null && wallpapers.contains(pinnedWallpaper)
        ? [
            pinnedWallpaper,
            for (final w in wallpapers)
              if (w != pinnedWallpaper) w,
          ]
        : wallpapers;
    return {
      'slug': id,
      'name': name,
      'current': current,
      'favorite': favorite,
      'preview': previewPath,
      'wallpapers': orderedWallpapers,
      'pinned_wallpaper': current ? pinnedWallpaper : null,
      'mode': resolvedMode,
      'colors': colors,
      'source': source.name,
      if (author.isNotEmpty) 'author': author,
      if (description.isNotEmpty) 'description': description,
      if (repo != null) 'repo': repo,
      if (commit != null) 'commit': commit,
      if (omarchySlug != null) 'omarchy_slug': omarchySlug,
      if (revision != null) 'revision': revision,
      'removable': removable,
    };
  }
}

class WindowsThemeState {
  const WindowsThemeState({
    this.selectedId = 'builtin:system',
    this.pinnedWallpaper,
    this.pinnedWallpaperDigest,
    this.favorites = const {},
    this.applyWallpaper = true,
    this.applyWindowsMode = true,
    this.applyWindowsBorder = true,
    this.applyWindowsTaskbar = false,
    this.applyMaprismaApps = true,
    this.applyTextScale = false,
    this.textScale = 100,
    this.applySystemFont = false,
    this.systemFontFamily = '',
    this.systemFontSizePt = 9,
    this.appUiFont = '',
    this.appMonoFont = '',
    this.appFontScale = 1.0,
    this.previewFlip3d = true,
    this.previewBigAutoRotate = true,
  });

  final String selectedId;
  final String? pinnedWallpaper;
  final String? pinnedWallpaperDigest;
  final Set<String> favorites;
  final bool applyWallpaper;
  final bool applyWindowsMode;
  final bool applyWindowsBorder;
  final bool applyWindowsTaskbar;
  final bool applyMaprismaApps;
  final bool applyTextScale;
  final int textScale;
  final bool applySystemFont;
  final String systemFontFamily;
  final int systemFontSizePt;
  final String appUiFont;
  final String appMonoFont;
  final double appFontScale;
  final bool previewFlip3d;
  final bool previewBigAutoRotate;

  WindowsThemeState copyWith({
    String? selectedId,
    Object? pinnedWallpaper = _sentinel,
    Object? pinnedWallpaperDigest = _sentinel,
    Set<String>? favorites,
    bool? applyWallpaper,
    bool? applyWindowsMode,
    bool? applyWindowsBorder,
    bool? applyWindowsTaskbar,
    bool? applyMaprismaApps,
    bool? applyTextScale,
    int? textScale,
    bool? applySystemFont,
    String? systemFontFamily,
    int? systemFontSizePt,
    String? appUiFont,
    String? appMonoFont,
    double? appFontScale,
    bool? previewFlip3d,
    bool? previewBigAutoRotate,
  }) => WindowsThemeState(
    selectedId: selectedId ?? this.selectedId,
    pinnedWallpaper: pinnedWallpaper == _sentinel
        ? this.pinnedWallpaper
        : pinnedWallpaper as String?,
    pinnedWallpaperDigest: pinnedWallpaperDigest == _sentinel
        ? (pinnedWallpaper == _sentinel ? this.pinnedWallpaperDigest : null)
        : pinnedWallpaperDigest as String?,
    favorites: favorites ?? this.favorites,
    applyWallpaper: applyWallpaper ?? this.applyWallpaper,
    applyWindowsMode: applyWindowsMode ?? this.applyWindowsMode,
    applyWindowsBorder: applyWindowsBorder ?? this.applyWindowsBorder,
    applyWindowsTaskbar: applyWindowsTaskbar ?? this.applyWindowsTaskbar,
    applyMaprismaApps: applyMaprismaApps ?? this.applyMaprismaApps,
    applyTextScale: applyTextScale ?? this.applyTextScale,
    textScale: textScale ?? this.textScale,
    applySystemFont: applySystemFont ?? this.applySystemFont,
    systemFontFamily: systemFontFamily ?? this.systemFontFamily,
    systemFontSizePt: systemFontSizePt ?? this.systemFontSizePt,
    appUiFont: appUiFont ?? this.appUiFont,
    appMonoFont: appMonoFont ?? this.appMonoFont,
    appFontScale: appFontScale ?? this.appFontScale,
    previewFlip3d: previewFlip3d ?? this.previewFlip3d,
    previewBigAutoRotate: previewBigAutoRotate ?? this.previewBigAutoRotate,
  );

  Map<String, dynamic> toJson() => {
    'selected_id': selectedId,
    'pinned_wallpaper': pinnedWallpaper,
    if (pinnedWallpaperDigest != null)
      'pinned_wallpaper_digest': pinnedWallpaperDigest,
    'favorites': favorites.toList()..sort(),
    'apply_wallpaper': applyWallpaper,
    'apply_windows_mode': applyWindowsMode,
    'apply_windows_border': applyWindowsBorder,
    'apply_windows_taskbar': applyWindowsTaskbar,
    'apply_maprisma_apps': applyMaprismaApps,
    'apply_text_scale': applyTextScale,
    'text_scale': textScale,
    'apply_system_font': applySystemFont,
    'system_font_family': systemFontFamily,
    'system_font_size_pt': systemFontSizePt,
    'app_ui_font': appUiFont,
    'app_mono_font': appMonoFont,
    'app_font_scale': appFontScale,
    'preview_flip_3d': previewFlip3d,
    'preview_big_auto_rotate': previewBigAutoRotate,
  };

  factory WindowsThemeState.fromJson(Map raw) => WindowsThemeState(
    selectedId: raw['selected_id'] is String
        ? raw['selected_id'] as String
        : 'builtin:system',
    pinnedWallpaper: raw['pinned_wallpaper'] is String
        ? raw['pinned_wallpaper'] as String
        : null,
    pinnedWallpaperDigest: raw['pinned_wallpaper_digest'] is String
        ? raw['pinned_wallpaper_digest'] as String
        : null,
    favorites: {
      for (final f in (raw['favorites'] as List?) ?? const [])
        if (f is String) f,
    },
    applyWallpaper: raw['apply_wallpaper'] != false,
    applyWindowsMode: raw['apply_windows_mode'] != false,
    applyWindowsBorder: raw['apply_windows_border'] != false,
    applyWindowsTaskbar: raw['apply_windows_taskbar'] == true,
    applyMaprismaApps: raw['apply_maprisma_apps'] != false,
    applyTextScale: raw['apply_text_scale'] == true,
    textScale: ((raw['text_scale'] as num?)?.round() ?? 100).clamp(100, 200),
    applySystemFont: raw['apply_system_font'] == true,
    systemFontFamily: raw['system_font_family'] is String
        ? raw['system_font_family'] as String
        : '',
    systemFontSizePt: ((raw['system_font_size_pt'] as num?)?.round() ?? 9)
        .clamp(8, 18),
    appUiFont: raw['app_ui_font'] is String ? raw['app_ui_font'] as String : '',
    appMonoFont: raw['app_mono_font'] is String
        ? raw['app_mono_font'] as String
        : '',
    appFontScale: ((raw['app_font_scale'] as num?)?.toDouble() ?? 1.0)
        .clamp(0.85, 1.4),
    previewFlip3d: raw['preview_flip_3d'] != false,
    previewBigAutoRotate: raw['preview_big_auto_rotate'] != false,
  );
}

const Object _sentinel = Object();

Future<String?> computeFileSha256(String path) async {
  try {
    final file = File(path);
    if (!file.existsSync()) return null;
    const maxWallpaperBytes = 32 * 1024 * 1024;
    if (file.lengthSync() > maxWallpaperBytes) return null;
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return sha256.convert(file.readAsBytesSync()).toString();
    }
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  } on Object {
    return null;
  }
}

Future<String> _sha256HexAsync(List<int> bytes) async {
  if (Platform.environment.containsKey('FLUTTER_TEST') ||
      bytes.length < 2 * 1024 * 1024) {
    return sha256.convert(bytes).toString();
  }
  return Isolate.run(() => sha256.convert(bytes).toString());
}

Future<({String path, String sourceDigest})> defaultPrepareWallpaperWithDigest(
  String sourcePath,
  Directory cacheDir,
) async {
  final file = File(sourcePath);
  if (!file.existsSync()) {
    throw FileSystemException('Wallpaper file missing', sourcePath);
  }
  const maxWallpaperBytes = 32 * 1024 * 1024;
  if (file.lengthSync() > maxWallpaperBytes) {
    throw const FormatException('Wallpaper exceeds 32 MB limit');
  }
  final ext = p.extension(sourcePath).toLowerCase();
  final bytes = await file.readAsBytes();
  final fullDigest = await _sha256HexAsync(bytes);
  final digest = fullDigest.substring(0, 24);
  cacheDir.createSync(recursive: true);

  String resultPath;
  if (ext == '.png' || ext == '.jpg' || ext == '.jpeg' || ext == '.bmp') {
    final cached = File(p.join(cacheDir.path, 'wp-$digest$ext'));
    if (!cached.existsSync()) {
      final tmp = File('${cached.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(cached.path);
    }
    resultPath = cached.path;
  } else {
    final cachedPng = File(p.join(cacheDir.path, 'wp-$digest.png'));
    if (!cachedPng.existsSync()) {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          if (descriptor.width <= 0 ||
              descriptor.height <= 0 ||
              descriptor.width > 16384 ||
              descriptor.height > 16384 ||
              descriptor.width * descriptor.height > 67108864) {
            throw FormatException(
              'Wallpaper dimensions out of bounds: ${descriptor.width}x${descriptor.height}',
            );
          }
          final codec = await descriptor.instantiateCodec();
          try {
            final frame = await codec.getNextFrame();
            try {
              final pngBytes = await frame.image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              if (pngBytes == null) {
                throw const FormatException('Could not encode wallpaper as PNG');
              }
              final tmp = File('${cachedPng.path}.tmp');
              await tmp.writeAsBytes(pngBytes.buffer.asUint8List(), flush: true);
              await tmp.rename(cachedPng.path);
            } finally {
              frame.image.dispose();
            }
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
    }
    resultPath = cachedPng.path;
  }

  // Keep only the 6 most recent cached wallpapers after a successful apply.
  try {
    File(resultPath).setLastModifiedSync(DateTime.now());
  } on FileSystemException {
    /* Best-effort LRU timestamp refresh. */
  }
  return (path: resultPath, sourceDigest: fullDigest);
}

/// Converts `.webp` wallpapers to `.png` via Flutter's built-in image codec so
/// Windows `IDesktopWallpaper` / `SPI_SETDESKWALLPAPER` works even without the
/// optional Windows WebP Store codec. Also copies active files into a cache so
/// deleting or updating a theme never leaves Windows pointing to a removed path.
Future<String> defaultPrepareWallpaper(
  String sourcePath,
  Directory cacheDir,
) async => (await defaultPrepareWallpaperWithDigest(sourcePath, cacheDir)).path;

void pruneWallpaperCache(Directory cacheDir, Set<String> keepPaths) {
  try {
    if (!cacheDir.existsSync()) return;
    final keepNormalized = keepPaths
        .map((path) => p.normalize(path).toLowerCase())
        .toSet();
    final entries = cacheDir
        .listSync(followLinks: false)
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('wp-'))
        .toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    var kept = 0;
    for (final f in entries) {
      if (keepNormalized.contains(p.normalize(f.path).toLowerCase())) {
        kept++;
        continue;
      }
      if (kept < 6) {
        kept++;
      } else {
        try {
          f.deleteSync();
        } on FileSystemException {
          /* Ignore locked file. */
        }
      }
    }
  } on FileSystemException {
    /* Best-effort cache pruning. */
  }
}

void _stageLocalThemeFolder(String srcPath, String stagePath) {
  final sourceDir = Directory(srcPath);
  var totalBytes = 0;
  const maxPreviewBytes = 16 * 1024 * 1024;
  const maxWallpaperBytes = 32 * 1024 * 1024;
  const maxTotalBytes = 64 * 1024 * 1024;
  for (final entity in sourceDir.listSync(followLinks: false)) {
    if (entity is File) {
      final lower = p.basename(entity.path).toLowerCase();
      final isText = lower == 'colors.toml' || lower == 'light.mode';
      final isPreview = lower == 'preview.png' ||
          lower == 'preview.jpg' ||
          lower == 'preview.jpeg' ||
          lower == 'preview.webp';
      if (isText || isPreview) {
        final len = entity.lengthSync();
        final cap = isText ? 1024 * 1024 : maxPreviewBytes;
        if (len > cap || totalBytes + len > maxTotalBytes) {
          throw FormatException('Theme file exceeds size limit: $lower');
        }
        totalBytes += len;
        entity.copySync(p.join(stagePath, lower));
      }
    } else if (entity is Directory &&
        p.basename(entity.path).toLowerCase() == 'backgrounds') {
      final bgOut = Directory(p.join(stagePath, 'backgrounds'))
        ..createSync(recursive: true);
      var count = 0;
      for (final wp in entity.listSync(followLinks: false).whereType<File>()) {
        if (count >= maxWallpapers) break;
        if (_wallpaperExts.contains(p.extension(wp.path).toLowerCase()) &&
            isSafeWindowsSegment(p.basename(wp.path))) {
          final len = wp.lengthSync();
          if (len > maxWallpaperBytes || totalBytes + len > maxTotalBytes) {
            throw FormatException(
              'Wallpaper exceeds size limit: ${p.basename(wp.path)}',
            );
          }
          totalBytes += len;
          wp.copySync(p.join(bgOut.path, p.basename(wp.path)));
          count++;
        }
      }
    }
  }
}

typedef WallpaperPreparer =
    Future<String> Function(String sourcePath, Directory cacheDir);
typedef GlobalSkinWriter = Future<void> Function(String skin);

class WindowsThemeLibrary {
  WindowsThemeLibrary({
    required this.themesRoot,
    this.legacyAppearanceFile,
    this.platform = const WindowsThemePlatform(),
    OmarchyThemeCatalog? catalog,
    WallpaperPreparer? prepareWallpaper,
    GlobalSkinWriter? writeGlobalSkinFn,
    VoidCallback? refreshGlobalSkinsFn,
    this.systemLight = false,
  }) : catalog = catalog ?? OmarchyThemeCatalog(themesRoot),
       _prepareWallpaper = prepareWallpaper ?? defaultPrepareWallpaper,
       _writeGlobalSkin = writeGlobalSkinFn ??
           (Platform.environment.containsKey('FLUTTER_TEST')
               ? ((_) async {})
               : writeGlobalSkin),
       _refreshGlobalSkins =
           refreshGlobalSkinsFn ?? GlobalSkinWatcher.refreshAll;

  static Directory defaultThemesRoot([Map<String, String>? env]) {
    if (env == null && Platform.environment.containsKey('FLUTTER_TEST')) {
      return Directory(
        p.join(Directory.systemTemp.path, 'maprisma-test-themes-$pid'),
      );
    }
    final e = env ?? Platform.environment;
    final base = e['LOCALAPPDATA'];
    if (base != null && base.isNotEmpty) {
      return Directory(p.join(base, 'Maprisma', 'Settings', 'Themes'));
    }
    return Directory(p.join(Directory.systemTemp.path, 'MaprismaSettingsThemes'));
  }

  final Directory themesRoot;
  final File? legacyAppearanceFile;
  final WindowsThemePlatform platform;
  final OmarchyThemeCatalog catalog;
  final WallpaperPreparer _prepareWallpaper;
  final GlobalSkinWriter _writeGlobalSkin;
  final VoidCallback _refreshGlobalSkins;
  bool systemLight;
  List<WindowsThemeRecord>? _installedCache;
  int _reloadGeneration = 0;
  bool _lastScanFailed = false;
  bool get lastScanFailed => _lastScanFailed;
  String? _activeCacheWallpaper;
  WindowsThemeState? _unpersistedState;
  WindowsThemeState? _lastLoadedState;
  bool _lastStateReadFailed = false;
  bool get lastStateReadFailed => _lastStateReadFailed;

  void _evictFileImage(String? path) {
    if (path == null || path.isEmpty) return;
    try {
      final base = FileImage(File(path));
      unawaited(base.evict());
      for (final width in const [480, 640, 1280]) {
        unawaited(ResizeImage(base, width: width).evict());
      }
    } on Object {
      /* Ignore when PaintingBinding is not initialized (e.g., pure Dart tests). */
    }
  }

  void invalidateCache() {
    final prev = _installedCache;
    _installedCache = null;
    if (prev != null) {
      for (final rec in prev) {
        _evictFileImage(rec.previewPath);
        for (final wp in rec.wallpapers) {
          _evictFileImage(wp);
        }
      }
    } else if (themesRoot.existsSync()) {
      for (final rec in installedThemes(refresh: true)) {
        _evictFileImage(rec.previewPath);
        for (final wp in rec.wallpapers) {
          _evictFileImage(wp);
        }
      }
      _installedCache = null;
    }
  }

  File get _stateFile => File(p.join(themesRoot.path, 'state.json'));
  Directory get _wallpaperCacheDir =>
      Directory(p.join(themesRoot.path, '.wallpaper-cache'));

  WindowsThemeState loadState() {
    _lastStateReadFailed = false;
    if (_stateFile.existsSync()) {
      try {
        final raw = jsonDecode(_stateFile.readAsStringSync());
        if (raw is Map) {
          final parsed = WindowsThemeState.fromJson(raw);
          _lastLoadedState = parsed;
          return parsed;
        }
        _lastStateReadFailed = true;
      } on Object {
        _lastStateReadFailed = true;
      }
      if (_lastLoadedState != null) {
        return _lastLoadedState!;
      }
      return const WindowsThemeState();
    }
    final legacy = legacyAppearanceFile;
    if (legacy != null && legacy.existsSync()) {
      try {
        final name = legacy.readAsStringSync().trim().toLowerCase();
        if (name == 'system' ||
            name == 'light' ||
            name == 'dark' ||
            (appSkins.contains(name) && name != 'native')) {
          return WindowsThemeState(selectedId: 'builtin:$name');
        }
      } on FileSystemException {
        /* Ignore unreadable legacy file. */
      }
    }
    return const WindowsThemeState();
  }

  WindowsThemeState get effectiveState => _unpersistedState ?? loadState();

  void rememberUnpersistedState(WindowsThemeState state) {
    if (_lastStateReadFailed && _lastLoadedState == null) return;
    _unpersistedState = state;
    _lastLoadedState = state;
  }

  Set<String> _snapshotCacheKeys() {
    try {
      if (!_wallpaperCacheDir.existsSync()) return const {};
      return _wallpaperCacheDir
          .listSync(followLinks: false)
          .whereType<File>()
          .map((f) => p.normalize(f.path).toLowerCase())
          .toSet();
    } on FileSystemException {
      return const {};
    }
  }

  bool matchesPreparedWallpaper(
    List<String> monitorWallpapers,
    String sourceDigest,
  ) {
    if (sourceDigest.length < 24 || monitorWallpapers.isEmpty) return false;
    final expectedPrefix = 'wp-${sourceDigest.substring(0, 24).toLowerCase()}';
    final cacheNorm = p.normalize(_wallpaperCacheDir.path).toLowerCase();
    for (final lp in monitorWallpapers) {
      if (lp.isEmpty) return false;
      final norm = p.normalize(lp).toLowerCase();
      if (!p.isWithin(cacheNorm, norm) ||
          !p.basename(norm).startsWith(expectedPrefix)) {
        return false;
      }
    }
    return true;
  }

  Future<void> _finalizeWallpaperCache(
    String? preparedWallpaper,
    bool keepPrepared,
    List<String> reportedLiveWallpapers,
    bool reportedLiveComplete, {
    required bool createdByThisAttempt,
    required bool uncertainApply,
  }) async {
    final keep = <String>{
      for (final path in reportedLiveWallpapers)
        if (path.isNotEmpty) p.normalize(path),
    };
    var liveComplete = reportedLiveComplete;
    if (_activeCacheWallpaper != null) keep.add(_activeCacheWallpaper!);
    if (keepPrepared &&
        preparedWallpaper != null &&
        p.isWithin(_wallpaperCacheDir.path, preparedWallpaper)) {
      _activeCacheWallpaper = preparedWallpaper;
      keep.add(preparedWallpaper);
    }

    if (!liveComplete) {
      try {
        final caps = await platform.capabilities();
        if (caps.liveWallpapersComplete) liveComplete = true;
        for (final path in caps.liveWallpapers) {
          if (path.isNotEmpty) keep.add(p.normalize(path));
        }
        final currentWp = caps.wallpaper;
        if (currentWp != null && currentWp.isNotEmpty) {
          keep.add(p.normalize(currentWp));
        }
      } on Object {
        /* Ignore capability lookup failures during cache cleanup. */
      }
    }

    if (!keepPrepared &&
        preparedWallpaper != null &&
        p.isWithin(_wallpaperCacheDir.path, preparedWallpaper)) {
      final preparedKey = p.normalize(preparedWallpaper).toLowerCase();
      final isCurrentlyLive = keep.any(
        (path) => p.normalize(path).toLowerCase() == preparedKey,
      );
      if ((liveComplete || (!uncertainApply && createdByThisAttempt)) &&
          !isCurrentlyLive) {
        try {
          final f = File(preparedWallpaper);
          if (f.existsSync()) f.deleteSync();
        } on FileSystemException {
          /* Best-effort cleanup of failed cache file. */
        }
      }
    }

    // Defer count-based eviction until every monitor's live wallpaper has
    // been accounted for, so an unenumerated monitor cannot lose its file.
    if (liveComplete && keep.isNotEmpty) {
      pruneWallpaperCache(_wallpaperCacheDir, keep);
    }
  }

  void saveState(
    WindowsThemeState state, {
    bool allowOverwriteCorrupt = false,
  }) {
    if (_lastStateReadFailed && !allowOverwriteCorrupt) {
      throw FileSystemException(
        'Saved theme settings could not be read; reset settings before saving',
        _stateFile.path,
      );
    }
    themesRoot.createSync(recursive: true);
    final tmp = File('${_stateFile.path}.tmp');
    tmp.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(state.toJson())}\n',
      flush: true,
    );
    tmp.renameSync(_stateFile.path);
    _unpersistedState = null;
    _lastLoadedState = state;
    _lastStateReadFailed = false;
  }

  void resetState() => saveState(
    const WindowsThemeState(),
    allowOverwriteCorrupt: true,
  );

  static String? legacyAppearanceName(String id) {
    if (id == 'builtin:system') return 'system';
    if (id == 'builtin:light') return 'light';
    if (id == 'builtin:dark') return 'dark';
    if (id.startsWith('builtin:')) {
      final skin = id.substring('builtin:'.length);
      if (appSkins.contains(skin) && skin != 'native') return skin;
    }
    return null;
  }

  static String? globalSkinForTheme(WindowsThemeRecord theme) {
    if (theme.skinId != null && appSkins.contains(theme.skinId)) {
      return theme.skinId;
    }
    if (theme.source == WindowsThemeSource.builtin) return 'native';
    // Omarchy / local palettes map to closest Maprisma Skin only if desired;
    // 'native' keeps other apps in standard Windows/Native appearance.
    return 'native';
  }

  List<WindowsThemeRecord> builtinThemes() {
    Map<String, String> neutralColors(bool light) => light
        ? const {
            'mode': 'light',
            'background': '#f3f3f3',
            'foreground': '#1c1b1f',
            'accent': '#0067c0',
            'red': '#c42b1c',
            'green': '#0f7b0f',
            'yellow': '#9d5d00',
            'blue': '#0067c0',
            'magenta': '#881798',
            'cyan': '#008272',
          }
        : const {
            'mode': 'dark',
            'background': '#202020',
            'foreground': '#f3f3f3',
            'accent': '#60cdff',
            'red': '#ff99a4',
            'green': '#6ccb5f',
            'yellow': '#fce100',
            'blue': '#60cdff',
            'magenta': '#c288ff',
            'cyan': '#4cc2ff',
          };

    return [
      WindowsThemeRecord(
        id: 'builtin:system',
        name: tr('System'),
        source: WindowsThemeSource.builtin,
        mode: 'system',
        skinId: 'native',
        colors: neutralColors(systemLight),
        description: tr('Follows your Windows light or dark setting.'),
      ),
      WindowsThemeRecord(
        id: 'builtin:light',
        name: tr('Light'),
        source: WindowsThemeSource.builtin,
        mode: 'light',
        skinId: 'native',
        colors: neutralColors(true),
      ),
      WindowsThemeRecord(
        id: 'builtin:dark',
        name: tr('Dark'),
        source: WindowsThemeSource.builtin,
        mode: 'dark',
        skinId: 'native',
        colors: neutralColors(false),
      ),
      for (final id in appSkins)
        if (skinStyle(id) case final style?)
          WindowsThemeRecord(
            id: 'builtin:$id',
            name: skinLabel(id, tr),
            source: WindowsThemeSource.builtin,
            mode: 'dark',
            skinId: id,
            colors: {
              'mode': 'dark',
              ...style.desktopColors(selectionMix: 0.28),
            },
          ),
    ];
  }

  List<WindowsThemeRecord> installedThemes({bool refresh = false}) {
    if (!refresh && _installedCache != null) return _installedCache!;
    _reloadGeneration++;
    _lastScanFailed = false;
    if (!themesRoot.existsSync()) {
      _installedCache = const [];
      return _installedCache!;
    }
    _lastScanFailed = recoverAllMarkedOmarchyBackups(themesRoot);
    final found = <WindowsThemeRecord>[];
    final List<Directory> dirs;
    try {
      dirs = themesRoot
          .listSync(followLinks: false)
          .whereType<Directory>()
          .toList()
        ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    } on FileSystemException {
      _lastScanFailed = true;
      _installedCache = const [];
      return _installedCache!;
    }
    for (final dir in dirs) {
      final folderName = p.basename(dir.path);
      if (folderName.startsWith('.')) continue;
      try {
        final rec = _readThemeDir(dir);
        if (rec != null) found.add(rec);
      } on FileSystemException {
        _lastScanFailed = true;
        /* Skip unreadable theme directories rather than blocking Settings startup. */
      }
    }
    found.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _installedCache = List.unmodifiable(found);
    return _installedCache!;
  }

  WindowsThemeRecord? _readThemeDir(Directory dir) {
    final folderName = p.basename(dir.path);
    final metaFile = File(p.join(dir.path, '.omarchy-theme.json'));
    Map<String, dynamic> meta = const {};
    if (metaFile.existsSync()) {
      try {
        final decoded = jsonDecode(metaFile.readAsStringSync());
        if (decoded is Map<String, dynamic>) meta = decoded;
      } on FileSystemException {
        _lastScanFailed = true;
        return null;
      } on Object {
        /* Ignore malformed metadata. */
      }
    }

    final tomlFile = File(p.join(dir.path, 'colors.toml'));
    Map<String, String> colors = {};
    var hasTomlPalette = false;
    if (tomlFile.existsSync()) {
      try {
        final parsed = parseColorsToml(tomlFile.readAsStringSync());
        hasTomlPalette = parsed.values.any(isHexColor);
        if (hasTomlPalette) {
          final explicitTomlMode =
              (parsed['mode'] ?? '').isNotEmpty ||
              (parsed['theme_type'] ?? '').isNotEmpty;
          final hasLightModeFile =
              File(p.join(dir.path, 'light.mode')).existsSync();
          final tomlInput = !explicitTomlMode &&
                  !hasLightModeFile &&
                  (meta['mode'] == 'light' || meta['mode'] == 'dark')
              ? {...parsed, 'mode': meta['mode'] as String}
              : parsed;
          colors = resolveOmarchyColors(
            tomlInput,
            lightModeFile: hasLightModeFile,
          );
        }
      } on FileSystemException {
        _lastScanFailed = true;
        colors = {};
      } on Object {
        colors = {};
      }
    }
    if (!hasTomlPalette && meta['colors'] is Map) {
      final rawMetaColors = <String, String>{
        for (final e in (meta['colors'] as Map).entries)
          if (e.key is String && e.value is String)
            e.key as String: e.value as String,
      };
      if ((meta['mode'] == 'light' || meta['mode'] == 'dark') &&
          (rawMetaColors['mode'] ?? '').isEmpty) {
        rawMetaColors['mode'] = meta['mode'] as String;
      }
      colors = resolveOmarchyColors(
        rawMetaColors,
        lightModeFile: meta['mode'] == 'light',
      );
    }

    final walls = <String>[];
    final bgDir = Directory(p.join(dir.path, 'backgrounds'));
    if (bgDir.existsSync()) {
      try {
        final files = bgDir
            .listSync(followLinks: false)
            .whereType<File>()
            .where(
              (f) => _wallpaperExts.contains(p.extension(f.path).toLowerCase()),
            )
            .toList()
          ..sort((a, b) => p.basename(a.path).toLowerCase().compareTo(
                p.basename(b.path).toLowerCase(),
              ));
        for (final f in files.take(maxWallpapers)) {
          walls.add(f.path);
        }
      } on FileSystemException {
        _lastScanFailed = true;
        /* Keep theme palette even when backgrounds folder is unreadable. */
      }
    }

    String? preview;
    for (final name in const [
      'preview.png',
      'preview.jpg',
      'preview.jpeg',
      'preview.webp',
    ]) {
      final f = File(p.join(dir.path, name));
      if (f.existsSync()) {
        preview = f.path;
        break;
      }
    }
    preview ??= walls.isNotEmpty ? walls.first : null;

    if (colors.isEmpty && preview == null && walls.isEmpty) return null;
    final rawSlug = meta.isNotEmpty && meta['slug'] is String
        ? meta['slug'] as String
        : null;
    final isOmarchy = rawSlug != null &&
        folderName.toLowerCase() ==
            OmarchyThemeCatalog.folderNameForSlug(rawSlug).toLowerCase();
    final slug = isOmarchy ? rawSlug : folderName;
    final name = meta['name'] is String && (meta['name'] as String).trim().isNotEmpty
        ? (meta['name'] as String).trim()
        : displayNameForSlug(slug);
    final mode = colors['mode'] ??
        (meta['mode'] == 'light' ||
                File(p.join(dir.path, 'light.mode')).existsSync()
            ? 'light'
            : 'dark');

    var latestImageMtime = dir.statSync().modified.millisecondsSinceEpoch;
    void bumpMtime(String filePath) {
      try {
        final ms = File(filePath).statSync().modified.millisecondsSinceEpoch;
        if (ms > latestImageMtime) latestImageMtime = ms;
      } on FileSystemException {
        /* Ignore stat failures on individual image files. */
      }
    }
    if (preview != null) bumpMtime(preview);
    for (final wp in walls) {
      bumpMtime(wp);
    }
    final rev = meta['installed_at'] is String
        ? '${meta['installed_at']}:$_reloadGeneration'
        : '$latestImageMtime:${walls.length}:$_reloadGeneration';
    return WindowsThemeRecord(
      id: isOmarchy ? 'omarchy:$slug' : 'local:$folderName',
      name: name,
      source: isOmarchy ? WindowsThemeSource.omarchy : WindowsThemeSource.local,
      mode: mode == 'light' ? 'light' : 'dark',
      colors: colors,
      omarchySlug: isOmarchy ? slug : null,
      commit: meta['commit'] is String ? meta['commit'] as String : null,
      repo: meta['repo'] is String ? meta['repo'] as String : null,
      author: meta['author'] is String ? meta['author'] as String : '',
      description:
          meta['description'] is String ? meta['description'] as String : '',
      license: meta['license'] is String ? meta['license'] as String : null,
      directory: dir,
      previewPath: preview,
      wallpapers: walls,
      revision: rev,
    );
  }

  List<WindowsThemeRecord> allThemes({bool refresh = false}) => [
    ...builtinThemes(),
    ...installedThemes(refresh: refresh),
  ];

  WindowsThemeRecord? findById(String id) {
    for (final t in builtinThemes()) {
      if (t.id == id) return t;
    }
    final installed = installedThemes();
    for (final t in installed) {
      if (t.id == id) return t;
    }
    if (id.startsWith('omarchy:')) {
      final lowerSlug = id.substring('omarchy:'.length).toLowerCase();
      for (final t in installed) {
        if (t.omarchySlug?.toLowerCase() == lowerSlug) return t;
      }
    }
    return null;
  }

  Map<String, String> installedOmarchyCommits() => {
    for (final t in installedThemes())
      if (t.omarchySlug != null && t.commit != null)
        t.omarchySlug!.toLowerCase(): t.commit!,
  };

  /// Imports a local folder containing an Omarchy theme (`colors.toml` /
  /// `backgrounds/` / `preview.*`) into [themesRoot].
  Future<WindowsThemeRecord> importLocalFolder(Directory sourceDir) async {
    if (!sourceDir.existsSync()) {
      throw FileSystemException('Folder not found', sourceDir.path);
    }
    final rawName = p.basename(sourceDir.path).toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9._+-]+'),
      '-',
    );
    final baseSlug = rawName.isEmpty || !isSafeWindowsSegment(rawName)
        ? 'custom-theme'
        : rawName;
    themesRoot.createSync(recursive: true);
    var dest = Directory(p.join(themesRoot.path, 'local-$baseSlug'));
    var n = 2;
    while (dest.existsSync()) {
      dest = Directory(p.join(themesRoot.path, 'local-$baseSlug-$n'));
      n++;
    }
    final stage = themesRoot.createTempSync('.staging-local-');
    try {
      await Isolate.run(
        () => _stageLocalThemeFolder(sourceDir.path, stage.path),
      );
      final parsed = _readThemeDir(stage);
      if (parsed == null) {
        throw const FormatException(
          'No colors.toml, preview, or wallpapers found in this folder.',
        );
      }
      if (dest.existsSync()) {
        n = 2;
        do {
          dest = Directory(p.join(themesRoot.path, 'local-$baseSlug-$n'));
          n++;
        } while (dest.existsSync());
      }
      stage.renameSync(dest.path);
      invalidateCache();
      return _readThemeDir(dest)!;
    } finally {
      if (stage.existsSync()) {
        try {
          stage.deleteSync(recursive: true);
        } on FileSystemException {
          /* Ignore cleanup failures. */
        }
      }
    }
  }

  static bool _isManagedThemeFolder(WindowsThemeRecord rec) {
    final dir = rec.directory;
    if (dir == null) return false;
    return rec.omarchySlug != null || p.basename(dir.path).startsWith('local-');
  }

  void _deleteThemeDirectoryAndBackups(
    WindowsThemeRecord rec, {
    List<Directory>? rootDirs,
  }) {
    final dir = rec.directory;
    if (dir == null) return;
    final removedFolder = p.basename(dir.path);
    // Remove recoverable update backups and markers BEFORE deleting the active
    // folder so a failed cleanup cannot resurrect the deleted theme on scan.
    if (themesRoot.existsSync()) {
      final caseFoldBackup = rec.omarchySlug != null || Platform.isWindows;
      final removedLower = removedFolder.toLowerCase();
      final marker = File(p.join(themesRoot.path, '.updating-$removedLower'));
      if (marker.existsSync()) {
        marker.deleteSync();
      }
      final dirs =
          rootDirs ??
          themesRoot
              .listSync(followLinks: false)
              .whereType<Directory>()
              .toList();
      for (final entity in dirs) {
        if (!entity.existsSync()) continue;
        final recovered = omarchyFolderForBackupName(p.basename(entity.path));
        if (recovered != null &&
            (recovered == removedFolder ||
                (caseFoldBackup && recovered.toLowerCase() == removedLower))) {
          entity.deleteSync(recursive: true);
        }
      }
    }
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  }

  Future<void> resetToDefault() async {
    final installed = installedThemes(refresh: true);
    if (lastScanFailed) {
      throw FileSystemException(
        'Could not read the theme library',
        themesRoot.path,
      );
    }
    final result = await platform.restoreBaseline();
    if (result.failed.isNotEmpty) {
      throw StateError('Windows: ${result.failed.join(", ")}');
    }
    if (result.fromPlatformError) {
      throw StateError('Could not restore the Windows baseline.');
    }
    if (effectiveState.applyMaprismaApps) {
      await _writeGlobalSkin('native');
      _refreshGlobalSkins();
    }
    final legacy = legacyAppearanceFile;
    if (legacy != null && legacy.existsSync()) legacy.writeAsStringSync('system');
    resetState();
    final rootDirs = themesRoot.existsSync()
        ? themesRoot
            .listSync(followLinks: false)
            .whereType<Directory>()
            .toList()
        : const <Directory>[];
    for (final theme in installed) {
      if (!theme.removable || !_isManagedThemeFolder(theme)) continue;
      _deleteThemeDirectoryAndBackups(theme, rootDirs: rootDirs);
    }
    invalidateCache();
  }

  Future<void> removeTheme(String id) async {
    final rec = findById(id);
    if (rec == null || !rec.removable || rec.directory == null) return;
    _deleteThemeDirectoryAndBackups(rec);
    invalidateCache();
    final state = _unpersistedState ?? loadState();
    final lowerTarget = rec.id.toLowerCase();
    final clearedSelection =
        state.selectedId == id ||
        state.selectedId == rec.id ||
        (rec.omarchySlug != null &&
            state.selectedId.toLowerCase() == lowerTarget);
    final nextFavs = {...state.favorites}
      ..remove(id)
      ..remove(rec.id);
    if (rec.omarchySlug != null) {
      nextFavs.removeWhere((f) => f.toLowerCase() == lowerTarget);
    }
    final hadFavorite = nextFavs.length != state.favorites.length;
    if (clearedSelection || hadFavorite) {
      final nextState = clearedSelection
          ? state.copyWith(
              selectedId: 'builtin:system',
              pinnedWallpaper: null,
              pinnedWallpaperDigest: null,
              favorites: nextFavs,
            )
          : state.copyWith(favorites: nextFavs);
      try {
        saveState(nextState);
      } on FileSystemException {
        rememberUnpersistedState(nextState);
        rethrow;
      }
    }
  }

  static String? matchWallpaperPath(
    WindowsThemeRecord theme,
    String? candidate,
  ) {
    if (candidate == null || candidate.isEmpty) return null;
    if (theme.wallpapers.contains(candidate)) return candidate;
    if (Platform.isWindows) {
      final lower = candidate.toLowerCase();
      for (final wp in theme.wallpapers) {
        if (wp.toLowerCase() == lower) return wp;
      }
    }
    return null;
  }

  Future<({String path, String? sourceDigest})> _prepareTrackedWallpaper(
    String sourcePath,
  ) async {
    if (identical(_prepareWallpaper, defaultPrepareWallpaper)) {
      final prepared = await defaultPrepareWallpaperWithDigest(
        sourcePath,
        _wallpaperCacheDir,
      );
      return (path: prepared.path, sourceDigest: prepared.sourceDigest);
    }
    final sourceDigest = await computeFileSha256(sourcePath);
    final path = await _prepareWallpaper(sourcePath, _wallpaperCacheDir);
    return (path: path, sourceDigest: sourceDigest);
  }

  /// Applies [themeId] (and optional [wallpaper]) according to [state], updating
  /// Settings state, optional global Maprisma skin, and native Windows effects.
  Future<({WindowsThemeState state, WindowsThemeApplyOutcome outcome})> applyTheme(
    String themeId, {
    String? wallpaper,
    WindowsThemeState? overrideState,
  }) async {
    final hadExplicitState =
        overrideState != null || _unpersistedState != null;
    final state = overrideState ?? _unpersistedState ?? loadState();
    final theme = findById(themeId);
    if (theme == null) {
      throw ArgumentError.value(themeId, 'themeId', 'Unknown theme');
    }
    if (!hadExplicitState && _lastStateReadFailed) {
      return (
        state: state,
        outcome: const WindowsThemeApplyOutcome(failed: ['state_read']),
      );
    }

    final preferredWallpaper = wallpaper ??
        (state.selectedId == theme.id ? state.pinnedWallpaper : null);
    final pickedWallpaper =
        matchWallpaperPath(theme, preferredWallpaper) ??
        (theme.wallpapers.isNotEmpty ? theme.wallpapers.first : null);

    String? preparedWallpaper;
    String? preparedSourceDigest;
    var wallpaperPrepFailed = false;
    var createdWallpaperCacheNow = false;
    if (state.applyWallpaper && pickedWallpaper != null) {
      final beforeCache = _snapshotCacheKeys();
      try {
        final tracked = await _prepareTrackedWallpaper(pickedWallpaper);
        preparedWallpaper = tracked.path;
        preparedSourceDigest = tracked.sourceDigest;
        createdWallpaperCacheNow = !beforeCache.contains(
          p.normalize(preparedWallpaper).toLowerCase(),
        );
      } on Object {
        wallpaperPrepFailed = true;
      }
    }

    // Re-read latest toggles so edits made while preparing wallpaper aren't lost.
    final rereadState = overrideState ?? _unpersistedState ?? loadState();
    final latestState =
        (!hadExplicitState && _lastStateReadFailed)
            ? state
            : rereadState;
    final wallpaperToApply =
        latestState.applyWallpaper ? preparedWallpaper : null;
    var skinWriteFailed = false;
    if (latestState.applyMaprismaApps) {
      final skin = globalSkinForTheme(theme);
      if (skin != null) {
        try {
          await _writeGlobalSkin(skin);
          _refreshGlobalSkins();
        } on Object {
          skinWriteFailed = true;
        }
      }
    }
    final modeToApply = latestState.applyWindowsMode && theme.mode != 'system'
        ? theme.effectiveMode
        : null;
    final accentToApply =
        latestState.applyWindowsBorder ? theme.accentHex : null;
    final borderAccent = latestState.applyWindowsBorder ? true : null;
    final taskbarAccent =
        latestState.applyWindowsBorder ? latestState.applyWindowsTaskbar : null;
    final textScale = latestState.applyTextScale ? latestState.textScale : null;
    final fontFamily = latestState.applySystemFont &&
            latestState.systemFontFamily.isNotEmpty
        ? latestState.systemFontFamily
        : null;
    final fontSizePt =
        latestState.applySystemFont ? latestState.systemFontSizePt : null;

    final hasNativeWork =
        wallpaperToApply != null ||
        modeToApply != null ||
        accentToApply != null ||
        borderAccent != null ||
        taskbarAccent != null ||
        textScale != null ||
        fontFamily != null ||
        fontSizePt != null;

    final rawOutcome = hasNativeWork
        ? await platform.apply(
            wallpaperPath: wallpaperToApply,
            mode: modeToApply,
            accentHex: accentToApply,
            borderAccent: borderAccent,
            taskbarAccent: taskbarAccent,
            textScale: textScale,
            fontFamily: fontFamily,
            fontSizePt: fontSizePt,
          )
        : const WindowsThemeApplyOutcome();
    await _finalizeWallpaperCache(
      preparedWallpaper,
      wallpaperToApply != null &&
          (rawOutcome.applied.contains('wallpaper') ||
              rawOutcome.wallpaperInUse),
      rawOutcome.liveWallpapers,
      rawOutcome.liveWallpapersComplete,
      createdByThisAttempt: createdWallpaperCacheNow,
      uncertainApply:
          wallpaperToApply != null && rawOutcome.failed.contains('platform'),
    );
    final clearPartialPin =
        rawOutcome.wallpaperInUse && !rawOutcome.applied.contains('wallpaper');
    final preservedPin =
        (!clearPartialPin && latestState.selectedId == theme.id)
        ? matchWallpaperPath(theme, latestState.pinnedWallpaper)
        : null;
    final preservedDigest = preservedPin != null
        ? latestState.pinnedWallpaperDigest
        : null;
    final nextState = latestState.copyWith(
      selectedId: theme.id,
      pinnedWallpaper: rawOutcome.applied.contains('wallpaper')
          ? pickedWallpaper
          : preservedPin,
      pinnedWallpaperDigest: rawOutcome.applied.contains('wallpaper')
          ? preparedSourceDigest
          : preservedDigest,
    );
    var stateSaveFailed = false;
    try {
      saveState(nextState);
    } on FileSystemException {
      stateSaveFailed = true;
      rememberUnpersistedState(nextState);
    }

    final legacy = legacyAppearanceName(theme.id);
    if (legacy != null && legacyAppearanceFile != null) {
      try {
        legacyAppearanceFile!.parent.createSync(recursive: true);
        legacyAppearanceFile!.writeAsStringSync(legacy);
      } on FileSystemException {
        /* Best-effort legacy sync. */
      }
    }
    final extraFailed = <String>[
      if (wallpaperPrepFailed && latestState.applyWallpaper) 'wallpaper',
      if (skinWriteFailed) 'maprisma_apps',
      if (stateSaveFailed) 'state',
    ];
    return (
      state: nextState,
      outcome: _withExtraFailed(rawOutcome, extraFailed),
    );
  }

  WindowsThemeApplyOutcome _withExtraFailed(
    WindowsThemeApplyOutcome outcome,
    List<String> extraFailed,
  ) {
    if (extraFailed.isEmpty) return outcome;
    return WindowsThemeApplyOutcome(
      applied: outcome.applied,
      skipped: outcome.skipped,
      failed: [...outcome.failed, ...extraFailed],
      hasBackup: outcome.hasBackup,
      highContrast: outcome.highContrast,
      wallpaperInUse: outcome.wallpaperInUse,
      liveWallpapers: outcome.liveWallpapers,
      liveWallpapersComplete: outcome.liveWallpapersComplete,
    );
  }

  ({WindowsThemeState state, WindowsThemeApplyOutcome outcome})
  _persistOutcomeState(
    WindowsThemeState nextState,
    WindowsThemeApplyOutcome outcome,
  ) {
    try {
      saveState(nextState);
      return (state: nextState, outcome: outcome);
    } on FileSystemException {
      rememberUnpersistedState(nextState);
      return (
        state: nextState,
        outcome: _withExtraFailed(outcome, const ['state']),
      );
    }
  }

  Future<({WindowsThemeState state, WindowsThemeApplyOutcome outcome})>
  applyWallpaperOnly(
    String themeId,
    String wallpaperPath, {
    WindowsThemeState? overrideState,
  }) async {
    final hadExplicitState =
        overrideState != null || _unpersistedState != null;
    final state = overrideState ?? _unpersistedState ?? loadState();
    final theme = findById(themeId);
    final matchedWallpaper =
        theme == null ? null : matchWallpaperPath(theme, wallpaperPath);
    if (theme == null || matchedWallpaper == null) {
      throw ArgumentError.value(wallpaperPath, 'wallpaperPath');
    }
    if (!hadExplicitState && _lastStateReadFailed) {
      return (
        state: state,
        outcome: const WindowsThemeApplyOutcome(failed: ['state_read']),
      );
    }
    if (!state.applyWallpaper) {
      return (
        state: state,
        outcome: const WindowsThemeApplyOutcome(skipped: ['wallpaper']),
      );
    }
    final String prepared;
    final String? preparedSourceDigest;
    final beforeCache = _snapshotCacheKeys();
    final bool createdWallpaperCacheNow;
    try {
      final tracked = await _prepareTrackedWallpaper(matchedWallpaper);
      prepared = tracked.path;
      preparedSourceDigest = tracked.sourceDigest;
      createdWallpaperCacheNow = !beforeCache.contains(
        p.normalize(prepared).toLowerCase(),
      );
    } on Object {
      return (
        state: state,
        outcome: const WindowsThemeApplyOutcome(failed: ['wallpaper']),
      );
    }
    final outcome = await platform.apply(wallpaperPath: prepared);
    await _finalizeWallpaperCache(
      prepared,
      outcome.applied.contains('wallpaper') || outcome.wallpaperInUse,
      outcome.liveWallpapers,
      outcome.liveWallpapersComplete,
      createdByThisAttempt: createdWallpaperCacheNow,
      uncertainApply: outcome.failed.contains('platform'),
    );
    if (!outcome.applied.contains('wallpaper')) {
      if (outcome.wallpaperInUse &&
          (state.pinnedWallpaper != null ||
              state.pinnedWallpaperDigest != null)) {
        final cleared = state.copyWith(
          pinnedWallpaper: null,
          pinnedWallpaperDigest: null,
        );
        return _persistOutcomeState(cleared, outcome);
      }
      return (state: state, outcome: outcome);
    }
    final latestState = overrideState ?? _unpersistedState ?? loadState();
    final nextState = latestState.copyWith(
      pinnedWallpaper: matchedWallpaper,
      pinnedWallpaperDigest: preparedSourceDigest,
    );
    return _persistOutcomeState(nextState, outcome);
  }

  /// Handles `ThemePage`'s `theme.*` protocol calls (`theme.list`,
  /// `theme.apply`, `theme.set_wallpaper`).
  Future<Map<String, dynamic>> callCore(
    String method, [
    Map<String, dynamic> params = const {},
    void Function(WindowsThemeState nextState, WindowsThemeApplyOutcome? outcome)?
    onChanged,
  ]) async {
    final state = _unpersistedState ?? loadState();
    switch (method) {
      case 'theme.list':
        if (params['refresh'] == true) invalidateCache();
        final list = allThemes();
        var effState = state;
        var matchedRecord = findById(effState.selectedId);
        if (effState.pinnedWallpaper != null) {
          final matchedPin = matchedRecord == null
              ? null
              : matchWallpaperPath(matchedRecord, effState.pinnedWallpaper);
          var clearPin = false;
          if (matchedRecord != null && matchedPin != null) {
            if (effState.pinnedWallpaperDigest != null) {
              final currentDigest = await computeFileSha256(matchedPin);
              if (currentDigest != null &&
                  currentDigest != effState.pinnedWallpaperDigest) {
                clearPin = true;
              }
            }
          } else if (!_lastScanFailed) {
            clearPin = true;
          }
          if (clearPin) {
            final latestAfterHash = _unpersistedState ?? loadState();
            if (latestAfterHash.selectedId == effState.selectedId &&
                latestAfterHash.pinnedWallpaper == effState.pinnedWallpaper &&
                latestAfterHash.pinnedWallpaperDigest ==
                    effState.pinnedWallpaperDigest) {
              effState = latestAfterHash.copyWith(
                pinnedWallpaper: null,
                pinnedWallpaperDigest: null,
              );
              try {
                saveState(effState);
              } on FileSystemException {
                rememberUnpersistedState(effState);
              }
            } else {
              effState = latestAfterHash;
              matchedRecord = findById(effState.selectedId);
            }
          }
        }
        final currentId = matchedRecord?.id ?? 'builtin:system';
        return {
          'current': currentId,
          'themes': [
            for (final t in list)
              t.toGalleryMap(
                current: t.id == currentId,
                favorite: effState.favorites.contains(t.id) ||
                    (t.omarchySlug != null &&
                        effState.favorites.any(
                          (f) => f.toLowerCase() == t.id.toLowerCase(),
                        )),
                pinnedWallpaper: t.id == currentId
                    ? matchWallpaperPath(t, effState.pinnedWallpaper)
                    : effState.pinnedWallpaper,
                effectiveSystemMode: systemLight ? 'light' : 'dark',
              ),
          ],
          'settings': {
            'preview_flip_3d': effState.previewFlip3d,
            'preview_flip_delay': 2.0,
            'preview_big_auto_rotate': effState.previewBigAutoRotate,
          },
        };
      case 'theme.apply':
        final slug = params['slug'] as String;
        final wp = params['wallpaper'] as String?;
        final result = await applyTheme(slug, wallpaper: wp);
        onChanged?.call(result.state, result.outcome);
        return {
          if (result.outcome.failed.isNotEmpty) 'failed': result.outcome.failed,
        };
      case 'theme.set_wallpaper':
        final slug = params['slug'] as String;
        final path = params['path'] as String;
        final result = await applyWallpaperOnly(slug, path);
        onChanged?.call(result.state, result.outcome);
        return {};
      default:
        throw UnsupportedError(method);
    }
  }

  /// Helper to build effective `ThemeData` colors/brightness/fonts for Settings.
  ({
    Brightness brightness,
    Map<String, String> colors,
    String? skin,
    Map<String, String?> fonts,
    double textScale,
  })
  resolveSettingsUiTheme(WindowsThemeState state, Brightness platformBrightness) {
    systemLight = platformBrightness == Brightness.light;
    final theme = findById(state.selectedId) ?? builtinThemes().first;
    final brightness = theme.mode == 'system'
        ? platformBrightness
        : (theme.effectiveMode == 'light' ? Brightness.light : Brightness.dark);
    final skin = theme.skinId;
    final fonts = <String, String?>{
      'ui': state.appUiFont.trim().isEmpty ? null : state.appUiFont.trim(),
      'mono': state.appMonoFont.trim().isEmpty ? null : state.appMonoFont.trim(),
    };
    return (
      brightness: brightness,
      colors: skin != null ? const {} : theme.colors,
      skin: skin,
      fonts: fonts,
      textScale: math.max(0.85, math.min(1.4, state.appFontScale)),
    );
  }
}
