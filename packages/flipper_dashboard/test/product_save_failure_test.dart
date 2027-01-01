import 'package:flipper_analytics/flipper_analytics.dart';
import 'package:flipper_dashboard/features/product_entry/product_save_failure.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/sync/utils/rra_item_telemetry.dart';
import 'package:flipper_services/GlobalLogError.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test --no-pub --dart-define=FLUTTER_TEST_ENV=true test/product_save_failure_test.dart
//
// A product save that RRA did not answer is saved: the screen closes with an
// amber note, never a red error. A real failure is reported as the error
// itself, not as its stack trace.

class _Recorder implements ProductAnalytics {
  final captured = <Object>[];

  @override
  Future<void> captureException(
    Object error, {
    StackTrace? stackTrace,
    Map<String, Object?> properties = const {},
  }) async {
    captured.add(error);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  group('productSaveErrorMessage', () {
    test('RRA not answering says it is saved and will be sent', () {
      expect(
        productSaveErrorMessage(
          l10n,
          RraNotAnsweringException(
            step: 'saveItems',
            itemName: 'Soap',
            resultMsg: 'no reply',
          ),
        ),
        'Saved. RRA is not answering; Flipper will send it automatically.',
      );
    });

    test('other errors keep their messages', () {
      expect(
        productSaveErrorMessage(l10n, Exception('Connection refused')),
        l10n.dpaRraTimeout,
      );
      final refused = RraRegistrationException(
        step: 'saveItems',
        itemName: 'Soap',
        resultCd: '910',
        resultMsg: 'bad item',
      );
      expect(
        productSaveErrorMessage(l10n, refused),
        l10n.dpaRraReportingFailed(
          'RRA saveItems failed for Soap: bad item (910)',
        ),
      );
      expect(
        productSaveErrorMessage(l10n, StateError('disk full')),
        l10n.dpaSaveProductFailed('Bad state: disk full'),
      );
    });
  });

  group('reportProductSaveFailure', () {
    late _Recorder posthog;

    setUp(() {
      GlobalErrorHandler.resetReportTallies();
      posthog = _Recorder();
      GlobalErrorHandler.analyticsOverride = posthog;
    });

    tearDown(() => GlobalErrorHandler.analyticsOverride = null);

    test('reports the error, not its stack trace', () async {
      final error = RraRegistrationException(
        step: 'saveStockItems',
        itemName: 'Soap',
        resultCd: '910',
        resultMsg: 'bad sar',
      );
      reportProductSaveFailure(error, StackTrace.current);
      await Future<void>.delayed(Duration.zero);

      expect(posthog.captured.single, same(error));
      expect(posthog.captured.single, isNot(isA<StackTrace>()));
    });
  });

  group('showProductSavedNotice', () {
    Future<BuildContext> pump(WidgetTester tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates:
              FlipperAppLocalizations.localizationsDelegates,
          supportedLocales: FlipperAppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      return context;
    }

    testWidgets('RRA silent: an amber note, not the success toast', (
      tester,
    ) async {
      final context = await pump(tester);

      showProductSavedNotice(context, rraPending: true, savedText: 'Saved!');
      await tester.pump();

      expect(
        find.text(
          'Saved. RRA is not answering; Flipper will send it automatically.',
        ),
        findsOneWidget,
      );
      expect(find.text('Saved!'), findsNothing);
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a normal save shows the success text', (tester) async {
      final context = await pump(tester);

      showProductSavedNotice(context, rraPending: false, savedText: 'Saved!');
      await tester.pump();

      expect(find.text('Saved!'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('no text when the next screen confirms the save', (
      tester,
    ) async {
      final context = await pump(tester);

      showProductSavedNotice(context, rraPending: false);
      await tester.pump();

      expect(find.byType(SnackBar), findsNothing);
    });
  });
}
