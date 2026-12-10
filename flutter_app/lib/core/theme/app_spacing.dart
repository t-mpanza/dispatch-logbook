import 'package:flutter/material.dart' show EdgeInsets, BorderRadius, Radius;

/// THE spacing and radius scale — one source of truth so no two screens
/// hand-roll their own paddings and corner sizes (Sir Kiddow, 2026-12-10:
/// the unification).
///
/// 4-pt rhythm: every gap, inset and corner in the app comes from here.
abstract final class AppSpacing {
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;

  static const EdgeInsets pageH =
      EdgeInsets.symmetric(horizontal: sm, vertical: xs);
  static const EdgeInsets card =
      EdgeInsets.all(md);
  static const EdgeInsets cardTight =
      EdgeInsets.all(sm);
  static const EdgeInsets listGap = EdgeInsets.only(bottom: xs);

  static BorderRadius get radiusCard => BorderRadius.circular(md);
  static BorderRadius get radiusInner => BorderRadius.circular(sm);
  static BorderRadius get radiusPill => BorderRadius.circular(xs);
  static BorderRadius circular(double r) => BorderRadius.circular(r);
  static Radius circularTop(double r) => Radius.circular(r);
}
