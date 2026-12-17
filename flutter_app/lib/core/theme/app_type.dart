import 'package:flutter/material.dart';

import 'app_colors.dart';

/// THE typography scale — one glance-tuned hierarchy for every screen
/// (Sir Kiddow, 2026-12-17: the unification, phase A).
///
/// Counts and identifiers are the display tier; body is secondary; mono
/// carries machine identities (slip numbers, REGs, doc numbers).
abstract final class AppType {
  static TextStyle display(BuildContext context) => TextStyle(
    fontSize: 28,
    fontWeight: FontWeight.w900,
    letterSpacing: -1.2,
    height: 1.05,
    color: AppColors.dynamicTextPrimary(context),
  );

  static TextStyle heading(BuildContext context) => TextStyle(
    fontSize: 20,
    fontWeight: FontWeight.w900,
    letterSpacing: -0.4,
    height: 1.1,
    color: AppColors.dynamicTextPrimary(context),
  );

  static TextStyle title(BuildContext context) => TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w800,
    height: 1.2,
    color: AppColors.dynamicTextPrimary(context),
  );

  static TextStyle body(BuildContext context) => TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w500,
    height: 1.4,
    color: AppColors.dynamicTextPrimary(context),
  );

  static TextStyle caption(BuildContext context) => TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.3,
    color: AppColors.dynamicTextMuted(context),
  );

  static TextStyle mono(BuildContext context) => TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w900,
    fontFamily: 'monospace',
    letterSpacing: 0.5,
    color: AppColors.dynamicTextPrimary(context),
  );

  static TextStyle monoSmall(BuildContext context) => TextStyle(
    fontSize: 10.5,
    fontWeight: FontWeight.w700,
    fontFamily: 'monospace',
    color: AppColors.dynamicTextMuted(context),
  );

  static TextStyle eyebrow(BuildContext context) => TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w900,
    letterSpacing: 1.2,
    color: AppColors.dynamicTextMuted(context),
  );
}
