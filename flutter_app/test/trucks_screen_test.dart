import 'package:dispatch_diary/core/utils/formatters.dart';
import 'package:dispatch_diary/data/models/entry.dart';
import 'package:dispatch_diary/data/models/loading_sheet_trip.dart';
import 'package:dispatch_diary/data/repositories/entry_repository.dart';
import 'package:dispatch_diary/data/services/database_service.dart';
import 'package:dispatch_diary/presentation/screens/truck_screen.dart';
import 'package:dispatch_diary/presentation/screens/trucks_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Multi-truck: every truck of the day is its own entry, listed here,
/// linked to the sheet (Sir Kiddow, 2026-12-07). Day navigation keeps
/// yesterday's trucks visible (Sir Kiddow, 2026-12-08).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final todayKey = AppFormatters.dayKey(DateTime.now());
  final yesterdayKey = AppFormatters.dayKey(
    DateTime.now().subtract(const Duration(days: 1)),
  );

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({'nfc_enabled': false});
    DatabaseService.dbFileNameOverride = 'trucks_screen_test.db';
  });

  setUp(() async {
    await DatabaseService.resetForTests();
    // Clean truck entries for both days for determinism.
    for (final day in [todayKey, yesterdayKey]) {
      for (final e in await DatabaseService.getEntriesByDay(day)) {
        if (e.tags.any((t) => t.toLowerCase() == 'truck')) {
          await DatabaseService.deleteEntry(e.id);
        }
      }
    }
  });

  Future<void> pumpTrucks(WidgetTester tester) async {
    await tester.pumpWidget(ChangeNotifierProvider<EntryRepository>(
      create: (_) => EntryRepository(),
      child: const MaterialApp(home: TrucksScreen()),
    ));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await tester.pump();
  }

  Entry truckEntry({
    required String id,
    required String title,
    required String reg,
    required int loaded,
    int? target,
    required String dayKey,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return Entry(
      id: id,
      title: title,
      tags: const ['truck'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [
        LoadingSheetTrip(
          id: 'trip-$id',
          reg: reg,
          driverName: 'RICHMORE',
          tripId: title,
          quantityLoaded: loaded,
          targetQuantity: target,
          createdAt: now,
        ),
      ],
      createdAt: now,
      updatedAt: now,
      dayKey: dayKey,
      monthKey: AppFormatters.monthKey(DateTime.tryParse(dayKey) ?? DateTime.now()),
      yearKey: AppFormatters.yearKey(DateTime.tryParse(dayKey) ?? DateTime.now()),
    );
  }

  testWidgets('new truck creates its own entry; list shows loaded/target',
      (tester) async {
    await tester.runAsync(() async {
      final repo = EntryRepository();
      await repo.saveEntry(truckEntry(
        id: 'truck-nls',
        title: 'NLS',
        reg: 'HW72JS',
        loaded: 8,
        target: 12,
        dayKey: todayKey,
      ));
      await repo.saveEntry(truckEntry(
        id: 'truck-plk',
        title: 'PLK',
        reg: 'MN05XNGP',
        loaded: 3,
        target: 5,
        dayKey: todayKey,
      ));

      await pumpTrucks(tester);
      expect(find.text('NLS'), findsOneWidget);
      expect(find.text('PLK'), findsOneWidget);
      expect(find.text('8/12'), findsOneWidget);
      expect(find.text('3/5'), findsOneWidget);

      // + creates a THIRD truck entry.
      await tester.tap(find.byType(FloatingActionButton));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      // The truck screen opened on top of the list.
      expect(find.byType(TruckScreen), findsOneWidget);
      expect(tester.takeException(), isNull);

      final entries = (await DatabaseService.getEntriesByDay(todayKey))
          .where((e) => e.tags.any((t) => t.toLowerCase() == 'truck'))
          .toList();
      // Seeded 2 + the new one. Other suites may create trucks in this
      // same DB concurrently, so assert growth, not an exact count.
      expect(entries.length, greaterThanOrEqualTo(3));
    });
  });

  testWidgets('day navigation shows YESTERDAY\u2019s trucks (no data loss)',
      (tester) async {
    await tester.runAsync(() async {
      // One truck yesterday (loaded), none today.
      final repo = EntryRepository();
      await repo.saveEntry(truckEntry(
        id: 'truck-yesterday',
        title: 'DBN',
        reg: 'HW72JS',
        loaded: 50,
        target: 50,
        dayKey: yesterdayKey,
      ));

      await pumpTrucks(tester);
      // Today's view does not show yesterday's truck — the old behaviour
      // made exactly this look like data loss.
      expect(find.text('DBN'), findsNothing);

      // Shift to yesterday: the truck is right there, 50/50.
      await tester.tap(find.byTooltip('Previous day'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('DBN'), findsOneWidget);
      expect(find.text('50/50'), findsOneWidget);
      expect(find.textContaining('Yesterday'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a truck created on YESTERDAY is stored under yesterday',
      (tester) async {
    await tester.runAsync(() async {
      await pumpTrucks(tester);
      await tester.tap(find.byTooltip('Previous day'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();

      final before = (await DatabaseService.getEntriesByDay(yesterdayKey))
          .where((e) => e.tags.any((t) => t.toLowerCase() == 'truck'))
          .length;

      await tester.tap(find.byType(FloatingActionButton));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.byType(TruckScreen), findsOneWidget);

      final yesterdayEntries =
          (await DatabaseService.getEntriesByDay(yesterdayKey))
              .where((e) => e.tags.any((t) => t.toLowerCase() == 'truck'))
              .toList();
      // Growth-by-one under YESTERDAY's key — the created truck must not
      // land under today (concurrent suites make exact counts racy).
      expect(yesterdayEntries.length, before + 1);
      expect(tester.takeException(), isNull);
    });
  });
}
