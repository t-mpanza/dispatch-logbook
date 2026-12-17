import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_type.dart';

/// The day's three numbers, at a glance (Sir Kiddow, 2026-12-17: the
/// unification, phase A/E). Rendered at the top of Today.
class DayStripData {
  const DayStripData({
    this.trucks = 0,
    this.loaded = 0,
    this.total = 0,
    this.yesterdayLoaded = 0,
    this.nextTruck,
    this.onTap,
  });

  final int trucks;
  final int loaded;
  final int total;
  final int yesterdayLoaded;

  /// The first incomplete truck — tap routes straight to it.
  final String? nextTruck;
  final VoidCallback? onTap;
}

class DayStrip extends StatelessWidget {
  const DayStrip({super.key, required this.data});

  final DayStripData data;

  @override
  Widget build(BuildContext context) {
    final left = data.total - data.loaded;
    final done = data.total > 0 && left <= 0;
    final delta = data.loaded - data.yesterdayLoaded;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.infoStrong(context).withValues(alpha: 0.16),
            AppColors.infoStrong(context).withValues(alpha: 0.05),
          ],
        ),
        borderRadius: AppSpacing.radiusCard,
        border: Border.all(
          color: AppColors.infoStrong(context).withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${data.trucks} TRUCKS',
                style: AppType.title(context),
              ),
              const Spacer(),
              Text(
                data.total > 0 ? '${data.loaded}/${data.total}' : '${data.loaded}',
                style: AppType.mono(context),
              ),
              const SizedBox(width: 6),
              Text(
                done
                    ? 'ALL DONE'
                    : data.total > 0
                        ? '$left LEFT'
                        : 'NO TYRES',
                style: AppType.caption(context).copyWith(
                  fontWeight: FontWeight.w900,
                  color: done
                      ? AppColors.successStrong(context)
                      : AppColors.warningStrong(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: AppSpacing.radiusPill,
            child: LinearProgressIndicator(
              value: data.total > 0 ? (data.loaded / data.total).clamp(0.0, 1.0) : 0,
              minHeight: 7,
              backgroundColor: AppColors.dynamicSurfaceSunk(context),
              color: done
                  ? AppColors.successStrong(context)
                  : AppColors.infoStrong(context),
            ),
          ),
          if (data.nextTruck != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: GestureDetector(
                onTap: data.onTap,
                child: Row(
                  children: [
                    Icon(
                      Icons.local_shipping_rounded,
                      size: 14,
                      color: AppColors.infoStrong(context),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'NEXT — ${data.nextTruck}',
                        style: AppType.caption(context).copyWith(
                          fontWeight: FontWeight.w800,
                          color: AppColors.infoStrong(context),
                        ),
                      ),
                    ),
                    if (delta != 0)
                      Text(
                        delta > 0 ? '+$delta vs yesterday' : '$delta vs yesterday',
                        style: AppType.caption(context),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
