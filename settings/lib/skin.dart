// App Skins come from maprisma-kit (package:maprisma_ui/skin.dart, README "App Skins"):
// ids, colours, labels (through the app's tr) and applySkin with Narrator's own recipe.
// This file is only the app's wrapper with its own corner radius.

import 'package:flutter/material.dart';
import 'package:maprisma_ui/skin.dart';

import 'app_theme.dart' show Corners;

export 'package:maprisma_ui/skin.dart';

/// Skin surfaces start opaque; window_style.dart applies window transparency afterwards.
ThemeData applySkinToTheme(ThemeData base, String? skin, {double? radius}) => applySkin(
  base,
  skin,
  radius: radius ?? base.extension<Corners>()?.radius ?? 12,
  tweaks: const SkinTweaks(recipe: SkinRecipe.narrator),
);
