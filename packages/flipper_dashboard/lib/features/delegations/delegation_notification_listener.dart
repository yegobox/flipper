import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flipper_dashboard/features/delegations/delegation_quiet_note.dart';
import 'package:flipper_dashboard/features/delegations/sent_receipts_overlay.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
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
        hint: null,
        onTap: _dismissBanner,
      );
    });
  }

  void _showBanner({
    required String title,
    required String body,
    required IconData icon,
    required String? hint,
    required VoidCallback onTap,
  }) {
    if (_isDesktop) {
      _showDesktopBanner(
        title: title,
        body: body,
        icon: icon,
        hint: hint,
        onTap: onTap,
      );
    } else {
      _showMobileBanner(title: title, body: body, icon: icon, onTap: onTap);
    }
  }

  void _showDesktopBanner({
    required String title,
    required String body,
    required IconData icon,
    required String? hint,
    required VoidCallback onTap,
  }) {
    final overlay = StackedService.navigatorKey?.currentState?.overlay;
    if (overlay == null) {
      debugPrint(
        '[delegation-banner] navigator overlay unavailable, '
        'falling back to overlay_support',
      );
      _showMobileBanner(title: title, body: body, icon: icon, onTap: onTap);
      return;
    }

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => _DelegationBanner(
        title: title,
        body: body,
        icon: icon,
        hint: hint,
        onTap: onTap,
        onDismiss: _dismissBanner,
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
    required VoidCallback onTap,
  }) {
    _mobileEntry = showSimpleNotification(
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: PosTokens.sectionTitle.copyWith(color: Colors.white),
            ),
            const SizedBox(height: 2),
            Text(body, style: PosTokens.body.copyWith(color: Colors.white)),
          ],
        ),
      ),
      background: PosTokens.blue,
      position: NotificationPosition.bottom,
      duration: const Duration(seconds: 8),
      leading: Icon(icon, color: Colors.white),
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

class _DelegationBanner extends StatelessWidget {
  const _DelegationBanner({
    required this.title,
    required this.body,
    required this.icon,
    required this.hint,
    required this.onTap,
    required this.onDismiss,
  });

  final String title;
  final String body;
  final IconData icon;
  final String? hint;
  final VoidCallback onTap;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Positioned(
      bottom: bottomInset + 20,
      left: 16,
      right: 16,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Material(
            color: Colors.transparent,
            elevation: 32,
            shadowColor: Colors.black54,
            borderRadius: BorderRadius.circular(PosTokens.radiusLg),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: PosTokens.blue,
                borderRadius: BorderRadius.circular(PosTokens.radiusLg),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 24,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(PosTokens.radiusLg),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(
                              PosTokens.radiusMd,
                            ),
                          ),
                          child: Icon(icon, color: Colors.white, size: 22),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                style: PosTokens.sectionTitle.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                body,
                                style: PosTokens.body.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                              if (hint != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  hint!,
                                  style: PosTokens.meta.copyWith(
                                    color: Colors.white.withValues(alpha: 0.85),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        GestureDetector(
                          onTap: onDismiss,
                          behavior: HitTestBehavior.opaque,
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: Icon(Icons.close, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
