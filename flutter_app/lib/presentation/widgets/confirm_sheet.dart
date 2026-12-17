import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_type.dart';

/// THE confirm sheet — one shape for offloads, removes and caution
/// switches (Sir Kiddow, 2026-12-17: the unification, phase A).
Future<bool> showConfirmSheet(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'CONFIRM',
  String keepLabel = 'KEEP',
  bool caution = false,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: AppColors.dynamicSurfaceRaised(context),
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  caution
                      ? Icons.warning_amber_rounded
                      : Icons.help_outline_rounded,
                  size: 20,
                  color: caution
                      ? AppColors.warningStrong(context)
                      : AppColors.infoStrong(context),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(title, style: AppType.title(context)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(message, style: AppType.body(context)),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(keepLabel),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: caution
                          ? AppColors.warningStrong(context)
                          : null,
                    ),
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(confirmLabel),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return result == true;
}
