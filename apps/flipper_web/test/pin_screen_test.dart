import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flipper_web/features/login/pin_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flipper_web/repositories/auth_repository.dart';
import 'package:mocktail/mocktail.dart';

/// Answers the PIN step like the server: verified, code sent to [destination].
class _PinAcceptingAuth extends Fake implements AuthRepository {
  _PinAcceptingAuth(this.destination);

  final String? destination;

  @override
  String? lastOtpDestination;

  @override
  Future<bool> verifyPin(String pin) async {
    lastOtpDestination = destination;
    return true;
  }
}

void main() {
  group('PinScreen', () {
    testWidgets('renders correctly before PIN verification', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: PinScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.text('PIN'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.byType(FlipperGradientButton), findsOneWidget);
      expect(find.text('SMS / Email'), findsNothing);
      expect(find.text('Authenticator'), findsNothing);
    });

    group('after PIN verification', () {
      testWidgets('renders OTP toggle and defaults to Authenticator', (
        tester,
      ) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: FlipperLocalizationDelegates.delegates,
              supportedLocales: FlipperLocalizationDelegates.supportedLocales,
              home: PinScreen(isPinVerified: true),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Verify your identity'), findsOneWidget);
        expect(find.text('SMS / Email'), findsOneWidget);
        expect(find.text('Authenticator'), findsOneWidget);
        expect(find.text('Authenticator Code'), findsOneWidget);
        expect(find.text('SMS / Email Code'), findsNothing);
      });

      testWidgets('toggles to SMS and updates UI', (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: FlipperLocalizationDelegates.delegates,
              supportedLocales: FlipperLocalizationDelegates.supportedLocales,
              home: PinScreen(isPinVerified: true),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('SMS / Email'));
        await tester.pumpAndSettle();

        expect(find.text('SMS / Email Code'), findsOneWidget);
        expect(find.text('Authenticator Code'), findsNothing);
      });

      testWidgets('toggles back to Authenticator and updates UI', (
        tester,
      ) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: FlipperLocalizationDelegates.delegates,
              supportedLocales: FlipperLocalizationDelegates.supportedLocales,
              home: PinScreen(isPinVerified: true),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('SMS / Email'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Authenticator'));
        await tester.pumpAndSettle();

        expect(find.text('Authenticator Code'), findsOneWidget);
        expect(find.text('SMS / Email Code'), findsNothing);
      });
    });

    group('the code step says where the code went', () {
      Future<void> enterPin(WidgetTester tester, String? destination) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authRepositoryProvider.overrideWithValue(
                _PinAcceptingAuth(destination),
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: FlipperLocalizationDelegates.delegates,
              supportedLocales: FlipperLocalizationDelegates.supportedLocales,
              home: PinScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.enterText(
          find.byKey(const Key('pin_hidden_input')),
          '123456',
        );
        // The full PIN submits itself after the next frame.
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Verify your identity'), findsOneWidget);

        await tester.tap(find.text('SMS / Email'));
        await tester.pumpAndSettle();
      }

      testWidgets('names the masked phone the server sent it to', (
        tester,
      ) async {
        await enterPin(tester, '+250 ••• ••• 456');

        expect(
          find.text('Enter the code sent to +250 ••• ••• 456.'),
          findsOneWidget,
        );
      });

      testWidgets('falls back to the generic line when the reply named none', (
        tester,
      ) async {
        await enterPin(tester, null);

        expect(
          find.text('Enter the code we sent you to continue.'),
          findsOneWidget,
        );
      });
    });
  });
}
