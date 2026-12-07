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
/// linked to the sheet (Sir Kiddow, 2026-12-07).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({'nfc_enabled': false});
  });

  setUp(() async {
    // Clean today's truck entries for determinism.
    final today = AppFormatters.dayKey(DateTime.now());
    for (final e in await DatabaseService.getEntriesByDay(today)) {
      if (e.tags.any((t) => t.toLowerCase() == 'truck')) {
        await DatabaseService.deleteEntry(e.id);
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

  testWidgets('new truck creates its own entry; list shows loaded/target',
      (tester) async {
    await tester.runAsync(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      // Seed two existing trucks for today.
      final repo = EntryRepository();
      for (final (title, reg, loaded, target) in [
        ('NLS', 'HW72JS', 8, 12),
        ('PLK', 'MN05XNGP', 3, 5),
      ]) {
        await repo.saveEntry(Entry(
          id: 'truck-$title-$now',
          title: title,
          tags: const ['truck'],
          notes: const [],
          attachments: const [],
          loadingSheetTrips: [
            LoadingSheetTrip(
              id: 'trip-$title-$now',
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
          dayKey: AppFormatters.dayKey(DateTime.now()),
          monthKey: AppFormatters.monthKey(DateTime.now()),
          yearKey: AppFormatters.yearKey(DateTime.now()),
        ));
      }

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

      final today = AppFormatters.dayKey(DateTime.now());
      final entries = (await DatabaseService.getEntriesByDay(today))
          .where((e) => e.tags.any((t) => t.toLowerCase() == 'truck'))
          .toList();
      expect(entries.length, 3);
    });
  });
}
