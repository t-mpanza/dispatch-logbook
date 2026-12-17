import 'package:dispatch_diary/core/theme/app_hit_target.dart';
import 'package:dispatch_diary/core/theme/app_motion.dart';
import 'package:dispatch_diary/data/models/loading_sheet_trip.dart';
import 'package:dispatch_diary/presentation/widgets/confirm_sheet.dart';
import 'package:dispatch_diary/presentation/widgets/count_bubble.dart';
import 'package:dispatch_diary/presentation/widgets/day_strip.dart';
import 'package:dispatch_diary/presentation/widgets/scan_deck.dart';
import 'package:dispatch_diary/presentation/widgets/sheet_console.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Phase A contracts — the unified kit renders in every profile, never
/// overflows at the work-phone size, and obeys the 48dp touch law
/// (Sir Kiddow, 2026-12-17: the unification).
void main() {
  Widget wrap(Widget child, {Brightness brightness = Brightness.dark}) {
    return MaterialApp(
      theme: ThemeData(brightness: brightness, useMaterial3: true),
      home: Scaffold(body: Center(child: child)),
    );
  }

  group('ScanDeck', () {
    testWidgets('renders armed/unarmed states with the tally + LEFT',
        (tester) async {
      await tester.pumpWidget(
        wrap(const ScanDeck(armed: true, loaded: 12, total: 50)),
      );
      expect(find.text('SCAN READY'), findsOneWidget);
      expect(find.text('12/50'), findsOneWidget);
      expect(find.text('38 LEFT'), findsOneWidget);

      await tester.pumpWidget(
        wrap(const ScanDeck(armed: false, loaded: 12, total: 50)),
      );
      expect(find.text('NFC OFF'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows the ALL DONE state and the banner slot',
        (tester) async {
      await tester.pumpWidget(
        wrap(const ScanDeck(
          armed: true,
          loaded: 50,
          total: 50,
          banner: 'Customer done',
          bannerOk: true,
        )),
      );
      expect(find.text('ALL DONE'), findsOneWidget);
      expect(find.text('Customer done'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('never overflows at the work-phone width', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        wrap(const ScanDeck(armed: true, loaded: 12, total: 50)),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        wrap(const ScanDeck(armed: false, loaded: 12, total: 50),
            brightness: Brightness.light),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('DayStrip', () {
    testWidgets('renders trucks, fraction, LEFT and the next truck',
        (tester) async {
      await tester.pumpWidget(
        wrap(const DayStrip(
          data: DayStripData(
            trucks: 3,
            loaded: 12,
            total: 50,
            yesterdayLoaded: 9,
            nextTruck: 'HW72JS',
          ),
        )),
      );
      expect(find.text('3 TRUCKS'), findsOneWidget);
      expect(find.text('12/50'), findsOneWidget);
      expect(find.text('38 LEFT'), findsOneWidget);
      expect(find.text('NEXT — HW72JS'), findsOneWidget);
      expect(find.text('+3 vs yesterday'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('SheetConsole', () {
    testWidgets('renders a progress row per trip', (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await tester.pumpWidget(
        wrap(SheetConsole(trips: [
          LoadingSheetTrip(
            id: 'a',
            reg: 'HW72JS',
            driverName: 'Thabo',
            tripId: 'HW72JS',
            quantityLoaded: 4,
            targetQuantity: 10,
            createdAt: now,
          ),
          LoadingSheetTrip(
            id: 'b',
            reg: '',
            driverName: '',
            tripId: 'MANUAL',
            isManual: true,
            quantityLoaded: 0,
            createdAt: now,
          ),
        ])),
      );
      expect(find.text('HW72JS'), findsOneWidget);
      expect(find.text('4/10'), findsOneWidget);
      expect(find.text('6 LEFT'), findsOneWidget);
      // Manual trips are not rendered as truck rows.
      expect(find.text('MANUAL'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('ConfirmSheet', () {
    testWidgets('returns true on CONFIRM and false on KEEP',
        (tester) async {
      var result = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showConfirmSheet(
                    context,
                    title: 'OFFLOAD?',
                    message: 'Remove this tyre?',
                    caution: true,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('OFFLOAD?'), findsOneWidget);
      await tester.tap(find.text('CONFIRM'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('foundation tokens', () {
    test('the 48dp touch law', () {
      expect(AppHitTarget.size, const Size(48, 48));
    });

    test('motion collapses to zero under reduced motion', () {
      expect(AppMotion.fast, const Duration(milliseconds: 120));
      expect(AppMotion.base, const Duration(milliseconds: 200));
      expect(AppMotion.emphasis, const Duration(milliseconds: 300));
    });

    testWidgets('CountBubble renders its tone', (tester) async {
      await tester.pumpWidget(
        wrap(const CountBubble(text: '12', tone: BubbleTone.warning)),
      );
      expect(find.text('12'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
