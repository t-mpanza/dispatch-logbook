import 'package:dispatch_diary/core/utils/scan_sounds.dart';
import 'package:dispatch_diary/core/utils/formatters.dart';
import 'package:dispatch_diary/data/models/entry.dart';
import 'package:dispatch_diary/data/models/loading_sheet_trip.dart';
import 'package:dispatch_diary/data/repositories/entry_repository.dart';
import 'package:dispatch_diary/data/services/database_service.dart';
import 'package:dispatch_diary/data/models/ibt_manifest.dart';
import 'package:dispatch_diary/dispatch/domain/document_number.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:dispatch_diary/presentation/screens/truck_screen.dart';
import 'package:dispatch_diary/presentation/entry_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The Flutter truck screen, built to the reviewed prototype — invoice
/// scope, accordion organization, silent truck-level routing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({'nfc_enabled': false});
    ScanSounds.enabled = false;
    DatabaseService.dbFileNameOverride = 'truck_screen_test.db';
  });

  StagedDoc dibtDoc() => StagedDoc(
        stream: DocumentStream.dibt,
        documentNo: 'DIBT0179154',
        customer: 'EPS COURIERS SERVICES',
        slips: const [
          SlipTyre(
            uid: '1D0DF19A091080',
            slipNumber: 96962259,
            serial: '2608E105',
            make: 'GOOD YEAR',
            pattern: 'M90L',
          ),
          SlipTyre(
            uid: '1D6D0297021080',
            slipNumber: 98962056,
            serial: 'DUD - DAMAGE BELT',
            make: 'BISON',
            pattern: 'MM1',
            loaded: 1,
            rejectAccepted: 2,
          ),
        ],
      );

  StagedDoc ibtDoc() => StagedDoc(
        stream: DocumentStream.ibt,
        documentNo: 'IBT122773',
        lines: const [
          IbtLineItem(
            id: 'IBT122773_line_0',
            description: '315/80R22.5 M90L STOCK RETREAD',
            rcsCode: 'RCS317',
            sizeId: 70,
            rubberId: 36,
            targetTotal: 83,
            loadedQuantity: 4,
          ),
        ],
      );

  Future<void> pumpScreen(
    WidgetTester tester, {
    List<StagedDoc> docs = const [],
    String? entryId,
  }) async {
    await tester.binding.setSurfaceSize(const Size(900, 2800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ChangeNotifierProvider<EntryRepository>(
      create: (_) => EntryRepository(),
      child: MaterialApp(
        home: TruckScreen(initialDocs: docs, entryId: entryId),
      ),
    ));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await tester.pump();
  }

  test('an IBT riding with INV docs is NOT a stocks entry (Sir Kiddow 2026-12-10)',
      () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final mixed = Entry(
      id: 'mixed',
      title: 'TRUCK',
      tags: const ['truck'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [
        LoadingSheetTrip(
          id: 't1',
          reg: 'HW72JS',
          driverName: '',
          tripId: 'TRUCK',
          quantityLoaded: 1,
          createdAt: now,
          ibtDocuments: const [
            IbtDocument(documentNo: 'IBT122773', total: 10, lineItems: []),
          ],
          manifestJson: '[{"stream":"inv","documentNo":"INV2392908",'
              '"customer":"EPS","slips":[]}]',
        ),
      ],
      createdAt: now,
      updatedAt: now,
      dayKey: '2026-12-10',
      monthKey: '2026-12',
      yearKey: '2026',
    );
    expect(isStocksEntry(mixed), isFalse);
    expect(isStandaloneTripEntry(mixed), isTrue);

    final pureStocks = Entry(
      id: 'stocks',
      title: 'STOCKS 1',
      tags: const ['stocks'],
      notes: const [],
      attachments: const [],
      loadingSheetTrips: [
        LoadingSheetTrip(
          id: 't2',
          reg: 'MN05XNGP',
          driverName: '',
          tripId: 'STOCKS 1',
          quantityLoaded: 0,
          createdAt: now,
          ibtDocuments: const [
            IbtDocument(documentNo: 'IBT122773', total: 10, lineItems: []),
          ],
        ),
      ],
      createdAt: now,
      updatedAt: now,
      dayKey: '2026-12-10',
      monthKey: '2026-12',
      yearKey: '2026',
    );
    expect(isStocksEntry(pureStocks), isTrue);
  });

  testWidgets('MANUAL block: count dialog creates a 0/N section',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester);
      await tester.tap(find.text('MANUAL'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('MANUAL LOAD'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '5');
      await tester.tap(find.text('START'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      // The manual document section exists with its target count and the
      // ON/OFF toggle (Sir Kiddow, 2026-12-11).
      expect(find.text('MANUAL'), findsWidgets);
      expect(find.text('0/5'), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('renders the truck screen skeleton (invoice scope, no cash)',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester);
      expect(find.textContaining('LEFT'), findsWidgets);
      expect(find.text('STAGE DOCUMENTS'), findsOneWidget);
      expect(find.text('SCAN'), findsWidgets);
      expect(find.textContaining('No documents staged'), findsOneWidget);
      // REG empty by default → the guard warning is visible.
      expect(
        find.textContaining('No REG set — tap the header'),
        findsOneWidget,
      );
      // Invoice scope: no cash affordances.
      expect(find.textContaining('CASH'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('staged docs: closed accordions, customer on header, blocks inside',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester, docs: [dibtDoc(), ibtDoc()]);

      // Accordions CLOSED by default — organization per the prototype.
      // The number also appears as a RECENT chip; the header is the last.
      expect(find.text('DIBT0179154'), findsWidgets);
      expect(find.text('EPS COURIERS SERVICES'), findsOneWidget);
      expect(find.text('96962259'), findsNothing);

      await tester.tap(find.text('DIBT0179154').last);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();

      expect(find.text('96962259'), findsWidgets); // slip headline
      expect(find.text('2608E105'), findsOneWidget);
      // SLIP NUMBER is the #1 line (Sir Kiddow, 2026-12-11); size ·
      // make · pattern sits under it.
      expect(find.text('M90L · GOOD YEAR'), findsOneWidget);
      // Reject tyre carries the SCRAP flag on the block (Sir Kiddow,
      // 2026-12-14: no block assumes a tyre is clean).
      expect(find.text('SCRAP'), findsOneWidget);
      expect(find.text('REMOVE DOCUMENT'), findsWidgets);
      // IBT section is lines, not blocks.
      await tester.tap(find.text('IBT122773').last);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text('RCS317 · capacity 83'), findsOneWidget);
      // 4/83 appears in the accordion header AND the line row.
      expect(find.text('4/83'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('remove document from inside the accordion', (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester, docs: [dibtDoc()]);
      await tester.tap(find.text('DIBT0179154').last);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      await tester.tap(find.text('REMOVE DOCUMENT').first);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      await tester.tap(find.text('REMOVE').last);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      // The number may remain only as a historical RECENT chip.
      expect(find.text('REMOVE DOCUMENT'), findsNothing);
      expect(find.textContaining('No documents staged'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('manual field suggests on the LAST 4 DIGITS — unscanned first',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester, docs: [dibtDoc()]);
      await tester.tap(find.text('DIBT0179154').last);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();

      // The last 4 digits of 96962259 — no full slip number.
      await tester.enterText(
        find.widgetWithText(TextField, 'TYPE SLIP NUMBER — NO TAG?'),
        '2259',
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();

      // The unscanned tyre (96962259) is suggested; the scanned one
      // (98962056) does not match the suffix.
      expect(find.textContaining('96962259 ·'), findsWidgets);
      expect(find.textContaining('98962056 ·'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('PERSISTENCE: truck survives restart and feeds the day sheet',
      (tester) async {
    await tester.runAsync(() async {
      // Open with staged docs, set the truck details → entry is created.
      await pumpScreen(tester, docs: [dibtDoc()]);
      await tester.tap(find.text('TRUCK'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      await tester.enterText(
        find.widgetWithText(TextField, 'REG NUMBER'),
        'HW72JS',
      );
      final saveButton = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('SAVE'),
          matching: find.byType(FilledButton),
        ),
      );
      saveButton.onPressed!();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      // The truck entry exists, tagged truck, with the trip carrying the
      // manifest and the tally.
      final today = AppFormatters.dayKey(DateTime.now());
      final entries = await DatabaseService.getEntriesByDay(today);
      final truckEntry = entries
          .where((e) => e.tags.any((t) => t.toLowerCase() == 'truck'))
          .toList();
      expect(truckEntry, isNotEmpty);
      final entry = truckEntry.first;
      expect(entry.tags, contains('truck'));
      final trip = entry.loadingSheetTrips!.first;
      expect(trip.reg, 'HW72JS');
      expect(trip.quantityLoaded, 1); // the one loaded tyre in the fixture
      expect(trip.manifestJson, isNotNull);

      // Re-open — the session restores from the entry.
      await pumpScreen(tester, docs: const [], entryId: entry.id);
      expect(find.text('DIBT0179154'), findsWidgets);
      expect(find.text('EPS COURIERS SERVICES'), findsOneWidget);
      // Header + banner both carry the REG.
      expect(find.textContaining('HW72JS'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('CRUD: tapping a tyre block runs the load path (no dead UI)',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester, docs: [dibtDoc()]);
      await tester.tap(find.text('DIBT0179154').last);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();

      // Tap the unscanned block — with no network the operator lookup
      // fails loudly; the flow must never hang or silently no-op.
      await tester.tap(find.text('96962259'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();

      // Either the LOAD confirm (dialog) or the loud operator banner —
      // both prove the tap is wired.
      // Offline, the operator lookup fails loudly — the loud banner is
      // the proof the tap is wired (never a silent no-op).
      final dialog = find.text('LOAD TYRE');
      final banner = find.textContaining('Connection failed');
      expect(dialog.evaluate().isNotEmpty || banner.evaluate().isNotEmpty,
          isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('truck details sheet edits REG and clears the guard',
      (tester) async {
    await tester.runAsync(() async {
      await pumpScreen(tester);
      await tester.tap(find.text('TRUCK'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text('TRUCK DETAILS'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'REG NUMBER'),
        'HW72JS',
      );
      final saveButton = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('SAVE'),
          matching: find.byType(FilledButton),
        ),
      );
      saveButton.onPressed!();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.textContaining('HW72JS'), findsWidgets);
      expect(find.textContaining('No REG set'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
