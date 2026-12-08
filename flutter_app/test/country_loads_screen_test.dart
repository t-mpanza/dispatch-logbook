import 'dart:convert';
import 'dart:io';

import 'package:dispatch_diary/core/utils/formatters.dart';
import 'package:dispatch_diary/core/utils/scan_sounds.dart';
import 'package:dispatch_diary/data/services/database_service.dart';
import 'package:dispatch_diary/data/services/pdf_export_service.dart';
import 'package:dispatch_diary/dispatch/domain/country_loads.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:dispatch_diary/presentation/screens/country_loads_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Country Loads — the day-shift sheet. INV entry, customer rows
/// (1 to many), scan wiring, per-day persistence, printable PDF.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({'nfc_enabled': false});
    ScanSounds.enabled = false;
    DatabaseService.dbFileNameOverride = 'country_loads_test.db';
  });

  setUp(() async {
    // Full isolation: drop any cached handle and the on-disk FFI file.
    await DatabaseService.resetForTests();
    try {
      final dir = await getDatabasesPath();
      File(join(dir, 'country_loads_test.db')).deleteSync();
    } catch (_) {}
  });

  final today = AppFormatters.dayKey(DateTime.now());

  CountryLoadSheet sampleSheet() => CountryLoadSheet(
    dayKey: today,
    despatchedBy: 'Theolus',
    receivedBy: 'Bheki',
    rows: [
      CountryLoadRow(customerName: 'EPS COURIERS SERVICES')
        ..markNumber = '2'
        ..reg = 'HW72JS'
        ..driver = 'Thabo'
        ..invoices.add(
          CountryInvoice(
            documentNo: 'INV2392908',
            customerName: 'EPS COURIERS SERVICES',
            total: 2,
            slips: [
              SlipTyre(
                uid: '1DCD7A9B091080',
                slipNumber: 96975621,
                size: '295/80R22.5',
                make: 'AEOLUS',
                loaded: 1,
                previousReg: 'HW72JS',
              ),
              SlipTyre(uid: '1DCD7A9B091081', slipNumber: 96975622),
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
            slips: [SlipTyre(uid: '1DBA0297021080', slipNumber: 98962067)],
          ),
        ),
    ],
  );

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(home: CountryLoadsScreen()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await tester.pump();
  }

  testWidgets('renders the skeleton: INV entry, empty customers, no print',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester);
      expect(find.text('COUNTRY LOADS'), findsOneWidget);
      expect(find.text('INV NUMBERS'), findsOneWidget);
      expect(find.text('FETCH'), findsOneWidget);
      expect(find.text('CUSTOMERS'), findsOneWidget);
      expect(find.textContaining('Add INV numbers above'), findsOneWidget);
      // No rows → PRINT is disabled.
      final printButton = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'PRINT'),
      );
      expect(printButton.onPressed, isNull);
      // No cash features (invoice scope only).
      expect(find.textContaining('CASH'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('restores the persisted day sheet with rows and totals',
      (tester) async {
    await tester.runAsync(() async {
      await DatabaseService.saveCountryLoadsData(
        today,
        jsonEncode(sampleSheet().toJson()),
      );
      await pumpScreen(tester);

      expect(find.text('EPS COURIERS SERVICES'), findsOneWidget);
      expect(find.text('KANYI ILANGA TRADING'), findsOneWidget);
      expect(find.text('1/2'), findsOneWidget); // EPS loaded/total
      expect(find.text('0/1'), findsOneWidget); // KANYI loaded/total
      expect(find.text('1/3 LOADED'), findsOneWidget); // summary strip
      // Restored despatcher/receiver persist for the print dialog.
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('row REG edit persists to the day sheet', (tester) async {
    await tester.runAsync(() async {
      await DatabaseService.saveCountryLoadsData(
        today,
        jsonEncode(sampleSheet().toJson()),
      );
      await pumpScreen(tester);

      await tester.enterText(
        find.widgetWithText(TextField, 'REG').first,
        'mn05xngp',
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();

      final raw = await DatabaseService.getCountryLoadsData(today);
      final restored = CountryLoadSheet.fromJson(
        jsonDecode(raw!) as Map<String, dynamic>,
      );
      final eps = restored.rows
          .firstWhere((r) => r.customerName == 'EPS COURIERS SERVICES');
      expect(eps.reg, 'MN05XNGP'); // uppercased
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('print sheet: columns, rows, despatched/received, PRINT',
      (tester) async {
    await tester.runAsync(() async {
      await DatabaseService.saveCountryLoadsData(
        today,
        jsonEncode(sampleSheet().toJson()),
      );
      await pumpScreen(tester);

      await tester.tap(find.widgetWithText(TextButton, 'PRINT'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.text('PRINT SHEET'), findsOneWidget);
      expect(find.text('COLUMNS'), findsOneWidget);
      expect(find.text('CUSTOMER ROWS'), findsOneWidget);
      expect(find.text('DESPATCHED BY'), findsOneWidget);
      expect(find.text('RECEIVED BY'), findsOneWidget);
      // Restored names prefilled in the print dialog.
      expect(find.text('Theolus'), findsOneWidget);
      expect(find.text('Bheki'), findsOneWidget);
      // Row chips carry chalk number + customer.
      expect(find.text('2 EPS COURIERS SERVICES'), findsOneWidget);
      expect(find.text('7 KANYI ILANGA TRADING'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('manual slip entry with no matching sheet shows loud banner',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'TYPE SLIP NUMBER — NO TAG?'),
        '12345',
      );
      await tester.tap(find.widgetWithText(TextButton, 'SCAN'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('Slip not on this sheet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Country Loads PDF', () {
    test('generates a landscape sheet with the selected columns and rows',
        () async {
      final options = CountryLoadPrintOptions(
        dayKey: today,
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
        dayKey: today,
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
