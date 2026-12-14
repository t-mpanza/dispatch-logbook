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
      // The day strip shows the fraction AND what's still left.
      expect(find.text('1/3'), findsNWidgets(2)); // strip + truck card
      expect(find.text('2 LEFT'), findsNWidgets(2)); // strip + truck card
      expect(find.text('COUNTRY · HW72JS'), findsOneWidget);
      // INV done/total + remaining on the card.
      expect(find.text('0/2 INVs done · Thabo'), findsOneWidget);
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
      // EPS is incomplete → NOW LOADING highlights it (1/2 done · 1 left).
      expect(find.text('1/2'), findsOneWidget);
      expect(find.text('0/1'), findsOneWidget);
      expect(find.textContaining('NOW LOADING'), findsOneWidget);
      expect(find.textContaining('1 left'), findsWidgets);
      // Truck-level remaining in the status bar (and header).
      expect(find.text('2 LEFT'), findsWidgets);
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

  testWidgets('staging shows customer-first info; assign via picker sorts by quantity',
      (tester) async {
    await tester.runAsync(() async {
      // Seed the PLAN (staging) with two fetched INVs of different
      // quantities and different customers.
      await DatabaseService.saveCountryPlanData(
        today,
        jsonEncode({
          'invoices': [
            {
              'invoice': CountryInvoice(
                documentNo: 'INV2392908',
                customerName: 'EPS COURIERS SERVICES',
                total: 2,
                slips: [
                  SlipTyre(uid: 'AAA', slipNumber: 1),
                  SlipTyre(uid: 'BBB', slipNumber: 2),
                ],
              ).toJson(),
              'assignedReg': null,
            },
            {
              'invoice': CountryInvoice(
                documentNo: 'INV2393200',
                customerName: 'KANYI ILANGA TRADING',
                total: 5,
                slips: [
                  for (var i = 0; i < 5; i++)
                    SlipTyre(uid: 'K$i', slipNumber: 100 + i),
                ],
              ).toJson(),
              'assignedReg': null,
            },
          ],
        }),
      );
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapHome());
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      // Customer names are the headline; doc numbers are the sub-line.
      expect(find.text('EPS COURIERS SERVICES'), findsOneWidget);
      expect(find.text('KANYI ILANGA TRADING'), findsOneWidget);
      expect(find.text('INV2392908 · 2 tyres'), findsOneWidget);
      expect(find.text('INV2393200 · 5 tyres'), findsOneWidget);

      // Assign the EPS INV (2 tyres) first: picker → new truck HW72JS.
      await tester.tap(find.byIcon(Icons.add_box_rounded).first);
      await tester.pumpAndSettle(const Duration(milliseconds: 60));
      expect(find.text('ASSIGN 1 TO…'), findsOneWidget);
      await tester.tap(find.byType(ListTile).last);
      await tester.pumpAndSettle(const Duration(milliseconds: 60));
      expect(find.text('CREATE'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'HW72JS');
      await tester.tap(find.text('CREATE'));
      await tester.pumpAndSettle(const Duration(milliseconds: 60));

      // Assign the KANYI INV (5 tyres): the picker now offers the truck —
      // one tap, no typing.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.add_box_rounded).first);
      await tester.pumpAndSettle(const Duration(milliseconds: 60));
      expect(find.text('ASSIGN 1 TO…'), findsOneWidget);
      await tester.tap(find.byType(ListTile).first);
      await tester.pumpAndSettle(const Duration(milliseconds: 60));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      final entries = await DatabaseService.getEntriesByDay(today);
      final trucks = entries
          .where((e) => e.tags.any((t) => t.toLowerCase() == 'country'))
          .toList();
      expect(trucks.length, 1);
      final trip = trucks.single.loadingSheetTrips!.first;
      final sheet = CountryTruckSheet.fromJson(
        jsonDecode(trip.countrySheetJson!) as Map<String, dynamic>,
      );
      // Biggest quantity first, regardless of assignment order.
      expect(
        [for (final r in sheet.rows) r.customerName],
        ['KANYI ILANGA TRADING', 'EPS COURIERS SERVICES'],
      );
      // The staging pool is drained.
      final planRaw = await DatabaseService.getCountryPlanData(today);
      expect(planRaw, isNull);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('removing an INV inside a truck returns it to staging',
      (tester) async {
    await tester.runAsync(() async {
      await seedTruck();
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapTruck('country-HW72JS'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      // Expand the first row (EPS) and remove its INV.
      await tester.tap(find.text('EPS COURIERS SERVICES'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.delete_outline_rounded).first);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.tap(find.text('REMOVE'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      // The sheet no longer has the INV…
      final entry = await DatabaseService.getEntryById('country-HW72JS');
      final trip = entry!.loadingSheetTrips!.first;
      final sheet = CountryTruckSheet.fromJson(
        jsonDecode(trip.countrySheetJson!) as Map<String, dynamic>,
      );
      expect(
        sheet.rows
            .expand((r) => r.invoices)
            .any((i) => i.documentNo == 'INV2392908'),
        isFalse,
      );
      // …and the staging pool has it back — nothing deleted.
      final planRaw = await DatabaseService.getCountryPlanData(today);
      expect(planRaw, isNotNull);
      final plan = jsonDecode(planRaw!) as Map<String, dynamic>;
      final back = (plan['invoices'] as List)
          .map((e) => (e as Map)['invoice'] as Map)
          .where((i) => i['documentNo'] == 'INV2392908');
      expect(back, isNotEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('manual slip field suggests matches from the active customer',
      (tester) async {
    await tester.runAsync(() async {
      await seedTruck();
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapTruck('country-HW72JS'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      // Type a partial number — no full slip required.
      await tester.enterText(
        find.widgetWithText(TextField, 'TYPE SLIP NUMBER — NO TAG?'),
        '9697',
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();

      // The EPS slips (active customer, first incomplete) are suggested.
      expect(find.textContaining('96975621'), findsOneWidget);
      expect(find.textContaining('96975622'), findsOneWidget);
      // The other customer's slip number does NOT match the prefix.
      expect(find.textContaining('98962067'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('same-customer INVs both render — never hidden (per-INV keys)',
      (tester) async {
    await tester.runAsync(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final sheet = CountryTruckSheet(
        reg: 'HW72JS',
        rows: [
          CountryLoadRow(customerName: 'EPS COURIERS SERVICES')
            ..markNumber = '1'
            ..invoices.add(
              CountryInvoice(
                documentNo: 'INV2392908',
                customerName: 'EPS COURIERS SERVICES',
                total: 2,
                slips: [
                  SlipTyre(uid: 'AAA', slipNumber: 101),
                  SlipTyre(uid: 'BBB', slipNumber: 102),
                ],
              ),
            ),
          CountryLoadRow(customerName: 'EPS COURIERS SERVICES')
            ..markNumber = '2'
            ..invoices.add(
              CountryInvoice(
                documentNo: 'INV2393100',
                customerName: 'EPS COURIERS SERVICES',
                total: 1,
                slips: [SlipTyre(uid: 'CCC', slipNumber: 201)],
              ),
            ),
        ],
      );
      await DatabaseService.insertOrUpdateEntry(Entry(
        id: 'country-same-customer',
        title: 'COUNTRY · HW72JS',
        tags: const ['country'],
        notes: const [],
        attachments: const [],
        loadingSheetTrips: [
          LoadingSheetTrip(
            id: 'trip-same',
            entryId: 'country-same-customer',
            reg: 'HW72JS',
            driverName: '',
            tripId: 'COUNTRY',
            quantityLoaded: 0,
            targetQuantity: 3,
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
      ));
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapTruck('country-same-customer'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      // BOTH INV numbers visible — the count includes both, and now
      // both render (Sir Kiddow, 2026-12-14: same-name INVs were
      // hidden while still counted).
      expect(find.text('INV2392908'), findsOneWidget);
      expect(find.text('INV2393100'), findsOneWidget);
      expect(find.text('0/2'), findsOneWidget);
      expect(find.text('0/1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('MANUAL in the country truck: count dialog + section',
      (tester) async {
    await tester.runAsync(() async {
      await seedTruck();
      await tester.binding.setSurfaceSize(const Size(390, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrapTruck('country-HW72JS'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();

      await tester.tap(find.text('MANUAL'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('MANUAL LOAD'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '4');
      await tester.tap(find.text('START'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.text('0/4'), findsOneWidget);
      // The sheet JSON carries the manual target.
      final entry = await DatabaseService.getEntryById('country-HW72JS');
      final trip = entry!.loadingSheetTrips!.first;
      final sheet = CountryTruckSheet.fromJson(
        jsonDecode(trip.countrySheetJson!) as Map<String, dynamic>,
      );
      expect(sheet.manualTarget, 4);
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

    test('the LEFT column prints what is still to scan', () async {
      final options = CountryLoadPrintOptions(
        reg: 'HW72JS',
        despatchedBy: '',
        receivedBy: '',
        columns: const [
          CountryLoadColumn.customer,
          CountryLoadColumn.loaded,
          CountryLoadColumn.remaining,
        ],
        customerNames: {'EPS COURIERS SERVICES'},
        rows: sampleSheet().rows,
      );
      final bytes = await PdfExportService.generateCountryLoadsPdf(options);
      expect(bytes.length, greaterThan(1000));
    });
  });
}
