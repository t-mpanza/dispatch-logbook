import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../dispatch/models/slip_tyre.dart';

/// THE tyre display — the one block shape for every screen (Sir Kiddow,
/// 2026-12-10: the unification).
///
/// EVERYTHING the yard needs, nothing truncated (2026-12-14):
///   Line 1 — SLIP NUMBER (full, never shortened) + SCRAP/CLAIM chips
///   Line 2 — size · pattern · make
///   Line 3 — serial
class TyreBlock extends StatelessWidget {
  const TyreBlock({
    super.key,
    required this.tyre,
    this.onTap,
    this.onLongPress,
    this.loaded,
    this.trailing,
  });

  final SlipTyre tyre;
  final VoidCallback? onTap;

  /// The tyre's full story — the same long-press everywhere (Sir
  /// Kiddow, 2026-12-17: the unification).
  final VoidCallback? onLongPress;

  /// Overrides the loaded marker (defaults to the tyre's own flag).
  final bool? loaded;

  /// Extra trailing widget (e.g. a doc-number label).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final isLoaded = loaded ?? tyre.isLoaded;
    // The SLIP number is the headline — NEVER the uid (Sir Kiddow,
    // 2026-12-17). Fallbacks: serial → size → '?'.
    final headline = tyre.slipNumber != null
        ? '${tyre.slipNumber}'
        : (tyre.serial != null && tyre.serial!.isNotEmpty
            ? tyre.serial!
            : (tyre.size != null && tyre.size!.isNotEmpty
                ? tyre.size!
                : '?'));
    final sub = [
      if (tyre.size != null && tyre.size!.isNotEmpty) tyre.size!,
      if (tyre.pattern != null && tyre.pattern!.isNotEmpty) tyre.pattern!,
      if (tyre.make != null && tyre.make!.isNotEmpty) tyre.make!,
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
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 0),
            child: Icon(
              isLoaded
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 16,
              color: isLoaded
                  ? AppColors.successStrong(context)
                  : AppColors.dynamicTextMuted(context),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // SLIP NUMBER full-width — a Wrap means the chips never
                // squeeze or shorten the number.
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      headline,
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
                    if (tyre.isScrap)
                      _flagChip(
                        context,
                        'SCRAP',
                        AppColors.errorStrong(context),
                      ),
                    if (tyre.isClaim)
                      _flagChip(
                        context,
                        'CLAIM',
                        AppColors.warningStrong(context),
                      ),
                  ],
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.dynamicTextMuted(context),
                    ),
                  ),
                if (tyre.serial != null && tyre.serial!.isNotEmpty)
                  Text(
                    tyre.serial!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      fontFamily: 'monospace',
                      color: AppColors.dynamicTextSecondary(context),
                    ),
                  ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 6),
            trailing!,
          ],
        ],
        ),
      ),
    );
    if (onTap == null && onLongPress == null) return block;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPress: onLongPress,
      child: block,
    );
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
