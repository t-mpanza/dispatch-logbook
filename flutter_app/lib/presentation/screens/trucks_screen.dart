import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/id_generator.dart';
import '../../data/models/entry.dart';
import '../../data/models/loading_sheet_trip.dart';
import '../../data/repositories/entry_repository.dart';
import '../../data/services/database_service.dart';
import 'truck_screen.dart';

/// The TRUCKS list — every truck of the day, each its own entry, each
/// linked to the sheet (Sir Kiddow, 2026-12-07: "I load a bunch of
/// trucks a day").
class TrucksScreen extends StatefulWidget {
  const TrucksScreen({super.key});

  @override
  State<TrucksScreen> createState() => _TrucksScreenState();
}

class _TrucksScreenState extends State<TrucksScreen> {
  List<Entry> _trucks = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final today = AppFormatters.dayKey(DateTime.now());
    final entries = await DatabaseService.getEntriesByDay(today);
    if (!mounted) return;
    setState(() {
      _trucks = [
        for (final e in entries)
          if (e.tags.any((t) => t.toLowerCase() == 'truck')) e,
      ];
      _loading = false;
    });
  }

  Future<void> _newTruck() async {
    AppHaptics.medium();
    final repo = context.read<EntryRepository>();
    final now = DateTime.now().millisecondsSinceEpoch;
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
      dayKey: AppFormatters.dayKey(DateTime.now()),
      monthKey: AppFormatters.monthKey(DateTime.now()),
      yearKey: AppFormatters.yearKey(DateTime.now()),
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
    return Scaffold(
      appBar: AppBar(title: const Text('TRUCKS')),
      floatingActionButton: FloatingActionButton(
        onPressed: _newTruck,
        tooltip: 'New truck',
        child: const Icon(Icons.add_rounded),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _trucks.isEmpty
              ? Center(
                  child: Text(
                    'No trucks today yet.\nTap + to start a new truck.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: AppColors.dynamicTextMuted(context),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 90),
                  itemCount: _trucks.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final entry = _trucks[index];
                    LoadingSheetTrip? trip;
                    final trips = entry.loadingSheetTrips ?? const <LoadingSheetTrip>[];
                    for (final t in trips) {
                      if (!t.isManual) {
                        trip = t;
                        break;
                      }
                    }
                    trip ??= trips.isEmpty ? null : trips.first;
                    final loaded = trip?.quantityLoaded ?? 0;
                    final target = trip?.targetQuantity ??
                        entry.expectedTotal ??
                        0;
                    return Material(
                      color: AppColors.dynamicSurfaceRaised(context),
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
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
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: Icon(Icons.local_shipping_rounded,
                                    color: AppColors.infoStrong(context),
                                    size: 20),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      trip?.tripId.isNotEmpty == true
                                          ? trip!.tripId
                                          : entry.title,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w900,
                                          fontSize: 15),
                                    ),
                                    Text(
                                      '${trip?.reg.isNotEmpty == true ? '${trip!.reg} · ' : ''}'
                                      '${trip?.driverName.isNotEmpty == true ? trip!.driverName : 'no driver'}',
                                      style: TextStyle(
                                          fontSize: 11.5,
                                          color: AppColors.dynamicTextMuted(
                                              context)),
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
                                  color: loaded >= target && target > 0
                                      ? AppColors.successStrong(context)
                                      : AppColors.dynamicTextPrimary(context),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(Icons.chevron_right_rounded,
                                  color: AppColors.dynamicTextMuted(context)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
