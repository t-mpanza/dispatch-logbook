import 'package:flutter/material.dart';

import 'app_colors.dart';

/// THE elevation scale — cards stop hand-rolling borders and shadows
/// (Sir Kiddow, 2026-12-17: the unification, phase A).
///
/// Levels: 0 = sunk/inset surface, 1 = raised card, 2 = floating
/// (bottom sheets, banners), 3 = spotlight (active row, dialogs).
/// The SUNLIGHT profile gets stronger borders instead of soft shadows.
abstract final class AppElevation {
  /// The border for [level] — crisp in sunlight, subtle in dark.
  static Border border(BuildContext context, int level) {
    final sunlight = AppColors.isLight(context);
    final base = sunlight
        ? AppColors.lightGlassBorder
        : AppColors.glassBorder;
    final alpha = [0.45, 0.55, 0.7, 0.9][level.clamp(0, 3)];
    return Border.all(color: base.withValues(alpha: alpha), width: level >= 3 ? 1.5 : 1);
  }

  /// The shadow for [level] — soft in dark, none in sunlight.
  static List<BoxShadow> shadows(BuildContext context, int level) {
    if (AppColors.isLight(context)) return const [];
    final opacity = [0.0, 0.08, 0.16, 0.28][level.clamp(0, 3)];
    if (opacity == 0) return const [];
    return [
      BoxShadow(
        color: Colors.black.withValues(alpha: opacity),
        blurRadius: 6.0 * (level + 1),
        offset: Offset(0, 2.0 * (level + 1)),
      ),
    ];
  }
}
