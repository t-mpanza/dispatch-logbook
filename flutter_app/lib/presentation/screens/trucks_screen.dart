import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/id_generator.dart';
import '../../data/models/entry.dart';
import '../../data/models/loading_sheet_trip.dart';
import '../../data/repositories/entry_repository.dart';
import '../../data/services/database_service.dart';
import 'truck_screen.dart';

/// The TRUCKS list — every truck of a day, each its own entry, each
/// linked to the sheet (Sir Kiddow, 2026-12-07: "I load a bunch of
/// trucks a day").
///
/// DAY NAVIGATION (Sir Kiddow, 2026-12-08): the list used to show ONLY
/// today — yesterday's trucks (with their invoices and tyres) were
/// invisible, which looked like data loss while the sheet still showed
/// them. Now the header shifts days: ‹ YESTERDAY · TOMORROW ›.
class TrucksScreen extends StatefulWidget {
  const TrucksScreen({super.key});

  @override
  State<TrucksScreen> createState() => _TrucksScreenState();
}

class _TrucksScreenState extends State<TrucksScreen> {
  List<Entry> _trucks = [];
  bool _loading = true;
  String _dayKey = AppFormatters.dayKey(DateTime.now());

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _isToday => _dayKey == AppFormatters.dayKey(DateTime.now());

  Future<void> _load() async {
    setState(() => _loading = true);
    final entries = await DatabaseService.getEntriesByDay(_dayKey);
    if (!mounted) return;
    setState(() {
      _trucks = [
        for (final e in entries)
          if (e.tags.any((t) => t.toLowerCase() == 'truck')) e,
      ];
      _loading = false;
    });
  }

  void _shiftDay(int days) {
    AppHaptics.light();
    final current = DateTime.tryParse(_dayKey) ?? DateTime.now();
    final shifted = current.add(Duration(days: days));
    final next = AppFormatters.dayKey(shifted);
    if (shifted.isAfter(DateTime.now())) return; // never past today
    if (next == _dayKey) return;
    setState(() => _dayKey = next);
    _load();
  }

  Future<void> _newTruck() async {
    AppHaptics.medium();
    final repo = context.read<EntryRepository>();
    final now = DateTime.now().millisecondsSinceEpoch;
    final day = DateTime.tryParse(_dayKey) ?? DateTime.now();
    final trip = LoadingSheetTrip(
      id: IdGenerator.generate(),
      reg: '',
      driverName: '',
      tripId: 'TRUCK',
      quantityLoaded: 0,
      startTime: now,
      createdAt: now,
    );
    final entry = Entry(
      id: IdGenerator.generate(),
      title: 'TRUCK',
      tags: const ['truck'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [trip],
      createdAt: now,
      updatedAt: now,
      dayKey: AppFormatters.dayKey(day),
      monthKey: AppFormatters.monthKey(day),
      yearKey: AppFormatters.yearKey(day),
    );
    await repo.saveEntry(entry);
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => TruckScreen(entryId: entry.id)),
    );
    _load();
  }

  void _open(Entry entry) {
    AppHaptics.light();
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => TruckScreen(entryId: entry.id)),
    ).then((_) => _load());
  }

  @override
  Widget build(BuildContext context) {
    // Listen for repository changes so the list refreshes live.
    context.watch<EntryRepository>();
    final day = DateTime.tryParse(_dayKey) ?? DateTime.now();
    return Scaffold(
      appBar: AppBar(title: const Text('TRUCKS')),
      floatingActionButton: FloatingActionButton(
        onPressed: _newTruck,
        tooltip: 'New truck',
        child: const Icon(Icons.add_rounded),
      ),
      body: Column(
        children: [
          // Day navigation — the trucks of ANY day are reachable.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                IconButton(
                  onPressed: () => _shiftDay(-1),
                  icon: const Icon(Icons.chevron_left_rounded),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Previous day',
                ),
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        AppFormatters.formatDayLabel(day.millisecondsSinceEpoch),
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        _isToday ? 'TODAY' : AppFormatters.formatShortDay(day),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.1,
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _isToday ? null : () => _shiftDay(1),
                  icon: const Icon(Icons.chevron_right_rounded),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Next day',
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _trucks.isEmpty
                    ? Center(
                        child: Text(
                          _isToday
                              ? 'No trucks today yet.\nTap + to start a new truck.'
                              : 'No trucks for this day.\nTap + to add one, or go back.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppColors.dynamicTextMuted(context),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 90),
                        itemCount: _trucks.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final entry = _trucks[index];
                          LoadingSheetTrip? trip;
                          final trips =
                              entry.loadingSheetTrips ??
                              const <LoadingSheetTrip>[];
                          for (final t in trips) {
                            if (!t.isManual) {
                              trip = t;
                              break;
                            }
                          }
                          trip ??= trips.isEmpty ? null : trips.first;
                          final loaded = trip?.quantityLoaded ?? 0;
                          final target =
                              trip?.targetQuantity ?? entry.expectedTotal ?? 0;
                          return Material(
                            color: AppColors.dynamicSurfaceRaised(context),
                            borderRadius: AppSpacing.radiusCard,
                            child: InkWell(
                              borderRadius: AppSpacing.radiusCard,
                              onTap: () => _open(entry),
                              child: Padding(
                                padding: const EdgeInsets.all(13),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: AppColors.infoStrong(
                                          context,
                                        ).withValues(alpha: 0.14),
                                        borderRadius: AppSpacing.radiusInner,
                                      ),
                                      child: Icon(
                                        Icons.local_shipping_rounded,
                                        color: AppColors.infoStrong(context),
                                        size: 20,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            trip?.tripId.isNotEmpty == true
                                                ? trip!.tripId
                                                : entry.title,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w900,
                                              fontSize: 15,
                                            ),
                                          ),
                                          Text(
                                            '${trip?.reg.isNotEmpty == true ? '${trip!.reg} · ' : ''}'
                                            '${trip?.driverName.isNotEmpty == true ? trip!.driverName : 'no driver'}',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: AppColors
                                                  .dynamicTextMuted(context),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      target > 0 ? '$loaded/$target' : '$loaded',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w900,
                                        fontFamily: 'monospace',
                                        color:
                                            loaded >= target && target > 0
                                            ? AppColors.successStrong(context)
                                            : AppColors.dynamicTextPrimary(
                                                context,
                                              ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      color: AppColors.dynamicTextMuted(
                                        context,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
