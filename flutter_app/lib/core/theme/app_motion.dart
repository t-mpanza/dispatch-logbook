import 'package:flutter/material.dart';

/// THE motion scale — feedback only, never decoration (Sir Kiddow,
/// 2026-12-17: the unification, phase A).
///
/// Every animation consumes these tokens; when the OS asks for reduced
/// motion (or animations are disabled) they collapse to zero.
abstract final class AppMotion {
  /// Snappy state flips — block checkmarks, banner swaps.
  static const Duration fast = Duration(milliseconds: 120);

  /// The standard emphasis — row inserts, active-row glow.
  static const Duration base = Duration(milliseconds: 200);

  /// The one showpiece — completion celebrations.
  static const Duration emphasis = Duration(milliseconds: 300);

  static const Curve inOut = Curves.easeOutCubic;
  static const Curve out = Curves.easeOut;

  /// The effective duration for [context] — zero when motion is off.
  static Duration of(BuildContext context, Duration duration) {
    final disable = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    return disable ? Duration.zero : duration;
  }

  /// An implicit switch wrapper honouring reduced motion.
  static Widget animate({
    required BuildContext context,
    required Widget child,
    Duration duration = base,
    Curve curve = inOut,
  }) {
    return AnimatedSwitcher(
      duration: of(context, duration),
      switchInCurve: curve,
      switchOutCurve: curve,
      child: child,
    );
  }
}
