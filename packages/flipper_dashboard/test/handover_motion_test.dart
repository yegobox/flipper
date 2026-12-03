// Motion on the handover screens: numbers roll, codes swap without a blend,
// text rises in after a check pop, and all of it stands still when the
// phone asks for reduced motion.
//
// Run from `flipper/packages/flipper_dashboard`:
//   flutter test test/handover_motion_test.dart --dart-define=FLUTTER_TEST_ENV=true

import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_motion.dart';
import 'package:flipper_models/sync/utils/transfer_handover.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child, {bool still = false}) => MaterialApp(
  localizationsDelegates: FlipperLocalizationDelegates.delegates,
  supportedLocales: FlipperLocalizationDelegates.supportedLocales,
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Scaffold(body: Center(child: child)),
  ),
);

const _style = TextStyle(fontSize: 24);

double _offsetY(WidgetTester tester, String text) {
  final slide = tester.widget<SlideTransition>(
    find
        .ancestor(of: find.text(text), matching: find.byType(SlideTransition))
        .first,
  );
  return slide.position.value.dy;
}

void main() {
  group('HandoverRollingNumber', () {
    testWidgets('a bigger number comes from below, the old one leaves up', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(const HandoverRollingNumber(4, style: _style)),
      );
      await tester.pumpWidget(
        _host(const HandoverRollingNumber(5, style: _style)),
      );
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.text('4'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(_offsetY(tester, '5'), greaterThan(0));
      expect(_offsetY(tester, '4'), lessThan(0));

      await tester.pumpAndSettle();
      expect(find.text('4'), findsNothing);
      expect(find.text('5'), findsOneWidget);
    });

    testWidgets('a smaller number comes from above', (tester) async {
      await tester.pumpWidget(
        _host(const HandoverRollingNumber(5, style: _style)),
      );
      await tester.pumpWidget(
        _host(const HandoverRollingNumber(4, style: _style)),
      );
      await tester.pump(const Duration(milliseconds: 150));

      expect(_offsetY(tester, '4'), lessThan(0));
      expect(_offsetY(tester, '5'), greaterThan(0));
      await tester.pumpAndSettle();
    });

    testWidgets('reduced motion swaps the number at once', (tester) async {
      await tester.pumpWidget(
        _host(const HandoverRollingNumber(4, style: _style), still: true),
      );
      await tester.pumpWidget(
        _host(const HandoverRollingNumber(5, style: _style), still: true),
      );

      expect(find.text('4'), findsNothing);
      expect(find.text('5'), findsOneWidget);
      expect(find.byType(AnimatedSwitcher), findsNothing);
    });
  });

  group('HandoverSwap', () {
    testWidgets('the old child is gone before the new one shows', (
      tester,
    ) async {
      Widget swap(String t) =>
          _host(HandoverSwap(fromScale: 0.9, child: Text(t, key: ValueKey(t))));
      await tester.pumpWidget(swap('a'));
      await tester.pumpWidget(swap('b'));

      double opacity(String t) => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.text(t),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;

      // A third of the way: the old one is fading, the new one not yet in.
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity('a'), greaterThan(0));
      expect(opacity('b'), 0);

      // Past halfway: the old one is gone, the new one arriving.
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity('a'), 0);
      expect(opacity('b'), greaterThan(0));
      final scale = tester.widget<ScaleTransition>(
        find
            .ancestor(
              of: find.text('b'),
              matching: find.byType(ScaleTransition),
            )
            .first,
      );
      expect(scale.scale.value, lessThan(1));

      await tester.pumpAndSettle();
      expect(find.text('a'), findsNothing);
      expect(find.text('b'), findsOneWidget);
    });

    testWidgets('reduced motion shows the child plainly', (tester) async {
      await tester.pumpWidget(
        _host(
          const HandoverSwap(child: Text('a', key: ValueKey('a'))),
          still: true,
        ),
      );
      expect(find.byType(AnimatedSwitcher), findsNothing);
      expect(find.text('a'), findsOneWidget);
    });
  });

  group('HandoverRiseIn', () {
    double opacity(WidgetTester tester) => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text('hi'),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;

    testWidgets('waits for its delay, then rises in', (tester) async {
      await tester.pumpWidget(
        _host(
          const HandoverRiseIn(
            delay: Duration(milliseconds: 200),
            child: Text('hi'),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(opacity(tester), 0);

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 200));
      expect(opacity(tester), greaterThan(0));

      await tester.pumpAndSettle();
      expect(opacity(tester), 1);
    });

    testWidgets('no delay starts at once', (tester) async {
      await tester.pumpWidget(_host(const HandoverRiseIn(child: Text('hi'))));
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity(tester), greaterThan(0));
      await tester.pumpAndSettle();
    });

    testWidgets('leaving mid-delay leaves nothing running', (tester) async {
      await tester.pumpWidget(
        _host(
          const HandoverRiseIn(delay: Duration(seconds: 1), child: Text('hi')),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(_host(const SizedBox()));
      await tester.pumpAndSettle();
      expect(find.text('hi'), findsNothing);
    });

    testWidgets('a settle waits through the delay', (tester) async {
      await tester.pumpWidget(
        _host(
          const HandoverRiseIn(
            delay: Duration(milliseconds: 300),
            child: Text('hi'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(opacity(tester), 1);
    });

    testWidgets('reduced motion shows it at once', (tester) async {
      await tester.pumpWidget(
        _host(
          const HandoverRiseIn(
            delay: Duration(milliseconds: 500),
            child: Text('hi'),
          ),
          still: true,
        ),
      );
      expect(opacity(tester), 1);
    });

    test('the cascade is capped', () {
      expect(HandoverRiseIn.stagger(0), Duration.zero);
      expect(HandoverRiseIn.stagger(2), const Duration(milliseconds: 90));
      expect(HandoverRiseIn.stagger(40), HandoverRiseIn.stagger(6));
    });
  });

  group('HandoverCheckBadge', () {
    testWidgets('a ring leaves the badge as it lands, then goes', (
      tester,
    ) async {
      await tester.pumpWidget(_host(const HandoverCheckBadge()));
      await tester.pump(const Duration(milliseconds: 120));

      final ring = find.descendant(
        of: find.byType(HandoverCheckBadge),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).border != null,
        ),
      );
      expect(ring, findsOneWidget);
      // The ring visibly grows past the badge (not clamped to its size).
      final badge = tester.getRect(find.byType(HandoverCheckBadge));
      final grown = tester.getRect(ring);
      expect(grown.width, greaterThan(badge.width * 1.2));
      expect(grown.center.dx, closeTo(badge.center.dx, 0.5));

      await tester.pumpAndSettle();
      expect(ring, findsNothing);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    });
  });

  group('DeliveryStagePill', () {
    testWidgets('eases into the next stage', (tester) async {
      await tester.pumpWidget(
        _host(const DeliveryStagePill(stage: DeliveryStage.readyToPickUp)),
      );
      await tester.pumpWidget(
        _host(const DeliveryStagePill(stage: DeliveryStage.onTheWay)),
      );
      expect(find.byType(AnimatedContainer), findsNWidgets(2));
      await tester.pumpAndSettle();
    });

    testWidgets('reduced motion changes it at once', (tester) async {
      await tester.pumpWidget(
        _host(
          const DeliveryStagePill(stage: DeliveryStage.delivered),
          still: true,
        ),
      );
      final box = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer).first,
      );
      expect(box.duration, Duration.zero);
    });
  });
}
