import 'dart:async';

import 'package:flipper_models/providers/pos_cart_display_provider.dart';
import 'package:flipper_models/view_models/mixins/riverpod_states.dart'
    show previewingCart;
import 'package:flutter/foundation.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Ordering screens mounted right now (a replace can mount the next one
/// before the old one unmounts).
int _liveOrderingScreens = 0;

/// Keeps the POS in ordering (purchase) mode only while an ordering screen is
/// mounted.
///
/// `isOrdering` is a box flag that QuickSellingView reads to show Delivery
/// Date / Delivery Note and the purchase cart. Entering ordering sets it, but
/// only the "Done shopping? → Yes" exit used to clear it: the back arrow, a
/// route replace or any other way off the screen left it on, and the POS
/// then sold with an empty purchase cart until the app restarted. Clearing it
/// when the last ordering screen unmounts covers every exit.
void useOrderingModeLease(WidgetRef ref) {
  final container = ref.container;
  useEffect(() {
    _liveOrderingScreens++;
    return () {
      _liveOrderingScreens--;
      if (_liveOrderingScreens > 0) return;
      leaveOrderingMode(container);
    };
  }, const []);
}

/// Turns ordering mode on, then opens the ordering screen with [open]. If
/// opening fails, ordering mode goes off again: no screen would ever hold
/// (and so clear) it.
Future<void> enterOrderingMode(
  ProviderContainer container,
  FutureOr<void> Function() open,
) async {
  try {
    ProxyService.box.writeBool(key: 'isOrdering', value: true);
    // Rebind the keepAlive cart providers to the purchase cart before the
    // ordering screen builds (see [posCartIsExpenseProvider]).
    syncPosCartIsExpenseContainer(container);
    await open();
  } catch (e) {
    debugPrint('Opening ordering failed: $e');
    leaveOrderingMode(container);
  }
}

/// Turns ordering mode off, hands the cart providers back to the sale cart
/// and closes the cart preview, so the POS never opens on it. A no-op for
/// what is already off.
void leaveOrderingMode(ProviderContainer container) {
  if (ProxyService.box.isOrdering() == true) {
    ProxyService.box.writeBool(key: 'isOrdering', value: false);
  }
  syncPosCartIsExpenseContainer(container);
  if (container.read(previewingCart)) {
    // Deferred like the cart sync: this runs while the ordering screen
    // unmounts, when providers must not change. Ordering may have been
    // entered again by then; its preview is left alone.
    Future.microtask(() {
      if (ProxyService.box.isOrdering() == true) return;
      container.read(previewingCart.notifier).state = false;
    });
  }
}

@visibleForTesting
int get liveOrderingScreensForTest => _liveOrderingScreens;
