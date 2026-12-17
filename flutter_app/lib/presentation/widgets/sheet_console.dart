import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../data/models/loading_sheet_trip.dart';
import 'ui_kit.dart';

/// The day's console — every trip as a live progress row with the
/// MANUAL/SCRAPS tallies inline (Sir Kiddow, 2026-12-17: the
/// unification, phase A/E — the Sheet tab's mirror).
class SheetConsole extends StatelessWidget {
  const SheetConsole({super.key, required this.trips});

  final List<LoadingSheetTrip> trips;

  @override
  Widget build(BuildContext context) {
    final rows = [
      for (final t in trips)
        if (!t.isManual) t,
    ];
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          'No trucks for this day yet.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12.5,
            color: AppColors.dynamicTextMuted(context),
          ),
        ),
      );
    }
    return Column(
      children: [
        for (final t in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: AppColors.dynamicSurfaceRaised(context),
                borderRadius: AppSpacing.radiusInner,
                border: Border.all(color: AppColors.dynamicBorder(context)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 90,
                    child: Text(
                      t.tripId.isEmpty ? 'TRIP' : t.tripId,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w900,
                        fontFamily: 'monospace',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ProgressPill(
                      loaded: t.quantityLoaded,
                      total: t.targetQuantity ?? 0,
                      showLeft: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
