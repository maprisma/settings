import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class WindowsThemeCapabilities {
  const WindowsThemeCapabilities({
    this.build = 0,
    this.supportsWindowColors = false,
    this.highContrast = false,
    this.hasBackup = false,
    this.appsLight,
    this.systemLight,
    this.borderAccent,
    this.taskbarAccent,
    this.accent,
    this.textScale = 100,
    this.fontFamily,
    this.fontSizePt,
    this.wallpaper,
    this.liveWallpapers = const [],
    this.attachedWallpapers = const [],
    this.liveWallpapersComplete = false,
    this.fromPlatformError = false,
  });

  factory WindowsThemeCapabilities.fromMap(Map? raw) {
    if (raw == null) return const WindowsThemeCapabilities(fromPlatformError: true);
    return WindowsThemeCapabilities(
      build: (raw['build'] as num?)?.toInt() ?? 0,
      supportsWindowColors: raw['supports_window_colors'] == true,
      highContrast: raw['high_contrast'] == true,
      hasBackup: raw['has_backup'] == true,
      appsLight: raw['apps_light'] as bool?,
      systemLight: raw['system_light'] as bool?,
      borderAccent: raw['border_accent'] as bool?,
      taskbarAccent: raw['taskbar_accent'] as bool?,
      accent: raw['accent'] as String?,
      textScale: (raw['text_scale'] as num?)?.toInt() ?? 100,
      fontFamily: raw['font_family'] as String?,
      fontSizePt: (raw['font_size_pt'] as num?)?.toInt(),
      wallpaper: raw['wallpaper'] as String?,
      liveWallpapers: [
        for (final item in (raw['live_wallpapers'] as List?) ?? const [])
          if (item is String && item.isNotEmpty) item,
      ],
      attachedWallpapers: [
        for (final item in (raw['attached_wallpapers'] as List?) ?? const [])
          if (item is String) item,
      ],
      liveWallpapersComplete: raw['live_wallpapers_complete'] == true,
    );
  }

  final int build;
  final bool supportsWindowColors;
  final bool highContrast;
  final bool hasBackup;
  final bool? appsLight;
  final bool? systemLight;
  final bool? borderAccent;
  final bool? taskbarAccent;
  final String? accent;
  final int textScale;
  final String? fontFamily;
  final int? fontSizePt;
  final String? wallpaper;
  final List<String> liveWallpapers;
  final List<String> attachedWallpapers;
  final bool liveWallpapersComplete;
  final bool fromPlatformError;
}

class WindowsThemeApplyOutcome {
  const WindowsThemeApplyOutcome({
    this.applied = const [],
    this.skipped = const [],
    this.failed = const [],
    this.hasBackup = false,
    this.highContrast,
    this.wallpaperInUse = false,
    this.liveWallpapers = const [],
    this.liveWallpapersComplete = false,
  });

  factory WindowsThemeApplyOutcome.fromMap(Map? raw) {
    if (raw == null) return const WindowsThemeApplyOutcome();
    List<String> list(String key) => [
      for (final item in (raw[key] as List?) ?? const [])
        if (item is String) item,
    ];
    return WindowsThemeApplyOutcome(
      applied: list('applied'),
      skipped: list('skipped'),
      failed: list('failed'),
      hasBackup: raw['has_backup'] == true,
      highContrast: raw['high_contrast'] as bool?,
      wallpaperInUse: raw['wallpaper_in_use'] == true,
      liveWallpapers: list('live_wallpapers'),
      liveWallpapersComplete: raw['live_wallpapers_complete'] == true,
    );
  }

  final List<String> applied;
  final List<String> skipped;
  final List<String> failed;
  final bool hasBackup;
  final bool? highContrast;
  final bool wallpaperInUse;
  final List<String> liveWallpapers;
  final bool liveWallpapersComplete;
}

class WindowsThemeRestoreOutcome {
  const WindowsThemeRestoreOutcome({
    this.restored = const [],
    this.failed = const [],
    this.hasBackup = false,
    this.fromPlatformError = false,
  });

  factory WindowsThemeRestoreOutcome.fromMap(Map? raw) {
    if (raw == null) {
      return const WindowsThemeRestoreOutcome(fromPlatformError: true);
    }
    List<String> list(String key) => [
      for (final item in (raw[key] as List?) ?? const [])
        if (item is String) item,
    ];
    return WindowsThemeRestoreOutcome(
      restored: list('restored'),
      failed: list('failed'),
      hasBackup: raw['has_backup'] == true,
    );
  }

  final List<String> restored;
  final List<String> failed;
  final bool hasBackup;
  final bool fromPlatformError;
}

/// Bridge to the native Windows `maprisma/settings/theme` method channel.
/// Injectable for tests so widget tests never mutate the host registry or desktop.
class WindowsThemePlatform {
  const WindowsThemePlatform();

  static const _channel = MethodChannel('maprisma/settings/theme');

  Future<WindowsThemeCapabilities> capabilities() async {
    if (!Platform.isWindows) return const WindowsThemeCapabilities();
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('capabilities');
      return WindowsThemeCapabilities.fromMap(raw);
    } on PlatformException {
      return const WindowsThemeCapabilities(fromPlatformError: true);
    } on MissingPluginException {
      return const WindowsThemeCapabilities(fromPlatformError: true);
    }
  }

  Future<List<String>> installedFonts() async {
    if (!Platform.isWindows) return const [];
    try {
      final raw = await _channel.invokeListMethod<Object?>('fonts');
      return [
        for (final item in raw ?? const [])
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  Future<void> setWindowFrame({
    required bool dark,
    String? captionHex,
    String? textHex,
    String? borderHex,
  }) async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('window_frame', {
        'dark': dark,
        'caption': captionHex ?? 'default',
        'text': textHex ?? 'default',
        'border': borderHex ?? 'default',
      });
    } on PlatformException {
      /* Ignore when channel unavailable. */
    } on MissingPluginException {
      /* Ignore in tests. */
    }
  }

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
    if (!Platform.isWindows) return const WindowsThemeApplyOutcome();
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('apply', {
        'wallpaper': ?wallpaperPath,
        'mode': ?mode,
        'accent': ?accentHex,
        'border_accent': ?borderAccent,
        'taskbar_accent': ?taskbarAccent,
        'text_scale': ?textScale,
        'font_family': ?fontFamily,
        'font_size_pt': ?fontSizePt,
      });
      return WindowsThemeApplyOutcome.fromMap(raw);
    } on PlatformException catch (e) {
      debugPrint('WindowsThemePlatform.apply failed: $e');
      return const WindowsThemeApplyOutcome(failed: ['platform']);
    } on MissingPluginException {
      if (Platform.environment.containsKey('FLUTTER_TEST')) {
        return const WindowsThemeApplyOutcome();
      }
      return const WindowsThemeApplyOutcome(failed: ['platform']);
    }
  }

  Future<WindowsThemeRestoreOutcome> restoreBaseline() async {
    if (!Platform.isWindows) return const WindowsThemeRestoreOutcome();
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('restore');
      return WindowsThemeRestoreOutcome.fromMap(raw);
    } on PlatformException {
      return const WindowsThemeRestoreOutcome(
        failed: ['platform'],
        fromPlatformError: true,
      );
    } on MissingPluginException {
      if (Platform.environment.containsKey('FLUTTER_TEST')) {
        return const WindowsThemeRestoreOutcome();
      }
      return const WindowsThemeRestoreOutcome(
        failed: ['platform'],
        fromPlatformError: true,
      );
    }
  }
}
