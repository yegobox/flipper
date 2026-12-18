import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart'
    show onlineShopBranchIdProvider;
import 'package:flutter_riverpod/legacy.dart';
import '../services/whatsapp_connection_service.dart';

/// Provider for WhatsAppConnectionService instance
final whatsAppConnectionServiceProvider = Provider<WhatsAppConnectionService>((
  ref,
) {
  return WhatsAppConnectionService();
});

/// Provider for WhatsApp connection state
final whatsAppConnectionStateProvider = StateNotifierProvider<
    WhatsAppConnectionNotifier, AsyncValue<WhatsAppConnectionState>>((ref) {
  final branchId = ref.watch(onlineShopBranchIdProvider);
  final service = ref.watch(whatsAppConnectionServiceProvider);
  return WhatsAppConnectionNotifier(service, branchId: branchId);
});

/// Notifier for managing WhatsApp connection state
class WhatsAppConnectionNotifier
    extends StateNotifier<AsyncValue<WhatsAppConnectionState>> {
  final WhatsAppConnectionService _service;

  /// The branch this notifier reads for; a branch switch makes a new one.
  final String branchId;

  WhatsAppConnectionNotifier(this._service, {this.branchId = ''})
      : super(const AsyncValue.loading()) {
    _initialize();
  }

  /// Every write below is skipped once a branch switch has disposed this
  /// notifier: the result belongs to the old branch, and a disposed
  /// StateNotifier throws on write in debug builds.
  Future<void> _initialize() async {
    state = const AsyncValue.loading();
    try {
      final connectionState =
          await _service.getConnectionState(branchId: branchId);
      if (!mounted) return;
      state = AsyncValue.data(connectionState);
    } catch (e, stack) {
      if (!mounted) return;
      state = AsyncValue.error(e, stack);
    }
  }

  /// Refresh connection state
  Future<void> refresh() async {
    await _initialize();
  }

  /// Connect WhatsApp account
  Future<bool> connect(String phoneNumberId) async {
    state = AsyncValue.data(
      state.value?.copyWith(isLoading: true) ??
          const WhatsAppConnectionState(isLoading: true),
    );

    try {
      final connectionState = await _service.connect(phoneNumberId);
      if (!mounted) return false;
      state = AsyncValue.data(connectionState);
      return connectionState.isConnected;
    } catch (e, stack) {
      if (!mounted) return false;
      state = AsyncValue.error(e, stack);
      return false;
    }
  }

  /// Disconnect WhatsApp account
  Future<bool> disconnect() async {
    state = AsyncValue.data(
      state.value?.copyWith(isLoading: true) ??
          const WhatsAppConnectionState(isLoading: true),
    );

    try {
      final connectionState = await _service.disconnect();
      if (!mounted) return false;
      state = AsyncValue.data(connectionState);
      return !connectionState.isConnected;
    } catch (e, stack) {
      if (!mounted) return false;
      state = AsyncValue.error(e, stack);
      return false;
    }
  }
}
