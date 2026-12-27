import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flipper_web/features/login/signup_view.dart';
import 'package:flipper_web/features/login/signup_providers.dart';
import 'package:flipper_web/repositories/signup_repository.dart';
import 'package:flipper_web/models/business_type.dart';

import '../../helpers/books_message.dart';
import '../../helpers/fake_product_analytics.dart';

// Mock repository for testing
class MockSignupRepository extends SignupRepository {
  MockSignupRepository() : super(analytics: FakeProductAnalytics());

  bool checkUsernameResult = true;
  Map<String, dynamic> registerUserResult = {};
  String? errorMessage;

  List<String> checkedUsernames = [];
  List<RegisteredUser> registeredUsers = [];

  @override
  Future<bool> checkUsernameAvailability(String username) async {
    checkedUsernames.add(username);
    if (errorMessage != null) {
      throw Exception(errorMessage);
    }
    return checkUsernameResult;
  }

  @override
  Future<Map<String, dynamic>> registerBusiness({
    required String username,
    required String fullName,
    required String businessTypeId,
    required String tinNumber,
    required String country,
    String? phoneNumber,
    Object? userId,
  }) async {
    registeredUsers.add(
      RegisteredUser(
        username: username,
        fullName: fullName,
        businessTypeId: businessTypeId,
        tinNumber: tinNumber,
        country: country,
        phoneNumber: phoneNumber,
        userId: userId,
      ),
    );

    if (errorMessage != null) {
      throw Exception(errorMessage);
    }
    return registerUserResult;
  }
}

class RegisteredUser {
  final String username;
  final String fullName;
  final String businessTypeId;
  final String tinNumber;
  final String country;
  final String? phoneNumber;
  final Object? userId;

  RegisteredUser({
    required this.username,
    required this.fullName,
    required this.businessTypeId,
    required this.tinNumber,
    required this.country,
    this.phoneNumber,
    this.userId,
  });
}

// Custom test wrapper that provides the overriden providers
class TestWrapper extends StatelessWidget {
  final Widget child;
  final MockSignupRepository mockRepository;

  const TestWrapper({
    super.key,
    required this.child,
    required this.mockRepository,
  });

  @override
  Widget build(BuildContext context) {
    // Use a MediaQuery to set a specific size for testing
    // Make sure it's narrow enough to trigger the mobile layout
    return ProviderScope(
      overrides: [
        signupRepositoryProvider.overrideWithValue(mockRepository),
        businessTypesProvider.overrideWithValue([
          BusinessType(id: '1', typeName: 'Flipper Retailer'),
          BusinessType(id: '2', typeName: 'Individual'),
        ]),
        countriesProvider.overrideWithValue(['Rwanda', 'Kenya', 'Uganda']),
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        // Use a test-appropriate theme to avoid layout issues
        theme: ThemeData(
          visualDensity: VisualDensity.compact,
          inputDecorationTheme: const InputDecorationTheme(
            // Reduce content padding to avoid overflow
            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            isDense: true,
          ),
        ),
        home: MediaQuery(
          // Set a narrow screen size to ensure mobile layout
          data: const MediaQueryData(
            size: Size(
              700,
              1000,
            ), // Width less than 768 to trigger mobile layout
            devicePixelRatio: 1.0,
            padding: EdgeInsets.zero,
          ),
          child: Scaffold(body: child),
        ),
      ),
    );
  }
}

/// A form that is already complete and verified, whose submit succeeds
/// without a network, so a test can drive what happens after signup.
class _CompletedSignupForm extends SignupForm {
  _CompletedSignupForm(this.businessType, {this.succeeds = true});

  final BusinessType businessType;
  final bool succeeds;

  @override
  SignupFormState build() => SignupFormState(
    username: 'newshop',
    fullName: 'New Shop',
    businessType: businessType,
    tinNumber: '123456789',
    phoneNumber: '+250788123456',
    verifiedContact: '+250788123456',
    isUsernameAvailable: true,
  );

  @override
  Future<bool> submitForm() async => succeeds;
}

void main() {
  late MockSignupRepository mockRepository;

  setUp(() {
    mockRepository = MockSignupRepository();
    // Make sure we have a binding instance
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  group('SignupView UI', () {
    testWidgets('shows validation errors when submitting empty form', (
      tester,
    ) async {
      // Set a narrower surface size to ensure mobile layout
      await tester.binding.setSurfaceSize(const Size(700, 1000));

      // Build the signup view with a larger test surface
      await tester.pumpWidget(
        TestWrapper(mockRepository: mockRepository, child: const SignupView()),
      );

      // Force validation by calling validate on the form without submitting
      // This is more reliable in tests than tapping the submit button
      tester.state<FormState>(find.byType(Form)).validate();
      await tester.pump();

      // Check for validation error messages
      expect(find.text('Username is required'), findsOneWidget);
      expect(find.text('Full name is required'), findsOneWidget);
      expect(find.text('Please select a business type'), findsOneWidget);
      expect(find.text('TIN number is required'), findsOneWidget);
    });
  });

  group('Username availability', () {
    testWidgets('shows availability indicators when typing username', (
      tester,
    ) async {
      // Set a narrower surface size to ensure mobile layout
      await tester.binding.setSurfaceSize(const Size(700, 1000));

      // Configure mock repository
      mockRepository.checkUsernameResult = true;

      // Build the signup view
      await tester.pumpWidget(
        TestWrapper(mockRepository: mockRepository, child: const SignupView()),
      );

      // Find username field - usually the first text field
      // Enter a username
      await tester.enterText(find.byType(TextFormField).first, 'test_user');
      await tester.pumpAndSettle();

      // Wait for the debounce timer
      await tester.pump(const Duration(milliseconds: 600));

      // Now check that the repository was called
      expect(mockRepository.checkedUsernames, contains('test_user'));

      // Check for the availability icon (green check)
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
    });

    testWidgets('shows unavailable indicator when username is taken', (
      tester,
    ) async {
      // Set a narrower surface size to ensure mobile layout
      await tester.binding.setSurfaceSize(const Size(700, 1000));

      // Configure mock repository
      mockRepository.checkUsernameResult = false;

      // Build the signup view
      await tester.pumpWidget(
        TestWrapper(mockRepository: mockRepository, child: const SignupView()),
      );

      // Enter a username
      await tester.enterText(find.byType(TextFormField).first, 'taken_user');
      await tester.pumpAndSettle();

      // Wait for the debounce timer
      await tester.pump(const Duration(milliseconds: 600));

      // Now check that the repository was called
      expect(mockRepository.checkedUsernames, contains('taken_user'));

      // Check for the unavailability icon (red x)
      expect(find.byIcon(Icons.cancel), findsOneWidget);
    });
  });

  group('Country field', () {
    /// Same overrides as [TestWrapper], but through a container the test can
    /// read the form state out of.
    ProviderContainer containerWith(MockSignupRepository repository) {
      return ProviderContainer(
        overrides: [
          signupRepositoryProvider.overrideWithValue(repository),
          businessTypesProvider.overrideWithValue([
            BusinessType(id: '1', typeName: 'Flipper Retailer'),
            BusinessType(id: '2', typeName: 'Individual'),
          ]),
          countriesProvider.overrideWithValue(['Rwanda', 'Kenya', 'Uganda']),
        ],
      );
    }

    Future<ProviderContainer> pumpSignup(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(700, 1000));
      final container = containerWith(mockRepository);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: Scaffold(body: const SignupView()),
          ),
        ),
      );
      return container;
    }

    Finder countryField() => find.descendant(
      of: find.byType(Autocomplete<String>),
      matching: find.byType(TextFormField),
    );

    testWidgets('a country typed in full is the country that gets submitted', (
      tester,
    ) async {
      final container = await pumpSignup(tester);
      expect(container.read(signupFormProvider).country, 'Rwanda');

      // Typing the name without ever tapping the suggestion used to leave the
      // notifier on Rwanda, and the form submits what the notifier holds — so
      // signup went out with the wrong dial code and currency.
      await tester.enterText(countryField(), 'Kenya');
      await tester.pump();

      expect(container.read(signupFormProvider).country, 'Kenya');
    });

    testWidgets('a half-typed country changes nothing', (tester) async {
      final container = await pumpSignup(tester);

      await tester.enterText(countryField(), 'Ken');
      await tester.pump();

      expect(container.read(signupFormProvider).country, 'Rwanda');
    });
  });

  group('After a successful signup', () {
    final retailer = BusinessType(id: '1', typeName: 'Flipper Retailer');
    late List<MethodCall> launched;

    setUp(() {
      launched = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/url_launcher'),
            (call) async {
              launched.add(call);
              return true;
            },
          );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/url_launcher'),
            null,
          );
    });

    /// Opens the signup screen on top of a home page, the way the sign-in
    /// screen opens it, so the view can leave once signup succeeds.
    Future<FlipperAppLocalizations> pumpSignup(
      WidgetTester tester, {
      bool succeeds = true,
    }) async {
      await tester.binding.setSurfaceSize(const Size(700, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            signupRepositoryProvider.overrideWithValue(mockRepository),
            signupFormProvider.overrideWith(
              () => _CompletedSignupForm(retailer, succeeds: succeeds),
            ),
            businessTypesProvider.overrideWithValue([retailer]),
            countriesProvider.overrideWithValue(['Rwanda', 'Kenya', 'Uganda']),
          ],
          child: MaterialApp(
            localizationsDelegates: FlipperLocalizationDelegates.delegates,
            supportedLocales: FlipperLocalizationDelegates.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: SignupView()),
                    ),
                  ),
                  child: const Text('open signup'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open signup'));
      await tester.pumpAndSettle();
      final l10n = tester.element(find.byType(SignupView)).flipperL10n;
      await tester.tap(find.text(l10n.createAccount));
      await tester.pumpAndSettle();
      return l10n;
    }

    testWidgets('the account-created message waits for the get-the-app '
        'dialog and outlives a long look at it', (tester) async {
      final l10n = await pumpSignup(tester);

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(l10n.webSignupAccountCreated), findsNothing);

      // Longer than the snackbar's own 4 seconds: shown before the dialog,
      // it would have expired by now.
      await tester.pump(const Duration(seconds: 6));
      expect(find.text(l10n.webSignupAccountCreated), findsNothing);

      await tester.tap(find.text(l10n.signIn));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SignupView), findsNothing);
      expect(find.text(l10n.webSignupAccountCreated), findsOneWidget);
    });

    testWidgets('a signup that fails says so and stays on the form', (
      tester,
    ) async {
      final l10n = await pumpSignup(tester, succeeds: false);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SignupView), findsOneWidget);
      expectMessage(
        tester,
        l10n.webSignupFailedTryAgain,
        tone: FlipperMessageTone.error,
      );
    });

    testWidgets('the dialog opens the Play Store and Microsoft Store', (
      tester,
    ) async {
      final l10n = await pumpSignup(tester);

      await tester.tap(find.text(l10n.webHomeNativePlay));
      await tester.pump();
      await tester.tap(find.text(l10n.webHomeNativeWindows));
      await tester.pump();

      final urls = launched
          .where((call) => call.method == 'launch')
          .map((call) => (call.arguments as Map)['url'])
          .toList();
      expect(urls, [
        'https://play.google.com/store/apps/details?id=rw.flipper',
        'https://apps.microsoft.com/detail/9pg12jb1wrgz',
      ]);
      // Opening a store leaves the dialog up until the user signs in.
      expect(find.byType(AlertDialog), findsOneWidget);
    });
  });
}
