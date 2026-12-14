import 'package:dispatch_diary/core/theme/app_colors.dart';
import 'package:dispatch_diary/core/theme/app_spacing.dart';
import 'package:dispatch_diary/dispatch/models/slip_tyre.dart';
import 'package:dispatch_diary/presentation/widgets/tyre_block.dart';
import 'package:dispatch_diary/presentation/widgets/ui_kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The unified kit — every component renders its contract and adapts to
/// both brightnesses (Sir Kiddow, 2026-12-10: the unification).
void main() {
  Widget wrap(Widget child, {Brightness brightness = Brightness.dark}) {
    return MaterialApp(
      theme: AppThemeProxy.theme(brightness),
      home: Scaffold(body: Center(child: child)),
    );
  }

  group('ProgressPill', () {
    testWidgets('renders the fraction and the LEFT tail', (tester) async {
      await tester.pumpWidget(
        wrap(const SizedBox(width: 260, child: ProgressPill(loaded: 1, total: 3, showLeft: true))),
      );
      expect(find.text('1/3'), findsOneWidget);
      expect(find.text('2 LEFT'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('never overflows at phone width', (tester) async {
      await tester.pumpWidget(
        wrap(const SizedBox(width: 120, child: ProgressPill(loaded: 1, total: 3, showLeft: true))),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('BannerStrip', () {
    testWidgets('renders ok and error tones', (tester) async {
      await tester.pumpWidget(
        wrap(const Column(
          children: [
            BannerStrip(message: 'LOADED', ok: true),
            BannerStrip(message: 'Connection failed', ok: false),
          ],
        )),
      );
      expect(find.text('LOADED'), findsOneWidget);
      expect(find.text('Connection failed'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('TyreBlock', () {
    final tyre = SlipTyre(
      uid: 'AAA',
      slipNumber: 96975621,
      size: '295/80R22.5',
      make: 'AEOLUS',
      pattern: 'M90L',
      serial: '2608E105',
    );

    testWidgets('slip number is the headline; size · make · pattern under it',
        (tester) async {
      await tester.pumpWidget(wrap(TyreBlock(tyre: tyre)));
      expect(find.text('96975621'), findsOneWidget);
      expect(find.text('295/80R22.5 · M90L · AEOLUS'), findsOneWidget);
      expect(find.text('2608E105'), findsOneWidget);
      expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('loaded state shows the check and green treatment',
        (tester) async {
      await tester.pumpWidget(wrap(TyreBlock(tyre: tyre, loaded: true)));
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SCRAP flag on the block — dump and DUD codes',
        (tester) async {
      await tester.pumpWidget(wrap(TyreBlock(
        tyre: SlipTyre(uid: 'S1', slipNumber: 11, serial: 'DUD-77'),
      )));
      expect(find.text('SCRAP'), findsOneWidget);
      expect(find.text('CLAIM'), findsNothing);
      await tester.pumpWidget(wrap(TyreBlock(
        tyre: SlipTyre(uid: 'S2', slipNumber: 12, dump: 1),
      )));
      expect(find.text('SCRAP'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CLAIM flag — dudclaim/dudcla codes and the job field',
        (tester) async {
      await tester.pumpWidget(wrap(TyreBlock(
        tyre: SlipTyre(uid: 'C1', slipNumber: 13, serial: 'DUDCLA 2608E105'),
      )));
      expect(find.text('CLAIM'), findsOneWidget);
      // A claim is NOT a scrap (Sir Kiddow, 2026-12-14).
      expect(find.text('SCRAP'), findsNothing);
      await tester.pumpWidget(wrap(TyreBlock(
        tyre: SlipTyre(uid: 'C2', slipNumber: 14, job: 'CLAIM'),
      )));
      expect(find.text('CLAIM'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders in light mode without crashing', (tester) async {
      await tester.pumpWidget(
        wrap(TyreBlock(tyre: tyre), brightness: Brightness.light),
      );
      expect(find.text('96975621'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('CountBadge', () {
    testWidgets('renders label with tone', (tester) async {
      await tester.pumpWidget(
        wrap(const CountBadge(label: 'ALL DONE', tone: PillTone.success)),
      );
      expect(find.text('ALL DONE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('AppSpacing scale', () {
    test('is a sane 4-pt rhythm', () {
      expect(AppSpacing.xs, 8);
      expect(AppSpacing.sm, 12);
      expect(AppSpacing.md, 16);
      expect(AppSpacing.radiusCard, const BorderRadius.all(Radius.circular(16)));
    });
  });
}

/// Test seam — the app's ThemeData without importing the full builder.
abstract final class AppThemeProxy {
  static ThemeData theme(Brightness brightness) {
    final base = ThemeData(brightness: brightness, useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: brightness == Brightness.dark
          ? AppColors.background
          : AppColors.lightBackground,
      textTheme: base.textTheme,
    );
  }
}
