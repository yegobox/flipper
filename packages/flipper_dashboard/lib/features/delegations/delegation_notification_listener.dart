import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flipper_dashboard/features/delegations/delegation_quiet_note.dart';
import 'package:flipper_dashboard/features/delegations/sent_receipts_overlay.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/notifications/interfaces/notification_interface.dart';
import 'package:flipper_services/notifications/notification_manager.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flipper_overlay/flipper_overlay.dart';
import 'package:stacked_services/stacked_services.dart';

/// Says how receipts sent between computers went, and shows a banner for stock
/// transfers. A receipt printed here for another till is one quiet line; only
/// one that needs someone gets a banner.
///
/// Banners sit at the **bottom** (aligned with snackbars) so they do not stack
/// against the top chrome or fight POS toasts.
///
/// - **Mobile**: [showSimpleNotification] via outer [OverlaySupport].
/// - **Desktop**: inserts on the navigator [Overlay] via [StackedService.navigatorKey]
///   so the banner paints above dashboard chrome (outer OverlaySupport is behind).
class DelegationNotificationListener extends StatefulWidget {
  const DelegationNotificationListener({
    required this.child,
    this.notifications,
    super.key,
  });

  final Widget child;

  /// The system's notifications, unless a test brings its own.
  final NotificationInterface? notifications;

  @override
  State<DelegationNotificationListener> createState() =>
      _DelegationNotificationListenerState();
}

class _DelegationNotificationListenerState
    extends State<DelegationNotificationListener> {
  StreamSubscription<DelegationFinishedEvent>? _delegationSub;
  StreamSubscription<StockTransferNotificationEvent>? _transferSub;
  StreamSubscription<ReceiptSentAwayEvent>? _sentSub;
  final _sentReceipts = SentReceiptsOverlay(
    () => StackedService.navigatorKey?.currentState?.overlay,
  );
  final _quietNote = DelegationQuietNote();
  final Map<String, DateTime> _lastNotified = {};
  OverlayEntry? _desktopEntry;
  OverlaySupportEntry? _mobileEntry;
  Timer? _dismissTimer;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  @override
  void initState() {
    super.initState();
    _delegationSub = EventBus().on<DelegationFinishedEvent>().listen(
      _onDelegationFinished,
    );
    _transferSub = EventBus().on<StockTransferNotificationEvent>().listen(
      _onStockTransferReceived,
    );
    _sentSub = EventBus().on<ReceiptSentAwayEvent>().listen(
      (receipt) => _onNextFrame(() => _sentReceipts.add(receipt)),
    );
  }

  @override
  void dispose() {
    _delegationSub?.cancel();
    _transferSub?.cancel();
    _sentSub?.cancel();
    _sentReceipts.dispose();
    _quietNote.hide();
    _dismissBanner();
    super.dispose();
  }

  void _dismissBanner() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    _desktopEntry?.remove();
    _desktopEntry = null;
    _mobileEntry?.dismiss();
    _mobileEntry = null;
  }

  bool _shouldThrottle(String key) {
    final now = DateTime.now();
    final last = _lastNotified[key];
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      return true;
    }
    _lastNotified[key] = now;
    return false;
  }

  /// Runs [show] after the next frame, and asks for one: a screen nobody is
  /// touching has none coming, so the banner would wait for the next click.
  void _onNextFrame(VoidCallback show) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) show();
      })
      ..ensureVisualUpdate();
  }

  void _onDelegationFinished(DelegationFinishedEvent event) {
    // This listener sits above MaterialApp (no Localizations ancestor).
    final l10n = FlipperL10n.current;
    final from = event.from ?? l10n.delegationOtherTill;
    if (event.step == DelegationStep.printed) {
      return _onNextFrame(() {
        final overlay = StackedService.navigatorKey?.currentState?.overlay;
        if (overlay != null) {
          _quietNote.show(overlay, l10n.delegationHerePrinted(from));
        }
      });
    }
    final title = l10n.delegationHereNotPrinted(from);
    final body = switch (event.step) {
      DelegationStep.signUnknown => l10n.delegationTillUnknown,
      _ => event.reason ?? '',
    };
    unawaited(_tellSystem(event.jobId, title, body));
    _onNextFrame(() {
      _dismissBanner();
      _showBanner(
        title: title,
        body: body,
        icon: Icons.print_disabled_outlined,
        tone: FlipperMessageTone.error,
        hint: l10n.delegationBannerTapToOpen,
        onTap: () {
          _dismissBanner();
          unawaited(_openDelegations());
        },
      );
    });
  }

  /// For when Flipper is behind another window.
  Future<void> _tellSystem(String jobId, String title, String body) async {
    try {
      final system = widget.notifications ?? NotificationManager.instance;
      await system.requestPermission();
      await system.showNotification(
        id: jobId.hashCode,
        title: title,
        body: body,
        payload: jsonEncode({'type': 'delegation'}),
      );
    } catch (e) {
      debugPrint('[delegation-banner] system notification failed: $e');
    }
  }

  void _onStockTransferReceived(StockTransferNotificationEvent event) {
    if (_shouldThrottle(event.requestId)) return;

    _onNextFrame(() {
      debugPrint(
        '[transfer-banner] showing banner for ${event.requestId} '
        '(desktop=$_isDesktop)',
      );
      _dismissBanner();
      _showBanner(
        title: event.title,
        body: event.body,
        icon: Icons.swap_horiz,
        tone: FlipperMessageTone.info,
        hint: null,
        onTap: _dismissBanner,
      );
    });
  }

  void _showBanner({
    required String title,
    required String body,
    required IconData icon,
    required FlipperMessageTone tone,
    required String? hint,
    required VoidCallback onTap,
  }) {
    if (_isDesktop) {
      _showDesktopBanner(
        title: title,
        body: body,
        icon: icon,
        tone: tone,
        hint: hint,
        onTap: onTap,
      );
    } else {
      _showMobileBanner(
        title: title,
        body: body,
        icon: icon,
        tone: tone,
        onTap: onTap,
      );
    }
  }

  void _showDesktopBanner({
    required String title,
    required String body,
    required IconData icon,
    required FlipperMessageTone tone,
    required String? hint,
    required VoidCallback onTap,
  }) {
    final overlay = StackedService.navigatorKey?.currentState?.overlay;
    if (overlay == null) {
      debugPrint(
        '[delegation-banner] navigator overlay unavailable, '
        'falling back to overlay_support',
      );
      _showMobileBanner(
        title: title,
        body: body,
        icon: icon,
        tone: tone,
        onTap: onTap,
      );
      return;
    }

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => FlipperMessagePosition(
        child: FlipperMessageCard(
          title: title,
          detail: [body, ?hint].where((t) => t.isNotEmpty).join('\n'),
          tone: tone,
          icon: icon,
          onTap: onTap,
          onClose: _dismissBanner,
        ),
      ),
    );
    _desktopEntry = entry;
    overlay.insert(entry);
    _dismissTimer = Timer(const Duration(seconds: 8), _dismissBanner);
  }

  void _showMobileBanner({
    required String title,
    required String body,
    required IconData icon,
    required FlipperMessageTone tone,
    required VoidCallback onTap,
  }) {
    _mobileEntry = showSimpleNotification(
      title,
      detail: body,
      tone: tone,
      icon: icon,
      duration: const Duration(seconds: 8),
      onTap: onTap,
    );
  }

  Future<void> _openDelegations() async {
    const page = 'delegations';
    await ProxyService.box.writeString(
      key: kPendingDashboardPageKey,
      value: page,
    );
    EventBus().fire(const OpenDashboardPageEvent(page));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
