import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_payments/flipper_payments.dart';
import 'package:flipper_web/features/billing/application/books_billing_providers.dart';
import 'package:flipper_web/features/billing/data/books_entitlement.dart';
import 'package:flipper_web/features/business_selection/business_branch_selector.dart';
import 'package:flipper_web/features/business_selection/selected_business_restore.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Wraps Books and the till with the subscription notice.
///
/// Payment never blocks web use: whatever the plan says, [child] is shown.
/// A business whose shared `plans` row is lapsed, unpaid or missing gets a
/// [BooksBillingBanner] above it with the way to pay. Loading and errors show
/// the child with no banner, so a paying customer whose network blinked sees
/// nothing at all. Phone and desktop keep their own rules; this is web only.
class BooksBillingGate extends ConsumerWidget {
  const BooksBillingGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // On a reload the selection is restored from storage a beat after the
    // route builds; asking about billing before that would ask about no
    // business at all.
    final restore = ref.watch(selectedBusinessRestoreProvider);
    if (restore.isLoading) {
      return const _GateLoading(key: Key('books-paywall-loading'));
    }

    final businessId = ref.watch(selectedBusinessProvider)?.id;
    if (businessId != null && businessId.isNotEmpty) {
      // Kept alive for as long as the gate is on screen so a payment settled
      // on another device clears the banner without a reload.
      ref.watch(booksPlanRealtimeProvider(businessId));
    }

    final state = ref
        .watch(booksAccessStateProvider(businessId))
        .maybeWhen(data: (s) => s, orElse: () => null);

    // One tree shape whether or not the banner shows, so Books or the till
    // is never torn down and rebuilt when the plan check lands or a payment
    // settles.
    return Column(
      children: [
        if (state != null && !state.grantsAccess)
          BooksBillingBanner(access: state),
        Expanded(key: const ValueKey('books-billing-gate-child'), child: child),
      ],
    );
  }
}

class _GateLoading extends StatelessWidget {
  const _GateLoading({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PaymentTokens.app,
      body: PaymentCenterLoading(
        message: context.flipperL10n.webBillingCheckingSubscription,
      ),
    );
  }
}

/// The non-blocking payment notice, split out so it can be laid out and
/// tested without an entitlement state behind it.
class BooksBillingBanner extends StatelessWidget {
  const BooksBillingBanner({super.key, required this.access});

  final BooksAccessState access;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final lapsed = access.hasLapsed;
    final settling = access.isAwaitingSettlement;
    final (Color tint, Color ink, IconData icon) = lapsed
        ? (
            PaymentTokens.lossTint,
            PaymentTokens.loss,
            FluentIcons.error_circle_20_regular,
          )
        : (
            PaymentTokens.warnTint,
            PaymentTokens.warnAmber,
            FluentIcons.info_20_regular,
          );
    final message = settling
        ? l10n.webBillingBannerSettling
        : lapsed
        ? l10n.webBillingBannerEnded
        : l10n.webBillingBannerNeedsPlan;

    return Material(
      color: tint,
      child: Container(
        key: const Key('books-billing-banner'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: ink),
                const SizedBox(width: 8),
                // Flexible: on a phone the notice wraps inside the row
                // instead of running off the screen.
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Text(
                      message,
                      style: PaymentTypography.body(color: ink),
                    ),
                  ),
                ),
              ],
            ),
            // Shown while a payment settles too: a declined or timed-out
            // Mobile Money prompt leaves the plan pending, and this button is
            // the web's only way back to /subscribe to try again.
            TextButton(
              key: const Key('books-billing-banner-action'),
              onPressed: () => context.go('/subscribe'),
              // Actions are brand blue; the tint and icon carry the state.
              style: TextButton.styleFrom(foregroundColor: PaymentTokens.blue),
              child: Text(
                lapsed ? l10n.webBillingRenewNow : l10n.webBillingChoosePlan,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
