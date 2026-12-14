import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../dispatch/models/slip_tyre.dart';

/// THE tyre display — the one block shape for every screen (Sir Kiddow,
/// 2026-12-10: the unification).
///
/// Hierarchy: SIZE first (the yard's primary identifier), then slip ·
/// make · pattern, serial as a trailing chip, loaded state as the leading
/// marker. Compact by default for glove use.
class TyreBlock extends StatelessWidget {
  const TyreBlock({
    super.key,
    required this.tyre,
    this.onTap,
    this.loaded,
    this.trailing,
  });

  final SlipTyre tyre;
  final VoidCallback? onTap;

  /// Overrides the loaded marker (defaults to the tyre's own flag).
  final bool? loaded;

  /// Extra trailing widget (e.g. a doc-number label).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final isLoaded = loaded ?? tyre.isLoaded;
    // SLIP NUMBER is the #1 identifier (Sir Kiddow, 2026-12-11) — the
    // size is secondary, on the sub-line.
    final headline = tyre.slipNumber != null
        ? '${tyre.slipNumber}'
        : (tyre.size != null && tyre.size!.isNotEmpty
            ? tyre.size!
            : (tyre.serial ?? '?'));
    final sub = [
      if (tyre.size != null && tyre.size!.isNotEmpty) tyre.size!,
      if (tyre.make != null && tyre.make!.isNotEmpty) tyre.make!,
      if (tyre.pattern != null && tyre.pattern!.isNotEmpty) tyre.pattern!,
    ].join(' · ');

    final block = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isLoaded
            ? AppColors.successStrong(context).withValues(alpha: 0.08)
            : AppColors.dynamicSurfaceRaised(context),
        borderRadius: AppSpacing.radiusInner,
        border: Border.all(
          color: isLoaded
              ? AppColors.successStrong(context).withValues(alpha: 0.5)
              : AppColors.dynamicBorder(context),
        ),
      ),
      child: Row(
        children: [
          Icon(
            isLoaded
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 16,
            color: isLoaded
                ? AppColors.successStrong(context)
                : AppColors.dynamicTextMuted(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        headline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          fontFamily: 'monospace',
                          letterSpacing: 0.5,
                          color: isLoaded
                              ? AppColors.successStrong(context)
                              : AppColors.dynamicTextPrimary(context),
                        ),
                      ),
                    ),
                    // SCRAP / CLAIM indications (Sir Kiddow, 2026-12-14):
                    // a block must never assume a tyre is clean.
                    if (tyre.isScrap) ...[
                      const SizedBox(width: 6),
                      _flagChip(
                        context,
                        'SCRAP',
                        AppColors.errorStrong(context),
                      ),
                    ],
                    if (tyre.isClaim) ...[
                      const SizedBox(width: 6),
                      _flagChip(
                        context,
                        'CLAIM',
                        AppColors.warningStrong(context),
                      ),
                    ],
                  ],
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.dynamicTextMuted(context),
                    ),
                  ),
              ],
            ),
          ),
          if (tyre.serial != null && tyre.serial!.isNotEmpty) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.dynamicSurfaceSunk(context),
                borderRadius: AppSpacing.radiusPill,
              ),
              child: Text(
                tyre.serial!,
                style: TextStyle(
                  fontSize: 9.5,
                  fontFamily: 'monospace',
                  color: AppColors.dynamicTextMuted(context),
                ),
              ),
            ),
          ],
          if (trailing != null) ...[
            const SizedBox(width: 6),
            trailing!,
          ],
        ],
      ),
    );
    if (onTap == null) return block;
    return GestureDetector(onTap: onTap, child: block);
  }

  Widget _flagChip(BuildContext context, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: AppSpacing.radiusPill,
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.8,
          color: color,
        ),
      ),
    );
  }
}
