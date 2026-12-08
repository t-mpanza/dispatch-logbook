import 'dart:convert';

import 'package:dispatch_diary/core/utils/scan_sounds.dart';
import 'package:dispatch_diary/data/models/entry.dart';
import 'package:dispatch_diary/data/models/loading_sheet_trip.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:dispatch_diary/data/repositories/entry_repository.dart';
import 'package:dispatch_diary/data/repositories/settings_repository.dart';
import 'package:dispatch_diary/data/services/database_service.dart';
import 'package:dispatch_diary/presentation/screens/entry_detail_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The generic entry detail must show INV/DIBT documents — the "inside"
/// of the entry — not just the count (Sir Kiddow, 2026-12-08).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseService.dbFileNameOverride = 'entry_detail_manifest_test.db';
    SharedPreferences.setMockInitialValues({});
    ScanSounds.enabled = false;
  });

  setUp(() async {
    await DatabaseService.resetForTests();
  });

  Future<void> seedEntry() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final entry = Entry(
      id: 'manifest-entry',
      title: 'TRUCK',
      tags: const ['truck'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [
        LoadingSheetTrip(
          id: 'manifest-trip',
          entryId: 'manifest-entry',
          reg: 'HW72JS',
          driverName: 'Thabo',
          tripId: 'TRUCK',
          quantityLoaded: 3,
          startTime: now,
          createdAt: now,
          manifestJson: jsonEncode([
            {
              'stream': 'inv',
              'documentNo': 'INV2392908',
              'customer': 'EPS COURIERS SERVICES',
              'slips': [
                SlipTyre(
                  uid: 'AAA',
                  slipNumber: 96975621,
                  loaded: 1,
                ).toJson(),
                SlipTyre(uid: 'BBB', slipNumber: 96975622).toJson(),
              ],
            },
            {
              'stream': 'dibt',
              'documentNo': 'DIBT0179154',
              'customer': null,
              'slips': [
                SlipTyre(uid: 'CCC', slipNumber: 98962056, loaded: 1).toJson(),
                SlipTyre(uid: 'DDD', slipNumber: 98962057, loaded: 1).toJson(),
              ],
            },
          ]),
        ),
      ],
      createdAt: now,
      updatedAt: now,
      dayKey: '2026-12-07',
      monthKey: '2026-12',
      yearKey: '2026',
    );
    await DatabaseService.insertOrUpdateEntry(entry);
  }

  testWidgets('entry detail renders INV/DIBT documents with loaded counts',
      (tester) async {
    await tester.runAsync(() async {
      await seedEntry();
      await tester.binding.setSurfaceSize(const Size(390, 2000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<EntryRepository>(
              create: (_) => EntryRepository(),
            ),
            ChangeNotifierProvider<SettingsRepository>(
              create: (_) => SettingsRepository(),
            ),
          ],
          child: const MaterialApp(
            home: EntryDetailScreen(entryId: 'manifest-entry'),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();

      // The documents themselves, not just a count on the outside.
      expect(find.text('INV2392908'), findsOneWidget);
      expect(find.text('DIBT0179154'), findsOneWidget);
      expect(find.text('EPS COURIERS SERVICES'), findsOneWidget);
      // Loaded/total per document.
      expect(find.text('1/2 loaded'), findsOneWidget);
      expect(find.text('2/2 loaded'), findsOneWidget);
      final ex = tester.takeException();
      expect(ex, isNull);
    });
  });
}
