/// App Skins come from the kit (`package:maprisma_ui/skin.dart`); this file
/// keeps the app's `applySkinToTheme` with Settings' tweaks (kit README,
/// "App Skins").
library;

import 'package:flutter/material.dart';
import 'package:maprisma_ui/skin.dart';

import 'theme.dart' show Corners;

export 'package:maprisma_ui/skin.dart';

/// Applies a non-native App Skin onto [base]; returns [base] unchanged for `'native'`.
/// Composes cleanly with `withWindowAlpha(theme, alpha)`.
ThemeData applySkinToTheme(ThemeData base, String? skin, {double? radius}) => applySkin(
  base,
  skin,
  radius: radius ?? base.extension<Corners>()?.radius ?? 12,
  controlRadius: base.extension<Corners>()?.control,
  tweaks: const SkinTweaks(recipe: SkinRecipe.panel, errorContrast: true, styleBorder: true),
);
