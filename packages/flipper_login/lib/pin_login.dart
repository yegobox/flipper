import 'dart:async';

import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_login/login_semantics.dart';
import 'package:flipper_login/mfa_provider.dart';
import 'package:flipper_mfa/flipper_mfa.dart';
import 'package:flipper_login/pin_login_brand_panel.dart';
import 'package:flipper_login/pin_login_error_text.dart';
import 'package:flipper_login/pin_login_signin_motion.dart';
import 'package:flipper_login/pin_login_signin_widgets.dart';
import 'package:flipper_login/signin_tokens.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/helperModels/pin.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/GlobalLogError.dart';
import 'package:flipper_services/Miscellaneous.dart';
import 'package:flipper_services/app_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flipper_login/pin_login_optimistic_signin.dart';
import 'package:flipper_login/pin_otp_request.dart';
import 'package:flipper_models/helpers/otp_destination.dart';
import 'package:flipper_login/pin_login_signin_text.dart';
import 'package:stacked/stacked.dart';
import 'package:stacked_services/stacked_services.dart';

enum AuthMethod { authenticator, sms }

/// Cold Ditto init + Firebase + business setup can exceed 3 minutes on desktop.
const Duration _kLoginPipelineTimeout = Duration(seconds: 300);

class PinLogin extends StatefulWidget {
  PinLogin({Key? key}) : super(key: key);

  @override
  State<PinLogin> createState() => _PinLoginState();
}

class _PinLoginState extends State<PinLogin>
    with CoreMiscellaneous, TickerProviderStateMixin {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _otpController = TextEditingController();
  final FocusNode _pinFocusNode = FocusNode();
  final FocusNode _otpFocusNode = FocusNode();

  /// Flutter on Windows does not raise the touch keyboard for the hidden PIN
  /// field, so a touch screen register gets the on-screen keypad from its
  /// first touch on. Static so it stays up when the PIN screen comes back
  /// after a logout.
  static bool _touchInputSeen = false;

  bool _isProcessing = false;
  bool _isDone = false;
  bool _showPinDigits = false;
  bool _hasError = false;
  String _errorMessage = '';
  bool _showOtpField = false;
  Pin? _localPin;

  /// The PIN record looked up during the PIN step, for the PIN in
  /// [_pinRecordFor]. Code submit reuses it instead of a second server lookup.
  Future<IPin?>? _pinRecordFuture;
  String? _pinRecordFor;

  /// Masked phone or email the code went to (from the code request's reply).
  String? _otpDestination;

  AuthMethod _authMethod = AuthMethod.authenticator;
  final MfaProvider _mfa = const MfaProvider();
  Future<void>? _qrLoginTeardown;

  late AnimationController _fadeController;
  late AnimationController _shakeController;
  late AnimationController _errorBlinkController;
  late Animation<double> _fadeAnimation;
  late Animation<double> _shakeOffset;
  late Animation<double> _errorBlinkOpacity;

  @override
  void initState() {
    super.initState();
    _initializeAnimations();
    _pinFocusNode.addListener(_onFocusChange);
    _pinController.addListener(_onPinTextChanged);
    // Paint PIN UI first; join any in-flight QR teardown after the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _qrLoginTeardown = locator<AppService>().beginQrLoginTeardown();
    });
    unawaited(_loadLocalAccount());
  }

  Future<void> _ensureQrLoginTeardownComplete() async {
    final pending =
        _qrLoginTeardown ?? locator<AppService>().beginQrLoginTeardown();
    try {
      await pending.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      // PIN login can still dispose stale login-* identity during API auth.
    }
  }

  Never _loginPipelineTimedOut() => throw TimeoutException(
        'Sign-in timed out. Check your connection and try again.',
      );

  Future<T> _withLoginPipelineTimeout<T>(Future<T> future) => future.timeout(
        _kLoginPipelineTimeout,
        onTimeout: _loginPipelineTimedOut,
      );

  Future<void> _loadLocalAccount() async {
    try {
      final pin = await ProxyService.strategy.getPinLocal(
        alwaysHydrate: false,
      );
      if (mounted) setState(() => _localPin = pin);
    } catch (_) {
      // Account chip is optional when no local pin exists.
    }
  }

  void _onPinTextChanged() {
    _clearErrorOnKeypress();
    if (mounted) setState(() {});
    if (!_showOtpField &&
        !_isProcessing &&
        !_isDone &&
        _pinController.text.length == SignInTokens.pinCellCount) {
      // Wait for the hidden field / controller to settle before validating.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_pinController.text.length == SignInTokens.pinCellCount) {
          unawaited(_handleLogin());
        }
      });
    }
  }

  void _clearErrorOnKeypress() {
    // Failure paths clear the PIN right after setting the error; that clear
    // lands here too. Only a new digit should dismiss the message, or the user
    // sees the shake with no reason.
    if (!_hasError || _pinController.text.isEmpty) return;
    setState(() {
      _hasError = false;
      _errorMessage = '';
    });
  }

  int get _pinActiveIndex {
    final len = _pinController.text.length;
    if (len >= SignInTokens.pinCellCount) return -1;
    return len;
  }

  String get _successBusinessLabel {
    final owner = _localPin?.ownerName?.trim();
    if (owner != null && owner.isNotEmpty) return owner;
    return context.flipperL10n.loginYourBusiness;
  }

  void _initializeAnimations() {
    _fadeController = AnimationController(
      duration: const Duration(milliseconds: 400),
      vsync: this,
    )..forward();

    _shakeController = AnimationController(
      duration: SignInMotion.shake,
      vsync: this,
    );

    _errorBlinkController = AnimationController(
      duration: const Duration(milliseconds: 200),
      vsync: this,
    );

    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeOut,
    );

    _shakeOffset = SignInMotion.pinShake(_shakeController);

    _errorBlinkOpacity = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1, end: 0.45), weight: 50),
      TweenSequenceItem(tween: Tween(begin: 0.45, end: 1), weight: 50),
    ]).animate(
      CurvedAnimation(parent: _errorBlinkController, curve: Curves.easeInOut),
    );
  }

  /// ANIMATIONS.md §1 — shake on PIN auth failure; blink only when reduced motion.
  void _playPinShake() {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    if (MediaQuery.disableAnimationsOf(context)) {
      _errorBlinkController.forward(from: 0);
      return;
    }
    _shakeController.forward(from: 0);
  }

  void _markSignInSuccess() {
    if (!mounted) return;
    setState(() => _isDone = true);
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_touchInputSeen) return;
    switch (event.kind) {
      case PointerDeviceKind.touch:
      case PointerDeviceKind.stylus:
      case PointerDeviceKind.invertedStylus:
        setState(() => _touchInputSeen = true);
      default:
        break;
    }
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _shakeController.dispose();
    _errorBlinkController.dispose();
    _pinFocusNode.dispose();
    _otpFocusNode.dispose();
    _pinController.removeListener(_onPinTextChanged);
    _pinController.dispose();
    _otpController.dispose();
    super.dispose();
  }

  void _focusPinEntry() {
    if (!_pinFocusNode.hasFocus) {
      _pinFocusNode.requestFocus();
    }
  }

  void _appendPinDigit(String digit) {
    if (_isProcessing || _isDone) return;
    if (_pinController.text.length >= SignInTokens.pinCellCount) return;
    _setPinText('${_pinController.text}$digit');
  }

  void _backspacePin() {
    if (_isProcessing || _isDone) return;
    final text = _pinController.text;
    if (text.isEmpty) return;
    _setPinText(text.substring(0, text.length - 1));
  }

  /// Keeps the caret at the end. `controller.text =` leaves an invalid
  /// selection, which some Android keyboards attached to the hidden field
  /// answer with a stale editing state that can drop or repeat a digit.
  void _setPinText(String text) {
    _pinController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// PIN rules for the 6-cell UI (supports 4–6 digit PINs used in the field).
  String? _pinInputError(String pin) {
    final l10n = FlipperL10n.current;
    if (pin.isEmpty) return l10n.loginPinRequired;
    if (pin.length < 4) return l10n.loginPinTooShort;
    if (pin.length > SignInTokens.pinCellCount) {
      return l10n.loginPinTooLong('${SignInTokens.pinCellCount}');
    }
    return null;
  }

  String? _otpInputError(String otp, {required bool isAuthenticator}) {
    final l10n = FlipperL10n.current;
    if (otp.isEmpty) {
      return isAuthenticator
          ? l10n.loginAuthenticatorCodeRequired
          : l10n.loginOtpRequired;
    }
    if (otp.length != 6 || int.tryParse(otp) == null) {
      return isAuthenticator
          ? l10n.loginAuthenticatorCodeInvalidFormat
          : l10n.loginOtpInvalidFormat;
    }
    return null;
  }

  Future<void> _handleLogin() async {
    if (_isProcessing || _isDone) return;

    final pin = _pinController.text;
    final pinError = _pinInputError(pin);
    if (pinError != null) {
      setState(() {
        _hasError = true;
        _errorMessage = pinError;
      });
      return;
    }

    if (_showOtpField) {
      final otpError = _otpInputError(
        _otpController.text,
        isAuthenticator: _authMethod == AuthMethod.authenticator,
      );
      if (otpError != null) {
        setState(() {
          _hasError = true;
          _errorMessage = otpError;
        });
        return;
      }
    }

    setState(() {
      _isProcessing = true;
      _hasError = false;
      _errorMessage = '';
    });

    HapticFeedback.lightImpact();

    try {
      if (_showOtpField) {
        // Only signing in touches Ditto; asking for a code doesn't, so the
        // PIN step no longer waits on this (up to 2 s).
        await _ensureQrLoginTeardownComplete();
        final pinRecord = await _pinRecordForSubmit();
        if (_authMethod == AuthMethod.authenticator) {
          final otpCode = _otpController.text;

          if (pinRecord == null) {
            setState(() {
              _hasError = true;
              _errorMessage = FlipperL10n.current.loginInvalidPinReenter;
            });
            _pinController.clear();
            _playPinShake();
            return;
          }

          final forceOffline = await _shouldForceOfflineLogin(pinRecord);
          try {
            final outcome = await _withLoginPipelineTimeout(
              _mfa.validateTotpThenLogin(
                pin: pinRecord,
                code: otpCode,
                forceOffline: forceOffline,
              ),
            );
            if (outcome != TotpVerifyOutcome.valid) {
              setState(() {
                _hasError = true;
                _errorMessage = switch (outcome) {
                  TotpVerifyOutcome.unavailable =>
                    FlipperL10n.current.loginAuthenticatorUnavailable,
                  TotpVerifyOutcome.notEnrolled =>
                    FlipperL10n.current.loginAuthenticatorNotEnrolled,
                  TotpVerifyOutcome.invalidCode =>
                    FlipperL10n.current.loginAuthenticatorInvalidCode,
                  TotpVerifyOutcome.valid => '',
                };
              });
            } else {
              _markSignInSuccess();
            }
          } catch (e, s) {
            await _handleLoginError(e, s);
          }
        } else {
          if (_otpController.text.isEmpty) {
            await _requestSmsOtp();
            return;
          }
          if (pinRecord == null) {
            setState(() {
              _hasError = true;
              _errorMessage = FlipperL10n.current.loginInvalidPinReenter;
            });
            _pinController.clear();
            _playPinShake();
            return;
          }
          await _withLoginPipelineTimeout(
            _mfa.verifySmsOtpThenLogin(
              otp: _otpController.text,
              pin: pinRecord,
            ),
          );
          _markSignInSuccess();
        }
      } else {
        if (_authMethod == AuthMethod.sms) {
          final startedAt = DateTime.now();
          final pinString = _pinController.text;
          final step = await requestPinOtp<IPin>(
            localPin: () => _getPin(localOnly: true),
            shouldForceOffline: _shouldForceOfflineLogin,
            requestOtp: () => _mfa.requestSmsOtp(pinString: pinString),
            fetchPin: _getPin,
          );
          if (step.isOffline) {
            await _loginWithCachedPin(step.offlinePin!, forceOffline: true);
            return;
          }
          _rememberPinRecord(pinString, step.pinRecord!);
          final response = step.reply!;
          talker.info(
            'PIN step: code request answered in '
            '${DateTime.now().difference(startedAt).inMilliseconds}ms',
          );
          final pinRecord = response['requiresOtp'] == true
              ? null
              : await _pinRecordForSubmit();
          if (response['requiresOtp'] == true) {
            setState(() {
              _otpDestination = maskOtpDestination(response);
              _showOtpField = true;
              _otpFocusNode.requestFocus();
            });
          } else if (pinRecord != null) {
            await _loginWithCachedPin(pinRecord, forceOffline: false);
          } else {
            setState(() {
              _hasError = true;
              _errorMessage = FlipperL10n.current.loginInvalidPinReenter;
            });
            _pinController.clear();
            _playPinShake();
          }
        } else {
          // Authenticator: always collect TOTP after a valid PIN (online or
          // offline). Offline verify uses the locally cached secret.
          final pinRecord = await _getPin();
          if (pinRecord == null) {
            setState(() {
              _hasError = true;
              _errorMessage = FlipperL10n.current.loginInvalidPinReenter;
            });
            _pinController.clear();
            _playPinShake();
            return;
          }
          _rememberPinRecord(_pinController.text, Future.value(pinRecord));
          final userId = pinRecord.userId;
          if (userId != null && userId.isNotEmpty) {
            // First authenticator sign-in on this device: seed the secret so
            // the code is verified locally. No-op once cached.
            unawaited(_mfa.prefetchSecret(userId: userId, pin: pinRecord.pin));
          }
          setState(() {
            _showOtpField = true;
            _otpFocusNode.requestFocus();
          });
        }
      }
    } catch (e, s) {
      if (e is LoginChoicesException) {
        await ProxyService.strategy.handleLoginError(e, s);
        return;
      }
      await _handleLoginError(e, s);
    } finally {
      if (mounted && !_isDone) {
        setState(() => _isProcessing = false);
      }
    }
  }

  void _rememberPinRecord(String pinString, Future<IPin?> record) {
    _pinRecordFor = pinString.trim();
    _pinRecordFuture = record;
  }

  /// The PIN step's record for the PIN still on screen, else a fresh lookup.
  Future<IPin?> _pinRecordForSubmit() async {
    final pending = _pinRecordFuture;
    if (pending != null && _pinRecordFor == _pinController.text.trim()) {
      try {
        final record = await pending;
        if (record != null) return record;
      } catch (_) {
        // Look again below; that surfaces the real failure.
      }
    }
    return _getPin();
  }

  /// [localOnly]: this device's cache only, null on a miss, never throws.
  Future<IPin?> _getPin({bool localOnly = false}) async {
    final pinString = _pinController.text.trim();
    try {
      return await ProxyService.strategy.getPin(
        pinString: pinString,
        flipperHttpClient: ProxyService.http,
        localOnly: localOnly,
      );
    } catch (e) {
      if (localOnly) return _iPinFromCachedLocal(pinString);
      // Network/DNS failures must not block offline login when a local PIN
      // matches what the user typed.
      final fallback = _iPinFromCachedLocal(pinString);
      if (fallback != null) return fallback;
      try {
        final fromDb = await ProxyService.strategy.getPinLocal(
          alwaysHydrate: false,
        );
        final entered = int.tryParse(pinString);
        if (fromDb != null && entered != null && fromDb.pin == entered) {
          return _iPinFromBrickPin(fromDb);
        }
      } catch (_) {}
      // Surface the real failure (no internet, server down, TLS…) through
      // pinLoginErrorText. Returning null here said "Invalid PIN" for a
      // correct PIN whenever the connectivity probe misreported offline.
      rethrow;
    }
  }

  IPin? _iPinFromCachedLocal(String pinString) {
    final local = _localPin;
    final entered = int.tryParse(pinString);
    if (local == null || entered == null || local.pin != entered) {
      return null;
    }
    return _iPinFromBrickPin(local);
  }

  IPin? _iPinFromBrickPin(Pin pin) {
    final userId = pin.userId?.trim();
    final phone =
        pin.phoneNumber?.trim() ?? ProxyService.box.getUserPhone()?.trim();
    if (userId == null ||
        userId.isEmpty ||
        phone == null ||
        phone.isEmpty ||
        pin.pin == null) {
      return null;
    }
    return IPin(
      id: pin.id,
      userId: userId,
      phoneNumber: phone,
      pin: pin.pin!,
      branchId: pin.branchId ?? ProxyService.box.getBranchId() ?? '',
      businessId: pin.businessId ?? ProxyService.box.getBusinessId() ?? '',
      ownerName: pin.ownerName ?? '',
      tokenUid: pin.tokenUid,
    );
  }

  /// True when there is no network and the entered PIN matches a local cache.
  ///
  /// Double-checks connectivity to avoid skipping MFA on a flaky false-offline.
  Future<bool> _shouldForceOfflineLogin(IPin pinRecord) async {
    final online = await ProxyService.status.isInternetAvailable();
    if (online) return false;
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final onlineRetry = await ProxyService.status.isInternetAvailable();
    if (onlineRetry) return false;
    final entered = int.tryParse(_pinController.text);
    if (entered == null) return false;
    return pinRecord.pin == entered;
  }

  Future<void> _loginWithCachedPin(
    IPin pinRecord, {
    required bool forceOffline,
  }) async {
    await _ensureQrLoginTeardownComplete();
    await signInOptimistically(
      setSignedIn: (signedIn) {
        if (mounted) setState(() => _isDone = signedIn);
      },
      login: () => _loginPipeline(pinRecord, forceOffline: forceOffline),
    );
    if (!forceOffline) _mfa.cacheSecretAfterOnlineLogin(pinRecord);
  }

  Future<void> _loginPipeline(IPin pinRecord, {required bool forceOffline}) {
    return _withLoginPipelineTimeout(
      ProxyService.strategy.login(
        userPhone: pinRecord.phoneNumber,
        isInSignUpProgress: false,
        skipDefaultAppSetup: false,
        forceOffline: forceOffline,
        pin: Pin(
          userId: pinRecord.userId,
          pin: pinRecord.pin,
          businessId: pinRecord.businessId,
          branchId: pinRecord.branchId,
          ownerName: pinRecord.ownerName ?? '',
          phoneNumber: pinRecord.phoneNumber,
          tokenUid: pinRecord.tokenUid,
        ),
        flipperHttpClient: ProxyService.http,
      ),
    );
  }

  Future<void> _handleLoginError(dynamic e, StackTrace s) async {
    if (e is LoginChoicesException) {
      await ProxyService.strategy.handleLoginError(e, s);
      return;
    }

    if (e is! TimeoutException && e is! NeedSignUpException) {
      // Logs + PostHog; the user-facing text comes from pinLoginErrorText.
      await ProxyService.strategy.handleLoginError(e, s);
    }
    final errorMessage = pinLoginErrorText(e as Object);

    if (pinLoginErrorIsReportable(e)) {
      GlobalErrorHandler.logError(
        e,
        stackTrace: s,
        type: 'Pin Login Error',
        extra: {'error_type': e.runtimeType.toString()},
      );
    } else {
      talker.info('PIN login: no account for the entered PIN');
    }

    if (!mounted) return;

    setState(() {
      _hasError = true;
      _errorMessage = errorMessage;
      _pinController.clear();
    });
    _playPinShake();
  }

  void _setAuthMethod(AuthMethod method) {
    if (_authMethod == method) return;
    setState(() {
      _authMethod = method;
      _hasError = false;
      _errorMessage = '';
      _otpController.clear();
    });
    if (method == AuthMethod.sms && _showOtpField) {
      _requestSmsOtp();
    }
  }

  Future<void> _requestSmsOtp() async {
    try {
      setState(() {
        _hasError = false;
        _errorMessage = '';
      });
      final response = await _mfa.requestSmsOtp(pinString: _pinController.text);

      if (!mounted) return;

      if (response['requiresOtp'] == true) {
        setState(() {
          _otpDestination = maskOtpDestination(response);
          _showOtpField = true;
        });
        _otpFocusNode.requestFocus();
      }
    } catch (e, s) {
      if (mounted) await _handleLoginError(e, s);
    }
  }

  /// Once the code step shows, say where the code went (web says the same).
  String _subtitle(FlipperAppLocalizations l10n) {
    if (!_showOtpField) return l10n.loginPinSubtitle;
    if (_authMethod == AuthMethod.authenticator) {
      return l10n.webPinEnterAuthCode;
    }
    final destination = _otpDestination;
    return destination == null
        ? l10n.webPinEnterSmsCode
        : l10n.loginOtpSentTo(destination);
  }

  void _showHelpDialog() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(context.flipperL10n.troubleSigningIn),
          content: Text(context.flipperL10n.troubleSigningInHelp),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.flipperL10n.ok),
            ),
          ],
        );
      },
    );
  }

  /// Desktop reaches PIN login straight from the QR screen, so this is the
  /// only place a new desktop user can get to signup. Clear the half-filled
  /// login draft first so signup starts from a clean box, exactly as
  /// [Landing] does on mobile.
  void _goToCreateAccount() {
    ProxyService.box.remove(key: 'userPhone');
    ProxyService.box.remove(key: 'userId');
    locator<RouterService>().navigateTo(SignUpViewRoute(countryNm: 'Rwanda'));
  }

  bool _useSignInDesktopLayout(BoxConstraints constraints) {
    return constraints.maxWidth >= SignInTokens.desktopSplitBreakpoint;
  }

  @override
  Widget build(BuildContext context) {
    return ViewModelBuilder<LoginViewModel>.reactive(
      viewModelBuilder: () => LoginViewModel(),
      builder: (context, model, child) {
        return Semantics(
          key: const Key(LoginMaestroIds.pinScreen),
          identifier: LoginMaestroIds.pinScreen,
          label: context.flipperL10n.pinLogin,
          child: Scaffold(
            key: const Key('PinLogin'),
            backgroundColor: SignInTokens.surface,
            body: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _onPointerDown,
              child: SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    if (_useSignInDesktopLayout(constraints)) {
                      return _buildDesktopSignInLayout(constraints);
                    }
                    return _buildCompactSignInLayout(constraints);
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDesktopSignInLayout(BoxConstraints constraints) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _buildSignInLeftColumn(constraints, compact: false)),
        const Expanded(child: PinLoginBrandPanel()),
      ],
    );
  }

  Widget _buildCompactSignInLayout(BoxConstraints constraints) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 28),
      child: _buildSignInLeftColumn(constraints, compact: true),
    );
  }

  Widget _buildSignInFormContent({required bool compact}) {
    final l10n = context.flipperL10n;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: SignInTokens.formMaxWidth,
      ),
      child: FadeTransition(
        opacity: _fadeAnimation,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _showOtpField ? l10n.webPinVerifyIdentity : l10n.welcomeBack,
                style: context.signInText(
                  fontSize: compact ? 32 : 40,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -1.2,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _subtitle(l10n),
                style: context.signInText(
                  fontSize: compact ? 15 : 16,
                  height: 1.5,
                  color: SignInTokens.ink2,
                ),
              ),
              SizedBox(height: compact ? 28 : 36),
              _buildPinEntrySection(compact: compact),
              if (_showOtpField) ...[
                const SizedBox(height: 24),
                _buildMethodToggle(compact),
                const SizedBox(height: 16),
                _buildOtpField(compact),
              ],
              const SizedBox(height: 26),
              Semantics(
                key: const Key(LoginMaestroIds.pinSubmit),
                identifier: LoginMaestroIds.pinSubmit,
                label: _isDone
                    ? l10n.loginSignedIn
                    : (_isProcessing ? l10n.verifying : l10n.loginSignIn),
                button: true,
                enabled: !_isProcessing && !_isDone,
                child: FlipperGradientButton(
                  key: const Key('pinLoginButton'),
                  text: _isDone
                      ? '${l10n.loginSignedIn} ✓'
                      : (_isProcessing ? l10n.verifying : l10n.loginSignIn),
                  icon: _isDone ? null : Icons.arrow_outward_rounded,
                  isLoading: false,
                  onPressed: (_isProcessing || _isDone) ? null : _handleLogin,
                ),
              ),
              const SizedBox(height: 18),
              Center(
                child: Semantics(
                  key: const Key(LoginMaestroIds.pinHelp),
                  identifier: LoginMaestroIds.pinHelp,
                  label: l10n.troubleSigningIn,
                  button: true,
                  enabled: true,
                  child: TextButton(
                    onPressed: _showHelpDialog,
                    child: Text(
                      l10n.troubleSigningIn,
                      style: context.signInText(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: SignInTokens.blue,
                      ),
                    ),
                  ),
                ),
              ),
              Center(
                child: Semantics(
                  key: const Key(LoginMaestroIds.pinCreateAccount),
                  identifier: LoginMaestroIds.pinCreateAccount,
                  label: l10n.loginCreateAnAccount,
                  button: true,
                  enabled: !_isProcessing && !_isDone,
                  child: TextButton(
                    onPressed:
                        (_isProcessing || _isDone) ? null : _goToCreateAccount,
                    child: Text(
                      l10n.loginNewToFlipperCreateAccount,
                      style: context.signInText(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: SignInTokens.blue,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSignInLeftColumn(
    BoxConstraints constraints, {
    required bool compact,
  }) {
    final formContent = Center(
      child: _buildSignInFormContent(compact: compact),
    );

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 0 : 48,
        vertical: compact ? 0 : 40,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SignInBrandHeader(),
          Expanded(
            child: LayoutBuilder(
              builder: (context, scrollConstraints) {
                return SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: scrollConstraints.maxHeight,
                    ),
                    child: formContent,
                  ),
                );
              },
            ),
          ),
          if (!compact) const SignInBottomBar(),
        ],
      ),
    );
  }

  Widget _buildPinEntrySection({required bool compact}) {
    final l10n = context.flipperL10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              'PIN',
              style: context.signInText(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: SignInTokens.ink2,
              ),
            ),
            const Spacer(),
            Semantics(
              key: const Key(LoginMaestroIds.pinShowToggle),
              identifier: LoginMaestroIds.pinShowToggle,
              label: _showPinDigits ? l10n.loginHidePin : l10n.loginShowPin,
              button: true,
              enabled: true,
              child: TextButton.icon(
                onPressed: () {
                  setState(() => _showPinDigits = !_showPinDigits);
                  HapticFeedback.selectionClick();
                },
                icon: Icon(
                  _showPinDigits
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 15,
                  color: SignInTokens.ink3,
                ),
                label: Text(
                  _showPinDigits ? l10n.loginHide : l10n.loginShow,
                  style: context.signInText(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: SignInTokens.ink3,
                  ),
                ),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _buildHiddenPinField(),
        AnimatedBuilder(
          animation: Listenable.merge([_shakeOffset, _errorBlinkOpacity]),
          builder: (context, child) {
            return Transform.translate(
              offset: Offset(_shakeOffset.value, 0),
              child: child,
            );
          },
          child: SignInPinCells(
            pin: _pinController.text,
            showDigits: _showPinDigits,
            hasError: _hasError,
            activeIndex: _pinActiveIndex,
            pinFocused: _pinFocusNode.hasFocus,
            compact: compact,
            onTap: _focusPinEntry,
          ),
        ),
        const SizedBox(height: 12),
        FadeTransition(
          opacity: _hasError && MediaQuery.disableAnimationsOf(context)
              ? _errorBlinkOpacity
              : const AlwaysStoppedAnimation(1),
          child: SignInPinStatusLine(
            hasError: _hasError,
            isSuccess: _isDone,
            message: _errorMessage,
            successBusinessName: _successBusinessLabel,
          ),
        ),
        if (compact || _touchInputSeen) ...[
          const SizedBox(height: 22),
          SignInPinKeypad(
            enabled: !_isProcessing && !_isDone,
            onDigit: _appendPinDigit,
            onBackspace: _backspacePin,
            onToggleShow: () =>
                setState(() => _showPinDigits = !_showPinDigits),
          ),
        ],
      ],
    );
  }

  Widget _buildHiddenPinField() {
    return Opacity(
      opacity: 0,
      child: SizedBox(
        height: 0,
        child: Semantics(
          key: const Key(LoginMaestroIds.pinField),
          identifier: LoginMaestroIds.pinField,
          label: 'PIN',
          textField: true,
          enabled: !_isProcessing && !_isDone,
          value: context.flipperL10n
              .loginPinDigitsEntered(_pinController.text.length),
          child: TextFormField(
            key: const Key('pinField'),
            controller: _pinController,
            focusNode: _pinFocusNode,
            autofocus: true,
            enabled: !_isProcessing && !_isDone,
            // On Windows the PIN comes from the on-screen keypad or a
            // physical keyboard; `none` keeps the touch keyboard from
            // covering the keypad.
            keyboardType: defaultTargetPlatform == TargetPlatform.windows
                ? TextInputType.none
                : TextInputType.number,
            textInputAction:
                _showOtpField ? TextInputAction.next : TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(SignInTokens.pinCellCount),
            ],
            onFieldSubmitted: (_) =>
                _showOtpField ? _otpFocusNode.requestFocus() : _handleLogin(),
            style: const TextStyle(fontSize: 1, height: 0),
            decoration: const InputDecoration(
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              isDense: true,
            ),
            validator: (text) => _pinInputError(text ?? ''),
          ),
        ),
      ),
    );
  }

  Widget _buildMethodToggle(bool compact) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: SignInTokens.surface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SignInTokens.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildToggleItem(
              context.flipperL10n.loginAuthenticator,
              AuthMethod.authenticator,
              compact,
            ),
          ),
          Expanded(
            child: _buildToggleItem(
              context.flipperL10n.webPinSmsEmail,
              AuthMethod.sms,
              compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleItem(String label, AuthMethod method, bool compact) {
    final isSelected = _authMethod == method;
    final semanticId = method == AuthMethod.authenticator
        ? LoginMaestroIds.authAuthenticator
        : LoginMaestroIds.authSms;

    return Semantics(
      key: Key(semanticId),
      identifier: semanticId,
      label: label,
      button: true,
      selected: isSelected,
      enabled: true,
      child: GestureDetector(
        onTap: () => _setAuthMethod(method),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? SignInTokens.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: const Color(0xFF102040).withValues(alpha: 0.05),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: context.signInText(
              fontSize: compact ? 12 : 13,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              color: isSelected ? SignInTokens.ink1 : SignInTokens.ink3,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOtpField(bool compact) {
    final isAuthenticator = _authMethod == AuthMethod.authenticator;
    final l10n = context.flipperL10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isAuthenticator
              ? l10n.loginAuthenticatorCode
              : l10n.webPinSmsEmailCode,
          style: context.signInText(
            fontSize: compact ? 13 : 14,
            fontWeight: FontWeight.w700,
            color: SignInTokens.ink2,
          ),
        ),
        const SizedBox(height: 10),
        Semantics(
          key: const Key(LoginMaestroIds.otpField),
          identifier: LoginMaestroIds.otpField,
          label: isAuthenticator
              ? l10n.loginAuthenticatorCode
              : l10n.webPinSmsEmailCode,
          textField: true,
          enabled: true,
          child: TextFormField(
            key: const Key('otpField'),
            controller: _otpController,
            focusNode: _otpFocusNode,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _handleLogin(),
            style: context.signInPinDigit(fontSize: compact ? 16 : 18),
            decoration: InputDecoration(
              filled: true,
              fillColor: SignInTokens.surface2,
              hintText: '000000',
              hintStyle: context
                  .signInPinDigit(fontSize: compact ? 16 : 18)
                  .copyWith(color: SignInTokens.ink3),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(SignInTokens.radiusMd),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(SignInTokens.radiusMd),
                borderSide: BorderSide(
                  color: _hasError ? SignInTokens.danger : SignInTokens.blue,
                  width: 2,
                ),
              ),
              contentPadding: EdgeInsets.symmetric(
                horizontal: 20,
                vertical: compact ? 14 : 18,
              ),
            ),
            validator: (text) {
              if (text == null || text.isEmpty) {
                return isAuthenticator
                    ? l10n.loginAuthenticatorCodeRequired
                    : l10n.loginOtpRequired;
              }
              return null;
            },
          ),
        ),
      ],
    );
  }
}
