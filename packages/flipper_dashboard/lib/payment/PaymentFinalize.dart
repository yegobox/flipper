import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flipper_services/PaymentHandler.dart';
import 'package:flipper_services/dodo/dodo_availability.dart';
import 'package:flipper_payments/flipper_payments.dart'
    show defaultPaymentsHttpClient;
import 'package:flipper_services/dodo/dodo_client.dart';
import 'package:flipper_services/dodo/dodo_models.dart';
import 'package:flipper_services/dodo/dodo_subscription.dart';
import 'package:flipper_services/payment_rail.dart';
import 'package:flipper_services/supabase_realtime_utils.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flipper_ui/flipper_ui.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/payment/widgets/payment_widgets.dart';
import 'package:flipper_models/helperModels/extensions.dart';
import 'package:flipper_models/models/subscription_plan.dart';

class PaymentFinalize extends StatefulWidget {
  @override
  _PaymentFinalizeState createState() => _PaymentFinalizeState();
}

class _PaymentFinalizeState extends State<PaymentFinalize> with PaymentHandler {
  bool isLoading = false;
  bool useCustomPhoneNumber = false;
  TextEditingController phoneNumberController = TextEditingController();

  StreamSubscription<List<Map<String, dynamic>>>? _subscription;
  bool _mounted = true;

  // Discount code state
  String? _discountCode;
  double _discountAmount = 0;
  double _originalPrice = 0;
  bool _isValidatingCode = false;
  String? _discountError;
  Plan? _plan;

  // ── card rail (Dodo Payments) ──────────────────────────────────────────────
  //
  // Everything below is additive: with the connector's card rail disabled or
  // unreachable, `_cardAvailable` stays false, the selector never renders, and
  // this screen behaves exactly as the Mobile-Money-only version did.
  PaymentRail _rail = PaymentRail.mtnMomo;
  bool _cardAvailable = false;
  DodoHealth? _dodoHealth;
  final TextEditingController _emailController = TextEditingController();
  String? _emailError;

  /// Set once the customer has been sent to Dodo's page.
  bool _awaitingCardPayment = false;
  DodoCheckout? _pendingCheckout;
  String? _cardWaitMessage;
  bool _cardPollRunning = false;

  @override
  void initState() {
    super.initState();
    _setupPlanSubscription();
    _probeCardRail();
    _prefillEmail();
  }

  @override
  void dispose() {
    _mounted = false;
    _subscription?.cancel();
    phoneNumberController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  /// Asks the connector whether card payment is sellable here.
  ///
  /// Failure is not an error state: [dodoRailHealth] answers
  /// [DodoHealth.unavailable] for an unreachable connector, and a payment screen
  /// must never fail to load because a *second* rail could not be probed.
  Future<void> _probeCardRail() async {
    final health = await dodoRailHealth();
    if (!_mounted) return;
    setState(() {
      _dodoHealth = health;
      // `readyForThisBuild`, not `ready`: the connector can be ready on live
      // while the mode this build transacts in has no credentials. Offering
      // Card then would fail on the first tap.
      _cardAvailable = health.readyForThisBuild;
    });
  }

  Future<void> _prefillEmail() async {
    try {
      final business = await ProxyService.strategy.activeBusiness();
      final email = business?.email?.toString().trim();
      if (!_mounted || email == null || email.isEmpty || email == 'null')
        return;
      if (_emailController.text.trim().isEmpty) {
        _emailController.text = email;
      }
    } catch (e) {
      talker.warning('Could not prefill the billing email: $e');
    }
  }

  Future<void> _setupPlanSubscription() async {
    try {
      final businessId = ProxyService.box.getBusinessId();
      if (businessId == null) throw Exception('No active business');

      // Fetch initial plan
      final fetchedPlan = await ProxyService.strategy.getPaymentPlan(
        businessId: businessId,
      );

      if (_mounted) {
        setState(() {
          _plan = fetchedPlan;
        });
      }

      _subscription = Supabase.instance.client
          .from('plans')
          .stream(primaryKey: ['id'])
          .eq('business_id', businessId)
          .listen(
            (rows) {
              if (rows.isEmpty) return;
              final updatedPlan = Plan.fromSupabaseJson(
                Map<String, dynamic>.from(rows.first),
              );
              if (!_mounted) return;

              setState(() {
                _plan = updatedPlan;
              });

              if (updatedPlan.paymentCompletedByUser == true) {
                locator<RouterService>().navigateTo(FlipperAppRoute());
              }
            },
            onError: (error, stackTrace) => logSupabaseRealtimeError(
              error,
              source: 'plans finalize',
              stackTrace: stackTrace,
            ),
          );
    } catch (e) {
      if (!_mounted || !context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.flipperL10n.paymentFinalizeListenerError(e.toString()),
          ),
        ),
      );
    }
  }

  /// The connector bills a discount on the card rail as a Dodo discount code.
  /// An older connector ignores the code, so it reports whether it can.
  bool get _discountOnCard => _dodoHealth?.discountCodesForThisBuild ?? false;

  /// The code to send with a card payment, or null when the card pays full
  /// price (no code, or no on-demand support).
  String? get _cardDiscountCode =>
      _discountAmount > 0 && _discountOnCard ? _discountCode : null;

  /// Validates and applies a discount code
  Future<void> _validateDiscountCode(String code) async {
    if (code.trim().isEmpty) {
      setState(() {
        _discountError = null;
        _discountAmount = 0;
        _discountCode = null;
        _originalPrice = 0; // Reset original price when clearing discount
      });
      return;
    }

    setState(() {
      _isValidatingCode = true;
      _discountError = null;
    });

    try {
      final planPrice = _plan?.totalPrice?.toDouble() ?? 0;
      // Set _originalPrice to planPrice before making API calls to ensure we use current price
      _originalPrice = planPrice;

      final result = await ProxyService.strategy.validateDiscountCode(
        code: code.trim().toUpperCase(),
        planName: _plan?.selectedPlan ?? '',
        amount: _originalPrice,
      );

      if (mounted) {
        if (result['is_valid'] == true) {
          final discountType = result['discount_type'] as String;
          final discountValue = (result['discount_value'] as num).toDouble();

          final calculatedDiscount = ProxyService.strategy.calculateDiscount(
            originalPrice: _originalPrice,
            discountType: discountType,
            discountValue: discountValue,
          );

          setState(() {
            _discountCode = code.trim().toUpperCase();
            _discountAmount = calculatedDiscount;
            _discountError = null;
            _isValidatingCode = false;
          });

          talker.info(
            'Discount code applied: $code - ${discountType == 'percentage' ? '${discountValue}%' : 'RWF $discountValue'}',
          );
        } else {
          setState(() {
            _discountError = result['error_message'] as String?;
            _discountAmount = 0;
            _discountCode = null;
            _isValidatingCode = false;
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _discountError =
              context.flipperL10n.failedPaymentFailedToValidateCode;
          _discountAmount = 0;
          _discountCode = null;
          _isValidatingCode = false;
        });
      }
      talker.error('Error validating discount code: $e');
    }
  }

  Widget _buildDetailRow(String label, String value, {bool isTotal = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontWeight: isTotal ? FontWeight.bold : FontWeight.w500,
              fontSize: isTotal ? 16.0 : 14.0,
              color: isTotal ? Colors.black : Colors.grey[700],
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontWeight: isTotal ? FontWeight.bold : FontWeight.w600,
              fontSize: isTotal ? 16.0 : 14.0,
              color: isTotal ? Theme.of(context).primaryColor : Colors.black,
            ),
          ),
        ],
      ),
    );
  }

  String? _getPhoneNumberError(String value) {
    String digitsOnly = value.replaceAll(' ', '');
    if (digitsOnly.isEmpty) return null;
    final l10n = context.flipperL10n;
    if (!digitsOnly.startsWith('250'))
      return l10n.failedPaymentPhoneMustStartWith250;
    if (digitsOnly.length < 12) return l10n.failedPaymentPhoneMustBe12Digits;
    if (digitsOnly.length > 12) {
      return l10n.failedPaymentPhoneCannotExceed12Digits;
    }
    String prefix = digitsOnly.substring(3, 5);
    if (!['78', '79'].contains(prefix)) {
      return l10n.failedPaymentInvalidMtnPrefix;
    }
    return null;
  }

  /// A deliberately loose check: Dodo is the authority on whether it can send
  /// mail to an address, and rejecting a valid-but-unusual one here would block
  /// a payment for no reason.
  String? _getEmailError(String value) {
    final email = value.trim();
    if (email.isEmpty)
      return context.flipperL10n.failedPaymentCardEmailRequired;
    if (!email.contains('@') || email.startsWith('@') || email.endsWith('@')) {
      return context.flipperL10n.failedPaymentEnterValidEmail;
    }
    return null;
  }

  /// Sends the customer to Dodo's hosted checkout, then waits for the money.
  ///
  /// Nothing here sends a price: the connector prices the tier itself. An
  /// applied discount code travels as the code alone and, where the connector
  /// supports on-demand card subscriptions, is billed as a discounted
  /// subscription; elsewhere the card card says the card pays full price.
  Future<void> _handleCardPayment(Plan paymentPlan) async {
    final emailError = _getEmailError(_emailController.text);
    if (emailError != null) {
      setState(() {
        _emailError = emailError;
        isLoading = false;
      });
      return;
    }
    setState(() => _emailError = null);

    final result = await handleCardPayment(
      plan: paymentPlan,
      email: _emailController.text.trim(),
      discountCode: _cardDiscountCode,
    );

    if (!_mounted) return;

    switch (result.outcome) {
      case DodoCheckoutOutcome.entitled:
        // Already paid for — the plans stream would get here too, but not
        // waiting for it saves the customer a pointless spinner.
        locator<RouterService>().navigateTo(FlipperAppRoute());
        return;

      case DodoCheckoutOutcome.resubscribeRequired:
        setState(() {
          isLoading = false;
          _awaitingCardPayment = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.message ??
                  context.flipperL10n.paymentFinalizeSubscriptionEnded,
            ),
          ),
        );
        return;

      case DodoCheckoutOutcome.awaitingPayment:
      case DodoCheckoutOutcome.needsPaymentMethod:
        setState(() {
          isLoading = false;
          _awaitingCardPayment = true;
          _pendingCheckout = result.checkout;
          _cardWaitMessage = result.start?.reusedExisting == true
              ? context.flipperL10n.paymentFinalizeReusedCheckout
              : null;
        });
        _startCardPolling(result.planId);
        return;

      case DodoCheckoutOutcome.couldNotOpenLink:
        // handleCardPayment turns this into CardCheckoutUnavailable, so it is
        // unreachable here; kept so a new outcome cannot slip through silently.
        setState(() => isLoading = false);
        return;
    }
  }

  /// Polls the connector until the subscription is live.
  ///
  /// Belt and braces with the `plans` realtime stream this screen already
  /// listens to: the webhook flips `payment_completed_by_user` and the stream
  /// navigates, but a customer on a flaky connection — or a webhook that never
  /// lands — should not be stuck on this screen for the connector's whole
  /// 15-minute reconcile interval.
  Future<void> _startCardPolling(String planId) async {
    if (_cardPollRunning || planId.isEmpty) return;
    _cardPollRunning = true;

    final checkout = DodoCardCheckout(DodoClient(defaultPaymentsHttpClient));
    final status = await checkout.awaitEntitlement(
      planId,
      isCancelled: () => !_mounted || !_awaitingCardPayment,
    );

    _cardPollRunning = false;
    if (!_mounted || !_awaitingCardPayment) return;

    if (status?.entitled == true) {
      locator<RouterService>().navigateTo(FlipperAppRoute());
      return;
    }

    setState(() {
      _cardWaitMessage =
          status?.lastError ?? context.flipperL10n.paymentFinalizeNotSeenYet;
    });
  }

  /// The customer says they are done. Force a read-through to Dodo rather than
  /// waiting for the webhook.
  Future<void> _checkCardPaymentNow() async {
    final planId = _plan?.id;
    if (planId == null || planId.isEmpty) return;

    setState(() {
      isLoading = true;
      _cardWaitMessage = null;
    });

    try {
      final status = await DodoClient(
        defaultPaymentsHttpClient,
      ).syncSubscription(planId);
      if (!_mounted) return;
      if (status.entitled) {
        locator<RouterService>().navigateTo(FlipperAppRoute());
        return;
      }
      setState(() {
        isLoading = false;
        _cardWaitMessage = status.nextAction == DodoNextAction.resubscribe
            ? context.flipperL10n.paymentFinalizeDidNotGoThrough
            : context.flipperL10n.paymentFinalizeNotArrivedYet;
      });
    } on DodoException catch (e) {
      if (!_mounted) return;
      setState(() {
        isLoading = false;
        _cardWaitMessage = e.displayMessage;
      });
    } catch (e) {
      if (!_mounted) return;
      setState(() {
        isLoading = false;
        _cardWaitMessage = context.flipperL10n.paymentFinalizeCouldNotCheck(
          e.toString(),
        );
      });
    }
  }

  /// Shown after the customer has been handed to Dodo's checkout.
  ///
  /// Keeps the link on screen on purpose: the browser tab is easy to lose, and
  /// reopening the *same* link is what the connector's reuse rule is for — a
  /// fresh start would not put a second charge on the card, but it would create
  /// confusion this panel avoids entirely.
  Widget _buildCardWaitingPanel() {
    final link = _pendingCheckout?.paymentLink;

    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.blue[50],
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.blue[100]!),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.flipperL10n.paymentFinalizeWaitingForCard,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.blue[900],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              _cardWaitMessage ??
                  context.flipperL10n.paymentFinalizeFinishOnPage,
              style: TextStyle(fontSize: 13.5, color: Colors.blue[900]),
            ),
            if (link != null) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _reopenCheckout(link),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(context.flipperL10n.failedPaymentReopenPage),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _reopenCheckout(String link) async {
    final opened = await DodoCardCheckout(
      DodoClient(defaultPaymentsHttpClient),
    ).openPaymentLink(link);
    if (!_mounted || opened) return;
    setState(() {
      _cardWaitMessage = context.flipperL10n.failedPaymentCouldNotOpenPage;
    });
  }

  Widget _buildSectionTitle(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 12),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
          fontSize: 18,
        ),
        textAlign: TextAlign.left,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Text(
          l10n.paymentFinalizeCompletePayment,
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        centerTitle: true,
        elevation: 0,
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: constraints.maxWidth > 600 ? 200 : 20,
                  vertical: 24,
                ),
                child: Card(
                  elevation: 2,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildSectionTitle(
                          context,
                          _rail.isCard
                              ? l10n.paymentFinalizeCardPayment
                              : l10n.paymentFinalizeMomoPayment,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _rail.isCard
                              ? l10n.paymentFinalizeProcessedByCard
                              : l10n.paymentFinalizeProcessedByMomo,
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey[600],
                          ),
                        ),
                        // Shown only when the connector reports the card rail
                        // sellable: a deployment without Dodo configured sees
                        // this screen exactly as it was.
                        if (_cardAvailable) ...[
                          const SizedBox(height: 20),
                          PaymentRailSelector(
                            rail: _rail,
                            enabled: !isLoading && !_awaitingCardPayment,
                            onChanged: (rail) => setState(() {
                              _rail = rail;
                              _emailError = null;
                            }),
                          ),
                        ],
                        if (_plan != null) ...[
                          const SizedBox(height: 24),
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Colors.grey[100],
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l10n.paymentFinalizePlanSummary,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.grey[800],
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _buildDetailRow(
                                  l10n.failedPaymentPlan,
                                  _plan!.selectedPlan ??
                                      l10n.dashboardNotApplicable,
                                ),
                                if (_discountAmount > 0) ...[
                                  _buildDetailRow(
                                    l10n.subtotal,
                                    _originalPrice.toCurrencyFormatted(
                                      symbol: ProxyService.box
                                          .defaultCurrency(),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8.0,
                                    ),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              l10n.discount,
                                              style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 14.0,
                                                color: Colors.green,
                                              ),
                                            ),
                                            if (_discountCode != null) ...[
                                              const SizedBox(width: 4),
                                              Text(
                                                '($_discountCode)',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: Colors.grey[600],
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        Text(
                                          '-${_discountAmount.toCurrencyFormatted(symbol: ProxyService.box.defaultCurrency())}',
                                          style: const TextStyle(
                                            fontSize: 14.0,
                                            color: Colors.green,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                _buildDetailRow(
                                  _discountAmount > 0
                                      ? l10n.failedPaymentTotal
                                      : l10n.retailPrice,
                                  (_discountAmount > 0
                                              ? (_originalPrice -
                                                    _discountAmount)
                                              : _plan!.totalPrice)
                                          ?.toCurrencyFormatted(
                                            symbol: ProxyService.box
                                                .defaultCurrency(),
                                          ) ??
                                      l10n.dashboardNotApplicable,
                                  isTotal: _discountAmount > 0,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          CouponToggle(
                            onCodeChanged: _validateDiscountCode,
                            errorMessage: _discountError,
                            isValidating: _isValidatingCode,
                          ),
                        ],
                        if (_rail.isMomo) ...[
                          const SizedBox(height: 24),
                          Material(
                            color: Colors.grey[100],
                            borderRadius: BorderRadius.circular(12),
                            clipBehavior: Clip.antiAlias,
                            child: SwitchListTile(
                              title: Text(
                                l10n.paymentFinalizeUseDifferentPhone,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              subtitle: Text(
                                l10n.paymentFinalizeSpecifyDifferentNumber,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.grey[600],
                                ),
                              ),
                              value: useCustomPhoneNumber,
                              onChanged: (bool value) {
                                setState(() {
                                  useCustomPhoneNumber = value;
                                  if (!value) {
                                    phoneNumberController.clear();
                                    ProxyService.box.writeString(
                                      key: "customPhoneNumberForPayment",
                                      value: '',
                                    );
                                  }
                                });
                              },
                              activeColor: Theme.of(
                                context,
                              ).colorScheme.primary,
                            ),
                          ),
                          if (useCustomPhoneNumber) ...[
                            const SizedBox(height: 20),
                            TextField(
                              onChanged: (value) {
                                String digitsOnly = value.replaceAll(
                                  RegExp(r'\\D'),
                                  '',
                                );
                                if (digitsOnly.length >= 1 &&
                                    !digitsOnly.startsWith('250')) {
                                  if (digitsOnly.startsWith('0')) {
                                    digitsOnly = '25$digitsOnly';
                                  } else {
                                    digitsOnly = '250$digitsOnly';
                                  }
                                }

                                String formattedNumber = '';
                                for (int i = 0; i < digitsOnly.length; i++) {
                                  if (i == 3 || i == 6 || i == 9) {
                                    formattedNumber += ' ';
                                  }
                                  formattedNumber += digitsOnly[i];
                                }

                                phoneNumberController.value = TextEditingValue(
                                  text: formattedNumber,
                                  selection: TextSelection.collapsed(
                                    offset: formattedNumber.length,
                                  ),
                                );

                                ProxyService.box.writeString(
                                  key: "customPhoneNumberForPayment",
                                  value: digitsOnly,
                                );
                              },
                              controller: phoneNumberController,
                              decoration: InputDecoration(
                                labelText: l10n.paymentFinalizeMtnPhoneNumber,
                                hintText: '250 78 123 4567',
                                prefixIcon: const Icon(Icons.phone_android),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                    width: 2,
                                  ),
                                ),
                                errorText: _getPhoneNumberError(
                                  phoneNumberController.text,
                                ),
                                helperText: l10n.paymentFinalizeMtnPhoneHelper,
                                suffixIcon:
                                    phoneNumberController.text.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear),
                                        onPressed: () {
                                          phoneNumberController.clear();
                                          ProxyService.box.writeString(
                                            key: "customPhoneNumberForPayment",
                                            value: '',
                                          );
                                          setState(() {});
                                        },
                                      )
                                    : null,
                              ),
                              keyboardType: TextInputType.phone,
                              maxLength: 15,
                              buildCounter:
                                  (
                                    context, {
                                    required currentLength,
                                    required isFocused,
                                    maxLength,
                                  }) {
                                    return null;
                                  },
                              inputFormatters: [
                                FilteringTextInputFormatter.allow(
                                  RegExp(r'[\d ]'),
                                ),
                              ],
                            ),
                          ],
                        ],
                        if (_rail.isCard) ...[
                          const SizedBox(height: 24),
                          PaymentCardCheckoutCard(
                            flat: true,
                            emailController: _emailController,
                            emailError: _emailError,
                            isTestMode: _dodoHealth?.isTestMode ?? false,
                            discountApplied: _discountAmount > 0,
                            discountOnCard: _discountOnCard,
                            discountedTotal: _discountAmount > 0
                                ? (_originalPrice - _discountAmount)
                                      .toCurrencyFormatted(
                                        symbol: ProxyService.box
                                            .defaultCurrency(),
                                      )
                                : null,
                            onEmailChanged: (_) {
                              if (_emailError != null) {
                                setState(() => _emailError = null);
                              }
                            },
                          ),
                        ],
                        if (_awaitingCardPayment) _buildCardWaitingPanel(),
                        const SizedBox(height: 32),
                        SizedBox(
                          height: 54,
                          child: ElevatedButton(
                            onPressed: isLoading ? null : _handlePayment,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Theme.of(
                                context,
                              ).colorScheme.primary,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: isLoading
                                ? const SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        Colors.white,
                                      ),
                                      strokeWidth: 3,
                                    ),
                                  )
                                : Text(
                                    _awaitingCardPayment
                                        ? l10n.paymentFinalizeIHavePaid
                                        : _rail.isCard
                                        ? l10n.paymentFinalizeContinueToPage
                                        : l10n.paymentFinalizeCompletePayment,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                          ),
                        ),
                        if (_awaitingCardPayment) ...[
                          const SizedBox(height: 10),
                          TextButton(
                            onPressed: isLoading
                                ? null
                                : () => setState(() {
                                    // Abandons the wait, not the subscription:
                                    // the pending Dodo subscription stays, and
                                    // tapping again reopens *its* link rather
                                    // than creating a second one.
                                    _awaitingCardPayment = false;
                                    _cardWaitMessage = null;
                                  }),
                            child: Text(l10n.paymentFinalizeUseDifferentMethod),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _handlePayment() async {
    // Already on Dodo's page: the button is a "check now", not a second start.
    // Starting again would be safe — the connector returns the pending
    // subscription rather than creating one — but asking is faster and does not
    // reopen a browser the customer is already looking at.
    if (_awaitingCardPayment) {
      await _checkCardPaymentNow();
      return;
    }

    setState(() {
      isLoading = true;
    });
    try {
      Plan? paymentPlan = await ProxyService.strategy.getPaymentPlan(
        businessId: (await ProxyService.strategy.activeBusiness())!.id,
      );

      talker.warning("CurrentPaymentPlan: $paymentPlan");

      int finalPrice = 0;
      if (_discountAmount > 0) {
        finalPrice = (_originalPrice - _discountAmount).toInt();
      } else if (ProxyService.box.couponCode() != null) {
        // Fallback to legacy check if legacy coupon is present
        final planPrice = paymentPlan?.totalPrice?.toDouble() ?? 0.0;
        final discountRate = ProxyService.box.discountRate() ?? 0.0;
        finalPrice = (planPrice - ((planPrice * discountRate) / 100)).toInt();
      } else {
        finalPrice = paymentPlan?.totalPrice?.toInt() ?? 0;
      }

      if (paymentPlan == null) {
        throw Exception("Payment plan is null");
      }

      if (_rail.isCard) {
        await _handleCardPayment(paymentPlan);
      } else {
        // A new plan has no arrears: the charge is one (discounted) period.
        await handleMomoPayment(
          finalPrice,
          plan: paymentPlan,
          periodPrice: finalPrice,
        );
      }
    } on CardCheckoutUnavailable catch (e) {
      // No money moved and none will. Offering Mobile Money is the useful next
      // step here, not "try again" — a device that cannot open a browser will
      // not open one on the second tap either.
      talker.warning('Card checkout unavailable: ${e.message}');
      if (_mounted) {
        setState(() {
          isLoading = false;
          _pendingCheckout = e.checkout ?? _pendingCheckout;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } on DodoException catch (e) {
      talker.warning('Card payment refused: $e');
      if (_mounted) {
        setState(() {
          isLoading = false;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.displayMessage)));
      }
    } on MomoPreapprovalDeclined catch (e) {
      // Consent was refused, so nothing was charged. Worth its own message:
      // "failed to initiate payment" reads like a fault at our end and invites
      // a retry that will be refused the same way.
      talker.warning('Pre-approval declined: ${e.message}');
      if (_mounted) {
        setState(() {
          isLoading = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.flipperL10n.paymentFinalizeApproveMomo(e.message),
            ),
          ),
        );
      }
    } catch (e, s) {
      talker.warning(e.toString());
      talker.error(s.toString());
      if (_mounted) {
        setState(() {
          isLoading = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.flipperL10n.paymentFinalizeFailedToInitiate(e.toString()),
            ),
          ),
        );
      }
    }
  }
}
