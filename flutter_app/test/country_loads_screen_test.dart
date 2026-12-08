import 'dart:convert';

import 'package:dispatch_diary/core/utils/formatters.dart';
import 'package:dispatch_diary/core/utils/scan_sounds.dart';
import 'package:dispatch_diary/data/models/entry.dart';
import 'package:dispatch_diary/data/models/loading_sheet_trip.dart';
import 'package:dispatch_diary/data/repositories/entry_repository.dart';
import 'package:dispatch_diary/data/services/database_service.dart';
import 'package:dispatch_diary/data/services/pdf_export_service.dart';
import 'package:dispatch_diary/dispatch/domain/country_loads.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:dispatch_diary/presentation/screens/country_loads_screen.dart';
import 'package:dispatch_diary/presentation/screens/country_truck_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'dart:io';

/// Country Loads — REG == TRUCK. The home plans (preload) and lists the
/// day's country trucks; each truck scans one customer at a time.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({'nfc_enabled': false});
    ScanSounds.enabled = false;
    DatabaseService.dbFileNameOverride = 'country_screens_test.db';
  });

  setUp(() async {
    await DatabaseService.resetForTests();
    try {
      final dir = await getDatabasesPath();
      File(join(dir, 'country_screens_test.db')).deleteSync();
    } catch (_) {}
  });

  final today = AppFormatters.dayKey(DateTime.now());

  CountryTruckSheet sampleSheet() => CountryTruckSheet(
    reg: 'HW72JS',
    driver: 'Thabo',
    rows: [
      CountryLoadRow(customerName: 'EPS COURIERS SERVICES')
        ..markNumber = '2'
        ..invoices.add(
          CountryInvoice(
            documentNo: 'INV2392908',
            customerName: 'EPS COURIERS SERVICES',
            total: 2,
            slips: [
              SlipTyre(uid: 'AAA', slipNumber: 96975621, loaded: 1),
              SlipTyre(uid: 'BBB', slipNumber: 96975622),
            ],
          ),
        ),
      CountryLoadRow(customerName: 'KANYI ILANGA TRADING')
        ..markNumber = '7'
        ..invoices.add(
          CountryInvoice(
            documentNo: 'INV2393200',
            customerName: 'KANYI ILANGA TRADING',
            total: 1,
            slips: [SlipTyre(uid: 'CCC', slipNumber: 98962067)],
          ),
        ),
    ],
  );

  Future<Entry> seedTruck({String reg = 'HW72JS'}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final sheet = CountryTruckSheet(
      reg: reg,
      driver: 'Thabo',
      rows: sampleSheet().rows,
    );
    final entry = Entry(
      id: 'country-$reg',
      title: 'COUNTRY · $reg',
      tags: const ['country'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [
        LoadingSheetTrip(
          id: 'trip-$reg',
          entryId: 'country-$reg',
          reg: reg,
          driverName: 'Thabo',
          tripId: 'COUNTRY',
          quantityLoaded: sheet.loadedTyres,
          targetQuantity: sheet.totalTyres,
          startTime: now,
          createdAt: now,
          countrySheetJson: jsonEncode(sheet.toJson()),
        ),
      ],
      createdAt: now,
      updatedAt: now,
      dayKey: today,
      monthKey: AppFormatters.monthKey(DateTime.now()),
      yearKey: AppFormatters.yearKey(DateTime.now()),
    );
    await DatabaseService.insertOrUpdateEntry(entry);
    return entry;
  }

  Widget wrapHome() {
    return ChangeNotifierProvider<EntryRepository>(
      create: (_) => EntryRepository(),
      child: const MaterialApp(home: CountryLoadsScreen()),
    );
  }

  Widget wrapTruck(String entryId) {
    return ChangeNotifierProvider<EntryRepository>(
      create: (_) => EntryRepository(),
      child: MaterialApp(home: CountryTruckScreen(entryId: entryId)),
    );
  }

  testWidgets('home renders plan + stats + truck cards', (tester) async {
    await tester.runAsync(() async {
      await seedTruck();
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapHome());
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.text('COUNTRY LOADS'), findsOneWidget);
      expect(find.text('PRELOAD INVS'), findsOneWidget);
      expect(find.text('FETCH'), findsOneWidget);
      expect(find.text('1 TRUCKS'), findsOneWidget);
      expect(find.text('1/3 LOADED'), findsOneWidget);
      expect(find.text('COUNTRY · HW72JS'), findsOneWidget);
      expect(find.text('2 customers · Thabo'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('tapping a truck opens its sheet with scan order + NOW LOADING',
      (tester) async {
    await tester.runAsync(() async {
      await seedTruck();
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapHome());
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      await tester.tap(find.text('COUNTRY · HW72JS'));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();

      expect(find.byType(CountryTruckScreen), findsOneWidget);
      expect(find.text('EPS COURIERS SERVICES'), findsOneWidget);
      expect(find.text('KANYI ILANGA TRADING'), findsOneWidget);
      // EPS is incomplete → NOW LOADING highlights it (1/2 loaded).
      expect(find.text('1/2'), findsOneWidget);
      expect(find.text('0/1'), findsOneWidget);
      expect(find.textContaining('NOW LOADING'), findsOneWidget);
      // Drag handles + arrows present for ordering.
      expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(2));
      expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('arrow reorder persists to the entry sheet JSON',
      (tester) async {
    await tester.runAsync(() async {
      await seedTruck();
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapTruck('country-HW72JS'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      // Move the first row (EPS) down one position.
      final downArrows = find.byIcon(Icons.keyboard_arrow_down_rounded);
      await tester.tap(downArrows.first);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      final entry = await DatabaseService.getEntryById('country-HW72JS');
      final trip = entry!.loadingSheetTrips!.first;
      final sheet = CountryTruckSheet.fromJson(
        jsonDecode(trip.countrySheetJson!) as Map<String, dynamic>,
      );
      expect(
        [for (final r in sheet.rows) r.customerName],
        ['KANYI ILANGA TRADING', 'EPS COURIERS SERVICES'],
      );
      // The tally rides the entry too.
      expect(trip.quantityLoaded, 1);
      expect(trip.targetQuantity, 3);
      expect(tester.takeException(), isNull);
    });
  });

  group('Country Loads PDF (per truck)', () {
    test('generates with REG + driver in the header', () async {
      final options = CountryLoadPrintOptions(
        reg: 'HW72JS',
        driver: 'Thabo',
        dayKey: '2026-12-08',
        despatchedBy: 'Theolus',
        receivedBy: 'Bheki',
        columns: const [
          CountryLoadColumn.number,
          CountryLoadColumn.customer,
          CountryLoadColumn.total,
          CountryLoadColumn.loaded,
          CountryLoadColumn.reg,
          CountryLoadColumn.driver,
        ],
        customerNames: {'EPS COURIERS SERVICES'},
        rows: sampleSheet().rows,
      );
      final bytes = await PdfExportService.generateCountryLoadsPdf(options);
      expect(bytes.length, greaterThan(1000));
    });

    test('row selection filters the printed subset', () {
      final options = CountryLoadPrintOptions(
        reg: 'HW72JS',
        despatchedBy: '',
        receivedBy: '',
        columns: const [CountryLoadColumn.customer],
        customerNames: {'KANYI ILANGA TRADING'},
        rows: sampleSheet().rows,
      );
      expect(options.selectedRows.length, 1);
      expect(options.selectedRows.single.customerName, 'KANYI ILANGA TRADING');
    });
  });
}
