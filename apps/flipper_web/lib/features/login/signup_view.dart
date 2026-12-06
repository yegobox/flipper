import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_models/helperModels/signup_countries.dart';
import 'package:flipper_web/features/login/signin_styles.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/business_type.dart';
import '../../core/signup_contact.dart';
import 'signup_providers.dart';

class SignupView extends ConsumerStatefulWidget {
  const SignupView({super.key});

  @override
  ConsumerState<SignupView> createState() => _SignupViewState();
}

class _SignupViewState extends ConsumerState<SignupView> {
  final _formKey = GlobalKey<FormState>();
  bool _showTinField = true;

  late final TextEditingController _phoneController;
  late final TextEditingController _tinController;
  late final TextEditingController _otpController;

  @override
  void initState() {
    super.initState();
    final state = ref.read(signupFormProvider);
    // Holds only what the user types: the local phone digits, or a full email.
    // The dial code is rendered as a prefix instead of being baked into the
    // text, so an email can be typed into the same field.
    _phoneController = TextEditingController(
      text: localPhonePart(state.phoneNumber ?? ''),
    );
    _phoneController.addListener(() {
      ref
          .read(signupFormProvider.notifier)
          .updatePhoneNumber(_phoneController.text);
    });
    _tinController = TextEditingController(text: state.tinNumber);
    _tinController.addListener(() {
      if (_tinController.text != ref.read(signupFormProvider).tinNumber) {
        ref
            .read(signupFormProvider.notifier)
            .updateTinNumber(_tinController.text);
      }
    });
    // The notifier verifies as soon as the code is 6 digits long, the way the
    // mobile form auto-submits a complete OTP.
    _otpController = TextEditingController(text: state.otpCode);
    _otpController.addListener(() {
      if (_otpController.text != ref.read(signupFormProvider).otpCode) {
        ref
            .read(signupFormProvider.notifier)
            .updateOtpCode(_otpController.text);
      }
    });
  }

  ScaffoldMessengerState? _messenger;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Held so dispose() can clear our snackbars without a BuildContext lookup.
    _messenger = ScaffoldMessenger.of(context);
  }

  /// Set when a message is deliberately left up for the screen we are
  /// navigating to, so [dispose] does not wipe it on the way out.
  bool _handOffSnackBar = false;

  @override
  void dispose() {
    // The messenger lives above the router, so anything still showing would
    // follow the user onto the next screen — a "Code sent to …" from signup
    // was surviving all the way onto the sign-in page. The account-created
    // confirmation is the one message that is *meant* to make that trip.
    if (!_handOffSnackBar) _messenger?.clearSnackBars();
    _phoneController.dispose();
    _tinController.dispose();
    _otpController.dispose();
    super.dispose();
  }

  void _showError(String message) {
    if (!mounted) return;
    // Replace whatever is showing. Queued snackbars play one after another,
    // which reads as one message that will not go away.
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: SITokens.danger,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(8),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: context.flipperL10n.webSignupDismiss,
          textColor: Colors.white,
          onPressed: () => ScaffoldMessenger.of(context).hideCurrentSnackBar(),
        ),
      ),
    );
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: SITokens.win,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(8),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  // Progress computed from form state.
  int _completedCount(SignupFormState s) {
    int count = 0;
    if (s.username.length >= 4 && s.isUsernameAvailable == true) count++;
    if (s.fullName.trim().isNotEmpty) count++;
    if (s.isPhoneVerified) count++;
    if (s.businessType != null) count++;
    if (_showTinField && (s.tinDetails != null || s.isTinValidationRelaxed)) {
      count++;
    }
    if (s.country.isNotEmpty) count++;
    return count;
  }

  int _totalFields() => _showTinField ? 6 : 5;

  @override
  Widget build(BuildContext context) {
    final formState = ref.watch(signupFormProvider);
    final bizTypes = ref.watch(businessTypesProvider);
    final countries = ref.watch(countriesProvider);

    final completed = _completedCount(formState);
    final total = _totalFields();
    final progress = completed / total;
    final xp = completed * (100 ~/ total);

    return Scaffold(
      backgroundColor: SITokens.surface2,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= SITokens.desktopBreakpoint) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _buildFormColumn(
                      formState: formState,
                      bizTypes: bizTypes,
                      countries: countries,
                      progress: progress,
                      xp: xp,
                      compact: false,
                    ),
                  ),
                  const Expanded(child: BrandPanel()),
                ],
              );
            }
            return _buildFormColumn(
              formState: formState,
              bizTypes: bizTypes,
              countries: countries,
              progress: progress,
              xp: xp,
              compact: true,
            );
          },
        ),
      ),
    );
  }

  Widget _buildFormColumn({
    required SignupFormState formState,
    required List<BusinessType> bizTypes,
    required List<String> countries,
    required double progress,
    required int xp,
    required bool compact,
  }) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        compact ? 22 : 48,
        compact ? 10 : 40,
        compact ? 22 : 48,
        28,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: compact ? double.infinity : 460,
          ),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Row(
                  children: [
                    const FlipperBrandBadge(size: 46),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Flipper',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(
                                  color: SITokens.ink1,
                                  fontWeight: FontWeight.w800,
                                ),
                          ),
                          Text(
                            context.flipperL10n.webSignupBusinessSetup,
                            style: context.siText(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: SITokens.ink3,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FlipperRewardChip(points: xp),
                  ],
                ),
                const SizedBox(height: 20),
                FlipperProgressRewardCard(progress: progress, points: xp),
                const SizedBox(height: 20),
                FlipperOnboardingPanel(
                  padding: const EdgeInsets.all(22),
                  children: [
                    Text(
                      context.flipperL10n.webSignupCreateYourAccount,
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(
                            color: SITokens.ink1,
                            fontWeight: FontWeight.w800,
                            height: 1.1,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      context.flipperL10n.webSignupSubtitle,
                      style: context.siText(
                        fontSize: 14,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                        color: SITokens.ink2,
                      ),
                    ),
                    const SizedBox(height: 22),

                    // Username
                    _FieldLabel(label: context.flipperL10n.webSignupUsername),
                    _buildUsernameField(formState),
                    const SizedBox(height: 18),

                    // Full name
                    _FieldLabel(label: context.flipperL10n.webSignupFullName),
                    _buildInputField(
                      hintText: context.flipperL10n.webSignupFullNameHint,
                      prefixIcon: Icons.badge_outlined,
                      initialValue: formState.fullName,
                      validator: (v) {
                        // Mobile only requires this to be non-empty
                        // (FieldBlocValidators.required). Demanding two words
                        // rejected perfectly real single names and gave no hint
                        // that a space was what it wanted.
                        if (v == null || v.trim().isEmpty) {
                          return context.flipperL10n.webSignupFullNameRequired;
                        }
                        return null;
                      },
                      onChanged: (v) => ref
                          .read(signupFormProvider.notifier)
                          .updateFullName(v),
                    ),
                    const SizedBox(height: 18),

                    // Phone
                    _FieldLabel(label: context.flipperL10n.webSignupPhoneEmail),
                    _buildPhoneField(formState),
                    _buildOtpSection(formState),
                    const SizedBox(height: 18),

                    // Business type
                    _FieldLabel(label: context.flipperL10n.webSignupUsage),
                    _buildDropdown<BusinessType>(
                      hintText: context.flipperL10n.webSignupUsageHint,
                      prefixIcon: Icons.business_outlined,
                      value: formState.businessType,
                      items: bizTypes,
                      itemLabel: (t) =>
                          webSignupBusinessTypeLabel(t, context.flipperL10n),
                      validator: (v) => v == null
                          ? context.flipperL10n.webSignupSelectBusinessType
                          : null,
                      onChanged: (v) {
                        if (v != null) {
                          ref
                              .read(signupFormProvider.notifier)
                              .updateBusinessType(v);
                          setState(() {
                            _showTinField = v.id != '2';
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 18),

                    // TIN (conditional)
                    if (_showTinField) ...[
                      _FieldLabel(label: context.flipperL10n.tinNumber),
                      _buildTinField(formState),
                      if (formState.tinDetails != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            context.flipperL10n.webSignupTinBusiness(
                              formState.tinDetails!.taxPayerName,
                            ),
                            style: context.siText(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: SITokens.win,
                            ),
                          ),
                        ),
                      if (formState.tinError != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            formState.tinError!,
                            style: context.siText(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: SITokens.danger,
                            ),
                          ),
                        ),
                      // Mobile shows "Service Unavailable: Validation skipped"
                      // and lets signup continue; say the same here rather
                      // than blocking on a lookup we could not perform.
                      if (formState.isTinValidationRelaxed)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            context.flipperL10n.webSignupTinUnavailable,
                            style: context.siText(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: SITokens.ink3,
                            ),
                          ),
                        ),
                      const SizedBox(height: 18),
                    ],

                    // Country
                    _FieldLabel(label: context.flipperL10n.webSignupCountry),
                    _buildCountryField(
                      countries: countries,
                      selected: formState.country,
                    ),
                    const SizedBox(height: 26),

                    FlipperGradientButton(
                      text: context.flipperL10n.createAccount,
                      icon: Icons.chevron_right_rounded,
                      isLoading: formState.isSubmitting,
                      onPressed: formState.isSubmitting ? null : _handleSubmit,
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                TextButton(
                  onPressed: () {
                    try {
                      context.go('/login');
                    } catch (_) {
                      Navigator.pop(context);
                    }
                  },
                  child: Text(
                    context.flipperL10n.webSignupAlreadyHaveAccount,
                    style: context.siText(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: SITokens.blue,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _handleSubmit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final formState = ref.read(signupFormProvider);
    final contact = formState.phoneNumber;
    if (contact != null && contact.isNotEmpty && !formState.isPhoneVerified) {
      _showError(
        formState.isOtpRequested
            ? context.flipperL10n.webSignupEnterCodeSentTo(contact)
            : context.flipperL10n.webSignupVerifyFirst(contact),
      );
      return;
    }
    if (formState.isUsernameAvailable != true) {
      _showError(context.flipperL10n.webSignupChooseDifferentUsername);
      return;
    }

    final success = await ref.read(signupFormProvider.notifier).submitForm();
    if (!mounted) return;
    if (success) {
      // The message has to outlive this view: signing up navigates straight to
      // the sign-in screen, and the confirmation is what tells the user their
      // account exists once they get there. It carried a "Sign in" action that
      // no one could ever tap — dispose() cleared the snackbar in the same
      // frame as the navigation it duplicated.
      // Web signups often never learn the Android / Windows apps exist.
      await _showGetTheAppDialog();
      if (!mounted) return;
      // Shown only once the dialog closes: a snackbar shown before it would
      // run out its time behind the dialog and never reach the sign-in page.
      _handOffSnackBar = true;
      _showSuccess(context.flipperL10n.webSignupAccountCreated);
      try {
        context.go('/login');
      } catch (_) {
        Navigator.pop(context);
      }
    } else {
      final msg =
          ref.read(signupFormProvider).errorMessage ??
          context.flipperL10n.webSignupFailedTryAgain;
      _showError(msg);
    }
  }

  Future<void> _showGetTheAppDialog() {
    final l10n = context.flipperL10n;
    Future<void> open(String url) =>
        launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${l10n.webHomeNativeLead} ${l10n.webHomeNativeAccent}'),
        content: Text(l10n.webHomeNativeBody),
        actions: [
          TextButton(
            onPressed: () => open(
              'https://play.google.com/store/apps/details?id=rw.flipper',
            ),
            child: Text(l10n.webHomeNativePlay),
          ),
          TextButton(
            onPressed: () =>
                open('https://apps.microsoft.com/detail/9pg12jb1wrgz'),
            child: Text(l10n.webHomeNativeWindows),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.signIn),
          ),
        ],
      ),
    );
  }

  Widget _buildUsernameField(SignupFormState state) {
    return TextFormField(
      initialValue: state.username,
      onChanged: (v) => ref.read(signupFormProvider.notifier).updateUsername(v),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (v) {
        if (v == null || v.isEmpty) {
          return context.flipperL10n.webSignupUsernameRequired;
        }
        if (v.length < 4) return context.flipperL10n.webSignupUsernameTooShort;
        if (state.isUsernameAvailable == false) {
          return context.flipperL10n.webSignupUsernameNotAvailable;
        }
        return null;
      },
      decoration: siInputDecoration(
        hintText: context.flipperL10n.webSignupUsernameHint,
        prefixIcon: Icons.person_outline_rounded,
        suffixIcon: state.username.length >= 3
            ? _usernameIcon(state.isCheckingUsername, state.isUsernameAvailable)
            : null,
      ),
    );
  }

  Widget _usernameIcon(bool checking, bool? available) {
    if (checking) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: Padding(
          padding: EdgeInsets.all(8),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (available == true) {
      return const Icon(Icons.check_circle, color: SITokens.win);
    }
    if (available == false) {
      return const Icon(Icons.cancel, color: SITokens.danger);
    }
    return const SizedBox.shrink();
  }

  Widget _buildInputField({
    required String hintText,
    required IconData prefixIcon,
    String? initialValue,
    TextEditingController? controller,
    TextInputType keyboardType = TextInputType.text,
    bool readOnly = false,
    Widget? suffixIcon,
    String? Function(String?)? validator,
    ValueChanged<String>? onChanged,
  }) {
    return TextFormField(
      controller: controller,
      initialValue: controller == null ? initialValue : null,
      keyboardType: keyboardType,
      readOnly: readOnly,
      validator: validator,
      onChanged: onChanged,
      decoration: siInputDecoration(
        hintText: hintText,
        prefixIcon: prefixIcon,
        suffixIcon: suffixIcon,
      ),
    );
  }

  Widget _buildPhoneField(SignupFormState state) {
    // Mirrors the mobile signup field: the dial-code chip shows while the input
    // is a phone number and disappears as soon as the user types '@'.
    final isEmail = looksLikeEmailContact(state.phoneNumber ?? '');
    return TextFormField(
      controller: _phoneController,
      keyboardType: TextInputType.text,
      validator: (v) {
        final raw = (v ?? '').trim();
        if (raw.isEmpty) return context.flipperL10n.webSignupContactRequired;
        if (looksLikeEmailContact(raw)) {
          return isEmailContact(raw)
              ? null
              : context.flipperL10n.webSignupInvalidEmail;
        }
        if (!isPlausiblePhoneNumber(raw, country: state.country)) {
          return context.flipperL10n.webSignupInvalidPhone;
        }
        return null;
      },
      decoration:
          siInputDecoration(
            hintText: context.flipperL10n.webSignupContactHint,
            prefixIcon: Icons.phone_outlined,
            suffixIcon: _buildOtpAction(state),
          ).copyWith(
            prefix: isEmail
                ? null
                : _DialCodeChip(code: signupDialCode(state.country)),
          ),
    );
  }

  /// Whether the contact currently typed is complete enough to send a code to,
  /// using the same rules as the field's own validator.
  bool _contactLooksSendable(SignupFormState state) {
    final raw = (state.phoneNumber ?? '').trim();
    if (raw.isEmpty) return false;
    if (looksLikeEmailContact(raw)) return isEmailContact(raw);
    return isPlausiblePhoneNumber(raw, country: state.country);
  }

  /// The send / resend / verified affordance inside the contact field — the
  /// mobile form puts the same control in the same place.
  Widget? _buildOtpAction(SignupFormState state) {
    if (state.isPhoneVerified) {
      return const Icon(Icons.verified, color: SITokens.win);
    }
    if (state.isSendingOtp || state.isVerifyingOtp) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: Padding(
          padding: EdgeInsets.all(8),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    final canSend = _contactLooksSendable(state);
    return TextButton(
      onPressed: canSend ? _handleSendOtp : null,
      child: Text(
        state.isOtpRequested
            ? context.flipperL10n.webSignupResend
            : context.flipperL10n.webSignupSendCode,
        style: context.siText(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          color: canSend ? SITokens.blue : SITokens.ink3,
        ),
      ),
    );
  }

  /// The 6-digit code field. Only appears once a code has been sent, and
  /// disappears again once the contact is verified.
  Widget _buildOtpSection(SignupFormState state) {
    if (state.isPhoneVerified) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          context.flipperL10n.webSignupContactVerified(state.phoneNumber ?? ''),
          style: context.siText(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: SITokens.win,
          ),
        ),
      );
    }

    if (!state.isOtpRequested) {
      if (state.otpError != null) {
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            state.otpError!,
            style: context.siText(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: SITokens.danger,
            ),
          ),
        );
      }
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FieldLabel(label: context.flipperL10n.webSignupVerificationCode),
          TextFormField(
            controller: _otpController,
            keyboardType: TextInputType.number,
            maxLength: 6,
            decoration: siInputDecoration(
              hintText: context.flipperL10n.webSignupEnter6Digit,
              prefixIcon: Icons.lock_outline_rounded,
            ).copyWith(counterText: ''),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              state.otpError ??
                  context.flipperL10n.webSignupCodeSentHint(
                    state.phoneNumber ?? '',
                  ),
              style: context.siText(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: state.otpError != null ? SITokens.danger : SITokens.ink3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleSendOtp() async {
    final requestedFor = ref.read(signupFormProvider).phoneNumber;
    final sent = await ref.read(signupFormProvider.notifier).requestOtp();
    if (!mounted) return;
    final state = ref.read(signupFormProvider);
    // The contact was edited while the code was on its way: the outcome belongs
    // to a number that is no longer in the field, so report nothing about it.
    if (state.phoneNumber != requestedFor) return;
    if (sent) {
      _otpController.clear();
      _showSuccess(
        context.flipperL10n.webSignupCodeSentTo(state.phoneNumber ?? ''),
      );
    } else {
      _showError(
        state.otpError ?? context.flipperL10n.webSignupFailedToSendCode,
      );
    }
  }

  Widget _buildTinField(SignupFormState state) {
    Widget? suffix;
    if (state.isValidatingTin) {
      suffix = const SizedBox(
        width: 20,
        height: 20,
        child: Padding(
          padding: EdgeInsets.all(8),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (state.tinDetails != null) {
      suffix = IconButton(
        icon: const Icon(Icons.close, color: SITokens.ink3),
        onPressed: () {
          _tinController.text = '';
          ref.read(signupFormProvider.notifier).clearTin();
        },
      );
    } else if (state.tinError != null) {
      suffix = const Icon(Icons.cancel, color: SITokens.danger);
    } else if (state.isTinValidationRelaxed) {
      suffix = const Icon(Icons.help_outline, color: SITokens.ink3);
    }

    return _buildInputField(
      hintText: context.flipperL10n.webSignupEnterTin,
      prefixIcon: Icons.credit_card_outlined,
      controller: _tinController,
      keyboardType: TextInputType.number,
      readOnly: state.tinDetails != null,
      suffixIcon: suffix,
      validator: (v) {
        if (_showTinField) {
          if (v == null || v.isEmpty) {
            return context.flipperL10n.webSignupTinRequired;
          }
          if (v.length < 9) return context.flipperL10n.webSignupTinTooShort;
        }
        return null;
      },
      onChanged: (v) =>
          ref.read(signupFormProvider.notifier).updateTinNumber(v),
    );
  }

  /// Country picker.
  ///
  /// Signup takes businesses from every country now, so this is a type-to-
  /// filter field rather than the plain dropdown the other selects use — a
  /// menu of 200-odd countries is not something anyone scrolls through.
  Widget _buildCountryField({
    required List<String> countries,
    required String selected,
  }) {
    return Autocomplete<String>(
      initialValue: TextEditingValue(text: selected),
      // Prefix matches first, and an ISO code or a familiar alias ('USA', 'UK',
      // 'DRC') finds its country too — see searchSignupCountries.
      optionsBuilder: (value) =>
          searchSignupCountries(value.text, within: countries),
      onSelected: (value) {
        // The field keeps the local part; the notifier re-applies the new
        // country's dial code.
        ref.read(signupFormProvider.notifier).updateCountry(value);
      },
      optionsViewBuilder: (context, onSelected, options) {
        final items = options.toList();
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300, maxWidth: 420),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final option = items[index];
                  return InkWell(
                    onTap: () => onSelected(option),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              option,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                          Text(
                            signupDialCode(option),
                            style: context.siText(
                              fontSize: 13,
                              color: SITokens.ink3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
        return TextFormField(
          controller: controller,
          focusNode: focusNode,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          onFieldSubmitted: (_) => onFieldSubmitted(),
          // Typing a country in full without ever tapping the suggestion left
          // the notifier on the previous country, and the form submits what
          // the notifier holds — so that signup went out with the old
          // country's dial code and currency. Selecting from the list is not
          // the only way to choose one.
          onChanged: (value) {
            final typed = value.trim();
            if (typed != selected && countries.contains(typed)) {
              ref.read(signupFormProvider.notifier).updateCountry(typed);
            }
          },
          validator: (v) {
            final typed = (v ?? '').trim();
            if (typed.isEmpty)
              return context.flipperL10n.webSignupSelectCountry;
            // A half-typed name is not a country, and neither is an alias the
            // list does not show ('USA' offers United States to pick).
            if (!countries.contains(typed)) {
              return context.flipperL10n.webSignupPickCountryFromList;
            }
            return null;
          },
          decoration: siInputDecoration(
            hintText: context.flipperL10n.webSignupSearchCountry,
            prefixIcon: Icons.public_outlined,
          ),
        );
      },
    );
  }

  Widget _buildDropdown<T>({
    required String hintText,
    required IconData prefixIcon,
    required T? value,
    required List<T> items,
    required String Function(T) itemLabel,
    required void Function(T?) onChanged,
    String? Function(T?)? validator,
  }) {
    return DropdownButtonFormField<T>(
      value: value,
      onChanged: onChanged,
      validator: validator,
      // Without this the "Please select a business type" error painted by a
      // failed submit stays on screen after the user picks a value, until the
      // next submit re-runs the validators.
      autovalidateMode: AutovalidateMode.onUserInteraction,
      isExpanded: true,
      menuMaxHeight: 300,
      itemHeight: 48,
      icon: const Icon(Icons.keyboard_arrow_down_rounded, color: SITokens.ink3),
      decoration: siInputDecoration(hintText: hintText, prefixIcon: prefixIcon),
      items: items
          .map(
            (item) => DropdownMenuItem<T>(
              value: item,
              child: Text(
                itemLabel(item),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
          )
          .toList(),
    );
  }
}

// ── Field label above input ───────────────────────────────────────────────────

/// Dial-code prefix shown inside the phone field, matching the chip the mobile
/// signup form renders. Hidden while the field holds an email.
class _DialCodeChip extends StatelessWidget {
  final String code;
  const _DialCodeChip({required this.code});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      margin: const EdgeInsets.only(right: 4),
      decoration: BoxDecoration(
        color: SITokens.blue.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        code,
        style: const TextStyle(
          color: SITokens.blue,
          fontWeight: FontWeight.w700,
          fontSize: 14,
        ),
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  final String label;
  const _FieldLabel({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          color: Color(0xFF4A5567),
        ),
      ),
    );
  }
}
