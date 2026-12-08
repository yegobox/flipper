import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart' as talker_import;
import 'package:flipper_routing/app.locator.dart';
import 'package:flipper_routing/app.router.dart';
import 'package:flipper_services/PaymentHandler.dart';
import 'package:flipper_services/dodo/dodo_availability.dart';
import 'package:flipper_services/dodo/dodo_client.dart';
import 'package:flipper_services/dodo/dodo_models.dart';
import 'package:flipper_services/dodo/dodo_subscription.dart';
import 'package:flipper_services/payment_rail.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/supabase_realtime_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flipper_models/models/subscription_plan.dart';
import 'package:flipper_models/models/subscription_plan_template.dart';
import 'package:flipper_payments/flipper_payments.dart'
    show BillingCadence, defaultPaymentsHttpClient;
import 'package:supabase_models/brick/repository.dart';
import 'package:stacked_services/stacked_services.dart';
import 'package:flipper_dashboard/payment/payment_format.dart';
import 'package:flipper_dashboard/payment/payment_support.dart';
import 'package:flipper_dashboard/payment/payment_tokens.dart';
import 'package:flipper_dashboard/payment/payment_typography.dart';
import 'package:flipper_dashboard/payment/widgets/payment_widgets.dart';
import 'package:flipper_ui/flipper_ui.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flipper_models/sync/capella/mixins/settings_mixin.dart';
import 'package:talker_flutter/talker_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Pay stopped before any money moved: the server's amount due is above the
/// total shown, or could not be read. See `_confirmAmountDue`.
class _ChargeNotConfirmed implements Exception {
  const _ChargeNotConfirmed(this.message);

  final String message;
}

/// What one Pay tap charges and saves, read once when the tap starts.
///
/// Every await in a checkout lets the screen change underneath it: a plan
/// tile, a discount, a live `plans` row, a fresh amount due. Reading the
/// plan, the charge or the period price again after one is how a checkout
/// could confirm 5,000 for Mobile and then save Mobile at Business's price.
/// So both rails read them only from here.
class _Checkout {
  const _Checkout({
    required this.plan,
    required this.effectivePlan,
    required this.switched,
    required this.templateId,
    required this.cadence,
    required this.switchPrice,
    required this.addons,
    required this.charge,
    required this.discount,
    required this.periodPrice,
    required this.cardDiscountCode,
  });

  /// The saved plan Pay was tapped on.
  final Plan plan;

  /// The plan paid for: [plan], or the switch chosen on screen.
  final Plan effectivePlan;

  /// The screen's choice differs from [plan], so it is saved first.
  final bool switched;

  /// The chosen tier, cadence, catalogue price and add-on names, as the
  /// switch save records them.
  final String? templateId;
  final BillingCadence cadence;
  final double switchPrice;
  final List<String> addons;

  /// The total shown before the discount; the amount due is checked
  /// against it, and it is what is charged.
  final double charge;
  final double discount;

  /// What the plan row keeps as `total_price` (see `_periodPriceForRow`).
  final int periodPrice;
  final String? cardDiscountCode;
}

class FailedPayment extends StatefulWidget {
  const FailedPayment({Key? key}) : super(key: key);

  @override
  _FailedPaymentState createState() => _FailedPaymentState();
}

class _FailedPaymentState extends State<FailedPayment>
    with PaymentHandler, CapellaSettingsMixin, TickerProviderStateMixin {
  late final TextEditingController _phoneNumberController;
  late AnimationController _shakeController;
  late AnimationController _fadeController;
  late AnimationController _pulseController;
  late Animation<double> _shakeAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<double> _pulseAnimation;

  @override
  Repository get repository => Repository();

  @override
  Talker get talker => talker_import.talker;

  @override
  DittoService get dittoService => DittoService.instance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Move error handling here if needed, or ensure _setupPlanSubscription defers SnackBar
  }

  bool _isLoading = true;
  String? _errorMessage;
  Plan? _plan;
  bool _usePhoneNumber = false;
  bool _mounted = true;
  bool _waitingForPaymentCompletion = false;
  Timer? _paymentTimeoutTimer;
  Timer? _paymentCompletionPollTimer;
  StreamSubscription<List<Map<String, dynamic>>>? _subscription;
  bool _amountDueInFlight = false;

  /// A plan id whose amount due was asked for while a request was in flight.
  /// Kept (latest wins) so the answer shown is never the one for a stale plan.
  String? _amountDueQueuedPlanId;

  // Discount code state
  String? _discountCode;
  double _discountAmount = 0;
  bool _isValidatingCode = false;
  String? _discountError;

  /// How the applied code discounts (`percentage`/fixed and its value), so the
  /// same discount can be priced on one period for the plan row.
  String? _discountType;
  double _discountValue = 0;

  /// The code last typed, valid or not, so a plan change can check it again.
  String _enteredDiscountCode = '';

  /// Bumped per validation: an answer for an older code or price is dropped.
  int _discountValidation = 0;

  // Skip payment limit state - managed by CapellaSettingsMixin
  PaymentSkipSettings? _skipSettings;
  bool _isLoadingSkipCount = true;

  // Plan switching state - allows user to switch/upgrade plan before retry
  SubscriptionPlanCatalog? _catalog;
  String? _switchPlanTemplateId;
  BillingCadence _switchPlanCadence = BillingCadence.monthly;
  final Set<String> _switchPlanAddonSlugs = {};
  bool _planWasActive = false;
  bool _catalogLoadFailed = false;

  /// Matches backend [calculateAccumulatedDueAmount] / MTN validation; null until loaded.
  double? _chargeBaseRwf;

  /// The server's amount due, shown after a Pay tap found it above the total
  /// on screen (a lapsed row owes arrears the catalogue price leaves out).
  /// The next tap charges it; any change of plan clears it.
  double? _acceptedDue;

  // ── card rail (Dodo Payments) ─────────────────────────────────────────────
  //
  // This screen is where switching rails matters most: a customer whose MoMo
  // charge keeps failing is exactly the customer a card is for. Everything here
  // is additive — with the card rail unavailable, `_cardAvailable` stays false,
  // nothing new renders, and the retry path below is the one that shipped.
  PaymentRail _rail = PaymentRail.mtnMomo;
  bool _cardAvailable = false;
  DodoHealth? _dodoHealth;
  final TextEditingController _emailController = TextEditingController();
  String? _emailError;
  DodoCheckout? _pendingCheckout;

  /// The discount code [_pendingCheckout] was opened with; null for a
  /// full-price one, or one resumed from the connector.
  String? _pendingCheckoutCode;

  /// Bumped whenever a card wait starts or is abandoned. A poll only acts
  /// while the number it started with is current, so a wait the customer left
  /// can never end the one they started next (card or Mobile Money).
  int _cardWaitAttempt = 0;
  bool _railInitialisedFromPlan = false;

  @override
  void initState() {
    super.initState();
    _phoneNumberController = TextEditingController();

    // Initialize animations for UI enhancement
    _shakeController = AnimationController(
      duration: const Duration(milliseconds: 800),
      vsync: this,
    );
    _fadeController = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );

    _shakeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _shakeController, curve: Curves.elasticOut),
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _fadeController, curve: Curves.easeInOut),
    );

    _pulseController = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    )..repeat(reverse: true);
    _pulseAnimation = Tween<double>(begin: 0.85, end: 1.05).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    // Keep original setup logic intact
    _loadPlanCatalog();
    _setupPlanSubscription();
    _loadSkipCount();
    _fadeController.forward();
    _probeCardRail();
    _prefillBillingEmail();
  }

  /// Asks the connector whether card payment is sellable here. Never throws:
  /// an unreachable connector simply means no card option.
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
    _syncRailWithPlan();
  }

  /// Resume the waiting state when a checkout is already in flight.
  ///
  /// Tapping "Pay by card" hands off to the browser, and the OS is free to stop
  /// or recreate the Flutter view while the customer is on Dodo's page. When
  /// they come back, `initState` has run fresh — `_waitingForPaymentCompletion`
  /// is false — so the screen renders as if nothing were pending and shows no
  /// sign that a payment is being confirmed.
  ///
  /// The connector already knows: a `pending` subscription still holding a usable
  /// payment link *is* an unfinished checkout. Asking it on load is what makes
  /// the waiting state survive the hand-off.
  ///
  /// Deliberately does not resume for a terminal or entitled subscription —
  /// there is nothing to wait for — and never for the MoMo rail, whose waiting
  /// state is a bounded five-minute poll with different semantics.
  Future<void> _resumeCardCheckoutIfPending() async {
    if (!_cardAvailable || _waitingForPaymentCompletion) return;
    final planId = _plan?.id;
    if (planId == null || planId.isEmpty) return;
    if (!_rail.isCard) return;

    final DodoSubscriptionStatus status;
    try {
      // Cheap: the connector answers from its own row, with no Dodo round trip.
      status = await DodoClient(
        defaultPaymentsHttpClient,
      ).subscriptionForPlan(planId);
    } catch (e) {
      // No subscription yet, or the connector is unreachable. Either way there
      // is nothing to resume, and this must never block the screen.
      talker.info('No Dodo checkout to resume for plan $planId: $e');
      return;
    }

    if (!_mounted || status.entitled) return;
    final resumable =
        status.nextAction == DodoNextAction.openPaymentLink ||
        status.nextAction == DodoNextAction.updatePaymentMethod;
    if (!resumable || !status.checkout.hasLink) return;

    talker.info(
      'Resuming an in-flight Dodo checkout for plan $planId '
      '(${status.status}/${status.nextAction.name})',
    );
    setState(() {
      _waitingForPaymentCompletion = true;
      _pendingCheckout = status.checkout;
      _pendingCheckoutCode = null;
    });
    _startCardPolling(planId);
  }

  /// Preselects the rail the plan is already on.
  ///
  /// A customer whose subscription is a Dodo one should land on the card tab —
  /// asking them to re-pick it every time is how a retry ends up on the wrong
  /// rail. Runs once, and only towards `card`: [PaymentRail.fromWire] answers
  /// `mtnMomo` for every legacy value, so this can never move an existing MoMo
  /// plan anywhere.
  void _syncRailWithPlan() {
    if (_railInitialisedFromPlan || !_cardAvailable) return;
    final plan = _plan;
    if (plan == null) return;
    _railInitialisedFromPlan = true;
    final railFromPlan = PaymentRail.fromWire(plan.paymentMethod);
    if (railFromPlan.isCard && _rail.isMomo) {
      setState(() => _rail = railFromPlan);
    }
    // Both the rail and the plan are known now, which is what the resume check
    // needs. Fire-and-forget: it must not delay the screen.
    unawaited(_resumeCardCheckoutIfPending());
  }

  Future<void> _prefillBillingEmail() async {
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

  /// Loose on purpose — Dodo is the authority on deliverability, and rejecting
  /// an unusual but valid address here would block a payment for no reason.
  String? _getEmailError(String value) {
    final email = value.trim();
    if (email.isEmpty)
      return context.flipperL10n.failedPaymentCardEmailRequired;
    if (!email.contains('@') || email.startsWith('@') || email.endsWith('@')) {
      return context.flipperL10n.failedPaymentEnterValidEmail;
    }
    return null;
  }

  Future<void> _loadSkipCount() async {
    try {
      final businessId = (await ProxyService.strategy.activeBusiness())?.id;
      if (businessId == null) {
        talker.error('No active business found');
        if (mounted) {
          setState(() {
            _isLoadingSkipCount = false;
          });
        }
        return;
      }

      final settings = await getPaymentSkipSettings(businessId: businessId);
      if (mounted) {
        setState(() {
          _skipSettings = settings;
          _isLoadingSkipCount = false;
        });
      }
    } catch (e) {
      talker.error('Error loading skip count: $e');
      if (mounted) {
        setState(() {
          _isLoadingSkipCount = false;
        });
      }
    }
  }

  Future<void> _incrementSkipCount() async {
    try {
      final businessId = (await ProxyService.strategy.activeBusiness())?.id;
      if (businessId == null) {
        talker.error('No active business found');
        return;
      }

      await incrementPaymentSkipCount(businessId: businessId);

      // Wait a bit for Ditto to sync the change
      await Future.delayed(const Duration(milliseconds: 300));

      // Reload settings to get updated count
      final settings = await getPaymentSkipSettings(businessId: businessId);
      if (mounted) {
        setState(() {
          _skipSettings = settings;
        });
      }
    } catch (e) {
      talker.error('Error incrementing skip count: $e');
    }
  }

  bool get _canSkip {
    return _isLoadingSkipCount ||
        (_skipSettings?.skipCount ?? 0) < (_skipSettings?.maxSkipsAllowed ?? 5);
  }

  int get _remainingSkips {
    return (_skipSettings?.maxSkipsAllowed ?? 5) -
        (_skipSettings?.skipCount ?? 0);
  }

  SubscriptionPlanTemplate? get _selectedSwitchTemplate =>
      _catalog?.byId(_switchPlanTemplateId);

  List<String> get _switchPlanAdditionalServices {
    final template = _selectedSwitchTemplate;
    if (template == null) return const [];
    return _switchPlanAddonSlugs
        .map((slug) => template.addonBySlug(slug)?.name)
        .whereType<String>()
        .toList();
  }

  Future<void> _loadPlanCatalog() async {
    try {
      final catalog = await ProxyService.strategy.getSubscriptionPlanCatalog();
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _catalogLoadFailed = false;
        if (_switchPlanTemplateId == null) {
          _switchPlanTemplateId = catalog.firstOrNull?.id;
        }
        if (_plan != null) {
          _initSwitchPlanFromPlan(_plan);
        }
      });
    } catch (e) {
      talker.error('Failed to load subscription plan catalog: $e');
      // Without a catalogue an unpriced plan has nothing to offer, so the
      // screen shows a Retry instead of "Choose a plan" over an empty list.
      if (mounted) setState(() => _catalogLoadFailed = true);
    }
  }

  void _retryPlanCatalog() {
    setState(() => _catalogLoadFailed = false);
    unawaited(_loadPlanCatalog());
  }

  SubscriptionPlanTemplate? _switchTemplateForPlan(Plan? plan) {
    if (_catalog == null) return null;
    if (plan == null) return _catalog!.firstOrNull;
    return _catalog!.byId(plan.planTemplateId) ??
        _catalog!.byName(plan.selectedPlan) ??
        _catalog!.firstOrNull;
  }

  Set<String> _savedAddonSlugsForPlan(Plan plan) {
    final template = _switchTemplateForPlan(plan);
    if (template == null) return const {};
    final savedNames =
        plan.addons?.map((a) => a.addonName).whereType<String>().toSet() ??
        const {};
    return template.addons
        .where((addon) => savedNames.contains(addon.name))
        .map((addon) => addon.slug)
        .toSet();
  }

  /// A free plan: the nightly `keep_plans_alive` job's marker
  /// (`payment_method 'FREE'`) or a stored price of 0. A NULL price is unknown,
  /// and unknown is never free (Flipper-Database #32).
  bool _isFreePlan(Plan plan) =>
      plan.paymentMethod?.trim().toUpperCase() == 'FREE' ||
      (plan.totalPrice != null && plan.totalPrice! <= 0);

  /// No stored price to charge: a free plan, or a legacy row whose price is
  /// NULL. Either way the catalogue prices it, so it is never the 0 RWF it
  /// would otherwise charge.
  bool _isUnpricedPlan(Plan plan) =>
      _isFreePlan(plan) || plan.totalPrice == null;

  /// The plan's own tier, when the catalogue knows it and prices it above 0
  /// at [cadence]. A legacy Business+HR row keeps Business+HR this way rather
  /// than being moved to the first tier.
  SubscriptionPlanTemplate? _savedPaidTemplate(
    Plan plan,
    BillingCadence cadence,
  ) {
    final saved =
        _catalog?.byId(plan.planTemplateId) ??
        _catalog?.byName(plan.selectedPlan);
    if (saved == null || saved.calculateTotalFor(cadence: cadence) <= 0) {
      return null;
    }
    return saved;
  }

  /// The first catalogue template that costs something at [cadence], else the
  /// first one. Preselecting the free plan would show 0 RWF.
  SubscriptionPlanTemplate? _firstPaidTemplate(BillingCadence cadence) {
    for (final template in _catalog?.templates ?? const []) {
      if (template.calculateTotalFor(cadence: cadence) > 0) return template;
    }
    return _catalog?.firstOrNull;
  }

  /// Nothing to charge: an unpriced plan before a paid one is picked (or
  /// while the catalogue loads). Pay would ask Mobile Money or the card page
  /// for 0 RWF.
  bool get _mustChoosePlan {
    final plan = _plan;
    return plan != null &&
        _isUnpricedPlan(plan) &&
        _baseChargeBeforeDiscount(plan) <= 0;
  }

  /// The catalogue failed to load, or nothing in it costs more than 0 at the
  /// chosen cadence: there is no plan to choose, so offer a Retry.
  bool get _noPaidPlanToOffer {
    if (_catalogLoadFailed) return true;
    final templates = _catalog?.templates;
    if (templates == null) return false;
    return !templates.any(
      (t) => t.calculateTotalFor(cadence: _switchPlanCadence) > 0,
    );
  }

  /// Initialize plan switch state from current plan
  void _initSwitchPlanFromPlan(Plan? plan) {
    if (plan == null) return;
    // `rule` first: `is_yearly_plan` cannot express a daily plan, so reading it
    // alone is what made a daily subscription show as Monthly here.
    _switchPlanCadence = plan.rule != null
        ? BillingCadence.fromWire(plan.rule)
        : ((plan.isYearlyPlan ?? false)
              ? BillingCadence.yearly
              : BillingCadence.monthly);
    final unpriced = _isUnpricedPlan(plan);
    final savedPaid = unpriced
        ? _savedPaidTemplate(plan, _switchPlanCadence)
        : null;
    final template = !unpriced
        ? _switchTemplateForPlan(plan)
        : savedPaid ?? _firstPaidTemplate(_switchPlanCadence);
    _switchPlanTemplateId = template?.id ?? _catalog?.firstOrNull?.id;
    // A different tier starts with no add-ons: they belong to the saved one.
    _switchPlanAddonSlugs
      ..clear()
      ..addAll(
        !unpriced || savedPaid != null
            ? _savedAddonSlugsForPlan(plan)
            : const <String>{},
      );
    _planWasActive = _isPlanStillActive(plan);
  }

  bool _isPlanStillActive(Plan plan) {
    final next = plan.nextBillingDate;
    if (next == null) return false;
    try {
      final d = DateTime.parse(next.toString().split('T')[0]);
      return d.isAfter(DateTime.now());
    } catch (_) {
      return false;
    }
  }

  /// Charge base before discounts: server accumulated due, or catalogue when switching plan.
  double _baseChargeBeforeDiscount(Plan plan) {
    final accepted = _acceptedDue;
    if (accepted != null) return accepted;
    if (_switchUiDiffersFromPlan(plan)) {
      return _calculateSwitchPlanPrice();
    }
    return _chargeBaseRwf ?? plan.totalPrice?.toDouble() ?? 0.0;
  }

  /// The amount Pay charges, by the same sum [_retryPayment] uses.
  double _totalDisplayAmount(Plan plan) =>
      _baseChargeBeforeDiscount(plan) - _discountAmount;

  Future<void> _refreshAmountDue(String planId) async {
    // Every `plans` stream emission lands here. One request at a time, but an
    // update that arrives mid-request is queued rather than dropped: the row
    // may have changed what is owed, and no later event is guaranteed.
    if (_amountDueInFlight) {
      _amountDueQueuedPlanId = planId;
      return;
    }
    _amountDueInFlight = true;
    try {
      final amt = await _fetchAmountDue(planId);
      if (!_mounted) return;
      // A newer plan update is waiting; its answer supersedes this one.
      if (_amountDueQueuedPlanId != null) return;
      if (amt != null) {
        setState(() {
          _chargeBaseRwf = amt;
        });
      }
    } catch (e) {
      talker.error('Failed to load amount due: $e');
    } finally {
      _amountDueInFlight = false;
      final queued = _amountDueQueuedPlanId;
      _amountDueQueuedPlanId = null;
      if (queued != null && _mounted) unawaited(_refreshAmountDue(queued));
    }
  }

  /// What the server says [planId] owes now, or null when it does not say.
  Future<double?> _fetchAmountDue(String planId) async {
    final data = await ProxyService.ht.getPlanAmountDue(
      flipperHttpClient: ProxyService.http,
      planId: planId,
    );
    // data-connector answers `totalAmountDue`; `amountDue` is the old
    // flipper-turbo name.
    final raw = data?['totalAmountDue'] ?? data?['amountDue'];
    return raw is num ? raw.toDouble() : double.tryParse('$raw');
  }

  /// Never charge more than the screen shows.
  ///
  /// Both rails call this after the pre-pay save and before any money moves.
  /// The server prices the charge from the plan row and its lapsed date, so a
  /// lapsed row can owe arrears on top of the one period the catalogue price
  /// shows. When the amount due is above the total shown, it becomes the total
  /// shown and nothing is charged: the shop taps Pay again to accept it. A
  /// failed read also charges nothing.
  Future<void> _confirmAmountDue(_Checkout checkout) async {
    final l10n = context.flipperL10n;
    final shown = checkout.charge;
    double? due;
    try {
      due = await _fetchAmountDue(checkout.plan.id!);
    } catch (e) {
      talker.error('Could not confirm the amount due: $e');
    }
    if (due == null) {
      throw _ChargeNotConfirmed(l10n.failedPaymentAmountDueCheckFailed);
    }
    if (due.round() <= shown.round()) return;
    if (_mounted) setState(() => _acceptedDue = due);
    // A discount was priced on the old total.
    unawaited(_validateDiscountCode(_enteredDiscountCode));
    throw _ChargeNotConfirmed(
      l10n.failedPaymentAmountDueChanged(formatPaymentTotal(due)),
    );
  }

  /// Says why Pay stopped, with nothing charged, and leaves Pay available.
  void _showChargeNotConfirmed(BuildContext context, _ChargeNotConfirmed e) {
    setState(() {
      _isLoading = false;
      _errorMessage = e.message;
    });
    showCustomSnackBarUtil(
      context,
      e.message,
      backgroundColor: PaymentTokens.loss,
      showCloseButton: true,
    );
  }

  /// Calculate price for switched plan from Supabase catalogue.
  double _calculateSwitchPlanPrice() {
    final template = _selectedSwitchTemplate;
    if (template == null) return 0;
    return template.calculateTotalFor(
      cadence: _switchPlanCadence,
      selectedAddonSlugs: _switchPlanAddonSlugs,
    );
  }

  /// True when the switch-plan UI does not match the saved plan (user changed tier, billing cycle, or add-ons).
  /// An unpriced plan always differs: the catalogue plan chosen is what Pay
  /// charges and saves, never the stored 0 or NULL.
  bool _switchUiDiffersFromPlan(Plan p) {
    if (_isUnpricedPlan(p)) return true;
    final savedTemplate = _switchTemplateForPlan(p);
    if (_switchPlanTemplateId != savedTemplate?.id) return true;
    if (_switchPlanCadence != BillingCadence.fromWire(p.rule)) return true;
    final savedSlugs = _savedAddonSlugsForPlan(p);
    if (savedSlugs.length != _switchPlanAddonSlugs.length) return true;
    for (final slug in _switchPlanAddonSlugs) {
      if (!savedSlugs.contains(slug)) return true;
    }
    return false;
  }

  /// Build plan for retry: when the user did not change anything in the switch UI, keep the saved
  /// plan's [totalPrice], [rule], and tiers — do not replace with catalogue [_calculateSwitchPlanPrice].
  Plan _buildEffectivePlanForRetry() {
    final base = _plan!;
    if (!_switchUiDiffersFromPlan(base)) {
      return base;
    }
    final template = _selectedSwitchTemplate;
    final price = _calculateSwitchPlanPrice();
    return Plan(
      id: base.id,
      businessId: base.businessId,
      branchId: base.branchId,
      selectedPlan: template?.name ?? base.selectedPlan,
      planTemplateId: template?.id ?? base.planTemplateId,
      additionalDevices: base.additionalDevices ?? 0,
      isYearlyPlan: _switchPlanCadence.isYearly,
      totalPrice: price.toInt(),
      createdAt: base.createdAt,
      paymentCompletedByUser: base.paymentCompletedByUser,
      rule: _switchPlanCadence.wireValue,
      // 'FREE' is not a rail: the paid plan is paid by Mobile Money or card.
      paymentMethod: _isFreePlan(base)
          ? 'MTNMOMO'
          : (base.paymentMethod ?? 'MTNMOMO'),
      nextBillingDate: base.nextBillingDate,
      numberOfPayments: base.numberOfPayments ?? 1,
      // What the screen shows, so the card rail bills and records the same
      // add-ons the Mobile Money save does.
      addons: [
        for (final name in _switchPlanAdditionalServices)
          PlanAddon(planId: base.id, addonName: name),
      ],
      phoneNumber: base.phoneNumber,
      externalId: base.externalId,
      paymentStatus: base.paymentStatus,
      lastProcessedAt: base.lastProcessedAt,
      lastError: base.lastError,
      updatedAt: base.updatedAt,
      lastUpdated: base.lastUpdated,
      processingStatus: base.processingStatus,
    );
  }

  /// Reads, at the Pay tap, everything a checkout of [plan] charges and
  /// saves. See [_Checkout].
  _Checkout _startCheckout(Plan plan) => _Checkout(
    plan: plan,
    effectivePlan: _buildEffectivePlanForRetry(),
    switched: _switchUiDiffersFromPlan(plan),
    templateId: _selectedSwitchTemplate?.id,
    cadence: _switchPlanCadence,
    switchPrice: _calculateSwitchPlanPrice(),
    addons: _switchPlanAdditionalServices,
    charge: _baseChargeBeforeDiscount(plan),
    discount: _discountAmount,
    periodPrice: _periodPriceForRow(plan),
    cardDiscountCode: _cardDiscountCode,
  );

  @override
  void dispose() {
    _mounted = false;
    _subscription?.cancel();
    _phoneNumberController.dispose();
    _emailController.dispose();
    _shakeController.dispose();
    _fadeController.dispose();
    _pulseController.dispose();
    _paymentTimeoutTimer?.cancel();
    _paymentCompletionPollTimer?.cancel();
    super.dispose();
  }

  // Keep original validation logic exactly as is
  String? _getPhoneNumberError(String value) {
    String digitsOnly = value.replaceAll(' ', '');

    if (digitsOnly.isEmpty) {
      return null;
    }

    if (!digitsOnly.startsWith('250')) {
      return context.flipperL10n.failedPaymentPhoneMustStartWith250;
    }

    if (digitsOnly.length < 12) {
      return context.flipperL10n.failedPaymentPhoneMustBe12Digits;
    }

    if (digitsOnly.length > 12) {
      return context.flipperL10n.failedPaymentPhoneCannotExceed12Digits;
    }

    String prefix = digitsOnly.substring(3, 5);
    if (!['78', '79'].contains(prefix)) {
      return context.flipperL10n.failedPaymentInvalidMtnPrefix;
    }

    return null;
  }

  // Keep original setup logic exactly as is
  Future<void> _setupPlanSubscription() async {
    try {
      // Avoid an infinite spinner when Brick, Ditto, or Supabase never completes (e.g. flaky network).
      final businessId = (await ProxyService.strategy.activeBusiness().timeout(
        const Duration(seconds: 15),
      ))?.id;
      if (businessId == null) throw Exception('No active business');

      final fetchedPlan = await ProxyService.strategy
          .getPaymentPlan(
            businessId: businessId,
            fetchOnline: true,
            preferFresh: true,
          )
          .timeout(const Duration(seconds: 30));

      if (!_mounted) return;

      // Auto-enable phone input when plan and business have no phone.
      // Use strategy.getBusiness (local Brick cache) instead of Supabase so it works offline.
      final planPhone = fetchedPlan?.phoneNumber?.trim();
      String? businessPhone;
      if ((planPhone == null || planPhone.isEmpty) &&
          fetchedPlan?.businessId != null) {
        try {
          final biz = await ProxyService.strategy.getBusiness(
            businessId: fetchedPlan!.businessId!,
          );
          businessPhone = biz?.phoneNumber?.trim();
          // Fallback: try Ditto user_access when strategy returns null (e.g. Capella)
          if ((businessPhone == null || businessPhone.isEmpty) &&
              ProxyService.ditto.isReady()) {
            final userId = ProxyService.box.getUserId();
            if (userId != null) {
              final userAccess = await ProxyService.ditto.getUserAccess(userId);
              if (userAccess != null && userAccess.containsKey('businesses')) {
                final businesses =
                    userAccess['businesses'] as List<dynamic>? ?? [];
                for (final b in businesses) {
                  final m = Map<String, dynamic>.from(b as Map);
                  if (m['id'] == fetchedPlan.businessId) {
                    final raw = m['phone_number'] ?? m['phoneNumber'];
                    businessPhone = raw != null ? raw.toString().trim() : null;
                    break;
                  }
                }
              }
            }
          }
        } catch (_) {
          // Offline or fetch failed: assume no business phone, enable phone input
          businessPhone = null;
        }
      }
      final needsPhoneInput =
          (planPhone == null || planPhone.isEmpty) &&
          (businessPhone == null || businessPhone.isEmpty);

      setState(() {
        _plan = fetchedPlan;
        _isLoading = false;
        if (needsPhoneInput) _usePhoneNumber = true;
        _initSwitchPlanFromPlan(fetchedPlan);
      });
      _syncRailWithPlan();

      final pid = fetchedPlan?.id;
      if (pid != null) {
        unawaited(_refreshAmountDue(pid));
      }

      // Realtime from Supabase (plans are not in local Brick/SQLite)
      try {
        _subscription = Plan.watchSupabaseRows(businessId).listen(
          (rows) {
            if (rows.isEmpty) return;
            final updatedPlan = Plan.fromStreamRow(
              Map<String, dynamic>.from(rows.first),
              previous: _plan,
            );
            if (!_mounted) return;

            setState(() {
              _plan = updatedPlan;
            });

            unawaited(_refreshAmountDue(updatedPlan.id!));

            // Same rule as `hasActiveSubscription`: a completed flag on a
            // plan whose billing date has passed is still expired. Leaving on
            // the flag alone sent the user home, where verification bounced
            // them straight back here — the screen flipped in a loop.
            // Full timestamp, as `hasActiveSubscription` compares it:
            // `_isPlanStillActive` drops the time, which would keep a plan
            // billing later today on this screen.
            final next = updatedPlan.nextBillingDate;
            if (updatedPlan.paymentCompletedByUser == true &&
                next != null &&
                DateTime.now().isBefore(next)) {
              _paymentTimeoutTimer?.cancel();
              _paymentCompletionPollTimer?.cancel();
              if (_mounted) {
                setState(() {
                  _waitingForPaymentCompletion = false;
                });
                locator<RouterService>().navigateTo(FlipperAppRoute());
              }
            }
          },
          onError: (error, stackTrace) => logSupabaseRealtimeError(
            error,
            source: 'plans failed payment',
            stackTrace: stackTrace,
          ),
        );
      } catch (_) {
        // Subscription fails when offline; initial plan came from Ditto / getPaymentPlan
      }
    } catch (e) {
      if (!_mounted) return;

      final message = e is TimeoutException
          ? context.flipperL10n.failedPaymentLoadingTookTooLong
          : context.flipperL10n.failedPaymentErrorLoadingPlanDetails(
              e.toString(),
            );

      setState(() {
        _errorMessage = message;
        _isLoading = false;
      });

      // Defer SnackBar to ensure context is valid
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showCustomSnackBarUtil(
          context,
          context.flipperL10n.failedPaymentFailedTryAgain,
          backgroundColor: Colors.red,
          showCloseButton: true,
        );
      });
    }
  }

  /// Validates and applies a discount code
  Future<void> _validateDiscountCode(String code) async {
    _enteredDiscountCode = code;
    final validation = ++_discountValidation;
    if (code.trim().isEmpty) {
      setState(() {
        _discountError = null;
        _discountAmount = 0;
        _discountCode = null;
        _isValidatingCode = false;
      });
      return;
    }

    setState(() {
      _isValidatingCode = true;
      _discountError = null;
    });

    try {
      // Always the price Pay would charge now: a discount priced on an
      // earlier plan is how the total shown and the amount charged drifted.
      final planPrice = _plan != null ? _baseChargeBeforeDiscount(_plan!) : 0.0;
      final effectiveOriginalPrice = planPrice;

      final result = await ProxyService.strategy.validateDiscountCode(
        code: code.trim().toUpperCase(),
        planName: _plan?.selectedPlan ?? '',
        amount: effectiveOriginalPrice,
      );

      // A newer code or plan change superseded this answer.
      if (validation != _discountValidation) return;
      if (mounted) {
        if (result['is_valid'] == true) {
          final discountType = result['discount_type'] as String;
          final discountValue = (result['discount_value'] as num).toDouble();

          _discountType = discountType;
          _discountValue = discountValue;
          final calculatedDiscount = _discountFor(effectiveOriginalPrice);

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
      if (validation != _discountValidation) return;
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

  /// The applied code's discount on [price].
  double _discountFor(double price) => ProxyService.strategy.calculateDiscount(
    originalPrice: price,
    discountType: _discountType!,
    discountValue: _discountValue,
  );

  /// What the plan row keeps as `total_price`: one period of the plan being
  /// paid for (the chosen template, or the saved plan's own price when
  /// nothing changed). data-connector bills every renewal from it, so it is
  /// never this charge: arrears are owed once. A discount does stay on it, as
  /// the row has always recorded and as the card rail bills every renewal.
  int _periodPriceForRow(Plan plan) {
    final period = _switchUiDiffersFromPlan(plan)
        ? _calculateSwitchPlanPrice()
        : (plan.totalPrice ?? 0).toDouble();
    final discounted =
        period - (_discountAmount > 0 ? _discountFor(period) : 0);
    return discounted > 0 ? discounted.toInt() : 0;
  }

  /// Applies a change to the plan being bought (tier, cadence or add-ons).
  ///
  /// A discount is priced on one plan, so it is dropped with the old price
  /// and the entered code is checked again against the new one. Otherwise the
  /// summary would keep the old discounted total while Pay charged the new
  /// price less the old discount.
  ///
  /// Nothing changes while Pay runs: the checkout has already read the plan
  /// it charges (see [_Checkout]), so the screen keeps showing that plan.
  void _changeSwitchSelection(VoidCallback change) {
    if (_isLoading) return;
    setState(() {
      change();
      _discountCode = null;
      _discountAmount = 0;
      _acceptedDue = null;
    });
    unawaited(_validateDiscountCode(_enteredDiscountCode));
  }

  /// Debug-only shortcut to preview Payment Plan without active-subscription redirect.
  Widget _debugPaymentPlanButton() {
    return TextButton(
      onPressed: () => locator<RouterService>().replaceWith(
        PaymentPlanUIRoute(skipPaymentStatusCheck: true),
      ),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(
        'Payment Plan',
        style: PaymentTypography.inlineLabel(
          color: PaymentTokens.blue,
        ).copyWith(fontSize: 13, fontWeight: FontWeight.w700),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading && _plan == null) {
      return Scaffold(
        backgroundColor: PaymentTokens.app,
        body: PaymentCenterLoading(
          message: context.flipperL10n.failedPaymentLoadingDetails,
        ),
      );
    }

    if (_waitingForPaymentCompletion) {
      // No `overlay` here: it renders opaque and full-screen, which would hide
      // the "Reopen payment page" / "Not now" buttons that
      // _buildPaymentWaitingContent() already provides below — leaving the
      // customer stuck on a bare spinner with no way to reopen the link or
      // back out.
      return PaymentScreenShell(
        title: context.flipperL10n.failedPaymentIssueTitle,
        showBack: false,
        actions: kDebugMode ? [_debugPaymentPlanButton()] : null,
        children: [_buildPaymentWaitingContent()],
      );
    }

    return PaymentScreenShell(
      title: context.flipperL10n.failedPaymentIssueTitle,
      showBack: false,
      actions: kDebugMode ? [_debugPaymentPlanButton()] : null,
      aside: _asideChildren(context),
      children: [
        FadeTransition(opacity: _fadeAnimation, child: _buildHeaderSection()),
        if (_plan != null)
          FadeTransition(
            opacity: _fadeAnimation,
            child: _buildPlanDetails(_plan!),
          ),
        if (_errorMessage != null)
          FadeTransition(opacity: _fadeAnimation, child: _buildErrorMessage()),
        if (_plan != null)
          FadeTransition(
            opacity: _fadeAnimation,
            child: _lockedWhilePaying(_buildSwitchPlanSection()),
          ),
        if (_plan != null)
          FadeTransition(
            opacity: _fadeAnimation,
            child: PaymentDiscountSection(
              onCodeChanged: _validateDiscountCode,
              errorMessage: _discountError,
              isValidating: _isValidatingCode,
            ),
          ),
        // A customer whose Mobile Money charge keeps failing is exactly who a
        // card is for, so the choice belongs on this screen — but only when the
        // connector says the card rail is sellable.
        if (_plan != null && _cardAvailable)
          FadeTransition(
            opacity: _fadeAnimation,
            child: PaymentRailSelector(
              rail: _rail,
              enabled: !_isLoading && !_waitingForPaymentCompletion,
              onChanged: (rail) => setState(() {
                _rail = rail;
                _emailError = null;
                _errorMessage = null;
              }),
            ),
          ),
        if (_plan != null)
          FadeTransition(
            opacity: _fadeAnimation,
            child: _rail.isCard
                ? _buildCardSection()
                : _buildPhoneNumberSection(),
          ),
      ],
    );
  }

  /// The sticky rail. Only the call to action and the help card move here:
  /// the total lives inside the switch-plan card, where it means "this is
  /// what the plan you are switching to costs" — pulled out of that card it
  /// would read as the amount being retried, which it is not.
  List<Widget> _asideChildren(BuildContext context) => [
    FadeTransition(opacity: _fadeAnimation, child: _buildRetryButton(context)),
    FadeTransition(opacity: _fadeAnimation, child: _buildHelpSection()),
  ];

  Widget _buildPaymentWaitingContent() {
    final l10n = context.flipperL10n;
    return Column(
      children: [
        AnimatedBuilder(
          animation: _pulseAnimation,
          builder: (context, child) {
            return Transform.scale(
              scale: _pulseAnimation.value,
              child: Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  color: PaymentTokens.blueTint,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: PaymentTokens.blueTint2),
                ),
                child: Icon(
                  _rail.isCard
                      ? FluentIcons.credit_card_person_24_regular
                      : FluentIcons.phone_24_regular,
                  size: 38,
                  color: PaymentTokens.blue,
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 24),
        Text(
          _rail.isCard
              ? l10n.failedPaymentCompleteOnCardPage
              : l10n.failedPaymentCompleteOnPhone,
          style: PaymentTypography.heroHeadline(),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 10),
        Text(
          _rail.isCard
              ? l10n.failedPaymentCardWaitingBody
              : l10n.failedPaymentMomoWaitingBody,
          style: PaymentTypography.body(),
          textAlign: TextAlign.center,
        ),
        if (_rail.isCard &&
            _pendingCheckoutIsCurrent &&
            _pendingCheckout?.paymentLink != null) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => _reopenCheckout(_pendingCheckout!.paymentLink!),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(l10n.failedPaymentReopenPage),
          ),
        ],
        // The waiting screen has no back button, so without this a customer who
        // abandoned the checkout — or whose screen resumed into a stale pending
        // subscription — would be stuck watching a spinner with no way out.
        if (_rail.isCard) ...[
          const SizedBox(height: 4),
          TextButton(
            onPressed: _stopWaitingForCard,
            child: Text(l10n.failedPaymentNotNowBackToOptions),
          ),
        ],
        const SizedBox(height: 32),
        const SizedBox(
          width: 46,
          height: 46,
          child: CircularProgressIndicator(
            strokeWidth: 4,
            color: PaymentTokens.blue,
            backgroundColor: PaymentTokens.line,
          ),
        ),
        const SizedBox(height: 16),
        Text(l10n.checkingPaymentStatus, style: PaymentTypography.hint()),
      ],
    );
  }

  Widget _buildHeaderSection() {
    return AnimatedBuilder(
      animation: _shakeAnimation,
      builder: (context, child) {
        return Transform.translate(
          offset: Offset(
            _shakeAnimation.value *
                10 *
                (0.5 - (0.5 * _shakeAnimation.value)) *
                2,
            0,
          ),
          child: PaymentHeroBlock(
            headline: context.flipperL10n.failedPaymentNeedsAttention,
            body: context.flipperL10n.failedPaymentNeedsAttentionBody,
          ),
        );
      },
    );
  }

  /// The plan choice, shown disabled while Pay runs: the checkout has read
  /// the plan it charges (see [_Checkout]), so a tap would change nothing.
  Widget _lockedWhilePaying(Widget child) => IgnorePointer(
    key: const Key('failed-payment-plan-choice'),
    ignoring: _isLoading,
    child: Opacity(opacity: _isLoading ? 0.5 : 1, child: child),
  );

  Widget _buildSwitchPlanSection() {
    final template = _selectedSwitchTemplate;
    final yearlyDiscount = template?.yearlyDiscountPercent ?? 20;
    final templates = _catalog?.templates ?? const [];
    final l10n = context.flipperL10n;

    return PaymentAccordion(
      title: l10n.failedPaymentSwitchOrUpgradePlan,
      subtitleOpen: l10n.failedPaymentTapToCollapse,
      subtitleClosed: l10n.failedPaymentChooseDifferentPlan,
      initiallyOpen: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_planWasActive)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: PaymentTokens.blueTint,
                borderRadius: BorderRadius.circular(PaymentTokens.rMd),
                border: Border.all(color: PaymentTokens.blueTint2),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    FluentIcons.info_16_regular,
                    size: 18,
                    color: PaymentTokens.blue,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.failedPaymentPlanStillActive,
                      style: PaymentTypography.hint(),
                    ),
                  ),
                ],
              ),
            ),
          PaymentCadenceSegment(
            cadence: _switchPlanCadence,
            yearlyDiscountPercent: yearlyDiscount,
            onChanged: (cadence) {
              _changeSwitchSelection(() => _switchPlanCadence = cadence);
            },
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < templates.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            PaymentPlanTile(
              name: templates[i].name,
              priceLine: formatPaymentTilePriceFor(
                templates[i],
                cadence: _switchPlanCadence,
              ),
              icon: templates[i].resolveIcon(),
              selected: _switchPlanTemplateId == templates[i].id,
              onTap: () {
                _changeSwitchSelection(() {
                  _switchPlanTemplateId = templates[i].id;
                  _switchPlanAddonSlugs.clear();
                });
              },
            ),
          ],
          if (template != null && template.addons.isNotEmpty) ...[
            const SizedBox(height: 12),
            PaymentSectionLabel(
              template.isEnterprise
                  ? l10n.failedPaymentEnterpriseServices
                  : l10n.failedPaymentAdditionalServices,
            ),
            const SizedBox(height: 8),
            for (final addon in template.addons) ...[
              PaymentAddonRow(
                name: addon.name,
                priceLine: formatPaymentAddonPriceFor(
                  template,
                  addon,
                  cadence: _switchPlanCadence,
                ),
                enabled: _switchPlanAddonSlugs.contains(addon.slug),
                onChanged: (selected) {
                  _changeSwitchSelection(() {
                    if (selected) {
                      _switchPlanAddonSlugs.add(addon.slug);
                    } else {
                      _switchPlanAddonSlugs.remove(addon.slug);
                    }
                  });
                },
              ),
              const SizedBox(height: 8),
            ],
          ],
          PaymentTotalCard(
            label: l10n.failedPaymentNewPlanTotal,
            total: _calculateSwitchPlanPrice(),
            subtitle: template?.name ?? '',
            cadence: _switchPlanCadence,
          ),
        ],
      ),
    );
  }

  Widget _buildErrorMessage() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: PaymentTokens.lossTint,
        borderRadius: BorderRadius.circular(PaymentTokens.rMd),
        border: Border.all(color: PaymentTokens.loss.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            FluentIcons.warning_20_regular,
            color: PaymentTokens.loss,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _errorMessage!,
              style: PaymentTypography.body().copyWith(
                color: PaymentTokens.loss,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _formatPhoneInput(String value) {
    final digits = value.replaceAll(' ', '');
    if (digits.length <= 3) {
      _phoneNumberController.text = digits;
    } else if (digits.length <= 5) {
      _phoneNumberController.text =
          '${digits.substring(0, 3)} ${digits.substring(3)}';
    } else if (digits.length <= 8) {
      _phoneNumberController.text =
          '${digits.substring(0, 3)} ${digits.substring(3, 5)} ${digits.substring(5)}';
    } else {
      _phoneNumberController.text =
          '${digits.substring(0, 3)} ${digits.substring(3, 5)} ${digits.substring(5, 8)} ${digits.substring(8)}';
    }
    _phoneNumberController.selection = TextSelection.collapsed(
      offset: _phoneNumberController.text.length,
    );
    setState(() {});
  }

  Widget _buildPhoneNumberSection() {
    return PaymentMobileMoneyCard(
      useDifferentNumber: _usePhoneNumber,
      onUseDifferentChanged: (value) {
        setState(() {
          _usePhoneNumber = value;
          if (!value) {
            _phoneNumberController.clear();
          }
        });
      },
      phoneController: _phoneNumberController,
      onPhoneChanged: _formatPhoneInput,
      phoneError: _usePhoneNumber
          ? _getPhoneNumberError(_phoneNumberController.text)
          : null,
    );
  }

  /// The connector bills a discount on the card rail as a Dodo discount code.
  /// An older connector ignores the code, so it reports whether it can.
  bool get _discountOnCard => _dodoHealth?.discountCodesForThisBuild ?? false;

  /// The code to send with a card payment, or null when the card pays full
  /// price (no code, or no on-demand support).
  String? get _cardDiscountCode =>
      _discountAmount > 0 && _discountOnCard ? _discountCode : null;

  /// The open checkout is at the price Pay would charge now. One opened
  /// before a code was applied (or removed) is not: Pay replaces it, and
  /// offering it would be how the customer pays the old amount.
  bool get _pendingCheckoutIsCurrent =>
      _pendingCheckoutCode == _cardDiscountCode;

  Widget _buildCardSection() {
    return PaymentCardCheckoutCard(
      emailController: _emailController,
      emailError: _emailError,
      isTestMode: _dodoHealth?.isTestMode ?? false,
      discountApplied: _discountAmount > 0,
      // No amount here: this screen's total can include arrears, while a
      // discounted card subscription charges one discounted period from
      // today. Dodo's page shows the exact figure.
      discountOnCard: _discountOnCard,
      pendingCheckoutLink: _pendingCheckoutIsCurrent
          ? _pendingCheckout?.paymentLink
          : null,
      onOpenPendingLink:
          !_pendingCheckoutIsCurrent || _pendingCheckout?.paymentLink == null
          ? null
          : () => _reopenCheckout(_pendingCheckout!.paymentLink!),
      onEmailChanged: (_) {
        if (_emailError != null) setState(() => _emailError = null);
      },
    );
  }

  Future<void> _reopenCheckout(String link) async {
    final opened = await DodoCardCheckout(
      DodoClient(defaultPaymentsHttpClient),
    ).openPaymentLink(link);
    if (!_mounted || opened) return;
    setState(() {
      _errorMessage = context.flipperL10n.failedPaymentCouldNotOpenPage;
    });
  }

  /// The card retry, kept entirely apart from [_retryPayment].
  ///
  /// Nothing about the Mobile Money path is reused or reordered here on
  /// purpose: that path takes consent then pushes a debit and polls MTN, and
  /// grafting a hosted checkout into it is how you end up breaking the rail
  /// that works. The two only meet at the `plans` row.
  Future<void> _startCardRetry(BuildContext context) async {
    final plan = _plan;
    if (plan == null) return;

    final emailError = _getEmailError(_emailController.text);
    if (emailError != null) {
      setState(() => _emailError = emailError);
      // The email field sits at the bottom of the form, usually off-screen
      // from this button, so the inline error alone made the tap look dead.
      _reportCardFailure(context, emailError);
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _emailError = null;
    });

    try {
      // Carry any plan switch the user made above into the card subscription;
      // Dodo prices the tier from the catalogue, so the tier has to be right.
      final checkout = _startCheckout(plan);
      // As on Mobile Money: the row records the chosen tier, cadence and
      // add-ons, which the card re-save below keeps.
      if (checkout.switched) {
        await _saveSwitchedPlan(
          checkout,
          paymentMethod: PaymentRail.card.wireValue,
        );
      }
      await _confirmAmountDue(checkout);
      final result = await handleCardPayment(
        plan: checkout.effectivePlan,
        email: _emailController.text.trim(),
        discountCode: checkout.cardDiscountCode,
      );

      if (!_mounted) return;

      switch (result.outcome) {
        case DodoCheckoutOutcome.entitled:
          setState(() => _isLoading = false);
          locator<RouterService>().navigateTo(FlipperAppRoute());
          return;

        case DodoCheckoutOutcome.resubscribeRequired:
          setState(() {
            _isLoading = false;
            _errorMessage =
                result.message ??
                context.flipperL10n.failedPaymentSubscriptionEnded;
          });
          return;

        case DodoCheckoutOutcome.awaitingPayment:
        case DodoCheckoutOutcome.needsPaymentMethod:
          // The connector asked for a payment page and sent no link, so no
          // browser opened. Waiting would show "complete payment on the card
          // page" with no page, and now that the wait has no timeout, forever.
          // Only this case: an `awaiting_activation` reply also has no link,
          // but there the customer has paid and waiting is right.
          final startAction = result.start?.nextAction;
          if (result.checkout == null &&
              (startAction == DodoNextAction.openPaymentLink ||
                  startAction == DodoNextAction.updatePaymentMethod)) {
            final message =
                result.message ?? context.flipperL10n.failedPaymentPageNotReady;
            setState(() {
              _isLoading = false;
              _errorMessage = message;
            });
            _reportCardFailure(context, message);
            return;
          }
          setState(() {
            _isLoading = false;
            _waitingForPaymentCompletion = true;
            _pendingCheckout = result.checkout;
            _pendingCheckoutCode = result.start?.discount?.code;
          });
          // No timeout, unlike Mobile Money: the customer is in a browser,
          // possibly through 3-D Secure, and this screen stays until they pay
          // or tap "Not now" (see _startCardPolling).
          _paymentTimeoutTimer?.cancel();
          _startCardPolling(result.planId);
          return;

        case DodoCheckoutOutcome.couldNotOpenLink:
          // handleCardPayment raises CardCheckoutUnavailable for this, so this
          // arm should be unreachable. It still reports, rather than returning
          // silently: a silent arm here is indistinguishable from a dead button,
          // which is exactly the failure that is hardest to diagnose.
          setState(() {
            _isLoading = false;
            _pendingCheckout = result.checkout;
            _pendingCheckoutCode = result.start?.discount?.code;
            _errorMessage =
                result.message ??
                context.flipperL10n.failedPaymentCouldNotOpenCardPage;
          });
          _reportCardFailure(context, _errorMessage!);
          return;
      }
    } on _ChargeNotConfirmed catch (e) {
      if (_mounted) _showChargeNotConfirmed(context, e);
    } on CardCheckoutUnavailable catch (e) {
      if (!_mounted) return;
      setState(() {
        _isLoading = false;
        _pendingCheckout = e.checkout ?? _pendingCheckout;
        _errorMessage = e.message;
      });
      _reportCardFailure(context, e.message);
    } on DodoException catch (e) {
      if (!_mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.displayMessage;
      });
      _reportCardFailure(context, e.displayMessage);
    } catch (e) {
      if (!_mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = context.flipperL10n
            .failedPaymentCardNotStartedWithError(e.toString());
      });
      _reportCardFailure(
        context,
        context.flipperL10n.failedPaymentCardNotStarted,
      );
    }
  }

  /// Leave the card waiting state without treating it as a failure.
  ///
  /// Nothing is cancelled upstream: the Dodo subscription stays pending and its
  /// link stays valid, so the customer can finish later and the connector's
  /// webhook still settles it. This only stops *this screen* waiting.
  void _stopWaitingForCard() {
    _paymentTimeoutTimer?.cancel();
    _cardWaitAttempt++;
    if (!_mounted) return;
    setState(() {
      _waitingForPaymentCompletion = false;
      _errorMessage = null;
    });
  }

  /// Surface a card failure the same way the Mobile Money path does.
  ///
  /// Setting `_errorMessage` alone renders a panel that can sit below the fold
  /// on a long screen, so the only thing the user reliably notices is the shake
  /// — which reads as "I tapped and it blinked and nothing happened". The
  /// MoMo arm below has always shown a snackbar; this makes the card arm match.
  void _reportCardFailure(BuildContext context, String message) {
    _shakeController.forward().then((_) => _shakeController.reset());
    talker.error('Card payment failed: $message');
    if (!mounted) return;
    showCustomSnackBarUtil(
      context,
      message,
      backgroundColor: PaymentTokens.loss,
      showCloseButton: true,
    );
  }

  /// Waits for the card money to land.
  ///
  /// Separate from [_startPaymentCompletionPolling] because the questions are
  /// different: that one asks MTN about a reference, this one asks the connector
  /// about a subscription — and forces a read-through to Dodo every few polls,
  /// so a webhook that never arrives costs seconds rather than the connector's
  /// whole reconcile interval.
  Future<void> _startCardPolling(String planId) async {
    if (planId.isEmpty) return;
    final attempt = ++_cardWaitAttempt;
    bool superseded() =>
        !_mounted ||
        !_waitingForPaymentCompletion ||
        attempt != _cardWaitAttempt;

    // Wait until the customer finishes, not until a clock runs out: they are on
    // Dodo's page, and flipping this screen back to the options mid-checkout
    // reads as "your payment failed" when nothing did. "Not now" is the way out.
    final checkout = DodoCardCheckout(DodoClient(defaultPaymentsHttpClient));
    DodoSubscriptionStatus? status;
    do {
      status = await checkout.awaitEntitlement(planId, isCancelled: superseded);
    } while (!superseded() &&
        status?.entitled != true &&
        status?.nextAction != DodoNextAction.resubscribe);

    if (superseded()) return;

    _paymentTimeoutTimer?.cancel();

    if (status?.entitled == true) {
      setState(() => _waitingForPaymentCompletion = false);
      locator<RouterService>().navigateTo(FlipperAppRoute());
      return;
    }

    setState(() {
      _waitingForPaymentCompletion = false;
      _errorMessage =
          status?.lastError ?? context.flipperL10n.failedPaymentCardNotThrough;
    });
  }

  Widget _buildRetryButton(BuildContext context) {
    final retrying = _isLoading && !_waitingForPaymentCompletion;
    final l10n = context.flipperL10n;

    return Column(
      children: [
        PaymentPrimaryButton(
          label: _rail.isCard
              ? l10n.failedPaymentPayByCard
              : l10n.failedPaymentTryAgain,
          loading: retrying,
          loadingLabel: _rail.isCard
              ? l10n.failedPaymentOpening
              : l10n.failedPaymentRetrying,
          icon: _rail.isCard
              ? FluentIcons.credit_card_person_20_regular
              : FluentIcons.arrow_sync_20_regular,
          // Both rails start here, so a free plan with nothing to charge
          // cannot reach Mobile Money or the card page. Nor can a tap while
          // a discount is being checked against a new total.
          onPressed:
              _plan == null ||
                  _waitingForPaymentCompletion ||
                  _mustChoosePlan ||
                  _isValidatingCode
              ? null
              : () async {
                  // The card rail has its own start-and-wait; the Mobile Money
                  // path below is untouched by it.
                  if (_rail.isCard) {
                    await _startCardRetry(context);
                    return;
                  }

                  setState(() {
                    _isLoading = true;
                    _errorMessage = null;
                  });

                  try {
                    final paymentRef = await _retryPayment(
                      context,
                      plan: _plan!,
                      isLoading: _isLoading,
                      phoneNumber: _usePhoneNumber
                          ? _phoneNumberController.text
                          : null,
                    );
                    if (_mounted) {
                      setState(() {
                        _waitingForPaymentCompletion = true;
                        _isLoading = false;
                      });
                      _paymentTimeoutTimer?.cancel();
                      _paymentTimeoutTimer = Timer(
                        const Duration(minutes: 5),
                        () {
                          if (_mounted) {
                            _paymentCompletionPollTimer?.cancel();
                            setState(() {
                              _waitingForPaymentCompletion = false;
                              _errorMessage = l10n.failedPaymentTimeout;
                            });
                            showCustomSnackBarUtil(
                              context,
                              l10n.failedPaymentTimeout,
                              backgroundColor: PaymentTokens.loss,
                              showCloseButton: true,
                            );
                          }
                        },
                      );
                      final businessId = _plan!.businessId;
                      final planId = _plan!.id;
                      if (businessId != null && planId != null) {
                        _startPaymentCompletionPolling(
                          businessId,
                          paymentRef,
                          planId,
                        );
                      }
                    }
                  } on _ChargeNotConfirmed catch (e) {
                    if (_mounted) _showChargeNotConfirmed(context, e);
                  } on MomoPreapprovalDeclined catch (e) {
                    // The payer refused the Mobile Money mandate, so we never
                    // asked for their money. Saying "payment failed" here sends
                    // them looking for a debit that does not exist.
                    _paymentTimeoutTimer?.cancel();
                    if (!_mounted) return;
                    setState(() {
                      _errorMessage = e.message;
                      _waitingForPaymentCompletion = false;
                    });

                    _shakeController.forward().then((_) {
                      _shakeController.reset();
                    });

                    showCustomSnackBarUtil(
                      context,
                      l10n.failedPaymentNothingChargedApprove,
                      backgroundColor: const Color(0xFF0B1220),
                      showCloseButton: true,
                    );
                  } catch (e) {
                    _paymentTimeoutTimer?.cancel();
                    if (!_mounted) return;
                    setState(() {
                      _errorMessage = l10n.failedPaymentFailedWithError(
                        e.toString(),
                      );
                      _waitingForPaymentCompletion = false;
                    });

                    _shakeController.forward().then((_) {
                      _shakeController.reset();
                    });

                    showCustomSnackBarUtil(
                      context,
                      _usePhoneNumber
                          ? l10n.failedPaymentFailedTryAgainShort
                          : l10n.failedPaymentFailedAgainTryDifferent,
                      backgroundColor: const Color(0xFF0B1220),
                      showCloseButton: true,
                    );
                  } finally {
                    if (_mounted && !_waitingForPaymentCompletion) {
                      setState(() {
                        _isLoading = false;
                      });
                    }
                  }
                },
        ),
        if (_mustChoosePlan && _noPaidPlanToOffer) ...[
          const SizedBox(height: 8),
          Text(
            _catalogLoadFailed
                ? l10n.paymentPlanCouldNotLoadPlans
                : l10n.paymentPlanNoPlansAvailable,
            key: const Key('failed-payment-no-plans'),
            style: PaymentTypography.hint().copyWith(color: PaymentTokens.loss),
            textAlign: TextAlign.center,
          ),
          TextButton.icon(
            key: const Key('failed-payment-retry-plans'),
            onPressed: _retryPlanCatalog,
            icon: const Icon(FluentIcons.arrow_sync_20_regular, size: 18),
            label: Text(l10n.retry),
          ),
        ] else if (_mustChoosePlan) ...[
          const SizedBox(height: 8),
          Text(
            l10n.failedPaymentChoosePlanToContinue,
            key: const Key('failed-payment-choose-plan-hint'),
            style: PaymentTypography.hint(),
            textAlign: TextAlign.center,
          ),
        ],
        const SizedBox(height: 12),
        if (!_isLoadingSkipCount) ...[
          if (!_canSkip)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: PaymentTokens.lossTint,
                borderRadius: BorderRadius.circular(PaymentTokens.rMd),
                border: Border.all(
                  color: PaymentTokens.loss.withValues(alpha: 0.2),
                ),
              ),
              child: Text(
                l10n.failedPaymentMaxSkipReached,
                style: PaymentTypography.body().copyWith(
                  color: PaymentTokens.loss,
                  fontWeight: FontWeight.w500,
                ),
              ),
            )
          else
            Text(
              l10n.failedPaymentSkipsRemaining(_remainingSkips),
              style: PaymentTypography.hint(),
              textAlign: TextAlign.center,
            ),
          const SizedBox(height: 8),
        ],
        PaymentSecondaryButton(
          label: _canSkip
              ? l10n.failedPaymentSkipForNow
              : l10n.failedPaymentSkipLimitReached,
          onPressed: _isLoadingSkipCount || !_canSkip
              ? null
              : () async {
                  await _incrementSkipCount();
                  locator<RouterService>().navigateTo(FlipperAppRoute());
                },
        ),
      ],
    );
  }

  Widget _buildPlanDetails(Plan plan) {
    final currency = ProxyService.box.defaultCurrency();
    final l10n = context.flipperL10n;
    final priceLabel = _discountAmount > 0
        ? l10n.failedPaymentTotal
        : l10n.retailPrice;
    final rows = <PaymentSummaryRow>[
      PaymentSummaryRow(
        label: l10n.failedPaymentPlan,
        // An unpriced plan shows the plan being chosen, not "Basic".
        value:
            (_isUnpricedPlan(plan)
                ? _selectedSwitchTemplate?.name
                : _switchTemplateForPlan(plan)?.name) ??
            plan.selectedPlan ??
            l10n.dashboardNotApplicable,
      ),
      if (_discountAmount > 0) ...[
        PaymentSummaryRow(
          label: l10n.subtotal,
          value: formatPaymentTotal(_baseChargeBeforeDiscount(plan)),
          mono: true,
        ),
        PaymentSummaryRow(
          label: _discountCode != null
              ? l10n.failedPaymentDiscountWithCode(_discountCode!)
              : l10n.discount,
          value: '- ${formatPaymentRwf(_discountAmount)} $currency',
          mono: true,
          highlight: true,
        ),
      ],
      PaymentSummaryRow(
        label: priceLabel,
        value: formatPaymentTotal(_totalDisplayAmount(plan)),
        mono: true,
      ),
      PaymentSummaryRow(
        label: l10n.failedPaymentBilling,
        value:
            (_isUnpricedPlan(plan)
                    ? _switchPlanCadence
                    : BillingCadence.fromWire(plan.rule))
                .label,
      ),
      if (plan.additionalDevices != null && plan.additionalDevices! > 0)
        PaymentSummaryRow(
          label: l10n.failedPaymentAdditionalDevices,
          value: plan.additionalDevices.toString(),
        ),
    ];

    return PaymentSummaryCard(rows: rows);
  }

  Widget _buildHelpSection() {
    return PaymentHelpCard(
      onTap: () {
        final plan = _plan;
        // The plan a retry would charge (the switch selection when it
        // differs from the saved plan), the amount shown, and the error on
        // screen, all read at the tap.
        openPaymentSupport(
          context,
          plan: plan == null ? null : _buildEffectivePlanForRetry(),
          amount: plan == null
              ? null
              : formatPaymentTotal(_totalDisplayAmount(plan)),
          error: _errorMessage,
        );
      },
    );
  }

  /// Persists the plan chosen on this screen (tier, cadence, add-ons and
  /// catalogue price) before either rail pays for it, so the row records what
  /// the customer was shown.
  Future<void> _saveSwitchedPlan(
    _Checkout checkout, {
    required String paymentMethod,
  }) async {
    final effectivePlan = checkout.effectivePlan;
    await ProxyService.strategy.saveOrUpdatePaymentPlan(
      businessId: (await ProxyService.strategy.activeBusiness())!.id,
      // The effective plan already names the selected template, if any.
      selectedPlan: effectivePlan.selectedPlan ?? 'Mobile',
      planTemplateId: checkout.templateId,
      additionalDevices: effectivePlan.additionalDevices ?? 0,
      isYearlyPlan: checkout.cadence.isYearly,
      rule: checkout.cadence.wireValue,
      totalPrice: checkout.switchPrice,
      paymentMethod: paymentMethod,
      plan: effectivePlan,
      addons: checkout.addons.isNotEmpty ? checkout.addons : null,
      flipperHttpClient: ProxyService.http,
    );
  }

  // Retry payment with mobile money. Returns payment reference when successful.
  Future<String?> _retryPayment(
    BuildContext context, {
    required Plan plan,
    required bool isLoading,
    String? phoneNumber,
  }) async {
    // Before the first await below. See [_Checkout].
    final checkout = _startCheckout(plan);
    if (_usePhoneNumber) {
      final phoneValue = (phoneNumber ?? '').trim();
      if (phoneValue.isEmpty) {
        throw Exception(context.flipperL10n.failedPaymentEnterMtnNumber);
      }
      final phoneError = _getPhoneNumberError(phoneValue);
      if (phoneError != null) {
        throw Exception(phoneError);
      }
      final cleanPhone = phoneValue.replaceAll(' ', '').replaceAll('+', '');
      // Save to plan in Supabase
      await Supabase.instance.client
          .from('plans')
          .update({'phone_number': cleanPhone})
          .eq('id', plan.id!);
      plan.phoneNumber = cleanPhone;
    } else {
      // Use plan phone, or fetch from business in Supabase
      var planPhone = plan.phoneNumber
          ?.replaceAll(' ', '')
          .replaceAll('+', '')
          .trim();
      if (planPhone == null || planPhone.isEmpty) {
        final biz = await Supabase.instance.client
            .from('businesses')
            .select('phone_number')
            .eq('id', plan.businessId!)
            .maybeSingle();
        final bizPhone = (biz?['phone_number'] as String?)
            ?.replaceAll(' ', '')
            .replaceAll('+', '')
            .trim();
        if (bizPhone == null || bizPhone.isEmpty) {
          throw Exception(
            context.flipperL10n.failedPaymentPhoneRequiredForMomo,
          );
        }
        // Save business phone to plan in Supabase for future use
        await Supabase.instance.client
            .from('plans')
            .update({'phone_number': bizPhone})
            .eq('id', plan.id!);
        plan.phoneNumber = bizPhone;
      }
    }

    // Use effective plan (includes any plan switch/upgrade from UI)
    final effectivePlan = checkout.effectivePlan;
    effectivePlan.phoneNumber = plan.phoneNumber;

    // Save switched plan to backend before payment (handleMomoPayment also saves,
    // but we ensure plan is persisted with switched values). Include add-on-only changes.
    if (checkout.switched) {
      await _saveSwitchedPlan(checkout, paymentMethod: 'MTNMOMO');
    }
    await _confirmAmountDue(checkout);

    // The total shown at the tap: the server's accumulated due when not
    // switching plans (matches MTN validation), else the catalogue price, or
    // a higher amount due the shop has just been shown and accepted.
    final finalPrice = checkout.charge - checkout.discount;
    final finalPriceInt = finalPrice > 0 ? finalPrice.toInt() : 0;

    // Handle mobile money payment with the discounted price.
    // Returns payment reference when successful, for polling status.
    return handleMomoPayment(
      finalPriceInt,
      plan: effectivePlan,
      periodPrice: checkout.periodPrice,
    );
  }

  /// Polls for payment completion when we have a reference or can check plan.
  /// When MTN confirms success via checkPaymentStatus, we update the plan in
  /// Supabase ourselves (backend PaymentChecker may not have run yet).
  void _startPaymentCompletionPolling(
    String businessId, [
    String? paymentReference,
    String? planId,
  ]) {
    const pollInterval = Duration(seconds: 12);

    void poll() async {
      if (!_mounted || !_waitingForPaymentCompletion) return;

      try {
        // Fast path: check MTN API directly when we have the reference.
        // Backend PaymentChecker may not have updated the plan yet, so we
        // update Supabase ourselves when MTN confirms success.
        if (paymentReference != null && paymentReference.isNotEmpty) {
          // Read the verdict first: `checkPaymentStatus` reports a refusal and
          // a not-yet identically, so on its own the screen spins for the full
          // five minutes on a charge MTN turned down in the first ten seconds.
          final settlement = await ProxyService.ht.momoSettlement(
            flipperHttpClient: ProxyService.http,
            paymentReference: paymentReference,
          );
          if (settlement.isFailed && _mounted) {
            _paymentTimeoutTimer?.cancel();
            _paymentCompletionPollTimer?.cancel();
            setState(() {
              _waitingForPaymentCompletion = false;
              _errorMessage = settlement.reason?.trim().isNotEmpty == true
                  ? context.flipperL10n.failedPaymentReasonNothingCharged(
                      settlement.reason!,
                    )
                  : context.flipperL10n.failedPaymentDeclinedNothingCharged;
            });
            return;
          }

          final completed =
              settlement.isSuccessful &&
              // Still routed through checkPaymentStatus: that is what settles
              // the local payment row and grants credits, exactly once.
              await ProxyService.ht.checkPaymentStatus(
                flipperHttpClient: ProxyService.http,
                paymentReference: paymentReference,
              );
          if (completed && _mounted) {
            _paymentTimeoutTimer?.cancel();
            _paymentCompletionPollTimer?.cancel();
            if (planId != null) {
              try {
                await ProxyService.ht.finalizePaymentOnSuccess(
                  flipperHttpClient: ProxyService.http,
                  planId: planId,
                  paymentReference: paymentReference,
                );
              } catch (e) {
                talker.error('Failed to finalize payment on backend: $e');
              }
            }
            setState(() => _waitingForPaymentCompletion = false);
            locator<RouterService>().navigateTo(FlipperAppRoute());
            return;
          }
        }

        // Backup: fetch fresh plan from backend (skip Ditto cache)
        final plan = await ProxyService.strategy.getPaymentPlan(
          businessId: businessId,
          fetchOnline: true,
          preferFresh: true,
        );
        if (plan != null &&
            (plan.paymentCompletedByUser == true ||
                (plan.paymentStatus?.toUpperCase() == 'COMPLETED'))) {
          if (_mounted) {
            _paymentTimeoutTimer?.cancel();
            _paymentCompletionPollTimer?.cancel();
            setState(() => _waitingForPaymentCompletion = false);
            locator<RouterService>().navigateTo(FlipperAppRoute());
          }
        }
      } catch (e) {
        talker.error('Payment completion poll error: $e');
      }

      if (_mounted && _waitingForPaymentCompletion) {
        _paymentCompletionPollTimer = Timer(pollInterval, poll);
      }
    }

    _paymentCompletionPollTimer = Timer(pollInterval, poll);
  }
}
