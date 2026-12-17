import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

/// The one count bubble — dock badges, chip counts (Sir Kiddow,
/// 2026-12-17: the unification, phase A).
enum BubbleTone { neutral, info, success, warning, error }

class CountBubble extends StatelessWidget {
  const CountBubble({
    super.key,
    required this.text,
    this.tone = BubbleTone.info,
  });

  final String text;
  final BubbleTone tone;

  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      BubbleTone.neutral => AppColors.dynamicTextMuted(context),
      BubbleTone.info => AppColors.infoStrong(context),
      BubbleTone.success => AppColors.successStrong(context),
      BubbleTone.warning => AppColors.warningStrong(context),
      BubbleTone.error => AppColors.errorStrong(context),
    };
    return Container(
      constraints: const BoxConstraints(minWidth: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w900,
          height: 1.2,
          color: color,
        ),
      ),
    );
  }
}
