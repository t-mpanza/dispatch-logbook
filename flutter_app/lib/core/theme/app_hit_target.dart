import 'package:flutter/material.dart';

/// THE touch-target law — every interactive control is at least 48×48
/// (Sir Kiddow, 2026-12-17: glove work, the unification, phase A).
abstract final class AppHitTarget {
  static const Size size = Size(48, 48);

  /// Wraps a small control so its tap area meets the 48dp law without
  /// changing the visual size.
  static Widget wrap(Widget child, {VoidCallback? onTap}) {
    final tappable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: size.width,
        height: size.height,
        child: Center(child: child),
      ),
    );
    return tappable;
  }
}
