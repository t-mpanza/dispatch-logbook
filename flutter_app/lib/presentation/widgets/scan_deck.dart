import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_type.dart';

/// THE scanner cockpit — one implementation for truck, country truck,
/// stocks and scraps (Sir Kiddow, 2026-12-17: the unification, phase A).
///
/// Contract: the deck renders the arm state, the live tally, the banner
/// and a screen-provided manual-slip entry. Screens supply data only.
class ScanDeck extends StatelessWidget {
  const ScanDeck({
    super.key,
    required this.armed,
    this.busy = false,
    required this.loaded,
    required this.total,
    this.banner,
    this.bannerOk = false,
    this.manualField,
  });

  final bool armed;
  final bool busy;
  final int loaded;
  final int total;
  final String? banner;
  final bool bannerOk;
  final Widget? manualField;

  @override
  Widget build(BuildContext context) {
    final left = total - loaded;
    final done = total > 0 && left <= 0;
    return Container(
      color: AppColors.dynamicSurfaceSunk(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.nfc_rounded,
                  size: 16,
                  color: armed
                      ? AppColors.successStrong(context)
                      : AppColors.dynamicTextMuted(context),
                ),
                const SizedBox(width: 6),
                Text(
                  busy
                      ? 'COMMITTING…'
                      : armed
                          ? 'SCAN READY'
                          : 'NFC OFF',
                  style: AppType.caption(context).copyWith(
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1,
                    color: armed
                        ? AppColors.successStrong(context)
                        : AppColors.dynamicTextMuted(context),
                  ),
                ),
                const Spacer(),
                if (total > 0) ...[
                  Text(
                    '$loaded/$total',
                    style: AppType.mono(context).copyWith(
                      fontSize: 12,
                      color: done
                          ? AppColors.successStrong(context)
                          : AppColors.dynamicTextPrimary(context),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    done ? 'ALL DONE' : '$left LEFT',
                    style: AppType.caption(context).copyWith(
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: done
                          ? AppColors.successStrong(context)
                          : AppColors.warningStrong(context),
                    ),
                  ),
                ] else
                  Text(
                    'NO SHEET YET',
                    style: AppType.monoSmall(context),
                  ),
              ],
            ),
          ),
          if (banner case final b?)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: (bannerOk
                      ? AppColors.successStrong(context)
                      : AppColors.errorStrong(context))
                  .withValues(alpha: 0.12),
              child: Text(
                b,
                style: AppType.caption(context).copyWith(
                  fontWeight: FontWeight.w800,
                  color: bannerOk
                      ? AppColors.successStrong(context)
                      : AppColors.errorStrong(context),
                ),
              ),
            ),
          ?manualField,
        ],
      ),
    );
  }
}
